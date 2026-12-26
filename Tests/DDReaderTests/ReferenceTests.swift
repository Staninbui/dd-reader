import Foundation
import Testing
@testable import DDReader

/// What a link leads to, read from the name in the file or from the words around it.
struct ReferenceKindTests {
    @Test(arguments: [
        ("figure.caption.4", ReferenceKind.figure), ("figure.4", .figure), ("subfigure.4.2", .figure), ("Fig3", .figure), ("f0015", .figure),
        ("table.caption.2", .table), ("Tab1", .table), ("t0005", .table), ("algocf.1", .algorithm), ("algorithm.2", .algorithm),
        ("equation.2.3", .equation), ("equation.0.1", .equation), ("Equ7", .equation), ("cite.he2016deep", .citation),
        ("cite.0@he2016deep", .citation), ("CR12", .citation), ("bib7", .citation), ("b0045", .citation),
        ("Hfootnote.3", .footnote), ("Doc-Start-mpfootnote.1", .footnote), ("theorem.2", .passage), ("lemma.1.4", .passage)
    ])
    func namesSayWhatIsThere(_ name: String, _ kind: ReferenceKind) {
        #expect(ReferenceKind(destination: name) == kind)
        #expect(!ReferenceKind.isPlace(destination: name))
    }

    /// There is nothing to look at beside the page.
    @Test(arguments: ["section.3", "subsection.2.1", "appendix.A", "page.12", "chapter.1", "section*.4", "Doc-Start"])
    func placesToGoOnReadingAreNoReferences(_ name: String) {
        #expect(ReferenceKind(destination: name) == nil)
        #expect(ReferenceKind.isPlace(destination: name))
    }

    @Test func wordsSayItWhenTheNameDoesNot() {
        #expect(ReferenceKind(link: "4", before: "as shown in Fig. ") == .figure)
        #expect(ReferenceKind(link: "Figure 4", before: "") == .figure)
        #expect(ReferenceKind(link: "2", before: "see Table ") == .table)
        #expect(ReferenceKind(link: "(3)", before: "by ") == .equation)
        #expect(ReferenceKind(link: "3", before: "from Eq. (") == .equation)
        #expect(ReferenceKind(link: "12", before: "networks [") == .citation)
        #expect(ReferenceKind(link: "[12]", before: "") == .citation)
        #expect(ReferenceKind(link: "7", before: "earlier work [3, 5, ") == .citation)
        #expect(ReferenceKind(link: "2", before: "by Theorem ") == .passage)
        #expect(ReferenceKind(link: "图 4", before: "") == .figure)
        #expect(ReferenceKind(link: "3", before: "结果见表") == .table)
        #expect(ReferenceKind(link: "図2", before: "") == .figure)
        #expect(ReferenceKind(link: "3.2", before: "in Section ") == nil)
        #expect(ReferenceKind(link: "", before: "Figure ") == nil)
    }

    @Test func numbersAreRead() {
        #expect(ReferenceKind.number(in: "Fig. 4") == "4")
        #expect(ReferenceKind.number(in: "(2.1)") == "2.1")
        #expect(ReferenceKind.number(in: "[12]") == "12")
        #expect(ReferenceKind.number(in: "Table A.3") == "A.3")
        #expect(ReferenceKind.number(in: "He et al.") == nil)
    }
}

/// Pages made of lines and dark areas: 612 by 792 points, one column from 72 to 540.
struct ReferenceRegionTests {
    private static let box = CGRect(x: 0, y: 0, width: 612, height: 792)
    private static let sentence = "This is an ordinary line of the running text that goes across the whole column of it"

    /// A line whose top is at `y`.
    private func line(_ text: String, _ y: CGFloat, x: CGFloat = 72, width: CGFloat = 468) -> ReferenceRegion.Line {
        .init(box: CGRect(x: x, y: y - 10, width: width, height: 10), text: text)
    }

    private func text(from y: CGFloat, count: Int, x: CGFloat = 72, width: CGFloat = 468) -> [ReferenceRegion.Line] {
        (0..<count).map { line(Self.sentence, y - CGFloat($0) * 12, x: x, width: width) }
    }

    private func ink(_ dark: [CGRect]) -> InkMap {
        let width = Int(Self.box.width), height = Int(Self.box.height)
        var gray = [UInt8](repeating: 255, count: width * height)
        for rect in dark {
            for row in max(0, height - Int(rect.maxY))..<min(height, height - Int(rect.minY)) {
                for column in max(0, Int(rect.minX))..<min(width, Int(rect.maxX)) { gray[row * width + column] = 0 }
            }
        }
        return InkMap(box: Self.box, width: width, height: height, gray: gray)
    }

    private func find(_ kind: ReferenceKind, _ number: String?, x: CGFloat? = 72, y: CGFloat?, isTop: Bool = false,
                      pages: [[ReferenceRegion.Line]], pictures: [CGRect] = []) -> ReferenceRegion.Found? {
        ReferenceRegion(pageIndex: 0, x: x, y: y, kind: kind, number: number, isTop: isTop,
                        page: { pages.indices.contains($0) ? .init(box: Self.box, lines: pages[$0]) : nil },
                        ink: { index in pages.indices.contains(index) ? self.ink(pages[index].map(\.box) + (index == 0 ? pictures : [])) : nil }).find()
    }

    /// The link of most papers ends at the caption, and the picture stands above it.
    @Test func aFigureIsItsPictureAndItsCaption() throws {
        let picture = CGRect(x: 150, y: 480, width: 300, height: 180)
        let lines = text(from: 740, count: 4) + [line("Figure 4: Accuracy over the number of steps.", 468, x: 180, width: 250)] + text(from: 430, count: 12)
        for y: CGFloat in [468, 470] {
            let found = try #require(find(.figure, "4", y: y, pages: [lines], pictures: [picture]))
            let rect = try #require(found.pieces.first).rect
            #expect(found.pieces.count == 1 && found.label == "4")
            #expect(rect.contains(picture) && rect.contains(CGRect(x: 180, y: 458, width: 250, height: 10)))
            #expect(rect.maxY < 694 && rect.minY > 429, "\(rect)")
        }
        // The point can also be the top of the picture.
        let found = try #require(find(.figure, "4", y: 662, isTop: true, pages: [lines], pictures: [picture]))
        #expect(found.pieces.first?.rect.contains(picture) == true)
    }

    @Test func aTableStandsUnderItsCaption() throws {
        let caption = line("Table 2: Results on both sets.", 690, x: 200, width: 210)
        let cells = (0..<5).flatMap { row in
            (0..<3).map { line("\(row).\($0)", 666 - CGFloat(row) * 14, x: 160 + CGFloat($0) * 120, width: 30) }
        }
        let rules = [CGRect(x: 150, y: 670, width: 310, height: 1), CGRect(x: 150, y: 594, width: 310, height: 1)]
        let lines = text(from: 740, count: 2) + [caption] + cells + text(from: 570, count: 10)
        let found = try #require(find(.table, "2", y: 692, pages: [lines], pictures: rules))
        let rect = try #require(found.pieces.first).rect
        #expect(rect.contains(caption.box) && rules.allSatisfy { rect.contains($0) }, "\(rect)")
        #expect(rect.minY > 569 && rect.maxY < 718, "\(rect)")
    }

    @Test func aFormulaKeepsItsNumberAndLeavesTheText() throws {
        let formula = [line("E = mc^2", 600, x: 260, width: 90), line("(3)", 600, x: 524, width: 16)]
        let lines = text(from: 700, count: 6) + formula + text(from: 576, count: 6)
        let found = try #require(find(.equation, "3", y: 604, pages: [lines]))
        let rect = try #require(found.pieces.first).rect
        #expect(found.label == "3")
        #expect(formula.allSatisfy { rect.contains($0.box) }, "\(rect)")
        #expect(rect.maxY < 630 && rect.minY > 576, "\(rect)")
    }

    private func entries(_ numbers: ClosedRange<Int>, from y: CGFloat) -> [ReferenceRegion.Line] {
        numbers.flatMap { number -> [ReferenceRegion.Line] in
            let top = y - CGFloat(number - numbers.lowerBound) * 30
            return [line("[\(number)] A. Author and B. Author. The title of the paper that is cited here, in full", top),
                    line("words. In Proceedings of the Conference, pages 1 to 10, the year it came out.", top - 12, x: 90, width: 420)]
        }
    }

    @Test func anEntryIsWholeAndAlone() throws {
        let lines = [line("References", 720, width: 60)] + entries(1...10, from: 700)
        // The point is the top of [4].
        let found = try #require(find(.citation, "4", y: 612, pages: [lines]))
        let rect = try #require(found.pieces.first).rect
        #expect(found.pieces.count == 1)
        #expect(rect.contains(CGPoint(x: 80, y: 605)) && rect.contains(CGPoint(x: 100, y: 593)), "\(rect)")
        #expect(rect.maxY <= 618 && rect.minY >= 579, "\(rect)")
    }

    @Test func anEntryGoesOnOnTheNextPage() throws {
        var first = entries(1...20, from: 700)
        // The last entry has its second line on the next page.
        let last = first.removeLast()
        let second = [line(last.text, 720, x: 90, width: 420)] + entries(21...25, from: 706)
        let found = try #require(find(.citation, "20", y: 132, pages: [first, second]))
        #expect(found.pieces.map(\.pageIndex) == [0, 1])
        let rest = try #require(found.pieces.last).rect
        #expect(rest.contains(CGPoint(x: 100, y: 715)) && !rest.contains(CGPoint(x: 80, y: 701)), "\(rest)")
    }

    @Test func aFootnoteIsTheOneThePointIsAt() throws {
        let notes = [line("1 The first note says where the data came from and who collected it.", 120, width: 380),
                     line("2 The second note has a line of its own as well as a longer explanation.", 106, width: 400)]
        let lines = text(from: 740, count: 45) + notes
        let found = try #require(find(.footnote, "2", y: 106, pages: [lines]))
        let rect = try #require(found.pieces.first).rect
        #expect(rect.contains(CGPoint(x: 100, y: 101)) && !rect.contains(CGPoint(x: 100, y: 115)), "\(rect)")
    }

    @Test func aPageThatCantBeReadGivesNothing() {
        #expect(find(.figure, "1", y: 500, pages: []) == nil)
        #expect(find(.citation, "1", y: 500, pages: [[]]) == nil)
    }
}

struct ReferencePlacementTests {
    private let window = CGRect(x: 0, y: 0, width: 900, height: 700)
    private let figure = CGSize(width: 300, height: 180)

    private func place(_ content: CGSize, link: CGRect, scale: CGFloat = 1.2, shrinks: Bool = true,
                       avoiding: [CGRect] = [], in area: CGRect? = nil) -> ReferencePlacement.Choice {
        ReferencePlacement.place(content: content, pageScale: scale, shrinks: shrinks, link: link, line: link.height,
                                 in: area ?? window, avoiding: avoiding)
    }

    @Test func itOpensAboveTheLineInTheSizeOfThePage() {
        let link = CGRect(x: 400, y: 200, width: 40, height: 14)
        let choice = place(figure, link: link)
        #expect(choice.scale == 1.2)
        #expect(choice.frame.minY >= link.maxY + 8 && choice.frame.minY < link.maxY + 10)
        #expect(choice.frame.width == 376 && abs(choice.frame.midX - link.midX) <= 1)
        #expect(window.contains(choice.frame))
    }

    /// Reading goes on below the link: that line stays free as well.
    @Test func belowItLeavesTheNextLineFree() {
        let link = CGRect(x: 400, y: 620, width: 40, height: 14)
        let choice = place(figure, link: link)
        #expect(choice.frame.maxY <= link.minY - 14)
        #expect(choice.scale == 1.2 && window.contains(choice.frame))
    }

    @Test(arguments: Array(stride(from: CGFloat(20), through: 680, by: 60)))
    func theLineWithTheLinkIsNeverCovered(_ y: CGFloat) {
        for size in [figure, CGSize(width: 500, height: 640), CGSize(width: 460, height: 40), CGSize(width: 200, height: 2000)] {
            for shrinks in [true, false] {
                for x: CGFloat in [10, 450, 860] {
                    let link = CGRect(x: x, y: y, width: 30, height: 12)
                    let choice = place(size, link: link, shrinks: shrinks)
                    let line = CGRect(x: 0, y: link.minY, width: 900, height: link.height)
                    #expect(!choice.frame.intersects(line), "\(size) at \(link): \(choice.frame)")
                    #expect(window.contains(choice.frame) && choice.frame.height >= 60)
                }
            }
        }
    }

    @Test func aTallPictureIsMadeSmallerButWordsAreNot() {
        let link = CGRect(x: 400, y: 340, width: 40, height: 14)
        let tall = CGSize(width: 300, height: 400)
        let picture = place(tall, link: link), words = place(tall, link: link, shrinks: false)
        #expect(picture.scale < 1 && picture.scale >= 0.6)
        #expect(abs(tall.height * picture.scale + 40 - picture.frame.height) < 2)
        #expect(words.scale == 1.2 && words.frame.height < tall.height)
    }

    @Test func aWidePictureFitsANarrowPage() {
        let area = CGRect(x: 200, y: 0, width: 420, height: 700)
        let choice = place(CGSize(width: 500, height: 200), link: CGRect(x: 580, y: 200, width: 30, height: 12), in: area)
        #expect(area.contains(choice.frame))
        #expect(500 * choice.scale + 16 <= choice.frame.width + 1)
    }

    @Test func itStepsAsideForTheLookupCardAndTheCompanion() {
        let link = CGRect(x: 400, y: 200, width: 40, height: 14)
        let card = CGRect(x: 420, y: 230, width: 360, height: 190)
        let choice = place(figure, link: link, avoiding: [card])
        #expect(!choice.frame.intersects(card) && window.contains(choice.frame))
        // With no room left for both, the lookup card counts more than the page bar.
        let bar = CGRect(x: 0, y: 14, width: 500, height: 300)
        let both = place(figure, link: link, avoiding: [card, bar])
        #expect(!both.frame.intersects(card))
    }

    @Test func thePointerMayGoFromTheLinkToTheCard() {
        let link = CGRect(x: 400, y: 200, width: 40, height: 14), card = CGRect(x: 250, y: 240, width: 340, height: 200)
        for point in [CGPoint(x: 420, y: 207), CGPoint(x: 420, y: 228), CGPoint(x: 300, y: 300)] {
            #expect(ReferencePlacement.holds(point, link: link, card: card))
        }
        for point in [CGPoint(x: 420, y: 180), CGPoint(x: 260, y: 220), CGPoint(x: 700, y: 300)] {
            #expect(!ReferencePlacement.holds(point, link: link, card: card))
        }
    }

    @Test func aPinnedCardStaysInTheWindow() {
        let card = CGRect(x: 800, y: 650, width: 300, height: 200)
        #expect(window.contains(ReferencePlacement.kept(card, in: window)))
        let small = CGRect(x: 0, y: 0, width: 260, height: 160)
        #expect(small.contains(ReferencePlacement.kept(card, in: small)))
        let fine = CGRect(x: 100, y: 100, width: 300, height: 200)
        #expect(ReferencePlacement.kept(fine, in: window) == fine)
    }

    @Test func pinnedCardsBecomeSmallerWithTheWindowAndGrowBack() {
        let homes = [CGRect(x: 60, y: 420, width: 640, height: 240), CGRect(x: 240, y: 60, width: 600, height: 300)]
        #expect(ReferencePlacement.arranged(homes, in: window).map(\.frame) == homes)
        #expect(ReferencePlacement.arranged(homes, in: window).map(\.scale) == [1, 1])

        let narrow = CGRect(x: 0, y: 0, width: 520, height: 700)
        let cards = ReferencePlacement.arranged(homes, in: narrow)
        for (card, home) in zip(cards, homes) {
            #expect(narrow.contains(card.frame) && card.scale < 1)
            // The paper still fits between the edges, and keeps its shape.
            #expect((home.width - 16) * card.scale <= card.frame.width - 16 + 0.5)
            #expect(abs((home.height - 40) * card.scale + 40 - card.frame.height) <= 1)
        }
        // Whatever the window did in between, the cards are where the reader left them.
        #expect(ReferencePlacement.arranged(homes, in: window).map(\.frame) == homes)
    }

    @Test(arguments: [(520.0, 700.0), (420.0, 500.0), (700.0, 420.0), (520.0, 380.0)])
    func theButtonsOfAPinnedCardAreNeverCovered(_ width: Double, _ height: Double) {
        let homes = [CGRect(x: 40, y: 380, width: 420, height: 260), CGRect(x: 480, y: 360, width: 400, height: 290)]
        let area = CGRect(x: 0, y: 0, width: width, height: height)
        let cards = ReferencePlacement.arranged(homes, in: area).map(\.frame)
        let top = CGRect(x: cards[0].minX, y: cards[0].maxY - 32, width: cards[0].width, height: 32)
        #expect(!top.intersects(cards[1]), "\(cards)")
        #expect(cards.allSatisfy(area.contains))
        // Cards the reader laid over each other are left alone while there is room.
        let stacked = [homes[0], homes[0].offsetBy(dx: 20, dy: 10)]
        #expect(ReferencePlacement.arranged(stacked, in: window).map(\.frame) == stacked)
    }
}
