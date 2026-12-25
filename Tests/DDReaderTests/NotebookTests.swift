import AppKit
import PDFKit
import Testing
@testable import DDReader

/// Sticky notes and text boxes beside the notes: one list, one search, one click back to the page.
@MainActor
@Suite(.exclusive)
struct NotebookTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DD-notebook-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makePDF(pages: Int, to url: URL) throws {
        let doc = PDFDocument()
        for number in 0..<pages {
            let data = NSMutableData()
            var box = CGRect(x: 0, y: 0, width: 612, height: 792)
            let ctx = try #require(CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil))
            ctx.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            for line in 0..<6 {
                ("Page \(number + 1), line \(line + 1) of the sample." as NSString).draw(
                    at: CGPoint(x: 50, y: 710 - line * 36),
                    withAttributes: [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor.black])
            }
            NSGraphicsContext.restoreGraphicsState()
            ctx.endPDFPage()
            ctx.closePDF()
            doc.insert(try #require(PDFDocument(data: data as Data)?.page(at: 0)), at: number)
        }
        try #require(doc.write(to: url))
    }

    private struct Desk {
        let reader: Reader
        let window: ReadingWindow
        let store: NoteStore
        let workspace: ReadingWorkspace
        let fingerprint: String
        var sidebar: NotesSidebarView { workspace.notesSidebar }
    }

    private func openBook(_ dir: URL, pages: Int = 3) throws -> Desk {
        _ = NSApplication.shared
        let file = dir.appendingPathComponent("Book.pdf")
        try makePDF(pages: pages, to: file)
        let store = NoteStore(storageURL: dir.appendingPathComponent("notes.json"))
        let reader = Reader(notes: store)
        let window = ReadingWindow(contentRect: CGRect(x: 0, y: 0, width: 1100, height: 700),
                                   styleMask: .titled, backing: .buffered, defer: false)
        window.reader = reader
        NotificationCenter.default.removeObserver(window, name: NSApplication.didResignActiveNotification, object: nil)
        let workspace = ReadingWorkspace(reader: reader, dictionary: DictionarySession(service: TestDictionary([:]), speaker: Speaker()))
        window.contentView = workspace
        workspace.layoutSubtreeIfNeeded()
        try reader.open(file)
        return Desk(reader: reader, window: window, store: store, workspace: workspace,
                    fingerprint: try #require(reader.currentFingerprint))
    }

    private func item(_ text: String, _ fingerprint: String, page: Int = 0, kind: PageItemKind = .sticky,
                      x: CGFloat = 500, y: CGFloat = 400) -> PageItem {
        PageItem(documentFingerprint: fingerprint, pageIndex: page, kind: kind,
                 frame: CGRect(x: x, y: y, width: kind == .sticky ? 22 : 200, height: 22), text: text)
    }

    private func note(_ thought: String, _ fingerprint: String, page: Int = 0, x: CGFloat = 50, y: CGFloat = 400) -> ReadingNote {
        let source = SelectionSnapshot(
            pageIndex: page, printedPageLabel: nil, chapterTitle: nil, rawQuote: "quote", normalizedQuote: "quote",
            prefix: "", suffix: "", lineRects: [CodableRect(CGRect(x: x, y: y, width: 200, height: 12))], lineRanges: [],
            columnFractionX: 0.2, columnSide: nil)
        return ReadingNote(id: UUID(), documentFingerprint: fingerprint, documentTitle: "Book.pdf", pageCount: 3, source: source,
                           thought: thought, translation: nil, translationSource: nil, createdAt: Date(), updatedAt: Date())
    }

    private func words(_ entries: [NotebookEntry]) -> [String] {
        entries.map { entry in
            switch entry {
            case let .note(note): note.thought
            case let .item(item): item.text
            }
        }
    }

    /// Ends the current undo group, as the next event would in the app.
    private func nextEventTick() { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005)) }

    // MARK: One list

    @Test func everythingStandsInReadingOrder() {
        let entries: [NotebookEntry] = [
            .item(item("第二页的便签", "f", page: 1, y: 700)), .note(note("页尾", "f", y: 100)),
            .item(item("页中", "f", y: 400)), .note(note("页首", "f", y: 700))
        ]
        #expect(words(NoteOrdering.sortEntries(entries, pageLayouts: [:])) == ["页首", "页中", "页尾", "第二页的便签"])
        // On a page with two columns, all of the left one comes first.
        let columns = [0: PageColumnLayout(isTwoColumn: true, splitX: 306, pageWidth: 612)]
        let pair: [NotebookEntry] = [.item(item("右上", "f", x: 560, y: 700)), .note(note("左下", "f", y: 100))]
        #expect(words(NoteOrdering.sortEntries(pair, pageLayouts: columns)) == ["左下", "右上"])
        #expect(words(NoteOrdering.sortEntries(pair, pageLayouts: [:])) == ["右上", "左下"])
    }

    @Test func aStickyIsFoundByItsWordsItsKindAndItsPage() {
        let sticky = NotebookEntry.item(item("Residual 要记住", "f", page: 4))
        for query in ["residual", "要记住", "便签", "第 5 页", " 5 "] { #expect(sticky.matches(query), "\(query)") }
        for query in ["文本框", "第 4 页", "别的"] { #expect(!sticky.matches(query), "\(query)") }
        AppLanguage.$forNow.withValue(.english) { #expect(sticky.matches("sticky")) }
    }

    @Test func theSidebarListsStickiesAndTextBoxes() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let desk = try openBook(dir)
        var counted = 0
        desk.sidebar.onNotesCountChange = { counted = $0 }
        #expect(!desk.sidebar.exportButton.isEnabled)

        desk.store.upsertPageItem(item("看这里", desk.fingerprint))
        desk.store.upsertPageItem(item("Key idea", desk.fingerprint, page: 1, kind: .textBox, x: 60))
        desk.store.upsertPageItem(item("别的书", "other"))
        desk.store.upsertPageItem(item("  \n", desk.fingerprint))
        #expect(words(desk.sidebar.displayedEntries) == ["看这里", "Key idea"], "another book's and blank ones stay out")
        #expect(desk.sidebar.tableView.numberOfRows == 2)
        #expect(counted == 2)
        #expect(desk.sidebar.exportButton.isEnabled, "stickies alone can be exported")
        #expect(desk.sidebar.emptyLabel.isHidden)

        desk.sidebar.setSearchQuery("文本框")
        #expect(words(desk.sidebar.displayedEntries) == ["Key idea"])
        #expect(counted == 2, "a search does not change how many there are")
        desk.sidebar.setSearchQuery("")

        // One still being written is not in the list until it is saved.
        let new = try #require(desk.reader.beginNewPageItem(.sticky, pageIndex: 0, at: CGPoint(x: 300, y: 600)))
        #expect(desk.sidebar.displayedEntries.count == 2)
        desk.reader.commitPageItemText(id: new.id, text: "刚写的", undoManager: nil)
        #expect(words(desk.sidebar.displayedEntries) == ["刚写的", "看这里", "Key idea"])
    }

    @Test func aRowShowsAllItNeedsAtEveryWidth() throws {
        let short = item("短", "f")
        let long = item(String(repeating: "很长的便签内容", count: 40), "f", kind: .textBox)
        for width in [260, 340, 500] as [CGFloat] {
            let small = PageItemRowView.height(for: short, width: width)
            let tall = PageItemRowView.height(for: long, width: width)
            #expect(small < tall)
            #expect(tall < 140, "a long one is cut, not spread over the list")
            let row = PageItemRowView()
            row.frame = CGRect(x: 0, y: 0, width: width, height: tall)
            row.configure(long, width: width, canEdit: true)
            row.layoutSubtreeIfNeeded()
            #expect(row.textLabel.frame.height >= tall - 50)
            #expect(row.metaLabel.stringValue == "第 1 页 · 文本框")
        }
    }

    // MARK: Back to the page

    @Test func aClickOnARowGoesToItsPlace() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let desk = try openBook(dir)
        let far = item("在第三页", desk.fingerprint, page: 2)
        desk.store.upsertPageItem(far)
        #expect(desk.reader.pageNumber == 1)
        desk.sidebar.open(row: 0)
        #expect(desk.reader.pageNumber == 3)
        let shown = desk.reader.view.emphasisOverlay as? NoteEmphasisOverlay
        #expect(shown?.regions.first?.pageIndex == 2)
        #expect(desk.reader.view.canGoBack, "and back to where the reader was")
        desk.sidebar.open(row: 7)
        #expect(!desk.reader.jumpToPageItem(id: UUID()))
    }

    @Test func aStickyIsEditedOnThePageAndDeletedWithAWayBack() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let desk = try openBook(dir)
        let sticky = item("旧的", desk.fingerprint, page: 1)
        desk.store.upsertPageItem(sticky)
        desk.sidebar.edit(itemID: sticky.id)
        #expect(desk.reader.pageNumber == 2)
        let editor = try #require(desk.reader.pageItemEditor)
        #expect(editor.itemID == sticky.id)
        editor.textView.string = "新的"
        editor.finish()
        #expect(words(desk.sidebar.displayedEntries) == ["新的"])

        nextEventTick()
        desk.sidebar.delete(itemID: sticky.id)
        #expect(desk.sidebar.displayedEntries.isEmpty)
        nextEventTick()
        desk.window.undoManager?.undo()
        #expect(words(desk.sidebar.displayedEntries) == ["新的"])
    }

    @Test func stickiesOfABookThatIsNotOpenCanBeReadAndDeleted() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let desk = try openBook(dir)
        let sticky = item("那本书里的", "gone", page: 1)
        desk.store.upsertPageItem(sticky, displayName: "Gone.pdf", pageCount: 9, lastPath: "/nowhere/Gone.pdf")
        desk.workspace.showNotesOffline(fingerprint: "gone")
        #expect(words(desk.sidebar.displayedEntries) == ["那本书里的"])
        // A click must not turn the page of the book that happens to be open.
        desk.sidebar.open(row: 0)
        desk.sidebar.edit(itemID: sticky.id)
        #expect(desk.reader.pageNumber == 1)
        #expect(desk.reader.pageItemEditor == nil)

        desk.sidebar.delete(itemID: sticky.id)
        #expect(desk.sidebar.displayedEntries.isEmpty)
        nextEventTick()
        desk.window.undoManager?.undo()
        #expect(words(desk.sidebar.displayedEntries) == ["那本书里的"])
        #expect(desk.store.documents["gone"]?.displayName == "Gone.pdf", "undo does not give it the open book's name")
        #expect(desk.store.documents["gone"]?.pageCount == 9)
    }

    // MARK: The library

    @Test func aBookWithOnlyStickiesCountsAsNoted() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = NoteStore(storageURL: dir.appendingPathComponent("notes.json"))
        store.upsertPageItem(item("attention 的直觉", "f"), displayName: "Paper.pdf", pageCount: 3, lastPath: "/p/Paper.pdf")
        store.upsertPageItem(item(" ", "blank"), displayName: "Blank.pdf", pageCount: 3, lastPath: "/p/Blank.pdf")
        let noted = store.notedDocuments()
        #expect(noted.map(\.displayName) == ["Paper.pdf"])
        #expect(noted.first?.noteCount == 1)

        let library = LibraryStore(storageURL: dir.appendingPathComponent("library.json"),
                                   coverDirectory: dir.appendingPathComponent("covers"))
        library.takeOver(documents: noted)
        let entry = try #require(library.entries(notes: store).first)
        #expect(entry.noteCount == 1)
        #expect(entry.noteText.contains("attention 的直觉"))
    }
}
