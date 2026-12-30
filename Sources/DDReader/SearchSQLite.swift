import Foundation
import SQLite3

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Thread-safe SQLite FTS5 storage for cross-book full-text indexing.
/// All SQLite calls execute under an internal lock; callers run PDF parsing and sleeps outside.
final class SearchSQLite: @unchecked Sendable {
    static let currentSchemaVersion: Int32 = 1
    static let currentTokenizerVersion = 1

    struct BookRow: Sendable {
        let fingerprint: String
        let itemID: String
        let path: String
        let fileName: String
        let fileSize: Int64
        let fileMtimeNs: Int64
        let fileCtimeNs: Int64
        let pageCount: Int
        let indexedPages: Int
        let status: String
        let lockedOptedIn: Int
        let tokenizerVersion: Int
        let updatedAt: Double
    }

    struct IndexedPageInput: Sendable {
        let pageIndex: Int
        let printedLabel: String?
        let pageState: String
        let rawText: String
        let words: String
        let cjkGrams: String
        let cjkChars: String
    }

    struct CandidatePageRow: Sendable {
        let fingerprint: String
        let pageIndex: Int
        let printedLabel: String?
        let rawText: String
        let rank: Double
    }

    struct UnsearchablePageInfo: Sendable {
        var scannedPages: [Int] = []
        var notAllowedPages: [Int] = []
        var emptyPages: [Int] = []
        var isLockedSkipped: Bool = false
        var isUnreadable: Bool = false
        var pageCount: Int = 0
    }

    struct CandidateQueryOutcome: Sendable {
        let candidates: [CandidatePageRow]
        let totalMatchingPages: Int
        let totalMatchingBooks: Int
        let isTruncated: Bool
        let matchingPagesByBook: [String: Int]

        init(
            candidates: [CandidatePageRow],
            totalMatchingPages: Int,
            totalMatchingBooks: Int,
            isTruncated: Bool,
            matchingPagesByBook: [String: Int] = [:]
        ) {
            self.candidates = candidates
            self.totalMatchingPages = totalMatchingPages
            self.totalMatchingBooks = totalMatchingBooks
            self.isTruncated = isTruncated
            self.matchingPagesByBook = matchingPagesByBook
        }
    }

    let storageURL: URL
    private let lock = NSLock()
    private var db: OpaquePointer?
    private var isClosed = false
    private(set) var ftsAvailable = false
    private(set) var usesContentlessDelete = false

    init(storageURL: URL) {
        self.storageURL = storageURL
    }

    deinit {
        lock.lock()
        if let db {
            sqlite3_close(db)
            self.db = nil
        }
        lock.unlock()
    }

    // MARK: - Lifecycle & Corruption Quarantine

    @discardableResult
    func ensureOpen() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return openLocked().opened
    }

    func checkpoint(truncate: Bool = false) {
        lock.lock()
        defer { lock.unlock() }
        guard !isClosed, let db else { return }
        let mode = truncate ? SQLITE_CHECKPOINT_TRUNCATE : SQLITE_CHECKPOINT_PASSIVE
        sqlite3_wal_checkpoint_v2(db, nil, mode, nil, nil)
    }

    func checkpointAndClose() {
        lock.lock()
        defer { lock.unlock() }
        isClosed = true
        guard let db else { return }
        sqlite3_wal_checkpoint_v2(db, nil, SQLITE_CHECKPOINT_TRUNCATE, nil, nil)
        sqlite3_close(db)
        self.db = nil
    }

    private func openLocked() -> (opened: Bool, quarantined: Bool) {
        guard !isClosed else { return (false, false) }
        if db != nil { return (true, false) }

        var quarantined = false
        for attempt in 0..<2 {
            let dir = storageURL.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

            var handle: OpaquePointer?
            let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
            let rc = sqlite3_open_v2(storageURL.path, &handle, flags, nil)
            if rc != SQLITE_OK {
                if let handle { sqlite3_close(handle) }
                if attempt == 0 && (rc == SQLITE_CORRUPT || rc == SQLITE_NOTADB) {
                    quarantineCorruptFilesLocked()
                    quarantined = true
                    continue
                }
                return (false, quarantined)
            }
            guard let handle else { return (false, quarantined) }

            let pragmaRC = configureAndCheckLocked(handle)
            if pragmaRC != SQLITE_OK {
                sqlite3_close(handle)
                if attempt == 0 {
                    quarantineCorruptFilesLocked()
                    quarantined = true
                    continue
                }
                return (false, quarantined)
            }

            let schemaRC = createSchemaLocked(handle)
            if schemaRC != SQLITE_OK {
                sqlite3_close(handle)
                if attempt == 0 && (schemaRC == SQLITE_CORRUPT || schemaRC == SQLITE_NOTADB) {
                    quarantineCorruptFilesLocked()
                    quarantined = true
                    continue
                }
                return (false, quarantined)
            }

            db = handle
            return (true, quarantined)
        }
        return (false, quarantined)
    }

    private func configureAndCheckLocked(_ handle: OpaquePointer) -> Int32 {
        let pragmas = """
        PRAGMA journal_mode = WAL;
        PRAGMA synchronous = NORMAL;
        PRAGMA busy_timeout = 5000;
        PRAGMA foreign_keys = ON;
        """
        let rc = sqlite3_exec(handle, pragmas, nil, nil, nil)
        if rc != SQLITE_OK { return rc }

        var stmt: OpaquePointer?
        let checkRC = sqlite3_prepare_v2(handle, "PRAGMA quick_check;", -1, &stmt, nil)
        guard checkRC == SQLITE_OK else { return checkRC }
        defer { sqlite3_finalize(stmt) }
        let stepRC = sqlite3_step(stmt)
        guard stepRC == SQLITE_ROW,
              let text = sqlite3_column_text(stmt, 0).map({ String(cString: $0) }),
              text.lowercased() == "ok" else {
            return SQLITE_CORRUPT
        }
        return SQLITE_OK
    }

    private func createSchemaLocked(_ handle: OpaquePointer) -> Int32 {
        let hasFTS5 = sqlite3_compileoption_used("ENABLE_FTS5") != 0
        let versionNum = sqlite3_libversion_number()
        ftsAvailable = hasFTS5
        usesContentlessDelete = hasFTS5 && versionNum >= 3043000

        var sql = """
        CREATE TABLE IF NOT EXISTS books (
            fingerprint TEXT PRIMARY KEY,
            item_id TEXT NOT NULL,
            path TEXT NOT NULL,
            file_name TEXT NOT NULL,
            file_size INTEGER NOT NULL,
            file_mtime_ns INTEGER NOT NULL,
            file_ctime_ns INTEGER NOT NULL,
            page_count INTEGER NOT NULL,
            indexed_pages INTEGER NOT NULL DEFAULT 0,
            status TEXT NOT NULL,
            locked_opted_in INTEGER NOT NULL DEFAULT 0,
            tokenizer_version INTEGER NOT NULL DEFAULT 1,
            updated_at REAL NOT NULL
        );

        CREATE TABLE IF NOT EXISTS pages (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            fingerprint TEXT NOT NULL REFERENCES books(fingerprint) ON DELETE CASCADE,
            page_index INTEGER NOT NULL,
            printed_label TEXT,
            page_state TEXT NOT NULL,
            raw_text TEXT NOT NULL,
            UNIQUE(fingerprint, page_index)
        );

        CREATE INDEX IF NOT EXISTS idx_pages_fp_state ON pages(fingerprint, page_state, page_index);
        """

        if hasFTS5 {
            if usesContentlessDelete {
                sql += """
                CREATE VIRTUAL TABLE IF NOT EXISTS pages_fts USING fts5(
                    words,
                    cjk_grams,
                    cjk_chars,
                    content='',
                    contentless_delete=1,
                    tokenize='unicode61 remove_diacritics 2'
                );
                """
            } else {
                sql += """
                CREATE VIRTUAL TABLE IF NOT EXISTS pages_fts USING fts5(
                    words,
                    cjk_grams,
                    cjk_chars,
                    tokenize='unicode61 remove_diacritics 2'
                );
                """
            }
            sql += """
            CREATE TRIGGER IF NOT EXISTS pages_ad AFTER DELETE ON pages BEGIN
                DELETE FROM pages_fts WHERE rowid = old.id;
            END;
            """
        }

        sql += "PRAGMA user_version = \(Self.currentSchemaVersion);"
        return sqlite3_exec(handle, sql, nil, nil, nil)
    }

    private func quarantineCorruptFilesLocked() {
        let fm = FileManager.default
        let stamp = Int(Date().timeIntervalSince1970)
        var backup = storageURL.deletingPathExtension().appendingPathExtension("unreadable-\(stamp).sqlite")
        if fm.fileExists(atPath: backup.path) {
            backup = storageURL.deletingPathExtension()
                .appendingPathExtension("unreadable-\(stamp)-\(UUID().uuidString.prefix(6)).sqlite")
        }
        if fm.fileExists(atPath: storageURL.path) {
            try? fm.moveItem(at: storageURL, to: backup)
        }
        for suffix in ["-wal", "-shm"] {
            let sidecar = URL(fileURLWithPath: storageURL.path + suffix)
            if fm.fileExists(atPath: sidecar.path) {
                try? fm.removeItem(at: sidecar)
            }
        }
    }

    private func handleCorruptionIfNeededLocked(_ rc: Int32) -> Bool {
        guard rc == SQLITE_CORRUPT || rc == SQLITE_NOTADB else { return false }
        if let db {
            sqlite3_close(db)
            self.db = nil
        }
        quarantineCorruptFilesLocked()
        _ = openLocked()
        return true
    }

    // MARK: - Book Sync & Updates

    func syncBooks(_ items: [LibraryItem], currentTokenizerVersion: Int = SearchSQLite.currentTokenizerVersion) -> (books: [BookRow], quarantined: Bool) {
        lock.lock()
        defer { lock.unlock() }
        let open = openLocked()
        guard open.opened, let db else { return ([], open.quarantined) }

        var quarantined = open.quarantined
        let now = Date().timeIntervalSince1970
        let itemMap = Dictionary(items.map { ($0.fingerprint, $0) }, uniquingKeysWith: { first, _ in first })
        let wantedFingerprints = Set(itemMap.keys)

        guard execLocked("BEGIN IMMEDIATE;", on: db) == SQLITE_OK else {
            return ([], quarantined)
        }

        let existing = fetchAllBooksLocked(db)
        var existingByFP: [String: BookRow] = [:]
        for row in existing {
            if !wantedFingerprints.contains(row.fingerprint) {
                deleteBookLocked(fingerprint: row.fingerprint, on: db)
                continue
            }
            var adjusted = row
            // Interrupted locked opt-in must revert cleanly to locked_skipped while preserving committed pages.
            if row.lockedOptedIn == 1 && row.status != "ready" {
                revertLockedOptInLocked(fingerprint: row.fingerprint, updatedAt: now, on: db)
                adjusted = BookRow(
                    fingerprint: row.fingerprint,
                    itemID: row.itemID,
                    path: row.path,
                    fileName: row.fileName,
                    fileSize: row.fileSize,
                    fileMtimeNs: row.fileMtimeNs,
                    fileCtimeNs: row.fileCtimeNs,
                    pageCount: row.pageCount,
                    indexedPages: row.indexedPages,
                    status: "locked_skipped",
                    lockedOptedIn: 0,
                    tokenizerVersion: row.tokenizerVersion,
                    updatedAt: now
                )
            }
            if adjusted.tokenizerVersion < currentTokenizerVersion {
                resetBookForReindexLocked(fingerprint: adjusted.fingerprint, tokenizerVersion: currentTokenizerVersion, updatedAt: now, on: db)
                adjusted = BookRow(
                    fingerprint: adjusted.fingerprint,
                    itemID: adjusted.itemID,
                    path: adjusted.path,
                    fileName: adjusted.fileName,
                    fileSize: adjusted.fileSize,
                    fileMtimeNs: adjusted.fileMtimeNs,
                    fileCtimeNs: adjusted.fileCtimeNs,
                    pageCount: adjusted.pageCount,
                    indexedPages: 0,
                    status: "pending",
                    lockedOptedIn: 0,
                    tokenizerVersion: currentTokenizerVersion,
                    updatedAt: now
                )
            }
            if let live = itemMap[adjusted.fingerprint],
               adjusted.path != live.path || adjusted.fileName != live.fileName || adjusted.itemID != live.id.uuidString {
                updateBookPathLocked(
                    fingerprint: adjusted.fingerprint,
                    itemID: live.id.uuidString,
                    path: live.path,
                    fileName: live.fileName,
                    updatedAt: now,
                    on: db
                )
                adjusted = BookRow(
                    fingerprint: adjusted.fingerprint,
                    itemID: live.id.uuidString,
                    path: live.path,
                    fileName: live.fileName,
                    fileSize: adjusted.fileSize,
                    fileMtimeNs: adjusted.fileMtimeNs,
                    fileCtimeNs: adjusted.fileCtimeNs,
                    pageCount: adjusted.pageCount,
                    indexedPages: adjusted.indexedPages,
                    status: adjusted.status,
                    lockedOptedIn: adjusted.lockedOptedIn,
                    tokenizerVersion: adjusted.tokenizerVersion,
                    updatedAt: now
                )
            }
            if adjusted.status == "unreadable",
               let live = itemMap[adjusted.fingerprint],
               !live.path.isEmpty,
               FileManager.default.isReadableFile(atPath: live.path),
               LibraryFiles.isOnThisMac(URL(fileURLWithPath: live.path)) {
                resetUnreadableToPendingLocked(fingerprint: adjusted.fingerprint, updatedAt: now, on: db)
                adjusted = BookRow(
                    fingerprint: adjusted.fingerprint,
                    itemID: adjusted.itemID,
                    path: adjusted.path,
                    fileName: adjusted.fileName,
                    fileSize: adjusted.fileSize,
                    fileMtimeNs: adjusted.fileMtimeNs,
                    fileCtimeNs: adjusted.fileCtimeNs,
                    pageCount: adjusted.pageCount,
                    indexedPages: adjusted.indexedPages,
                    status: "pending",
                    lockedOptedIn: adjusted.lockedOptedIn,
                    tokenizerVersion: adjusted.tokenizerVersion,
                    updatedAt: now
                )
            }
            existingByFP[adjusted.fingerprint] = adjusted
        }

        for item in items where existingByFP[item.fingerprint] == nil {
            let inserted = BookRow(
                fingerprint: item.fingerprint,
                itemID: item.id.uuidString,
                path: item.path,
                fileName: item.fileName,
                fileSize: 0,
                fileMtimeNs: 0,
                fileCtimeNs: 0,
                pageCount: item.pageCount,
                indexedPages: 0,
                status: "pending",
                lockedOptedIn: 0,
                tokenizerVersion: currentTokenizerVersion,
                updatedAt: now
            )
            insertBookLocked(inserted, on: db)
            existingByFP[item.fingerprint] = inserted
        }

        let commitRC = execLocked("COMMIT;", on: db)
        if commitRC != SQLITE_OK {
            _ = execLocked("ROLLBACK;", on: db)
            if handleCorruptionIfNeededLocked(commitRC) { quarantined = true }
            return ([], quarantined)
        }

        let ordered = items.compactMap { existingByFP[$0.fingerprint] }
        return (ordered, quarantined)
    }

    func book(fingerprint: String) -> BookRow? {
        lock.lock()
        defer { lock.unlock() }
        guard openLocked().opened, let db else { return nil }
        let sql = """
        SELECT fingerprint, item_id, path, file_name, file_size, file_mtime_ns, file_ctime_ns,
               page_count, indexed_pages, status, locked_opted_in, tokenizer_version, updated_at
        FROM books WHERE fingerprint = ? LIMIT 1;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, fingerprint)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return readBookRow(stmt)
    }

    func removeBooks(fingerprints: Set<String>) {
        guard !fingerprints.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        guard openLocked().opened, let db else { return }
        guard execLocked("BEGIN IMMEDIATE;", on: db) == SQLITE_OK else { return }
        for fp in fingerprints {
            deleteBookLocked(fingerprint: fp, on: db)
        }
        if execLocked("COMMIT;", on: db) != SQLITE_OK {
            _ = execLocked("ROLLBACK;", on: db)
        }
    }

    func renameOrMoveBook(fingerprint: String, itemID: String, path: String, fileName: String) {
        lock.lock()
        defer { lock.unlock() }
        guard openLocked().opened, let db else { return }
        updateBookPathLocked(
            fingerprint: fingerprint,
            itemID: itemID,
            path: path,
            fileName: fileName,
            updatedAt: Date().timeIntervalSince1970,
            on: db
        )
    }

    func markBookStatus(fingerprint: String, status: String, pageCount: Int? = nil, lockedOptedIn: Int? = nil) {
        lock.lock()
        defer { lock.unlock() }
        guard openLocked().opened, let db else { return }
        let now = Date().timeIntervalSince1970
        var sets = ["status = ?", "updated_at = ?"]
        if pageCount != nil { sets.append("page_count = ?") }
        if lockedOptedIn != nil { sets.append("locked_opted_in = ?") }
        let sql = "UPDATE books SET \(sets.joined(separator: ", ")) WHERE fingerprint = ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        var idx: Int32 = 1
        bindText(stmt, idx, status); idx += 1
        sqlite3_bind_double(stmt, idx, now); idx += 1
        if let pageCount { sqlite3_bind_int64(stmt, idx, Int64(pageCount)); idx += 1 }
        if let lockedOptedIn { sqlite3_bind_int64(stmt, idx, Int64(lockedOptedIn)); idx += 1 }
        bindText(stmt, idx, fingerprint)
        sqlite3_step(stmt)
    }

    /// Marks an un-opted-in book as `locked_skipped` without overwriting concurrent opt-in or completion.
    /// Returns `true` when this call transitioned the row to `locked_skipped`.
    func markLockedSkippedIfNotOptedIn(fingerprint: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard openLocked().opened, let db else { return false }
        let now = Date().timeIntervalSince1970
        let sql = """
        UPDATE books
        SET status = 'locked_skipped', locked_opted_in = 0, updated_at = ?
        WHERE fingerprint = ? AND locked_opted_in = 0 AND status != 'ready';
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, now)
        bindText(stmt, 2, fingerprint)
        guard sqlite3_step(stmt) == SQLITE_DONE else { return false }
        return sqlite3_changes(db) > 0
    }

    func prepareBookForIndexing(
        fingerprint: String,
        itemID: String,
        path: String,
        fileName: String,
        pageCount: Int,
        fileSize: Int64,
        mtimeNs: Int64,
        ctimeNs: Int64,
        status: String,
        lockedOptedIn: Int,
        tokenizerVersion: Int
    ) {
        lock.lock()
        defer { lock.unlock() }
        guard openLocked().opened, let db else { return }
        let sql = """
        INSERT INTO books(
            fingerprint, item_id, path, file_name, file_size, file_mtime_ns, file_ctime_ns,
            page_count, indexed_pages, status, locked_opted_in, tokenizer_version, updated_at
        ) VALUES(?, ?, ?, ?, ?, ?, ?, ?, 0, ?, ?, ?, ?)
        ON CONFLICT(fingerprint) DO UPDATE SET
            item_id = excluded.item_id,
            path = excluded.path,
            file_name = excluded.file_name,
            page_count = excluded.page_count,
            file_size = excluded.file_size,
            file_mtime_ns = excluded.file_mtime_ns,
            file_ctime_ns = excluded.file_ctime_ns,
            status = excluded.status,
            locked_opted_in = excluded.locked_opted_in,
            tokenizer_version = excluded.tokenizer_version,
            updated_at = excluded.updated_at;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, fingerprint)
        bindText(stmt, 2, itemID)
        bindText(stmt, 3, path)
        bindText(stmt, 4, fileName)
        sqlite3_bind_int64(stmt, 5, fileSize)
        sqlite3_bind_int64(stmt, 6, mtimeNs)
        sqlite3_bind_int64(stmt, 7, ctimeNs)
        sqlite3_bind_int64(stmt, 8, Int64(pageCount))
        bindText(stmt, 9, status)
        sqlite3_bind_int64(stmt, 10, Int64(lockedOptedIn))
        sqlite3_bind_int64(stmt, 11, Int64(tokenizerVersion))
        sqlite3_bind_double(stmt, 12, Date().timeIntervalSince1970)
        sqlite3_step(stmt)
    }

    @discardableResult
    func commitBatch(
        fingerprint: String,
        pageCount: Int,
        nextIndexedPages: Int,
        status: String,
        lockedOptedIn: Int,
        fileSize: Int64,
        mtimeNs: Int64,
        ctimeNs: Int64,
        tokenizerVersion: Int,
        pages: [IndexedPageInput]
    ) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard openLocked().opened, let db else { return false }

        guard execLocked("BEGIN IMMEDIATE;", on: db) == SQLITE_OK else { return false }

        let deletePageSQL = "DELETE FROM pages WHERE fingerprint = ? AND page_index = ?;"
        let insertPageSQL = """
        INSERT INTO pages(fingerprint, page_index, printed_label, page_state, raw_text)
        VALUES(?, ?, ?, ?, ?);
        """
        let insertFTSSQL = "INSERT INTO pages_fts(rowid, words, cjk_grams, cjk_chars) VALUES(?, ?, ?, ?);"

        var delStmt: OpaquePointer?
        var insStmt: OpaquePointer?
        var ftsStmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, deletePageSQL, -1, &delStmt, nil) == SQLITE_OK,
              sqlite3_prepare_v2(db, insertPageSQL, -1, &insStmt, nil) == SQLITE_OK else {
            sqlite3_finalize(delStmt)
            sqlite3_finalize(insStmt)
            _ = execLocked("ROLLBACK;", on: db)
            return false
        }
        defer {
            sqlite3_finalize(delStmt)
            sqlite3_finalize(insStmt)
            sqlite3_finalize(ftsStmt)
        }

        if ftsAvailable {
            guard sqlite3_prepare_v2(db, insertFTSSQL, -1, &ftsStmt, nil) == SQLITE_OK else {
                _ = execLocked("ROLLBACK;", on: db)
                return false
            }
        }

        for page in pages {
            sqlite3_reset(delStmt)
            sqlite3_clear_bindings(delStmt)
            bindText(delStmt, 1, fingerprint)
            sqlite3_bind_int64(delStmt, 2, Int64(page.pageIndex))
            let delRC = sqlite3_step(delStmt)
            if delRC != SQLITE_DONE {
                _ = execLocked("ROLLBACK;", on: db)
                _ = handleCorruptionIfNeededLocked(delRC)
                return false
            }

            sqlite3_reset(insStmt)
            sqlite3_clear_bindings(insStmt)
            bindText(insStmt, 1, fingerprint)
            sqlite3_bind_int64(insStmt, 2, Int64(page.pageIndex))
            if let label = page.printedLabel {
                bindText(insStmt, 3, label)
            } else {
                sqlite3_bind_null(insStmt, 3)
            }
            bindText(insStmt, 4, page.pageState)
            bindText(insStmt, 5, page.rawText)
            let insRC = sqlite3_step(insStmt)
            if insRC != SQLITE_DONE {
                _ = execLocked("ROLLBACK;", on: db)
                _ = handleCorruptionIfNeededLocked(insRC)
                return false
            }

            if ftsAvailable, let ftsStmt, page.pageState == "text",
               !page.words.isEmpty || !page.cjkGrams.isEmpty || !page.cjkChars.isEmpty {
                let rowID = sqlite3_last_insert_rowid(db)
                sqlite3_reset(ftsStmt)
                sqlite3_clear_bindings(ftsStmt)
                sqlite3_bind_int64(ftsStmt, 1, rowID)
                bindText(ftsStmt, 2, page.words)
                bindText(ftsStmt, 3, page.cjkGrams)
                bindText(ftsStmt, 4, page.cjkChars)
                let ftsRC = sqlite3_step(ftsStmt)
                if ftsRC != SQLITE_DONE {
                    _ = execLocked("ROLLBACK;", on: db)
                    _ = handleCorruptionIfNeededLocked(ftsRC)
                    return false
                }
            }
        }

        let updateBookSQL = """
        UPDATE books
        SET page_count = ?, indexed_pages = ?, status = ?, locked_opted_in = ?,
            file_size = ?, file_mtime_ns = ?, file_ctime_ns = ?, tokenizer_version = ?, updated_at = ?
        WHERE fingerprint = ?;
        """
        var updStmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, updateBookSQL, -1, &updStmt, nil) == SQLITE_OK else {
            _ = execLocked("ROLLBACK;", on: db)
            return false
        }
        defer { sqlite3_finalize(updStmt) }
        sqlite3_bind_int64(updStmt, 1, Int64(pageCount))
        sqlite3_bind_int64(updStmt, 2, Int64(nextIndexedPages))
        bindText(updStmt, 3, status)
        sqlite3_bind_int64(updStmt, 4, Int64(lockedOptedIn))
        sqlite3_bind_int64(updStmt, 5, fileSize)
        sqlite3_bind_int64(updStmt, 6, mtimeNs)
        sqlite3_bind_int64(updStmt, 7, ctimeNs)
        sqlite3_bind_int64(updStmt, 8, Int64(tokenizerVersion))
        sqlite3_bind_double(updStmt, 9, Date().timeIntervalSince1970)
        bindText(updStmt, 10, fingerprint)

        let updRC = sqlite3_step(updStmt)
        if updRC != SQLITE_DONE {
            _ = execLocked("ROLLBACK;", on: db)
            _ = handleCorruptionIfNeededLocked(updRC)
            return false
        }

        let commitRC = execLocked("COMMIT;", on: db)
        if commitRC != SQLITE_OK {
            _ = execLocked("ROLLBACK;", on: db)
            _ = handleCorruptionIfNeededLocked(commitRC)
            return false
        }
        return true
    }

    // MARK: - Search & Unsearchable Pages

    func queryCandidatesFair(
        matchExpr: String,
        fingerprints: [String],
        bookLimit: Int,
        uncappedPageLimit: Int = 200
    ) -> CandidateQueryOutcome {
        guard !matchExpr.isEmpty, !fingerprints.isEmpty, bookLimit > 0, uncappedPageLimit > 0 else {
            return CandidateQueryOutcome(candidates: [], totalMatchingPages: 0, totalMatchingBooks: 0, isTruncated: false)
        }
        lock.lock()
        defer { lock.unlock() }
        guard openLocked().opened, let db, ftsAvailable else {
            return CandidateQueryOutcome(candidates: [], totalMatchingPages: 0, totalMatchingBooks: 0, isTruncated: false)
        }

        let useFilter = fingerprints.count <= 900
        let allowedSet = useFilter ? nil : Set(fingerprints)
        let placeholders = useFilter ? Array(repeating: "?", count: fingerprints.count).joined(separator: ",") : ""
        let filterClause = useFilter ? "AND p.fingerprint IN (\(placeholders))" : ""

        // Step 1: Single lightweight FTS5 pass fetching ONLY (id, fingerprint, page_index, bm25 rank) — zero raw_text I/O.
        let scanSQL = """
        SELECT p.id, p.fingerprint, p.page_index, bm25(pages_fts) AS rank
        FROM pages_fts
        JOIN pages p ON p.id = pages_fts.rowid
        WHERE pages_fts MATCH ?
          AND p.page_state = 'text'
          \(filterClause)
        ORDER BY rank ASC, p.page_index ASC;
        """

        var scanStmt: OpaquePointer?
        let prepRC = sqlite3_prepare_v2(db, scanSQL, -1, &scanStmt, nil)
        guard prepRC == SQLITE_OK else {
            _ = handleCorruptionIfNeededLocked(prepRC)
            return CandidateQueryOutcome(candidates: [], totalMatchingPages: 0, totalMatchingBooks: 0, isTruncated: false)
        }
        defer { sqlite3_finalize(scanStmt) }

        var idx: Int32 = 1
        bindText(scanStmt, idx, matchExpr); idx += 1
        if useFilter {
            for fp in fingerprints {
                bindText(scanStmt, idx, fp)
                idx += 1
            }
        }

        struct LightHit {
            let rowID: Int64
            let fingerprint: String
            let pageIndex: Int
            let rank: Double
        }

        var totalPages = 0
        var bookOrder: [String] = []
        var hitsByBook: [String: [LightHit]] = [:]
        var matchingPagesByBook: [String: Int] = [:]
        var allUncapped: [LightHit] = []
        allUncapped.reserveCapacity(min(uncappedPageLimit, 64))

        while true {
            let rc = sqlite3_step(scanStmt)
            if rc == SQLITE_ROW {
                let fp = columnString(scanStmt, 1) ?? ""
                if let allowedSet, !allowedSet.contains(fp) { continue }
                let hit = LightHit(
                    rowID: sqlite3_column_int64(scanStmt, 0),
                    fingerprint: fp,
                    pageIndex: Int(sqlite3_column_int64(scanStmt, 2)),
                    rank: sqlite3_column_double(scanStmt, 3)
                )
                totalPages += 1
                matchingPagesByBook[fp, default: 0] += 1
                if totalPages <= uncappedPageLimit {
                    allUncapped.append(hit)
                }
                if hitsByBook[fp] == nil {
                    bookOrder.append(fp)
                    hitsByBook[fp] = [hit]
                } else {
                    // Keep up to the full page budget when only a few books match, scaling down smoothly for wide queries.
                    let retainLimit = bookOrder.count <= 5
                        ? uncappedPageLimit
                        : max(4, uncappedPageLimit / bookOrder.count)
                    if (hitsByBook[fp]?.count ?? 0) < retainLimit {
                        hitsByBook[fp]?.append(hit)
                    }
                }
            } else if rc == SQLITE_DONE {
                break
            } else {
                _ = handleCorruptionIfNeededLocked(rc)
                break
            }
        }

        let totalBooks = bookOrder.count
        guard totalPages > 0 else {
            return CandidateQueryOutcome(candidates: [], totalMatchingPages: 0, totalMatchingBooks: 0, isTruncated: false)
        }

        let isTruncated = totalPages > uncappedPageLimit
        let selectedHits: [LightHit]
        if !isTruncated {
            selectedHits = allUncapped
        } else {
            // Fair round-robin across top `bookLimit` books (already ordered by best bm25 rank),
            // giving few matching books the full `uncappedPageLimit` budget instead of capping at 3 pages.
            let chosenBooks = Array(bookOrder.prefix(bookLimit))
            let totalBudget = max(chosenBooks.count, uncappedPageLimit)
            var picked: [LightHit] = []
            picked.reserveCapacity(totalBudget)
            var tier = 0
            while picked.count < totalBudget {
                var addedInTier = false
                for fp in chosenBooks {
                    if let list = hitsByBook[fp], tier < list.count {
                        picked.append(list[tier])
                        addedInTier = true
                        if picked.count >= totalBudget { break }
                    }
                }
                if !addedInTier { break }
                tier += 1
            }
            selectedHits = picked
        }

        // Step 2: Point-lookup raw_text + printed_label ONLY for the winning `selectedHits` via primary key.
        let idPlaceholders = Array(repeating: "?", count: selectedHits.count).joined(separator: ",")
        let fetchSQL = "SELECT id, printed_label, raw_text FROM pages WHERE id IN (\(idPlaceholders));"
        var fetchStmt: OpaquePointer?
        let fetchPrepRC = sqlite3_prepare_v2(db, fetchSQL, -1, &fetchStmt, nil)
        guard fetchPrepRC == SQLITE_OK else {
            _ = handleCorruptionIfNeededLocked(fetchPrepRC)
            return CandidateQueryOutcome(
                candidates: [],
                totalMatchingPages: totalPages,
                totalMatchingBooks: totalBooks,
                isTruncated: isTruncated,
                matchingPagesByBook: matchingPagesByBook
            )
        }
        defer { sqlite3_finalize(fetchStmt) }

        for (i, hit) in selectedHits.enumerated() {
            sqlite3_bind_int64(fetchStmt, Int32(i + 1), hit.rowID)
        }

        var payloadByID: [Int64: (printedLabel: String?, rawText: String)] = [:]
        payloadByID.reserveCapacity(selectedHits.count)
        while sqlite3_step(fetchStmt) == SQLITE_ROW {
            let rowID = sqlite3_column_int64(fetchStmt, 0)
            payloadByID[rowID] = (columnString(fetchStmt, 1), columnString(fetchStmt, 2) ?? "")
        }

        let rows: [CandidatePageRow] = selectedHits.compactMap { hit in
            guard let payload = payloadByID[hit.rowID] else { return nil }
            return CandidatePageRow(
                fingerprint: hit.fingerprint,
                pageIndex: hit.pageIndex,
                printedLabel: payload.printedLabel,
                rawText: payload.rawText,
                rank: hit.rank
            )
        }

        return CandidateQueryOutcome(
            candidates: rows,
            totalMatchingPages: totalPages,
            totalMatchingBooks: totalBooks,
            isTruncated: isTruncated,
            matchingPagesByBook: matchingPagesByBook
        )
    }

    func queryAllPagesInBook(matchExpr: String, fingerprint: String) -> [CandidatePageRow] {
        guard !matchExpr.isEmpty, !fingerprint.isEmpty else { return [] }
        lock.lock()
        defer { lock.unlock() }
        guard openLocked().opened, let db, ftsAvailable else { return [] }

        let sql = """
        SELECT p.fingerprint, p.page_index, p.printed_label, p.raw_text, bm25(pages_fts) AS rank
        FROM pages_fts
        JOIN pages p ON p.id = pages_fts.rowid
        WHERE pages_fts MATCH ?
          AND p.page_state = 'text'
          AND p.fingerprint = ?
        ORDER BY p.page_index ASC;
        """
        var stmt: OpaquePointer?
        let prepRC = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard prepRC == SQLITE_OK else {
            _ = handleCorruptionIfNeededLocked(prepRC)
            return []
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, matchExpr)
        bindText(stmt, 2, fingerprint)

        var rows: [CandidatePageRow] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                rows.append(CandidatePageRow(
                    fingerprint: columnString(stmt, 0) ?? fingerprint,
                    pageIndex: Int(sqlite3_column_int64(stmt, 1)),
                    printedLabel: columnString(stmt, 2),
                    rawText: columnString(stmt, 3) ?? "",
                    rank: sqlite3_column_double(stmt, 4)
                ))
            } else if rc == SQLITE_DONE {
                break
            } else {
                _ = handleCorruptionIfNeededLocked(rc)
                break
            }
        }
        return rows
    }

    func queryCandidates(matchExpr: String, fingerprints: [String], limit: Int) -> [CandidatePageRow] {
        guard !matchExpr.isEmpty, !fingerprints.isEmpty, limit > 0 else { return [] }
        lock.lock()
        defer { lock.unlock() }
        guard openLocked().opened, let db, ftsAvailable else { return [] }
        let useFilter = fingerprints.count <= 900
        let placeholders = useFilter ? Array(repeating: "?", count: fingerprints.count).joined(separator: ",") : ""
        let filterClause = useFilter ? "AND p.fingerprint IN (\(placeholders))" : ""
        return queryCandidatesLocked(
            db: db,
            matchExpr: matchExpr,
            fingerprints: fingerprints,
            useFilter: useFilter,
            allowedSet: useFilter ? nil : Set(fingerprints),
            filterClause: filterClause,
            limit: limit
        )
    }

    private func queryCandidatesLocked(
        db: OpaquePointer,
        matchExpr: String,
        fingerprints: [String],
        useFilter: Bool,
        allowedSet: Set<String>?,
        filterClause: String,
        limit: Int
    ) -> [CandidatePageRow] {
        let sql = """
        SELECT p.fingerprint, p.page_index, p.printed_label, p.raw_text, bm25(pages_fts) AS rank
        FROM pages_fts
        JOIN pages p ON p.id = pages_fts.rowid
        WHERE pages_fts MATCH ?
          AND p.page_state = 'text'
          \(filterClause)
        ORDER BY rank ASC, p.page_index ASC
        LIMIT ?;
        """

        var stmt: OpaquePointer?
        let prepRC = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard prepRC == SQLITE_OK else {
            _ = handleCorruptionIfNeededLocked(prepRC)
            return []
        }
        defer { sqlite3_finalize(stmt) }

        var idx: Int32 = 1
        bindText(stmt, idx, matchExpr); idx += 1
        if useFilter {
            for fp in fingerprints {
                bindText(stmt, idx, fp)
                idx += 1
            }
        }
        let sqlLimit = useFilter ? limit : max(limit * 4, 1000)
        sqlite3_bind_int64(stmt, idx, Int64(sqlLimit))

        var rows: [CandidatePageRow] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                let fp = columnString(stmt, 0) ?? ""
                if let allowedSet, !allowedSet.contains(fp) { continue }
                let pageIndex = Int(sqlite3_column_int64(stmt, 1))
                let printedLabel = columnString(stmt, 2)
                let rawText = columnString(stmt, 3) ?? ""
                let rank = sqlite3_column_double(stmt, 4)
                rows.append(CandidatePageRow(
                    fingerprint: fp,
                    pageIndex: pageIndex,
                    printedLabel: printedLabel,
                    rawText: rawText,
                    rank: rank
                ))
                if rows.count >= limit { break }
            } else if rc == SQLITE_DONE {
                break
            } else {
                _ = handleCorruptionIfNeededLocked(rc)
                break
            }
        }
        return rows
    }

    func unsearchablePages(for fingerprints: [String]) -> [String: UnsearchablePageInfo] {
        guard !fingerprints.isEmpty else { return [:] }
        lock.lock()
        defer { lock.unlock() }
        guard openLocked().opened, let db else { return [:] }

        var result: [String: UnsearchablePageInfo] = [:]
        let batchSize = 800
        var offset = 0
        while offset < fingerprints.count {
            let slice = Array(fingerprints[offset..<min(fingerprints.count, offset + batchSize)])
            offset += batchSize
            let placeholders = Array(repeating: "?", count: slice.count).joined(separator: ",")

            let bookSQL = "SELECT fingerprint, status, page_count FROM books WHERE fingerprint IN (\(placeholders));"
            var bStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, bookSQL, -1, &bStmt, nil) == SQLITE_OK {
                for (i, fp) in slice.enumerated() { bindText(bStmt, Int32(i + 1), fp) }
                while sqlite3_step(bStmt) == SQLITE_ROW {
                    let fp = columnString(bStmt, 0) ?? ""
                    let status = columnString(bStmt, 1) ?? ""
                    let pageCount = Int(sqlite3_column_int64(bStmt, 2))
                    var info = result[fp] ?? UnsearchablePageInfo()
                    info.pageCount = pageCount
                    if status == "locked_skipped" {
                        info.isLockedSkipped = true
                    } else if status == "unreadable" {
                        info.isUnreadable = true
                    }
                    result[fp] = info
                }
                sqlite3_finalize(bStmt)
            }

            let pageSQL = """
            SELECT fingerprint, page_index, page_state
            FROM pages
            WHERE fingerprint IN (\(placeholders)) AND page_state != 'text'
            ORDER BY page_index ASC;
            """
            var pStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, pageSQL, -1, &pStmt, nil) == SQLITE_OK {
                for (i, fp) in slice.enumerated() { bindText(pStmt, Int32(i + 1), fp) }
                while sqlite3_step(pStmt) == SQLITE_ROW {
                    let fp = columnString(pStmt, 0) ?? ""
                    let pageNumber = Int(sqlite3_column_int64(pStmt, 1)) + 1 // 1-based
                    let state = columnString(pStmt, 2) ?? ""
                    var info = result[fp] ?? UnsearchablePageInfo()
                    switch state {
                    case "scanned_unread":
                        info.scannedPages.append(pageNumber)
                    case "not_allowed":
                        info.notAllowedPages.append(pageNumber)
                    case "empty":
                        info.emptyPages.append(pageNumber)
                    default:
                        break
                    }
                    result[fp] = info
                }
                sqlite3_finalize(pStmt)
            }
        }
        return result
    }

    // MARK: - Private SQLite Helpers

    private func execLocked(_ sql: String, on db: OpaquePointer) -> Int32 {
        sqlite3_exec(db, sql, nil, nil, nil)
    }

    private func bindText(_ stmt: OpaquePointer?, _ index: Int32, _ value: String) {
        _ = value.withCString { cStr in
            sqlite3_bind_text(stmt, index, cStr, -1, sqliteTransient)
        }
    }

    private func columnString(_ stmt: OpaquePointer?, _ index: Int32) -> String? {
        guard let cStr = sqlite3_column_text(stmt, index) else { return nil }
        return String(cString: cStr)
    }

    private func readBookRow(_ stmt: OpaquePointer?) -> BookRow {
        BookRow(
            fingerprint: columnString(stmt, 0) ?? "",
            itemID: columnString(stmt, 1) ?? "",
            path: columnString(stmt, 2) ?? "",
            fileName: columnString(stmt, 3) ?? "",
            fileSize: sqlite3_column_int64(stmt, 4),
            fileMtimeNs: sqlite3_column_int64(stmt, 5),
            fileCtimeNs: sqlite3_column_int64(stmt, 6),
            pageCount: Int(sqlite3_column_int64(stmt, 7)),
            indexedPages: Int(sqlite3_column_int64(stmt, 8)),
            status: columnString(stmt, 9) ?? "pending",
            lockedOptedIn: Int(sqlite3_column_int64(stmt, 10)),
            tokenizerVersion: Int(sqlite3_column_int64(stmt, 11)),
            updatedAt: sqlite3_column_double(stmt, 12)
        )
    }

    private func fetchAllBooksLocked(_ db: OpaquePointer) -> [BookRow] {
        let sql = """
        SELECT fingerprint, item_id, path, file_name, file_size, file_mtime_ns, file_ctime_ns,
               page_count, indexed_pages, status, locked_opted_in, tokenizer_version, updated_at
        FROM books;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        var rows: [BookRow] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            rows.append(readBookRow(stmt))
        }
        return rows
    }

    private func insertBookLocked(_ row: BookRow, on db: OpaquePointer) {
        let sql = """
        INSERT OR IGNORE INTO books(
            fingerprint, item_id, path, file_name, file_size, file_mtime_ns, file_ctime_ns,
            page_count, indexed_pages, status, locked_opted_in, tokenizer_version, updated_at
        ) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, row.fingerprint)
        bindText(stmt, 2, row.itemID)
        bindText(stmt, 3, row.path)
        bindText(stmt, 4, row.fileName)
        sqlite3_bind_int64(stmt, 5, row.fileSize)
        sqlite3_bind_int64(stmt, 6, row.fileMtimeNs)
        sqlite3_bind_int64(stmt, 7, row.fileCtimeNs)
        sqlite3_bind_int64(stmt, 8, Int64(row.pageCount))
        sqlite3_bind_int64(stmt, 9, Int64(row.indexedPages))
        bindText(stmt, 10, row.status)
        sqlite3_bind_int64(stmt, 11, Int64(row.lockedOptedIn))
        sqlite3_bind_int64(stmt, 12, Int64(row.tokenizerVersion))
        sqlite3_bind_double(stmt, 13, row.updatedAt)
        sqlite3_step(stmt)
    }

    private func deleteBookLocked(fingerprint: String, on db: OpaquePointer) {
        let sql = "DELETE FROM books WHERE fingerprint = ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, fingerprint)
        sqlite3_step(stmt)
    }

    private func updateBookPathLocked(
        fingerprint: String,
        itemID: String,
        path: String,
        fileName: String,
        updatedAt: Double,
        on db: OpaquePointer
    ) {
        let sql = "UPDATE books SET item_id = ?, path = ?, file_name = ?, updated_at = ? WHERE fingerprint = ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, itemID)
        bindText(stmt, 2, path)
        bindText(stmt, 3, fileName)
        sqlite3_bind_double(stmt, 4, updatedAt)
        bindText(stmt, 5, fingerprint)
        sqlite3_step(stmt)
    }

    private func revertLockedOptInLocked(fingerprint: String, updatedAt: Double, on db: OpaquePointer) {
        let sql = "UPDATE books SET status = 'locked_skipped', locked_opted_in = 0, updated_at = ? WHERE fingerprint = ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, updatedAt)
        bindText(stmt, 2, fingerprint)
        sqlite3_step(stmt)
    }

    private func resetUnreadableToPendingLocked(fingerprint: String, updatedAt: Double, on db: OpaquePointer) {
        let sql = "UPDATE books SET status = 'pending', updated_at = ? WHERE fingerprint = ? AND status = 'unreadable';"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, updatedAt)
        bindText(stmt, 2, fingerprint)
        sqlite3_step(stmt)
    }

    private func resetBookForReindexLocked(fingerprint: String, tokenizerVersion: Int, updatedAt: Double, on db: OpaquePointer) {
        var delStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "DELETE FROM pages WHERE fingerprint = ?;", -1, &delStmt, nil) == SQLITE_OK {
            bindText(delStmt, 1, fingerprint)
            sqlite3_step(delStmt)
            sqlite3_finalize(delStmt)
        }
        var updStmt: OpaquePointer?
        let sql = "UPDATE books SET indexed_pages = 0, status = 'pending', locked_opted_in = 0, tokenizer_version = ?, updated_at = ? WHERE fingerprint = ?;"
        if sqlite3_prepare_v2(db, sql, -1, &updStmt, nil) == SQLITE_OK {
            sqlite3_bind_int64(updStmt, 1, Int64(tokenizerVersion))
            sqlite3_bind_double(updStmt, 2, updatedAt)
            bindText(updStmt, 3, fingerprint)
            sqlite3_step(updStmt)
            sqlite3_finalize(updStmt)
        }
    }
}
