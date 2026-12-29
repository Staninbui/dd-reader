import AppKit
import PDFKit
import Testing
@testable import DDReader

@MainActor
@Suite(.exclusive)
struct CrossBookChallengeTests {

    private func makePDF(text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        NSColor.white.setFill()
        box.fill()
        (text as NSString).draw(
            at: CGPoint(x: 54, y: 710),
            withAttributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.black]
        )
        NSGraphicsContext.restoreGraphicsState()
        context.endPDFPage()
        context.closePDF()
    }

    /// Reproduces Phase 1 / Phase 2 mismatch where `phrase.allSatisfy { $0.isASCII && $0.isLetter }`
    /// evaluates to `false` on multi-word quoted ASCII phrases (due to whitespace), allowing
    /// `"at attention"` to produce false substring hits inside `"cat attentions"` whenever the
    /// page also contains `"at attention"` (and causing `SearchPageLocator` to box the wrong match).
    @Test func quotedMultiWordASCIIPhraseRespectsWordBoundaries() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("DD-P8-Challenge-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let pdfURL = dir.appendingPathComponent("boundary.pdf")
        try makePDF(text: "cat attentions are distinct from at attention.", to: pdfURL)

        let fp = try ReadingHistory.fingerprint(of: pdfURL)
        let pdf = try #require(PDFDocument(url: pdfURL))
        let item = DDReader.LibraryItem(
            fingerprint: fp,
            fileName: pdfURL.lastPathComponent,
            path: pdfURL.standardizedFileURL.path,
            bookmarkData: nil,
            addedAt: Date(),
            pageCount: pdf.pageCount,
            title: "Boundary"
        )

        let index = LibrarySearchIndex(storageURL: dir.appendingPathComponent("challenge.sqlite"))
        index.sync(with: [item])
        await index.waitUntilIdle()

        let result = await index.search("\"at attention\"", items: [item])
        let hits = result.groups.first?.hits ?? []
        #expect(hits.count == 1, "Expected 1 word-boundary match for '\"at attention\"', got \(hits.map(\.matchedText))")
        await index.shutdown()
    }
}
