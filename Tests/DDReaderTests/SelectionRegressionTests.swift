import PDFKit
import Testing
@testable import ColumnSamples
@testable import DDReader

@MainActor
@Suite(.exclusive)
struct SelectionRegressionTests {
    private static func samples() throws -> URL {
        // Exercise the original fixture generator, including its actual fonts and leading.
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/swift")
        process.arguments = [root.appendingPathComponent("Scripts/sample.swift").path]
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
        let path = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        try #require(!path.isEmpty)
        return URL(fileURLWithPath: path)
    }

    static let fixtures = Result { try samples() }

    @Test func originalSampleBreaks() throws {
        let directory = try Self.fixtures.get()
        let reader = Reader()
        for (file, upper, lower, query) in [
            ("Words", "representa-", "tion", "representation"),
            ("Words", "left-to-", "right", "left-to-right"),
            ("B01", "self-atten-", "tion", "self-attention"),
            ("B01", "cross-plat-", "form", "cross-plat-\nform")
        ] {
            try reader.open(directory.appendingPathComponent(file + ".pdf"))
            let page = try #require(reader.view.currentPage)
            let raw = upper + "\n" + lower
            let range = try #require(page.string as NSString?).range(of: raw)
            try #require(range.location != NSNotFound)
            let expected = try #require(page.selection(for: range)).selectionsByLine()
            try #require(expected.count == 2)
            for scale in [1.0, 1.6] {
                reader.view.scaleFactor = scale
                reader.view.go(to: PDFDestination(page: page, at: CGPoint(x: 0, y: scale == 1 ? 792 : 740)))
                for (index, half) in expected.enumerated() {
                    let box = half.bounds(for: page)
                    let point = reader.view.convert(CGPoint(x: box.midX, y: box.midY), from: page)
                    reader.preview(at: point)
                    let hit = try #require(reader.previewResult)
                    #expect(hit.query == query, "\(file) \(raw.debugDescription) half \(index) at \(scale)")
                    #expect(hit.needsReview == (query == raw))
                    #expect(hit.raw == raw)
                    #expect(reader.view.currentSelection?.string == raw)
                    #expect(hit.lines.map(\.bounds) == expected.map { $0.bounds(for: page) })
                    #expect(hit.lines.map(\.range) == expected.map { $0.range(at: 0, on: page) })
                }
            }
        }
    }

    @Test func consecutiveClicksOnUncertainWord() throws {
        _ = NSApplication.shared
        let reader = Reader()
        reader.mode = .column
        let window = ReadingWindow(contentRect: CGRect(x: 0, y: 0, width: 940, height: 740),
                                   styleMask: .titled, backing: .buffered, defer: false)
        window.reader = reader
        let content = try #require(window.contentView)
        let footer = PreviewBar(reader: reader)
        let view = reader.view
        for item in [view, footer] {
            item.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(item)
            item.leadingAnchor.constraint(equalTo: content.leadingAnchor).isActive = true
            item.trailingAnchor.constraint(equalTo: content.trailingAnchor).isActive = true
        }
        view.topAnchor.constraint(equalTo: content.topAnchor).isActive = true
        view.bottomAnchor.constraint(equalTo: footer.topAnchor).isActive = true
        footer.bottomAnchor.constraint(equalTo: content.bottomAnchor).isActive = true
        content.layoutSubtreeIfNeeded()
        try reader.open(Self.fixtures.get().appendingPathComponent("B01.pdf"))
        let page = try #require(view.currentPage)
        for point in [CGPoint(x: 101, y: 570), CGPoint(x: 65, y: 520), CGPoint(x: 101, y: 570)] {
            let location = view.convert(view.convert(point, from: page), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try #require(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                    timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                    clickCount: 1, pressure: 1))
                window.sendEvent(event)
                content.layoutSubtreeIfNeeded()
            }
            #expect(reader.previewResult?.raw == "cross-plat-\nform")
            #expect(reader.previewResult?.needsReview == true)
        }
    }

    @Test func reselectAfterMultilineEdit() async throws {
        _ = NSApplication.shared
        let reader = Reader()
        reader.mode = .column
        let window = ReadingWindow(contentRect: CGRect(x: 0, y: 0, width: 940, height: 740),
                                   styleMask: .titled, backing: .buffered, defer: false)
        window.reader = reader
        let view = reader.view
        window.contentView?.addSubview(view)
        view.frame = CGRect(x: 0, y: 60, width: 940, height: 680)
        view.document = PDFDocument(data: ColumnSample.heading.pdf())
        try await stabilizePDFLayout(of: view)
        let page = try #require(view.currentPage)
        let a = view.convert(view.convert(CGPoint(x: 230, y: 714), from: page), to: nil)
        let b = view.convert(view.convert(CGPoint(x: 88, y: 692), from: page), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseDragged, .leftMouseUp] {
            // Committing a multiline field edit changes the footer height after mouse down.
            if type == .leftMouseDragged {
                view.frame = CGRect(x: 0, y: 76, width: 940, height: 664)
                view.layoutSubtreeIfNeeded()
            }
            let event = try #require(NSEvent.mouseEvent(with: type, location: type == .leftMouseDown ? a : b,
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            window.sendEvent(event)
        }
        #expect(reader.previewResult?.raw == "throughput\nlevels off")
    }

    @Test func paragraphGapIsNotRepeatedLeading() throws {
        // A paragraph gap is twice the normal pitch. A non-adjacent baseline
        // at the same distance must not count as support for a split word.
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let data = NSMutableData()
        let consumer = try #require(CGDataConsumer(data: data))
        let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        for (line, y) in [("First line", 700), ("Next line", 675), ("Final part-", 650),
                          ("another paragraph", 600), ("More text", 575)] {
            context.textPosition = CGPoint(x: 50, y: y)
            let value = NSAttributedString(string: line, attributes: [.font: NSFont.systemFont(ofSize: 16)])
            CTLineDraw(CTLineCreateWithAttributedString(value), context)
        }
        context.endPDFPage()
        context.closePDF()
        let reader = Reader()
        reader.view.document = PDFDocument(data: data as Data)
        let page = try #require(reader.view.currentPage)
        let text = try #require(page.string as NSString?)
        let range = text.range(of: "another")
        let rect = try #require(page.selection(for: range)).bounds(for: page)
        reader.preview(at: reader.view.convert(CGPoint(x: rect.midX, y: rect.midY), from: page))
        #expect(reader.previewResult?.raw == "another")
    }

    @Test func separatedColumnQuote() throws {
        let reader = Reader()
        reader.view.document = PDFDocument(data: ColumnSample.heading.pdf())
        reader.mode = .column
        let page = try #require(reader.view.currentPage)
        for scale in [1.0, 1.55] {
            reader.view.scaleFactor = scale
            reader.view.go(to: PDFDestination(page: page, at: CGPoint(x: 0, y: scale == 1 ? 900 : 750)))
            for (start, end, raw, query) in [
                (CGPoint(x: 230, y: 714), CGPoint(x: 88, y: 692), "throughput\nlevels off", "throughput levels off"),
                (CGPoint(x: 148, y: 614), CGPoint(x: 51, y: 592), "self-atten-\ntion", "self-attention")
            ] {
                for (a, b) in [(start, end), (end, start)] {
                    reader.preview(from: reader.view.convert(a, from: page), to: reader.view.convert(b, from: page))
                    let hit = try #require(reader.previewResult)
                    let selection = try #require(reader.view.currentSelection)
                    #expect(hit.raw == raw)
                    #expect(selection.string == raw)
                    #expect(selection.attributedString?.string == raw)
                    #expect(hit.query == query)
                    #expect(hit.lines.count == 2)
                    for line in hit.lines {
                        #expect(line.pageIndex == 0)
                        #expect(line.bounds.maxX < 350)
                        #expect(page.selection(for: line.range)?.bounds(for: page) == line.bounds)
                    }
                }
            }
        }
    }
}
