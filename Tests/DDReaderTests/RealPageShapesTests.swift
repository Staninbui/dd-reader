import PDFKit
import Testing
@testable import DDReader

/// Shapes found on the pages of real papers, drawn small enough to run everywhere.
@MainActor
@Suite(.exclusive)
struct RealPageShapesTests {
    private let words = OfflineDictionary(data: Data((["arm", "cavity", "data", "data-driven", "driven", "interferometer",
                                                       "known", "maximize", "out", "output", "put", "space", "state",
                                                       "unidirectional", "well", "well-known", "wellknown"].map { word in
        // Commonness decides between two spellings that are both listed.
        word + "\t\tx. 词\t\t\t\t" + (["well-known", "output"].contains(word) ? "3000" : "") + "\t"
    }.joined(separator: "\n") + "\n").utf8))

    private func looked(_ fragment: String, in lines: [String]) throws -> WordPreview {
        let reader = Reader()
        let document = try WordTests().sample(lines)
        reader.view.document = document
        let page = try #require(document.page(at: 0))
        let range = ((page.string ?? "") as NSString).range(of: fragment)
        try #require(range.location != NSNotFound)
        let box = try #require(page.selection(for: range)).bounds(for: page)
        reader.preview(at: reader.view.convert(CGPoint(x: box.midX, y: box.midY), from: page))
        return try #require(reader.previewResult)
    }

    /// The page has the word only once, broken. The offline dictionary knows it whole.
    @Test(arguments: [
        ("interferome-", "ters", "interferometers"), ("maxi-", "mize", "maximize"), ("unidirec-", "tional", "unidirectional"),
        ("arm-", "cavity", "arm-cavity"), ("state-", "space", "state-space"), ("data-", "driven", "data-driven"),
        ("well-", "known", "well-known"), ("out-", "put", "output")
    ])
    func theDictionarySettlesABreak(_ first: String, _ second: String, _ whole: String) throws {
        try WordPreview.$dictionary.withValue(words) {
            for half in [first, second] {
                let hit = try looked(half, in: ["See the \(first)", "\(second) of it here."])
                #expect(hit.query == whole)
                #expect(!hit.needsReview)
                #expect(hit.raw == first + "\n" + second)
            }
        }
        #expect(try looked(first, in: ["See the \(first)", "\(second) of it here."]).needsReview, "nothing to go by without a dictionary")
    }

    @Test func namesAndUnknownWordsStayOpen() throws {
        try WordPreview.$dictionary.withValue(words) {
            let unknown = try looked("blor-", in: ["A blor-", "vex example"])
            #expect(unknown.needsReview)
            let name = try looked("Data-", in: ["By Data-", "Space here."])
            #expect(name.needsReview, "a capital after the break belongs to a name")
        }
    }

    @Test func onlyACaptionIsACaption() {
        for start in [["Figure", "2:"], ["FIG.", "3."], ["TABLE", "I."], ["Table", "2.3:"], ["Figure", "A.1:"], ["Footnote:"]] {
            #expect(ColumnSelection.isCaption(start), "\(start)")
        }
        for start in [["Fig.", "4"], ["Figure", "2.3"], ["Table"], ["Table", "of"], ["Figure", "3)"], ["The", "1."], []] {
            #expect(!ColumnSelection.isCaption(start), "\(start)")
        }
    }

    private func sentence(around fragment: String, in lines: [String]) throws -> String? {
        let reader = Reader()
        let document = try WordTests().sample(lines)
        reader.view.document = document
        let page = try #require(document.page(at: 0))
        let text = (page.string ?? "") as NSString
        let range = text.range(of: fragment)
        try #require(range.location != NSNotFound)
        reader.view.currentSelection = page.selection(for: range)
        reader.expandSentence()
        return reader.sentence == nil ? nil : reader.previewResult?.query
    }

    @Test func aBodyLineMayBeginWithAFigureNumber() throws {
        let lines = ["The left panel of", "Fig. 4 shows the results and the", "background of the search. It ends."]
        #expect(try sentence(around: "results", in: lines) == "The left panel of Fig. 4 shows the results and the background of the search.")
        #expect(try sentence(around: "background", in: lines) == "The left panel of Fig. 4 shows the results and the background of the search.")
        let table = ["The final masses are shown in", "Table I. The spin of the primary is", "constrained to be small. More follows."]
        #expect(try sentence(around: "constrained", in: table) == "The spin of the primary is constrained to be small.")
        #expect(try sentence(around: "masses", in: table) == "The final masses are shown in Table I.")
    }

    @Test func aSentenceMayBeginOnTheFirstLineOfACaption() throws {
        let lines = ["Figure 3: The detector. A wave that passes", "stretches one arm of the detector and shrinks", "the other. The scale is not real."]
        #expect(try sentence(around: "stretches", in: lines) == "A wave that passes stretches one arm of the detector and shrinks the other.")
        #expect(try sentence(around: "wave", in: lines) == "A wave that passes stretches one arm of the detector and shrinks the other.")
    }

    // MARK: Beside formulas

    /// A page drawn piece by piece: text, its place and its runs of a size of their own.
    private struct Drawn {
        var text: String
        var x: CGFloat = 60
        var y: CGFloat
        var size: CGFloat = 16
        /// These letters are set in `other` points, moved by `rise`.
        var part = ""
        var other: CGFloat = 16
        var rise: CGFloat = 0

        var string: NSAttributedString {
            let string = NSMutableAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: size)])
            let range = (text as NSString).range(of: part)
            if range.length > 0 {
                string.addAttributes([.font: NSFont.systemFont(ofSize: other), .baselineOffset: rise], range: range)
            }
            return string
        }

        var end: CGFloat { x + CTLineGetTypographicBounds(CTLineCreateWithAttributedString(string), nil, nil, nil) }
    }

    private func reader(_ pieces: [Drawn]) throws -> Reader {
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let data = NSMutableData()
        let consumer = try #require(CGDataConsumer(data: data))
        let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        for piece in pieces {
            context.textPosition = CGPoint(x: piece.x, y: piece.y)
            CTLineDraw(CTLineCreateWithAttributedString(piece.string), context)
        }
        context.endPDFPage()
        context.closePDF()
        let reader = Reader()
        reader.view.document = try #require(PDFDocument(data: data as Data))
        return reader
    }

    private func middle(of fragment: String, in reader: Reader) throws -> CGPoint {
        let page = try #require(reader.view.document?.page(at: 0))
        let range = ((page.string ?? "") as NSString).range(of: fragment)
        try #require(range.location != NSNotFound)
        let box = try #require(page.selection(for: range)).bounds(for: page)
        return reader.view.convert(CGPoint(x: box.midX, y: box.midY), from: page)
    }

    private func sentence(at fragment: String, in reader: Reader) throws -> String? {
        reader.preview(at: try middle(of: fragment, in: reader))
        reader.expandSentence()
        return reader.sentence == nil ? nil : reader.previewResult?.query
    }

    @Test func aTallSymbolStaysInItsParagraph() throws {
        let r = try reader([
            Drawn(text: "We keep the weights. Timing accuracy is", y: 700),
            Drawn(text: "better than ten \u{2243} units and verified", y: 676, part: "\u{2243}", other: 34),
            Drawn(text: "with an atomic clock. It ends.", y: 652)
        ])
        let whole = "Timing accuracy is better than ten \u{2243} units and verified with an atomic clock."
        for word in ["accuracy", "verified", "atomic"] { #expect(try sentence(at: word, in: r) == whole, "\(word)") }
    }

    @Test func aHeadingIsNotPartOfTheText() throws {
        let r = try reader([
            Drawn(text: "Results of the whole study", y: 706, size: 24),
            Drawn(text: "The light of the lamp is bright and the", y: 676),
            Drawn(text: "room is warm. It ends.", y: 652)
        ])
        #expect(try sentence(at: "lamp", in: r) == "The light of the lamp is bright and the room is warm.")
    }

    /// Two runs that touch and stand a little apart in height: one line of the paragraph.
    @Test func aLineInTwoPiecesIsOneLine() throws {
        let left = Drawn(text: "ular the sum holds. ", y: 676)
        let r = try reader([
            Drawn(text: "Note that the loss is bounded and in", y: 700), left,
            Drawn(text: "Equation (12) differs from", x: left.end, y: 678),
            Drawn(text: "the loss used before. It ends.", y: 652)
        ])
        #expect(try sentence(at: "differs", in: r) == "Equation (12) differs from the loss used before.")
        r.clearQuery()
        r.preview(from: try middle(of: "differs", in: r), to: try middle(of: "loss used", in: r))
        let hit = try #require(r.previewResult)
        #expect(hit.query.hasPrefix("differs from the loss"))
    }

    @Test func aBracketWithoutItsPartnerSwallowsNothing() throws {
        let lines = ["We set p = f(w and go on with it.", "Next, the switch is used. It ends."]
        #expect(try sentence(around: "switch", in: lines) == "Next, the switch is used.")
        let closed = ["The loss (see Fig. 2. It is flat) goes", "down. It ends."]
        #expect(try sentence(around: "loss", in: closed) == "The loss (see Fig. 2. It is flat) goes down.")
    }

    @Test func aSubscriptIsNotPartOfTheWord() throws {
        let r = try reader([Drawn(text: "The covlosst is small", y: 700)])
        r.preview(at: try middle(of: "covloss", in: r))
        #expect(r.previewResult?.query == "covlosst", "one size, one word")
        let below = NSMutableAttributedString(string: "The covloss", attributes: [.font: NSFont.systemFont(ofSize: 16)])
        below.append(NSAttributedString(string: "t", attributes: [.font: NSFont.systemFont(ofSize: 10), .baselineOffset: -3]))
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let data = NSMutableData()
        let consumer = try #require(CGDataConsumer(data: data))
        let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        context.textPosition = CGPoint(x: 60, y: 700)
        CTLineDraw(CTLineCreateWithAttributedString(below), context)
        context.endPDFPage()
        context.closePDF()
        r.view.document = try #require(PDFDocument(data: data as Data))
        r.preview(at: try middle(of: "covloss", in: r))
        #expect(r.previewResult?.query == "covloss")
    }

    @Test func aPressThatFindsNoWordIsRemembered() throws {
        let r = try reader([Drawn(text: "Published in 2000 by them", y: 700)])
        r.preview(at: try middle(of: "2000", in: r))
        #expect(r.previewResult == nil)
        let missed = try #require(r.missed)
        #expect(abs(missed.point.y - 705) < 12 && missed.point.x > 60)
        r.preview(at: try middle(of: "Published", in: r))
        #expect(r.missed == nil && r.previewResult?.query == "Published")
    }
}
