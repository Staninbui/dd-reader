import AppKit
import Foundation
import PDFKit
import Testing
@testable import DDReader

@MainActor
@Suite(.exclusive)
struct LaterToUnderstandTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DD-P5-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private struct OutlineSpec {
        let title: String
        let pageIndex: Int?
        let y: CGFloat
        let children: [OutlineSpec]

        init(_ title: String, page: Int?, y: CGFloat = 760, children: [OutlineSpec] = []) {
            self.title = title
            self.pageIndex = page
            self.y = y
            self.children = children
        }
    }

    private func makePDF(pages: [[(text: String, y: CGFloat)]],
                         nestedOutline: [OutlineSpec],
                         to url: URL) throws {
        let doc = PDFDocument()
        let rect = CGRect(x: 0, y: 0, width: 612, height: 792)
        for (i, items) in pages.enumerated() {
            let data = NSMutableData()
            var box = rect
            let ctx = try #require(CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil))
            ctx.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            NSColor.white.setFill()
            rect.fill()
            for item in items {
                (item.text as NSString).draw(
                    at: CGPoint(x: 50, y: item.y),
                    withAttributes: [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor.black]
                )
            }
            NSGraphicsContext.restoreGraphicsState()
            ctx.endPDFPage()
            ctx.closePDF()
            let page = try #require(PDFDocument(data: data as Data)?.page(at: 0))
            doc.insert(page, at: i)
        }
        func buildNode(_ spec: OutlineSpec) throws -> PDFOutline {
            let node = PDFOutline()
            node.label = spec.title
            if let pageIndex = spec.pageIndex {
                let page = try #require(doc.page(at: pageIndex))
                node.destination = PDFDestination(page: page, at: CGPoint(x: 50, y: spec.y))
            }
            for (idx, childSpec) in spec.children.enumerated() {
                node.insertChild(try buildNode(childSpec), at: idx)
            }
            return node
        }
        if !nestedOutline.isEmpty {
            let root = PDFOutline()
            for (idx, spec) in nestedOutline.enumerated() {
                root.insertChild(try buildNode(spec), at: idx)
            }
            doc.outlineRoot = root
        }
        try #require(doc.write(to: url))
    }

    private func makePDF(pages: [[(text: String, y: CGFloat)]],
                         outline: [(title: String, pageIndex: Int, y: CGFloat)] = [],
                         to url: URL) throws {
        try makePDF(
            pages: pages,
            nestedOutline: outline.map { OutlineSpec($0.title, page: $0.pageIndex, y: $0.y) },
            to: url
        )
    }

    private func host(_ r: Reader, size: CGSize = CGSize(width: 960, height: 720)) -> ReadingWindow {
        let w = ReadingWindow(contentRect: CGRect(origin: CGPoint(x: 60, y: 60), size: size),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.reader = r
        NotificationCenter.default.removeObserver(w, name: NSApplication.didResignActiveNotification, object: nil)
        let session = DictionarySession(service: TestDictionary([:]), speaker: Speaker())
        w.contentView = ReadingWorkspace(reader: r, dictionary: session)
        w.contentView?.layoutSubtreeIfNeeded()
        return w
    }

    private func selectText(_ needle: String, on page: PDFPage, in reader: Reader) throws {
        let str = try #require(page.string) as NSString
        let range = str.range(of: needle)
        try #require(range.location != NSNotFound)
        let sel = try #require(page.selection(for: range))
        reader.view.currentSelection = sel
        reader.previewSelection()
    }

    private func nextEventTick() {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005))
    }

    private func laterOverlay(in view: ReadingView) -> LaterMarkOverlay? {
        view.subviews.compactMap { $0 as? LaterMarkOverlay }.first
    }

    private func hasVisibleLaterMarks(in view: ReadingView) -> Bool {
        guard let overlay = laterOverlay(in: view), !overlay.isHidden else { return false }
        return overlay.layer?.sublayers?.isEmpty == false
    }

    private func firstShapeLayer(in layer: CALayer?) -> CAShapeLayer? {
        guard let layer else { return nil }
        if let shape = layer as? CAShapeLayer { return shape }
        for sub in layer.sublayers ?? [] {
            if let found = firstShapeLayer(in: sub) { return found }
        }
        return nil
    }

    private func selectSidebarFilter(_ segment: Int, on sidebar: NotesSidebarView) {
        sidebar.filterControl.selectedSegment = segment
        sidebar.filterControl.sendAction(sidebar.filterControl.action, to: sidebar.filterControl.target)
    }

    private func renderedRows(in sidebar: NotesSidebarView) -> [NSView] {
        let table = sidebar.tableView
        let col = table.tableColumns.first
        return (0..<table.numberOfRows).compactMap { row in
            let view = table.delegate?.tableView?(table, viewFor: col, row: row)
            if let view {
                let height = table.delegate?.tableView?(table, heightOfRow: row) ?? 44
                let width = max(240, col?.width ?? 260)
                view.frame = CGRect(x: 0, y: 0, width: width, height: height)
                view.layoutSubtreeIfNeeded()
            }
            return view
        }
    }

    private func allSubviews(of root: NSView) -> [NSView] {
        root.subviews + root.subviews.flatMap { allSubviews(of: $0) }
    }

    private func findButton(matching text: String, in root: NSView) -> NSButton? {
        allSubviews(of: root).compactMap { $0 as? NSButton }.first { btn in
            !btn.isHidden && (btn.title == text || btn.accessibilityLabel() == text)
        }
    }

    private func allVisibleLabels(in root: NSView) -> [String] {
        allSubviews(of: root).compactMap { view in
            guard !view.isHidden, let field = view as? NSTextField else { return nil }
            let str = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            return str.isEmpty ? nil : str
        }
    }

    private func sampleSnapshot(_ quote: String, page: Int = 0, chapter: String? = nil,
                                printed: String? = nil, y: CGFloat = 700) -> SelectionSnapshot {
        SelectionSnapshot(
            pageIndex: page, printedPageLabel: printed, chapterTitle: chapter,
            rawQuote: quote, normalizedQuote: quote, prefix: "", suffix: "",
            lineRects: [CodableRect(CGRect(x: 50, y: y, width: 220, height: 14))],
            lineRanges: [CodableRange(NSRange(location: 0, length: quote.count))],
            columnFractionX: 0.3, columnSide: nil
        )
    }

    // MARK: - Acceptance #1: Silent capture (⌥⌘L), focus & scroll preservation, dedup, undo/redo

    @Test func shortcutMarksLaterSilentlyWithoutChangingFocusOrScroll() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let pdfURL = dir.appendingPathComponent("Silent.pdf")
        try makePDF(pages: [
            [
                (text: "Top introductory sentence on page one.", y: 720),
                (text: "Confusing theorem about gradient clipping.", y: 500),
                (text: "Trailing conclusion near bottom of page one.", y: 200)
            ],
            [(text: "Second page content.", y: 700)]
        ], to: pdfURL)

        let hashBefore = try ReadingHistory.fingerprint(of: pdfURL)
        let mtimeBefore = try FileManager.default.attributesOfItem(atPath: pdfURL.path)[.modificationDate] as? Date

        let notesURL = dir.appendingPathComponent("notes.json")
        let store = NoteStore(storageURL: notesURL)
        let r = Reader(notes: store)
        let w = host(r)
        defer { w.close() }
        let space = try #require(w.contentView as? ReadingWorkspace)
        try r.open(pdfURL)
        r.view.layoutDocumentView()

        // Zoom and scroll to a non-zero offset so scroll stability is meaningfully tested.
        r.fitsWidth = false
        r.view.scaleFactor = 1.6
        r.view.layoutDocumentView()
        let clip = try #require(r.view.documentView?.enclosingScrollView?.contentView)
        clip.scroll(to: NSPoint(x: 12, y: 140))
        clip.enclosingScrollView?.reflectScrolledClipView(clip)
        let scrollBefore = clip.bounds.origin

        let page = try #require(r.view.document?.page(at: 0))
        // Before selecting text, menu validation for ⌥⌘L must disable the item.
        let menuItem = NSMenuItem(title: tr("稍后弄懂"), action: #selector(ReadingWindow.markLaterToUnderstand), keyEquivalent: "l")
        menuItem.keyEquivalentModifierMask = [.command, .option]
        #expect(!w.validateMenuItem(menuItem))

        try selectText("Confusing theorem about gradient clipping.", on: page, in: r)
        w.makeFirstResponder(r.view)
        let responderBefore = w.firstResponder
        #expect(w.validateMenuItem(menuItem))

        // Invoke via ReadingWindow action (same target/selector as ⌥⌘L menu item).
        w.markLaterToUnderstand()
        nextEventTick()

        // 1. Note persisted as .pending with empty thought and nil answer.
        #expect(store.notes.count == 1)
        let created = try #require(store.notes.first)
        #expect(created.laterStatus == .pending)
        #expect(created.laterAnswer == nil)
        #expect(created.thought.isEmpty)
        #expect(created.source.rawQuote == "Confusing theorem about gradient clipping.")

        // 2. Focus, scroll, selection, and UI panels stay completely undisturbed (no modal/composer/sidebar jump).
        #expect(w.firstResponder === responderBefore)
        #expect(hypot(clip.bounds.origin.x - scrollBefore.x, clip.bounds.origin.y - scrollBefore.y) < 0.5)
        #expect(r.view.currentSelection?.string == "Confusing theorem about gradient clipping.")
        #expect(space.panel.noteComposer.isHidden)
        #expect(!space.panel.pinned)

        // 3. Faint wavy overlay appears synchronously on the PDFView without mutating the PDF file.
        let overlay = try #require(laterOverlay(in: r.view))
        #expect(!overlay.isHidden)
        #expect(overlay.layer?.sublayers?.isEmpty == false)
        #expect(overlay.hitTest(NSPoint(x: 20, y: 20)) == nil)
        #expect(!overlay.isAccessibilityElement())
        #expect(page.annotations.isEmpty)
        #expect(r.annotatedExportPlan().marks.isEmpty)
        #expect(try ReadingHistory.fingerprint(of: pdfURL) == hashBefore)
        #expect((try FileManager.default.attributesOfItem(atPath: pdfURL.path)[.modificationDate] as? Date) == mtimeBefore)

        // 4. Pressing ⌥⌘L again on the same selection does not duplicate the pending note.
        w.markLaterToUnderstand()
        #expect(store.notes.count == 1)

        // 5. An ordinary note at the same anchorKey does NOT block creating a later-to-understand note.
        let snap = try #require(r.currentSelectionSnapshot())
        let ordinary = try #require(r.saveNote(from: snap, thought: "普通笔记", translation: nil, translationSource: nil))
        #expect(ordinary.laterStatus == nil)
        #expect(store.notes.count == 2)

        // Undo deletes the newly created later note (and removes its wavy mark); Redo restores both.
        #expect(w.undoManager?.canUndo == true)
        w.undoManager?.undo()
        #expect(store.notes.map(\.id) == [ordinary.id])
        #expect(!hasVisibleLaterMarks(in: r.view))

        w.undoManager?.redo()
        #expect(store.notes.count == 2)
        #expect(store.notes.contains { $0.id == created.id && $0.laterStatus == .pending })
        #expect(hasVisibleLaterMarks(in: r.view))
    }

    // MARK: - Acceptance #2: Multi-chapter persistence across cold restart, chapter grouping & exact jump

    @Test func twoChaptersWithTwoItemsEachPersistAcrossRestartAndGroupByChapter() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let pdfURL = dir.appendingPathComponent("TwoChapters.pdf")
        try makePDF(
            pages: [
                [(text: "Chapter 1 Heading", y: 740), (text: "Ch1 first confusing concept.", y: 660), (text: "Ch1 second confusing concept.", y: 580)],
                [(text: "Chapter 2 Heading", y: 740), (text: "Ch2 first confusing concept.", y: 660), (text: "Ch2 second confusing concept.", y: 580)]
            ],
            outline: [
                (title: "Chapter 1", pageIndex: 0, y: 760),
                (title: "Chapter 2", pageIndex: 1, y: 760)
            ],
            to: pdfURL
        )

        let notesURL = dir.appendingPathComponent("notes.json")
        do {
            let store1 = NoteStore(storageURL: notesURL)
            let r1 = Reader(notes: store1)
            let w1 = host(r1)
            defer { w1.close() }
            try r1.open(pdfURL)
            let doc = try #require(r1.view.document)
            let p1 = try #require(doc.page(at: 0))
            let p2 = try #require(doc.page(at: 1))

            try selectText("Ch1 first confusing concept.", on: p1, in: r1)
            #expect(r1.markSelectionLater(undoManager: w1.undoManager) != nil)
            try selectText("Ch1 second confusing concept.", on: p1, in: r1)
            #expect(r1.markSelectionLater(undoManager: w1.undoManager) != nil)

            r1.jump("2")
            try selectText("Ch2 first confusing concept.", on: p2, in: r1)
            #expect(r1.markSelectionLater(undoManager: w1.undoManager) != nil)
            try selectText("Ch2 second confusing concept.", on: p2, in: r1)
            #expect(r1.markSelectionLater(undoManager: w1.undoManager) != nil)
            #expect(store1.notes.count == 4)
        }

        // Cold restart: new NoteStore, new Reader, new window.
        let store2 = NoteStore(storageURL: notesURL)
        store2.load()
        #expect(store2.notes.count == 4)

        let r2 = Reader(notes: store2)
        let w2 = host(r2)
        defer { w2.close() }
        let space2 = try #require(w2.contentView as? ReadingWorkspace)
        try r2.open(pdfURL)
        space2.showNotesSidebar()
        space2.layoutSubtreeIfNeeded()

        let sidebar = space2.notesSidebar
        #expect(sidebar.filterControl.label(forSegment: 1)?.contains("4") == true)

        // Switch to "稍后弄懂" filter -> grouped into Chapter 1 (2 items) and Chapter 2 (2 items).
        selectSidebarFilter(1, on: sidebar)
        space2.layoutSubtreeIfNeeded()

        #expect(sidebar.displayedNotes.map(\.source.rawQuote) == [
            "Ch1 first confusing concept.",
            "Ch1 second confusing concept.",
            "Ch2 first confusing concept.",
            "Ch2 second confusing concept."
        ])

        let rows = renderedRows(in: sidebar)
        // 2 section headers + 4 note cards = 6 rows.
        #expect(rows.count == 6)
        let header0Texts = allVisibleLabels(in: rows[0])
        let header3Texts = allVisibleLabels(in: rows[3])
        #expect(header0Texts.contains { $0.contains("Chapter 1") })
        #expect(header3Texts.contains { $0.contains("Chapter 2") })

        // Jumping to each item lands on its exact original page/position.
        r2.jump("2")
        try #require(r2.pageNumber == 2)
        let ch1Outcome = await r2.jumpToNote(sidebar.displayedNotes[0])
        #expect(ch1Outcome == .jumpedOriginal(pageIndex: 0))
        #expect(r2.pageNumber == 1)

        let ch2Outcome = await r2.jumpToNote(sidebar.displayedNotes[3])
        #expect(ch2Outcome == .jumpedOriginal(pageIndex: 1))
        #expect(r2.pageNumber == 2)
    }

    @Test func pureChapterGroupingKeepsSameNamedChaptersSeparateAndMatchesAnswersInSearch() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func makeLater(_ quote: String, page: Int, chapter: String?, answer: String? = nil) -> ReadingNote {
            ReadingNote(
                id: UUID(), documentFingerprint: "fp", documentTitle: "Book.pdf", pageCount: 20,
                source: sampleSnapshot(quote, page: page, chapter: chapter),
                thought: "", translation: nil, translationSource: nil,
                createdAt: now, updatedAt: now, laterStatus: .pending, laterAnswer: answer
            )
        }

        let n1 = makeLater("Q1", page: 1, chapter: "Exercises", answer: "Eigenvalue check")
        let n2 = makeLater("Q2", page: 4, chapter: "Exercises")
        let n3 = makeLater("Q3", page: 6, chapter: nil)

        // Distinct chapter keys with identical titles ("Exercises" in Ch 1 vs Ch 2) MUST stay separate sections.
        let sections = NoteOrdering.groupLaterNotes([n1, n2, n3], hasOutline: true) { note in
            if note.id == n1.id { return ("0|Exercises", "Exercises") }
            if note.id == n2.id { return ("1|Exercises", "Exercises") }
            return nil
        }
        #expect(sections.count == 3)
        #expect(sections[0].title == "Exercises")
        #expect(sections[0].entries.compactMap(\.readingNote).map(\.id) == [n1.id])
        #expect(sections[1].title == "Exercises")
        #expect(sections[1].entries.compactMap(\.readingNote).map(\.id) == [n2.id])
        #expect(sections[2].title == tr("未分章"))
        #expect(sections[2].entries.compactMap(\.readingNote).map(\.id) == [n3.id])

        // Search query matches laterAnswer as well.
        #expect(NoteOrdering.matchesQuery(n1, query: "eigenvalue"))
        #expect(!NoteOrdering.matchesQuery(n2, query: "eigenvalue"))
    }

    // MARK: - Acceptance #3: Write answer, resolve (hides from pending & removes page mark), reopen, undo/redo, 280pt 4-lang layout

    @Test func writeAnswerMarkResolvedDisappearsAndReopenRestoresWithAnswer() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let pdfURL = dir.appendingPathComponent("ResolveReopen.pdf")
        try makePDF(pages: [[(text: "Why does batch normalization stabilize training?", y: 680)]], to: pdfURL)

        let store = NoteStore(storageURL: dir.appendingPathComponent("notes.json"))
        let r = Reader(notes: store)
        let w = host(r)
        defer { w.close() }
        let space = try #require(w.contentView as? ReadingWorkspace)
        try r.open(pdfURL)
        space.sidebarWidth = 280
        space.showNotesSidebar()
        space.layoutSubtreeIfNeeded()

        let page = try #require(r.view.document?.page(at: 0))
        try selectText("Why does batch normalization stabilize training?", on: page, in: r)
        let marked = try #require(r.markSelectionLater(undoManager: w.undoManager))
        #expect(laterOverlay(in: r.view)?.layer?.sublayers?.isEmpty == false)

        let sidebar = space.notesSidebar
        selectSidebarFilter(1, on: sidebar)
        space.layoutSubtreeIfNeeded()
        #expect(sidebar.displayedNotes.map(\.id) == [marked.id])

        // Whitespace-only edit on an empty answer is a strict no-op (no undo step added).
        let undoCountBeforeNoOp = store.writeCount
        r.updateLaterAnswer(id: marked.id, answer: "   \n\t ", undoManager: w.undoManager)
        #expect(store.writeCount == undoCountBeforeNoOp)
        #expect(store.notes.first?.laterAnswer == nil)
        #expect(w.undoManager?.undoActionName == tr("标为稍后弄懂"))

        // Write an answer using the inline editor in .answer mode.
        sidebar.beginEditing(noteID: marked.id, mode: .answer)
        space.layoutSubtreeIfNeeded()
        let editTV = try #require(sidebar.activeEditTextView)
        #expect(editTV.undoManager !== w.undoManager)
        editTV.string = "因为它减少了内部协变量偏移并平滑了损失曲面。"
        sidebar.commitActiveEdit()
        space.layoutSubtreeIfNeeded()
        #expect(store.notes.first?.laterAnswer == "因为它减少了内部协变量偏移并平滑了损失曲面。")

        // Click "已弄懂" in the card -> disappears from "稍后弄懂" AND removes wavy page mark.
        let pendingRows = renderedRows(in: sidebar)
        let resolveBtn = try #require(pendingRows.compactMap { findButton(matching: tr("已弄懂"), in: $0) }.first)
        resolveBtn.performClick(nil)
        space.layoutSubtreeIfNeeded()

        #expect(store.notes.first?.laterStatus == .resolved)
        #expect(sidebar.displayedNotes.isEmpty)
        #expect(!sidebar.emptyLabel.isHidden)
        #expect(!hasVisibleLaterMarks(in: r.view))

        // Switch to "已弄懂" filter -> item & written answer are present.
        selectSidebarFilter(2, on: sidebar)
        space.layoutSubtreeIfNeeded()
        #expect(sidebar.displayedNotes.map(\.id) == [marked.id])
        let resolvedRows = renderedRows(in: sidebar)
        let cardTexts = resolvedRows.flatMap { allVisibleLabels(in: $0) }
        #expect(cardTexts.contains { $0.contains("因为它减少了内部协变量偏移并平滑了损失曲面。") })

        // Verify narrow 280pt sidebar fit across all 4 languages (both resolved and pending cards + filterControl).
        for language in AppLanguage.allCases {
            AppLanguage.$forNow.withValue(language) {
                sidebar.reload()
                space.layoutSubtreeIfNeeded()
                #expect(sidebar.bounds.width <= 281)
                let filterInSidebar = sidebar.convert(sidebar.filterControl.bounds, from: sidebar.filterControl)
                #expect(sidebar.bounds.insetBy(dx: -0.5, dy: -0.5).contains(filterInSidebar),
                        "filterControl clipped in \(language): \(filterInSidebar) vs \(sidebar.bounds)")
                for rowView in renderedRows(in: sidebar) {
                    for sub in allSubviews(of: rowView) where !sub.isHidden {
                        let rect = rowView.convert(sub.bounds, from: sub)
                        #expect(rowView.bounds.insetBy(dx: -0.5, dy: -0.5).contains(rect),
                                "clipped subview \(type(of: sub)) in \(language): \(rect) vs \(rowView.bounds)")
                    }
                }
            }
        }

        // Click "重新打开" -> returns to "稍后弄懂", restores wavy mark, AND keeps answer intact!
        let reopenBtn = try #require(renderedRows(in: sidebar).compactMap { findButton(matching: tr("重新打开"), in: $0) }.first)
        reopenBtn.performClick(nil)
        space.layoutSubtreeIfNeeded()

        #expect(store.notes.first?.laterStatus == .pending)
        #expect(store.notes.first?.laterAnswer == "因为它减少了内部协变量偏移并平滑了损失曲面。")
        #expect(laterOverlay(in: r.view)?.layer?.sublayers?.isEmpty == false)

        selectSidebarFilter(1, on: sidebar)
        space.layoutSubtreeIfNeeded()
        #expect(sidebar.displayedNotes.map(\.id) == [marked.id])

        // Reopen again via markSelectionLater when already resolved preserves thought & answer and can be undone.
        r.setLaterStatus(id: marked.id, status: .resolved, undoManager: w.undoManager)
        #expect(store.notes.first?.laterStatus == .resolved)
        try selectText("Why does batch normalization stabilize training?", on: page, in: r)
        let reopenedViaShortcut = try #require(r.markSelectionLater(undoManager: w.undoManager))
        #expect(reopenedViaShortcut.id == marked.id)
        #expect(reopenedViaShortcut.laterStatus == .pending)
        #expect(reopenedViaShortcut.laterAnswer == "因为它减少了内部协变量偏移并平滑了损失曲面。")

        // Undo reopen -> back to .resolved; Undo resolve -> back to .pending.
        w.undoManager?.undo()
        #expect(store.notes.first?.laterStatus == .resolved)
        w.undoManager?.undo()
        #expect(store.notes.first?.laterStatus == .pending)
    }

    // MARK: - Acceptance #4: Outline-free PDF groups by page & works offline

    @Test func outlineFreePDFGroupsByPageAndWorksOffline() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let pdfURL = dir.appendingPathComponent("NoOutline.pdf")
        try makePDF(pages: [
            [(text: "Page one confusing point.", y: 680)],
            [(text: "Page two filler.", y: 680)],
            [(text: "Page three confusing point.", y: 680)]
        ], outline: [], to: pdfURL)

        let notesURL = dir.appendingPathComponent("notes.json")
        let store = NoteStore(storageURL: notesURL)
        let r = Reader(notes: store)
        let w = host(r)
        defer { w.close() }
        let space = try #require(w.contentView as? ReadingWorkspace)
        try r.open(pdfURL)
        let doc = try #require(r.view.document)
        try #require(doc.outlineRoot == nil)

        try selectText("Page one confusing point.", on: try #require(doc.page(at: 0)), in: r)
        let n1 = try #require(r.markSelectionLater(undoManager: nil))
        r.jump("3")
        try selectText("Page three confusing point.", on: try #require(doc.page(at: 2)), in: r)
        let n3 = try #require(r.markSelectionLater(undoManager: nil))

        let fp = try #require(r.currentFingerprint)
        space.showNotesSidebar()
        selectSidebarFilter(1, on: space.notesSidebar)
        space.layoutSubtreeIfNeeded()

        let rows = renderedRows(in: space.notesSidebar)
        #expect(rows.count == 4) // 2 page headers + 2 cards
        #expect(allVisibleLabels(in: rows[0]).contains { $0.contains(tr("第 1 页")) })
        #expect(allVisibleLabels(in: rows[2]).contains { $0.contains(tr("第 3 页")) })

        // Pure grouping by page keeps same-page notes together and uses printed page label when available.
        let now = Date()
        let p0a = ReadingNote(id: UUID(), documentFingerprint: fp, documentTitle: "NoOutline.pdf", pageCount: 3,
                              source: sampleSnapshot("A", page: 0, printed: "iv", y: 700),
                              thought: "", translation: nil, translationSource: nil, createdAt: now, updatedAt: now, laterStatus: .pending)
        let p0b = ReadingNote(id: UUID(), documentFingerprint: fp, documentTitle: "NoOutline.pdf", pageCount: 3,
                              source: sampleSnapshot("B", page: 0, printed: nil, y: 600),
                              thought: "", translation: nil, translationSource: nil, createdAt: now, updatedAt: now, laterStatus: .pending)
        let p2 = ReadingNote(id: UUID(), documentFingerprint: fp, documentTitle: "NoOutline.pdf", pageCount: 3,
                             source: sampleSnapshot("C", page: 2, printed: nil, y: 650),
                             thought: "", translation: nil, translationSource: nil, createdAt: now, updatedAt: now, laterStatus: .pending)
        let pageSections = NoteOrdering.groupLaterNotes([p0a, p0b, p2], hasOutline: false)
        #expect(pageSections.count == 2)
        #expect(pageSections[0].title == tr("第 1 页 · 印刷页 iv"))
        #expect(pageSections[0].entries.count == 2)
        #expect(pageSections[1].title == tr("第 3 页"))
        #expect(pageSections[1].entries.count == 1)

        // Offline mode: a fresh Reader with NO open PDF still displays and groups offline notes.
        let offlineStore = NoteStore(storageURL: notesURL)
        offlineStore.load()
        let offlineReader = Reader(notes: offlineStore)
        let offlineWin = host(offlineReader)
        defer { offlineWin.close() }
        let offlineSpace = try #require(offlineWin.contentView as? ReadingWorkspace)
        offlineSpace.showNotesSidebar()
        offlineSpace.notesSidebar.showOffline(fingerprint: fp)
        selectSidebarFilter(1, on: offlineSpace.notesSidebar)
        offlineSpace.layoutSubtreeIfNeeded()

        #expect(offlineSpace.notesSidebar.displayedNotes.map(\.id) == [n1.id, n3.id])
        let offlineRows = renderedRows(in: offlineSpace.notesSidebar)
        #expect(offlineRows.count == 4)
        #expect(allVisibleLabels(in: offlineRows[0]).contains { $0.contains(tr("第 1 页")) })
        #expect(allVisibleLabels(in: offlineRows[2]).contains { $0.contains(tr("第 3 页")) })
    }

    // MARK: - Acceptance #5: Legacy v1 / 1.8.0 notes.json compatibility

    @Test func legacyV1NotesJsonLoadsCleanlyWithoutDroppingFields() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let notesURL = dir.appendingPathComponent("notes.json")

        let noteID = UUID(uuidString: "AAAAAAAA-1111-2222-3333-444444444444")!
        let hlID = UUID(uuidString: "BBBBBBBB-1111-2222-3333-444444444444")!
        let draftID = UUID(uuidString: "CCCCCCCC-1111-2222-3333-444444444444")!
        let linkID = UUID(uuidString: "DDDDDDDD-1111-2222-3333-444444444444")!
        let itemID = UUID(uuidString: "EEEEEEEE-1111-2222-3333-444444444444")!

        let legacyJSON = """
        {
          "version": 1,
          "documents": {
            "fp-legacy": {
              "displayName": "LegacyBook.pdf",
              "pageCount": 120,
              "lastPath": "/tmp/LegacyBook.pdf",
              "updatedAt": "2026-10-01T10:00:00Z"
            }
          },
          "highlights": [
            {
              "id": "\(hlID.uuidString)",
              "documentFingerprint": "fp-legacy",
              "pageIndex": 2,
              "lineRects": [{"x": 40, "y": 600, "width": 180, "height": 14}],
              "pageRegions": [{
                "pageIndex": 2,
                "printedPageLabel": "3",
                "lineRects": [{"x": 40, "y": 600, "width": 180, "height": 14}],
                "lineRanges": [{"location": 10, "length": 15}]
              }],
              "colorName": "blue",
              "anchorKey": "p2|10:15|legacy highlight",
              "createdAt": "2026-10-01T10:00:00Z",
              "style": "underline"
            }
          ],
          "notes": [
            {
              "id": "\(noteID.uuidString)",
              "documentFingerprint": "fp-legacy",
              "documentTitle": "LegacyBook.pdf",
              "pageCount": 120,
              "source": {
                "pageIndex": 4,
                "printedPageLabel": "5",
                "chapterTitle": "Chapter 1",
                "rawQuote": "Legacy quote",
                "normalizedQuote": "Legacy quote",
                "prefix": "before ",
                "suffix": " after",
                "lineRects": [{"x": 50, "y": 500, "width": 150, "height": 14}],
                "lineRanges": [{"location": 0, "length": 12}],
                "columnFractionX": 0.25,
                "columnSide": "left",
                "pageRegions": [{
                  "pageIndex": 4,
                  "printedPageLabel": "5",
                  "lineRects": [{"x": 50, "y": 500, "width": 150, "height": 14}],
                  "lineRanges": [{"location": 0, "length": 12}]
                }],
                "recognized": true
              },
              "thought": "Legacy thought",
              "translation": "旧版译文",
              "translationSource": "Apple 设备端翻译",
              "createdAt": "2026-10-01T10:00:00Z",
              "updatedAt": "2026-10-01T10:05:00Z",
              "notionRecord": {
                "targetTitle": "Reading Notes",
                "dataSourceID": "ds-1",
                "remotePageID": "page-1",
                "pageURL": "https://notion.so/page-1",
                "sentAt": "2026-10-01T10:06:00Z",
                "status": "sent",
                "payloadHash": "abc123"
              }
            }
          ],
          "drafts": [
            {
              "id": "\(draftID.uuidString)",
              "documentFingerprint": "fp-legacy",
              "anchorKey": "p1|0:5|draft",
              "source": {
                "pageIndex": 1,
                "rawQuote": "draft",
                "normalizedQuote": "draft",
                "prefix": "",
                "suffix": "",
                "lineRects": [{"x": 40, "y": 700, "width": 60, "height": 14}],
                "lineRanges": [{"location": 0, "length": 5}],
                "columnFractionX": 0.2
              },
              "thought": "WIP",
              "includeTranslation": true,
              "isDraft": true,
              "updatedAt": "2026-10-01T10:07:00Z"
            }
          ],
          "documentLinks": [
            {
              "id": "\(linkID.uuidString)",
              "targetFingerprint": "fp-legacy",
              "sourceFingerprint": "fp-older",
              "migratedHighlightIDs": ["\(hlID.uuidString)"],
              "unmigratedHighlightCount": 0,
              "createdAt": "2026-10-01T10:08:00Z"
            }
          ],
          "pageItems": [
            {
              "id": "\(itemID.uuidString)",
              "documentFingerprint": "fp-legacy",
              "pageIndex": 0,
              "kind": "sticky",
              "colorName": "yellow",
              "frame": {"x": 80, "y": 640, "width": 22, "height": 22},
              "text": "Sticky note",
              "createdAt": "2026-10-01T10:09:00Z",
              "updatedAt": "2026-10-01T10:09:00Z"
            }
          ]
        }
        """
        try Data(legacyJSON.utf8).write(to: notesURL)

        let store = NoteStore(storageURL: notesURL)
        store.load()
        #expect(store.lastLoadIssue == nil)
        #expect(store.documents["fp-legacy"]?.displayName == "LegacyBook.pdf")
        #expect(store.highlights.count == 1)
        #expect(store.highlights.first?.style == .underline)
        #expect(store.highlights.first?.colorName == "blue")
        #expect(store.notes.count == 1)
        let loaded = try #require(store.notes.first)
        #expect(loaded.id == noteID)
        #expect(loaded.thought == "Legacy thought")
        #expect(loaded.translation == "旧版译文")
        #expect(loaded.translationSource == ReadingNote.appleTranslation)
        #expect(loaded.source.isRecognized)
        #expect(loaded.source.printedPageLabel == "5")
        #expect(loaded.source.chapterTitle == "Chapter 1")
        #expect(loaded.notionRecord?.status == .sent)
        #expect(loaded.notionRecord?.payloadHash == "abc123")
        #expect(loaded.laterStatus == nil)
        #expect(loaded.laterAnswer == nil)
        #expect(store.drafts.count == 1)
        #expect(store.documentLinks.count == 1)
        #expect(store.pageItems.count == 1)

        let hashBeforeSave = NoteStore.contentHash(for: loaded)
        store.saveNow()
        let savedText = try String(contentsOf: notesURL, encoding: .utf8)
        #expect(savedText.contains("\"version\" : 1"))
        #expect(!savedText.contains("laterStatus"))
        #expect(!savedText.contains("laterAnswer"))

        let reloaded = NoteStore(storageURL: notesURL)
        reloaded.load()
        #expect(reloaded.notes.first == loaded)
        #expect(NoteStore.contentHash(for: try #require(reloaded.notes.first)) == hashBeforeSave)

        // Corrupt JSON still triggers .corrupt backup and reports load issue.
        let corruptURL = dir.appendingPathComponent("corrupt.json")
        try Data("{broken".utf8).write(to: corruptURL)
        let corruptStore = NoteStore(storageURL: corruptURL)
        corruptStore.load()
        if case let .corruptData(backupURL) = corruptStore.lastLoadIssue {
            #expect(FileManager.default.fileExists(atPath: backupURL.path))
        } else {
            Issue.record("Expected corruptData backup issue")
        }
    }

    // MARK: - Overlay isolation, NightPages & WordMarks coexistence

    @Test func overlayIsolationNightModeAndWordMarksCoexistence() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let pdfURL = dir.appendingPathComponent("Coexist.pdf")
        try makePDF(pages: [[(text: "Gradient throughput stabilizes training.", y: 700)]], to: pdfURL)

        let vocab = VocabularyStore(storageURL: dir.appendingPathComponent("vocab.json"), debounceInterval: 0)
        vocab.record(term: "throughput", definition: "n. 吞吐量", source: "dict",
                     context: WordContext(documentFingerprint: "other", bookTitle: "B", pageIndex: 0,
                                          pageLabel: nil, sentence: "S", surface: "throughput", lookedUpAt: Date()))

        let suite = "DDReader-P5-Night-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); PageLight.marksAreDimmed = false }

        let store = NoteStore(storageURL: dir.appendingPathComponent("notes.json"))
        let r = Reader(notes: store)
        r.view.nightPages = NightPages(defaults: defaults)
        r.wordMarks.delay = 0
        r.wordMarks.start(with: vocab, dictionary: nil, choice: WordMarkChoice(defaults: defaults))

        let w = host(r)
        defer { w.close() }
        try r.open(pdfURL)
        r.view.layoutDocumentView()

        try await waitUntil {
            r.wordMarks.lines(onPage: 0)?.seen.isEmpty == false
        }

        let page = try #require(r.view.document?.page(at: 0))
        try selectText("Gradient throughput stabilizes training.", on: page, in: r)
        #expect(r.highlightCurrentSelection(undoManager: nil, kind: .defaultKind) != nil)
        #expect(r.markSelectionLater(undoManager: nil) != nil)

        // Selection and word lookup still work on the exact same text.
        try selectText("throughput", on: page, in: r)
        #expect(r.currentSelectionSnapshot()?.normalizedQuote == "throughput")

        let laterView = try #require(laterOverlay(in: r.view))
        let wordView = try #require(r.view.subviews.compactMap { $0 as? WordMarkOverlay }.first)
        let scroll = try #require(r.view.documentView?.enclosingScrollView)
        let laterIdx = try #require(r.view.subviews.firstIndex(of: laterView))
        let scrollIdx = try #require(r.view.subviews.firstIndex(of: scroll))
        #expect(laterIdx > scrollIdx)
        #expect(!laterView.isHidden && !wordView.isHidden)
        #expect(page.annotations.count == 1) // Only the highlight annotation; zero annotations from LaterMarks/WordMarks.
        #expect(r.annotatedExportPlan().marks.count == 1)

        // Wavy path helper produces a non-empty path along the bottom of line rects.
        let path = LaterMarks.wavyPath(under: [CGRect(x: 40, y: 700, width: 120, height: 14)])
        #expect(!path.isEmpty)
        #expect(abs(path.boundingBox.minY - 700) < 5)

        // Distinct colors for day and night, readable against white paper and PageLight.paper.
        let dayColor = try #require(LaterMarks.color(dimmed: false).usingColorSpace(.sRGB))
        let nightColor = try #require(LaterMarks.color(dimmed: true).usingColorSpace(.sRGB))
        #expect(dayColor != nightColor)
        #expect(dayColor != WordMarks.color(.seen, dimmed: false).usingColorSpace(.sRGB))

        // Toggle night mode: overlay updates color synchronously and stays outside scroll contentFilters.
        r.view.toggleNightPages()
        #expect(r.view.isDimmed)
        #expect(!laterView.isHidden)
        #expect(!scroll.contentFilters.isEmpty)
        #expect(laterView.contentFilters.isEmpty)
        let shape = try #require(firstShapeLayer(in: laterView.layer))
        let stroked = try #require(shape.strokeColor.flatMap(NSColor.init(cgColor:))?.usingColorSpace(.sRGB))
        #expect(abs(stroked.redComponent - nightColor.redComponent) < 0.02)
        #expect(abs(stroked.greenComponent - nightColor.greenComponent) < 0.02)
    }

    // MARK: - Acceptance #7: Companion chapter-end reminder & non-occlusion

    @Test func laterChapterReminderStateMachineEnforcesOncePerChapterAndForwardAdvance() {
        var reminder = LaterChapterReminder()

        // Seed on open emits nothing.
        reminder.seed(chapter: 0, title: "Ch 1", pageIndex: 0)
        #expect(reminder.currentChapter?.index == 0)
        #expect(reminder.lastPageIndex == 0)

        // Same chapter -> no reminder.
        #expect(reminder.checkTransition(toChapter: 0, title: "Ch 1", pageIndex: 1) { _, _ in 3 } == nil)

        // Zero unresolved items -> no reminder, and does NOT burn the key if items are added later.
        #expect(reminder.checkTransition(toChapter: 1, title: "Ch 2", pageIndex: 2) { _, _ in 0 } == nil)
        #expect(reminder.checkTransition(toChapter: 0, title: "Ch 1", pageIndex: 1) { _, _ in 2 } == nil) // backward jump never fires

        // Forward advance with 2 unresolved items -> fires once.
        let fired = reminder.checkTransition(toChapter: 1, title: "Ch 2", pageIndex: 2) { idx, _ in idx == 0 ? 2 : 0 }
        #expect(fired == ChapterReminder(chapterIndex: 0, chapterTitle: "Ch 1", unresolvedCount: 2))

        // Visiting Ch 1 again and advancing forward again -> must NOT fire a second time!
        #expect(reminder.checkTransition(toChapter: 0, title: "Ch 1", pageIndex: 1) { _, _ in 2 } == nil)
        #expect(reminder.checkTransition(toChapter: 1, title: "Ch 2", pageIndex: 2) { _, _ in 2 } == nil)

        // Document end fires once when advancing forward to the last page.
        #expect(reminder.checkDocumentEnd(currentPageIndex: 3, pageCount: 4) { idx, _ in idx == 1 ? 1 : 0 }
                == ChapterReminder(chapterIndex: 1, chapterTitle: "Ch 2", unresolvedCount: 1))
        #expect(reminder.checkDocumentEnd(currentPageIndex: 3, pageCount: 4) { _, _ in 1 } == nil)

        // Initial open on last page (prevPage >= currentPageIndex) never fires checkDocumentEnd.
        reminder.reset()
        reminder.seed(chapter: 1, title: "Ch 2", pageIndex: 3)
        #expect(reminder.checkDocumentEnd(currentPageIndex: 3, pageCount: 4) { _, _ in 2 } == nil)
    }

    @Test func companionReminderLineFormatsAllLanguagesLocally() {
        let simp = AppLanguage.$forNow.withValue(.simplified) {
            CompanionLine.laterReminderText(count: 2, language: .chinese)
        }
        let trad = AppLanguage.$forNow.withValue(.traditional) {
            CompanionLine.laterReminderText(count: 2, language: .chinese)
        }
        let ja = CompanionLine.laterReminderText(count: 2, language: .japanese)
        let enPlural = CompanionLine.laterReminderText(count: 3, language: .english)
        let enSingular = CompanionLine.laterReminderText(count: 1, language: .english)

        #expect(simp == "这章还有 2 处没弄懂。")
        #expect(trad == "這章還有 2 處沒弄懂。")
        #expect(ja.contains("2"))
        #expect(enPlural == "There are 3 things left to review in this chapter.")
        #expect(enSingular == "There is 1 thing left to review in this chapter.")
    }

    @Test func companionChapterEndReminderFiresOncePerChapterOnlyWhenEnabledAndNonOccluding() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let pdfURL = dir.appendingPathComponent("CompanionReminder.pdf")
        try makePDF(
            pages: [
                [(text: "Ch1 start.", y: 740), (text: "First hard point.", y: 650), (text: "Second hard point.", y: 560)],
                [(text: "Ch2 start.", y: 740), (text: "Clear text in chapter 2.", y: 650)],
                [(text: "Ch3 start.", y: 740), (text: "End of book.", y: 650)]
            ],
            outline: [
                (title: "Ch 1", pageIndex: 0, y: 760),
                (title: "Ch 2", pageIndex: 1, y: 760),
                (title: "Ch 3", pageIndex: 2, y: 760)
            ],
            to: pdfURL
        )

        let store = NoteStore(storageURL: dir.appendingPathComponent("notes.json"))
        let r = Reader(notes: store)
        let w = host(r, size: CGSize(width: 1000, height: 700))
        defer { w.close() }
        w.orderFront(nil)

        let suite = "DDReader-P5-Comp-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(CompanionVoiceMode.off.rawValue, forKey: "live2d.voice")
        defaults.set(CompanionInitiative.Frequency.off.rawValue, forKey: "live2d.initiative")
        defaults.set(CompanionLanguage.chinese.rawValue, forKey: Live2DPanelController.languageKey)

        let nowhere = dir.appendingPathComponent("no-ai")
        let panel = Live2DPanelController(
            library: Live2DLibrary(root: nowhere),
            pixels: PixelLibrary(root: nowhere),
            host: w,
            pdfView: r.view,
            defaults: defaults,
            aiSettings: AISettingsStore(storageURL: nowhere.appendingPathComponent("ai.json")),
            online: OnlineAccess(storageURL: nowhere.appendingPathComponent("online.json")),
            memory: UserMemoryStore(storageURL: nowhere.appendingPathComponent("memory.json"))
        )
        panel.glides = false
        panel.reader = r
        defer { panel.hide() }

        try r.open(pdfURL)
        let doc = try #require(r.view.document)
        let p0 = try #require(doc.page(at: 0))
        try selectText("First hard point.", on: p0, in: r)
        _ = r.markSelectionLater(undoManager: nil)
        try selectText("Second hard point.", on: p0, in: r)
        _ = r.markSelectionLater(undoManager: nil)

        // 1. Companion hidden -> advancing to Ch 2 MUST NOT open companion or speak.
        #expect(!panel.isShown)
        r.jump("2")
        #expect(!panel.isShown)
        #expect(!panel.bubble.isBusy)

        // 2. Open companion on Ch 1 -> advancing forward to Ch 2 immediately speaks local reminder (no AI/sleep).
        r.jump("1")
        panel.showWindow(nil)
        try r.open(pdfURL) // Re-seeds immediately on open.
        #expect(panel.isShown)
        #expect(!panel.bubble.isBusy)

        r.jump("2")
        #expect(panel.bubble.isBusy)
        #expect(panel.bubble.currentLine == "这章还有 2 处没弄懂。")

        // 3. Returning to Ch 1 and advancing again MUST NOT fire a second time for Ch 1.
        panel.bubble.hide()
        r.jump("1")
        r.jump("2")
        #expect(!panel.bubble.isBusy)

        // 4. Ch 2 has 0 unresolved items -> advancing to Ch 3 stays silent.
        r.jump("3")
        #expect(!panel.bubble.isBusy)

        // 5. Same-page / scroll-driven chapter transition fires reminder via scroll notification.
        let samePageURL = dir.appendingPathComponent("SamePageChapters.pdf")
        try makePDF(
            pages: [[
                (text: "Alpha top section.", y: 740),
                (text: "Alpha tricky item.", y: 690),
                (text: "Beta lower section.", y: 260),
                (text: "Beta body text.", y: 210)
            ]],
            outline: [
                (title: "Alpha", pageIndex: 0, y: 760),
                (title: "Beta", pageIndex: 0, y: 280)
            ],
            to: samePageURL
        )
        try r.open(samePageURL)
        r.fitsWidth = false
        r.view.scaleFactor = 2.0
        r.view.layoutDocumentView()
        let spPage = try #require(r.view.document?.page(at: 0))
        try selectText("Alpha tricky item.", on: spPage, in: r)
        _ = r.markSelectionLater(undoManager: nil)

        // Scroll past Beta's heading at y=280 so topY drops below 280 (PDFView documentView is flipped: y increases downward).
        let clip = try #require(r.view.documentView?.enclosingScrollView?.contentView)
        let bottomY = max(0, (r.view.documentView?.frame.height ?? 0) - clip.bounds.height)
        clip.scroll(to: NSPoint(x: 0, y: bottomY))
        clip.enclosingScrollView?.reflectScrolledClipView(clip)
        NotificationCenter.default.post(name: NSView.boundsDidChangeNotification, object: clip)
        #expect(panel.bubble.isBusy)
        #expect(panel.bubble.currentLine == "这章还有 1 处没弄懂。")
        panel.bubble.hide()

        // 6. Outline-free PDF never emits chapter-end reminders.
        let noOutlineURL = dir.appendingPathComponent("PlainPages.pdf")
        try makePDF(pages: [[(text: "P1", y: 700)], [(text: "P2", y: 700)]], outline: [], to: noOutlineURL)
        try r.open(noOutlineURL)
        r.jump("2")
        #expect(!panel.bubble.isBusy)

        // 7. Priority-ordered bubble avoidance & readingObstacles non-occlusion when currentSelection == nil.
        r.view.clearSelection()
        let screen = CGRect(x: 0, y: 0, width: 1400, height: 900)
        let tip = CGPoint(x: 700, y: 300)
        let size = CGSize(width: 240, height: 80)
        let floating = CGRect(x: 700, y: 280, width: 320, height: 220) // Blocks .left side
        let reading = CGRect(x: 440, y: 280, width: 280, height: 120) // Blocks default .right side
        let clearedBoth = CompanionBubble.placed(size, tip: tip, screen: screen, avoiding: [floating, reading], keeping: nil)
        #expect(!clearedBoth.frame.intersects(floating))
        #expect(!clearedBoth.frame.intersects(reading))

        // When no placement can avoid both, higher-priority `floating` (index 0) MUST remain unobstructed.
        let tightScreen = CGRect(x: 0, y: 0, width: 760, height: 420)
        let hugeReading = CGRect(x: 0, y: 0, width: 760, height: 420)
        let priorityFallback = CompanionBubble.placed(size, tip: CGPoint(x: 380, y: 120), screen: tightScreen,
                                                      avoiding: [CGRect(x: 100, y: 80, width: 290, height: 120), hugeReading],
                                                      keeping: nil)
        #expect(!priorityFallback.frame.intersects(CGRect(x: 100, y: 80, width: 290, height: 120)))

        // Live2DPanelController readingObstacles steers bubble away from reading text.
        guard let panelWin = panel.window else { Issue.record("Missing companion window"); return }
        let leftOfHead = CGRect(x: panelWin.frame.minX - 280, y: panelWin.frame.minY, width: 320, height: panelWin.frame.height)
        panel.readingObstacles = { [leftOfHead] }
        panel.bubble.say("这章还有 1 处没弄懂。", parent: panelWin, typing: false)
        let shown = try #require(panel.bubble.shownFrame)
        #expect(!shown.intersects(leftOfHead))
    }

    // MARK: - Gate 2 Regression Tests (Reproduced Bugs)

    @Test func documentEndReminderFiresWhenAdvancingToLastPageInFinalChapter() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let pdfURL = dir.appendingPathComponent("LastChapter.pdf")
        try makePDF(
            pages: [
                [(text: "Ch1 intro.", y: 740)],
                [(text: "Ch2 start.", y: 740), (text: "Ch2 unresolved item.", y: 650)],
                [(text: "Ch2 middle page.", y: 740)],
                [(text: "Ch2 final page.", y: 740)]
            ],
            outline: [
                (title: "Ch 1", pageIndex: 0, y: 760),
                (title: "Ch 2", pageIndex: 1, y: 760)
            ],
            to: pdfURL
        )

        let store = NoteStore(storageURL: dir.appendingPathComponent("notes.json"))
        let r = Reader(notes: store)
        let w = host(r, size: CGSize(width: 1000, height: 700))
        defer { w.close() }
        w.orderFront(nil)

        let suite = "DDReader-P5-DocEnd-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(CompanionVoiceMode.off.rawValue, forKey: "live2d.voice")
        defaults.set(CompanionInitiative.Frequency.off.rawValue, forKey: "live2d.initiative")
        defaults.set(CompanionLanguage.chinese.rawValue, forKey: Live2DPanelController.languageKey)

        let nowhere = dir.appendingPathComponent("no-ai")
        let panel = Live2DPanelController(
            library: Live2DLibrary(root: nowhere),
            pixels: PixelLibrary(root: nowhere),
            host: w,
            pdfView: r.view,
            defaults: defaults,
            aiSettings: AISettingsStore(storageURL: nowhere.appendingPathComponent("ai.json")),
            online: OnlineAccess(storageURL: nowhere.appendingPathComponent("online.json")),
            memory: UserMemoryStore(storageURL: nowhere.appendingPathComponent("memory.json"))
        )
        panel.glides = false
        panel.reader = r
        defer { panel.hide() }

        panel.showWindow(nil)
        try r.open(pdfURL)
        let doc = try #require(r.view.document)
        let p1 = try #require(doc.page(at: 1))
        try selectText("Ch2 unresolved item.", on: p1, in: r)
        _ = r.markSelectionLater(undoManager: nil)

        // Advance Ch1 -> Ch2 (Ch1 has 0 items -> silent).
        r.jump("2")
        #expect(!panel.bubble.isBusy)

        // Advance within Ch2 -> page 3 (index 2).
        r.jump("3")
        #expect(!panel.bubble.isBusy)

        // Reach final page of document (page 4, index 3), still in Ch2 -> must remind once for Ch2.
        r.jump("4")
        #expect(panel.bubble.isBusy)
        #expect(panel.bubble.currentLine == "这章还有 1 处没弄懂。")
    }

    @Test func upperHalfSamePageChapterTransitionFiresReminderUsingViewportTop() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Chapter 1 starts at y=760 (has unresolved item at y=660); Chapter 2 starts at y=510 (above page midpoint).
        let pdfURL = dir.appendingPathComponent("TwoSectionsUpper.pdf")
        try makePDF(
            pages: [[
                (text: "Ch1 top heading.", y: 740),
                (text: "Ch1 confusing concept.", y: 660),
                (text: "Ch2 upper-mid heading.", y: 490),
                (text: "Ch2 body.", y: 420)
            ]],
            outline: [
                (title: "Ch 1", pageIndex: 0, y: 760),
                (title: "Ch 2", pageIndex: 0, y: 510)
            ],
            to: pdfURL
        )

        let store = NoteStore(storageURL: dir.appendingPathComponent("notes.json"))
        let r = Reader(notes: store)
        let w = host(r, size: CGSize(width: 680, height: 700))
        defer { w.close() }
        w.orderFront(nil)

        let suite = "DDReader-P5-MidY-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(CompanionVoiceMode.off.rawValue, forKey: "live2d.voice")
        defaults.set(CompanionInitiative.Frequency.off.rawValue, forKey: "live2d.initiative")
        defaults.set(CompanionLanguage.chinese.rawValue, forKey: Live2DPanelController.languageKey)

        let nowhere = dir.appendingPathComponent("no-ai")
        let panel = Live2DPanelController(
            library: Live2DLibrary(root: nowhere),
            pixels: PixelLibrary(root: nowhere),
            host: w,
            pdfView: r.view,
            defaults: defaults,
            aiSettings: AISettingsStore(storageURL: nowhere.appendingPathComponent("ai.json")),
            online: OnlineAccess(storageURL: nowhere.appendingPathComponent("online.json")),
            memory: UserMemoryStore(storageURL: nowhere.appendingPathComponent("memory.json"))
        )
        panel.glides = false
        panel.reader = r
        defer { panel.hide() }

        panel.showWindow(nil)
        try r.open(pdfURL)
        r.view.layoutDocumentView()

        let page = try #require(r.view.document?.page(at: 0))
        try selectText("Ch1 confusing concept.", on: page, in: r)
        _ = r.markSelectionLater(undoManager: nil)

        // At top of page 0, OutlineSidebar (bounds.maxY - 12) places the reader in Ch 1.
        let clip = try #require(r.view.documentView?.enclosingScrollView?.contentView)
        clip.scroll(to: NSPoint(x: 0, y: 0))
        clip.enclosingScrollView?.reflectScrolledClipView(clip)
        panel.seedLaterReminder()

        // Zoom in and scroll so viewport top crosses below Ch 2's heading (y = 510).
        r.fitsWidth = false
        r.view.scaleFactor = 1.5
        r.view.layoutDocumentView()
        let docH = r.view.documentView?.frame.height ?? 0
        let flippedScrollY = (792 - 480) * 1.5
        clip.scroll(to: NSPoint(x: 0, y: min(flippedScrollY, max(0, docH - clip.bounds.height))))
        clip.enclosingScrollView?.reflectScrolledClipView(clip)
        NotificationCenter.default.post(name: NSView.boundsDidChangeNotification, object: clip)

        #expect(panel.bubble.isBusy)
        #expect(panel.bubble.currentLine == "这章还有 1 处没弄懂。")
    }

    // MARK: - Acceptance #7, #8 & Sidebar Badge Polish (Multi-level Outline & Status Badge Truncation)

    private func makeCompanionPanel(host: ReadingWindow, reader: Reader, dir: URL, defaults: UserDefaults) -> Live2DPanelController {
        defaults.set(CompanionVoiceMode.off.rawValue, forKey: "live2d.voice")
        defaults.set(CompanionInitiative.Frequency.off.rawValue, forKey: "live2d.initiative")
        defaults.set(CompanionLanguage.chinese.rawValue, forKey: Live2DPanelController.languageKey)
        let nowhere = dir.appendingPathComponent("no-ai-\(UUID().uuidString)")
        let panel = Live2DPanelController(
            library: Live2DLibrary(root: nowhere),
            pixels: PixelLibrary(root: nowhere),
            host: host,
            pdfView: reader.view,
            defaults: defaults,
            aiSettings: AISettingsStore(storageURL: nowhere.appendingPathComponent("ai.json")),
            online: OnlineAccess(storageURL: nowhere.appendingPathComponent("online.json")),
            memory: UserMemoryStore(storageURL: nowhere.appendingPathComponent("memory.json"))
        )
        panel.glides = false
        panel.reader = reader
        return panel
    }

    @Test func multiLevelOutlineGroupsByChapterAndRemindsOnceWithFullChapterCount() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let pdfURL = dir.appendingPathComponent("TwoLevelOutline.pdf")
        try makePDF(
            pages: [
                [(text: "Chapter 1 Title Page", y: 740)],
                [(text: "1.1 Foundations", y: 740), (text: "First confusing concept in 1.1.", y: 660)],
                [(text: "1.2 Extensions", y: 740), (text: "Second confusing concept in 1.2.", y: 660)],
                [(text: "Chapter 2 Heading", y: 740), (text: "2.1 Applications", y: 620), (text: "Third confusing concept in 2.1.", y: 540)],
                [(text: "2.2 Summary", y: 740), (text: "Closing remarks.", y: 660)]
            ],
            nestedOutline: [
                OutlineSpec("Chapter 1", page: 0, y: 760, children: [
                    OutlineSpec("1.1 Foundations", page: 1, y: 760),
                    OutlineSpec("1.2 Extensions", page: 2, y: 760)
                ]),
                OutlineSpec("Chapter 2", page: 3, y: 760, children: [
                    OutlineSpec("2.1 Applications", page: 3, y: 640),
                    OutlineSpec("2.2 Summary", page: 4, y: 760)
                ])
            ],
            to: pdfURL
        )

        let store = NoteStore(storageURL: dir.appendingPathComponent("notes.json"))
        let r = Reader(notes: store)
        let w = host(r, size: CGSize(width: 1000, height: 700))
        defer { w.close() }
        w.orderFront(nil)
        let space = try #require(w.contentView as? ReadingWorkspace)

        let suite = "DDReader-P5-TwoLevel-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let panel = makeCompanionPanel(host: w, reader: r, dir: dir, defaults: defaults)
        defer { panel.hide() }

        try r.open(pdfURL)
        let doc = try #require(r.view.document)
        r.jump("2")
        try selectText("First confusing concept in 1.1.", on: try #require(doc.page(at: 1)), in: r)
        #expect(r.markSelectionLater(undoManager: nil) != nil)

        r.jump("3")
        try selectText("Second confusing concept in 1.2.", on: try #require(doc.page(at: 2)), in: r)
        #expect(r.markSelectionLater(undoManager: nil) != nil)

        r.jump("4")
        try selectText("Third confusing concept in 2.1.", on: try #require(doc.page(at: 3)), in: r)
        #expect(r.markSelectionLater(undoManager: nil) != nil)

        // Acceptance #8: Sidebar "稍后弄懂" groups 1.1 and 1.2 together under Chapter 1 (2 items),
        // and 2.1 under Chapter 2 (1 item), NOT split by leaf subsections!
        space.showNotesSidebar()
        let sidebar = space.notesSidebar
        selectSidebarFilter(1, on: sidebar)
        space.layoutSubtreeIfNeeded()

        let rows = renderedRows(in: sidebar)
        // Expected: [Header(Chapter 1, 2), Note 1.1, Note 1.2, Header(Chapter 2, 1), Note 2.1] = 5 rows.
        #expect(rows.count == 5, "Expected 2 chapter headers + 3 cards = 5 rows, got \(rows.count)")
        if rows.count == 5 {
            let ch1Header = allVisibleLabels(in: rows[0])
            let ch2Header = allVisibleLabels(in: rows[3])
            #expect(ch1Header.contains("Chapter 1"), "Expected Chapter 1 header, got \(ch1Header)")
            #expect(ch1Header.contains("2"), "Expected count 2 under Chapter 1, got \(ch1Header)")
            #expect(ch2Header.contains("Chapter 2"), "Expected Chapter 2 header, got \(ch2Header)")
            #expect(ch2Header.contains("1"), "Expected count 1 under Chapter 2, got \(ch2Header)")
        }

        // Acceptance #7: Companion crossing 1.1 -> 1.2 MUST NOT fire premature reminder;
        // crossing Chapter 1 -> Chapter 2 MUST fire ONCE with count 2 ("这章还有 2 处没弄懂。").
        panel.showWindow(nil)
        try r.open(pdfURL) // starts on page 0 (Chapter 1 title page)
        #expect(!panel.bubble.isBusy)

        r.jump("2") // Chapter 1 title page -> 1.1 (still Chapter 1)
        #expect(!panel.bubble.isBusy)

        r.jump("3") // 1.1 -> 1.2 (still Chapter 1: MUST NOT fire premature reminder!)
        #expect(!panel.bubble.isBusy, "Unexpected premature reminder inside Chapter 1: \(panel.bubble.currentLine)")

        r.jump("4") // 1.2 -> Chapter 2: MUST fire ONCE with full Chapter 1 count = 2!
        #expect(panel.bubble.isBusy)
        #expect(panel.bubble.currentLine == "这章还有 2 处没弄懂。")

        // Revisiting 1.1 -> 1.2 -> Chapter 2 MUST NOT fire Chapter 1 reminder a second time.
        panel.bubble.hide()
        r.jump("2")
        r.jump("3")
        r.jump("4")
        #expect(!panel.bubble.isBusy)

        // Advancing within Chapter 2 to the final page (2.2) fires ONCE for Chapter 2 with count 1.
        r.jump("5")
        #expect(panel.bubble.isBusy)
        #expect(panel.bubble.currentLine == "这章还有 1 处没弄懂。")
        panel.bubble.hide()

        // Title-page pause edge case: landing on Chapter 1 title page (page 0, which has 0 items on page 0 itself)
        // and moving straight to Chapter 2 MUST NOT miss the 2 items inside 1.1 and 1.2!
        try r.open(pdfURL)
        #expect(!panel.bubble.isBusy)
        r.jump("4")
        #expect(panel.bubble.isBusy)
        #expect(panel.bubble.currentLine == "这章还有 2 处没弄懂。")
    }

    @Test func singleWrapperRootOutlineUnwrapsToChaptersForGroupingAndReminders() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let pdfURL = dir.appendingPathComponent("WrappedBook.pdf")
        try makePDF(
            pages: [
                [(text: "Book Cover", y: 740), (text: "Chapter 1", y: 680), (text: "1.1 Alpha", y: 620), (text: "Wrapped item in 1.1.", y: 560)],
                [(text: "1.2 Beta", y: 740), (text: "Wrapped item in 1.2.", y: 660)],
                [(text: "Chapter 2", y: 740), (text: "2.1 Gamma", y: 660), (text: "Wrapped item in 2.1.", y: 580)]
            ],
            nestedOutline: [
                OutlineSpec("My Textbook", page: 0, y: 760, children: [
                    OutlineSpec("Chapter 1", page: 0, y: 700, children: [
                        OutlineSpec("1.1 Alpha", page: 0, y: 640),
                        OutlineSpec("1.2 Beta", page: 1, y: 760)
                    ]),
                    OutlineSpec("Chapter 2", page: 2, y: 760, children: [
                        OutlineSpec("2.1 Gamma", page: 2, y: 680)
                    ])
                ])
            ],
            to: pdfURL
        )

        let store = NoteStore(storageURL: dir.appendingPathComponent("notes.json"))
        let r = Reader(notes: store)
        let w = host(r, size: CGSize(width: 1000, height: 700))
        defer { w.close() }
        w.orderFront(nil)
        let space = try #require(w.contentView as? ReadingWorkspace)

        let suite = "DDReader-P5-Wrapped-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let panel = makeCompanionPanel(host: w, reader: r, dir: dir, defaults: defaults)
        defer { panel.hide() }

        try r.open(pdfURL)
        let doc = try #require(r.view.document)
        try selectText("Wrapped item in 1.1.", on: try #require(doc.page(at: 0)), in: r)
        #expect(r.markSelectionLater(undoManager: nil) != nil)
        r.jump("2")
        try selectText("Wrapped item in 1.2.", on: try #require(doc.page(at: 1)), in: r)
        #expect(r.markSelectionLater(undoManager: nil) != nil)
        r.jump("3")
        try selectText("Wrapped item in 2.1.", on: try #require(doc.page(at: 2)), in: r)
        #expect(r.markSelectionLater(undoManager: nil) != nil)

        // Sidebar MUST unwrap "My Textbook" and group into Chapter 1 (2) and Chapter 2 (1).
        space.showNotesSidebar()
        let sidebar = space.notesSidebar
        selectSidebarFilter(1, on: sidebar)
        space.layoutSubtreeIfNeeded()
        let rows = renderedRows(in: sidebar)
        #expect(rows.count == 5, "Expected 2 unwrapped chapter headers + 3 cards = 5 rows, got \(rows.count)")
        if rows.count == 5 {
            #expect(allVisibleLabels(in: rows[0]).contains("Chapter 1"))
            #expect(allVisibleLabels(in: rows[0]).contains("2"))
            #expect(allVisibleLabels(in: rows[3]).contains("Chapter 2"))
            #expect(allVisibleLabels(in: rows[3]).contains("1"))
        }

        // Companion MUST also unwrap "My Textbook": 1.1 -> 1.2 silent, Chapter 1 -> Chapter 2 reminds with 2.
        panel.showWindow(nil)
        try r.open(pdfURL)
        r.jump("2")
        #expect(!panel.bubble.isBusy)
        r.jump("3")
        #expect(panel.bubble.isBusy)
        #expect(panel.bubble.currentLine == "这章还有 2 处没弄懂。")
        panel.bubble.hide()

        // Nil-destination chapter headers (only subsections carry destinations) still group by chapter title.
        let nilDestURL = dir.appendingPathComponent("NilDestChapters.pdf")
        try makePDF(
            pages: [
                [(text: "1.1 First", y: 740), (text: "Item one.", y: 660)],
                [(text: "1.2 Second", y: 740), (text: "Item two.", y: 660)],
                [(text: "2.1 Third", y: 740), (text: "Item three.", y: 660)]
            ],
            nestedOutline: [
                OutlineSpec("Chapter 1", page: nil, children: [
                    OutlineSpec("1.1 First", page: 0, y: 760),
                    OutlineSpec("1.2 Second", page: 1, y: 760)
                ]),
                OutlineSpec("Chapter 2", page: nil, children: [
                    OutlineSpec("2.1 Third", page: 2, y: 760)
                ])
            ],
            to: nilDestURL
        )
        try r.open(nilDestURL)
        let nilDoc = try #require(r.view.document)
        try selectText("Item one.", on: try #require(nilDoc.page(at: 0)), in: r)
        #expect(r.markSelectionLater(undoManager: nil) != nil)
        r.jump("2")
        try selectText("Item two.", on: try #require(nilDoc.page(at: 1)), in: r)
        #expect(r.markSelectionLater(undoManager: nil) != nil)
        r.jump("3")
        try selectText("Item three.", on: try #require(nilDoc.page(at: 2)), in: r)
        #expect(r.markSelectionLater(undoManager: nil) != nil)

        sidebar.reload()
        space.layoutSubtreeIfNeeded()
        let nilRows = renderedRows(in: sidebar)
        #expect(nilRows.count == 5)
        if nilRows.count == 5 {
            #expect(allVisibleLabels(in: nilRows[0]).contains("Chapter 1"))
            #expect(allVisibleLabels(in: nilRows[0]).contains("2"))
            #expect(allVisibleLabels(in: nilRows[3]).contains("Chapter 2"))
            #expect(allVisibleLabels(in: nilRows[3]).contains("1"))
        }
    }

    @Test func laterStatusBadgeDoesNotTruncateInNarrowSidebarAcrossAllLanguages() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let pdfURL = dir.appendingPathComponent("BadgeFit.pdf")
        try makePDF(pages: [[
            (text: "Pending item text on page one.", y: 700),
            (text: "Resolved item text on page one.", y: 620)
        ]], to: pdfURL)

        let store = NoteStore(storageURL: dir.appendingPathComponent("notes.json"))
        let r = Reader(notes: store)
        let w = host(r)
        defer { w.close() }
        let space = try #require(w.contentView as? ReadingWorkspace)
        try r.open(pdfURL)
        space.sidebarWidth = 280
        space.showNotesSidebar()
        space.layoutSubtreeIfNeeded()

        let page = try #require(r.view.document?.page(at: 0))
        try selectText("Pending item text on page one.", on: page, in: r)
        _ = try #require(r.markSelectionLater(undoManager: nil))
        try selectText("Resolved item text on page one.", on: page, in: r)
        let resolvedNote = try #require(r.markSelectionLater(undoManager: nil))
        r.updateLaterAnswer(id: resolvedNote.id, answer: "Clear now.", undoManager: nil)
        r.setLaterStatus(id: resolvedNote.id, status: .resolved, undoManager: nil)

        let sidebar = space.notesSidebar
        selectSidebarFilter(0, on: sidebar) // All filter shows both pending and resolved cards together.

        for language in AppLanguage.allCases {
            AppLanguage.$forNow.withValue(language) {
                sidebar.reload()
                space.layoutSubtreeIfNeeded()
                let rows = renderedRows(in: sidebar)
                #expect(rows.count == 2)

                let pendingTitle = tr("稍后弄懂")
                let resolvedTitle = tr("已弄懂")
                var foundPending = false
                var foundResolved = false

                for rowView in rows {
                    for sub in allSubviews(of: rowView) where !sub.isHidden {
                        let rect = rowView.convert(sub.bounds, from: sub)
                        #expect(rowView.bounds.insetBy(dx: -0.5, dy: -0.5).contains(rect),
                                "clipped subview \(type(of: sub)) in \(language): \(rect) vs \(rowView.bounds)")
                        if let field = sub as? NSTextField,
                           field.stringValue == pendingTitle || field.stringValue == resolvedTitle {
                            if field.stringValue == pendingTitle { foundPending = true }
                            if field.stringValue == resolvedTitle { foundResolved = true }
                            let requiredWidth = field.cell?.cellSize.width ?? 0
                            #expect(field.bounds.width >= requiredWidth - 0.1,
                                    "status badge '\(field.stringValue)' too narrow in \(language): bounds=\(field.bounds.width) < cellSize=\(requiredWidth)")
                            let expansion = field.cell?.expansionFrame(withFrame: field.bounds, in: field) ?? .zero
                            #expect(expansion == .zero,
                                    "status badge '\(field.stringValue)' truncated in \(language): expansionFrame=\(expansion)")
                        }
                        if let btn = sub as? PillButton {
                            let requiredWidth = btn.cell?.cellSize.width ?? 0
                            #expect(btn.bounds.width >= requiredWidth - 0.1,
                                    "pill button '\(btn.title)' too narrow in \(language): bounds=\(btn.bounds.width) < cellSize=\(requiredWidth)")
                        }
                    }
                }
                #expect(foundPending, "Missing pending status badge in \(language)")
                #expect(foundResolved, "Missing resolved status badge in \(language)")
            }
        }
    }

    @Test func chapterEntriesHandlesTopologiesAndResolves600EntriesUnderOneMillisecond() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Single-chapter PDF (0 children, and 1 child with destination) MUST NOT unwrap to leaf.
        let singleURL = dir.appendingPathComponent("SingleChapter.pdf")
        try makePDF(
            pages: [[(text: "Ch1", y: 740)], [(text: "1.1", y: 740)]],
            nestedOutline: [
                OutlineSpec("Only Chapter", page: 0, y: 760, children: [
                    OutlineSpec("1.1 Only Section", page: 1, y: 760)
                ])
            ],
            to: singleURL
        )
        let singleDoc = try #require(PDFDocument(url: singleURL))
        #expect(ChapterMatcher.chapterEntries(in: singleDoc).map(\.title) == ["Only Chapter"])

        // 2. Single wrapper root whose children have no valid destinations falls back to the wrapper itself.
        let brokenChildrenURL = dir.appendingPathComponent("BrokenChildren.pdf")
        try makePDF(
            pages: [[(text: "Cover", y: 740)]],
            nestedOutline: [
                OutlineSpec("Fallback Root", page: 0, y: 760, children: [
                    OutlineSpec("Dead Link A", page: nil),
                    OutlineSpec("Dead Link B", page: nil)
                ])
            ],
            to: brokenChildrenURL
        )
        let brokenDoc = try #require(PDFDocument(url: brokenChildrenURL))
        #expect(ChapterMatcher.chapterEntries(in: brokenDoc).map(\.title) == ["Fallback Root"])

        // 3. Double nil-dest wrapper unwraps to actual chapters.
        let doubleWrapURL = dir.appendingPathComponent("DoubleWrap.pdf")
        try makePDF(
            pages: [[(text: "P1", y: 740)], [(text: "P2", y: 740)]],
            nestedOutline: [
                OutlineSpec("Book", page: nil, children: [
                    OutlineSpec("Body", page: nil, children: [
                        OutlineSpec("Chapter A", page: 0, y: 760, children: [
                            OutlineSpec("A.1", page: 0, y: 660)
                        ]),
                        OutlineSpec("Chapter B", page: 1, y: 760)
                    ])
                ])
            ],
            to: doubleWrapURL
        )
        let doubleDoc = try #require(PDFDocument(url: doubleWrapURL))
        #expect(ChapterMatcher.chapterEntries(in: doubleDoc).map(\.title) == ["Chapter A", "Chapter B"])

        // 4. 600-entry flat outline and 600-entry 2-level outline (30 chapters × 20 sections) resolve cleanly & fast.
        let pages600 = (0..<60).map { [(text: "Page \($0 + 1)", y: 740 as CGFloat)] }
        let flat600 = (0..<600).map { OutlineSpec("Flat \($0 + 1)", page: $0 / 10, y: CGFloat(760 - ($0 % 10) * 60)) }
        let flatURL = dir.appendingPathComponent("Flat600.pdf")
        try makePDF(pages: pages600, nestedOutline: flat600, to: flatURL)
        let flatDoc = try #require(PDFDocument(url: flatURL))
        let flatEntries = ChapterMatcher.chapterEntries(in: flatDoc)
        #expect(flatEntries.count == 600)

        let nested600 = (0..<30).map { ch in
            OutlineSpec("Chapter \(ch + 1)", page: ch * 2, y: 760, children: (0..<19).map { sub in
                OutlineSpec("\(ch + 1).\(sub + 1)", page: ch * 2 + (sub / 10), y: CGFloat(720 - (sub % 10) * 55))
            })
        }
        let nestedURL = dir.appendingPathComponent("Nested600.pdf")
        try makePDF(pages: pages600, nestedOutline: nested600, to: nestedURL)
        let nestedDoc = try #require(PDFDocument(url: nestedURL))
        let nestedEntries = ChapterMatcher.chapterEntries(in: nestedDoc)
        #expect(nestedEntries.count == 30)
        #expect(nestedEntries.first?.title == "Chapter 1")
        #expect(nestedEntries.last?.title == "Chapter 30")

        // Measure average resolution time over 20 runs for both 600-entry outlines.
        let clock = ContinuousClock()
        let flatDuration = clock.measure {
            for _ in 0..<20 {
                _ = ChapterMatcher.chapterEntries(in: flatDoc)
            }
        }
        let nestedDuration = clock.measure {
            for _ in 0..<20 {
                _ = ChapterMatcher.chapterEntries(in: nestedDoc)
            }
        }
        let flatAvgMs = (Double(flatDuration.components.seconds) * 1000.0
            + Double(flatDuration.components.attoseconds) / 1e15) / 20.0
        let nestedAvgMs = (Double(nestedDuration.components.seconds) * 1000.0
            + Double(nestedDuration.components.attoseconds) / 1e15) / 20.0
        #expect(flatAvgMs < 5.0, "600-entry flat chapterEntries too slow: \(flatAvgMs) ms")
        #expect(nestedAvgMs < 2.0, "600-entry nested chapterEntries too slow: \(nestedAvgMs) ms")
    }

    @Test func partChapterSectionOutlinesGroupAndRemindByChapterWhileChapterSectionSubsectionStaysByChapter() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Part > Chapter > Section (exact topology from r3 P5.md)
        let pdfURL = dir.appendingPathComponent("PartChapterSection.pdf")
        try makePDF(
            pages: [
                [(text: "Part I Overview", y: 740), (text: "Chapter 1 Intro", y: 700), (text: "1.1 First tricky point.", y: 650)],
                [(text: "1.2 Second tricky point.", y: 740)],
                [(text: "Chapter 2 Methods", y: 740), (text: "2.1 Third tricky point.", y: 680)],
                [(text: "2.2 Fourth tricky point.", y: 740), (text: "Chapter 2 tail fifth point.", y: 620)],
                [(text: "Part II Applications", y: 740), (text: "Chapter 3 Results", y: 700), (text: "3.1 Final section.", y: 650)]
            ],
            nestedOutline: [
                OutlineSpec("Part I: Foundations", page: 0, y: 760, children: [
                    OutlineSpec("Chapter 1", page: 0, y: 720, children: [
                        OutlineSpec("1.1 Setup", page: 0, y: 670),
                        OutlineSpec("1.2 Details", page: 1, y: 760)
                    ]),
                    OutlineSpec("Chapter 2", page: 2, y: 760, children: [
                        OutlineSpec("2.1 Core", page: 2, y: 700),
                        OutlineSpec("2.2 Analysis", page: 3, y: 760)
                    ])
                ]),
                OutlineSpec("Part II: Practice", page: 4, y: 760, children: [
                    OutlineSpec("Chapter 3", page: 4, y: 720, children: [
                        OutlineSpec("3.1 Benchmarks", page: 4, y: 670)
                    ])
                ])
            ],
            to: pdfURL
        )

        let doc = try #require(PDFDocument(url: pdfURL))
        let resolved = ChapterMatcher.chapterEntries(in: doc)
        #expect(resolved.map(\.title) == ["Chapter 1", "Chapter 2", "Chapter 3"])

        let store = NoteStore(storageURL: dir.appendingPathComponent("notes.json"))
        let r = Reader(notes: store)
        let w = host(r, size: CGSize(width: 1000, height: 700))
        defer { w.close() }
        w.orderFront(nil)
        let space = try #require(w.contentView as? ReadingWorkspace)

        let suite = "DDReader-P5-Part-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(CompanionVoiceMode.off.rawValue, forKey: "live2d.voice")
        defaults.set(CompanionInitiative.Frequency.off.rawValue, forKey: "live2d.initiative")
        defaults.set(CompanionLanguage.chinese.rawValue, forKey: Live2DPanelController.languageKey)

        let nowhere = dir.appendingPathComponent("no-ai")
        let panel = Live2DPanelController(
            library: Live2DLibrary(root: nowhere),
            pixels: PixelLibrary(root: nowhere),
            host: w,
            pdfView: r.view,
            defaults: defaults,
            aiSettings: AISettingsStore(storageURL: nowhere.appendingPathComponent("ai.json")),
            online: OnlineAccess(storageURL: nowhere.appendingPathComponent("online.json")),
            memory: UserMemoryStore(storageURL: nowhere.appendingPathComponent("memory.json"))
        )
        panel.glides = false
        panel.reader = r
        defer { panel.hide() }

        panel.showWindow(nil)
        try r.open(pdfURL)
        let liveDoc = try #require(r.view.document)

        // Mark 2 items in Chapter 1 (1.1, 1.2) and 3 items in Chapter 2 (2.1, 2.2, Ch2 tail)
        try selectText("1.1 First tricky point.", on: try #require(liveDoc.page(at: 0)), in: r)
        _ = try #require(r.markSelectionLater(undoManager: nil))
        try selectText("1.2 Second tricky point.", on: try #require(liveDoc.page(at: 1)), in: r)
        _ = try #require(r.markSelectionLater(undoManager: nil))
        try selectText("2.1 Third tricky point.", on: try #require(liveDoc.page(at: 2)), in: r)
        _ = try #require(r.markSelectionLater(undoManager: nil))
        try selectText("2.2 Fourth tricky point.", on: try #require(liveDoc.page(at: 3)), in: r)
        _ = try #require(r.markSelectionLater(undoManager: nil))
        try selectText("Chapter 2 tail fifth point.", on: try #require(liveDoc.page(at: 3)), in: r)
        _ = try #require(r.markSelectionLater(undoManager: nil))

        // Sidebar "稍后弄懂" filter MUST group by Chapter 1 (2) and Chapter 2 (3), NOT Part I (5).
        space.showNotesSidebar()
        selectSidebarFilter(1, on: space.notesSidebar)
        space.notesSidebar.reload()
        space.layoutSubtreeIfNeeded()
        let rows = renderedRows(in: space.notesSidebar)
        // Header Ch1 + 2 items + Header Ch2 + 3 items = 7 rows
        #expect(rows.count == 7, "Expected 2 chapter headers + 5 items = 7 rows, got \(rows.count)")
        if rows.count == 7 {
            let h1Labels = allVisibleLabels(in: rows[0])
            let h2Labels = allVisibleLabels(in: rows[3])
            #expect(h1Labels.contains("Chapter 1") && h1Labels.contains("2"))
            #expect(h2Labels.contains("Chapter 2") && h2Labels.contains("3"))
        }

        // Re-seed companion on Chapter 1 -> advancing to Chapter 2 reminds 2 items; advancing to Chapter 3 reminds 3 items.
        r.jump("1")
        try r.open(pdfURL)
        #expect(!panel.bubble.isBusy)

        r.jump("3") // Page 3 (index 2): Chapter 2
        #expect(panel.bubble.isBusy)
        #expect(panel.bubble.currentLine == "这章还有 2 处没弄懂。")

        panel.bubble.hide()
        r.jump("5") // Page 5 (index 4): Part II / Chapter 3
        #expect(panel.bubble.isBusy)
        #expect(panel.bubble.currentLine == "这章还有 3 处没弄懂。")

        // 2. Chinese "第一部 > 第一章 > 1.1" + single Book wrapper around Parts + Preface/Appendix siblings
        let zhURL = dir.appendingPathComponent("ChineseParts.pdf")
        try makePDF(
            pages: [
                [(text: "前言", y: 740)],
                [(text: "第一部 第一章", y: 740)],
                [(text: "第二章", y: 740)],
                [(text: "第二部 第三章", y: 740)],
                [(text: "附录", y: 740)]
            ],
            nestedOutline: [
                OutlineSpec("全书总标题", page: 0, y: 760, children: [
                    OutlineSpec("前言", page: 0, y: 760),
                    OutlineSpec("第一部 基础篇", page: 1, y: 760, children: [
                        OutlineSpec("第一章 导论", page: 1, y: 720, children: [OutlineSpec("1.1 背景", page: 1, y: 660)]),
                        OutlineSpec("第二章 原理", page: 2, y: 760, children: [OutlineSpec("2.1 模型", page: 2, y: 700)])
                    ]),
                    OutlineSpec("第二部 实践篇", page: 3, y: 760, children: [
                        OutlineSpec("第三章 工程", page: 3, y: 720)
                    ]),
                    OutlineSpec("附录", page: 4, y: 760)
                ])
            ],
            to: zhURL
        )
        let zhDoc = try #require(PDFDocument(url: zhURL))
        #expect(ChapterMatcher.chapterEntries(in: zhDoc).map(\.title) == ["前言", "第一章 导论", "第二章 原理", "第三章 工程", "附录"])

        // 3. Chapter > Section > Subsection (depth 3 WITHOUT Parts) MUST stay at Chapter level!
        let threeLevelChURL = dir.appendingPathComponent("ChapterSectionSubsection.pdf")
        try makePDF(
            pages: [
                [(text: "Ch1", y: 740)],
                [(text: "Ch2", y: 740)]
            ],
            nestedOutline: [
                OutlineSpec("Chapter 1", page: 0, y: 760, children: [
                    OutlineSpec("1.1 Section", page: 0, y: 700, children: [
                        OutlineSpec("1.1.1 Subsection", page: 0, y: 640)
                    ]),
                    OutlineSpec("1.2 Section", page: 0, y: 580)
                ]),
                OutlineSpec("Chapter 2", page: 1, y: 760, children: [
                    OutlineSpec("2.1 Section", page: 1, y: 700, children: [
                        OutlineSpec("2.1.1 Subsection", page: 1, y: 640)
                    ])
                ])
            ],
            to: threeLevelChURL
        )
        let threeLevelChDoc = try #require(PDFDocument(url: threeLevelChURL))
        #expect(ChapterMatcher.chapterEntries(in: threeLevelChDoc).map(\.title) == ["Chapter 1", "Chapter 2"])
    }
}
