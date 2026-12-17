import Testing
import PDFKit
@testable import DDReader

@MainActor
@Suite(.exclusive)
struct ReaderTests {
    private let sentence = "Only document A contains this sentence."

    private func textPage() throws -> PDFPage {
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let data = NSMutableData()
        let consumer = try #require(CGDataConsumer(data: data))
        let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        context.textPosition = CGPoint(x: 50, y: 710)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: sentence)), context)
        context.endPDFPage()
        context.closePDF()
        return try #require(PDFDocument(data: data as Data)?.page(at: 0))
    }

    func fixture(_ count: Int, locked: Bool = false) throws -> URL {
        let document = PDFDocument()
        for index in 0..<count {
            document.insert(try index == 1 ? textPage() : PDFPage(), at: index)
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".pdf")
        let options: [PDFDocumentWriteOption: Any] = locked
            ? [.ownerPasswordOption: "owner", .userPasswordOption: "sample"] : [:]
        try #require(document.write(to: url, withOptions: options))
        return url
    }

    @Test func navigationAndReplacement() throws {
        let reader = Reader()
        let first = try fixture(3)
        let second = try fixture(1)
        defer { for url in [first, second] { try? FileManager.default.removeItem(at: url) } }
        let bytes = try Data(contentsOf: first)
        try reader.open(first)
        #expect(reader.view.document?.pageCount == 3)
        reader.jump("3")
        #expect(reader.pageNumber == 3)
        for invalid in ["0", "-1", "4", "", "abc", String(repeating: "9", count: 40)] {
            reader.jump(invalid)
            #expect(reader.pageNumber == 3)
        }
        try reader.open(second)
        #expect(reader.pageNumber == 1)
        #expect(reader.view.document?.documentURL == second)
        #expect(try Data(contentsOf: first) == bytes)
    }

    private func selectSentence(in reader: Reader) throws {
        let page = try #require(reader.view.currentPage)
        reader.view.currentSelection = page.selection(for: NSRange(location: 0, length: page.numberOfCharacters))
        #expect(reader.view.currentSelection?.string == sentence)
        #expect(reader.view.currentSelection?.pages.first?.document === reader.view.document)
    }

    @Test func replacementClearsOldSelection() throws {
        let reader = Reader()
        let first = try fixture(2)
        let second = try fixture(1)
        defer { for url in [first, second] { try? FileManager.default.removeItem(at: url) } }
        try reader.open(first)
        reader.jump("2")
        try selectSentence(in: reader)

        try reader.open(second)
        #expect(reader.view.document?.documentURL == second)
        #expect(reader.view.currentSelection == nil)
    }

    @Test func rejectedOpenPreservesReading() throws {
        let reader = Reader()
        let first = try fixture(3)
        let locked = try fixture(1, locked: true)
        let broken = try fixture(1)
        defer { for url in [first, locked, broken] { try? FileManager.default.removeItem(at: url) } }
        try Data("broken".utf8).write(to: broken)
        try reader.open(first)
        reader.jump("2")
        reader.view.scaleFactor = 1.4
        try selectSentence(in: reader)
        let selection = try #require(reader.view.currentSelection)
        let position = try #require(reader.view.currentDestination).point
        let original = reader.view.document
        for url in [locked, broken, URL(string: "https://example.invalid/test.pdf")!] {
            #expect(throws: Reader.OpenError.self) { try reader.open(url) }
            #expect(reader.view.document === original)
            #expect(reader.view.currentSelection === selection)
            #expect(reader.view.currentSelection?.string == sentence)
            #expect(reader.view.currentDestination?.point == position)
            #expect(reader.pageNumber == 2)
            #expect(abs(reader.view.scaleFactor - 1.4) < 0.01)
        }
    }
}
