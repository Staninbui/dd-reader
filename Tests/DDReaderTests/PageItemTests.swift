import AppKit
import PDFKit
import Testing
@testable import DDReader

@MainActor
@Suite(.exclusive)
struct PageItemTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DD-pageitems-\(UUID().uuidString)", isDirectory: true)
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

    /// `PDFAnnotation.type` reads "Text" while the subtype's raw value is "/Text".
    private static func isType(_ annotation: PDFAnnotation, _ subtype: PDFAnnotationSubtype) -> Bool {
        func bare(_ name: String?) -> String { (name ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/")) }
        return bare(annotation.type) == bare(subtype.rawValue)
    }

    /// Ends the current undo group, as the next event would in the app.
    private func nextEventTick() {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005))
    }

    private func onScreen(_ id: UUID, on page: PDFPage) -> [PDFAnnotation] {
        page.annotations.filter { PageItemRenderer.itemID(for: $0) == id.uuidString }
    }

    /// Types into the open editor and closes it the way ⌘↩ does.
    private func write(_ text: String, in r: Reader) throws {
        let editor = try #require(r.pageItemEditor)
        editor.textView.string = text
        editor.finish()
    }

    private func openBook(_ dir: URL, pages: [[String]] = [["Attention is all you need.", "Second line of text."]])
        throws -> (Reader, ReadingWindow, NoteStore, URL) {
        _ = NSApplication.shared
        let pdfURL = dir.appendingPathComponent("Book.pdf")
        try makePDF(pages, to: pdfURL)
        let store = NoteStore(storageURL: dir.appendingPathComponent("notes.json"))
        let r = Reader(notes: store)
        let w = host(r)
        try r.open(pdfURL)
        return (r, w, store, pdfURL)
    }

    // MARK: Model and layout

    @Test func olderLibrariesHaveNoPageItemsAndItemsSurviveAReload() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("notes.json")
        try Data(#"{"version":1,"documents":{},"highlights":[],"notes":[],"drafts":[]}"#.utf8).write(to: url)
        let store = NoteStore(storageURL: url)
        store.load()
        #expect(store.lastLoadIssue == nil)
        #expect(store.pageItems.isEmpty)

        let sticky = PageItem(documentFingerprint: "fp", pageIndex: 0, kind: .sticky,
                              frame: CGRect(x: 10, y: 20, width: 22, height: 22), text: "看这里")
        let box = PageItem(documentFingerprint: "fp", pageIndex: 1, kind: .textBox,
                           frame: CGRect(x: 50, y: 300, width: 200, height: 40), text: "Key idea", colorName: "blue")
        let other = PageItem(documentFingerprint: "other", pageIndex: 0, kind: .sticky,
                             frame: CGRect(x: 1, y: 1, width: 22, height: 22), text: "x")
        store.upsertPageItem(sticky, displayName: "Book.pdf", pageCount: 2, lastPath: "/b.pdf")
        store.upsertPageItem(box)
        store.upsertPageItem(other)
        store.upsertPageItem(sticky, at: 0)
        #expect(store.pageItems.map(\.id) == [sticky.id, box.id, other.id], "upserting an existing id replaces in place")

        let reloaded = NoteStore(storageURL: url)
        reloaded.load()
        let back = reloaded.pageItems(for: "fp")
        #expect(back.map(\.id) == [sticky.id, box.id])
        #expect(back.map(\.text) == ["看这里", "Key idea"])
        #expect(back.map(\.kind) == [.sticky, .textBox])
        #expect(back.first?.frame == sticky.frame)
        #expect(back.last?.color == .blue)

        let removed = try #require(reloaded.removePageItem(id: box.id))
        #expect(removed.index == 1)
        reloaded.upsertPageItem(removed.item, at: removed.index)
        #expect(reloaded.pageItems.map(\.id) == [sticky.id, box.id, other.id])
    }

    @Test func layoutKeepsItemsOnThePageAndTextBoxesGrowDownward() {
        let page = CGRect(x: 0, y: 0, width: 612, height: 792)
        let corner = PageItemLayout.stickyFrame(centeredAt: CGPoint(x: 611, y: 791), page: page)
        #expect(corner.maxX <= 610 && corner.maxY <= 790)
        #expect(corner.width == PageItemLayout.stickySize)

        let pushed = PageItemLayout.clamp(CGRect(x: -40, y: -40, width: 100, height: 50), to: page)
        #expect(pushed.origin == CGPoint(x: 2, y: 2))
        #expect(pushed.size == CGSize(width: 100, height: 50))
        let huge = PageItemLayout.clamp(CGRect(x: 0, y: 0, width: 2000, height: 50), to: page)
        #expect(huge.width == 608)

        let one = PageItemLayout.textBoxFrame(topLeft: CGPoint(x: 100, y: 500), text: "Short", page: page)
        let three = PageItemLayout.textBoxFrame(topLeft: CGPoint(x: 100, y: 500),
                                                text: "Line one\nLine two\nLine three", page: page)
        #expect(one.maxY == 500 && three.maxY == 500, "the top edge stays put")
        #expect(three.height > one.height * 2)
        #expect(one.width == PageItemLayout.textBoxWidth)
        let long = PageItemLayout.textBoxFrame(
            topLeft: CGPoint(x: 100, y: 500),
            text: String(repeating: "wrapping words ", count: 20), page: page)
        #expect(long.height > one.height * 2, "long text wraps inside the box width")

        #expect(PageItemLayout.fontName(for: "Attention") == "Helvetica")
        #expect(PageItemLayout.fontName(for: "注意力") == "PingFangSC-Regular")
    }

    // MARK: On the page

    @Test func addingEditingAndUndoingAStickyNote() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (r, w, store, _) = try openBook(dir)
        let page = try #require(r.view.document?.page(at: 0))

        // A new sticky note shows at once but is only saved once it has text.
        let draft = try #require(r.beginNewPageItem(.sticky, pageIndex: 0, at: CGPoint(x: 400, y: 700)))
        #expect(store.pageItems.isEmpty)
        #expect(onScreen(draft.id, on: page).count == 1)
        #expect(onScreen(draft.id, on: page).allSatisfy { Self.isType($0, .text) && !$0.shouldPrint })
        #expect(r.pageItemEditor?.itemID == draft.id)
        #expect(r.pageItemHit(pageIndex: 0, pagePoint: CGPoint(x: 400, y: 700))?.id == draft.id)

        try write("  回头查这个公式  \n", in: r)
        #expect(r.pageItemEditor == nil)
        let saved = try #require(store.pageItems.first)
        #expect(saved.text == "回头查这个公式")
        #expect(saved.kind == .sticky)
        #expect(onScreen(saved.id, on: page).first?.contents == "回头查这个公式")
        #expect(w.undoManager?.undoActionName == "添加便签")

        // Undo takes it off the page, redo puts it back.
        nextEventTick()
        w.undoManager?.undo()
        #expect(store.pageItems.isEmpty)
        #expect(onScreen(saved.id, on: page).isEmpty)
        w.undoManager?.redo()
        #expect(store.pageItems.map(\.id) == [saved.id])
        #expect(onScreen(saved.id, on: page).count == 1)

        // Editing changes the text, and undo brings the old text back.
        nextEventTick()
        r.editPageItem(id: saved.id)
        #expect(r.pageItemEditor?.textView.string == "回头查这个公式")
        try write("公式在第 3 页推导", in: r)
        #expect(store.pageItems.first?.text == "公式在第 3 页推导")
        #expect(w.undoManager?.undoActionName == "编辑便签")
        nextEventTick()
        w.undoManager?.undo()
        #expect(store.pageItems.first?.text == "回头查这个公式")
        #expect(onScreen(saved.id, on: page).first?.contents == "回头查这个公式")

        // Closing without a change registers nothing.
        nextEventTick()
        r.editPageItem(id: saved.id)
        try write("回头查这个公式", in: r)
        #expect(w.undoManager?.undoActionName == "添加便签", "the edit was undone; nothing new on top")
        #expect(w.undoManager?.redoActionName == "编辑便签", "no new action cleared the redo stack")

        // Recolor, then delete by clearing the text; both undo.
        nextEventTick()
        #expect(r.recolorPageItem(id: saved.id, to: .green, undoManager: w.undoManager))
        #expect(store.pageItems.first?.color == .green)
        #expect(!r.recolorPageItem(id: saved.id, to: .green, undoManager: w.undoManager))
        nextEventTick()
        r.editPageItem(id: saved.id)
        try write("   ", in: r)
        #expect(store.pageItems.isEmpty)
        #expect(onScreen(saved.id, on: page).isEmpty)
        #expect(w.undoManager?.undoActionName == "删除便签")
        nextEventTick()
        w.undoManager?.undo()
        #expect(store.pageItems.first?.color == .green)
        #expect(onScreen(saved.id, on: page).count == 1)
    }

    /// The typing must not stay in the window's list: its text view is gone with the editor, and
    /// undoing it then crashed the app.
    @Test func undoingPastANewItemNeverReachesItsClosedEditor() throws {
        for kind in PageItemKind.allCases {
            let dir = try makeTempDir()
            defer { try? FileManager.default.removeItem(at: dir) }
            let (r, w, store, _) = try openBook(dir)
            // The editor only opens over a window that is on screen.
            w.orderFront(nil)
            defer { w.orderOut(nil) }
            let undo = try #require(w.undoManager)
            try autoreleasepool {
                _ = try #require(r.beginNewPageItem(kind, pageIndex: 0, at: CGPoint(x: 300, y: 600)))
                let editor = try #require(r.pageItemEditor)
                #expect(editor.isShown)
                let text = editor.textView
                #expect(text.undoManager != nil && text.undoManager !== undo)
                // As the keyboard does it, so that the typing is a step to take back.
                for word in ["灯塔", "报告"] {
                    text.insertText(word, replacementRange: NSRange(location: NSNotFound, length: 0))
                    text.breakUndoCoalescing()
                    // One event ends here. Else all of it is a single step, and the second undo
                    // never comes to the typing.
                    nextEventTick()
                }
                #expect(text.undoManager?.canUndo == true)
                editor.finish()
            }
            nextEventTick()
            #expect(store.pageItems.first?.text == "灯塔报告")
            undo.undo()
            #expect(store.pageItems.isEmpty)
            // Where the typing is in this list, this is what crashed.
            if undo.canUndo { undo.undo() }
            #expect(!undo.canUndo, "writing it was one step, and the typing is not another")
            #expect(store.pageItems.isEmpty)
            undo.redo()
            #expect(store.pageItems.first?.text == "灯塔报告")
        }
    }

    @Test func anEmptyNewTextBoxGoesAwayAndAWrittenOneFitsItsText() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (r, w, store, _) = try openBook(dir)
        let page = try #require(r.view.document?.page(at: 0))

        let empty = try #require(r.beginNewPageItem(.textBox, pageIndex: 0, at: CGPoint(x: 300, y: 400)))
        try write("", in: r)
        #expect(store.pageItems.isEmpty)
        #expect(onScreen(empty.id, on: page).isEmpty)
        #expect(w.undoManager?.canUndo != true, "nothing to undo for a box that was never written")

        let box = try #require(r.beginNewPageItem(.textBox, pageIndex: 0, at: CGPoint(x: 300, y: 400)))
        #expect(onScreen(box.id, on: page).allSatisfy { Self.isType($0, .freeText) })
        try write("Self-attention\nreplaces recurrence", in: r)
        let saved = try #require(store.pageItems.first)
        #expect(saved.kind == .textBox)
        #expect(saved.frame.cgRect.maxY == 400, "top-left stays where it was placed")
        #expect(saved.frame.cgRect.height > box.frame.cgRect.height, "two lines are taller than an empty box")
        #expect(onScreen(saved.id, on: page).first?.contents == "Self-attention\nreplaces recurrence")
        #expect(w.undoManager?.undoActionName == "添加文本框")

        // Starting another item saves the one being written.
        let next = try #require(r.beginNewPageItem(.sticky, pageIndex: 0, at: CGPoint(x: 100, y: 100)))
        r.pageItemEditor?.textView.string = "先存下"
        r.beginNewPageItem(.textBox, pageIndex: 0, at: CGPoint(x: 100, y: 200))
        #expect(store.pageItems.contains { $0.id == next.id && $0.text == "先存下" })
    }

    @Test func draggingMovesAndClickingEdits() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (r, w, store, _) = try openBook(dir)
        let view = r.view
        let page = try #require(view.document?.page(at: 0))
        let center = CGPoint(x: 160, y: 650)
        r.beginNewPageItem(.sticky, pageIndex: 0, at: center)
        try write("拖我", in: r)
        let item = try #require(store.pageItems.first)
        nextEventTick()

        func send(_ type: NSEvent.EventType, _ pagePoint: CGPoint, clickCount: Int = 1) throws {
            let local = view.convert(pagePoint, from: page)
            try #require(view.bounds.contains(local))
            w.sendEvent(try #require(NSEvent.mouseEvent(
                with: type, location: view.convert(local, to: nil), modifierFlags: [], timestamp: 0,
                windowNumber: w.windowNumber, context: nil, eventNumber: 1, clickCount: clickCount, pressure: 1)))
        }

        // Press, drag 60 points left and 40 down, release: the note moves with the pointer.
        let scale = view.scaleFactor
        let target = CGPoint(x: center.x - 60, y: center.y - 40)
        try send(.leftMouseDown, center)
        try send(.leftMouseDragged, CGPoint(x: center.x - 30, y: center.y - 20))
        let live = try #require(onScreen(item.id, on: page).first).bounds
        #expect(abs(live.midX - (center.x - 30)) < 2 / scale + 1)
        #expect(store.pageItems.first?.frame == item.frame, "not saved until released")
        try send(.leftMouseUp, target)
        let moved = try #require(store.pageItems.first).frame.cgRect
        #expect(abs(moved.midX - target.x) < 2 / scale + 1)
        #expect(abs(moved.midY - target.y) < 2 / scale + 1)
        #expect(w.undoManager?.undoActionName == "移动便签")
        #expect(r.pageItemEditor == nil, "a drag does not open the editor")
        #expect(view.currentSelection == nil, "pressing a note does not start a text selection")

        nextEventTick()
        w.undoManager?.undo()
        #expect(store.pageItems.first?.frame == item.frame)
        #expect(onScreen(item.id, on: page).first?.bounds == item.frame.cgRect)

        // A click without moving opens the editor.
        try send(.leftMouseDown, center)
        try send(.leftMouseUp, center)
        #expect(r.pageItemEditor?.itemID == item.id)
        r.finishPageItemEditing()
    }

    @Test func contextMenusAddEditRecolorAndDelete() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (r, w, store, _) = try openBook(dir)
        let view = r.view
        let page = try #require(view.document?.page(at: 0))

        func rightClick(_ pagePoint: CGPoint) throws -> NSMenu {
            let local = view.convert(pagePoint, from: page)
            let event = try #require(NSEvent.mouseEvent(
                with: .rightMouseDown, location: view.convert(local, to: nil), modifierFlags: [], timestamp: 0,
                windowNumber: w.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 1))
            return try #require(view.menu(for: event))
        }
        func run(_ item: NSMenuItem) throws {
            NSApp.sendAction(try #require(item.action), to: item.target, from: item)
        }

        // A bare spot offers both kinds first, and keeps PDFKit's own items.
        let spot = CGPoint(x: 300, y: 500)
        let blank = try rightClick(spot)
        #expect(blank.items.prefix(2).map(\.title) == ["在这里加便签", "在这里加文本框"])
        #expect(blank.items.contains { $0.action == #selector(PDFView.zoomIn(_:)) })
        try run(blank.items[1])
        let pending = try #require(r.pendingPageItem)
        #expect(pending.kind == .textBox)
        #expect(pending.frame.cgRect.minX == spot.x && pending.frame.cgRect.maxY == spot.y)
        try write("menu box", in: r)
        let box = try #require(store.pageItems.first)

        // On the item: edit, the five colors with its own checked, delete.
        let inside = CGPoint(x: box.frame.cgRect.midX, y: box.frame.cgRect.midY)
        let menu = try rightClick(inside)
        #expect(menu.items.map(\.title).filter { !$0.isEmpty } == ["编辑文本框", "颜色", "删除文本框"])
        let colors = try #require(menu.items.first { $0.title == "颜色" }?.submenu).items
        #expect(colors.map(\.title) == MarkColor.allCases.map(\.title))
        #expect(colors.filter { $0.state == .on }.map(\.title) == ["黄色"])
        try run(try #require(colors.first { $0.title == "紫色" }))
        #expect(store.pageItems.first?.color == .purple)

        try run(try #require(try rightClick(inside).items.first { $0.title == "编辑文本框" }))
        #expect(r.pageItemEditor?.itemID == box.id)
        r.finishPageItemEditing()

        nextEventTick()
        try run(try #require(try rightClick(inside).items.first { $0.title == "删除文本框" }))
        #expect(store.pageItems.isEmpty)
        #expect(w.undoManager?.undoActionName == "删除文本框")
        nextEventTick()
        w.undoManager?.undo()
        #expect(store.pageItems.first?.color == .purple)

        // The menu bar command places a sticky note beside the selection.
        let str = try #require(page.string) as NSString
        view.currentSelection = try #require(page.selection(for: str.range(of: "all you need")))
        w.addStickyNote()
        let beside = try #require(r.pendingPageItem)
        let line = try #require(view.currentSelection?.bounds(for: page))
        #expect(beside.frame.cgRect.minX >= line.maxX)
        #expect(abs(beside.frame.cgRect.midY - line.midY) < 20)
        r.finishPageItemEditing()
    }

    @Test func itemsComeBackWhenTheBookIsOpenedAgain() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (r, _, store, pdfURL) = try openBook(dir)
        r.beginNewPageItem(.sticky, pageIndex: 0, at: CGPoint(x: 400, y: 600))
        r.pageItemEditor?.textView.string = "unsaved when the book closes"
        // Opening (another or the same) file saves what the editor holds first.
        try r.open(pdfURL)
        #expect(store.pageItems.count == 1)

        let r2 = Reader(notes: store)
        let w2 = host(r2)
        defer { withExtendedLifetime(w2) {} }
        try r2.open(pdfURL)
        let page = try #require(r2.view.document?.page(at: 0))
        let item = try #require(store.pageItems.first)
        #expect(onScreen(item.id, on: page).first?.contents == "unsaved when the book closes")
        #expect(page.annotations.filter { PageItemRenderer.isPageItemAnnotation($0) }.count == 1,
                "reopening does not draw it twice")
    }

    // MARK: Export

    @Test func exportWritesStickyNotesAndTextBoxesAsStandardAnnotations() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (r, _, store, pdfURL) = try openBook(dir, pages: [["Attention is all you need."], ["Page two words."]])
        let originalBytes = try Data(contentsOf: pdfURL)

        r.beginNewPageItem(.sticky, pageIndex: 0, at: CGPoint(x: 500, y: 700))
        try write("便签内容", in: r)
        r.beginNewPageItem(.textBox, pageIndex: 1, at: CGPoint(x: 60, y: 600))
        try write("Text box on page two", in: r)
        let boxID = try #require(store.pageItems.last).id
        #expect(r.recolorPageItem(id: boxID, to: .blue, undoManager: nil))
        // Still open in the editor when exporting: it goes in too.
        r.beginNewPageItem(.sticky, pageIndex: 1, at: CGPoint(x: 500, y: 100))
        r.pageItemEditor?.textView.string = "还在编辑"

        let out = dir.appendingPathComponent(AnnotatedPDFExport.suggestedFileName(for: pdfURL))
        let summary = try r.exportAnnotatedCopy(to: out)
        #expect(summary.markCount == 0 && summary.noteCount == 0)
        #expect(summary.stickyCount == 2)
        #expect(summary.textBoxCount == 1)
        #expect(summary.title == "已导出 0 处标记、0 条笔记、2 个便签、1 个文本框")
        #expect(try Data(contentsOf: pdfURL) == originalBytes, "the original file is untouched")

        let copy = try #require(PDFDocument(url: out))
        let annots0 = try #require(copy.page(at: 0)).annotations
        let annots1 = try #require(copy.page(at: 1)).annotations
        let sticky = try #require(annots0.first { Self.isType($0, .text) })
        #expect(sticky.contents == "便签内容")
        #expect(sticky.userName == AnnotatedPDFExport.author)
        let box = try #require(annots1.first { Self.isType($0, .freeText) })
        #expect(box.contents == "Text box on page two")
        #expect(box.userName == AnnotatedPDFExport.author)
        #expect(annots1.contains { Self.isType($0, .text) && $0.contents == "还在编辑" })
        #expect(!(annots0 + annots1).contains { PageItemRenderer.isPageItemAnnotation($0) },
                "screen copies are not what gets written")
    }

    /// Draws one annotation into a white bitmap at 3x; returns RGBA bytes.
    private func render(_ annotation: PDFAnnotation, scale: CGFloat = 3) throws -> [UInt8] {
        let b = annotation.bounds
        let width = Int((b.width * scale).rounded(.up)), height = Int((b.height * scale).rounded(.up))
        let ctx = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                         bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -b.minX, y: -b.minY)
        annotation.draw(with: .cropBox, in: ctx)
        let data = try #require(ctx.data)
        return Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: width * height * 4))
    }

    /// Pixels darker than the box's pastel paper: the text (and border).
    private func inkCount(_ pixels: [UInt8]) -> Int {
        stride(from: 0, to: pixels.count, by: 4).filter { Int(pixels[$0]) + Int(pixels[$0 + 1]) + Int(pixels[$0 + 2]) < 300 }.count
    }

    @Test func exportedTextBoxesLookTheSameInTheCopyAsOnTheScreen() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (r, _, store, pdfURL) = try openBook(dir)
        for (point, text) in [(CGPoint(x: 300, y: 500), "Hello box\n中文文本框"),
                              (CGPoint(x: 60, y: 300), "Plain English only box")] {
            r.beginNewPageItem(.textBox, pageIndex: 0, at: point)
            try write(text, in: r)
        }
        let out = dir.appendingPathComponent("copy.pdf")
        try r.exportAnnotatedCopy(to: out)
        let copy = try #require(PDFDocument(url: out)?.page(at: 0))

        for item in store.pageItems {
            // What the reader saw on screen, drawn by the app...
            let drawn = try render(PageItemRenderer.annotation(for: item))
            // ...against what the saved copy draws, the way 预览 or another PDFKit reader would.
            let saved = try #require(copy.annotations.first { Self.isType($0, .freeText) && $0.contents == item.text })
            let reread = try render(saved)
            #expect(drawn.count == reread.count)
            let ink = inkCount(drawn)
            #expect(ink > 200, "the box has visible text")
            var different = 0
            for i in stride(from: 0, to: min(drawn.count, reread.count), by: 4) {
                let delta = (0..<3).map { abs(Int(drawn[i + $0]) - Int(reread[i + $0])) }.max() ?? 0
                if delta > 60 { different += 1 }
            }
            #expect(different < ink / 10, "\(item.text): \(different) of \(ink) ink pixels differ in the saved copy")
        }
    }

    @Test func planSkipsEmptyAndOffPageItemsAndSummaryTitleKeepsTheOldWording() {
        let fp = "fp"
        let ok = PageItem(documentFingerprint: fp, pageIndex: 1, kind: .textBox,
                          frame: CGRect(x: 10, y: 600, width: 200, height: 30), text: "kept")
        let blank = PageItem(documentFingerprint: fp, pageIndex: 0, kind: .sticky,
                             frame: CGRect(x: 10, y: 10, width: 22, height: 22), text: "  ")
        let offPage = PageItem(documentFingerprint: fp, pageIndex: 5, kind: .sticky,
                               frame: CGRect(x: 10, y: 10, width: 22, height: 22), text: "gone")
        let plan = AnnotatedPDFExport.plan(marks: [], notes: [], pageItems: [ok, blank, offPage], pageCount: 2)
        #expect(plan == [ExportMark(pageIndex: 1, content: .pageItem(ok), rects: [ok.frame.cgRect])])

        let plain = AnnotatedPDFExportSummary(markCount: 4, noteCount: 1, skippedNoteCount: 0,
                                              fileURL: URL(fileURLWithPath: "/tmp/x.pdf"))
        #expect(plain.title == "已导出 4 处标记、1 条笔记")
    }
}
