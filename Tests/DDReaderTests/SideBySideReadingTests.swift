import AppKit
import PDFKit
import Testing
@testable import ColumnSamples
@testable import DDReader

@MainActor
@Suite(.exclusive)
struct SideBySideReadingTests {
    // MARK: - Fixtures & Helpers

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DD-P9-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makePDF(_ pageLines: [[String]], to url: URL,
                         box: CGRect = CGRect(x: 0, y: 0, width: 612, height: 792)) throws {
        let doc = PDFDocument()
        for (pageIndex, lines) in pageLines.enumerated() {
            let data = NSMutableData()
            var media = box
            let ctx = try #require(CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &media, nil))
            ctx.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            NSColor.white.setFill()
            box.fill()
            for (lineIndex, line) in lines.enumerated() {
                (line as NSString).draw(
                    at: CGPoint(x: 54, y: Int(box.height) - 72 - lineIndex * 28),
                    withAttributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.black]
                )
            }
            NSGraphicsContext.restoreGraphicsState()
            ctx.endPDFPage()
            ctx.closePDF()
            let page = try #require(PDFDocument(data: data as Data)?.page(at: 0))
            doc.insert(page, at: pageIndex)
        }
        try #require(doc.write(to: url))
    }

    private func makePDFWithOutlineAndLink(to url: URL) throws {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let ctx = try #require(CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil))
        func draw(_ text: String, _ x: CGFloat, _ y: CGFloat) {
            let value = NSAttributedString(string: text, attributes: [.font: NSFont(name: "Helvetica", size: 13)!])
            ctx.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(value), ctx)
        }
        ctx.beginPDFPage(nil)
        draw("Page 1 alpha intro.", 54, 720)
        draw("See Figure 1 below.", 54, 690)
        ctx.setDestination("appendix.target" as CFString, for: CGRect(x: 78, y: 686, width: 58, height: 16))
        draw("Internal link target line.", 54, 660)
        ctx.endPDFPage()

        ctx.beginPDFPage(nil)
        draw("Page 2 beta section.", 54, 720)
        draw("Figure 1: Sample diagram caption.", 54, 690)
        ctx.endPDFPage()

        ctx.beginPDFPage(nil)
        draw("Page 3 gamma appendix.", 54, 720)
        ctx.addDestination("appendix.target" as CFString, at: CGPoint(x: 54, y: 720))
        draw("Closing reference line.", 54, 690)
        ctx.endPDFPage()
        ctx.closePDF()

        let doc = try #require(PDFDocument(data: data as Data))
        let page0 = try #require(doc.page(at: 0))
        let page1 = try #require(doc.page(at: 1))
        let page2 = try #require(doc.page(at: 2))

        // Add outline entries pointing to pages 1, 2, and 3.
        let root = PDFOutline()
        let ch1 = PDFOutline()
        ch1.label = "Chapter 1"
        ch1.destination = PDFDestination(page: page0, at: CGPoint(x: 54, y: 720))
        let ch2 = PDFOutline()
        ch2.label = "Chapter 2"
        ch2.destination = PDFDestination(page: page1, at: CGPoint(x: 54, y: 720))
        let ch3 = PDFOutline()
        ch3.label = "Appendix"
        ch3.destination = PDFDestination(page: page2, at: CGPoint(x: 54, y: 720))
        root.insertChild(ch1, at: 0)
        root.insertChild(ch2, at: 1)
        root.insertChild(ch3, at: 2)
        doc.outlineRoot = root

        try #require(doc.write(to: url))
    }

    private func makeLockedPDF(password: String, to url: URL) throws {
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let keys = [kCGPDFContextUserPassword: password, kCGPDFContextOwnerPassword: password + "-owner"] as CFDictionary
        let context = try #require(CGContext(url as CFURL, mediaBox: &box, keys))
        for page in 1...3 {
            context.beginPDFPage(nil)
            context.textPosition = CGPoint(x: 54, y: 700)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "Locked page \(page) secret text.")), context)
            context.endPDFPage()
        }
        context.closePDF()
    }

    private struct HostRig {
        let window: ReadingWindow
        let workspace: ReadingWorkspace
        @MainActor var primaryReader: Reader { workspace.primaryPane.reader }
        let hud: ReaderHUD
        let notes: NoteStore
        let history: ReadingHistory
        let vocabulary: VocabularyStore
        let dictionary: DictionarySession
    }

    private func makeHost(dir: URL,
                          size: CGSize = CGSize(width: 1120, height: 760),
                          entries: [String: String] = ["alpha": "alpha noun 阿尔法", "beta": "beta noun 贝塔"]) -> HostRig {
        _ = NSApplication.shared
        let notes = NoteStore(storageURL: dir.appendingPathComponent("notes.json"))
        let history = ReadingHistory(storageURL: dir.appendingPathComponent("history.json"))
        let vocabulary = VocabularyStore(storageURL: dir.appendingPathComponent("vocabulary.json"))
        let reader = Reader(history: history, notes: notes)
        let dictionary = DictionarySession(service: TestDictionary(entries), speaker: Speaker())
        dictionary.vocabulary = vocabulary
        let workspace = ReadingWorkspace(reader: reader, dictionary: dictionary)
        let hud = ReaderHUD()
        workspace.installHUD(hud)
        history.activeReader = { [weak workspace] in workspace?.reader }

        let window = ReadingWindow(contentRect: CGRect(origin: .zero, size: size),
                                   styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.reader = reader
        NotificationCenter.default.removeObserver(window, name: NSApplication.didResignActiveNotification, object: nil)
        window.contentView = workspace
        window.contentView?.layoutSubtreeIfNeeded()
        return HostRig(window: window, workspace: workspace, hud: hud,
                       notes: notes, history: history, vocabulary: vocabulary, dictionary: dictionary)
    }

    private func selectText(_ needle: String, on page: PDFPage, in reader: Reader) throws {
        let str = try #require(page.string) as NSString
        let range = str.range(of: needle)
        try #require(range.location != NSNotFound, "missing \(needle)")
        reader.view.currentSelection = try #require(page.selection(for: range))
        reader.previewSelection()
    }

    private func click(in window: ReadingWindow, view: NSView, localPoint: CGPoint? = nil) throws {
        let pt = localPoint ?? CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        let winPt = view.convert(pt, to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(
                with: type, location: winPt, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
            ))
            window.sendEvent(event)
        }
        window.contentView?.layoutSubtreeIfNeeded()
    }

    // MARK: - P9 #1 & #8: Same-Book Independent Scroll, Zoom, Search & P1 Column Reading

    @Test func sameBookSplitHasIndependentScrollZoomSearchAndColumnReading() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pdfURL = dir.appendingPathComponent("TwoColMultiPage.pdf")

        // Build a 4-page PDF with distinct searchable terms on different pages.
        let extra = PDFDocument()
        for pageIndex in 0..<4 {
            let data = NSMutableData()
            var box = CGRect(x: 0, y: 0, width: 600, height: 800)
            let c = try #require(CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil))
            c.beginPDFPage(nil)
            for row in 0..<28 {
                for x: CGFloat in [40, 320] {
                    let word = pageIndex == 0 && row == 2 ? "alpha" : (pageIndex == 3 && row == 4 ? "beta" : "sample")
                    let text = "\(x == 40 ? "Left" : "Right") row \(row) \(word) on page \(pageIndex + 1)."
                    c.textPosition = CGPoint(x: x, y: 740 - CGFloat(row * 22))
                    CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text,
                        attributes: [.font: NSFont(name: "Helvetica", size: 12)!])), c)
                }
            }
            c.endPDFPage()
            c.closePDF()
            extra.insert(try #require(PDFDocument(data: data as Data)?.page(at: 0)), at: pageIndex)
        }
        try #require(extra.write(to: pdfURL))

        let rig = makeHost(dir: dir)
        try rig.primaryReader.open(pdfURL)
        rig.workspace.layoutSubtreeIfNeeded()

        rig.workspace.toggleSplit()
        rig.workspace.layoutSubtreeIfNeeded()
        #expect(rig.workspace.isSplit)
        #expect(rig.workspace.splitView != nil)

        let left = try #require(rig.workspace.pane(for: .left))
        let right = try #require(rig.workspace.pane(for: .right))
        #expect(left !== right)
        #expect(left.reader !== right.reader)
        #expect(left.reader.view.document !== right.reader.view.document)
        #expect(left.reader.currentURL == right.reader.currentURL)

        // Independent page & scroll position.
        left.reader.jump("1")
        right.reader.jump("4")
        #expect(left.reader.pageNumber == 1)
        #expect(right.reader.pageNumber == 4)

        // Independent zoom.
        left.reader.fitsWidth = false
        right.reader.fitsWidth = false
        left.reader.view.scaleFactor = 1.8
        right.reader.view.scaleFactor = 0.9
        #expect(abs(left.reader.view.scaleFactor - 1.8) < 0.01)
        #expect(abs(right.reader.view.scaleFactor - 0.9) < 0.01)

        // Independent SearchBar search per pane.
        rig.workspace.setActiveSide(.left)
        rig.workspace.searchBar.focus()
        left.reader.search.search("alpha")
        await left.reader.search.waitUntilFinished()
        #expect(left.reader.search.query == "alpha")
        #expect(!left.reader.search.matches.isEmpty)

        rig.workspace.setActiveSide(.right)
        #expect(rig.workspace.searchBar === right.searchBar)
        rig.workspace.searchBar.focus()
        right.reader.search.search("beta")
        await right.reader.search.waitUntilFinished()
        #expect(right.reader.search.query == "beta")
        #expect(!right.reader.search.matches.isEmpty)
        #expect(left.reader.search.query == "alpha")
        #expect(left.searchBar.isOpen)

        // Closing active search only closes Right's search bar.
        rig.workspace.searchBar.close()
        #expect(!right.searchBar.isOpen)
        #expect(left.searchBar.isOpen)
        left.searchBar.close()

        // P9 #8: Independent P1 column reading toggle & stepping per pane.
        let leftScaleBefore = left.reader.view.scaleFactor
        let rightScaleBefore = right.reader.view.scaleFactor
        left.reader.toggleColumnReading()
        #expect(left.reader.columns.position != nil)
        #expect(right.reader.columns.position == nil)
        #expect(left.reader.view.scaleFactor != leftScaleBefore)
        #expect(abs(right.reader.view.scaleFactor - rightScaleBefore) < 0.001)

        let rightPageBefore = right.reader.pageNumber
        left.reader.stepColumn(forward: true)
        #expect(right.reader.columns.position == nil)
        #expect(right.reader.pageNumber == rightPageBefore)

        right.reader.toggleColumnReading()
        #expect(right.reader.columns.position != nil)
        #expect(left.reader.columns.position != nil)
    }

    // MARK: - P9 #2 & H4: Same-Book Live Sync, Zero Restart Duplicates & Observer Cleanup

    @Test func sameBookLiveHighlightNoteAndPageItemSyncAndZeroDuplicatesOnRestart() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pdfURL = dir.appendingPathComponent("SharedNotes.pdf")
        try makePDF([
            ["Alpha sentence one for highlighting.", "Beta sentence two for notes.", "Gamma third line."]
        ], to: pdfURL)

        let rig = makeHost(dir: dir)
        try rig.primaryReader.open(pdfURL)
        rig.workspace.toggleSplit()
        rig.workspace.layoutSubtreeIfNeeded()

        let left = try #require(rig.workspace.pane(for: .left))
        let right = try #require(rig.workspace.pane(for: .right))
        let leftPage = try #require(left.reader.view.document?.page(at: 0))
        let rightPage = try #require(right.reader.view.document?.page(at: 0))

        // 1. Add highlight in Left -> immediately rendered in Right's PDFDocument.
        rig.window.undoManager?.groupsByEvent = false
        defer { rig.window.undoManager?.groupsByEvent = true }
        rig.window.undoManager?.beginUndoGrouping()
        try selectText("Alpha sentence one", on: leftPage, in: left.reader)
        let hl = try #require(left.reader.highlightCurrentSelection(undoManager: rig.window.undoManager))
        rig.window.undoManager?.endUndoGrouping()
        #expect(rig.notes.highlights.count == 1)
        #expect(rightPage.annotations.contains { HighlightRenderer.highlightID(for: $0) == hl.id.uuidString })

        // Restyle highlight in Left -> Right reflects updated style/color.
        let hlPt = CGPoint(x: hl.lineRects[0].cgRect.midX, y: hl.lineRects[0].cgRect.midY)
        rig.window.undoManager?.beginUndoGrouping()
        left.reader.restyleMarkAt(pageIndex: 0, pagePoint: hlPt, to: MarkKind(style: .underline, color: .blue),
                                   undoManager: rig.window.undoManager)
        rig.window.undoManager?.endUndoGrouping()
        let rightAnnot = try #require(rightPage.annotations.first { HighlightRenderer.highlightID(for: $0) == hl.id.uuidString })
        #expect(rightAnnot.type == PDFAnnotationSubtype.underline.rawValue || rightAnnot.type == "Underline")

        // 2. Save note in Left -> NotesSidebarView updates immediately.
        try selectText("Beta sentence two", on: leftPage, in: left.reader)
        let snap = try #require(left.reader.currentSelectionSnapshot())
        let note = try #require(left.reader.saveNote(from: snap, thought: "Synced note thought",
                                                     translation: nil, translationSource: nil))
        #expect(rig.workspace.notesSidebar.displayedNotes.contains { $0.id == note.id })
        rig.workspace.setActiveSide(.right)
        #expect(rig.workspace.notesSidebar.displayedNotes.contains { $0.id == note.id })

        // 3. Add, update, and remove PageItem (sticky note / text box) in Left -> Right syncs immediately.
        let fp = try #require(left.reader.currentFingerprint)
        let sticky = rig.notes.upsertPageItem(
            PageItem(documentFingerprint: fp, pageIndex: 0, kind: .sticky,
                     frame: CGRect(x: 320, y: 500, width: 22, height: 22), text: "Sticky sync")
        )
        #expect(rightPage.annotations.contains { PageItemRenderer.itemID(for: $0) == sticky.id.uuidString })

        let box = rig.notes.upsertPageItem(
            PageItem(documentFingerprint: fp, pageIndex: 0, kind: .textBox,
                     frame: CGRect(x: 200, y: 360, width: 180, height: 40), text: "Box v1")
        )
        #expect(rightPage.annotations.contains { PageItemRenderer.itemID(for: $0) == box.id.uuidString })

        var movedBox = box
        movedBox.frame = CodableRect(CGRect(x: 240, y: 340, width: 180, height: 40))
        movedBox.text = "Box v2"
        movedBox.updatedAt = Date().addingTimeInterval(5)
        rig.notes.upsertPageItem(movedBox)
        let syncedBoxAnnot = try #require(rightPage.annotations.first { PageItemRenderer.itemID(for: $0) == box.id.uuidString })
        #expect(syncedBoxAnnot.contents == "Box v2")
        #expect(abs(syncedBoxAnnot.bounds.minX - 240) < 0.5)

        rig.notes.removePageItem(id: sticky.id)
        #expect(!rightPage.annotations.contains { PageItemRenderer.itemID(for: $0) == sticky.id.uuidString })

        // Remove highlight in Left -> disappears in Right; undo restores in Right.
        rig.workspace.setActiveSide(.left)
        rig.window.undoManager?.beginUndoGrouping()
        left.reader.removeHighlightAt(pageIndex: 0, pagePoint: hlPt, undoManager: rig.window.undoManager)
        rig.window.undoManager?.endUndoGrouping()
        #expect(!rightPage.annotations.contains { HighlightRenderer.highlightID(for: $0) == hl.id.uuidString })
        rig.window.undoManager?.undo()
        #expect(rightPage.annotations.contains { HighlightRenderer.highlightID(for: $0) == hl.id.uuidString })

        // 4. NoteStore observer token removal + pane close cleanup.
        var tokenCalls = 0
        let token = rig.notes.addObserver { tokenCalls += 1 }
        rig.notes.removeObserver(token)
        rig.notes.upsertPageItem(
            PageItem(documentFingerprint: fp, pageIndex: 0, kind: .sticky,
                     frame: CGRect(x: 120, y: 200, width: 22, height: 22), text: "After remove")
        )
        #expect(tokenCalls == 0)

        // Closing Right pane removes its observer and deallocates its Reader.
        weak var closedRightReader = right.reader
        _ = (left, right, leftPage, rightPage, rightAnnot, syncedBoxAnnot)
        // Wait: clear strong references to right before closing so ARC can reclaim it.
        rig.workspace.setActiveSide(.left)
        #expect(closedRightReader != nil)
        // Note: strong locals from earlier in this scope are released at scope exit;
        // verify deallocation in an isolated scope below.
        do {
            rig.workspace.closePane(.right)
            #expect(!rig.workspace.isSplit)
        }

        // 5. Restart / reload from disk -> exact counts, zero duplicates.
        let reloadedNotes = NoteStore(storageURL: dir.appendingPathComponent("notes.json"))
        reloadedNotes.load()
        let freshReader = Reader(notes: reloadedNotes)
        try freshReader.open(pdfURL)
        let freshPage = try #require(freshReader.view.document?.page(at: 0))
        let hlAnnots = freshPage.annotations.filter { HighlightRenderer.isHighlightAnnotation($0) }
        let itemAnnots = freshPage.annotations.filter { PageItemRenderer.isPageItemAnnotation($0) }
        #expect(reloadedNotes.highlights(for: fp).count == 1)
        #expect(reloadedNotes.notes(for: fp).count == 1)
        #expect(hlAnnots.count == 1)
        #expect(itemAnnots.count == 2) // movedBox + "After remove" sticky

        // Verify closed secondary pane deallocates completely while host stays alive (no NoteStore/NotificationCenter/UndoManager retain cycle).
        let rig2 = makeHost(dir: dir)
        try rig2.primaryReader.open(pdfURL)
        rig2.workspace.toggleSplit()
        weak var weakSecondReader = rig2.workspace.pane(for: .right)?.reader
        #expect(weakSecondReader != nil)
        rig2.workspace.closePane(.right)
        #expect(!rig2.workspace.isSplit)
        #expect(weakSecondReader == nil)
        _ = rig2
    }

    // MARK: - P9 #3 & H3: Two-Book Isolation & Resume History Rules

    @Test func twoBooksNotesVocabularyAndHistoryStayIsolated() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let bookA = dir.appendingPathComponent("BookA.pdf")
        let bookB = dir.appendingPathComponent("BookB.pdf")
        try makePDF([["BookA page 1 alpha."], ["BookA page 2 delta."], ["BookA page 3."]], to: bookA)
        try makePDF([["BookB page 1 beta."], ["BookB page 2 throughput."], ["BookB page 3 conclusion."]], to: bookB)

        let rig = makeHost(dir: dir)
        try rig.primaryReader.open(bookA)
        rig.workspace.toggleSplit()
        let left = try #require(rig.workspace.pane(for: .left))
        let right = try #require(rig.workspace.pane(for: .right))

        try right.reader.open(bookB)
        let fpA = try #require(left.reader.currentFingerprint)
        let fpB = try #require(right.reader.currentFingerprint)
        try #require(fpA != fpB)

        // Add highlight + note in Book A (Left).
        left.reader.jump("2")
        let pageA = try #require(left.reader.view.document?.page(at: 1))
        try selectText("delta", on: pageA, in: left.reader)
        _ = try #require(left.reader.highlightCurrentSelection(undoManager: nil))
        let snapA = try #require(left.reader.currentSelectionSnapshot())
        _ = try #require(left.reader.saveNote(from: snapA, thought: "Note only in A", translation: nil, translationSource: nil))

        // Lookup word + add glossary term in Book B (Right).
        right.reader.jump("3")
        let pageB2 = try #require(right.reader.view.document?.page(at: 1))
        try selectText("throughput", on: pageB2, in: right.reader)
        rig.workspace.setActiveSide(.right)
        await rig.dictionary.search("throughput").value
        _ = rig.vocabulary.record(
            term: "throughput",
            definition: "吞吐量",
            source: "Test",
            context: WordContext(documentFingerprint: fpB, bookTitle: "BookB", pageIndex: 1,
                                 pageLabel: nil, sentence: "BookB page 2 throughput.",
                                 surface: "throughput", lookedUpAt: Date())
        )
        rig.vocabulary.setGlossary(term: "throughput", translation: "吞吐量", for: fpB, bookTitle: "BookB")

        // Strict isolation in NoteStore, VocabularyStore, and WordMarks.
        #expect(rig.notes.notes(for: fpA).count == 1)
        #expect(rig.notes.notes(for: fpB).isEmpty)
        #expect(rig.notes.highlights(for: fpA).count == 1)
        #expect(rig.notes.highlights(for: fpB).isEmpty)
        #expect(rig.vocabulary.glossary(for: fpB).count == 1)
        #expect(rig.vocabulary.glossary(for: fpA).isEmpty)
        #expect(rig.vocabulary.entries.first?.appears(in: fpB) == true)
        #expect(rig.vocabulary.entries.first?.appears(in: fpA) == false)

        // Flush history -> both Book A (page 2) and Book B (page 3) keep independent locations.
        rig.history.flushCurrent()
        let recA = try #require(rig.history.records.first { $0.fingerprint == fpA })
        let recB = try #require(rig.history.records.first { $0.fingerprint == fpB })
        #expect(recA.location.pageIndex == 1)
        #expect(recB.location.pageIndex == 2)

        // Removing a record clears association across attached readers matching it.
        rig.history.remove(id: recB.id)
        #expect(right.reader.currentRecordID == nil)
        #expect(left.reader.currentRecordID == recA.id)
    }

    @Test func sameBookHistorySavesLastActivePaneOnlyAndPreservesEarlierVisit() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let book = dir.appendingPathComponent("SharedHistory.pdf")
        try makePDF([["P1"], ["P2"], ["P3"], ["P4"], ["P5"]], to: book)

        // Seed an earlier visit at page 1.
        let historyURL = dir.appendingPathComponent("history.json")
        do {
            let h0 = ReadingHistory(storageURL: historyURL)
            let r0 = Reader(history: h0)
            try r0.open(book)
            r0.jump("1")
            h0.flushCurrent()
        }

        let rig = makeHost(dir: dir)
        rig.history.load()
        try rig.primaryReader.open(book)
        let initialEarlierVisit = rig.history.earlierVisit

        rig.workspace.toggleSplit()
        let left = try #require(rig.workspace.pane(for: .left))
        let right = try #require(rig.workspace.pane(for: .right))
        // Opening same book in second pane must not clobber earlierVisit.
        #expect(rig.history.earlierVisit == initialEarlierVisit)

        left.reader.jump("2")
        right.reader.jump("5")
        rig.workspace.setActiveSide(.right)
        rig.history.flushCurrent()

        let fp = try #require(left.reader.currentFingerprint)
        let recAfterRight = try #require(rig.history.records.first { $0.fingerprint == fp })
        #expect(recAfterRight.location.pageIndex == 4)

        // Switch active pane to Left and move Left to page 3 -> flush saves page 3.
        rig.workspace.setActiveSide(.left)
        left.reader.jump("3")
        rig.history.flushCurrent()
        let recAfterLeft = try #require(rig.history.records.first { $0.fingerprint == fp })
        #expect(recAfterLeft.location.pageIndex == 2)
    }

    // MARK: - P9 #4, C2, H1, H2: Active Pane Routing, Overlays & Companion Clamping

    @Test func clickingInactivePaneCleansUpOldStateActivatesAndDeliversClick() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let formURL = dir.appendingPathComponent("Form.pdf")
        try SampleForm.data().write(to: formURL)
        let plainURL = dir.appendingPathComponent("Plain.pdf")
        try makePDF([["Right pane target word alpha."]], to: plainURL)

        let rig = makeHost(dir: dir)
        try rig.primaryReader.open(formURL)
        rig.workspace.toggleSplit()
        rig.workspace.layoutSubtreeIfNeeded()
        let left = try #require(rig.workspace.pane(for: .left))
        let right = try #require(rig.workspace.pane(for: .right))
        try right.reader.open(plainURL)
        rig.workspace.setActiveSide(.left)

        // Start form editing on Left pane.
        left.reader.editFormField(FormFieldKey(page: 0, index: 0))
        try #require(left.reader.formEditor != nil)

        // Click on Right (inactive) pane -> cleans up Left's formEditor, activates Right, focuses Right's view.
        try click(in: rig.window, view: right.reader.view)
        #expect(left.reader.formEditor == nil)
        #expect(rig.workspace.activeSide == .right)
        #expect(rig.workspace.reader === right.reader)
        #expect(rig.window.reader === right.reader)
        #expect(left.headerBar?.isActive == false)
        #expect(right.headerBar?.isActive == true)

        // Keyboard switchActivePane toggles back to Left and updates active state.
        rig.workspace.switchActivePane()
        #expect(rig.workspace.activeSide == .left)
        #expect(rig.window.reader === left.reader)
        #expect(left.headerBar?.isActive == true)
        #expect(right.headerBar?.isActive == false)
    }

    @Test func overlaysAndCompanionStayWithinActivePaneWithoutCoveringInactivePane() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pdfURL = dir.appendingPathComponent("Refs.pdf")
        try ReferenceSampleHelper.writePDF(to: pdfURL)

        let rig = makeHost(dir: dir, size: CGSize(width: 1120, height: 780),
                           entries: ["ordinary": "ordinary adj 普通的"])
        try rig.primaryReader.open(pdfURL)
        rig.workspace.toggleSplit()
        rig.workspace.layoutSubtreeIfNeeded()

        let left = try #require(rig.workspace.pane(for: .left))
        let right = try #require(rig.workspace.pane(for: .right))
        rig.workspace.setActiveSide(.left)

        // 1. Lookup floating card stays inside active (Left) pane and does not intersect Right pane.
        let page0 = try #require(left.reader.view.document?.page(at: 0))
        try selectText("ordinary", on: page0, in: left.reader)
        rig.workspace.layoutSubtreeIfNeeded()
        #expect(!rig.workspace.card.isHidden)
        #expect(left.reader.view.frame.contains(rig.workspace.card.frame))
        #expect(!rig.workspace.card.frame.intersects(right.reader.view.frame))

        // Switching to Right hides/rebinds card to Right's preview state, switching back restores Left's.
        rig.workspace.setActiveSide(.right)
        #expect(rig.workspace.card.isHidden)
        rig.workspace.setActiveSide(.left)
        #expect(!rig.workspace.card.isHidden)

        // 2. ReferencePreview card on active pane stays inside active pane and avoids inactive pane.
        left.references.schedule = { _, work in work.perform() }
        left.references.step(1)
        await left.references.opening?.value
        let refCard = try #require(left.references.current)
        #expect(left.reader.view.frame.contains(refCard.frame))
        #expect(!refCard.frame.intersects(right.reader.view.frame))

        // 3. Companion (Live2DPanelController) stays strictly on active pane's side (C2) & preserves single-pane dock.
        let suite = "DD-P9-Companion-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let nowhere = dir.appendingPathComponent("no-live2d")
        let panel = Live2DPanelController(library: Live2DLibrary(root: nowhere), pixels: PixelLibrary(root: nowhere),
                                          host: rig.window, pdfView: left.reader.view, defaults: defaults)
        panel.glides = false
        panel.hostBounds = { [weak win = rig.window, weak ws = rig.workspace] in
            guard let win, let ws else { return .zero }
            let view = ws.reader.view
            return win.convertToScreen(view.convert(view.bounds, to: nil))
        }
        panel.inactiveHostBounds = { [weak win = rig.window, weak ws = rig.workspace] in
            guard let win, let ws else { return .zero }
            let inactive = ws.pane(for: ws.activeSide.opposite)?.reader.view
            guard let inactive else { return .zero }
            return win.convertToScreen(inactive.convert(inactive.bounds, to: nil))
        }
        // Leading obstacles fill most of Left pane -> C2 must NOT drop inactive pane exclusion!
        let leftScreen = rig.window.convertToScreen(left.reader.view.convert(left.reader.view.bounds, to: nil))
        let rightScreen = rig.window.convertToScreen(right.reader.view.convert(right.reader.view.bounds, to: nil))
        panel.obstacles = {
            [
                CGRect(x: leftScreen.minX + 10, y: leftScreen.minY + 60, width: leftScreen.width - 20, height: 260),
                CGRect(x: leftScreen.minX + 40, y: leftScreen.minY + 12, width: 220, height: 32)
            ]
        }
        rig.window.orderFront(nil)
        defer {
            panel.hide()
            rig.window.orderOut(nil)
        }
        panel.showWindow(nil)
        panel.keepClear(settling: true)
        panel.talk()
        panel.keepClear(settling: true)

        let companionFrame = try #require(panel.window?.frame)
        #expect(companionFrame.maxX <= rightScreen.minX + 1, "companion \(companionFrame) crossed into right pane \(rightScreen)")
        if let bubbleFrame = panel.bubble.shownFrame {
            #expect(bubbleFrame.maxX <= rightScreen.minX + 1, "bubble \(bubbleFrame) crossed into right pane \(rightScreen)")
        }

        // Moving companion in split mode must NOT clobber single-pane live2d.dock in UserDefaults.
        panel.carry(to: CGPoint(x: leftScreen.minX + 12, y: leftScreen.minY + 24))
        #expect(defaults.object(forKey: "live2d.dock") == nil)

        // Retargeting companion to Right pane updates panel.reader and places her on Right's side.
        rig.workspace.setActiveSide(.right)
        panel.retarget(reader: right.reader)
        #expect(panel.reader === right.reader)
        panel.keepClear(settling: true)
        let rightCompanion = try #require(panel.window?.frame)
        #expect(rightCompanion.minX >= leftScreen.maxX - 1, "companion \(rightCompanion) crossed into left pane \(leftScreen)")
        if let bubbleFrame = panel.bubble.shownFrame {
            #expect(bubbleFrame.minX >= leftScreen.maxX - 1, "bubble \(bubbleFrame) crossed into left pane \(leftScreen)")
        }
    }

    // MARK: - "在另一边打开" (Outline, Internal Link, ReferenceCard & Password-Protected PDF)

    @Test func openInOtherPaneFromOutlineLinkReferenceCardAndLockedPDF() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pdfURL = dir.appendingPathComponent("Linked.pdf")
        try makePDFWithOutlineAndLink(to: pdfURL)

        let rig = makeHost(dir: dir)
        try rig.primaryReader.open(pdfURL)
        rig.workspace.layoutSubtreeIfNeeded()
        rig.workspace.toggleOutline()
        rig.workspace.layoutSubtreeIfNeeded()

        // 1. Outline context menu -> "在另一边打开" enables split and opens Page 2 in Right pane, keeping Left on Page 1.
        #expect(rig.workspace.outline.tree.menu != nil)
        let doc0 = try #require(rig.primaryReader.view.document)
        let destPage2 = PDFDestination(page: try #require(doc0.page(at: 1)), at: CGPoint(x: 54, y: 720))
        rig.workspace.outline.onOpenInOtherPane?(destPage2)
        rig.workspace.layoutSubtreeIfNeeded()

        #expect(rig.workspace.isSplit)
        let left = try #require(rig.workspace.pane(for: .left))
        let right = try #require(rig.workspace.pane(for: .right))
        #expect(rig.workspace.activeSide == .left)
        #expect(left.reader.pageNumber == 1)
        #expect(right.reader.pageNumber == 2)

        // 2. Internal link context menu in ReadingView has "在另一边打开" at top and jumps opposite pane to Page 3.
        let leftPage0 = try #require(left.reader.view.document?.page(at: 0))
        let link = try #require(leftPage0.annotations.first { ReferenceFinder.isInternal($0) })
        let linkWinPt = left.reader.view.convert(
            left.reader.view.convert(CGPoint(x: link.bounds.midX, y: link.bounds.midY), from: leftPage0),
            to: nil
        )
        let rightClick = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: linkWinPt, modifierFlags: [], timestamp: 0,
            windowNumber: rig.window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
        ))
        let menu = try #require(left.reader.view.menu(for: rightClick))
        let openOtherItem = try #require(menu.items.first)
        #expect(openOtherItem.title == tr("在另一边打开"))
        _ = openOtherItem.target?.perform(openOtherItem.action, with: openOtherItem)
        #expect(left.reader.pageNumber == 1)
        #expect(right.reader.pageNumber == 3)

        // 3. ReferenceCard openOtherButton opens target in opposite pane & fits narrowest card width (230pt).
        let refPDF = dir.appendingPathComponent("RefCard.pdf")
        try ReferenceSampleHelper.writePDF(to: refPDF)
        rig.workspace.closePane(.right)
        try rig.primaryReader.open(refPDF)
        rig.workspace.layoutSubtreeIfNeeded()
        rig.workspace.references.schedule = { _, work in work.perform() }
        rig.workspace.references.step(1)
        await rig.workspace.references.opening?.value
        let card = try #require(rig.workspace.references.current)
        #expect(card.openOtherButton.accessibilityLabel() == tr("在另一边打开"))
        card.frame.size = CGSize(width: ReferencePlacement.narrowest, height: 180)
        card.layoutSubtreeIfNeeded()
        let titleField = try #require(card.subviews.compactMap { $0 as? NSTextField }.first)
        #expect(titleField.frame.width > 20)

        card.openOtherButton.performClick(nil)
        rig.workspace.layoutSubtreeIfNeeded()
        #expect(rig.workspace.isSplit)
        let splitRight = try #require(rig.workspace.pane(for: .right))
        #expect(splitRight.reader.pageNumber == card.reading.pageIndex + 1)
        #expect(rig.workspace.references.current == nil)

        // 4. Splitting a password-protected PDF reuses in-memory protection without failing `.locked`.
        rig.workspace.closePane(.right)
        let lockedURL = dir.appendingPathComponent("Locked.pdf")
        try makeLockedPDF(password: "secret-99", to: lockedURL)
        try rig.primaryReader.open(lockedURL, password: "secret-99")
        rig.workspace.toggleSplit()
        #expect(rig.workspace.isSplit)
        let lockedRight = try #require(rig.workspace.pane(for: .right))
        #expect(lockedRight.reader.view.document?.pageCount == 3)
    }

    // MARK: - P9 #5, #7, C1, C4: Dirty Form Guard, Closing Left/Right Pane & Undo Isolation

    @Test func closingDirtyFormPanePromptsAndCanCancelWhileCleanPaneClosesDirectly() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let formURL = dir.appendingPathComponent("Form.pdf")
        try SampleForm.data().write(to: formURL)

        let rig = makeHost(dir: dir)
        try rig.primaryReader.open(formURL)
        rig.workspace.toggleSplit()
        let left = try #require(rig.workspace.pane(for: .left))
        let right = try #require(rig.workspace.pane(for: .right))

        // Dirty Right pane form.
        let rightDoc = try #require(right.reader.view.document)
        let kana = try #require(rightDoc.page(at: 0)?.annotations.first { $0.fieldName == "kana" })
        kana.widgetStringValue = "サイトウ"
        #expect(right.reader.hasUnsavedForm())
        #expect(!left.reader.hasUnsavedForm())

        let formSave = FormSaveController(window: rig.window, reader: left.reader)
        var proceededDirty = false
        let immediateDirty = formSave.beforeLosingForm(in: right.reader) { proceededDirty = true }
        #expect(!immediateDirty)
        #expect(!proceededDirty)

        // Dismiss any async sheet queued by beforeLosingForm so the test ends cleanly.
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        if let sheet = rig.window.attachedSheet { rig.window.endSheet(sheet) }

        var proceededClean = false
        let immediateClean = formSave.beforeLosingForm(in: left.reader) { proceededClean = true }
        #expect(immediateClean)
        #expect(proceededClean)
    }

    @Test func closingLeftPromotesRightPreservingPositionRebindsAndClearsClosedUndo() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pdfURL = dir.appendingPathComponent("Multi.pdf")
        try makePDF([
            ["Page 1 Left anchor text."],
            ["Page 2 middle text."],
            ["Page 3 Right surviving line."],
            ["Page 4 end text."]
        ], to: pdfURL)

        let rig = makeHost(dir: dir)
        try rig.primaryReader.open(pdfURL)

        // Record a PRE-SPLIT undoable highlight in Left before splitting (lives on window's super.undoManager).
        do {
            let preSplitPage = try #require(rig.primaryReader.view.document?.page(at: 0))
            try selectText("Left anchor", on: preSplitPage, in: rig.primaryReader)
            _ = try #require(rig.primaryReader.highlightCurrentSelection(undoManager: rig.window.undoManager))
        }

        rig.workspace.toggleSplit()
        rig.workspace.layoutSubtreeIfNeeded()

        let rightReader = try #require(rig.workspace.pane(for: .right)?.reader)
        let rightHUD = try #require(rig.workspace.pane(for: .right)?.hud)
        weak var weakLeftReader: Reader?
        var targetRect = CGRect.zero

        do {
            let left = try #require(rig.workspace.pane(for: .left))
            let right = try #require(rig.workspace.pane(for: .right))
            weakLeftReader = left.reader

            // Scroll & zoom Right to page 3 at 1.45x.
            rig.workspace.setActiveSide(.right)
            right.reader.jump("3")
            right.reader.fitsWidth = false
            right.reader.view.scaleFactor = 1.45
            let page3 = try #require(right.reader.view.document?.page(at: 2))
            targetRect = try #require(page3.selection(for: (page3.string! as NSString).range(of: "surviving line"))).bounds(for: page3)
            right.reader.view.go(to: targetRect, on: page3)
        }

        // Close Left pane -> Right pane MUST be promoted to primaryPane cleanly!
        rig.workspace.closePane(.left)
        rig.workspace.layoutSubtreeIfNeeded()
        let page3 = try #require(rightReader.view.document?.page(at: 2))

        #expect(!rig.workspace.isSplit)
        #expect(rig.workspace.secondaryPane == nil)
        #expect(rig.workspace.splitView == nil)
        #expect(rig.workspace.primaryPane.reader === rightReader)
        #expect(rig.workspace.reader === rightReader)
        #expect(rig.window.reader === rightReader)
        #expect(rig.workspace.hud === rightHUD)
        #expect(rightReader.view.superview === rig.workspace)
        #expect(rig.workspace.primaryPane.headerBar == nil)

        // Position & scale of surviving pane preserved.
        #expect(rightReader.pageNumber == 3)
        #expect(abs(rightReader.view.scaleFactor - 1.45) < 0.02)
        #expect(rightReader.view.bounds.intersects(rightReader.view.convert(targetRect, from: page3)))

        // Closed Left Reader is deallocated & its undo actions no longer mutate anything on ⌘Z.
        #expect(weakLeftReader == nil)
        let hlCountBeforeUndo = rig.notes.highlights.count
        rig.window.undoManager?.undo()
        #expect(rig.notes.highlights.count == hlCountBeforeUndo)

        // Surviving pane stays bound to Outline, NotesSidebar, PreviewBar, and NightPages.
        try selectText("surviving line", on: page3, in: rightReader)
        #expect(!rig.workspace.card.isHidden)
        let survivingSnap = try #require(rightReader.currentSelectionSnapshot())
        let note = try #require(rightReader.saveNote(from: survivingSnap,
                                                     thought: "Survived", translation: nil, translationSource: nil))
        #expect(rig.workspace.notesSidebar.displayedNotes.contains { $0.id == note.id })

        rightReader.view.toggleNightPages()
        #expect(rightReader.view.isDimmed)
        rightReader.view.toggleNightPages()
        #expect(!rightReader.view.isDimmed)
    }

    // MARK: - P9 #6, #7, C3: Single-Pane Zero Overhead, Narrow Window & Draggable Divider

    @Test func singlePaneZeroOverheadNarrowWindowGuardsAndDividerConstraints() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pdfURL = dir.appendingPathComponent("Layout.pdf")
        try makePDF([["Page one text for layout check."]], to: pdfURL)

        // 1. Single-pane zero-overhead invariants.
        let rig = makeHost(dir: dir, size: CGSize(width: 520, height: 700))
        try rig.primaryReader.open(pdfURL)
        rig.workspace.layoutSubtreeIfNeeded()
        #expect(!rig.workspace.isSplit)
        #expect(rig.workspace.secondaryPane == nil)
        #expect(rig.workspace.splitView == nil)
        #expect(rig.primaryReader.view.superview === rig.workspace)
        #expect(rig.workspace.primaryPane.undoManager == nil)
        #expect(rig.workspace.primaryPane.headerBar == nil)

        // 2. Narrow window guard: 520pt < 521pt refuses split & shows notice.
        rig.workspace.toggleSplit()
        #expect(!rig.workspace.isSplit)
        #expect(rig.primaryReader.view.navigationNotice != nil)

        // 3. C3 sidebar math: width(asked:in:minimumCanvas: 521) clamps to total - 521.
        #expect(ReadingWorkspace.minPaneWidth == 260)
        #expect(ReadingWorkspace.minSplitCanvasWidth == 521)
        #expect(ReadingWorkspace.width(asked: 500, in: 850, minimumCanvas: 521) == 329)

        // 4. Narrow split (560pt) with constrained max width refuses sidebar that would crush panes < 260pt.
        rig.window.setContentSize(CGSize(width: 560, height: 700))
        rig.window.maxSize = NSSize(width: 560, height: 700)
        rig.workspace.layoutSubtreeIfNeeded()
        rig.workspace.toggleSplit()
        rig.workspace.layoutSubtreeIfNeeded()
        #expect(rig.workspace.isSplit)
        let left = try #require(rig.workspace.pane(for: .left))
        let right = try #require(rig.workspace.pane(for: .right))
        #expect(left.reader.view.frame.width >= 260)
        #expect(right.reader.view.frame.width >= 260)

        rig.workspace.togglePin()
        rig.workspace.layoutSubtreeIfNeeded()
        #expect(!rig.workspace.sidebarOpen)
        #expect(left.reader.view.frame.width >= 260)
        #expect(right.reader.view.frame.width >= 260)

        // 5. Draggable divider & SplitDividerResizer at 1000pt enforce minPaneWidth (260pt) and never collapse either pane.
        rig.window.maxSize = NSSize(width: 4000, height: 4000)
        rig.window.setContentSize(CGSize(width: 1000, height: 700))
        rig.workspace.layoutSubtreeIfNeeded()
        #expect(rig.window.contentMinSize.width >= 521)
        let resizer = try #require(rig.workspace.splitResizer)
        #expect(resizer.frame.width == SplitDividerResizer.width)
        #expect(!resizer.isHidden)
        resizer.onStart?()
        resizer.onDrag?(120)
        resizer.onEnd?()
        rig.workspace.layoutSubtreeIfNeeded()
        #expect(left.reader.view.frame.width > 560)
        #expect(right.reader.view.frame.width >= 260)
        resizer.onStart?()
        resizer.onDrag?(-900)
        resizer.onEnd?()
        rig.workspace.layoutSubtreeIfNeeded()
        #expect(left.reader.view.frame.width >= 260)
        #expect(right.reader.view.frame.width >= 260)

        // Narrow split (560pt): opening outline without room refuses & keeps both panes >= 260pt.
        rig.window.setContentSize(CGSize(width: 560, height: 700))
        rig.window.maxSize = NSSize(width: 560, height: 700)
        rig.workspace.layoutSubtreeIfNeeded()
        rig.workspace.toggleOutline()
        rig.workspace.layoutSubtreeIfNeeded()
        #expect(rig.workspace.outline.isHidden)
        #expect(left.reader.view.frame.width >= 260)
        #expect(right.reader.view.frame.width >= 260)

        rig.window.maxSize = NSSize(width: 4000, height: 4000)
        rig.window.setContentSize(CGSize(width: 1000, height: 700))
        rig.workspace.layoutSubtreeIfNeeded()
        let splitView = try #require(rig.workspace.splitView)
        let leftContainer = splitView.arrangedSubviews[0]
        let rightContainer = splitView.arrangedSubviews[1]
        #expect(rig.workspace.splitView(splitView, canCollapseSubview: leftContainer) == false)
        #expect(rig.workspace.splitView(splitView, canCollapseSubview: rightContainer) == false)

        splitView.setPosition(80, ofDividerAt: 0)
        splitView.adjustSubviews()
        rig.workspace.layoutSubtreeIfNeeded()
        #expect(left.reader.view.frame.width >= 260)
        #expect(right.reader.view.frame.width >= 260)

        splitView.setPosition(950, ofDividerAt: 0)
        splitView.adjustSubviews()
        rig.workspace.layoutSubtreeIfNeeded()
        #expect(left.reader.view.frame.width >= 260)
        #expect(right.reader.view.frame.width >= 260)

        // Closing split restores window contentMinSize.width to 520.
        rig.workspace.closePane(.right)
        rig.workspace.layoutSubtreeIfNeeded()
        #expect(rig.window.contentMinSize.width == 520)

        // With pinned right sidebar at maxSize 700pt, toggleSplit refuses without closing the sidebar.
        rig.window.setContentSize(CGSize(width: 700, height: 700))
        rig.window.maxSize = NSSize(width: 700, height: 700)
        rig.workspace.layoutSubtreeIfNeeded()
        rig.workspace.togglePin()
        rig.workspace.layoutSubtreeIfNeeded()
        #expect(rig.workspace.sidebarOpen)
        rig.workspace.toggleSplit()
        #expect(!rig.workspace.isSplit)
        #expect(rig.workspace.sidebarOpen)
    }

    // MARK: - Gate 2 Regression Tests (Dirty Target Open, Distinct-Book Close Flush, Header Focus & Split NightPages)

    @Test func gate2RegressionsDirtyTargetOpenDistinctBookCloseFlushHeaderFocusAndSplitNightPages() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let bookA = dir.appendingPathComponent("BookA.pdf")
        let bookB = dir.appendingPathComponent("BookB.pdf")
        let formPDF = dir.appendingPathComponent("FormB.pdf")
        try makePDFWithOutlineAndLink(to: bookA)
        try makePDF([["B1"], ["B2"], ["B3"]], to: bookB)
        try SampleForm.data().write(to: formPDF)

        let rig = makeHost(dir: dir)
        try rig.primaryReader.open(bookA)
        rig.workspace.toggleSplit()
        rig.workspace.layoutSubtreeIfNeeded()
        let left = try #require(rig.workspace.pane(for: .left))
        let right = try #require(rig.workspace.pane(for: .right))

        // 1. Clicking inactive PaneHeaderBar activates that pane and moves keyboard focus to its ReadingView.
        let rightHeader = try #require(right.headerBar)
        try click(in: rig.window, view: rightHeader, localPoint: CGPoint(x: 40, y: 12))
        #expect(rig.workspace.activeSide == .right)
        #expect(rig.window.firstResponder === right.reader.view)

        // 2. Opening a different book via "在另一边打开" checks unsaved form on target pane first.
        try right.reader.open(formPDF)
        let kana = try #require(right.reader.view.document?.page(at: 0)?.annotations.first { $0.fieldName == "kana" })
        kana.widgetStringValue = "テスト"
        #expect(right.reader.hasUnsavedForm())

        rig.workspace.setActiveSide(.left)
        var dirtyGuardCalls = 0
        rig.workspace.beforeClosingPane = { pane, proceed in
            dirtyGuardCalls += 1
            #expect(pane === right)
            proceed(false) // simulate user cancelling
        }
        let docA = try #require(left.reader.view.document)
        let destA2 = PDFDestination(page: try #require(docA.page(at: 1)), at: CGPoint(x: 54, y: 720))
        rig.workspace.openInOtherPane(destination: destA2, from: left.reader)
        #expect(dirtyGuardCalls == 1)
        #expect(right.reader.currentURL == formPDF) // cancelled -> form book preserved!

        // 3. Closing a pane holding a distinct second book flushes that book's progress before detaching.
        rig.workspace.beforeClosingPane = nil
        try right.reader.open(bookB)
        let fpB = try #require(right.reader.currentFingerprint)
        right.reader.jump("3")
        rig.workspace.closePane(.right)
        let savedB = try #require(rig.history.records.first { $0.fingerprint == fpB })
        #expect(savedB.location.pageIndex == 2)

        // 4. NightPages toggle updates both split panes together.
        rig.workspace.toggleSplit()
        rig.workspace.layoutSubtreeIfNeeded()
        let sLeft = try #require(rig.workspace.pane(for: .left))
        let sRight = try #require(rig.workspace.pane(for: .right))
        let wasDimmed = sLeft.reader.view.isDimmed
        sLeft.reader.view.toggleNightPages()
        sRight.reader.view.repaintPages()
        #expect(sLeft.reader.view.isDimmed == !wasDimmed)
        #expect(sRight.reader.view.isDimmed == !wasDimmed)
        sLeft.reader.view.toggleNightPages()
        sRight.reader.view.repaintPages()
    }

    // MARK: - P9 Acceptance Fixes (#9, 补1, 补2)

    @Test func closingSplitPanePreservesTopVisiblePositionInFitWidth() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pdfURL = dir.appendingPathComponent("A4TenPages.pdf")
        let a4 = CGRect(x: 0, y: 0, width: 595, height: 842)
        let pages: [[String]] = (1...10).map { p in
            (0..<24).map { line in
                line == 0 ? "Page \(p) top heading line" : "Page \(p) body row \(line) text content"
            }
        }
        try makePDF(pages, to: pdfURL, box: a4)

        let rig = makeHost(dir: dir, size: CGSize(width: 1000, height: 700))
        try rig.primaryReader.open(pdfURL)
        rig.workspace.layoutSubtreeIfNeeded()
        #expect(rig.primaryReader.fitsWidth)

        rig.workspace.toggleSplit()
        rig.workspace.layoutSubtreeIfNeeded()
        let right = try #require(rig.workspace.pane(for: .right))
        right.reader.jump("8")
        rig.workspace.layoutSubtreeIfNeeded()

        let page8 = try #require(right.reader.view.document?.page(at: 7))
        let topText = try #require(page8.string as NSString?)
        let headingRect = try #require(page8.selection(for: topText.range(of: "Page 8 top heading line"))).bounds(for: page8)
        let topYBefore = right.reader.view.convert(CGPoint(x: right.reader.view.bounds.midX, y: right.reader.view.bounds.maxY - 2), to: page8).y
        #expect(right.reader.view.bounds.intersects(right.reader.view.convert(headingRect, from: page8)))

        // P9 #9: Closing Left pane expands Right pane to single-pane fit-width; top reading position must stay visible.
        rig.workspace.closePane(.left)
        rig.workspace.layoutSubtreeIfNeeded()

        let survivor = rig.workspace.primaryPane.reader
        #expect(survivor.pageNumber == 8)
        let survivingPage8 = try #require(survivor.view.document?.page(at: 7))
        let topYAfter = survivor.view.convert(CGPoint(x: survivor.view.bounds.midX, y: survivor.view.bounds.maxY - 2), to: survivingPage8).y
        let headingAfter = survivor.view.convert(headingRect, from: survivingPage8)
        #expect(survivor.view.bounds.contains(headingAfter),
                "Top heading pushed offscreen after closing split pane: topY \(topYBefore) -> \(topYAfter), heading=\(headingAfter), bounds=\(survivor.view.bounds)")
        #expect(topYAfter >= 800, "Expected top visible page Y near page top (>=800), got \(topYAfter)")

        // Also check mid-page scroll position stays anchored at the top edge when closing split.
        rig.workspace.toggleSplit()
        rig.workspace.layoutSubtreeIfNeeded()
        let right2 = try #require(rig.workspace.pane(for: .right))
        let p8Second = try #require(right2.reader.view.document?.page(at: 7))
        right2.reader.view.go(to: PDFDestination(page: p8Second, at: CGPoint(x: 0, y: 480)))
        rig.workspace.layoutSubtreeIfNeeded()
        let midTopBefore = right2.reader.view.convert(CGPoint(x: right2.reader.view.bounds.midX, y: right2.reader.view.bounds.maxY - 2), to: p8Second).y

        rig.workspace.closePane(.left)
        rig.workspace.layoutSubtreeIfNeeded()
        let survivor2 = rig.workspace.primaryPane.reader
        let p8Surv2 = try #require(survivor2.view.document?.page(at: 7))
        let midTopAfter = survivor2.view.convert(CGPoint(x: survivor2.view.bounds.midX, y: survivor2.view.bounds.maxY - 2), to: p8Surv2).y
        #expect(abs(midTopAfter - midTopBefore) < 30,
                "Mid-page top edge shifted unexpectedly: \(midTopBefore) -> \(midTopAfter)")
    }

    @Test func openingAssistantWhileSplitReflowsBothPanesToFitWidth() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pdfURL = dir.appendingPathComponent("A4SplitAssistant.pdf")
        let a4 = CGRect(x: 0, y: 0, width: 595, height: 842)
        try makePDF([["Line 1 full width text across A4 page."], ["Line 2 second page."]], to: pdfURL, box: a4)

        let rig = makeHost(dir: dir, size: CGSize(width: 1000, height: 700))
        rig.workspace.installAssistant(NSView())
        try rig.primaryReader.open(pdfURL)
        rig.workspace.layoutSubtreeIfNeeded()

        rig.workspace.toggleSplit()
        rig.workspace.layoutSubtreeIfNeeded()
        let left = try #require(rig.workspace.pane(for: .left))
        let right = try #require(rig.workspace.pane(for: .right))
        let leftScaleBefore = left.reader.view.scaleFactor
        let rightScaleBefore = right.reader.view.scaleFactor
        #expect(left.reader.fitsWidth && right.reader.fitsWidth)
        #expect(leftScaleBefore > 0.70 && leftScaleBefore < 0.85)
        #expect(rightScaleBefore > 0.70 && rightScaleBefore < 0.85)

        // P9 补1: Opening DD助手 while split narrows panes (~500pt -> ~329pt); both fit-width panes must reflow instead of clipping at ~78%.
        rig.workspace.showAssistant()
        rig.workspace.layoutSubtreeIfNeeded()
        #expect(rig.workspace.assistantOpen)
        #expect(left.reader.view.frame.width < 380)
        #expect(right.reader.view.frame.width < 380)

        let leftPage = try #require(left.reader.view.currentPage)
        let rightPage = try #require(right.reader.view.currentPage)
        let leftPageWidth = left.reader.view.convert(leftPage.bounds(for: left.reader.view.displayBox), from: leftPage).width
        let rightPageWidth = right.reader.view.convert(rightPage.bounds(for: right.reader.view.displayBox), from: rightPage).width
        #expect(left.reader.view.scaleFactor < leftScaleBefore - 0.15,
                "Left pane scale failed to reflow: \(leftScaleBefore) -> \(left.reader.view.scaleFactor)")
        #expect(right.reader.view.scaleFactor < rightScaleBefore - 0.15,
                "Right pane scale failed to reflow: \(rightScaleBefore) -> \(right.reader.view.scaleFactor)")
        #expect(leftPageWidth <= left.reader.view.bounds.width + 1,
                "Left page clipped horizontally: pageWidth=\(leftPageWidth), viewWidth=\(left.reader.view.bounds.width)")
        #expect(rightPageWidth <= right.reader.view.bounds.width + 1,
                "Right page clipped horizontally: pageWidth=\(rightPageWidth), viewWidth=\(right.reader.view.bounds.width)")

        // Closing assistant expands panes back and restores fit-width scale.
        rig.workspace.closeAssistant()
        rig.workspace.layoutSubtreeIfNeeded()
        #expect(abs(left.reader.view.scaleFactor - leftScaleBefore) < 0.03)
        #expect(abs(right.reader.view.scaleFactor - rightScaleBefore) < 0.03)

        // Manual zoom on one pane is still respected when opening assistant.
        right.reader.fitsWidth = false
        right.reader.view.scaleFactor = 1.35
        rig.workspace.showAssistant()
        rig.workspace.layoutSubtreeIfNeeded()
        #expect(abs(right.reader.view.scaleFactor - 1.35) < 0.02)
        #expect(left.reader.view.scaleFactor < leftScaleBefore - 0.15)
    }

    @Test func switchingPaneMidAssistantStreamKeepsReplyAliveAndSavesToAskingBook() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let bookAURL = dir.appendingPathComponent("BookAlpha.pdf")
        let bookBURL = dir.appendingPathComponent("BookBeta.pdf")
        try makePDF([["Alpha paper discusses attention mechanisms on page 1."]], to: bookAURL)
        try makePDF([["Beta paper discusses pointer networks on page 1."]], to: bookBURL)

        let rig = makeHost(dir: dir, size: CGSize(width: 1120, height: 760))
        try rig.primaryReader.open(bookAURL)
        rig.workspace.toggleSplit()
        rig.workspace.layoutSubtreeIfNeeded()
        let left = try #require(rig.workspace.pane(for: .left))
        let right = try #require(rig.workspace.pane(for: .right))
        try right.reader.open(bookBURL)
        let fpA = try #require(left.reader.currentFingerprint)
        let fpB = try #require(right.reader.currentFingerprint)
        try #require(fpA != fpB)

        let gated = P9GatedLineTransport()
        let chatStore = AssistantChatStore(directory: dir.appendingPathComponent("chats"))
        let settings = AISettingsStore(storageURL: dir.appendingPathComponent("ai.json"))
        settings.save(AIServiceSettings(baseURL: "http://127.0.0.1:11434/v1", model: "qwen3"))
        let session = AssistantSession(
            client: AssistantClient(lines: gated),
            store: chatStore,
            settings: settings,
            ownModel: AISettingsStore(storageURL: dir.appendingPathComponent("own.json")),
            keys: P9MemoryKeys(),
            online: OnlineAccess(storageURL: dir.appendingPathComponent("online.json")),
            memory: UserMemoryStore(storageURL: dir.appendingPathComponent("memory.json"))
        )
        session.models.findOllamaApp = { nil }

        let obsidianSettings = ObsidianExportSettingsStore(storageURL: dir.appendingPathComponent("obsidian.json"))
        let ankiSettings = AnkiExportSettingsStore(storageURL: dir.appendingPathComponent("anki.json"))
        let obsidian = ObsidianExportController(window: rig.window, reader: { rig.workspace.reader },
                                                notes: rig.notes, settingsStore: obsidianSettings)
        let anki = AnkiExportController(window: rig.window, reader: { rig.workspace.reader },
                                        vocabulary: rig.vocabulary, settingsStore: ankiSettings)
        let pdfExport = AnnotatedPDFExportController(window: rig.window, reader: { rig.workspace.reader })
        let bridge = AssistantBridge(
            reader: { rig.workspace.reader },
            allReaders: { rig.workspace.panes.map(\.reader) },
            notes: rig.notes, history: rig.history, vocabulary: rig.vocabulary,
            obsidian: obsidian, anki: anki, annotatedPDF: pdfExport,
            obsidianSettings: obsidianSettings, ankiSettings: ankiSettings
        )
        session.host = bridge
        let panel = AssistantPanel(session: session)
        rig.workspace.installAssistant(panel)
        rig.workspace.onActivePaneChange = { _ in
            session.bookChanged()
            panel.pageOrSelectionChanged()
        }
        rig.workspace.setActiveSide(.left)
        session.bookChanged()
        rig.workspace.showAssistant()

        // Start a streaming reply on Left pane (BookAlpha).
        #expect(session.send("这一页讲什么？"))
        let deadline1 = Date().addingTimeInterval(3)
        while session.draft != "前半段回答" && Date() < deadline1 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(session.busy)
        #expect(session.draft == "前半段回答")

        // P9 补2: Click Right pane (BookBeta) mid-stream -> must NOT abort BookAlpha's answer!
        rig.workspace.setActiveSide(.right)
        #expect(session.busy, "Clicking the other split pane mid-stream aborted DD Assistant!")
        #expect(session.deferredBookSwitch)
        #expect(bridge.book?.fingerprint == fpA, "Bridge must stay pinned to asking book while streaming")
        #expect(session.messages.last?.stopped != true)

        // Let the slow server finish streaming.
        gated.finishSecondHalf()
        let deadline2 = Date().addingTimeInterval(3)
        while session.busy && Date() < deadline2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!session.busy)
        #expect(!session.deferredBookSwitch)
        // After finishing, session switches cleanly to the active Right pane (BookBeta).
        #expect(bridge.book?.fingerprint == fpB)
        #expect(session.messages.isEmpty)

        // BookAlpha's saved conversation has the full uninterrupted answer (NOT stopped!).
        let savedA = chatStore.load(fpA)
        let replyA = try #require(savedA.first?.messages.last)
        #expect(replyA.role == .assistant)
        #expect(replyA.text == "前半段回答，后半段回答")
        #expect(replyA.stopped != true)
        // BookBeta was not polluted by BookAlpha's reply.
        #expect(chatStore.load(fpB).isEmpty)

        // Switching back to Left pane displays BookAlpha's completed answer.
        rig.workspace.setActiveSide(.left)
        #expect(session.messages.last?.text == "前半段回答，后半段回答")
        #expect(session.messages.last?.stopped != true)

        // Closing the asking pane mid-stream stops & saves partial reply instead of dangling.
        gated.resetForNextRequest()
        #expect(session.send("第二问"))
        let deadline3 = Date().addingTimeInterval(3)
        while session.draft != "前半段回答" && Date() < deadline3 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(session.busy)
        rig.workspace.closePane(.left)
        #expect(!session.busy)
        #expect(bridge.book?.fingerprint == fpB)
        let savedAAfterClose = chatStore.load(fpA)
        #expect(savedAAfterClose.first?.messages.last?.stopped == true)
    }
}

private final class P9MemoryKeys: AIKeyStore, @unchecked Sendable {
    func loadKey(account: String) throws -> String? { nil }
    func hasKey(account: String) -> Bool { false }
    func saveKey(_ key: String, account: String) throws {}
    func deleteKey(account: String) throws {}
}

private final class P9GatedLineTransport: AILineTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: AsyncThrowingStream<AIStreamEvent, any Error>.Continuation?
    private var finishedEarly = false

    func resetForNextRequest() {
        lock.withLock {
            continuation = nil
            finishedEarly = false
        }
    }

    func stream(_ request: URLRequest) -> AsyncThrowingStream<AIStreamEvent, any Error> {
        AsyncThrowingStream { cont in
            cont.yield(.head(status: 200, eventStream: true))
            cont.yield(.line(#"data: {"choices":[{"index":0,"delta":{"content":"前半段回答"}}]}"#))
            let sendNow: Bool = lock.withLock {
                if finishedEarly { return true }
                self.continuation = cont
                return false
            }
            if sendNow {
                cont.yield(.line(#"data: {"choices":[{"index":0,"delta":{"content":"，后半段回答"}}]}"#))
                cont.yield(.line("data: [DONE]"))
                cont.finish()
            }
        }
    }

    func finishSecondHalf() {
        let cont: AsyncThrowingStream<AIStreamEvent, any Error>.Continuation? = lock.withLock {
            finishedEarly = true
            let c = continuation
            continuation = nil
            return c
        }
        cont?.yield(.line(#"data: {"choices":[{"index":0,"delta":{"content":"，后半段回答"}}]}"#))
        cont?.yield(.line("data: [DONE]"))
        cont?.finish()
    }
}

// MARK: - Local Reference Sample Helper

private enum ReferenceSampleHelper {
    static func writePDF(to url: URL) throws {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
        func draw(_ text: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat = 10) {
            let value = NSAttributedString(string: text, attributes: [.font: NSFont(name: "Helvetica", size: size)!])
            context.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(value), context)
        }
        let sentence = "This is an ordinary line of the running text across the page."
        context.beginPDFPage(nil)
        draw(sentence, 72, 740)
        draw("What it says is shown in", 72, 690)
        draw("Figure 1", 250, 690)
        context.setDestination("figure.caption.1" as CFString, for: CGRect(x: 249, y: 687, width: 44, height: 13))
        context.endPDFPage()

        context.beginPDFPage(nil)
        context.setFillColor(red: 0.8, green: 0.1, blue: 0.1, alpha: 1)
        context.fill(CGRect(x: 180, y: 480, width: 250, height: 150))
        context.setFillColor(gray: 0, alpha: 1)
        draw("Figure 1: A red box that stands for a picture.", 200, 460)
        context.addDestination("figure.caption.1" as CFString, at: CGPoint(x: 72, y: 634))
        context.endPDFPage()
        context.closePDF()

        try named(data as Data).write(to: url)
    }

    private static func named(_ data: Data) -> Data {
        var file = String(data: data, encoding: .isoLatin1)!
        func groups(_ pattern: String) -> [[String]] {
            let regex = try! NSRegularExpression(pattern: pattern, options: .dotMatchesLineSeparators)
            return regex.matches(in: file, range: NSRange(location: 0, length: (file as NSString).length)).map { match in
                (1..<match.numberOfRanges).map { (file as NSString).substring(with: match.range(at: $0)) }
            }
        }
        let catalog = groups(#"(\d+) 0 obj\s*<<( /Type /Catalog.*?)>>\s*endobj"#)[0]
        let previous = groups(#"startxref\s+(\d+)"#).last![0], size = groups(#"/Size (\d+)"#).last![0]
        var places: [String: String] = [:]
        var objects: [(number: Int, body: String)] = []
        for found in groups(#"(\d+) 0 obj\s*<< /Dest (\d+) 0 R ((?:(?!endobj).)*?)>>\s*endobj"#) {
            places["figure.caption.1"] = "\(found[1]) 0 R"
            objects.append((Int(found[0])!, "<< /Dest (figure.caption.1) \(found[2])>>"))
        }
        let list = places.keys.sorted().map { "(\($0)) \(places[$0]!)" }.joined(separator: " ")
        objects.append((Int(catalog[0])!, "<<\(catalog[1]) /Names << /Dests << /Names [\(list)] >> >> >>"))
        var table = ""
        file += "\n"
        for object in objects {
            table += "\(object.number) 1\n" + String(format: "%010d 00000 n \n", file.data(using: .isoLatin1)!.count)
            file += "\(object.number) 0 obj\n\(object.body)\nendobj\n"
        }
        let start = file.data(using: .isoLatin1)!.count
        file += "xref\n\(table)trailer\n<< /Size \(size) /Root \(catalog[0]) 0 R /Prev \(previous) >>\nstartxref\n\(start)\n%%EOF\n"
        return file.data(using: .isoLatin1)!
    }
}
