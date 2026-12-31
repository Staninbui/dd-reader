import AppKit
import PDFKit
import Testing
@testable import DDReader

// MARK: - Synthetic PDF Builder

private struct LinklessPDFBuilder {
    struct DrawnLink {
        let text: String
        let name: String
        let pageIndex: Int
        let x: CGFloat
        let y: CGFloat
        let width: CGFloat
    }

    struct DrawnDestination {
        let name: String
        let pageIndex: Int
        let x: CGFloat
        let y: CGFloat
    }

    struct PageSpec {
        var draw: (CGContext, Int, inout [DrawnLink], inout [DrawnDestination]) -> Void
    }

    static let pageSize = CGRect(x: 0, y: 0, width: 612, height: 792)
    static let bodyLine = "This is an ordinary line of the running text that goes across the whole column of the page."
    static let leftColLine = "Ordinary left column text line long enough to measure."
    static let rightColLine = "Ordinary right column text line long enough to measure."

    static func drawText(_ text: String, x: CGFloat, y: CGFloat, size: CGFloat = 10, bold: Bool = false, in context: CGContext) {
        let font = bold ? NSFont.boldSystemFont(ofSize: size) : (NSFont(name: "Helvetica", size: size) ?? .systemFont(ofSize: size))
        let attr = NSAttributedString(string: text, attributes: [.font: font])
        context.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(CTLineCreateWithAttributedString(attr), context)
    }

    static func build(pages: [PageSpec]) -> Data {
        let data = NSMutableData()
        var box = pageSize
        let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
        var links: [DrawnLink] = []
        var destinations: [DrawnDestination] = []

        for (index, page) in pages.enumerated() {
            context.beginPDFPage(nil)
            context.setFillColor(gray: 0, alpha: 1)
            page.draw(context, index, &links, &destinations)
            context.endPDFPage()
        }
        context.closePDF()

        guard !links.isEmpty else { return data as Data }
        return attachNamedDestinations(to: data as Data, links: links)
    }

    private static func attachNamedDestinations(to data: Data, links: [DrawnLink]) -> Data {
        var file = String(data: data, encoding: .isoLatin1)!
        func groups(_ pattern: String) -> [[String]] {
            let regex = try! NSRegularExpression(pattern: pattern, options: .dotMatchesLineSeparators)
            return regex.matches(in: file, range: NSRange(location: 0, length: (file as NSString).length)).map { match in
                (1..<match.numberOfRanges).map { (file as NSString).substring(with: match.range(at: $0)) }
            }
        }
        let catalog = groups(#"(\d+) 0 obj\s*<<( /Type /Catalog.*?)>>\s*endobj"#)[0]
        let previous = groups(#"startxref\s+(\d+)"#).last![0]
        let size = groups(#"/Size (\d+)"#).last![0]
        var places: [String: String] = [:]
        var objects: [(number: Int, body: String)] = []
        for found in groups(#"(\d+) 0 obj\s*<< /Dest (\d+) 0 R ((?:(?!endobj).)*?)>>\s*endobj"#) {
            let corner = found[2].components(separatedBy: "/Rect [")[1].split(separator: " ").prefix(2).compactMap { Double($0) }
            guard let link = links.first(where: { abs($0.x - 1 - corner[0]) < 0.5 && abs($0.y - 3 - corner[1]) < 0.5 }) else { continue }
            places[link.name] = "\(found[1]) 0 R"
            objects.append((Int(found[0])!, "<< /Dest (\(link.name)) \(found[2])>>"))
        }
        let list = places.keys.sorted().map { "(\($0)) \(places[$0]!)" }.joined(separator: " ")
        objects.append((Int(catalog[0])!, "<<\(catalog[1]) /Names << /Dests << /Names [\(list)] >> >> >>"))
        var table = ""
        file += "\n"
        for object in objects {
            table += "\(object.number) 1\n" + String(format: "%010d 00000 n \n", file.data(using: .isoLatin1)!.count)
            file += "\(object.number) 0 obj\n\(object.body)\nendobj\n"
        }
        let start = file.data(using: .isoLatin1)!.count
        file += "xref\n\(table)trailer\n<< /Size \(size) /Root \(catalog[0]) 0 R /Prev \(previous) >>\nstartxref\n\(start)\n%%EOF\n"
        return file.data(using: .isoLatin1)!
    }

    static func drawFigure(caption: String, x: CGFloat = 150, y: CGFloat = 460, in context: CGContext) {
        context.setFillColor(red: 0.2, green: 0.45, blue: 0.85, alpha: 1)
        context.fill(CGRect(x: x + 20, y: y + 20, width: 220, height: 110))
        context.setFillColor(gray: 0, alpha: 1)
        drawText(caption, x: x, y: y, in: context)
    }

    static func drawTable(caption: String, x: CGFloat = 140, y: CGFloat = 680, in context: CGContext) {
        drawText(caption, x: x, y: y, in: context)
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: x, y: y - 16, width: 280, height: 1))
        drawText("Metric A        0.91        0.94", x: x + 10, y: y - 32, in: context)
        drawText("Metric B        0.85        0.89", x: x + 10, y: y - 46, in: context)
        context.fill(CGRect(x: x, y: y - 56, width: 280, height: 1))
    }

    static func drawEquation(_ expr: String, tag: String, y: CGFloat, left: CGFloat = 200, tagX: CGFloat = 505, in context: CGContext) {
        drawText(expr, x: left, y: y, in: context)
        drawText(tag, x: tagX, y: y, in: context)
    }
}

// MARK: - Test Harness

@MainActor
private struct LinklessStage {
    let url: URL
    let window: ReadingWindow
    let workspace: ReadingWorkspace
    let reader: Reader
    var previews: ReferencePreview { workspace.references }
    var finder: ReferenceFinder { previews.finder }

    static func open(pdfData: Data, immediateIndex: Bool = true) async throws -> LinklessStage {
        _ = NSApplication.shared
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("linkless-\(UUID().uuidString).pdf")
        try pdfData.write(to: url)
        let reader = Reader()
        let window = ReadingWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 800),
                                   styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.reader = reader
        let workspace = ReadingWorkspace(reader: reader)
        window.contentView = workspace
        window.contentView?.layoutSubtreeIfNeeded()
        if immediateIndex {
            workspace.references.finder.indexStartDelay = .zero
        }
        let defaults = try #require(UserDefaults(suiteName: "linkless-\(UUID().uuidString)"))
        workspace.references.choice = ReferenceHoverChoice(defaults: defaults)
        workspace.references.schedule = { _, work in work.perform() }
        try reader.open(url)
        reader.view.layoutSubtreeIfNeeded()
        if immediateIndex {
            await workspace.references.finder.waitUntilIndexed()
        }
        return LinklessStage(url: url, window: window, workspace: workspace, reader: reader)
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: url)
    }

    func windowPoint(for substring: String, onPage pageIndex: Int, occurrence: Int = 0) throws -> CGPoint {
        let page = try #require(reader.view.document?.page(at: pageIndex))
        let text = try #require(page.string) as NSString
        var searchRange = NSRange(location: 0, length: text.length)
        var found = NSRange(location: NSNotFound, length: 0)
        for _ in 0...occurrence {
            found = text.range(of: substring, range: searchRange)
            try #require(found.location != NSNotFound, "Missing substring '\(substring)' on page \(pageIndex)")
            let nextStart = NSMaxRange(found)
            searchRange = NSRange(location: nextStart, length: text.length - nextStart)
        }
        let selection = try #require(page.selection(for: found))
        let pageBounds = selection.bounds(for: page)
        let viewRect = reader.view.convert(pageBounds, from: page)
        return reader.view.convert(CGPoint(x: viewRect.midX, y: viewRect.midY), to: nil)
    }

    func hover(_ substring: String, onPage pageIndex: Int, occurrence: Int = 0) async throws -> ReferenceCard? {
        let pt = try windowPoint(for: substring, onPage: pageIndex, occurrence: occurrence)
        previews.pointerMoved(to: pt, over: reader.view, flags: [])
        await previews.opening?.value
        return previews.current
    }

    func clearHover() {
        previews.pointerMoved(to: CGPoint(x: 4, y: 4), over: reader.view, flags: [])
        previews.closeOne()
    }
}

// MARK: - Unit & Acceptance Tests (P7)

@MainActor
@Suite(.exclusive)
struct LinklessReferenceTests {

    // MARK: Supported Body-Text Forms & Normalization (Acceptance #1, #2)

    @Test func supportedFigureTableEquationAndCitationFormsResolve() async throws {
        let pdf = LinklessPDFBuilder.build(pages: [
            // Page 0: Body text with English, CJK, and range mentions
            .init { ctx, _, _, _ in
                let lines = [
                    "See Fig. 4 and Figure 4 for the curve; also Fig.4, FIG. 4, and Figs. 4.",
                    "Compare with Fig. 4a and Fig. 4(a), plus Chinese 图 4 and 圖 4 and Japanese 図 4.",
                    "Supplementary results appear in Fig. S1 and appendix details in Figure A.1.",
                    "Numbers are summarized in Table 2, Tab. 2, Table II, 表 2, 表2, and Table A.1.",
                    "By Eq. (3), Eq.(3), Eq. 3, Eqn. (3), Equation (3), Equation 3, Formula (3),",
                    "and CJK 式 (3), 公式 (3), 方程 (3). Also see Eqs. (3) and (4).",
                    "Prior work [12] and clusters [3, 7–9], [7–9], [3, 7-9] establish the baseline."
                ]
                for (i, line) in lines.enumerated() {
                    LinklessPDFBuilder.drawText(line, x: 72, y: 740 - CGFloat(i) * 26, in: ctx)
                }
            },
            // Page 1: Figures, Tables, Equations
            .init { ctx, _, _, _ in
                LinklessPDFBuilder.drawText(LinklessPDFBuilder.bodyLine, x: 72, y: 750, in: ctx)
                LinklessPDFBuilder.drawFigure(caption: "Figure 4: Accuracy over training steps.", x: 150, y: 580, in: ctx)
                LinklessPDFBuilder.drawText(LinklessPDFBuilder.bodyLine, x: 72, y: 540, in: ctx)
                LinklessPDFBuilder.drawTable(caption: "Table 2: Benchmark scores across models.", x: 140, y: 490, in: ctx)
                LinklessPDFBuilder.drawText(LinklessPDFBuilder.bodyLine, x: 72, y: 400, in: ctx)
                LinklessPDFBuilder.drawTable(caption: "Table II: Roman numeral ablation table.", x: 140, y: 360, in: ctx)
                LinklessPDFBuilder.drawText(LinklessPDFBuilder.bodyLine, x: 72, y: 270, in: ctx)
                LinklessPDFBuilder.drawEquation("L = x + y + z", tag: "(3)", y: 230, in: ctx)
                LinklessPDFBuilder.drawEquation("M = a * b + c", tag: "(4)", y: 185, in: ctx)
                LinklessPDFBuilder.drawText(LinklessPDFBuilder.bodyLine, x: 72, y: 140, in: ctx)
                LinklessPDFBuilder.drawFigure(caption: "Supplementary Fig. 1: Additional ablation.", x: 150, y: 90, in: ctx)
            },
            // Page 2: References
            .init { ctx, _, _, _ in
                LinklessPDFBuilder.drawText("References", x: 72, y: 740, size: 13, bold: true, in: ctx)
                for n in 1...12 {
                    let y = 710 - CGFloat(n - 1) * 24
                    LinklessPDFBuilder.drawText("[\(n)] A. Author. Reference paper number \(n) on systems, 202\(n % 5).", x: 72, y: y, in: ctx)
                }
            },
            // Page 3: Appendix A
            .init { ctx, _, _, _ in
                LinklessPDFBuilder.drawText("Appendix A", x: 72, y: 740, size: 13, bold: true, in: ctx)
                LinklessPDFBuilder.drawFigure(caption: "Figure A.1: Appendix overview diagram.", x: 150, y: 580, in: ctx)
                LinklessPDFBuilder.drawTable(caption: "Table A.1: Appendix hyperparameters.", x: 140, y: 490, in: ctx)
            }
        ])

        let stage = try await LinklessStage.open(pdfData: pdf)
        defer { stage.cleanup() }

        let figVariants = ["Fig. 4", "Figure 4", "Fig.4", "FIG. 4", "Figs. 4", "Fig. 4a", "Fig. 4(a)", "图 4", "圖 4", "図 4"]
        for variant in figVariants {
            stage.clearHover()
            let card = try #require(try await stage.hover(variant, onPage: 0), "Expected preview for '\(variant)'")
            #expect(card.reading.isByNumber, "\(variant)")
            #expect(card.reading.target.kind == .figure, "\(variant)")
            #expect(card.reading.target.number == "4", "\(variant)")
            #expect(card.reading.pageIndex == 1, "\(variant)")
        }

        // Supplementary alias: Fig. S1 -> Supplementary Fig. 1 (canonical number "1" for ReferenceRegion)
        stage.clearHover()
        let suppCard = try #require(try await stage.hover("Fig. S1", onPage: 0))
        #expect(suppCard.reading.target.kind == .figure)
        #expect(suppCard.reading.target.number == "1")
        #expect(suppCard.reading.pageIndex == 1)

        // Appendix prefixed figure from main body: Figure A.1
        stage.clearHover()
        let appFigCard = try #require(try await stage.hover("Figure A.1", onPage: 0))
        #expect(appFigCard.reading.target.kind == .figure)
        #expect(appFigCard.reading.target.number == "A.1")
        #expect(appFigCard.reading.pageIndex == 3)

        // Tables
        for variant in ["Table 2", "Tab. 2", "表 2", "表2"] {
            stage.clearHover()
            let card = try #require(try await stage.hover(variant, onPage: 0), "Expected preview for '\(variant)'")
            #expect(card.reading.target.kind == .table)
            #expect(card.reading.target.number == "2")
            #expect(card.reading.pageIndex == 1)
        }
        stage.clearHover()
        let romanTable = try #require(try await stage.hover("Table II", onPage: 0))
        #expect(romanTable.reading.target.kind == .table && romanTable.reading.target.number == "II")
        stage.clearHover()
        let appTable = try #require(try await stage.hover("Table A.1", onPage: 0))
        #expect(appTable.reading.target.kind == .table && appTable.reading.pageIndex == 3)

        // Equations
        for variant in ["Eq. (3)", "Eq.(3)", "Eq. 3", "Eqn. (3)", "Equation (3)", "Equation 3", "Formula (3)", "式 (3)", "公式 (3)", "方程 (3)"] {
            stage.clearHover()
            let card = try #require(try await stage.hover(variant, onPage: 0), "Expected preview for '\(variant)'")
            #expect(card.reading.target.kind == .equation, "\(variant)")
            #expect(card.reading.target.number == "3", "\(variant)")
            #expect(card.reading.pageIndex == 1, "\(variant)")
        }

        // Eqs. (3) and (4) emit separate targets for (3) and (4)
        stage.clearHover()
        let eq4Card = try #require(try await stage.hover("(4)", onPage: 0))
        #expect(eq4Card.reading.target.kind == .equation && eq4Card.reading.target.number == "4")

        // Single citation [12]
        stage.clearHover()
        let cite12 = try #require(try await stage.hover("[12]", onPage: 0))
        #expect(cite12.reading.target.kind == .citation && cite12.reading.target.number == "12")
        #expect(cite12.reading.text.contains("paper number 12"))
    }

    // MARK: Range Expansion & Multi-Ref Stepping (Acceptance #2, #7)

    @Test func rangeExpansionExpandsClustersAndDropsMissingEntries() async throws {
        let pdf = LinklessPDFBuilder.build(pages: [
            .init { ctx, _, _, _ in
                LinklessPDFBuilder.drawText("Grouped work [3, 7–9] and range [7–9] and sparse [3, 99, 7] and missing [99].", x: 72, y: 720, in: ctx)
                LinklessPDFBuilder.drawText("Also equation range Eqs. (3)–(5) in the derivation.", x: 72, y: 690, in: ctx)
            },
            .init { ctx, _, _, _ in
                LinklessPDFBuilder.drawText(LinklessPDFBuilder.bodyLine, x: 72, y: 740, in: ctx)
                LinklessPDFBuilder.drawEquation("a = 1", tag: "(3)", y: 680, in: ctx)
                LinklessPDFBuilder.drawEquation("b = 2", tag: "(4)", y: 640, in: ctx)
                LinklessPDFBuilder.drawEquation("c = 3", tag: "(5)", y: 600, in: ctx)
                LinklessPDFBuilder.drawText(LinklessPDFBuilder.bodyLine, x: 72, y: 540, in: ctx)
            },
            .init { ctx, _, _, _ in
                LinklessPDFBuilder.drawText("References", x: 72, y: 740, size: 13, bold: true, in: ctx)
                for n in [1, 2, 3, 7, 8, 9] {
                    let y = 710 - CGFloat(n) * 26
                    LinklessPDFBuilder.drawText("[\(n)] Author \(n). Entry number \(n) in the bibliography, 2020.", x: 72, y: y, in: ctx)
                }
            }
        ])

        let stage = try await LinklessStage.open(pdfData: pdf)
        defer { stage.cleanup() }

        // visibleTargets(in:) should expand [3, 7–9] -> 3,7,8,9; [7–9] -> 7,8,9; [3, 99, 7] -> 3,7; Eqs. (3)–(5) -> 3,4,5 (skipping [99])
        let targets = stage.finder.visibleTargets(in: stage.reader.view.bounds).map(\.target)
        let citations = targets.filter { $0.kind == .citation }.compactMap(\.number)
        #expect(citations == ["3", "7", "8", "9", "7", "8", "9", "3", "7"])
        let equations = targets.filter { $0.kind == .equation }.compactMap(\.number)
        #expect(equations == ["3", "4", "5"])

        // Each stepped target in [7–9] has a distinct spot so ⌘R advances sequentially
        let rangeSpots = targets.dropFirst(4).prefix(3).map(\.spot)
        #expect(Set(rangeSpots).count == 3)

        // Missing [99] alone produces no preview
        stage.clearHover()
        #expect(try await stage.hover("[99]", onPage: 0) == nil)
    }

    // MARK: Ambiguity & Missing Suppression (Conservative Precision)

    @Test func ambiguousAndMissingTargetsAreSuppressed() async throws {
        let pdf = LinklessPDFBuilder.build(pages: [
            .init { ctx, _, _, _ in
                LinklessPDFBuilder.drawText("Ambiguous Fig. 4, missing Fig. 99, missing Eq. (88), ambiguous [4], missing [77].", x: 72, y: 720, in: ctx)
            },
            .init { ctx, _, _, _ in
                LinklessPDFBuilder.drawFigure(caption: "Figure 4: First candidate figure four.", x: 150, y: 580, in: ctx)
                LinklessPDFBuilder.drawText(LinklessPDFBuilder.bodyLine, x: 72, y: 500, in: ctx)
                LinklessPDFBuilder.drawFigure(caption: "Figure 4: Second candidate figure four in main body.", x: 150, y: 340, in: ctx)
            },
            .init { ctx, _, _, _ in
                LinklessPDFBuilder.drawText("References", x: 72, y: 740, size: 13, bold: true, in: ctx)
                LinklessPDFBuilder.drawText("[4] First reference four, 2019.", x: 72, y: 700, in: ctx)
                LinklessPDFBuilder.drawText("[4] Duplicate reference four, 2020.", x: 72, y: 670, in: ctx)
            }
        ])

        let stage = try await LinklessStage.open(pdfData: pdf)
        defer { stage.cleanup() }

        for mention in ["Fig. 4", "Fig. 99", "Eq. (88)", "[4]", "[77]"] {
            stage.clearHover()
            #expect(try await stage.hover(mention, onPage: 0) == nil, "Expected suppression for '\(mention)'")
        }
        #expect(stage.finder.visibleTargets(in: stage.reader.view.bounds).isEmpty)
    }

    // MARK: Appendix Isolation & Scope Partitioning (Acceptance #3)

    @Test func appendixRenumberedFiguresDoNotCrossWireWithMainBody() async throws {
        let pdf = LinklessPDFBuilder.build(pages: [
            // Page 0: Main body citing Figure 1 and Figure 2
            .init { ctx, _, _, _ in
                LinklessPDFBuilder.drawText("Main body discusses Fig. 1 and Fig. 2.", x: 72, y: 720, in: ctx)
                LinklessPDFBuilder.drawFigure(caption: "Figure 1: Main body figure one.", x: 150, y: 540, in: ctx)
                LinklessPDFBuilder.drawFigure(caption: "Figure 2: Main body figure two.", x: 150, y: 320, in: ctx)
            },
            // Page 1: Conclusion + References + Appendix A on the SAME page (tests (pageIndex, y) granularity)
            .init { ctx, _, _, _ in
                LinklessPDFBuilder.drawText("5 Conclusion", x: 72, y: 740, size: 12, bold: true, in: ctx)
                LinklessPDFBuilder.drawText("Wrap up mentions Fig. 1 and [1].", x: 72, y: 716, in: ctx)
                LinklessPDFBuilder.drawText("References", x: 72, y: 680, size: 12, bold: true, in: ctx)
                LinklessPDFBuilder.drawText("[1] Main cited paper on Figure 1 and Table 2, 2021.", x: 72, y: 656, in: ctx)
                LinklessPDFBuilder.drawText("Appendix A", x: 72, y: 610, size: 12, bold: true, in: ctx)
                LinklessPDFBuilder.drawFigure(caption: "Figure 1: Appendix A renumbered figure one.", x: 150, y: 440, in: ctx)
            },
            // Page 2: Subsection A.1 Setup + Appendix B
            .init { ctx, _, _, _ in
                LinklessPDFBuilder.drawText("A.1 Setup", x: 72, y: 740, size: 11, bold: true, in: ctx)
                LinklessPDFBuilder.drawText("Inside A.1 see Fig. 1 and plain Fig. 2.", x: 72, y: 712, in: ctx)
                LinklessPDFBuilder.drawText("Appendix B", x: 72, y: 640, size: 12, bold: true, in: ctx)
                LinklessPDFBuilder.drawText("In Appendix B plain Fig. 2 must not fall back to main body.", x: 72, y: 612, in: ctx)
            }
        ])

        let stage = try await LinklessStage.open(pdfData: pdf)
        defer { stage.cleanup() }

        // Main body Fig. 1 -> page 0 (not ambiguous with Appendix A Figure 1)
        let mainFig1 = try #require(try await stage.hover("Fig. 1", onPage: 0))
        #expect(mainFig1.reading.pageIndex == 0)

        // Main body Fig. 2 -> page 0
        stage.clearHover()
        let mainFig2 = try #require(try await stage.hover("Fig. 2", onPage: 0))
        #expect(mainFig2.reading.pageIndex == 0)

        // Page 1: Conclusion Fig. 1 -> page 0, [1] -> page 1; References [1] / Figure 1 suppressed
        stage.reader.jump("2")
        stage.clearHover()
        let conclusionFig1 = try #require(try await stage.hover("Fig. 1", onPage: 1, occurrence: 0))
        #expect(conclusionFig1.reading.pageIndex == 0)
        stage.clearHover()
        #expect(try await stage.hover("Figure 1", onPage: 1, occurrence: 0) == nil) // inside References title

        // Page 2: Subsection A.1 inherits Appendix A scope -> Fig. 1 goes to page 1 (Appendix A Figure 1)!
        stage.reader.jump("3")
        stage.clearHover()
        let appSubFig1 = try #require(try await stage.hover("Fig. 1", onPage: 2))
        #expect(appSubFig1.reading.pageIndex == 1)

        // Page 2: Plain Fig. 2 in A.1 and Appendix B MUST NOT fall back to Main Body Figure 2!
        stage.clearHover()
        #expect(try await stage.hover("Fig. 2", onPage: 2, occurrence: 0) == nil)
        stage.clearHover()
        #expect(try await stage.hover("Fig. 2", onPage: 2, occurrence: 1) == nil)
    }

    // MARK: False-Positive Suppression Guards (Acceptance #4)

    @Test func falsePositivesAreSuppressedAcrossYearsMathCaptionsAndBibliography() async throws {
        let pdf = LinklessPDFBuilder.build(pages: [
            // Page 0: Body text with years, math brackets, bare equation numbers, plain list, prose caption line, real caption line
            .init { ctx, _, _, _ in
                let lines = [
                    "Published in (2021) and [2021]; interval [0, 1] and huge [1–100] and reversed [9–7].",
                    "Math expressions A = [1, 2], x ∈ [1, 2], x[1], A[1, 2], and [1, 2]^T should stay silent.",
                    "1. First plain numbered step in body text.",
                    "2. Second plain numbered step in body text.",
                    "3. Third plain numbered step in body text.",
                    "Figure 4 shows a running prose sentence without a caption delimiter.",
                    "Table 2 lists another running prose sentence without a caption delimiter."
                ]
                for (i, line) in lines.enumerated() {
                    LinklessPDFBuilder.drawText(line, x: 72, y: 740 - CGFloat(i) * 24, in: ctx)
                }
                LinklessPDFBuilder.drawEquation("y = f(x) + [1, 2]", tag: "(3)", y: 520, in: ctx)
                LinklessPDFBuilder.drawFigure(caption: "Figure 4: The real figure four caption.", x: 150, y: 340, in: ctx)
                LinklessPDFBuilder.drawText("Body check: Fig. 4 and [1] should resolve.", x: 72, y: 300, in: ctx)
            },
            // Page 1: Bibliography with wrapped year/number lines and cited titles naming Figure 4 / Table 2 / Eq. (3)
            .init { ctx, _, _, _ in
                LinklessPDFBuilder.drawText("References", x: 72, y: 740, size: 13, bold: true, in: ctx)
                LinklessPDFBuilder.drawText("[1] A. Researcher. Understanding Figure 4 and Table 2 via Eq. (3).", x: 72, y: 700, in: ctx)
                LinklessPDFBuilder.drawText("12 In Proceedings of Workshop, 2019.", x: 92, y: 686, in: ctx)
                LinklessPDFBuilder.drawText("2019 IEEE Conference on Something.", x: 92, y: 672, in: ctx)
                LinklessPDFBuilder.drawText("[2] B. Researcher. Another paper, [2021].", x: 72, y: 644, in: ctx)
            }
        ])

        let stage = try await LinklessStage.open(pdfData: pdf)
        defer { stage.cleanup() }

        // False positives on page 0 (note: "Table 2 lists..." is NOT a caption, and "Figure 4:" is the caption self-line)
        for trap in ["(2021)", "[2021]", "[0, 1]", "[1–100]", "[9–7]", "[1, 2]", "x[1]", "(3)", "Table 2", "Figure 4:"] {
            stage.clearHover()
            #expect(try await stage.hover(trap, onPage: 0) == nil, "False positive triggered for '\(trap)'")
        }

        // Only the real body mentions ("Figure 4" in prose, "Fig. 4", and "[1]") should appear in visibleTargets on page 0!
        let page0Targets = stage.finder.visibleTargets(in: stage.reader.view.bounds).map(\.target)
        #expect(page0Targets.count == 3)
        #expect(page0Targets.map(\.kind) == [.figure, .figure, .citation])
        #expect(page0Targets.map(\.number) == ["4", "4", "1"])

        // Prose line "Figure 4 shows..." must not make Figure 4 ambiguous; both prose "Figure 4" and "Fig. 4" find the real caption
        stage.clearHover()
        let proseFig = try #require(try await stage.hover("Figure 4", onPage: 0, occurrence: 0))
        #expect(proseFig.reading.pageIndex == 0)
        stage.clearHover()
        let realFig = try #require(try await stage.hover("Fig. 4", onPage: 0))
        #expect(realFig.reading.pageIndex == 0)

        // Wrapped "12 In Proceedings..." must not create a false [12] entry; page 1 (References) has zero targets
        stage.reader.jump("2")
        #expect(stage.finder.visibleTargets(in: stage.reader.view.bounds).isEmpty)
        for trap in ["[1]", "Figure 4", "Table 2", "Eq. (3)", "[2021]"] {
            stage.clearHover()
            #expect(try await stage.hover(trap, onPage: 1) == nil, "False positive in References for '\(trap)'")
        }
    }

    // MARK: Link-Priority Preservation & 2-Column Reading Order (Acceptance #5, #7)

    @Test func linkAnnotationsBeatLinklessAndReadingOrderIsColumnAware() async throws {
        let pdf = LinklessPDFBuilder.build(pages: [
            // Page 0: Two columns with a linked "Figure 1", a section link "section.3", and linkless mentions
            .init { ctx, pageIndex, links, _ in
                // Left column
                LinklessPDFBuilder.drawText(LinklessPDFBuilder.leftColLine, x: 54, y: 740, in: ctx)
                LinklessPDFBuilder.drawText("Left top has ", x: 54, y: 710, in: ctx)
                LinklessPDFBuilder.drawText("Figure 1", x: 120, y: 710, in: ctx)
                ctx.setDestination("figure.caption.1" as CFString, for: CGRect(x: 119, y: 707, width: 44, height: 13))
                links.append(.init(text: "Figure 1", name: "figure.caption.1", pageIndex: pageIndex, x: 120, y: 710, width: 44))

                LinklessPDFBuilder.drawText("Left middle cites [1] and section ", x: 54, y: 680, in: ctx)
                LinklessPDFBuilder.drawText("3", x: 220, y: 680, in: ctx)
                ctx.setDestination("section.3" as CFString, for: CGRect(x: 219, y: 677, width: 16, height: 13))
                links.append(.init(text: "3", name: "section.3", pageIndex: pageIndex, x: 220, y: 680, width: 16))

                LinklessPDFBuilder.drawText("Left bottom sees Table 2 in detail.", x: 54, y: 650, in: ctx)
                LinklessPDFBuilder.drawText(LinklessPDFBuilder.leftColLine, x: 54, y: 620, in: ctx)
                LinklessPDFBuilder.drawText(LinklessPDFBuilder.leftColLine, x: 54, y: 590, in: ctx)

                // Right column (higher y than left bottom, must still come AFTER all left-column mentions)
                LinklessPDFBuilder.drawText(LinklessPDFBuilder.rightColLine, x: 324, y: 740, in: ctx)
                LinklessPDFBuilder.drawText("Right top references Eq. (3).", x: 324, y: 710, in: ctx)
                LinklessPDFBuilder.drawText("Right bottom cites [2].", x: 324, y: 680, in: ctx)
                LinklessPDFBuilder.drawText(LinklessPDFBuilder.rightColLine, x: 324, y: 650, in: ctx)
                LinklessPDFBuilder.drawText(LinklessPDFBuilder.rightColLine, x: 324, y: 620, in: ctx)
            },
            // Page 1: Targets
            .init { ctx, _, _, _ in
                LinklessPDFBuilder.drawFigure(caption: "Figure 1: Linked target figure one.", x: 150, y: 580, in: ctx)
                ctx.addDestination("figure.caption.1" as CFString, at: CGPoint(x: 72, y: 710))
                LinklessPDFBuilder.drawTable(caption: "Table 2: Linkless table two.", x: 140, y: 470, in: ctx)
                LinklessPDFBuilder.drawEquation("z = x + y", tag: "(3)", y: 340, in: ctx)
                LinklessPDFBuilder.drawText("3 Section Heading", x: 72, y: 240, size: 13, bold: true, in: ctx)
                ctx.addDestination("section.3" as CFString, at: CGPoint(x: 72, y: 256))
            },
            // Page 2: References
            .init { ctx, _, _, _ in
                LinklessPDFBuilder.drawText("References", x: 72, y: 740, size: 13, bold: true, in: ctx)
                LinklessPDFBuilder.drawText("[1] First citation entry, 2020.", x: 72, y: 700, in: ctx)
                LinklessPDFBuilder.drawText("[2] Second citation entry, 2021.", x: 72, y: 670, in: ctx)
            }
        ])

        let stage = try await LinklessStage.open(pdfData: pdf)
        defer { stage.cleanup() }

        // 1. Linked Figure 1 wins over linkless (isByNumber == false)
        let linkedCard = try #require(try await stage.hover("Figure 1", onPage: 0))
        #expect(!linkedCard.reading.isByNumber)

        // 2. Section link annotation blocks linkless fallback
        stage.clearHover()
        let sectionCard = try await stage.hover("3", onPage: 0, occurrence: 0)
        #expect(sectionCard == nil)

        // 3. Reading order across 2 columns: Left column top-to-bottom (Figure 1, [1], Table 2), then Right column (Eq. 3, [2])
        let visible = stage.finder.visibleTargets(in: stage.reader.view.bounds).map(\.target)
        #expect(visible.map(\.kind) == [.figure, .citation, .table, .equation, .citation])
        #expect(visible.map(\.number) == ["1", "1", "2", "3", "2"])
        #expect(visible.map(\.isByNumber) == [false, true, true, true, true])
    }

    // MARK: Mixed Header Heights Placement

    @Test func mixedLinkedAndLinklessPinnedCardsDoNotOverlapHeaders() {
        let bounds = CGRect(x: 0, y: 0, width: 420, height: 500)
        let homes = [
            CGRect(x: 40, y: 260, width: 380, height: 220),
            CGRect(x: 40, y: 120, width: 380, height: 220)
        ]
        let headers: [CGFloat] = [54, 32]
        let placed = ReferencePlacement.arranged(homes, headers: headers, in: bounds).map(\.frame)
        let firstHeader = CGRect(x: placed[0].minX, y: placed[0].maxY - 54, width: placed[0].width, height: 54)
        #expect(!firstHeader.intersects(placed[1]), "54pt linkless header covered by second card: \(placed)")
        #expect(placed.allSatisfy { bounds.insetBy(dx: 7, dy: 7).contains($0) })
    }

    // MARK: 300-Page Non-Blocking Background Indexing, Cancellation & OCR Sync (Acceptance #6)

    @Test func threeHundredPageBookOpensWithoutBlockingAndCancelsOnSwitch() async throws {
        var pages: [LinklessPDFBuilder.PageSpec] = []
        pages.reserveCapacity(300)
        for idx in 0..<300 {
            pages.append(.init { ctx, _, _, _ in
                if idx == 0 {
                    LinklessPDFBuilder.drawText("Opening page refers to Fig. 1 and [1].", x: 72, y: 720, in: ctx)
                } else if idx == 298 {
                    LinklessPDFBuilder.drawFigure(caption: "Figure 1: Deep appendix-free figure at end.", x: 150, y: 580, in: ctx)
                } else if idx == 299 {
                    LinklessPDFBuilder.drawText("References", x: 72, y: 740, size: 13, bold: true, in: ctx)
                    LinklessPDFBuilder.drawText("[1] Last page reference entry, 2022.", x: 72, y: 700, in: ctx)
                } else {
                    LinklessPDFBuilder.drawText("Chapter page \(idx + 1): \(LinklessPDFBuilder.bodyLine)", x: 72, y: 720, in: ctx)
                }
            })
        }
        let pdf300 = LinklessPDFBuilder.build(pages: pages)

        // Open WITHOUT immediateIndex so default 600ms delay & background indexing are exercised
        let stage = try await LinklessStage.open(pdfData: pdf300, immediateIndex: false)
        defer { stage.cleanup() }

        #expect(stage.finder.indexStartDelay >= .milliseconds(500))
        #expect(!stage.finder.isIndexReady, "Opening 300-page PDF must not synchronously index")

        // Switch immediately to a second small document to test cancellation of pending/running 300-page index
        let pdfSmall = LinklessPDFBuilder.build(pages: [
            .init { ctx, _, _, _ in
                LinklessPDFBuilder.drawText("Second doc cites Fig. 1.", x: 72, y: 720, in: ctx)
                LinklessPDFBuilder.drawFigure(caption: "Figure 1: Second doc figure one.", x: 150, y: 540, in: ctx)
            }
        ])
        let url2 = FileManager.default.temporaryDirectory.appendingPathComponent("linkless-doc2-\(UUID().uuidString).pdf")
        try pdfSmall.write(to: url2)
        defer { try? FileManager.default.removeItem(at: url2) }

        stage.finder.indexStartDelay = .zero
        try stage.reader.open(url2)
        await stage.finder.waitUntilIndexed()
        #expect(stage.finder.isIndexReady)

        let card = try #require(try await stage.hover("Fig. 1", onPage: 0))
        #expect(card.reading.pageIndex == 0)
        #expect(card.reading.text.contains("Second doc figure one"))
    }

    @Test func threeHundredPageBookCompletesBackgroundIndexAndResolvesTargets() async throws {
        var pages: [LinklessPDFBuilder.PageSpec] = []
        pages.reserveCapacity(300)
        for idx in 0..<300 {
            pages.append(.init { ctx, _, _, _ in
                if idx == 0 {
                    LinklessPDFBuilder.drawText("Opening page refers to Fig. 1 and [1].", x: 72, y: 720, in: ctx)
                } else if idx == 298 {
                    LinklessPDFBuilder.drawFigure(caption: "Figure 1: Target figure near end of 300 pages.", x: 150, y: 580, in: ctx)
                } else if idx == 299 {
                    LinklessPDFBuilder.drawText("References", x: 72, y: 740, size: 13, bold: true, in: ctx)
                    LinklessPDFBuilder.drawText("[1] Target bibliography entry at page 300, 2023.", x: 72, y: 700, in: ctx)
                } else {
                    LinklessPDFBuilder.drawText("Book page \(idx + 1): \(LinklessPDFBuilder.bodyLine)", x: 72, y: 720, in: ctx)
                }
            })
        }
        let pdf300 = LinklessPDFBuilder.build(pages: pages)
        let stage = try await LinklessStage.open(pdfData: pdf300, immediateIndex: true)
        defer { stage.cleanup() }

        #expect(stage.finder.isIndexReady)
        let figCard = try #require(try await stage.hover("Fig. 1", onPage: 0))
        #expect(figCard.reading.pageIndex == 298)
        stage.clearHover()
        let citeCard = try #require(try await stage.hover("[1]", onPage: 0))
        #expect(citeCard.reading.pageIndex == 299)
    }

    @Test func scannedPageTextArrivalUpdatesIndex() async throws {
        // Start with a blank PDF page at page 1, then simulate OCR arriving on page 1 via reader.textArrived(on:at:)
        let pdf = LinklessPDFBuilder.build(pages: [
            .init { ctx, _, _, _ in
                LinklessPDFBuilder.drawText("See Fig. 7 on the scanned page.", x: 72, y: 720, in: ctx)
            },
            .init { _, _, _, _ in
                // Blank page initially
            }
        ])
        let stage = try await LinklessStage.open(pdfData: pdf)
        defer { stage.cleanup() }

        #expect(try await stage.hover("Fig. 7", onPage: 0) == nil)

        // Replace page 1 in-memory via a recognized-text PDFPage and trigger textArrived(on:at:)
        let scannedData = LinklessPDFBuilder.build(pages: [
            .init { ctx, _, _, _ in
                LinklessPDFBuilder.drawFigure(caption: "Figure 7: OCR recovered caption.", x: 150, y: 580, in: ctx)
            }
        ])
        let scannedDoc = try #require(PDFDocument(data: scannedData))
        let ocrPage = try #require(scannedDoc.page(at: 0))
        let doc = try #require(stage.reader.view.document)
        doc.removePage(at: 1)
        doc.insert(ocrPage, at: 1)
        stage.reader.textArrived(on: ocrPage, at: 1)

        let card = try #require(try await stage.hover("Fig. 7", onPage: 0))
        #expect(card.reading.pageIndex == 1)
    }

    // MARK: Gate 2 Regression Tests (F1 & F2)

    @Test func fullWidthMentionAboveTwoColumnBodyEmitsOnce() async throws {
        let pdf = LinklessPDFBuilder.build(pages: [
            // Page 0: Full-width line centered near gutter midpoint above 2-column body text
            .init { ctx, _, _, _ in
                LinklessPDFBuilder.drawText(
                    "This full-width summary discusses Fig. 1 and [1] across both columns of the paper.",
                    x: 54,
                    y: 745,
                    in: ctx
                )
                for row in 0..<4 {
                    let y = 700 - CGFloat(row) * 24
                    LinklessPDFBuilder.drawText(LinklessPDFBuilder.leftColLine, x: 54, y: y, in: ctx)
                    LinklessPDFBuilder.drawText(LinklessPDFBuilder.rightColLine, x: 324, y: y, in: ctx)
                }
                LinklessPDFBuilder.drawText("Left column mentions Table 2.", x: 54, y: 600, in: ctx)
                LinklessPDFBuilder.drawText("Right column mentions Eq. (3).", x: 324, y: 600, in: ctx)
            },
            // Page 1: Targets
            .init { ctx, _, _, _ in
                LinklessPDFBuilder.drawFigure(caption: "Figure 1: Main figure one.", x: 150, y: 580, in: ctx)
                LinklessPDFBuilder.drawTable(caption: "Table 2: Main table two.", x: 140, y: 480, in: ctx)
                LinklessPDFBuilder.drawEquation("y = x + 1", tag: "(3)", y: 360, in: ctx)
            },
            // Page 2: References
            .init { ctx, _, _, _ in
                LinklessPDFBuilder.drawText("References", x: 72, y: 740, size: 13, bold: true, in: ctx)
                LinklessPDFBuilder.drawText("[1] Full-width reference entry, 2022.", x: 72, y: 700, in: ctx)
            }
        ])

        let stage = try await LinklessStage.open(pdfData: pdf)
        defer { stage.cleanup() }

        let page0 = try #require(stage.reader.view.document?.page(at: 0))
        let parsed = ReferenceMentionParser.parse(page: page0, pageIndex: 0)
        #expect(parsed.filter { $0.kind == .figure && $0.numbers == ["1"] }.count == 1)
        #expect(parsed.filter { $0.kind == .citation && $0.numbers == ["1"] }.count == 1)

        let visible = stage.finder.visibleTargets(in: stage.reader.view.bounds).map(\.target)
        #expect(visible.filter { $0.kind == .figure && $0.number == "1" }.count == 1)
        #expect(visible.filter { $0.kind == .citation && $0.number == "1" }.count == 1)
        #expect(visible.map(\.kind) == [.figure, .citation, .table, .equation])
    }

    @Test func explicitPreReferencesAppendixPreservesScopeIsolation() async throws {
        let pdf = LinklessPDFBuilder.build(pages: [
            // Page 0: Main body
            .init { ctx, _, _, _ in
                LinklessPDFBuilder.drawText("Main body refers to Fig. 1 and Fig. 2.", x: 72, y: 720, in: ctx)
                LinklessPDFBuilder.drawFigure(caption: "Figure 1: Main body figure one.", x: 150, y: 540, in: ctx)
                LinklessPDFBuilder.drawFigure(caption: "Figure 2: Main body figure two.", x: 150, y: 320, in: ctx)
            },
            // Page 1: Explicit Appendix A placed BEFORE References
            .init { ctx, _, _, _ in
                LinklessPDFBuilder.drawText("Appendix A", x: 72, y: 740, size: 13, bold: true, in: ctx)
                LinklessPDFBuilder.drawText("Appendix A refers to Fig. 1 and plain Fig. 2.", x: 72, y: 710, in: ctx)
                LinklessPDFBuilder.drawFigure(caption: "Figure 1: Appendix A renumbered figure one.", x: 150, y: 520, in: ctx)
            },
            // Page 2: References at the end
            .init { ctx, _, _, _ in
                LinklessPDFBuilder.drawText("References", x: 72, y: 740, size: 13, bold: true, in: ctx)
                LinklessPDFBuilder.drawText("[1] Reference after appendix, 2023.", x: 72, y: 700, in: ctx)
            }
        ])

        let stage = try await LinklessStage.open(pdfData: pdf)
        defer { stage.cleanup() }

        let mainFig1 = try #require(try await stage.hover("Fig. 1", onPage: 0))
        #expect(mainFig1.reading.pageIndex == 0)

        stage.reader.jump("2")
        stage.clearHover()
        let appFig1 = try #require(try await stage.hover("Fig. 1", onPage: 1))
        #expect(appFig1.reading.pageIndex == 1)

        stage.clearHover()
        #expect(try await stage.hover("Fig. 2", onPage: 1) == nil)
    }

    @Test func letteredMainBodySectionStaysMainBodyWithoutExplicitReferencesHeading() async throws {
        // Case 1: Headingless [1] bibliography preceded by lettered main-body section "A  Overview"
        // and followed by post-bibliography lettered appendix "B  Additional Results".
        let headinglessBibPDF = LinklessPDFBuilder.build(pages: [
            .init { ctx, _, _, _ in
                LinklessPDFBuilder.drawText("1. Introduction", x: 72, y: 740, size: 12, bold: true, in: ctx)
                LinklessPDFBuilder.drawText("Introduction cites Fig. 2 and [1].", x: 72, y: 712, in: ctx)
                LinklessPDFBuilder.drawFigure(caption: "Figure 1: Main body figure one.", x: 150, y: 520, in: ctx)
            },
            .init { ctx, _, _, _ in
                LinklessPDFBuilder.drawText("A  Overview", x: 72, y: 740, size: 12, bold: true, in: ctx)
                LinklessPDFBuilder.drawText("Main body section A discusses Fig. 1 and Fig. 2.", x: 72, y: 712, in: ctx)
                LinklessPDFBuilder.drawFigure(caption: "Figure 2: Main body figure two.", x: 150, y: 520, in: ctx)
            },
            .init { ctx, _, _, _ in
                LinklessPDFBuilder.drawText("[1] First headingless bibliography entry, 2020.", x: 72, y: 740, in: ctx)
                LinklessPDFBuilder.drawText("[2] Second headingless bibliography entry, 2021.", x: 72, y: 716, in: ctx)
                LinklessPDFBuilder.drawText("[3] Third headingless bibliography entry, 2022.", x: 72, y: 692, in: ctx)
                LinklessPDFBuilder.drawText("B  Additional Results", x: 72, y: 640, size: 12, bold: true, in: ctx)
                LinklessPDFBuilder.drawText("In Appendix B see Fig. 1 and plain Fig. 2.", x: 72, y: 612, in: ctx)
                LinklessPDFBuilder.drawFigure(caption: "Figure 1: Appendix B figure one.", x: 150, y: 420, in: ctx)
            }
        ])

        let stage1 = try await LinklessStage.open(pdfData: headinglessBibPDF)
        defer { stage1.cleanup() }

        // Main body can resolve Figure 2 defined under "A  Overview", and "A  Overview" resolves Figure 1 from page 0.
        let mainFig2 = try #require(try await stage1.hover("Fig. 2", onPage: 0))
        #expect(mainFig2.reading.pageIndex == 1)
        stage1.clearHover()
        let cite1 = try #require(try await stage1.hover("[1]", onPage: 0))
        #expect(cite1.reading.pageIndex == 2)

        stage1.reader.jump("2")
        stage1.clearHover()
        let secAFig1 = try #require(try await stage1.hover("Fig. 1", onPage: 1))
        #expect(secAFig1.reading.pageIndex == 0)

        // Post-headingless-bibliography "B  Additional Results" IS an appendix scope.
        stage1.reader.jump("3")
        stage1.clearHover()
        let appBFig1 = try #require(try await stage1.hover("Fig. 1", onPage: 2))
        #expect(appBFig1.reading.pageIndex == 2)
        stage1.clearHover()
        #expect(try await stage1.hover("Fig. 2", onPage: 2) == nil)

        // Case 2: Bibliography-free document with lettered main-body section "A  Overview"
        let bibFreePDF = LinklessPDFBuilder.build(pages: [
            .init { ctx, _, _, _ in
                LinklessPDFBuilder.drawText("Main body checks Fig. 2.", x: 72, y: 720, in: ctx)
                LinklessPDFBuilder.drawFigure(caption: "Figure 1: Only main-body figure one.", x: 150, y: 520, in: ctx)
            },
            .init { ctx, _, _, _ in
                LinklessPDFBuilder.drawText("A  Overview", x: 72, y: 740, size: 12, bold: true, in: ctx)
                LinklessPDFBuilder.drawText("Section A checks Fig. 1.", x: 72, y: 712, in: ctx)
                LinklessPDFBuilder.drawFigure(caption: "Figure 2: Only main-body figure two.", x: 150, y: 520, in: ctx)
            }
        ])

        let stage2 = try await LinklessStage.open(pdfData: bibFreePDF)
        defer { stage2.cleanup() }

        let bibFreeFig2 = try #require(try await stage2.hover("Fig. 2", onPage: 0))
        #expect(bibFreeFig2.reading.pageIndex == 1)
        stage2.reader.jump("2")
        stage2.clearHover()
        let bibFreeFig1 = try #require(try await stage2.hover("Fig. 1", onPage: 1))
        #expect(bibFreeFig1.reading.pageIndex == 0)
    }

    // MARK: Gate 2 Challenge Regression Tests

    @Test func wrappedBibliographyLinesStartingWithInitialOrArticleDoNotTruncateReferences() async throws {
        let pdf = LinklessPDFBuilder.build(pages: [
            .init { ctx, _, _, _ in
                LinklessPDFBuilder.drawText("Body cites [1], [2], and [3].", x: 72, y: 720, in: ctx)
            },
            .init { ctx, _, _, _ in
                LinklessPDFBuilder.drawText("References", x: 72, y: 740, size: 13, bold: true, in: ctx)
                LinklessPDFBuilder.drawText("[1] First Author and Coauthor.", x: 72, y: 700, in: ctx)
                LinklessPDFBuilder.drawText("A. Smith and B. Jones, Journal of Testing, 2020.", x: 92, y: 684, in: ctx)
                LinklessPDFBuilder.drawText("[2] Second Author.", x: 72, y: 656, in: ctx)
                LinklessPDFBuilder.drawText("A Unified Framework for Testing, 2021.", x: 92, y: 640, in: ctx)
                LinklessPDFBuilder.drawText("[3] Third Author. Final baseline paper, 2022.", x: 72, y: 612, in: ctx)
            }
        ])

        let stage = try await LinklessStage.open(pdfData: pdf)
        defer { stage.cleanup() }

        let cite1 = try #require(try await stage.hover("[1]", onPage: 0))
        #expect(cite1.reading.pageIndex == 1)

        stage.clearHover()
        let cite2 = try #require(try await stage.hover("[2]", onPage: 0), "Wrapped 'A. Smith...' must not prematurely end References before [2]")
        #expect(cite2.reading.pageIndex == 1)

        stage.clearHover()
        let cite3 = try #require(try await stage.hover("[3]", onPage: 0), "Wrapped 'A Unified...' must not prematurely end References before [3]")
        #expect(cite3.reading.pageIndex == 1)

        // Ensure [2] and [3] inside the bibliography remain suppressed
        stage.reader.jump("2")
        stage.clearHover()
        #expect(try await stage.hover("[2]", onPage: 1) == nil)
        stage.clearHover()
        #expect(try await stage.hover("[3]", onPage: 1) == nil)
    }

    @Test func twoColumnReferencesStartingMidLeftColumnIndexesRightColumnEntries() async throws {
        let pdf = LinklessPDFBuilder.build(pages: [
            .init { ctx, _, _, _ in
                LinklessPDFBuilder.drawText("Body cites [1], [2], [3], and [4].", x: 72, y: 720, in: ctx)
            },
            .init { ctx, _, _, _ in
                // Left column: Conclusion prose, then References heading mid-column, then [1] and [2]
                LinklessPDFBuilder.drawText(LinklessPDFBuilder.leftColLine, x: 54, y: 740, in: ctx)
                LinklessPDFBuilder.drawText(LinklessPDFBuilder.leftColLine, x: 54, y: 716, in: ctx)
                LinklessPDFBuilder.drawText(LinklessPDFBuilder.leftColLine, x: 54, y: 692, in: ctx)
                LinklessPDFBuilder.drawText("References", x: 54, y: 640, size: 12, bold: true, in: ctx)
                LinklessPDFBuilder.drawText("[1] Left column first reference entry, 2020.", x: 54, y: 612, in: ctx)
                LinklessPDFBuilder.drawText("[2] Left column second reference entry, 2021.", x: 54, y: 584, in: ctx)

                // Right column (starts above References heading Y, must still be part of References)
                LinklessPDFBuilder.drawText("[3] Right column third reference entry, 2022.", x: 324, y: 740, in: ctx)
                LinklessPDFBuilder.drawText("[4] Right column fourth reference entry, 2023.", x: 324, y: 712, in: ctx)
                LinklessPDFBuilder.drawText(LinklessPDFBuilder.rightColLine, x: 324, y: 684, in: ctx)
            }
        ])

        let stage = try await LinklessStage.open(pdfData: pdf)
        defer { stage.cleanup() }

        let cite1 = try #require(try await stage.hover("[1]", onPage: 0))
        #expect(cite1.reading.pageIndex == 1)

        stage.clearHover()
        let cite3 = try #require(try await stage.hover("[3]", onPage: 0), "Right-column [3] above left-column References Y must be indexed")
        #expect(cite3.reading.pageIndex == 1)

        stage.clearHover()
        let cite4 = try #require(try await stage.hover("[4]", onPage: 0), "Right-column [4] above left-column References Y must be indexed")
        #expect(cite4.reading.pageIndex == 1)
    }

    @Test func unpinnedHoverStepperStaysAliveUnderPointerWhenCardWidthShrinks() async throws {
        let pdf = LinklessPDFBuilder.build(pages: [
            .init { ctx, _, _, _ in
                LinklessPDFBuilder.drawText("Compare [7–9] on this line.", x: 72, y: 700, in: ctx)
            },
            .init { ctx, _, _, _ in
                LinklessPDFBuilder.drawText("References", x: 72, y: 740, size: 13, bold: true, in: ctx)
                LinklessPDFBuilder.drawText(
                    "[7] Author Seven. A Very Long Reference Title Spanning Across Almost The Full Width Of The Single Column Page, Journal Of Long Titles, 2021.",
                    x: 72,
                    y: 700,
                    in: ctx
                )
                LinklessPDFBuilder.drawText("[8] B. Short, 2022.", x: 72, y: 660, in: ctx)
                LinklessPDFBuilder.drawText("[9] C. Third, 2023.", x: 72, y: 630, in: ctx)
            }
        ])

        let stage = try await LinklessStage.open(pdfData: pdf)
        defer { stage.cleanup() }

        let card = try #require(try await stage.hover("[7–9]", onPage: 0))
        card.layoutSubtreeIfNeeded()
        #expect(card.reading.target.number == "7")

        let pointerOnNext = card.convert(
            CGPoint(x: card.nextButton.frame.midX, y: card.nextButton.frame.midY),
            to: stage.workspace
        )
        card.nextButton.performClick(nil)
        await stage.previews.opening?.value
        #expect(card.reading.target.number == "8")

        // Simulate the 100ms hover watch timer (`grace = 3`) while the pointer stays where the user clicked `>`
        for _ in 0..<4 {
            stage.previews.look(from: pointerOnNext)
        }
        #expect(stage.previews.current === card, "Unpinned hover card dismissed after clicking '>' because card shrank away from pointer")
    }

    // MARK: P7 Acceptance Fixes (补2, #1, #6 & 补1)

    @Test func chineseCompoundWordsDoNotTriggerFalseEquationOrTablePreviews() async throws {
        let pdf = LinklessPDFBuilder.build(pages: [
            .init { ctx, _, _, _ in
                let font = NSFont(name: "HiraginoSans-W3", size: 11) ?? .systemFont(ofSize: 11)
                func drawCJK(_ text: String, x: CGFloat, y: CGFloat) {
                    let attr = NSAttributedString(string: text, attributes: [.font: font])
                    ctx.textPosition = CGPoint(x: x, y: y)
                    CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
                }
                // False-positive traps from P7 补2 & common Chinese compounds (MUST stay silent!)
                drawCJK("我们采用方式 2 来处理输入，并代表 2 个样本进行对比。", x: 72, y: 740)
                drawCJK("形式 2 与模式 2 以及格式 2 都不应触发公式预览，式 2 无括号也不弹。", x: 72, y: 712)
                drawCJK("列表 2、报表 2、图表 2、意图 2、截图 2、中式 2 和式 2 均非引用，表 2 个样本亦非表。", x: 72, y: 684)
                // Valid CJK mentions (MUST still resolve!)
                drawCJK("对比结果见图 2 和如图 2，详细数值见表 2 或表 2 列出，推导由式 (2)、公式 (2) 和公式 2 给出。", x: 72, y: 640)
            },
            .init { ctx, _, _, _ in
                let font = NSFont(name: "HiraginoSans-W3", size: 11) ?? .systemFont(ofSize: 11)
                func drawCJK(_ text: String, x: CGFloat, y: CGFloat) {
                    let attr = NSAttributedString(string: text, attributes: [.font: font])
                    ctx.textPosition = CGPoint(x: x, y: y)
                    CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
                }
                ctx.setFillColor(red: 0.2, green: 0.45, blue: 0.85, alpha: 1)
                ctx.fill(CGRect(x: 170, y: 620, width: 200, height: 90))
                ctx.setFillColor(gray: 0, alpha: 1)
                drawCJK("图 2：模型结构示意图。", x: 160, y: 596)
                drawCJK("表 2：各方法在测试集上的准确率。", x: 160, y: 520)
                ctx.fill(CGRect(x: 160, y: 506, width: 240, height: 1))
                drawCJK("方法 A   91.2   方法 B   94.5", x: 160, y: 488)
                ctx.fill(CGRect(x: 160, y: 478, width: 240, height: 1))
                LinklessPDFBuilder.drawEquation("L = x + 2y", tag: "(2)", y: 390, in: ctx)
            }
        ])

        let stage = try await LinklessStage.open(pdfData: pdf)
        defer { stage.cleanup() }

        let page0 = try #require(stage.reader.view.document?.page(at: 0))
        let parsed = ReferenceMentionParser.parse(page: page0, pageIndex: 0)

        // None of the compound traps should emit any mention or hover card.
        for trap in ["方式 2", "代表 2", "形式 2", "模式 2", "格式 2", "式 2", "列表 2", "报表 2", "图表 2", "意图 2", "截图 2", "中式 2", "和式 2", "表 2 个"] {
            stage.clearHover()
            let card = try await stage.hover(trap, onPage: 0)
            #expect(card == nil, "Chinese false positive triggered for '\(trap)' -> \(String(describing: card?.reading.target.kind))")
        }

        // Valid CJK mentions must still resolve accurately.
        // Page 0 text contains earlier false-positive substrings:
        //   "图 2": occ 0 in "意图 2", occ 1 in "截图 2", occ 2 in "见图 2", occ 3 in "如图 2"
        //   "表 2": occ 0..4 in "代表 2"/"列表 2"/"报表 2"/"图表 2"/"表 2 个", occ 5 in "见表 2", occ 6 in "或表 2"
        let validTargets: [(mention: String, occurrence: Int, kind: ReferenceKind)] = [
            ("图 2", 2, .figure),
            ("图 2", 3, .figure),
            ("表 2", 5, .table),
            ("表 2", 6, .table),
            ("式 (2)", 0, .equation),
            ("公式 (2)", 0, .equation),
            ("公式 2", 0, .equation),
        ]
        for target in validTargets {
            #expect(parsed.contains { $0.kind == target.kind && $0.numbers == ["2"] }, "Missing valid CJK mention '\(target.mention)'")
            stage.clearHover()
            let card = try #require(
                try await stage.hover(target.mention, onPage: 0, occurrence: target.occurrence),
                "Expected valid preview for '\(target.mention)' (occ \(target.occurrence))"
            )
            #expect(card.reading.target.kind == target.kind)
            #expect(card.reading.pageIndex == 1)
        }
    }

    @Test func chineseNaturalProseConnectorsResolveWhileCompoundsStaySilentAndLeadingMentionIsNotCaption() async throws {
        let pdf = LinklessPDFBuilder.build(pages: [
            .init { ctx, _, _, _ in
                let font = NSFont(name: "HiraginoSans-W3", size: 11) ?? .systemFont(ofSize: 11)
                func drawCJK(_ text: String, x: CGFloat, y: CGFloat) {
                    let attr = NSAttributedString(string: text, attributes: [.font: font])
                    ctx.textPosition = CGPoint(x: x, y: y)
                    CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
                }
                // R3 P7 required valid connectors (all MUST trigger previews!)
                drawCJK("由式 (2) 和式 (3) 可知结果，将式 (2) 代入可得式 (3)，结合式 (2) 并利用式 (3) 分析。", x: 54, y: 740)
                drawCJK("在式 (2) 中我们代入式 (2)，再把表 1 与列于表 2 的文中表 1 对比。", x: 54, y: 712)
                drawCJK("结果绘于图 2，本文的图 2 给出了图 2，其中图 2 是图 2 所示结构。", x: 54, y: 684)
                // R3 P7 #2: Body line starting directly with "图 2 和表 3 给出..." MUST NOT become a caption!
                drawCJK("图 2 和表 3 给出了全部对比结果。", x: 54, y: 656)
                // R3 P7 forbidden compounds (all MUST remain silent!)
                drawCJK("方式 2、方式(2)、形式(1)、模式 1、代表 2 个样本、发表 3 篇、地图 2、试图 3 次、和式 2。", x: 54, y: 616)
            },
            .init { ctx, _, _, _ in
                let font = NSFont(name: "HiraginoSans-W3", size: 11) ?? .systemFont(ofSize: 11)
                func drawCJK(_ text: String, x: CGFloat, y: CGFloat) {
                    let attr = NSAttributedString(string: text, attributes: [.font: font])
                    ctx.textPosition = CGPoint(x: x, y: y)
                    CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
                }
                // Real caption WITHOUT colon (common in Chinese papers!) — must NOT collide with "图 2 和表 3 给出..."
                ctx.setFillColor(red: 0.2, green: 0.45, blue: 0.85, alpha: 1)
                ctx.fill(CGRect(x: 170, y: 650, width: 200, height: 70))
                ctx.setFillColor(gray: 0, alpha: 1)
                drawCJK("图 2 模型结构示意图", x: 160, y: 632)
                drawCJK("表 1：基线对比结果。", x: 160, y: 560)
                drawCJK("表 2：消融实验结果。", x: 160, y: 510)
                drawCJK("表 3：汇总指标。", x: 160, y: 460)
                LinklessPDFBuilder.drawEquation("y = ax + b", tag: "(2)", y: 390, in: ctx)
                LinklessPDFBuilder.drawEquation("z = cy + d", tag: "(3)", y: 340, in: ctx)
            }
        ])

        let stage = try await LinklessStage.open(pdfData: pdf)
        defer { stage.cleanup() }

        let page0 = try #require(stage.reader.view.document?.page(at: 0))
        let parsed = ReferenceMentionParser.parse(page: page0, pageIndex: 0)

        // Forbidden compounds MUST stay completely silent.
        for trap in ["方式 2", "方式(2)", "形式(1)", "模式 1", "代表 2", "发表 3", "地图 2", "试图 3", "和式 2"] {
            stage.clearHover()
            let card = try await stage.hover(trap, onPage: 0)
            #expect(card == nil, "Chinese compound false positive triggered for '\(trap)'")
        }

        // Required natural connectors MUST all parse AND hover to valid targets on page 1.
        // Equation mentions on page 0:
        //   occ 0: "由式 (2)", occ 1: "将式 (2)", occ 2: "结合式 (2)", occ 3: "在式 (2)", occ 4: "代入式 (2)"
        for occ in 0..<5 {
            stage.clearHover()
            let card = try #require(try await stage.hover("式 (2)", onPage: 0, occurrence: occ),
                                    "Expected valid preview for '式 (2)' occurrence \(occ)")
            #expect(card.reading.target.kind == .equation)
            #expect(card.reading.target.number == "2")
            #expect(card.reading.pageIndex == 1)
        }
        //   occ 0: "和式 (3)", occ 1: "可得式 (3)", occ 2: "利用式 (3)"
        for occ in 0..<3 {
            stage.clearHover()
            let card = try #require(try await stage.hover("式 (3)", onPage: 0, occurrence: occ),
                                    "Expected valid preview for '式 (3)' occurrence \(occ)")
            #expect(card.reading.target.kind == .equation)
            #expect(card.reading.target.number == "3")
            #expect(card.reading.pageIndex == 1)
        }

        // Table mentions on page 0: "把表 1" (occ 0), "文中表 1" (occ 1), "列于表 2" (occ 0), "表 3" (occ 0)
        for occ in 0..<2 {
            stage.clearHover()
            let card = try #require(try await stage.hover("表 1", onPage: 0, occurrence: occ),
                                    "Expected valid preview for '表 1' occurrence \(occ)")
            #expect(card.reading.target.kind == .table)
            #expect(card.reading.target.number == "1")
            #expect(card.reading.pageIndex == 1)
        }
        stage.clearHover()
        let tab2 = try #require(try await stage.hover("表 2", onPage: 0, occurrence: 0), "Expected valid preview for '列于表 2'")
        #expect(tab2.reading.target.kind == .table && tab2.reading.pageIndex == 1)

        // Figure mentions on page 0 (NOT broken by line-leading "图 2 和表 3 给出..."):
        //   occ 0: "绘于图 2", occ 1: "本文的图 2", occ 2: "给出了图 2", occ 3: "其中图 2", occ 4: "是图 2", occ 5: "图 2 和表 3..."
        //   (occ 6 is "地图 2" which must NOT trigger, verified above!)
        for occ in 0..<6 {
            stage.clearHover()
            let card = try #require(try await stage.hover("图 2", onPage: 0, occurrence: occ),
                                    "Expected valid preview for '图 2' occurrence \(occ) (may have been poisoned by leading prose line)")
            #expect(card.reading.target.kind == .figure)
            #expect(card.reading.target.number == "2")
            #expect(card.reading.pageIndex == 1)
        }
        #expect(parsed.filter { $0.kind == .figure && $0.numbers == ["2"] }.count == 6)
    }

    @Test func punctuationlessChineseCaptionsWithCommonLeadingWordsAllResolve() async throws {
        let requiredFigureCaptions: [(number: String, caption: String)] = [
            ("1", "图 1 会议流程"),
            ("2", "图 2 可视化结果"),
            ("3", "图 3 中国人口分布"),
            ("4", "图 4 能量变化"),
            ("5", "图 5 系统结构总览"),
            ("6", "图 6 内部结构"),
            ("7", "图 7 中文分词流程"),
            ("8", "图 8 共同作者网络"),
        ]
        let requiredTableCaptions: [(number: String, caption: String)] = [
            ("1", "表 1 描述统计"),
            ("2", "表 2 比较实验"),
            ("3", "表 3 验证集准确率"),
            ("4", "表 4 模型参数"),
            ("5", "表 5 总结与对比"),
            ("6", "表 6 分别在两个数据集上的结果"),
            ("7", "表 7 可训练参数量"),
            ("8", "表 8 实验环境配置"),
        ]

        let pdf = LinklessPDFBuilder.build(pages: [
            // Page 0: body prose citing all 16 captions + line-leading prose + natural connectors + compound traps
            .init { ctx, _, _, _ in
                let font = NSFont(name: "HiraginoSans-W3", size: 10.5) ?? .systemFont(ofSize: 10.5)
                func drawCJK(_ text: String, x: CGFloat, y: CGFloat) {
                    let attr = NSAttributedString(string: text, attributes: [.font: font])
                    ctx.textPosition = CGPoint(x: x, y: y)
                    CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
                }
                drawCJK("参见图 1、图 2、图 3、图 4、图 5、图 6、图 7、图 8 的分析。", x: 54, y: 740)
                drawCJK("结果列于表 1、表 2、表 3、表 4、表 5、表 6、表 7、表 8。", x: 54, y: 712)
                drawCJK("图 2 和表 3 给出核心结论。", x: 54, y: 684)
                drawCJK("由式 (2) 和式 (3) 可知，将式 (2) 代入并把表 1 作为基线。", x: 54, y: 656)
                drawCJK("方式 2、方式(2)、代表 2 个样本、模式 1、形式(1)、发表 3 篇、地图 2、试图 3 次。", x: 54, y: 628)
            },
            // Page 1: all 8 punctuationless Chinese figure captions
            .init { ctx, _, _, _ in
                let font = NSFont(name: "HiraginoSans-W3", size: 10.5) ?? .systemFont(ofSize: 10.5)
                func drawCJK(_ text: String, x: CGFloat, y: CGFloat) {
                    let attr = NSAttributedString(string: text, attributes: [.font: font])
                    ctx.textPosition = CGPoint(x: x, y: y)
                    CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
                }
                for (i, item) in requiredFigureCaptions.enumerated() {
                    let y = CGFloat(740 - i * 86)
                    ctx.setFillColor(red: 0.25, green: 0.45, blue: 0.8, alpha: 1)
                    ctx.fill(CGRect(x: 160, y: y + 16, width: 160, height: 28))
                    ctx.setFillColor(gray: 0, alpha: 1)
                    drawCJK(item.caption, x: 160, y: y)
                }
            },
            // Page 2: all 8 punctuationless Chinese table captions + equations (2), (3)
            .init { ctx, _, _, _ in
                let font = NSFont(name: "HiraginoSans-W3", size: 10.5) ?? .systemFont(ofSize: 10.5)
                func drawCJK(_ text: String, x: CGFloat, y: CGFloat) {
                    let attr = NSAttributedString(string: text, attributes: [.font: font])
                    ctx.textPosition = CGPoint(x: x, y: y)
                    CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
                }
                for (i, item) in requiredTableCaptions.enumerated() {
                    let y = CGFloat(748 - i * 68)
                    drawCJK(item.caption, x: 150, y: y)
                    ctx.fill(CGRect(x: 150, y: y - 9, width: 220, height: 1))
                    drawCJK("指标 A  92.1   指标 B  95.3", x: 150, y: y - 24)
                }
                LinklessPDFBuilder.drawEquation("y = ax + b", tag: "(2)", y: 120, in: ctx)
                LinklessPDFBuilder.drawEquation("z = cy + d", tag: "(3)", y: 76, in: ctx)
            }
        ])

        let stage = try await LinklessStage.open(pdfData: pdf)
        defer { stage.cleanup() }

        // All 7 figure captions MUST resolve cleanly to page 1.
        for item in requiredFigureCaptions {
            stage.clearHover()
            let card = try #require(
                try await stage.hover("图 \(item.number)", onPage: 0, occurrence: 0),
                "Missing figure caption preview for '\(item.caption)'"
            )
            #expect(card.reading.target.kind == .figure)
            #expect(card.reading.target.number == item.number)
            #expect(card.reading.pageIndex == 1)
        }

        // All 6 table captions MUST resolve cleanly to page 2.
        for item in requiredTableCaptions {
            stage.clearHover()
            let card = try #require(
                try await stage.hover("表 \(item.number)", onPage: 0, occurrence: 0),
                "Missing table caption preview for '\(item.caption)'"
            )
            #expect(card.reading.target.kind == .table)
            #expect(card.reading.target.number == item.number)
            #expect(card.reading.pageIndex == 2)
        }

        // 1. Line-leading "图 2 和表 3 给出" must NOT become a caption; hovering its mentions still jumps to pages 1 & 2.
        stage.clearHover()
        let leadingFig2 = try #require(try await stage.hover("图 2", onPage: 0, occurrence: 1))
        #expect(leadingFig2.reading.target.kind == .figure && leadingFig2.reading.pageIndex == 1)
        stage.clearHover()
        let leadingTab3 = try #require(try await stage.hover("表 3", onPage: 0, occurrence: 1))
        #expect(leadingTab3.reading.target.kind == .table && leadingTab3.reading.pageIndex == 2)

        // 2. "和式 (3)", "将式 (2) 代入", "把表 1" MUST still resolve.
        stage.clearHover()
        let eq3 = try #require(try await stage.hover("式 (3)", onPage: 0, occurrence: 0))
        #expect(eq3.reading.target.kind == .equation && eq3.reading.pageIndex == 2)
        stage.clearHover()
        let eq2 = try #require(try await stage.hover("式 (2)", onPage: 0, occurrence: 1))
        #expect(eq2.reading.target.kind == .equation && eq2.reading.pageIndex == 2)
        stage.clearHover()
        let baTab1 = try #require(try await stage.hover("表 1", onPage: 0, occurrence: 1))
        #expect(baTab1.reading.target.kind == .table && baTab1.reading.pageIndex == 2)

        // 3. Compound traps MUST still stay silent.
        for trap in ["方式 2", "方式(2)", "代表 2", "模式 1", "形式(1)", "发表 3", "地图 2", "试图 3"] {
            stage.clearHover()
            let card = try await stage.hover(trap, onPage: 0)
            #expect(card == nil, "False positive triggered for '\(trap)'")
        }
    }

    @Test func paragraphLeadingChineseProseBeforeAndAfterPunctuationlessCaptionsDoesNotBlockOrMisdirect() async throws {
        func drawCJKLine(_ text: String, x: CGFloat, y: CGFloat, in ctx: CGContext) {
            let font = NSFont(name: "HiraginoSans-W3", size: 10.5) ?? .systemFont(ofSize: 10.5)
            let attr = NSAttributedString(string: text, attributes: [.font: font])
            ctx.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
        }

        // Sample 1: 8 figures + 8 tables with punctuationless captions.
        // Paragraph-leading prose placed BEFORE captions for 1..4 (page 2) and AFTER captions for 5..8 (page 19),
        // covering both spaced ("图 1 给出了...") and unspaced ("图 2展示了...", "表 2给出了...") forms
        // plus every sentence opening required by r5 (给出了/展示了/显示了/列出了/汇总了/描述了/比较了/说明了/是/为/可以看出/可见).
        var pages: [LinklessPDFBuilder.PageSpec] = [
            // Page 0: references to 图 1..8
            .init { ctx, _, _, _ in
                for n in 1...8 {
                    drawCJKLine("读者可以见图 \(n) 所示。", x: 54, y: CGFloat(740 - (n - 1) * 28), in: ctx)
                }
            },
            // Page 1: references to 表 1..8
            .init { ctx, _, _, _ in
                for n in 1...8 {
                    drawCJKLine("读者可以见表 \(n) 所示。", x: 54, y: CGFloat(740 - (n - 1) * 28), in: ctx)
                }
            },
            // Page 2: paragraph-leading prose BEFORE captions (1..4)
            .init { ctx, _, _, _ in
                let proseBefore = [
                    "图 1 给出了本文方法的流程，后续各节据此展开。",
                    "图 2展示了模型在验证集上的表现。",
                    "图 3 是本文提出的整体结构。",
                    "图 4 可以看出损失随训练轮数下降。",
                    "表 1 列出了各模型的结果。",
                    "表 2给出了消融实验的对比。",
                    "表 3 是各数据集的统计情况。",
                    "表 4 汇总了训练时使用的超参数。",
                ]
                for (i, line) in proseBefore.enumerated() {
                    drawCJKLine(line, x: 54, y: CGFloat(740 - i * 48), in: ctx)
                    drawCJKLine("这一段是普通正文，不含其他编号。", x: 54, y: CGFloat(720 - i * 48), in: ctx)
                }
            },
        ]

        // Pages 3..10: real punctuationless figure captions (图 1..8)
        let figCaptions = [
            "图 1 第一组可视化结果", "图 2 第二组可视化结果", "图 3 第三组可视化结果", "图 4 第四组可视化结果",
            "图 5 第五组可视化结果", "图 6 第六组可视化结果", "图 7 第七组可视化结果", "图 8 第八组可视化结果",
        ]
        for caption in figCaptions {
            pages.append(.init { ctx, _, _, _ in
                ctx.setFillColor(red: 0.25, green: 0.45, blue: 0.8, alpha: 1)
                ctx.fill(CGRect(x: 150, y: 650, width: 180, height: 60))
                ctx.setFillColor(gray: 0, alpha: 1)
                drawCJKLine(caption, x: 150, y: 626, in: ctx)
            })
        }

        // Pages 11..18: real punctuationless table captions (表 1..8)
        let tabCaptions = [
            "表 1 描述统计", "表 2 比较实验", "表 3 验证集准确率", "表 4 模型参数",
            "表 5 总结与对比", "表 6 分别在两个数据集上的结果", "表 7 可训练参数量", "表 8 实验环境配置",
        ]
        for caption in tabCaptions {
            pages.append(.init { ctx, _, _, _ in
                drawCJKLine(caption, x: 150, y: 680, in: ctx)
                ctx.fill(CGRect(x: 150, y: 668, width: 220, height: 1))
                drawCJKLine("方法 A  91.2   方法 B  94.5", x: 150, y: 650, in: ctx)
            })
        }

        // Page 19: paragraph-leading prose AFTER captions (5..8), covering remaining r5 sentence starters
        pages.append(.init { ctx, _, _, _ in
            let proseAfter = [
                "图 5 显示了不同超参数下的变化趋势。",
                "图 6描述了系统各模块之间的数据流向。",
                "图 7 为本文实验的整体架构。",
                "图 8 可见模型在十轮内稳定收敛。",
                "表 5 比较了多种基线方法的精度。",
                "表 6说明了训练与测试数据的划分方式。",
                "表 7 是各阶段的耗时统计。",
                "表 8 汇总了全部硬件与软件环境。",
            ]
            for (i, line) in proseAfter.enumerated() {
                drawCJKLine(line, x: 54, y: CGFloat(740 - i * 48), in: ctx)
                drawCJKLine("这一段是普通正文，不含其他编号。", x: 54, y: CGFloat(720 - i * 48), in: ctx)
            }
        })

        let sample1 = LinklessPDFBuilder.build(pages: pages)
        let stage1 = try await LinklessStage.open(pdfData: sample1)
        defer { stage1.cleanup() }

        for n in 1...8 {
            stage1.clearHover()
            let figCard = try #require(
                try await stage1.hover("图 \(n)", onPage: 0, occurrence: 0),
                "Paragraph-leading prose blocked 图 \(n)"
            )
            #expect(figCard.reading.target.kind == .figure)
            #expect(figCard.reading.target.number == "\(n)")
            #expect(figCard.reading.pageIndex == 2 + n, "图 \(n) jumped to wrong page \(figCard.reading.pageIndex)")
        }

        let page1 = try #require(stage1.reader.view.document?.page(at: 1))
        stage1.reader.view.go(to: page1)
        stage1.reader.view.layoutSubtreeIfNeeded()
        for n in 1...8 {
            stage1.clearHover()
            let tabCard = try #require(
                try await stage1.hover("表 \(n)", onPage: 1, occurrence: 0),
                "Paragraph-leading prose blocked 表 \(n)"
            )
            #expect(tabCard.reading.target.kind == .table)
            #expect(tabCard.reading.target.number == "\(n)")
            #expect(tabCard.reading.pageIndex == 10 + n, "表 \(n) jumped to wrong page \(tabCard.reading.pageIndex)")
        }

        // Sample 2 (misdirection guard):
        //   图 1: colon caption on page 2 + paragraph-leading prose on page 1 -> MUST jump to page 2
        //   图 2: punctuationless caption on page 3 + paragraph-leading prose on page 1 -> MUST jump to page 3
        //   图 3: ONLY paragraph-leading prose on page 1 (no real caption anywhere!) -> MUST NOT pop up (nil)
        //   Also test tie-breaking when two caption-like candidates collide:
        //   图 9: page 1 has sentence-punctuated "图 9 整体流程，如图所示。" vs page 3 clean "图 9 整体流程" -> page 3 wins
        //   图 11: page 2 clean "图 11 补充结构" BEFORE page 3 sentence-punctuated "图 11 补充结构，详见附录。" -> page 2 wins
        //   图 10: page 2 clean "图 10 方案甲" vs page 3 clean "图 10 方案乙" -> still ambiguous -> nil
        let sample2 = LinklessPDFBuilder.build(pages: [
            .init { ctx, _, _, _ in
                drawCJKLine("读者可以见图 1、图 2、图 3、图 9、图 10、图 11 所示。", x: 54, y: 740, in: ctx)
            },
            .init { ctx, _, _, _ in
                drawCJKLine("图 1 给出了本文方法的流程，后续各节据此展开。", x: 54, y: 740, in: ctx)
                drawCJKLine("图 2 是本文提出的整体结构。", x: 54, y: 690, in: ctx)
                drawCJKLine("图 3 展示了模型在验证集上的表现。", x: 54, y: 640, in: ctx)
                drawCJKLine("图 9 整体流程，如图所示。", x: 54, y: 590, in: ctx)
            },
            .init { ctx, _, _, _ in
                drawCJKLine("图 1：带冒号的流程示意", x: 150, y: 680, in: ctx)
                drawCJKLine("图 10 方案甲", x: 150, y: 560, in: ctx)
                drawCJKLine("图 11 补充结构", x: 150, y: 460, in: ctx)
            },
            .init { ctx, _, _, _ in
                drawCJKLine("图 2 整体结构示意", x: 150, y: 680, in: ctx)
                drawCJKLine("图 9 整体流程", x: 150, y: 590, in: ctx)
                drawCJKLine("图 10 方案乙", x: 150, y: 500, in: ctx)
                drawCJKLine("图 11 补充结构，详见附录。", x: 150, y: 410, in: ctx)
            },
        ])
        let stage2 = try await LinklessStage.open(pdfData: sample2)
        defer { stage2.cleanup() }

        stage2.clearHover()
        let fig1 = try #require(try await stage2.hover("图 1", onPage: 0))
        #expect(fig1.reading.pageIndex == 2)

        stage2.clearHover()
        let fig2 = try #require(try await stage2.hover("图 2", onPage: 0))
        #expect(fig2.reading.pageIndex == 3)

        stage2.clearHover()
        let fig3 = try await stage2.hover("图 3", onPage: 0)
        #expect(fig3 == nil, "Prose-only candidate '图 3 展示了...' must NOT misdirect preview to body prose")

        stage2.clearHover()
        let fig9 = try #require(try await stage2.hover("图 9", onPage: 0))
        #expect(fig9.reading.pageIndex == 3, "Caption without '，'/'。' must beat earlier sentence-punctuated caption-like line")

        stage2.clearHover()
        let fig11 = try #require(try await stage2.hover("图 11", onPage: 0))
        #expect(fig11.reading.pageIndex == 2, "Clean caption must beat later sentence-punctuated caption-like line")

        stage2.clearHover()
        let fig10 = try await stage2.hover("图 10", onPage: 0)
        #expect(fig10 == nil, "Two indistinguishable clean captions must stay ambiguous and not pop up")
    }

    @Test func wrappedProseLinesDoNotMakeRealFigureOrTableCaptionsAmbiguous() async throws {
        let pdf = LinklessPDFBuilder.build(pages: [
            .init { ctx, _, _, _ in
                // Left column: wrapped prose sentences that happen to start a line with "Table 6." and "Figure 4."
                LinklessPDFBuilder.drawText("We report feature-based results summarized in", x: 54, y: 740, in: ctx)
                LinklessPDFBuilder.drawText("Table 6. We observe that BERT performs well", x: 54, y: 726, in: ctx)
                LinklessPDFBuilder.drawText("even without fine-tuning all model layers.", x: 54, y: 712, in: ctx)
                LinklessPDFBuilder.drawText("Training error curves are also illustrated in", x: 54, y: 686, in: ctx)
                LinklessPDFBuilder.drawText("Figure 4. In contrast to plain networks, our", x: 54, y: 672, in: ctx)
                LinklessPDFBuilder.drawText("residual networks converge significantly faster.", x: 54, y: 658, in: ctx)
                // Prose lines starting with Table 6 / Figure 4 with comma or parenthetical + verb
                LinklessPDFBuilder.drawText("Table 6, we compare several layer combinations.", x: 54, y: 626, in: ctx)
                LinklessPDFBuilder.drawText("Figure 4 (left) evaluates thin plain networks.", x: 54, y: 602, in: ctx)

                // Right column: body mentions citing Table 6 and Figure 4
                LinklessPDFBuilder.drawText("Check Table 6 for the exact F1 breakdown.", x: 324, y: 740, in: ctx)
                LinklessPDFBuilder.drawText("See Figure 4 for the ImageNet training curves.", x: 324, y: 712, in: ctx)
                LinklessPDFBuilder.drawText(LinklessPDFBuilder.rightColLine, x: 324, y: 684, in: ctx)
                LinklessPDFBuilder.drawText(LinklessPDFBuilder.rightColLine, x: 324, y: 656, in: ctx)
            },
            .init { ctx, _, _, _ in
                LinklessPDFBuilder.drawTable(caption: "Table 6: Feature-based approach with BERT.", x: 140, y: 680, in: ctx)
                LinklessPDFBuilder.drawFigure(caption: "Figure 4. Training on ImageNet with residual nets.", x: 150, y: 420, in: ctx)
            }
        ])

        let stage = try await LinklessStage.open(pdfData: pdf)
        defer { stage.cleanup() }

        let tab6 = try #require(try await stage.hover("Table 6", onPage: 0, occurrence: 2),
                                "Table 6 was falsely marked ambiguous by wrapped prose line")
        #expect(tab6.reading.target.kind == .table)
        #expect(tab6.reading.target.number == "6")
        #expect(tab6.reading.pageIndex == 1)

        stage.clearHover()
        let fig4 = try #require(try await stage.hover("Figure 4", onPage: 0, occurrence: 2),
                                "Figure 4 was falsely marked ambiguous by wrapped prose line")
        #expect(fig4.reading.target.kind == .figure)
        #expect(fig4.reading.target.number == "4")
        #expect(fig4.reading.pageIndex == 1)
    }

    @Test func standaloneFractionEquationsAndContinuedAppendixEquationsResolve() async throws {
        let pdf = LinklessPDFBuilder.build(pages: [
            // Page 0: Body mentions (Bahdanau Eq. 4/5/6 & Pointer-Generator Eq. 11/13 styles)
            .init { ctx, _, _, _ in
                LinklessPDFBuilder.drawText("Attention context uses Eq. (4) and weights in Eq. (5).", x: 72, y: 740, in: ctx)
                LinklessPDFBuilder.drawText("Combined coverage loss is given in Eq. (11) and Eq. 13.", x: 72, y: 712, in: ctx)
                LinklessPDFBuilder.drawText("Together Eqs. (4), (5), and (6) define alignment.", x: 72, y: 684, in: ctx)
                LinklessPDFBuilder.drawText("See also Eqs. 11 and 13 for training objective details.", x: 72, y: 656, in: ctx)
            },
            // Page 1: Equations including tall fraction / sum where (N) sits vertically centered alone on its row
            .init { ctx, _, _, _ in
                LinklessPDFBuilder.drawText(LinklessPDFBuilder.bodyLine, x: 72, y: 748, in: ctx)
                // Eq. (4): summation with limits above/below and (4) alone at right margin
                LinklessPDFBuilder.drawText("Tx", x: 232, y: 706, size: 8, in: ctx)
                LinklessPDFBuilder.drawText("c_i = sum alpha_ij h_j", x: 200, y: 694, in: ctx)
                LinklessPDFBuilder.drawText("(4)", x: 515, y: 699, in: ctx)
                LinklessPDFBuilder.drawText("j=1", x: 232, y: 682, size: 8, in: ctx)

                LinklessPDFBuilder.drawText(LinklessPDFBuilder.bodyLine, x: 72, y: 646, in: ctx)
                // Eq. (5): tall fraction where numerator is above and denominator is below, leaving "(5)" alone on its row!
                LinklessPDFBuilder.drawText("exp(e_ij)", x: 255, y: 604, in: ctx)
                ctx.fill(CGRect(x: 225, y: 594, width: 110, height: 0.8))
                LinklessPDFBuilder.drawText("(5)", x: 515, y: 590, in: ctx)
                LinklessPDFBuilder.drawText("sum_k exp(e_ik)", x: 235, y: 576, in: ctx)

                LinklessPDFBuilder.drawText(LinklessPDFBuilder.bodyLine, x: 72, y: 536, in: ctx)
                // Eq. (6): standard displayed equation
                LinklessPDFBuilder.drawEquation("e_ij = a(s_{i-1}, h_j)", tag: "(6)", y: 496, in: ctx)

                LinklessPDFBuilder.drawText(LinklessPDFBuilder.bodyLine, x: 72, y: 456, in: ctx)
                // Eq. (11): long equation with tight gap to right-margin (11)
                LinklessPDFBuilder.drawText("loss_t = -log P(w_t*) + lambda sum_i min(a_i^t, c_i^t)", x: 165, y: 416, in: ctx)
                LinklessPDFBuilder.drawText("(11)", x: 512, y: 416, in: ctx)

                LinklessPDFBuilder.drawText(LinklessPDFBuilder.bodyLine, x: 72, y: 376, in: ctx)
                // Eq. (13): glued without space in PDF text stream
                LinklessPDFBuilder.drawText("P_gen = sigma(w_h h_t + w_s s_t + w_x x_t + b)(13)", x: 270, y: 336, in: ctx)
                LinklessPDFBuilder.drawText(LinklessPDFBuilder.bodyLine, x: 72, y: 296, in: ctx)
            },
            // Page 2: References + Appendix A continuing equation numbering (7) and referring back to main-body Eq. (6)
            .init { ctx, _, _, _ in
                LinklessPDFBuilder.drawText("References", x: 72, y: 740, size: 13, bold: true, in: ctx)
                LinklessPDFBuilder.drawText("[1] First paper, 2014.", x: 72, y: 710, in: ctx)
                LinklessPDFBuilder.drawText("Appendix A Model Architecture", x: 72, y: 650, size: 13, bold: true, in: ctx)
                LinklessPDFBuilder.drawText("We compute alignment score as defined in Eq. (6) above.", x: 72, y: 616, in: ctx)
                LinklessPDFBuilder.drawEquation("z_t = sigma(W_z x_t + U_z s_{t-1})", tag: "(7)", y: 560, in: ctx)
                LinklessPDFBuilder.drawText("The update gate uses Eq. (7) during decoding.", x: 72, y: 520, in: ctx)
            }
        ])

        let stage = try await LinklessStage.open(pdfData: pdf)
        defer { stage.cleanup() }

        for (mention, expectedNum) in [("Eq. (4)", "4"), ("Eq. (5)", "5"), ("Eq. (11)", "11"), ("Eq. 13", "13")] {
            stage.clearHover()
            let card = try #require(try await stage.hover(mention, onPage: 0), "Missed equation mention '\(mention)'")
            #expect(card.reading.target.kind == .equation)
            #expect(card.reading.target.number == expectedNum)
            #expect(card.reading.pageIndex == 1)
        }

        // Oxford comma ", and (6)" in "Eqs. (4), (5), and (6)" and bare "13" in "Eqs. 11 and 13"
        stage.clearHover()
        let eq6Oxford = try #require(try await stage.hover("(6)", onPage: 0), "Missed Oxford-comma '(6)' in 'Eqs. (4), (5), and (6)'")
        #expect(eq6Oxford.reading.target.kind == .equation && eq6Oxford.reading.target.number == "6")
        stage.clearHover()
        let eq13Cont = try #require(try await stage.hover("13", onPage: 0, occurrence: 1), "Missed bare '13' in 'Eqs. 11 and 13'")
        #expect(eq13Cont.reading.target.kind == .equation && eq13Cont.reading.target.number == "13")

        // Appendix A continues equation numbering at (7), so Eq. (6) in Appendix A must resolve to main-body Eq. (6)!
        stage.reader.jump("3")
        stage.clearHover()
        let appEq6 = try #require(try await stage.hover("Eq. (6)", onPage: 2),
                                  "Appendix A with continued numbering (7) blocked main-body Eq. (6)")
        #expect(appEq6.reading.target.kind == .equation)
        #expect(appEq6.reading.target.number == "6")
        #expect(appEq6.reading.pageIndex == 1)

        stage.clearHover()
        let appEq7 = try #require(try await stage.hover("Eq. (7)", onPage: 2))
        #expect(appEq7.reading.target.kind == .equation && appEq7.reading.target.number == "7" && appEq7.reading.pageIndex == 2)
    }

    @Test func threeHundredPageOpenAndImmediateMouseMoveStaysUnderMainThreadBudget() async throws {
        var pages: [LinklessPDFBuilder.PageSpec] = []
        pages.reserveCapacity(300)
        for idx in 0..<300 {
            pages.append(.init { ctx, _, _, _ in
                LinklessPDFBuilder.drawText("Page \(idx + 1) discusses Fig. 1, Table 1, Eq. (1), and [1].", x: 72, y: 740, in: ctx)
                for row in 1..<28 {
                    let y = 740 - CGFloat(row) * 22
                    if idx == 10 && row >= 8 && row <= 15 { continue }
                    if idx == 20 && row >= 6 && row <= 12 { continue }
                    if idx == 30 && row >= 8 && row <= 10 { continue }
                    if idx == 299 && row >= 3 { continue }
                    LinklessPDFBuilder.drawText("Section \(idx + 1).\(row): \(LinklessPDFBuilder.bodyLine)", x: 72, y: y, in: ctx)
                }
                if idx == 10 {
                    LinklessPDFBuilder.drawFigure(caption: "Figure 1: Sample diagram.", x: 150, y: 420, in: ctx)
                } else if idx == 20 {
                    LinklessPDFBuilder.drawTable(caption: "Table 1: Sample table.", x: 140, y: 580, in: ctx)
                } else if idx == 30 {
                    LinklessPDFBuilder.drawEquation("y = ax + b", tag: "(1)", y: 560, in: ctx)
                } else if idx == 299 {
                    LinklessPDFBuilder.drawText("References", x: 72, y: 660, size: 13, bold: true, in: ctx)
                    LinklessPDFBuilder.drawText("[1] Sample citation entry, 2024.", x: 72, y: 630, in: ctx)
                }
            })
        }
        let pdf300 = LinklessPDFBuilder.build(pages: pages)
        let stage = try await LinklessStage.open(pdfData: pdf300, immediateIndex: false)
        defer { stage.cleanup() }
        stage.finder.indexStartDelay = .milliseconds(40)

        var maxStall: Duration = .zero
        let monitor = Task { @MainActor in
            let clock = ContinuousClock()
            while !Task.isCancelled {
                let t0 = clock.now
                try? await Task.sleep(for: .milliseconds(10))
                if Task.isCancelled { break }
                let dt = clock.now - t0
                let stall = dt > .milliseconds(10) ? dt - .milliseconds(10) : .zero
                if stall > maxStall { maxStall = stall }
            }
        }

        // Simulate immediate mouse movement across page 0 while 300-page background indexing runs and finishes.
        let hoverClock = ContinuousClock()
        let hoverTime = hoverClock.measure {
            for step in 0..<25 {
                let pt = CGPoint(x: 100 + CGFloat(step * 12), y: 740)
                let winPt = stage.reader.view.convert(pt, to: nil)
                stage.previews.pointerMoved(to: winPt, over: stage.reader.view, flags: [])
            }
        }

        await stage.finder.waitUntilIndexed()
        try? await Task.sleep(for: .milliseconds(30))
        monitor.cancel()
        await monitor.value

        let stallMs = Double(maxStall.components.seconds) * 1000.0 + Double(maxStall.components.attoseconds) / 1e15
        let hoverMs = Double(hoverTime.components.seconds) * 1000.0 + Double(hoverTime.components.attoseconds) / 1e15
        print(String(format: "[P7-300P-BENCH] pages=300 maxMainActorStall=%.1fms hover25Moves=%.1fms", stallMs, hoverMs))

        #expect(stage.finder.isIndexReady)
        #expect(maxStall < .milliseconds(100), "300-page indexing stalled @MainActor for \(String(format: "%.1f", stallMs)) ms (must be < 100 ms)")
        #expect(hoverTime < .milliseconds(100), "25 immediate mouse moves took \(String(format: "%.1f", hoverMs)) ms (must be < 100 ms)")
    }
}

// MARK: - Env-Gated Real Public Linkless Papers Evaluation Harness (Acceptance #1)

private enum LinklessPaperEval {
    static let env = ProcessInfo.processInfo.environment
    static var folder: URL? {
        env["DDREADER_P7_EVAL_DIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
    }
    static var outFolder: URL? {
        env["DDREADER_P7_EVAL_OUT"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) } ?? folder
    }

    struct EvalCase: Decodable {
        let file: String
        let page: Int
        let mention: String
        let expectedKind: String
        let expectedPage: Int?
        let expectedSubstring: String?
    }
}

@MainActor
@Suite(.exclusive, .enabled(if: LinklessPaperEval.folder != nil))
struct LinklessPaperEvalTests {
    @Test func evaluateFivePublicLinklessPapers() async throws {
        let folder = try #require(LinklessPaperEval.folder)
        let pdfs = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension.lowercased() == "pdf" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        #expect(pdfs.count >= 5, "Expected >= 5 real linkless PDFs in \(folder.path), found \(pdfs.count)")

        var reportLines: [String] = [
            "# P7 Real Linkless Papers Evaluation",
            "| Paper | Page | Mention | Kind | TargetPage | Status |",
            "| --- | --- | --- | --- | --- | --- |"
        ]
        var totalSampled = 0
        var resolvedCount = 0
        var wrongCount = 0

        let casesURL = folder.appendingPathComponent("cases.json")
        if FileManager.default.fileExists(atPath: casesURL.path) {
            let cases = try JSONDecoder().decode([LinklessPaperEval.EvalCase].self, from: Data(contentsOf: casesURL))
            #expect(cases.count >= 50)
            let byFile = Dictionary(grouping: cases, by: \.file)
            for file in byFile.keys.sorted() {
                let url = folder.appendingPathComponent(file)
                let reader = Reader()
                let window = ReadingWindow(contentRect: CGRect(x: 0, y: 0, width: 1000, height: 800),
                                           styleMask: .titled, backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.reader = reader
                let workspace = ReadingWorkspace(reader: reader)
                window.contentView = workspace
                window.contentView?.layoutSubtreeIfNeeded()
                window.orderFrontRegardless()
                defer { window.close() }
                workspace.references.finder.indexStartDelay = .zero
                try reader.open(url)
                reader.view.layoutSubtreeIfNeeded()
                await workspace.references.finder.waitUntilIndexed()

                for item in byFile[file] ?? [] {
                    let page = try #require(reader.view.document?.page(at: item.page))
                    reader.view.go(to: page)
                    reader.view.layoutSubtreeIfNeeded()
                    try? await Task.sleep(for: .milliseconds(30))
                    let targets = workspace.references.finder.visibleTargets(in: reader.view.bounds)
                    let hit = targets.first { $0.target.words.localizedCaseInsensitiveContains(item.mention) }
                    totalSampled += 1
                    var status = "suppressed"
                    var targetPageStr = "-"
                    var kindStr = "-"
                    if let hit {
                        let reading = await workspace.references.finder.reading(of: hit.target)
                        kindStr = hit.target.kind.rawValue
                        targetPageStr = reading.map { "\($0.pageIndex + 1)" } ?? "-"
                        let kindOK = hit.target.kind.rawValue == item.expectedKind
                        let pageOK = item.expectedPage.map { reading?.pageIndex == $0 } ?? true
                        let textOK = item.expectedSubstring.map { reading?.text.localizedCaseInsensitiveContains($0) == true } ?? true
                        if kindOK && pageOK && textOK {
                            resolvedCount += 1
                            status = "correct"
                        } else {
                            wrongCount += 1
                            status = "wrong"
                        }
                    }
                    reportLines.append("| \(item.file) | \(item.page + 1) | \(item.mention) | \(kindStr) | \(targetPageStr) | \(status) |")
                }
            }
        } else {
            // Automatic sampling: up to 10 linkless targets per paper across >= 5 papers
            for url in pdfs.prefix(5) {
                let reader = Reader()
                let window = ReadingWindow(contentRect: CGRect(x: 0, y: 0, width: 1000, height: 800),
                                           styleMask: .titled, backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.reader = reader
                let workspace = ReadingWorkspace(reader: reader)
                window.contentView = workspace
                window.contentView?.layoutSubtreeIfNeeded()
                window.orderFrontRegardless()
                defer { window.close() }
                workspace.references.finder.indexStartDelay = .zero
                try reader.open(url)
                reader.view.layoutSubtreeIfNeeded()
                await workspace.references.finder.waitUntilIndexed()

                var paperHits = 0
                let count = reader.view.document?.pageCount ?? 0
                for pageIndex in 0..<count where paperHits < 10 {
                    guard let page = reader.view.document?.page(at: pageIndex) else { continue }
                    reader.view.go(to: page)
                    reader.view.layoutSubtreeIfNeeded()
                    try? await Task.sleep(for: .milliseconds(30))
                    let targets = workspace.references.finder.visibleTargets(in: reader.view.bounds)
                        .filter { $0.target.isByNumber }
                    for entry in targets where paperHits < 10 {
                        paperHits += 1
                        totalSampled += 1
                        if let reading = await workspace.references.finder.reading(of: entry.target) {
                            resolvedCount += 1
                            reportLines.append("| \(url.lastPathComponent) | \(pageIndex + 1) | \(entry.target.words) | \(entry.target.kind.rawValue) | \(reading.pageIndex + 1) | resolved |")
                        } else {
                            wrongCount += 1
                            reportLines.append("| \(url.lastPathComponent) | \(pageIndex + 1) | \(entry.target.words) | \(entry.target.kind.rawValue) | - | empty-reading |")
                        }
                    }
                }
            }
        }

        if let out = LinklessPaperEval.outFolder {
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            try Data(reportLines.joined(separator: "\n").utf8).write(to: out.appendingPathComponent("p7-eval-report.md"))
        }
        #expect(totalSampled >= 50, "Expected >= 50 sampled citations across 5 papers, got \(totalSampled)")
        #expect(resolvedCount >= 45, "Expected >= 45/50 correct, got \(resolvedCount)/\(totalSampled)")
        #expect(wrongCount <= 1, "Expected <= 1/50 wrong, got \(wrongCount)/\(totalSampled)")
    }
}
