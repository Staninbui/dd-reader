// kept: file. Words looked for in papers.
import Foundation

/// One line of a page with the size it is set in, measured on the page.
struct PageLine: Equatable, Sendable {
    let text: String
    /// Height of the line's box in points; follows the font size.
    let height: Double
    /// 0 at the top edge of the page, 1 at the bottom.
    let top: Double
    /// Where it starts, in points from the page's origin.
    var left = 0.0
}

/// A run of text as PDFKit hands it out, with its place on the page (y grows upwards).
/// One printed line can come in several, cut even inside a word, and not from left to right.
struct LinePiece: Equatable, Sendable {
    let text: String
    let box: CGRect
    /// Point size of the type, 0 when the file doesn't say.
    let size: Double
}

extension PageLine {
    /// Puts pieces that stand next to each other on one baseline back into printed lines.
    static func assemble(_ pieces: [LinePiece], on page: CGRect) -> [PageLine] {
        let pieces = pieces.filter { !DocumentIdentity.squeeze($0.text).isEmpty && $0.box.width > 0 && $0.box.height > 0 }
        guard page.height > 1, page.width > 1, !pieces.isEmpty else { return [] }
        // Some files set everything at size 1 and stretch it on the page. A page with one size says
        // nothing about its title, so the boxes decide there. The two are never mixed on a page.
        let sized = pieces.filter { $0.size > 0 }
        let bySize = Set(sized.map { ($0.size * 10).rounded() }).count > 1 && sized.count * 10 >= pieces.count * 9

        let lines = groups(of: pieces).map { parts in
            (parts: parts, box: parts.reduce(CGRect.null) { $0.union($1.box) })
        }
        return lines.compactMap { line in
            let text = DocumentIdentity.squeeze(joined(line.parts.sorted { $0.box.minX < $1.box.minX }))
            // Set sideways, like the stamp in the margin of a preprint, whole or letter by letter.
            if text.count > 4, line.box.height > line.box.width * 1.5 { return nil }
            let margin = page.width * 0.08
            if text.count < 2, line.box.midX < page.minX + margin || line.box.midX > page.maxX - margin { return nil }
            // The longest part sets the size; a raised mark or a formula beside it doesn't.
            guard let main = line.parts.max(by: { $0.text.count < $1.text.count }) else { return nil }
            return PageLine(text: text, height: bySize ? main.size : Double(main.box.height),
                            top: Double((page.maxY - line.box.maxY) / page.height), left: Double(line.box.minX))
        }
    }

    /// The lines from top to bottom, those on one row from left to right. A file may store them in any order.
    static func topDown(_ lines: [PageLine]) -> [PageLine] {
        var rows: [[PageLine]] = []
        for line in lines.sorted(by: { $0.top < $1.top }) {
            if let first = rows.last?.first, line.top - first.top <= 0.006 {
                rows[rows.count - 1].append(line)
            } else {
                rows.append([line])
            }
        }
        return rows.flatMap { row in row.sorted { $0.left < $1.left } }
    }

    /// Pieces that touch, directly or through others, in the order in which each line first appears.
    /// All pieces are placed before any line is read: a letter can arrive after its right-hand neighbour,
    /// or after the line below.
    private static func groups(of pieces: [LinePiece]) -> [[LinePiece]] {
        var root = Array(pieces.indices)
        func find(_ index: Int) -> Int {
            var index = index
            while root[index] != index {
                root[index] = root[root[index]]
                index = root[index]
            }
            return index
        }
        let downwards = pieces.indices.sorted { pieces[$0].box.maxY > pieces[$1].box.maxY }
        for (position, one) in downwards.enumerated() {
            for other in downwards[(position + 1)...] {
                guard pieces[other].box.maxY > pieces[one].box.minY else { break }
                guard touch(pieces[one].box, pieces[other].box) else { continue }
                let (a, b) = (find(one), find(other))
                // The earlier piece leads, so a line keeps the place of its first piece.
                if a != b { root[max(a, b)] = min(a, b) }
            }
        }
        return Dictionary(grouping: pieces.indices, by: find)
            .sorted { $0.key < $1.key }
            .map { group in group.value.map { pieces[$0] } }
    }

    /// Side by side on one baseline, no further apart than a wide space.
    private static func touch(_ one: CGRect, _ other: CGRect) -> Bool {
        let low = min(one.height, other.height), high = max(one.height, other.height)
        // A large initial stands beside several lines and belongs to none of them.
        guard low >= high * 0.4, min(one.maxY, other.maxY) - max(one.minY, other.minY) >= low * 0.6 else { return false }
        let gap = max(one.minX - other.maxX, other.minX - one.maxX)
        return gap < high && gap > -high * 0.5
    }

    private static func joined(_ parts: [LinePiece]) -> String {
        var result = ""
        var last: CGRect?
        for part in parts {
            if let last, part.box.minX - last.maxX > min(last.height, part.box.height) * 0.12 { result += " " }
            result += part.text
            last = part.box
        }
        return result
    }
}

/// What can be read from a PDF without opening it for the reader.
struct DocumentFacts: Equatable, Sendable {
    var pageCount: Int
    var metaTitle: String?
    var metaAuthor: String?
    /// Year the file was made, the last resort for a paper's year.
    var metaYear: Int?
    /// The first page's lines, top to bottom, without rotated ones.
    var lines: [PageLine] = []
    /// Text of the first pages, line breaks kept.
    var earlyText = ""
    var landscape = false
    var hasForm = false
}

/// Title, authors, year and kind of a PDF, worked out on this Mac from the file alone.
///
/// Papers arrive as `2503.01234v2.pdf` or `main-final(3).pdf` with no cover, so for them the first
/// page is asked before the file name. Books are usually named after themselves.
struct DocumentIdentity: Equatable, Sendable {
    var title: String?
    var authors: [String] = []
    var year: Int?
    var kind = LibraryKind.other
    var text: String?

    static let textLimit = 4000

    static func identify(_ facts: DocumentFacts, fileName: String,
                         currentYear: Int = Calendar(identifier: .gregorian).component(.year, from: Date())) -> DocumentIdentity {
        var identity = DocumentIdentity()
        identity.kind = kind(of: facts, fileName: fileName)
        let name = LibraryItem.nameWithoutExtension(fileName)
        let named = isMeaningful(fileName: name) ? tidy(fileName: name) : nil
        let meta = facts.metaTitle.flatMap { isJunk(title: $0, fileName: name) ? nil : squeeze($0) }
        let onPage = titleLines(in: facts.lines)
        let pageTitle = onPage.map { join($0.map { facts.lines[$0].text }) }

        switch identity.kind {
        case .paper:
            // A stored title that also stands on the page is the title, cleanly typed.
            if let meta, letters(facts.earlyText).contains(letters(meta)), letters(meta).count >= 8 {
                identity.title = meta
            } else {
                identity.title = pageTitle ?? meta ?? named
            }
        case .book:
            identity.title = meta ?? named ?? pageTitle
        case .other:
            // A name with words apart was typed by someone; `lecture_notes_04` rarely says enough.
            let typed = named.flatMap { _ in name.contains(" ") || name.unicodeScalars.contains(where: isCJK) ? named : nil }
            identity.title = typed ?? meta ?? pageTitle ?? named
        }

        // On slides and forms the line under the title is a date or a label, not a person.
        let page = identity.kind == .other ? nil : onPage
        let wholeTitle = letters(identity.title ?? "")
        // A long title on a cover can reach the lines below the ones taken for it.
        identity.authors = authors(facts, title: page).filter { !wholeTitle.contains(letters($0)) }
        identity.year = year(facts, kind: identity.kind, fileName: name, currentYear: currentYear)
        let text = facts.earlyText.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        identity.text = text.isEmpty ? nil : String(text.prefix(textLimit))
        return identity
    }

    // MARK: Kind

    static func kind(of facts: DocumentFacts, fileName: String) -> LibraryKind {
        if facts.hasForm || facts.landscape { return .other }
        let text = facts.earlyText
        let name = LibraryItem.nameWithoutExtension(fileName)
        if matches(#"(?i)\bISBN\b"#, text), facts.pageCount >= 40 { return .book }
        let hasAbstract = matches(#"(?im)^\s*(a\s?b\s?s\s?t\s?r\s?a\s?c\s?t|summary)\b"#, text)
            || matches(#"(?m)^\s*[\[【〔]?\s*(摘\s*要|要\s*旨|概\s*要|抄\s*録|あらまし|초\s*록)"#, text)
        let isThesis = matches(#"(?i)\b(thesis|dissertation)\b|学位论文|學位論文|博士論文|修士論文"#, text)
        if isThesis, hasAbstract || facts.pageCount >= 40 { return .paper }
        if facts.pageCount <= 80 {
            let hasNumber = arXivID(in: name) != nil || arXivID(in: text) != nil
                || matches(#"(?i)\bdoi\b\s*[:.]|doi\.org/10\.|\b10\.\d{4,9}/\S+"#, text)
            if hasAbstract || hasNumber { return .paper }
            let clues = [#"(?i)\bet al\b"#, #"(?i)\bkey\s?words\b|关键词|キーワード"#, #"\[\d{1,3}(,\s*\d{1,3})*\]"#,
                         #"(?i)\b(proceedings|journal|conference|transactions) (of|on)\b"#,
                         #"(?im)^\s*(1|I)\.?\s+introduction\b"#]
                .filter { matches($0, text) }.count
            if clues >= 2 { return .paper }
        }
        return facts.pageCount >= 100 ? .book : .other
    }

    // MARK: Title

    /// Which lines of the first page are its title: the largest type in the upper part, and the
    /// lines of the same size right after it.
    static func titleLines(in lines: [PageLine]) -> [Int]? {
        let usable = lines.indices.filter { index in
            let line = lines[index]
            return line.top < 0.62 && letters(line.text).count >= 2 && arXivID(in: line.text) == nil
                && !matches(#"(?i)^\s*(abstract|contents|table of contents|doi\b|https?://|www\.)"#, line.text)
        }
        guard !usable.isEmpty else { return nil }
        /// The lines around `start` set in the same size, in reading order.
        func block(from start: Int) -> [Int] {
            var result = [start]
            let size = lines[start].height
            for step in [1, -1] {
                var previous = start
                for next in step > 0 ? usable : usable.reversed()
                where (next - start) * step > 0 && result.count < 6 {
                    let gap = (lines[next].top - lines[previous].top) * Double(step)
                    guard abs(next - previous) <= 2, abs(lines[next].height - size) <= size * 0.18,
                          gap >= -0.002, gap < 0.09,
                          !matches(#"^\s*\S+\s+\d{1,2},?\s+(19|20)\d{2}\s*$"#, lines[next].text) else { break }
                    result.append(next)
                    previous = next
                }
            }
            return result.sorted()
        }
        // A journal's name or a logo can be set larger than the title. It is short; a title rarely is.
        var tried = Set<Int>()
        var fallback: [Int]?
        for start in usable.sorted(by: { lines[$0].height != lines[$1].height ? lines[$0].height > lines[$1].height : $0 < $1 }) {
            guard !tried.contains(start) else { continue }
            let found = block(from: start)
            tried.formUnion(found)
            fallback = fallback ?? found
            let largest = lines[fallback![0]].height
            guard lines[start].height >= largest * 0.5 else { break }
            // Below a title of one or two words come the authors and the date, and that title stands.
            if found != fallback, found.contains(where: { isByline(lines[$0].text) }) { return fallback }
            if weight(of: join(found.map { lines[$0].text })) >= 3 { return found }
        }
        return fallback
    }

    /// Two people or more, or a date.
    private static func isByline(_ line: String) -> Bool {
        names(in: line).count > 1
            || matches(#"(?i)^\s*(\d{1,2}\s+)?(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\.?,?\s+(\d{1,2},?\s+)?(19|20)\d{2}\b"#, line)
    }

    /// Words, where each two CJK characters count as one.
    private static func weight(of text: String) -> Int {
        let cjk = text.unicodeScalars.filter(isCJK).count
        let words = text.split(whereSeparator: { !$0.isLetter }).filter { word in
            word.count > 1 && !word.unicodeScalars.contains(where: isCJK)
        }.count
        return words + cjk / 2
    }

    static func join(_ parts: [String]) -> String {
        var result = ""
        for part in parts.map(squeeze) where !part.isEmpty {
            if result.isEmpty { result = part; continue }
            if let last = result.unicodeScalars.last, let first = part.unicodeScalars.first {
                if last == "-", CharacterSet.lowercaseLetters.contains(first) {
                    // "Long-\nContext" keeps its hyphen; "transfor-\nmer" loses it.
                    result.removeLast()
                } else if !(isCJK(last) && isCJK(first)), last != "-" {
                    result += " "
                }
            }
            result += part
        }
        return String(result.trimmingCharacters(in: CharacterSet(charactersIn: " *∗†‡§").union(.whitespaces)).prefix(300))
    }

    static func isJunk(title: String, fileName: String) -> Bool {
        let title = squeeze(title)
        let plain = letters(title)
        if plain.count < 4 && title.unicodeScalars.filter(isCJK).count < 2 { return true }
        if plain == letters(fileName), !isMeaningful(fileName: fileName) { return true }
        return matches(#"(?i)^(untitled|无标题|無題|title|paper title|microsoft|powerpoint|slide 1|document\d*|print|scan|作成中)\b"#, title)
            || matches(#"(?i)\.(docx?|dvi|tex|indd|pdf|pptx?|xlsx?|ps|eps|qxd|fm|p65)$"#, title)
            || matches(#"(?i)^(arxiv|doi|pii|\d)[\S]*$"#, title)
            || matches(#"^[\w.\-]+$"#, title) && matches(#"\d"#, title)
    }

    /// Names like `Designing Quiet Software` or `海岸线上的数学`, not `main-final(3)` or `2503.01234v2`.
    static func isMeaningful(fileName name: String) -> Bool {
        if arXivID(in: name) != nil { return false }
        let cjk = name.unicodeScalars.filter(isCJK).count
        if cjk >= 3 { return true }
        let empty: Set<String> = ["main", "final", "paper", "download", "document", "fulltext", "full", "text", "article",
                                  "camera", "ready", "version", "draft", "copy", "submission", "manuscript", "file",
                                  "print", "scan", "untitled", "output", "sample", "input", "revised", "preprint", "pdf"]
        let words = name.split(whereSeparator: { !$0.isLetter }).map { $0.lowercased() }.filter { $0.count >= 3 && !empty.contains($0) }
        let digits = name.filter(\.isNumber).count
        return words.count >= 2 && digits * 2 <= name.count
    }

    static func tidy(fileName name: String) -> String {
        var text = name
        if !text.contains(" ") {
            text = text.replacingOccurrences(of: "_", with: " ")
            if !text.contains(" ") { text = text.replacingOccurrences(of: "-", with: " ") }
        }
        text = text.replacingOccurrences(of: #"\s*[\(（]\d{1,2}[\)）]\s*$"#, with: "", options: .regularExpression)
        return squeeze(text)
    }

    // MARK: Authors

    static func authors(_ facts: DocumentFacts, title: [Int]?) -> [String] {
        if let meta = facts.metaAuthor {
            let names = Self.names(in: meta)
            let page = letters(facts.earlyText)
            // An account name such as "admin" is not on the page.
            if !names.isEmpty, names.allSatisfy({ page.contains(letters($0.split(separator: " ").last.map(String.init) ?? $0)) }) {
                return names
            }
        }
        guard let last = title?.last else { return [] }
        var found: [String] = []
        for index in facts.lines.indices where index > last && index <= last + 8 {
            let line = facts.lines[index].text
            if matches(#"(?i)^\s*(abstract|summary|keywords|introduction|1\s)|摘\s*要|要\s*旨|概\s*要"#, line) { break }
            let here = names(in: line)
            if here.isEmpty {
                if !found.isEmpty { break }
                continue
            }
            for name in here where !found.contains(name) { found.append(name) }
            if found.count >= 12 { break }
        }
        return found
    }

    /// The people in a line, or nothing if the line is something else (an address, a sentence).
    static func names(in line: String) -> [String] {
        let organisation = #"(?i)universit|institut|department|\bdept\b|laborator|\blabs?\b|school|college|\binc\b|\bltd\b|corporation|\bcorp\b|research|cent(er|re)\b|academy|clinic|hospital|google|microsoft|\bproject\b|\bteam\b|\bgroup\b|\bversion\b|\bedition\b|\bindex\b|\bdraft\b|@|https?:|大学|大學|学院|研究|公司|株式会社|学部|学科|\d{4}"#
        if matches(organisation, line) { return [] }
        var text = line.replacingOccurrences(of: #"[\d¹²³⁴⁵⁶⁷⁸⁹⁰*∗†‡§¶#⋆✉]+"#, with: " , ", options: .regularExpression)
        text = text.replacingOccurrences(of: #"(?i)\s+(and|und|et|&)\s+|[;；、，·•|]"#, with: " , ", options: .regularExpression)
        let parts = text.split(separator: ",").map { squeeze(String($0)) }.filter { !$0.isEmpty }
        guard !parts.isEmpty else { return [] }
        var names: [String] = []
        for part in parts {
            if part.unicodeScalars.contains(where: isCJK) {
                // 沈知远 陈立 are two people; 山田 太郎 is one written with a gap.
                let pieces = part.split(separator: " ").map(String.init)
                guard pieces.allSatisfy({ (1...6).contains($0.count) && $0.unicodeScalars.allSatisfy(isCJK) }) else { return [] }
                if pieces.count == 2, pieces.allSatisfy({ $0.count <= 2 }) { names.append(pieces.joined(separator: " ")) }
                else { names += pieces }
                continue
            }
            let words = part.split(separator: " ").map(String.init)
            // A stray letter between two marks belongs to a footnote.
            if words.count == 1, part.count <= 2 { continue }
            guard (2...5).contains(words.count), words.allSatisfy(isNameWord), words.contains(where: { $0.count > 2 }) else { return [] }
            names.append(part)
        }
        return names
    }

    private static func isNameWord(_ word: String) -> Bool {
        let particles: Set<String> = ["de", "da", "di", "del", "della", "van", "von", "der", "den", "la", "le", "el", "al", "bin", "ben", "dos", "du", "ten", "ter", "y"]
        if particles.contains(word) { return true }
        guard let first = word.first, first.isUppercase else { return false }
        return word.allSatisfy { $0.isLetter || "-'’.".contains($0) } && word.count <= 20
    }

    // MARK: Year

    static func year(_ facts: DocumentFacts, kind: LibraryKind, fileName: String, currentYear: Int) -> Int? {
        func valid(_ year: Int?) -> Int? { year.flatMap { (1900...currentYear + 1).contains($0) ? $0 : nil } }
        let text = facts.earlyText
        if let id = arXivID(in: fileName) ?? arXivID(in: text) {
            let numeric = id.split(separator: "/").last.map(String.init) ?? id
            if let short = Int(numeric.prefix(2)) {
                let resolved = short >= 90 ? 1900 + short : 2000 + short
                return valid(resolved)
            }
        }
        guard kind != .other else { return nil }
        for pattern in [#"(?i)(?:©|\(c\)|copyright)\s*(?:\w+\s+){0,3}?(?:(?:19|20)\d{2}\s*[-–—,]\s*)*((?:19|20)\d{2})\b"#,
                        #"(?i)\b(?:published|accepted|publication date)\b[^\n]{0,40}?\b((?:19|20)\d{2})\b"#,
                        #"((?:19|20)\d{2})\s*年"#] {
            if let found = valid(capture(pattern, text).flatMap { Int($0) }) { return found }
        }
        guard kind == .paper else { return nil }
        // Running heads and the note under the authors carry the year of the issue.
        // Cited works are older than the paper, so the latest year that the file can know wins.
        let made = valid(facts.metaYear)
        let years = captures(#"\b((?:19|20)\d{2})\b"#, String(text.prefix(1500))).compactMap { valid(Int($0)) }
        return years.filter { $0 <= made ?? currentYear }.max() ?? made
    }

    /// "2503.01234" or legacy "hep-th/9901001" from a file name, URL, or stamp on page 0.
    static func arXivID(in text: String) -> String? {
        let legacyArchives = "hep-th|hep-ph|hep-ex|hep-lat|astro-ph|cond-mat|gr-qc|math-ph|nucl-ex|nucl-th|physics|quant-ph|cs|math|stat|q-bio|q-fin|nlin|econ|eess"
        let patterns = [
            #"(?i)\barxiv\s*:\s*(\d{2}(?:0[1-9]|1[0-2])\.\d{4,5})(?:v\d+)?(?![0-9])"#,
            #"(?i)\barxiv\s*:\s*([a-z-]+(?:\.[a-z-]+)?/\d{2}(?:0[1-9]|1[0-2])\d{3})(?:v\d+)?(?![0-9])"#,
            #"(?i)https?://(?:export\.)?arxiv\.org/(?:abs|pdf)/(\d{2}(?:0[1-9]|1[0-2])\.\d{4,5})(?:v\d+)?(?:\.pdf)?(?![0-9])"#,
            #"(?i)https?://(?:export\.)?arxiv\.org/(?:abs|pdf)/([a-z-]+(?:\.[a-z-]+)?/\d{2}(?:0[1-9]|1[0-2])\d{3})(?:v\d+)?(?:\.pdf)?(?![0-9])"#,
            #"(?i)(?:^|[^A-Za-z0-9./-])((?:"# + legacyArchives + #")(?:\.[A-Za-z-]+)?/\d{2}(?:0[1-9]|1[0-2])\d{3})(?:v\d+)?(?![0-9])"#,
            #"^(\d{2}(?:0[1-9]|1[0-2])\.\d{4,5})(?:v\d+)?(?:\D|$)"#
        ]
        for pattern in patterns {
            if let found = capture(pattern, text) {
                return found.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return nil
    }

    /// Extracts a DOI from page 0 text or metadata without scanning later pages.
    static func doi(in text: String) -> String? {
        guard var candidate = capture(#"(?i)(?:https?://(?:dx\.)?doi\.org/|doi\s*[:=]\s*|\b)(10\.\d{4,9}/[^\s<>;"'”’]+)"#, text) else {
            return nil
        }
        while let last = candidate.last {
            if ".,;:”’>".contains(last) {
                candidate.removeLast()
                continue
            }
            if last == ")" {
                let opens = candidate.filter { $0 == "(" }.count
                let closes = candidate.filter { $0 == ")" }.count
                if closes > opens {
                    candidate.removeLast()
                    continue
                }
            }
            if last == "]" {
                let opens = candidate.filter { $0 == "[" }.count
                let closes = candidate.filter { $0 == "]" }.count
                if closes > opens {
                    candidate.removeLast()
                    continue
                }
            }
            break
        }
        return candidate.isEmpty ? nil : candidate
    }

    // MARK: Text helpers

    static func squeeze(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace || $0 == "\u{0}" }).joined(separator: " ")
    }

    static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xAC00...0xD7AF, 0xF900...0xFAFF, 0x3005: true
        default: false
        }
    }

    /// Letters and digits only, folded, to compare a stored title with the page's text.
    static func letters(_ text: String) -> String {
        String(LibrarySearchFields.fold(text).filter { $0.isLetter || $0.isNumber })
    }

    static func matches(_ pattern: String, _ text: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }

    static func captures(_ pattern: String, _ text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            Range(match.range(at: 1), in: text).map { String(text[$0]) }
        }
    }

    static func capture(_ pattern: String, _ text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges > 1, let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }
}
