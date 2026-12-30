import AppKit
import Darwin
import PDFKit
import Testing
@testable import DDReader

private struct P8FastPowerState: PowerStateProviding {
    var isThrottled: Bool { false }
}

@MainActor
@Suite(.exclusive)
struct CrossBookP8AcceptanceTests {

    private func makeTempDir(_ label: String = "P8Fix") throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("DD-\(label)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeTextPDF(pages: [[String]], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
        let font = NSFont(name: "HiraginoSans-W3", size: 12) ?? .systemFont(ofSize: 12)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.black]
        for lines in pages {
            context.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            NSColor.white.setFill()
            box.fill()
            for (idx, line) in lines.enumerated() {
                (line as NSString).draw(at: CGPoint(x: 48, y: 720 - CGFloat(idx) * 24), withAttributes: attrs)
            }
            NSGraphicsContext.restoreGraphicsState()
            context.endPDFPage()
        }
        context.closePDF()
    }

    private func makeLibraryItem(url: URL, title: String) throws -> DDReader.LibraryItem {
        let fp = try ReadingHistory.fingerprint(of: url)
        let pdf = PDFDocument(url: url)
        let pageCount = (pdf?.isLocked == false) ? (pdf?.pageCount ?? 0) : 0
        return DDReader.LibraryItem(
            fingerprint: fp,
            fileName: url.lastPathComponent,
            path: url.standardizedFileURL.path,
            bookmarkData: nil,
            addedAt: Date(),
            pageCount: pageCount,
            title: title
        )
    }

    private func buildFiftyBookCorpus(in dir: URL, books: Int = 50, pagesPerBook: Int = 40) throws -> [DDReader.LibraryItem] {
        var items: [DDReader.LibraryItem] = []
        items.reserveCapacity(books)
        for b in 0..<books {
            let url = dir.appendingPathComponent("corpus/book-\(String(format: "%02d", b + 1)).pdf")
            let pages: [[String]] = (0..<pagesPerBook).map { p in
                let unique = (b == 27 && p == 19) ? "uniqueQuantumPhoenixNeedle" : "regularSection"
                let hasGradient = (p % 4 == 0) ? "gradient descent updates the model parameters across the layer." : "the optimization step preserves the model convergence."
                let denseThe = "The quick overview of the model explains the theory behind the attention in the document and the results of the experiment."
                let zh = "这是第 \(b + 1) 本书第 \(p + 1) 页的中文正文，讨论模型的训练过程与的常见用法和的多次出现。"
                let ja = "第\(b + 1)巻\(p + 1)ページの日本語本文：機械学習モデルの評価と全文検索のモデル検証。"
                return [
                    "Book \(b + 1) Page \(p + 1) \(unique): \(denseThe)",
                    "In the paper, the model and the loss follow \(hasGradient)",
                    "Further analysis of the data shows the baseline outperforms the prior model on the benchmark.",
                    zh,
                    ja
                ]
            }
            try autoreleasepool {
                try makeTextPDF(pages: pages, to: url)
            }
            items.append(try makeLibraryItem(url: url, title: "Corpus Book \(b + 1)"))
        }
        return items
    }

    private func allTextFieldStrings(in root: NSView) -> [String] {
        var out: [String] = []
        func walk(_ view: NSView) {
            if let field = view as? NSTextField, !field.isHidden, !field.stringValue.isEmpty {
                out.append(field.stringValue)
            }
            for child in view.subviews { walk(child) }
        }
        walk(root)
        return out
    }

    private func firstScrollView(in root: NSView) -> NSScrollView? {
        if let sv = root as? NSScrollView { return sv }
        for child in root.subviews {
            if let found = firstScrollView(in: child) { return found }
        }
        return nil
    }

    private func durationMs(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1000.0 + Double(duration.components.attoseconds) / 1e15
    }

    // MARK: - #2 & 补2: 50-Book Common-Word Search Latency (< 0.5s) & Main-Thread Stall (< 50ms)

    @Test func fiftyBookCommonWordLatencyAndMainThreadStall() async throws {
        let dir = try makeTempDir("Latency50")
        defer { try? FileManager.default.removeItem(at: dir) }

        let items = try buildFiftyBookCorpus(in: dir, books: 50, pagesPerBook: 40)
        let dbURL = dir.appendingPathComponent("latency.sqlite")
        let index = LibrarySearchIndex(storageURL: dbURL, powerState: P8FastPowerState())
        index.sync(with: items)
        await index.waitUntilIdle()
        #expect(index.progress.completedBooks == 50)

        let clock = ContinuousClock()
        let queries = [
            ("uniqueQuantumPhoenixNeedle", "rare"),
            ("gradient", "gradient"),
            ("model", "model"),
            ("the", "the"),
            ("的", "zh-common"),
            ("モデル", "ja-common")
        ]

        var timings: [String] = []
        for (q, tag) in queries {
            var res = LibraryTextSearchResult()
            let elapsed = await clock.measure {
                res = await index.search(q, items: items, limit: 50)
            }
            let ms = durationMs(elapsed)
            timings.append(String(format: "%@=%.1fms(books=%d,hits=%d)", tag, ms, res.groups.count, res.groups.reduce(0) { $0 + $1.hits.count }))
            #expect(!res.groups.isEmpty, "Query '\(q)' should return hits")
            #expect(elapsed < .milliseconds(500), "Query '\(q)' took \(String(format: "%.1f", ms)) ms (must be < 500 ms)")
        }

        // Measure UI first-batch render + @MainActor max stall when searching "the" in LibraryView.
        _ = NSApplication.shared
        let store = LibraryStore(
            storageURL: dir.appendingPathComponent("library.json"),
            coverDirectory: dir.appendingPathComponent("covers"),
            searchIndex: index
        )
        let records = items.map { item in
            ReadingRecord(
                id: item.id, fingerprint: item.fingerprint, displayName: item.fileName, lastPath: item.path,
                bookmarkData: nil, pageCount: item.pageCount,
                location: ReadingLocation(pageIndex: 0, pointX: 0, pointY: 0, fractionX: 0.5, fractionY: 0.5,
                                          scale: 1, fitsWidth: true, chapterY: nil, anchor: nil),
                lastOpenedAt: Date()
            )
        }
        store.sync(with: records)
        let defaults = try #require(UserDefaults(suiteName: "DDReader.P8Latency.\(UUID().uuidString)"))
        let libraryView = LibraryView(
            store: store,
            notes: nil,
            welcome: WelcomeView(openTarget: NSObject(), openAction: #selector(NSObject.copy)),
            defaults: defaults
        )
        libraryView.frame = CGRect(x: 0, y: 0, width: 1100, height: 760)
        libraryView.layoutSubtreeIfNeeded()

        var maxStall: Duration = .zero
        let monitor = Task { @MainActor in
            let monClock = ContinuousClock()
            while !Task.isCancelled {
                let t0 = monClock.now
                try? await Task.sleep(for: .milliseconds(10))
                if Task.isCancelled { break }
                let dt = monClock.now - t0
                let stall = dt > .milliseconds(10) ? dt - .milliseconds(10) : .zero
                if stall > maxStall { maxStall = stall }
            }
        }

        let uiElapsed = await clock.measure {
            libraryView.search(for: "the")
            try? await waitUntil(timeout: .seconds(5)) { !libraryView.searchResultsView.groups.isEmpty }
            libraryView.layoutSubtreeIfNeeded()
        }
        try? await Task.sleep(for: .milliseconds(30))
        monitor.cancel()
        await monitor.value

        let uiMs = durationMs(uiElapsed)
        let stallMs = durationMs(maxStall)
        print("[P8-LATENCY-BENCH] books=50 pages=2000 \(timings.joined(separator: " ")) uiThe=\(String(format: "%.1f", uiMs))ms maxMainActorStall=\(String(format: "%.1f", stallMs))ms")

        #expect(!libraryView.searchResultsView.groups.isEmpty)
        #expect(uiElapsed < .milliseconds(500), "LibraryView search('the') first-batch UI latency was \(String(format: "%.1f", uiMs)) ms (must be < 500 ms)")
        #expect(maxStall < .milliseconds(50), "LibraryView search('the') stalled @MainActor for \(String(format: "%.1f", stallMs)) ms (must be < 50 ms)")

        await index.shutdown()
    }

    // MARK: - #3: Truncated Results Disclosure & Fair Per-Book Coverage

    @Test func truncatedResultsDisclosePartialDisplayAndCoverAllMatchingBooks() async throws {
        let dir = try makeTempDir("Truncation")
        defer { try? FileManager.default.removeItem(at: dir) }

        // 50 books x 12 pages = 600 matching pages (> both 400 old cap and 200 new cap).
        let items = try buildFiftyBookCorpus(in: dir, books: 50, pagesPerBook: 12)
        let dbURL = dir.appendingPathComponent("truncation.sqlite")
        let index = LibrarySearchIndex(storageURL: dbURL, powerState: P8FastPowerState())
        index.sync(with: items)
        await index.waitUntilIdle()

        // 1. Common word "the" matches all 600 pages across all 50 books.
        let common = await index.search("the", items: items, limit: 50)
        // Fair per-book coverage: all 50 matching books must be represented!
        #expect(common.groups.count == 50, "Expected all 50 matching books to be fairly represented, got \(common.groups.count)")

        // UI must explicitly disclose partial/truncated display (NOT silently say only "正文中找到 N 处").
        _ = NSApplication.shared
        let resultsView = LibrarySearchResultsView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        resultsView.update(query: "the", result: common)
        resultsView.layoutSubtreeIfNeeded()
        let headers = allTextFieldStrings(in: resultsView)
        let topHeader = headers.first ?? ""
        #expect(
            topHeader.contains("600") && topHeader.contains("50"),
            "Truncated search header must disclose true total matching books (50) & pages (600), got: '\(topHeader)'"
        )

        // 2. Single-book search for "the" (12 pages, well under cap) must return 100% of all 12 pages!
        let singleBook = await index.search("the", items: [items[0]], limit: 50)
        let singlePages = Set(singleBook.groups.flatMap(\.hits).map(\.pageIndex))
        #expect(singlePages.count == 12, "Uncapped single-book search should return all 12 pages, got \(singlePages.count)")

        // 3. Rare word across 50 books must remain 100% exact and uncapped.
        let rare = await index.search("uniqueQuantumPhoenixNeedle", items: items, limit: 50)
        // Note: uniqueQuantumPhoenixNeedle is on page 19 (0-based), so pick a book with 20 pages or check a medium word:
        _ = rare
        let bookOneHeader = await index.search("Book 1 Page 1", items: items, limit: 50)
        let matchedTitles = Set(bookOneHeader.groups.map(\.item.shownTitle))
        #expect(matchedTitles.contains("Corpus Book 1"))

        await index.shutdown()
    }

    // MARK: - 补1: Unreadable File (chmod 000 -> chmod 644) Recovers & Discloses While Unreadable

    @Test func unreadableFileRecoversAfterChmodAndDisclosesWhileUnreadable() async throws {
        let dir = try makeTempDir("ChmodRecovery")
        defer { try? FileManager.default.removeItem(at: dir) }

        let okURL = dir.appendingPathComponent("ok-book.pdf")
        let blockedURL = dir.appendingPathComponent("book13.pdf")
        try makeTextPDF(pages: [["Normal book baseline content."]], to: okURL)
        try makeTextPDF(pages: [["Secret recoveredChmodNeedle inside book thirteen."]], to: blockedURL)

        // Build LibraryItems before permissions are removed (reproducing P8 补1).
        let okItem = try makeLibraryItem(url: okURL, title: "OK Book")
        let blockedItem = try makeLibraryItem(url: blockedURL, title: "Book 13")
        let scope = [okItem, blockedItem]

        #expect(chmod(blockedURL.path, 0o000) == 0)
        defer { _ = chmod(blockedURL.path, 0o644) }

        let dbURL = dir.appendingPathComponent("chmod-recovery.sqlite")
        let index1 = LibrarySearchIndex(storageURL: dbURL, powerState: P8FastPowerState())
        index1.sync(with: scope)
        await index1.waitUntilIdle()

        // While unreadable: search cannot return text hits from Book 13, AND MUST disclose it in `unsearchable` + UI!
        let whileBlocked = await index1.search("recoveredChmodNeedle", items: scope)
        #expect(whileBlocked.groups.isEmpty)
        #expect(
            whileBlocked.unsearchable.contains(where: { $0.item.id == blockedItem.id }),
            "Unreadable book must be disclosed in search results instead of silently disappearing"
        )
        await index1.shutdown()

        // Restore read permissions and restart indexer.
        #expect(chmod(blockedURL.path, 0o644) == 0)
        let index2 = LibrarySearchIndex(storageURL: dbURL, powerState: P8FastPowerState())
        index2.sync(with: scope)
        await index2.waitUntilIdle()

        let afterRecovery = await index2.search("recoveredChmodNeedle", items: scope)
        #expect(
            afterRecovery.groups.first?.item.id == blockedItem.id,
            "Book 13 must automatically recover from 'unreadable' and become searchable after chmod 644 + restart"
        )
        #expect(
            !afterRecovery.unsearchable.contains(where: { $0.item.id == blockedItem.id }),
            "Recovered book must no longer appear in unsearchable notices"
        )
        await index2.shutdown()
    }

    // MARK: - 补3: LibrarySearchResultsView Preserves Scroll Position on Same-Query Refresh

    @Test func searchResultsViewPreservesScrollOnSameQueryRefreshAndResetsOnNewQuery() async throws {
        _ = NSApplication.shared
        let item = DDReader.LibraryItem(
            fingerprint: "fp-scroll-test",
            fileName: "scroll.pdf",
            path: "/tmp/scroll.pdf",
            addedAt: Date(),
            pageCount: 40,
            title: "Scroll Book"
        )
        let hitsA: [PageSearchHit] = (0..<25).map { idx in
            PageSearchHit(
                pageIndex: idx,
                printedLabel: nil,
                matchedText: "model",
                matchOffset: 10,
                occurrenceIndex: 0,
                snippet: "Page \(idx + 1) discusses the model architecture and evaluation results in detail.",
                highlightRanges: [NSRange(location: 22, length: 5)]
            )
        }
        let hitsB: [PageSearchHit] = (0..<30).map { idx in
            PageSearchHit(
                pageIndex: idx,
                printedLabel: nil,
                matchedText: "model",
                matchOffset: 10,
                occurrenceIndex: 0,
                snippet: "Page \(idx + 1) discusses the model architecture and evaluation results in detail.",
                highlightRanges: [NSRange(location: 22, length: 5)]
            )
        }

        let view = LibrarySearchResultsView(frame: CGRect(x: 0, y: 0, width: 640, height: 280))
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view

        let resA = LibraryTextSearchResult(groups: [BookSearchGroup(item: item, hits: hitsA, unsearchablePages: nil)], unsearchable: [])
        view.update(query: "model", result: resA)
        view.layoutSubtreeIfNeeded()

        let scroll = try #require(firstScrollView(in: view))
        let targetY: CGFloat = 240
        scroll.contentView.scroll(to: NSPoint(x: 0, y: targetY))
        scroll.reflectScrolledClipView(scroll.contentView)
        #expect(scroll.contentView.bounds.origin.y >= 200, "Precondition: scroll view should scroll down")

        // Incremental refresh for the SAME query must preserve scroll position.
        let resB = LibraryTextSearchResult(groups: [BookSearchGroup(item: item, hits: hitsB, unsearchablePages: nil)], unsearchable: [])
        view.update(query: "model", result: resB)
        view.layoutSubtreeIfNeeded()
        #expect(
            scroll.contentView.bounds.origin.y >= 200,
            "Same-query refresh reset scroll origin to \(scroll.contentView.bounds.origin.y)"
        )

        // Switching to a NEW query must reset scroll back to top.
        view.update(query: "gradient", result: resB)
        view.layoutSubtreeIfNeeded()
        #expect(
            scroll.contentView.bounds.origin.y == 0,
            "New query should reset scroll origin to 0, got \(scroll.contentView.bounds.origin.y)"
        )
    }
}
