import AppKit
import PDFKit
import Testing
@testable import DDReader

/// Opening a file that is read through first, with the reader, the history and the notes in place.
@MainActor
@Suite(.exclusive) struct OpeningTests {
    private func makePDF(_ title: String, pages: Int, in dir: URL) throws -> URL {
        var box = CGRect(x: 0, y: 0, width: 400, height: 500)
        let url = dir.appendingPathComponent(title + ".pdf")
        let context = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
        for page in 1...pages {
            context.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            ("\(title) page \(page)" as NSString).draw(at: CGPoint(x: 60, y: 420), withAttributes: [.font: NSFont.systemFont(ofSize: 16)])
            NSGraphicsContext.restoreGraphicsState()
            context.endPDFPage()
        }
        context.closePDF()
        return url
    }

    private struct Desk {
        let dir: URL
        let reader: Reader
        let window: ReadingWindow
        let history: ReadingHistory
        let notes: NoteStore
    }

    private func desk(in dir: URL) -> Desk {
        _ = NSApplication.shared
        let history = ReadingHistory(storageURL: dir.appendingPathComponent("history.json"))
        history.load()
        let notes = NoteStore(storageURL: dir.appendingPathComponent("notes.json"))
        notes.load()
        let reader = Reader(history: history, notes: notes)
        let window = ReadingWindow(contentRect: CGRect(x: 0, y: 0, width: 700, height: 500), styleMask: .titled,
                                   backing: .buffered, defer: false)
        window.reader = reader
        window.contentView = ReadingWorkspace(reader: reader, dictionary: DictionarySession(service: TestDictionary([:]), speaker: Speaker()))
        window.contentView?.layoutSubtreeIfNeeded()
        return Desk(dir: dir, reader: reader, window: window, history: history, notes: notes)
    }

    private func folder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("DD-opening-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func whatHappensWhileTheNextBookIsReadStaysWithTheOpenOne() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = try makePDF("First", pages: 6, in: dir), second = try makePDF("Second", pages: 3, in: dir)
        let desk = desk(in: dir), reader = desk.reader
        try reader.open(first)
        let firstPrint = try ReadingHistory.fingerprint(of: first), secondPrint = try ReadingHistory.fingerprint(of: second)

        let opening = BookOpening(fingerprints: reader.fingerprints)
        var opened = false
        opening.prepare(second) {
            opened = (try? reader.open(second)) != nil
        }
        // The second book is on its way. The reader goes on in the first.
        #expect(!opened && reader.currentFingerprint == firstPrint)
        reader.jump("4")
        let item = try #require(reader.beginNewPageItem(.sticky, pageIndex: 3, at: CGPoint(x: 200, y: 200)))
        let editor = try #require(reader.pageItemEditor)
        editor.textView.string = "写在第一本里"
        try await waitUntil { opened }

        #expect(opened && reader.currentFingerprint == secondPrint)
        let saved = try #require(desk.notes.pageItems(for: firstPrint).first)
        #expect(saved.id == item.id && saved.text == "写在第一本里", "saved before the book changed")
        #expect(desk.notes.pageItems(for: secondPrint).isEmpty)
        let firstPlace = try #require(desk.history.records.first(where: { $0.fingerprint == firstPrint }))
        let secondPlace = try #require(desk.history.records.first(where: { $0.fingerprint == secondPrint }))
        #expect(firstPlace.location.pageIndex == 3 && secondPlace.location.pageIndex == 0)
    }

    @Test func closingTheWindowKeepsTheOpenBookAsItWas() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = try makePDF("First", pages: 6, in: dir), second = try makePDF("Second", pages: 3, in: dir)
        let desk = desk(in: dir), reader = desk.reader
        try reader.open(first)
        let firstPrint = try #require(reader.currentFingerprint)
        reader.jump("5")
        let opening = BookOpening(fingerprints: reader.fingerprints)
        opening.prepare(second) { _ = try? reader.open(second) }
        // As the app does when its window closes.
        opening.cancel()
        desk.history.flushCurrent()
        try await Task.sleep(for: .milliseconds(200))
        #expect(reader.currentFingerprint == firstPrint)
        let records = desk.history.records
        #expect(records.map(\.fingerprint) == [firstPrint] && records.map(\.location.pageIndex) == [4])
    }

    /// What earlier versions saved is found again under the fingerprint worked out ahead.
    @Test func savedPlacesAndNotesStillBelongToTheFile() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try makePDF("Book", pages: 6, in: dir)
        let before = desk(in: dir)
        try before.reader.open(file)
        before.reader.jump("5")
        let fingerprint = try ReadingHistory.fingerprint(of: file)
        let item = PageItem(documentFingerprint: fingerprint, pageIndex: 1, kind: .sticky,
                            frame: CGRect(x: 60, y: 60, width: 22, height: 22), text: "旧便签")
        before.notes.upsertPageItem(item, displayName: "Book.pdf", pageCount: 6, lastPath: file.path)
        before.history.flushCurrent()
        before.notes.saveNow()

        let after = desk(in: dir)
        let opening = BookOpening(fingerprints: after.reader.fingerprints)
        var outcome: ResumeOutcome?
        opening.prepare(file) { outcome = try? after.reader.open(file) }
        try await waitUntil { outcome != nil }
        #expect(outcome == .restored && after.reader.pageNumber == 5)
        #expect(after.reader.visiblePageItems.map(\.id) == [item.id])
        #expect(after.history.records.count == 1)
    }

    /// The file is replaced after it was read ahead: what counts is what is there when it opens.
    @Test func aFileReplacedInBetweenIsRecordedAsItself() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try makePDF("Book", pages: 2, in: dir), newer = try makePDF("Newer", pages: 4, in: dir)
        let reader = desk(in: dir).reader
        let old = try reader.fingerprints.fingerprint(of: file)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: newer, to: file)
        try reader.open(file)
        let now = try ReadingHistory.fingerprint(of: file)
        #expect(now != old && reader.currentFingerprint == now)
    }
}
