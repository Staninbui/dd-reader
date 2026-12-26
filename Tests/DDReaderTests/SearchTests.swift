import Testing
import PDFKit
@testable import DDReader
@testable import ColumnSamples

@MainActor
@Suite(.exclusive)
struct SearchTests {
    private func book() throws -> Reader {
        _ = NSApplication.shared
        let reader = Reader()
        try reader.open(SelectionRegressionTests.fixtures.get().appendingPathComponent("D.pdf"))
        return reader
    }

    private func host(_ r: Reader) -> ReadingWindow {
        let w = ReadingWindow(contentRect: r.view.bounds, styleMask: .titled, backing: .buffered, defer: false)
        w.reader = r
        NotificationCenter.default.removeObserver(w, name: NSApplication.didResignActiveNotification, object: nil)
        let session = DictionarySession(service: TestDictionary([:]), speaker: Speaker())
        w.contentView = ReadingWorkspace(reader: r, dictionary: session)
        w.contentView?.layoutSubtreeIfNeeded()
        return w
    }

    private func makeLargeBook(pages: Int) throws -> URL {
        let doc = PDFDocument()
        let rect = CGRect(x: 0, y: 0, width: 612, height: 792)
        for index in 0..<pages {
            let data = NSMutableData()
            var box = rect
            let context = try #require(CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil))
            context.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            NSColor.white.setFill()
            rect.fill()
            let lines = [
                "Chapter \(index + 1): Systems Performance",
                "Page \(index + 1) discusses alphaMarker latency and bandwidth.",
                index >= pages / 2 ? "Second half introduces betaMarker optimization." : "Early section covers fundamentals."
            ]
            for (lineIndex, line) in lines.enumerated() {
                (line as NSString).draw(
                    at: CGPoint(x: 50, y: 700 - lineIndex * 42),
                    withAttributes: [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor.black]
                )
            }
            NSGraphicsContext.restoreGraphicsState()
            context.endPDFPage()
            context.closePDF()
            let page = try #require(PDFDocument(data: data as Data)?.page(at: 0))
            doc.insert(page, at: index)
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("DD-F10-Large-\(UUID().uuidString).pdf")
        try #require(doc.write(to: url))
        return url
    }

    private func makeScanOnlyBook() throws -> URL {
        let rect = CGRect(x: 0, y: 0, width: 612, height: 792)
        let image = NSImage(size: rect.size)
        image.lockFocus()
        NSColor.white.setFill()
        rect.fill()
        ("Scanned image page without text layer" as NSString).draw(
            at: CGPoint(x: 60, y: 680),
            withAttributes: [.font: NSFont.systemFont(ofSize: 20), .foregroundColor: NSColor.black]
        )
        image.unlockFocus()
        let doc = PDFDocument()
        doc.insert(try #require(PDFPage(image: image)), at: 0)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("DD-F10-Scan-\(UUID().uuidString).pdf")
        try #require(doc.write(to: url))
        return url
    }

    @Test func repeatedSentenceCountNavigationAndWrap() async throws {
        let r = try book()
        let w = host(r)
        let space = try #require(w.contentView as? ReadingWorkspace)

        w.openSearch()
        #expect(space.searchBar.isOpen)
        r.search.search("Throughput levels off before memory runs out.")
        await r.search.waitUntilFinished()

        #expect(r.search.state == .ready)
        #expect(r.search.matches.count == 2)
        #expect(r.search.currentIndex == 0)
        #expect(r.search.statusText == "1 / 2")
        #expect(r.pageNumber == 1)

        let highlights1 = try #require(r.view.highlightedSelections)
        #expect(highlights1.count == 2)
        #expect(highlights1.contains { $0.color == DocumentSearch.currentColor })
        #expect(highlights1.contains { $0.color == DocumentSearch.otherColor })

        w.nextSearchMatch()
        #expect(r.search.currentIndex == 1)
        #expect(r.search.statusText == "2 / 2")
        #expect(r.pageNumber == 2)

        w.nextSearchMatch()
        #expect(r.search.currentIndex == 0)
        #expect(r.search.statusText == "1 / 2")
        #expect(r.pageNumber == 1)

        w.previousSearchMatch()
        #expect(r.search.currentIndex == 1)
        #expect(r.search.statusText == "2 / 2")
        #expect(r.pageNumber == 2)
    }

    @Test func highlightsSeparateFromSelectionAndLookup() async throws {
        let r = try book()
        let w = host(r)
        let doc = try #require(r.view.document)
        let page1 = try #require(doc.page(at: 0))
        let page2 = try #require(doc.page(at: 1))

        let manualRange = (page1.string! as NSString).range(of: "See Table 1 for rates.")
        let manual = try #require(page1.selection(for: manualRange))
        r.view.currentSelection = manual

        w.openSearch()
        r.search.search("Throughput")
        await r.search.waitUntilFinished()
        #expect(r.search.matches.count == 2)
        #expect(r.view.currentSelection?.string == "See Table 1 for rates.")
        #expect(r.view.highlightedSelections?.count == 2)

        // Move to page 2 match and look up a different word while search stays open.
        w.nextSearchMatch()
        #expect(r.pageNumber == 2)
        let batchRect = try #require(page2.selection(for: (page2.string! as NSString).range(of: "Batch"))).bounds(for: page2)
        r.preview(at: r.view.convert(CGPoint(x: batchRect.midX, y: batchRect.midY), from: page2))
        #expect(r.previewResult?.query == "Batch")
        #expect(r.view.currentSelection?.string == "Batch")
        #expect(r.view.highlightedSelections?.count == 2)
    }

    @Test func closeRestoresPositionScaleAndSelection() async throws {
        // Case 1: manual selection + custom zoom on page 1.
        do {
            let r = try book()
            let w = host(r)
            let space = try #require(w.contentView as? ReadingWorkspace)
            let page1 = try #require(r.view.currentPage)
            r.zoom(by: 1.8 / r.view.scaleFactor)
            let targetRange = (page1.string! as NSString).range(of: "See Table 1 for rates.")
            let selection = try #require(page1.selection(for: targetRange))
            let rect = selection.bounds(for: page1)
            r.view.go(to: rect.insetBy(dx: -20, dy: -30), on: page1)
            r.view.currentSelection = selection
            let beforeRect = r.view.convert(rect, from: page1)
            let beforeScale = r.view.scaleFactor

            w.openSearch()
            r.search.search("Equation")
            await r.search.waitUntilFinished()
            #expect(r.pageNumber == 3)
            r.zoom(by: 0.7)

            w.closeSearch()
            #expect(!space.searchBar.isOpen)
            #expect(r.view.highlightedSelections == nil)
            #expect(r.pageNumber == 1)
            #expect(abs(r.view.scaleFactor - beforeScale) < 0.001)
            let afterRect = r.view.convert(rect, from: page1)
            #expect(abs(afterRect.midX - beforeRect.midX) < 2 && abs(afterRect.midY - beforeRect.midY) < 2)
            #expect(r.view.currentSelection?.string == "See Table 1 for rates.")
            #expect(r.previewResult == nil)
        }

        // Case 2: active word/sentence lookup preview on page 1 restored after closing search.
        do {
            let r = try book()
            let w = host(r)
            let page1 = try #require(r.view.currentPage)
            let wordRect = try #require(page1.selection(for: (page1.string! as NSString).range(of: "Throughput"))).bounds(for: page1)
            r.preview(at: r.view.convert(CGPoint(x: wordRect.midX, y: wordRect.midY), from: page1))
            try #require(r.previewResult?.query == "Throughput")

            w.openSearch()
            r.search.search("Equation")
            await r.search.waitUntilFinished()
            #expect(r.pageNumber == 3)

            w.closeSearch()
            #expect(r.pageNumber == 1)
            #expect(r.view.highlightedSelections == nil)
            #expect(r.view.currentSelection?.string == "Throughput")
            #expect(r.previewResult?.query == "Throughput")
        }
    }

    @Test func progressiveSearchCancellationAndDocumentSwitch() async throws {
        let largeURL = try makeLargeBook(pages: 24)
        defer { try? FileManager.default.removeItem(at: largeURL) }

        let r = Reader()
        _ = NSApplication.shared
        try r.open(largeURL)
        let w = host(r)
        r.search.pageBatchSize = 2

        var yieldedBatches = 0
        var resumeGate: CheckedContinuation<Void, Never>?
        var batchReached: CheckedContinuation<Void, Never>?
        r.search.onBatchYield = {
            yieldedBatches += 1
            if yieldedBatches == 1 {
                batchReached?.resume()
                batchReached = nil
                await withCheckedContinuation { cont in
                    resumeGate = cont
                }
            } else {
                await Task.yield()
            }
        }

        // 1. Progressive results + free scrolling during search.
        w.openSearch()
        r.search.search("alphaMarker")
        try #require(r.search.isSearching)
        await withCheckedContinuation { cont in
            if yieldedBatches >= 1 { cont.resume() }
            else { batchReached = cont }
        }
        #expect(r.search.isSearching)
        #expect(r.search.matches.count == 2)
        #expect(r.search.statusText == "1 / 2…")
        let page10 = try #require(r.view.document?.page(at: 9))
        r.view.go(to: page10)
        #expect(r.pageNumber == 10)

        resumeGate?.resume()
        resumeGate = nil
        await r.search.waitUntilFinished()
        #expect(r.search.state == .ready)
        #expect(r.search.matches.count == 24)
        #expect(r.search.statusText == "1 / 24")
        // Streaming remaining pages must not yank the user away from their scrolled page.
        #expect(r.pageNumber == 10)

        // 2. Rapid replacement cancels old search without leaking stale results.
        yieldedBatches = 0
        r.search.search("alphaMarker")
        try #require(r.search.isSearching)
        await withCheckedContinuation { cont in
            if yieldedBatches >= 1 { cont.resume() }
            else { batchReached = cont }
        }
        #expect(r.search.matches.count == 2)
        r.search.onBatchYield = nil
        r.search.search("betaMarker")
        resumeGate?.resume()
        resumeGate = nil
        await r.search.waitUntilFinished()
        #expect(r.search.query == "betaMarker")
        #expect(r.search.matches.count == 12)
        #expect(r.search.matches.allSatisfy { $0.pageIndex >= 12 })

        // 3. Clearing search cancels and removes highlights.
        r.search.search("")
        await r.search.waitUntilFinished()
        #expect(r.search.state == .idle)
        #expect(r.search.matches.isEmpty)
        #expect(r.view.highlightedSelections == nil)

        // 4. Switching document mid-search cancels old search and clears old highlights.
        yieldedBatches = 0
        r.search.onBatchYield = {
            yieldedBatches += 1
            if yieldedBatches == 1 {
                batchReached?.resume()
                batchReached = nil
                await withCheckedContinuation { cont in
                    resumeGate = cont
                }
            }
        }
        r.search.search("alphaMarker")
        try #require(r.search.isSearching)
        await withCheckedContinuation { cont in
            if yieldedBatches >= 1 { cont.resume() }
            else { batchReached = cont }
        }
        #expect(r.search.matches.count == 2)
        try r.open(SelectionRegressionTests.fixtures.get().appendingPathComponent("D.pdf"))
        resumeGate?.resume()
        resumeGate = nil
        await r.search.waitUntilFinished()
        #expect(r.search.matches.isEmpty)
        #expect(r.search.state == .idle)
        #expect(r.view.highlightedSelections == nil)
    }

    @Test func emptyNoMatchesAndNoTextLayerStates() async throws {
        let r = try book()
        let w = host(r)
        let space = try #require(w.contentView as? ReadingWorkspace)

        w.openSearch()
        r.search.search("   ")
        await r.search.waitUntilFinished()
        #expect(r.search.state == .idle)
        #expect(r.search.statusText.isEmpty)
        #expect(!space.searchBar.nextButton.isEnabled && !space.searchBar.previousButton.isEnabled)

        r.search.search("nonexistent_keyword_xyz")
        await r.search.waitUntilFinished()
        #expect(r.search.state == .noMatches)
        #expect(r.search.statusText == "无匹配")
        #expect(r.search.matches.isEmpty)
        #expect(r.view.highlightedSelections == nil)
        #expect(!space.searchBar.nextButton.isEnabled)

        let scanURL = try makeScanOnlyBook()
        defer { try? FileManager.default.removeItem(at: scanURL) }
        r.scans.textCount = { _ in 0 }
        try r.open(scanURL)
        w.openSearch()
        r.search.search("Scanned")
        await r.search.waitUntilFinished()
        #expect(r.search.state == .noTextLayer)
        #expect(r.search.statusText == "无文字层")
        #expect(r.search.unreadScans == 1)
        #expect(r.search.matches.isEmpty)
        #expect(r.view.highlightedSelections == nil)
    }

    @Test func searchDoesNotPolluteNavigationHistoryAndSyncsOutline() async throws {
        let r = try book()
        let w = host(r)
        let space = try #require(w.contentView as? ReadingWorkspace)
        space.toggleOutline()
        let doc = try #require(r.view.document)
        let page1 = try #require(doc.page(at: 0))
        let tableLink = try #require(page1.annotations.last)

        r.navigation.visit(tableLink.destination, link: tableLink, click: CGPoint(x: tableLink.bounds.midX, y: tableLink.bounds.midY))
        try #require(r.pageNumber == 2 && r.view.canGoBack && !r.view.canGoForward)

        w.openSearch()
        r.search.search("Table 1")
        await r.search.waitUntilFinished()
        #expect(r.search.matches.count >= 4)
        for _ in 0..<r.search.matches.count {
            w.nextSearchMatch()
        }
        // Navigation history must remain untouched by match stepping.
        #expect(r.view.canGoBack && !r.view.canGoForward)
        w.closeSearch()
        #expect(r.pageNumber == 2)
        #expect(space.outline.tree.selectedRow == 1)

        // Single goBack still goes straight back to page 1 Table 1 link.
        r.view.goBack(nil)
        #expect(r.pageNumber == 1)
        #expect(!r.view.canGoBack && r.view.canGoForward)
    }

    @Test func commandFFocusesSearchWithoutStealingActiveNoteInput() async throws {
        let r = try book()
        let w = host(r)
        let space = try #require(w.contentView as? ReadingWorkspace)

        // 1. From PDF view, ⌘F opens and focuses SearchBar.
        w.makeFirstResponder(r.view)
        w.openSearch()
        #expect(space.searchBar.isOpen)
        #expect(space.searchBar.isEditing())

        // Esc closes search and returns focus to PDF view.
        w.sendEvent(try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: w.windowNumber, context: nil, characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53
        )))
        #expect(!space.searchBar.isOpen)
        #expect(w.firstResponder === r.view)

        // 2. While typing in a note NSTextView, ⌘F must not steal focus or alter note content.
        let noteView = NSTextView(frame: CGRect(x: 0, y: 0, width: 200, height: 80))
        noteView.string = "正在输入的笔记草稿"
        space.addSubview(noteView)
        w.makeFirstResponder(noteView)
        try #require(w.firstResponder === noteView)

        w.openSearch()
        #expect(w.firstResponder === noteView)
        #expect(noteView.string == "正在输入的笔记草稿")
        #expect(!space.searchBar.isOpen)
        noteView.removeFromSuperview()
    }

    @Test func twoColumnWrappedPhraseAndZoomedNavigation() async throws {
        let r = try book()
        let w = host(r)
        let doc = try #require(PDFDocument(data: ColumnSample.columns.pdf()))
        r.view.document = doc
        let page = try #require(doc.page(at: 0))

        // Focus left column at 2.2x zoom.
        let leftRect = try #require(page.selection(for: (page.string! as NSString).range(of: "throughput"))).bounds(for: page)
        r.zoom(by: 2.2 / r.view.scaleFactor)
        r.view.go(to: leftRect.insetBy(dx: -20, dy: -20), on: page)
        let startLeft = r.view.convert(leftRect, from: page)
        let startScale = r.view.scaleFactor

        w.openSearch()
        // Wrapped across soft line break in left column.
        r.search.search("throughput levels off")
        await r.search.waitUntilFinished()
        #expect(r.search.matches.count == 1)
        let wrapped = try #require(r.search.matches.first)
        #expect(wrapped.selection.selectionsByLine().count == 2)

        // Search right column marker -> viewport pans horizontally so right column is visible.
        r.search.search("RIGHT_COLUMN_ONLY")
        await r.search.waitUntilFinished()
        #expect(r.search.matches.count == 1)
        let rightRect = try #require(page.selection(for: (page.string! as NSString).range(of: "RIGHT_COLUMN_ONLY"))).bounds(for: page)
        #expect(r.view.bounds.intersects(r.view.convert(rightRect, from: page)))

        // Close restores original zoomed left column position and scale.
        w.closeSearch()
        #expect(abs(r.view.scaleFactor - startScale) < 0.001)
        let endLeft = r.view.convert(leftRect, from: page)
        #expect(abs(endLeft.midX - startLeft.midX) < 2 && abs(endLeft.midY - startLeft.midY) < 2)
    }

    @Test func searchBarLayoutAndQueryEditingProtection() async throws {
        let r = try book()
        let w = host(r)
        let space = try #require(w.contentView as? ReadingWorkspace)

        // 1. Editing PreviewBar query field must not lose focus on ⌘F.
        let page1 = try #require(r.view.currentPage)
        let wordRect = try #require(page1.selection(for: (page1.string! as NSString).range(of: "Throughput"))).bounds(for: page1)
        r.preview(at: r.view.convert(CGPoint(x: wordRect.midX, y: wordRect.midY), from: page1))
        try #require(r.previewResult?.query == "Throughput")
        space.panel.showDetails(true)
        space.layoutSubtreeIfNeeded()
        // Focus PreviewBar's editable query field.
        let candidateField = space.panel.arrangedSubviews.compactMap { $0 as? NSStackView }
            .flatMap(\.arrangedSubviews).compactMap { $0 as? NSTextField }.first(where: \.isEditable)
        let queryField = try #require(candidateField)
        w.makeFirstResponder(queryField)
        try #require(space.panel.editingQuery)
        w.openSearch()
        #expect(space.panel.editingQuery)
        #expect(!space.searchBar.isOpen)

        // 2. Narrow window with outline + pinned sidebar: SearchBar fits inside PDF viewport without overlapping sidebars.
        w.makeFirstResponder(r.view)
        space.toggleOutline()
        space.togglePin()
        w.openSearch()
        for width: CGFloat in [940, 520, 720] {
            w.setContentSize(CGSize(width: width, height: 580))
            space.layoutSubtreeIfNeeded()
            #expect(space.searchBar.isOpen)
            #expect(r.view.frame.contains(space.searchBar.frame))
            #expect(!space.searchBar.frame.intersects(space.outline.frame))
            #expect(!space.searchBar.frame.intersects(space.card.frame))
        }

        // 3. Pressing ⌘F again while already open does not overwrite pre-search restore snapshot.
        r.search.search("Equation")
        await r.search.waitUntilFinished()
        #expect(r.pageNumber == 3)
        w.openSearch()
        #expect(space.searchBar.isEditing())
        r.search.search("Batch")
        await r.search.waitUntilFinished()
        #expect(r.pageNumber == 2)
        space.searchBar.closeButton.performClick(nil)
        #expect(!space.searchBar.isOpen)
        #expect(r.pageNumber == 1)
    }

    private func click(_ link: PDFAnnotation, in window: ReadingWindow) throws {
        let view = try #require(window.reader?.view)
        let page = try #require(link.page)
        let local = view.convert(CGPoint(x: link.bounds.minX + 12, y: link.bounds.midY), from: page)
        try #require(view.bounds.contains(local))
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(try #require(NSEvent.mouseEvent(
                with: type, location: view.convert(local, to: nil),
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1
            )))
        }
    }

    private func expectMarker(_ r: Reader, covers rect: CGRect, on page: PDFPage,
                              _ label: String = "") throws {
        let marker = try #require(r.view.returnMarker, "\(label): missing return marker")
        #expect(marker.superview === r.view, "\(label): marker not attached")
        let target = r.view.convert(rect, from: page)
        let expected = target.insetBy(dx: -3, dy: -3).intersection(r.view.bounds)
        #expect(!expected.isNull, "\(label): target not visible")
        #expect(marker.frame.intersects(target), "\(label): marker \(marker.frame) does not cover \(target)")
        #expect(abs(marker.frame.midX - expected.midX) < 2 && abs(marker.frame.midY - expected.midY) < 2,
                "\(label): marker center \(marker.frame) drifted from \(expected)")
        #expect(abs(marker.frame.width - expected.width) < 2 && abs(marker.frame.height - expected.height) < 2,
                "\(label): marker size \(marker.frame) drifted from \(expected)")
    }

    private func expectCurrentMatchUnobstructed(_ r: Reader, in space: ReadingWorkspace,
                                                _ label: String = "") throws {
        let idx = try #require(r.search.currentIndex, "\(label): no current match")
        let match = r.search.matches[idx]
        let page = try #require(r.view.document?.page(at: match.pageIndex))
        let inView = r.view.convert(match.bounds, from: page)
        let inSpace = space.convert(inView, from: r.view)
        #expect(r.view.frame.intersects(inSpace) && r.view.bounds.contains(inView),
                "\(label): match \(inView) not visible in PDFView \(r.view.bounds)")
        if space.searchBar.isOpen {
            #expect(!space.searchBar.frame.intersects(inSpace),
                    "\(label): match \(inSpace) obscured by searchBar \(space.searchBar.frame)")
        }
        if !space.outline.isHidden {
            #expect(!space.outline.frame.intersects(inSpace),
                    "\(label): match \(inSpace) obscured by outline \(space.outline.frame)")
        }
        if !space.card.isHidden {
            #expect(!space.card.frame.intersects(inSpace),
                    "\(label): match \(inSpace) obscured by card \(space.card.frame)")
        }
    }

    @Test func characterBoundsFallbackRecoversWordBoundsWhenSelectionBoundsNull() throws {
        final class NullBoundsSelection: PDFSelection {
            private let wrapped: PDFSelection
            init(wrapping selection: PDFSelection, document: PDFDocument) {
                self.wrapped = selection
                super.init(document: document)
                add(selection)
            }
            override func bounds(for page: PDFPage) -> NSRect { .null }
        }

        let r = try book()
        let doc = try #require(r.view.document)
        let page2 = try #require(doc.page(at: 1))
        let batchRange = (try #require(page2.string) as NSString).range(of: "Batch")
        try #require(batchRange.location != NSNotFound)
        let realSel = try #require(page2.selection(for: batchRange))
        let nullSel = NullBoundsSelection(wrapping: realSel, document: doc)
        try #require(nullSel.bounds(for: page2).isNull)

        let recovered = WordPreview.bounds(of: batchRange, on: page2, selection: nullSel)
        #expect(!recovered.isNull && !recovered.isEmpty)
        #expect(recovered.width > 20 && recovered.height > 8)
    }

    @Test(arguments: [520, 720, 940])
    func floatingCardDoesNotObscureCurrentMatchAcrossWidths(width: Int) async throws {
        let r = try book()
        let w = host(r)
        let space = try #require(w.contentView as? ReadingWorkspace)
        w.setContentSize(CGSize(width: width, height: 680))
        space.layoutSubtreeIfNeeded()
        space.toggleOutline()

        let doc = try #require(r.view.document)
        let page1 = try #require(doc.page(at: 0))
        let page2 = try #require(doc.page(at: 1))
        let wordRect = try #require(page1.selection(for: (page1.string! as NSString).range(of: "Throughput"))).bounds(for: page1)
        r.preview(at: r.view.convert(CGPoint(x: wordRect.midX, y: wordRect.midY), from: page1))
        space.layoutSubtreeIfNeeded()
        try #require(r.previewResult?.query == "Throughput")
        try #require(!space.card.isHidden && !space.panel.pinned)

        // Open search while floating dictionary stays active.
        w.openSearch()
        r.search.search("Table 1")
        await r.search.waitUntilFinished()
        try #require(r.search.matches.count == 4)
        // Original query state must NOT be destroyed to avoid overlap.
        #expect(r.previewResult?.query == "Throughput")
        #expect(space.panel.hasContent)

        // First hit, next hits, wrap-around, and previous hits must all be unobstructed.
        try expectCurrentMatchUnobstructed(r, in: space, "w=\(width) first")
        for step in 1...4 {
            w.nextSearchMatch()
            try expectCurrentMatchUnobstructed(r, in: space, "w=\(width) next \(step)")
        }
        #expect(r.search.currentIndex == 0)
        for step in 1...2 {
            w.previousSearchMatch()
            try expectCurrentMatchUnobstructed(r, in: space, "w=\(width) prev \(step)")
        }

        // Lookup during search still works and avoids colliding with the search bar.
        for _ in 0..<r.search.matches.count {
            if let idx = r.search.currentIndex, r.search.matches[idx].pageIndex == 1 { break }
            w.nextSearchMatch()
        }
        let batchRange = (try #require(page2.string) as NSString).range(of: "Batch")
        let batchRect = WordPreview.bounds(of: batchRange, on: page2)
        try #require(!batchRect.isNull && !batchRect.isEmpty)
        if r.pageNumber != 2 || !r.view.bounds.contains(r.view.convert(batchRect, from: page2)) {
            r.view.go(to: page2)
            r.view.go(to: batchRect.insetBy(dx: -20, dy: -20), on: page2)
        }
        r.view.layoutSubtreeIfNeeded()
        r.preview(at: r.view.convert(CGPoint(x: batchRect.midX, y: batchRect.midY), from: page2))
        space.layoutSubtreeIfNeeded()
        #expect(r.previewResult?.query == "Batch")
        #expect(!space.card.isHidden)
        #expect(!space.card.frame.intersects(space.searchBar.frame))

        // Stepping to next match clears the floating card out of the way again.
        w.nextSearchMatch()
        try expectCurrentMatchUnobstructed(r, in: space, "w=\(width) after mid-search lookup")

        // Closing search restores original page, selection, query, and visible floating dictionary.
        w.closeSearch()
        space.layoutSubtreeIfNeeded()
        #expect(r.pageNumber == 1)
        #expect(r.previewResult?.query == "Throughput")
        #expect(r.view.currentSelection?.string == "Throughput")
        #expect(!space.card.isHidden && !space.panel.pinned)

        // Pinned sidebar mode keeps sidebar visible without ever overlapping matches.
        space.togglePin()
        space.layoutSubtreeIfNeeded()
        try #require(space.panel.pinned && !space.card.isHidden)
        w.openSearch()
        r.search.search("Table 1")
        await r.search.waitUntilFinished()
        try expectCurrentMatchUnobstructed(r, in: space, "w=\(width) pinned first")
        #expect(!space.card.isHidden)
        w.nextSearchMatch()
        try expectCurrentMatchUnobstructed(r, in: space, "w=\(width) pinned next")
        #expect(!space.card.isHidden)
        w.closeSearch()
        #expect(r.pageNumber == 1 && space.panel.pinned && !space.card.isHidden)
    }

    @Test(arguments: [520, 720, 940])
    func refocusingSearchReengagesFloatingCardAvoidance(width: Int) async throws {
        let r = try book()
        let w = host(r)
        let space = try #require(w.contentView as? ReadingWorkspace)
        w.setContentSize(CGSize(width: width, height: 680))
        space.layoutSubtreeIfNeeded()
        space.toggleOutline()

        let doc = try #require(r.view.document)
        let page1 = try #require(doc.page(at: 0))
        let scanRange = (page1.string! as NSString).range(of: "Scan")
        r.view.currentSelection = page1.selection(for: scanRange)
        let preSearchScale = r.view.scaleFactor

        // 1. ⌘F search "Table 1" -> 1 / 4.
        w.openSearch()
        r.search.search("Table 1")
        await r.search.waitUntilFinished()
        try #require(r.search.matches.count == 4 && r.search.statusText == "1 / 4")
        let initialSelectionRef = r.search.matches[0].selection
        try expectCurrentMatchUnobstructed(r, in: space, "w=\(width) initial search")

        // 2. Look up "Throughput" during search -> floating dictionary opens.
        let wordRect = try #require(page1.selection(for: (page1.string! as NSString).range(of: "Throughput"))).bounds(for: page1)
        r.view.layoutSubtreeIfNeeded()
        w.makeFirstResponder(r.view)
        r.preview(at: r.view.convert(CGPoint(x: wordRect.midX, y: wordRect.midY), from: page1))
        space.layoutSubtreeIfNeeded()
        try #require(r.previewResult?.query == "Throughput")
        try #require(!space.card.isHidden && !space.panel.pinned)

        // 3. Press ⌘F again without editing keyword -> refocuses search box and hides obstructing floating card.
        var searchRestarted = false
        r.search.onBatchYield = { searchRestarted = true }
        w.openSearch()
        space.layoutSubtreeIfNeeded()
        #expect(space.searchBar.isEditing())
        #expect(r.search.query == "Table 1" && r.search.statusText == "1 / 4" && r.search.state == .ready)
        #expect(r.search.matches[0].selection === initialSelectionRef)
        #expect(!searchRestarted)
        try expectCurrentMatchUnobstructed(r, in: space, "w=\(width) after repeat Cmd+F")

        // 4. Look up "Throughput" again (mid-search lookup still works), then refocus search box via mouse click.
        w.makeFirstResponder(r.view)
        r.preview(at: r.view.convert(CGPoint(x: wordRect.midX, y: wordRect.midY), from: page1))
        space.layoutSubtreeIfNeeded()
        try #require(!space.card.isHidden)

        let fieldPoint = space.searchBar.field.convert(
            CGPoint(x: space.searchBar.field.bounds.midX, y: space.searchBar.field.bounds.midY),
            to: nil
        )
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            w.sendEvent(try #require(NSEvent.mouseEvent(
                with: type, location: fieldPoint, modifierFlags: [], timestamp: 0,
                windowNumber: w.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 1
            )))
        }
        if !space.searchBar.isEditing() {
            w.makeFirstResponder(space.searchBar.field)
        }
        space.layoutSubtreeIfNeeded()
        #expect(space.searchBar.isEditing())
        #expect(r.search.query == "Table 1" && r.search.statusText == "1 / 4" && r.search.state == .ready)
        #expect(r.search.matches[0].selection === initialSelectionRef)
        #expect(!searchRestarted)
        try expectCurrentMatchUnobstructed(r, in: space, "w=\(width) after mouse refocus")

        // 5. Closing search still restores original pre-search state (scale & "Scan" selection).
        w.closeSearch()
        space.layoutSubtreeIfNeeded()
        #expect(!space.searchBar.isOpen)
        #expect(r.pageNumber == 1)
        #expect(abs(r.view.scaleFactor - preSearchScale) < 0.001)
        #expect(r.view.currentSelection?.string == "Scan")
        #expect(r.previewResult == nil)
    }

    @Test func crossPageSearchPreservesNavigationAnchorTenTimes() async throws {
        let r = try book()
        let w = host(r)
        let page1 = try #require(r.view.currentPage)
        let tableLink = try #require(page1.annotations.last)
        let origRect = r.view.convert(tableLink.bounds, from: page1)

        // Click body Table 1 -> Page 2, then ⌘[ back to Page 1.
        try click(tableLink, in: w)
        try #require(r.pageNumber == 2)
        r.view.goBack(nil)
        try #require(r.pageNumber == 1)
        try expectMarker(r, covers: tableLink.bounds, on: page1, "initial back")

        // Repeat 10 times: ⌘F search Equation (Page 3) -> Esc -> ⌘] -> ⌘[.
        for round in 1...10 {
            w.openSearch()
            r.search.search("Equation")
            await r.search.waitUntilFinished()
            #expect(r.pageNumber == 3, "round \(round): expected page 3 during search")
            #expect(!r.view.canGoBack && r.view.canGoForward, "round \(round): history polluted")

            w.closeSearch()
            #expect(r.pageNumber == 1, "round \(round): expected restore to page 1")
            #expect(!r.view.canGoBack && r.view.canGoForward)

            r.view.goForward(nil)
            #expect(r.pageNumber == 2, "round \(round): expected forward to page 2")
            r.view.goBack(nil)
            #expect(r.pageNumber == 1, "round \(round): expected back to page 1")
            let afterRect = r.view.convert(tableLink.bounds, from: page1)
            #expect(abs(afterRect.midX - origRect.midX) < 2 && abs(afterRect.midY - origRect.midY) < 2,
                    "round \(round): original line position drifted")
            try expectMarker(r, covers: tableLink.bounds, on: page1, "round \(round)")
        }

        // Even after the yellow marker auto-expires, cross-page search still preserves the anchor.
        try await Task.sleep(for: .milliseconds(1600))
        #expect(r.view.returnMarker == nil)
        w.openSearch()
        r.search.search("Equation")
        await r.search.waitUntilFinished()
        #expect(r.pageNumber == 3)
        w.closeSearch()
        r.view.goForward(nil)
        r.view.goBack(nil)
        try expectMarker(r, covers: tableLink.bounds, on: page1, "after marker expiry + search")

        // Active user zoom after closing search still invalidates expired anchor (F09-B01 preserved).
        r.zoom(by: 1.45)
        let zoomedScale = r.view.scaleFactor
        r.view.goForward(nil)
        r.view.goBack(nil)
        #expect(abs(r.view.scaleFactor - zoomedScale) < 0.001)
        let markerAfterZoom = try #require(r.view.returnMarker)
        #expect(!markerAfterZoom.frame.intersects(r.view.convert(tableLink.bounds, from: page1)))

        // Cross-document switch during search never leaks old anchor/history.
        w.openSearch()
        r.search.search("Equation")
        await r.search.waitUntilFinished()
        try r.open(SelectionRegressionTests.fixtures.get().appendingPathComponent("Other/D.pdf"))
        #expect(!r.view.canGoBack && !r.view.canGoForward)
        w.closeSearch()
        #expect(!r.view.canGoBack && !r.view.canGoForward)
    }

    @Test func crossPageSearchPreservesTwoLevelAndTwoColumnAnchors() async throws {
        // 1. Two-level history: Body -> Table -> Footnote with cross-page search at each return level.
        do {
            let r = try book()
            let w = host(r)
            let space = try #require(w.contentView as? ReadingWorkspace)
            space.toggleOutline()
            let doc = try #require(r.view.document)
            let page1 = try #require(doc.page(at: 0))
            let page2 = try #require(doc.page(at: 1))
            let page3 = try #require(doc.page(at: 2))
            let tableLink = try #require(page1.annotations.last)
            let footnoteLink = try #require(page2.annotations.first)

            try click(tableLink, in: w)
            try #require(r.pageNumber == 2)
            try click(footnoteLink, in: w)
            try #require(r.pageNumber == 3)

            // Back to Table (Page 2), search Equation (Page 3), close -> footnote anchor preserved!
            r.view.goBack(nil)
            try #require(r.pageNumber == 2)
            try expectMarker(r, covers: footnoteLink.bounds, on: page2, "level2 before search")
            w.openSearch()
            r.search.search("Equation")
            await r.search.waitUntilFinished()
            #expect(r.pageNumber == 3)
            w.closeSearch()
            #expect(r.pageNumber == 2)

            // Back to Body (Page 1) pushes preserved footnote anchor to future!
            r.view.goBack(nil)
            try #require(r.pageNumber == 1)
            try expectMarker(r, covers: tableLink.bounds, on: page1, "level1 before search")
            w.openSearch()
            r.search.search("Equation")
            await r.search.waitUntilFinished()
            #expect(r.pageNumber == 3)
            w.closeSearch()
            #expect(r.pageNumber == 1)

            // Forward -> Table (Page 2) -> Footnote (Page 3) -> Back -> Table -> Back -> Body!
            r.view.goForward(nil)
            #expect(r.pageNumber == 2)
            try expectMarker(r, covers: footnoteLink.bounds, on: page2, "forward to table after searches")

            r.view.goForward(nil)
            #expect(r.pageNumber == 3)
            #expect(r.view.bounds.contains(r.view.convert(CGPoint(x: 65, y: 320), from: page3)))
            #expect(space.outline.tree.selectedRow == 3)

            r.view.goBack(nil)
            #expect(r.pageNumber == 2)
            try expectMarker(r, covers: footnoteLink.bounds, on: page2, "second back to table")

            r.view.goBack(nil)
            #expect(r.pageNumber == 1)
            try expectMarker(r, covers: tableLink.bounds, on: page1, "second back to body")
        }

        // 2. Two-column PDF across different zoom scales.
        do {
            let r = try book()
            let w = host(r)
            let doc = try #require(PDFDocument(data: ColumnSample.columns.pdf()))
            let extraURL = try makeLargeBook(pages: 1)
            defer { try? FileManager.default.removeItem(at: extraURL) }
            let extraDoc = try #require(PDFDocument(url: extraURL))
            let extraPage = try #require(extraDoc.page(at: 0))
            extraDoc.removePage(at: 0)
            doc.insert(extraPage, at: 1)
            let combinedURL = FileManager.default.temporaryDirectory.appendingPathComponent("DD-F10-TwoCol-\(UUID().uuidString).pdf")
            defer { try? FileManager.default.removeItem(at: combinedURL) }
            try #require(doc.write(to: combinedURL))
            try r.open(combinedURL)
            let loaded = try #require(r.view.document)
            let first = try #require(loaded.page(at: 0))
            let second = try #require(loaded.page(at: 1))

            for word in ["throughput", "passage"] {
                let rect = try #require(first.selection(for: (first.string! as NSString).range(of: word))).bounds(for: first)
                let link = PDFAnnotation(bounds: rect, forType: .link, withProperties: nil)
                link.destination = PDFDestination(page: second, at: CGPoint(x: 0, y: 792))
                first.addAnnotation(link)

                for scale: CGFloat in [1.0, 1.8, 2.5] {
                    r.zoom(by: scale / r.view.scaleFactor)
                    r.view.go(to: rect.insetBy(dx: -20, dy: -20), on: first)
                    let start = r.view.convert(rect, from: first)
                    try click(link, in: w)
                    try #require(r.pageNumber == 2)
                    r.view.goBack(nil)
                    try #require(r.pageNumber == 1)
                    try expectMarker(r, covers: rect, on: first, "\(word) @\(scale) before search")

                    w.openSearch()
                    r.search.search("alphaMarker")
                    await r.search.waitUntilFinished()
                    #expect(r.pageNumber == 2)
                    w.closeSearch()
                    #expect(r.pageNumber == 1)

                    r.view.goForward(nil)
                    #expect(r.pageNumber == 2)
                    r.view.goBack(nil)
                    #expect(r.pageNumber == 1)
                    #expect(abs(r.view.scaleFactor - scale) < 0.001)
                    let end = r.view.convert(rect, from: first)
                    #expect(abs(end.midX - start.midX) < 2 && abs(end.midY - start.midY) < 2)
                    try expectMarker(r, covers: rect, on: first, "\(word) @\(scale) after search")
                }
            }
            _ = extraDoc
        }
    }
}
