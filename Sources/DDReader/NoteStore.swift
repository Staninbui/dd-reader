import AppKit
import CryptoKit
import PDFKit

struct CodableRect: Codable, Equatable, Sendable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double

    init(_ rect: CGRect) {
        self.x = Double(rect.origin.x)
        self.y = Double(rect.origin.y)
        self.width = Double(rect.size.width)
        self.height = Double(rect.size.height)
    }

    var cgRect: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }
}

struct CodableRange: Codable, Equatable, Sendable {
    let location: Int
    let length: Int

    init(_ range: NSRange) {
        self.location = range.location
        self.length = range.length
    }

    var nsRange: NSRange {
        NSRange(location: location, length: length)
    }
}

struct PageRegion: Codable, Equatable, Sendable {
    let pageIndex: Int
    let printedPageLabel: String?
    let lineRects: [CodableRect]
    let lineRanges: [CodableRange]
}

struct SelectionSnapshot: Codable, Equatable, Sendable {
    let pageIndex: Int
    let printedPageLabel: String?
    let chapterTitle: String?
    let rawQuote: String
    let normalizedQuote: String
    let prefix: String
    let suffix: String
    let lineRects: [CodableRect]
    let lineRanges: [CodableRange]
    let columnFractionX: Double
    let columnSide: String?
    let pageRegions: [PageRegion]?
    /// True when the quote was recognized on a scanned page, so it can be misread. Nil for text in the file.
    let recognized: Bool?

    init(pageIndex: Int, printedPageLabel: String?, chapterTitle: String?,
         rawQuote: String, normalizedQuote: String, prefix: String, suffix: String,
         lineRects: [CodableRect], lineRanges: [CodableRange],
         columnFractionX: Double, columnSide: String?,
         pageRegions: [PageRegion]? = nil, recognized: Bool? = nil) {
        self.pageIndex = pageIndex
        self.printedPageLabel = printedPageLabel
        self.chapterTitle = chapterTitle
        self.rawQuote = rawQuote
        self.normalizedQuote = normalizedQuote
        self.prefix = prefix
        self.suffix = suffix
        self.lineRects = lineRects
        self.lineRanges = lineRanges
        self.columnFractionX = columnFractionX
        self.columnSide = columnSide
        self.pageRegions = pageRegions
        self.recognized = recognized
    }

    var isRecognized: Bool { recognized == true }

    var allPageRegions: [PageRegion] {
        if let pageRegions, !pageRegions.isEmpty { return pageRegions }
        return [PageRegion(pageIndex: pageIndex, printedPageLabel: printedPageLabel,
                           lineRects: lineRects, lineRanges: lineRanges)]
    }

    var endPageIndex: Int {
        allPageRegions.last?.pageIndex ?? pageIndex
    }

    var spansMultiplePages: Bool {
        allPageRegions.count > 1
    }

    var anchorKey: String {
        let regions = allPageRegions
        if regions.count == 1 {
            let rangesPart = lineRanges.map { "\($0.location):\($0.length)" }.joined(separator: ",")
            return "p\(pageIndex)|\(rangesPart)|\(normalizedQuote)"
        }
        let multiPart = regions.map { region in
            let rPart = region.lineRanges.map { "\($0.location):\($0.length)" }.joined(separator: ",")
            return "p\(region.pageIndex):\(rPart)"
        }.joined(separator: ";")
        return "\(multiPart)|\(normalizedQuote)"
    }
}

struct DocumentNoteMeta: Codable, Equatable, Sendable {
    var displayName: String
    var pageCount: Int
    var lastPath: String
    var updatedAt: Date
}

/// How a mark is drawn on the page. Older libraries have no `style` field and read as `.highlight`.
enum MarkStyle: String, Codable, CaseIterable, Sendable {
    case highlight
    case underline
    case strikeout
}

/// Marker colors. Stored by raw value in `Highlight.colorName`; unknown names read as yellow.
enum MarkColor: String, CaseIterable, Sendable {
    case yellow, green, blue, pink, purple

    init(name: String) {
        self = MarkColor(rawValue: name) ?? .yellow
    }

    var title: String {
        switch self {
        case .yellow: tr("黄色")
        case .green: tr("绿色")
        case .blue: tr("蓝色")
        case .pink: tr("粉色")
        case .purple: tr("紫色")
        }
    }
}

/// One choice in the mark menus: a colored highlight, or an underline / strikethrough.
struct MarkKind: Equatable, Hashable, Sendable {
    let style: MarkStyle
    let color: MarkColor

    static let defaultKind = MarkKind(style: .highlight, color: .yellow)

    /// Menu order: five highlight colors, then underline and strikethrough in red-free ink colors.
    static let menuChoices: [MarkKind] = MarkColor.allCases.map { MarkKind(style: .highlight, color: $0) } + [
        MarkKind(style: .underline, color: .blue),
        MarkKind(style: .strikeout, color: .pink),
    ]

    var title: String {
        switch style {
        case .highlight: tr("\(color.title)高亮")
        case .underline: tr("下划线")
        case .strikeout: tr("删除线")
        }
    }

    var symbolName: String {
        switch style {
        case .highlight: "highlighter"
        case .underline: "underline"
        case .strikeout: "strikethrough"
        }
    }

    /// Stable token for menu items and preferences, e.g. "highlight.green".
    var token: String { "\(style.rawValue).\(color.rawValue)" }

    init(style: MarkStyle, color: MarkColor) {
        self.style = style
        self.color = color
    }

    init?(token: String) {
        let parts = token.split(separator: ".", maxSplits: 1).map(String.init)
        guard parts.count == 2, let style = MarkStyle(rawValue: parts[0]),
              let color = MarkColor(rawValue: parts[1]) else { return nil }
        self.init(style: style, color: color)
    }
}

/// Remembers the last mark kind the reader picked, so ⌘⇧H repeats it.
@MainActor
final class MarkPreferences {
    static let shared = MarkPreferences()
    private static let key = "DDReader.lastMarkKind"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var lastKind: MarkKind {
        get { defaults.string(forKey: Self.key).flatMap(MarkKind.init(token:)) ?? .defaultKind }
        set { defaults.set(newValue.token, forKey: Self.key) }
    }
}

struct Highlight: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let documentFingerprint: String
    let pageIndex: Int
    let lineRects: [CodableRect]
    let pageRegions: [PageRegion]?
    var colorName: String
    let anchorKey: String
    let createdAt: Date
    /// nil in libraries written before mark styles existed.
    var style: MarkStyle?

    init(id: UUID, documentFingerprint: String, pageIndex: Int, lineRects: [CodableRect],
         pageRegions: [PageRegion]? = nil, colorName: String, anchorKey: String, createdAt: Date,
         style: MarkStyle? = nil) {
        self.id = id
        self.documentFingerprint = documentFingerprint
        self.pageIndex = pageIndex
        self.lineRects = lineRects
        self.pageRegions = pageRegions
        self.colorName = colorName
        self.anchorKey = anchorKey
        self.createdAt = createdAt
        self.style = style
    }

    var kind: MarkKind {
        MarkKind(style: style ?? .highlight, color: MarkColor(name: colorName))
    }

    var allPageRegions: [PageRegion] {
        if let pageRegions, !pageRegions.isEmpty { return pageRegions }
        return [PageRegion(pageIndex: pageIndex, printedPageLabel: nil,
                           lineRects: lineRects, lineRanges: [])]
    }
}

enum NotionNoteSyncStatus: String, Codable, Equatable, Sendable {
    case unsent = "unsent"
    case pending = "pending"
    case sending = "sending"
    case sent = "sent"
    case needsAction = "needs_action"
    case unconfirmed = "unconfirmed"
    case cancelled = "cancelled"

    var displayText: String {
        switch self {
        case .unsent: tr("未发送")
        case .pending: tr("待发送")
        case .sending: tr("发送中")
        case .sent: tr("已发送")
        case .needsAction: tr("需要处理")
        case .unconfirmed: tr("待确认（结果未知）")
        case .cancelled: tr("已取消")
        }
    }
}

struct NotionNoteRecord: Codable, Equatable, Sendable {
    var targetTitle: String?
    var dataSourceID: String?
    var remotePageID: String?
    var pageURL: String?
    var sentAt: Date?
    var status: NotionNoteSyncStatus
    var payloadHash: String?
    var lastErrorMessage: String?

    init(targetTitle: String? = nil,
         dataSourceID: String? = nil,
         remotePageID: String? = nil,
         pageURL: String? = nil,
         sentAt: Date? = nil,
         status: NotionNoteSyncStatus,
         payloadHash: String? = nil,
         lastErrorMessage: String? = nil) {
        self.targetTitle = targetTitle
        self.dataSourceID = dataSourceID
        self.remotePageID = remotePageID
        self.pageURL = pageURL
        self.sentAt = sentAt
        self.status = status
        self.payloadHash = payloadHash
        self.lastErrorMessage = lastErrorMessage
    }
}

enum LaterUnderstandingStatus: String, Codable, Equatable, Sendable {
    case pending
    case resolved
}

enum LaterMarkAction: Equatable, Sendable {
    case created
    case reopened(previousUpdatedAt: Date)
    case alreadyPending
}

struct ReadingNote: Codable, Equatable, Identifiable, Sendable {
    /// Stored as `translationSource`, the same in every language of the app.
    static let appleTranslation = "Apple 设备端翻译" // kept: stored; shown through `tr(stored:)`

    let id: UUID
    let documentFingerprint: String
    let documentTitle: String
    let pageCount: Int
    let source: SelectionSnapshot
    var thought: String
    var translation: String?
    /// Where the translation came from, in Chinese as every version has stored it; shown through `tr(stored:)`.
    var translationSource: String?
    let createdAt: Date
    var updatedAt: Date
    var notionRecord: NotionNoteRecord?
    var laterStatus: LaterUnderstandingStatus?
    var laterAnswer: String?

    init(id: UUID,
         documentFingerprint: String,
         documentTitle: String,
         pageCount: Int,
         source: SelectionSnapshot,
         thought: String,
         translation: String?,
         translationSource: String?,
         createdAt: Date,
         updatedAt: Date,
         notionRecord: NotionNoteRecord? = nil,
         laterStatus: LaterUnderstandingStatus? = nil,
         laterAnswer: String? = nil) {
        self.id = id
        self.documentFingerprint = documentFingerprint
        self.documentTitle = documentTitle
        self.pageCount = pageCount
        self.source = source
        self.thought = thought
        self.translation = translation
        self.translationSource = translationSource
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.notionRecord = notionRecord
        self.laterStatus = laterStatus
        self.laterAnswer = laterAnswer
    }
}

struct NoteDraft: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let documentFingerprint: String
    let anchorKey: String
    let source: SelectionSnapshot
    var thought: String
    var includeTranslation: Bool
    var translation: String?
    /// Where the translation came from, in Chinese as every version has stored it; shown through `tr(stored:)`.
    var translationSource: String?
    let isDraft: Bool
    var updatedAt: Date
}

struct DocumentVersionLink: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let targetFingerprint: String
    let sourceFingerprint: String
    let migratedHighlightIDs: [UUID]
    let relocatedHighlights: [UUID: [PageRegion]]?
    let unmigratedHighlightCount: Int
    let createdAt: Date
}

struct NotedDocumentSummary: Equatable, Sendable {
    let fingerprint: String
    let displayName: String
    let lastPath: String
    let pageCount: Int
    let noteCount: Int
    let fileAvailable: Bool
    let updatedAt: Date
}

struct RemovedHighlightEntry: Equatable, Sendable {
    let highlight: Highlight
    let index: Int
}

private struct NotesPayload: Codable {
    var version: Int = 1
    var documents: [String: DocumentNoteMeta]
    var highlights: [Highlight]
    var notes: [ReadingNote]
    var drafts: [NoteDraft]
    var documentLinks: [DocumentVersionLink]?
    /// Sticky notes and text boxes placed on pages. Absent in older libraries.
    var pageItems: [PageItem]?
}

private struct VersionProbe: Codable {
    let version: Int
}

@MainActor
final class NoteStore {
    nonisolated static let currentVersion = 1

    enum LoadIssue: Equatable, Sendable {
        case corruptData(backupURL: URL)
        case unsupportedVersion(Int, backupURL: URL)

        var backupURL: URL {
            switch self {
            case let .corruptData(url), let .unsupportedVersion(_, url): url
            }
        }

        var message: String {
            switch self {
            case let .corruptData(url):
                return tr("笔记库损坏，已备份至 \(url.lastPathComponent)（路径：\(url.path)），当前已以空库继续。")
            case let .unsupportedVersion(version, url):
                return tr("笔记库版本（v\(version)）不受支持，已备份至 \(url.lastPathComponent)（路径：\(url.path)），当前已以空库继续。")
            }
        }
    }

    let storageURL: URL
    var debounceInterval: TimeInterval
    private(set) var documents: [String: DocumentNoteMeta] = [:]
    private(set) var highlights: [Highlight] = []
    private(set) var notes: [ReadingNote] = []
    private(set) var drafts: [NoteDraft] = []
    private(set) var documentLinks: [DocumentVersionLink] = []
    /// Sticky notes and text boxes, in the order they were placed (later ones draw on top).
    private(set) var pageItems: [PageItem] = []
    private(set) var lastLoadIssue: LoadIssue?
    private(set) var writeCount = 0
    var onChange: (() -> Void)?
    var onNoteDeleted: ((ReadingNote) -> Void)?
    var onNoteRestored: ((ReadingNote) -> Void)?
    private var observers: [@MainActor () -> Void] = []

    func addObserver(_ observer: @escaping @MainActor () -> Void) {
        observers.append(observer)
    }

    private func notifyChange() {
        onChange?()
        for obs in observers { obs() }
    }

    private var pendingDraftSave: DispatchWorkItem?
    private var hasDirtyDrafts = false

    static func defaultStorageURL() -> URL {
        if let custom = ProcessInfo.processInfo.environment["DDREADER_NOTES_PATH"], !custom.isEmpty {
            return URL(fileURLWithPath: custom)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("DDReader/notes.json")
    }

    init(storageURL: URL, debounceInterval: TimeInterval = 0.65) {
        self.storageURL = storageURL
        self.debounceInterval = debounceInterval
    }

    func load() {
        pendingDraftSave?.cancel()
        pendingDraftSave = nil
        hasDirtyDrafts = false
        lastLoadIssue = nil

        guard FileManager.default.fileExists(atPath: storageURL.path) else {
            documents = [:]
            highlights = []
            notes = []
            drafts = []
            documentLinks = []
            pageItems = []
            notifyChange()
            return
        }

        do {
            let data = try Data(contentsOf: storageURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            if let probe = try? decoder.decode(VersionProbe.self, from: data),
               probe.version != Self.currentVersion {
                let backup = backupCorruptFile()
                lastLoadIssue = .unsupportedVersion(probe.version, backupURL: backup)
                documents = [:]
                highlights = []
                notes = []
                drafts = []
                documentLinks = []
                pageItems = []
                notifyChange()
                return
            }
            let payload = try decoder.decode(NotesPayload.self, from: data)
            guard payload.version == Self.currentVersion else {
                let backup = backupCorruptFile()
                lastLoadIssue = .unsupportedVersion(payload.version, backupURL: backup)
                documents = [:]
                highlights = []
                notes = []
                drafts = []
                documentLinks = []
                pageItems = []
                notifyChange()
                return
            }
            documents = payload.documents
            highlights = payload.highlights
            var loadedNotes = payload.notes
            var reconciledSending = false
            for idx in loadedNotes.indices {
                if loadedNotes[idx].notionRecord?.status == .sending {
                    loadedNotes[idx].notionRecord?.status = .unconfirmed
                    loadedNotes[idx].notionRecord?.lastErrorMessage = tr("上次发送尚未确认结果即已退出，将由后续功能核对，已禁用重发。")
                    reconciledSending = true
                }
            }
            notes = loadedNotes
            drafts = payload.drafts
            documentLinks = payload.documentLinks ?? []
            pageItems = payload.pageItems ?? []
            if reconciledSending {
                saveNow()
            }
            notifyChange()
        } catch {
            let backup = backupCorruptFile()
            lastLoadIssue = .corruptData(backupURL: backup)
            documents = [:]
            highlights = []
            notes = []
            drafts = []
            documentLinks = []
            pageItems = []
            notifyChange()
        }
    }

    private func backupCorruptFile() -> URL {
        let fm = FileManager.default
        let basePath = storageURL.path + ".corrupt"
        var backupURL = URL(fileURLWithPath: basePath)
        if fm.fileExists(atPath: backupURL.path) {
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyyMMdd-HHmmss"
            let stamp = formatter.string(from: Date())
            var candidate = URL(fileURLWithPath: "\(basePath)-\(stamp)")
            var suffix = 2
            while fm.fileExists(atPath: candidate.path) {
                candidate = URL(fileURLWithPath: "\(basePath)-\(stamp)-\(suffix)")
                suffix += 1
            }
            backupURL = candidate
        }
        if (try? fm.moveItem(at: storageURL, to: backupURL)) == nil {
            try? fm.copyItem(at: storageURL, to: backupURL)
        }
        return backupURL
    }

    func saveNow() {
        pendingDraftSave?.cancel()
        pendingDraftSave = nil
        hasDirtyDrafts = false
        do {
            let dir = storageURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let payload = NotesPayload(
                version: Self.currentVersion,
                documents: documents,
                highlights: highlights,
                notes: notes,
                drafts: drafts,
                documentLinks: documentLinks.isEmpty ? nil : documentLinks,
                pageItems: pageItems.isEmpty ? nil : pageItems
            )
            let data = try encoder.encode(payload)
            try data.write(to: storageURL, options: .atomic)
            writeCount += 1
        } catch {
            // Keep reading resilient if disk write fails.
        }
    }

    func flushDrafts() {
        pendingDraftSave?.cancel()
        pendingDraftSave = nil
        if hasDirtyDrafts {
            saveNow()
        }
    }

    private func scheduleDraftSave() {
        hasDirtyDrafts = true
        pendingDraftSave?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.flushDrafts()
            }
        }
        pendingDraftSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + debounceInterval, execute: work)
    }

    private func touchMeta(fingerprint: String, displayName: String, pageCount: Int, lastPath: String) {
        documents[fingerprint] = DocumentNoteMeta(
            displayName: displayName,
            pageCount: pageCount,
            lastPath: lastPath,
            updatedAt: Date()
        )
    }

    // MARK: - Queries

    func linkedSourceFingerprints(for targetFingerprint: String) -> Set<String> {
        var visited: Set<String> = []
        var queue = [targetFingerprint]
        while let current = queue.popLast() {
            for link in documentLinks where link.targetFingerprint == current {
                if visited.insert(link.sourceFingerprint).inserted {
                    queue.append(link.sourceFingerprint)
                }
            }
        }
        return visited
    }

    func highlights(for fingerprint: String) -> [Highlight] {
        let direct = highlights.filter { $0.documentFingerprint == fingerprint }
        let linkedIDs = Set(documentLinks
            .filter { $0.targetFingerprint == fingerprint }
            .flatMap(\.migratedHighlightIDs))
        if linkedIDs.isEmpty { return direct }
        var seen = Set(direct.map(\.id))
        var result = direct
        for hl in highlights where linkedIDs.contains(hl.id) && seen.insert(hl.id).inserted {
            result.append(hl)
        }
        return result
    }

    func effectiveRegions(for highlight: Highlight, inDocument fingerprint: String) -> [PageRegion] {
        if highlight.documentFingerprint == fingerprint {
            return highlight.allPageRegions
        }
        for link in documentLinks where link.targetFingerprint == fingerprint {
            if let relocated = link.relocatedHighlights?[highlight.id], !relocated.isEmpty {
                return relocated
            }
        }
        return highlight.allPageRegions
    }

    func notes(for fingerprint: String) -> [ReadingNote] {
        let linked = linkedSourceFingerprints(for: fingerprint)
        if linked.isEmpty {
            return notes.filter { $0.documentFingerprint == fingerprint }
        }
        return notes.filter { $0.documentFingerprint == fingerprint || linked.contains($0.documentFingerprint) }
    }

    func directNotes(for fingerprint: String) -> [ReadingNote] {
        notes.filter { $0.documentFingerprint == fingerprint }
    }

    func directHighlights(for fingerprint: String) -> [Highlight] {
        highlights.filter { $0.documentFingerprint == fingerprint }
    }

    func drafts(for fingerprint: String) -> [NoteDraft] {
        drafts.filter { $0.documentFingerprint == fingerprint }
    }

    func draft(for fingerprint: String, anchorKey: String) -> NoteDraft? {
        drafts.first { $0.documentFingerprint == fingerprint && $0.anchorKey == anchorKey }
    }

    func notedDocuments() -> [NotedDocumentSummary] {
        let grouped = Dictionary(grouping: notes, by: \.documentFingerprint)
        let items = Dictionary(grouping: writtenPageItems, by: \.documentFingerprint)
        var summaries: [NotedDocumentSummary] = []
        for fp in Set(grouped.keys).union(items.keys) {
            let docNotes = grouped[fp] ?? [], docItems = items[fp] ?? []
            // Skip fingerprints that have already been linked into a newer target document so users see the active one.
            let meta = documents[fp]
            let displayName = meta?.displayName ?? docNotes.first?.documentTitle ?? tr("未命名文档")
            let lastPath = meta?.lastPath ?? ""
            let pageCount = meta?.pageCount ?? docNotes.first?.pageCount ?? 1
            let available = !lastPath.isEmpty && FileManager.default.isReadableFile(atPath: lastPath)
            let updatedAt = (docNotes.map(\.updatedAt) + docItems.map(\.updatedAt)).reduce(meta?.updatedAt ?? .distantPast, max)
            summaries.append(NotedDocumentSummary(
                fingerprint: fp,
                displayName: displayName,
                lastPath: lastPath,
                pageCount: pageCount,
                noteCount: docNotes.count + docItems.count,
                fileAvailable: available,
                updatedAt: updatedAt
            ))
        }
        return summaries.sorted { $0.updatedAt > $1.updatedAt }
    }

    func findOldVersionCandidates(for url: URL, currentFingerprint: String,
                                  preferredPreviousFingerprint: String? = nil) -> (sourceFingerprint: String, noteCount: Int, standaloneHighlightCount: Int)? {
        let alreadyLinked = linkedSourceFingerprints(for: currentFingerprint)
        let targetPath = url.standardizedFileURL.path

        func buildCandidate(_ fp: String) -> (String, Int, Int)? {
            guard fp != currentFingerprint, !alreadyLinked.contains(fp) else { return nil }
            let oldNotes = directNotes(for: fp)
            guard !oldNotes.isEmpty else { return nil }
            let noteAnchors = Set(oldNotes.map(\.source.anchorKey))
            let oldHighlights = directHighlights(for: fp)
            let standalone = oldHighlights.filter { !noteAnchors.contains($0.anchorKey) }.count
            return (fp, oldNotes.count, standalone)
        }

        if let preferredPreviousFingerprint, let found = buildCandidate(preferredPreviousFingerprint) {
            return found
        }
        // Fallback independent of ReadingHistory: check NoteStore.documents by standardized path.
        let matchingMeta = documents
            .filter { $0.key != currentFingerprint && URL(fileURLWithPath: $0.value.lastPath).standardizedFileURL.path == targetPath }
            .sorted { $0.value.updatedAt > $1.value.updatedAt }
        for (fp, _) in matchingMeta {
            if let found = buildCandidate(fp) { return found }
        }
        return nil
    }

    func addDocumentLink(_ link: DocumentVersionLink) {
        if !documentLinks.contains(where: { $0.id == link.id }) {
            documentLinks.append(link)
        }
        saveNow()
        notifyChange()
    }

    @discardableResult
    func removeDocumentLink(id: UUID) -> DocumentVersionLink? {
        guard let idx = documentLinks.firstIndex(where: { $0.id == id }) else { return nil }
        let removed = documentLinks.remove(at: idx)
        saveNow()
        notifyChange()
        return removed
    }

    // MARK: - Highlights

    func hasHighlight(documentFingerprint: String, anchorKey: String) -> Bool {
        highlights(for: documentFingerprint).contains { $0.anchorKey == anchorKey }
    }

    func highlightsHit(documentFingerprint: String, pageIndex: Int, pagePoint: CGPoint, tolerance: CGFloat = 2) -> [Highlight] {
        highlights(for: documentFingerprint).filter { hl in
            effectiveRegions(for: hl, inDocument: documentFingerprint).contains { region in
                region.pageIndex == pageIndex && region.lineRects.contains { rect in
                    rect.cgRect.insetBy(dx: -tolerance, dy: -tolerance).contains(pagePoint)
                }
            }
        }
    }

    func highlightsIntersecting(documentFingerprint: String, selection: SelectionSnapshot) -> [Highlight] {
        let selRegions = selection.allPageRegions
        return highlights(for: documentFingerprint).filter { hl in
            let hlRegions = effectiveRegions(for: hl, inDocument: documentFingerprint)
            for hr in hlRegions {
                for sr in selRegions where sr.pageIndex == hr.pageIndex {
                    for hRect in hr.lineRects {
                        for sRect in sr.lineRects {
                            if hRect.cgRect.intersects(sRect.cgRect) {
                                return true
                            }
                        }
                    }
                }
            }
            return false
        }
    }

    @discardableResult
    func addHighlight(documentFingerprint: String, displayName: String, pageCount: Int, lastPath: String,
                      source: SelectionSnapshot, colorName: String = "yellow",
                      style: MarkStyle? = nil) -> Highlight {
        let regions = source.allPageRegions
        let highlight = Highlight(
            id: UUID(),
            documentFingerprint: documentFingerprint,
            pageIndex: source.pageIndex,
            lineRects: source.lineRects,
            pageRegions: regions,
            colorName: colorName,
            anchorKey: source.anchorKey,
            createdAt: Date(),
            // Plain yellow highlights keep the old on-disk shape.
            style: style == .highlight ? nil : style
        )
        insertHighlight(highlight, displayName: displayName, pageCount: pageCount, lastPath: lastPath)
        return highlight
    }

    func insertHighlight(_ highlight: Highlight, at index: Int? = nil,
                         displayName: String? = nil, pageCount: Int? = nil, lastPath: String? = nil) {
        if !highlights.contains(where: { $0.id == highlight.id }) {
            if let index, index >= 0 && index <= highlights.count {
                highlights.insert(highlight, at: index)
            } else {
                highlights.append(highlight)
            }
        }
        if let displayName, let pageCount, let lastPath {
            touchMeta(fingerprint: highlight.documentFingerprint, displayName: displayName,
                      pageCount: pageCount, lastPath: lastPath)
        }
        saveNow()
        notifyChange()
    }

    /// Changes how marks are drawn. Returns each mark's previous kind, for undo.
    @discardableResult
    func restyleHighlights(ids: [UUID], to kind: MarkKind) -> [UUID: MarkKind] {
        let targets = Set(ids)
        var previous: [UUID: MarkKind] = [:]
        for idx in highlights.indices where targets.contains(highlights[idx].id) {
            let old = highlights[idx].kind
            guard old != kind else { continue }
            previous[highlights[idx].id] = old
            highlights[idx].colorName = kind.color.rawValue
            highlights[idx].style = kind.style == .highlight ? nil : kind.style
        }
        guard !previous.isEmpty else { return [:] }
        saveNow()
        notifyChange()
        return previous
    }

    @discardableResult
    func removeHighlight(id: UUID) -> RemovedHighlightEntry? {
        guard let index = highlights.firstIndex(where: { $0.id == id }) else { return nil }
        let removed = highlights.remove(at: index)
        saveNow()
        notifyChange()
        return RemovedHighlightEntry(highlight: removed, index: index)
    }

    @discardableResult
    func removeHighlights(ids: [UUID]) -> [RemovedHighlightEntry] {
        let targetSet = Set(ids)
        guard !targetSet.isEmpty else { return [] }
        var removed: [RemovedHighlightEntry] = []
        for (idx, hl) in highlights.enumerated() where targetSet.contains(hl.id) {
            removed.append(RemovedHighlightEntry(highlight: hl, index: idx))
        }
        guard !removed.isEmpty else { return [] }
        highlights.removeAll { targetSet.contains($0.id) }
        saveNow()
        notifyChange()
        return removed
    }

    func restoreHighlights(_ entries: [RemovedHighlightEntry]) {
        guard !entries.isEmpty else { return }
        for entry in entries.sorted(by: { $0.index < $1.index }) {
            if !highlights.contains(where: { $0.id == entry.highlight.id }) {
                let targetIndex = min(max(0, entry.index), highlights.count)
                highlights.insert(entry.highlight, at: targetIndex)
            }
        }
        saveNow()
        notifyChange()
    }

    // MARK: - Notes

    @discardableResult
    func updateNoteThought(id: UUID, thought: String, updatedAt: Date = Date()) -> (previousThought: String, previousUpdatedAt: Date)? {
        guard let idx = notes.firstIndex(where: { $0.id == id }) else { return nil }
        let prev = (notes[idx].thought, notes[idx].updatedAt)
        notes[idx].thought = thought
        notes[idx].updatedAt = updatedAt
        saveNow()
        notifyChange()
        return prev
    }

    @discardableResult
    func markLaterToUnderstand(documentFingerprint: String,
                               documentTitle: String,
                               pageCount: Int,
                               lastPath: String,
                               source: SelectionSnapshot,
                               thought: String = "") -> (note: ReadingNote, action: LaterMarkAction) {
        let existingMatches = notes(for: documentFingerprint).filter {
            $0.laterStatus != nil && $0.source.anchorKey == source.anchorKey
        }
        if let pending = existingMatches.first(where: { $0.laterStatus == .pending }) {
            return (pending, .alreadyPending)
        }
        if let resolved = existingMatches.first(where: { $0.laterStatus == .resolved }),
           let idx = notes.firstIndex(where: { $0.id == resolved.id }) {
            let prevUpdatedAt = notes[idx].updatedAt
            notes[idx].laterStatus = .pending
            notes[idx].updatedAt = Date()
            saveNow()
            notifyChange()
            return (notes[idx], .reopened(previousUpdatedAt: prevUpdatedAt))
        }
        let now = Date()
        let note = ReadingNote(
            id: UUID(),
            documentFingerprint: documentFingerprint,
            documentTitle: documentTitle,
            pageCount: pageCount,
            source: source,
            thought: thought,
            translation: nil,
            translationSource: nil,
            createdAt: now,
            updatedAt: now,
            notionRecord: nil,
            laterStatus: .pending,
            laterAnswer: nil
        )
        notes.append(note)
        touchMeta(fingerprint: documentFingerprint, displayName: documentTitle,
                  pageCount: pageCount, lastPath: lastPath)
        saveNow()
        notifyChange()
        return (note, .created)
    }

    @discardableResult
    func setLaterStatus(id: UUID, status: LaterUnderstandingStatus?, updatedAt: Date = Date()) -> (previousStatus: LaterUnderstandingStatus?, previousUpdatedAt: Date)? {
        guard let idx = notes.firstIndex(where: { $0.id == id }) else { return nil }
        guard notes[idx].laterStatus != status else { return nil }
        let prev = (notes[idx].laterStatus, notes[idx].updatedAt)
        notes[idx].laterStatus = status
        notes[idx].updatedAt = updatedAt
        saveNow()
        notifyChange()
        return prev
    }

    @discardableResult
    func updateLaterAnswer(id: UUID, answer: String?, updatedAt: Date = Date()) -> (previousAnswer: String?, previousUpdatedAt: Date)? {
        guard let idx = notes.firstIndex(where: { $0.id == id }) else { return nil }
        let trimmedNew = answer?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedNew: String? = (trimmedNew?.isEmpty == false) ? trimmedNew : nil
        let trimmedCurrent = notes[idx].laterAnswer?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedCurrent: String? = (trimmedCurrent?.isEmpty == false) ? trimmedCurrent : nil
        guard normalizedNew != normalizedCurrent else { return nil }
        let prev = (notes[idx].laterAnswer, notes[idx].updatedAt)
        notes[idx].laterAnswer = normalizedNew
        notes[idx].updatedAt = updatedAt
        saveNow()
        notifyChange()
        return prev
    }

    @discardableResult
    func addNote(documentFingerprint: String, documentTitle: String, pageCount: Int, lastPath: String,
                 source: SelectionSnapshot, thought: String,
                 translation: String?, translationSource: String?) -> ReadingNote {
        let now = Date()
        let note = ReadingNote(
            id: UUID(),
            documentFingerprint: documentFingerprint,
            documentTitle: documentTitle,
            pageCount: pageCount,
            source: source,
            thought: thought,
            translation: translation,
            translationSource: translation != nil ? translationSource : nil,
            createdAt: now,
            updatedAt: now
        )
        notes.append(note)
        drafts.removeAll { $0.documentFingerprint == documentFingerprint && $0.anchorKey == source.anchorKey }
        touchMeta(fingerprint: documentFingerprint, displayName: documentTitle,
                  pageCount: pageCount, lastPath: lastPath)
        saveNow()
        notifyChange()
        return note
    }

    func restoreNote(_ note: ReadingNote, at index: Int? = nil) {
        guard !notes.contains(where: { $0.id == note.id }) else { return }
        if let index, index >= 0 && index <= notes.count {
            notes.insert(note, at: index)
        } else {
            notes.append(note)
        }
        saveNow()
        onNoteRestored?(note)
        notifyChange()
    }

    @discardableResult
    func deleteNote(id: UUID) -> (note: ReadingNote, index: Int)? {
        guard let index = notes.firstIndex(where: { $0.id == id }) else { return nil }
        let removed = notes.remove(at: index)
        saveNow()
        onNoteDeleted?(removed)
        notifyChange()
        return (removed, index)
    }

    // MARK: - Notion Sync Record Helpers (F15)

    nonisolated static func contentHash(for note: ReadingNote) -> String {
        // The page and an unnamed document are written in the app's language, and a note must not
        // look changed because the menus speak another one.
        let payload = AppLanguage.$forNow.withValue(.simplified) {
            NotionNoteSendPayload.build(from: note, target: nil, includeTranslation: true)
        }
        let canonical = [
            payload.localNoteID.uuidString,
            payload.bookTitle,
            payload.chapter,
            payload.pageDisplay,
            payload.normalizedQuote,
            payload.rawQuote,
            payload.thought,
            payload.translation ?? "",
            payload.translationSource ?? ""
        ].joined(separator: "\u{1F}")
        let digest = SHA256.hash(data: Data(canonical.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    nonisolated static func isModifiedAfterSend(_ note: ReadingNote) -> Bool {
        guard let record = note.notionRecord,
              record.status == .sent,
              let hash = record.payloadHash,
              !hash.isEmpty else {
            return false
        }
        return contentHash(for: note) != hash
    }

    nonisolated static func isModifiedSinceSnapshot(_ note: ReadingNote) -> Bool {
        guard let record = note.notionRecord,
              record.status != .unsent,
              record.status != .cancelled,
              let hash = record.payloadHash,
              !hash.isEmpty else {
            return false
        }
        return contentHash(for: note) != hash
    }

    func markNotionPending(noteID: UUID, targetTitle: String, dataSourceID: String, payloadHash: String, message: String? = nil) {
        guard let idx = notes.firstIndex(where: { $0.id == noteID }) else { return }
        var record = notes[idx].notionRecord ?? NotionNoteRecord(status: .pending)
        record.targetTitle = targetTitle
        record.dataSourceID = dataSourceID
        record.status = .pending
        record.payloadHash = payloadHash
        record.lastErrorMessage = message
        notes[idx].notionRecord = record
        saveNow()
        notifyChange()
    }

    func markNotionCancelled(noteID: UUID, targetTitle: String? = nil, dataSourceID: String? = nil, message: String? = nil) {
        guard let idx = notes.firstIndex(where: { $0.id == noteID }) else { return }
        var record = notes[idx].notionRecord ?? NotionNoteRecord(status: .cancelled)
        if let targetTitle { record.targetTitle = targetTitle }
        if let dataSourceID { record.dataSourceID = dataSourceID }
        record.status = .cancelled
        record.lastErrorMessage = message
        notes[idx].notionRecord = record
        saveNow()
        notifyChange()
    }

    func markNotionSending(noteID: UUID, targetTitle: String, dataSourceID: String, payloadHash: String) {
        guard let idx = notes.firstIndex(where: { $0.id == noteID }) else { return }
        var record = notes[idx].notionRecord ?? NotionNoteRecord(status: .sending)
        record.targetTitle = targetTitle
        record.dataSourceID = dataSourceID
        record.status = .sending
        record.payloadHash = payloadHash
        record.lastErrorMessage = nil
        notes[idx].notionRecord = record
        saveNow()
        notifyChange()
    }

    func markNotionSent(noteID: UUID, targetTitle: String, dataSourceID: String,
                        remotePageID: String, pageURL: String?, sentAt: Date = Date(), payloadHash: String) {
        guard let idx = notes.firstIndex(where: { $0.id == noteID }) else { return }
        notes[idx].notionRecord = NotionNoteRecord(
            targetTitle: targetTitle,
            dataSourceID: dataSourceID,
            remotePageID: remotePageID,
            pageURL: pageURL,
            sentAt: sentAt,
            status: .sent,
            payloadHash: payloadHash,
            lastErrorMessage: nil
        )
        saveNow()
        notifyChange()
    }

    func markNotionNeedsAction(noteID: UUID, targetTitle: String?, dataSourceID: String?, message: String) {
        guard let idx = notes.firstIndex(where: { $0.id == noteID }) else { return }
        var record = notes[idx].notionRecord ?? NotionNoteRecord(status: .needsAction)
        if let targetTitle { record.targetTitle = targetTitle }
        if let dataSourceID { record.dataSourceID = dataSourceID }
        record.status = .needsAction
        record.lastErrorMessage = message
        notes[idx].notionRecord = record
        saveNow()
        notifyChange()
    }

    func markNotionUnconfirmed(noteID: UUID, targetTitle: String?, dataSourceID: String?,
                               payloadHash: String?, message: String) {
        guard let idx = notes.firstIndex(where: { $0.id == noteID }) else { return }
        var record = notes[idx].notionRecord ?? NotionNoteRecord(status: .unconfirmed)
        if let targetTitle { record.targetTitle = targetTitle }
        if let dataSourceID { record.dataSourceID = dataSourceID }
        if let payloadHash { record.payloadHash = payloadHash }
        record.status = .unconfirmed
        record.lastErrorMessage = message
        notes[idx].notionRecord = record
        saveNow()
        notifyChange()
    }

    func updateNotionRemoteMetadata(noteID: UUID, pageURL: String?) {
        guard let idx = notes.firstIndex(where: { $0.id == noteID }),
              var record = notes[idx].notionRecord else { return }
        if let pageURL, !pageURL.isEmpty, record.pageURL != pageURL {
            record.pageURL = pageURL
            notes[idx].notionRecord = record
            saveNow()
            notifyChange()
        }
    }

    // MARK: - Drafts

    func upsertDraft(documentFingerprint: String, displayName: String, pageCount: Int, lastPath: String,
                     source: SelectionSnapshot, thought: String,
                     includeTranslation: Bool, translation: String?, translationSource: String?) {
        let trimmed = thought.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty && !includeTranslation {
            if drafts.contains(where: { $0.documentFingerprint == documentFingerprint && $0.anchorKey == source.anchorKey }) {
                drafts.removeAll { $0.documentFingerprint == documentFingerprint && $0.anchorKey == source.anchorKey }
                scheduleDraftSave()
                notifyChange()
            }
            return
        }
        touchMeta(fingerprint: documentFingerprint, displayName: displayName,
                  pageCount: pageCount, lastPath: lastPath)
        if let idx = drafts.firstIndex(where: {
            $0.documentFingerprint == documentFingerprint && $0.anchorKey == source.anchorKey
        }) {
            drafts[idx].thought = thought
            drafts[idx].includeTranslation = includeTranslation
            drafts[idx].translation = translation
            drafts[idx].translationSource = translationSource
            drafts[idx].updatedAt = Date()
        } else {
            drafts.append(NoteDraft(
                id: UUID(),
                documentFingerprint: documentFingerprint,
                anchorKey: source.anchorKey,
                source: source,
                thought: thought,
                includeTranslation: includeTranslation,
                translation: translation,
                translationSource: translationSource,
                isDraft: true,
                updatedAt: Date()
            ))
        }
        scheduleDraftSave()
        notifyChange()
    }

    func removeDraft(documentFingerprint: String, anchorKey: String) {
        let before = drafts.count
        drafts.removeAll { $0.documentFingerprint == documentFingerprint && $0.anchorKey == anchorKey }
        guard drafts.count != before else { return }
        saveNow()
        notifyChange()
    }
}

// MARK: - Page items

extension NoteStore {
    /// Sticky notes and text boxes of this exact file. They sit at page coordinates, so they are
    /// not carried over to another version of the book the way text-anchored marks are.
    func pageItems(for fingerprint: String) -> [PageItem] {
        pageItems.filter { $0.documentFingerprint == fingerprint }
    }

    func pageItem(id: UUID) -> (item: PageItem, index: Int)? {
        guard let index = pageItems.firstIndex(where: { $0.id == id }) else { return nil }
        return (pageItems[index], index)
    }

    /// Puts `item` in place of the item with its id, or inserts it at `index` (the end when nil).
    func upsertPageItem(_ item: PageItem, at index: Int? = nil,
                        displayName: String? = nil, pageCount: Int? = nil, lastPath: String? = nil) {
        if let existing = pageItems.firstIndex(where: { $0.id == item.id }) {
            pageItems[existing] = item
        } else if let index, index >= 0, index <= pageItems.count {
            pageItems.insert(item, at: index)
        } else {
            pageItems.append(item)
        }
        if let displayName, let pageCount, let lastPath {
            touchMeta(fingerprint: item.documentFingerprint, displayName: displayName,
                      pageCount: pageCount, lastPath: lastPath)
        }
        saveNow()
        notifyChange()
    }

    @discardableResult
    func removePageItem(id: UUID) -> (item: PageItem, index: Int)? {
        guard let index = pageItems.firstIndex(where: { $0.id == id }) else { return nil }
        let removed = pageItems.remove(at: index)
        saveNow()
        notifyChange()
        return (removed, index)
    }
}

enum HighlightRenderer {
    static let annotationTag = "DDReader.Highlight"
    private static let idKey = PDFAnnotationKey(rawValue: "DDReaderHighlightID")
    private static let kindKey = PDFAnnotationKey(rawValue: "DDReaderMarkKind")

    static func isHighlightAnnotation(_ annotation: PDFAnnotation) -> Bool {
        annotation.userName == annotationTag
    }

    static func highlightID(for annotation: PDFAnnotation) -> String? {
        annotation.value(forAnnotationKey: idKey) as? String
    }

    static func markKind(for annotation: PDFAnnotation) -> MarkKind {
        (annotation.value(forAnnotationKey: kindKey) as? String).flatMap(MarkKind.init(token:)) ?? .defaultKind
    }

    static func subtype(for style: MarkStyle) -> PDFAnnotationSubtype {
        switch style {
        case .highlight: .highlight
        case .underline: .underline
        case .strikeout: .strikeOut
        }
    }

    /// Quad points for one line, relative to the annotation's own origin, in PDFKit's order
    /// (top-left, top-right, bottom-left, bottom-right).
    static func quadPoints(for rect: CGRect, relativeTo origin: CGPoint) -> [NSValue] {
        let minX = rect.minX - origin.x, maxX = rect.maxX - origin.x
        let minY = rect.minY - origin.y, maxY = rect.maxY - origin.y
        return [CGPoint(x: minX, y: maxY), CGPoint(x: maxX, y: maxY),
                CGPoint(x: minX, y: minY), CGPoint(x: maxX, y: minY)].map { NSValue(point: $0) }
    }

    /// Re-colors marks already on screen after a Light / Dark switch.
    @MainActor
    static func retint(_ document: PDFDocument, for appearance: NSAppearance) {
        for pageIndex in 0..<document.pageCount {
            guard let page = document.page(at: pageIndex) else { continue }
            for annot in page.annotations where annot.userName == annotationTag {
                annot.color = Theme.markColor(markKind(for: annot), for: appearance, dimmed: PageLight.marksAreDimmed)
            }
        }
    }

    @MainActor
    static func apply(_ highlight: Highlight, regions: [PageRegion]? = nil, to document: PDFDocument) {
        let kind = highlight.kind
        let color = Theme.markColor(kind, for: NSApplication.shared.effectiveAppearance, dimmed: PageLight.marksAreDimmed)
        for region in (regions ?? highlight.allPageRegions) {
            guard let page = document.page(at: region.pageIndex) else { continue }
            for rect in region.lineRects {
                let bounds = rect.cgRect
                guard !bounds.isNull && !bounds.isEmpty else { continue }
                let annot = PDFAnnotation(bounds: bounds, forType: subtype(for: kind.style), withProperties: nil)
                annot.quadrilateralPoints = quadPoints(for: bounds, relativeTo: bounds.origin)
                annot.color = color
                annot.userName = annotationTag
                annot.setValue(highlight.id.uuidString, forAnnotationKey: idKey)
                annot.setValue(kind.token, forAnnotationKey: kindKey)
                annot.shouldPrint = false
                page.addAnnotation(annot)
            }
        }
    }

    /// Redraws one mark after its style changed.
    @MainActor
    static func replace(_ highlight: Highlight, regions: [PageRegion]? = nil, in document: PDFDocument) {
        remove(highlightID: highlight.id, from: document)
        apply(highlight, regions: regions, to: document)
    }

    static func remove(highlightID: UUID, from document: PDFDocument) {
        let tag = highlightID.uuidString
        for pageIndex in 0..<document.pageCount {
            guard let page = document.page(at: pageIndex) else { continue }
            for annot in page.annotations where annot.userName == annotationTag && Self.highlightID(for: annot) == tag {
                page.removeAnnotation(annot)
            }
        }
    }

    @MainActor
    static func applyAll(_ highlights: [Highlight], store: NoteStore? = nil,
                         documentFingerprint: String? = nil, to document: PDFDocument) {
        for highlight in highlights {
            let regions = (store != nil && documentFingerprint != nil)
                ? store!.effectiveRegions(for: highlight, inDocument: documentFingerprint!)
                : highlight.allPageRegions
            apply(highlight, regions: regions, to: document)
        }
    }

    static func clearAll(from document: PDFDocument) {
        for pageIndex in 0..<document.pageCount {
            guard let page = document.page(at: pageIndex) else { continue }
            for annot in page.annotations where annot.userName == annotationTag {
                page.removeAnnotation(annot)
            }
        }
    }
}
