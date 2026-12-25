import AppKit
import PDFKit
import Testing
@testable import DDReader

/// Titles, people and files below are made up.
@Suite(.exclusive)
struct LibraryIdentityTests {
    private func page(_ lines: [(String, Double)], from top: Double = 0.1) -> [PageLine] {
        lines.enumerated().map { PageLine(text: $0.element.0, height: $0.element.1, top: top + Double($0.offset) * 0.03) }
    }

    @Test func paperIsNamedByItsFirstPageAndNotByItsFile() {
        let text = """
        arXiv:2503.01234v2 [cs.CL] 3 Mar 2025
        Sparse Routing for Long-
        Context Reading Models
        Mika Okada1, Per Lindqvist2, and Asha Rao1
        1University of Somewhere
        Abstract
        We study reading models.
        """
        let facts = DocumentFacts(pageCount: 19, lines: page([
            ("Sparse Routing for Long-", 17), ("Context Reading Models", 17),
            ("Mika Okada1, Per Lindqvist2, and Asha Rao1", 11), ("1University of Somewhere", 9),
            ("Abstract", 11), ("We study reading models.", 10)
        ]), earlyText: text)
        let found = DocumentIdentity.identify(facts, fileName: "2503.01234v2.pdf", currentYear: 2026)
        #expect(found.kind == .paper)
        #expect(found.title == "Sparse Routing for Long-Context Reading Models")
        #expect(found.authors == ["Mika Okada", "Per Lindqvist", "Asha Rao"])
        #expect(found.year == 2025)
        #expect(found.text?.contains("We study reading models.") == true)
    }

    @Test func journalNameAboveTheTitleIsNotTheTitle() {
        let lines = page([("PLUME", 30), ("How Children Learn to Skim:", 16), ("An Eye-Tracking Study", 16), ("Haruno Seki, Luc Petit", 11)])
        #expect(DocumentIdentity.titleLines(in: lines) == [1, 2])
    }

    @Test func shortTitleAboveItsAuthorsIsTheTitle() {
        let lines = page([("Concordance", 17), ("Terry Marsh, Lena Osei", 12), ("February 13, 2024", 12), ("We compare two measurements.", 10)])
        #expect(DocumentIdentity.titleLines(in: lines) == [0])
    }

    @Test func piecesOfOneLineArePutBackTogether() {
        let sheet = CGRect(x: 0, y: 0, width: 612, height: 792)
        func piece(_ text: String, x: Double, width: Double, y: Double, size: Double) -> LinePiece {
            LinePiece(text: text, box: CGRect(x: x, y: y, width: width, height: size * 1.3), size: size)
        }
        // Cut inside words, as PDFKit does with files printed from a browser; a lone letter counts too.
        let pieces = [
            piece("a", x: 20, width: 7, y: 700, size: 20), // one letter of a stamp in the margin
            piece("Why Re", x: 100, width: 70, y: 700, size: 20), piece("a", x: 170.4, width: 10, y: 700, size: 20),
            piece("ders", x: 180.2, width: 42, y: 700, size: 20), piece("Reread:", x: 227, width: 70, y: 700, size: 20),
            piece("Backtracking in PDFs", x: 100, width: 200, y: 670, size: 20),
            piece("Nora Solberg", x: 100, width: 70, y: 640, size: 12), piece("1", x: 170, width: 4, y: 647, size: 7),
            piece("Kei Yamane", x: 300, width: 60, y: 640, size: 12) // a second column of names
        ]
        let lines = PageLine.assemble(pieces, on: sheet)
        #expect(lines.map(\.text) == ["Why Readers Reread:", "Backtracking in PDFs", "Nora Solberg1", "Kei Yamane"])
        #expect(lines.map(\.height) == [20, 20, 12, 12])
        let found = DocumentIdentity.identify(DocumentFacts(pageCount: 11, lines: lines, earlyText: "Abstract\nReaders go back."), fileName: "chi22-0417.pdf")
        #expect(found.title == "Why Readers Reread: Backtracking in PDFs")
        #expect(found.authors == ["Nora Solberg", "Kei Yamane"])

        // Everything at size 1: the boxes tell the title from the rest.
        let scaled = PageLine.assemble([
            LinePiece(text: "Column Stores", box: CGRect(x: 100, y: 700, width: 200, height: 26), size: 1),
            LinePiece(text: "We measure them.", box: CGRect(x: 100, y: 660, width: 120, height: 13), size: 1)
        ], on: sheet)
        #expect(scaled.map(\.height) == [26, 13])
    }

    /// Pieces and places as PDFKit gave them for two files printed from a browser: a letter comes after
    /// its right-hand neighbour, and the end of a line after the line below.
    @Test func piecesInAnyOrderBecomeTheRightLines() {
        let sheet = CGRect(x: 0, y: 0, width: 458.9, height: 594)
        func row(_ y: Double, _ size: Double, _ parts: [(String, Double, Double)]) -> [LinePiece] {
            parts.map { LinePiece(text: $0.0, box: CGRect(x: $0.1, y: y, width: $0.2 - $0.1, height: size), size: size) }
        }
        var first = row(505.3, 15.7, [("Why Re", 78.5, 139.7), ("a", 139.6, 148.8), ("ders Rere", 148.8, 225), ("d: B", 234.1, 264.9)])
        first += row(505.3, 15.7, [("a", 224.9, 234.1), ("a", 264.9, 274.1), ("cktra", 274.1, 315.8)])
        first += row(485.1, 15.7, [("Technic", 168.7, 231.9), ("al PDFs", 231.9, 290.3)])
        first += row(505.3, 15.7, [("cking in", 315.8, 380.5)])
        first += row(462.8, 9, [("Nora Solberg, Kei Y", 172.5, 257.6), ("a", 256.8, 261.9), ("m", 261.8, 270.6)])
        first += row(448.9, 7.5, [("Ex", 193.9, 203), ("a", 203, 207.1), ("mple University", 207.1, 265.1)])
        first += row(462.8, 9, [("ne", 275.6, 286.4), ("a", 270.6, 275.6)])
        var second = row(505.3, 15.7, [("Sp", 130.1, 149.9), ("arse Routing for Long-", 149.9, 328.9)])
        second += row(485.1, 15.7, [("Context Re", 132.6, 219.5), ("a", 219.4, 228.6), ("ding Models", 228.6, 326.4)])
        second += row(460.5, 9, [("Mik", 142.4, 159.6), ("Ok", 166.9, 179.3), ("d", 184.3, 189.9), ("a", 159.6, 164.6)])
        second += row(460.5, 9, [("a", 179.3, 184.3), ("a", 189.9, 194.9), ("1, Per Lindqvist2, Ash", 194.9, 288.4)])
        second += row(446.6, 7.5, [("University of Somewhere", 183.8, 275.2)])
        second += row(460.5, 9, [("R", 295.7, 302.1), ("o1", 307.1, 316.6), ("a", 288.4, 293.4), ("a", 302.1, 307.1)])

        let expected: [(pieces: [LinePiece], lines: [String], title: String, authors: [String])] = [
            (first, ["Why Readers Reread: Backtracking in", "Technical PDFs", "Nora Solberg, Kei Yamane", "Example University"],
             "Why Readers Reread: Backtracking in Technical PDFs", ["Nora Solberg", "Kei Yamane"]),
            (second, ["Sparse Routing for Long-", "Context Reading Models", "Mika Okada1, Per Lindqvist2, Asha Rao1", "University of Somewhere"],
             "Sparse Routing for Long-Context Reading Models", ["Mika Okada", "Per Lindqvist", "Asha Rao"])
        ]
        for (index, sample) in expected.enumerated() {
            // As they came, and in two other orders.
            let backwards: [LinePiece] = sample.pieces.reversed()
            let byText: [LinePiece] = sample.pieces.sorted { $0.text < $1.text }
            let orders: [[LinePiece]] = [sample.pieces, backwards, byText]
            for pieces in orders {
                let lines = PageLine.topDown(PageLine.assemble(pieces, on: sheet))
                #expect(lines.map(\.text) == sample.lines, "\(index)")
                let facts = DocumentFacts(pageCount: 12, lines: lines, earlyText: "Abstract")
                let found = DocumentIdentity.identify(facts, fileName: "p1.pdf")
                #expect(found.title == sample.title)
                #expect(found.authors == sample.authors)
            }
        }
    }

    @Test func storedTitleCountsOnlyWhenItIsReal() {
        for junk in ["Microsoft Word - draft_v3.doc", "untitled", "main.dvi", "1-s2.0-S0893608020301234-main", "2309.04411"] {
            #expect(DocumentIdentity.isJunk(title: junk, fileName: "x"), "\(junk)")
        }
        for real in ["Memory Bandwidth Ceilings in Column Stores", "多模态检索中的弱对齐问题", "Quiet Software"] {
            #expect(!DocumentIdentity.isJunk(title: real, fileName: "x"), "\(real)")
        }
    }

    @Test func fileNamesPeopleTypedAreUsedForBooks() {
        #expect(DocumentIdentity.isMeaningful(fileName: "Designing Quiet Software"))
        #expect(DocumentIdentity.isMeaningful(fileName: "海岸线上的数学"))
        for name in ["main-final(3)", "2503.01234v2", "download (7)", "p1187", "3583780", "paper_camera_ready"] {
            #expect(!DocumentIdentity.isMeaningful(fileName: name), "\(name)")
        }
        let facts = DocumentFacts(pageCount: 264, lines: page([("ISBN 978-0-00-000000-0", 9)]), earlyText: "Copyright © 2019–2021 Mara Ellison\nISBN 978-0-00-000000-0")
        let book = DocumentIdentity.identify(facts, fileName: "designing_quiet_software.pdf", currentYear: 2026)
        #expect(book.kind == .book)
        #expect(book.title == "designing quiet software")
        #expect(book.year == 2021)
    }

    @Test func chineseAndJapanesePapersAreRecognized() {
        let facts = DocumentFacts(pageCount: 12, lines: page([("多模态检索中的弱对齐问题", 18), ("沈知远 陈立 周念安", 11), ("摘要 本文讨论", 10)]),
                                  earlyText: "2024 年 3 月\n多模态检索中的弱对齐问题\n沈知远 陈立 周念安\n摘 要 本文讨论弱对齐。")
        let found = DocumentIdentity.identify(facts, fileName: "S1000-9825-24.pdf", currentYear: 2026)
        #expect(found.kind == .paper)
        #expect(found.title == "多模态检索中的弱对齐问题")
        #expect(found.authors == ["沈知远", "陈立", "周念安"])
        #expect(found.year == 2024)
    }

    @Test func formsAndSlidesAreNeitherBooksNorPapers() {
        #expect(DocumentIdentity.kind(of: DocumentFacts(pageCount: 2, hasForm: true), fileName: "form.pdf") == .other)
        #expect(DocumentIdentity.kind(of: DocumentFacts(pageCount: 180, landscape: true), fileName: "lec04.pdf") == .other)
        #expect(DocumentIdentity.kind(of: DocumentFacts(pageCount: 300), fileName: "a.pdf") == .book)
        #expect(DocumentIdentity.kind(of: DocumentFacts(pageCount: 6), fileName: "a.pdf") == .other)
    }

    @Test func linesUnderATitleAreNotAlwaysPeople() {
        let slides = DocumentFacts(pageCount: 12, lines: page([("分布式系统", 40), ("第 4 讲 · 一致性", 24)]), earlyText: "分布式系统\n第 4 讲 · 一致性", landscape: true)
        #expect(DocumentIdentity.identify(slides, fileName: "lec04.pdf", currentYear: 2026).authors.isEmpty)
        // A cover that breaks the title across lines of its own.
        let cover = DocumentFacts(pageCount: 130, lines: page([("The Lantern", 60), ("Compiler Book", 40), ("Tess Brightwater", 26)]), earlyText: "ISBN 978-0-00-000003-1")
        #expect(DocumentIdentity.identify(cover, fileName: "The Lantern Compiler Book.pdf", currentYear: 2026).authors == ["Tess Brightwater"])
    }

    @Test func addressesAndSentencesAreNotPeople() {
        for line in ["Department of Computing, Some University", "mika@example.org", "We present a new method", "Mayo Clinic"] {
            #expect(DocumentIdentity.names(in: line).isEmpty, "\(line)")
        }
        #expect(DocumentIdentity.names(in: "Mark A. van de Wiel∗, Achim Novák†") == ["Mark A. van de Wiel", "Achim Novák"])
    }
}

@Suite(.exclusive)
struct LibraryQueryTests {
    private let day = Date(timeIntervalSince1970: 1_800_000_000)

    private func entry(_ title: String, _ kind: LibraryKind, authors: [String] = [], year: Int? = nil, page: Int? = nil, pages: Int = 100,
                       days: Double = 0, text: String? = nil, notes: String = "", collections: [String] = [], file: String = "a.pdf") -> LibraryEntry {
        LibraryEntry(item: DDReader.LibraryItem(fingerprint: title, fileName: file, path: "/tmp/\(title).pdf", addedAt: day.addingTimeInterval(-1e7),
                                       pageCount: pages, indexVersion: 1, title: title, authors: authors, year: year, kind: kind, text: text,
                                       collections: collections, page: page, openedAt: page == nil ? nil : day.addingTimeInterval(-days * 86400)),
                     noteCount: notes.isEmpty ? 0 : 1, noteText: notes)
    }

    private var shelf: [LibraryEntry] {
        [entry("海岸线上的数学", .book, authors: ["林若川"], page: 31, days: 0),
         entry("Designing Quiet Software", .book, authors: ["Mara Ellison"], page: 99, days: 3, text: "a chapter on reading surfaces"),
         entry("Sparse Routing for Reading Models", .paper, authors: ["Mika Okada"], year: 2025, page: 10, days: 1, collections: ["模型"], file: "2503.01234v2.pdf"),
         entry("How Children Learn to Skim", .paper, authors: ["Haruno Seki"], year: 2021, text: "eye movements during silent reading"),
         entry("Column Stores", .paper, authors: ["Eva Novák"], year: 2023, page: 1, days: 9, notes: "和 Haruno 的 reading 实验结论相反"),
         entry("分布式系统 第 4 讲", .other, page: 4, days: 5, file: "lec04.pdf")]
    }

    @Test func progressFollowsThePageAndTheMark() {
        var item = shelf[0].item
        #expect(item.progress == .reading && abs(item.fraction - 0.32) < 0.001)
        item.page = 99
        #expect(item.progress == .finished)
        item.mark = .unread
        item.markedAt = day.addingTimeInterval(60)
        #expect(item.progress == .unread)
        // Reading on after marking it unread counts again.
        item.openedAt = day.addingTimeInterval(120)
        item.page = 5
        #expect(item.progress == .reading)
        item.mark = .finished
        #expect(item.progress == .finished && item.fraction == 1)
    }

    @Test func shelfAndProgressNarrowTogetherAndCountsSayWhatAClickBrings() {
        var query = LibraryQuery(shelf: .kind(.paper))
        let papers = query.run(on: shelf, collections: ["模型", "空的"])
        #expect(papers.matches.count == 3)
        #expect(papers.filterCounts[.unread] == 1 && papers.filterCounts[.reading] == 2 && papers.filterCounts[.noted] == 1)
        #expect(papers.shelfCounts[.all] == 6 && papers.shelfCounts[.collection("空的")] == 0)
        query.filter = .unread
        let unread = query.run(on: shelf)
        #expect(unread.matches.map(\.entry.item.shownTitle) == ["How Children Learn to Skim"])
        #expect(unread.shelfCounts[.kind(.book)] == nil && unread.shelfCounts[.kind(.paper)] == 1)
    }

    @Test func continueReadingShowsTheLatestThreeOnlyOnTheFullShelf() {
        let all = LibraryQuery().run(on: shelf)
        #expect(all.continueReading.map(\.item.shownTitle) == ["海岸线上的数学", "Sparse Routing for Reading Models", "分布式系统 第 4 讲"])
        #expect(LibraryQuery().run(on: Array(shelf.prefix(4))).continueReading.isEmpty)
        #expect(LibraryQuery(shelf: .kind(.book)).run(on: shelf).continueReading.isEmpty)
    }

    @Test func searchCoversEveryFieldAndSaysWhereItFoundTheWords() throws {
        let found = LibraryQuery(words: "reading").run(on: shelf)
        #expect(found.matches.count == 4)
        // Title first, then the note, then the first pages.
        #expect(found.matches[0].entry.item.shownTitle == "Sparse Routing for Reading Models" && found.matches[0].hit == nil)
        #expect(found.matches[1].hit?.source == .notes)
        #expect(found.matches[2].hit?.source == .text && found.matches[3].hit?.source == .text)

        let both = LibraryQuery(words: "haruno reading").run(on: shelf)
        #expect(both.matches.map(\.entry.item.shownTitle) == ["How Children Learn to Skim", "Column Stores"])
        #expect(try #require(both.matches[1].hit).snippet.contains("实验结论相反"))
        #expect(LibraryQuery(words: "2503.01234").run(on: shelf).matches.first?.hit?.source == .fileName)
        #expect(LibraryQuery(words: "novak 2023").run(on: shelf).matches.count == 1)
        #expect(LibraryQuery(words: "ＮＯＶＡＫ").run(on: shelf).matches.count == 1)
        #expect(LibraryQuery(words: "海岸").run(on: shelf).matches.count == 1)
        #expect(LibraryQuery(words: "nowhere").run(on: shelf).matches.isEmpty)
    }

    @Test func searchInsideAShelfKnowsWhatIsElsewhere() {
        let result = LibraryQuery(shelf: .kind(.other), words: "reading").run(on: shelf)
        #expect(result.matches.isEmpty && result.matchesEverywhere == 4)
        #expect(result.shelfCounts[.kind(.paper)] == 3)
    }

    @Test func sortingPutsMissingDetailsLast() {
        let byYear = LibraryQuery.sorted(shelf, by: .year).map(\.item.shownYear)
        #expect(byYear.prefix(3) == [2025, 2023, 2021] && byYear.last == .some(nil))
        #expect(LibraryQuery.sorted(shelf, by: .author).last?.item.shownTitle == "分布式系统 第 4 讲")
        #expect(LibraryQuery.sorted(shelf, by: .recent).first?.item.shownTitle == "海岸线上的数学")
    }

    @Test func snippetKeepsTheWordAndMarksIt() throws {
        let text = String(repeating: "before ", count: 20) + "Eye\nMovements" + String(repeating: " after", count: 40)
        let quote = try #require(LibraryQuery.snippet(of: "movements", in: text))
        #expect(quote.hasPrefix("…") && quote.hasSuffix("…") && quote.contains("Eye Movements"))
        #expect(LibraryQuery.highlights(of: ["movements", "eye"], in: quote).count == 2)
    }

    @Test func fiveHundredFilesAreSearchedQuickly() {
        let body = String(repeating: "silent reading of long technical documents and their figures ", count: 60)
        let many = (0..<500).map { entry("Paper number \($0)", .paper, authors: ["Person \($0)"], text: body) }
        let clock = ContinuousClock()
        let time = clock.measure { _ = LibraryQuery(words: "figures person 499").run(on: many) }
        #expect(time < .milliseconds(600), "took \(time)")
    }
}

@MainActor
@Suite(.exclusive)
struct LibraryStoreTests {
    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("DD-library-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func store(in folder: URL) -> LibraryStore {
        let store = LibraryStore(storageURL: folder.appendingPathComponent("library.json"), coverDirectory: folder.appendingPathComponent("covers"))
        store.saveDelay = 0.01
        return store
    }

    /// One page with lines of given sizes, then empty pages.
    private func makePDF(_ lines: [(String, CGFloat)], pages: Int = 1, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
        for page in 0..<pages {
            context.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            var y: CGFloat = 720
            for (text, size) in page == 0 ? lines : [("Page \(page + 1)", 11)] {
                (text as NSString).draw(at: CGPoint(x: 60, y: y - size), withAttributes: [.font: NSFont(name: "Helvetica", size: size) as Any])
                y -= size * 1.5
            }
            NSGraphicsContext.restoreGraphicsState()
            context.endPDFPage()
        }
        context.closePDF()
    }

    private let paper: [(String, CGFloat)] = [
        ("Memory Bandwidth Ceilings", 20), ("in Column Stores", 20), ("Eva Novak, Ravi Iyer", 12), ("Abstract", 12), ("We measure column stores.", 10)
    ]

    private func record(_ name: String, fingerprint: String, path: String, page: Int = 3, at date: Date = Date(timeIntervalSince1970: 1_800_000_000)) -> ReadingRecord {
        ReadingRecord(id: UUID(), fingerprint: fingerprint, displayName: name, lastPath: path, bookmarkData: nil, pageCount: 10,
                      location: ReadingLocation(pageIndex: page, pointX: 0, pointY: 0, fractionX: 0.5, fractionY: 0.5, scale: 1,
                                                fitsWidth: true, chapterY: nil, anchor: nil), lastOpenedAt: date)
    }

    @Test func historyMovesInAndClearingItKeepsTheLibrary() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = store(in: folder)
        library.load()
        library.sync(with: [record("a.pdf", fingerprint: "A", path: "/x/a.pdf"), record("b.pdf", fingerprint: "B", path: "/x/b.pdf")])
        #expect(library.items.count == 2)
        let id = try #require(library.item(fingerprint: "A")?.id)
        library.setDetails(title: "我的标题", authors: "甲，乙", year: "2020", for: id)
        library.sync(with: [])
        #expect(library.items.count == 2 && library.item(id)?.page == 3)

        // New content under the same path is the same item; what was typed stays.
        library.sync(with: [record("a.pdf", fingerprint: "A2", path: "/x/a.pdf", page: 5, at: Date(timeIntervalSince1970: 1_800_000_100))])
        let item = try #require(library.item(id))
        #expect(item.fingerprint == "A2" && item.page == 5 && item.shownTitle == "我的标题" && item.shownAuthors == ["甲", "乙"])
        #expect(item.indexVersion == 0 && library.items.count == 2)

        library.flush()
        let again = store(in: folder)
        again.load()
        #expect(again.items.map(\.id) == library.items.map(\.id))
        #expect(again.item(id)?.shownYear == 2020)
    }

    @Test func damagedLibraryIsKeptAsideAndFilledAgain() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = store(in: folder)
        try Data("{ not json".utf8).write(to: library.storageURL)
        library.load()
        #expect(library.items.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).contains { $0.contains("unreadable") })
        library.sync(with: [record("a.pdf", fingerprint: "A", path: "/x/a.pdf")])
        #expect(library.items.count == 1)
    }

    @Test func folderBecomesACollectionAndCopiesBecomeOneEntry() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("数据库")
        let first = source.appendingPathComponent("3583780.pdf")
        try makePDF(paper, pages: 3, to: first)
        try FileManager.default.copyItem(at: first, to: source.appendingPathComponent("download (7).pdf"))
        try makePDF([("Lantern", 40), ("ISBN 978-0-00-000000-0", 9)], pages: 120, to: source.appendingPathComponent("The Lantern Compiler Book.pdf"))
        try Data("no".utf8).write(to: source.appendingPathComponent("broken.pdf"))

        let library = store(in: folder)
        library.load()
        library.add([source])
        try await waitUntil { library.total == 4 && library.remaining == 0 }
        #expect(library.items.count == 2)
        #expect(library.collections == ["数据库"])
        #expect(library.unreadable == ["broken.pdf"])
        library.forgetUnreadable()
        #expect(library.unreadable.isEmpty)
        let found = try #require(library.items.first { $0.kind == .paper })
        #expect(found.title == "Memory Bandwidth Ceilings in Column Stores")
        #expect(found.authors == ["Eva Novak", "Ravi Iyer"])
        #expect(found.progress == .unread && found.collections == ["数据库"])
        let book = try #require(library.items.first { $0.kind == .book })
        #expect(book.title == "The Lantern Compiler Book")

        library.needCover(book.id)
        let cover = LibraryFiles.coverURL(for: book.fingerprint, in: library.coverDirectory)
        try await waitUntil { FileManager.default.fileExists(atPath: cover.path) }
        let image = try #require(LibraryFiles.readCover(at: cover))
        #expect(image.width == 420 && abs(image.height - 543) <= 2)
    }

    /// The words and their places must come from the same source: in PDFKit the page's text counts line
    /// breaks and its glyph boxes don't, so every line above a title used to shift the cut by one letter.
    @Test func linesKeepEveryLetterHoweverManyStandAbove() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("main.pdf")
        let wanted: [(String, CGFloat)] = [
            ("Journal of Invented Reading Research, Vol. 4, 2021", 9), ("Received in March, printed in June", 9),
            ("How Children Learn to Skim:", 20), ("An Eye-Tracking Study", 20), ("Haruno Seki, Luc Petit", 12),
            ("Abstract", 12), ("We record eye movements of 48 children.", 10)
        ]
        try makePDF(wanted, pages: 3, to: url)
        let facts = try #require(LibraryFiles.facts(of: url))
        let texts = wanted.map { $0.0 }
        #expect(facts.lines.map(\.text) == texts)
        #expect(facts.earlyText.contains("How Children Learn to Skim:\nAn Eye-Tracking Study"))
        let found = DocumentIdentity.identify(facts, fileName: "main-final(3).pdf")
        #expect(found.title == "How Children Learn to Skim: An Eye-Tracking Study")
        #expect(found.authors == ["Haruno Seki", "Luc Petit"])
    }

    @Test func movedFileIsFollowedAndDeletedFileIsShownAsMissing() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = folder.appendingPathComponent("in/one.pdf"), second = folder.appendingPathComponent("in/two.pdf")
        try makePDF(paper, to: first)
        try makePDF([("Second", 20)], to: second)
        let library = store(in: folder)
        library.add([first, second])
        try await waitUntil { library.total == 2 && library.remaining == 0 }
        let moved = folder.appendingPathComponent("elsewhere.pdf")
        try FileManager.default.moveItem(at: first, to: moved)
        try FileManager.default.removeItem(at: second)
        library.checkFiles()
        try await waitUntil { !library.missing.isEmpty }
        #expect(library.items.contains { $0.fileName == "elsewhere.pdf" })
        #expect(library.missing.count == 1)
    }

    @Test func removingLeavesTheFileAndRelinkingMergesTwins() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("a.pdf")
        try makePDF(paper, to: file)
        let library = store(in: folder)
        library.sync(with: [record("old.pdf", fingerprint: "OLD", path: "/gone/old.pdf"), record("a.pdf", fingerprint: "NEW", path: file.path, page: 7)])
        let old = try #require(library.item(fingerprint: "OLD")?.id)
        library.setDetails(title: "留着的标题", authors: "", year: "", for: old)
        library.relink(old, to: file, fingerprint: "NEW")
        #expect(library.items.count == 1)
        #expect(library.item(old)?.shownTitle == "留着的标题" && library.item(old)?.page == 7)
        library.remove([old])
        #expect(library.items.isEmpty && FileManager.default.fileExists(atPath: file.path))
    }

    @Test func collectionsRenameAndDisappearWithoutTheirFiles() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = store(in: folder)
        library.sync(with: [record("a.pdf", fingerprint: "A", path: "/x/a.pdf")])
        let id = try #require(library.items.first?.id)
        #expect(library.addCollection("  睡前读 ") == "睡前读")
        #expect(library.addCollection("  ") == nil)
        library.setCollection("睡前读", contains: true, for: [id])
        library.renameCollection("睡前读", to: "周末读")
        #expect(library.item(id)?.collections == ["周末读"] && library.collections == ["周末读"])
        library.removeCollection("周末读")
        #expect(library.items.count == 1 && library.item(id)?.collections == [])
    }

    // MARK: The page itself

    private func makeView(_ library: LibraryStore, size: CGSize = CGSize(width: 1100, height: 760)) throws -> (LibraryView, NSWindow, UserDefaults) {
        _ = NSApplication.shared
        let defaults = try #require(UserDefaults(suiteName: "DDReader.LibraryTests.\(UUID().uuidString)"))
        let view = LibraryView(store: library, notes: nil, welcome: WelcomeView(openTarget: NSObject(), openAction: #selector(NSObject.copy)), defaults: defaults)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        view.frame = CGRect(origin: .zero, size: size)
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        return (view, window, defaults)
    }

    private func filled(_ folder: URL) -> LibraryStore {
        let library = store(in: folder)
        library.sync(with: (0..<8).map { record("file\($0).pdf", fingerprint: "F\($0)", path: "/x/file\($0).pdf", page: $0,
                                                 at: Date(timeIntervalSince1970: 1_800_000_000 + Double($0))) })
        library.setKind(.paper, for: Set(library.items.prefix(3).map(\.id)))
        library.setKind(.book, for: Set(library.items.dropFirst(3).map(\.id)))
        return library
    }

    @Test func papersOpenAsAListAndTheChoiceIsRememberedPerShelf() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (view, window, _) = try makeView(filled(folder))
        defer { window.close() }
        #expect(view.mode == .grid)
        #expect(view.collectionView.numberOfItems(inSection: 0) == 3)
        // Eight files and the place to drop more.
        #expect(view.collectionView.numberOfItems(inSection: 1) == 9)
        view.choose(shelf: .kind(.paper))
        #expect(view.mode == .list && view.collectionView.numberOfItems(inSection: 1) == 3)
        #expect(view.headerTitle == "论文" && view.headerDetail == "3 个")
        view.modeControl.selectedSegment = 0
        view.modeControl.sendAction(view.modeControl.action, to: view.modeControl.target)
        #expect(view.mode == .grid)
        view.choose(shelf: .kind(.book))
        #expect(view.mode == .grid)
        view.choose(shelf: .kind(.paper))
        #expect(view.mode == .grid)
    }

    @Test func searchingListsTheMatchesAndReturnOpensTheFirst() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (view, window, _) = try makeView(filled(folder))
        defer { window.close() }
        // The system has a LibraryItem too, so the module is named here.
        var opened: DDReader.LibraryItem?
        view.onOpen = { opened = $0 }
        view.search(for: "file6")
        #expect(view.mode == .list && view.result.matches.count == 1 && view.headerTitle == "找到 1 个")
        #expect(view.control(view.searchField, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:))))
        #expect(opened?.fileName == "file6.pdf")
        view.search(for: "")
        #expect(view.mode == .grid)
    }

    @Test func narrowWindowFoldsTheColumnAwayAndEverythingStaysInside() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (view, window, _) = try makeView(filled(folder), size: CGSize(width: 520, height: 420))
        defer { window.close() }
        #expect(view.sidebar.isHidden)
        #expect(view.searchField.frame.width >= 100)
        for control in [view.searchField, view.modeControl] as [NSView] { #expect(view.bounds.contains(control.frame)) }
        view.setFrameSize(CGSize(width: 1200, height: 800))
        view.needsLayout = true
        view.layoutSubtreeIfNeeded()
        #expect(!view.sidebar.isHidden && view.sortMenu.isHidden == false)
        #expect(view.searchField.frame.minX > LibrarySidebar.width)

        // What is left beside DD助手 in the smallest window: nothing lies over anything else.
        for width in [240, 300, 360, 430] as [CGFloat] {
            view.setFrameSize(CGSize(width: width, height: 320))
            view.needsLayout = true
            view.layoutSubtreeIfNeeded()
            #expect(view.searchField.frame.width >= 100, "at \(width)")
            let shown = view.subviews.filter { ($0 is NSControl) && !$0.isHidden && $0.frame.maxY < 100 && $0.frame.width > 0 }
            for (index, one) in shown.enumerated() {
                #expect(view.bounds.contains(one.frame), "at \(width)")
                for other in shown.dropFirst(index + 1) { #expect(!one.frame.intersects(other.frame), "at \(width)") }
            }
        }
    }

    @Test func menuActsOnTheFileUnderThePointer() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = filled(folder)
        let (view, window, _) = try makeView(library)
        defer { window.close() }
        let id = try #require(library.item(fingerprint: "F5")?.id)
        let menu = try #require(view.menu(for: id))
        #expect(menu.items.map(\.title).contains("编辑标题和作者…") && menu.items.last?.title == "从书库移除…")
        let done = try #require(menu.items.firstIndex { $0.title == "标为读完" })
        menu.performActionForItem(at: done)
        #expect(library.item(id)?.progress == .finished)
        let kinds = try #require(menu.items.first { $0.title == "类型" }?.submenu)
        #expect(kinds.items.map(\.state) == [.on, .off, .off])
        kinds.performActionForItem(at: 1)
        #expect(library.item(id)?.shownKind == .paper)
    }

    @Test func emptyLibraryWelcomesAndSymbolsExist() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (view, window, _) = try makeView(store(in: folder))
        defer { window.close() }
        #expect(view.sidebar.isHidden && view.searchField.isHidden)
        for name in LibraryKind.allCases.map(\.symbol) + LibraryFilter.allCases.map(\.symbol) + ["square.grid.2x2", "list.bullet", "folder", "plus", "books.vertical"] {
            #expect(NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil, "missing SF Symbol \(name)")
        }
    }

    /// Writes pictures of the page for a look by eye: DDREADER_LIBRARY_SHOTS=folder.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["DDREADER_LIBRARY_SHOTS"] != nil))
    func drawsPicturesOfTheLibrary() throws {
        let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["DDREADER_LIBRARY_SHOTS"] ?? "")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (view, window, _) = try makeView(filled(folder))
        defer { window.close() }
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            window.appearance = NSAppearance(named: appearance)
            for (part, shelf) in [("all", LibraryShelf.all), ("papers", .kind(.paper))] {
                view.choose(shelf: shelf)
                view.layoutSubtreeIfNeeded()
                let picture = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: picture)
                try #require(picture.representation(using: .png, properties: [:])).write(to: out.appendingPathComponent("library-\(part)-\(name).png"))
            }
        }
    }
}
