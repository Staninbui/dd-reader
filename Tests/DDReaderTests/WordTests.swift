import PDFKit
import Testing
@testable import DDReader

@MainActor
@Suite(.exclusive)
struct WordTests {
    func sample(_ lines: [String]) throws -> PDFDocument {
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let data = NSMutableData()
        let consumer = try #require(CGDataConsumer(data: data))
        let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        for (i, line) in lines.enumerated() {
            context.textPosition = CGPoint(x: 60, y: 700 - i * 24)
            let text = NSAttributedString(string: line, attributes: [.font: NSFont.systemFont(ofSize: 16)])
            CTLineDraw(CTLineCreateWithAttributedString(text), context)
        }
        context.endPDFPage()
        context.beginPDFPage(nil)
        context.fill(CGRect(x: 20, y: 20, width: 100, height: 100))
        context.endPDFPage()
        context.closePDF()
        return try #require(PDFDocument(data: data as Data))
    }

    private func point(_ fragment: String, on page: PDFPage, in view: PDFView) throws -> CGPoint {
        let index = try #require(page.string as NSString?).range(of: fragment).location
        try #require(index != NSNotFound)
        let rect = try #require(page.selection(for: NSRange(location: index, length: 1))).bounds(for: page)
        return view.convert(CGPoint(x: rect.midX, y: rect.midY), from: page)
    }

    @Test func lastLineAfterMultipleBreaks() throws {
        let reader = Reader()
        let doc = try sample(["Header", "Several lines", "of text", "A representa-", "tion of the input.",
                              "Read left-to-", "right.", "Uncertain blor-", "vex."])
        reader.view.document = doc
        let page = try #require(doc.page(at: 0))
        // The last baseline is at 700 - 8 * 24, independent of PDFKit character indices.
        let target = CGPoint(x: 66, y: 513)
        reader.preview(at: reader.view.convert(target, from: page))
        #expect(reader.previewResult?.raw == "blor-\nvex")
        #expect(reader.previewResult?.lines.last?.bounds.contains(target) == true)
    }

    @Test func splitWordsMapBothHalves() throws {
        let reader = Reader()
        let doc = try sample(["A representa-", "tion and left-to-", "right."])
        reader.view.document = doc
        let page = try #require(doc.page(at: 0))
        for (fragment, raw, query) in [("rep", "representa-\ntion", "representation"),
                                       ("tion", "representa-\ntion", "representation"),
                                       ("left", "left-to-\nright", "left-to-right"),
                                       ("right", "left-to-\nright", "left-to-right")] {
            reader.preview(at: try point(fragment, on: page, in: reader.view))
            let hit = try #require(reader.previewResult)
            #expect(hit.raw == raw)
            #expect(hit.query == query)
            #expect(reader.view.currentSelection?.string == raw)
            #expect(hit.lines.count == 2)
            #expect(hit.lines.map { (hit.query as NSString).substring(with: $0.queryRange) }.joined() == query)
            for line in hit.lines {
                #expect(line.pageIndex == 0)
                #expect(line.bounds == page.selection(for: line.range)?.bounds(for: page))
            }
        }
    }

    @Test func selectionAndUncertainty() throws {
        let reader = Reader()
        let doc = try sample(["Simple words", "continue here."])
        reader.view.document = doc
        let page = try #require(doc.page(at: 0))
        reader.view.currentSelection = page.selection(for: NSRange(location: 0, length: page.numberOfCharacters))
        reader.previewSelection()
        #expect(reader.previewResult?.query == "Simple words continue here.")
        #expect(reader.view.currentSelection?.string == "Simple words\ncontinue here.")
        let unknown = try sample(["A blor-", "vex example"])
        reader.view.document = unknown
        let other = try #require(unknown.page(at: 0))
        reader.preview(at: try point("vex", on: other, in: reader.view))
        let hit = try #require(reader.previewResult)
        #expect(hit.needsReview)
        #expect(hit.query == hit.raw)
    }

    @Test func positionsAndInvalidation() throws {
        let reader = Reader()
        let doc = try sample(["The throughput, isn't constant."])
        reader.view.document = doc
        let page = try #require(doc.page(at: 0))
        for scale in [0.9, 1.6, 2.1] {
            reader.view.scaleFactor = scale
            reader.preview(at: try point("ough", on: page, in: reader.view))
            #expect(reader.previewResult?.query == "throughput")
            reader.preview(at: try point(" ", on: page, in: reader.view))
            #expect(reader.previewResult == nil)
            #expect(reader.view.currentSelection == nil)
        }
        reader.preview(at: try point("isn", on: page, in: reader.view))
        #expect(reader.previewResult?.query == "isn't")
        reader.preview(at: reader.view.convert(CGPoint(x: 500, y: 700), from: page))
        #expect(reader.previewResult == nil)
        reader.preview(at: try point("The", on: page, in: reader.view))
        reader.jump("2")
        #expect(reader.previewResult == nil)
        let scan = try #require(doc.page(at: 1))
        reader.preview(at: reader.view.convert(CGPoint(x: 60, y: 60), from: scan))
        #expect(reader.previewResult == nil)
        reader.jump("1")
        reader.preview(at: try point("The", on: page, in: reader.view))
        let url = try ReaderTests().fixture(1)
        defer { try? FileManager.default.removeItem(at: url) }
        try reader.open(url)
        #expect(reader.previewResult == nil)
        #expect(reader.view.currentSelection == nil)
    }

    @Test func pageEvidenceAndManualSelectionReset() throws {
        let reader = Reader()
        let doc = try sample(["Framework and time-based work.", "A frame-", "work is time-", "based."])
        reader.view.document = doc
        let page = try #require(doc.page(at: 0))
        reader.preview(at: try point("frame-", on: page, in: reader.view))
        #expect(reader.previewResult?.query == "framework")
        reader.preview(at: try point("based.", on: page, in: reader.view))
        #expect(reader.previewResult?.query == "time-based")
        reader.preview(at: try point(".", on: page, in: reader.view))
        #expect(reader.previewResult == nil)
        reader.view.currentSelection = page.selection(for: NSRange(location: 0, length: 9))
        reader.previewSelection()
        #expect(reader.previewResult?.query == "Framework")
        reader.view.clearSelection()
        #expect(reader.previewResult == nil)
    }

    @Test func pageChangeClearsPreviewedSelection() throws {
        let reader = Reader()
        let doc = try sample(["First page"])
        reader.view.document = doc
        let page = try #require(doc.page(at: 0))
        reader.view.currentSelection = page.selection(for: NSRange(location: 0, length: 5))
        reader.previewSelection()
        reader.jump("2")
        #expect(reader.previewResult == nil)
        #expect(reader.view.currentSelection == nil)
    }

    @Test func textOnlyInTheViewIsCalledRecognized() throws {
        let reader = Reader()
        let source = try sample(["Actual text"])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        try #require(source.write(to: url))
        try reader.open(url)
        // Simulate PDFKit exposing recognized text only in the displayed copy.
        let displayed = try #require(reader.view.document)
        displayed.exchangePage(at: 0, withPageAt: 1)
        let page = try #require(displayed.page(at: 1))
        reader.jump("2")
        #expect(reader.hasTextLayer(page))
        #expect(reader.scans.isRecognized(page))
        reader.preview(at: try point("Actual", on: page, in: reader.view))
        #expect(reader.previewResult?.query == "Actual")
        #expect(reader.previewIsRecognized)
        reader.view.currentSelection = page.selection(for: NSRange(location: 0, length: 11))
        reader.previewSelection()
        #expect(reader.previewResult?.query == "Actual text")
        #expect(reader.currentSelectionSnapshot()?.isRecognized == true)
        // The page the text was taken from has none left in the view.
        let bare = try #require(displayed.page(at: 0))
        #expect(!reader.scans.isRecognized(bare))
    }

    @Test func compoundAcrossEitherBreak() throws {
        let reader = Reader()
        let doc = try sample(["An end-", "to-end system uses self-regula-", "tion."])
        reader.view.document = doc
        let page = try #require(doc.page(at: 0))
        for (fragment, raw, query) in [("end-", "end-\nto-end", "end-to-end"),
                                       ("tion", "self-regula-\ntion", "self-regulation")] {
            reader.preview(at: try point(fragment, on: page, in: reader.view))
            let result = try #require(reader.previewResult)
            #expect(result.query == query)
            #expect(result.raw == raw)
            #expect(result.lines.count == 2)
            #expect(reader.view.currentSelection?.string == raw)
        }
    }

    @Test func scrollAndZoomKeepSourceCoordinates() throws {
        let reader = Reader()
        let doc = try sample(Array(repeating: "Sample line", count: 8) + ["Precise placement"])
        reader.view.document = doc
        let page = try #require(doc.page(at: 0))
        let target = CGPoint(x: 66, y: 513)
        reader.view.scaleFactor = 1.3
        let before = reader.view.convert(target, from: page)
        reader.preview(at: before)
        let original = try #require(reader.previewResult?.lines.first)
        #expect(reader.previewResult?.query == "Precise")
        reader.view.go(to: PDFDestination(page: page, at: CGPoint(x: 0, y: 620)))
        let after = reader.view.convert(target, from: page)
        #expect(abs(after.y - before.y) > 20)
        for scale in [1.3, 1.8] {
            reader.view.scaleFactor = scale
            let point = reader.view.convert(target, from: page)
            #expect(reader.view.bounds.contains(point))
            reader.preview(at: point)
            #expect(reader.previewResult?.query == "Precise")
            #expect(reader.previewResult?.lines.first?.bounds == original.bounds)
            #expect(reader.previewResult?.lines.first?.range == original.range)
        }
    }

    @Test func compoundBreakWithoutPageEvidence() throws {
        let reader = Reader()
        let doc = try sample(["An encoder uses self-atten-", "tion to weight the input.",
                              "A cross-plat-", "form tool for long-term use."])
        reader.view.document = doc
        let page = try #require(doc.page(at: 0))
        let text = try #require(page.string) as NSString
        #expect(!text.contains("self-attention"))
        for (first, second, query, review) in [
            ("self-atten-", "tion", "self-attention", false),
            ("cross-plat-", "form", "cross-plat-\nform", true)
        ] {
            let raw = first + "\n" + second
            for fragment in [first, second] {
                reader.preview(at: try point(fragment, on: page, in: reader.view))
                let hit = try #require(reader.previewResult)
                #expect(hit.raw == raw)
                #expect(hit.query == query)
                #expect(hit.needsReview == review)
                #expect(reader.view.currentSelection?.string == raw)
                try #require(hit.lines.count == 2)
                for (line, piece) in zip(hit.lines, [first, second]) {
                    #expect(line.pageIndex == 0)
                    #expect(line.range == text.range(of: piece == first ? first + "\n" : second))
                    #expect(line.bounds == page.selection(for: text.range(of: piece))?.bounds(for: page))
                    let mapped = (hit.query as NSString).substring(with: line.queryRange)
                    #expect(mapped == (piece == first && !review ? String(first.dropLast()) : piece))
                }
            }
        }
        reader.preview(at: try point("term", on: page, in: reader.view))
        #expect(reader.previewResult?.query == "long-term")
        #expect(reader.previewResult?.needsReview == false)
    }
}
