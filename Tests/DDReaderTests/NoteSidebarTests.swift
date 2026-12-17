import AppKit
import PDFKit
import Testing
@testable import ColumnSamples
@testable import DDReader

@MainActor
@Suite(.exclusive)
struct NoteSidebarTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DD-F13-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeSimplePDF(_ pages: [[String]], to url: URL) throws {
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

    private func selectText(_ needle: String, on page: PDFPage, in reader: Reader) throws {
        let str = try #require(page.string) as NSString
        let range = str.range(of: needle)
        try #require(range.location != NSNotFound)
        let sel = try #require(page.selection(for: range))
        reader.view.currentSelection = sel
        reader.previewSelection()
    }

    private func keyEvent(_ window: NSWindow, characters: String, keyCode: UInt16,
                          modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode
        ))
    }

    // 1. Constraint #4: Pure reading-order sort (two-column vs single-column vs cross-page)
    @Test func readingOrderPureFunctionSortsTwoColumnSingleColumnAndCrossPageStably() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let twoColURL = dir.appendingPathComponent("A-columns.pdf")
        let singleURL = dir.appendingPathComponent("Single.pdf")
        try ColumnSample.columns.pdf().write(to: twoColURL, options: .atomic)
        try ColumnSample.textbook.pdf().write(to: singleURL, options: .atomic)

        let twoColDoc = try #require(PDFDocument(url: twoColURL))
        let singleDoc = try #require(PDFDocument(url: singleURL))
        let twoColPage = try #require(twoColDoc.page(at: 0))
        let singlePage = try #require(singleDoc.page(at: 0))

        let twoColLayout = NoteOrdering.detectPageColumns(on: twoColPage)
        let singleLayout = NoteOrdering.detectPageColumns(on: singlePage)
        #expect(twoColLayout.isTwoColumn)
        #expect(!singleLayout.isTwoColumn)

        let now = Date()
        func makeNote(_ quote: String, page: Int, rect: CGRect, colSide: String?, offset: TimeInterval) -> ReadingNote {
            let snap = SelectionSnapshot(
                pageIndex: page, printedPageLabel: nil, chapterTitle: nil,
                rawQuote: quote, normalizedQuote: quote, prefix: "", suffix: "",
                lineRects: [CodableRect(rect)], lineRanges: [CodableRange(NSRange(location: 0, length: quote.count))],
                columnFractionX: Double(rect.midX / 720.0), columnSide: colSide
            )
            return ReadingNote(
                id: UUID(), documentFingerprint: "fp", documentTitle: "T.pdf", pageCount: 2,
                source: snap, thought: "", translation: nil, translationSource: nil,
                createdAt: now.addingTimeInterval(offset), updatedAt: now.addingTimeInterval(offset)
            )
        }

        // Two-column page: left bottom (y=588) MUST come BEFORE right top (y=710)!
        let leftTop = makeNote("leftTop", page: 0, rect: CGRect(x: 44, y: 710, width: 120, height: 14), colSide: "left", offset: 3)
        let leftBottom = makeNote("leftBottom", page: 0, rect: CGRect(x: 44, y: 588, width: 120, height: 14), colSide: "left", offset: 2)
        let rightTop = makeNote("rightTop", page: 0, rect: CGRect(x: 399, y: 710, width: 140, height: 14), colSide: "right", offset: 1)
        let rightBottom = makeNote("rightBottom", page: 0, rect: CGRect(x: 399, y: 588, width: 140, height: 14), colSide: "right", offset: 0)
        let page2Note = makeNote("page2", page: 1, rect: CGRect(x: 44, y: 710, width: 100, height: 14), colSide: "left", offset: -5)

        let sortedTwo = NoteOrdering.sortNotes([page2Note, rightBottom, rightTop, leftBottom, leftTop],
                                               pageLayouts: [0: twoColLayout, 1: singleLayout])
        #expect(sortedTwo.map(\.source.rawQuote) == ["leftTop", "leftBottom", "rightTop", "rightBottom", "page2"])

        // Single-column page: upper-right phrase (y=710, x=420, colSide="right") MUST come BEFORE lower-left phrase (y=686, x=44, colSide="left")!
        let singleUpperRight = makeNote("upperRight", page: 0, rect: CGRect(x: 420, y: 710, width: 80, height: 14), colSide: "right", offset: 2)
        let singleLowerLeft = makeNote("lowerLeft", page: 0, rect: CGRect(x: 44, y: 686, width: 80, height: 14), colSide: "left", offset: 1)
        let sortedSingle = NoteOrdering.sortNotes([singleLowerLeft, singleUpperRight],
                                                  pageLayouts: [0: singleLayout])
        #expect(sortedSingle.map(\.source.rawQuote) == ["upperRight", "lowerLeft"])
    }

    // 2. Constraint #1: Original-position priority, identical sentences/context, fallback candidates & async scan
    @Test func identicalSentencesJumpToRespectiveOccurrencesAndFallbackReturnsCandidates() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Duplicate.pdf: two completely identical sentences with identical surrounding context on page 1 & page 2.
        let dupURL = dir.appendingPathComponent("Duplicate.pdf")
        let block = [
            "Shared heading before.",
            "Throughput levels off before memory runs out.",
            "Shared trailing sentence after."
        ]
        try makeSimplePDF([block, block, ["Unique third page marker zeta."]], to: dupURL)

        let notesURL = dir.appendingPathComponent("notes.json")
        let store1 = NoteStore(storageURL: notesURL)
        let r1 = Reader(notes: store1)
        let w1 = host(r1)
        try r1.open(dupURL)
        let doc1 = try #require(r1.view.document)
        let p1 = try #require(doc1.page(at: 0))
        let p2 = try #require(doc1.page(at: 1))

        try selectText("Throughput levels off before memory runs out.", on: p1, in: r1)
        let snap1 = try #require(r1.currentSelectionSnapshot())
        let note1 = try #require(r1.saveNote(from: snap1, thought: "First occurrence", translation: nil, translationSource: nil))

        r1.jump("2")
        try selectText("Throughput levels off before memory runs out.", on: p2, in: r1)
        let snap2 = try #require(r1.currentSelectionSnapshot())
        let note2 = try #require(r1.saveNote(from: snap2, thought: "Second occurrence", translation: nil, translationSource: nil))

        // Cold reopen & jump to each note -> MUST land on exact respective page via original position!
        let store2 = NoteStore(storageURL: notesURL)
        store2.load()
        let r2 = Reader(notes: store2)
        let w2 = host(r2)
        try r2.open(dupURL)
        r2.jump("3")
        try #require(r2.pageNumber == 3)

        let outcome2 = await r2.jumpToNote(note2)
        #expect(outcome2 == .jumpedOriginal(pageIndex: 1))
        #expect(r2.pageNumber == 2)
        #expect(r2.view.canGoBack)

        let outcome1 = await r2.jumpToNote(note1)
        #expect(outcome1 == .jumpedOriginal(pageIndex: 0))
        #expect(r2.pageNumber == 1)

        // Fallback test: create a modified copy where page 1 & 2 shifted by inserting a cover page -> original position fails -> fallback returns 2 candidates!
        let shiftedURL = dir.appendingPathComponent("Shifted.pdf")
        try makeSimplePDF([["New cover page."], block, block], to: shiftedURL)
        try r2.open(shiftedURL)
        let shiftedOutcome = await r2.jumpToNote(note1)
        if case let .ambiguous(candidates) = shiftedOutcome {
            #expect(candidates.count == 2)
            #expect(candidates.map(\.pageIndex) == [1, 2])
            // Must NOT auto-jump to first candidate!
            #expect(r2.pageNumber == 1)
            // User picks candidate 2 -> jumps to page 3 (index 2).
            r2.jumpToCandidate(candidates[1])
            #expect(r2.pageNumber == 3)
        } else {
            Issue.record("Expected ambiguous candidates on shifted duplicate doc, got \(shiftedOutcome)")
        }

        // Not-found fallback -> keeps note, does not jump page.
        r2.jump("1")
        let missingNote = ReadingNote(
            id: UUID(), documentFingerprint: r2.currentFingerprint ?? "",
            documentTitle: "Shifted.pdf", pageCount: 3,
            source: SelectionSnapshot(
                pageIndex: 0, printedPageLabel: nil, chapterTitle: nil,
                rawQuote: "NONEXISTENT_QUOTE_12345", normalizedQuote: "NONEXISTENT_QUOTE_12345",
                prefix: "", suffix: "",
                lineRects: [CodableRect(CGRect(x: 50, y: 700, width: 100, height: 14))],
                lineRanges: [CodableRange(NSRange(location: 0, length: 10))],
                columnFractionX: 0.2, columnSide: nil
            ),
            thought: "Still readable", translation: nil, translationSource: nil,
            createdAt: Date(), updatedAt: Date()
        )
        let missingOutcome = await r2.jumpToNote(missingNote)
        #expect(missingOutcome == .notFound)
        #expect(r2.pageNumber == 1)
        _ = w1; _ = w2
    }

    // 3. Constraint #5: Jump to source uses Navigation history, unobstructed at 200% narrow right-column, transient emphasis
    @Test func jumpToSourceUnobstructedAt200PercentRightColumnBackHistoryAndTransientEmphasis() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let sampleA = dir.appendingPathComponent("A-columns.pdf")
        try ColumnSample.columns.pdf().write(to: sampleA, options: .atomic)
        let store = NoteStore(storageURL: dir.appendingPathComponent("notes.json"))
        let r = Reader(notes: store)
        let w = host(r)
        let space = try #require(w.contentView as? ReadingWorkspace)
        try r.open(sampleA)
        let page = try #require(r.view.document?.page(at: 0))

        try selectText("RIGHT_COLUMN_ONLY", on: page, in: r)
        let snap = try #require(r.currentSelectionSnapshot())
        let note = try #require(r.saveNote(from: snap, thought: "Right col", translation: nil, translationSource: nil))

        // Preserve an existing selection on the left column and zoom to 200% in narrow 520pt window with pinned Notes sidebar!
        w.setContentSize(CGSize(width: 520, height: 680))
        space.showNotesSidebar()
        r.fitsWidth = false
        r.view.scaleFactor = 2.0
        space.layoutSubtreeIfNeeded()

        let leftRange = (try #require(page.string) as NSString).range(of: "levels off")
        let leftSel = try #require(page.selection(for: leftRange))
        r.view.currentSelection = leftSel
        let leftRect = leftSel.bounds(for: page)
        r.view.go(to: leftRect, on: page)
        space.layoutSubtreeIfNeeded()
        let beforeClipOrigin = r.view.documentView?.enclosingScrollView?.contentView.bounds.origin

        let outcome = await r.jumpToNote(note)
        #expect(outcome == .jumpedOriginal(pageIndex: 0))
        space.layoutSubtreeIfNeeded()

        // Target rect must be visible horizontally AND vertically inside PDFView and unobstructed by pinned sidebar!
        // At narrow width=520 + 200% zoom, "RIGHT_COLUMN_ONLY" (269pt) exceeds the 240pt PDFView width;
        // verify reading start (minX) is visible, vertical bounds fit cleanly, and visible span is unobstructed by sidebar.
        let targetInView = r.view.convert(snap.lineRects[0].cgRect, from: page)
        let visibleTargetInView = targetInView.intersection(r.view.bounds)
        #expect(!visibleTargetInView.isNull)
        #expect(targetInView.minX >= r.view.bounds.minX - 1 && targetInView.minX < r.view.bounds.maxX)
        #expect(targetInView.minY >= r.view.bounds.minY && targetInView.maxY <= r.view.bounds.maxY)
        #expect(visibleTargetInView.width >= min(targetInView.width, r.view.bounds.width - 28))
        let visibleInSpace = space.convert(visibleTargetInView, from: r.view)
        #expect(!space.card.frame.intersects(visibleInSpace), "visible target \(visibleInSpace) obscured by sidebar \(space.card.frame)")

        // Must NOT overwrite existing selection or trigger dictionary preview!
        #expect(r.view.currentSelection?.string == "levels off")
        #expect(r.previewResult == nil)
        // Transient emphasis overlay is visible & clears on scroll/re-jump!
        #expect(r.view.emphasisOverlay != nil)

        // Back navigation returns to prior reading position!
        #expect(r.view.canGoBack)
        r.view.goBack(nil)
        space.layoutSubtreeIfNeeded()
        if let beforeClipOrigin, let afterClip = r.view.documentView?.enclosingScrollView?.contentView.bounds.origin {
            #expect(hypot(beforeClipOrigin.x - afterClip.x, beforeClipOrigin.y - afterClip.y) < 15)
        }

        // At 940pt width + 200% zoom with pinned sidebar, the ENTIRE right-column phrase fits strictly inside PDFView & unobstructed!
        w.setContentSize(CGSize(width: 940, height: 680))
        space.layoutSubtreeIfNeeded()
        r.view.go(to: leftRect, on: page)
        space.layoutSubtreeIfNeeded()
        let outcomeWide = await r.jumpToNote(note)
        #expect(outcomeWide == .jumpedOriginal(pageIndex: 0))
        space.layoutSubtreeIfNeeded()
        let wideTargetInView = r.view.convert(snap.lineRects[0].cgRect, from: page)
        let wideTargetInSpace = space.convert(wideTargetInView, from: r.view)
        #expect(r.view.bounds.contains(wideTargetInView), "wide target \(wideTargetInView) outside PDFView \(r.view.bounds)")
        #expect(!space.card.frame.intersects(wideTargetInSpace), "wide target \(wideTargetInSpace) obscured by sidebar \(space.card.frame)")
    }

    // 4. Constraints #6 & #7: Mixed Undo/Redo sequence + isolated sidebar search/editor UndoManager + search scope
    @Test func mixedUndoRedoSequenceAndSidebarSearchEditIsolation() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dURL = try SelectionRegressionTests.fixtures.get().appendingPathComponent("D.pdf")
        let notesURL = dir.appendingPathComponent("notes.json")
        let store = NoteStore(storageURL: notesURL)
        let r = Reader(notes: store)
        let w = host(r)
        let space = try #require(w.contentView as? ReadingWorkspace)
        try r.open(dURL)
        space.showNotesSidebar()
        space.layoutSubtreeIfNeeded()

        let doc = try #require(r.view.document)
        let page1 = try #require(doc.page(at: 0))

        func nextEventTick() {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005))
        }

        // Seed 1 initial note
        try selectText("Throughput", on: page1, in: r)
        let snap1 = try #require(r.currentSelectionSnapshot())
        let note1 = try #require(r.saveNote(from: snap1, thought: "原始想法", translation: "吞吐量译文", translationSource: "Apple 设备端翻译"))
        let origCreatedAt = note1.createdAt
        let origUpdatedAt = note1.updatedAt
        let origSource = note1.source
        nextEventTick()

        func diskState() throws -> (hlCount: Int, noteCount: Int, firstThought: String?) {
            let check = NoteStore(storageURL: notesURL)
            check.load()
            return (check.highlights.count, check.notes.count, check.notes.first?.thought)
        }

        // Step 1: Add highlight
        try selectText("See Table 1", on: page1, in: r)
        let hl = try #require(r.highlightCurrentSelection(undoManager: w.undoManager))
        nextEventTick()
        #expect(store.highlights.count == 1)
        #expect(try diskState().hlCount == 1)

        // Step 2: Remove highlight
        let hlPoint = CGPoint(x: hl.lineRects[0].cgRect.midX, y: hl.lineRects[0].cgRect.midY)
        r.removeHighlightAt(pageIndex: 0, pagePoint: hlPoint, undoManager: w.undoManager)
        nextEventTick()
        #expect(store.highlights.count == 0)
        #expect(try diskState().hlCount == 0)

        // Step 3: Edit note thought via inline sidebar editor (isolated UndoManager!)
        let sidebar = space.notesSidebar
        #expect(sidebar.searchField.stringValue == "")
        sidebar.beginEditing(noteID: note1.id)
        space.layoutSubtreeIfNeeded()
        let editTV = try #require(sidebar.activeEditTextView)
        #expect(editTV.undoManager !== w.undoManager)
        editTV.string = ""
        editTV.insertText("修改后的想法", replacementRange: NSRange(location: NSNotFound, length: 0))
        // ⌘F while editing note in sidebar must NOT open document search!
        w.openSearch()
        #expect(!space.searchBar.isOpen)
        // IME markedText blocks commit
        editTV.setMarkedText("pinyin", selectedRange: NSRange(location: 6, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        sidebar.commitActiveEdit()
        #expect(store.notes.first?.thought == "原始想法")
        editTV.unmarkText()
        editTV.string = "修改后的想法"
        sidebar.commitActiveEdit()
        nextEventTick()

        let edited = try #require(store.notes.first)
        #expect(edited.id == note1.id)
        #expect(edited.source == origSource)
        #expect(edited.createdAt == origCreatedAt)
        #expect(edited.thought == "修改后的想法")
        #expect(try diskState().firstThought == "修改后的想法")

        // Step 4: Delete note
        r.deleteNote(id: note1.id, undoManager: w.undoManager)
        nextEventTick()
        #expect(store.notes.isEmpty)
        #expect(try diskState().noteCount == 0)

        // Step 5: Type in sidebar search field -> MUST use isolated UndoManager and NOT pollute window.undoManager!
        w.makeFirstResponder(sidebar.searchField)
        if let fieldEditor = sidebar.searchField.currentEditor() as? NSTextView {
            #expect(fieldEditor.undoManager !== w.undoManager)
            fieldEditor.insertText("测试查找", replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        sidebar.setSearchQuery("吞吐量")
        w.makeFirstResponder(r.view)
        nextEventTick()

        // Undo ×4: restore deleted note -> restore original thought & updatedAt -> restore highlight -> remove highlight
        #expect(w.undoManager?.undoActionName == "删除笔记")
        w.undoManager?.undo()
        #expect(store.notes.count == 1 && store.notes[0].thought == "修改后的想法")
        #expect(try diskState().noteCount == 1)

        #expect(w.undoManager?.undoActionName == "编辑笔记")
        w.undoManager?.undo()
        #expect(store.notes.count == 1 && store.notes[0].thought == "原始想法")
        #expect(store.notes[0].updatedAt == origUpdatedAt)
        #expect(try diskState().firstThought == "原始想法")

        #expect(w.undoManager?.undoActionName == "移除高亮")
        w.undoManager?.undo()
        #expect(store.highlights.count == 1)
        #expect(try diskState().hlCount == 1)

        #expect(w.undoManager?.undoActionName == "新增高亮")
        w.undoManager?.undo()
        #expect(store.highlights.count == 0)
        #expect(try diskState().hlCount == 0)

        // Redo ×4: re-add highlight -> re-remove highlight -> re-edit thought -> re-delete note
        w.undoManager?.redo()
        #expect(store.highlights.count == 1)
        #expect(try diskState().hlCount == 1)
        w.undoManager?.redo()
        #expect(store.highlights.count == 0)
        #expect(try diskState().hlCount == 0)
        w.undoManager?.redo()
        #expect(store.notes.first?.thought == "修改后的想法")
        #expect(try diskState().firstThought == "修改后的想法")
        w.undoManager?.redo()
        #expect(store.notes.isEmpty)
        #expect(try diskState().noteCount == 0)

        // Undo delete so we can test search across thought/quote/translation/chapter/page!
        w.undoManager?.undo()
        sidebar.setSearchQuery("contents") // chapter (case-insensitive)
        #expect(sidebar.displayedNotes.count == 1)
        sidebar.setSearchQuery("吞吐量译文") // translation (Chinese substring)
        #expect(sidebar.displayedNotes.count == 1)
        sidebar.setSearchQuery("修改后的") // thought
        #expect(sidebar.displayedNotes.count == 1)
        sidebar.setSearchQuery("绝对不存在的词XYZ")
        #expect(sidebar.displayedNotes.isEmpty)
        #expect(!sidebar.emptyLabel.isHidden)
        sidebar.setSearchQuery("")
        #expect(sidebar.displayedNotes.count == 1)
    }

    // 5. Constraint #2: Content-changed old-version migration (explicit, undoable, preserves old fp & quote, no ReadingHistory dependency)
    @Test func contentChangedOldVersionMigrationIsExplicitUndoableAndSelectiveForHighlights() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let pdfURL = dir.appendingPathComponent("Paper.pdf")
        try makeSimplePDF([
            ["Unique relocated sentence alpha.", "Shared repeated line beta.", "Will be removed gamma.", "Standalone hl one delta.", "Standalone hl two epsilon."]
        ], to: pdfURL)

        let notesURL = dir.appendingPathComponent("notes.json")
        let store = NoteStore(storageURL: notesURL)
        // Deliberately NO ReadingHistory! Migration detection & linking MUST work without ReadingHistory.
        let r = Reader(history: nil, notes: store)
        let w = host(r)
        let space = try #require(w.contentView as? ReadingWorkspace)
        try r.open(pdfURL)
        let oldFP = try #require(r.currentFingerprint)
        let p1 = try #require(r.view.document?.page(at: 0))

        // Create 3 notes + 4 highlights (2 matching note anchorKeys, 2 standalone)
        try selectText("Unique relocated sentence alpha.", on: p1, in: r)
        let hl1 = try #require(r.highlightCurrentSelection(undoManager: nil))
        let snapN1 = try #require(r.currentSelectionSnapshot())
        let n1 = try #require(r.saveNote(from: snapN1, thought: "Note 1", translation: nil, translationSource: nil))

        try selectText("Shared repeated line beta.", on: p1, in: r)
        let hl2 = try #require(r.highlightCurrentSelection(undoManager: nil))
        let snapN2 = try #require(r.currentSelectionSnapshot())
        let n2 = try #require(r.saveNote(from: snapN2, thought: "Note 2", translation: nil, translationSource: nil))

        try selectText("Will be removed gamma.", on: p1, in: r)
        let snapN3 = try #require(r.currentSelectionSnapshot())
        _ = try #require(r.saveNote(from: snapN3, thought: "Note 3", translation: nil, translationSource: nil))

        try selectText("Standalone hl one delta.", on: p1, in: r)
        let standalone1 = try #require(r.highlightCurrentSelection(undoManager: nil))
        try selectText("Standalone hl two epsilon.", on: p1, in: r)
        let standalone2 = try #require(r.highlightCurrentSelection(undoManager: nil))
        _ = (hl1, hl2, standalone1, standalone2)

        // Overwrite Paper.pdf at same path with modified content (v2):
        // alpha moved to page 2 (unique), beta appears twice (ambiguous), gamma removed (notFound).
        try makeSimplePDF([
            ["New intro page.", "Shared repeated line beta."],
            ["Unique relocated sentence alpha.", "Shared repeated line beta."]
        ], to: pdfURL)

        try r.open(pdfURL)
        let newFP = try #require(r.currentFingerprint)
        try #require(newFP != oldFP)

        // MUST NOT silently migrate!
        #expect(store.notes(for: newFP).isEmpty)
        let pending = try #require(r.pendingOldVersion)
        #expect(pending.sourceFingerprint == oldFP)
        #expect(pending.noteCount == 3)
        #expect(pending.standaloneHighlightCount == 2)

        // User explicitly clicks "关联到当前文件"
        let summary = await r.associatePendingOldVersion(undoManager: w.undoManager)
        let result = try #require(summary)
        #expect(result.locatedCount == 1)
        #expect(result.ambiguousCount == 1)
        #expect(result.notFoundCount == 1)
        #expect(result.migratedHighlightCount == 2)
        #expect(result.unmigratedHighlightCount == 2)

        // Notes are now visible under newFP, while original note fingerprints & quotes are NEVER overwritten!
        #expect(store.notes(for: newFP).count == 3)
        #expect(store.notes.first(where: { $0.id == n1.id })?.documentFingerprint == oldFP)
        #expect(store.notes.first(where: { $0.id == n1.id })?.source.rawQuote == "Unique relocated sentence alpha.")
        #expect(store.notes.first(where: { $0.id == n2.id })?.documentFingerprint == oldFP)

        // Only the 2 note-matched highlights are visible under newFP; standalone highlights stayed on old version!
        #expect(store.highlights(for: newFP).count == 2)
        // Undo reverts association cleanly!
        w.undoManager?.undo()
        #expect(store.notes(for: newFP).isEmpty)
        #expect(store.highlights(for: newFP).isEmpty)
        #expect(r.pendingOldVersion?.sourceFingerprint == oldFP)
        _ = space
    }

    // 6. Constraints #3 & #9: Missing file offline reading, Welcome/Popover noted docs independent of history, non-destructive corrupt backups
    @Test func missingFileOfflineReadingNotedDocumentsAndNonDestructiveCorruptBackups() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let pdfURL = dir.appendingPathComponent("Vanishing.pdf")
        try makeSimplePDF([["Disappearing document text line."]], to: pdfURL)
        let history = ReadingHistory(storageURL: dir.appendingPathComponent("history.json"))
        let notes = NoteStore(storageURL: dir.appendingPathComponent("notes.json"))
        let r = Reader(history: history, notes: notes)
        let w = host(r)
        let space = try #require(w.contentView as? ReadingWorkspace)

        try r.open(pdfURL)
        let fp = try #require(r.currentFingerprint)
        let p = try #require(r.view.document?.page(at: 0))
        try selectText("Disappearing document", on: p, in: r)
        let snapVanish = try #require(r.currentSelectionSnapshot())
        _ = try #require(r.saveNote(from: snapVanish, thought: "离线仍可读", translation: nil, translationSource: nil))

        // Delete PDF and clear all ReadingHistory!
        try FileManager.default.removeItem(at: pdfURL)
        history.clearAll()
        #expect(history.records.isEmpty)

        // NoteStore.notedDocuments() still lists Vanishing.pdf as unavailable with 1 note!
        let noted = notes.notedDocuments()
        #expect(noted.count == 1)
        #expect(noted[0].displayName == "Vanishing.pdf")
        #expect(noted[0].noteCount == 1)
        #expect(!noted[0].fileAvailable)

        // Offline reading in NotesSidebar without any open PDFDocument!
        let rOffline = Reader(history: history, notes: notes)
        let wOffline = host(rOffline)
        let spaceOffline = try #require(wOffline.contentView as? ReadingWorkspace)
        spaceOffline.showNotesOffline(fingerprint: fp)
        spaceOffline.layoutSubtreeIfNeeded()
        #expect(rOffline.view.document == nil)
        #expect(spaceOffline.notesSidebar.displayedNotes.count == 1)
        #expect(spaceOffline.notesSidebar.displayedNotes[0].thought == "离线仍可读")
        #expect(!spaceOffline.notesSidebar.offlineBanner.isHidden)

        // Constraint #9: Repeated corrupt loads MUST NOT overwrite previous .corrupt backup!
        let corruptURL = dir.appendingPathComponent("repeat-corrupt.json")
        let firstBad = Data("{bad one".utf8)
        let secondBad = Data("{bad two".utf8)
        try firstBad.write(to: corruptURL)
        let s = NoteStore(storageURL: corruptURL)
        s.load()
        guard case let .corruptData(backup1) = s.lastLoadIssue else {
            Issue.record("Expected first corruptData issue"); return
        }
        try secondBad.write(to: corruptURL)
        s.load()
        guard case let .corruptData(backup2) = s.lastLoadIssue else {
            Issue.record("Expected second corruptData issue"); return
        }
        #expect(backup1 != backup2)
        #expect(try Data(contentsOf: backup1) == firstBad)
        #expect(try Data(contentsOf: backup2) == secondBad)
        _ = space
    }

    // 7. Constraint #8: Tab switching without PDF reflow + 500 synthetic notes reusable table
    @Test func sidebarTabSwitchPreservesPDFGeometryAndHandles500Notes() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let sampleA = dir.appendingPathComponent("A-columns.pdf")
        try ColumnSample.columns.pdf().write(to: sampleA, options: .atomic)
        let notesURL = dir.appendingPathComponent("notes-500.json")
        let store = NoteStore(storageURL: notesURL)
        let fp = try ReadingHistory.fingerprint(of: sampleA)

        // Seed 500 synthetic notes
        for i in 0..<500 {
            let snap = SelectionSnapshot(
                pageIndex: 0, printedPageLabel: "1", chapterTitle: i % 2 == 0 ? "Chapter A" : "Chapter B",
                rawQuote: "Synthetic excerpt number \(i)", normalizedQuote: "Synthetic excerpt number \(i)",
                prefix: "", suffix: "",
                lineRects: [CodableRect(CGRect(x: 44, y: 700 - Double(i % 20) * 12, width: 120, height: 12))],
                lineRanges: [CodableRange(NSRange(location: i, length: 10))],
                columnFractionX: 0.25, columnSide: "left"
            )
            _ = store.addNote(
                documentFingerprint: fp, documentTitle: "A-columns.pdf", pageCount: 1,
                lastPath: sampleA.path, source: snap,
                thought: i == 345 ? "特殊定位标记_NEEDLE_345" : "Note thought \(i)",
                translation: nil, translationSource: nil
            )
        }

        let r = Reader(notes: store)
        let w = host(r)
        let space = try #require(w.contentView as? ReadingWorkspace)
        try r.open(sampleA)
        let page = try #require(r.view.document?.page(at: 0))
        try selectText("levels off", on: page, in: r)

        // Pin query sidebar, record PDFView frame & selection, switch to Notes tab -> NO reflow, selection preserved!
        space.togglePin()
        space.layoutSubtreeIfNeeded()
        let pdfFrameBefore = r.view.frame
        space.selectSidebarTab(.notes)
        space.layoutSubtreeIfNeeded()
        #expect(r.view.frame == pdfFrameBefore)
        #expect(r.view.currentSelection?.string == "levels off")
        #expect(space.notesSidebar.tableView.numberOfRows == 500)

        // Filter 500 notes quickly
        let start = CFAbsoluteTimeGetCurrent()
        space.notesSidebar.setSearchQuery("NEEDLE_345")
        let elapsed = CFAbsoluteTimeGetCurrent() - start
        #expect(space.notesSidebar.tableView.numberOfRows == 1)
        #expect(elapsed < 0.5)
        space.notesSidebar.setSearchQuery("")
        #expect(space.notesSidebar.tableView.numberOfRows == 500)

        // Narrow window (520pt) + outline stacks cleanly without overlapping PDFView
        w.setContentSize(CGSize(width: 520, height: 680))
        space.toggleOutline()
        space.layoutSubtreeIfNeeded()
        #expect(!space.outline.frame.intersects(space.card.frame))
        #expect(!space.outline.frame.intersects(r.view.frame))
    }

    // 8. Constraint #11: Highlight removal (hit test, duplicate guard, overlapping grouping, cross-page, legacy, undo order, read-only PDF)
    @Test func highlightRemovalContextMenuDeduplicationCrossPageLegacyAndUndoOrder() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let pdfURL = dir.appendingPathComponent("HLTest.pdf")
        try makeSimplePDF([
            ["First line alpha bravo charlie.", "Second line delta echo foxtrot.", "Bottom line golf hotel."],
            ["Page two top line india juliet.", "Page two second line kilo lima."]
        ], to: pdfURL)
        let hashBefore = try ReadingHistory.fingerprint(of: pdfURL)
        let mtimeBefore = try FileManager.default.attributesOfItem(atPath: pdfURL.path)[.modificationDate] as? Date

        let notesURL = dir.appendingPathComponent("notes.json")
        let store = NoteStore(storageURL: notesURL)
        let r = Reader(notes: store)
        let w = host(r)
        let space = try #require(w.contentView as? ReadingWorkspace)
        try r.open(pdfURL)
        let doc = try #require(r.view.document)
        let p1 = try #require(doc.page(at: 0))
        let p2 = try #require(doc.page(at: 1))
        let fp = try #require(r.currentFingerprint)

        func nextEventTick() {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005))
        }

        // 11d: Duplicate highlight prevention
        try selectText("alpha bravo", on: p1, in: r)
        let h1 = try #require(r.highlightCurrentSelection(undoManager: w.undoManager))
        nextEventTick()
        #expect(store.highlights.count == 1)
        let dupAttempt = r.highlightCurrentSelection(undoManager: w.undoManager)
        nextEventTick()
        #expect(dupAttempt == nil)
        #expect(store.highlights.count == 1)

        // Save a note on the same phrase to verify independence (11e)
        let snapKeep = try #require(r.currentSelectionSnapshot())
        let note = try #require(r.saveNote(from: snapKeep, thought: "Keep me", translation: nil, translationSource: nil))

        // Add a second overlapping highlight with different anchorKey ("alpha bravo charlie.")
        try selectText("alpha bravo charlie.", on: p1, in: r)
        let h2 = try #require(r.highlightCurrentSelection(undoManager: w.undoManager))
        nextEventTick()
        #expect(store.highlights.count == 2)

        // Add a cross-page highlight (Bottom line golf hotel. -> Page two top line india juliet.)
        let p1Str = try #require(p1.string) as NSString
        let p2Str = try #require(p2.string) as NSString
        let crossSel = try #require(doc.selection(
            from: p1, atCharacterIndex: p1Str.range(of: "golf hotel.").location,
            to: p2, atCharacterIndex: NSMaxRange(p2Str.range(of: "india juliet.")) - 1
        ))
        r.view.currentSelection = crossSel
        let hCross = try #require(r.highlightCurrentSelection(undoManager: w.undoManager))
        nextEventTick()
        #expect(hCross.allPageRegions.count == 2)
        #expect(store.highlights.count == 3)

        // Add a legacy highlight (pageRegions == nil) on "delta echo" + a legacy duplicate with same anchorKey (11c)
        let deltaRange = p1Str.range(of: "delta echo")
        let deltaRect = try #require(p1.selection(for: deltaRange)).bounds(for: p1)
        let legacyHL1 = Highlight(
            id: UUID(), documentFingerprint: fp, pageIndex: 0,
            lineRects: [CodableRect(deltaRect)], pageRegions: nil,
            colorName: "yellow", anchorKey: "legacy-delta", createdAt: Date(timeIntervalSinceNow: -10)
        )
        let legacyHL2 = Highlight(
            id: UUID(), documentFingerprint: fp, pageIndex: 0,
            lineRects: [CodableRect(deltaRect)], pageRegions: nil,
            colorName: "yellow", anchorKey: "legacy-delta", createdAt: Date()
        )
        store.insertHighlight(legacyHL1)
        store.insertHighlight(legacyHL2)
        HighlightRenderer.apply(legacyHL1, to: doc)
        HighlightRenderer.apply(legacyHL2, to: doc)
        #expect(store.highlights.count == 5)

        // 11a: Right-click menu(for:) on highlight contains "移除高亮", off highlight does NOT;
        // does not alter selection, scroll, open composer, or trigger/dismiss preview!
        try selectText("First line", on: p1, in: r)
        r.dismissPreview()
        #expect(r.previewResult == nil)
        let selBefore = r.view.currentSelection?.string
        let scrollBefore = r.view.documentView?.enclosingScrollView?.contentView.bounds.origin
        let h1ViewPt = r.view.convert(CGPoint(x: h1.lineRects[0].cgRect.midX, y: h1.lineRects[0].cgRect.midY), from: p1)
        let h1WinPt = r.view.convert(h1ViewPt, to: nil)
        let rightClickOnHL = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: h1WinPt, modifierFlags: [],
            timestamp: 0, windowNumber: w.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
        ))
        let menuOnHL = r.view.menu(for: rightClickOnHL)
        #expect(menuOnHL?.items.contains(where: { $0.title == "移除高亮" }) == true)
        #expect(r.view.currentSelection?.string == selBefore)
        #expect(r.previewResult == nil)
        #expect(r.view.documentView?.enclosingScrollView?.contentView.bounds.origin == scrollBefore)

        // Also when composer is open, right-click on highlight keeps composer open & preview intact!
        r.previewSelection()
        w.composeNote()
        space.layoutSubtreeIfNeeded()
        #expect(!space.panel.noteComposer.isHidden)
        let previewBefore = r.previewResult?.query
        _ = r.view.menu(for: rightClickOnHL)
        #expect(!space.panel.noteComposer.isHidden)
        #expect(r.previewResult?.query == previewBefore)
        space.panel.noteComposer.collapse()

        let emptyViewPt = r.view.convert(CGPoint(x: 10, y: 10), from: p1)
        let emptyWinPt = r.view.convert(emptyViewPt, to: nil)
        let rightClickOffHL = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: emptyWinPt, modifierFlags: [],
            timestamp: 0, windowNumber: w.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 1
        ))
        let menuOffHL = r.view.menu(for: rightClickOffHL)
        #expect(menuOffHL?.items.contains(where: { $0.title == "移除高亮" }) != true)

        // 11b: Hit test on 2nd page of cross-page highlight + remove -> removes from BOTH pages
        let p2Rect = hCross.allPageRegions[1].lineRects[0].cgRect
        let crossHits = r.highlightsHit(on: p2, at: CGPoint(x: p2Rect.midX, y: p2Rect.midY))
        #expect(crossHits.map(\.id) == [hCross.id])
        r.removeHighlightAt(pageIndex: 1, pagePoint: CGPoint(x: p2Rect.midX, y: p2Rect.midY), undoManager: w.undoManager)
        nextEventTick()
        #expect(store.highlights.count == 4)
        #expect(!p2.annotations.contains { HighlightRenderer.highlightID(for: $0) == hCross.id.uuidString })
        #expect(!p1.annotations.contains { HighlightRenderer.highlightID(for: $0) == hCross.id.uuidString })

        // Undo restores cross-page highlight at its original index (2) & on BOTH pages!
        w.undoManager?.undo()
        nextEventTick()
        #expect(store.highlights.count == 5)
        #expect(store.highlights[2].id == hCross.id)
        #expect(p1.annotations.contains { HighlightRenderer.highlightID(for: $0) == hCross.id.uuidString })
        #expect(p2.annotations.contains { HighlightRenderer.highlightID(for: $0) == hCross.id.uuidString })

        // 11c: Overlapping point ("alpha bravo" hits BOTH h1 and h2) -> removes only newest (h2), leaves h1, keeps note!
        let overlapPt = CGPoint(x: h1.lineRects[0].cgRect.midX, y: h1.lineRects[0].cgRect.midY)
        r.removeHighlightAt(pageIndex: 0, pagePoint: overlapPt, undoManager: w.undoManager)
        nextEventTick()
        #expect(store.highlights.count == 4)
        #expect(!store.highlights.contains { $0.id == h2.id })
        #expect(store.highlights.contains { $0.id == h1.id })
        #expect(store.notes.first?.id == note.id && store.notes.first?.thought == "Keep me")

        // 11b + 11c: Legacy duplicate anchorKey entries removed TOGETHER in ONE undo step & restored together!
        let removedDupCount = r.removeHighlightAt(pageIndex: 0, pagePoint: CGPoint(x: deltaRect.midX, y: deltaRect.midY), undoManager: w.undoManager)
        nextEventTick()
        #expect(removedDupCount == 2)
        #expect(!store.highlights.contains { $0.id == legacyHL1.id || $0.id == legacyHL2.id })
        w.undoManager?.undo()
        nextEventTick()
        #expect(store.highlights.contains { $0.id == legacyHL1.id })
        #expect(store.highlights.contains { $0.id == legacyHL2.id })
        w.undoManager?.redo()
        nextEventTick()
        #expect(!store.highlights.contains { $0.id == legacyHL1.id || $0.id == legacyHL2.id })

        // 11h: Foreign-fingerprint highlight removal must NOT touch current PDF's annotations!
        let foreignHL = Highlight(
            id: UUID(), documentFingerprint: "other-doc-fingerprint-999", pageIndex: 0,
            lineRects: [CodableRect(deltaRect)], pageRegions: nil,
            colorName: "yellow", anchorKey: "foreign", createdAt: Date()
        )
        store.insertHighlight(foreignHL)
        let annCountBefore = p1.annotations.count + p2.annotations.count
        r.removeHighlightsBatch(ids: [foreignHL.id], undoManager: nil)
        #expect(p1.annotations.count + p2.annotations.count == annCountBefore)

        // 11a: Selection-based keyboard removal ("移除选区内的高亮")
        try selectText("alpha bravo", on: p1, in: r)
        #expect(r.hasHighlightsInCurrentSelection)
        w.removeHighlightsInSelection()
        nextEventTick()
        #expect(!store.highlights.contains { $0.id == h1.id })
        #expect(!r.hasHighlightsInCurrentSelection)
        // Note still intact!
        #expect(store.notes.count == 1)

        // Cold restart confirms removed highlights do NOT reappear!
        let storeReload = NoteStore(storageURL: notesURL)
        storeReload.load()
        #expect(storeReload.highlights.map(\.id) == [hCross.id])
        #expect(storeReload.notes.count == 1)

        // Original PDF untouched (SHA-256 & mtime unchanged)
        #expect(try ReadingHistory.fingerprint(of: pdfURL) == hashBefore)
        #expect((try FileManager.default.attributesOfItem(atPath: pdfURL.path)[.modificationDate] as? Date) == mtimeBefore)
        _ = space
    }

    // 9. Constraints #3 & #5: Cross-page note emphasis covers BOTH pages + RecentListView Popover shows noted docs after history.clearAll()
    @Test func crossPageNoteEmphasisAndPopoverNotedDocumentsIndependentOfHistory() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let pdfURL = dir.appendingPathComponent("TwoPageNote.pdf")
        try makeSimplePDF([
            ["Page one opening line.", "Page one ending bridge phrase."],
            ["Page two continuation phrase.", "Page two final line."]
        ], to: pdfURL)

        let history = ReadingHistory(storageURL: dir.appendingPathComponent("history.json"))
        let notes = NoteStore(storageURL: dir.appendingPathComponent("notes.json"))
        let r = Reader(history: history, notes: notes)
        let w = host(r)
        try r.open(pdfURL)
        let doc = try #require(r.view.document)
        let p1 = try #require(doc.page(at: 0))
        let p2 = try #require(doc.page(at: 1))

        let p1Str = try #require(p1.string) as NSString
        let p2Str = try #require(p2.string) as NSString
        let crossSel = try #require(doc.selection(
            from: p1, atCharacterIndex: p1Str.range(of: "bridge phrase.").location,
            to: p2, atCharacterIndex: NSMaxRange(p2Str.range(of: "continuation phrase.")) - 1
        ))
        r.view.currentSelection = crossSel
        let snap = try #require(r.currentSelectionSnapshot())
        #expect(snap.allPageRegions.count == 2)
        let note = try #require(r.saveNote(from: snap, thought: "跨页笔记", translation: nil, translationSource: nil))

        // Jump to cross-page note -> transient emphasis overlay covers BOTH pages!
        let outcome = await r.jumpToNote(note)
        #expect(outcome == .jumpedOriginal(pageIndex: 0))
        let overlay = try #require(r.view.emphasisOverlay as? NoteEmphasisOverlay)
        #expect(overlay.regions.map(\.pageIndex) == [0, 1])

        // Clear all ReadingHistory -> real NSPopover with RecentListView STILL renders "有笔记的文档" with visible row!
        history.clearAll()
        #expect(history.records.isEmpty)
        let anchorButton = NSButton(frame: CGRect(x: 20, y: 540, width: 32, height: 24))
        let popWin = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 640, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        popWin.contentView?.addSubview(anchorButton)
        popWin.orderFront(nil)
        defer { popWin.orderOut(nil) }

        let list = RecentListView(history: history, notes: notes, preferredWidth: 340)
        let vc = NSViewController()
        vc.view = list
        vc.preferredContentSize = NSSize(width: 340, height: list.preferredHeight)
        let pop = NSPopover()
        pop.behavior = .transient
        pop.contentViewController = vc
        pop.contentSize = vc.preferredContentSize
        pop.show(relativeTo: anchorButton.bounds, of: anchorButton, preferredEdge: .maxY)
        defer { pop.close() }
        list.layoutSubtreeIfNeeded()
        #expect(list.bounds.width >= 339)
        #expect(list.bounds.height >= list.preferredHeight - 2)
        #expect(!list.notedList.arrangedSubviews.isEmpty)
        #expect(list.notedList.arrangedSubviews[0].frame.height >= 24)
        _ = w
    }

    // 10. F13-C regression: Highlight context menu must exclude PDFKit in-memory annotation mutators
    // (Remove Highlight / Add Note / PDFMarkupStylePicker) and keep NoteStore, PDFView annotations,
    // and UndoManager strictly synchronized through menu invocation, undo (at original index), redo, and cold restart.
    @Test func highlightContextMenuExcludesPDFKitAnnotationMutatorsAndStaysConsistent() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let pdfURL = dir.appendingPathComponent("F13C.pdf")
        try makeSimplePDF([
            ["Alpha sentence one.", "Bravo sentence two.", "Charlie sentence three."]
        ], to: pdfURL)
        let hashBefore = try ReadingHistory.fingerprint(of: pdfURL)
        let mtimeBefore = try FileManager.default.attributesOfItem(atPath: pdfURL.path)[.modificationDate] as? Date

        let notesURL = dir.appendingPathComponent("notes.json")
        let store = NoteStore(storageURL: notesURL)
        let r = Reader(notes: store)
        let w = host(r)
        try r.open(pdfURL)
        let doc = try #require(r.view.document)
        let page = try #require(doc.page(at: 0))

        func nextEventTick() {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005))
        }

        try selectText("Alpha sentence", on: page, in: r)
        let h0 = try #require(r.highlightCurrentSelection(undoManager: w.undoManager))
        nextEventTick()
        try selectText("Bravo sentence", on: page, in: r)
        let h1 = try #require(r.highlightCurrentSelection(undoManager: w.undoManager))
        nextEventTick()
        try selectText("Charlie sentence", on: page, in: r)
        let h2 = try #require(r.highlightCurrentSelection(undoManager: w.undoManager))
        nextEventTick()
        try #require(store.highlights.map(\.id) == [h0.id, h1.id, h2.id])

        // Right-click on middle highlight h1 (index 1).
        let h1Rect = h1.lineRects[0].cgRect
        let h1ViewPt = r.view.convert(CGPoint(x: h1Rect.midX, y: h1Rect.midY), from: page)
        let h1WinPt = r.view.convert(h1ViewPt, to: nil)
        let rcOnHL = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: h1WinPt, modifierFlags: [],
            timestamp: 0, windowNumber: w.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
        ))
        let menu = try #require(r.view.menu(for: rcOnHL))

        // 1. Exactly ONE highlight-removal item ("移除高亮") may appear.
        let removeItems = menu.items.filter { item in
            let titleLower = item.title.lowercased()
            let sel = item.action.map { NSStringFromSelector($0) } ?? ""
            return titleLower.contains("remove highlight")
                || titleLower.contains("移除高亮")
                || titleLower.contains("删除高亮")
                || sel == "_removeMarkup:"
                || sel == "removeHighlightFromContextMenu:"
        }
        #expect(removeItems.count == 1, "Expected exactly 1 highlight removal item, got: \(removeItems.map { "\($0.title) (\($0.action.map(NSStringFromSelector) ?? "nil"))" })")
        #expect(removeItems.first?.title == "移除高亮")

        // 2. No PDFKit item that mutates in-memory PDFAnnotation without updating NoteStore (Remove Highlight, Add Note, PDFMarkupStylePicker, etc.).
        let roguePDFKitItems = menu.items.filter { item in
            if let v = item.view {
                let cls = NSStringFromClass(type(of: v)).lowercased()
                if cls.contains("markup") || cls.contains("highlight") || cls.contains("annotation") { return true }
            }
            let titleLower = item.title.lowercased()
            if titleLower == "remove highlight" || titleLower == "add note" || titleLower == "remove note" { return true }
            if let act = item.action {
                let sel = NSStringFromSelector(act)
                if sel == "_removeMarkup:" || sel == "_addNote:" || sel == "_removeNote:" || sel == "_editNote:" { return true }
            }
            return false
        }
        #expect(roguePDFKitItems.isEmpty, "Unexpected PDFKit annotation-mutating menu items: \(roguePDFKitItems.map { "\($0.title) action=\($0.action.map(NSStringFromSelector) ?? "nil") view=\($0.view.map { NSStringFromClass(type(of: $0)) } ?? "nil")" })")

        // 3. No leading, trailing, or consecutive duplicate separators.
        #expect(menu.items.first?.isSeparatorItem != true)
        #expect(menu.items.last?.isSeparatorItem != true)
        for pair in zip(menu.items, menu.items.dropFirst()) {
            #expect(!(pair.0.isSeparatorItem && pair.1.isSeparatorItem), "Found consecutive duplicate separators in highlight context menu")
        }

        // 4. Triggering the removal item through the real NSMenu synchronizes NoteStore, disk JSON, PDFView annotations, and UndoManager.
        let removeIdx = try #require(menu.items.firstIndex(where: { $0.title == "移除高亮" }))
        menu.performActionForItem(at: removeIdx)
        nextEventTick()

        #expect(store.highlights.map(\.id) == [h0.id, h2.id])
        #expect(!page.annotations.contains { HighlightRenderer.highlightID(for: $0) == h1.id.uuidString })
        #expect(w.undoManager?.canUndo == true)
        #expect(w.undoManager?.undoActionName == "移除高亮")
        let diskAfterRemove = NoteStore(storageURL: notesURL)
        diskAfterRemove.load()
        #expect(diskAfterRemove.highlights.map(\.id) == [h0.id, h2.id])

        // 5. Undo restores h1 at its exact original index (1) in memory, disk JSON, and PDFPage annotations!
        w.undoManager?.undo()
        nextEventTick()
        #expect(store.highlights.map(\.id) == [h0.id, h1.id, h2.id])
        #expect(page.annotations.contains { HighlightRenderer.highlightID(for: $0) == h1.id.uuidString })
        let diskAfterUndo = NoteStore(storageURL: notesURL)
        diskAfterUndo.load()
        #expect(diskAfterUndo.highlights.map(\.id) == [h0.id, h1.id, h2.id])

        // 6. Redo removes h1 again, and cold restart into a fresh Reader does NOT resurrect h1!
        w.undoManager?.redo()
        nextEventTick()
        #expect(store.highlights.map(\.id) == [h0.id, h2.id])
        #expect(!page.annotations.contains { HighlightRenderer.highlightID(for: $0) == h1.id.uuidString })

        let coldStore = NoteStore(storageURL: notesURL)
        coldStore.load()
        let coldReader = Reader(notes: coldStore)
        let coldWin = host(coldReader)
        try coldReader.open(pdfURL)
        let coldPage = try #require(coldReader.view.document?.page(at: 0))
        #expect(coldStore.highlights.map(\.id) == [h0.id, h2.id])
        #expect(!coldPage.annotations.contains { HighlightRenderer.highlightID(for: $0) == h1.id.uuidString })
        #expect(coldPage.annotations.contains { HighlightRenderer.highlightID(for: $0) == h0.id.uuidString })
        #expect(coldPage.annotations.contains { HighlightRenderer.highlightID(for: $0) == h2.id.uuidString })
        _ = coldWin

        // 7. Off-highlight menu remains PDFKit default (contains zoom/page items, no "移除高亮").
        let offViewPt = r.view.convert(CGPoint(x: 10, y: 10), from: page)
        let offWinPt = r.view.convert(offViewPt, to: nil)
        let rcOffHL = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: offWinPt, modifierFlags: [],
            timestamp: 0, windowNumber: w.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 1
        ))
        let offMenu = try #require(r.view.menu(for: rcOffHL))
        #expect(!offMenu.items.contains { $0.title == "移除高亮" })
        #expect(offMenu.items.contains { $0.action == #selector(PDFView.zoomIn(_:)) })

        // 8. Original PDF stays strictly read-only.
        #expect(try ReadingHistory.fingerprint(of: pdfURL) == hashBefore)
        #expect((try FileManager.default.attributesOfItem(atPath: pdfURL.path)[.modificationDate] as? Date) == mtimeBefore)
    }
}
