import Testing
import PDFKit
@testable import DDReader
@testable import ColumnSamples

@MainActor
@Suite(.exclusive)
struct HistoryTests {
    private struct FailingAuthResolver: BookmarkResolving {
        let failingID: UUID
        let base = SystemBookmarkResolver()
        func createBookmark(for url: URL) -> Data? { base.createBookmark(for: url) }
        func resolve(record: ReadingRecord) -> ResolutionResult {
            if record.id == failingID {
                return .authorizationFailed(record: record)
            }
            return base.resolve(record: record)
        }
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("DD-F11-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makePDF(_ pageLines: [[String]], to url: URL) throws {
        let doc = PDFDocument()
        let rect = CGRect(x: 0, y: 0, width: 612, height: 792)
        for (pageIndex, lines) in pageLines.enumerated() {
            let data = NSMutableData()
            var box = rect
            let context = try #require(CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil))
            context.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            NSColor.white.setFill()
            rect.fill()
            for (lineIndex, line) in lines.enumerated() {
                (line as NSString).draw(
                    at: CGPoint(x: 50, y: 710 - lineIndex * 46),
                    withAttributes: [.font: NSFont.systemFont(ofSize: 16), .foregroundColor: NSColor.black]
                )
            }
            NSGraphicsContext.restoreGraphicsState()
            context.endPDFPage()
            context.closePDF()
            let page = try #require(PDFDocument(data: data as Data)?.page(at: 0))
            doc.insert(page, at: pageIndex)
        }
        try #require(doc.write(to: url))
    }

    private func host(_ r: Reader, size: CGSize = CGSize(width: 900, height: 650)) -> ReadingWindow {
        let w = ReadingWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .titled, backing: .buffered, defer: false)
        w.reader = r
        NotificationCenter.default.removeObserver(w, name: NSApplication.didResignActiveNotification, object: nil)
        let session = DictionarySession(service: TestDictionary([:]), speaker: Speaker())
        w.contentView = ReadingWorkspace(reader: r, dictionary: session)
        w.contentView?.layoutSubtreeIfNeeded()
        return w
    }

    @Test func rightColumnZoomAndWindowResizeResumeAcrossReload() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let pdfURL = dir.appendingPathComponent("TwoCol.pdf")
        try ColumnSample.columns.pdf().write(to: pdfURL)
        let storeURL = dir.appendingPathComponent("history.json")

        let history1 = ReadingHistory(storageURL: storeURL)
        let r1 = Reader(history: history1)
        let w1 = host(r1)
        try r1.open(pdfURL)
        let page1 = try #require(r1.view.document?.page(at: 0))
        let targetRange = (page1.string! as NSString).range(of: "The control group remains unchanged.")
        let targetRect = try #require(page1.selection(for: targetRange)).bounds(for: page1)

        r1.zoom(by: 2.0 / r1.view.scaleFactor)
        r1.view.go(to: targetRect.insetBy(dx: -30, dy: -80), on: page1)
        r1.view.layoutSubtreeIfNeeded()
        if let clip = r1.view.documentView?.enclosingScrollView?.contentView {
            let actual = clip.convert(r1.view.convert(CGPoint(x: targetRect.midX, y: targetRect.midY), from: page1), from: r1.view)
            let desired = clip.convert(CGPoint(x: r1.view.bounds.midX, y: r1.view.bounds.midY), from: r1.view)
            let rect = clip.bounds.offsetBy(dx: actual.x - desired.x, dy: actual.y - desired.y)
            clip.scroll(to: clip.constrainBoundsRect(rect).origin)
            clip.enclosingScrollView?.reflectScrolledClipView(clip)
        }
        let savedInView = r1.view.convert(targetRect, from: page1)
        let savedScale = r1.view.scaleFactor
        try #require(r1.view.bounds.contains(savedInView))
        history1.flushCurrent()
        _ = w1

        // Cold reload into brand-new ReadingHistory & Reader (same window size).
        let history2 = ReadingHistory(storageURL: storeURL)
        history2.load()
        try #require(history2.records.count == 1)
        let r2 = Reader(history: history2)
        let w2 = host(r2)
        let outcome2 = try r2.open(pdfURL)
        #expect(outcome2 == .restored)
        #expect(abs(r2.view.scaleFactor - savedScale) < 0.001)
        #expect(!r2.fitsWidth)
        let restoredPage2 = try #require(r2.view.document?.page(at: 0))
        let restoredRect2 = r2.view.convert(targetRect, from: restoredPage2)
        #expect(r2.view.bounds.contains(restoredRect2))
        #expect(abs(restoredRect2.midX - savedInView.midX) < 3 && abs(restoredRect2.midY - savedInView.midY) < 3)
        _ = w2

        // Cold reload into a significantly narrower/shorter window -> scale preserved & original line still visible.
        let history3 = ReadingHistory(storageURL: storeURL)
        history3.load()
        let r3 = Reader(history: history3)
        let w3 = host(r3, size: CGSize(width: 600, height: 460))
        let outcome3 = try r3.open(pdfURL)
        #expect(outcome3 == .restored)
        #expect(abs(r3.view.scaleFactor - savedScale) < 0.001)
        let restoredPage3 = try #require(r3.view.document?.page(at: 0))
        let restoredRect3 = r3.view.convert(targetRect, from: restoredPage3)
        #expect(r3.view.bounds.intersects(restoredRect3))
        _ = w3
    }

    @Test func sameFilenameDifferentContentIsolatedAndReadOnly() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dirA = dir.appendingPathComponent("A")
        let dirB = dir.appendingPathComponent("B")
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
        let pdfA = dirA.appendingPathComponent("Same.pdf")
        let pdfB = dirB.appendingPathComponent("Same.pdf")
        try makePDF([
            ["Book A Page 1", "Alpha introduction paragraph."],
            ["Book A Page 2", "Alpha methodology paragraph."],
            ["Book A Page 3", "Alpha benchmark results table."]
        ], to: pdfA)
        try makePDF([
            ["Book B Page 1", "Beta overview chapter."],
            ["Book B Page 2", "Beta implementation details."],
            ["Book B Page 3", "Beta appendix notes."]
        ], to: pdfB)
        let hashABefore = try Data(contentsOf: pdfA)
        let hashBBefore = try Data(contentsOf: pdfB)

        let storeURL = dir.appendingPathComponent("history.json")
        let h1 = ReadingHistory(storageURL: storeURL)
        let r1 = Reader(history: h1)
        _ = host(r1)

        try r1.open(pdfA)
        r1.jump("3")
        r1.zoom(by: 1.6 / r1.view.scaleFactor)
        h1.flushCurrent()

        try r1.open(pdfB)
        r1.jump("2")
        r1.zoom(by: 2.2 / r1.view.scaleFactor)
        h1.flushCurrent()

        #expect(h1.records.count == 2)
        #expect(h1.records[0].fingerprint != h1.records[1].fingerprint)

        // Reload in new session -> each restores its own page and zoom.
        let h2 = ReadingHistory(storageURL: storeURL)
        h2.load()
        let r2 = Reader(history: h2)
        _ = host(r2)

        #expect(try r2.open(pdfA) == .restored)
        #expect(r2.pageNumber == 3)
        #expect(abs(r2.view.scaleFactor - 1.6) < 0.01)

        #expect(try r2.open(pdfB) == .restored)
        #expect(r2.pageNumber == 2)
        #expect(abs(r2.view.scaleFactor - 2.2) < 0.01)

        // Original PDFs remain byte-for-byte unmodified.
        #expect(try Data(contentsOf: pdfA) == hashABefore)
        #expect(try Data(contentsOf: pdfB) == hashBBefore)
    }

    @Test func fileMoveRenameMissingAuthorizationAndRelinkCancel() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let origURL = dir.appendingPathComponent("Original.pdf")
        let otherURL = dir.appendingPathComponent("Other.pdf")
        try makePDF([["Orig P1"], ["Orig P2", "Target line on page two."]], to: origURL)
        try makePDF([["Other P1"], ["Other P2"]], to: otherURL)

        let storeURL = dir.appendingPathComponent("history.json")
        let h1 = ReadingHistory(storageURL: storeURL)
        let r1 = Reader(history: h1)
        _ = host(r1)

        try r1.open(origURL)
        r1.jump("2")
        r1.zoom(by: 1.75 / r1.view.scaleFactor)
        h1.flushCurrent()
        try r1.open(otherURL)
        h1.flushCurrent()

        let origRecord = try #require(h1.records.first { $0.displayName == "Original.pdf" })

        // 1. Move & rename file -> bookmark resolves automatically and preserves progress.
        let movedDir = dir.appendingPathComponent("Moved")
        try FileManager.default.createDirectory(at: movedDir, withIntermediateDirectories: true)
        let movedURL = movedDir.appendingPathComponent("Renamed.pdf")
        try FileManager.default.moveItem(at: origURL, to: movedURL)

        let h2 = ReadingHistory(storageURL: storeURL)
        h2.load()
        let r2 = Reader(history: h2)
        _ = host(r2)
        let recAfterReload = try #require(h2.records.first { $0.id == origRecord.id })
        let movedOutcome = try r2.openRecent(recAfterReload)
        #expect(movedOutcome == .opened(.restored))
        #expect(r2.pageNumber == 2)
        #expect(abs(r2.view.scaleFactor - 1.75) < 0.01)
        #expect(h2.records.first { $0.id == origRecord.id }?.displayName == "Renamed.pdf")

        // 2. Delete file -> needsRelink(.missingFile); cancelling keeps record and other docs open fine.
        try FileManager.default.removeItem(at: movedURL)
        let missingRec = try #require(h2.records.first { $0.id == origRecord.id })
        let missingOutcome = try r2.openRecent(missingRec)
        #expect(missingOutcome == .needsRelink(record: missingRec, reason: .missingFile))
        #expect(h2.records.contains { $0.id == origRecord.id })
        let otherRec = try #require(h2.records.first { $0.displayName == "Other.pdf" })
        #expect(try r2.openRecent(otherRec) == .opened(.restored))

        // 3. Simulated authorization failure -> needsRelink(.authorizationFailed); cancel preserves record; relink restores.
        let h3 = ReadingHistory(storageURL: storeURL, bookmarkResolver: FailingAuthResolver(failingID: otherRec.id))
        h3.load()
        let r3 = Reader(history: h3)
        _ = host(r3)
        let authRec = try #require(h3.records.first { $0.id == otherRec.id })
        let authOutcome = try r3.openRecent(authRec)
        #expect(authOutcome == .needsRelink(record: authRec, reason: .authorizationFailed))
        #expect(h3.records.contains { $0.id == otherRec.id })
        let relinked = try r3.open(otherURL, relinking: otherRec.id)
        #expect(relinked == .restored)
    }

    @Test func modifiedDocumentAnchorVerificationAndAmbiguousWarning() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let storeURL = dir.appendingPathComponent("history.json")

        // Case A: Unique anchor shifted from Page 2 to Page 3 after inserting a cover page.
        do {
            let pdfURL = dir.appendingPathComponent("Shifted.pdf")
            try makePDF([
                ["Chapter 1", "Opening context text."],
                ["Chapter 2", "UniqueSectionTwo memory bandwidth ceiling."],
                ["Chapter 3", "Closing remarks."]
            ], to: pdfURL)

            let h = ReadingHistory(storageURL: storeURL)
            let r = Reader(history: h)
            _ = host(r)
            try r.open(pdfURL)
            r.jump("2")
            r.zoom(by: 1.4 / r.view.scaleFactor)
            h.flushCurrent()

            // Overwrite same path with an extra cover page inserted at index 0.
            try makePDF([
                ["Cover Page", "New edition preface."],
                ["Chapter 1", "Opening context text."],
                ["Chapter 2", "UniqueSectionTwo memory bandwidth ceiling."],
                ["Chapter 3", "Closing remarks."]
            ], to: pdfURL)

            let h2 = ReadingHistory(storageURL: storeURL)
            h2.load()
            let r2 = Reader(history: h2)
            _ = host(r2)
            let outcome = try r2.open(pdfURL)
            #expect(outcome == .relocatedByAnchor(pageNumber: 3))
            #expect(r2.pageNumber == 3)
            #expect(r2.view.navigationNotice != nil)
        }

        // Case B: Ambiguous duplicate sentence with identical surrounding context -> warn, stay on Page 1.
        do {
            let pdfURL = dir.appendingPathComponent("Duplicate.pdf")
            let repeated = ["Repeated Heading", "Throughput levels off before memory runs out.", "Shared trailing line."]
            try makePDF([repeated, repeated], to: pdfURL)

            let h = ReadingHistory(storageURL: dir.appendingPathComponent("dup-history.json"))
            let r = Reader(history: h)
            _ = host(r)
            try r.open(pdfURL)
            r.jump("2")
            h.flushCurrent()

            // Modify file so fingerprint changes while both identical occurrences remain indistinguishable.
            try makePDF([repeated, repeated, ["Appendix", "Extra page."]], to: pdfURL)

            let h2 = ReadingHistory(storageURL: dir.appendingPathComponent("dup-history.json"))
            h2.load()
            let r2 = Reader(history: h2)
            _ = host(r2)
            let outcome = try r2.open(pdfURL)
            #expect(outcome == .ambiguousAnchor(matchCount: 2))
            #expect(r2.pageNumber == 1)
            #expect(r2.view.navigationNotice != nil)
        }

        // Case C: Original text completely removed -> missingAnchor warning, stay on Page 1.
        do {
            let pdfURL = dir.appendingPathComponent("Replaced.pdf")
            try makePDF([["Page 1"], ["Page 2", "Original unique sentence to delete."]], to: pdfURL)

            let h = ReadingHistory(storageURL: dir.appendingPathComponent("rep-history.json"))
            let r = Reader(history: h)
            _ = host(r)
            try r.open(pdfURL)
            r.jump("2")
            h.flushCurrent()

            try makePDF([["Completely new page 1"], ["Completely new page 2"]], to: pdfURL)

            let h2 = ReadingHistory(storageURL: dir.appendingPathComponent("rep-history.json"))
            h2.load()
            let r2 = Reader(history: h2)
            _ = host(r2)
            let outcome = try r2.open(pdfURL)
            #expect(outcome == .missingAnchor)
            #expect(r2.pageNumber == 1)
            #expect(r2.view.navigationNotice != nil)
        }
    }

    @Test func searchLookupAndSidebarsDoNotCorruptSavedProgress() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let storeURL = dir.appendingPathComponent("history.json")
        let dURL = try SelectionRegressionTests.fixtures.get().appendingPathComponent("D.pdf")

        let h1 = ReadingHistory(storageURL: storeURL, debounceInterval: 0.08)
        let r1 = Reader(history: h1)
        let w1 = host(r1)
        let space1 = try #require(w1.contentView as? ReadingWorkspace)

        try r1.open(dURL)
        r1.jump("2")
        r1.zoom(by: 1.5 / r1.view.scaleFactor)
        h1.flushCurrent()

        // Open search and jump to Page 3 -> wait past debounce -> flush while search is still open.
        w1.openSearch()
        r1.search.search("Equation")
        await r1.search.waitUntilFinished()
        try #require(r1.pageNumber == 3)
        try await Task.sleep(for: .milliseconds(150))
        h1.flushCurrent()

        // Persisted progress must remain Page 2 @ 1.5x, NOT temporary search Page 3!
        let recDuringSearch = try #require(h1.records.first)
        #expect(recDuringSearch.location.pageIndex == 1)
        #expect(abs(recDuringSearch.location.scale - 1.5) < 0.01)

        // Close search, toggle outline & pinned sidebar, lookup word -> progress remains Page 2 @ 1.5x.
        w1.closeSearch()
        space1.toggleOutline()
        let p2 = try #require(r1.view.document?.page(at: 1))
        let wRect = try #require(p2.selection(for: (p2.string! as NSString).range(of: "Batch"))).bounds(for: p2)
        r1.preview(at: r1.view.convert(CGPoint(x: wRect.midX, y: wRect.midY), from: p2))
        space1.togglePin()
        h1.flushCurrent()

        let h2 = ReadingHistory(storageURL: storeURL)
        h2.load()
        let r2 = Reader(history: h2)
        _ = host(r2)
        #expect(try r2.open(dURL) == .restored)
        #expect(r2.pageNumber == 2)
        #expect(abs(r2.view.scaleFactor - 1.5) < 0.01)
    }

    @Test func debouncedWritesAndRecentManagementPreserveFiles() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let storeURL = dir.appendingPathComponent("history.json")
        let pdf1 = dir.appendingPathComponent("One.pdf")
        let pdf2 = dir.appendingPathComponent("Two.pdf")
        try makePDF([["One P1"], ["One P2"], ["One P3"]], to: pdf1)
        try makePDF([["Two P1"], ["Two P2"]], to: pdf2)

        let h = ReadingHistory(storageURL: storeURL, debounceInterval: 0.12)
        let r = Reader(history: h)
        _ = host(r)
        try r.open(pdf1)
        r.zoom(by: 1.8 / r.view.scaleFactor)
        h.flushCurrent()
        let writesBeforeScroll = h.writeCount

        // 10 rapid scroll moves must coalesce into at most 1 debounced disk write.
        let clip = try #require(r.view.documentView?.enclosingScrollView?.contentView)
        for step in 1...10 {
            let nextOrigin = CGPoint(x: clip.bounds.minX, y: CGFloat(step * 25))
            clip.scroll(to: clip.constrainBoundsRect(CGRect(origin: nextOrigin, size: clip.bounds.size)).origin)
        }
        #expect(h.writeCount == writesBeforeScroll)
        try await Task.sleep(for: .milliseconds(250))
        #expect(h.writeCount == writesBeforeScroll + 1)

        try r.open(pdf2)
        h.flushCurrent()
        #expect(h.records.count == 2)

        // Removing a single record does NOT delete the PDF file on disk.
        let rec1 = try #require(h.records.first { $0.displayName == "One.pdf" })
        h.remove(id: rec1.id)
        #expect(h.records.count == 1)
        #expect(FileManager.default.fileExists(atPath: pdf1.path))

        // Clearing all records persists empty list and does NOT delete any PDF file on disk.
        h.clearAll()
        #expect(h.records.isEmpty)
        #expect(FileManager.default.fileExists(atPath: pdf1.path))
        #expect(FileManager.default.fileExists(atPath: pdf2.path))

        let reloaded = ReadingHistory(storageURL: storeURL)
        reloaded.load()
        #expect(reloaded.records.isEmpty)
    }

    @Test func recentListViewDisambiguatesNamesAndManagesRecords() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let folderA = dir.appendingPathComponent("Alpha")
        let folderB = dir.appendingPathComponent("Beta")
        try FileManager.default.createDirectory(at: folderA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folderB, withIntermediateDirectories: true)
        let pdfA = folderA.appendingPathComponent("Guide.pdf")
        let pdfB = folderB.appendingPathComponent("Guide.pdf")
        try makePDF([["Guide A"]], to: pdfA)
        try makePDF([["Guide B"]], to: pdfB)

        let h = ReadingHistory(storageURL: dir.appendingPathComponent("history.json"))
        let r = Reader(history: h)
        _ = host(r)
        try r.open(pdfA)
        try r.open(pdfB)

        let labels = Set(h.records.map { h.displayLabel(for: $0) })
        #expect(labels == ["Guide.pdf (Alpha)", "Guide.pdf (Beta)"])

        let listView = RecentListView(history: h)
        var selected: ReadingRecord?
        var removed: ReadingRecord?
        listView.onSelect = { selected = $0 }
        listView.onRemove = { rec in removed = rec; h.remove(id: rec.id); listView.reload() }
        listView.onClear = { h.clearAll(); listView.reload() }

        func findButton(_ prefix: String, in view: NSView) -> NSButton? {
            if let b = view as? NSButton, b.accessibilityLabel()?.hasPrefix(prefix) == true { return b }
            for sub in view.subviews {
                if let found = findButton(prefix, in: sub) { return found }
            }
            return nil
        }

        try #require(findButton("打开 Guide.pdf (Beta)", in: listView)).performClick(nil)
        #expect(selected?.lastPath == pdfB.standardizedFileURL.path)

        try #require(findButton("移除记录 Guide.pdf (Alpha)", in: listView)).performClick(nil)
        #expect(removed?.lastPath == pdfA.standardizedFileURL.path)
        #expect(h.records.count == 1)
        #expect(FileManager.default.fileExists(atPath: pdfA.path))

        listView.clearButton.performClick(nil)
        #expect(h.records.isEmpty)
        #expect(FileManager.default.fileExists(atPath: pdfB.path))
    }

    @Test func popoverFirstShowDisplaysAllRowsWithoutManualFrame() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let pdf1 = dir.appendingPathComponent("Alpha.pdf")
        let pdf2 = dir.appendingPathComponent("Beta.pdf")
        let pdf3 = dir.appendingPathComponent("Gamma.pdf")
        try makePDF([["Alpha P1"], ["Alpha P2"]], to: pdf1)
        try makePDF([["Beta P1"], ["Beta P2"]], to: pdf2)
        try makePDF([["Gamma P1"], ["Gamma P2"]], to: pdf3)

        let storeURL = dir.appendingPathComponent("history.json")
        let h1 = ReadingHistory(storageURL: storeURL)
        let r1 = Reader(history: h1)
        _ = host(r1)
        try r1.open(pdf1)
        try r1.open(pdf2)
        try r1.open(pdf3)
        h1.flushCurrent()

        // Cold load history into a fresh popover attached to a real window toolbar button (NO manual frame!).
        let h2 = ReadingHistory(storageURL: storeURL)
        h2.load()
        try #require(h2.records.count == 3)

        let anchorButton = NSButton(frame: CGRect(x: 20, y: 540, width: 32, height: 24))
        let w = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 640, height: 600),
                         styleMask: [.titled], backing: .buffered, defer: false)
        w.contentView?.addSubview(anchorButton)
        w.orderFront(nil)
        defer { w.orderOut(nil) }

        let popList = RecentListView(history: h2)
        let vc = NSViewController()
        vc.view = popList
        let popover = NSPopover()
        popover.contentViewController = vc
        popover.behavior = .transient
        popover.contentSize = NSSize(width: 340, height: min(380, popList.preferredHeight))

        // First-ever show on cold launch!
        popover.show(relativeTo: anchorButton.bounds, of: anchorButton, preferredEdge: .maxY)
        defer { popover.close() }
        popList.layoutSubtreeIfNeeded()

        #expect(popList.bounds.width >= 339, "Expected popover width ~340, got \(popList.bounds.width)")
        #expect(popList.bounds.height >= popList.preferredHeight - 2,
                "Popover collapsed on first show: height=\(popList.bounds.height), expected>=\(popList.preferredHeight)")

        func findButtons(_ prefix: String, in view: NSView) -> [NSButton] {
            var result: [NSButton] = []
            if let b = view as? NSButton, b.accessibilityLabel()?.hasPrefix(prefix) == true { result.append(b) }
            for sub in view.subviews { result.append(contentsOf: findButtons(prefix, in: sub)) }
            return result
        }
        let openButtons = findButtons("打开 ", in: popList)
        let removeButtons = findButtons("移除记录 ", in: popList)
        #expect(openButtons.count == 3)
        #expect(removeButtons.count == 3)
        for btn in openButtons {
            let rectInPopover = popList.convert(btn.bounds, from: btn)
            #expect(rectInPopover.height >= 40, "Row button crushed: \(rectInPopover)")
            #expect(popList.bounds.contains(rectInPopover),
                    "Row button \(btn.accessibilityLabel() ?? "") clipped outside popover \(popList.bounds): \(rectInPopover)")
        }
        for btn in removeButtons {
            let rectInPopover = popList.convert(btn.bounds, from: btn)
            #expect(popList.bounds.contains(rectInPopover),
                    "Remove button \(btn.accessibilityLabel() ?? "") clipped outside popover \(popList.bounds): \(rectInPopover)")
        }

        // Adding >7 records caps popover height around 7 rows while keeping the list scrollable.
        popover.close()
        for i in 4...9 {
            let extra = dir.appendingPathComponent("Doc\(i).pdf")
            try makePDF([["Doc \(i) P1"]], to: extra)
            try r1.open(extra)
        }
        h1.flushCurrent()
        let h3 = ReadingHistory(storageURL: storeURL)
        h3.load()
        try #require(h3.records.count == 9)

        let bigList = RecentListView(history: h3, preferredWidth: 340)
        let vc2 = NSViewController()
        vc2.view = bigList
        vc2.preferredContentSize = NSSize(width: 340, height: bigList.preferredHeight)
        let popover2 = NSPopover()
        popover2.contentViewController = vc2
        popover2.behavior = .transient
        popover2.contentSize = vc2.preferredContentSize
        popover2.show(relativeTo: anchorButton.bounds, of: anchorButton, preferredEdge: .maxY)
        defer { popover2.close() }
        bigList.layoutSubtreeIfNeeded()

        #expect(bigList.bounds.width >= 339)
        #expect(bigList.bounds.height >= bigList.preferredHeight - 2)
        #expect(bigList.bounds.height <= 410)
        func findScrollView(in view: NSView) -> NSScrollView? {
            if let sv = view as? NSScrollView { return sv }
            for sub in view.subviews { if let sv = findScrollView(in: sub) { return sv } }
            return nil
        }
        let sv = try #require(findScrollView(in: bigList))
        let docHeight = sv.documentView?.bounds.height ?? 0
        #expect(docHeight > sv.contentView.bounds.height + 40,
                "Expected >7 rows to scroll: docHeight=\(docHeight), clipHeight=\(sv.contentView.bounds.height)")
    }
}
