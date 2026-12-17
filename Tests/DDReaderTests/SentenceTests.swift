import PDFKit
import Testing
@testable import ColumnSamples
@testable import DDReader

@MainActor
@Suite(.exclusive)
struct SentenceTests {
    private func reader(_ data: Data) throws -> Reader {
        _ = NSApplication.shared
        let reader = Reader()
        let document = try #require(PDFDocument(data: data))
        reader.view.document = document
        reader.view.scaleFactor = 1.2
        return reader
    }

    private func pick(_ fragment: String, in reader: Reader) throws {
        let page = try #require(reader.view.currentPage)
        let text = try #require(page.string as NSString?)
        let range = text.range(of: fragment)
        try #require(range.location != NSNotFound)
        let box = try #require(page.selection(for: range)?.bounds(for: page))
        reader.preview(at: reader.view.convert(CGPoint(x: box.midX, y: box.midY), from: page))
        try #require(reader.previewResult != nil)
    }

    private func press(_ title: String, in view: NSView) throws {
        func find(_ root: NSView) -> NSButton? {
            if let button = root as? NSButton, button.title == title { return button }
            return root.subviews.lazy.compactMap { find($0) }.first
        }
        let button = try #require(find(view), "Missing action: \(title)")
        try #require(button.isEnabled)
        button.performClick(nil)
    }

    @Test(arguments: [ColumnSample.columns, .rows, .heading])
    func expandAndRestore(_ sample: ColumnSample) throws {
        let r = try reader(sample.pdf())
        let bar = PreviewBar(reader: r, dictionary: DictionarySession(service: TestDictionary([:]), speaker: Speaker()))
        let page = try #require(r.view.currentPage)
        for phrase in [false, true] {
            if phrase {
                r.preview(from: r.view.convert(CGPoint(x: 89, y: 692), from: page),
                          to: r.view.convert(CGPoint(x: 55, y: 692), from: page))
            } else {
                try pick("throughput", in: r)
            }
            let seed = try #require(r.previewResult)
            #expect(seed.raw == (phrase ? "levels off" : "throughput"))
            try press("整句", in: bar)
            let result = try #require(r.previewResult)
            #expect(result.query == ColumnSample.left.joined(separator: " "))
            #expect(result.raw == ColumnSample.left.joined(separator: "\n"))
            #expect(r.view.currentSelection?.string == result.raw)
            #expect(result.lines.count == 2)
            for line in result.lines {
                #expect(line.bounds.maxX < 350)
                #expect(page.selection(for: line.range)?.bounds(for: page) == line.bounds)
                #expect((result.query as NSString).substring(with: line.queryRange) == line.source)
            }
            try press("恢复选区", in: bar)
            #expect(r.previewResult?.raw == seed.raw)
            #expect(r.previewResult?.lines.first?.range == seed.lines.first?.range)
        }
    }
}

extension SentenceTests {
    @Test func technicalSentences() throws {
        let r = try reader(SentenceSample.pdf())
        let bar = PreviewBar(reader: r, dictionary: DictionarySession(service: TestDictionary([:]), speaker: Speaker()))
        for (anchor, expected) in [
            ("Fig", SentenceSample.first), ("log", SentenceSample.first), ("max_tokens", SentenceSample.second),
            ("supports", "A compact representation supports left-to-right reading."),
            ("Another", "Another sentence follows."), ("large", "Use a large batch."),
            ("report", "Smith et al. report 3.14 ms in Eq. (2), e.g. for x_i = 0.5 [8, 9]."),
            ("trial", "Next trial.")
        ] {
            try pick(anchor, in: r)
            try press("整句", in: bar)
            let result = try #require(r.previewResult)
            #expect(result.query == expected)
            #expect(result.raw == r.view.currentSelection?.string)
            if anchor == "supports" {
                #expect(result.raw == "A compact representa-\ntion supports left-to-\nright reading.")
                #expect(result.lines.count == 3)
                #expect((result.query as NSString).substring(with: result.lines[0].queryRange) == "A compact representa")
            }
            try press("恢复选区", in: bar)
            #expect(r.previewResult?.raw == anchor)
        }
    }

    @Test func candidateRequiresConfirmation() throws {
        let r = try reader(SentenceSample.pdf())
        let session = DictionarySession(service: TestDictionary([:]), speaker: Speaker())
        let bar = PreviewBar(reader: r, dictionary: session)
        try pick("calculation", in: r)
        try press("整句", in: bar)
        #expect(r.previewResult?.query == "This calculation continues on the next")
        #expect(session.term.isEmpty)
        try press("确认范围", in: bar)
        #expect(session.term == "This calculation continues on the next")
        try press("恢复选区", in: bar)
        #expect(session.term == "calculation")
    }
}

extension SentenceTests {
    @Test func adjustBothEdgesAndReturnToWord() throws {
        let r = try reader(ColumnSample.rows.pdf())
        let dictionary = DictionarySession(service: TestDictionary(["level off":"steady"]), speaker: Speaker())
        let bar = PreviewBar(reader: r, dictionary: dictionary)
        try pick("throughput", in: r)
        let original = try #require(r.view.currentSelection)
        try press("整句", in: bar)
        for _ in 0..<6 { r.adjustSentence(startEdge: true, by: 1) }
        for _ in 0..<8 { r.adjustSentence(startEdge: false, by: -1) }
        #expect(r.view.currentSelection?.string == "levels off")
        #expect(r.previewResult?.query == "levels off")
        #expect(dictionary.term == "levels off")
        #expect(r.previewResult?.lines.count == 1)
        r.adjustSentence(startEdge: true, by: -1)
        #expect(r.previewResult?.raw == "throughput\nlevels off")
        #expect(dictionary.term == "throughput levels off")
        try press("恢复选区", in: bar)
        #expect(r.view.currentSelection === original)
        #expect(dictionary.term == "throughput")
        #expect(r.sentence == nil)
    }

    @Test func nativeSelectionAndFormulaAdjustment() throws {
        let r = try reader(SentenceSample.pdf())
        let page = try #require(r.view.currentPage)
        let range = try #require((page.string as NSString?)?.range(of: "Fig."))
        let original = try #require(page.selection(for: range))
        r.view.currentSelection = original
        r.expandSentence()
        #expect(r.previewResult?.query == SentenceSample.first)
        r.adjustSentence(startEdge: false, by: -1)
        #expect(r.previewResult?.query == "See Fig. 4 for the O(n log n)")
        r.adjustSentence(startEdge: false, by: -1)
        #expect(r.previewResult?.query == "See Fig. 4 for the")
        r.restoreSelection()
        #expect(r.view.currentSelection?.string == "Fig.")
        r.clearQuery()
        #expect(r.view.currentSelection?.string == "Fig.")
    }

    @Test func crossingColumnsOrPagesDoesNotExtend() throws {
        for multiplePages in [true, false] {
            let r = try reader(multiplePages ? SentenceSample.pdf() : ColumnSample.rows.pdf())
            let doc = try #require(r.view.document)
            let first = try #require(doc.page(at: 0))
            let last = try #require(doc.page(at: multiplePages ? 1 : 0))
            let selection = PDFSelection(document: doc)
            for (page, word) in [(first, multiplePages ? "next" : "throughput"),
                                 (last, multiplePages ? "page" : "RIGHT_COLUMN_ONLY")] {
                let text = try #require(page.string as NSString?)
                selection.add(try #require(page.selection(for: text.range(of: word))))
            }
            r.view.currentSelection = selection
            var warning = ""
            r.onPreview = { _, hint in warning = hint }
            r.expandSentence()
            #expect(r.view.currentSelection === selection)
            #expect(r.needsConfirmation)
            #expect(warning.contains(multiplePages ? "跨页" : "跨栏"))
        }
    }

    @Test func repeatedTextAndInvalidation() throws {
        let r = try reader(SentenceSample.pdf())
        try pick("large", in: r)
        let page = try #require(r.view.currentPage)
        let text = try #require(page.string as NSString?)
        r.zoom(by: 1.4)
        r.expandSentence()
        #expect(r.previewResult?.lines.first?.range.location == text.range(of: "Use a large").location)
        r.clearQuery()
        r.restoreSelection()
        #expect(r.view.currentSelection == nil)
        #expect(r.previewResult == nil)
        try pick("supports", in: r)
        r.expandSentence()
        try r.open(SelectionRegressionTests.fixtures.get().appendingPathComponent("Words.pdf"))
        r.restoreSelection()
        #expect(r.view.currentSelection == nil)
        #expect(r.sentence == nil)
    }

    @Test func originalSplitWordSamples() throws {
        let r = Reader()
        try r.open(SelectionRegressionTests.fixtures.get().appendingPathComponent("B01.pdf"))
        try pick("atten", in: r)
        r.expandSentence()
        #expect(r.previewResult?.query == "An encoder uses self-attention to weight the input.")
        r.restoreSelection()
        #expect(r.previewResult?.raw == "self-atten-\ntion")
        try pick("plat", in: r)
        r.expandSentence()
        #expect(r.previewResult?.needsReview == true)
        #expect(r.needsConfirmation)
    }
}

extension SentenceTests {
    @Test func variablesInitialsAndAcronyms() throws {
        let r = try reader(SentenceSample.pdf())
        for (anchor, expected) in [("Let","Let y = a + x."), ("Compute","Compute f(x) = 3.5 [12]."),
                                   ("Compare","Compare with J. Smith."),
                                   ("data","Use the U.S. data from Fig. 2 and Refs. [3, 5].")] {
            try pick(anchor, in: r)
            r.expandSentence()
            #expect(r.previewResult?.query == expected)
        }
    }
}

extension SentenceTests {
    @Test func pageNotificationWhileReviewingVisibleCandidate() throws {
        let r = try reader(SentenceSample.pdf())
        try pick("calculation", in: r)
        r.expandSentence()
        NotificationCenter.default.post(name: .PDFViewPageChanged, object: r.view)
        #expect(r.needsConfirmation)
        #expect(r.previewResult?.query == "This calculation continues on the next")
        r.jump("2")
        #expect(r.previewResult == nil)
    }
}

extension SentenceTests {
    @Test func terminalVariablesAndAbbreviations() throws {
        for (first, second, left, right) in [
            ("We store the weights in matrix A.", "The next step computes a loss.", "weights", "loss"),
            ("See Fig. 4 for matrix B.", "Repeat the experiment.", "matrix", "Repeat"),
            ("The benchmark ran in the U.S.", "The results were reproducible.", "benchmark", "reproducible"),
            ("We follow Smith et al.", "They report an error rate of 2.7%.", "Smith", "report"),
            ("Compare J. A. Brown with Fig. A.", "The plots agree.", "Brown", "plots"),
            ("We compare models A and B.", "Repeat the experiment.", "models", "Repeat"),
            ("Map each point from A to B.", "Compute its distance.", "point", "Compute"),
            ("Replace X with Y.", "Measure the change.", "Replace", "Measure"),
            ("See J. A. Brown for details.", "Check Eq. (4).", "Brown", "Check"),
            ("We worked with J. Smith on the proof.", "Results follow.", "Smith", "Results"),
            ("Use vector Z.", "Compute its norm.", "vector", "norm"),
            ("Compare with J. Smith.", "Use the U.S. data in Fig. 2 and Eq. (3).", "Compare", "data"),
            ("Smith et al. report 3.14 ms in Eq. (2).", "Let y = a + x.", "report", "Let")
        ] {
            let r = Reader()
            r.view.document = try WordTests().sample([first + " " + second])
            let session = DictionarySession(service: TestDictionary([:]), speaker: Speaker())
            let bar = PreviewBar(reader: r, dictionary: session)
            defer { withExtendedLifetime(bar) {} }
            for (anchor, expected) in [(left, first), (right, second)] {
                try pick(anchor, in: r)
                r.expandSentence()
                #expect(r.previewResult?.query == expected)
                #expect(r.view.currentSelection?.string == expected)
                #expect(!r.needsConfirmation && session.term == expected)
                r.restoreSelection()
                #expect(r.previewResult?.raw == anchor)
            }
        }
    }

    @Test func uncertainAcronymRequiresConfirmation() async throws {
        for (line, anchor) in [("We study U.S. Energy policy changed.", "study"),
                               ("We study U.S. Energy policy changed.", "policy"),
                               ("Start with Q. Estimate the variance.", "Start"),
                               ("Map the result to R. Inspect the output.", "Inspect"),
                               ("We compute X. Evaluate its norm.", "compute")] {
            let r = Reader()
            r.view.document = try WordTests().sample([line])
            try pick(anchor, in: r)
            let service = TestDictionary([:])
            let session = DictionarySession(service: service, speaker: Speaker())
            let bar = PreviewBar(reader: r, dictionary: session)
            defer { withExtendedLifetime(bar) {} }
            r.expandSentence()
            #expect(r.needsConfirmation && session.term.isEmpty)
            try await Task.sleep(for: .milliseconds(50))
            #expect(await service.requests.isEmpty)
            r.adjustSentence(startEdge: anchor == "policy", by: anchor == "policy" ? 1 : -1)
            #expect(r.needsConfirmation && session.term.isEmpty)
            r.confirmSentence()
            #expect(!session.term.isEmpty && session.term == r.previewResult?.query)
            r.restoreSelection()
            #expect(r.previewResult?.raw == anchor)
        }
    }
}
