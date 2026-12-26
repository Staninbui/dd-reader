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
}
