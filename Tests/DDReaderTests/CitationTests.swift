import AppKit
import PDFKit
import Testing
@testable import ColumnSamples
@testable import DDReader

private actor StubCitationTransport: CitationTransport {
    enum Reply {
        case data(Data)
        case error(any Error)
    }

    private var replies: [String: Reply]
    private var defaultReply: Reply?
    private var gate: CheckedContinuation<Void, Never>?
    private var waitFirst = false
    private(set) var requests: [URL] = []

    init(_ replies: [String: Reply] = [:], defaultReply: Reply? = nil) {
        self.replies = replies
        self.defaultReply = defaultReply
    }

    func setReply(_ reply: Reply, forSubstring substring: String) {
        replies[substring] = reply
    }

    func setDefault(_ reply: Reply?) {
        defaultReply = reply
    }

    func pauseNextRequest() {
        waitFirst = true
    }

    func resumePausedRequest() {
        waitFirst = false
        gate?.resume()
        gate = nil
    }

    func get(_ url: URL) async throws -> Data {
        requests.append(url)
        if waitFirst {
            await withCheckedContinuation { gate = $0 }
        }
        let target = url.absoluteString
        if let match = replies.first(where: { target.contains($0.key) })?.value ?? defaultReply {
            switch match {
            case let .data(data): return data
            case let .error(error): throw error
            }
        }
        throw URLError(.fileDoesNotExist)
    }
}

@MainActor
@Suite(.exclusive)
struct CitationTests {

    // MARK: - Helpers

    private func makeFolder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("DD-citation-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeAccess(in dir: URL, enabled: Bool = false) -> OnlineAccess {
        let access = OnlineAccess(storageURL: dir.appendingPathComponent("online-access.json"))
        access.setEnabled(.citationLookup, enabled)
        return access
    }

    private func makeMetadata(
        title: String? = nil,
        authors: [String] = [],
        year: Int? = nil,
        kind: LibraryKind = .paper,
        entryKind: CitationSourceKind? = nil,
        journal: String? = nil,
        booktitle: String? = nil,
        publisher: String? = nil,
        volume: String? = nil,
        number: String? = nil,
        pages: String? = nil,
        doi: String? = nil,
        arxivID: String? = nil,
        url: String? = nil
    ) -> CitationMetadata {
        CitationMetadata(
            title: title,
            authors: authors,
            year: year,
            kind: kind,
            entryKind: entryKind,
            journal: journal,
            booktitle: booktitle,
            publisher: publisher,
            volume: volume,
            number: number,
            pages: pages,
            doi: doi,
            arxivID: arxivID,
            url: url
        )
    }

    /// Builds a minimal PDF directly from objects so Quartz never injects a synthetic `/CreationDate`,
    /// and optional `/PageLabels` can be verified accurately.
    private func makeRawPDF(
        pages: [[(text: String, x: Int, y: Int, size: Int)]],
        pageLabelsNums: String? = nil,
        title: String? = nil,
        author: String? = nil,
        creationDate: String? = nil
    ) -> Data {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "(", with: "\\(")
                .replacingOccurrences(of: ")", with: "\\)")
        }
        let kids = (0..<pages.count).map { "\(4 + 2 * $0) 0 R" }.joined(separator: " ")
        let labelsEntry = pageLabelsNums.map { "/PageLabels << /Nums [\($0)] >>" } ?? ""
        var objects: [String] = [
            "<< /Type /Catalog /Pages 2 0 R \(labelsEntry) >>",
            "<< /Type /Pages /Count \(pages.count) /Kids [\(kids)] >>",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"
        ]
        for (i, lines) in pages.enumerated() {
            var stream = "BT\n"
            for line in lines {
                stream += "/F1 \(line.size) Tf 1 0 0 1 \(line.x) \(line.y) Tm (\(esc(line.text))) Tj\n"
            }
            stream += "ET"
            objects.append("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 3 0 R >> >> /Contents \(5 + 2 * i) 0 R >>")
            objects.append("<< /Length \(stream.utf8.count) >>\nstream\n\(stream)\nendstream")
        }
        var infoParts: [String] = []
        if let title { infoParts.append("/Title (\(esc(title)))") }
        if let author { infoParts.append("/Author (\(esc(author)))") }
        if let creationDate { infoParts.append("/CreationDate (\(esc(creationDate)))") }
        let infoIndex: Int?
        if !infoParts.isEmpty {
            objects.append("<< \(infoParts.joined(separator: " ")) >>")
            infoIndex = objects.count
        } else {
            infoIndex = nil
        }
        var pdf = "%PDF-1.7\n"
        var xref = "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for (i, object) in objects.enumerated() {
            xref += String(format: "%010d 00000 n \n", pdf.utf8.count)
            pdf += "\(i + 1) 0 obj\n\(object)\nendobj\n"
        }
        let infoRef = infoIndex.map { " /Info \($0) 0 R" } ?? ""
        pdf += xref + "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R\(infoRef) >>\nstartxref\n\(pdf.utf8.count)\n%%EOF\n"
        return Data(pdf.utf8)
    }

    private func makeQuartzPDF(
        pages: [[(text: String, x: CGFloat, y: CGFloat, size: CGFloat)]],
        to url: URL,
        keys: [CFString: Any]? = nil
    ) throws {
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = try #require(CGContext(url as CFURL, mediaBox: &box, keys as CFDictionary?))
        for pageLines in pages {
            context.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            for line in pageLines {
                (line.text as NSString).draw(
                    at: CGPoint(x: line.x, y: line.y),
                    withAttributes: [.font: NSFont.systemFont(ofSize: line.size)]
                )
            }
            NSGraphicsContext.restoreGraphicsState()
            context.endPDFPage()
        }
        context.closePDF()
    }

    /// Minimal structural BibTeX parser verifying balanced braces (respecting `\{` / `\}`),
    /// valid `@type{key, ...}` syntax, and unescaped `%` / `&` safety.
    private func parseBibTeX(_ raw: String) throws -> (type: String, key: String, fields: [String: String]) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(trimmed.hasPrefix("@") && trimmed.hasSuffix("}"))
        let chars = Array(trimmed)
        var i = 1
        var entryType = ""
        while i < chars.count, chars[i] != "{" {
            entryType.append(chars[i])
            i += 1
        }
        #expect(i < chars.count && chars[i] == "{")
        i += 1
        var key = ""
        while i < chars.count, chars[i] != "," {
            key.append(chars[i])
            i += 1
        }
        #expect(i < chars.count && chars[i] == ",")
        i += 1
        var fields: [String: String] = [:]
        while i < chars.count {
            while i < chars.count, chars[i].isWhitespace || chars[i] == "," { i += 1 }
            if i < chars.count, chars[i] == "}" {
                i += 1
                break
            }
            var fieldName = ""
            while i < chars.count, chars[i] != "=" && !chars[i].isWhitespace {
                fieldName.append(chars[i])
                i += 1
            }
            while i < chars.count, chars[i].isWhitespace { i += 1 }
            #expect(i < chars.count && chars[i] == "=", "expected '=' after \(fieldName)")
            i += 1
            while i < chars.count, chars[i].isWhitespace { i += 1 }
            #expect(i < chars.count && chars[i] == "{", "expected '{' for \(fieldName)")
            i += 1
            var depth = 1
            var value = ""
            var escaped = false
            while i < chars.count, depth > 0 {
                let c = chars[i]
                if escaped {
                    value.append(c)
                    escaped = false
                } else if c == "\\" {
                    value.append(c)
                    escaped = true
                } else if c == "{" {
                    depth += 1
                    value.append(c)
                } else if c == "}" {
                    depth -= 1
                    if depth > 0 { value.append(c) }
                } else {
                    // Unescaped % or & inside prose BibTeX fields breaks TeX compilation.
                    if !["doi", "url", "eprint"].contains(fieldName) {
                        #expect(c != "%", "unescaped '%' in field \(fieldName): \(value)")
                        #expect(c != "&", "unescaped '&' in field \(fieldName): \(value)")
                    }
                    value.append(c)
                }
                i += 1
            }
            #expect(depth == 0, "unbalanced braces in field \(fieldName)")
            fields[fieldName] = value
        }
        #expect(i == chars.count, "unexpected trailing content after closing '}'")
        return (entryType.trimmingCharacters(in: .whitespaces), key.trimmingCharacters(in: .whitespaces), fields)
    }

    // MARK: - Acceptance 1: Printed pageLabel vs numeric PDF page

    @Test func printedPageLabelsVsNumericPDFPages() throws {
        let meta = makeMetadata(title: "Sparse Attention", authors: ["Mika Okada"], year: 2025)

        // Pure formatter checks for single, multi-page distinct, multi-page same label, and nil labels.
        AppLanguage.$forNow.withValue(.simplified) {
            #expect(CitationFormatter.formatPageDisplay([CitationPageRef(pageIndex: 0, printedLabel: "iv")]) == "印刷页 iv")
            #expect(CitationFormatter.formatPageDisplay([
                CitationPageRef(pageIndex: 0, printedLabel: "iv"),
                CitationPageRef(pageIndex: 1, printedLabel: "v")
            ]) == "印刷页 iv–v")
            #expect(CitationFormatter.formatPageDisplay([
                CitationPageRef(pageIndex: 0, printedLabel: "iv"),
                CitationPageRef(pageIndex: 1, printedLabel: "iv")
            ]) == "印刷页 iv（跨 PDF 第 1–2 页）")
            #expect(CitationFormatter.formatPageDisplay([CitationPageRef(pageIndex: 2, printedLabel: nil)]) == "PDF 第 3 页")
            #expect(CitationFormatter.formatPageDisplay([
                CitationPageRef(pageIndex: 2, printedLabel: nil),
                CitationPageRef(pageIndex: 3, printedLabel: nil)
            ]) == "PDF 第 3–4 页")
        }
        AppLanguage.$forNow.withValue(.english) {
            #expect(CitationFormatter.formatPageDisplay([CitationPageRef(pageIndex: 0, printedLabel: "iv")]) == "Printed page iv")
            #expect(CitationFormatter.formatPageDisplay([
                CitationPageRef(pageIndex: 0, printedLabel: "iv"),
                CitationPageRef(pageIndex: 1, printedLabel: "v")
            ]) == "Printed pages iv–v")
            #expect(CitationFormatter.formatPageDisplay([CitationPageRef(pageIndex: 0, printedLabel: nil)]) == "PDF page 1")
            #expect(CitationFormatter.formatPageDisplay([
                CitationPageRef(pageIndex: 0, printedLabel: nil),
                CitationPageRef(pageIndex: 1, printedLabel: nil)
            ]) == "PDF pages 1–2")
        }

        // Real PDF WITH /PageLabels (Roman iv, v on pages 0..1)
        let dir = try makeFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let labeledURL = dir.appendingPathComponent("labeled.pdf")
        try makeRawPDF(
            pages: [
                [(text: "Preface quote on roman four.", x: 60, y: 700, size: 14)],
                [(text: "Continuation on roman five.", x: 60, y: 700, size: 14)]
            ],
            pageLabelsNums: "0 << /S /r /St 4 >>"
        ).write(to: labeledURL)

        let reader = Reader()
        try reader.open(labeledURL)
        let doc = try #require(reader.view.document)
        let p0 = try #require(doc.page(at: 0))
        let p1 = try #require(doc.page(at: 1))
        #expect(reader.printedLabel(for: p0) == "iv")
        #expect(reader.printedLabel(for: p1) == "v")

        let single = CitationFormatter.formatCitation(
            quote: "Preface quote on roman four.",
            metadata: meta,
            pages: [CitationPageRef(pageIndex: 0, printedLabel: reader.printedLabel(for: p0))],
            fallbackTitle: "labeled"
        )
        #expect(single.contains("印刷页 iv") && !single.contains("PDF 第"))

        // Real PDF WITHOUT /PageLabels (PDFKit synthesizes page.label == "1", "2")
        let unlabeledURL = dir.appendingPathComponent("unlabeled.pdf")
        try makeRawPDF(
            pages: [
                [(text: "Body quote on page one.", x: 60, y: 700, size: 14)],
                [(text: "Body quote on page two.", x: 60, y: 700, size: 14)]
            ]
        ).write(to: unlabeledURL)
        try reader.open(unlabeledURL)
        let uDoc = try #require(reader.view.document)
        let u0 = try #require(uDoc.page(at: 0))
        let u1 = try #require(uDoc.page(at: 1))
        #expect(u0.label == "1")
        #expect(reader.printedLabel(for: u0) == nil)
        #expect(reader.printedLabel(for: u1) == nil)

        let numeric = CitationFormatter.formatCitation(
            quote: "Body quote",
            metadata: meta,
            pages: [
                CitationPageRef(pageIndex: 0, printedLabel: reader.printedLabel(for: u0)),
                CitationPageRef(pageIndex: 1, printedLabel: reader.printedLabel(for: u1))
            ],
            fallbackTitle: "unlabeled"
        )
        #expect(numeric.contains("PDF 第 1–2 页") && !numeric.contains("印刷页"))
    }

    // MARK: - Acceptance 2: Quote cleaning (line-breaks, hyphenation, cross-column, cross-page, scanned)

    @Test(arguments: [
        ("A representa-\ntion of the input.", "A representation of the input."),
        ("Read left-to-\nright carefully.", "Read left-to-right carefully."),
        ("An encoder uses self-atten-\ntion layers.", "An encoder uses self-attention layers."),
        ("A trans\u{00AD}\nformer block.", "A transformer block."),
        ("中文\n换行继续。", "中文换行继续。"),
        ("日本語の\r\n文章です。", "日本語の文章です。"),
        ("Line one\r\n  line\u{00A0}two\t  three.", "Line one line two three.")
    ])
    func cleanQuoteTextNormalizesHyphensCJKAndWhitespace(raw: String, expected: String) {
        let cleaned = CitationFormatter.cleanQuoteText(raw)
        #expect(cleaned == expected)
        #expect(!cleaned.contains("\n") && !cleaned.contains("\r") && !cleaned.contains("\u{00AD}"))
    }

    @Test func cleanQuoteHandlesCrossColumnMultiPageAndScannedSelections() throws {
        // 1. Cross-column / broken hyphenation PDFSelection via ColumnSample.heading
        let headingDoc = try #require(PDFDocument(data: ColumnSample.heading.pdf()))
        let reader = Reader()
        reader.view.document = headingDoc
        reader.mode = .column
        let page = try #require(headingDoc.page(at: 0))
        reader.preview(from: reader.view.convert(CGPoint(x: 148, y: 614), from: page),
                       to: reader.view.convert(CGPoint(x: 51, y: 592), from: page))
        let colSel = try #require(reader.view.currentSelection)
        #expect(CitationFormatter.cleanQuote(selection: colSel, document: headingDoc) == "self-attention")

        // 2. Multi-page PDFSelection (mixed normal + spaced/scanned-like page)
        let dir = try makeFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let multiURL = dir.appendingPathComponent("multi.pdf")
        try makeQuartzPDF(pages: [
            [(text: "First page ends with a", x: 60, y: 60, size: 14)],
            [(text: "多 模 态 检 索 结 构", x: 60, y: 700, size: 14)]
        ], to: multiURL)
        let multiDoc = try #require(PDFDocument(url: multiURL))
        let mp0 = try #require(multiDoc.page(at: 0))
        let mp1 = try #require(multiDoc.page(at: 1))
        let s0 = try #require(mp0.selection(for: NSRange(location: 0, length: mp0.numberOfCharacters)))
        let s1 = try #require(mp1.selection(for: NSRange(location: 0, length: mp1.numberOfCharacters)))
        let combined = PDFSelection(document: multiDoc)
        combined.add(s0)
        combined.add(s1)
        let cleaned = CitationFormatter.cleanQuote(selection: combined, document: multiDoc)
        #expect(cleaned.contains("First page ends with a"))
        #expect(cleaned.contains("多模态检索结构"), "scanned/spaced CJK spaces must be removed per page, got: \(cleaned)")
        #expect(!cleaned.contains("\n") && !cleaned.contains("\r"))
    }

    // MARK: - Acceptance 3: BibTeX escaping & structural validity

    @Test func bibTeXEscapesSpecialCharactersAndPreservesAccentsAndCJK() throws {
        // NFD combining marks + special TeX characters + CJK + Japanese
        let meta = makeMetadata(
            title: "R&D {Benchmark}: 100% Gain via $x^2_1$ #tag ~path\\end — 多模态检索 / 日本語論文",
            authors: ["Eva Nova\u{0301}k", "Franc\u{0327}ois Mu\u{0308}ller", "沈知远", "山田太郎"],
            year: 2024,
            kind: .paper,
            entryKind: .inproceedings,
            booktitle: "Proc. {ICML} & Workshop 50%",
            pages: "12--34",
            doi: "10.1000/test_doi%20{1}",
            url: "https://example.org/a_b?x=1%20"
        )
        let bib = CitationFormatter.formatBibTeX(meta, fallbackTitle: "fallback")
        let parsed = try parseBibTeX(bib)
        #expect(parsed.type == "inproceedings")
        #expect(parsed.key == "novak2024rd")
        #expect(parsed.fields["title"]?.contains("\\{Benchmark\\}") == true)
        #expect(parsed.fields["title"]?.contains("R\\&D") == true)
        #expect(parsed.fields["title"]?.contains("100\\%") == true)
        #expect(parsed.fields["title"]?.contains("\\$x\\textasciicircum{}2\\_1\\$") == true)
        #expect(parsed.fields["title"]?.contains("\\#tag") == true)
        #expect(parsed.fields["title"]?.contains("\\textasciitilde{}path\\textbackslash{}end") == true)
        #expect(parsed.fields["title"]?.contains("多模态检索") == true)
        #expect(parsed.fields["title"]?.contains("日本語論文") == true)

        // NFD normalized to NFC and kept intact
        let expectedAuthors = "Eva Novák and François Müller and 沈知远 and 山田太郎"
        #expect(parsed.fields["author"] == expectedAuthors)
        #expect(parsed.fields["booktitle"] == "Proc. \\{ICML\\} \\& Workshop 50\\%")
        #expect(parsed.fields["pages"] == "12--34")
        // Identifiers keep `_` verbatim while escaping `%`, `{`, `}`, `\`
        #expect(parsed.fields["doi"] == "10.1000/test_doi\\%20\\{1\\}")
        #expect(parsed.fields["url"] == "https://example.org/a_b?x=1\\%20")
    }

    @Test func citeKeyAlwaysAsciiAndStartsWithLowercaseLetter() throws {
        // Non-decomposing Latin characters in author name
        let nordic = makeMetadata(title: "The Fast Kernel", authors: ["Søren Weiß"], year: 2023)
        #expect(try parseBibTeX(CitationFormatter.formatBibTeX(nordic, fallbackTitle: "doc")).key == "weiss2023fast")

        // Missing author with year + title -> prefixed with `ref`
        let noAuthor = makeMetadata(title: "Sparse Routing", authors: [], year: 2024)
        #expect(try parseBibTeX(CitationFormatter.formatBibTeX(noAuthor, fallbackTitle: "doc")).key == "ref2024sparse")

        // CJK author + year + CJK title -> `ref2024`
        let cjkOnly = makeMetadata(title: "多模态检索", authors: ["沈知远"], year: 2024)
        #expect(try parseBibTeX(CitationFormatter.formatBibTeX(cjkOnly, fallbackTitle: "doc")).key == "ref2024")

        // Everything empty/CJK -> `"document"`
        let bare = makeMetadata(title: "多模态检索", authors: [], year: nil)
        #expect(try parseBibTeX(CitationFormatter.formatBibTeX(bare, fallbackTitle: "doc")).key == "document")

        // Entry type downgrade when journal/booktitle missing
        let badArticle = makeMetadata(title: "Draft", authors: ["Ada Lovelace"], year: 1843, kind: .paper, entryKind: .article, journal: nil)
        #expect(try parseBibTeX(CitationFormatter.formatBibTeX(badArticle, fallbackTitle: "Draft")).type == "misc")
        let badInproc = makeMetadata(title: "Draft", authors: ["Ada Lovelace"], year: 1843, kind: .paper, entryKind: .inproceedings, journal: "J. Notes", booktitle: nil)
        #expect(try parseBibTeX(CitationFormatter.formatBibTeX(badInproc, fallbackTitle: "Draft")).type == "article")
    }

    // MARK: - Acceptance 4: Missing author or year left empty, never fabricated

    @Test func missingAuthorAndYearAreLeftEmptyNeverFabricated() throws {
        let dir = try makeFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        // Raw PDF without /CreationDate so Quartz does not inject current year.
        let pdfURL = dir.appendingPathComponent("UntitledNote.pdf")
        try makeRawPDF(pages: [
            [(text: "Simple Field Notes", x: 60, y: 700, size: 20)],
            [(text: "An observation with no author or date.", x: 60, y: 660, size: 12)]
        ]).write(to: pdfURL)

        let facts = try #require(LibraryFiles.facts(of: pdfURL))
        #expect(facts.metaYear == nil)
        let identity = DocumentIdentity.identify(facts, fileName: pdfURL.lastPathComponent)
        #expect(identity.authors.isEmpty)
        #expect(identity.year == nil)

        let meta = makeMetadata(title: "Simple Field Notes", authors: identity.authors, year: identity.year, kind: identity.kind)
        let pageRef = [CitationPageRef(pageIndex: 0, printedLabel: nil)]

        AppLanguage.$forNow.withValue(.simplified) {
            let quoteCitation = CitationFormatter.formatCitation(
                quote: "An observation",
                metadata: meta,
                pages: pageRef,
                fallbackTitle: "UntitledNote"
            )
            #expect(quoteCitation == "“An observation”（Simple Field Notes，PDF 第 1 页）")
        }
        AppLanguage.$forNow.withValue(.english) {
            let quoteCitation = CitationFormatter.formatCitation(
                quote: "An observation",
                metadata: meta,
                pages: pageRef,
                fallbackTitle: "UntitledNote"
            )
            #expect(quoteCitation == "“An observation” (Simple Field Notes, PDF page 1)")
        }

        let bib = CitationFormatter.formatBibTeX(meta, fallbackTitle: "UntitledNote")
        let parsed = try parseBibTeX(bib)
        #expect(parsed.fields["author"] == "")
        #expect(parsed.fields["year"] == "")
        #expect(bib.contains("author = {},"))
        #expect(bib.contains("year = {},"))
        #expect(!bib.contains("Unknown") && !bib.contains("Anon") && !bib.contains("n.d."))
    }

    // MARK: - Acceptance 5: Offline by default; online sends ONLY DOI or arXiv ID; success-only cache

    @Test func offlineByDefaultSendsZeroRequestsAndOnlineSendsOnlyIdentifiers() async throws {
        let dir = try makeFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let offline = makeAccess(in: dir, enabled: false)
        let transport = StubCitationTransport()
        let service = CitationLookupService(transport: transport, online: offline)

        let local = makeMetadata(
            title: "Local Draft Title",
            authors: ["Local Author"],
            year: 2024,
            kind: .paper,
            doi: "10.1145/3583780.1234567",
            arxivID: "2503.01234"
        )
        let offlineOutcome = await service.resolve(local: local, confirmMismatch: { _, _ in .keepLocal })
        #expect(!offlineOutcome.usedOnline)
        #expect(!offlineOutcome.cancelled)
        #expect(offlineOutcome.fallbackNotice == nil)
        #expect(offlineOutcome.metadata.title == "Local Draft Title")
        #expect(await transport.requests.isEmpty)

        // Turn ON online citation lookup: DOI sends ONLY DOI to Crossref, arXiv sends ONLY ID to arXiv.
        let online = makeAccess(in: dir, enabled: true)
        let crossrefJSON = Data("""
        {
          "message": {
            "type": "journal-article",
            "title": ["<i>Local</i> Draft Title &amp; Extensions"],
            "author": [{"given": "Ada", "family": "Lovelace"}, {"name": "Consortium"}],
            "published-print": {"date-parts": [[2024, 5, 1]]},
            "container-title": ["Journal of Testing"],
            "publisher": "Test Press",
            "volume": "12",
            "issue": "3",
            "page": "10-20",
            "DOI": "10.1145/3583780.1234567",
            "URL": "https://doi.org/10.1145/3583780.1234567"
          }
        }
        """.utf8)
        let arxivXML = Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <feed xmlns="http://www.w3.org/2005/Atom" xmlns:arxiv="http://arxiv.org/schemas/atom">
          <entry>
            <id>http://arxiv.org/abs/2503.01234v2</id>
            <published>2025-03-01T00:00:00Z</published>
            <title>Sparse Routing for Long-Context Models</title>
            <author><name>Mika Okada</name></author>
            <arxiv:journal_ref>ICLR 2025</arxiv:journal_ref>
          </entry>
        </feed>
        """.utf8)

        let onlineTransport = StubCitationTransport([
            "api.crossref.org/works/": .data(crossrefJSON),
            "export.arxiv.org/api/query": .data(arxivXML)
        ])
        let onlineService = CitationLookupService(transport: onlineTransport, online: online)

        let doiOutcome = await onlineService.resolve(
            local: makeMetadata(title: "Local Draft Title & Extensions", authors: [], year: nil, kind: .paper, doi: "10.1145/3583780.1234567"),
            confirmMismatch: { _, _ in Issue.record("Minor/matching title should not prompt"); return .useOnline }
        )
        #expect(doiOutcome.usedOnline)
        #expect(doiOutcome.metadata.journal == "Journal of Testing")
        #expect(doiOutcome.metadata.volume == "12")
        #expect(doiOutcome.metadata.number == "3")
        #expect(doiOutcome.metadata.pages == "10-20")
        #expect(doiOutcome.metadata.authors == ["Ada Lovelace", "Consortium"])

        let sentDOI = try #require(await onlineTransport.requests.first)
        #expect(sentDOI.host == "api.crossref.org")
        #expect(sentDOI.absoluteString.contains("10.1145"))
        #expect(!sentDOI.absoluteString.contains("Local Draft"))

        // Second lookup for the same DOI uses in-memory cache (still 1 request).
        _ = await onlineService.resolve(
            local: makeMetadata(title: "Local Draft Title & Extensions", doi: "10.1145/3583780.1234567"),
            confirmMismatch: { _, _ in .keepLocal }
        )
        #expect(await onlineTransport.requests.count == 1)

        // arXiv-only document
        let arxivOutcome = await onlineService.resolve(
            local: makeMetadata(title: "Sparse Routing for Long-Context Models", arxivID: "2503.01234"),
            confirmMismatch: { _, _ in Issue.record("Matching title should not prompt"); return .useOnline }
        )
        #expect(arxivOutcome.usedOnline)
        #expect(arxivOutcome.metadata.authors == ["Mika Okada"])
        #expect(arxivOutcome.metadata.year == 2025)
        let sentArXiv = try #require(await onlineTransport.requests.last)
        #expect(sentArXiv.host == "export.arxiv.org")
        #expect(sentArXiv.query?.contains("id_list=2503.01234") == true)
        #expect(!sentArXiv.absoluteString.contains("Sparse"))
    }

    @Test func parsersHandleInlineMarkupAndErrors() throws {
        let arxivError = Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <feed xmlns="http://www.w3.org/2005/Atom">
          <entry>
            <id>https://arxiv.org/api/errors#incorrect_id_format</id>
            <summary>incorrect id format</summary>
          </entry>
        </feed>
        """.utf8)
        #expect(try ArXivParser.parse(data: arxivError) == nil)

        let crossref = Data("""
        {"message":{"title":["On <scp>BERT</scp> &amp; <sub>2</sub>"],"type":"proceedings-article","container-title":["ACL"],"published-online":{"date-parts":[[2020]]}}}
        """.utf8)
        let parsed = try #require(try CrossrefParser.parse(data: crossref))
        #expect(parsed.title == "On BERT & 2")
        #expect(parsed.entryKind == .inproceedings)
        #expect(parsed.booktitle == "ACL")
        #expect(parsed.year == 2020)
    }

    // MARK: - Acceptance 6: Network failure or 404 falls back to local result with notice

    @Test func networkFailureAndMissingRecordFallBackToLocalWithNoticeAndAreNotCached() async throws {
        let dir = try makeFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let online = makeAccess(in: dir, enabled: true)
        let transport = StubCitationTransport(defaultReply: .error(URLError(.notConnectedToInternet)))
        let service = CitationLookupService(transport: transport, online: online)

        let local = makeMetadata(title: "Local Reliable Paper", authors: ["Mika Okada"], year: 2024, doi: "10.1000/offline")
        let failed = await service.resolve(local: local, confirmMismatch: { _, _ in .keepLocal })
        #expect(!failed.usedOnline)
        #expect(!failed.cancelled)
        #expect(failed.metadata.title == "Local Reliable Paper")
        #expect(failed.fallbackNotice == tr("未能联网补全，已复制本机信息"))
        #expect(await transport.requests.count == 1)

        // Failure was NOT cached: once transport recovers, retry queries again.
        await transport.setDefault(.data(Data("""
        {"message":{"title":["Local Reliable Paper"],"container-title":["Nature"],"published-print":{"date-parts":[[2024]]}}}
        """.utf8)))
        let recovered = await service.resolve(local: local, confirmMismatch: { _, _ in .keepLocal })
        #expect(await transport.requests.count == 2)
        #expect(recovered.usedOnline && recovered.metadata.journal == "Nature")

        // Controller integration: failure still writes local BibTeX to pasteboard and shows fallback notice.
        let pdfURL = dir.appendingPathComponent("paper.pdf")
        try makeRawPDF(pages: [[(text: "Local Reliable Paper\ndoi: 10.1000/missing", x: 60, y: 700, size: 16)]]).write(to: pdfURL)
        let reader = Reader()
        try reader.open(pdfURL)
        let window = ReadingWindow(contentRect: CGRect(x: 0, y: 0, width: 640, height: 480), styleMask: .titled, backing: .buffered, defer: false)
        window.reader = reader
        let failingTransport = StubCitationTransport(defaultReply: .data(Data("not json".utf8)))
        let pasteboard = NSPasteboard.withUniqueName()
        let controller = CitationController(
            reader: reader,
            window: window,
            online: online,
            transport: failingTransport,
            pasteboard: pasteboard
        )
        controller.copyBibTeX()
        await controller.currentTask?.value
        let copied = try #require(pasteboard.string(forType: .string))
        #expect(copied.contains("Local Reliable Paper"))
        #expect(reader.view.navigationNotice != nil)
    }

    // MARK: - Acceptance 7: Title mismatch confirmation

    @Test func titleMismatchDetectionAndThreeUserChoices() async throws {
        #expect(!CitationMetadataMatcher.isSignificantTitleMismatch(
            local: "Sparse Routing for Long-Context Models",
            online: "Sparse routing for long-context models."
        ))
        #expect(!CitationMetadataMatcher.isSignificantTitleMismatch(local: nil, online: "Anything"))
        #expect(!CitationMetadataMatcher.isSignificantTitleMismatch(local: "2503.01234v2", online: "Real Paper Title"))
        #expect(CitationMetadataMatcher.isSignificantTitleMismatch(
            local: "Sparse Routing Models",
            online: "Unrelated Quantum Survey"
        ))

        let prompt = CitationMismatchPrompt(localTitle: "Sparse Routing Models", onlineTitle: "Unrelated Quantum Survey")
        #expect(prompt.alert.messageText == tr("联网查到的标题和本机认出的不一样"))
        #expect(prompt.alert.buttons.map(\.title) == [tr("使用联网结果"), tr("仍用本机结果"), tr("取消")])

        let dir = try makeFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let online = makeAccess(in: dir, enabled: true)
        let pdfURL = dir.appendingPathComponent("mismatch.pdf")
        try makeRawPDF(pages: [[
            (text: "Sparse Routing Models", x: 60, y: 720, size: 20),
            (text: "Local Author", x: 60, y: 690, size: 12),
            (text: "doi: 10.1000/mismatch", x: 60, y: 660, size: 10)
        ]], title: "Sparse Routing Models", author: "Local Author", creationDate: "D:20230101000000Z").write(to: pdfURL)

        let reader = Reader()
        try reader.open(pdfURL)
        let window = ReadingWindow(contentRect: CGRect(x: 0, y: 0, width: 640, height: 480), styleMask: .titled, backing: .buffered, defer: false)
        window.reader = reader

        let mismatchJSON = Data("""
        {"message":{"title":["Unrelated Quantum Survey"],"author":[{"given":"Remote","family":"Writer"}],"published-print":{"date-parts":[[2025]]},"container-title":["Quantum J."]}}
        """.utf8)
        let transport = StubCitationTransport(["10.1000": .data(mismatchJSON)])
        let pasteboard = NSPasteboard.withUniqueName()

        @MainActor final class MismatchRecorder {
            var nextChoice: CitationMismatchChoice = .cancel
            var promptedTitles: [(String, String)] = []
        }
        let recorder = MismatchRecorder()
        let controller = CitationController(
            reader: reader,
            window: window,
            online: online,
            transport: transport,
            pasteboard: pasteboard,
            confirmMismatch: { local, remote in
                recorder.promptedTitles.append((local, remote))
                return recorder.nextChoice
            }
        )

        // 1. Cancel aborts clipboard write
        pasteboard.clearContents()
        pasteboard.setString("SENTINEL", forType: .string)
        recorder.nextChoice = .cancel
        controller.copyBibTeX()
        await controller.currentTask?.value
        #expect(recorder.promptedTitles.count == 1)
        #expect(pasteboard.string(forType: .string) == "SENTINEL")

        // 2. Keep local preserves local title/author/year
        recorder.nextChoice = .keepLocal
        controller.copyBibTeX()
        await controller.currentTask?.value
        let kept = try #require(pasteboard.string(forType: .string))
        #expect(kept.contains("Sparse Routing Models") && !kept.contains("Unrelated Quantum Survey"))

        // 3. Use online applies online metadata
        recorder.nextChoice = .useOnline
        controller.copyBibTeX()
        await controller.currentTask?.value
        let usedOnline = try #require(pasteboard.string(forType: .string))
        #expect(usedOnline.contains("Unrelated Quantum Survey") && usedOnline.contains("Remote Writer"))
    }

    @Test func userEditedLibraryMetadataTakesPrecedenceOverOnline() async throws {
        let dir = try makeFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let library = LibraryStore(storageURL: dir.appendingPathComponent("library.json"), coverDirectory: dir.appendingPathComponent("covers"))
        library.load()
        let pdfURL = dir.appendingPathComponent("paper.pdf")
        try makeRawPDF(pages: [[
            (text: "Original Paper Title", x: 60, y: 720, size: 20),
            (text: "doi: 10.1000/edited", x: 60, y: 680, size: 11)
        ]]).write(to: pdfURL)

        let fp = try ReadingHistory.fingerprint(of: pdfURL)
        library.sync(with: [ReadingRecord(
            id: UUID(), fingerprint: fp, displayName: "paper.pdf", lastPath: pdfURL.path,
            bookmarkData: nil, pageCount: 1,
            location: ReadingLocation(pageIndex: 0, pointX: 0, pointY: 0, fractionX: 0.5, fractionY: 0.5, scale: 1, fitsWidth: true, chapterY: nil, anchor: nil),
            lastOpenedAt: Date()
        )])
        let itemID = try #require(library.item(fingerprint: fp)?.id)
        library.setDetails(title: "Original Paper Title", authors: "Custom User Author", year: "2021", for: itemID)

        let online = makeAccess(in: dir, enabled: true)
        let transport = StubCitationTransport(["10.1000": .data(Data("""
        {"message":{"title":["Original Paper Title"],"author":[{"given":"Online","family":"Author"}],"published-print":{"date-parts":[[2025]]},"container-title":["Venue J."]}}
        """.utf8))])
        let reader = Reader()
        try reader.open(pdfURL)
        let window = ReadingWindow(contentRect: CGRect(x: 0, y: 0, width: 640, height: 480), styleMask: .titled, backing: .buffered, defer: false)
        window.reader = reader
        let pasteboard = NSPasteboard.withUniqueName()
        let controller = CitationController(reader: reader, window: window, library: library, online: online, transport: transport, pasteboard: pasteboard)
        controller.copyBibTeX()
        await controller.currentTask?.value
        let bib = try #require(pasteboard.string(forType: .string))
        #expect(bib.contains("Custom User Author") && !bib.contains("Online Author"))
        #expect(bib.contains("year = {2021}"))
        #expect(bib.contains("Venue J."), "missing venue still filled from online")
    }

    // MARK: - Section 6 Item 8: Menus, Shortcuts, UI Layout, Identifiers & Async Safety

    @Test func helpShortcutsAndOnlineFeatureDefaults() throws {
        #expect(HelpCenter.shortcutText.contains("⌥⌘C"))
        #expect(HelpCenter.shortcutText.contains("⇧⌥⌘C"))
        #expect(HelpCenter.shortcutText.contains("⇧⌘C"))
        let dir = try makeFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let access = OnlineAccess(storageURL: dir.appendingPathComponent("online.json"))
        #expect(!access.isEnabled(.citationLookup))
        access.setEnabled(.citationLookup, true)
        #expect(OnlineAccess(storageURL: dir.appendingPathComponent("online.json")).isEnabled(.citationLookup))
    }

    @Test func allowsCopyingRestrictionAndContextMenus() throws {
        _ = NSApplication.shared
        let dir = try makeFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let lockedCopyURL = dir.appendingPathComponent("nocopy.pdf")
        try makeQuartzPDF(
            pages: [[(text: "Restricted quotation text", x: 60, y: 700, size: 14)]],
            to: lockedCopyURL,
            keys: [kCGPDFContextOwnerPassword: "owner-pw", kCGPDFContextAllowsCopying: false]
        )

        let reader = Reader() // notes == nil
        try reader.open(lockedCopyURL)
        let doc = try #require(reader.view.document)
        try #require(doc.allowsCopying == false)
        let page = try #require(doc.page(at: 0))
        reader.view.currentSelection = page.selection(for: NSRange(location: 0, length: page.numberOfCharacters))

        let window = ReadingWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 600), styleMask: .titled, backing: .buffered, defer: false)
        window.reader = reader
        window.contentView = reader.view

        let quoteItem = NSMenuItem(title: tr("复制引文和出处"), action: #selector(ReadingWindow.copyCitationAndSource(_:)), keyEquivalent: "c")
        quoteItem.target = window
        let bibItem = NSMenuItem(title: tr("复制 BibTeX"), action: #selector(ReadingWindow.copyBibTeX(_:)), keyEquivalent: "c")
        bibItem.target = window
        #expect(!window.validateMenuItem(quoteItem), "allowsCopying == false must disable 复制引文和出处")
        #expect(window.validateMenuItem(bibItem), "复制 BibTeX remains enabled for unlocked document")

        let pasteboard = NSPasteboard.withUniqueName()
        pasteboard.clearContents()
        pasteboard.setString("KEEP", forType: .string)
        let controller = CitationController(reader: reader, window: window, online: makeAccess(in: dir), pasteboard: pasteboard)
        controller.copyCitationAndSource()
        #expect(pasteboard.string(forType: .string) == "KEEP")
        #expect(reader.view.navigationNotice != nil)

        // Open copyable PDF and verify ReadingView.menu(for:) off-highlight & on-highlight, even with notes == nil
        let normalURL = dir.appendingPathComponent("normal.pdf")
        try makeRawPDF(pages: [[(text: "Selectable quote sentence.", x: 60, y: 700, size: 14)]]).write(to: normalURL)
        try reader.open(normalURL)
        let nPage = try #require(reader.view.document?.page(at: 0))
        reader.view.currentSelection = nPage.selection(for: NSRange(location: 0, length: nPage.numberOfCharacters))
        let pt = reader.view.convert(reader.view.convert(CGPoint(x: 80, y: 700), from: nPage), to: nil)
        let event = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: pt, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
        ))
        let offMenu = try #require(reader.view.menu(for: event))
        #expect(offMenu.items.contains { $0.title == tr("复制引文和出处") })
        #expect(offMenu.items.contains { $0.title == tr("复制 BibTeX") })
    }

    @Test func previewBarActionRowFitsAt280ptInAllLanguagesWithCopyButton() {
        _ = NSApplication.shared
        for language in AppLanguage.allCases {
            AppLanguage.$forNow.withValue(language) {
                for showCopy in [true, false] {
                    let reader = Reader()
                    let bar = PreviewBar(reader: reader)
                    bar.onCopyCitation = showCopy ? {} : nil
                    bar.onCopyBibTeX = showCopy ? {} : nil
                    bar.noteActionRow.isHidden = false
                    bar.highlightButton.isHidden = false
                    bar.noteButton.isHidden = false
                    bar.askButton.isHidden = false
                    bar.copyButton.isHidden = !showCopy

                    let sidebar = NSView()
                    sidebar.translatesAutoresizingMaskIntoConstraints = false
                    bar.translatesAutoresizingMaskIntoConstraints = false
                    sidebar.addSubview(bar)
                    let width = sidebar.widthAnchor.constraint(equalToConstant: 280)
                    NSLayoutConstraint.activate([
                        width,
                        sidebar.heightAnchor.constraint(equalToConstant: 600),
                        bar.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 12),
                        bar.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -12),
                        bar.topAnchor.constraint(equalTo: sidebar.topAnchor, constant: 10)
                    ])
                    for wide in [520, 280, 340, 280] as [CGFloat] {
                        width.constant = wide
                        for _ in 0..<2 {
                            bar.needsLayout = true
                            sidebar.layoutSubtreeIfNeeded()
                        }
                        #expect(bar.noteActionRow.detachedViews.isEmpty, "\(language) copy=\(showCopy) width=\(wide)")
                        for button in [bar.highlightButton, bar.noteButton, bar.askButton] {
                            #expect(button.frame.width >= button.intrinsicContentSize.width - 1)
                            #expect(button.frame.maxX <= bar.noteActionRow.bounds.width + 1)
                        }
                        if showCopy {
                            #expect(!bar.copyButton.isHidden)
                            #expect(bar.copyButton.imagePosition == .imageOnly)
                            #expect(bar.copyButton.frame.maxX <= bar.noteActionRow.bounds.width + 1)
                        }
                    }
                }
            }
        }
    }

    @Test func libraryContextMenuIncludesCopyBibTeXForSingleItemOnly() throws {
        _ = NSApplication.shared
        let dir = try makeFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let library = LibraryStore(storageURL: dir.appendingPathComponent("library.json"), coverDirectory: dir.appendingPathComponent("covers"))
        library.load()
        library.sync(with: [
            ReadingRecord(id: UUID(), fingerprint: "A", displayName: "a.pdf", lastPath: "/tmp/a.pdf", bookmarkData: nil, pageCount: 10,
                          location: ReadingLocation(pageIndex: 0, pointX: 0, pointY: 0, fractionX: 0.5, fractionY: 0.5, scale: 1, fitsWidth: true, chapterY: nil, anchor: nil),
                          lastOpenedAt: Date())
        ])
        let suiteName = "DDReader.CitationLibrary.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let view = LibraryView(store: library, notes: nil, welcome: WelcomeView(openTarget: NSObject(), openAction: #selector(NSObject.copy)), defaults: defaults)
        var copiedItem: DDReader.LibraryItem?
        view.onCopyBibTeX = { copiedItem = $0 }
        let id = try #require(library.items.first?.id)
        let menu = try #require(view.menu(for: id))
        #expect(menu.items.contains { $0.title == tr("复制 BibTeX") })
        #expect(menu.items.last?.title == tr("从书库移除…"))
        let bibIdx = try #require(menu.items.firstIndex { $0.title == tr("复制 BibTeX") })
        menu.performActionForItem(at: bibIdx)
        #expect(copiedItem?.id == id)
    }

    @Test func identifierExtractionAndLegacyArXivYears() {
        #expect(DocumentIdentity.arXivID(in: "doi:10.1234/9901001") == nil)
        #expect(DocumentIdentity.arXivID(in: "https://doi.org/10.1234/9901001") == nil)
        #expect(DocumentIdentity.arXivID(in: "arXiv:hep-th/9901001v2") == "hep-th/9901001")
        #expect(DocumentIdentity.arXivID(in: "https://arxiv.org/abs/2503.01234v2") == "2503.01234")
        #expect(DocumentIdentity.doi(in: "See https://doi.org/10.1145/3583780.1234567.") == "10.1145/3583780.1234567")
        #expect(DocumentIdentity.doi(in: "DOI: 10.1038/nature12373,") == "10.1038/nature12373")

        let legacyFacts = DocumentFacts(pageCount: 10, earlyText: "arXiv:hep-th/9901001v1\nAbstract\nTest.")
        #expect(DocumentIdentity.year(legacyFacts, kind: .paper, fileName: "paper.pdf", currentYear: 2026) == 1999)
    }

    @Test func asyncLookupDiscardsStaleResultOnDocumentOrLibrarySwitch() async throws {
        let dir = try makeFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pdf1 = dir.appendingPathComponent("first.pdf")
        let pdf2 = dir.appendingPathComponent("second.pdf")
        try makeRawPDF(pages: [[(text: "First Paper\ndoi: 10.1000/one", x: 60, y: 700, size: 16)]]).write(to: pdf1)
        try makeRawPDF(pages: [[(text: "Second Paper", x: 60, y: 700, size: 16)]]).write(to: pdf2)

        let reader = Reader()
        var existingHandlerCalled = 0
        reader.onDocumentStateChange = { existingHandlerCalled += 1 }
        try reader.open(pdf1)

        let window = ReadingWindow(contentRect: CGRect(x: 0, y: 0, width: 640, height: 480), styleMask: .titled, backing: .buffered, defer: false)
        window.reader = reader
        let online = makeAccess(in: dir, enabled: true)
        let transport = StubCitationTransport(["10.1000": .data(Data("""
        {"message":{"title":["First Paper"],"published-print":{"date-parts":[[2024]]}}}
        """.utf8))])
        await transport.pauseNextRequest()

        let pasteboard = NSPasteboard.withUniqueName()
        pasteboard.clearContents()
        pasteboard.setString("UNCHANGED", forType: .string)

        let controller = CitationController(reader: reader, window: window, online: online, transport: transport, pasteboard: pasteboard)
        controller.copyBibTeX()
        for _ in 0..<200 where await transport.requests.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await transport.requests.count == 1)

        // Switch document while lookup is in-flight; pre-existing onDocumentStateChange must still fire.
        try reader.open(pdf2)
        #expect(existingHandlerCalled >= 1)
        await transport.resumePausedRequest()
        await controller.currentTask?.value
        #expect(pasteboard.string(forType: .string) == "UNCHANGED")
    }

    // MARK: - Gate 2 Adversarial Boundary & Regression Probes

    @Test func gate2CleanQuoteTextPreservesSoftHyphenJoinAfterFirstLine() {
        // Bug 1 regression: soft hyphen at the end of line 2+ was stripped before joining with line 3.
        let raw = "First line.\nA trans\u{00AD}\nformer block."
        #expect(CitationFormatter.cleanQuoteText(raw) == "First line. A transformer block.")
    }

    @Test func gate2CancelledLookupDoesNotFallbackToArXiv() async throws {
        let dir = try makeFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let online = makeAccess(in: dir, enabled: true)

        // Bug 2a regression: URLError(.cancelled) on DOI lookup during a cancelled Task
        // must be treated as cancellation instead of falling back to a second arXiv request.
        let cancelTransport = StubCitationTransport(defaultReply: .error(URLError(.cancelled)))
        await cancelTransport.pauseNextRequest()
        let service = CitationLookupService(transport: cancelTransport, online: online)
        let bothIDs = makeMetadata(
            title: "Test Paper",
            doi: "10.1000/cancel-me",
            arxivID: "2503.01234"
        )
        let task = Task {
            await service.resolve(local: bothIDs, confirmMismatch: { _, _ in .keepLocal })
        }
        for _ in 0..<200 where await cancelTransport.requests.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await cancelTransport.requests.count == 1)
        task.cancel()
        await cancelTransport.resumePausedRequest()
        let outcome = await task.value
        #expect(outcome.cancelled)
        #expect(await cancelTransport.requests.count == 1)
    }

    @Test func gate2CancelledControllerLookupDoesNotPromptMismatchOnStaleDocument() async throws {
        let dir = try makeFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let online = makeAccess(in: dir, enabled: true)

        // Bug 2b regression: Switching document while lookup is in-flight must not invoke
        // confirmMismatch (which presents an NSAlert modal/sheet) when the stale response arrives.
        let pdf1 = dir.appendingPathComponent("first-mismatch.pdf")
        let pdf2 = dir.appendingPathComponent("second-clean.pdf")
        try makeRawPDF(pages: [[
            (text: "First Paper Title", x: 60, y: 720, size: 20),
            (text: "Local Author", x: 60, y: 690, size: 12),
            (text: "doi: 10.1000/stale", x: 60, y: 660, size: 10)
        ]], title: "First Paper Title", author: "Local Author").write(to: pdf1)
        try makeRawPDF(pages: [[(text: "Second Paper Title", x: 60, y: 700, size: 16)]]).write(to: pdf2)

        let reader = Reader()
        try reader.open(pdf1)
        let window = ReadingWindow(contentRect: CGRect(x: 0, y: 0, width: 640, height: 480), styleMask: .titled, backing: .buffered, defer: false)
        window.reader = reader
        let staleTransport = StubCitationTransport(["10.1000": .data(Data("""
        {"message":{"title":["Completely Different Remote Title"],"published-print":{"date-parts":[[2024]]}}}
        """.utf8))])
        await staleTransport.pauseNextRequest()

        @MainActor final class PromptCounter { var calls = 0 }
        let counter = PromptCounter()
        let pasteboard = NSPasteboard.withUniqueName()
        pasteboard.clearContents()
        pasteboard.setString("SENTINEL", forType: .string)
        let controller = CitationController(
            reader: reader,
            window: window,
            online: online,
            transport: staleTransport,
            pasteboard: pasteboard,
            confirmMismatch: { _, _ in
                counter.calls += 1
                return .useOnline
            }
        )
        controller.copyBibTeX()
        let inflight = controller.currentTask
        for _ in 0..<200 where await staleTransport.requests.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        try reader.open(pdf2)
        await staleTransport.resumePausedRequest()
        await inflight?.value
        #expect(counter.calls == 0)
        #expect(pasteboard.string(forType: .string) == "SENTINEL")
    }

    @Test func gate2CiteKeyDigitLeadingTitleAndVenueDowngrades() throws {
        let digitLeading = makeMetadata(title: "3D Gaussian Splatting", authors: [], year: nil)
        #expect(try parseBibTeX(CitationFormatter.formatBibTeX(digitLeading, fallbackTitle: "doc")).key == "ref3d")

        let cjkAuthorDigitTitle = makeMetadata(title: "2025年度报告", authors: ["张三"], year: nil)
        #expect(try parseBibTeX(CitationFormatter.formatBibTeX(cjkAuthorDigitTitle, fallbackTitle: "doc")).key == "ref2025")

        let articleNoVenue = makeMetadata(title: "No Journal", authors: ["Ada Lovelace"], year: 1843, entryKind: .article, journal: "   ", booktitle: nil)
        #expect(try parseBibTeX(CitationFormatter.formatBibTeX(articleNoVenue, fallbackTitle: "doc")).type == "misc")

        let inprocNoVenue = makeMetadata(title: "No Conf", authors: ["Ada Lovelace"], year: 1843, entryKind: .inproceedings, journal: nil, booktitle: "")
        #expect(try parseBibTeX(CitationFormatter.formatBibTeX(inprocNoVenue, fallbackTitle: "doc")).type == "misc")
    }

    @Test func gate2IndexedLibraryItemStillExtractsPageZeroIdentifiersAndKeepsOwnFields() async throws {
        let dir = try makeFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let library = LibraryStore(storageURL: dir.appendingPathComponent("library.json"), coverDirectory: dir.appendingPathComponent("covers"))
        library.load()
        let pdfURL = dir.appendingPathComponent("indexed.pdf")
        try makeRawPDF(pages: [[
            (text: "Indexed Paper Title", x: 60, y: 720, size: 20),
            (text: "arXiv:2503.01234v2", x: 60, y: 690, size: 11),
            (text: "doi: 10.1000/indexed-doi", x: 60, y: 670, size: 11)
        ]]).write(to: pdfURL)

        let fp = try ReadingHistory.fingerprint(of: pdfURL)
        library.sync(with: [ReadingRecord(
            id: UUID(), fingerprint: fp, displayName: "indexed.pdf", lastPath: pdfURL.path,
            bookmarkData: nil, pageCount: 1,
            location: ReadingLocation(pageIndex: 0, pointX: 0, pointY: 0, fractionX: 0.5, fractionY: 0.5, scale: 1, fitsWidth: true, chapterY: nil, anchor: nil),
            lastOpenedAt: Date()
        )])
        let itemID = try #require(library.item(fingerprint: fp)?.id)
        library.setDetails(title: "Indexed Paper Title", authors: "Own Author", year: "2022", for: itemID)

        let reader = Reader()
        try reader.open(pdfURL)
        let doc = try #require(reader.view.document)
        let item = try #require(library.item(fingerprint: fp))
        let local = CitationMetadataExtractor.extractFromOpenDocument(document: doc, fileName: "indexed.pdf", item: item)
        #expect(local.metadata.doi == "10.1000/indexed-doi")
        #expect(local.metadata.arxivID == "2503.01234")
        #expect(local.metadata.authors == ["Own Author"])
        #expect(local.metadata.year == 2022)
    }

    @Test func gate2PreviewBarCopyButtonVisibilityToggleAt280ptSameInstance() {
        _ = NSApplication.shared
        for language in AppLanguage.allCases {
            AppLanguage.$forNow.withValue(language) {
                let reader = Reader()
                let bar = PreviewBar(reader: reader)
                bar.onCopyCitation = {}
                bar.onCopyBibTeX = {}
                bar.noteActionRow.isHidden = false
                bar.highlightButton.isHidden = false
                bar.noteButton.isHidden = false
                bar.askButton.isHidden = false

                let sidebar = NSView()
                sidebar.translatesAutoresizingMaskIntoConstraints = false
                bar.translatesAutoresizingMaskIntoConstraints = false
                sidebar.addSubview(bar)
                NSLayoutConstraint.activate([
                    sidebar.widthAnchor.constraint(equalToConstant: 280),
                    sidebar.heightAnchor.constraint(equalToConstant: 600),
                    bar.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 12),
                    bar.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -12),
                    bar.topAnchor.constraint(equalTo: sidebar.topAnchor, constant: 10)
                ])

                for showCopy in [false, true, false, true] {
                    bar.copyButton.isHidden = !showCopy
                    for _ in 0..<2 {
                        bar.needsLayout = true
                        sidebar.layoutSubtreeIfNeeded()
                    }
                    #expect(bar.noteActionRow.detachedViews.isEmpty, "\(language) showCopy=\(showCopy)")
                    for button in [bar.highlightButton, bar.noteButton, bar.askButton] {
                        #expect(button.frame.width >= button.intrinsicContentSize.width - 1)
                        #expect(button.frame.maxX <= bar.noteActionRow.bounds.width + 1)
                    }
                    if showCopy {
                        #expect(bar.copyButton.superview === bar.noteActionRow)
                        #expect(bar.copyButton.frame.maxX <= bar.noteActionRow.bounds.width + 1)
                    } else {
                        #expect(bar.copyButton.superview == nil)
                    }
                }
            }
        }
    }
}
