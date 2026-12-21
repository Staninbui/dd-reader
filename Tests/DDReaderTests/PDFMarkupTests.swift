import AppKit
import PDFKit
import Testing
@testable import DDReader

@MainActor
@Suite(.exclusive)
struct PDFMarkupTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DD-markup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makePDF(_ pages: [[String]], to url: URL) throws {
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

    private func isolatedPreferences() -> MarkPreferences {
        MarkPreferences(defaults: UserDefaults(suiteName: "DDReader-markup-\(UUID().uuidString)")!)
    }

    private func host(_ r: Reader) -> ReadingWindow {
        let w = ReadingWindow(contentRect: CGRect(x: 0, y: 0, width: 940, height: 700),
                              styleMask: .titled, backing: .buffered, defer: false)
        w.reader = r
        NotificationCenter.default.removeObserver(w, name: NSApplication.didResignActiveNotification, object: nil)
        let session = DictionarySession(service: TestDictionary([:]), speaker: Speaker())
        w.contentView = ReadingWorkspace(reader: r, dictionary: session)
        w.contentView?.layoutSubtreeIfNeeded()
        return w
    }

    private func select(_ needle: String, on page: PDFPage, in reader: Reader) throws {
        let str = try #require(page.string) as NSString
        let range = str.range(of: needle)
        try #require(range.location != NSNotFound)
        reader.view.currentSelection = try #require(page.selection(for: range))
        reader.previewSelection()
    }

    /// `PDFAnnotation.type` reads "Underline" while the subtype's raw value is "/Underline".
    private static func isType(_ annotation: PDFAnnotation, _ subtype: PDFAnnotationSubtype) -> Bool {
        func bare(_ name: String?) -> String { (name ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/")) }
        return bare(annotation.type) == bare(subtype.rawValue)
    }

    /// Ends the current undo group, as the next event would in the app.
    private func nextEventTick() {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005))
    }

    private func marks(on page: PDFPage) -> [PDFAnnotation] {
        page.annotations.filter { HighlightRenderer.isHighlightAnnotation($0) }
    }

    private func snapshot(page: Int, rects: [CGRect], quote: String = "quote") -> SelectionSnapshot {
        SelectionSnapshot(pageIndex: page, printedPageLabel: nil, chapterTitle: nil, rawQuote: quote,
                          normalizedQuote: quote, prefix: "", suffix: "",
                          lineRects: rects.map(CodableRect.init), lineRanges: [],
                          columnFractionX: 0, columnSide: nil)
    }

    // MARK: Model

    @Test func olderLibrariesReadAsYellowHighlightsAndPlainMarksKeepTheOldShape() throws {
        let legacy = """
        {"id":"6F9619FF-8B86-D011-B42D-00CF4FC964FF","documentFingerprint":"fp","pageIndex":0,
         "lineRects":[{"x":1,"y":2,"width":3,"height":4}],"colorName":"yellow","anchorKey":"k",
         "createdAt":"2026-12-01T00:00:00Z"}
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let old = try decoder.decode(Highlight.self, from: Data(legacy.utf8))
        #expect(old.style == nil)
        #expect(old.kind == .defaultKind)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let plain = String(decoding: try encoder.encode(old), as: UTF8.self)
        #expect(!plain.contains("\"style\""))

        var underline = old
        underline.style = .underline
        underline.colorName = "blue"
        let back = try decoder.decode(Highlight.self, from: encoder.encode(underline))
        #expect(back.kind == MarkKind(style: .underline, color: .blue))
        #expect(MarkColor(name: "no-such-color") == .yellow)
    }

    @Test func menuChoicesTokensAndPreferences() {
        #expect(MarkKind.menuChoices.count == 7)
        #expect(Set(MarkKind.menuChoices.map(\.title)).count == 7)
        for kind in MarkKind.menuChoices {
            #expect(MarkKind(token: kind.token) == kind)
        }
        #expect(MarkKind(token: "bogus") == nil)
        #expect(MarkKind(token: "underline.orange") == nil)

        let prefs = isolatedPreferences()
        #expect(prefs.lastKind == .defaultKind)
        prefs.lastKind = MarkKind(style: .strikeout, color: .pink)
        #expect(prefs.lastKind == MarkKind(style: .strikeout, color: .pink))
    }

    @Test func restylePersistsAndSkipsMarksAlreadyThatWay() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("notes.json")
        let store = NoteStore(storageURL: url)
        let hl = store.addHighlight(documentFingerprint: "fp", displayName: "Book", pageCount: 1, lastPath: "/b.pdf",
                                    source: snapshot(page: 0, rects: [CGRect(x: 10, y: 10, width: 50, height: 12)]))
        #expect(hl.style == nil)

        let green = MarkKind(style: .highlight, color: .green)
        let previous = store.restyleHighlights(ids: [hl.id], to: green)
        #expect(previous == [hl.id: .defaultKind])
        #expect(store.restyleHighlights(ids: [hl.id], to: green).isEmpty)

        let reloaded = NoteStore(storageURL: url)
        reloaded.load()
        #expect(reloaded.highlights.first?.kind == green)
        #expect(reloaded.highlights.first?.style == nil, "a colored highlight is still a plain highlight on disk")
    }

    // MARK: Reading view

    @Test func markingRestylingAndUndoOnThePage() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pdfURL = dir.appendingPathComponent("Book.pdf")
        try makePDF([["Attention is all you need.", "Second line of text."]], to: pdfURL)
        let store = NoteStore(storageURL: dir.appendingPathComponent("notes.json"))
        let r = Reader(notes: store)
        r.markPreferences = isolatedPreferences()
        let w = host(r)
        try r.open(pdfURL)
        let page = try #require(r.view.document?.page(at: 0))

        // Picking underline marks the selection and becomes the default.
        try select("all you need", on: page, in: r)
        #expect(r.markSelection(as: MarkKind(style: .underline, color: .blue), undoManager: w.undoManager) == 1)
        #expect(store.highlights.count == 1)
        #expect(store.highlights.first?.kind.style == .underline)
        #expect(marks(on: page).allSatisfy { Self.isType($0, .underline) })
        #expect(!marks(on: page).isEmpty)
        #expect(r.markPreferences.lastKind.style == .underline)

        // ⌘⇧H repeats the last kind on a new selection.
        try select("Second line", on: page, in: r)
        w.highlightSelection()
        #expect(store.highlights.count == 2)
        #expect(store.highlights.last?.kind.style == .underline)

        // The same selection with the same kind only shows a notice.
        #expect(r.highlightCurrentSelection(undoManager: w.undoManager) == nil)
        #expect(store.highlights.count == 2)

        // Right-click restyle turns the first mark into a green highlight, drawn as one.
        nextEventTick()
        let first = try #require(store.highlights.first)
        let rect = first.lineRects[0].cgRect
        let point = CGPoint(x: rect.midX, y: rect.midY)
        let green = MarkKind(style: .highlight, color: .green)
        #expect(r.restyleMarkAt(pageIndex: 0, pagePoint: point, to: green, undoManager: w.undoManager) == 1)
        #expect(r.markKindAt(pageIndex: 0, pagePoint: point) == green)
        let firstMarks = marks(on: page).filter { HighlightRenderer.highlightID(for: $0) == first.id.uuidString }
        #expect(!firstMarks.isEmpty)
        #expect(firstMarks.allSatisfy { Self.isType($0, .highlight) })
        #expect(firstMarks.allSatisfy { HighlightRenderer.markKind(for: $0) == green })
        #expect(w.undoManager?.undoActionName == "更改标记样式")

        // Undo brings the underline back, and the default style with it; redo the green highlight.
        nextEventTick()
        w.undoManager?.undo()
        #expect(store.highlights.first?.kind.style == .underline)
        #expect(r.markPreferences.lastKind.style == .underline)
        #expect(marks(on: page).filter { HighlightRenderer.highlightID(for: $0) == first.id.uuidString }
            .allSatisfy { Self.isType($0, .underline) })
        w.undoManager?.redo()
        #expect(store.highlights.first?.kind == green)
        #expect(r.markPreferences.lastKind == green)

        // Re-picking a kind for text inside an existing mark restyles it instead of stacking a new one.
        try select("all you", on: page, in: r)
        #expect(r.markSelection(as: MarkKind(style: .strikeout, color: .pink), undoManager: w.undoManager) == 1)
        #expect(store.highlights.count == 2)
        #expect(store.highlights.first?.kind.style == .strikeout)
    }

    @Test func contextMenuOffersRestyleWithTheCurrentKindChecked() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pdfURL = dir.appendingPathComponent("Book.pdf")
        try makePDF([["Attention is all you need."]], to: pdfURL)
        let store = NoteStore(storageURL: dir.appendingPathComponent("notes.json"))
        let r = Reader(notes: store)
        r.markPreferences = isolatedPreferences()
        let w = host(r)
        try r.open(pdfURL)
        let page = try #require(r.view.document?.page(at: 0))
        try select("Attention", on: page, in: r)
        r.markSelection(as: MarkKind(style: .highlight, color: .purple), undoManager: w.undoManager)

        let rect = try #require(store.highlights.first).lineRects[0].cgRect
        let viewPoint = r.view.convert(CGPoint(x: rect.midX, y: rect.midY), from: page)
        let event = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: r.view.convert(viewPoint, to: nil), modifierFlags: [],
            timestamp: 0, windowNumber: w.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        let menu = try #require(r.view.menu(for: event))
        let restyle = try #require(menu.items.first { $0.title == "改为" })
        let choices = try #require(restyle.submenu).items
        #expect(choices.map(\.title) == MarkKind.menuChoices.map(\.title))
        #expect(choices.filter { $0.state == .on }.map(\.title) == ["紫色高亮"])
        #expect(menu.items.contains { $0.title == "移除高亮" })

        let underline = try #require(choices.first { $0.title == "下划线" })
        NSApp.sendAction(try #require(underline.action), to: underline.target, from: underline)
        #expect(store.highlights.first?.kind.style == .underline)
    }

    // MARK: Export plan

    @Test func planGroupsLinesPerPageAndPlacesNotes() {
        let twoPages = Highlight(
            id: UUID(), documentFingerprint: "fp", pageIndex: 0, lineRects: [],
            pageRegions: [
                PageRegion(pageIndex: 0, printedPageLabel: nil,
                           lineRects: [CodableRect(CGRect(x: 50, y: 100, width: 200, height: 14)),
                                       CodableRect(CGRect(x: 50, y: 80, width: 120, height: 14))], lineRanges: []),
                PageRegion(pageIndex: 1, printedPageLabel: nil,
                           lineRects: [CodableRect(CGRect(x: 50, y: 700, width: 90, height: 14))], lineRanges: []),
                PageRegion(pageIndex: 9, printedPageLabel: nil,
                           lineRects: [CodableRect(CGRect(x: 50, y: 700, width: 90, height: 14))], lineRanges: []),
            ],
            colorName: "blue", anchorKey: "a", createdAt: Date(), style: .underline)
        let note = ReadingNote(
            id: UUID(), documentFingerprint: "fp", documentTitle: "Book", pageCount: 2,
            source: snapshot(page: 0, rects: [CGRect(x: 50, y: 400, width: 300, height: 14)], quote: "the quote"),
            thought: "  my thought ", translation: "译文内容", translationSource: nil,
            createdAt: Date(), updatedAt: Date())

        let plan = AnnotatedPDFExport.plan(marks: [(twoPages, twoPages.allPageRegions)], notes: [note], pageCount: 2)
        #expect(plan.count == 3, "page 9 is outside a 2-page document")
        #expect(plan.map(\.pageIndex) == [0, 0, 1])
        #expect(plan[0].content == .note(AnnotatedPDFExport.noteText(note)), "higher on the page comes first")
        #expect(plan[1].content == .markup(MarkKind(style: .underline, color: .blue)))
        #expect(plan[1].rects.count == 2)

        let text = AnnotatedPDFExport.noteText(note)
        #expect(text.hasPrefix("my thought"))
        #expect(text.contains("译文：译文内容"))
        #expect(text.contains("原文：「the quote」"))

        let page = CGRect(x: 0, y: 0, width: 612, height: 792)
        let beside = AnnotatedPDFExport.noteIconRect(anchor: CGRect(x: 50, y: 400, width: 300, height: 14), pageBounds: page)
        #expect(beside.minX == 354)
        let atEdge = AnnotatedPDFExport.noteIconRect(anchor: CGRect(x: 50, y: 400, width: 560, height: 14), pageBounds: page)
        #expect(atEdge.maxX == 610)
        let atTop = AnnotatedPDFExport.noteIconRect(anchor: CGRect(x: 50, y: 785, width: 100, height: 14), pageBounds: page)
        #expect(atTop.maxY <= 790)

        #expect(AnnotatedPDFExport.suggestedFileName(for: URL(fileURLWithPath: "/a/Deep Learning.pdf"))
            == "Deep Learning（批注）.pdf")
    }

    // MARK: Writing the copy

    @Test func exportWritesStandardAnnotationsAndLeavesTheOriginalAlone() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pdfURL = dir.appendingPathComponent("Book.pdf")
        try makePDF([["Attention is all you need.", "Second line of text."], ["Page two words."]], to: pdfURL)
        let originalBytes = try Data(contentsOf: pdfURL)
        let store = NoteStore(storageURL: dir.appendingPathComponent("notes.json"))
        let r = Reader(notes: store)
        r.markPreferences = isolatedPreferences()
        let w = host(r)
        let space = try #require(w.contentView as? ReadingWorkspace)
        try r.open(pdfURL)
        let page0 = try #require(r.view.document?.page(at: 0))
        let page1 = try #require(r.view.document?.page(at: 1))

        // Nothing marked yet: nothing to export.
        #expect(throws: AnnotatedPDFExportError.nothingToExport) {
            try r.exportAnnotatedCopy(to: dir.appendingPathComponent("empty.pdf"))
        }

        try select("all you need", on: page0, in: r)
        r.markSelection(as: MarkKind(style: .highlight, color: .green), undoManager: w.undoManager)
        try select("Second line", on: page0, in: r)
        r.markSelection(as: MarkKind(style: .strikeout, color: .pink), undoManager: w.undoManager)
        try select("Page two", on: page1, in: r)
        w.composeNote()
        space.panel.noteComposer.setThought("第二页的想法")
        space.panel.noteComposer.submit()
        #expect(store.notes.count == 1)

        // The original can never be the destination.
        #expect(throws: AnnotatedPDFExportError.wouldOverwriteOriginal) {
            try r.exportAnnotatedCopy(to: pdfURL)
        }

        let out = dir.appendingPathComponent(AnnotatedPDFExport.suggestedFileName(for: pdfURL))
        let summary = try r.exportAnnotatedCopy(to: out)
        #expect(summary.markCount == 2)
        #expect(summary.noteCount == 1)
        #expect(summary.skippedNoteCount == 0)
        #expect(try Data(contentsOf: pdfURL) == originalBytes, "the original file is untouched")
        #expect(!(try FileManager.default.contentsOfDirectory(atPath: dir.path)).contains { $0.contains(".ddreader-") },
                "no staging file left behind")

        // Reopen the copy the way another app would.
        let copy = try #require(PDFDocument(url: out))
        let annots0 = try #require(copy.page(at: 0)).annotations
        let annots1 = try #require(copy.page(at: 1)).annotations
        let highlight = try #require(annots0.first { Self.isType($0, .highlight) })
        let strike = try #require(annots0.first { Self.isType($0, .strikeOut) })
        let sticky = try #require(annots1.first { Self.isType($0, .text) })
        #expect(highlight.userName == AnnotatedPDFExport.author)
        #expect((highlight.quadrilateralPoints?.count ?? 0) >= 4)
        #expect(strike.userName == AnnotatedPDFExport.author)
        #expect(sticky.contents?.contains("第二页的想法") == true)
        #expect(sticky.contents?.contains("Page two") == true)
        #expect(!annots0.contains { HighlightRenderer.isHighlightAnnotation($0) },
                "on-screen marks of the open document are not what gets written")

        // Exporting again replaces the earlier copy instead of failing.
        let again = try r.exportAnnotatedCopy(to: out)
        #expect(again.markCount == 2)
        let recopy = try #require(PDFDocument(url: out))
        #expect(try #require(recopy.page(at: 0)).annotations.count == annots0.count)
    }
}
