import Foundation

private struct StoredStamp: Codable, Equatable, Sendable {
    let device: Int64
    let inode: UInt64
    let size: Int64
    let modified: Int64
    let changed: Int64

    init(_ stamp: FileStamp) {
        self.device = stamp.device
        self.inode = stamp.inode
        self.size = stamp.size
        self.modified = stamp.modified
        self.changed = stamp.changed
    }

    func matches(_ stamp: FileStamp) -> Bool {
        device == stamp.device &&
        inode == stamp.inode &&
        size == stamp.size &&
        modified == stamp.modified &&
        changed == stamp.changed
    }
}

private struct LibraryPayload: Codable {
    var version = 1
    var items: [LibraryItem]
    var collections: [String]
    /// Documents that only the notes knew were taken over once; removing one must last.
    var tookOverNotes: Bool
    var stamps: [String: StoredStamp]?

    enum CodingKeys: String, CodingKey {
        case version, items, collections, tookOverNotes, stamps
    }

    init(version: Int = 1, items: [LibraryItem], collections: [String], tookOverNotes: Bool, stamps: [String: StoredStamp]? = nil) {
        self.version = version
        self.items = items
        self.collections = collections
        self.tookOverNotes = tookOverNotes
        self.stamps = stamps
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        items = try container.decode([LibraryItem].self, forKey: .items)
        collections = try container.decode([String].self, forKey: .collections)
        tookOverNotes = try container.decode(Bool.self, forKey: .tookOverNotes)
        stamps = try container.decodeIfPresent([String: StoredStamp].self, forKey: .stamps)
    }
}

/// The library: every PDF opened or added, with its title, kind, collections and progress.
///
/// It lives in its own file. The reading history and the notes keep their format and stay the
/// source of the exact reading place and of the notes, so nothing of theirs is rewritten here.
@MainActor
final class LibraryStore {
    /// Raise it when files should be read again with a better `DocumentIdentity`.
    static let indexVersion = 1

    let storageURL: URL
    let coverDirectory: URL
    var searchIndex: LibrarySearchIndex?
    var saveDelay: TimeInterval = 1
    private(set) var items: [LibraryItem] = []
    private(set) var collections: [String] = []
    /// Items whose file is not where it was. Filled by `checkFiles`.
    private(set) var missing: Set<UUID> = []
    /// Files still to be read, and how many there were, while a folder is being added.
    private(set) var remaining = 0
    private(set) var total = 0
    /// Files that could not be read during the last addition.
    private(set) var unreadable: [String] = []
    var onChange: (() -> Void)?

    private enum Job {
        case add(LibraryFiles.Found)
        case read(UUID)
        case cover(UUID)
    }

    private var tookOverNotes = false
    private var jobs: [Job] = []
    private var worker: Task<Void, Never>?
    private var tried: Set<UUID> = []
    private var triedCovers: Set<UUID> = []
    private var pendingSave: DispatchWorkItem?
    private let writer = DispatchQueue(label: "DDReader.library-save", qos: .utility)
    private var searchFields: [UUID: (item: LibraryItem, notes: String, fields: LibrarySearchFields)] = [:]
    private var stamps: [String: StoredStamp] = [:]

    static func defaultStorageURL() -> URL {
        let environment = ProcessInfo.processInfo.environment
        if let custom = environment["DDREADER_LIBRARY_PATH"], !custom.isEmpty { return URL(fileURLWithPath: custom) }
        return ReadingHistory.defaultStorageURL().deletingLastPathComponent().appendingPathComponent("library.json")
    }

    static func defaultCoverDirectory() -> URL {
        let environment = ProcessInfo.processInfo.environment
        if let custom = environment["DDREADER_COVERS_PATH"], !custom.isEmpty { return URL(fileURLWithPath: custom) }
        // A run with its own history or library must not mix with the real one.
        for variable in ["DDREADER_LIBRARY_PATH", "DDREADER_HISTORY_PATH"] {
            if let custom = environment[variable], !custom.isEmpty {
                return URL(fileURLWithPath: custom).deletingLastPathComponent().appendingPathComponent("covers")
            }
        }
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("DDReader/covers")
    }

    init(storageURL: URL, coverDirectory: URL, searchIndex: LibrarySearchIndex? = nil) {
        self.storageURL = storageURL
        self.coverDirectory = coverDirectory
        self.searchIndex = searchIndex
    }

    // MARK: Loading and saving

    func load() {
        items = []
        collections = []
        tookOverNotes = false
        stamps = [:]
        guard let data = try? Data(contentsOf: storageURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            let payload = try decoder.decode(LibraryPayload.self, from: data)
            items = payload.items
            collections = payload.collections
            tookOverNotes = payload.tookOverNotes
            let validIDs = Set(items.map { $0.id.uuidString })
            stamps = (payload.stamps ?? [:]).filter { validIDs.contains($0.key) }
        } catch {
            // Keep the file for a rescue. The history and notes fill the library again.
            let backup = storageURL.deletingPathExtension()
                .appendingPathExtension("unreadable-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: storageURL, to: backup)
        }
    }

    private func changed() {
        scheduleSave()
        onChange?()
    }

    private func scheduleSave() {
        guard pendingSave == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.pendingSave = nil
                let payload = self.payload, url = self.storageURL
                self.writer.async { Self.write(payload, to: url) }
            }
        }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + saveDelay, execute: work)
    }

    /// Writes what is still waiting, before the app quits.
    func flush() {
        guard pendingSave != nil else {
            writer.sync {}
            return
        }
        pendingSave?.cancel()
        pendingSave = nil
        let payload = self.payload, url = storageURL
        writer.sync { Self.write(payload, to: url) }
    }

    private var payload: LibraryPayload {
        LibraryPayload(items: items, collections: collections, tookOverNotes: tookOverNotes,
                       stamps: stamps.isEmpty ? nil : stamps)
    }

    private nonisolated static func write(_ payload: LibraryPayload, to url: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(payload) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    // MARK: Following the history and notes

    /// Takes over what the reading history knows: files opened, where reading stopped, moved files.
    /// A record that disappeared (recent list cleared) changes nothing here.
    func sync(with records: [ReadingRecord]) {
        var byFingerprint: [String: Int] = [:]
        var byPath: [String: Int] = [:]
        for (index, item) in items.enumerated() {
            byFingerprint[item.fingerprint] = index
            byPath[item.path] = index
        }
        var touched = false
        var replacedFingerprints: Set<String> = []
        var renamedOrMoved: [LibraryItem] = []
        for record in records {
            if let index = byFingerprint[record.fingerprint] ?? byPath[record.lastPath] {
                var item = items[index]
                let oldFP = item.fingerprint
                if item.fingerprint != record.fingerprint {
                    // If the file on disk currently matches `item.fingerprint` (e.g. replaced on disk and updated by
                    // `checkFiles()`), ignore the stale ReadingRecord at the same path so the fingerprint does not ping-pong.
                    let itemURL = URL(fileURLWithPath: item.path)
                    if !item.path.isEmpty,
                       LibraryFiles.isOnThisMac(itemURL),
                       let diskFP = try? ReadingHistory.fingerprint(of: itemURL),
                       diskFP == item.fingerprint {
                        continue
                    }
                    // Same file, new content: read it again, keep what the reader typed.
                    replacedFingerprints.insert(oldFP)
                    item.fingerprint = record.fingerprint
                    item.indexVersion = 0
                    tried.remove(item.id)
                    triedCovers.remove(item.id)
                    stamps[item.id.uuidString] = nil
                    byFingerprint[record.fingerprint] = index
                }
                let pathChanged = item.path != record.lastPath || item.fileName != record.displayName
                item.path = record.lastPath
                item.fileName = record.displayName
                item.bookmarkData = record.bookmarkData ?? item.bookmarkData
                item.pageCount = record.pageCount
                if record.lastOpenedAt >= item.openedAt ?? .distantPast {
                    item.page = record.location.pageIndex
                    item.openedAt = record.lastOpenedAt
                }
                if item != items[index] {
                    items[index] = item
                    missing.remove(item.id)
                    if pathChanged && oldFP == item.fingerprint {
                        renamedOrMoved.append(item)
                    }
                    touched = true
                }
            } else {
                let item = LibraryItem(fingerprint: record.fingerprint, fileName: record.displayName, path: record.lastPath,
                                       bookmarkData: record.bookmarkData, addedAt: record.lastOpenedAt,
                                       pageCount: record.pageCount, page: record.location.pageIndex,
                                       openedAt: record.lastOpenedAt)
                byFingerprint[item.fingerprint] = items.count
                byPath[item.path] = items.count
                items.append(item)
                touched = true
            }
        }
        if touched {
            removeUnreferencedFromSearchIndex(replacedFingerprints)
            for moved in renamedOrMoved {
                searchIndex?.renameOrMoveBook(fingerprint: moved.fingerprint, itemID: moved.id,
                                              path: moved.path, fileName: moved.fileName)
            }
            searchIndex?.sync(with: items)
            changed()
        }
    }

    /// Once, on the first start with a library: documents with notes that left the recent list.
    func takeOver(documents: [NotedDocumentSummary]) {
        guard !tookOverNotes else { return }
        tookOverNotes = true
        let known = Set(items.map(\.fingerprint)), paths = Set(items.map(\.path))
        var added = false
        for document in documents where !known.contains(document.fingerprint) && !paths.contains(document.lastPath) {
            items.append(LibraryItem(fingerprint: document.fingerprint, fileName: document.displayName,
                                     path: document.lastPath, addedAt: document.updatedAt, pageCount: document.pageCount))
            added = true
        }
        if added { searchIndex?.sync(with: items) }
        changed()
    }

    /// Items with their notes, ready to show. Search text is made again only where it changed.
    func entries(notes: NoteStore?) -> [LibraryEntry] {
        var grouped: [String: [ReadingNote]] = [:]
        for note in notes?.notes ?? [] { grouped[note.documentFingerprint, default: []].append(note) }
        // Sticky notes and text boxes belong to one exact file, so they do not follow a link.
        let stickies = Dictionary(grouping: notes?.writtenPageItems ?? [], by: \.documentFingerprint)
        let linked = notes?.documentLinks.isEmpty == false
        return items.map { item in
            var own = grouped[item.fingerprint] ?? []
            if linked, let notes {
                for source in notes.linkedSourceFingerprints(for: item.fingerprint) { own += grouped[source] ?? [] }
            }
            let items = stickies[item.fingerprint] ?? []
            let lines = own.map { note in
                [note.thought, note.source.normalizedQuote, note.translation ?? ""].filter { !$0.isEmpty }.joined(separator: " ")
            } + items.map(\.text)
            let text = String(lines.joined(separator: "\n").prefix(40_000))
            let fields: LibrarySearchFields
            if let cached = searchFields[item.id], cached.notes == text, Self.searchesAlike(cached.item, item) {
                fields = cached.fields
            } else {
                fields = LibrarySearchFields(item: item, noteText: text)
                searchFields[item.id] = (item, text, fields)
            }
            return LibraryEntry(item: item, noteCount: own.count + items.count, noteText: text,
                                missing: missing.contains(item.id), search: fields)
        }
    }

    private static func searchesAlike(_ a: LibraryItem, _ b: LibraryItem) -> Bool {
        a.shownTitle == b.shownTitle && a.shownAuthors == b.shownAuthors && a.shownYear == b.shownYear &&
            a.collections == b.collections && a.fileName == b.fileName && a.text == b.text
    }

    // MARK: Changes by the reader

    func item(_ id: UUID) -> LibraryItem? { items.first { $0.id == id } }
    func item(fingerprint: String) -> LibraryItem? { items.first { $0.fingerprint == fingerprint } }

    private func update(_ ids: Set<UUID>, _ change: (inout LibraryItem) -> Void) {
        for index in items.indices where ids.contains(items[index].id) { change(&items[index]) }
        changed()
    }

    func setKind(_ kind: LibraryKind, for ids: Set<UUID>) {
        update(ids) { $0.ownKind = kind }
    }

    func setMark(_ mark: LibraryMark?, for ids: Set<UUID>, now: Date = Date()) {
        update(ids) {
            $0.mark = mark
            $0.markedAt = mark == nil ? nil : now
        }
    }

    /// Empty fields go back to what was read from the file.
    func setDetails(title: String, authors: String, year: String, for id: UUID) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let names = authors.components(separatedBy: CharacterSet(charactersIn: ",，、;；"))
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let year = Int(year.trimmingCharacters(in: .whitespaces))
        update([id]) {
            $0.ownTitle = title.isEmpty || title == $0.title ? nil : title
            $0.ownAuthors = names.isEmpty || names == $0.authors ? nil : names
            $0.ownYear = year == $0.year ? nil : year
        }
    }

    @discardableResult
    func addCollection(_ name: String) -> String? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        if !collections.contains(name) {
            collections.append(name)
            changed()
        }
        return name
    }

    func setCollection(_ name: String, contains member: Bool, for ids: Set<UUID>) {
        update(ids) {
            if member {
                if !$0.collections.contains(name) { $0.collections.append(name) }
            } else {
                $0.collections.removeAll { $0 == name }
            }
        }
    }

    func renameCollection(_ old: String, to new: String) {
        let new = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !new.isEmpty, new != old, let index = collections.firstIndex(of: old) else { return }
        if collections.contains(new) { collections.remove(at: index) } else { collections[index] = new }
        for index in items.indices where items[index].collections.contains(old) {
            items[index].collections.removeAll { $0 == old || $0 == new }
            items[index].collections.append(new)
        }
        changed()
    }

    /// The files in it stay in the library.
    func removeCollection(_ name: String) {
        collections.removeAll { $0 == name }
        for index in items.indices { items[index].collections.removeAll { $0 == name } }
        changed()
    }

    /// Forgets the items. PDFs and notes are not touched.
    func remove(_ ids: Set<UUID>) {
        let gone = items.filter { ids.contains($0.id) }
        items.removeAll { ids.contains($0.id) }
        missing.subtract(ids)
        let goneFingerprints = Set(gone.map(\.fingerprint))
        let remainingFingerprints = Set(items.map(\.fingerprint))
        for item in gone {
            searchFields[item.id] = nil
            stamps[item.id.uuidString] = nil
            if !remainingFingerprints.contains(item.fingerprint) {
                try? FileManager.default.removeItem(at: LibraryFiles.coverURL(for: item.fingerprint, in: coverDirectory))
            }
        }
        let unreferenced = goneFingerprints.subtracting(remainingFingerprints)
        if !unreferenced.isEmpty {
            searchIndex?.removeBooks(fingerprints: unreferenced)
        }
        searchIndex?.sync(with: items)
        changed()
    }

    /// The reader pointed an item at another file. If that file was in the library already, the two
    /// become one, with the details of the item that was asked about.
    func relink(_ id: UUID, to url: URL, fingerprint: String) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        var item = items[index]
        let oldFingerprint = item.fingerprint
        let twin = items.first { $0.id != id && $0.fingerprint == fingerprint }
        if item.fingerprint != fingerprint {
            item.fingerprint = fingerprint
            item.indexVersion = 0
        }
        item.path = url.standardizedFileURL.path
        item.fileName = url.lastPathComponent
        if let twin {
            item.pageCount = twin.pageCount
            item.page = twin.page
            item.openedAt = twin.openedAt
            item.bookmarkData = twin.bookmarkData
            for name in twin.collections where !item.collections.contains(name) { item.collections.append(name) }
        }
        items[index] = item
        if let twin {
            items.removeAll { $0.id == twin.id }
            stamps[twin.id.uuidString] = nil
            searchFields[twin.id] = nil
        }
        stamps[id.uuidString] = FileStamp(of: url).map(StoredStamp.init)
        searchFields[id] = nil
        missing.remove(id)
        tried.remove(id)
        triedCovers.remove(id)
        if oldFingerprint != fingerprint {
            removeUnreferencedFromSearchIndex([oldFingerprint])
        } else {
            searchIndex?.renameOrMoveBook(fingerprint: item.fingerprint, itemID: item.id, path: item.path, fileName: item.fileName)
        }
        searchIndex?.sync(with: items)
        changed()
        readNewItems()
    }

    // MARK: Reading files in the background

    /// Adds PDFs and the PDFs in folders. A folder's files go into a collection with its name.
    func add(_ urls: [URL]) {
        Task { [weak self] in
            let found = await LibraryFiles.inBackground { LibraryFiles.expand(urls) }
            self?.enqueue(found)
        }
    }

    /// The note about files that would not open has been seen: the reader went on to something else.
    func forgetUnreadable() {
        if remaining == 0 { unreadable = [] }
    }

    private func enqueue(_ found: [LibraryFiles.Found]) {
        guard !found.isEmpty else { return }
        if remaining == 0 {
            total = 0
            unreadable = []
        }
        total += found.count
        remaining += found.count
        jobs = found.map(Job.add) + jobs
        onChange?()
        work()
    }

    /// Reads items that have no title yet: files opened before there was a library, or just now.
    func readNewItems() {
        let waiting = items.filter { $0.indexVersion < Self.indexVersion && !tried.contains($0.id) }
            .sorted { $0.lastTouched > $1.lastTouched }
        guard !waiting.isEmpty else { return }
        for item in waiting { tried.insert(item.id) }
        jobs += waiting.map { .read($0.id) }
        work()
    }

    /// A cover that should be on screen is not on disk (a cleaned cache, or a paper turned into a book).
    func needCover(_ id: UUID) {
        guard triedCovers.insert(id).inserted else { return }
        jobs.insert(.cover(id), at: 0)
        work()
    }

    private func work() {
        guard worker == nil else { return }
        worker = Task { [weak self] in
            while let job = self?.nextJob() { await self?.perform(job) }
            self?.worker = nil
        }
    }

    private func nextJob() -> Job? { jobs.isEmpty ? nil : jobs.removeFirst() }

    private func perform(_ job: Job) async {
        switch job {
        case let .add(found):
            let result = await LibraryFiles.inBackground { () -> (reading: LibraryFiles.Reading?, stamp: StoredStamp?) in
                let reading = LibraryFiles.read(found.url)
                let stamp = reading == nil ? nil : FileStamp(of: found.url).map(StoredStamp.init)
                return (reading, stamp)
            }
            finishAdding(found, result.reading, stamp: result.stamp)
        case let .read(id):
            guard let item = self.item(id), !item.path.isEmpty else { return }
            let url = URL(fileURLWithPath: item.path)
            guard let facts = await LibraryFiles.inBackground({ LibraryFiles.isOnThisMac(url) ? LibraryFiles.facts(of: url) : nil }),
                  let index = items.firstIndex(where: { $0.id == id && $0.fingerprint == item.fingerprint }) else { return }
            apply(facts, toItemAt: index)
            changed()
        case let .cover(id):
            guard let item = self.item(id), !item.path.isEmpty else { return }
            let url = URL(fileURLWithPath: item.path)
            let destination = LibraryFiles.coverURL(for: item.fingerprint, in: coverDirectory)
            if await LibraryFiles.inBackground({ LibraryFiles.makeCover(of: url, at: destination) }) { onChange?() }
        }
    }

    private func finishAdding(_ found: LibraryFiles.Found, _ reading: LibraryFiles.Reading?, stamp: StoredStamp? = nil) {
        remaining = max(0, remaining - 1)
        guard let reading else {
            unreadable.append(found.url.lastPathComponent)
            onChange?()
            return
        }
        let path = found.url.standardizedFileURL.path
        let index: Int
        var relocated = false
        if let known = items.firstIndex(where: { $0.fingerprint == reading.fingerprint }) {
            // The same file again, perhaps as `download (7).pdf`: one entry is enough.
            index = known
            if !FileManager.default.fileExists(atPath: items[known].path) {
                items[known].path = path
                items[known].fileName = found.url.lastPathComponent
                items[known].bookmarkData = reading.bookmark
                missing.remove(items[known].id)
                relocated = true
            }
        } else {
            items.append(LibraryItem(fingerprint: reading.fingerprint, fileName: found.url.lastPathComponent, path: path,
                                     bookmarkData: reading.bookmark, addedAt: Date(), pageCount: reading.facts.pageCount))
            index = items.count - 1
        }
        if let stamp {
            stamps[items[index].id.uuidString] = stamp
        }
        if items[index].indexVersion < Self.indexVersion { apply(reading.facts, toItemAt: index) }
        if let folder = found.folder {
            if !collections.contains(folder) { collections.append(folder) }
            if !items[index].collections.contains(folder) { items[index].collections.append(folder) }
        }
        if relocated {
            let item = items[index]
            searchIndex?.renameOrMoveBook(fingerprint: item.fingerprint, itemID: item.id, path: item.path, fileName: item.fileName)
        }
        searchIndex?.sync(with: items)
        changed()
    }

    private func apply(_ facts: DocumentFacts, toItemAt index: Int) {
        let identity = DocumentIdentity.identify(facts, fileName: items[index].fileName)
        items[index].title = identity.title
        items[index].authors = identity.authors
        items[index].year = identity.year
        items[index].kind = identity.kind
        items[index].text = identity.text
        // Unknown for a file with a password until the reader opens it.
        if facts.pageCount > 0 { items[index].pageCount = facts.pageCount }
        items[index].indexVersion = Self.indexVersion
    }

    private func removeUnreferencedFromSearchIndex(_ candidates: Set<String>) {
        guard !candidates.isEmpty else { return }
        let live = Set(items.map(\.fingerprint))
        let unreferenced = candidates.subtracting(live)
        if !unreferenced.isEmpty {
            searchIndex?.removeBooks(fingerprints: unreferenced)
        }
    }

    private struct FileCheckInput: Sendable {
        let id: UUID
        let fingerprint: String
        let path: String
        let bookmark: Data?
        let storedStamp: StoredStamp?
    }

    private enum FileCheckOutcome: Sendable {
        case missing(UUID)
        case stampOnly(id: UUID, stamp: StoredStamp)
        case moved(id: UUID, path: String, fileName: String, bookmark: Data?, stamp: StoredStamp?)
        case replaced(id: UUID, oldFingerprint: String, newFingerprint: String, path: String, fileName: String,
                      bookmark: Data?, stamp: StoredStamp?, facts: DocumentFacts?)
    }

    /// Looks for files that were moved, deleted, or replaced in-place since last check.
    /// A moved one is followed by its bookmark; a replaced one is re-fingerprinted and re-indexed.
    func checkFiles() {
        let known = items.filter { !$0.path.isEmpty }.map {
            FileCheckInput(id: $0.id, fingerprint: $0.fingerprint, path: $0.path,
                           bookmark: $0.bookmarkData, storedStamp: stamps[$0.id.uuidString])
        }
        let pathless = Set(items.filter(\.path.isEmpty).map(\.id))
        Task { [weak self] in
            let outcomes = await LibraryFiles.inBackground { () -> [FileCheckOutcome] in
                var results: [FileCheckOutcome] = []
                for file in known {
                    if FileManager.default.fileExists(atPath: file.path) {
                        let url = URL(fileURLWithPath: file.path)
                        guard LibraryFiles.isOnThisMac(url), let currentStamp = FileStamp(of: url) else { continue }
                        if let stored = file.storedStamp, stored.matches(currentStamp) {
                            continue
                        }
                        let storedCurrent = StoredStamp(currentStamp)
                        if let newFP = try? ReadingHistory.fingerprint(of: url), newFP != file.fingerprint {
                            let facts = LibraryFiles.facts(of: url)
                            let bookmark = SystemBookmarkResolver().createBookmark(for: url)
                            results.append(.replaced(
                                id: file.id,
                                oldFingerprint: file.fingerprint,
                                newFingerprint: newFP,
                                path: url.standardizedFileURL.path,
                                fileName: url.lastPathComponent,
                                bookmark: bookmark,
                                stamp: storedCurrent,
                                facts: facts
                            ))
                        } else {
                            results.append(.stampOnly(id: file.id, stamp: storedCurrent))
                        }
                        continue
                    }

                    var stale = false
                    let movedURL = file.bookmark.flatMap {
                        try? URL(resolvingBookmarkData: $0, options: [.withoutUI, .withoutMounting], relativeTo: nil,
                                 bookmarkDataIsStale: &stale)
                    }
                    guard let resolved = movedURL, FileManager.default.fileExists(atPath: resolved.path) else {
                        results.append(.missing(file.id))
                        continue
                    }
                    let newPath = resolved.standardizedFileURL.path
                    let newFileName = resolved.lastPathComponent
                    let refreshedBookmark = stale ? SystemBookmarkResolver().createBookmark(for: resolved) : nil
                    if LibraryFiles.isOnThisMac(resolved) {
                        let currentStamp = FileStamp(of: resolved).map(StoredStamp.init)
                        if let newFP = try? ReadingHistory.fingerprint(of: resolved), newFP != file.fingerprint {
                            let facts = LibraryFiles.facts(of: resolved)
                            let bookmark = refreshedBookmark ?? SystemBookmarkResolver().createBookmark(for: resolved)
                            results.append(.replaced(
                                id: file.id,
                                oldFingerprint: file.fingerprint,
                                newFingerprint: newFP,
                                path: newPath,
                                fileName: newFileName,
                                bookmark: bookmark,
                                stamp: currentStamp,
                                facts: facts
                            ))
                        } else {
                            results.append(.moved(
                                id: file.id,
                                path: newPath,
                                fileName: newFileName,
                                bookmark: refreshedBookmark,
                                stamp: currentStamp
                            ))
                        }
                    } else {
                        results.append(.moved(
                            id: file.id,
                            path: newPath,
                            fileName: newFileName,
                            bookmark: refreshedBookmark,
                            stamp: nil
                        ))
                    }
                }
                return results
            }
            guard let self else { return }
            var gone = pathless
            var touched = false
            var stampsUpdated = false
            var movedOrRenamed: [LibraryItem] = []
            var replacedOldFingerprints: Set<String> = []
            for outcome in outcomes {
                switch outcome {
                case let .missing(id):
                    gone.insert(id)
                case let .stampOnly(id, stamp):
                    if self.stamps[id.uuidString] != stamp {
                        self.stamps[id.uuidString] = stamp
                        stampsUpdated = true
                    }
                case let .moved(id, path, fileName, bookmark, stamp):
                    guard let index = self.items.firstIndex(where: { $0.id == id }) else { continue }
                    self.items[index].path = path
                    self.items[index].fileName = fileName
                    if let bookmark { self.items[index].bookmarkData = bookmark }
                    if let stamp { self.stamps[id.uuidString] = stamp }
                    self.tried.remove(id)
                    movedOrRenamed.append(self.items[index])
                    touched = true
                case let .replaced(id, oldFP, newFP, path, fileName, bookmark, stamp, facts):
                    guard let index = self.items.firstIndex(where: { $0.id == id && $0.fingerprint == oldFP }) else { continue }
                    replacedOldFingerprints.insert(oldFP)
                    self.items[index].fingerprint = newFP
                    self.items[index].path = path
                    self.items[index].fileName = fileName
                    if let bookmark { self.items[index].bookmarkData = bookmark }
                    self.items[index].indexVersion = 0
                    self.items[index].title = nil
                    self.items[index].authors = []
                    self.items[index].year = nil
                    self.items[index].kind = .other
                    self.items[index].text = nil
                    if let facts { self.apply(facts, toItemAt: index) }
                    if let stamp { self.stamps[id.uuidString] = stamp } else { self.stamps[id.uuidString] = nil }
                    self.searchFields[id] = nil
                    self.tried.remove(id)
                    self.triedCovers.remove(id)
                    touched = true
                }
            }
            if !replacedOldFingerprints.isEmpty {
                let live = Set(self.items.map(\.fingerprint))
                let unreferenced = replacedOldFingerprints.subtracting(live)
                for oldFP in unreferenced {
                    try? FileManager.default.removeItem(at: LibraryFiles.coverURL(for: oldFP, in: self.coverDirectory))
                }
                if !unreferenced.isEmpty {
                    self.searchIndex?.removeBooks(fingerprints: unreferenced)
                }
            }
            for item in movedOrRenamed {
                self.searchIndex?.renameOrMoveBook(fingerprint: item.fingerprint, itemID: item.id,
                                                   path: item.path, fileName: item.fileName)
            }
            if touched {
                self.searchIndex?.sync(with: self.items)
                self.changed()
            } else if stampsUpdated {
                self.scheduleSave()
            }
            if gone != self.missing {
                self.missing = gone
                if !touched { self.onChange?() }
            }
            self.readNewItems()
        }
    }
}
