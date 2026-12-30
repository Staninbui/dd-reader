import Foundation
import PDFKit

// MARK: - Assistant Cross-Book DTOs

struct AssistantLibraryTextHit: Codable, Equatable, Sendable {
    let fingerprint: String
    let title: String
    /// 1-based page number.
    let page: Int
    let quote: String
    let snippet: String
}

struct AssistantLibraryTextSearchResponse: Codable, Equatable, Sendable {
    let hits: [AssistantLibraryTextHit]
    let unsearchableNotices: [String]

    init(hits: [AssistantLibraryTextHit] = [], unsearchableNotices: [String] = []) {
        self.hits = hits
        self.unsearchableNotices = unsearchableNotices
    }
}

// MARK: - Index Progress & Search Models

struct IndexProgress: Equatable, Sendable {
    enum State: Equatable, Sendable {
        case idle
        case indexing
        case paused
    }

    var state: State = .idle
    var completedBooks: Int = 0
    var totalBooks: Int = 0
    var currentBookTitle: String = ""
    var currentBookPage: Int = 0
    var currentBookTotalPages: Int = 0
    var skippedLockedCount: Int = 0
}

struct PageSearchHit: Equatable, Sendable {
    let pageIndex: Int
    let printedLabel: String?
    let matchedText: String
    let matchOffset: Int
    let occurrenceIndex: Int
    let snippet: String
    let highlightRanges: [NSRange]
}

struct UnsearchableBookSummary: Equatable, Sendable {
    let item: LibraryItem
    /// 1-based page numbers.
    let scannedPages: [Int]
    /// 1-based page numbers.
    let notAllowedPages: [Int]
    /// 1-based page numbers.
    let emptyPages: [Int]
    let isLockedSkipped: Bool
    let isUnreadable: Bool

    init(
        item: LibraryItem,
        scannedPages: [Int],
        notAllowedPages: [Int],
        emptyPages: [Int],
        isLockedSkipped: Bool,
        isUnreadable: Bool = false
    ) {
        self.item = item
        self.scannedPages = scannedPages
        self.notAllowedPages = notAllowedPages
        self.emptyPages = emptyPages
        self.isLockedSkipped = isLockedSkipped
        self.isUnreadable = isUnreadable
    }

    var hasActionableGap: Bool {
        isLockedSkipped || isUnreadable || !scannedPages.isEmpty || !notAllowedPages.isEmpty
    }

    var totalUnsearchableCount: Int {
        scannedPages.count + notAllowedPages.count + emptyPages.count
    }

    static func formatPageRanges(_ pages: [Int]) -> String {
        let sorted = Array(Set(pages)).sorted()
        guard !sorted.isEmpty else { return "" }
        var ranges: [String] = []
        var start = sorted[0]
        var end = sorted[0]
        for p in sorted.dropFirst() {
            if p == end + 1 {
                end = p
            } else {
                ranges.append(start == end ? "\(start)" : "\(start)–\(end)")
                start = p
                end = p
            }
        }
        ranges.append(start == end ? "\(start)" : "\(start)–\(end)")
        return ranges.joined(separator: "、")
    }
}

struct BookSearchGroup: Equatable, Sendable {
    let item: LibraryItem
    let hits: [PageSearchHit]
    let unsearchablePages: UnsearchableBookSummary?
    let totalMatchingPages: Int
    let isTruncated: Bool

    init(
        item: LibraryItem,
        hits: [PageSearchHit],
        unsearchablePages: UnsearchableBookSummary?,
        totalMatchingPages: Int? = nil,
        isTruncated: Bool = false
    ) {
        self.item = item
        self.hits = hits
        self.unsearchablePages = unsearchablePages
        self.totalMatchingPages = totalMatchingPages ?? Set(hits.map(\.pageIndex)).count
        self.isTruncated = isTruncated
    }
}

struct LibraryTextSearchResult: Equatable, Sendable {
    var groups: [BookSearchGroup]
    var unsearchable: [UnsearchableBookSummary]
    var totalMatchingBooks: Int
    var totalMatchingPages: Int
    var isTruncated: Bool

    init(
        groups: [BookSearchGroup] = [],
        unsearchable: [UnsearchableBookSummary] = [],
        totalMatchingBooks: Int? = nil,
        totalMatchingPages: Int? = nil,
        isTruncated: Bool = false
    ) {
        self.groups = groups
        self.unsearchable = unsearchable
        self.totalMatchingBooks = totalMatchingBooks ?? groups.count
        self.totalMatchingPages = totalMatchingPages ?? groups.reduce(0) { $0 + Set($1.hits.map(\.pageIndex)).count }
        self.isTruncated = isTruncated
    }
}

// MARK: - Search Page Locator

/// Locates exact match coordinates on a PDF page, supporting short (< 6-char) queries,
/// multi-occurrence disambiguation, line-end hyphens, and spaced OCR-like pages.
@MainActor
enum SearchPageLocator {
    struct Location {
        let page: PDFPage
        let selection: PDFSelection
        let lineRects: [CGRect]
        let bounds: CGRect
    }

    static func locate(hit: PageSearchHit, in document: PDFDocument) -> Location? {
        locate(
            pageIndex: hit.pageIndex,
            quote: hit.matchedText,
            occurrenceIndex: hit.occurrenceIndex,
            matchOffset: hit.matchOffset,
            in: document
        )
    }

    static func locate(
        pageIndex: Int,
        quote: String,
        occurrenceIndex: Int = 0,
        matchOffset: Int? = nil,
        in document: PDFDocument
    ) -> Location? {
        guard pageIndex >= 0, pageIndex < document.pageCount,
              let page = document.page(at: pageIndex) else { return nil }
        let trimmed = quote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let recognized = PageReading.of(page)
        let raw = page.string ?? ""
        let pageText = recognized?.text ?? ScanText.unified(raw)
        guard !pageText.isEmpty else { return nil }

        let candidates = candidateRanges(of: trimmed, in: pageText)
        let chosen: NSRange?
        if candidates.isEmpty {
            chosen = AssistantQuote.range(of: trimmed, in: pageText)
        } else if occurrenceIndex >= 0 && occurrenceIndex < candidates.count {
            chosen = candidates[occurrenceIndex]
        } else if let matchOffset {
            chosen = candidates.min { abs($0.location - matchOffset) < abs($1.location - matchOffset) }
        } else {
            chosen = candidates.first
        }

        guard let range = chosen,
              let selection = recognized?.selection(range, on: page) ?? page.selection(for: range) else {
            return nil
        }

        let pdfRange = recognized?.reading.ranges(of: range).first ?? range
        let lines = selection.selectionsByLine()
        let rects = lines.map { $0.bounds(for: page) }.filter { !$0.isNull && !$0.isEmpty }
        let fallback = WordPreview.bounds(of: pdfRange, on: page, selection: selection)
        let lineRects = rects.isEmpty ? (fallback.isNull ? [] : [fallback]) : rects
        let union = lineRects.reduce(CGRect.null) { $0.union($1) }
        let bounds = union.isNull ? fallback : union
        guard !bounds.isNull, !bounds.isEmpty else { return nil }
        return Location(page: page, selection: selection, lineRects: lineRects, bounds: bounds)
    }

    private static func candidateRanges(of quote: String, in pageText: String) -> [NSRange] {
        let enforceLatinBoundary = SearchPageMatcher.hasLatinEdge(quote)
        let pageNS = pageText as NSString
        let options: NSString.CompareOptions = [.caseInsensitive, .widthInsensitive]

        var direct: [NSRange] = []
        var from = 0
        while from < pageNS.length {
            let found = pageNS.range(of: quote, options: options, range: NSRange(location: from, length: pageNS.length - from))
            if found.location == NSNotFound || found.length == 0 { break }
            from = found.location + max(1, found.length)
            if enforceLatinBoundary, !isASCIIWordBoundary(range: found, in: pageNS) { continue }
            direct.append(found)
        }
        if !direct.isEmpty { return direct }

        let collapsedQuote = quote.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let collapsedBoundary = SearchPageMatcher.hasLatinEdge(collapsedQuote)
        let collapsed = SearchPageMatcher.NormalizedView(rawText: pageText, bridgeLineHyphens: false)
        let collapsedMatches = normalizedRanges(of: collapsedQuote, in: collapsed, requireASCIIBoundary: collapsedBoundary, diacriticInsensitive: false)
        if !collapsedMatches.isEmpty { return collapsedMatches }

        let dehyphenated = SearchPageMatcher.NormalizedView(rawText: pageText, bridgeLineHyphens: true)
        let dehyphenatedMatches = normalizedRanges(of: collapsedQuote, in: dehyphenated, requireASCIIBoundary: collapsedBoundary, diacriticInsensitive: false)
        if !dehyphenatedMatches.isEmpty { return dehyphenatedMatches }

        return normalizedRanges(of: collapsedQuote, in: dehyphenated, requireASCIIBoundary: collapsedBoundary, diacriticInsensitive: true)
    }

    private static func normalizedRanges(
        of needle: String,
        in view: SearchPageMatcher.NormalizedView,
        requireASCIIBoundary: Bool,
        diacriticInsensitive: Bool
    ) -> [NSRange] {
        guard !needle.isEmpty, !view.text.isEmpty else { return [] }
        let hay = view.text as NSString
        var options: NSString.CompareOptions = [.caseInsensitive, .widthInsensitive]
        if diacriticInsensitive { options.insert(.diacriticInsensitive) }
        var ranges: [NSRange] = []
        var from = 0
        while from < hay.length {
            let found = hay.range(of: needle, options: options, range: NSRange(location: from, length: hay.length - from))
            if found.location == NSNotFound || found.length == 0 { break }
            from = found.location + max(1, found.length)
            if requireASCIIBoundary, !isASCIIWordBoundary(range: found, in: hay) { continue }
            if let orig = view.originalRange(for: found) {
                ranges.append(orig)
            }
        }
        return ranges
    }

    private static func isASCIIWordBoundary(range: NSRange, in hay: NSString) -> Bool {
        func isLatinAlphaNum(_ idx: Int) -> Bool {
            guard idx >= 0, idx < hay.length else { return false }
            let u = hay.character(at: idx)
            return (48...57).contains(u)
                || (65...90).contains(u)
                || (97...122).contains(u)
                || (0x00C0...0x024F).contains(u)
                || (0x0300...0x036F).contains(u)
        }
        let checkLeft = isLatinAlphaNum(range.location)
        let checkRight = isLatinAlphaNum(NSMaxRange(range) - 1)
        return (!checkLeft || !isLatinAlphaNum(range.location - 1))
            && (!checkRight || !isLatinAlphaNum(NSMaxRange(range)))
    }
}

// MARK: - Nonisolated Reading-Order Helper for Spaced PDFs

private enum SearchReadingOrder {
    private static let tokenRegex = try! NSRegularExpression(pattern: #"\S+"#)

    private struct Piece {
        let ranges: [NSRange]
        let box: CGRect
    }

    nonisolated static func extractText(of page: PDFPage, raw: String) -> String {
        guard ScanText.isSpaced(raw) else {
            return ScanText.unified(raw)
        }
        guard let all = page.selection(for: NSRange(location: 0, length: raw.utf16.count)) else {
            return ScanText.joined(raw, acrossLines: true).text
        }
        let lineSelections = all.selectionsByLine()
        let lineBoxes = lineSelections.map { $0.bounds(for: page) }
        if ScanText.isUpright(lines: lineBoxes, text: raw) {
            return ReadingOrder.read(raw, rows: []).text
        }

        let ns = raw as NSString
        var lines: [(ranges: [NSRange], box: CGRect)] = []
        for selection in lineSelections {
            for i in 0..<selection.numberOfTextRanges(on: page) {
                let range = selection.range(at: i, on: page)
                guard NSMaxRange(range) <= ns.length else { continue }
                var words: [(range: NSRange, box: CGRect)] = []
                func flush() {
                    guard !words.isEmpty else { return }
                    let box = words.reduce(CGRect.null) { $0.union($1.box) }
                    lines.append((words.map(\.range), box))
                    words.removeAll(keepingCapacity: true)
                }
                for match in tokenRegex.matches(in: raw, range: range) {
                    guard let box = page.selection(for: match.range)?.bounds(for: page), !box.isEmpty else { continue }
                    if let last = words.last, box.minX - last.box.maxX > 1.4 * box.height { flush() }
                    if let last = words.last,
                       abs(box.midY - last.box.midY) > 0.6 * max(box.height, last.box.height) || box.midX < last.box.minX {
                        flush()
                    }
                    words.append((match.range, box))
                }
                flush()
            }
        }
        lines.sort { $0.box.midY > $1.box.midY }

        let rowIndices = ReadingOrder.lines(lines.map(\.box)) { a, b in
            guard let end = lines[a].ranges.last, let start = lines[b].ranges.first else { return 0.6 }
            return ReadingOrder.reach(
                from: ns.character(at: NSMaxRange(end) - 1),
                to: ns.character(at: start.location)
            )
        }
        let rows: [ReadingOrder.Row] = rowIndices.map { group in
            let combinedBox = group.reduce(CGRect.null) { $0.union(lines[$1].box) }
            let combinedRanges = group.flatMap { index -> [NSRange] in
                guard let first = lines[index].ranges.first, let last = lines[index].ranges.last else { return [] }
                return [NSUnionRange(first, last)]
            }
            return ReadingOrder.Row(ranges: combinedRanges, box: combinedBox)
        }.sorted { $0.box.midY > $1.box.midY }

        return ReadingOrder.read(raw, rows: rows).text
    }
}

// MARK: - Background Worker Control

private final class SearchWorkerControl: @unchecked Sendable {
    private let lock = NSLock()
    private var _latestItems: [LibraryItem] = []
    private var _generation: UInt64 = 0
    private var _isPaused = false
    private var _isStopped = false
    private var _hasPendingSync = false
    private var pauseWaiters: [CheckedContinuation<Void, Never>] = []
    private var sleepWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]

    deinit {
        let toResume: [CheckedContinuation<Void, Never>] = lock.withLock {
            let all = pauseWaiters + Array(sleepWaiters.values)
            pauseWaiters.removeAll()
            sleepWaiters.removeAll()
            return all
        }
        for waiter in toResume { waiter.resume() }
    }

    var isPaused: Bool { lock.withLock { _isPaused } }
    var isStopped: Bool { lock.withLock { _isStopped } }

    func updateItems(_ items: [LibraryItem]) -> UInt64 {
        let (waiters, generation): ([CheckedContinuation<Void, Never>], UInt64) = lock.withLock {
            _latestItems = items
            _generation &+= 1
            _hasPendingSync = true
            let all = Array(sleepWaiters.values)
            sleepWaiters.removeAll()
            return (all, _generation)
        }
        for waiter in waiters { waiter.resume() }
        return generation
    }

    func snapshot() -> (items: [LibraryItem], generation: UInt64) {
        lock.withLock {
            _hasPendingSync = false
            return (_latestItems, _generation)
        }
    }

    func itemsSnapshot() -> [LibraryItem] {
        lock.withLock { _latestItems }
    }

    func currentGeneration() -> UInt64 {
        lock.withLock { _generation }
    }

    func hasPendingSync() -> Bool {
        lock.withLock { _hasPendingSync }
    }

    func setPaused(_ paused: Bool) {
        let toResume: [CheckedContinuation<Void, Never>]
        let sleepers: [CheckedContinuation<Void, Never>]
        lock.lock()
        _isPaused = paused
        sleepers = Array(sleepWaiters.values)
        sleepWaiters.removeAll()
        if !paused {
            toResume = pauseWaiters
            pauseWaiters.removeAll()
        } else {
            toResume = []
        }
        lock.unlock()
        for sleeper in sleepers { sleeper.resume() }
        for waiter in toResume { waiter.resume() }
    }

    func stop() {
        let toResume: [CheckedContinuation<Void, Never>]
        let sleepers: [CheckedContinuation<Void, Never>]
        lock.lock()
        _isStopped = true
        _isPaused = false
        sleepers = Array(sleepWaiters.values)
        sleepWaiters.removeAll()
        toResume = pauseWaiters
        pauseWaiters.removeAll()
        lock.unlock()
        for sleeper in sleepers { sleeper.resume() }
        for waiter in toResume { waiter.resume() }
    }

    func waitWhilePaused() async {
        while true {
            let shouldWait = lock.withLock { _isPaused && !_isStopped }
            if !shouldWait { return }
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                lock.lock()
                if _isPaused && !_isStopped {
                    pauseWaiters.append(cont)
                    lock.unlock()
                } else {
                    lock.unlock()
                    cont.resume()
                }
            }
        }
    }

    func interruptibleSleep(milliseconds: Int) async {
        guard milliseconds > 0 else { return }
        let shouldSkip = lock.withLock { _isStopped || _isPaused || _hasPendingSync }
        if shouldSkip { return }

        let sleepID = UUID()
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            lock.lock()
            if _isStopped || _isPaused || _hasPendingSync {
                lock.unlock()
                cont.resume()
                return
            }
            sleepWaiters[sleepID] = cont
            lock.unlock()

            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .milliseconds(milliseconds)) { [weak self] in
                guard let self else { return }
                let waiter = self.lock.withLock {
                    self.sleepWaiters.removeValue(forKey: sleepID)
                }
                waiter?.resume()
            }
        }
    }
}

private final class IndexQueueDocumentCache: @unchecked Sendable {
    private var cachedURL: URL?
    private var cachedDoc: PDFDocument?

    func document(for url: URL) -> PDFDocument? {
        if cachedURL == url, let cachedDoc {
            return cachedDoc
        }
        let doc = PDFDocument(url: url)
        cachedURL = url
        cachedDoc = doc
        return doc
    }

    func clear() {
        cachedURL = nil
        cachedDoc = nil
    }
}

// MARK: - LibrarySearchIndex

@MainActor
final class LibrarySearchIndex {
    static let acBatchPages = 4
    static let batteryBatchPages = 1
    static let acBatchDelayMs = 10
    static let batteryBatchDelayMs = 80

    static func defaultStorageURL(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let custom = environment["DDREADER_SEARCH_INDEX_PATH"]?
            .trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return URL(fileURLWithPath: custom)
        }
        for key in ["DDREADER_LIBRARY_PATH", "DDREADER_HISTORY_PATH"] {
            if let custom = environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
                return URL(fileURLWithPath: custom).deletingLastPathComponent().appendingPathComponent("search-index.sqlite")
            }
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("DDReader/search-index.sqlite")
    }

    let storageURL: URL
    private let powerState: any PowerStateProviding
    private let db: SearchSQLite
    private let expander = SearchWordExpander(dictionary: OfflineDictionary.shared)
    private let control = SearchWorkerControl()
    private let indexQueue = DispatchQueue(label: "DDReader.search-index", qos: .utility)
    private let searchQueue = DispatchQueue(label: "DDReader.search-query", qos: .userInitiated)

    private(set) var progress = IndexProgress()
    var onChange: (() -> Void)?

    private var workerTask: Task<Void, Never>?
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    private var isShutDown = false

    var effectiveBatchPages: Int {
        powerState.isThrottled ? Self.batteryBatchPages : Self.acBatchPages
    }

    init(storageURL: URL = LibrarySearchIndex.defaultStorageURL(),
         powerState: any PowerStateProviding = SystemPowerStateProvider()) {
        self.storageURL = storageURL
        self.powerState = powerState
        self.db = SearchSQLite(storageURL: storageURL)
    }

    // MARK: - Sync & Lifecycle

    func sync(with items: [LibraryItem]) {
        guard !isShutDown else { return }
        _ = control.updateItems(items)
        if !items.isEmpty, progress.state == .idle {
            progress.totalBooks = items.count
            if !control.isPaused {
                progress.state = .indexing
            }
            onChange?()
        }
        ensureWorkerRunning()
    }

    func removeBooks(fingerprints: Set<String>) {
        guard !fingerprints.isEmpty, !isShutDown else { return }
        let db = self.db
        Task { [weak self] in
            await self?.runOnIndexQueue {
                db.removeBooks(fingerprints: fingerprints)
            }
        }
    }

    func renameOrMoveBook(fingerprint: String, itemID: UUID, path: String, fileName: String) {
        guard !isShutDown else { return }
        let db = self.db
        let idString = itemID.uuidString
        Task { [weak self] in
            await self?.runOnIndexQueue {
                db.renameOrMoveBook(fingerprint: fingerprint, itemID: idString, path: path, fileName: fileName)
            }
        }
    }

    func pauseIndexing() {
        control.setPaused(true)
        if progress.state != .paused {
            progress.state = .paused
            onChange?()
        }
    }

    func resumeIndexing() {
        guard !isShutDown else { return }
        control.setPaused(false)
        if workerTask != nil || control.hasPendingSync() {
            progress.state = .indexing
            onChange?()
            ensureWorkerRunning()
        } else {
            progress.state = .idle
            onChange?()
        }
    }

    func waitUntilIdle() async {
        while workerTask != nil || control.hasPendingSync() {
            if isShutDown { return }
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                if workerTask == nil && !control.hasPendingSync() {
                    cont.resume()
                } else {
                    idleWaiters.append(cont)
                }
            }
        }
    }

    func waitUntilFinished() async {
        await waitUntilIdle()
    }

    func flushAndCheckpoint() async {
        let db = self.db
        await runOnIndexQueue {
            db.checkpoint(truncate: false)
        }
    }

    func shutdown() async {
        guard !isShutDown else { return }
        isShutDown = true
        control.stop()
        if let task = workerTask {
            await task.value
        }
        workerTask = nil
        resumeIdleWaiters()
        let db = self.db
        await runOnIndexQueue {
            db.checkpointAndClose()
        }
        progress.state = .idle
        progress.currentBookTitle = ""
        progress.currentBookPage = 0
        progress.currentBookTotalPages = 0
        onChange?()
    }

    // MARK: - Explicit Locked PDF Opt-In

    func indexLockedBook(_ item: LibraryItem, password: String) async -> Bool {
        guard !isShutDown, !password.isEmpty, !item.path.isEmpty else { return false }
        let db = self.db
        let control = self.control
        let powerState = self.powerState
        let url = URL(fileURLWithPath: item.path)

        // Ensure sync row exists first.
        let existingCount = await runOnIndexQueue { () -> Int? in
            guard LibraryFiles.isOnThisMac(url) else { return nil }
            return autoreleasepool {
                guard let pdf = PDFDocument(url: url) else { return nil }
                if pdf.isLocked, !pdf.unlock(withPassword: password) {
                    return nil
                }
                return pdf.pageCount
            }
        }
        guard let pageCount = existingCount else { return false }

        if pageCount == 0 {
            await runOnIndexQueue {
                db.markBookStatus(fingerprint: item.fingerprint, status: "ready", pageCount: 0, lockedOptedIn: 1)
            }
            return true
        }

        let startPage = await runOnIndexQueue { () -> Int in
            let row = db.book(fingerprint: item.fingerprint)
            let resumeAt = min(max(0, row?.indexedPages ?? 0), pageCount)
            let stamp = FileStamp(of: url)
            db.prepareBookForIndexing(
                fingerprint: item.fingerprint,
                itemID: item.id.uuidString,
                path: item.path,
                fileName: item.fileName,
                pageCount: pageCount,
                fileSize: stamp?.size ?? 0,
                mtimeNs: stamp?.modified ?? 0,
                ctimeNs: stamp?.changed ?? 0,
                status: "indexing",
                lockedOptedIn: 1,
                tokenizerVersion: SearchSQLite.currentTokenizerVersion
            )
            return resumeAt
        }

        var nextPage = startPage
        var failed = false

        while nextPage < pageCount && !control.isStopped {
            let throttled = powerState.isThrottled
            let batchSize = throttled ? Self.batteryBatchPages : Self.acBatchPages
            let delayMs = throttled ? Self.batteryBatchDelayMs : Self.acBatchDelayMs
            let endPage = min(pageCount, nextPage + batchSize)
            let range = nextPage..<endPage

            let committed = await runOnIndexQueue { () -> Bool in
                if control.isStopped { return false }
                return autoreleasepool {
                    guard let pdf = PDFDocument(url: url) else { return false }
                    if pdf.isLocked, !pdf.unlock(withPassword: password) { return false }
                    let hint = LanguageDetector.document(pdf, pages: 4, characters: 2000)
                    let hasLabels = Self.hasPageLabels(in: pdf)
                    let records = Self.extractPages(from: pdf, range: range, hasLabels: hasLabels, languageHint: hint)
                    let stamp = FileStamp(of: url)
                    let done = endPage >= pageCount
                    return db.commitBatch(
                        fingerprint: item.fingerprint,
                        pageCount: pageCount,
                        nextIndexedPages: endPage,
                        status: done ? "ready" : "indexing",
                        lockedOptedIn: 1,
                        fileSize: stamp?.size ?? 0,
                        mtimeNs: stamp?.modified ?? 0,
                        ctimeNs: stamp?.changed ?? 0,
                        tokenizerVersion: SearchSQLite.currentTokenizerVersion,
                        pages: records
                    )
                }
            }

            guard committed else {
                failed = true
                break
            }
            nextPage = endPage
            if nextPage < pageCount {
                await control.interruptibleSleep(milliseconds: delayMs)
            }
        }

        if failed || control.isStopped {
            await runOnIndexQueue {
                db.markBookStatus(fingerprint: item.fingerprint, status: "locked_skipped", lockedOptedIn: 0)
            }
            return false
        }

        await refreshProgressFromDB()
        return true
    }

    // MARK: - Two-Phase Search

    func search(_ rawQuery: String, items: [LibraryItem], limit: Int = 50) async -> LibraryTextSearchResult {
        guard !isShutDown else { return LibraryTextSearchResult() }
        let clauses = SearchQueryParser.parse(rawQuery)
        guard !clauses.isEmpty, !items.isEmpty else {
            return LibraryTextSearchResult()
        }

        let db = self.db
        let expander = self.expander
        let itemsSnapshot = items
        let matchExpr = SearchQueryParser.ftsMatchExpression(for: clauses, expander: expander)

        return await runOnSearchQueue {
            let itemByFP = Dictionary(itemsSnapshot.map { ($0.fingerprint, $0) }, uniquingKeysWith: { first, _ in first })
            let fingerprints = itemsSnapshot.map(\.fingerprint)
            let unsearchableMap = db.unsearchablePages(for: fingerprints)

            var unsearchableSummaries: [UnsearchableBookSummary] = []
            var summaryByFP: [String: UnsearchableBookSummary] = [:]
            for item in itemsSnapshot {
                guard let info = unsearchableMap[item.fingerprint] else { continue }
                let allEmpty = info.pageCount > 0 && info.emptyPages.count == info.pageCount
                guard info.isLockedSkipped || info.isUnreadable || !info.scannedPages.isEmpty || !info.notAllowedPages.isEmpty || allEmpty else {
                    continue
                }
                let summary = UnsearchableBookSummary(
                    item: item,
                    scannedPages: info.scannedPages,
                    notAllowedPages: info.notAllowedPages,
                    emptyPages: info.emptyPages,
                    isLockedSkipped: info.isLockedSkipped,
                    isUnreadable: info.isUnreadable
                )
                unsearchableSummaries.append(summary)
                summaryByFP[item.fingerprint] = summary
            }

            guard let matchExpr else {
                return LibraryTextSearchResult(groups: [], unsearchable: unsearchableSummaries)
            }

            let compiled = SearchPageMatcher.compile(clauses: clauses, expander: expander)
            let uncappedPageLimit = 200
            let queryOutcome = db.queryCandidatesFair(
                matchExpr: matchExpr,
                fingerprints: fingerprints,
                bookLimit: limit,
                uncappedPageLimit: uncappedPageLimit
            )
            let perPageHitCap = queryOutcome.isTruncated ? 2 : 24

            struct GroupAccumulator {
                let item: LibraryItem
                var bestRank: Double
                var hits: [PageSearchHit] = []
                var matchedPageCount: Int = 0
                var pageHitCapped: Bool = false
            }

            var grouped: [String: GroupAccumulator] = [:]
            var orderedFPs: [String] = []
            var verifiedPageCount = 0
            var anyPageHitCapped = false

            for candidate in queryOutcome.candidates {
                guard let item = itemByFP[candidate.fingerprint] else { continue }
                let matched = SearchPageMatcher.findHits(compiled: compiled, in: candidate.rawText, maxHits: perPageHitCap)
                guard !matched.hits.isEmpty else { continue }
                verifiedPageCount += 1
                if matched.hasMore { anyPageHitCapped = true }

                var termCounts: [String: Int] = [:]
                var pageHits: [PageSearchHit] = []
                pageHits.reserveCapacity(matched.hits.count)

                for surface in matched.hits {
                    let key = surface.matchedText.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
                    let occ = termCounts[key, default: 0]
                    termCounts[key] = occ + 1

                    let snippet = SearchSnippetBuilder.build(around: surface.range, in: candidate.rawText)
                    pageHits.append(PageSearchHit(
                        pageIndex: candidate.pageIndex,
                        printedLabel: candidate.printedLabel,
                        matchedText: surface.matchedText,
                        matchOffset: surface.range.location,
                        occurrenceIndex: occ,
                        snippet: snippet.text,
                        highlightRanges: snippet.highlightRanges
                    ))
                }

                if grouped[candidate.fingerprint] == nil {
                    grouped[candidate.fingerprint] = GroupAccumulator(
                        item: item,
                        bestRank: candidate.rank,
                        hits: pageHits,
                        matchedPageCount: 1,
                        pageHitCapped: matched.hasMore
                    )
                    orderedFPs.append(candidate.fingerprint)
                } else {
                    grouped[candidate.fingerprint]?.hits.append(contentsOf: pageHits)
                    grouped[candidate.fingerprint]?.matchedPageCount += 1
                    if matched.hasMore {
                        grouped[candidate.fingerprint]?.pageHitCapped = true
                    }
                    if let cur = grouped[candidate.fingerprint]?.bestRank, candidate.rank < cur {
                        grouped[candidate.fingerprint]?.bestRank = candidate.rank
                    }
                }
            }

            let sortedGroups: [BookSearchGroup] = orderedFPs.compactMap { fp in
                guard var acc = grouped[fp] else { return nil }
                acc.hits.sort {
                    $0.pageIndex != $1.pageIndex ? $0.pageIndex < $1.pageIndex : $0.matchOffset < $1.matchOffset
                }
                let bookTotalPages = max(acc.matchedPageCount, queryOutcome.matchingPagesByBook[fp] ?? acc.matchedPageCount)
                let bookTruncated = acc.matchedPageCount < bookTotalPages || acc.pageHitCapped
                return BookSearchGroup(
                    item: acc.item,
                    hits: acc.hits,
                    unsearchablePages: summaryByFP[fp],
                    totalMatchingPages: bookTotalPages,
                    isTruncated: bookTruncated
                )
            }
            .sorted { a, b in
                let ra = grouped[a.item.fingerprint]?.bestRank ?? 0
                let rb = grouped[b.item.fingerprint]?.bestRank ?? 0
                if abs(ra - rb) > 1e-9 { return ra < rb }
                return a.item.lastTouched > b.item.lastTouched
            }

            let displayedGroups = Array(sortedGroups.prefix(limit))
            let truncated = queryOutcome.isTruncated || sortedGroups.count > limit || anyPageHitCapped
            let totalMatchingBooks = queryOutcome.isTruncated
                ? max(sortedGroups.count, queryOutcome.totalMatchingBooks)
                : sortedGroups.count
            let totalMatchingPages = queryOutcome.isTruncated
                ? max(verifiedPageCount, queryOutcome.totalMatchingPages)
                : verifiedPageCount

            return LibraryTextSearchResult(
                groups: displayedGroups,
                unsearchable: unsearchableSummaries,
                totalMatchingBooks: totalMatchingBooks,
                totalMatchingPages: totalMatchingPages,
                isTruncated: truncated
            )
        }
    }

    /// Loads every matching page and occurrence for a single book (triggered by "显示全部").
    func searchAllInBook(_ rawQuery: String, item: LibraryItem) async -> BookSearchGroup {
        guard !isShutDown else {
            return BookSearchGroup(item: item, hits: [], unsearchablePages: nil, totalMatchingPages: 0, isTruncated: false)
        }
        let clauses = SearchQueryParser.parse(rawQuery)
        guard !clauses.isEmpty else {
            return BookSearchGroup(item: item, hits: [], unsearchablePages: nil, totalMatchingPages: 0, isTruncated: false)
        }
        let db = self.db
        let expander = self.expander
        let matchExpr = SearchQueryParser.ftsMatchExpression(for: clauses, expander: expander)

        return await runOnSearchQueue {
            let unsearchableMap = db.unsearchablePages(for: [item.fingerprint])
            let summary: UnsearchableBookSummary?
            if let info = unsearchableMap[item.fingerprint] {
                let allEmpty = info.pageCount > 0 && info.emptyPages.count == info.pageCount
                if info.isLockedSkipped || info.isUnreadable || !info.scannedPages.isEmpty || !info.notAllowedPages.isEmpty || allEmpty {
                    summary = UnsearchableBookSummary(
                        item: item,
                        scannedPages: info.scannedPages,
                        notAllowedPages: info.notAllowedPages,
                        emptyPages: info.emptyPages,
                        isLockedSkipped: info.isLockedSkipped,
                        isUnreadable: info.isUnreadable
                    )
                } else {
                    summary = nil
                }
            } else {
                summary = nil
            }

            guard let matchExpr else {
                return BookSearchGroup(item: item, hits: [], unsearchablePages: summary, totalMatchingPages: 0, isTruncated: false)
            }

            let compiled = SearchPageMatcher.compile(clauses: clauses, expander: expander)
            let candidates = db.queryAllPagesInBook(matchExpr: matchExpr, fingerprint: item.fingerprint)
            var allHits: [PageSearchHit] = []
            var matchedPages = 0

            for candidate in candidates {
                let matched = SearchPageMatcher.findHits(compiled: compiled, in: candidate.rawText, maxHits: 24)
                guard !matched.hits.isEmpty else { continue }
                matchedPages += 1
                var termCounts: [String: Int] = [:]
                for surface in matched.hits {
                    let key = surface.matchedText.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
                    let occ = termCounts[key, default: 0]
                    termCounts[key] = occ + 1
                    let snippet = SearchSnippetBuilder.build(around: surface.range, in: candidate.rawText)
                    allHits.append(PageSearchHit(
                        pageIndex: candidate.pageIndex,
                        printedLabel: candidate.printedLabel,
                        matchedText: surface.matchedText,
                        matchOffset: surface.range.location,
                        occurrenceIndex: occ,
                        snippet: snippet.text,
                        highlightRanges: snippet.highlightRanges
                    ))
                }
            }

            allHits.sort {
                $0.pageIndex != $1.pageIndex ? $0.pageIndex < $1.pageIndex : $0.matchOffset < $1.matchOffset
            }

            return BookSearchGroup(
                item: item,
                hits: allHits,
                unsearchablePages: summary,
                totalMatchingPages: matchedPages,
                isTruncated: false
            )
        }
    }

    func searchForAssistant(_ rawQuery: String, items: [LibraryItem], limit: Int = 12) async -> AssistantLibraryTextSearchResponse {
        let result = await search(rawQuery, items: items, limit: max(limit, 24))
        var hits: [AssistantLibraryTextHit] = []
        for group in result.groups {
            for hit in group.hits {
                hits.append(AssistantLibraryTextHit(
                    fingerprint: group.item.fingerprint,
                    title: group.item.shownTitle,
                    page: hit.pageIndex + 1,
                    quote: hit.matchedText,
                    snippet: hit.snippet
                ))
                if hits.count >= limit { break }
            }
            if hits.count >= limit { break }
        }

        let notices = result.unsearchable.compactMap { summary -> String? in
            if summary.isLockedSkipped {
                return tr("《\(summary.item.shownTitle)》为加密 PDF，尚未建立全文索引")
            }
            if summary.isUnreadable {
                return tr("《\(summary.item.shownTitle)》当前无法读取，未建立全文索引")
            }
            let combined = summary.scannedPages + summary.notAllowedPages
            guard !combined.isEmpty else { return nil }
            let formatted = UnsearchableBookSummary.formatPageRanges(combined)
            return tr("《\(summary.item.shownTitle)》有 \(combined.count) 页无法搜索（\(formatted)）")
        }
        return AssistantLibraryTextSearchResponse(hits: hits, unsearchableNotices: notices)
    }

    // MARK: - Background Worker Loop

    private func ensureWorkerRunning() {
        guard workerTask == nil, !isShutDown else { return }
        workerTask = Task { [weak self] in
            await self?.runWorkerLoop()
        }
    }

    private func runWorkerLoop() async {
        defer {
            workerTask = nil
            resumeIdleWaiters()
        }

        while !control.isStopped {
            let snapshot = control.snapshot()
            let syncOutcome = await runOnIndexQueue {
                self.db.syncBooks(snapshot.items, currentTokenizerVersion: SearchSQLite.currentTokenizerVersion)
            }
            let rows = syncOutcome.books
            let itemByFP = Dictionary(snapshot.items.map { ($0.fingerprint, $0) }, uniquingKeysWith: { first, _ in first })

            let queue = rows.filter { $0.status == "pending" || $0.status == "indexing" }
            let skippedLocked = rows.filter { $0.status == "locked_skipped" }.count
            let completedInitial = rows.filter { $0.status == "ready" }.count
            let total = rows.count

            updateProgress { p in
                p.totalBooks = total
                p.completedBooks = completedInitial
                p.skippedLockedCount = skippedLocked
                if queue.isEmpty && !control.hasPendingSync() {
                    p.state = control.isPaused ? .paused : .idle
                    p.currentBookTitle = ""
                    p.currentBookPage = 0
                    p.currentBookTotalPages = 0
                } else {
                    p.state = control.isPaused ? .paused : .indexing
                }
            }

            if queue.isEmpty {
                if control.hasPendingSync() { continue }
                break
            }

            var completedBooks = completedInitial
            var currentSkipped = skippedLocked
            var restartSync = false

            for bookRow in queue {
                if control.isStopped { break }
                if control.currentGeneration() != snapshot.generation || control.hasPendingSync() {
                    restartSync = true
                    break
                }
                await control.waitWhilePaused()
                if control.isStopped { break }
                if control.currentGeneration() != snapshot.generation || control.hasPendingSync() {
                    restartSync = true
                    break
                }

                guard let item = itemByFP[bookRow.fingerprint], !item.path.isEmpty else { continue }
                let title = item.shownTitle
                let url = URL(fileURLWithPath: item.path)

                // Inspect PDF header and page count on background queue.
                enum BookOpenResult: Sendable {
                    case ready(pageCount: Int, startPage: Int, hint: String?, hasLabels: Bool)
                    case locked
                    case unavailable
                    case emptyBook
                }

                let openResult = await runOnIndexQueue { () -> BookOpenResult in
                    guard LibraryFiles.isOnThisMac(url) else { return .unavailable }
                    return autoreleasepool {
                        guard let pdf = PDFDocument(url: url) else {
                            return .unavailable
                        }
                        if pdf.isLocked {
                            return .locked
                        }
                        let pageCount = pdf.pageCount
                        if pageCount <= 0 {
                            return .emptyBook
                        }
                        let start = min(max(0, bookRow.indexedPages), pageCount)
                        let hint = LanguageDetector.document(pdf, pages: 4, characters: 2000)
                        let hasLabels = Self.hasPageLabels(in: pdf)
                        return .ready(pageCount: pageCount, startPage: start, hint: hint, hasLabels: hasLabels)
                    }
                }

                switch openResult {
                case .locked:
                    let markedLocked = await runOnIndexQueue {
                        self.db.markLockedSkippedIfNotOptedIn(fingerprint: bookRow.fingerprint)
                    }
                    if markedLocked {
                        currentSkipped += 1
                        updateProgress { p in
                            p.skippedLockedCount = currentSkipped
                        }
                    } else {
                        let counts = await refreshProgressFromDB()
                        completedBooks = counts.completed
                        currentSkipped = counts.skipped
                    }
                    continue

                case .unavailable:
                    await runOnIndexQueue {
                        self.db.markBookStatus(fingerprint: bookRow.fingerprint, status: "unreadable")
                    }
                    continue

                case .emptyBook:
                    await runOnIndexQueue {
                        self.db.markBookStatus(fingerprint: bookRow.fingerprint, status: "ready", pageCount: 0)
                    }
                    completedBooks += 1
                    updateProgress { p in
                        p.completedBooks = completedBooks
                    }
                    continue

                case let .ready(pageCount, startPage, hint, hasLabels):
                    if startPage >= pageCount {
                        await runOnIndexQueue {
                            self.db.markBookStatus(fingerprint: bookRow.fingerprint, status: "ready", pageCount: pageCount)
                        }
                        completedBooks += 1
                        updateProgress { p in
                            p.completedBooks = completedBooks
                        }
                        continue
                    }

                    updateProgress { p in
                        if !self.control.isPaused {
                            p.state = .indexing
                            p.currentBookTitle = title
                            p.currentBookPage = startPage
                            p.currentBookTotalPages = pageCount
                        }
                    }

                    var nextPage = startPage
                    var bookAborted = false
                    let docCache = IndexQueueDocumentCache()

                    while nextPage < pageCount && !control.isStopped {
                        if control.currentGeneration() != snapshot.generation || control.hasPendingSync() {
                            restartSync = true
                            bookAborted = true
                            break
                        }
                        await control.waitWhilePaused()
                        if control.isStopped {
                            bookAborted = true
                            break
                        }
                        if control.currentGeneration() != snapshot.generation || control.hasPendingSync() {
                            restartSync = true
                            bookAborted = true
                            break
                        }

                        // Poll PowerStateProviding before each batch.
                        let throttled = powerState.isThrottled
                        let batchPages = throttled ? Self.batteryBatchPages : Self.acBatchPages
                        let delayMs = throttled ? Self.batteryBatchDelayMs : Self.acBatchDelayMs
                        let endPage = min(pageCount, nextPage + batchPages)
                        let batchRange = nextPage..<endPage

                        enum BatchOutcome: Sendable {
                            case committed(Int)
                            case pausedOrStopped
                            case failed
                        }

                        let outcome = await runOnIndexQueue { () -> BatchOutcome in
                            if self.control.isPaused || self.control.isStopped {
                                docCache.clear()
                                return .pausedOrStopped
                            }
                            return autoreleasepool {
                                guard let pdf = docCache.document(for: url), !pdf.isLocked else {
                                    docCache.clear()
                                    return .failed
                                }
                                let pages = Self.extractPages(from: pdf, range: batchRange, hasLabels: hasLabels, languageHint: hint)
                                // Release cached PDFDocument periodically on large books to cap PDFKit memory.
                                if endPage >= pageCount || endPage % 32 == 0 {
                                    docCache.clear()
                                }
                                if self.control.isPaused || self.control.isStopped {
                                    return .pausedOrStopped
                                }
                                let stamp = FileStamp(of: url)
                                let finishedBook = endPage >= pageCount
                                let ok = self.db.commitBatch(
                                    fingerprint: bookRow.fingerprint,
                                    pageCount: pageCount,
                                    nextIndexedPages: endPage,
                                    status: finishedBook ? "ready" : "indexing",
                                    lockedOptedIn: bookRow.lockedOptedIn,
                                    fileSize: stamp?.size ?? 0,
                                    mtimeNs: stamp?.modified ?? 0,
                                    ctimeNs: stamp?.changed ?? 0,
                                    tokenizerVersion: SearchSQLite.currentTokenizerVersion,
                                    pages: pages
                                )
                                return ok ? .committed(endPage) : .failed
                            }
                        }

                        switch outcome {
                        case .pausedOrStopped:
                            continue
                        case .failed:
                            await runOnIndexQueue {
                                self.db.markBookStatus(fingerprint: bookRow.fingerprint, status: "unreadable")
                            }
                            bookAborted = true
                        case let .committed(committedEnd):
                            nextPage = committedEnd
                            updateProgress { p in
                                guard !self.control.isPaused else { return }
                                p.currentBookTitle = title
                                p.currentBookPage = committedEnd
                                p.currentBookTotalPages = pageCount
                            }
                        }

                        if bookAborted { break }
                        if nextPage < pageCount {
                            await control.interruptibleSleep(milliseconds: delayMs)
                        }
                    }

                    if !bookAborted && nextPage >= pageCount {
                        completedBooks += 1
                        updateProgress { p in
                            p.completedBooks = completedBooks
                        }
                    }
                }
            }

            if restartSync || control.hasPendingSync() {
                continue
            }

            if !control.isStopped {
                updateProgress { p in
                    p.state = control.isPaused ? .paused : .idle
                    p.currentBookTitle = ""
                    p.currentBookPage = 0
                    p.currentBookTotalPages = 0
                }
            }
            break
        }
    }

    @discardableResult
    private func refreshProgressFromDB() async -> (completed: Int, skipped: Int) {
        let items = control.itemsSnapshot()
        let rows = await runOnIndexQueue {
            self.db.syncBooks(items, currentTokenizerVersion: SearchSQLite.currentTokenizerVersion).books
        }
        let completed = rows.filter { $0.status == "ready" }.count
        let skipped = rows.filter { $0.status == "locked_skipped" }.count
        updateProgress { p in
            p.totalBooks = rows.count
            p.completedBooks = completed
            p.skippedLockedCount = skipped
        }
        return (completed, skipped)
    }

    private func updateProgress(_ mutate: (inout IndexProgress) -> Void) {
        var next = progress
        mutate(&next)
        if next != progress {
            progress = next
            onChange?()
        }
    }

    private func resumeIdleWaiters() {
        let waiters = idleWaiters
        idleWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    // MARK: - Queue Dispatch & PDF Extraction Helpers

    private func runOnIndexQueue<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { cont in
            indexQueue.async {
                cont.resume(returning: work())
            }
        }
    }

    private func runOnSearchQueue<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { cont in
            searchQueue.async {
                autoreleasepool {
                    cont.resume(returning: work())
                }
            }
        }
    }

    nonisolated private static func hasPageLabels(in pdf: PDFDocument) -> Bool {
        guard let catalog = pdf.documentRef?.catalog else { return false }
        return CGPDFDictionaryGetDictionary(catalog, "PageLabels", nil)
    }

    nonisolated private static func extractPages(
        from pdf: PDFDocument,
        range: Range<Int>,
        hasLabels: Bool,
        languageHint: String?
    ) -> [SearchSQLite.IndexedPageInput] {
        var out: [SearchSQLite.IndexedPageInput] = []
        out.reserveCapacity(range.count)
        let allowsCopying = pdf.allowsCopying

        for pageIndex in range {
            guard let page = pdf.page(at: pageIndex) else {
                out.append(SearchSQLite.IndexedPageInput(
                    pageIndex: pageIndex,
                    printedLabel: nil,
                    pageState: "empty",
                    rawText: "",
                    words: "",
                    cjkGrams: "",
                    cjkChars: ""
                ))
                continue
            }

            let printedLabel = hasLabels ? page.label : nil
            let raw = page.string ?? ""
            let extracted = SearchReadingOrder.extractText(of: page, raw: raw)
            let hasNonWhitespace = extracted.unicodeScalars.contains { !$0.properties.isWhitespace }

            if hasNonWhitespace {
                let tokenized = SearchTokenizer.tokenizePage(extracted, languageHint: languageHint)
                out.append(SearchSQLite.IndexedPageInput(
                    pageIndex: pageIndex,
                    printedLabel: printedLabel,
                    pageState: "text",
                    rawText: extracted,
                    words: tokenized.words,
                    cjkGrams: tokenized.cjkGrams,
                    cjkChars: tokenized.cjkChars
                ))
            } else if !allowsCopying {
                out.append(SearchSQLite.IndexedPageInput(
                    pageIndex: pageIndex,
                    printedLabel: printedLabel,
                    pageState: "not_allowed",
                    rawText: "",
                    words: "",
                    cjkGrams: "",
                    cjkChars: ""
                ))
            } else if (page.pageRef.map(PagePicture.dots(on:)) ?? 0) >= PagePicture.scanSize {
                out.append(SearchSQLite.IndexedPageInput(
                    pageIndex: pageIndex,
                    printedLabel: printedLabel,
                    pageState: "scanned_unread",
                    rawText: "",
                    words: "",
                    cjkGrams: "",
                    cjkChars: ""
                ))
            } else {
                out.append(SearchSQLite.IndexedPageInput(
                    pageIndex: pageIndex,
                    printedLabel: printedLabel,
                    pageState: "empty",
                    rawText: "",
                    words: "",
                    cjkGrams: "",
                    cjkChars: ""
                ))
            }
        }
        return out
    }
}
