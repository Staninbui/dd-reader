import PDFKit

struct WordPreview {
    struct Line {
        let source: String
        let pageIndex: Int
        let range: NSRange
        let bounds: CGRect
        // UTF-16 offsets in the generated query, excluding line separators.
        let queryRange: NSRange
    }

    let raw: String
    let query: String
    let lines: [Line]
    let needsReview: Bool

    /// Settles a break at a line's end when the page itself says nothing. Tests put in their own, or none.
    @TaskLocal static var dictionary: OfflineDictionary? = OfflineDictionary.shared

    private static let token = try! NSRegularExpression(
        pattern: #"[A-Za-z]+(?:[-'’_‐‑\x{AD}][A-Za-z]+|[-‐‑\x{AD}]\h*\R\h*[A-Za-z]+)*"#
    )

    static func splitRange(in pair: String, at boundary: Int) -> NSRange? {
        token.matches(in: pair, range: NSRange(location: 0, length: pair.utf16.count))
            .first { $0.range.location < boundary && NSMaxRange($0.range) > boundary + 1 }?.range
    }

    static func bounds(of range: NSRange, on page: PDFPage, selection: PDFSelection? = nil) -> CGRect {
        let candidate = (selection ?? page.selection(for: range))?.bounds(for: page) ?? .null
        if !candidate.isNull && !candidate.isEmpty { return candidate }
        // macOS PDFKit's background form detection on table pages can leave
        // PDFSelection.bounds(for:) returning CGRect.null while characterBounds(at:) stays valid.
        let limit = page.numberOfCharacters
        guard range.location != NSNotFound, range.length > 0, range.location < limit else { return .null }
        let end = min(limit, NSMaxRange(range))
        var rect = CGRect.null
        for index in range.location..<end {
            let glyph = page.characterBounds(at: index)
            if !glyph.isNull && !glyph.isEmpty {
                rect = rect.union(glyph)
            }
        }
        return rect
    }

    @MainActor
    static func word(at point: CGPoint, in view: PDFView, column: ColumnSelection? = nil) -> PDFSelection? {
        guard let page = view.page(for: point, nearest: false),
              let text = page.string else { return nil }
        let local = view.convert(point, to: page)
        let source = text as NSString
        // PDFKit characterIndex can omit line breaks counted in PDFSelection ranges.
        if let line = page.selectionForLine(at: local),
           line.numberOfTextRanges(on: page) == 1,
           line.bounds(for: page).contains(local) {
            let lineRange = line.range(at: 0, on: page)
            for match in token.matches(in: text, range: NSRange(location: 0, length: source.length)) {
                let intersection = NSIntersectionRange(lineRange, match.range)
                guard intersection.length > 0 else { continue }
                let fragment = source.substring(with: intersection)
                let trimmed = fragment.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                let visible = source.range(of: trimmed, range: intersection)
                if let part = page.selection(for: visible), part.bounds(for: page).contains(local) {
                    let prefix = NSRange(location: lineRange.location, length: visible.location - lineRange.location)
                    let suffix = NSRange(location: NSMaxRange(visible), length: NSMaxRange(lineRange) - NSMaxRange(visible))
                    let atStart = source.substring(with: prefix).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    let atBreak = source.substring(with: suffix).first.map { "-‐‑\u{AD}".contains($0) } == true
                    if atStart || atBreak || match.range != visible {
                        let column = column ?? ColumnSelection(page: page, start: local, free: false, manual: nil)
                        if let split = column.splitWord(in: source, nativeWord: match.range) { return split }
                    }
                    return part
                }
            }
            // Chinese and Japanese put no spaces between words: ask the tokenizer instead.
            return CJKWords.word(at: local, line: lineRange, on: page,
                                 hint: DocumentLanguageCache.shared.language(for: page.document))
        }
        // Fallback only for words whose PDFSelection bounds were invalidated by PDFKit form detection.
        for match in token.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            guard let part = page.selection(for: match.range) else { continue }
            let native = part.bounds(for: page)
            guard native.isNull || native.isEmpty else { continue }
            let fallback = bounds(of: match.range, on: page, selection: part)
            if !fallback.isNull && !fallback.isEmpty && fallback.insetBy(dx: -1, dy: -4).contains(local) {
                return part
            }
        }
        return nil
    }

    init?(_ selection: PDFSelection, document: PDFDocument) {
        guard let raw = selection.string, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let pieces = selection.selectionsByLine()
        var query = ""
        var lines: [Line] = []
        var review = false
        for (index, piece) in pieces.enumerated() {
            guard let page = piece.pages.first, page.document === document,
                  piece.numberOfTextRanges(on: page) == 1,
                  let text = piece.string else { return nil }
            let range = piece.range(at: 0, on: page)
            let source = text.trimmingCharacters(in: .whitespacesAndNewlines)
            var part = source
            var separator = ""
            if index + 1 < pieces.count, let next = pieces[index + 1].string {
                separator = " "
                // Chinese and Japanese wrap lines without spaces: join them back directly.
                if let last = part.unicodeScalars.last,
                   let first = next.unicodeScalars.first(where: { !CharacterSet.whitespacesAndNewlines.contains($0) }),
                   Self.joinsWithoutSpace(last), Self.joinsWithoutSpace(first) {
                    separator = ""
                } else if let mark = part.last, "-‐‑\u{AD}".contains(mark) {
                    let left = part.dropLast().split(whereSeparator: { !Self.isWordPart($0) }).last ?? ""
                    let right = next.drop(while: { $0.isWhitespace }).prefix(while: Self.isWordPart)
                    let decision = Self.join(String(left), String(right), mark, page.string ?? "")
                    switch decision {
                    case .remove: part.removeLast(); separator = ""
                    case .keep: separator = ""
                    case .uncertain: review = true; separator = "\n"
                    }
                }
            }
            lines.append(Line(source: source, pageIndex: document.index(for: page), range: range,
                              bounds: Self.bounds(of: range, on: page, selection: piece),
                              queryRange: NSRange(location: query.utf16.count, length: part.utf16.count)))
            query += part + separator
        }
        guard !lines.isEmpty else { return nil }
        self.raw = raw
        self.query = query
        self.lines = lines
        needsReview = review
    }

    /// The text read straight on. In a whole sentence an uncertain break matters little: between
    /// small letters the hyphen most likely only marks the line's end, elsewhere (ResNet-50) it stays.
    var flowing: String {
        guard needsReview else { return query }
        return query
            .replacingOccurrences(of: "(?<=\\p{Ll})[-‐‑\u{AD}]\n(?=\\p{Ll})", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\n", with: "")
    }

    /// Han, kana and full-width punctuation. Korean is left out: it puts spaces between words.
    static func joinsWithoutSpace(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.properties.isIdeographic || LanguageDetector.isKana(scalar) { return true }
        switch scalar.value {
        case 0x3000...0x303F, 0xFF01...0xFF0F, 0xFF1A...0xFF20: return true
        default: return false
        }
    }

    private static func isWordPart(_ character: Character) -> Bool {
        character.isLetter || "-‐‑".contains(character)
    }

    private enum Join { case remove, keep, uncertain }

    private static func join(_ left: String, _ right: String, _ mark: Character, _ context: String) -> Join {
        guard !left.isEmpty, !right.isEmpty else { return .uncertain }
        if mark == "\u{AD}" { return .remove }
        if mark == "‑" { return .keep }
        let words = context.lowercased().split { !isWordPart($0) }
        let joined = words.contains(Substring((left + right).lowercased()))
        let compound = words.contains(Substring((left + "-" + right).lowercased()))
        if joined != compound { return joined ? .remove : .keep }
        if joined { return .uncertain }
        // Infer common English suffixes only when no complete spelling occurs on the page.
        let suffixes = ["tion", "tions", "sion", "sions", "ment", "ments", "ness", "ity", "ities",
                        "ation", "ations", "ing", "able", "ible", "ally", "ically", "ous", "ance", "ence"]
        let stem = left.reversed().prefix { $0.isLetter }
        if stem.count >= 3 && suffixes.contains(right) { return .remove }
        // A connector between two components supports a real hyphen at the break.
        // An unrelated internal hyphen alone says nothing about the line ending.
        let connectors: Set<Substring> = ["to", "of", "in", "on", "by", "for", "and", "or"]
        let before = left.lowercased().split { !$0.isLetter }
        let after = right.lowercased().split { !$0.isLetter }
        if before.count > 1, let last = before.last, connectors.contains(last) { return .keep }
        if after.count > 1, let first = after.first, connectors.contains(first) { return .keep }
        return settle(left, right)
    }

    /// What the offline dictionary says when the page says nothing: “interferome-/ters” is one word,
    /// “arm-/cavity” is two. Only the parts beside the break count, so “cross-plat-/form” asks for “platform”.
    private static func settle(_ left: String, _ right: String) -> Join {
        guard let dictionary, let before = left.split(whereSeparator: { !$0.isLetter }).last.map(String.init),
              let after = right.split(whereSeparator: { !$0.isLetter }).first.map(String.init) else { return .uncertain }
        // A capital or a digit after the break is part of a name, such as ResNet-50 or Navier-Stokes.
        guard after.first?.isLowercase == true else { return .uncertain }
        func listed(_ word: String) -> Bool { !dictionary.rows(for: word).isEmpty }
        // Endings the dictionary does not list count too: interferometers, unidirectionally.
        func known(_ word: String) -> Bool { listed(word) || OfflineDictionary.stems(word).contains(where: listed) }
        let joined = before + after, compound = before + "-" + after
        // “state-/space” is in no dictionary, but both halves stand on their own.
        let twoWords = before.count > 2 && after.count > 2 && known(before) && known(after)
        switch (known(joined), listed(compound)) {
        case (true, false): return .remove
        case (false, true): return .keep
        case (false, false): return twoWords ? .keep : .uncertain
        case (true, true):
            // Both spellings are listed: “output” is the usual one, and so is “well-known”.
            let one = dictionary.entry(for: joined)?.commonness ?? 0
            let two = dictionary.entry(for: compound)?.commonness ?? 0
            return one != two ? (one > two ? .remove : .keep) : twoWords ? .keep : .remove
        }
    }
}
