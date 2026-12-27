import PDFKit
import Testing
@testable import DDReader

@Suite(.exclusive)
@MainActor
struct ColumnReadingTests {
    let box = CGRect(x: 0, y: 0, width: 600, height: 800)

    @Test func bandsInReadingOrder() {
        let body = [700, 680, 660, 380, 360, 340].flatMap { y in
            [40, 320].map { CGRect(x: $0, y: y, width: 240, height: 12) }
        }
        let title = CGRect(x: 45, y: 740, width: 480, height: 22)
        let table = CGRect(x: 45, y: 440, width: 480, height: 160)
        let plan = ColumnPlan(page: box, lines: (body + [title, table]).reversed())
        #expect(plan.regions.map(\.midX) == [300, 160, 440, 300, 160, 440])
        #expect(plan.regions.contains { $0.contains(table) })
    }

    @Test func insufficientEvidence() {
        let rows = [CGRect(x: 40, y: 700, width: 230, height: 12),
                    CGRect(x: 320, y: 420, width: 230, height: 12)]
        for input in [[], rows] {
            let plan = ColumnPlan(page: box, lines: input)
            #expect(plan.uncertain)
            #expect(plan.regions == [box])
        }
    }

    private func book(figure: Bool = false, separateTables: Bool = false, extraLine: String? = nil,
                      footer: String? = nil, frontMatter: Bool = false) throws -> URL {
        _ = NSApplication.shared
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).pdf")
        var media = box
        let c = try #require(CGContext(url as CFURL, mediaBox: &media, nil))
        for page in 1...4 {
            c.beginPDFPage(nil)
            for i in 0..<36 where page < 4 {
                if frontMatter && page == 1 && i < 8 { continue }
                if figure && (11...21).contains(i) { continue }
                if separateTables && (11...21).contains(i) {
                    for x in [50, 130, 195, 380, 445, 505] {
                        c.textPosition = CGPoint(x: x, y: 750 - 20*i)
                        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "12.34",
                            attributes: [.font: NSFont(name: "Helvetica", size: 10)!])), c)
                    }
                    continue
                }
                for x in page == 3 ? [40] : [40, 320] {
                    let text = footer == "4177" && i == 35 ? "Short ending." : page == 3 ? String(repeating: "Single line of text. ", count: 5)
                        : "\(x == 40 ? "Left" : "Right") sentence number \(i) on page \(page) here."
                    c.textPosition = CGPoint(x: x, y: 750 - 20*i)
                    CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text,
                        attributes: [.font: NSFont(name: "Helvetica", size: 12)!])), c)
                }
            }
            if figure { c.fill(CGRect(x: 45, y: 340, width: 510, height: 170)) }
            var centered = [(extraLine, 420), (footer, 25)]
            if frontMatter && page == 1 {
                centered += [("A title centered above the two columns", 730), ("First Author and Second Author", 665)]
            }
            for (line, y) in centered {
                guard let line else { continue }
                let text = CTLineCreateWithAttributedString(NSAttributedString(string: line,
                    attributes: [.font: NSFont.systemFont(ofSize: 10)]))
                c.textPosition = CGPoint(x: box.midX - CTLineGetTypographicBounds(text, nil, nil, nil) / 2, y: CGFloat(y))
                CTLineDraw(text, c)
            }
            c.endPDFPage()
        }
        c.closePDF()
        return url
    }

    @Test func forwardAndReverse() throws {
        let url = try book()
        defer { try? FileManager.default.removeItem(at: url) }
        let r = Reader()
        try r.open(url)
        r.toggleColumnReading()
        var stops: [ColumnPosition] = []
        while let p = r.columns.position, stops.last != p, stops.count < 50 {
            stops.append(p)
            r.stepColumn(forward: true)
        }
        var order: [String] = []
        for stop in stops {
            let key = "\(stop.page)-\(stop.region)"
            if order.last != key { order.append(key) }
        }
        #expect(order == ["0-0", "0-1", "1-0", "1-1", "2-0", "3-0"])
        #expect(r.view.bounds.contains(r.view.convert(box, from: try #require(r.view.document?.page(at: 3)))))
        for stop in stops.reversed() {
            #expect(r.columns.position == stop, "\(String(describing: r.columns.position)) vs \(stop)")
            r.stepColumn(forward: false)
        }
    }

    @Test func rightColumnResizeResumeAndExit() throws {
        let url = try book(), store = url.appendingPathExtension("json")
        defer { for file in [url, store] { try? FileManager.default.removeItem(at: file) } }
        let r = Reader(history: ReadingHistory(storageURL: store))
        try r.open(url)
        let page = try #require(r.view.currentPage)
        let target = try #require(page.selection(for: (page.string! as NSString).range(of: "Right sentence number 14")))
        let rect = target.bounds(for: page)
        r.view.currentSelection = target
        let scale = r.view.scaleFactor
        r.toggleColumnReading()
        #expect(r.view.scaleFactor > scale)
        #expect(r.view.bounds.contains(r.view.convert(rect, from: page)))
        let enlarged = r.view.scaleFactor
        r.resizeViewport(to: CGRect(x: 0, y: 0, width: 570, height: 500), pinned: true, restoring: nil)
        #expect(r.view.scaleFactor < enlarged)
        #expect(r.view.bounds.contains(r.view.convert(rect, from: page)))
        r.history?.flushCurrent()
        let history = ReadingHistory(storageURL: store)
        history.load()
        let next = Reader(history: history)
        try next.open(url)
        #expect(next.columns.position?.region == 1)
        let restored = try #require(next.view.currentPage)
        #expect(next.view.bounds.contains(next.view.convert(rect, from: restored)))
        next.toggleColumnReading()
        #expect(next.fitsWidth && next.view.bounds.contains(next.view.convert(rect, from: restored)))
    }
}

extension ColumnReadingTests {
    @Test func pictureWithoutCaptionFits() throws {
        let url = try book(figure: true)
        defer { try? FileManager.default.removeItem(at: url) }
        let r = Reader()
        try r.open(url)
        r.toggleColumnReading()
        let page = try #require(r.view.currentPage)
        let picture = CGRect(x: 45, y: 340, width: 510, height: 170)
        for _ in 0..<16 where r.columns.position?.region != 2 { r.stepColumn(forward: true) }
        #expect(r.view.bounds.contains(r.view.convert(picture, from: page)))
        r.stepColumn(forward: true)
        #expect(r.columns.position?.region == 3)
    }

    @Test func lookupDragHighlightNoteAndSearch() async throws {
        let url = try book(), store = url.appendingPathExtension("json")
        defer { for file in [url, store] { try? FileManager.default.removeItem(at: file) } }
        let r = Reader(notes: NoteStore(storageURL: store))
        try r.open(url)
        r.toggleColumnReading()
        let page = try #require(r.view.currentPage)
        let rect = try #require(page.selection(for: (page.string! as NSString).range(of: "Right sentence"))).bounds(for: page)
        r.navigation.visit(PDFDestination(page: page, at: CGPoint(x: rect.midX, y: rect.midY)))
        let start = r.view.convert(CGPoint(x: rect.minX + 5, y: rect.midY), from: page)
        let end = r.view.convert(CGPoint(x: rect.maxX - 5, y: rect.midY), from: page)
        try #require(r.view.bounds.contains(start))
        r.preview(at: start)
        #expect(r.view.currentSelection?.string == "Right")
        r.preview(from: start, to: end)
        let snap = try #require(r.currentSelectionSnapshot())
        #expect(snap.rawQuote == "Right sentence")
        let mark = try #require(r.highlightCurrentSelection(undoManager: nil))
        #expect(r.highlightsHit(on: page, at: CGPoint(x: rect.midX, y: rect.midY)).contains { $0.id == mark.id })
        let note = try #require(r.saveNote(from: snap, thought: "test", translation: nil, translationSource: nil))
        r.jump("2")
        let result = await r.jumpToNote(note)
        #expect(result == .jumpedOriginal(pageIndex: 0))
        #expect(r.view.bounds.contains(r.view.convert(rect, from: page)))
        r.search.open()
        r.search.search("Left sentence number 25")
        await r.search.waitUntilFinished()
        let match = try #require(r.search.matches.first)
        #expect(r.view.bounds.contains(r.view.convert(match.bounds, from: page)))
        #expect(r.columns.position?.region == 0)
        r.search.close()
        #expect(r.columns.position?.region == 1)
        #expect(r.view.bounds.contains(r.view.convert(rect, from: page)))
    }

    @Test func destinationAndTravel() throws {
        let url = try book()
        defer { try? FileManager.default.removeItem(at: url) }
        let r = Reader()
        try r.open(url)
        r.toggleColumnReading()
        let first = r.currentColumn()
        let page = try #require(r.view.document?.page(at: 1))
        let point = CGPoint(x: 350, y: 410)
        let link = PDFAnnotation(bounds: CGRect(x: 45, y: 740, width: 50, height: 12), forType: .link, withProperties: nil)
        r.view.currentPage?.addAnnotation(link)
        link.destination = PDFDestination(page: page, at: point)
        r.navigation.visit(link.destination, link: link)
        try #require(r.view.canGoBack)
        try #require(r.view.currentPage === page)
        let second = r.currentColumn()
        #expect(second?.page == 1 && second?.region == 1)
        #expect(r.view.bounds.contains(r.view.convert(point, from: page)))
        r.view.goBack(nil)
        #expect(r.currentColumn() == first)
        r.view.goForward(nil)
        #expect(r.currentColumn() == second)
    }
}

extension ColumnReadingTests {
    @Test func lastLineClearsPageControls() throws {
        let url = try book()
        defer { try? FileManager.default.removeItem(at: url) }
        let r = Reader()
        r.view.noticeBottom = 62
        try r.open(url)
        let page = try #require(r.view.currentPage)
        r.toggleColumnReading()
        let rect = try #require(page.selection(for: (page.string! as NSString).range(of: "Left sentence number 35"))).bounds(for: page)
        r.navigation.visit(PDFDestination(page: page, at: CGPoint(x: rect.midX, y: rect.midY)))
        #expect(r.view.convert(rect, from: page).minY >= r.view.noticeBottom)
    }

    @Test func damagedHistorySurvivesNextSave() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = dir.appendingPathComponent("history.json")
        let data = Data("{bad".utf8)
        try data.write(to: store)
        let history = ReadingHistory(storageURL: store)
        history.load()
        history.saveNow()
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        #expect(files.contains { (try? Data(contentsOf: $0)) == data })
    }

    @Test func narrowTableCellsStayTogether() {
        let body = [700, 680, 660, 380, 360, 340].flatMap { y in
            [40, 320].map { CGRect(x: $0, y: y, width: 240, height: 12) }
        }
        let cells = [550, 530, 510].flatMap { y in
            [40, 175, 320, 455].map { CGRect(x: $0, y: y, width: 95, height: 12) }
        }
        let plan = ColumnPlan(page: box, lines: body + cells)
        #expect(plan.regions.map(\.midX) == [160, 440, 300, 160, 440])
        #expect(plan.regions.contains { band in cells.allSatisfy { band.contains($0) } })
    }
}

extension ColumnReadingTests {
    @Test func pointerOnRightWithoutSelection() throws {
        let url = try book()
        defer { try? FileManager.default.removeItem(at: url) }
        let r = Reader()
        try r.open(url)
        let page = try #require(r.view.currentPage)
        let point = CGPoint(x: 335, y: 474)
        let local = r.view.convert(point, from: page)
        try #require(r.view.bounds.contains(local))
        r.toggleColumnReading(pointer: local)
        #expect(r.currentColumn()?.region == 1)
        #expect(r.view.bounds.contains(r.view.convert(point, from: page)))
        r.toggleColumnReading()
        #expect(r.view.bounds.contains(r.view.convert(point, from: page)))
    }

    @Test func scanShowsWholePageAndNotice() throws {
        _ = NSApplication.shared
        let image = NSImage(size: box.size, flipped: false) { rect in
            NSColor.white.setFill()
            rect.fill()
            ("Image only" as NSString).draw(at: CGPoint(x: 80, y: 430), withAttributes: [.foregroundColor: NSColor.black])
            return true
        }
        let doc = PDFDocument()
        doc.insert(try #require(PDFPage(image: image)), at: 0)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        try #require(doc.write(to: url))
        let r = Reader()
        try r.open(url)
        let page = try #require(r.view.currentPage)
        r.toggleColumnReading()
        #expect(r.view.navigationNotice != nil)
        #expect(r.view.bounds.contains(r.view.convert(page.bounds(for: r.view.displayBox), from: page)))
    }
}

extension ColumnReadingTests {
    private var bodyRows: [CGRect] {
        [670, 650, 630, 300, 280, 260].flatMap { y in
            [72, 308].map { CGRect(x: $0, y: y, width: 218, height: 11) }
        }
    }

    @Test func splitProseDoesNotInterruptColumns() {
        // A line ends with a detached word in the right column, beside a left paragraph.
        let rows = [
            CGRect(x: 82, y: 540, width: 208, height: 11),
            CGRect(x: 308, y: 544, width: 199, height: 11),
            CGRect(x: 517, y: 544, width: 9, height: 11),
            CGRect(x: 72, y: 390, width: 218, height: 11),
            CGRect(x: 308, y: 394, width: 44, height: 11),
            CGRect(x: 363, y: 394, width: 163, height: 11)
        ]
        let plan = ColumnPlan(page: box, lines: bodyRows + rows)
        #expect(plan.regions.map(\.midX) == [181, 417])
    }

    @Test func proseWithWideWordGapsAndAnInlineFormulaStaysInItsColumn() {
        let rows = [
            CGRect(x: 82, y: 450, width: 168, height: 10),
            CGRect(x: 269, y: 450, width: 21, height: 10),
            CGRect(x: 308, y: 448, width: 174, height: 10),
            CGRect(x: 495, y: 448, width: 30, height: 10)
        ]
        let plan = ColumnPlan(page: box, lines: bodyRows + rows)
        #expect(plan.regions.map(\.midX) == [181, 417])
    }

    @Test func consecutiveBreaksOnOppositeSidesAreNotTableColumns() {
        let rows = [
            CGRect(x: 72, y: 450, width: 144, height: 11),
            CGRect(x: 228, y: 450, width: 62, height: 11),
            CGRect(x: 308, y: 450, width: 218, height: 11),
            CGRect(x: 72, y: 436, width: 218, height: 11),
            CGRect(x: 308, y: 436, width: 150, height: 11),
            CGRect(x: 468, y: 436, width: 58, height: 11)
        ]
        let plan = ColumnPlan(page: box, lines: bodyRows + rows)
        #expect(plan.regions.map(\.midX) == [181, 417])
    }

    @Test func numberedHeadingBesideProseIsNotATable() {
        let rows = [
            CGRect(x: 72, y: 440, width: 14, height: 11),
            CGRect(x: 97, y: 440, width: 191, height: 11),
            CGRect(x: 308, y: 440, width: 218, height: 11)
        ]
        let plan = ColumnPlan(page: box, lines: bodyRows + rows)
        #expect(plan.regions.map(\.midX) == [181, 417])
    }

    @Test func frontMatterAndCopyrightLeaveBodyGutterIntact() {
        let title = CGRect(x: 220, y: 730, width: 156, height: 16)
        let authors = CGRect(x: 121, y: 706, width: 357, height: 12)
        let footer = CGRect(x: 295, y: 30, width: 180, height: 10)
        let plan = ColumnPlan(page: box, lines: bodyRows + [title, authors, footer])
        #expect(plan.regions.map(\.midX) == [300, 181, 417, 300])
        #expect(plan.regions.first?.contains(title.union(authors)) == true)
        #expect(plan.regions.last?.contains(footer) == true)
    }

    @Test func returnToArbitraryRightColumnPosition() throws {
        let url = try book()
        defer { try? FileManager.default.removeItem(at: url) }
        let r = Reader()
        r.view.noticeBottom = 58
        try r.open(url)
        r.toggleColumnReading()
        let page = try #require(r.view.currentPage)
        for forward in [true, false] {
            r.navigation.visit(PDFDestination(page: page, at: CGPoint(x: 400, y: 440)))
            let origin = try #require(r.currentColumn())
            try #require(origin.region == 1 && origin.y == 440)
            let viewport = r.view.convert(r.view.bounds, to: page)
            r.stepColumn(forward: forward)
            #expect(r.currentColumn() != origin)
            r.stepColumn(forward: !forward)
            #expect(r.currentColumn() == origin)
            // PDFKit conversions introduce sub-pixel rounding even at the same exact stop.
            let returned = r.view.convert(r.view.bounds, to: page)
            #expect(abs(returned.minX - viewport.minX) < 1e-8)
            #expect(abs(returned.minY - viewport.minY) < 1e-8)
            #expect(abs(returned.width - viewport.width) < 1e-8)
            #expect(abs(returned.height - viewport.height) < 1e-8)
            for _ in 0..<4 { r.stepColumn(forward: forward) }
            for _ in 0..<4 { r.stepColumn(forward: !forward) }
            #expect(r.currentColumn() == origin)
        }
    }
}

extension ColumnReadingTests {
    @Test func oneColumnTableBesideProse() {
        for tableOnLeft in [true, false] {
            let rows = [530, 515, 500].flatMap { y -> [CGRect] in
                let x = tableOnLeft ? 72 : 308
                let cells = [0, 95, 140, 185].map { CGRect(x: x + $0, y: y, width: 24, height: 10) }
                return cells + [CGRect(x: tableOnLeft ? 308 : 72, y: y, width: 218, height: 11)]
            }
            let plan = ColumnPlan(page: box, lines: bodyRows + rows)
            #expect(plan.regions.map(\.midX) == [181, 417])
        }
    }

    @Test func separateTablesKeepTheirOwnColumns() {
        let rows = [510, 495, 480].flatMap { y in
            [82, 203, 245, 349, 442, 465].map { CGRect(x: $0, y: y, width: 20, height: 10) }
        }
        let plan = ColumnPlan(page: box, lines: bodyRows + rows)
        #expect(plan.regions.map(\.midX) == [181, 417])
    }

    @Test func adjacentTablesAreNotAFullWidthPicture() throws {
        let url = try book(separateTables: true)
        defer { try? FileManager.default.removeItem(at: url) }
        let r = Reader()
        try r.open(url)
        let page = try #require(r.view.currentPage)
        let plan = r.columns.plan(for: page, reader: r)
        #expect(plan.regions.count == 2)
        #expect(plan.regions.allSatisfy { $0.height > 690 && $0.width < 300 })
    }

    @Test func manualScrollAtColumnEdgesSurvivesStepsAndReload() throws {
        let url = try book(), store = url.appendingPathExtension("json")
        defer { for file in [url, store] { try? FileManager.default.removeItem(at: file) } }
        let r = Reader(history: ReadingHistory(storageURL: store))
        r.view.frame.size.height = 780
        r.view.noticeBottom = 58
        try r.open(url)
        r.toggleColumnReading()
        let page = try #require(r.view.document?.page(at: 1))
        let clip = try #require(r.view.documentView?.enclosingScrollView?.contentView)
        for y: CGFloat in [130, 690] {
            r.navigation.visit(PDFDestination(page: page, at: CGPoint(x: 400, y: 440)))
            let point = clip.convert(r.view.convert(CGPoint(x: 400, y: y), from: page), from: r.view)
            clip.scroll(to: clip.bounds.offsetBy(dx: 0, dy: point.y - clip.bounds.midY).origin)
            clip.enclosingScrollView?.reflectScrolledClipView(clip)
            let origin = try #require(r.currentColumn())
            try #require(origin.region == 1 && abs(origin.y - y) < 1e-6)
            r.history?.flushCurrent()
            let history = ReadingHistory(storageURL: store)
            history.load()
            let next = Reader(history: history)
            next.view.frame = r.view.frame
            next.view.noticeBottom = 58
            try next.open(url)
            let restored = try #require(next.view.document?.page(at: 1))
            #expect(next.currentColumn() == origin)
            #expect(abs(next.view.convert(next.view.bounds, to: restored).midY - y) < 1e-6)
            for forward in [true, false] {
                r.stepColumn(forward: forward)
                #expect(r.currentColumn() != origin)
                r.stepColumn(forward: !forward)
                #expect(r.currentColumn() == origin)
                #expect(abs(r.view.convert(r.view.bounds, to: page).midY - y) < 1e-6)
            }
        }
    }
}

extension ColumnReadingTests {
    @Test func manualFigureViewportSurvivesRoundTripAndReopen() throws {
        let url = try book(figure: true), store = url.appendingPathExtension("json")
        defer { for file in [url, store] { try? FileManager.default.removeItem(at: file) } }
        let r = Reader(history: ReadingHistory(storageURL: store))
        try r.open(url)
        r.toggleColumnReading()
        let page = try #require(r.view.document?.page(at: 1))
        let clip = try #require(r.view.documentView?.enclosingScrollView?.contentView)
        let figure = r.columns.plan(for: page, reader: r).regions[2]
        for y: CGFloat in [385, 465, figure.midY - 0.005, figure.midY + 0.005] {
            r.navigation.visit(PDFDestination(page: page, at: CGPoint(x: 400, y: 200)))
            let point = clip.convert(r.view.convert(CGPoint(x: 400, y: y), from: page), from: r.view)
            clip.scroll(to: clip.bounds.offsetBy(dx: 0, dy: point.y - clip.bounds.midY).origin)
            clip.enclosingScrollView?.reflectScrolledClipView(clip)
            let origin = try #require(r.currentColumn())
            let viewport = r.view.convert(r.view.bounds, to: page)
            let zoom = r.view.scaleFactor
            try #require(origin.region == 2 && abs(viewport.midY - y) < 1e-6 && viewport.midX > 400)
            r.history?.flushCurrent()

            func verify(_ reader: Reader, on page: PDFPage) {
                let visible = reader.view.convert(reader.view.bounds, to: page)
                #expect(reader.currentColumn() == origin)
                #expect(reader.view.scaleFactor == zoom)
                #expect(abs(visible.midX - viewport.midX) < 1e-6)
                #expect(abs(visible.midY - viewport.midY) < 1e-6)
                #expect(abs(visible.width - viewport.width) < 1e-6)
                #expect(abs(visible.height - viewport.height) < 1e-6)
            }

            let history = ReadingHistory(storageURL: store)
            history.load()
            let reopened = Reader(history: history)
            try reopened.open(url)
            for reader in [r, reopened] {
                let p = try #require(reader.view.document?.page(at: 1))
                verify(reader, on: p)
                for forward in [false, true] {
                    reader.stepColumn(forward: forward)
                    #expect(reader.currentColumn() != origin)
                    reader.stepColumn(forward: !forward)
                    verify(reader, on: p)
                }
            }
        }
    }

    @Test func staleRegionNumberUsesSavedPageCoordinates() throws {
        let url = try book(figure: true), store = url.appendingPathExtension("json")
        defer { for file in [url, store] { try? FileManager.default.removeItem(at: file) } }
        let history = ReadingHistory(storageURL: store)
        let r = Reader(history: history)
        try r.open(url)
        r.toggleColumnReading()
        let page = try #require(r.view.document?.page(at: 1))
        let target = CGPoint(x: 400, y: 650)
        r.navigation.visit(PDFDestination(page: page, at: target))
        r.history?.flushCurrent()
        var record = try #require(history.records.first)
        let origin = try #require(record.location.column)
        try #require(origin.region == 1)
        // Old indices may be out of bounds, or still valid but now identify a different band.
        for stale in [11, 0, 2, 4] {
            record.location.column = ColumnPosition(page: 1, region: stale, y: origin.y)
            r.jump("3")
            #expect(ReadingHistory.apply(record, contentChanged: false, to: r) == .restored)
            #expect(r.currentColumn() == origin)
            #expect(r.view.bounds.contains(r.view.convert(target, from: page)))
        }
    }
}

extension ColumnReadingTests {
    @Test func displayedTableKeepsOriginalRegions() throws {
        let url = try book(separateTables: true)
        let displayed = try book(separateTables: true, extraLine: "12.34     12.34")
        defer { for file in [url, displayed] { try? FileManager.default.removeItem(at: file) } }
        let r = Reader()
        try r.open(url)
        let original = try #require(PDFDocument(url: url))
        let page = try #require(r.view.currentPage)
        let before = r.columns.plan(for: page, reader: r)
        try #require(before.regions.count == 2)
        let window = NSWindow(contentRect: r.view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        defer { window.orderOut(nil) }
        window.contentView = r.view
        window.makeKeyAndOrderFront(nil)
        window.display()
        var rendered = ColumnReading()
        #expect(rendered.plan(for: page, reader: r).regions == before.regions)
        // As in ScannedPagesTests, model extra text returned by PDFKit after display
        // without depending on the timing or availability of system recognition.
        try r.open(displayed)
        r.scans.reset(to: original)
        r.view.layoutSubtreeIfNeeded()
        window.display()
        let shown = try #require(r.view.currentPage)
        try #require(window.isVisible)
        try #require(r.view.bounds.intersects(r.view.convert(box, from: shown)))
        try #require(shown.numberOfCharacters > page.numberOfCharacters)
        var fresh = ColumnReading()
        let after = fresh.plan(for: shown, reader: r)
        #expect(after.regions == before.regions)
    }

    @Test func uncertainNoticeDoesNotRepeatOnResize() throws {
        let url = try book()
        defer { try? FileManager.default.removeItem(at: url) }
        let r = Reader()
        try r.open(url)
        r.jump("4")
        r.toggleColumnReading()
        let notice = try #require(r.view.navigationNotice)
        notice.removeFromSuperview()
        for pinned in [false, true] {
            r.resizeViewport(to: CGRect(x: 0, y: 0, width: pinned ? 610 : 760, height: 600),
                             pinned: pinned, restoring: nil)
            #expect(r.view.navigationNotice?.superview == nil)
        }
    }

    @Test func isolatedNumericFooterIsNotAStop() throws {
        for footer in ["4177", "061102-7", "Copyright 2026"] {
            let url = try book(footer: footer)
            defer { try? FileManager.default.removeItem(at: url) }
            let r = Reader()
            try r.open(url)
            let page = try #require(r.view.currentPage)
            let plan = r.columns.plan(for: page, reader: r)
            #expect(plan.regions.count == (footer == "Copyright 2026" ? 3 : 2))
        }
    }

    @Test func steppingUsesManualColumnZoomAndVisibleHeight() throws {
        let url = try book(figure: true)
        defer { try? FileManager.default.removeItem(at: url) }
        let r = Reader()
        try r.open(url)
        r.toggleColumnReading()
        r.zoom(by: 1.5)
        let zoom = r.view.scaleFactor
        let start = try #require(r.currentColumn())
        r.stepColumn(forward: true)
        let next = try #require(r.currentColumn())
        #expect(r.view.scaleFactor == zoom)
        #expect(next.y < start.y && start.y - next.y <= r.view.bounds.height / zoom)
        r.stepColumn(forward: false)
        #expect(r.currentColumn() == start)
        #expect(r.view.scaleFactor == zoom)
        for _ in 0..<30 where r.currentColumn()?.region != 2 { r.stepColumn(forward: true) }
        try #require(r.currentColumn()?.region == 2)
        #expect(r.view.scaleFactor < zoom)
        r.stepColumn(forward: true)
        #expect(r.view.scaleFactor == zoom)
    }
}

extension ColumnReadingTests {
    @Test func shortCaptionEndingStaysWithWideFigureBeforePageNumber() throws {
        _ = NSApplication.shared
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        var media = box
        let c = try #require(CGContext(url as CFURL, mediaBox: &media, nil))
        let picture = CGRect(x: 40, y: 150, width: 520, height: 460)
        func line(_ text: String, _ x: CGFloat, _ y: CGFloat) {
            c.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text,
                attributes: [.font: NSFont.systemFont(ofSize: 10)])), c)
        }
        for y: CGFloat in [96, 65] {
            c.beginPDFPage(nil)
            for row in 0..<6 {
                for x: CGFloat in [40, 320] { line("A column of text above the illustration.", x, 750 - CGFloat(row * 16)) }
            }
            c.fill(picture)
            line("FIG. 1. Observations from two instruments during the first measurement.", 40, 120)
            line("The curves show the measured values and their estimated uncertainties", 40, 108)
            line("during the final observation period.", 40, y)
            line("061102-2", 280, 35)
            c.endPDFPage()
        }
        c.closePDF()

        let r = Reader()
        try r.open(url)
        r.toggleColumnReading()
        for i in 0...1 {
            let page = try #require(r.view.document?.page(at: i))
            let plan = r.columns.plan(for: page, reader: r)
            let figure = try #require(plan.regions.firstIndex { $0.contains(picture) })
            let tail = try #require(page.selection(for: (page.string! as NSString).range(of: "during the final")))
            let last = tail.bounds(for: page)
            if i == 1 {
                // A separate line after a large gap should still get its own stop.
                #expect(plan.regions.last?.contains(last) == true && figure < plan.regions.count - 1)
                continue
            }
            #expect(plan.regions[figure].contains(last))
            #expect(plan.regions[figure].minY > 50)
            r.showColumn(ColumnPosition(page: i, region: figure, y: plan.regions[figure].midY))
            let origin = r.currentColumn()
            #expect(r.view.convert(r.view.bounds, to: page).contains(picture.union(last)))
            r.stepColumn(forward: true)
            #expect(r.currentColumn()?.page == 1 && r.currentColumn()?.region == 0)
            r.stepColumn(forward: false)
            #expect(r.currentColumn() == origin)
        }
    }
}

extension ColumnReadingTests {
    @Test func captionOnFractionalFigureBoundary() {
        let above = bodyRows.filter { $0.minY > 600 }
        let picture = CGRect(x: 0, y: 93.45, width: 600, height: 342.5)
        let caption = CGRect(x: 72, y: 84.9, width: 456, height: 8.55)
        let ending = CGRect(x: 72, y: 73.9, width: 179, height: 8.55)
        let plan = ColumnPlan(page: box, lines: above + [caption, ending], graphics: [picture], captions: [caption])
        #expect(plan.regions.count == 3)
        #expect(plan.regions.last?.minY == ending.minY)
        #expect(plan.regions.last?.width == box.width)
    }
}

extension ColumnReadingTests {
    @Test func firstSpaceLeavesVisibleFrontMatter() throws {
        let url = try book(frontMatter: true)
        defer { try? FileManager.default.removeItem(at: url) }
        let r = Reader()
        try r.open(url)
        r.toggleColumnReading()
        let page = try #require(r.view.currentPage)
        let first = try #require(r.currentColumn())
        let top = r.view.convert(r.view.bounds, to: page)
        let author = try #require(page.selection(for: (page.string! as NSString).range(of: "First Author")))
        try #require(top.contains(author.bounds(for: page)))
        r.stepColumn(forward: true)
        let left = r.view.convert(r.view.bounds, to: page)
        #expect(left.width < top.width && left.midX < box.midX)
        r.stepColumn(forward: false)
        #expect(r.currentColumn() == first)
        #expect(abs(r.view.convert(r.view.bounds, to: page).midY - top.midY) < 0.001)
    }

    @Test func shortViewportStillStopsOnAuthors() throws {
        let url = try book(frontMatter: true)
        defer { try? FileManager.default.removeItem(at: url) }
        let r = Reader()
        r.view.frame.size.height = 155
        try r.open(url)
        r.toggleColumnReading()
        let page = try #require(r.view.currentPage)
        let author = try #require(page.selection(for: (page.string! as NSString).range(of: "First Author")))
        let bounds = author.bounds(for: page)
        try #require(!r.view.convert(r.view.bounds, to: page).intersects(bounds))
        r.stepColumn(forward: true)
        #expect(r.view.convert(r.view.bounds, to: page).contains(bounds))
    }

    @Test func enlargedColumnsStartAtLeadingEdge() throws {
        let url = try book()
        defer { try? FileManager.default.removeItem(at: url) }
        let r = Reader()
        try r.open(url)
        r.toggleColumnReading()
        let page = try #require(r.view.currentPage)
        r.zoom(by: 1.2)
        for side in ["Left", "Right"] {
            if side == "Right" {
                for _ in 0..<20 where r.currentColumn()?.region == 0 { r.stepColumn(forward: true) }
            }
            r.stepColumn(forward: true)
            let visible = r.view.convert(r.view.bounds, to: page)
            let word = try #require(page.selection(for: (page.string! as NSString).range(of: side)))
            let start = word.bounds(for: page).minX
            #expect(visible.minX <= start && start - visible.minX < 16)
        }
    }

    @Test func horizontalPanSurvivesSpaceInBothDirections() throws {
        let url = try book()
        defer { try? FileManager.default.removeItem(at: url) }
        let r = Reader()
        try r.open(url)
        r.toggleColumnReading()
        let page = try #require(r.view.currentPage)
        let clip = try #require(r.view.documentView?.enclosingScrollView?.contentView)
        r.zoom(by: 1.5)
        let left = r.view.convert(r.view.bounds, to: page).minX
        clip.scroll(to: clip.bounds.offsetBy(dx: 68, dy: 0).origin)
        clip.enclosingScrollView?.reflectScrolledClipView(clip)
        let panned = r.view.convert(r.view.bounds, to: page)
        try #require(panned.minX > left + 5)
        for forward in [true, true, false, false] {
            r.stepColumn(forward: forward)
            let visible = r.view.convert(r.view.bounds, to: page)
            #expect(abs(visible.minX - panned.minX) < 0.001)
        }
        r.resizeViewport(to: CGRect(x: 0, y: 0, width: 640, height: 650), pinned: true, restoring: nil)
        r.stepColumn(forward: true)
        #expect(abs(r.view.convert(r.view.bounds, to: page).minX - panned.minX) < 0.001)
    }

    @Test func manualZoomSurvivesViewportChanges() throws {
        let url = try book()
        defer { try? FileManager.default.removeItem(at: url) }
        let r = Reader()
        try r.open(url)
        r.toggleColumnReading()
        r.zoom(by: 1.2)
        let zoom = r.view.scaleFactor
        for (width, pinned) in [(780, false), (530, true), (780, false)] {
            r.resizeViewport(to: CGRect(x: 0, y: 0, width: width, height: 620), pinned: pinned, restoring: nil)
            #expect(abs(r.view.scaleFactor - zoom) < 0.0001)
            r.stepColumn(forward: true)
            #expect(abs(r.view.scaleFactor - zoom) < 0.0001)
        }
    }
}
