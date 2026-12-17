import PDFKit
import Testing
@testable import ColumnSamples
@testable import DDReader

@MainActor
@Suite(.exclusive)
struct ColumnTests {
    private func reader(_ sample: ColumnSample) throws -> Reader {
        let reader = Reader()
        reader.view.document = PDFDocument(data: sample.pdf())
        try #require(reader.view.document != nil)
        reader.view.scaleFactor = 1.2
        return reader
    }

    private func drag(_ reader: Reader, _ start: CGPoint, _ end: CGPoint, free: Bool = false) throws -> WordPreview {
        let view = reader.view
        let page = try #require(view.document?.page(at: 0))
        reader.preview(from: view.convert(start, from: page), to: view.convert(end, from: page), free: free)
        return try #require(reader.previewResult)
    }

    private let first = CGPoint(x: 46, y: 714)
    private let last = CGPoint(x: 315, y: 692)

    @Test(arguments: [ColumnSample.columns, .rows, .heading])
    func bothDirectionsAndBothColumns(_ sample: ColumnSample) throws {
        let r = try reader(sample)
        let x: CGFloat = sample == .heading ? 350 : 399
        for (start, end, expected) in [
            (first, last, ColumnSample.left),
            (CGPoint(x: x + 2, y: 714), CGPoint(x: x + 220, y: 692), ColumnSample.right)
        ] {
            for (a, b) in [(start, end), (end, start)] {
                let result = try drag(r, a, b)
                #expect(result.query == expected.joined(separator: " "))
                #expect(result.lines.count == 2)
                #expect(result.raw == r.view.currentSelection?.string)
                let bar = PreviewBar(reader: r)
                r.previewSelection()
                let sourceRow = try #require(bar.arrangedSubviews.first as? NSStackView)
                let label = try #require(sourceRow.arrangedSubviews.first as? NSTextField)
                #expect(label.stringValue == "原文  " + expected.joined(separator: " ↵ "))
                for (line, content) in zip(result.lines, expected) {
                    let page = try #require(r.view.document?.page(at: line.pageIndex))
                    #expect(page.selection(for: line.range)?.bounds(for: page) == line.bounds)
                    #expect((result.query as NSString).substring(with: line.queryRange) == content)
                    #expect(start.x < x ? line.bounds.maxX < x : line.bounds.minX >= x - 1)
                }
            }
        }
    }

    @Test func clampAndFreeSelection() throws {
        let r = try reader(.rows)
        var hint = ""
        r.onPreview = { _, text in hint = text }
        let right = CGPoint(x: 490, y: 692)
        for end in [CGPoint(x: 365, y: 692), right, CGPoint(x: 70, y: 542), CGPoint(x: 60, y: 40)] {
            let result = try drag(r, first, end)
            #expect(result.query == ColumnSample.left.joined(separator: " "))
            #expect(!hint.isEmpty)
        }
        let free = try drag(r, first, right, free: true)
        #expect(free.query.contains("RIGHT_COLUMN_ONLY"))
        #expect(free.query.contains("throughput"))
        let locked = try drag(r, first, right)
        #expect(!locked.query.contains("RIGHT_COLUMN_ONLY"))
        let reverse = try drag(r, CGPoint(x: 618, y: 692), first)
        #expect(reverse.query == ColumnSample.right.joined(separator: " "))
    }

    @Test func phraseSingleColumnAndHyphen() throws {
        let r = try reader(.columns)
        let phrase = try drag(r, CGPoint(x: 233, y: 714), CGPoint(x: 89, y: 692))
        #expect(phrase.query == "throughput levels off")
        let broken = try drag(r, CGPoint(x: 148, y: 614), CGPoint(x: 51, y: 592))
        #expect(broken.query == "self-attention")
        #expect(broken.lines.count == 2)
        let single = try reader(.textbook)
        let result = try drag(single, first, CGPoint(x: 596, y: 691))
        #expect(result.query == ColumnSample.single.joined(separator: " "))
    }

    @Test func spanningLineAndManualPreview() throws {
        let r = try reader(.heading)
        let body = try drag(r, last, CGPoint(x: 140, y: 763))
        #expect(body.query == ColumnSample.left.joined(separator: " "))
        let page = try #require(r.view.currentPage)
        let manual = try #require(page.selection(from: first, to: CGPoint(x: 530, y: 692)))
        r.view.currentSelection = manual
        var hint = ""
        r.onPreview = { _, text in hint = text }
        r.previewSelection()
        #expect(r.view.currentSelection?.string == manual.string)
        #expect(hint.contains("确认"))
    }

    @Test func sameColumnFragmentsDoNotTriggerCrossColumnWarning() throws {
        let r = try reader(.heading)
        let page = try #require(r.view.currentPage)
        var hint = ""
        r.onPreview = { _, text in hint = text }
        for point in [CGPoint(x: 148, y: 614), CGPoint(x: 51, y: 592)] {
            r.preview(at: r.view.convert(point, from: page))
            #expect(r.previewResult?.query == "self-attention")
            #expect(hint.isEmpty)
        }
        r.previewSelection()
        #expect(hint.isEmpty)
    }

    @Test func zoomAndScroll() throws {
        let r = try reader(.heading)
        let page = try #require(r.view.currentPage)
        for scale in [0.93, 1.55] {
            r.view.scaleFactor = scale
            r.view.go(to: PDFDestination(page: page, at: CGPoint(x: 0, y: 765)))
            let result = try drag(r, last, first)
            #expect(result.query == ColumnSample.left.joined(separator: " "))
        }
    }

    @Test func uncertainDragDoesNotReusePreviousQuery() throws {
        let r = try reader(.heading)
        _ = try drag(r, first, last)
        let result = try drag(r, CGPoint(x: 170, y: 764), last)
        #expect(result.raw.contains("results across different workloads"))
    }

    @Test func uncertainKeepsManualSelection() throws {
        let r = try reader(.heading)
        let page = try #require(r.view.currentPage)
        let manual = try #require(page.selection(for: NSRange(location: 0, length: 11)))
        r.view.currentSelection = manual
        var hint = ""
        r.onPreview = { _, text in hint = text }
        r.preview(from: r.view.convert(CGPoint(x: 170, y: 764), from: page),
                  to: r.view.convert(last, from: page), free: false)
        #expect(r.view.currentSelection?.string == manual.string)
        #expect(hint.contains("确认"))

        // An intermediate highlight must not replace the user's manual fallback.
        let drag = try #require(r.beginSelection(at: r.view.convert(CGPoint(x: 170, y: 764), from: page), free: false))
        r.update(drag, to: r.view.convert(CGPoint(x: 240, y: 764), from: page), finished: false)
        r.update(drag, to: r.view.convert(last, from: page))
        #expect(r.view.currentSelection?.string == manual.string)
        #expect(hint.contains("确认"))
    }
}
