import AppKit
import PDFKit

struct WeakAnnotation: @unchecked Sendable, Hashable {
    weak var annotation: PDFAnnotation?
    private let id: ObjectIdentifier?

    init(_ annotation: PDFAnnotation?) {
        self.annotation = annotation
        self.id = annotation.map(ObjectIdentifier.init)
    }

    static func == (lhs: WeakAnnotation, rhs: WeakAnnotation) -> Bool {
        guard let l = lhs.annotation, let r = rhs.annotation else { return false }
        return l === r
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

/// Identifies a reference source in the document without relying solely on `PDFAnnotation` identity.
enum ReferenceSpot: Hashable, Sendable {
    case link(WeakAnnotation)
    case number(pageIndex: Int, bounds: CGRect, kind: ReferenceKind, number: String, subIndex: Int)

    static func == (lhs: ReferenceSpot, rhs: ReferenceSpot) -> Bool {
        switch (lhs, rhs) {
        case let (.link(a), .link(b)):
            return a == b
        case let (.number(p1, b1, k1, n1, s1), .number(p2, b2, k2, n2, s2)):
            return p1 == p2 && b1 == b2 && k1 == k2 && n1 == n2 && s1 == s2
        default:
            return false
        }
    }

    func hash(into hasher: inout Hasher) {
        switch self {
        case let .link(w):
            hasher.combine(0)
            hasher.combine(w)
        case let .number(pageIndex, bounds, kind, number, subIndex):
            hasher.combine(1)
            hasher.combine(pageIndex)
            hasher.combine(bounds.origin.x)
            hasher.combine(bounds.origin.y)
            hasher.combine(bounds.size.width)
            hasher.combine(bounds.size.height)
            hasher.combine(kind)
            hasher.combine(number)
            hasher.combine(subIndex)
        }
    }
}

/// A link inside the document (or a matched body-text reference) and what is known about it before its page is read.
struct ReferenceTarget {
    let link: PDFAnnotation?
    let kind: ReferenceKind
    /// The number the link shows, such as `4` of “Fig. 4”.
    let number: String?
    /// What it is called in the text, such as “Theorem 2”.
    let words: String
    let page: PDFPage
    let x: CGFloat?
    let y: CGFloat?
    /// The place's name in the file.
    let name: String?
    let sourcePage: PDFPage
    let sourceBounds: CGRect
    let spot: ReferenceSpot

    var isByNumber: Bool { link == nil }

    @MainActor
    func leadsWhere(_ other: ReferenceTarget) -> Bool {
        guard page === other.page, kind == other.kind else { return false }
        if kind == .citation && number != other.number { return false }
        if let x, let y, let ox = other.x, let oy = other.y {
            return abs(x - ox) < 2 && abs(y - oy) < 2
        }
        if let number, let otherNumber = other.number {
            return ReferenceIndex.normalizeKey(number) == ReferenceIndex.normalizeKey(otherNumber)
        }
        return x == other.x && y == other.y
    }
}

struct ReferenceSteppedEntry {
    let target: ReferenceTarget
    let frame: CGRect
    let cluster: [ReferenceTarget]
    let clusterIndex: Int
}

/// What a preview shows.
struct ReferenceReading {
    let target: ReferenceTarget
    let title: String
    let pieces: [ReferenceRegion.Piece]
    /// The words in it, for VoiceOver.
    let text: String
    let pageIndex: Int
    /// The whole page, turned the way the file shows it.
    var isTurned = false

    var isByNumber: Bool { target.isByNumber }

    /// Its size on the page. Pieces stand one above the other.
    var size: CGSize {
        let sizes = pieces.map { isTurned && target.page.rotation % 180 != 0 ? CGSize(width: $0.rect.height, height: $0.rect.width) : $0.rect.size }
        return CGSize(width: sizes.map(\.width).max() ?? 0,
                      height: sizes.reduce(0) { $0 + $1.height } + CGFloat(max(0, sizes.count - 1)) * Self.gap)
    }

    /// A picture may be shown smaller to be seen whole; words may not.
    var shrinks: Bool { isTurned || [.figure, .table, .algorithm].contains(target.kind) }

    static let gap: CGFloat = 4
}

private final class IndexCancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }
}

/// Finds the links on a page and what they lead to, plus linkless number-based references.
@MainActor
final class ReferenceFinder {
    private unowned let reader: Reader
    private weak var document: PDFDocument?
    private var drawing: ReferenceDrawing?
    private var names: [Int: [(rect: CGRect, name: String)]] = [:]
    private var pages: [Int: ReferenceRegion.Page] = [:]
    private var inks: [Int: InkMap] = [:]

    var indexStartDelay: Duration = .milliseconds(600)
    var onIndexUpdated: (() -> Void)?
    private(set) var isIndexReady = false
    private var index: ReferenceIndex = .empty
    private var indexGeneration: UInt64 = 0
    private var indexTask: Task<Void, Never>?
    private var indexCancelFlag: IndexCancelFlag?
    private var indexWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var mentionCache: [Int: [ReferenceMention]] = [:]
    private var pendingOCRPages: [Int: PDFPage] = [:]

    private static let indexQueue = DispatchQueue(label: "DDReader.referenceIndex", qos: .utility)

    init(_ reader: Reader) {
        self.reader = reader
    }

    func reset() {
        indexGeneration &+= 1
        indexCancelFlag?.cancel()
        indexCancelFlag = nil
        indexTask?.cancel()
        indexTask = nil
        isIndexReady = false
        index = .empty
        mentionCache = [:]
        pendingOCRPages = [:]
        let waiters = indexWaiters
        indexWaiters = [:]
        for cont in waiters.values { cont.resume() }

        document = nil
        drawing = nil
        names = [:]
        pages = [:]
        inks = [:]
    }

    /// The caches belong to one document.
    private func current() -> PDFDocument? {
        guard let now = reader.view.document else { return nil }
        if now !== document {
            reset()
            document = now
        }
        return now
    }

    // MARK: Background Index

    func scheduleIndexingIfNeeded() {
        guard let doc = current() else { return }
        if isIndexReady || indexTask != nil { return }

        indexGeneration &+= 1
        let gen = indexGeneration
        let delay = indexStartDelay
        let flag = IndexCancelFlag()
        indexCancelFlag = flag
        let expectedCount = doc.pageCount

        indexTask = Task { [weak self] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
            }
            guard !Task.isCancelled, let self, self.indexGeneration == gen, self.reader.view.document === doc else {
                flag.cancel()
                self?.finishCancelledIndex(gen: gen)
                return
            }

            let url = self.reader.currentURL
            let protection = self.reader.protection

            var built: ReferenceIndex?
            if let url {
                built = await withCheckedContinuation { continuation in
                    Self.indexQueue.async {
                        let result: ReferenceIndex? = autoreleasepool {
                            guard !flag.isCancelled else { return nil }
                            guard let copy = PDFProtection.document(at: url, protection),
                                  copy.pageCount == expectedCount else { return nil }
                            return ReferenceIndex.build(document: copy, isCancelled: { flag.isCancelled })
                        }
                        continuation.resume(returning: result)
                    }
                }
            }

            guard !Task.isCancelled, self.indexGeneration == gen, self.reader.view.document === doc else {
                flag.cancel()
                self.finishCancelledIndex(gen: gen)
                return
            }

            var finalIndex: ReferenceIndex
            if let built {
                finalIndex = built
            } else {
                finalIndex = await ReferenceIndex.buildOnMainActor(
                    document: doc,
                    isCancelled: { [weak self] in
                        Task.isCancelled || self?.indexGeneration != gen || self?.reader.view.document !== doc
                    }
                )
            }

            guard !Task.isCancelled, self.indexGeneration == gen, self.reader.view.document === doc else {
                self.finishCancelledIndex(gen: gen)
                return
            }

            // Only touch pages that actually received OCR text instead of faulting all N pages on @MainActor.
            let ocrIndices = Set(self.pendingOCRPages.keys).union(self.reader.scans.recognizedPageIndices)
            for pageIndex in ocrIndices.sorted() where pageIndex >= 0 && pageIndex < doc.pageCount {
                if let ocrPage = self.pendingOCRPages[pageIndex], ocrPage.document === doc {
                    finalIndex.updatePage(ocrPage, at: pageIndex, document: doc)
                } else if let livePage = doc.page(at: pageIndex), self.reader.scans.isRecognized(livePage) {
                    finalIndex.updatePage(livePage, at: pageIndex, document: doc)
                }
            }
            self.pendingOCRPages.removeAll()
            self.index = finalIndex
            self.isIndexReady = true
            self.mentionCache.removeAll()
            self.indexTask = nil
            self.indexCancelFlag = nil
            let waiters = self.indexWaiters
            self.indexWaiters = [:]
            for cont in waiters.values { cont.resume() }
        }
    }

    private func finishCancelledIndex(gen: UInt64) {
        guard indexGeneration == gen else { return }
        indexTask = nil
        indexCancelFlag = nil
        let waiters = indexWaiters
        indexWaiters = [:]
        for cont in waiters.values { cont.resume() }
    }

    func ensureIndexed() async {
        guard current() != nil else { return }
        if isIndexReady { return }
        scheduleIndexingIfNeeded()
        if isIndexReady { return }
        let waiterID = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if isIndexReady || indexTask == nil {
                    continuation.resume()
                } else {
                    indexWaiters[waiterID] = continuation
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, let cont = self.indexWaiters.removeValue(forKey: waiterID) else { return }
                cont.resume()
            }
        }
    }

    func waitUntilIndexed() async {
        await ensureIndexed()
    }

    func textArrived(on page: PDFPage, at index: Int) {
        guard let doc = current(), page.document === doc else { return }
        pages[index] = nil
        inks[index] = nil
        mentionCache[index] = nil
        if isIndexReady {
            self.index.updatePage(page, at: index, document: doc)
            onIndexUpdated?()
        } else {
            pendingOCRPages[index] = page
        }
    }

    // MARK: Links & Mentions

    /// The same links a click follows inside the file.
    static func isInternal(_ annotation: PDFAnnotation) -> Bool {
        (annotation.type == "Link" || annotation.type == PDFAnnotationSubtype.link.rawValue)
            && (annotation.action is PDFActionGoTo || annotation.action == nil && annotation.url == nil)
    }

    /// `point` is in the page view's coordinates.
    func link(at point: CGPoint) -> PDFAnnotation? {
        let view = reader.view
        guard view.document != nil, view.bounds.contains(point), let page = view.page(for: point, nearest: false) else { return nil }
        let local = view.convert(point, to: page)
        return page.annotations.last { Self.isInternal($0) && $0.bounds.insetBy(dx: -1, dy: -1).contains(local) }
    }

    /// Linkless body-text mention under `point` (in page view coordinates).
    /// Callers must check `link(at:)` first so internal link annotations always take priority.
    func linklessMention(at point: CGPoint) -> ReferenceMention? {
        let view = reader.view
        guard let doc = current(), view.bounds.contains(point),
              let page = view.page(for: point, nearest: false) else { return nil }
        let pageIndex = doc.index(for: page)
        guard pageIndex != NSNotFound else { return nil }
        let local = view.convert(point, to: page)
        let internalBoxes = page.annotations.filter(Self.isInternal).map { $0.bounds.insetBy(dx: -1, dy: -1) }
        return mentions(on: page, at: pageIndex).first { mention in
            mention.bounds.insetBy(dx: -2, dy: -2).contains(local)
                && !internalBoxes.contains(where: { $0.intersects(mention.bounds) })
        }
    }

    private func mentions(on page: PDFPage, at pageIndex: Int) -> [ReferenceMention] {
        if let cached = mentionCache[pageIndex] { return cached }
        guard page.rotation % 360 == 0, reader.hasTextLayer(page) else { return [] }
        let parsed = ReferenceMentionParser.parse(
            page: page,
            pageIndex: pageIndex,
            isInReferences: isIndexReady ? { [index] p, y, x in index.isInReferences(pageIndex: p, y: y, x: x) } : nil,
            maxCitationNumber: isIndexReady ? max(999, index.maxCitationNumber) : 999
        )
        if mentionCache.count >= 12 { mentionCache.removeAll() }
        mentionCache[pageIndex] = parsed
        return parsed
    }

    func resolveTargets(for mention: ReferenceMention) -> [ReferenceTarget] {
        guard let doc = current(), isIndexReady, let sourcePage = doc.page(at: mention.pageIndex) else { return [] }
        var resolved: [ReferenceTarget] = []
        for num in mention.numbers {
            guard case let .unique(anchor) = index.lookup(
                kind: mention.kind,
                number: num,
                atPage: mention.pageIndex,
                y: mention.bounds.midY,
                x: mention.bounds.midX
            ),
                  let targetPage = doc.page(at: anchor.pageIndex) else { continue }
            let subIndex = resolved.count
            resolved.append(ReferenceTarget(
                link: nil,
                kind: mention.kind,
                number: anchor.canonicalNumber,
                words: mention.words,
                page: targetPage,
                x: anchor.point.x,
                y: anchor.point.y,
                name: nil,
                sourcePage: sourcePage,
                sourceBounds: mention.bounds,
                spot: .number(
                    pageIndex: mention.pageIndex,
                    bounds: mention.bounds,
                    kind: mention.kind,
                    number: anchor.canonicalNumber,
                    subIndex: subIndex
                )
            ))
        }
        return resolved
    }

    func visibleMentions(in area: CGRect) -> [ReferenceMention] {
        let view = reader.view
        guard let doc = current() else { return [] }
        return view.visiblePages.sorted { doc.index(for: $0) < doc.index(for: $1) }.flatMap { page -> [ReferenceMention] in
            let pageIndex = doc.index(for: page)
            let internalBoxes = page.annotations.filter(Self.isInternal).map { $0.bounds.insetBy(dx: -1, dy: -1) }
            return mentions(on: page, at: pageIndex).filter { mention in
                guard !internalBoxes.contains(where: { $0.intersects(mention.bounds) }) else { return false }
                let frame = view.convert(mention.bounds, from: page)
                return area.contains(CGPoint(x: frame.midX, y: frame.midY))
            }
        }
    }

    func visibleLinkedTargets(in area: CGRect) -> [(target: ReferenceTarget, frame: CGRect)] {
        let view = reader.view
        guard let document = current() else { return [] }
        return view.visiblePages.sorted { document.index(for: $0) < document.index(for: $1) }.flatMap { page in
            page.annotations.compactMap { link in
                guard Self.isInternal(link) else { return nil }
                let frame = view.convert(link.bounds, from: page)
                guard area.contains(CGPoint(x: frame.midX, y: frame.midY)), let target = target(of: link) else { return nil }
                return (target, frame)
            }
        }
    }

    /// Targets on screen in visual reading order (left column top-to-bottom, then right column top-to-bottom).
    /// Linked annotations take priority over linkless hits; multi-number clusters expand into sequential entries.
    func visibleSteppedTargets(in area: CGRect) -> [ReferenceSteppedEntry] {
        let view = reader.view
        guard let document = current() else { return [] }
        var out: [ReferenceSteppedEntry] = []

        for page in view.visiblePages.sorted(by: { document.index(for: $0) < document.index(for: $1) }) {
            let pageIndex = document.index(for: page)
            let internalAnnots = page.annotations.filter(Self.isInternal)

            struct PageCandidate {
                let bounds: CGRect
                let subIndex: Int
                let fileOrder: Int
                let entry: ReferenceSteppedEntry
            }

            var candidates: [PageCandidate] = []
            for (annOrder, link) in internalAnnots.enumerated() {
                let frame = view.convert(link.bounds, from: page)
                guard area.contains(CGPoint(x: frame.midX, y: frame.midY)), let target = target(of: link) else { continue }
                candidates.append(PageCandidate(
                    bounds: link.bounds,
                    subIndex: 0,
                    fileOrder: annOrder,
                    entry: ReferenceSteppedEntry(target: target, frame: frame, cluster: [target], clusterIndex: 0)
                ))
            }

            if isIndexReady {
                let internalBoxes = internalAnnots.map { $0.bounds.insetBy(dx: -1, dy: -1) }
                for mention in mentions(on: page, at: pageIndex) {
                    guard !internalBoxes.contains(where: { $0.intersects(mention.bounds) }) else { continue }
                    let frame = view.convert(mention.bounds, from: page)
                    guard area.contains(CGPoint(x: frame.midX, y: frame.midY)) else { continue }
                    let cluster = resolveTargets(for: mention)
                    guard !cluster.isEmpty else { continue }
                    for (idx, target) in cluster.enumerated() {
                        candidates.append(PageCandidate(
                            bounds: mention.bounds,
                            subIndex: idx,
                            fileOrder: internalAnnots.count + candidates.count,
                            entry: ReferenceSteppedEntry(target: target, frame: frame, cluster: cluster, clusterIndex: idx)
                        ))
                    }
                }
            }

            guard !candidates.isEmpty else { continue }
            let columns = self.page(pageIndex).map(ReferenceRegion.columns(of:)) ?? []
            func columnBucket(for rect: CGRect) -> Int {
                guard columns.count > 1 else { return 0 }
                // Full-width / left-column items come before right-column items.
                if rect.minX < columns[0].upperBound - 12 && rect.maxX > columns[1].lowerBound + 12 {
                    return 0
                }
                if rect.minX >= columns[1].lowerBound - 12 && rect.midX > columns[0].upperBound + 12 {
                    return 1
                }
                return 0
            }

            candidates.sort { a, b in
                let colA = columnBucket(for: a.bounds), colB = columnBucket(for: b.bounds)
                if colA != colB { return colA < colB }
                let sameRow = abs(a.bounds.midY - b.bounds.midY) <= max(2, min(a.bounds.height, b.bounds.height) * 0.5)
                if !sameRow {
                    return a.bounds.midY > b.bounds.midY
                }
                if abs(a.bounds.minX - b.bounds.minX) > 2 {
                    return a.bounds.minX < b.bounds.minX
                }
                if a.subIndex != b.subIndex {
                    return a.subIndex < b.subIndex
                }
                return a.fileOrder < b.fileOrder
            }

            out.append(contentsOf: candidates.map(\.entry))
        }
        return out
    }

    /// Links and linkless references on screen that have something to show. `frame` is in the page view's coordinates.
    func visibleTargets(in area: CGRect) -> [(target: ReferenceTarget, frame: CGRect)] {
        visibleSteppedTargets(in: area).map { ($0.target, $0.frame) }
    }

    /// Nil when the link only leads somewhere to go on reading, such as a section, or nowhere.
    func target(of link: PDFAnnotation) -> ReferenceTarget? {
        guard let document = current(), let page = link.page, page.document === document,
              let destination = link.destination ?? (link.action as? PDFActionGoTo)?.destination,
              let there = destination.page, there.document === document else { return nil }
        let name = name(of: link, on: page, at: document.index(for: page))
        if let name, ReferenceKind.isPlace(destination: name) { return nil }

        let box = link.bounds
        func words(in rect: CGRect) -> String {
            guard rect.width > 0, rect.height > 0 else { return "" }
            return (page.selection(for: rect)?.string ?? "").components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }.joined(separator: " ")
        }
        let shown = words(in: box.insetBy(dx: min(1.5, box.width / 4), dy: box.height / 4))
        let start = max(page.bounds(for: .cropBox).minX, box.minX - 110)
        let before = words(in: CGRect(x: start, y: box.midY - box.height * 0.2, width: box.minX + 0.5 - start, height: box.height * 0.4))
        guard let kind = name.flatMap(ReferenceKind.init(destination:)) ?? ReferenceKind(link: shown, before: before) else { return nil }

        // “Theorem” often stands before the link, which covers the number alone.
        var whole = shown
        if shown.first?.isLetter != true, let last = before.split(separator: " ").last, last.first?.isUppercase == true {
            whole = "\(last) \(shown)"
        }
        func known(_ value: CGFloat) -> CGFloat? { value == kPDFDestinationUnspecifiedValue || !value.isFinite ? nil : value }
        var x = known(destination.point.x), y = known(destination.point.y)
        // Some files write 0 0 for “somewhere on this page”.
        if x == 0, y == 0 { (x, y) = (nil, nil) }
        return ReferenceTarget(
            link: link,
            kind: kind,
            number: ReferenceKind.number(in: shown),
            words: whole,
            page: there,
            x: x,
            y: y,
            name: name,
            sourcePage: page,
            sourceBounds: box,
            spot: .link(WeakAnnotation(link))
        )
    }

    /// PDFKit hands out the place a link leads to, but not its name. The file has it.
    private func name(of link: PDFAnnotation, on page: PDFPage, at index: Int) -> String? {
        if names[index] == nil { names[index] = page.pageRef.map { Self.names(on: $0) } ?? [] }
        let box = link.bounds
        return names[index]?.first {
            abs($0.rect.minX - box.minX) < 0.6 && abs($0.rect.minY - box.minY) < 0.6
                && abs($0.rect.maxX - box.maxX) < 0.6 && abs($0.rect.maxY - box.maxY) < 0.6
        }?.name
    }

    private nonisolated static func names(on page: CGPDFPage) -> [(rect: CGRect, name: String)] {
        var list: CGPDFArrayRef?
        guard let dictionary = page.dictionary, CGPDFDictionaryGetArray(dictionary, "Annots", &list), let list else { return [] }
        func text(_ key: String, in dictionary: CGPDFDictionaryRef) -> String? {
            var string: CGPDFStringRef?
            if CGPDFDictionaryGetString(dictionary, key, &string), let string { return CGPDFStringCopyTextString(string) as String? }
            var name: UnsafePointer<CChar>?
            if CGPDFDictionaryGetName(dictionary, key, &name), let name { return String(cString: name) }
            return nil
        }
        return (0..<CGPDFArrayGetCount(list)).compactMap { index in
            var entry: CGPDFDictionaryRef?, corners: CGPDFArrayRef?, action: CGPDFDictionaryRef?
            guard CGPDFArrayGetDictionary(list, index, &entry), let entry,
                  CGPDFDictionaryGetArray(entry, "Rect", &corners), let corners, CGPDFArrayGetCount(corners) == 4 else { return nil }
            let numbers = (0..<4).map { corner in
                var number: CGPDFReal = 0
                CGPDFArrayGetNumber(corners, corner, &number)
                return number
            }
            var name = text("Dest", in: entry)
            if name == nil, CGPDFDictionaryGetDictionary(entry, "A", &action), let action { name = text("D", in: action) }
            guard let name else { return nil }
            return (CGRect(x: min(numbers[0], numbers[2]), y: min(numbers[1], numbers[3]),
                           width: abs(numbers[2] - numbers[0]), height: abs(numbers[3] - numbers[1])), name)
        }
    }

    // MARK: What is there

    private func page(_ index: Int) -> ReferenceRegion.Page? {
        if let known = pages[index] { return known }
        guard let page = document?.page(at: index), page.rotation % 360 == 0, reader.hasTextLayer(page) else { return nil }
        let text = (page.string ?? "") as NSString
        let lines = ColumnSelection.readLines(page).compactMap { line -> ReferenceRegion.Line? in
            guard let first = line.words.first?.range, let last = line.words.last?.range else { return nil }
            return .init(box: line.box, text: text.substring(with: NSUnionRange(first, last)))
        }
        if pages.count > 12 { pages = [:] }
        let found = ReferenceRegion.Page(box: page.bounds(for: .cropBox), lines: lines)
        pages[index] = found
        return found
    }

    /// The file once more, only for drawing: it is drawn away from the main thread, and without the
    /// marks this app puts on the pages.
    private func openDrawing() -> ReferenceDrawing? {
        if let drawing { return drawing }
        guard let document = current(), let url = reader.currentURL,
              let copy = PDFProtection.document(at: url, reader.protection), copy.pageCount == document.pageCount,
              let file = copy.documentRef, file.isUnlocked else { return nil }
        drawing = ReferenceDrawing(file)
        return drawing
    }

    func reading(of target: ReferenceTarget) async -> ReferenceReading? {
        guard let document = current(), let drawing = openDrawing() else { return nil }
        let index = document.index(for: target.page)
        guard index != NSNotFound, index < document.pageCount else { return nil }
        // Lines on a turned page run up its side: the whole page is shown.
        if target.page.rotation % 360 != 0 {
            let whole = ReferenceRegion.Piece(pageIndex: index, rect: target.page.bounds(for: .cropBox))
            var turned = reading(target, .init(pieces: [whole], label: nil), at: index)
            turned.isTurned = true
            return turned
        }
        var blank: Set<Int> = []
        // Usually one page has to be drawn, and the next one when an entry goes on there.
        for _ in 0..<4 {
            var missing: Int?
            let found = ReferenceRegion(
                pageIndex: index, x: target.x, y: target.y, kind: target.kind, number: target.number,
                isPart: target.name?.lowercased().hasPrefix("sub") == true,
                isTop: target.name?.lowercased().contains(".caption.") == true,
                page: { self.page($0) },
                ink: { page in
                    if let ink = self.inks[page] { return ink }
                    if !blank.contains(page) { missing = missing ?? page }
                    return nil
                }).find()
            guard let page = missing else { return found.map { reading(target, $0, at: index) } }
            let ink = await drawing.ink(ofPage: page)
            guard self.document === document, !Task.isCancelled else { return nil }
            if inks.count > 6 { inks = [:] }
            if let ink { inks[page] = ink } else { blank.insert(page) }
        }
        return nil
    }

    private func reading(_ target: ReferenceTarget, _ found: ReferenceRegion.Found, at index: Int) -> ReferenceReading {
        let text = found.pieces.map { piece in
            (pages[piece.pageIndex]?.lines ?? []).filter { piece.rect.contains(CGPoint(x: $0.box.midX, y: $0.box.midY)) }
                .map(\.text).joined(separator: " ")
        }.joined(separator: " ")
        return ReferenceReading(target: target, title: Self.title(target, label: found.label), pieces: found.pieces,
                                text: text, pageIndex: found.pieces.first?.pageIndex ?? index)
    }

    static func title(_ target: ReferenceTarget, label: String?) -> String {
        let number = (label ?? target.number)?.trimmingCharacters(in: CharacterSet(charactersIn: "[]() ."))
        guard let number, !number.isEmpty else {
            switch target.kind {
            case .figure: return tr("图", "引用")
            case .table: return tr("表", "引用")
            case .algorithm: return tr("算法", "引用")
            case .equation: return tr("公式", "引用")
            case .citation: return tr("参考文献", "引用")
            case .footnote: return tr("脚注", "引用")
            case .passage: return target.words.isEmpty ? tr("引用的段落") : target.words
            }
        }
        switch target.kind {
        case .figure: return tr("图 \(number)", "引用")
        case .table: return tr("表 \(number)", "引用")
        case .algorithm: return tr("算法 \(number)", "引用")
        case .equation: return tr("公式 (\(number))", "引用")
        // “Devlin et al., 2018”: the year is no number in the list.
        case .citation: return number.count > 12 || number.range(of: #"^(1[6-9]|20)\d\d[a-z]?$"#, options: .regularExpression) != nil ? tr("参考文献", "引用") : tr("参考文献 [\(number)]", "引用")
        case .footnote: return tr("脚注 \(number)", "引用")
        case .passage: return target.words.isEmpty ? tr("引用的段落") : target.words
        }
    }

    /// The pieces as pictures, `scale` pixels for a point of the page.
    func pictures(of reading: ReferenceReading, scale: CGFloat) async -> [ReferencePicture]? {
        guard let drawing = openDrawing() else { return nil }
        var pictures: [ReferencePicture] = []
        for piece in reading.pieces {
            guard let picture = await drawing.picture(ofPage: piece.pageIndex, rect: piece.rect, scale: scale) else { return nil }
            pictures.append(picture)
        }
        return pictures
    }
}

struct ReferencePicture: @unchecked Sendable {
    let image: CGImage
    /// On the page, in points.
    let size: CGSize
}

/// Draws parts of a file. Only its own queue touches the file, so a page full of vector graphics
/// never holds up the window.
final class ReferenceDrawing: @unchecked Sendable {
    private let document: CGPDFDocument
    private let queue = DispatchQueue(label: "DDReader.references", qos: .userInitiated)

    init(_ document: CGPDFDocument) {
        self.document = document
    }

    private func work<T: Sendable>(_ body: @escaping @Sendable (CGPDFDocument) -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: body(self.document)) }
        }
    }

    /// The page in shades of gray, one dot for each point.
    private static func gray(_ index: Int, of document: CGPDFDocument) -> (box: CGRect, width: Int, height: Int, dots: [UInt8])? {
        guard let page = document.page(at: index + 1) else { return nil }
        let box = page.getBoxRect(.cropBox)
        let width = Int(box.width.rounded(.up)), height = Int(box.height.rounded(.up))
        guard width > 0, height > 0, width <= 6000, height <= 6000 else { return nil }
        var dots = [UInt8](repeating: 255, count: width * height)
        let drawn = dots.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .low
            context.scaleBy(x: CGFloat(width) / box.width, y: CGFloat(height) / box.height)
            context.translateBy(x: -box.minX, y: -box.minY)
            context.drawPDFPage(page)
            return true
        }
        return drawn ? (box, width, height, dots) : nil
    }

    /// Where the page is dark.
    func ink(ofPage index: Int) async -> InkMap? {
        await work { document in
            Self.gray(index, of: document).map { InkMap(box: $0.box, width: $0.width, height: $0.height, gray: $0.dots) }
        }
    }

    /// Lines of print on a scan that `read`, the boxes of its recognized lines, leaves out.
    func unreadLines(ofPage index: Int, read: [CGRect]) async -> Int? {
        await work { document in
            Self.gray(index, of: document)
                .flatMap { ScanCoverage(box: $0.box, width: $0.width, height: $0.height, gray: $0.dots) }?
                .missed(lines: read)
        }
    }

    func picture(ofPage index: Int, rect: CGRect, scale: CGFloat) async -> ReferencePicture? {
        await work { document in
            guard let page = document.page(at: index + 1), rect.width > 0, rect.height > 0 else { return nil }
            let box = page.getBoxRect(.cropBox)
            let sideways = page.rotationAngle % 180 != 0
            let size = sideways ? CGSize(width: rect.height, height: rect.width) : rect.size
            let scale = min(scale, 4000 / max(size.width, size.height))
            let width = Int((size.width * scale).rounded(.up)), height = Int((size.height * scale).rounded(.up))
            guard width > 0, height > 0,
                  let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.interpolationQuality = .high
            context.scaleBy(x: scale, y: scale)
            if page.rotationAngle % 360 != 0 {
                context.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size),
                                                             rotate: 0, preserveAspectRatio: true))
            } else {
                context.translateBy(x: -rect.minX, y: -rect.minY)
            }
            // What the file hides outside the page stays hidden.
            context.clip(to: box)
            context.drawPDFPage(page)
            return context.makeImage().map { ReferencePicture(image: $0, size: size) }
        }
    }
}
