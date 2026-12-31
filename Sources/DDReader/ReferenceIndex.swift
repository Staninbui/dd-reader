import Foundation
import PDFKit

/// Where a target or mention lives inside the document for scope isolation.
enum ReferenceScope: Hashable, Sendable {
    case mainBody
    case appendix(String)
}

/// A resolved anchor location in the document.
struct IndexedAnchor: Sendable, Equatable {
    let kind: ReferenceKind
    let canonicalNumber: String
    let pageIndex: Int
    let box: CGRect
    let scope: ReferenceScope

    var point: CGPoint { CGPoint(x: box.minX, y: box.maxY) }
}

/// Result of querying the index for a `(kind, number)` from a mention location.
enum ReferenceLookupOutcome: Sendable {
    case unique(IndexedAnchor)
    case ambiguous
    case missing
}

/// Per-document index of figures, tables, equations, and bibliography entries,
/// built off the main thread on a separate read-only `PDFDocument`.
struct ReferenceIndex: Sendable {
    struct Position: Comparable, Sendable {
        let pageIndex: Int
        let y: CGFloat
        var column: Int? = nil

        static func < (lhs: Position, rhs: Position) -> Bool {
            if lhs.pageIndex != rhs.pageIndex { return lhs.pageIndex < rhs.pageIndex }
            if let lc = lhs.column, let rc = rhs.column, lc != rc {
                return lc < rc
            }
            return lhs.y > rhs.y
        }
    }

    struct ScopeBoundary: Sendable {
        let position: Position
        let scope: ReferenceScope
        let isExplicit: Bool
    }

    struct ReferencesRegion: Sendable {
        let start: Position
        var end: Position?
        /// When `References` starts in a non-first column on `start.pageIndex`, restrict same-page inclusion to `>= startMinX`.
        let startMinX: CGFloat?
    }

    private enum TargetRank: Int, Comparable, Sendable {
        case proseLike = 0
        case captionWithSentencePunct = 1
        case captionNoSentencePunct = 2
        case strong = 3

        static func < (lhs: TargetRank, rhs: TargetRank) -> Bool {
            lhs.rawValue < rhs.rawValue
        }
    }

    private enum TargetBucket: Sendable {
        case single(IndexedAnchor, rank: TargetRank)
        case ambiguous(bestRank: TargetRank)

        var hasCaptionTarget: Bool {
            switch self {
            case let .single(_, rank): return rank > .proseLike
            case let .ambiguous(bestRank): return bestRank > .proseLike
            }
        }
    }

    private struct PageParseState {
        var scopes: [(boundary: ScopeBoundary, box: CGRect)] = []
        var refStarts: [(position: Position, minX: CGFloat?, box: CGRect)] = []
        var explicitRefEnds: [(position: Position, box: CGRect)] = []
        var bracketRefPositions: [(position: Position, box: CGRect)] = []
        var captionCandidates: [CaptionCandidate] = []
        var candidateEquationPage = false
        var candidateHeadinglessRefPage = false
        var hadText = false
    }

    private struct CaptionCandidate: Sendable {
        let kind: ReferenceKind
        let canonicalNumber: String
        let aliasNumber: String?
        let pageIndex: Int
        let box: CGRect
        let rank: TargetRank
    }

    private var scopeBoundaries: [ScopeBoundary]
    private var referencesRegions: [ReferencesRegion]
    /// Keyed by `(scope, kind, normalizedKey)`
    private var scopedTargets: [ReferenceScope: [ReferenceKind: [String: TargetBucket]]]
    /// Normalized bibliography entries keyed by number string (e.g., "12").
    private var citationTargets: [String: TargetBucket]
    /// Whether any `.appendix(*)` scope has at least one target of a given kind.
    private var appendixKinds: Set<ReferenceKind>
    /// Highest numeric citation key indexed (for >999 / year citation gating).
    private(set) var maxCitationNumber: Int
    /// Gutter X midpoint for 2-column pages (used for column-aware References & Scope containment).
    private var twoColumnGutters: [Int: CGFloat]
    /// Pages whose live OCR text was merged after initial indexing.
    private var ocrUpdatedPages: Set<Int> = []

    static let empty = ReferenceIndex(
        scopeBoundaries: [],
        referencesRegions: [],
        scopedTargets: [:],
        citationTargets: [:],
        appendixKinds: [],
        maxCitationNumber: 0,
        twoColumnGutters: [:]
    )

    private init(
        scopeBoundaries: [ScopeBoundary],
        referencesRegions: [ReferencesRegion],
        scopedTargets: [ReferenceScope: [ReferenceKind: [String: TargetBucket]]],
        citationTargets: [String: TargetBucket],
        appendixKinds: Set<ReferenceKind>,
        maxCitationNumber: Int,
        twoColumnGutters: [Int: CGFloat]
    ) {
        self.scopeBoundaries = scopeBoundaries
        self.referencesRegions = referencesRegions
        self.scopedTargets = scopedTargets
        self.citationTargets = citationTargets
        self.appendixKinds = appendixKinds
        self.maxCitationNumber = maxCitationNumber
        self.twoColumnGutters = twoColumnGutters
    }

    // MARK: - Normalization & Queries

    static func normalizeKey(_ number: String) -> String {
        number.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "–", with: "-")
            .replacingOccurrences(of: "—", with: "-")
            .uppercased()
            .replacingOccurrences(of: "-", with: ".")
    }

    static func normalizeNumber(_ number: String) -> String {
        number.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "–", with: "-")
            .replacingOccurrences(of: "—", with: "-")
    }

    static func isFourDigitYear(_ number: String) -> Bool {
        guard let value = Int(number), number.count == 4 else { return false }
        return (1900...2099).contains(value)
    }

    static func isAppendixPrefixed(_ number: String) -> Bool {
        number.range(of: #"^(?:[A-Z]\.?\d+|S\d+)"#, options: .regularExpression) != nil
    }

    private func queryPosition(pageIndex: Int, y: CGFloat, x: CGFloat?) -> Position {
        let col: Int? = if let x, let gutterMid = twoColumnGutters[pageIndex] {
            x <= gutterMid ? 0 : 1
        } else {
            nil
        }
        return Position(pageIndex: pageIndex, y: y, column: col)
    }

    func scope(atPage pageIndex: Int, y: CGFloat, x: CGFloat? = nil) -> ReferenceScope {
        let pos = queryPosition(pageIndex: pageIndex, y: y, x: x)
        var current: ReferenceScope = .mainBody
        for boundary in scopeBoundaries {
            if boundary.position <= pos {
                current = boundary.scope
            } else {
                break
            }
        }
        return current
    }

    func isInReferences(pageIndex: Int, y: CGFloat, x: CGFloat? = nil) -> Bool {
        let pos = queryPosition(pageIndex: pageIndex, y: y, x: x)
        for region in referencesRegions {
            if pos < region.start { continue }
            if let end = region.end, !(pos < end) { continue }
            if pageIndex == region.start.pageIndex,
               region.start.column == nil,
               let minX = region.startMinX, let x, x < minX - 24 {
                continue
            }
            return true
        }
        return false
    }

    func lookup(kind: ReferenceKind, number: String, atPage pageIndex: Int, y: CGFloat, x: CGFloat? = nil) -> ReferenceLookupOutcome {
        let normalized = Self.normalizeNumber(number)
        if kind == .citation {
            if let value = Int(normalized) {
                if value == 0 || value > 9999 { return .missing }
                if (Self.isFourDigitYear(normalized) || value > 999) && maxCitationNumber < value {
                    return .missing
                }
            }
            switch citationTargets[Self.normalizeKey(normalized)] {
            case let .single(anchor, _): return .unique(anchor)
            case .ambiguous: return .ambiguous
            case nil: return .missing
            }
        }

        let currentScope = scope(atPage: pageIndex, y: y, x: x)

        func query(_ s: ReferenceScope, keyNumber: String) -> ReferenceLookupOutcome {
            let key = Self.normalizeKey(keyNumber)
            if let bucket = scopedTargets[s]?[kind]?[key] {
                switch bucket {
                case let .single(anchor, rank):
                    if rank > .proseLike { return .unique(anchor) }
                case let .ambiguous(bestRank):
                    if bestRank > .proseLike { return .ambiguous }
                }
            }
            // Subfigure fallback (e.g. "4a" -> "4")
            if let base = Self.baseSubfigureNumber(keyNumber) {
                let baseKey = Self.normalizeKey(base)
                if let bucket = scopedTargets[s]?[kind]?[baseKey] {
                    switch bucket {
                    case let .single(anchor, rank):
                        if rank > .proseLike { return .unique(anchor) }
                    case let .ambiguous(bestRank):
                        if bestRank > .proseLike { return .ambiguous }
                    }
                }
            }
            return .missing
        }

        func queryAllAppendices(_ keyNumber: String) -> ReferenceLookupOutcome {
            let appendices = scopedTargets.keys.filter {
                if case .appendix = $0 { return true }
                return false
            }
            var found: IndexedAnchor?
            for app in appendices {
                switch query(app, keyNumber: keyNumber) {
                case let .unique(anchor):
                    if found != nil { return .ambiguous }
                    found = anchor
                case .ambiguous:
                    return .ambiguous
                case .missing:
                    continue
                }
            }
            return found.map(ReferenceLookupOutcome.unique) ?? .missing
        }

        switch currentScope {
        case .mainBody:
            let direct = query(.mainBody, keyNumber: normalized)
            switch direct {
            case .unique, .ambiguous:
                return direct
            case .missing:
                if Self.isAppendixPrefixed(normalized) {
                    return queryAllAppendices(normalized)
                }
                return .missing
            }
        case .appendix:
            let own = query(currentScope, keyNumber: normalized)
            switch own {
            case .unique, .ambiguous:
                return own
            case .missing:
                if Self.isAppendixPrefixed(normalized) {
                    return queryAllAppendices(normalized)
                }
                // Plain number inside an appendix: never fall back to mainBody if ANY appendix renumbers this kind.
                if appendixKinds.contains(kind) {
                    return .missing
                }
                return query(.mainBody, keyNumber: normalized)
            }
        }
    }

    private static func baseSubfigureNumber(_ number: String) -> String? {
        guard number.count >= 2, let last = number.last, last.isLetter, last.isLowercase else { return nil }
        let stem = String(number.dropLast())
        guard stem.last?.isNumber == true else { return nil }
        return stem
    }

    // MARK: - Building (Background or Batched MainActor)

    static func build(
        document: PDFDocument,
        isCancelled: () -> Bool
    ) -> ReferenceIndex {
        let outlineEntries = ChapterMatcher.entries(in: document)
        var pageStates: [Int: PageParseState] = [:]
        let count = document.pageCount
        for pageIndex in 0..<count {
            if isCancelled() { return .empty }
            autoreleasepool {
                guard let page = document.page(at: pageIndex) else { return }
                pageStates[pageIndex] = scanPass1(page: page, pageIndex: pageIndex)
            }
        }
        return finalize(
            document: document,
            pageStates: pageStates,
            outlineEntries: outlineEntries,
            isCancelled: isCancelled
        )
    }

    @MainActor
    static func buildOnMainActor(
        document: PDFDocument,
        isCancelled: @MainActor () -> Bool
    ) async -> ReferenceIndex {
        let outlineEntries = ChapterMatcher.entries(in: document)
        var pageStates: [Int: PageParseState] = [:]
        let count = document.pageCount
        for pageIndex in 0..<count {
            if isCancelled() { return .empty }
            if let page = document.page(at: pageIndex) {
                pageStates[pageIndex] = scanPass1(page: page, pageIndex: pageIndex)
            }
            if (pageIndex + 1) % 4 == 0 {
                await Task.yield()
                if isCancelled() { return .empty }
            }
        }
        return finalize(
            document: document,
            pageStates: pageStates,
            outlineEntries: outlineEntries,
            isCancelled: isCancelled
        )
    }

    /// Re-indexes a single OCR'd page on `@MainActor` after `textArrived`.
    mutating func updatePage(_ page: PDFPage, at pageIndex: Int, document: PDFDocument) {
        ocrUpdatedPages.insert(pageIndex)
        let state = Self.scanPass1(page: page, pageIndex: pageIndex)
        let pageBox = page.bounds(for: .cropBox)

        // Update scope boundaries and column geometry from this page
        let regionPage = Self.regionPage(for: page)
        let columns = ReferenceRegion.columns(of: regionPage)
        let gutterMid: CGFloat? = columns.count >= 2 ? (columns[0].upperBound + columns[1].lowerBound) / 2 : nil
        if let gutterMid {
            twoColumnGutters[pageIndex] = gutterMid
        } else {
            twoColumnGutters.removeValue(forKey: pageIndex)
        }

        func colIndex(for box: CGRect?) -> Int? {
            guard columns.count >= 2, let box, let gutterMid else { return nil }
            if box.minX < columns[0].upperBound - 8 && box.maxX > columns[1].lowerBound + 8 {
                return nil
            }
            return box.midX <= gutterMid ? 0 : 1
        }

        scopeBoundaries.removeAll { $0.position.pageIndex == pageIndex }
        let firstRefOrExplicitApp = ([
            referencesRegions.map(\.start).min(),
            scopeBoundaries.first(where: \.isExplicit)?.position,
            state.refStarts.map { Position(pageIndex: $0.position.pageIndex, y: $0.position.y, column: colIndex(for: $0.box)) }.min(),
            state.scopes.first(where: \.boundary.isExplicit).map {
                Position(pageIndex: $0.boundary.position.pageIndex, y: $0.boundary.position.y, column: colIndex(for: $0.box))
            }
        ].compactMap { $0 }).min()
        let bracketPositions = state.bracketRefPositions.map {
            Position(pageIndex: $0.position.pageIndex, y: $0.position.y, column: colIndex(for: $0.box))
        }
        for item in state.scopes {
            var b = item.boundary
            b = ScopeBoundary(
                position: Position(pageIndex: b.position.pageIndex, y: b.position.y, column: colIndex(for: item.box)),
                scope: b.scope,
                isExplicit: b.isExplicit
            )
            if b.isExplicit {
                scopeBoundaries.append(b)
            } else if let gate = firstRefOrExplicitApp, b.position > gate,
                      !bracketPositions.contains(where: { $0 > b.position }) {
                scopeBoundaries.append(b)
            }
        }
        // Also re-check outline entries on this page
        for entry in ChapterMatcher.entries(in: document) where entry.pageIndex == pageIndex {
            if let info = Self.appendixBoundaryInfo(fromHeading: entry.title, afterReferencesOrAppendix: true) {
                let pos = Position(pageIndex: pageIndex, y: entry.y + 2)
                if info.isExplicit || (firstRefOrExplicitApp.map { pos > $0 } ?? false) {
                    scopeBoundaries.append(ScopeBoundary(position: pos, scope: info.scope, isExplicit: info.isExplicit))
                }
            }
        }
        scopeBoundaries.sort { $0.position < $1.position }

        // Remove previous anchors on pageIndex
        for scopeKey in Array(scopedTargets.keys) {
            for kindKey in Array((scopedTargets[scopeKey] ?? [:]).keys) {
                var dict = scopedTargets[scopeKey]?[kindKey] ?? [:]
                for (numKey, bucket) in dict {
                    if case let .single(anchor, _) = bucket, anchor.pageIndex == pageIndex {
                        dict.removeValue(forKey: numKey)
                    }
                }
                scopedTargets[scopeKey]?[kindKey] = dict
            }
        }
        for (numKey, bucket) in citationTargets {
            if case let .single(anchor, _) = bucket, anchor.pageIndex == pageIndex {
                citationTargets.removeValue(forKey: numKey)
            }
        }

        // Update references regions if heading appeared on this page
        if !state.refStarts.isEmpty {
            var allEnds = state.explicitRefEnds.map {
                Position(pageIndex: $0.position.pageIndex, y: $0.position.y, column: colIndex(for: $0.box))
            }
            for b in scopeBoundaries where b.position.pageIndex == pageIndex && !b.isExplicit {
                allEnds.append(b.position)
            }
            allEnds.sort()
            for start in state.refStarts {
                let startPos = Position(pageIndex: start.position.pageIndex, y: start.position.y, column: colIndex(for: start.box))
                let end = allEnds.first { startPos < $0 }
                referencesRegions.append(ReferencesRegion(start: startPos, end: end, startMinX: start.minX))
            }
            referencesRegions.sort { $0.start < $1.start }
        }

        // Insert captions
        for cap in state.captionCandidates {
            guard !isInReferences(pageIndex: pageIndex, y: cap.box.midY, x: cap.box.midX) else { continue }
            let sc = scope(atPage: pageIndex, y: cap.box.midY, x: cap.box.midX)
            let anchor = IndexedAnchor(
                kind: cap.kind,
                canonicalNumber: cap.canonicalNumber,
                pageIndex: pageIndex,
                box: cap.box,
                scope: sc
            )
            insert(anchor: anchor, keyNumber: cap.canonicalNumber, rank: cap.rank)
            if let alias = cap.aliasNumber, cap.rank > .proseLike {
                insertAliasIfAbsent(anchor: anchor, aliasNumber: alias)
            }
        }

        // Insert equations if candidate
        if state.candidateEquationPage {
            let eqAnchors = Self.extractEquations(
                regionPage: regionPage,
                columns: columns,
                pageIndex: pageIndex,
                pageBox: pageBox,
                isInReferences: { y, x in self.isInReferences(pageIndex: pageIndex, y: y, x: x) },
                scopeAt: { y, x in self.scope(atPage: pageIndex, y: y, x: x) }
            )
            for eq in eqAnchors {
                insert(anchor: eq, keyNumber: eq.canonicalNumber)
            }
        }

        // Insert citations if inside references
        if referencesRegions.contains(where: { r in
            r.start.pageIndex <= pageIndex && (r.end.map { $0.pageIndex >= pageIndex } ?? true)
        }) || state.candidateHeadinglessRefPage {
            let entries = Self.extractBibliographyEntries(
                regionPage: regionPage,
                columns: columns,
                pageIndex: pageIndex,
                isInReferences: { y, x in self.isInReferences(pageIndex: pageIndex, y: y, x: x) }
            )
            for entry in entries {
                insertCitation(entry)
            }
        }

        rebuildAppendixKinds()
    }

    private mutating func insert(anchor: IndexedAnchor, keyNumber: String, rank: TargetRank = .strong) {
        let key = Self.normalizeKey(keyNumber)
        var byKind = scopedTargets[anchor.scope] ?? [:]
        var byNumber = byKind[anchor.kind] ?? [:]
        if let existing = byNumber[key] {
            switch existing {
            case let .single(prev, prevRank):
                if prev.pageIndex == anchor.pageIndex,
                   abs(prev.box.midY - anchor.box.midY) < 4, abs(prev.box.minX - anchor.box.minX) < 4 {
                    if rank > prevRank {
                        byNumber[key] = .single(anchor, rank: rank)
                        byKind[anchor.kind] = byNumber
                        scopedTargets[anchor.scope] = byKind
                    }
                    return
                }
                // Higher-ranked candidates (strong > clean caption > sentence-punctuated caption > prose-like)
                // win unambiguously over lower-ranked candidates regardless of document order.
                if rank > prevRank {
                    byNumber[key] = .single(anchor, rank: rank)
                    byKind[anchor.kind] = byNumber
                    scopedTargets[anchor.scope] = byKind
                    return
                }
                if rank < prevRank {
                    return
                }
                byNumber[key] = .ambiguous(bestRank: rank)
            case let .ambiguous(bestRank):
                // A single higher-ranked candidate beats earlier lower-ranked ambiguity.
                if rank > bestRank {
                    byNumber[key] = .single(anchor, rank: rank)
                } else {
                    byNumber[key] = .ambiguous(bestRank: max(bestRank, rank))
                }
            }
        } else {
            byNumber[key] = .single(anchor, rank: rank)
        }
        byKind[anchor.kind] = byNumber
        scopedTargets[anchor.scope] = byKind
    }

    private mutating func insertAliasIfAbsent(anchor: IndexedAnchor, aliasNumber: String) {
        let key = Self.normalizeKey(aliasNumber)
        var byKind = scopedTargets[anchor.scope] ?? [:]
        var byNumber = byKind[anchor.kind] ?? [:]
        if byNumber[key] == nil {
            byNumber[key] = .single(anchor, rank: .strong)
            byKind[anchor.kind] = byNumber
            scopedTargets[anchor.scope] = byKind
        }
    }

    private mutating func insertCitation(_ anchor: IndexedAnchor) {
        let key = Self.normalizeKey(anchor.canonicalNumber)
        if let existing = citationTargets[key] {
            if case let .single(prev, _) = existing, prev.pageIndex == anchor.pageIndex,
               abs(prev.box.midY - anchor.box.midY) < 4, abs(prev.box.minX - anchor.box.minX) < 4 {
                return
            }
            citationTargets[key] = .ambiguous(bestRank: .strong)
        } else {
            citationTargets[key] = .single(anchor, rank: .strong)
        }
        if let num = Int(anchor.canonicalNumber), num > maxCitationNumber {
            maxCitationNumber = num
        }
    }

    private mutating func rebuildAppendixKinds() {
        // Only block appendix -> mainBody fallback for kinds that actually RENUMBER in an appendix
        // (e.g., Appendix A defines "Figure 1" colliding with Main Body "Figure 1").
        // Appendices that continue main-body numbering (e.g., Main Body Eq. (1)-(6), Appendix Eq. (7)-(8))
        // must still allow references like "Eq. (6)" in the appendix to resolve back to Main Body.
        var kinds: Set<ReferenceKind> = []
        let mainByKind = scopedTargets[.mainBody] ?? [:]
        for (scope, byKind) in scopedTargets {
            if case .appendix = scope {
                for (kind, byNumber) in byKind {
                    let realAppendixKeys = byNumber.compactMap { $0.value.hasCaptionTarget ? $0.key : nil }
                    guard !realAppendixKeys.isEmpty else { continue }
                    let mainKeys = Set((mainByKind[kind] ?? [:]).compactMap { $0.value.hasCaptionTarget ? $0.key : nil })
                    let renumbers = realAppendixKeys.contains { key in
                        !Self.isAppendixPrefixed(key) && (mainKeys.contains(key) || (key == "1" || key == "I"))
                    }
                    if renumbers {
                        kinds.insert(kind)
                    }
                }
            }
        }
        appendixKinds = kinds
    }

    // MARK: - Pass 1 & Finalization

    private static let referencesHeadingRegex = try! NSRegularExpression(
        pattern: #"^(?:\d+(?:\.\d+)*\.?\s+|[IVX]+\.?\s+)?(?:References|Bibliography|Works\s+Cited|Literature\s+Cited|参考文献|引用文献|参考文献一覧)\s*$"#,
        options: [.caseInsensitive]
    )

    private static let appendixHeadingRegex = try! NSRegularExpression(
        pattern: #"^(?:(?i:Appendix)(?:\s+([A-Z0-9]{1,3}))?(?:$|[:：—–.]\s*.*|\s+(?=\p{Lu}).*)|(?i:Supplementary\s+(?:Material|Information|Data|Notes?|Appendix))(?:\s+([A-Z0-9]{1,3}))?(?:$|[:：—–.\s].*)|(?i:Supplement(?:ary)?)(?:\s+([A-Z0-9]{1,3}))?(?:$|[:：—–.]\s*.*)|(?:附录|附錄|付録)\s*([A-Z0-9]{1,3})?(?:$|[\s.:：—–-]+.*))$"#
    )

    private static let postRefLetterAppendixRegex = try! NSRegularExpression(
        pattern: #"^([A-Z])(?:\.\s+|\s{1,4})\p{Lu}[\p{L}\p{N}\s:,.\-–—]{2,}$"#
    )

    private static let majorNumberedSectionRegex = try! NSRegularExpression(
        pattern: #"^(?:(?:\d+|I|II|III|IV|V|VI|VII|VIII|IX|X)\.?\s+(?:Acknowledg(?:e)?ments?|Ethics|Broader\s+Impact|Reproducibility|Author\s+Contributions?)|Acknowledg(?:e)?ments?)\s*$"#,
        options: [.caseInsensitive]
    )

    // kept: begin
    private static let captionRegex = try! NSRegularExpression(
        pattern: #"^[(\[•■▶*\s]{0,2}(?:(F(?:igure|IGURE|ig|IG|igura|IGURA)|S(?:cheme|CHEME|upplementary Fig(?:ure)?)|Chart|CHART|Plate|PLATE|Abb(?:ildung)?|图|圖|図)|(T(?:able|ABLE|abelle|ableau|ab|AB|abla|abela|abella)|Quadro|表))\.?\s*((?:[A-Z]{1,2}\.?)?\d+(?:[.\-–]\d+)*|[IVXL]+\b)(?=$|[\s.:：|,，、。a-z—–-]|\p{Lo}|\p{Lu}\p{Ll})"#
    )
    // kept: end

    private static let candidateEquationLineRegex = try! NSRegularExpression(
        pattern: #"\(\s*(?:\d+(?:[.\-–]\d+)*[a-z]?|[A-Z]\.?\d+(?:[.\-–]\d+)*)\s*\)"#
    )

    private static let bracketRefStartRegex = try! NSRegularExpression(
        pattern: #"^\[(\d{1,4})\]\s+\S"#
    )

    private static let proseFollowRegex = try! NSRegularExpression(
        pattern: #"^\s+(?:shows?|illustrates?|presents?|lists?|summarizes?|compares?|demonstrates?|depicts?|displays?|plots?|reports?|gives?|contains?|provides?|indicates?|reveals?|evaluates?|examines?|investigates?|analyzes?|analyses?|explores?|studies?|describes?|highlights?|contrasts?|visualizes?|measures?|tracks?|checks?|verifies?|confirms?|suggests?|implies?|proves?|validates?|achieves?|attains?|obtains?|yields?|reaches?|outperforms?|improves?|reduces?|increases?|decreases?|varies?|depends?|uses?|applies?|employs?|considers?|follows?|corresponds?|refers?|focuses?|covers?|includes?|combines?|is|are|was|were|can|will|has|have|in|on|of|for|with|and|or|to|also|further|we|our|here|there|where|when|while|as|since|because|although|though|however|moreover|furthermore|therefore|thus|hence|表明|显示|展示|列出|总结|比较|给出|说明|可见|是|为|中|的|と|は|が|を|に|で)(?=$|[\s,.;:!?，。；：、])"#,
        options: [.caseInsensitive]
    )

    // kept: begin
    /// Classifies unambiguous CJK sentence-opening prose after a line-leading `图 N` / `表 N`
    /// (compound mentions like "图 2 和表 3 给出..." or sentence-verb openings like "图 2 给出了...",
    /// "图 3 是...", "图 4 可以看出..."), without flagging noun-phrase captions like "表 1 描述统计"
    /// or "表 7 可训练参数量".
    private static let cjkProseFollowRegex = try! NSRegularExpression(
        pattern: #"^\s*(?:(?:和|与|與|及|、)\s*(?:图|圖|図|表|公式|式)\s*(?:[(（]\s*)?(?:(?:[A-Z]{1,2}\.?)?\d+|[IVXL]+)|给出了|給出了|展示了|显示了|顯示了|列出了|汇总了|彙總了|描述了|比较了|比較了|说明了|說明了|总结了|總結了|反映了|揭示了|验证了|驗證了|表明了|统计了|統計了|对比了|對比了|绘制了|繪製了|呈现了|呈現了|提供了|包含了|是|为|為|可以看出|可见|可見)"#
    )
    // kept: end

    private static let parenSubfigurePrefixRegex = try! NSRegularExpression(
        pattern: #"^\s*\([^)]{1,18}\)"#
    )

    private static let trailingBibInitialRegex = try! NSRegularExpression(
        pattern: #"\b[A-Z]\.\s+\p{Lu}"#
    )
    private static let bibKeywordRegex = try! NSRegularExpression(
        pattern: #"(?:\bet\s+al\.?|\bproceedings\b|\bproc\.|\bjournal\b|\bconference\b|\bworkshop\b|\btransactions\b|\btrans\.|\barxiv\b|\bieee\b|\bacm\b|\bpp\.\s*\d|\bvol\.\s*\d|\b(?:19|20)\d{2}\b)"#,
        options: [.caseInsensitive]
    )

    static func isLikelyPostRefSectionHeading(_ trimmed: String) -> Bool {
        guard !trimmed.isEmpty, trimmed.count <= 75 else { return false }
        if trimmed.hasSuffix(".") || trimmed.hasSuffix(",") || trimmed.hasSuffix(";") {
            return false
        }
        if trimmed.contains(",") || trimmed.contains(";") {
            return false
        }
        let ns = trimmed as NSString
        if ns.length > 3 {
            let tailRange = NSRange(location: 2, length: ns.length - 2)
            if trailingBibInitialRegex.firstMatch(in: trimmed, range: tailRange) != nil {
                return false
            }
        }
        if bibKeywordRegex.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)) != nil {
            return false
        }
        return true
    }

    private static func scanPass1(page: PDFPage, pageIndex: Int) -> PageParseState {
        var state = PageParseState()
        guard let rawText = page.string, !rawText.isEmpty else { return state }
        state.hadText = true
        let ns = rawText as NSString
        let pageBox = page.bounds(for: .cropBox)

        var lineRanges: [NSRange] = []
        lineRanges.reserveCapacity(64)
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: [.byLines, .substringNotRequired]) { _, range, _, _ in
            if range.length > 0 { lineRanges.append(range) }
        }

        var bracketLineCount = 0
        var sawSmallStartBracket = false

        for (idx, range) in lineRanges.enumerated() {
            let rawLine = ns.substring(with: range)
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let trimmedNS = trimmed as NSString
            let fullRange = NSRange(location: 0, length: trimmedNS.length)

            // 1. References heading?
            if trimmedNS.length <= 60,
               referencesHeadingRegex.firstMatch(in: trimmed, range: fullRange) != nil,
               let sel = page.selection(for: range) {
                let box = sel.bounds(for: page)
                if !box.isNull && !box.isEmpty {
                    let minX: CGFloat? = (box.minX > pageBox.midX + 12) ? box.minX : nil
                    state.refStarts.append((Position(pageIndex: pageIndex, y: box.maxY + 2), minX, box))
                }
            }

            // 2. Appendix / non-reference major heading?
            if trimmedNS.length <= 100 {
                if let info = appendixBoundaryInfo(fromHeading: trimmed, afterReferencesOrAppendix: true) {
                    // For lettered sections ("A  Title"), defer filtering until finalization
                    // so we know whether an explicit/headingless References or explicit Appendix has already started.
                    if info.isExplicit || !state.refStarts.isEmpty || !state.scopes.isEmpty || pageIndex > 0 || bracketLineCount >= 1 {
                        if let sel = page.selection(for: range) {
                            let box = sel.bounds(for: page)
                            if !box.isNull && !box.isEmpty {
                                let pos = Position(pageIndex: pageIndex, y: box.maxY + 2)
                                let boundary = ScopeBoundary(position: pos, scope: info.scope, isExplicit: info.isExplicit)
                                state.scopes.append((boundary, box))
                                if info.isExplicit {
                                    state.explicitRefEnds.append((pos, box))
                                }
                            }
                        }
                    }
                } else if majorNumberedSectionRegex.firstMatch(in: trimmed, range: fullRange) != nil,
                          let sel = page.selection(for: range) {
                    let box = sel.bounds(for: page)
                    if !box.isNull && !box.isEmpty {
                        state.explicitRefEnds.append((Position(pageIndex: pageIndex, y: box.maxY + 2), box))
                    }
                }
            }

            // 3. Headingless bracket bibliography heuristic & entry position tracking
            if let bMatch = bracketRefStartRegex.firstMatch(in: trimmed, range: fullRange) {
                bracketLineCount += 1
                if let num = Int(trimmedNS.substring(with: bMatch.range(at: 1))), (1...5).contains(num) {
                    sawSmallStartBracket = true
                }
                if let sel = page.selection(for: range) {
                    let box = sel.bounds(for: page)
                    if !box.isNull && !box.isEmpty {
                        state.bracketRefPositions.append((Position(pageIndex: pageIndex, y: box.maxY + 2), box))
                    }
                }
            }

            // 4. Candidate equation page flag
            if !state.candidateEquationPage {
                let matches = candidateEquationLineRegex.matches(in: trimmed, range: fullRange)
                for m in matches {
                    let inside = trimmedNS.substring(with: m.range)
                        .trimmingCharacters(in: CharacterSet(charactersIn: "() "))
                    if !isFourDigitYear(inside) {
                        state.candidateEquationPage = true
                        break
                    }
                }
            }

            // 5. Candidate figure/table caption
            if let capMatch = captionRegex.firstMatch(in: trimmed, range: fullRange) {
                let kind: ReferenceKind = capMatch.range(at: 1).location != NSNotFound ? .figure : .table
                let rawNumber = trimmedNS.substring(with: capMatch.range(at: 3))
                let normalizedNumber = normalizeNumber(rawNumber)
                let afterMatchLoc = NSMaxRange(capMatch.range)
                let tail = afterMatchLoc < trimmedNS.length ? trimmedNS.substring(from: afterMatchLoc) : ""
                let trimmedTail = tail.trimmingCharacters(in: .whitespaces)

                // Reject punctuation that only appears after inline prose mentions ("Table 6, we...", "(see Figure 4)").
                if let firstChar = trimmedTail.first, ",;)]'’".contains(firstChar) {
                    continue
                }

                // Check explicit caption delimiter (e.g. "Figure 4:", "Figure 4.", "Table 6 —") vs standalone line.
                let hasExplicitDelimiter: Bool
                let isStandaloneLabel: Bool
                if let firstChar = trimmedTail.first {
                    hasExplicitDelimiter = ".:：—–-|".contains(firstChar)
                    isStandaloneLabel = false
                } else {
                    hasExplicitDelimiter = false
                    isStandaloneLabel = true // standalone caption header like "Figure 4" / "TABLE I"
                }

                let rank: TargetRank
                if hasExplicitDelimiter || isStandaloneLabel {
                    rank = .strong
                } else {
                    let tailNS = tail as NSString
                    let tailRange = NSRange(location: 0, length: tailNS.length)
                    var isProseLike = proseFollowRegex.firstMatch(in: tail, range: tailRange) != nil
                        || cjkProseFollowRegex.firstMatch(in: tail, range: tailRange) != nil
                    // Also classify "Figure 4 (left) evaluates..." / "图 2 (a) 展示了..." as prose-like.
                    if !isProseLike,
                       let paren = parenSubfigurePrefixRegex.firstMatch(in: tail, range: tailRange) {
                        let afterParen = tailNS.substring(from: NSMaxRange(paren.range))
                        let afterRange = NSRange(location: 0, length: (afterParen as NSString).length)
                        if let afterFirst = afterParen.trimmingCharacters(in: .whitespaces).first, ",;)]".contains(afterFirst) {
                            isProseLike = true
                        } else if proseFollowRegex.firstMatch(in: afterParen, range: afterRange) != nil
                            || cjkProseFollowRegex.firstMatch(in: afterParen, range: afterRange) != nil {
                            isProseLike = true
                        }
                    }
                    if isProseLike {
                        rank = .proseLike
                    } else if trimmed.contains("，") || trimmed.contains("。") { // kept
                        rank = .captionWithSentencePunct
                    } else {
                        rank = .captionNoSentencePunct
                    }
                }

                // If line starts with "Supplementary Fig..." alias "S<N>"
                let prefixText = capMatch.range(at: 1).location != NSNotFound
                    ? trimmedNS.substring(with: capMatch.range(at: 1)).lowercased()
                    : ""
                let alias: String? = prefixText.hasPrefix("supplementary fig") ? "S\(normalizedNumber)" : nil

                guard let sel = page.selection(for: range) else { continue }
                let box = sel.bounds(for: page)
                guard !box.isNull && !box.isEmpty else { continue }

                // Reject mid-sentence wrap from the immediately preceding body line in the same column,
                // EVEN when this line starts with "Table 6." or "Figure 4." (e.g. "...summarized in\nTable 6. We observe...").
                if idx > 0 {
                    let prevRange = lineRanges[idx - 1]
                    let prevText = ns.substring(with: prevRange).trimmingCharacters(in: .whitespacesAndNewlines)
                    if prevText.count >= 20,
                       let lastChar = prevText.last, !".。!?:：;；".contains(lastChar),
                       let prevBox = page.selection(for: prevRange)?.bounds(for: page),
                       !prevBox.isNull, prevBox.width > 100,
                       abs(prevBox.minX - box.minX) < 6,
                       prevBox.midY - box.midY > 0,
                       prevBox.midY - box.midY < box.height * 1.85 {
                        continue
                    }
                }

                state.captionCandidates.append(CaptionCandidate(
                    kind: kind,
                    canonicalNumber: normalizedNumber,
                    aliasNumber: alias,
                    pageIndex: pageIndex,
                    box: box,
                    rank: rank
                ))
            }
        }

        if bracketLineCount >= 3 && sawSmallStartBracket {
            state.candidateHeadinglessRefPage = true
        }
        return state
    }

    private static func appendixBoundaryInfo(
        fromHeading heading: String,
        afterReferencesOrAppendix: Bool
    ) -> (scope: ReferenceScope, isExplicit: Bool)? {
        let trimmed = heading.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let ns = trimmed as NSString
        let range = NSRange(location: 0, length: ns.length)

        // Subsections like "A.1 Setup" or "B.2 Ablations" stay inside their parent appendix scope.
        if trimmed.range(of: #"^[A-Z]\.\d+"#, options: .regularExpression) != nil {
            return nil
        }

        // Captions (including "Supplementary Fig. 1: ...") are never Appendix section boundaries.
        if captionRegex.firstMatch(in: trimmed, range: range) != nil {
            return nil
        }

        if let match = appendixHeadingRegex.firstMatch(in: trimmed, range: range) {
            for group in [1, 2, 3, 4] where match.range(at: group).location != NSNotFound {
                let id = ns.substring(with: match.range(at: group)).uppercased()
                if !id.isEmpty { return (.appendix(id), true) }
            }
            return (.appendix("SUPPLEMENT"), true)
        }

        if afterReferencesOrAppendix,
           isLikelyPostRefSectionHeading(trimmed),
           let match = postRefLetterAppendixRegex.firstMatch(in: trimmed, range: range) {
            let letter = ns.substring(with: match.range(at: 1)).uppercased()
            return (.appendix(letter), false)
        }
        return nil
    }

    private static func finalize(
        document: PDFDocument,
        pageStates: [Int: PageParseState],
        outlineEntries: [OutlineChapterEntry],
        isCancelled: () -> Bool
    ) -> ReferenceIndex {
        var rawRefStarts: [(position: Position, minX: CGFloat?, box: CGRect?)] = []
        var rawExplicitRefEnds: [(position: Position, box: CGRect?)] = []
        var rawScopes: [(boundary: ScopeBoundary, box: CGRect?)] = []
        var rawBracketRefs: [(position: Position, box: CGRect)] = []

        for (_, state) in pageStates {
            for s in state.refStarts {
                rawRefStarts.append((s.position, s.minX, s.box))
            }
            for e in state.explicitRefEnds {
                rawExplicitRefEnds.append((e.position, e.box))
            }
            for sc in state.scopes {
                rawScopes.append((sc.boundary, sc.box))
            }
            rawBracketRefs.append(contentsOf: state.bracketRefPositions)
        }

        // Incorporate outline chapter entries for References and Appendix
        for entry in outlineEntries {
            let title = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let ns = title as NSString
            let range = NSRange(location: 0, length: ns.length)
            let pos = Position(pageIndex: entry.pageIndex, y: entry.y + 2)
            if referencesHeadingRegex.firstMatch(in: title, range: range) != nil {
                if !rawRefStarts.contains(where: { $0.position.pageIndex == pos.pageIndex && abs($0.position.y - pos.y) < 20 }) {
                    rawRefStarts.append((pos, nil, nil))
                }
            } else if let info = appendixBoundaryInfo(fromHeading: title, afterReferencesOrAppendix: true) {
                if !rawScopes.contains(where: { $0.boundary.position.pageIndex == pos.pageIndex && abs($0.boundary.position.y - pos.y) < 20 }) {
                    rawScopes.append((ScopeBoundary(position: pos, scope: info.scope, isExplicit: info.isExplicit), nil))
                }
                if info.isExplicit {
                    rawExplicitRefEnds.append((pos, nil))
                }
            }
        }

        // Pass 2 cache of RegionPage/Columns for flagged pages
        var pass2Pages: [Int: (regionPage: ReferenceRegion.Page, columns: [ClosedRange<CGFloat>])] = [:]
        func getPass2(pageIndex: Int) -> (regionPage: ReferenceRegion.Page, columns: [ClosedRange<CGFloat>])? {
            if let cached = pass2Pages[pageIndex] { return cached }
            guard let page = document.page(at: pageIndex) else { return nil }
            let rp = regionPage(for: page)
            let cols = ReferenceRegion.columns(of: rp)
            pass2Pages[pageIndex] = (rp, cols)
            return (rp, cols)
        }

        // Compute 2-column geometry on boundary/headingless-candidate pages so start/end bounds are column-aware
        var boundaryPages: Set<Int> = []
        for s in rawRefStarts { boundaryPages.insert(s.position.pageIndex) }
        for e in rawExplicitRefEnds { boundaryPages.insert(e.position.pageIndex) }
        for sc in rawScopes { boundaryPages.insert(sc.boundary.position.pageIndex) }
        for (pageIndex, state) in pageStates where state.candidateHeadinglessRefPage {
            boundaryPages.insert(pageIndex)
        }

        var twoColumnInfos: [Int: (gutterMid: CGFloat, col0Upper: CGFloat, col1Lower: CGFloat)] = [:]
        var twoColumnGutters: [Int: CGFloat] = [:]
        for pageIndex in boundaryPages.sorted() {
            if isCancelled() { return .empty }
            guard let p2 = getPass2(pageIndex: pageIndex), p2.columns.count >= 2 else { continue }
            let c0 = p2.columns[0], c1 = p2.columns[1]
            let mid = (c0.upperBound + c1.lowerBound) / 2
            twoColumnInfos[pageIndex] = (mid, c0.upperBound, c1.lowerBound)
            twoColumnGutters[pageIndex] = mid
        }

        func columnForBox(_ box: CGRect?, onPage pageIndex: Int) -> Int? {
            guard let box, let info = twoColumnInfos[pageIndex] else { return nil }
            // Full-width headings spanning across the gutter apply to the entire width at `y`.
            if box.minX < info.col0Upper - 8 && box.maxX > info.col1Lower + 8 {
                return nil
            }
            return box.midX <= info.gutterMid ? 0 : 1
        }

        var allRefStarts: [(position: Position, minX: CGFloat?)] = rawRefStarts.map { item in
            var pos = item.position
            pos.column = columnForBox(item.box, onPage: pos.pageIndex)
            return (pos, item.minX)
        }
        var allExplicitRefEnds: [Position] = rawExplicitRefEnds.map { item in
            var pos = item.position
            pos.column = columnForBox(item.box, onPage: pos.pageIndex)
            return pos
        }
        var resolvedScopes: [(boundary: ScopeBoundary, box: CGRect?)] = rawScopes.map { item in
            var pos = item.boundary.position
            pos.column = columnForBox(item.box, onPage: pos.pageIndex)
            return (ScopeBoundary(position: pos, scope: item.boundary.scope, isExplicit: item.boundary.isExplicit), item.box)
        }
        var bracketRefItems: [(position: Position, box: CGRect)] = rawBracketRefs.map { item in
            var pos = item.position
            pos.column = columnForBox(item.box, onPage: pos.pageIndex)
            return (pos, item.box)
        }

        allRefStarts.sort { $0.position < $1.position }
        allExplicitRefEnds.sort()
        resolvedScopes.sort { $0.boundary.position < $1.boundary.position }
        bracketRefItems.sort { $0.position < $1.position }

        // Build References regions from explicit headings (initially bounded by explicit ends)
        var refRegions: [ReferencesRegion] = []
        for start in allRefStarts {
            if let last = refRegions.last, last.end == nil, start.position.pageIndex <= last.start.pageIndex + 15 {
                // Already inside an open references region (e.g. outline + heading)
                continue
            }
            let end = allExplicitRefEnds.first { start.position < $0 }
            refRegions.append(ReferencesRegion(start: start.position, end: end, startMinX: start.minX))
        }

        // Check headingless bibliography candidates before finalizing scopes so lettered post-ref headings
        // know whether a headingless References region preceded them.
        for pageIndex in pageStates.keys.sorted() {
            if isCancelled() { return .empty }
            guard pageStates[pageIndex]?.candidateHeadinglessRefPage == true else { continue }
            let alreadyCovered = refRegions.contains { region in
                region.start.pageIndex <= pageIndex && (region.end.map { pageIndex <= $0.pageIndex } ?? true)
            }
            guard !alreadyCovered, let p2 = getPass2(pageIndex: pageIndex) else { continue }
            if let detected = detectHeadinglessReferences(regionPage: p2.regionPage, columns: p2.columns, pageIndex: pageIndex, endBounds: allExplicitRefEnds) {
                refRegions.append(detected)
                refRegions.sort { $0.start < $1.start }
            }
        }

        // Always keep explicit `Appendix ...` / `Supplementary ...` boundaries (even before References),
        // and only keep lettered headings ("A  Title") that appear after a detected References (explicit or
        // headingless) or an explicit Appendix boundary, and are NOT wrapped bibliography lines.
        let firstRefPos = refRegions.map(\.start).min()
        let firstExplicitAppPos = resolvedScopes.first(where: \.boundary.isExplicit)?.boundary.position
        let firstRefOrExplicitAppPos = [firstRefPos, firstExplicitAppPos].compactMap { $0 }.min()

        var filteredScopes: [ScopeBoundary] = []
        var allRefEnds = allExplicitRefEnds
        for item in resolvedScopes {
            let boundary = item.boundary
            if !boundary.isExplicit {
                guard let gate = firstRefOrExplicitAppPos, boundary.position > gate else {
                    continue
                }
                // Reject lines indented past the column's [N] bibliography entry margin
                if let box = item.box {
                    let colBrackets = bracketRefItems.filter {
                        $0.position.pageIndex == boundary.position.pageIndex && $0.position.column == boundary.position.column
                    }
                    if !colBrackets.isEmpty {
                        let xs = colBrackets.map(\.box.minX).sorted()
                        let anchorX = xs[xs.count / 2]
                        if box.minX > anchorX + 8 {
                            continue
                        }
                    }
                }
                // Reject lines followed by continuing [N] bibliography entries before any new References or explicit Appendix
                let nextRefStart = allRefStarts.first(where: { boundary.position < $0.position })?.position
                let nextExplicitApp = resolvedScopes.first(where: { $0.boundary.isExplicit && boundary.position < $0.boundary.position })?.boundary.position
                let nextReset = [nextRefStart, nextExplicitApp].compactMap { $0 }.min()
                let hasFollowingBracket = bracketRefItems.contains { item in
                    boundary.position < item.position && (nextReset.map { item.position < $0 } ?? true)
                }
                if hasFollowingBracket {
                    continue
                }
                allRefEnds.append(boundary.position)
            }
            if filteredScopes.last?.scope != boundary.scope {
                filteredScopes.append(boundary)
            }
        }

        allRefEnds.sort()
        for idx in refRegions.indices {
            refRegions[idx].end = allRefEnds.first { refRegions[idx].start < $0 }
        }

        var index = ReferenceIndex(
            scopeBoundaries: filteredScopes,
            referencesRegions: refRegions,
            scopedTargets: [:],
            citationTargets: [:],
            appendixKinds: [],
            maxCitationNumber: 0,
            twoColumnGutters: twoColumnGutters
        )

        // Insert Pass 1 captions (excluding any inside .references regions)
        for pageIndex in pageStates.keys.sorted() {
            guard let state = pageStates[pageIndex] else { continue }
            for cap in state.captionCandidates {
                guard !index.isInReferences(pageIndex: pageIndex, y: cap.box.midY, x: cap.box.midX) else { continue }
                let sc = index.scope(atPage: pageIndex, y: cap.box.midY, x: cap.box.midX)
                let anchor = IndexedAnchor(
                    kind: cap.kind,
                    canonicalNumber: cap.canonicalNumber,
                    pageIndex: pageIndex,
                    box: cap.box,
                    scope: sc
                )
                index.insert(anchor: anchor, keyNumber: cap.canonicalNumber, rank: cap.rank)
                if let alias = cap.aliasNumber, cap.rank > .proseLike {
                    index.insertAliasIfAbsent(anchor: anchor, aliasNumber: alias)
                }
            }
        }

        // Pass 2 on candidate equation pages
        for pageIndex in pageStates.keys.sorted() {
            if isCancelled() { return .empty }
            guard pageStates[pageIndex]?.candidateEquationPage == true else { continue }
            autoreleasepool {
                guard let page = document.page(at: pageIndex) else { return }
                let p2 = pass2Pages[pageIndex] ?? {
                    let rp = regionPage(for: page)
                    return (rp, ReferenceRegion.columns(of: rp))
                }()
                let pageBox = page.bounds(for: .cropBox)
                let eqs = extractEquations(
                    regionPage: p2.regionPage,
                    columns: p2.columns,
                    pageIndex: pageIndex,
                    pageBox: pageBox,
                    isInReferences: { y, x in index.isInReferences(pageIndex: pageIndex, y: y, x: x) },
                    scopeAt: { y, x in index.scope(atPage: pageIndex, y: y, x: x) }
                )
                for eq in eqs {
                    index.insert(anchor: eq, keyNumber: eq.canonicalNumber)
                }
            }
        }

        // Pass 2 on .references pages
        var refPageIndices: Set<Int> = []
        for region in refRegions {
            let startPage = region.start.pageIndex
            let endPage = min(document.pageCount - 1, region.end?.pageIndex ?? (document.pageCount - 1))
            if startPage <= endPage {
                for p in startPage...endPage { refPageIndices.insert(p) }
            }
        }

        var rawRefRows: [(pageIndex: Int, colIndex: Int, row: ReferenceRegion.Row)] = []
        for pageIndex in refPageIndices.sorted() {
            if isCancelled() { return .empty }
            guard let p2 = getPass2(pageIndex: pageIndex) else { continue }
            let rowsPerColumn = partitionedRows(regionPage: p2.regionPage, columns: p2.columns)
            for (colIdx, rows) in rowsPerColumn.enumerated() {
                for row in rows {
                    guard index.isInReferences(pageIndex: pageIndex, y: row.box.midY, x: row.box.midX) else { continue }
                    rawRefRows.append((pageIndex, colIdx, row))
                }
            }
        }

        if !rawRefRows.isEmpty {
            let bibAnchors = parseBibliographyRows(rawRefRows)
            for entry in bibAnchors {
                index.insertCitation(entry)
            }
        }

        index.rebuildAppendixKinds()
        return index
    }

    private static func partitionedRows(
        regionPage: ReferenceRegion.Page,
        columns: [ClosedRange<CGFloat>]
    ) -> [[ReferenceRegion.Row]] {
        guard columns.count >= 2 else {
            return columns.map { ReferenceRegion.rows(regionPage, in: $0) }
        }
        let mids = (0..<(columns.count - 1)).map { idx in
            (columns[idx].upperBound + columns[idx + 1].lowerBound) / 2
        }
        var linesByCol = Array(repeating: [ReferenceRegion.Line](), count: columns.count)
        for line in regionPage.lines where !line.box.isEmpty {
            let colIdx = mids.firstIndex { line.box.midX <= $0 } ?? (columns.count - 1)
            linesByCol[colIdx].append(line)
        }
        let fullX = regionPage.box.minX...regionPage.box.maxX
        return linesByCol.map { lines in
            ReferenceRegion.rows(ReferenceRegion.Page(box: regionPage.box, lines: lines), in: fullX)
        }
    }

    // MARK: - Pass 2 Helpers (Thread-Safe Region Geometry)

    static func regionPage(for page: PDFPage) -> ReferenceRegion.Page {
        let box = page.bounds(for: .cropBox)
        guard let text = page.string, !text.isEmpty else {
            return ReferenceRegion.Page(box: box, lines: [])
        }
        let lines = readLinesThreadSafe(page)
        return ReferenceRegion.Page(box: box, lines: lines)
    }

    /// Mirrors `ColumnSelection.readLines(_:splitCJK:false)` without `@MainActor` isolation
    /// so background indexing runs safely on a serial utility queue using its own `PDFDocument`.
    private static func readLinesThreadSafe(_ page: PDFPage) -> [ReferenceRegion.Line] {
        guard let text = page.string, !text.isEmpty,
              let all = page.selection(for: NSRange(location: 0, length: text.utf16.count)) else { return [] }
        let source = text as NSString
        let tokens = try! NSRegularExpression(pattern: #"\S+"#)
        var result: [ReferenceRegion.Line] = []
        for line in all.selectionsByLine() {
            for i in 0..<line.numberOfTextRanges(on: page) {
                let range = line.range(at: i, on: page)
                guard NSMaxRange(range) <= source.length else { continue }
                var pieces: [(range: NSRange, box: CGRect)] = []
                func finish() {
                    guard let first = pieces.first, let last = pieces.last else { return }
                    let box = pieces.reduce(CGRect.null) { $0.union($1.box) }
                    let unionRange = NSUnionRange(first.range, last.range)
                    result.append(.init(box: box, text: source.substring(with: unionRange)))
                    pieces.removeAll(keepingCapacity: true)
                }
                for token in tokens.matches(in: text, range: range) {
                    guard let box = page.selection(for: token.range)?.bounds(for: page), !box.isEmpty else { continue }
                    if let last = pieces.last {
                        let gap = box.minX - last.box.maxX
                        let tokenStr = source.substring(with: token.range)
                        let isTagToken = marginTagRegex.firstMatch(in: tokenStr, range: NSRange(location: 0, length: (tokenStr as NSString).length)) != nil
                        if gap > 1.4 * box.height || (isTagToken && gap > 0.35 * box.height) {
                            finish()
                        }
                    }
                    pieces.append((token.range, box))
                }
                finish()
            }
        }
        return result.sorted { $0.box.midY > $1.box.midY }
    }

    private static func detectHeadinglessReferences(
        regionPage: ReferenceRegion.Page,
        columns: [ClosedRange<CGFloat>],
        pageIndex: Int,
        endBounds: [Position]
    ) -> ReferencesRegion? {
        for (colIdx, col) in columns.enumerated() {
            let rows = ReferenceRegion.rows(regionPage, in: col)
            var matched: [(rowIndex: Int, num: Int, row: ReferenceRegion.Row)] = []
            for (idx, row) in rows.enumerated() {
                let ns = row.text as NSString
                if let m = bracketRefStartRegex.firstMatch(in: row.text, range: NSRange(location: 0, length: ns.length)),
                   let num = Int(ns.substring(with: m.range(at: 1))),
                   row.text.count >= 20 {
                    matched.append((idx, num, row))
                }
            }
            guard matched.count >= 3 else { continue }
            // Check consistent left margin and monotonic progression starting near 1
            for startIdx in 0...(matched.count - 3) {
                let first = matched[startIdx]
                guard (1...3).contains(first.num) else { continue }
                let anchorX = first.row.box.minX
                var seq = [first]
                for next in matched[(startIdx + 1)...] {
                    if abs(next.row.box.minX - anchorX) <= 10,
                       next.num > seq.last!.num,
                       next.num <= seq.last!.num + 3 {
                        seq.append(next)
                    }
                }
                if seq.count >= 3 {
                    let pos = Position(
                        pageIndex: pageIndex,
                        y: first.row.box.maxY + 2,
                        column: columns.count >= 2 ? colIdx : nil
                    )
                    let end = endBounds.first { pos < $0 }
                    return ReferencesRegion(start: pos, end: end, startMinX: anchorX > regionPage.box.midX + 12 ? anchorX : nil)
                }
            }
        }
        return nil
    }

    private static let marginTagRegex = try! NSRegularExpression(
        pattern: #"^\(\s*(\d+(?:[.\-–]\d+)*[a-z]?|[A-Z]\.?\d+(?:[.\-–]\d+)*)\s*\)$"#
    )
    private static let trailingMarginTagRegex = try! NSRegularExpression(
        pattern: #"(?:^|\s)\(\s*(\d+(?:[.\-–]\d+)*[a-z]?|[A-Z]\.?\d+(?:[.\-–]\d+)*)\s*\)$"#
    )
    private static let gluedTrailingMarginTagRegex = try! NSRegularExpression(
        pattern: #"\(\s*(\d+(?:[.\-–]\d+)*[a-z]?|[A-Z]\.?\d+(?:[.\-–]\d+)*)\s*\)$"#
    )
    private static let mathChars: CharacterSet = {
        var set = CharacterSet(charactersIn: "=+-−*×/÷<>≤≥≈∼~∈∉⊂⊆∑∏∫√^_{}[]|")
        set.insert(charactersIn: Unicode.Scalar(0x2200)!...Unicode.Scalar(0x22FF)!) // Math operators
        set.insert(charactersIn: Unicode.Scalar(0x0391)!...Unicode.Scalar(0x03C9)!) // Greek letters
        return set
    }()

    private static func extractEquations(
        regionPage: ReferenceRegion.Page,
        columns: [ClosedRange<CGFloat>],
        pageIndex: Int,
        pageBox: CGRect,
        isInReferences: (CGFloat, CGFloat) -> Bool,
        scopeAt: (CGFloat, CGFloat) -> ReferenceScope
    ) -> [IndexedAnchor] {
        var found: [IndexedAnchor] = []
        for (colIdx, col) in columns.enumerated() {
            // Widen the row-grouping slice so margin-placed equation tags `(N)` outside short running lines are still captured.
            let searchRange: ClosedRange<CGFloat>
            if columns.count <= 1 {
                searchRange = pageBox.minX...pageBox.maxX
            } else if colIdx == 0 {
                searchRange = pageBox.minX...min(pageBox.maxX, columns[1].lowerBound - 4)
            } else if colIdx == columns.count - 1 {
                searchRange = max(pageBox.minX, columns[colIdx - 1].upperBound + 4)...pageBox.maxX
            } else {
                searchRange = col
            }
            let rows = ReferenceRegion.rows(regionPage, in: searchRange)
            for (rowIndex, row) in rows.enumerated() {
                guard !isInReferences(row.box.midY, row.box.midX) else { continue }
                // Skip running headers / page numbers in margins
                if row.box.minY > pageBox.maxY - pageBox.height * 0.085 || row.box.maxY < pageBox.minY + pageBox.height * 0.075 {
                    continue
                }
                guard let tag = equationTag(in: row, column: col, rows: rows, rowIndex: rowIndex) else { continue }
                guard !isFourDigitYear(tag) else { continue }
                found.append(IndexedAnchor(
                    kind: .equation,
                    canonicalNumber: tag,
                    pageIndex: pageIndex,
                    box: row.box,
                    scope: scopeAt(row.box.midY, row.box.midX)
                ))
            }
        }
        return found
    }

    private static func equationTag(
        in row: ReferenceRegion.Row,
        column: ClosedRange<CGFloat>,
        rows: [ReferenceRegion.Row],
        rowIndex: Int
    ) -> String? {
        func exactTag(_ piece: ReferenceRegion.Line) -> String? {
            let t = piece.text.trimmingCharacters(in: .whitespaces)
            let ns = t as NSString
            guard let m = marginTagRegex.firstMatch(in: t, range: NSRange(location: 0, length: ns.length)) else { return nil }
            return normalizeNumber(ns.substring(with: m.range(at: 1)))
        }

        func isNonProseMath(_ text: String) -> Bool {
            if text.unicodeScalars.contains(where: { mathChars.contains($0) }) { return true }
            let words = text.split(separator: " ").filter { $0.count >= 3 && $0.allSatisfy(\.isLetter) }
            return words.count <= 4
        }

        let colWidth = max(1, column.upperBound - column.lowerBound)

        if row.pieces.count >= 2 {
            // Trailing tag piece
            if let last = row.pieces.last, let tag = exactTag(last) {
                let prev = row.pieces[row.pieces.count - 2]
                let gap = last.box.minX - prev.box.maxX
                let nearMargin = last.box.maxX > column.upperBound - 32
                let exprText = row.pieces.dropLast().map(\.text).joined(separator: " ")
                if (nearMargin && (gap >= 6 || isNonProseMath(exprText))) || (gap >= 24 && isNonProseMath(exprText)) {
                    return tag
                }
            }
            // Leading tag piece
            if let first = row.pieces.first, let tag = exactTag(first) {
                let next = row.pieces[1]
                let gap = next.box.minX - first.box.maxX
                let nearMargin = first.box.minX < column.lowerBound + 32
                let exprText = row.pieces.dropFirst().map(\.text).joined(separator: " ")
                if (nearMargin && (gap >= 6 || isNonProseMath(exprText))) || (gap >= 24 && isNonProseMath(exprText)) {
                    return tag
                }
            }
        } else if let only = row.pieces.first {
            // Case 1: Standalone margin tag `(N)` vertically centered beside a multi-line fraction / summation / align block.
            if let tag = exactTag(only) {
                let isRightMarginTag = only.box.maxX > column.upperBound - 36 && only.box.minX > column.lowerBound + colWidth * 0.55
                let isLeftMarginTag = only.box.minX < column.lowerBound + 32 && only.box.maxX < column.lowerBound + colWidth * 0.35
                if isRightMarginTag || isLeftMarginTag {
                    // Require adjacent non-prose/math/centered display lines within ±38pt vertically (not an isolated footnote or list marker).
                    let hasAdjacentEquationLine = [rowIndex - 1, rowIndex + 1].contains { neighborIdx in
                        guard rows.indices.contains(neighborIdx) else { return false }
                        let neighbor = rows[neighborIdx]
                        let vDist = abs(neighbor.box.midY - only.box.midY)
                        guard vDist <= 38 else { return false }
                        if isNonProseMath(neighbor.text) { return true }
                        // Centered / indented short formula piece (numerator/denominator/limit).
                        return neighbor.box.minX > column.lowerBound + 18 && neighbor.box.width < colWidth * 0.85
                    }
                    if hasAdjacentEquationLine {
                        return tag
                    }
                }
            }

            let t = only.text.trimmingCharacters(in: .whitespaces)
            let ns = t as NSString
            let nearMargin = only.box.maxX > column.upperBound - 32
            if let m = trailingMarginTagRegex.firstMatch(in: t, range: NSRange(location: 0, length: ns.length)) {
                let tag = normalizeNumber(ns.substring(with: m.range(at: 1)))
                let expr = ns.substring(to: m.range.location).trimmingCharacters(in: .whitespaces)
                if !expr.isEmpty, nearMargin, isNonProseMath(expr) {
                    return tag
                }
            } else if nearMargin,
                      let m = gluedTrailingMarginTagRegex.firstMatch(in: t, range: NSRange(location: 0, length: ns.length)) {
                // Tight 2-column equation where PDF text stream omitted whitespace before `(N)` (e.g. `... + b)(13)`).
                let tag = normalizeNumber(ns.substring(with: m.range(at: 1)))
                let expr = ns.substring(to: m.range.location).trimmingCharacters(in: .whitespaces)
                let hasExplicitMathOp = expr.unicodeScalars.contains(where: { mathChars.contains($0) })
                if !expr.isEmpty, hasExplicitMathOp, isNonProseMath(expr) {
                    return tag
                }
            }
        }
        return nil
    }

    private enum BibStyle {
        case bracket, number, unknown
    }

    private static let bibBracketRegex = try! NSRegularExpression(pattern: #"^\[(\d{1,4})\](?=\s|$)"#)
    private static let bibNumberRegex = try! NSRegularExpression(pattern: #"^(?:\((\d{1,4})\)|(\d{1,4})\.)(?=\s+\S)"#)

    private static func extractBibliographyEntries(
        regionPage: ReferenceRegion.Page,
        columns: [ClosedRange<CGFloat>],
        pageIndex: Int,
        isInReferences: (CGFloat, CGFloat) -> Bool
    ) -> [IndexedAnchor] {
        var rows: [(pageIndex: Int, colIndex: Int, row: ReferenceRegion.Row)] = []
        for (colIdx, colRows) in partitionedRows(regionPage: regionPage, columns: columns).enumerated() {
            for row in colRows {
                guard isInReferences(row.box.midY, row.box.midX) else { continue }
                rows.append((pageIndex, colIdx, row))
            }
        }
        return parseBibliographyRows(rows)
    }

    private static func parseBibliographyRows(
        _ rows: [(pageIndex: Int, colIndex: Int, row: ReferenceRegion.Row)]
    ) -> [IndexedAnchor] {
        var bracketCount = 0
        var numberCount = 0
        for item in rows {
            let text = item.row.text.trimmingCharacters(in: .whitespaces)
            let ns = text as NSString
            let range = NSRange(location: 0, length: ns.length)
            if bibBracketRegex.firstMatch(in: text, range: range) != nil {
                bracketCount += 1
            } else if let m = bibNumberRegex.firstMatch(in: text, range: range) {
                let g = m.range(at: 1).location != NSNotFound ? m.range(at: 1) : m.range(at: 2)
                let numStr = ns.substring(with: g)
                if !isFourDigitYear(numStr) {
                    numberCount += 1
                }
            }
        }

        let style: BibStyle
        if bracketCount >= 1 && bracketCount >= numberCount {
            style = .bracket
        } else if numberCount >= 2 {
            style = .number
        } else if bracketCount > 0 {
            style = .bracket
        } else {
            style = .unknown
        }
        guard style != .unknown else { return [] }

        // Group by (pageIndex, colIndex) to compute per-column left-margin anchor
        var byColumn: [String: [(row: ReferenceRegion.Row, label: String, num: Int)]] = [:]
        var columnOrder: [String] = []
        for item in rows {
            let text = item.row.text.trimmingCharacters(in: .whitespaces)
            let ns = text as NSString
            let range = NSRange(location: 0, length: ns.length)
            let colKey = "\(item.pageIndex):\(item.colIndex)"
            var label: String?
            if style == .bracket {
                if let m = bibBracketRegex.firstMatch(in: text, range: range) {
                    label = ns.substring(with: m.range(at: 1))
                }
            } else {
                if let m = bibNumberRegex.firstMatch(in: text, range: range) {
                    let g = m.range(at: 1).location != NSNotFound ? m.range(at: 1) : m.range(at: 2)
                    let s = ns.substring(with: g)
                    if !isFourDigitYear(s) { label = s }
                }
            }
            guard let label, let num = Int(label), num >= 1 else { continue }
            if byColumn[colKey] == nil { columnOrder.append(colKey) }
            byColumn[colKey, default: []].append((item.row, label, num))
        }

        var result: [IndexedAnchor] = []
        var expectedNext = 1
        var sawFirstNumbered = false

        for colKey in columnOrder {
            guard let candidates = byColumn[colKey], !candidates.isEmpty else { continue }
            let pageIndex = Int(colKey.split(separator: ":")[0]) ?? 0

            // Per-column anchor: cluster around minimum minX (wrapped lines indent to the right)
            let xs = candidates.map(\.row.box.minX).sorted()
            let anchorX: CGFloat = {
                // Find the smallest cluster with at least 2 items, or overall median if few
                if style == .bracket {
                    // Use median of bracketed entry minXs, as wrapped lines do not start with [N]
                    return xs[xs.count / 2]
                }
                for x in xs {
                    let countNear = xs.filter { abs($0 - x) <= 10 }.count
                    if countNear >= 2 || xs.count <= 2 { return x }
                }
                return xs[0]
            }()

            for candidate in candidates {
                guard abs(candidate.row.box.minX - anchorX) <= 10 else { continue }
                if style == .number {
                    guard !isFourDigitYear(candidate.label) else { continue }
                    if !sawFirstNumbered {
                        if candidate.num <= 3 {
                            sawFirstNumbered = true
                            expectedNext = candidate.num + 1
                        } else {
                            continue
                        }
                    } else {
                        if candidate.num == expectedNext || (candidate.num > expectedNext && candidate.num <= expectedNext + 2) {
                            expectedNext = candidate.num + 1
                        } else if abs(candidate.num - expectedNext) <= 1 {
                            expectedNext = max(expectedNext, candidate.num + 1)
                        } else {
                            continue
                        }
                    }
                }
                result.append(IndexedAnchor(
                    kind: .citation,
                    canonicalNumber: candidate.label,
                    pageIndex: pageIndex,
                    box: candidate.row.box,
                    scope: .mainBody
                ))
            }
        }
        return result
    }
}
