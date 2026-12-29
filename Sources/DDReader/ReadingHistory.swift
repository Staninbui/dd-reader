import CryptoKit
import PDFKit

struct ReadingAnchor: Codable, Equatable, Sendable {
    let quote: String
    let prefix: String
    let suffix: String
    let columnFractionX: Double
}

struct ReadingLocation: Codable, Equatable, Sendable {
    let pageIndex: Int
    let pointX: Double
    let pointY: Double
    let fractionX: Double
    let fractionY: Double
    let scale: Double
    let fitsWidth: Bool
    let chapterY: Double?
    let anchor: ReadingAnchor?
    var column: ColumnPosition? = nil

    func isClose(to other: ReadingLocation) -> Bool {
        column == other.column && pageIndex == other.pageIndex &&
            fitsWidth == other.fitsWidth &&
            abs(scale - other.scale) < 0.0005 &&
            abs(pointX - other.pointX) < 1 &&
            abs(pointY - other.pointY) < 1 &&
            abs(fractionX - other.fractionX) < 0.005 &&
            abs(fractionY - other.fractionY) < 0.005
    }
}

struct ReadingRecord: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    var fingerprint: String
    var displayName: String
    var lastPath: String
    var bookmarkData: Data?
    var pageCount: Int
    var location: ReadingLocation
    var lastOpenedAt: Date
}

enum RelinkReason: Equatable, Sendable {
    case missingFile
    case authorizationFailed
}

enum ResolutionResult: Sendable {
    case resolved(url: URL, refreshedBookmark: Data?, securityScoped: Bool)
    case missing(record: ReadingRecord)
    case authorizationFailed(record: ReadingRecord)
}

enum ResumeOutcome: Equatable, Sendable {
    case fresh
    case restored
    case relocatedByAnchor(pageNumber: Int)
    case ambiguousAnchor(matchCount: Int)
    case missingAnchor
}

enum OpenRecordOutcome: Equatable, Sendable {
    case opened(ResumeOutcome)
    case needsRelink(record: ReadingRecord, reason: RelinkReason)
}

protocol BookmarkResolving: Sendable {
    func createBookmark(for url: URL) -> Data?
    func resolve(record: ReadingRecord) -> ResolutionResult
}

struct SystemBookmarkResolver: BookmarkResolving {
    private static var isSandboxed: Bool {
        ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
    }

    func createBookmark(for url: URL) -> Data? {
        let options: URL.BookmarkCreationOptions = Self.isSandboxed ? [.withSecurityScope] : []
        return try? url.bookmarkData(options: options, includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    func resolve(record: ReadingRecord) -> ResolutionResult {
        if let data = record.bookmarkData {
            var stale = false
            let options: URL.BookmarkResolutionOptions = Self.isSandboxed
                ? [.withoutUI, .withSecurityScope]
                : [.withoutUI]
            do {
                let url = try URL(resolvingBookmarkData: data, options: options, relativeTo: nil, bookmarkDataIsStale: &stale)
                var accessed = false
                if Self.isSandboxed {
                    accessed = url.startAccessingSecurityScopedResource()
                    if !accessed {
                        return .authorizationFailed(record: record)
                    }
                }
                if FileManager.default.fileExists(atPath: url.path) {
                    if FileManager.default.isReadableFile(atPath: url.path) {
                        let refreshed = stale ? createBookmark(for: url) : nil
                        return .resolved(url: url, refreshedBookmark: refreshed, securityScoped: accessed)
                    }
                    if accessed { url.stopAccessingSecurityScopedResource() }
                    return .authorizationFailed(record: record)
                }
                if accessed { url.stopAccessingSecurityScopedResource() }
            } catch let error as NSError {
                if error.domain == NSCocoaErrorDomain &&
                    (error.code == NSFileReadNoPermissionError || error.code == NSFileNoSuchFileError) {
                    if error.code == NSFileReadNoPermissionError {
                        return .authorizationFailed(record: record)
                    }
                } else if error.domain == NSPOSIXErrorDomain &&
                    (error.code == Int(EACCES) || error.code == Int(EPERM)) {
                    return .authorizationFailed(record: record)
                }
            }
        }

        let fallbackURL = URL(fileURLWithPath: record.lastPath)
        if FileManager.default.fileExists(atPath: fallbackURL.path) {
            if FileManager.default.isReadableFile(atPath: fallbackURL.path) {
                return .resolved(url: fallbackURL, refreshedBookmark: createBookmark(for: fallbackURL), securityScoped: false)
            }
            return .authorizationFailed(record: record)
        }
        return .missing(record: record)
    }
}

private struct HistoryPayload: Codable {
    var version: Int = 1
    var records: [ReadingRecord]
}

@MainActor
final class ReadingHistory: NSObject {
    /// Exact places are kept for this many files. The library remembers the page of all of them.
    static let maxRecords = 300

    let storageURL: URL
    let bookmarkResolver: any BookmarkResolving
    var debounceInterval: TimeInterval
    private(set) var records: [ReadingRecord] = []
    private(set) var writeCount = 0
    /// Where the reader was in the open book before opening it this time. Nil for a new book.
    private(set) var earlierVisit: EarlierVisit?
    var onChange: (() -> Void)?

    private final class AttachedReader {
        weak var reader: Reader?
        weak var clip: NSClipView?

        init(reader: Reader) {
            self.reader = reader
        }
    }

    private var attached: [AttachedReader] = []
    /// Resolves the last-active reader when multiple panes show the same book.
    var activeReader: (@MainActor () -> Reader?)?
    private var pendingSave: DispatchWorkItem?
    private var suppressTracking = false
    private var lastPersistedByID: [UUID: ReadingLocation] = [:]

    static func defaultStorageURL() -> URL {
        if let custom = ProcessInfo.processInfo.environment["DDREADER_HISTORY_PATH"], !custom.isEmpty {
            return URL(fileURLWithPath: custom)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("DDReader/reading-history.json")
    }

    init(storageURL: URL, bookmarkResolver: any BookmarkResolving = SystemBookmarkResolver(),
         debounceInterval: TimeInterval = 0.65) {
        self.storageURL = storageURL
        self.bookmarkResolver = bookmarkResolver
        self.debounceInterval = debounceInterval
        super.init()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    private func pruneAttached() {
        attached.removeAll { $0.reader == nil }
    }

    private var resolvedActiveReader: Reader? {
        pruneAttached()
        if let explicit = activeReader?() { return explicit }
        let live = attached.compactMap(\.reader)
        return live.count == 1 ? live[0] : live.first
    }

    func attach(to reader: Reader) {
        pruneAttached()
        if !attached.contains(where: { $0.reader === reader }) {
            attached.append(AttachedReader(reader: reader))
            let center = NotificationCenter.default
            for name in [Notification.Name.PDFViewDocumentChanged, .PDFViewPageChanged, .PDFViewScaleChanged] {
                center.addObserver(self, selector: #selector(viewportDidChange(_:)), name: name, object: reader.view)
            }
        }
        observeScroll(for: reader)
    }

    func detach(_ reader: Reader) {
        let center = NotificationCenter.default
        center.removeObserver(self, name: .PDFViewDocumentChanged, object: reader.view)
        center.removeObserver(self, name: .PDFViewPageChanged, object: reader.view)
        center.removeObserver(self, name: .PDFViewScaleChanged, object: reader.view)
        for entry in attached where entry.reader === reader {
            if let clip = entry.clip {
                center.removeObserver(self, name: NSView.boundsDidChangeNotification, object: clip)
            }
        }
        attached.removeAll { $0.reader == nil || $0.reader === reader }
    }

    private func observeScroll(for reader: Reader) {
        guard let entry = attached.first(where: { $0.reader === reader }) else { return }
        guard let current = reader.view.documentView?.enclosingScrollView?.contentView, current !== entry.clip else { return }
        let center = NotificationCenter.default
        if let oldClip = entry.clip {
            center.removeObserver(self, name: NSView.boundsDidChangeNotification, object: oldClip)
        }
        entry.clip = current
        current.postsBoundsChangedNotifications = true
        center.addObserver(self, selector: #selector(viewportDidChange(_:)), name: NSView.boundsDidChangeNotification, object: current)
    }

    @objc private func viewportDidChange(_ notification: Notification) {
        pruneAttached()
        let obj = notification.object as AnyObject?
        let matching = attached.first { entry in
            guard let reader = entry.reader else { return false }
            return reader.view === obj || entry.clip === obj
        }
        guard let reader = matching?.reader else { return }
        observeScroll(for: reader)
        guard !suppressTracking,
              !reader.search.isActive, !reader.navigatingSearch, !reader.isResizingViewport,
              reader.currentRecordID != nil, reader.view.document != nil else { return }
        scheduleSave()
    }

    private func scheduleSave() {
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.commitCurrent(force: false)
            }
        }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + debounceInterval, execute: work)
    }

    func flushCurrent() {
        pendingSave?.cancel()
        pendingSave = nil
        commitCurrent(force: true)
    }

    private func commitCurrent(force: Bool) {
        pruneAttached()
        guard !suppressTracking else { return }
        let liveReaders = attached.compactMap(\.reader)
        guard !liveReaders.isEmpty else { return }

        let active = resolvedActiveReader
        var seenRecordIDs: [UUID] = []
        for reader in liveReaders {
            if let id = reader.currentRecordID, !seenRecordIDs.contains(id) {
                seenRecordIDs.append(id)
            }
        }

        var didPersist = false
        for recordID in seenRecordIDs {
            let candidates = liveReaders.filter { $0.currentRecordID == recordID }
            let owner: Reader
            if let active, active.currentRecordID == recordID {
                owner = active
            } else if candidates.count == 1 {
                owner = candidates[0]
            } else {
                // Multiple panes share this book and another pane is currently active: never overwrite it.
                continue
            }
            guard !owner.search.isActive, !owner.navigatingSearch,
                  let index = records.firstIndex(where: { $0.id == recordID }),
                  let location = Self.captureLocation(from: owner) else { continue }
            let unchanged = lastPersistedByID[recordID]?.isClose(to: location) == true
            if !force && unchanged { continue }
            records[index].location = location
            records[index].lastOpenedAt = Date()
            if let doc = owner.view.document {
                records[index].pageCount = doc.pageCount
            }
            lastPersistedByID[recordID] = location
            didPersist = true
        }
        if didPersist || (force && !FileManager.default.fileExists(atPath: storageURL.path) && !seenRecordIDs.isEmpty) {
            sortAndTrim()
            saveNow()
            onChange?()
        }
    }

    func load() {
        guard FileManager.default.fileExists(atPath: storageURL.path) else {
            records = []
            lastPersistedByID = [:]
            onChange?()
            return
        }
        do {
            let data = try Data(contentsOf: storageURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let payload = try decoder.decode(HistoryPayload.self, from: data)
            records = payload.records
            sortAndTrim()
            lastPersistedByID = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0.location) })
            onChange?()
        } catch {
            if error is DecodingError {
                let backup = storageURL.deletingPathExtension()
                    .appendingPathExtension("unreadable-\(UUID().uuidString).json")
                try? FileManager.default.moveItem(at: storageURL, to: backup)
            }
            records = []
            lastPersistedByID = [:]
        }
    }

    func saveNow() {
        do {
            let dir = storageURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(HistoryPayload(version: 1, records: records))
            try data.write(to: storageURL, options: .atomic)
            writeCount += 1
        } catch {
            // Keep reading resilient if disk write fails.
        }
    }

    func remove(id: UUID) { remove(ids: [id]) }

    func remove(ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        pendingSave?.cancel()
        pendingSave = nil
        records.removeAll { ids.contains($0.id) }
        for id in ids { lastPersistedByID.removeValue(forKey: id) }
        pruneAttached()
        for entry in attached {
            if let current = entry.reader?.currentRecordID, ids.contains(current) {
                entry.reader?.clearCurrentRecordAssociation()
            }
        }
        saveNow()
        onChange?()
    }

    func clearAll() {
        pendingSave?.cancel()
        pendingSave = nil
        records.removeAll()
        lastPersistedByID.removeAll()
        pruneAttached()
        for entry in attached {
            entry.reader?.clearCurrentRecordAssociation()
        }
        saveNow()
        onChange?()
    }

    func matchRecord(for url: URL, fingerprint: String, relinking recordID: UUID?) -> (record: ReadingRecord, contentChanged: Bool)? {
        if let recordID, let existing = records.first(where: { $0.id == recordID }) {
            return (existing, existing.fingerprint != fingerprint)
        }
        if let exact = records.first(where: { $0.fingerprint == fingerprint }) {
            return (exact, false)
        }
        let targetPath = url.standardizedFileURL.path
        if let samePath = records.first(where: { URL(fileURLWithPath: $0.lastPath).standardizedFileURL.path == targetPath }) {
            return (samePath, true)
        }
        // Only a file that left its place can have moved to this one. Asking every bookmark is slow.
        for rec in records where rec.bookmarkData != nil && !FileManager.default.fileExists(atPath: rec.lastPath) {
            if case let .resolved(resolvedURL, _, accessed) = bookmarkResolver.resolve(record: rec) {
                defer { if accessed { resolvedURL.stopAccessingSecurityScopedResource() } }
                if resolvedURL.standardizedFileURL.path == targetPath {
                    return (rec, true)
                }
            }
        }
        return nil
    }

    func registerOpened(url: URL, fingerprint: String, pageCount: Int,
                        relinking recordID: UUID?, reader: Reader) -> (recordID: UUID, outcome: ResumeOutcome, previousFingerprint: String?) {
        attach(to: reader)
        suppressTracking = true
        defer { suppressTracking = false }

        let matched = matchRecord(for: url, fingerprint: fingerprint, relinking: recordID)
        let alreadyOpenElsewhere = attached.contains {
            $0.reader !== reader && $0.reader?.currentFingerprint == fingerprint
        }
        if !alreadyOpenElsewhere {
            earlierVisit = matched.map {
                EarlierVisit(fingerprint: fingerprint, page: $0.record.location.pageIndex + 1, at: $0.record.lastOpenedAt)
            }
        }
        let bookmark = bookmarkResolver.createBookmark(for: url)
        let outcome: ResumeOutcome
        let activeID: UUID
        var previousFingerprint: String?

        if let (existing, contentChanged) = matched {
            if contentChanged {
                previousFingerprint = existing.fingerprint
            }
            outcome = Self.apply(existing, contentChanged: contentChanged, to: reader)
            activeID = existing.id
            // Deduplicate if relinking merged into another record's fingerprint.
            records.removeAll { $0.id != activeID && $0.fingerprint == fingerprint }
            let location = Self.captureLocation(from: reader) ?? existing.location
            let updated = ReadingRecord(
                id: activeID,
                fingerprint: fingerprint,
                displayName: url.lastPathComponent,
                lastPath: url.standardizedFileURL.path,
                bookmarkData: bookmark ?? existing.bookmarkData,
                pageCount: pageCount,
                location: location,
                lastOpenedAt: Date()
            )
            if let idx = records.firstIndex(where: { $0.id == activeID }) {
                records[idx] = updated
            } else {
                records.insert(updated, at: 0)
            }
            lastPersistedByID[activeID] = location
        } else {
            outcome = .fresh
            activeID = UUID()
            let location = Self.captureLocation(from: reader) ?? ReadingLocation(
                pageIndex: 0, pointX: 0, pointY: 0, fractionX: 0.5, fractionY: 0.5,
                scale: Double(reader.view.scaleFactor), fitsWidth: reader.fitsWidth,
                chapterY: nil, anchor: nil
            )
            let created = ReadingRecord(
                id: activeID,
                fingerprint: fingerprint,
                displayName: url.lastPathComponent,
                lastPath: url.standardizedFileURL.path,
                bookmarkData: bookmark,
                pageCount: pageCount,
                location: location,
                lastOpenedAt: Date()
            )
            records.insert(created, at: 0)
            lastPersistedByID[activeID] = location
        }

        sortAndTrim()
        saveNow()
        onChange?()
        return (activeID, outcome, previousFingerprint)
    }

    func updateBookmark(for id: UUID, url: URL, bookmark: Data?) {
        guard let idx = records.firstIndex(where: { $0.id == id }) else { return }
        records[idx].displayName = url.lastPathComponent
        records[idx].lastPath = url.standardizedFileURL.path
        if let bookmark { records[idx].bookmarkData = bookmark }
        saveNow()
        onChange?()
    }

    func resolve(_ record: ReadingRecord) -> ResolutionResult {
        bookmarkResolver.resolve(record: record)
    }

    func displayLabel(for record: ReadingRecord) -> String {
        let duplicates = records.filter { $0.displayName == record.displayName }.count
        guard duplicates > 1 else { return record.displayName }
        let parent = URL(fileURLWithPath: record.lastPath).deletingLastPathComponent().lastPathComponent
        return parent.isEmpty ? record.displayName : "\(record.displayName) (\(parent))"
    }

    private func sortAndTrim() {
        records.sort { $0.lastOpenedAt > $1.lastOpenedAt }
        if records.count > Self.maxRecords {
            records.removeSubrange(Self.maxRecords...)
        }
    }

    /// Reads the whole file, which takes a while for a long scan: the app goes through
    /// `FileFingerprints`, which remembers it. Throws when `stop` says so between two pieces.
    nonisolated static func fingerprint(of url: URL, stop: () -> Bool = { false }) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        var more = true
        while more {
            if stop() { throw CancellationError() }
            // Each piece is let go before the next, or all of the file would pile up in memory.
            more = try autoreleasepool {
                guard let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty else { return false }
                hasher.update(data: chunk)
                return true
            }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func captureLocation(from reader: Reader) -> ReadingLocation? {
        let view = reader.view
        guard let doc = view.document, let page = view.currentPage,
              page.document === doc, view.bounds.width > 0, view.bounds.height > 0 else { return nil }
        let visible = view.convert(page.bounds(for: view.displayBox), from: page).intersection(view.bounds)
        guard !visible.isNull else { return nil }
        let center = CGPoint(x: visible.midX, y: visible.midY)
        let point = view.convert(center, to: page)
        let fraction = CGPoint(x: center.x / view.bounds.width, y: center.y / view.bounds.height)
        let anchor = DocumentAnchor.captureAnchor(on: page, around: point, visibleInView: visible, reader: reader)
        return ReadingLocation(
            pageIndex: doc.index(for: page),
            pointX: Double(point.x),
            pointY: Double(point.y),
            fractionX: Double(fraction.x),
            fractionY: Double(fraction.y),
            scale: Double(view.scaleFactor),
            fitsWidth: reader.fitsWidth,
            chapterY: reader.navigation.chapterY.map { Double($0) },
            anchor: anchor,
            column: reader.currentColumn()
        )
    }

    static func apply(_ record: ReadingRecord, contentChanged: Bool, to reader: Reader) -> ResumeOutcome {
        let view = reader.view
        guard let doc = view.document, doc.pageCount > 0 else { return .fresh }
        let loc = record.location

        func restoreZoom() {
            if loc.fitsWidth {
                reader.fitWidth()
            } else {
                reader.fitsWidth = false
                let clamped = max(view.minScaleFactor, min(view.maxScaleFactor, CGFloat(loc.scale)))
                view.scaleFactor = clamped
            }
        }

        func scrollPoint(_ point: CGPoint, on page: PDFPage, toFraction fraction: CGPoint, chapterY: CGFloat?) {
            view.go(to: page)
            view.layoutSubtreeIfNeeded()
            if let clip = view.documentView?.enclosingScrollView?.contentView {
                let target = CGPoint(x: fraction.x * view.bounds.width, y: fraction.y * view.bounds.height)
                let actual = clip.convert(view.convert(point, from: page), from: view)
                let desired = clip.convert(target, from: view)
                let rect = clip.bounds.offsetBy(dx: actual.x - desired.x, dy: actual.y - desired.y)
                clip.scroll(to: clip.constrainBoundsRect(rect).origin)
                clip.enclosingScrollView?.reflectScrolledClipView(clip)
            }
            reader.navigation.syncLocation(page: page, chapterY: chapterY)
        }

        if contentChanged {
            restoreZoom()
            if let anchor = loc.anchor {
                switch DocumentAnchor.locateAnchor(anchor, in: doc, reader: reader) {
                case let .unique(pageIndex, bounds):
                    guard let page = doc.page(at: pageIndex) else { return .missingAnchor }
                    let point = CGPoint(x: bounds.midX, y: bounds.midY)
                    let fraction = CGPoint(x: CGFloat(loc.fractionX), y: CGFloat(loc.fractionY))
                    scrollPoint(point, on: page, toFraction: fraction, chapterY: bounds.maxY)
                    view.showNotice(tr("文档内容已变动，已按原文定位到第 \(pageIndex + 1) 页"))
                    return .relocatedByAnchor(pageNumber: pageIndex + 1)
                case let .ambiguous(count, _):
                    if let first = doc.page(at: 0) {
                        view.go(to: first)
                        reader.navigation.syncLocation(page: first, chapterY: nil)
                    }
                    view.showNotice(tr("文档内容已变动，原引文出现 \(count) 处无法唯一定位，已停留在第 1 页"))
                    return .ambiguousAnchor(matchCount: count)
                case .notFound:
                    if let first = doc.page(at: 0) {
                        view.go(to: first)
                        reader.navigation.syncLocation(page: first, chapterY: nil)
                    }
                    view.showNotice(tr("文档内容已变动，未找到上次阅读的原文位置，已停留在第 1 页"))
                    return .missingAnchor
                }
            }
            if let first = doc.page(at: 0) {
                view.go(to: first)
                reader.navigation.syncLocation(page: first, chapterY: nil)
            }
            view.showNotice(tr("文档内容已变动，无法核对原位置，已停留在第 1 页"))
            return .missingAnchor
        }

        guard loc.pageIndex >= 0, loc.pageIndex < doc.pageCount,
              let page = doc.page(at: loc.pageIndex) else {
            return .fresh
        }
        if let column = loc.column {
            // Layout detection may change between releases. An old index can still
            // exist but now refer to the opposite column or the footer.
            let plan = reader.columns.plan(for: page, reader: reader)
            let point = CGPoint(x: loc.pointX, y: column.y)
            let valid = plan.regions.indices.contains(column.region) && plan.regions[column.region].contains(point)
            let region = valid ? column.region : plan.nearest(point)
            let position = ColumnPosition(page: loc.pageIndex, region: region, y: point.y)
            let origin = ColumnReading.StepOrigin(position: position, x: point.x, scale: CGFloat(loc.scale))
            reader.showColumn(position, stepOrigin: origin)
            reader.navigation.syncLocation(page: page, chapterY: loc.chapterY.map { CGFloat($0) })
            return .restored
        }
        restoreZoom()
        let point = CGPoint(x: CGFloat(loc.pointX), y: CGFloat(loc.pointY))
        let fraction = CGPoint(x: CGFloat(loc.fractionX), y: CGFloat(loc.fractionY))
        scrollPoint(point, on: page, toFraction: fraction, chapterY: loc.chapterY.map { CGFloat($0) })
        return .restored
    }
}
