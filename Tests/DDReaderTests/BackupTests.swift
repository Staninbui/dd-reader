import AppKit
import Foundation
import PDFKit
import Testing
@testable import DDReader

@MainActor
@Suite(.exclusive)
struct BackupTests {
    private enum SimulatedCrashError: Error {
        case abortPreparing
        case abortCommitting
    }

    private final class FakeClock {
        var now: Date
        init(_ initial: Date) { self.now = initial }
    }

    private struct Sandbox {
        let root: URL
        let supportDir: URL
        let backupDir: URL
        let notesURL: URL
        let vocabularyURL: URL
        let journalURL: URL
        let historyURL: URL
        let libraryURL: URL
        let coverDir: URL

        init() throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("DD-backup-\(UUID().uuidString)", isDirectory: true)
            supportDir = root.appendingPathComponent("Support", isDirectory: true)
            backupDir = root.appendingPathComponent("Backups", isDirectory: true)
            notesURL = supportDir.appendingPathComponent("notes.json")
            vocabularyURL = supportDir.appendingPathComponent("vocabulary.json")
            journalURL = supportDir.appendingPathComponent("vocabulary-recent.jsonl")
            historyURL = supportDir.appendingPathComponent("reading-history.json")
            libraryURL = supportDir.appendingPathComponent("library.json")
            coverDir = supportDir.appendingPathComponent("covers", isDirectory: true)
            try FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
        }

        func cleanup() {
            try? FileManager.default.removeItem(at: root)
        }
    }

    private static var isoCalendarUTC: Calendar {
        var cal = Calendar(identifier: .iso8601)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }

    private static func makeDate(year: Int, month: Int, day: Int, hour: Int = 12, minute: Int = 0, second: Int = 0,
                                 calendar: Calendar = isoCalendarUTC) -> Date {
        let comps = DateComponents(timeZone: calendar.timeZone, year: year, month: month, day: day,
                                   hour: hour, minute: minute, second: second)
        return calendar.date(from: comps)!
    }

    private static func dayString(_ date: Date, calendar: Calendar = isoCalendarUTC) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year!, comps.month!, comps.day!)
    }

    private func makePDF(_ pages: [[String]], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let doc = PDFDocument()
        let rect = CGRect(x: 0, y: 0, width: 612, height: 792)
        for (i, lines) in pages.enumerated() {
            let data = NSMutableData()
            var box = rect
            let ctx = try #require(CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil))
            ctx.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            NSColor.white.setFill()
            rect.fill()
            for (lineIndex, line) in lines.enumerated() {
                (line as NSString).draw(
                    at: CGPoint(x: 50, y: 710 - lineIndex * 36),
                    withAttributes: [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor.black]
                )
            }
            NSGraphicsContext.restoreGraphicsState()
            ctx.endPDFPage()
            ctx.closePDF()
            let page = try #require(PDFDocument(data: data as Data)?.page(at: 0))
            doc.insert(page, at: i)
        }
        try #require(doc.write(to: url))
    }

    private func makeSnapshot(quote: String, pageIndex: Int = 0, rect: CGRect = CGRect(x: 50, y: 700, width: 120, height: 14)) -> SelectionSnapshot {
        SelectionSnapshot(
            pageIndex: pageIndex, printedPageLabel: nil, chapterTitle: nil,
            rawQuote: quote, normalizedQuote: quote, prefix: "", suffix: "",
            lineRects: [CodableRect(rect)],
            lineRanges: [CodableRange(NSRange(location: 0, length: quote.count))],
            columnFractionX: 0.3, columnSide: "left"
        )
    }

    private func makeWordContext(fingerprint: String, bookTitle: String = "Book", sentence: String, surface: String, at date: Date) -> WordContext {
        WordContext(documentFingerprint: fingerprint, bookTitle: bookTitle, pageIndex: 0, pageLabel: nil,
                    sentence: sentence, surface: surface, lookedUpAt: date)
    }

    private func makeStores(in sandbox: Sandbox, vocabDebounce: TimeInterval = 0) -> (
        notes: NoteStore, vocab: VocabularyStore, history: ReadingHistory, library: LibraryStore
    ) {
        let notes = NoteStore(storageURL: sandbox.notesURL, debounceInterval: 0)
        let vocab = VocabularyStore(storageURL: sandbox.vocabularyURL, debounceInterval: vocabDebounce)
        let history = ReadingHistory(storageURL: sandbox.historyURL, debounceInterval: 0)
        let library = LibraryStore(storageURL: sandbox.libraryURL, coverDirectory: sandbox.coverDir)
        library.saveDelay = 0
        return (notes, vocab, history, library)
    }

    private func makeManager(in sandbox: Sandbox, clock: FakeClock, calendar: Calendar = isoCalendarUTC) -> BackupManager {
        BackupManager(
            backupDirectory: sandbox.backupDir,
            notesURL: sandbox.notesURL,
            vocabularyURL: sandbox.vocabularyURL,
            historyURL: sandbox.historyURL,
            libraryURL: sandbox.libraryURL,
            calendar: calendar,
            now: { clock.now }
        )
    }

    private func wire(_ manager: BackupManager, notes: NoteStore, vocab: VocabularyStore, history: ReadingHistory, library: LibraryStore) {
        let allow: () -> Bool = { [weak manager] in manager?.allowStoreWrite() ?? true }
        notes.shouldAllowWrite = allow
        vocab.shouldAllowWrite = allow
        history.shouldAllowWrite = allow
        library.shouldAllowWrite = allow
        let hook: () -> Void = { [weak manager] in manager?.backupIfNeededBeforeMutation() }
        notes.onBeforeWrite = hook
        vocab.onBeforeWrite = hook
        history.onBeforeWrite = hook
        library.onBeforeWrite = hook
    }

    private func suspendAndDrain(notes: NoteStore, vocab: VocabularyStore, history: ReadingHistory, library: LibraryStore, manager: BackupManager) {
        notes.flushDrafts()
        history.flushCurrent()
        vocab.flush()
        vocab.drainWriter()
        library.suspendAndDrainForRestore()
        manager.flush()
    }

    private func reloadAll(notes: NoteStore, vocab: VocabularyStore, history: ReadingHistory, library: LibraryStore) {
        notes.load()
        vocab.load()
        history.load()
        library.load()
    }

    private func decodeManifest(at snapshotDir: URL) throws -> BackupManifest {
        let data = try Data(contentsOf: snapshotDir.appendingPathComponent("manifest.json"))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(BackupManifest.self, from: data)
    }

    private func host(_ r: Reader) -> ReadingWindow {
        let w = ReadingWindow(contentRect: CGRect(x: 0, y: 0, width: 940, height: 700),
                              styleMask: .titled, backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.reader = r
        NotificationCenter.default.removeObserver(w, name: NSApplication.didResignActiveNotification, object: nil)
        let session = DictionarySession(service: TestDictionary([:]), speaker: Speaker())
        w.contentView = ReadingWorkspace(reader: r, dictionary: session)
        w.contentView?.layoutSubtreeIfNeeded()
        return w
    }

    private func visibleTextLabels(in view: NSView) -> [String] {
        var result: [String] = []
        if let field = view as? NSTextField, !field.isHidden, !field.stringValue.isEmpty {
            result.append(field.stringValue)
        }
        for sub in view.subviews {
            result.append(contentsOf: visibleTextLabels(in: sub))
        }
        return result
    }

    // MARK: - Acceptance 1: Same-day multiple edits produce 1 pre-first-edit backup, standalone readable

    @Test func sameDayMultipleEditsCreateSingleReadableDailyBackup() throws {
        _ = NSApplication.shared
        let sandbox = try Sandbox()
        defer { sandbox.cleanup() }

        let pdfURL = sandbox.root.appendingPathComponent("PaperA.pdf")
        try makePDF([["Page 1 alpha throughput latency."], ["Page 2 conclusions."]], to: pdfURL)
        let fp = try ReadingHistory.fingerprint(of: pdfURL)

        let day0 = Self.makeDate(year: 2026, month: 12, day: 26, hour: 18)
        let clock = FakeClock(day0)
        let stores = makeStores(in: sandbox)

        // Seed Day 0 state on disk before Day 1 edits begin.
        let r0 = Reader(history: stores.history, notes: stores.notes)
        let w0 = host(r0)
        defer { w0.close() }
        try r0.open(pdfURL)
        stores.history.flushCurrent()
        stores.library.sync(with: stores.history.records)
        stores.library.flush()

        _ = stores.notes.addHighlight(documentFingerprint: fp, displayName: "PaperA.pdf", pageCount: 2,
                                      lastPath: pdfURL.path, source: makeSnapshot(quote: "alpha"))
        _ = stores.notes.addNote(documentFingerprint: fp, documentTitle: "PaperA.pdf", pageCount: 2,
                                 lastPath: pdfURL.path, source: makeSnapshot(quote: "throughput"),
                                 thought: "Day 0 note", translation: nil, translationSource: nil)
        stores.notes.upsertPageItem(
            PageItem(documentFingerprint: fp, pageIndex: 0, kind: .sticky,
                     frame: CGRect(x: 40, y: 600, width: 22, height: 22), text: "Day 0 sticky", createdAt: day0),
            displayName: "PaperA.pdf", pageCount: 2, lastPath: pdfURL.path
        )
        stores.vocab.record(term: "throughput", definition: "output rate", source: "dict",
                            context: makeWordContext(fingerprint: fp, sentence: "Alpha throughput.", surface: "throughput", at: day0))
        _ = stores.vocab.fixTerm("latency", as: "延迟", target: "zh-Hans", book: fp, title: "PaperA", at: day0)
        stores.vocab.flush()
        stores.vocab.drainWriter()

        // Wire BackupManager on Day 1 and perform 3+ mutations at 10:00, 14:00, 23:50.
        let manager = makeManager(in: sandbox, clock: clock)
        wire(manager, notes: stores.notes, vocab: stores.vocab, history: stores.history, library: stores.library)

        clock.now = Self.makeDate(year: 2026, month: 12, day: 27, hour: 10, minute: 0)
        _ = stores.notes.addNote(documentFingerprint: fp, documentTitle: "PaperA.pdf", pageCount: 2,
                                 lastPath: pdfURL.path, source: makeSnapshot(quote: "latency"),
                                 thought: "Day 1 10:00 note", translation: nil, translationSource: nil)

        clock.now = Self.makeDate(year: 2026, month: 12, day: 27, hour: 14, minute: 0)
        stores.vocab.record(term: "bandwidth", definition: "capacity", source: "dict",
                            context: makeWordContext(fingerprint: fp, sentence: "Memory bandwidth.", surface: "bandwidth", at: clock.now))
        _ = stores.vocab.fixTerm("throughput", as: "吞吐", target: "zh-Hans", book: fp, title: "PaperA", at: clock.now)
        stores.vocab.flush()
        stores.vocab.drainWriter()
        r0.jump("2")
        stores.history.flushCurrent()

        clock.now = Self.makeDate(year: 2026, month: 12, day: 27, hour: 23, minute: 50)
        _ = stores.library.addCollection("Systems")
        stores.library.flush()

        manager.flush()

        let entries = try FileManager.default.contentsOfDirectory(at: sandbox.backupDir, includingPropertiesForKeys: nil)
            .filter { !$0.lastPathComponent.hasPrefix(".") }
        #expect(entries.count == 1)
        let snapshotDir = try #require(entries.first)
        #expect(snapshotDir.lastPathComponent == "2026-12-27")
        let expectedBackupDate = Self.makeDate(year: 2026, month: 12, day: 27, hour: 10, minute: 0)
        #expect(manager.lastBackupDate == expectedBackupDate)
        #expect(manager.lastErrorMessage == nil)

        // Cold relaunch populates lastBackupDate from disk and treats same-day edits as O(1) no-ops.
        let relaunched = makeManager(in: sandbox, clock: clock)
        #expect(relaunched.lastBackupDate == expectedBackupDate)
        relaunched.backupIfNeededBeforeMutation()
        relaunched.flush()
        #expect(relaunched.lastBackupDate == expectedBackupDate)

        let manifest = try decodeManifest(at: snapshotDir)
        #expect(manifest.version == 1)
        #expect(manifest.kind == .daily)
        #expect(manifest.day == "2026-12-27")
        #expect(manifest.noteCount == 1)
        #expect(manifest.highlightCount == 1)
        #expect(manifest.wordCount == 1)
        #expect(manifest.termCount == 1)
        #expect(manifest.historyCount == 1)
        #expect(manifest.libraryCount == 1)
        #expect(Set(["notes.json", "vocabulary.json", "reading-history.json", "library.json"]).isSubset(of: Set(manifest.files)))

        // Each backed-up JSON file must decode independently and reflect pre-first-edit (Day 0) state.
        let standaloneNotes = NoteStore(storageURL: snapshotDir.appendingPathComponent("notes.json"))
        standaloneNotes.load()
        #expect(standaloneNotes.notes.count == 1)
        #expect(standaloneNotes.notes.first?.thought == "Day 0 note")
        #expect(standaloneNotes.highlights.count == 1)
        #expect(standaloneNotes.pageItems.map(\.text) == ["Day 0 sticky"])

        let standaloneVocab = VocabularyStore(storageURL: snapshotDir.appendingPathComponent("vocabulary.json"))
        standaloneVocab.load()
        #expect(standaloneVocab.entries.map(\.key) == ["throughput"])
        #expect(standaloneVocab.terms.map(\.key) == ["latency"])

        let standaloneHistory = ReadingHistory(storageURL: snapshotDir.appendingPathComponent("reading-history.json"))
        standaloneHistory.load()
        #expect(standaloneHistory.records.count == 1)
        #expect(standaloneHistory.records.first?.location.pageIndex == 0)

        let standaloneLibrary = LibraryStore(storageURL: snapshotDir.appendingPathComponent("library.json"),
                                             coverDirectory: sandbox.coverDir)
        standaloneLibrary.load()
        #expect(standaloneLibrary.items.count == 1)
        #expect(standaloneLibrary.collections.isEmpty)
    }

    // MARK: - Acceptance 2: 100 simulated days -> 14 daily + 8 weekly = 22 backups

    @Test func retentionPolicyOver100SimulatedDays() throws {
        // Pure retention checks across ending weekdays (Monday, Wednesday, Sunday).
        let cal = Self.isoCalendarUTC
        for startDay in [5, 7, 11] { // 2026-01-05 (Mon), 2026-01-07 (Wed), 2026-01-11 (Sun)
            let start = Self.makeDate(year: 2026, month: 1, day: startDay)
            let allDays = (0..<100).map { offset in
                Self.dayString(cal.date(byAdding: .day, value: offset, to: start)!, calendar: cal)
            }
            let reference = allDays[99]
            let toDelete = Set(BackupRetention.snapshotsToDelete(
                dailyDays: allDays,
                referenceDay: reference,
                dailyLimit: 14,
                weeklyLimit: 8,
                calendar: cal
            ))
            let kept = allDays.filter { !toDelete.contains($0) }
            #expect(toDelete.count == 78)
            #expect(kept.count == 22)
            #expect(Set(allDays.suffix(14)).isSubset(of: Set(kept)))
        }

        // End-to-end 100-day simulation via BackupManager with pre-restore snapshot preservation.
        let sandbox = try Sandbox()
        defer { sandbox.cleanup() }
        let start = Self.makeDate(year: 2026, month: 1, day: 1, hour: 9)
        let clock = FakeClock(start)
        let stores = makeStores(in: sandbox)
        let manager = makeManager(in: sandbox, clock: clock, calendar: cal)
        wire(manager, notes: stores.notes, vocab: stores.vocab, history: stores.history, library: stores.library)

        // Seed an initial live file + a pre-restore snapshot + an arbitrary non-date folder that must NEVER be pruned.
        _ = stores.notes.addNote(documentFingerprint: "fp-ret", documentTitle: "Ret.pdf", pageCount: 1,
                                 lastPath: "/tmp/Ret.pdf", source: makeSnapshot(quote: "seed"),
                                 thought: "Seed", translation: nil, translationSource: nil)
        manager.flush()
        let preRestoreDir = sandbox.backupDir.appendingPathComponent("pre-restore-2025-12-01-120000", isDirectory: true)
        try FileManager.default.createDirectory(at: preRestoreDir, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: preRestoreDir.appendingPathComponent("notes.json"))
        let preRestoreManifest = BackupManifest(
            version: 1, kind: .preRestore, day: "2025-12-01",
            createdAt: Self.makeDate(year: 2025, month: 12, day: 1, hour: 12),
            files: ["notes.json"], noteCount: 1, highlightCount: 0,
            wordCount: nil, termCount: nil, historyCount: nil, libraryCount: nil
        )
        try JSONEncoder.iso8601Pretty.encode(preRestoreManifest).write(to: preRestoreDir.appendingPathComponent("manifest.json"))
        let customUserDir = sandbox.backupDir.appendingPathComponent("custom-keep-folder", isDirectory: true)
        try FileManager.default.createDirectory(at: customUserDir, withIntermediateDirectories: true)
        let invalidDateDir = sandbox.backupDir.appendingPathComponent("2025-02-30", isDirectory: true)
        try FileManager.default.createDirectory(at: invalidDateDir, withIntermediateDirectories: true)

        var simulatedDays: [String] = []
        for offset in 0..<100 {
            let dayDate = cal.date(byAdding: .day, value: offset, to: start)!
            clock.now = dayDate
            simulatedDays.append(Self.dayString(dayDate, calendar: cal))
            _ = stores.notes.addNote(documentFingerprint: "fp-ret", documentTitle: "Ret.pdf", pageCount: 1,
                                     lastPath: "/tmp/Ret.pdf", source: makeSnapshot(quote: "q\(offset)"),
                                     thought: "Day \(offset)", translation: nil, translationSource: nil)
            manager.flush()
        }

        let dirs = try FileManager.default.contentsOfDirectory(at: sandbox.backupDir, includingPropertiesForKeys: nil)
            .map(\.lastPathComponent)
            .filter { !$0.hasPrefix(".") }
        #expect(dirs.contains("pre-restore-2025-12-01-120000"))
        #expect(dirs.contains("custom-keep-folder"))
        #expect(dirs.contains("2025-02-30"))

        let dailyDirs = dirs.filter { !$0.hasPrefix("pre-restore-") && $0 != "custom-keep-folder" && $0 != "2025-02-30" }.sorted()
        #expect(dailyDirs.count == 22)
        // Daily tier: last 14 days (indices 86..<100) must all be retained.
        let expectedDaily = Set(simulatedDays.suffix(14))
        #expect(expectedDaily.isSubset(of: Set(dailyDirs)))
        // Weekly tier: remaining 8 snapshots are 1 per each of the 8 prior ISO weeks (latest day in each week).
        let weeklyKept = dailyDirs.filter { !expectedDaily.contains($0) }
        #expect(weeklyKept.count == 8)

        let dateFormatter = DateFormatter()
        dateFormatter.calendar = cal
        dateFormatter.timeZone = cal.timeZone
        dateFormatter.dateFormat = "yyyy-MM-dd"
        let weeklyKeys = weeklyKept.compactMap { day -> String? in
            guard let d = dateFormatter.date(from: day) else { return nil }
            let c = cal.dateComponents([.yearForWeekOfYear, .weekOfYear], from: d)
            return "\(c.yearForWeekOfYear!)-\(c.weekOfYear!)"
        }
        #expect(Set(weeklyKeys).count == 8)

        let listed = manager.listSnapshots()
        for snap in listed {
            let kind = manager.displayKind(for: snap, among: listed)
            if snap.manifest.kind == .preRestore {
                #expect(kind == .preRestore)
            } else if expectedDaily.contains(snap.url.lastPathComponent) {
                #expect(kind == .daily)
            } else {
                #expect(kind == .weekly)
            }
        }
    }

    // MARK: - Acceptance 3: Restore yesterday -> all stores revert, missing files deleted, pre-restore snapshot recovers today

    @Test func restoreToYesterdayRevertsAllStoresAndSavesPreRestoreSnapshot() throws {
        _ = NSApplication.shared
        let sandbox = try Sandbox()
        defer { sandbox.cleanup() }

        let pdfURL = sandbox.root.appendingPathComponent("BookA.pdf")
        try makePDF((1...25).map { ["Book A page \($0) alpha beta."] }, to: pdfURL)
        let fp = try ReadingHistory.fingerprint(of: pdfURL)

        let dayBefore = Self.makeDate(year: 2026, month: 12, day: 25, hour: 10)
        let yesterday = Self.makeDate(year: 2026, month: 12, day: 26, hour: 10)
        let today = Self.makeDate(year: 2026, month: 12, day: 27, hour: 10)
        let clock = FakeClock(dayBefore)
        let stores = makeStores(in: sandbox)

        // Create Yesterday State A across Notes, Vocab, Glossary, History (page 5), Library (item A).
        let r = Reader(history: stores.history, notes: stores.notes)
        let w = host(r)
        defer { w.close() }
        try r.open(pdfURL)
        r.jump("5")
        stores.history.flushCurrent()
        stores.library.sync(with: stores.history.records)
        let libID = try #require(stores.library.items.first?.id)
        stores.library.setDetails(title: "Title A", authors: "Author A", year: "2024", for: libID)
        stores.library.flush()

        _ = stores.notes.addHighlight(documentFingerprint: fp, displayName: "BookA.pdf", pageCount: 25,
                                      lastPath: pdfURL.path, source: makeSnapshot(quote: "alpha", pageIndex: 4))
        _ = stores.notes.addNote(documentFingerprint: fp, documentTitle: "BookA.pdf", pageCount: 25,
                                 lastPath: pdfURL.path, source: makeSnapshot(quote: "beta", pageIndex: 4),
                                 thought: "Note A", translation: nil, translationSource: nil)
        stores.vocab.record(term: "wordA", definition: "def A", source: "dict",
                            context: makeWordContext(fingerprint: fp, sentence: "Sentence A.", surface: "wordA", at: dayBefore))
        _ = stores.vocab.fixTerm("termA", as: "术语A", target: "zh-Hans", book: fp, title: "BookA", at: dayBefore)
        stores.vocab.flush()
        stores.vocab.drainWriter()

        // Wire BackupManager and trigger Yesterday (2026-12-26) snapshot before first edit of 2026-12-26.
        let manager = makeManager(in: sandbox, clock: clock)
        wire(manager, notes: stores.notes, vocab: stores.vocab, history: stores.history, library: stores.library)

        clock.now = yesterday
        // First edit of 2026-12-26 triggers backup of State A into 2026-12-26/.
        _ = stores.notes.addNote(documentFingerprint: fp, documentTitle: "BookA.pdf", pageCount: 25,
                                 lastPath: pdfURL.path, source: makeSnapshot(quote: "beta", pageIndex: 19),
                                 thought: "Note B", translation: nil, translationSource: nil)
        manager.flush()

        // Mutate rest of State B on Today (2026-12-27): Word B, Term B, History page 20, Library B.
        clock.now = today
        r.jump("20")
        stores.history.flushCurrent()
        stores.vocab.record(term: "wordB", definition: "def B", source: "dict",
                            context: makeWordContext(fingerprint: fp, sentence: "Sentence B.", surface: "wordB", at: today))
        _ = stores.vocab.fixTerm("termB", as: "术语B", target: "zh-Hans", book: fp, title: "BookA", at: today)
        stores.vocab.flush()
        stores.vocab.drainWriter()
        stores.library.setDetails(title: "Title B", authors: "Author B", year: "2025", for: libID)
        _ = stores.library.addCollection("TodayCollection")
        stores.library.flush()
        manager.flush()

        // Restore to Yesterday (2026-12-26).
        let yesterdaySnapshot = try #require(manager.listSnapshots().first { $0.url.lastPathComponent == "2026-12-26" })
        manager.isRestoring = true
        suspendAndDrain(notes: stores.notes, vocab: stores.vocab, history: stores.history, library: stores.library, manager: manager)
        try manager.restore(snapshot: yesterdaySnapshot)
        reloadAll(notes: stores.notes, vocab: stores.vocab, history: stores.history, library: stores.library)
        manager.isRestoring = false

        // All 4 stores match Yesterday (State A).
        #expect(stores.notes.notes.map(\.thought) == ["Note A"])
        #expect(stores.vocab.entries.map(\.key) == ["worda"])
        #expect(stores.vocab.terms.map(\.key) == ["terma"])
        #expect(stores.history.records.first?.location.pageIndex == 4) // 0-based page 5
        #expect(stores.library.items.first?.shownTitle == "Title A")
        #expect(stores.library.collections.isEmpty)

        // Pre-restore snapshot exists and contains Today (State B), and restoring it brings State B back.
        let preRestoreSnapshot = try #require(manager.listSnapshots().first { $0.url.lastPathComponent.hasPrefix("pre-restore-") })
        #expect(preRestoreSnapshot.manifest.kind == .preRestore)

        manager.isRestoring = true
        suspendAndDrain(notes: stores.notes, vocab: stores.vocab, history: stores.history, library: stores.library, manager: manager)
        try manager.restore(snapshot: preRestoreSnapshot)
        reloadAll(notes: stores.notes, vocab: stores.vocab, history: stores.history, library: stores.library)
        manager.isRestoring = false

        #expect(Set(stores.notes.notes.map(\.thought)) == ["Note A", "Note B"])
        #expect(Set(stores.vocab.entries.map(\.key)) == ["worda", "wordb"])
        #expect(Set(stores.vocab.terms.map(\.key)) == ["terma", "termb"])
        #expect(stores.history.records.first?.location.pageIndex == 19) // 0-based page 20
        #expect(stores.library.items.first?.shownTitle == "Title B")
        #expect(stores.library.collections == ["TodayCollection"])

        // Subcheck: restoring an earlier snapshot that lacked library.json deletes today's library.json.
        let noLibrarySnapshotDir = sandbox.backupDir.appendingPathComponent("2026-12-20", isDirectory: true)
        try FileManager.default.createDirectory(at: noLibrarySnapshotDir, withIntermediateDirectories: true)
        try Data(contentsOf: yesterdaySnapshot.url.appendingPathComponent("notes.json"))
            .write(to: noLibrarySnapshotDir.appendingPathComponent("notes.json"))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let noLibManifest = BackupManifest(
            version: 1, kind: .daily, day: "2026-12-20", createdAt: dayBefore,
            files: ["notes.json"], noteCount: 1, highlightCount: 1,
            wordCount: nil, termCount: nil, historyCount: nil, libraryCount: nil
        )
        try encoder.encode(noLibManifest).write(to: noLibrarySnapshotDir.appendingPathComponent("manifest.json"))

        let oldSnapshot = try #require(manager.listSnapshots().first { $0.url.lastPathComponent == "2026-12-20" })
        manager.isRestoring = true
        suspendAndDrain(notes: stores.notes, vocab: stores.vocab, history: stores.history, library: stores.library, manager: manager)
        try manager.restore(snapshot: oldSnapshot)
        reloadAll(notes: stores.notes, vocab: stores.vocab, history: stores.history, library: stores.library)
        manager.isRestoring = false

        #expect(!FileManager.default.fileExists(atPath: sandbox.libraryURL.path))
        #expect(!FileManager.default.fileExists(atPath: sandbox.vocabularyURL.path))
        #expect(!FileManager.default.fileExists(atPath: sandbox.historyURL.path))
        #expect(stores.library.items.isEmpty)
        #expect(stores.vocab.entries.isEmpty)
        #expect(stores.history.records.isEmpty)
        #expect(stores.notes.notes.map(\.thought) == ["Note A"])
    }

    // MARK: - Acceptance 4: Unmerged vocabulary-recent.jsonl materialized in backup & restored without bleed

    @Test func unmergedVocabularyJournalEntriesAreIncludedInBackup() throws {
        let sandbox = try Sandbox()
        defer { sandbox.cleanup() }

        let day1 = Self.makeDate(year: 2026, month: 12, day: 26, hour: 10)
        let day2 = Self.makeDate(year: 2026, month: 12, day: 27, hour: 10)
        let clock = FakeClock(day1)
        let stores = makeStores(in: sandbox, vocabDebounce: 600)

        // Lookup word + fix glossary term -> sits ONLY in vocabulary-recent.jsonl (writeCount == 0).
        stores.vocab.record(term: "ephemeral", definition: "short-lived", source: "dict",
                            context: makeWordContext(fingerprint: "fp-v", sentence: "Ephemeral memory.", surface: "ephemeral", at: day1))
        _ = stores.vocab.fixTerm("latent", as: "潜在的", target: "zh-Hans", book: "fp-v", title: "Paper", at: day1)
        #expect(stores.vocab.writeCount == 0)
        #expect(!FileManager.default.fileExists(atPath: sandbox.vocabularyURL.path))
        #expect(FileManager.default.fileExists(atPath: sandbox.journalURL.path))
        let journalBefore = try Data(contentsOf: sandbox.journalURL)

        let manager = makeManager(in: sandbox, clock: clock)
        wire(manager, notes: stores.notes, vocab: stores.vocab, history: stores.history, library: stores.library)

        // Next day mutation triggers backup of unmerged journal into 2026-12-27/.
        clock.now = day2
        stores.vocab.record(term: "bleedword", definition: "today only", source: "dict",
                            context: makeWordContext(fingerprint: "fp-v", sentence: "Bleed word.", surface: "bleedword", at: day2))
        manager.flush()

        // Live store did NOT merge whole file when backing up; snapshot vocabulary.json has materialized entries.
        #expect(stores.vocab.writeCount == 0)
        #expect(FileManager.default.fileExists(atPath: sandbox.journalURL.path))
        #expect(try Data(contentsOf: sandbox.journalURL) != journalBefore) // live journal only grew with today's lookup

        let snapshotDir = sandbox.backupDir.appendingPathComponent("2026-12-27", isDirectory: true)
        let backedVocabURL = snapshotDir.appendingPathComponent("vocabulary.json")
        #expect(FileManager.default.fileExists(atPath: backedVocabURL.path))

        let standalone = VocabularyStore(storageURL: backedVocabURL)
        standalone.load()
        #expect(standalone.entries.map(\.key) == ["ephemeral"])
        #expect(standalone.terms.map(\.key) == ["latent"])

        let manifest = try decodeManifest(at: snapshotDir)
        #expect(manifest.wordCount == 1)
        #expect(manifest.termCount == 1)

        // Restoring 2026-12-27 must remove live vocabulary-recent.jsonl ("bleedword") so no stale journal bleeds back.
        let snap = try #require(manager.listSnapshots().first { $0.url.lastPathComponent == "2026-12-27" })
        manager.isRestoring = true
        // Deliberately keep live vocabulary-recent.jsonl unmerged until restore overwrites/cleans it.
        manager.flush()
        try manager.restore(snapshot: snap)
        stores.vocab.load()
        manager.isRestoring = false

        #expect(!FileManager.default.fileExists(atPath: sandbox.journalURL.path))
        #expect(stores.vocab.entries.map(\.key) == ["ephemeral"])
        #expect(stores.vocab.terms.map(\.key) == ["latent"])

        // Pre-restore snapshot created during restore must also materialize unmerged "bleedword" from journal.
        let preRestoreSnap = try #require(manager.listSnapshots().first { $0.manifest.kind == .preRestore })
        let preRestoreVocab = VocabularyStore(storageURL: preRestoreSnap.url.appendingPathComponent("vocabulary.json"))
        preRestoreVocab.load()
        #expect(Set(preRestoreVocab.entries.map(\.key)) == ["ephemeral", "bleedword"])

        // Subcheck: corrupt vocabulary.json + valid vocabulary-recent.jsonl falls back to raw copies.
        let corruptPayload = Data("{corrupt vocabulary json".utf8)
        let rawJournal = Data("{\"word\":{\"key\":\"rescue\"}}\n".utf8)
        let fallback = VocabularyStore.materializedSnapshotData(wholeFileData: corruptPayload, journalData: rawJournal)
        #expect(fallback == nil)

        try corruptPayload.write(to: sandbox.vocabularyURL)
        try rawJournal.write(to: sandbox.journalURL)
        clock.now = Self.makeDate(year: 2026, month: 12, day: 28, hour: 10)
        _ = stores.notes.addNote(documentFingerprint: "fp-v", documentTitle: "Paper", pageCount: 1,
                                 lastPath: "/tmp/p.pdf", source: makeSnapshot(quote: "x"),
                                 thought: "Trigger", translation: nil, translationSource: nil)
        manager.flush()

        let day3Dir = sandbox.backupDir.appendingPathComponent("2026-12-28", isDirectory: true)
        #expect(try Data(contentsOf: day3Dir.appendingPathComponent("vocabulary.json")) == corruptPayload)
        #expect(try Data(contentsOf: day3Dir.appendingPathComponent("vocabulary-recent.jsonl")) == rawJournal)
    }

    // MARK: - Acceptance 5: Unwritable backup dir never blocks saves, throttles & surfaces notice

    @Test func unwritableBackupDirectoryDoesNotBlockNormalWritesAndSurfacesNotice() throws {
        let sandbox = try Sandbox()
        defer { sandbox.cleanup() }

        // Place a regular file at backupDir so creating backup directory fails.
        try Data("not-a-directory".utf8).write(to: sandbox.backupDir)

        let clock = FakeClock(Self.makeDate(year: 2026, month: 12, day: 27, hour: 10))
        let stores = makeStores(in: sandbox)
        let manager = makeManager(in: sandbox, clock: clock)
        var notices: [String] = []
        manager.onErrorNotice = { notices.append($0) }
        wire(manager, notes: stores.notes, vocab: stores.vocab, history: stores.history, library: stores.library)

        // Seed initial live file so backup actually runs (instead of skipping empty live state).
        try Data(#"{"version":1,"records":[]}"#.utf8).write(to: sandbox.historyURL)

        // Mutate all 4 stores repeatedly on the same day.
        _ = stores.notes.addNote(documentFingerprint: "fp-err", documentTitle: "Err.pdf", pageCount: 1,
                                 lastPath: "/tmp/Err.pdf", source: makeSnapshot(quote: "err"),
                                 thought: "Saved despite backup failure", translation: nil, translationSource: nil)
        manager.flush()
        stores.vocab.record(term: "resilient", definition: "strong", source: "dict",
                            context: makeWordContext(fingerprint: "fp-err", sentence: "Resilient app.", surface: "resilient", at: clock.now))
        stores.vocab.flush()
        stores.vocab.drainWriter()
        stores.history.saveNow()
        _ = stores.library.addCollection("Resilient")
        stores.library.flush()
        manager.flush()

        // All 4 live stores persisted normally.
        let checkNotes = NoteStore(storageURL: sandbox.notesURL)
        checkNotes.load()
        #expect(checkNotes.notes.map(\.thought) == ["Saved despite backup failure"])

        let checkVocab = VocabularyStore(storageURL: sandbox.vocabularyURL)
        checkVocab.load()
        #expect(checkVocab.entries.map(\.key) == ["resilient"])

        #expect(FileManager.default.fileExists(atPath: sandbox.historyURL.path))
        let checkLibrary = LibraryStore(storageURL: sandbox.libraryURL, coverDirectory: sandbox.coverDir)
        checkLibrary.load()
        #expect(checkLibrary.collections == ["Resilient"])

        // Error surfaced and throttled to 1 notice for the day.
        #expect(manager.lastErrorMessage != nil)
        #expect(!(manager.lastErrorMessage ?? "").isEmpty)
        #expect(notices.count == 1)

        // Next day while still broken -> throttled notice fires once for the new day.
        clock.now = Self.makeDate(year: 2026, month: 12, day: 28, hour: 10)
        _ = stores.notes.addNote(documentFingerprint: "fp-err", documentTitle: "Err.pdf", pageCount: 1,
                                 lastPath: "/tmp/Err.pdf", source: makeSnapshot(quote: "err2"),
                                 thought: "Day 2 note", translation: nil, translationSource: nil)
        manager.flush()
        #expect(notices.count == 2)

        // Remove blocking file -> subsequent day's backup succeeds and clears lastErrorMessage.
        try FileManager.default.removeItem(at: sandbox.backupDir)
        clock.now = Self.makeDate(year: 2026, month: 12, day: 29, hour: 10)
        _ = stores.notes.addNote(documentFingerprint: "fp-err", documentTitle: "Err.pdf", pageCount: 1,
                                 lastPath: "/tmp/Err.pdf", source: makeSnapshot(quote: "err3"),
                                 thought: "Day 3 note", translation: nil, translationSource: nil)
        manager.flush()

        #expect(manager.lastErrorMessage == nil)
        #expect(FileManager.default.fileExists(atPath: sandbox.backupDir.appendingPathComponent("2026-12-29/notes.json").path))

        // Restore failure when backup directory is unwritable/invalid leaves live data untouched and .restore-tx absent.
        let day3Snap = try #require(manager.listSnapshots().first { $0.url.lastPathComponent == "2026-12-29" })
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: sandbox.backupDir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sandbox.backupDir.path) }
        #expect(throws: Error.self) {
            try manager.restore(snapshot: day3Snap)
        }
        #expect(!FileManager.default.fileExists(atPath: sandbox.backupDir.appendingPathComponent(".restore-tx").path))
        let postFailNotes = NoteStore(storageURL: sandbox.notesURL)
        postFailNotes.load()
        #expect(postFailNotes.notes.count == 3)
    }

    // MARK: - Acceptance 6: Zero API keys, Notion tokens, configs, covers, or PDFs in backups

    @Test func backupsExcludeAPIKeysAndNotionTokensAndPDFs() throws {
        let sandbox = try Sandbox()
        defer { sandbox.cleanup() }

        let aiSecret = "sk-secret-test-key-12345"
        let notionSecret = "ntn_secret_token_67890"

        // Save canary credentials in isolated keychain stores and clean up after test.
        let aiService = "com.ddreader.ai.backup-test-\(UUID().uuidString)"
        let notionService = "com.ddreader.notion.backup-test-\(UUID().uuidString)"
        let aiKeyStore = KeychainAIKeyStore(service: aiService)
        let notionKeyStore = KeychainNotionCredentialStore(service: notionService)
        try aiKeyStore.saveKey(aiSecret, account: "openai")
        try notionKeyStore.saveToken(notionSecret)
        defer {
            try? aiKeyStore.deleteKey(account: "openai")
            try? notionKeyStore.deleteToken()
        }

        // Put excluded config/asset files and a PDF alongside the live stores.
        let excludedFiles: [(String, String)] = [
            ("ai-service.json", "{\"apiKey\":\"\(aiSecret)\"}"),
            ("notion-config.json", "{\"token\":\"\(notionSecret)\"}"),
            ("notion-send-queue.json", "{\"secret\":\"\(notionSecret)\"}"),
            ("online-access.json", "{\"allowed\":true}"),
            ("obsidian-export.json", "{\"vault\":\"/tmp/v\"}"),
            ("anki-export.json", "{\"folder\":\"/tmp/a\"}"),
            ("user-memory.json", "{\"facts\":[]}"),
            ("covers/c1.png", "pngbytes"),
            ("assistant/chat.json", "{\"secret\":\"\(aiSecret)\"}"),
            ("SensitiveBook.pdf", "%PDF-1.4\n\(aiSecret)\n\(notionSecret)")
        ]
        for (relPath, body) in excludedFiles {
            let url = sandbox.supportDir.appendingPathComponent(relPath)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(body.utf8).write(to: url)
        }

        let clock = FakeClock(Self.makeDate(year: 2026, month: 12, day: 27, hour: 10))
        let stores = makeStores(in: sandbox)
        _ = stores.notes.addNote(documentFingerprint: "fp-sec", documentTitle: "Doc.pdf", pageCount: 1,
                                 lastPath: "/tmp/Doc.pdf", source: makeSnapshot(quote: "public quote"),
                                 thought: "Public thought", translation: nil, translationSource: nil)
        stores.vocab.record(term: "publicword", definition: "public def", source: "dict",
                            context: makeWordContext(fingerprint: "fp-sec", sentence: "Public sentence.", surface: "publicword", at: clock.now))
        stores.vocab.flush()
        stores.vocab.drainWriter()

        let manager = makeManager(in: sandbox, clock: clock)
        wire(manager, notes: stores.notes, vocab: stores.vocab, history: stores.history, library: stores.library)
        _ = stores.notes.addNote(documentFingerprint: "fp-sec", documentTitle: "Doc.pdf", pageCount: 1,
                                 lastPath: "/tmp/Doc.pdf", source: makeSnapshot(quote: "public quote 2"),
                                 thought: "Trigger backup", translation: nil, translationSource: nil)
        manager.flush()

        // Also trigger a pre-restore snapshot via restore to verify both snapshot kinds exclude secrets.
        let snap = try #require(manager.listSnapshots().first)
        manager.isRestoring = true
        suspendAndDrain(notes: stores.notes, vocab: stores.vocab, history: stores.history, library: stores.library, manager: manager)
        try manager.restore(snapshot: snap)
        manager.isRestoring = false

        let enumerator = try #require(FileManager.default.enumerator(at: sandbox.backupDir, includingPropertiesForKeys: [.isRegularFileKey]))
        var regularFiles: [URL] = []
        for case let fileURL as URL in enumerator {
            if (try? fileURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                regularFiles.append(fileURL)
            }
        }
        #expect(!regularFiles.isEmpty)

        let forbiddenNames = Set([
            "ai-service.json", "notion-config.json", "notion-send-queue.json",
            "online-access.json", "obsidian-export.json", "anki-export.json", "user-memory.json"
        ])
        for file in regularFiles {
            #expect(file.pathExtension.lowercased() != "pdf")
            #expect(!forbiddenNames.contains(file.lastPathComponent))
            #expect(!file.pathComponents.contains("covers"))
            #expect(!file.pathComponents.contains("assistant"))
            let raw = try Data(contentsOf: file)
            let text = String(decoding: raw, as: UTF8.self)
            #expect(!text.contains(aiSecret))
            #expect(!text.contains(notionSecret))
        }
    }

    // MARK: - Acceptance 7: Crash mid-restore (.preparing vs .committing) recovers atomically

    @Test func interruptedRestoreRecoversAtomicallyWithoutMixedState() throws {
        let sandbox = try Sandbox()
        defer { sandbox.cleanup() }

        let dayNew = Self.makeDate(year: 2026, month: 12, day: 26, hour: 10)
        let dayOld = Self.makeDate(year: 2026, month: 12, day: 27, hour: 10)
        let clock = FakeClock(dayNew)
        let stores = makeStores(in: sandbox)

        // Seed NEW snapshot data in 2026-12-26/.
        _ = stores.notes.addNote(documentFingerprint: "fp-tx", documentTitle: "TX.pdf", pageCount: 10,
                                 lastPath: "/tmp/TX.pdf", source: makeSnapshot(quote: "NEW"),
                                 thought: "NEW note", translation: nil, translationSource: nil)
        stores.vocab.record(term: "newword", definition: "new", source: "dict",
                            context: makeWordContext(fingerprint: "fp-tx", sentence: "New.", surface: "newword", at: dayNew))
        stores.vocab.flush()
        stores.vocab.drainWriter()
        let newRecord = ReadingRecord(
            id: UUID(), fingerprint: "fp-tx", displayName: "TX.pdf", lastPath: "/tmp/TX.pdf",
            bookmarkData: nil, pageCount: 10,
            location: ReadingLocation(pageIndex: 8, pointX: 0, pointY: 0, fractionX: 0.5, fractionY: 0.5,
                                      scale: 1, fitsWidth: true, chapterY: nil, anchor: nil),
            lastOpenedAt: dayNew
        )
        let newHistoryData = try JSONEncoder.iso8601Pretty.encode(TestHistoryPayload(version: 1, records: [newRecord]))
        try newHistoryData.write(to: sandbox.historyURL)
        stores.history.load()
        stores.library.sync(with: [newRecord])
        let newLibID = try #require(stores.library.items.first?.id)
        stores.library.setDetails(title: "NEW Title", authors: "NEW Author", year: "2026", for: newLibID)
        stores.library.flush()

        let manager = makeManager(in: sandbox, clock: clock)
        wire(manager, notes: stores.notes, vocab: stores.vocab, history: stores.history, library: stores.library)

        // Trigger backup of NEW state into 2026-12-26/ by mutating into OLD state.
        let noteID = try #require(stores.notes.notes.first?.id)
        _ = stores.notes.updateNoteThought(id: noteID, thought: "OLD note", updatedAt: dayOld)
        manager.flush()

        // Finish mutating live disk to complete OLD state across all 4 stores.
        clock.now = dayOld
        stores.vocab.removeAll()
        stores.vocab.record(term: "oldword", definition: "old", source: "dict",
                            context: makeWordContext(fingerprint: "fp-tx", sentence: "Old.", surface: "oldword", at: dayOld))
        stores.vocab.flush()
        stores.vocab.drainWriter()
        let oldRecord = ReadingRecord(
            id: newRecord.id, fingerprint: "fp-tx", displayName: "TX.pdf", lastPath: "/tmp/TX.pdf",
            bookmarkData: nil, pageCount: 10,
            location: ReadingLocation(pageIndex: 1, pointX: 0, pointY: 0, fractionX: 0.5, fractionY: 0.5,
                                      scale: 1, fitsWidth: true, chapterY: nil, anchor: nil),
            lastOpenedAt: dayOld
        )
        try JSONEncoder.iso8601Pretty.encode(TestHistoryPayload(version: 1, records: [oldRecord])).write(to: sandbox.historyURL)
        stores.history.load()
        stores.library.setDetails(title: "OLD Title", authors: "OLD Author", year: "2020", for: newLibID)
        stores.library.flush()

        let newSnapshot = try #require(manager.listSnapshots().first { $0.url.lastPathComponent == "2026-12-26" })

        // Subcase A: Crash during .preparing -> recoverIncompleteRestoreIfNeeded() leaves 100% OLD.
        manager.onRestorePrepareCompletedForTesting = { throw SimulatedCrashError.abortPreparing }
        #expect(throws: Error.self) {
            try manager.restore(snapshot: newSnapshot)
        }
        manager.onRestorePrepareCompletedForTesting = nil
        let pendingURL = sandbox.backupDir.appendingPathComponent(".restore-tx/pending.json")
        #expect(FileManager.default.fileExists(atPath: pendingURL.path))
        let pendingText = String(decoding: try Data(contentsOf: pendingURL), as: UTF8.self)
        #expect(pendingText.contains("preparing"))

        let restartedA = makeManager(in: sandbox, clock: clock)
        #expect(!restartedA.hasPendingCommitTransaction)
        restartedA.recoverIncompleteRestoreIfNeeded()
        #expect(!FileManager.default.fileExists(atPath: sandbox.backupDir.appendingPathComponent(".restore-tx").path))
        reloadAll(notes: stores.notes, vocab: stores.vocab, history: stores.history, library: stores.library)
        #expect(stores.notes.notes.map(\.thought) == ["OLD note"])
        #expect(stores.vocab.entries.map(\.key) == ["oldword"])
        #expect(stores.history.records.first?.location.pageIndex == 1)
        #expect(stores.library.items.first?.shownTitle == "OLD Title")

        // Also seed an unmerged OLD journal entry to verify .committing recovery cleans stale journal files.
        let unmergedOldVocab = VocabularyStore(storageURL: sandbox.vocabularyURL, debounceInterval: 600)
        unmergedOldVocab.load()
        unmergedOldVocab.record(term: "stalejournal", definition: "stale", source: "dict",
                                context: makeWordContext(fingerprint: "fp-tx", sentence: "Stale.", surface: "stalejournal", at: dayOld))
        #expect(FileManager.default.fileExists(atPath: sandbox.journalURL.path))

        // Subcase B: Crash during .committing after overwriting notes.json -> mixed disk -> recovery produces 100% NEW.
        manager.onRestoreCommitStepForTesting = { stepIndex in
            if stepIndex == 0 {
                throw SimulatedCrashError.abortCommitting
            }
        }
        #expect(throws: Error.self) {
            try manager.restore(snapshot: newSnapshot)
        }
        manager.onRestoreCommitStepForTesting = nil

        // Verify disk is mixed right after crash: notes.json is NEW, vocab/journal/history/library are still OLD.
        let mixedNotes = NoteStore(storageURL: sandbox.notesURL); mixedNotes.load()
        let mixedVocab = VocabularyStore(storageURL: sandbox.vocabularyURL); mixedVocab.load()
        let mixedHistory = ReadingHistory(storageURL: sandbox.historyURL); mixedHistory.load()
        let mixedLibrary = LibraryStore(storageURL: sandbox.libraryURL, coverDirectory: sandbox.coverDir); mixedLibrary.load()
        #expect(mixedNotes.notes.map(\.thought) == ["NEW note"])
        #expect(Set(mixedVocab.entries.map(\.key)) == ["oldword", "stalejournal"])
        #expect(mixedHistory.records.first?.location.pageIndex == 1)
        #expect(mixedLibrary.items.first?.shownTitle == "OLD Title")

        // Cold restart runs recoverIncompleteRestoreIfNeeded() before loading stores -> 100% NEW across all 4 stores.
        let restartedB = makeManager(in: sandbox, clock: clock)
        #expect(restartedB.hasPendingCommitTransaction)
        restartedB.recoverIncompleteRestoreIfNeeded()
        #expect(!restartedB.hasPendingCommitTransaction)
        #expect(!FileManager.default.fileExists(atPath: sandbox.backupDir.appendingPathComponent(".restore-tx").path))
        #expect(!FileManager.default.fileExists(atPath: sandbox.journalURL.path))

        reloadAll(notes: stores.notes, vocab: stores.vocab, history: stores.history, library: stores.library)
        #expect(stores.notes.notes.map(\.thought) == ["NEW note"])
        #expect(stores.vocab.entries.map(\.key) == ["newword"])
        #expect(stores.history.records.first?.location.pageIndex == 8)
        #expect(stores.library.items.first?.shownTitle == "NEW Title")
    }

    // MARK: - Env Isolation & UI/Window Reload

    @Test func backupDirectoryEnvIsolation() {
        let custom = BackupManager.defaultBackupDirectory(environment: [
            "DDREADER_BACKUP_DIR": "/tmp/custom-backups",
            "DDREADER_NOTES_PATH": "/tmp/other/notes.json"
        ])
        #expect(custom.standardizedFileURL.path == "/tmp/custom-backups")

        for (envVar, file) in [
            ("DDREADER_NOTES_PATH", "/tmp/n/notes.json"),
            ("DDREADER_VOCABULARY_PATH", "/tmp/v/vocabulary.json"),
            ("DDREADER_HISTORY_PATH", "/tmp/h/reading-history.json"),
            ("DDREADER_LIBRARY_PATH", "/tmp/l/library.json")
        ] {
            let derived = BackupManager.defaultBackupDirectory(environment: [envVar: file])
            let expectedParent = URL(fileURLWithPath: file).deletingLastPathComponent().appendingPathComponent("backups")
            #expect(derived.standardizedFileURL.path == expectedParent.standardizedFileURL.path)
        }

        let fallback = BackupManager.defaultBackupDirectory(environment: [:])
        #expect(fallback.lastPathComponent == "backups")
        #expect(fallback.deletingLastPathComponent().lastPathComponent == "DDReader")
    }

    @Test func windowAndStoreReloadAfterRestore() throws {
        _ = NSApplication.shared
        let sandbox = try Sandbox()
        defer { sandbox.cleanup() }

        let pdfURL = sandbox.root.appendingPathComponent("ReloadDoc.pdf")
        try makePDF([
            ["Page 1 alpha throughput latency."],
            ["Page 2 beta gradient conclusion."]
        ], to: pdfURL)
        let fp = try ReadingHistory.fingerprint(of: pdfURL)

        let dayYesterday = Self.makeDate(year: 2026, month: 12, day: 26, hour: 10)
        let dayToday = Self.makeDate(year: 2026, month: 12, day: 27, hour: 10)
        let clock = FakeClock(Self.makeDate(year: 2026, month: 12, day: 25, hour: 10))
        let stores = makeStores(in: sandbox)

        let reader = Reader(history: stores.history, notes: stores.notes)
        let defaults = try #require(UserDefaults(suiteName: "DDReader.BackupTests.\(UUID().uuidString)"))
        reader.wordMarks.start(with: stores.vocab, dictionary: nil, choice: WordMarkChoice(defaults: defaults))
        let window = host(reader)
        defer { window.close() }
        let workspace = try #require(window.contentView as? ReadingWorkspace)

        try reader.open(pdfURL)
        reader.jump("2")
        stores.history.flushCurrent()
        stores.library.sync(with: stores.history.records)
        let libID = try #require(stores.library.items.first?.id)
        stores.library.setDetails(title: "Yesterday Book", authors: "", year: "", for: libID)
        stores.library.flush()

        // Yesterday overlays: 1 highlight, 1 sticky note, 1 reading note, 1 word, 1 glossary term.
        let hl1 = stores.notes.addHighlight(documentFingerprint: fp, displayName: "ReloadDoc.pdf", pageCount: 2,
                                            lastPath: pdfURL.path, source: makeSnapshot(quote: "alpha"))
        let item1 = PageItem(documentFingerprint: fp, pageIndex: 0, kind: .sticky,
                             frame: CGRect(x: 40, y: 600, width: 22, height: 22), text: "Sticky Yesterday", createdAt: dayYesterday)
        stores.notes.upsertPageItem(item1, displayName: "ReloadDoc.pdf", pageCount: 2, lastPath: pdfURL.path)
        _ = stores.notes.addNote(documentFingerprint: fp, documentTitle: "ReloadDoc.pdf", pageCount: 2,
                                 lastPath: pdfURL.path, source: makeSnapshot(quote: "alpha"),
                                 thought: "Thought Yesterday", translation: nil, translationSource: nil)
        stores.vocab.record(term: "throughput", definition: "rate", source: "dict",
                            context: makeWordContext(fingerprint: fp, bookTitle: "ReloadDoc", sentence: "Alpha throughput.", surface: "throughput", at: dayYesterday))
        _ = stores.vocab.fixTerm("latency", as: "延迟", target: "zh-Hans", book: fp, title: "ReloadDoc", at: dayYesterday)
        stores.vocab.flush()
        stores.vocab.drainWriter()

        let manager = makeManager(in: sandbox, clock: clock)
        wire(manager, notes: stores.notes, vocab: stores.vocab, history: stores.history, library: stores.library)

        // Trigger 2026-12-26 snapshot before adding Today's edits.
        clock.now = dayYesterday
        let hl2 = stores.notes.addHighlight(documentFingerprint: fp, displayName: "ReloadDoc.pdf", pageCount: 2,
                                            lastPath: pdfURL.path, source: makeSnapshot(quote: "latency"))
        manager.flush()

        // Add Today's edits across page, notes, page items, vocab, glossary, library.
        clock.now = dayToday
        reader.jump("1")
        stores.history.flushCurrent()
        let item2 = PageItem(documentFingerprint: fp, pageIndex: 0, kind: .sticky,
                             frame: CGRect(x: 80, y: 500, width: 22, height: 22), text: "Sticky Today", createdAt: dayToday)
        stores.notes.upsertPageItem(item2, displayName: "ReloadDoc.pdf", pageCount: 2, lastPath: pdfURL.path)
        _ = stores.notes.addNote(documentFingerprint: fp, documentTitle: "ReloadDoc.pdf", pageCount: 2,
                                 lastPath: pdfURL.path, source: makeSnapshot(quote: "latency"),
                                 thought: "Thought Today", translation: nil, translationSource: nil)
        stores.vocab.record(term: "gradient", definition: "slope", source: "dict",
                            context: makeWordContext(fingerprint: fp, bookTitle: "ReloadDoc", sentence: "Beta gradient.", surface: "gradient", at: dayToday))
        _ = stores.vocab.fixTerm("beta", as: "贝塔", target: "zh-Hans", book: fp, title: "ReloadDoc", at: dayToday)
        stores.vocab.flush()
        stores.vocab.drainWriter()
        stores.library.setDetails(title: "Today Book", authors: "", year: "", for: libID)
        stores.library.flush()
        manager.flush()

        // Open UI controllers before restore.
        let welcome = WelcomeView(openTarget: NSObject(), openAction: #selector(NSObject.copy))
        let libraryView = LibraryView(store: stores.library, notes: stores.notes, welcome: welcome, defaults: defaults)
        libraryView.reload()
        let wordBook = WordBookWindowController(store: stores.vocab, dictionary: nil,
                                                marks: WordMarkChoice(defaults: defaults))
        wordBook.showWindow(nil)
        defer { wordBook.close() }
        let glossary = GlossaryWindowController(store: stores.vocab)
        glossary.openBook = { GlossaryWindowController.Book(fingerprints: [fp], title: "ReloadDoc") }
        glossary.showWindow(nil)
        defer { glossary.close() }
        let backupWindow = BackupWindowController(manager: manager)
        backupWindow.showWindow(nil)
        defer { backupWindow.close() }

        // Restore 2026-12-26 and reload stores + UI.
        let yesterdaySnap = try #require(manager.listSnapshots().first { $0.url.lastPathComponent == "2026-12-26" })
        manager.isRestoring = true
        suspendAndDrain(notes: stores.notes, vocab: stores.vocab, history: stores.history, library: stores.library, manager: manager)
        try manager.restore(snapshot: yesterdaySnap)
        reloadAll(notes: stores.notes, vocab: stores.vocab, history: stores.history, library: stores.library)
        reader.rebindRecordAfterRestore(history: stores.history, notes: stores.notes)
        reader.reloadStoredOverlays()
        workspace.notesSidebar.reload()
        libraryView.reload()
        wordBook.reload()
        glossary.reload()
        backupWindow.reload()
        manager.isRestoring = false

        #expect(reader.pageNumber == 2)
        let page0 = try #require(reader.view.document?.page(at: 0))
        let hlAnnots = page0.annotations.filter { HighlightRenderer.isHighlightAnnotation($0) }
        let itemAnnots = page0.annotations.filter { PageItemRenderer.isPageItemAnnotation($0) }
        #expect(hlAnnots.count == 1)
        #expect(stores.notes.highlights.map(\.id) == [hl1.id])
        #expect(!stores.notes.highlights.contains { $0.id == hl2.id })
        #expect(itemAnnots.count == 1)
        #expect(PageItemRenderer.itemID(for: itemAnnots[0]) == item1.id.uuidString)

        #expect(workspace.notesSidebar.displayedNotes.map(\.thought) == ["Thought Yesterday"])
        #expect(libraryView.result.matches.first?.entry.item.shownTitle == "Yesterday Book")

        let wordBookTexts = visibleTextLabels(in: wordBook.list)
        #expect(wordBookTexts.contains("throughput"))
        #expect(!wordBookTexts.contains("gradient"))

        let glossaryTexts = visibleTextLabels(in: glossary.list)
        #expect(glossaryTexts.contains("latency"))
        #expect(!glossaryTexts.contains("beta"))

        let backupTexts = visibleTextLabels(in: try #require(backupWindow.window?.contentView))
        #expect(backupTexts.contains { $0.contains("2026-12-26") })
    }

    // MARK: - Critic Edge-Case Probes & Regressions

    @Test func restoreRejectsMissingSnapshotOrManifestFileWithoutDeletingLiveData() throws {
        let sandbox = try Sandbox()
        defer { sandbox.cleanup() }

        let day1 = Self.makeDate(year: 2026, month: 12, day: 26, hour: 10)
        let day2 = Self.makeDate(year: 2026, month: 12, day: 27, hour: 10)
        let clock = FakeClock(day1)
        let stores = makeStores(in: sandbox)

        _ = stores.notes.addNote(documentFingerprint: "fp-miss", documentTitle: "Miss.pdf", pageCount: 1,
                                 lastPath: "/tmp/Miss.pdf", source: makeSnapshot(quote: "keep"),
                                 thought: "Important live note", translation: nil, translationSource: nil)
        stores.vocab.record(term: "resilient", definition: "strong", source: "dict",
                            context: makeWordContext(fingerprint: "fp-miss", sentence: "Resilient.", surface: "resilient", at: day1))
        stores.vocab.flush()
        stores.vocab.drainWriter()
        let rec = ReadingRecord(
            id: UUID(), fingerprint: "fp-miss", displayName: "Miss.pdf", lastPath: "/tmp/Miss.pdf",
            bookmarkData: nil, pageCount: 1,
            location: ReadingLocation(pageIndex: 0, pointX: 0, pointY: 0, fractionX: 0.5, fractionY: 0.5,
                                      scale: 1, fitsWidth: true, chapterY: nil, anchor: nil),
            lastOpenedAt: day1
        )
        try JSONEncoder.iso8601Pretty.encode(TestHistoryPayload(version: 1, records: [rec])).write(to: sandbox.historyURL)
        stores.history.load()
        stores.library.sync(with: [rec])
        stores.library.flush()

        let manager = makeManager(in: sandbox, clock: clock)
        wire(manager, notes: stores.notes, vocab: stores.vocab, history: stores.history, library: stores.library)

        clock.now = day2
        _ = stores.notes.addNote(documentFingerprint: "fp-miss", documentTitle: "Miss.pdf", pageCount: 1,
                                 lastPath: "/tmp/Miss.pdf", source: makeSnapshot(quote: "keep2"),
                                 thought: "Day 2 live note", translation: nil, translationSource: nil)
        manager.flush()

        let snap = try #require(manager.listSnapshots().first { $0.url.lastPathComponent == "2026-12-27" })

        // Subcase A: Snapshot directory was deleted on disk before user confirms restore.
        try FileManager.default.removeItem(at: snap.url)
        #expect(throws: Error.self) {
            try manager.restore(snapshot: snap)
        }
        #expect(FileManager.default.fileExists(atPath: sandbox.notesURL.path))
        #expect(FileManager.default.fileExists(atPath: sandbox.vocabularyURL.path))
        #expect(FileManager.default.fileExists(atPath: sandbox.historyURL.path))
        #expect(FileManager.default.fileExists(atPath: sandbox.libraryURL.path))
        #expect(!FileManager.default.fileExists(atPath: sandbox.backupDir.appendingPathComponent(".restore-tx").path))

        // Subcase B: Snapshot exists, manifest lists notes.json, but notes.json is missing from the snapshot folder.
        let partialDir = sandbox.backupDir.appendingPathComponent("2026-12-25", isDirectory: true)
        try FileManager.default.createDirectory(at: partialDir, withIntermediateDirectories: true)
        try Data("{\"entries\":[],\"version\":1}".utf8).write(to: partialDir.appendingPathComponent("vocabulary.json"))
        let partialManifest = BackupManifest(
            version: 1, kind: .daily, day: "2026-12-25", createdAt: day1,
            files: ["notes.json", "vocabulary.json"], noteCount: 1, highlightCount: 0,
            wordCount: 0, termCount: 0, historyCount: nil, libraryCount: nil
        )
        try JSONEncoder.iso8601Pretty.encode(partialManifest).write(to: partialDir.appendingPathComponent("manifest.json"))
        let partialSnap = BackupSnapshot(url: partialDir, manifest: partialManifest)

        #expect(throws: Error.self) {
            try manager.restore(snapshot: partialSnap)
        }
        #expect(FileManager.default.fileExists(atPath: sandbox.notesURL.path))
        let checkNotes = NoteStore(storageURL: sandbox.notesURL)
        checkNotes.load()
        #expect(checkNotes.notes.count == 2)
    }

    @Test func corruptVocabularyWithValidJournalRestoresRescuedEntries() throws {
        let sandbox = try Sandbox()
        defer { sandbox.cleanup() }

        let day1 = Self.makeDate(year: 2026, month: 12, day: 26, hour: 10)
        let day2 = Self.makeDate(year: 2026, month: 12, day: 27, hour: 10)
        let clock = FakeClock(day1)
        let stores = makeStores(in: sandbox, vocabDebounce: 600)

        // Write valid journal entry first, then corrupt vocabulary.json on disk.
        stores.vocab.record(term: "phoenix", definition: "reborn", source: "dict",
                            context: makeWordContext(fingerprint: "fp-rescue", sentence: "Phoenix rises.", surface: "phoenix", at: day1))
        let validJournalBytes = try Data(contentsOf: sandbox.journalURL)
        let corruptVocabBytes = Data("{not valid json".utf8)
        try corruptVocabBytes.write(to: sandbox.vocabularyURL)

        let manager = makeManager(in: sandbox, clock: clock)
        wire(manager, notes: stores.notes, vocab: stores.vocab, history: stores.history, library: stores.library)

        clock.now = day2
        _ = stores.notes.addNote(documentFingerprint: "fp-rescue", documentTitle: "R.pdf", pageCount: 1,
                                 lastPath: "/tmp/R.pdf", source: makeSnapshot(quote: "q"),
                                 thought: "Trigger Day 2", translation: nil, translationSource: nil)
        manager.flush()

        let day2Dir = sandbox.backupDir.appendingPathComponent("2026-12-27", isDirectory: true)
        #expect(try Data(contentsOf: day2Dir.appendingPathComponent("vocabulary.json")) == corruptVocabBytes)
        #expect(try Data(contentsOf: day2Dir.appendingPathComponent("vocabulary-recent.jsonl")) == validJournalBytes)

        // Overwrite live stores with unrelated data, then restore the raw-fallback snapshot.
        stores.vocab.removeAll()
        stores.vocab.record(term: "unrelated", definition: "other", source: "dict",
                            context: makeWordContext(fingerprint: "fp-rescue", sentence: "Other.", surface: "unrelated", at: day2))
        stores.vocab.flush()
        stores.vocab.drainWriter()

        let snap = try #require(manager.listSnapshots().first { $0.url.lastPathComponent == "2026-12-27" })
        manager.isRestoring = true
        suspendAndDrain(notes: stores.notes, vocab: stores.vocab, history: stores.history, library: stores.library, manager: manager)
        try manager.restore(snapshot: snap)
        stores.vocab.load()
        manager.isRestoring = false

        #expect(stores.vocab.loadFailed)
        #expect(stores.vocab.entries.map(\.key) == ["phoenix"])
    }

    @Test func retentionPreservesSystemDirsFilesAndHandlesDSTAndYearBoundary() throws {
        var nyCal = Calendar(identifier: .iso8601)
        nyCal.timeZone = try #require(TimeZone(identifier: "America/New_York"))

        // DST spring-forward window (2026-03-08 is 23 hours in America/New_York)
        let dstStart = Self.makeDate(year: 2026, month: 1, day: 1, calendar: nyCal)
        let dstDays = (0..<100).map { offset in
            Self.dayString(nyCal.date(byAdding: .day, value: offset, to: dstStart)!, calendar: nyCal)
        }
        let dstDeleted = Set(BackupRetention.snapshotsToDelete(
            dailyDays: dstDays, referenceDay: dstDays[99], dailyLimit: 14, weeklyLimit: 8, calendar: nyCal
        ))
        #expect(dstDeleted.count == 78)
        #expect(dstDays.filter { !dstDeleted.contains($0) }.count == 22)

        // Non-date files/folders including .staging, .restore-tx, and a regular file named 2020-01-01
        let sandbox = try Sandbox()
        defer { sandbox.cleanup() }
        let cal = Self.isoCalendarUTC
        let start = Self.makeDate(year: 2025, month: 12, day: 20, hour: 9)
        let clock = FakeClock(start)
        let stores = makeStores(in: sandbox)
        let manager = makeManager(in: sandbox, clock: clock, calendar: cal)
        wire(manager, notes: stores.notes, vocab: stores.vocab, history: stores.history, library: stores.library)

        try FileManager.default.createDirectory(at: sandbox.backupDir.appendingPathComponent(".staging"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sandbox.backupDir.appendingPathComponent(".restore-tx"), withIntermediateDirectories: true)
        try Data("user-file".utf8).write(to: sandbox.backupDir.appendingPathComponent("2020-01-01"))
        try Data("marker".utf8).write(to: sandbox.backupDir.appendingPathComponent(".restore-tx/keep"))

        for offset in 0..<25 {
            clock.now = cal.date(byAdding: .day, value: offset, to: start)!
            _ = stores.notes.addNote(documentFingerprint: "fp-dst", documentTitle: "DST.pdf", pageCount: 1,
                                     lastPath: "/tmp/DST.pdf", source: makeSnapshot(quote: "q\(offset)"),
                                     thought: "D\(offset)", translation: nil, translationSource: nil)
            manager.flush()
        }

        #expect(FileManager.default.fileExists(atPath: sandbox.backupDir.appendingPathComponent(".restore-tx/keep").path))
        #expect(FileManager.default.fileExists(atPath: sandbox.backupDir.appendingPathComponent("2020-01-01").path))
        #expect(FileManager.default.fileExists(atPath: sandbox.backupDir.appendingPathComponent(".staging").path))
    }

    @Test func synchronousFlushImmediatelyExposesFailureStateOnMainActor() throws {
        let sandbox = try Sandbox()
        defer { sandbox.cleanup() }

        try Data("not-a-dir".utf8).write(to: sandbox.backupDir)
        try Data(#"{"version":1,"records":[]}"#.utf8).write(to: sandbox.historyURL)

        let clock = FakeClock(Self.makeDate(year: 2026, month: 12, day: 27, hour: 10))
        let manager = makeManager(in: sandbox, clock: clock)
        var notices: [String] = []
        manager.onErrorNotice = { notices.append($0) }

        manager.backupIfNeededBeforeMutation()
        manager.flush()

        #expect(manager.lastErrorMessage != nil)
        #expect(notices.count == 1)

        // Calling again on the same day after flush is throttled (no second notice).
        manager.backupIfNeededBeforeMutation()
        manager.flush()
        #expect(notices.count == 1)
    }

    @Test func restoreValidationEdgeCasesSymlinkTraversalTamperedManifestZeroByteAndEmptyArray() throws {
        let sandbox = try Sandbox()
        defer { sandbox.cleanup() }

        let day1 = Self.makeDate(year: 2026, month: 12, day: 26, hour: 10)
        let day2 = Self.makeDate(year: 2026, month: 12, day: 27, hour: 10)
        let clock = FakeClock(day1)
        let stores = makeStores(in: sandbox)

        _ = stores.notes.addNote(documentFingerprint: "fp-edge", documentTitle: "Edge.pdf", pageCount: 1,
                                 lastPath: "/tmp/Edge.pdf", source: makeSnapshot(quote: "live"),
                                 thought: "Live note", translation: nil, translationSource: nil)
        let manager = makeManager(in: sandbox, clock: clock)
        wire(manager, notes: stores.notes, vocab: stores.vocab, history: stores.history, library: stores.library)

        clock.now = day2
        _ = stores.notes.addNote(documentFingerprint: "fp-edge", documentTitle: "Edge.pdf", pageCount: 1,
                                 lastPath: "/tmp/Edge.pdf", source: makeSnapshot(quote: "live2"),
                                 thought: "Live note 2", translation: nil, translationSource: nil)
        manager.flush()

        let fm = FileManager.default
        let preRestoreCountBefore = manager.listSnapshots().filter { $0.manifest.kind == .preRestore }.count
        #expect(preRestoreCountBefore == 0)

        // 1. Traversal filename in manifest.files is rejected without creating pre-restore snapshot.
        let travDir = sandbox.backupDir.appendingPathComponent("2026-12-20", isDirectory: true)
        try fm.createDirectory(at: travDir, withIntermediateDirectories: true)
        let travManifest = BackupManifest(
            version: 1, kind: .daily, day: "2026-12-20", createdAt: day1,
            files: ["../Support/notes.json"], noteCount: 1, highlightCount: 0,
            wordCount: nil, termCount: nil, historyCount: nil, libraryCount: nil
        )
        try JSONEncoder.iso8601Pretty.encode(travManifest).write(to: travDir.appendingPathComponent("manifest.json"))
        #expect(throws: Error.self) {
            try manager.restore(snapshot: BackupSnapshot(url: travDir, manifest: travManifest))
        }

        // 2. Symlink file inside snapshot directory is rejected.
        let symDir = sandbox.backupDir.appendingPathComponent("2026-12-21", isDirectory: true)
        try fm.createDirectory(at: symDir, withIntermediateDirectories: true)
        let outsideFile = sandbox.root.appendingPathComponent("outside.json")
        try Data("{\"version\":1}".utf8).write(to: outsideFile)
        try fm.createSymbolicLink(at: symDir.appendingPathComponent("notes.json"), withDestinationURL: outsideFile)
        let symManifest = BackupManifest(
            version: 1, kind: .daily, day: "2026-12-21", createdAt: day1,
            files: ["notes.json"], noteCount: 0, highlightCount: 0,
            wordCount: nil, termCount: nil, historyCount: nil, libraryCount: nil
        )
        try JSONEncoder.iso8601Pretty.encode(symManifest).write(to: symDir.appendingPathComponent("manifest.json"))
        #expect(throws: Error.self) {
            try manager.restore(snapshot: BackupSnapshot(url: symDir, manifest: symManifest))
        }

        // 3. Zero-byte snapshot data file is rejected.
        let zeroDir = sandbox.backupDir.appendingPathComponent("2026-12-22", isDirectory: true)
        try fm.createDirectory(at: zeroDir, withIntermediateDirectories: true)
        try Data().write(to: zeroDir.appendingPathComponent("notes.json"))
        let zeroManifest = BackupManifest(
            version: 1, kind: .daily, day: "2026-12-22", createdAt: day1,
            files: ["notes.json"], noteCount: 0, highlightCount: 0,
            wordCount: nil, termCount: nil, historyCount: nil, libraryCount: nil
        )
        try JSONEncoder.iso8601Pretty.encode(zeroManifest).write(to: zeroDir.appendingPathComponent("manifest.json"))
        #expect(throws: Error.self) {
            try manager.restore(snapshot: BackupSnapshot(url: zeroDir, manifest: zeroManifest))
        }

        // 4. Tampered manifest.json on disk (mismatching files list or corrupt JSON) is rejected.
        let validSnap = try #require(manager.listSnapshots().first { $0.url.lastPathComponent == "2026-12-27" })
        let origManifestData = try Data(contentsOf: validSnap.url.appendingPathComponent("manifest.json"))
        let tamperedManifest = BackupManifest(
            version: 1, kind: .daily, day: "2026-12-27", createdAt: day2,
            files: [], noteCount: 0, highlightCount: 0,
            wordCount: nil, termCount: nil, historyCount: nil, libraryCount: nil
        )
        try JSONEncoder.iso8601Pretty.encode(tamperedManifest).write(to: validSnap.url.appendingPathComponent("manifest.json"))
        #expect(throws: Error.self) {
            try manager.restore(snapshot: validSnap)
        }
        try Data("{corrupt".utf8).write(to: validSnap.url.appendingPathComponent("manifest.json"))
        #expect(throws: Error.self) {
            try manager.restore(snapshot: validSnap)
        }
        try origManifestData.write(to: validSnap.url.appendingPathComponent("manifest.json"))

        // None of the rejected restores may create a spurious pre-restore snapshot or alter live data.
        #expect(manager.listSnapshots().filter { $0.manifest.kind == .preRestore }.count == preRestoreCountBefore)
        let checkNotes = NoteStore(storageURL: sandbox.notesURL)
        checkNotes.load()
        #expect(checkNotes.notes.count == 2)

        // 5. Valid empty-array manifest (e.g., pre-restore snapshot taken when 0 live files existed) restores cleanly.
        let emptyDir = sandbox.backupDir.appendingPathComponent("pre-restore-2026-12-20-090000", isDirectory: true)
        try fm.createDirectory(at: emptyDir, withIntermediateDirectories: true)
        let emptyManifest = BackupManifest(
            version: 1, kind: .preRestore, day: "2026-12-20", createdAt: day1,
            files: [], noteCount: nil, highlightCount: nil,
            wordCount: nil, termCount: nil, historyCount: nil, libraryCount: nil
        )
        try JSONEncoder.iso8601Pretty.encode(emptyManifest).write(to: emptyDir.appendingPathComponent("manifest.json"))
        let emptySnap = BackupSnapshot(url: emptyDir, manifest: emptyManifest)
        try manager.restore(snapshot: emptySnap)
        #expect(!fm.fileExists(atPath: sandbox.notesURL.path))
        #expect(manager.listSnapshots().filter { $0.manifest.kind == .preRestore }.count == 2)
    }

    // MARK: - P3 Acceptance Regression: Mid-restore write failure rollback & partial failure

    @Test func midRestoreUnwritableTargetRollsBackCleanlyAndPreservesSubsequentNotes() throws {
        let sandbox = try Sandbox()
        defer { sandbox.cleanup() }

        let dayBefore = Self.makeDate(year: 2026, month: 12, day: 25, hour: 10)
        let yesterday = Self.makeDate(year: 2026, month: 12, day: 26, hour: 10)
        let today = Self.makeDate(year: 2026, month: 12, day: 27, hour: 10)
        let clock = FakeClock(dayBefore)
        let stores = makeStores(in: sandbox)

        // Seed Yesterday state across all 4 stores (sticky note "便签甲", word "yesterdayword", page 1, "Yesterday Book").
        let fp = "fp-midfail"
        let recYesterday = ReadingRecord(
            id: UUID(), fingerprint: fp, displayName: "Mid.pdf", lastPath: "/tmp/Mid.pdf",
            bookmarkData: nil, pageCount: 10,
            location: ReadingLocation(pageIndex: 0, pointX: 0, pointY: 0, fractionX: 0.5, fractionY: 0.5,
                                      scale: 1, fitsWidth: true, chapterY: nil, anchor: nil),
            lastOpenedAt: dayBefore
        )
        try JSONEncoder.iso8601Pretty.encode(TestHistoryPayload(version: 1, records: [recYesterday])).write(to: sandbox.historyURL)
        stores.history.load()
        stores.library.sync(with: [recYesterday])
        let libID = try #require(stores.library.items.first?.id)
        stores.library.setDetails(title: "Yesterday Book", authors: "Author A", year: "2024", for: libID)
        stores.library.flush()

        stores.notes.upsertPageItem(
            PageItem(documentFingerprint: fp, pageIndex: 0, kind: .sticky,
                     frame: CGRect(x: 40, y: 600, width: 22, height: 22), text: "便签甲", createdAt: dayBefore),
            displayName: "Mid.pdf", pageCount: 10, lastPath: "/tmp/Mid.pdf"
        )
        stores.vocab.record(term: "yesterdayword", definition: "old", source: "dict",
                            context: makeWordContext(fingerprint: fp, sentence: "Yesterday.", surface: "yesterdayword", at: dayBefore))
        stores.vocab.flush()
        stores.vocab.drainWriter()

        // Wire BackupManager and trigger 2026-12-26 snapshot before mutating to Today state.
        let manager = makeManager(in: sandbox, clock: clock)
        wire(manager, notes: stores.notes, vocab: stores.vocab, history: stores.history, library: stores.library)

        clock.now = yesterday
        stores.notes.upsertPageItem(
            PageItem(documentFingerprint: fp, pageIndex: 0, kind: .sticky,
                     frame: CGRect(x: 80, y: 560, width: 22, height: 22), text: "便签丙", createdAt: yesterday),
            displayName: "Mid.pdf", pageCount: 10, lastPath: "/tmp/Mid.pdf"
        )
        manager.flush()

        clock.now = today
        stores.vocab.record(term: "todayword", definition: "new", source: "dict",
                            context: makeWordContext(fingerprint: fp, sentence: "Today.", surface: "todayword", at: today))
        stores.vocab.flush()
        stores.vocab.drainWriter()
        let recToday = ReadingRecord(
            id: recYesterday.id, fingerprint: fp, displayName: "Mid.pdf", lastPath: "/tmp/Mid.pdf",
            bookmarkData: nil, pageCount: 10,
            location: ReadingLocation(pageIndex: 4, pointX: 0, pointY: 0, fractionX: 0.5, fractionY: 0.5,
                                      scale: 1, fitsWidth: true, chapterY: nil, anchor: nil),
            lastOpenedAt: today
        )
        try JSONEncoder.iso8601Pretty.encode(TestHistoryPayload(version: 1, records: [recToday])).write(to: sandbox.historyURL)
        stores.history.load()
        stores.library.setDetails(title: "Today Book", authors: "Author B", year: "2026", for: libID)
        stores.library.flush()
        manager.flush()

        let yesterdaySnap = try #require(manager.listSnapshots().first { $0.url.lastPathComponent == "2026-12-26" })

        // Lock library.json (equivalent to `chflags uchg library.json`) so restore fails mid-commit after writing notes/vocab/history.
        let fm = FileManager.default
        try fm.setAttributes([.immutable: true], ofItemAtPath: sandbox.libraryURL.path)
        defer { try? fm.setAttributes([.immutable: false], ofItemAtPath: sandbox.libraryURL.path) }

        var caughtError: Error?
        manager.isRestoring = true
        suspendAndDrain(notes: stores.notes, vocab: stores.vocab, history: stores.history, library: stores.library, manager: manager)
        do {
            try manager.restore(snapshot: yesterdaySnap)
        } catch {
            caughtError = error
        }
        manager.isRestoring = false

        let restoreErr = try #require(caughtError)
        #expect(restoreErr.localizedDescription.contains("已回退"))
        #expect(!restoreErr.localizedDescription.contains("当前数据未被改动"))
        #expect(!manager.hasPendingCommitTransaction)
        #expect(!fm.fileExists(atPath: sandbox.backupDir.appendingPathComponent(".restore-tx").path))

        // Disk must NOT be half-old/half-new: all 4 stores must be cleanly rolled back to Today's state.
        let diskNotes = NoteStore(storageURL: sandbox.notesURL); diskNotes.load()
        let diskVocab = VocabularyStore(storageURL: sandbox.vocabularyURL); diskVocab.load()
        let diskHistory = ReadingHistory(storageURL: sandbox.historyURL); diskHistory.load()
        let diskLibrary = LibraryStore(storageURL: sandbox.libraryURL, coverDirectory: sandbox.coverDir); diskLibrary.load()
        #expect(Set(diskNotes.pageItems.map(\.text)) == ["便签甲", "便签丙"])
        #expect(Set(diskVocab.entries.map(\.key)) == ["yesterdayword", "todayword"])
        #expect(diskHistory.records.first?.location.pageIndex == 4)
        #expect(diskLibrary.items.first?.shownTitle == "Today Book")

        // Without quitting, user adds a new sticky note "便签丁", then unlocks library.json and restarts.
        reloadAll(notes: stores.notes, vocab: stores.vocab, history: stores.history, library: stores.library)
        stores.notes.upsertPageItem(
            PageItem(documentFingerprint: fp, pageIndex: 0, kind: .sticky,
                     frame: CGRect(x: 120, y: 520, width: 22, height: 22), text: "便签丁", createdAt: today),
            displayName: "Mid.pdf", pageCount: 10, lastPath: "/tmp/Mid.pdf"
        )
        try fm.setAttributes([.immutable: false], ofItemAtPath: sandbox.libraryURL.path)

        let restarted = makeManager(in: sandbox, clock: clock)
        #expect(!restarted.hasPendingCommitTransaction)
        restarted.recoverIncompleteRestoreIfNeeded()
        reloadAll(notes: stores.notes, vocab: stores.vocab, history: stores.history, library: stores.library)

        // "便签丁" and all Today's data must survive restart cleanly!
        #expect(Set(stores.notes.pageItems.map(\.text)) == ["便签甲", "便签丙", "便签丁"])
        #expect(Set(stores.vocab.entries.map(\.key)) == ["yesterdayword", "todayword"])
        #expect(stores.history.records.first?.location.pageIndex == 4)
        #expect(stores.library.items.first?.shownTitle == "Today Book")
    }

    @Test func midRestoreRollbackFailureReportsHonestPartialFailureAndClearsPendingJournal() throws {
        let sandbox = try Sandbox()
        defer { sandbox.cleanup() }

        let dayBefore = Self.makeDate(year: 2026, month: 12, day: 25, hour: 10)
        let yesterday = Self.makeDate(year: 2026, month: 12, day: 26, hour: 10)
        let today = Self.makeDate(year: 2026, month: 12, day: 27, hour: 10)
        let clock = FakeClock(dayBefore)
        let stores = makeStores(in: sandbox)

        let fp = "fp-partialfail"
        let recYesterday = ReadingRecord(
            id: UUID(), fingerprint: fp, displayName: "Part.pdf", lastPath: "/tmp/Part.pdf",
            bookmarkData: nil, pageCount: 10,
            location: ReadingLocation(pageIndex: 0, pointX: 0, pointY: 0, fractionX: 0.5, fractionY: 0.5,
                                      scale: 1, fitsWidth: true, chapterY: nil, anchor: nil),
            lastOpenedAt: dayBefore
        )
        try JSONEncoder.iso8601Pretty.encode(TestHistoryPayload(version: 1, records: [recYesterday])).write(to: sandbox.historyURL)
        stores.history.load()
        stores.library.sync(with: [recYesterday])
        let libID = try #require(stores.library.items.first?.id)
        stores.library.setDetails(title: "Yesterday Book", authors: "", year: "2024", for: libID)
        stores.library.flush()

        stores.notes.upsertPageItem(
            PageItem(documentFingerprint: fp, pageIndex: 0, kind: .sticky,
                     frame: CGRect(x: 40, y: 600, width: 22, height: 22), text: "便签甲", createdAt: dayBefore),
            displayName: "Part.pdf", pageCount: 10, lastPath: "/tmp/Part.pdf"
        )
        stores.vocab.record(term: "yesterdayword", definition: "old", source: "dict",
                            context: makeWordContext(fingerprint: fp, sentence: "Yesterday.", surface: "yesterdayword", at: dayBefore))
        stores.vocab.flush()
        stores.vocab.drainWriter()

        let manager = makeManager(in: sandbox, clock: clock)
        wire(manager, notes: stores.notes, vocab: stores.vocab, history: stores.history, library: stores.library)

        clock.now = yesterday
        stores.notes.upsertPageItem(
            PageItem(documentFingerprint: fp, pageIndex: 0, kind: .sticky,
                     frame: CGRect(x: 80, y: 560, width: 22, height: 22), text: "便签丙", createdAt: yesterday),
            displayName: "Part.pdf", pageCount: 10, lastPath: "/tmp/Part.pdf"
        )
        manager.flush()

        clock.now = today
        stores.vocab.record(term: "todayword", definition: "new", source: "dict",
                            context: makeWordContext(fingerprint: fp, sentence: "Today.", surface: "todayword", at: today))
        stores.vocab.flush()
        stores.vocab.drainWriter()
        stores.library.setDetails(title: "Today Book", authors: "", year: "2026", for: libID)
        stores.library.flush()
        manager.flush()

        let yesterdaySnap = try #require(manager.listSnapshots().first { $0.url.lastPathComponent == "2026-12-26" })

        let fm = FileManager.default
        try fm.setAttributes([.immutable: true], ofItemAtPath: sandbox.libraryURL.path)
        defer {
            try? fm.setAttributes([.immutable: false], ofItemAtPath: sandbox.libraryURL.path)
            try? fm.setAttributes([.immutable: false], ofItemAtPath: sandbox.notesURL.path)
        }

        // Lock notes.json right after step 0 replaces it so rollback of notes.json also fails with EPERM.
        manager.onRestoreCommitStepForTesting = { stepIndex in
            if stepIndex == 0 {
                try fm.setAttributes([.immutable: true], ofItemAtPath: sandbox.notesURL.path)
            }
        }

        var caughtError: Error?
        manager.isRestoring = true
        suspendAndDrain(notes: stores.notes, vocab: stores.vocab, history: stores.history, library: stores.library, manager: manager)
        do {
            try manager.restore(snapshot: yesterdaySnap)
        } catch {
            caughtError = error
        }
        manager.onRestoreCommitStepForTesting = nil
        manager.isRestoring = false

        let err = try #require(caughtError)
        let preRestoreSnap = try #require(manager.listSnapshots().first { $0.manifest.kind == .preRestore })
        #expect(!err.localizedDescription.contains("当前数据未被改动"))
        #expect(!err.localizedDescription.contains("已回退到恢复前的数据"))
        #expect(err.localizedDescription.contains(preRestoreSnap.url.lastPathComponent))
        #expect(!manager.hasPendingCommitTransaction)
        #expect(!fm.fileExists(atPath: sandbox.backupDir.appendingPathComponent(".restore-tx").path))

        // Unblocked stores rolled back; pre-restore snapshot still preserves complete Today data.
        let diskVocab = VocabularyStore(storageURL: sandbox.vocabularyURL); diskVocab.load()
        #expect(Set(diskVocab.entries.map(\.key)) == ["yesterdayword", "todayword"])
        let preNotes = NoteStore(storageURL: preRestoreSnap.url.appendingPathComponent("notes.json")); preNotes.load()
        #expect(Set(preNotes.pageItems.map(\.text)) == ["便签甲", "便签丙"])

        // Partial rollback failure MUST engage fail-closed write lock: unlocking disk files alone must
        // NOT allow writes until the user explicitly resolves by restoring a snapshot.
        #expect(manager.isWriteLocked)
        try fm.setAttributes([.immutable: false], ofItemAtPath: sandbox.notesURL.path)
        try fm.setAttributes([.immutable: false], ofItemAtPath: sandbox.libraryURL.path)
        reloadAll(notes: stores.notes, vocab: stores.vocab, history: stores.history, library: stores.library)
        let lockedNotesData = try Data(contentsOf: sandbox.notesURL)
        stores.notes.upsertPageItem(
            PageItem(documentFingerprint: fp, pageIndex: 0, kind: .sticky,
                     frame: CGRect(x: 120, y: 520, width: 22, height: 22), text: "被阻止便签", createdAt: today),
            displayName: "Part.pdf", pageCount: 10, lastPath: "/tmp/Part.pdf"
        )
        #expect(try Data(contentsOf: sandbox.notesURL) == lockedNotesData)

        // Resolving via preRestoreSnap clears the write lock; subsequent writes persist and survive restart.
        clock.now = Self.makeDate(year: 2026, month: 12, day: 27, hour: 10, minute: 5)
        try BackupRestoreCoordinator.restore(
            snapshot: preRestoreSnap,
            manager: manager,
            notes: stores.notes,
            vocabulary: stores.vocab,
            history: stores.history,
            library: stores.library,
            reader: nil,
            notesSidebar: nil
        )
        #expect(!manager.isWriteLocked)
        stores.notes.upsertPageItem(
            PageItem(documentFingerprint: fp, pageIndex: 0, kind: .sticky,
                     frame: CGRect(x: 120, y: 520, width: 22, height: 22), text: "便签戊", createdAt: today),
            displayName: "Part.pdf", pageCount: 10, lastPath: "/tmp/Part.pdf"
        )
        let restarted = makeManager(in: sandbox, clock: clock)
        restarted.recoverIncompleteRestoreIfNeeded()
        #expect(!restarted.isWriteLocked)
        reloadAll(notes: stores.notes, vocab: stores.vocab, history: stores.history, library: stores.library)
        #expect(stores.notes.pageItems.contains { $0.text == "便签戊" })
    }

    // MARK: - P3 Acceptance Regression: Sidebar uncommitted edit flushed before pre-restore & BackupWindow honest failure reload

    @Test func uncommittedSidebarInlineEditIsFlushedIntoPreRestoreBackupBeforeRestore() throws {
        _ = NSApplication.shared
        let sandbox = try Sandbox()
        defer { sandbox.cleanup() }

        let pdfURL = sandbox.root.appendingPathComponent("EditDoc.pdf")
        try makePDF([["Page 1 alpha beta gamma."]], to: pdfURL)
        let fp = try ReadingHistory.fingerprint(of: pdfURL)

        let dayBefore = Self.makeDate(year: 2026, month: 12, day: 25, hour: 10)
        let yesterday = Self.makeDate(year: 2026, month: 12, day: 26, hour: 10)
        let today = Self.makeDate(year: 2026, month: 12, day: 27, hour: 10)
        let clock = FakeClock(dayBefore)
        let stores = makeStores(in: sandbox)

        let reader = Reader(history: stores.history, notes: stores.notes)
        let window = host(reader)
        defer { window.close() }
        let workspace = try #require(window.contentView as? ReadingWorkspace)

        try reader.open(pdfURL)
        stores.history.flushCurrent()
        stores.library.sync(with: stores.history.records)
        stores.library.flush()

        let note = stores.notes.addNote(
            documentFingerprint: fp, documentTitle: "EditDoc.pdf", pageCount: 1,
            lastPath: pdfURL.path, source: makeSnapshot(quote: "alpha"),
            thought: "昨天原文想法", translation: nil, translationSource: nil
        )

        let manager = makeManager(in: sandbox, clock: clock)
        wire(manager, notes: stores.notes, vocab: stores.vocab, history: stores.history, library: stores.library)

        // Trigger Yesterday snapshot (2026-12-26) holding "昨天原文想法".
        clock.now = yesterday
        _ = stores.notes.addHighlight(documentFingerprint: fp, displayName: "EditDoc.pdf", pageCount: 1,
                                      lastPath: pdfURL.path, source: makeSnapshot(quote: "beta"))
        manager.flush()

        // Today: open inline editor in NotesSidebarView (clicking pencil) and type new text WITHOUT pressing ⌘↩.
        clock.now = today
        workspace.notesSidebar.reload()
        workspace.notesSidebar.beginEditing(noteID: note.id)
        workspace.notesSidebar.inlineTextView.string = "改到一半未按确认的新想法"

        let yesterdaySnap = try #require(manager.listSnapshots().first { $0.url.lastPathComponent == "2026-12-26" })
        try BackupRestoreCoordinator.restore(
            snapshot: yesterdaySnap,
            manager: manager,
            notes: stores.notes,
            vocabulary: stores.vocab,
            history: stores.history,
            library: stores.library,
            reader: reader,
            notesSidebar: workspace.notesSidebar
        )

        // Live data reverted to Yesterday.
        #expect(stores.notes.notes.first(where: { $0.id == note.id })?.thought == "昨天原文想法")
        #expect(workspace.notesSidebar.inlineEditorContainer.isHidden)

        // The pre-restore snapshot created during restore MUST contain the uncommitted inline edit!
        let preRestoreSnap = try #require(manager.listSnapshots().first { $0.manifest.kind == .preRestore })
        let preNotes = NoteStore(storageURL: preRestoreSnap.url.appendingPathComponent("notes.json"))
        preNotes.load()
        #expect(preNotes.notes.first(where: { $0.id == note.id })?.thought == "改到一半未按确认的新想法")

        // Restoring the pre-restore snapshot brings the edited thought back into stores & sidebar.
        try BackupRestoreCoordinator.restore(
            snapshot: preRestoreSnap,
            manager: manager,
            notes: stores.notes,
            vocabulary: stores.vocab,
            history: stores.history,
            library: stores.library,
            reader: reader,
            notesSidebar: workspace.notesSidebar
        )
        #expect(stores.notes.notes.first(where: { $0.id == note.id })?.thought == "改到一半未按确认的新想法")
        #expect(workspace.notesSidebar.displayedNotes.first(where: { $0.id == note.id })?.thought == "改到一半未按确认的新想法")
    }

    @Test func backupWindowShowsHonestErrorAndReloadsStoresWhenMidRestoreFails() throws {
        _ = NSApplication.shared
        let sandbox = try Sandbox()
        defer { sandbox.cleanup() }

        let pdfURL = sandbox.root.appendingPathComponent("WinFail.pdf")
        try makePDF([["Page 1 alpha beta."]], to: pdfURL)
        let fp = try ReadingHistory.fingerprint(of: pdfURL)

        let dayBefore = Self.makeDate(year: 2026, month: 12, day: 25, hour: 10)
        let yesterday = Self.makeDate(year: 2026, month: 12, day: 26, hour: 10)
        let today = Self.makeDate(year: 2026, month: 12, day: 27, hour: 10)
        let clock = FakeClock(dayBefore)
        let stores = makeStores(in: sandbox)

        let reader = Reader(history: stores.history, notes: stores.notes)
        let window = host(reader)
        defer { window.close() }
        let workspace = try #require(window.contentView as? ReadingWorkspace)

        try reader.open(pdfURL)
        stores.history.flushCurrent()
        stores.library.sync(with: stores.history.records)
        let libID = try #require(stores.library.items.first?.id)
        stores.library.setDetails(title: "Yesterday Book", authors: "", year: "2024", for: libID)
        stores.library.flush()

        let note = stores.notes.addNote(
            documentFingerprint: fp, documentTitle: "WinFail.pdf", pageCount: 1,
            lastPath: pdfURL.path, source: makeSnapshot(quote: "alpha"),
            thought: "昨天想法", translation: nil, translationSource: nil
        )
        let manager = makeManager(in: sandbox, clock: clock)
        wire(manager, notes: stores.notes, vocab: stores.vocab, history: stores.history, library: stores.library)

        clock.now = yesterday
        _ = stores.notes.updateNoteThought(id: note.id, thought: "今天想法", updatedAt: yesterday)
        manager.flush()

        clock.now = today
        stores.library.setDetails(title: "Today Book", authors: "", year: "2026", for: libID)
        stores.library.flush()
        manager.flush()

        let backupWindow = BackupWindowController(manager: manager)
        backupWindow.onRestore = { snap in
            try BackupRestoreCoordinator.restore(
                snapshot: snap,
                manager: manager,
                notes: stores.notes,
                vocabulary: stores.vocab,
                history: stores.history,
                library: stores.library,
                reader: reader,
                notesSidebar: workspace.notesSidebar
            )
        }
        backupWindow.showWindow(nil)
        defer { backupWindow.close() }

        let yesterdaySnap = try #require(manager.listSnapshots().first { $0.url.lastPathComponent == "2026-12-26" })
        let fm = FileManager.default
        try fm.setAttributes([.immutable: true], ofItemAtPath: sandbox.libraryURL.path)
        defer {
            try? fm.setAttributes([.immutable: false], ofItemAtPath: sandbox.libraryURL.path)
            try? fm.setAttributes([.immutable: false], ofItemAtPath: sandbox.notesURL.path)
        }

        // Subcase A: Rolled back cleanly -> BackupWindow banner shows rollback wording (not "当前数据未被改动").
        backupWindow.executeRestore(yesterdaySnap)
        let contentA = try #require(backupWindow.window?.contentView)
        let visibleA = visibleTextLabelsRespectingContainers(in: contentA)
        #expect(visibleA.contains { $0.contains("已回退") })
        #expect(!visibleA.contains { $0.contains("当前数据未被改动") })
        #expect(stores.notes.notes.first(where: { $0.id == note.id })?.thought == "今天想法")
        #expect(stores.library.items.first?.shownTitle == "Today Book")

        // Subcase B: Rollback also fails on notes.json -> BackupWindow shows partial failure with pre-restore name,
        // AND in-memory NoteStore is reloaded to match actual disk state ("昨天想法") instead of stale memory!
        clock.now = Self.makeDate(year: 2026, month: 12, day: 27, hour: 10, minute: 1)
        manager.onRestoreCommitStepForTesting = { stepIndex in
            if stepIndex == 0 {
                try fm.setAttributes([.immutable: true], ofItemAtPath: sandbox.notesURL.path)
            }
        }
        backupWindow.executeRestore(yesterdaySnap)
        manager.onRestoreCommitStepForTesting = nil

        let latestPreRestore = try #require(manager.listSnapshots().first { $0.manifest.kind == .preRestore })
        let visibleB = visibleTextLabelsRespectingContainers(in: contentA)
        #expect(visibleB.contains { $0.contains(latestPreRestore.url.lastPathComponent) })
        #expect(!visibleB.contains { $0.contains("当前数据未被改动") })
        // Memory MUST match disk reality after partial failure reload!
        #expect(stores.notes.notes.first(where: { $0.id == note.id })?.thought == "昨天想法")
        #expect(workspace.notesSidebar.displayedNotes.first(where: { $0.id == note.id })?.thought == "昨天想法")
        #expect(stores.library.items.first?.shownTitle == "Today Book")
    }

    @Test func backupSummaryCountsWrittenStickyNotesAndTextBoxes() throws {
        _ = NSApplication.shared
        let sandbox = try Sandbox()
        defer { sandbox.cleanup() }

        let day1 = Self.makeDate(year: 2026, month: 12, day: 26, hour: 10)
        let day2 = Self.makeDate(year: 2026, month: 12, day: 27, hour: 10)
        let clock = FakeClock(day1)
        let stores = makeStores(in: sandbox)

        // Seed only page items (1 written sticky, 1 written text box, 1 blank sticky) and 0 selection notes.
        let fp = "fp-sticky-count"
        stores.notes.upsertPageItem(
            PageItem(documentFingerprint: fp, pageIndex: 0, kind: .sticky,
                     frame: CGRect(x: 40, y: 600, width: 22, height: 22), text: "便签一", createdAt: day1),
            displayName: "StickyOnly.pdf", pageCount: 1, lastPath: "/tmp/StickyOnly.pdf"
        )
        stores.notes.upsertPageItem(
            PageItem(documentFingerprint: fp, pageIndex: 0, kind: .textBox,
                     frame: CGRect(x: 90, y: 560, width: 120, height: 40), text: "文本框一", createdAt: day1),
            displayName: "StickyOnly.pdf", pageCount: 1, lastPath: "/tmp/StickyOnly.pdf"
        )
        stores.notes.upsertPageItem(
            PageItem(documentFingerprint: fp, pageIndex: 0, kind: .sticky,
                     frame: CGRect(x: 140, y: 520, width: 22, height: 22), text: "   \n ", createdAt: day1),
            displayName: "StickyOnly.pdf", pageCount: 1, lastPath: "/tmp/StickyOnly.pdf"
        )

        let manager = makeManager(in: sandbox, clock: clock)
        wire(manager, notes: stores.notes, vocab: stores.vocab, history: stores.history, library: stores.library)

        clock.now = day2
        stores.notes.upsertPageItem(
            PageItem(documentFingerprint: fp, pageIndex: 0, kind: .sticky,
                     frame: CGRect(x: 180, y: 480, width: 22, height: 22), text: "今天新增", createdAt: day2),
            displayName: "StickyOnly.pdf", pageCount: 1, lastPath: "/tmp/StickyOnly.pdf"
        )
        manager.flush()

        let backupWindow = BackupWindowController(manager: manager)
        backupWindow.showWindow(nil)
        defer { backupWindow.close() }

        let content = try #require(backupWindow.window?.contentView)
        let labels = visibleTextLabelsRespectingContainers(in: content)
        #expect(labels.contains { $0.contains("2 条笔记") })
        #expect(!labels.contains { $0.contains("0 条笔记") })
        #expect(!labels.contains { $0.contains("3 条笔记") })
    }

    // MARK: - P3 Round-3 Acceptance Regression: Unsettled launch recovery & fail-closed write lock

    @Test func launchRecoveryFailureLocksWritesNotifiesImmediatelyAndNeverOverwritesPostFailureData() throws {
        let sandbox = try Sandbox()
        defer { sandbox.cleanup() }

        let dayBefore = Self.makeDate(year: 2026, month: 12, day: 25, hour: 10)
        let yesterday = Self.makeDate(year: 2026, month: 12, day: 26, hour: 10)
        let today = Self.makeDate(year: 2026, month: 12, day: 27, hour: 10)
        let clock = FakeClock(dayBefore)
        let stores = makeStores(in: sandbox)

        let fp = "fp-r3-kill"
        let rec = ReadingRecord(
            id: UUID(), fingerprint: fp, displayName: "Kill.pdf", lastPath: "/tmp/Kill.pdf",
            bookmarkData: nil, pageCount: 10,
            location: ReadingLocation(pageIndex: 0, pointX: 0, pointY: 0, fractionX: 0.5, fractionY: 0.5,
                                      scale: 1, fitsWidth: true, chapterY: nil, anchor: nil),
            lastOpenedAt: dayBefore
        )
        try JSONEncoder.iso8601Pretty.encode(TestHistoryPayload(version: 1, records: [rec])).write(to: sandbox.historyURL)
        stores.history.load()
        stores.library.sync(with: [rec])
        let libID = try #require(stores.library.items.first?.id)
        stores.library.setDetails(title: "Yesterday Book", authors: "", year: "2024", for: libID)
        stores.library.flush()
        stores.notes.upsertPageItem(
            PageItem(documentFingerprint: fp, pageIndex: 0, kind: .sticky,
                     frame: CGRect(x: 40, y: 600, width: 22, height: 22), text: "便签甲", createdAt: dayBefore),
            displayName: "Kill.pdf", pageCount: 10, lastPath: "/tmp/Kill.pdf"
        )

        let manager = makeManager(in: sandbox, clock: clock)
        wire(manager, notes: stores.notes, vocab: stores.vocab, history: stores.history, library: stores.library)

        // Create Yesterday snapshot (便签甲, Yesterday Book), then mutate Today (便签乙, Today Book).
        clock.now = yesterday
        stores.notes.upsertPageItem(
            PageItem(documentFingerprint: fp, pageIndex: 0, kind: .sticky,
                     frame: CGRect(x: 80, y: 560, width: 22, height: 22), text: "便签乙", createdAt: yesterday),
            displayName: "Kill.pdf", pageCount: 10, lastPath: "/tmp/Kill.pdf"
        )
        manager.flush()
        clock.now = today
        stores.library.setDetails(title: "Today Book", authors: "", year: "2026", for: libID)
        stores.library.flush()
        manager.flush()

        let yesterdaySnap = try #require(manager.listSnapshots().first { $0.url.lastPathComponent == "2026-12-26" })

        // Simulate SIGKILL right before writing library.json (step 3 finishes history, crashes before step 4 library).
        struct SimulatedKill: Error {}
        manager.onRestoreCommitStepForTesting = { stepIndex in
            if stepIndex == 3 { throw SimulatedKill() }
        }
        manager.isRestoring = true
        suspendAndDrain(notes: stores.notes, vocab: stores.vocab, history: stores.history, library: stores.library, manager: manager)
        #expect(throws: SimulatedKill.self) {
            try manager.restore(snapshot: yesterdaySnap)
        }
        manager.onRestoreCommitStepForTesting = nil
        manager.isRestoring = false
        #expect(manager.hasPendingCommitTransaction)

        // Lock library.json before restart (reproducing r3 P3 #4).
        let fm = FileManager.default
        try fm.setAttributes([.immutable: true], ofItemAtPath: sandbox.libraryURL.path)
        defer { try? fm.setAttributes([.immutable: false], ofItemAtPath: sandbox.libraryURL.path) }

        let restarted = makeManager(in: sandbox, clock: clock)
        var launchNotices: [String] = []
        restarted.onErrorNotice = { launchNotices.append($0) }
        wire(restarted, notes: stores.notes, vocab: stores.vocab, history: stores.history, library: stores.library)

        restarted.recoverIncompleteRestoreIfNeeded()
        // 1. Launch MUST immediately notify, clear `.restore-tx`, and engage fail-closed write lock!
        #expect(restarted.isWriteLocked)
        #expect(!restarted.hasPendingCommitTransaction)
        #expect(!launchNotices.isEmpty, "Failed launch recovery must notify user immediately at launch")
        #expect(restarted.lastErrorMessage != nil)

        // 2. While write-locked, adding "便签丁" MUST NOT write to disk!
        reloadAll(notes: stores.notes, vocab: stores.vocab, history: stores.history, library: stores.library)
        let notesDiskBefore = try Data(contentsOf: sandbox.notesURL)
        var blockedNotices: [String] = []
        restarted.onWriteBlocked = { blockedNotices.append($0) }
        stores.notes.upsertPageItem(
            PageItem(documentFingerprint: fp, pageIndex: 0, kind: .sticky,
                     frame: CGRect(x: 120, y: 520, width: 22, height: 22), text: "便签丁", createdAt: today),
            displayName: "Kill.pdf", pageCount: 10, lastPath: "/tmp/Kill.pdf"
        )
        let notesDiskAfter = try Data(contentsOf: sandbox.notesURL)
        #expect(notesDiskAfter == notesDiskBefore, "Notes store must NOT write to disk while write-locked")
        #expect(!blockedNotices.isEmpty)

        // 3. Even if notes.json WERE externally edited while unsettled, unlocking + next launch MUST NOT
        //    silently overwrite live files with the old backup; it stays write-locked and notifies on launch.
        let externalNote = NoteStore(storageURL: sandbox.notesURL, debounceInterval: 0)
        externalNote.load()
        externalNote.upsertPageItem(
            PageItem(documentFingerprint: fp, pageIndex: 0, kind: .sticky,
                     frame: CGRect(x: 140, y: 480, width: 22, height: 22), text: "便签外改", createdAt: today),
            displayName: "Kill.pdf", pageCount: 10, lastPath: "/tmp/Kill.pdf"
        )

        try fm.setAttributes([.immutable: false], ofItemAtPath: sandbox.libraryURL.path)
        clock.now = Self.makeDate(year: 2026, month: 12, day: 27, hour: 10, minute: 5)
        let secondRestart = makeManager(in: sandbox, clock: clock)
        var secondNotices: [String] = []
        secondRestart.onErrorNotice = { secondNotices.append($0) }
        wire(secondRestart, notes: stores.notes, vocab: stores.vocab, history: stores.history, library: stores.library)
        secondRestart.recoverIncompleteRestoreIfNeeded()
        #expect(secondRestart.isWriteLocked)
        #expect(!secondNotices.isEmpty)

        let diskAfterSecondLaunch = NoteStore(storageURL: sandbox.notesURL)
        diskAfterSecondLaunch.load()
        #expect(diskAfterSecondLaunch.pageItems.contains { $0.text == "便签外改" },
                "Subsequent launch must NEVER silently overwrite post-failure disk contents with old backup")

        // 4. When user explicitly resolves via Backup & Restore, current disk state (including 便签外改) is
        //    snapshotted into pre-restore before replacing live files, and the write lock is cleared.
        try BackupRestoreCoordinator.restore(
            snapshot: yesterdaySnap,
            manager: secondRestart,
            notes: stores.notes,
            vocabulary: stores.vocab,
            history: stores.history,
            library: stores.library,
            reader: nil,
            notesSidebar: nil
        )
        #expect(!secondRestart.isWriteLocked)
        let preSnapshots = secondRestart.listSnapshots().filter { $0.manifest.kind == .preRestore }
        let preserved = preSnapshots.contains { snap in
            let s = NoteStore(storageURL: snap.url.appendingPathComponent("notes.json"))
            s.load()
            return s.pageItems.contains { $0.text == "便签外改" }
        }
        #expect(preserved, "Explicit restore after failed launch recovery must snapshot current disk state first")
    }

    @Test func partialRollbackFailureLocksAllStoreWritesAcrossRestartUntilResolved() throws {
        let sandbox = try Sandbox()
        defer { sandbox.cleanup() }

        let dayBefore = Self.makeDate(year: 2026, month: 12, day: 25, hour: 10)
        let yesterday = Self.makeDate(year: 2026, month: 12, day: 26, hour: 10)
        let today = Self.makeDate(year: 2026, month: 12, day: 27, hour: 10)
        let clock = FakeClock(dayBefore)
        let stores = makeStores(in: sandbox)

        let fp = "fp-r3-lock"
        let rec = ReadingRecord(
            id: UUID(), fingerprint: fp, displayName: "Lock.pdf", lastPath: "/tmp/Lock.pdf",
            bookmarkData: nil, pageCount: 10,
            location: ReadingLocation(pageIndex: 0, pointX: 0, pointY: 0, fractionX: 0.5, fractionY: 0.5,
                                      scale: 1, fitsWidth: true, chapterY: nil, anchor: nil),
            lastOpenedAt: dayBefore
        )
        try JSONEncoder.iso8601Pretty.encode(TestHistoryPayload(version: 1, records: [rec])).write(to: sandbox.historyURL)
        stores.history.load()
        stores.library.sync(with: [rec])
        let libID = try #require(stores.library.items.first?.id)
        stores.library.setDetails(title: "Yesterday Book", authors: "", year: "2024", for: libID)
        stores.library.flush()
        stores.notes.upsertPageItem(
            PageItem(documentFingerprint: fp, pageIndex: 0, kind: .sticky,
                     frame: CGRect(x: 40, y: 600, width: 22, height: 22), text: "便签甲", createdAt: dayBefore),
            displayName: "Lock.pdf", pageCount: 10, lastPath: "/tmp/Lock.pdf"
        )
        stores.vocab.record(term: "oldterm", definition: "old", source: "dict",
                            context: makeWordContext(fingerprint: fp, sentence: "Old.", surface: "oldterm", at: dayBefore))
        stores.vocab.flush()
        stores.vocab.drainWriter()

        let manager = makeManager(in: sandbox, clock: clock)
        wire(manager, notes: stores.notes, vocab: stores.vocab, history: stores.history, library: stores.library)

        clock.now = yesterday
        stores.notes.upsertPageItem(
            PageItem(documentFingerprint: fp, pageIndex: 0, kind: .sticky,
                     frame: CGRect(x: 80, y: 560, width: 22, height: 22), text: "便签乙", createdAt: yesterday),
            displayName: "Lock.pdf", pageCount: 10, lastPath: "/tmp/Lock.pdf"
        )
        manager.flush()
        clock.now = today
        stores.library.setDetails(title: "Today Book", authors: "", year: "2026", for: libID)
        stores.library.flush()
        manager.flush()

        let yesterdaySnap = try #require(manager.listSnapshots().first { $0.url.lastPathComponent == "2026-12-26" })

        let fm = FileManager.default
        try fm.setAttributes([.immutable: true], ofItemAtPath: sandbox.libraryURL.path)
        defer {
            try? fm.setAttributes([.immutable: false], ofItemAtPath: sandbox.libraryURL.path)
            try? fm.setAttributes([.immutable: false], ofItemAtPath: sandbox.notesURL.path)
        }
        manager.onRestoreCommitStepForTesting = { stepIndex in
            if stepIndex == 0 {
                try fm.setAttributes([.immutable: true], ofItemAtPath: sandbox.notesURL.path)
            }
        }

        #expect(throws: BackupManager.BackupError.self) {
            try BackupRestoreCoordinator.restore(
                snapshot: yesterdaySnap,
                manager: manager,
                notes: stores.notes,
                vocabulary: stores.vocab,
                history: stores.history,
                library: stores.library,
                reader: nil,
                notesSidebar: nil
            )
        }
        manager.onRestoreCommitStepForTesting = nil
        #expect(manager.isWriteLocked, "Partial rollback failure must engage fail-closed write lock")

        // Unlock files on disk; app MUST STILL refuse writes across all 4 stores until user resolves via restore!
        try fm.setAttributes([.immutable: false], ofItemAtPath: sandbox.notesURL.path)
        try fm.setAttributes([.immutable: false], ofItemAtPath: sandbox.libraryURL.path)

        let notesBefore = try Data(contentsOf: sandbox.notesURL)
        let vocabBefore = try Data(contentsOf: sandbox.vocabularyURL)
        let historyBefore = try Data(contentsOf: sandbox.historyURL)
        let libraryBefore = try Data(contentsOf: sandbox.libraryURL)

        stores.notes.upsertPageItem(
            PageItem(documentFingerprint: fp, pageIndex: 0, kind: .sticky,
                     frame: CGRect(x: 120, y: 520, width: 22, height: 22), text: "被拦下的便签", createdAt: today),
            displayName: "Lock.pdf", pageCount: 10, lastPath: "/tmp/Lock.pdf"
        )
        stores.vocab.record(term: "blockedterm", definition: "blocked", source: "dict",
                            context: makeWordContext(fingerprint: fp, sentence: "Blocked.", surface: "blockedterm", at: today))
        stores.vocab.flush()
        stores.vocab.drainWriter()
        stores.history.saveNow()
        stores.library.setDetails(title: "Blocked Book", authors: "", year: "2099", for: libID)
        stores.library.flush()

        #expect(try Data(contentsOf: sandbox.notesURL) == notesBefore)
        #expect(try Data(contentsOf: sandbox.vocabularyURL) == vocabBefore)
        #expect(!fm.fileExists(atPath: VocabularyJournal(beside: sandbox.vocabularyURL).url.path))
        #expect(try Data(contentsOf: sandbox.historyURL) == historyBefore)
        #expect(try Data(contentsOf: sandbox.libraryURL) == libraryBefore)

        // Restarting without resolving MUST preserve the write lock and alert on launch.
        let restarted = makeManager(in: sandbox, clock: clock)
        var launchNotices: [String] = []
        restarted.onErrorNotice = { launchNotices.append($0) }
        wire(restarted, notes: stores.notes, vocab: stores.vocab, history: stores.history, library: stores.library)
        restarted.recoverIncompleteRestoreIfNeeded()
        #expect(restarted.isWriteLocked)
        #expect(!launchNotices.isEmpty)

        // Resolving by restoring the pre-restore snapshot clears the write lock and restores normal writes.
        let preSnap = try #require(restarted.listSnapshots().first { $0.manifest.kind == .preRestore })
        clock.now = Self.makeDate(year: 2026, month: 12, day: 27, hour: 10, minute: 5)
        try BackupRestoreCoordinator.restore(
            snapshot: preSnap,
            manager: restarted,
            notes: stores.notes,
            vocabulary: stores.vocab,
            history: stores.history,
            library: stores.library,
            reader: nil,
            notesSidebar: nil
        )
        #expect(!restarted.isWriteLocked)
        stores.notes.upsertPageItem(
            PageItem(documentFingerprint: fp, pageIndex: 0, kind: .sticky,
                     frame: CGRect(x: 160, y: 480, width: 22, height: 22), text: "解除锁定后便签", createdAt: today),
            displayName: "Lock.pdf", pageCount: 10, lastPath: "/tmp/Lock.pdf"
        )
        let verifyNotes = NoteStore(storageURL: sandbox.notesURL)
        verifyNotes.load()
        #expect(verifyNotes.pageItems.contains { $0.text == "解除锁定后便签" })
    }

    private func visibleTextLabelsRespectingContainers(in view: NSView) -> [String] {
        guard !view.isHidden else { return [] }
        var result: [String] = []
        if let field = view as? NSTextField, !field.stringValue.isEmpty {
            result.append(field.stringValue)
        }
        for sub in view.subviews {
            result.append(contentsOf: visibleTextLabelsRespectingContainers(in: sub))
        }
        return result
    }
}

private struct TestHistoryPayload: Codable {
    let version: Int
    let records: [ReadingRecord]
}

private extension JSONEncoder {
    static var iso8601Pretty: JSONEncoder {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return enc
    }
}
