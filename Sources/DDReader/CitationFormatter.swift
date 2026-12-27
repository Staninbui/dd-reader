import Foundation
import PDFKit

enum CitationSourceKind: String, Equatable, Sendable {
    case article, inproceedings, book, misc
}

struct CitationMetadata: Equatable, Sendable {
    var title: String?
    var authors: [String]
    var year: Int?
    var kind: LibraryKind
    var entryKind: CitationSourceKind?
    var journal: String?
    var booktitle: String?
    var publisher: String?
    var volume: String?
    var number: String?
    var pages: String?
    var doi: String?
    var arxivID: String?
    var url: String?

    init(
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
    ) {
        self.title = title
        self.authors = authors
        self.year = year
        self.kind = kind
        self.entryKind = entryKind
        self.journal = journal
        self.booktitle = booktitle
        self.publisher = publisher
        self.volume = volume
        self.number = number
        self.pages = pages
        self.doi = doi
        self.arxivID = arxivID
        self.url = url
    }
}

struct CitationPageRef: Equatable, Sendable {
    let pageIndex: Int
    let printedLabel: String?
}

enum CitationFormatter {
    private static let citeKeyStopWords: Set<String> = [
        "a", "an", "the", "on", "of", "in", "for", "to"
    ]

    private static let nonDecomposingFoldMap: [Character: String] = [
        "ø": "o", "Ø": "o",
        "ł": "l", "Ł": "l",
        "ß": "ss", "ẞ": "ss",
        "æ": "ae", "Æ": "ae",
        "œ": "oe", "Œ": "oe",
        "ð": "d", "Ð": "d",
        "þ": "th", "Þ": "th"
    ]

    // MARK: - Quote Text Cleaning

    @MainActor
    static func cleanQuote(selection: PDFSelection, document: PDFDocument) -> String {
        let linePieces = selection.selectionsByLine()
        guard !linePieces.isEmpty else {
            return cleanQuoteText(selection.string ?? "")
        }

        let hasScannedPage = selection.pages.contains { PageReading.of($0) != nil }
        if !hasScannedPage, let preview = WordPreview(selection, document: document) {
            return cleanQuoteText(preview.flowing)
        }

        struct PageBucket {
            let page: PDFPage
            var pieces: [PDFSelection]
        }

        var buckets: [PageBucket] = []
        for piece in linePieces {
            guard let page = piece.pages.first, page.document === document else { continue }
            if let lastIndex = buckets.indices.last, buckets[lastIndex].page === page {
                buckets[lastIndex].pieces.append(piece)
            } else {
                buckets.append(PageBucket(page: page, pieces: [piece]))
            }
        }

        guard !buckets.isEmpty else {
            return cleanQuoteText(selection.string ?? "")
        }

        var pageTexts: [String] = []
        for bucket in buckets {
            if PageReading.of(bucket.page) != nil {
                let items = bucket.pieces.compactMap { piece -> (text: String, box: CGRect)? in
                    guard let text = piece.string else { return nil }
                    return (text, piece.bounds(for: bucket.page))
                }
                let reordered = ReadingOrder.text(of: items)
                if !reordered.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    pageTexts.append(reordered)
                }
            } else {
                var pageText = ""
                var previousBox: CGRect?
                for piece in bucket.pieces {
                    guard let text = piece.string?.trimmingCharacters(in: .newlines),
                          !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                    let box = piece.bounds(for: bucket.page)
                    if let prev = previousBox, !pageText.isEmpty {
                        let sameVisualLine = !prev.isNull && !box.isNull
                            && abs(prev.midY - box.midY) < max(prev.height, box.height) * 0.5
                        if sameVisualLine {
                            if let last = pageText.unicodeScalars.last,
                               let first = text.unicodeScalars.first(where: { !CharacterSet.whitespacesAndNewlines.contains($0) }),
                               WordPreview.joinsWithoutSpace(last), WordPreview.joinsWithoutSpace(first) {
                                // Join CJK characters on the same line without adding spaces.
                            } else {
                                pageText += " "
                            }
                        } else {
                            pageText += "\n"
                        }
                    }
                    pageText += text
                    previousBox = box
                }
                if !pageText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    pageTexts.append(pageText)
                }
            }
        }

        return cleanQuoteText(pageTexts.joined(separator: "\n"))
    }

    static func cleanQuoteText(_ raw: String, dictionary: OfflineDictionary? = WordPreview.dictionary) -> String {
        var text = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        if ScanText.isSpaced(text) {
            text = ScanText.joined(text, acrossLines: false, spaced: true).text
        }
        let lines = text
            .components(separatedBy: "\n")
            .map { line in
                line
                    .replacingOccurrences(of: "\u{00A0}", with: " ")
                    .replacingOccurrences(of: "\t", with: " ")
                    .trimmingCharacters(in: .whitespaces)
            }
            .filter { !$0.isEmpty }

        guard !lines.isEmpty else { return "" }

        var joined = ""
        for nextLine in lines {
            let trailingSoftHyphen = nextLine.last == "\u{00AD}"
            let next = nextLine.replacingOccurrences(of: "\u{00AD}", with: "")
            guard !next.isEmpty else {
                if trailingSoftHyphen && !joined.isEmpty && joined.last != "\u{00AD}" {
                    joined.append("\u{00AD}")
                }
                continue
            }
            if joined.isEmpty {
                joined = trailingSoftHyphen ? next + "\u{00AD}" : next
                continue
            }
            if joined.last == "\u{00AD}" {
                while joined.last == "\u{00AD}" {
                    joined.removeLast()
                }
                joined += next
                if trailingSoftHyphen { joined.append("\u{00AD}") }
                continue
            }
            if let mark = joined.last, "-‐‑".contains(mark) {
                let left = String(joined.dropLast().reversed().prefix(while: WordPreview.isWordPart).reversed())
                let right = String(next.prefix(while: WordPreview.isWordPart))
                let decision = WordPreview.$dictionary.withValue(dictionary) {
                    WordPreview.join(left, right, mark, text)
                }
                switch decision {
                case .remove:
                    joined.removeLast()
                    joined += next
                    if trailingSoftHyphen { joined.append("\u{00AD}") }
                    continue
                case .keep:
                    joined += next
                    if trailingSoftHyphen { joined.append("\u{00AD}") }
                    continue
                case .uncertain:
                    if left.last?.isLowercase == true && right.first?.isLowercase == true {
                        joined.removeLast()
                    }
                    joined += next
                    if trailingSoftHyphen { joined.append("\u{00AD}") }
                    continue
                }
            }

            if let last = joined.unicodeScalars.last,
               let first = next.unicodeScalars.first(where: { !CharacterSet.whitespacesAndNewlines.contains($0) }),
               WordPreview.joinsWithoutSpace(last), WordPreview.joinsWithoutSpace(first) {
                joined += next
            } else {
                joined += " " + next
            }
            if trailingSoftHyphen { joined.append("\u{00AD}") }
        }

        return joined
            .replacingOccurrences(of: "\u{00AD}", with: "")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: #"[\r\n\t ]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Page Display & Citation

    static func formatPageDisplay(_ pages: [CitationPageRef]) -> String {
        var ordered: [CitationPageRef] = []
        var seen: Set<Int> = []
        for page in pages.sorted(by: { $0.pageIndex < $1.pageIndex }) where seen.insert(page.pageIndex).inserted {
            ordered.append(page)
        }
        guard let first = ordered.first, let last = ordered.last else { return "" }

        let firstLabel = first.printedLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let firstLabel, !firstLabel.isEmpty {
            if ordered.count == 1 || last.pageIndex == first.pageIndex {
                return tr("印刷页 \(firstLabel)")
            }
            let lastLabel = last.printedLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let lastLabel, !lastLabel.isEmpty, lastLabel != firstLabel {
                return tr("印刷页 \(firstLabel)–\(lastLabel)")
            }
            return tr("印刷页 \(firstLabel)（跨 PDF 第 \(first.pageIndex + 1)–\(last.pageIndex + 1) 页）")
        }

        if ordered.count == 1 || last.pageIndex == first.pageIndex {
            return tr("PDF 第 \(first.pageIndex + 1) 页")
        }
        return tr("PDF 第 \(first.pageIndex + 1)–\(last.pageIndex + 1) 页")
    }

    static func formatCitation(
        quote: String,
        metadata: CitationMetadata,
        pages: [CitationPageRef],
        fallbackTitle: String
    ) -> String {
        let cleanedQuote = quote
            .replacingOccurrences(of: #"[\r\n]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let authors = metadata.authors
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let authorLine: String? = if authors.isEmpty {
            nil
        } else if authors.count <= 3 {
            authors.joined(separator: ", ")
        } else {
            tr("\(authors.prefix(3).joined(separator: ", ")) 等")
        }

        let yearString = metadata.year.map(String.init)
        let titleCandidate = metadata.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let titleString = (titleCandidate?.isEmpty == false ? titleCandidate : nil)
            ?? fallbackTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let pageDisplay = formatPageDisplay(pages)

        let sourceParts = [authorLine, yearString, titleString.isEmpty ? nil : titleString, pageDisplay.isEmpty ? nil : pageDisplay]
            .compactMap { $0 }
        let source = sourceParts.joined(separator: tr("，"))
        return tr("“\(cleanedQuote)”（\(source)）")
    }

    // MARK: - BibTeX

    static func formatBibTeX(_ metadata: CitationMetadata, fallbackTitle: String) -> String {
        let entryType = resolvedEntryKind(for: metadata)
        let key = citeKey(for: metadata, fallbackTitle: fallbackTitle)

        let cleanedAuthors = metadata.authors
            .map { escapeBibTeXValue($0) }
            .filter { !$0.isEmpty }
            .joined(separator: " and ")

        let rawTitle = metadata.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = (rawTitle?.isEmpty == false ? rawTitle! : fallbackTitle)
        let titleValue = escapeBibTeXValue(resolvedTitle)
        let yearValue = metadata.year.map(String.init) ?? ""

        var fields: [(name: String, value: String)] = [
            ("author", cleanedAuthors),
            ("title", titleValue),
            ("year", yearValue)
        ]

        func appendProse(_ name: String, _ raw: String?) {
            guard let raw else { return }
            let escaped = escapeBibTeXValue(raw)
            if !escaped.isEmpty {
                fields.append((name, escaped))
            }
        }

        func appendIdentifier(_ name: String, _ raw: String?) {
            guard let raw else { return }
            let escaped = escapeBibTeXIdentifier(raw)
            if !escaped.isEmpty {
                fields.append((name, escaped))
            }
        }

        appendProse("journal", metadata.journal)
        appendProse("booktitle", metadata.booktitle)
        appendProse("publisher", metadata.publisher)
        appendProse("volume", metadata.volume)
        appendProse("number", metadata.number)
        appendProse("pages", metadata.pages)

        if let arxivID = metadata.arxivID {
            let escapedID = escapeBibTeXIdentifier(arxivID)
            if !escapedID.isEmpty {
                fields.append(("eprint", escapedID))
                fields.append(("archivePrefix", "arXiv"))
            }
        }

        appendIdentifier("doi", metadata.doi)
        appendIdentifier("url", metadata.url)

        let renderedFields = fields.map { field in
            "  \(field.name) = {\(field.value)},"
        }.joined(separator: "\n")

        return "@\(entryType.rawValue){\(key),\n\(renderedFields)\n}"
    }

    static func resolvedEntryKind(for metadata: CitationMetadata) -> CitationSourceKind {
        let hasJournal = metadata.journal?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        let hasBooktitle = metadata.booktitle?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false

        if let requested = metadata.entryKind {
            switch requested {
            case .article:
                if hasJournal { return .article }
                if hasBooktitle { return .inproceedings }
                return .misc
            case .inproceedings:
                if hasBooktitle { return .inproceedings }
                if hasJournal { return .article }
                return .misc
            case .book, .misc:
                return requested
            }
        }
        if hasJournal { return .article }
        if hasBooktitle { return .inproceedings }
        if metadata.kind == .book { return .book }
        return .misc
    }

    static func citeKey(for metadata: CitationMetadata, fallbackTitle: String) -> String {
        let authorToken: String = {
            guard let firstAuthor = metadata.authors
                .map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) })
                .first(where: { !$0.isEmpty }) else { return "" }
            let lastWord = firstAuthor.split(whereSeparator: \.isWhitespace).last.map(String.init) ?? firstAuthor
            let folded = foldASCIIAlnum(lastWord)
            return folded.contains(where: { $0 >= "a" && $0 <= "z" }) ? folded : ""
        }()

        let yearToken = metadata.year.map(String.init) ?? ""

        let rawTitle = metadata.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let titleSource = (rawTitle?.isEmpty == false ? rawTitle! : fallbackTitle)
        let titleToken: String = {
            let words = titleSource
                .split(whereSeparator: \.isWhitespace)
                .map { foldASCIIAlnum(String($0)) }
                .filter { $0.count >= 2 && !citeKeyStopWords.contains($0) }
            return words.first ?? ""
        }()

        let combined = authorToken + yearToken + titleToken
        guard !combined.isEmpty else { return "document" }
        if let first = combined.first, first >= "a", first <= "z" {
            return combined
        }
        return "ref" + combined
    }

    private static func foldASCIIAlnum(_ text: String) -> String {
        var mapped = ""
        mapped.reserveCapacity(text.count)
        for char in text {
            if let replacement = nonDecomposingFoldMap[char] {
                mapped += replacement
            } else {
                mapped.append(char)
            }
        }
        let folded = mapped.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        return String(folded.unicodeScalars.compactMap { scalar -> Character? in
            if (scalar.value >= 0x61 && scalar.value <= 0x7A) || (scalar.value >= 0x30 && scalar.value <= 0x39) {
                return Character(scalar)
            }
            if scalar.value >= 0x41 && scalar.value <= 0x5A, let lower = Unicode.Scalar(scalar.value + 32) {
                return Character(lower)
            }
            return nil
        })
    }

    static func escapeBibTeXValue(_ raw: String) -> String {
        let normalized = raw
            .precomposedStringWithCanonicalMapping
            .replacingOccurrences(of: #"[\r\n\t]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        var out = ""
        out.reserveCapacity(normalized.count)
        for char in normalized {
            switch char {
            case "\\": out += "\\textbackslash{}"
            case "{": out += "\\{"
            case "}": out += "\\}"
            case "&": out += "\\&"
            case "%": out += "\\%"
            case "$": out += "\\$"
            case "#": out += "\\#"
            case "_": out += "\\_"
            case "~": out += "\\textasciitilde{}"
            case "^": out += "\\textasciicircum{}"
            default: out.append(char)
            }
        }
        return out
    }

    static func escapeBibTeXIdentifier(_ raw: String) -> String {
        let stripped = raw
            .precomposedStringWithCanonicalMapping
            .replacingOccurrences(of: #"[\s\r\n]+"#, with: "", options: .regularExpression)

        var out = ""
        out.reserveCapacity(stripped.count)
        for char in stripped {
            switch char {
            case "\\": out += "\\textbackslash{}"
            case "%": out += "\\%"
            case "{": out += "\\{"
            case "}": out += "\\}"
            default: out.append(char)
            }
        }
        return out
    }
}
