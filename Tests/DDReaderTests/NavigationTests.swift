import Testing
import PDFKit
@testable import DDReader
@testable import ColumnSamples

@MainActor
@Suite(.exclusive)
struct NavigationTests {
    func book() throws -> Reader {
        _ = NSApplication.shared
        let reader = Reader()
        try reader.open(SelectionRegressionTests.fixtures.get().appendingPathComponent("D.pdf"))
        return reader
    }

    @Test func pageJumpRestoresScaleAndLine() throws {
        let r = try book()
        let page = try #require(r.view.currentPage)
        r.zoom(by: 1.4)
        let point = CGPoint(x: 75, y: 670)
        let before = r.view.convert(point, from: page)
        let scale = r.view.scaleFactor
        r.jump("3")
        r.zoom(by: 0.65)
        r.view.goBack(nil)
        let after = r.view.convert(point, from: page)
        #expect(r.pageNumber == 1)
        #expect(abs(r.view.scaleFactor - scale) < 0.001)
        #expect(hypot(before.x - after.x, before.y - after.y) < 2)
    }
}

extension NavigationTests {
    private func click(_ link: PDFAnnotation, in window: ReadingWindow) throws {
        let view = try #require(window.reader?.view)
        let page = try #require(link.page)
        let local = view.convert(CGPoint(x: link.bounds.minX + 12, y: link.bounds.midY), from: page)
        try #require(view.bounds.contains(local))
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(try #require(NSEvent.mouseEvent(with: type, location: view.convert(local, to: nil),
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1)))
        }
    }

    private func host(_ r: Reader) -> ReadingWindow {
        let w = ReadingWindow(contentRect: r.view.bounds, styleMask: .titled, backing: .buffered, defer: false)
        w.reader = r
        w.contentView = ReadingWorkspace(reader: r)
        w.contentView?.layoutSubtreeIfNeeded()
        return w
    }

    @Test func chainedLinksAndBranching() throws {
        let r = try book()
        let w = host(r)
        let doc = try #require(r.view.document)
        try click(#require(doc.page(at: 0)?.annotations.last), in: w)
        #expect(r.pageNumber == 2)
        try click(#require(doc.page(at: 1)?.annotations.first), in: w)
        #expect(r.pageNumber == 3)
        let footnote = try #require(doc.page(at: 2))
        #expect(r.view.bounds.contains(r.view.convert(CGPoint(x: 65, y: 320), from: footnote)))
        for number in [2, 1] {
            r.view.goBack(nil)
            #expect(r.pageNumber == number && r.view.canGoForward)
        }
        #expect(!r.view.canGoBack)
        for number in [2, 3] {
            r.view.goForward(nil)
            #expect(r.pageNumber == number)
        }
        r.view.goBack(nil)
        r.jump("4")
        #expect(!r.view.canGoForward && r.pageNumber == 4)
        let base = try SelectionRegressionTests.fixtures.get()
        #expect(throws: Reader.OpenError.self) { try r.open(base.appendingPathComponent("Broken.pdf")) }
        #expect(r.view.canGoBack)
        try r.open(base.appendingPathComponent("Other/D.pdf"))
        #expect(!r.view.canGoBack && !r.view.canGoForward)
    }

    @Test func temporaryMarkerExpires() async throws {
        let r = try book()
        r.jump("2")
        r.view.goBack(nil)
        let marker = try #require(r.view.returnMarker)
        #expect(marker.superview === r.view)
        try await Task.sleep(for: .milliseconds(1600))
        #expect(marker.superview == nil)
    }

    @Test func tenReturns() throws {
        let r = try book()
        let w = host(r)
        let page = try #require(r.view.currentPage)
        let link = try #require(page.annotations.last)
        for factor: CGFloat in [1, 1.2, 1.5, 1.8, 2, 2.4, 2.6, 1.9, 1.25, 1.6] {
            r.zoom(by: factor / r.view.scaleFactor)
            r.view.go(to: page)
            let line = try #require(page.selection(for: (page.string! as NSString).range(of: "See Table 1 for rates.")))
            r.view.go(to: line.bounds(for: page).insetBy(dx: -15, dy: -25), on: page)
            let before = r.view.convert(line.bounds(for: page), from: page)
            try #require(r.view.bounds.contains(before))
            try click(link, in: w)
            try #require(r.pageNumber == 2)
            r.zoom(by: 0.8)
            r.view.goBack(nil)
            let after = r.view.convert(line.bounds(for: page), from: page)
            #expect(r.view.bounds.contains(after) && r.pageNumber == 1)
            #expect(abs(after.minY - before.minY) < 2 && abs(after.minX - before.minX) < 2)
            #expect(abs(r.view.scaleFactor - factor) < 0.001)
            #expect(r.view.returnMarker?.frame.intersects(after) == true)
        }
    }

    @Test func labelsAndInvalidTarget() throws {
        let r = try book()
        let w = host(r)
        try r.open(SelectionRegressionTests.fixtures.get().appendingPathComponent("Labels.pdf"))
        #expect(r.printedLabel == "i")
        try click(#require(r.view.currentPage?.annotations.first), in: w)
        #expect(r.pageNumber == 1 && !r.view.canGoBack)
        #expect(r.view.navigationNotice != nil)
        r.jump("3")
        #expect(r.pageNumber == 3 && r.printedLabel == "1")
        r.jump("1")
        #expect(r.pageNumber == 1 && r.printedLabel == "i")
        let space = try #require(w.contentView as? ReadingWorkspace)
        space.toggleOutline()
        #expect(space.outline.tree.numberOfRows == 0 && !space.outline.isHidden)
    }

    @Test func twoColumns() throws {
        let r = try book()
        let w = host(r)
        let doc = try #require(PDFDocument(data: ColumnSample.rows.pdf()))
        doc.insert(PDFPage(), at: 1)
        r.view.document = doc
        let first = try #require(doc.page(at: 0)), second = try #require(doc.page(at: 1))
        for word in ["throughput", "passage"] {
            let rect = try #require(first.selection(for: (first.string! as NSString).range(of: word))).bounds(for: first)
            let link = PDFAnnotation(bounds: rect, forType: .link, withProperties: nil)
            link.destination = PDFDestination(page: second, at: CGPoint(x: 0, y: 792))
            first.addAnnotation(link)
            r.zoom(by: 2.5 / r.view.scaleFactor)
            r.view.go(to: rect, on: first)
            let start = r.view.convert(rect, from: first)
            try click(link, in: w)
            try #require(r.pageNumber == 2)
            r.view.goBack(nil)
            let end = r.view.convert(rect, from: first)
            #expect(abs(end.midX - start.midX) < 2 && abs(end.midY - start.midY) < 2)
            #expect(r.view.returnMarker?.frame.intersects(end) == true)
        }
    }

    @Test func outlineAndTranslationLayout() throws {
        let r = try book()
        let w = host(r)
        let space = try #require(w.contentView as? ReadingWorkspace)
        space.toggleOutline()
        let tree = space.outline.tree
        #expect(tree.numberOfRows == 5 && tree.selectedRow == 0)
        r.jump("2")
        #expect(tree.selectedRow == 1)
        r.preview(at: r.view.convert(CGPoint(x: 70, y: 670), from: try #require(r.view.currentPage)))
        try #require(r.previewResult?.query == "Throughput")
        space.togglePin()
        for width: CGFloat in [940, 520, 720] {
            w.setContentSize(CGSize(width: width, height: 580))
            space.layoutSubtreeIfNeeded()
            #expect(!space.outline.isHidden && space.panel.pinned && r.previewResult?.query == "Throughput")
            #expect(!space.outline.frame.intersects(space.card.frame))
            #expect(!r.view.frame.intersects(space.outline.frame) && r.view.bounds.width >= 240)
        }
    }
}

extension NavigationTests {
    @Test(arguments: [520, 940])
    func nestedDestinationWithBothSidebars(width: Int) throws {
        let r = try book()
        let w = host(r)
        let space = try #require(w.contentView as? ReadingWorkspace)
        w.setContentSize(CGSize(width: width, height: 700))
        space.layoutSubtreeIfNeeded()
        space.toggleOutline()
        space.togglePin()
        let chapter = try #require(space.outline.tree.item(atRow: 3) as? PDFOutline)
        #expect(chapter.label == "Footnote 1")
        r.navigation.visit(chapter.destination)
        let page = try #require(r.view.document?.page(at: 2))
        #expect(r.view.bounds.contains(r.view.convert(CGPoint(x: 68, y: 317), from: page)))
        #expect(r.pageNumber == 3)
        #expect(space.outline.tree.selectedRow == 3)
        r.view.goBack(nil)
        #expect(r.pageNumber == 1 && space.outline.tree.selectedRow == 0)
        r.view.goForward(nil)
        #expect(r.pageNumber == 3 && space.outline.tree.selectedRow == 3)
    }

    @Test func ordinaryScrollAndFailedJumpKeepFuture() throws {
        let r = try book()
        let w = host(r)
        let space = try #require(w.contentView as? ReadingWorkspace)
        space.toggleOutline()
        r.jump("2")
        r.view.goBack(nil)
        let marker = try #require(r.view.returnMarker)
        r.jump("invalid")
        let doc = try #require(r.view.document)
        let page = try #require(doc.page(at: 2))
        r.view.go(to: page)
        #expect(marker.superview == nil)
        #expect(space.outline.tree.selectedRow == 2)
        #expect(r.view.canGoForward && !r.view.canGoBack)
        r.view.goForward(nil)
        #expect(r.pageNumber == 2)
        r.view.goBack(nil)
        #expect(r.pageNumber == 3)
    }
}

extension NavigationTests {
    @Test func nativeGoToActionUsesReaderHistory() throws {
        let r = try book()
        let action = try #require(r.view.currentPage?.annotations.first?.action)
        r.view.perform(action)
        #expect(r.pageNumber == 2 && r.view.canGoBack)
        r.view.goBack(nil)
        #expect(r.pageNumber == 1)
    }

    private func expectMarker(_ r: Reader, covers rect: CGRect, on page: PDFPage,
                              _ label: String = "") throws {
        let marker = try #require(r.view.returnMarker, "\(label): missing return marker")
        #expect(marker.superview === r.view, "\(label): marker not attached")
        let target = r.view.convert(rect, from: page)
        let expected = target.insetBy(dx: -3, dy: -3).intersection(r.view.bounds)
        #expect(!expected.isNull, "\(label): target rect not visible")
        #expect(marker.frame.intersects(target), "\(label): marker \(marker.frame) does not cover \(target)")
        #expect(abs(marker.frame.midX - expected.midX) < 2 && abs(marker.frame.midY - expected.midY) < 2,
                "\(label): marker center \(marker.frame) drifted from \(expected)")
        #expect(abs(marker.frame.width - expected.width) < 2 && abs(marker.frame.height - expected.height) < 2,
                "\(label): marker size \(marker.frame) drifted from \(expected)")
    }

    @Test func repeatedBackForwardPreservesLinkMarkerTenTimes() throws {
        let r = try book()
        let w = host(r)
        let page = try #require(r.view.currentPage)
        let link = try #require(page.annotations.last)
        let before = r.view.convert(link.bounds, from: page)
        let scale = r.view.scaleFactor
        try click(link, in: w)
        try #require(r.pageNumber == 2)
        for round in 1...10 {
            r.view.goBack(nil)
            #expect(r.pageNumber == 1, "round \(round): expected page 1")
            #expect(abs(r.view.scaleFactor - scale) < 0.001, "round \(round): scale changed")
            let after = r.view.convert(link.bounds, from: page)
            #expect(abs(after.midX - before.midX) < 2 && abs(after.midY - before.midY) < 2,
                    "round \(round): viewport position drifted")
            try expectMarker(r, covers: link.bounds, on: page, "round \(round)")
            if round < 10 {
                r.view.goForward(nil)
                #expect(r.pageNumber == 2, "round \(round): expected page 2 on forward")
            }
        }
    }

    @Test func twoLevelChainRepeatedRoundTrips() throws {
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
        #expect(space.outline.tree.selectedRow == 3)

        for round in 1...5 {
            r.view.goBack(nil)
            #expect(r.pageNumber == 2, "round \(round) back to table")
            try expectMarker(r, covers: footnoteLink.bounds, on: page2, "round \(round) back to table")

            r.view.goBack(nil)
            #expect(r.pageNumber == 1, "round \(round) back to body")
            try expectMarker(r, covers: tableLink.bounds, on: page1, "round \(round) back to body")

            r.view.goForward(nil)
            #expect(r.pageNumber == 2, "round \(round) forward to table")
            try expectMarker(r, covers: footnoteLink.bounds, on: page2, "round \(round) forward to table")

            r.view.goForward(nil)
            #expect(r.pageNumber == 3, "round \(round) forward to footnote")
            #expect(r.view.bounds.contains(r.view.convert(CGPoint(x: 65, y: 320), from: page3)),
                    "round \(round) footnote line visible")
            #expect(space.outline.tree.selectedRow == 3, "round \(round) outline synced to Footnote 1")
        }
    }

    @Test func markerExpirationStillPreservesLinkAnchor() async throws {
        let r = try book()
        let w = host(r)
        let page = try #require(r.view.currentPage)
        let link = try #require(page.annotations.last)
        try click(link, in: w)
        try #require(r.pageNumber == 2)
        r.view.goBack(nil)
        try expectMarker(r, covers: link.bounds, on: page, "initial back")
        try await Task.sleep(for: .milliseconds(1600))
        #expect(r.view.returnMarker == nil)

        for round in 1...3 {
            r.view.goForward(nil)
            #expect(r.pageNumber == 2)
            r.view.goBack(nil)
            #expect(r.pageNumber == 1)
            try expectMarker(r, covers: link.bounds, on: page, "after expiry round \(round)")
        }
    }

    @Test func userScrollZoomAndSelectionInvalidateExpiredAnchor() throws {
        // 1. Scroll on the same page after back records the new scroll position.
        do {
            let r = try book()
            let w = host(r)
            let page = try #require(r.view.currentPage)
            let link = try #require(page.annotations.last)
            r.zoom(by: 2.0 / r.view.scaleFactor)
            r.view.go(to: link.bounds.insetBy(dx: -20, dy: -40), on: page)
            try click(link, in: w)
            try #require(r.pageNumber == 2)
            r.view.goBack(nil)
            try expectMarker(r, covers: link.bounds, on: page, "before scroll")

            let heading = try #require(page.selection(for: (page.string! as NSString).range(of: "Contents"))).bounds(for: page)
            let clip = try #require(r.view.documentView?.enclosingScrollView?.contentView)
            clip.scroll(to: clip.constrainBoundsRect(CGRect(origin: CGPoint(x: clip.bounds.minX, y: 0), size: clip.bounds.size)).origin)
            let movedHeading = r.view.convert(heading, from: page)
            try #require(r.view.bounds.contains(movedHeading))
            let movedOrigin = clip.bounds.origin

            r.view.goForward(nil)
            try #require(r.pageNumber == 2)
            r.view.goBack(nil)
            #expect(r.pageNumber == 1)
            let restoredHeading = r.view.convert(heading, from: page)
            #expect(abs(restoredHeading.midY - movedHeading.midY) < 2)
            #expect(abs(clip.bounds.origin.y - movedOrigin.y) < 2)
            let marker = try #require(r.view.returnMarker)
            #expect(!marker.frame.intersects(r.view.convert(link.bounds, from: page)))
        }

        // 2. Zoom on the same page after back records the new zoom instead of old anchor.
        do {
            let r = try book()
            let w = host(r)
            let page = try #require(r.view.currentPage)
            let link = try #require(page.annotations.last)
            let oldScale = r.view.scaleFactor
            try click(link, in: w)
            try #require(r.pageNumber == 2)
            r.view.goBack(nil)
            try expectMarker(r, covers: link.bounds, on: page, "before zoom")

            r.zoom(by: 1.45)
            let newScale = r.view.scaleFactor
            try #require(abs(newScale - oldScale) > 0.2)

            r.view.goForward(nil)
            try #require(r.pageNumber == 2)
            r.view.goBack(nil)
            #expect(r.pageNumber == 1)
            #expect(abs(r.view.scaleFactor - newScale) < 0.001)
            #expect(!r.fitsWidth)
            let marker = try #require(r.view.returnMarker)
            #expect(!marker.frame.intersects(r.view.convert(link.bounds, from: page)))
        }

        // 3. Scrolling away to another page and returning manually does not resurrect expired anchor.
        do {
            let r = try book()
            let w = host(r)
            let doc = try #require(r.view.document)
            let page1 = try #require(doc.page(at: 0))
            let page3 = try #require(doc.page(at: 2))
            let link = try #require(page1.annotations.last)
            try click(link, in: w)
            try #require(r.pageNumber == 2)
            r.view.goBack(nil)
            try expectMarker(r, covers: link.bounds, on: page1, "before leaving page")

            let clip = try #require(r.view.documentView?.enclosingScrollView?.contentView)
            let savedOrigin = clip.bounds.origin
            r.view.go(to: page3)
            try #require(r.pageNumber == 3)
            r.view.go(to: page1)
            clip.scroll(to: savedOrigin)
            clip.enclosingScrollView?.reflectScrolledClipView(clip)
            try #require(r.pageNumber == 1)

            r.view.goForward(nil)
            try #require(r.pageNumber == 2)
            r.view.goBack(nil)
            #expect(r.pageNumber == 1)
            let marker = try #require(r.view.returnMarker)
            #expect(!marker.frame.intersects(r.view.convert(link.bounds, from: page1)))
        }

        // 4. Selecting another word after back anchors on the new selection.
        do {
            let r = try book()
            let w = host(r)
            let page = try #require(r.view.currentPage)
            let link = try #require(page.annotations.last)
            try click(link, in: w)
            try #require(r.pageNumber == 2)
            r.view.goBack(nil)
            try expectMarker(r, covers: link.bounds, on: page, "before selection")

            let wordRect = try #require(page.selection(for: (page.string! as NSString).range(of: "Throughput"))).bounds(for: page)
            r.preview(at: r.view.convert(CGPoint(x: wordRect.midX, y: wordRect.midY), from: page))
            try #require(r.previewResult?.query == "Throughput")

            r.view.goForward(nil)
            try #require(r.pageNumber == 2)
            r.view.goBack(nil)
            #expect(r.pageNumber == 1)
            try expectMarker(r, covers: wordRect, on: page, "restored selection anchor")
        }
    }

    @Test func twoColumnRepeatedRoundTripsAcrossZoomScales() throws {
        for sample in [ColumnSample.columns, ColumnSample.rows] {
            let r = try book()
            let w = host(r)
            let doc = try #require(PDFDocument(data: sample.pdf()))
            doc.insert(PDFPage(), at: 1)
            r.view.document = doc
            let first = try #require(doc.page(at: 0)), second = try #require(doc.page(at: 1))
            for word in ["throughput", "passage"] {
                let rect = try #require(first.selection(for: (first.string! as NSString).range(of: word))).bounds(for: first)
                let link = PDFAnnotation(bounds: rect, forType: .link, withProperties: nil)
                link.destination = PDFDestination(page: second, at: CGPoint(x: 0, y: 792))
                first.addAnnotation(link)
                for scale: CGFloat in [1.0, 1.6, 2.5] {
                    r.zoom(by: scale / r.view.scaleFactor)
                    r.view.go(to: rect.insetBy(dx: -20, dy: -20), on: first)
                    let start = r.view.convert(rect, from: first)
                    try #require(r.view.bounds.contains(start))
                    try click(link, in: w)
                    try #require(r.pageNumber == 2)
                    r.zoom(by: 0.85)
                    for round in 1...5 {
                        r.view.goBack(nil)
                        #expect(r.pageNumber == 1)
                        #expect(abs(r.view.scaleFactor - scale) < 0.001)
                        let end = r.view.convert(rect, from: first)
                        #expect(abs(end.midX - start.midX) < 2 && abs(end.midY - start.midY) < 2)
                        try expectMarker(r, covers: rect, on: first, "\(sample.rawValue) \(word) @\(scale) round \(round)")
                        if round < 5 {
                            r.view.goForward(nil)
                            #expect(r.pageNumber == 2)
                        }
                    }
                }
            }
        }
    }
}
