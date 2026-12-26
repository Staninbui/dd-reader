import Foundation
import PDFKit

/// Word boundaries inside Chinese and Japanese text, which puts no spaces between words.
/// A click or a slide on a page uses it where the Latin word pattern finds nothing.
@MainActor
enum CJKWords {
    /// A stretch of page text without the line breaks that only wrap it.
    struct Run {
        let text: String
        /// The page offset of each UTF-16 unit of `text`.
        let offsets: [Int]
    }

    struct Piece {
        let range: NSRange
        let box: CGRect
    }

    /// Han, kana with the prolonged sound mark, iteration marks, and full-width letters and digits.
    nonisolated static func isWordPart(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.properties.isIdeographic || LanguageDetector.isKana(scalar) { return true }
        switch scalar.value {
        case 0x2E80...0x2FD5, 0x3005...0x3007, 0x303B, 0xFF10...0xFF19, 0xFF21...0xFF3A, 0xFF41...0xFF5A: return true
        default: return false
        }
    }

    /// The language to split `text` in. `context` is the line or token around it: a Japanese
    /// line carries kana somewhere, while a long run of Han alone is Chinese, even inside
    /// a Japanese book.
    nonisolated static func language(of text: String, context: String? = nil, hint: String?) -> String {
        let around = context ?? text
        if text.unicodeScalars.contains(where: LanguageDetector.isKana)
            || around.unicodeScalars.contains(where: LanguageDetector.isKana) { return "ja" }
        if let chinese = lineLanguage(around) { return chinese }
        // A few kanji alone in a Japanese book are Japanese.
        if let hint, ["ja", "zh-Hans", "zh-Hant"].contains(hint) { return hint }
        return LanguageDetector.detect(text)
    }

    /// The language a line itself shows, whatever the book is in: a line without kana but
    /// with many Han characters is Chinese. Nil when the line cannot tell.
    nonisolated static func lineLanguage(_ line: String) -> String? {
        guard !line.unicodeScalars.contains(where: LanguageDetector.isKana) else { return nil }
        let han = line.unicodeScalars.filter { $0.properties.isIdeographic }.count
        return han >= 8 ? LanguageDetector.detect(line) : nil
    }

    // MARK: - Text

    private nonisolated static func character(in source: NSString, at index: Int) -> (range: NSRange, wordPart: Bool) {
        let range = source.rangeOfComposedCharacterSequence(at: index)
        let scalar = source.substring(with: range).unicodeScalars.first
        return (range, scalar.map(isWordPart) ?? false)
    }

    private nonisolated static func isBreak(_ unit: unichar) -> Bool {
        unit == 0x0A || unit == 0x0D || unit == 0x2028 || unit == 0x2029
    }

    /// The start of the line break, with any spaces around it, that ends right before `end`.
    private nonisolated static func lineBreak(endingAt end: Int, in source: NSString) -> Int? {
        var index = end, sawBreak = false
        while index > 0, end - index < 3 {
            let unit = source.character(at: index - 1)
            if isBreak(unit) { sawBreak = true } else if unit != 0x20 { break }
            index -= 1
        }
        return sawBreak ? index : nil
    }

    /// The end of the line break, with any spaces around it, that starts at `start`.
    private nonisolated static func lineBreak(startingAt start: Int, in source: NSString) -> Int? {
        var index = start, sawBreak = false
        while index < source.length, index - start < 3 {
            let unit = source.character(at: index)
            if isBreak(unit) { sawBreak = true } else if unit != 0x20 { break }
            index += 1
        }
        return sawBreak ? index : nil
    }

    /// The CJK text around `range`, which must hold CJK characters. A line break is crossed
    /// only where `joins` says the character after it carries on the line before it.
    static func run(in source: NSString, around range: NSRange, limit: Int = 48,
                    joins: (_ last: Int, _ next: Int) -> Bool) -> Run? {
        guard range.location != NSNotFound, range.length > 0, NSMaxRange(range) <= source.length else { return nil }
        var segments = [range]
        var steps = 0
        var start = range.location
        while start > 0, steps < limit {
            let previous = character(in: source, at: start - 1)
            if previous.wordPart {
                segments[0] = NSUnionRange(previous.range, segments[0])
            } else {
                guard let gap = lineBreak(endingAt: start, in: source), gap > 0 else { break }
                let before = character(in: source, at: gap - 1)
                guard before.wordPart, joins(before.range.location, start) else { break }
                segments.insert(before.range, at: 0)
            }
            start = segments[0].location
            steps += 1
        }
        steps = 0
        var end = NSMaxRange(range)
        while end < source.length, steps < limit {
            let next = character(in: source, at: end)
            if next.wordPart {
                segments[segments.count - 1] = NSUnionRange(segments[segments.count - 1], next.range)
            } else {
                guard let gap = lineBreak(startingAt: end, in: source), gap < source.length else { break }
                let after = character(in: source, at: gap)
                guard after.wordPart, joins(end - 1, after.range.location) else { break }
                segments.append(after.range)
            }
            end = NSMaxRange(segments[segments.count - 1])
            steps += 1
        }
        var text = ""
        var offsets: [Int] = []
        for segment in segments {
            text += source.substring(with: segment)
            offsets += segment.location..<NSMaxRange(segment)
        }
        return Run(text: ScanText.unified(text), offsets: offsets)
    }

    /// Page ranges of the words in `run`. A word may span a line break.
    /// - Parameter latin: also keep Latin words and numbers, not only CJK ones.
    ///
    /// Uses CFStringTokenizer: dictionary based, the same answer every time, and a fresh
    /// tokenizer per call, so nothing is shared between threads.
    nonisolated static func words(in run: Run, context: String? = nil, hint: String?,
                                  latin: Bool = false) -> [NSRange] {
        let text = run.text as NSString
        guard text.length > 0, text.length == run.offsets.count else { return [] }
        let locale = Locale(identifier: language(of: run.text, context: context, hint: hint)) as CFLocale
        guard let tokenizer = CFStringTokenizerCreate(kCFAllocatorDefault, text as CFString,
                                                      CFRange(location: 0, length: text.length),
                                                      kCFStringTokenizerUnitWordBoundary, locale) else { return [] }
        var result: [NSRange] = []
        while CFStringTokenizerAdvanceToNextToken(tokenizer).rawValue != 0 {
            let token = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            guard token.location >= 0, token.length > 0, token.location + token.length <= text.length else { continue }
            let local = NSRange(location: token.location, length: token.length)
            let scalars = text.substring(with: local).unicodeScalars
            let wanted = latin
                ? scalars.contains(where: { $0.properties.isAlphabetic || $0.properties.numericType != nil })
                : scalars.contains(where: isWordPart)
            guard wanted else { continue }
            let start = run.offsets[local.location]
            let end = run.offsets[NSMaxRange(local) - 1] + 1
            result.append(NSRange(location: start, length: end - start))
        }
        return result
    }

    // MARK: - Page

    /// Whether the character in box `next` carries on the line that ends in box `last`:
    /// the same size, on the following line of a block, across or down the page.
    nonisolated static func continues(_ last: CGRect, _ next: CGRect) -> Bool {
        guard !last.isNull, !next.isNull, !last.isEmpty, !next.isEmpty else { return false }
        let a = max(last.width, last.height), b = max(next.width, next.height)
        let size = max(a, b)
        // A heading or a footnote has another size.
        guard abs(a - b) <= size * 0.15 else { return false }
        // Horizontal text: the next line starts lower and to the left.
        let down = last.midY - next.midY
        if down >= size * 0.6, down <= size * 2.5, next.midX < last.midX { return true }
        // Vertical text: the next column starts higher and to the left.
        let left = last.midX - next.midX
        if left >= size * 0.6, left <= size * 2.5, next.midY > last.midY { return true }
        return false
    }

    static func continues(_ page: PDFPage, from last: Int, to next: Int) -> Bool {
        continues(WordPreview.bounds(of: NSRange(location: last, length: 1), on: page),
                  WordPreview.bounds(of: NSRange(location: next, length: 1), on: page))
    }

    /// The CJK word under `point` on the text line `line`, or nil when the point is not on one.
    static func word(at point: CGPoint, line: NSRange, on page: PDFPage, hint: String?) -> PDFSelection? {
        guard let text = page.string else { return nil }
        let source = text as NSString
        let end = min(NSMaxRange(line), source.length)
        var index = max(0, line.location)
        guard index < end else { return nil }
        if let recognized = PageReading.of(page) { return word(at: point, in: recognized, on: page, hint: hint) }
        let context = source.substring(with: NSRange(location: index, length: end - index))
        var near: NSRange?
        while index < end {
            let current = character(in: source, at: index)
            guard current.wordPart else {
                index = NSMaxRange(current.range)
                continue
            }
            var segment = current.range
            while NSMaxRange(segment) < end {
                let next = character(in: source, at: NSMaxRange(segment))
                guard next.wordPart else { break }
                segment = NSUnionRange(segment, next.range)
            }
            index = NSMaxRange(segment)
            guard let stretch = run(in: source, around: segment, joins: { continues(page, from: $0, to: $1) }) else {
                continue
            }
            for word in words(in: stretch, context: context, hint: hint) {
                let visible = NSIntersectionRange(word, segment)
                guard visible.length > 0 else { continue }
                let box = WordPreview.bounds(of: visible, on: page)
                guard !box.isNull, !box.isEmpty else { continue }
                if box.contains(point) { return page.selection(for: word) }
                if near == nil, box.insetBy(dx: -0.5, dy: -2).contains(point) { near = word }
            }
        }
        return near.flatMap { page.selection(for: $0) }
    }

    /// The same on a recognized page, whose text is put in order first. The word may go on in the next line.
    static func word(at point: CGPoint, in page: PageReading, on pdfPage: PDFPage, hint: String?) -> PDFSelection? {
        guard let place = page.place(at: point), let word = word(at: place, in: page.text as NSString, hint: hint) else { return nil }
        return page.selection(word, on: pdfPage)
    }

    /// The word around one character of a text without blanks or line breaks inside its words.
    nonisolated static func word(at place: Int, in source: NSString, hint: String?, limit: Int = 48) -> NSRange? {
        guard place >= 0, place < source.length, character(in: source, at: place).wordPart else { return nil }
        var stretch = character(in: source, at: place).range
        for _ in 0..<limit where stretch.location > 0 {
            let previous = character(in: source, at: stretch.location - 1)
            guard previous.wordPart else { break }
            stretch = NSUnionRange(previous.range, stretch)
        }
        for _ in 0..<limit where NSMaxRange(stretch) < source.length {
            let next = character(in: source, at: NSMaxRange(stretch))
            guard next.wordPart else { break }
            stretch = NSUnionRange(stretch, next.range)
        }
        let around = NSIntersectionRange(NSRange(location: max(0, stretch.location - 24), length: stretch.length + 48),
                                         NSRange(location: 0, length: source.length))
        let run = Run(text: source.substring(with: stretch), offsets: Array(stretch.location..<NSMaxRange(stretch)))
        return words(in: run, context: source.substring(with: around), hint: hint).first { NSLocationInRange(place, $0) }
    }

    /// A token without spaces split into its words, each with its share of the token's box,
    /// so a slide snaps word by word. Punctuation stays with the word before it, and the
    /// pieces cover the whole token. A token without CJK text comes back whole.
    static func pieces(of token: NSRange, in source: NSString, box: CGRect, hint: String?) -> [Piece] {
        let whole = [Piece(range: token, box: box)]
        let string = source.substring(with: token)
        guard token.length > 1, string.unicodeScalars.contains(where: isWordPart) else { return whole }
        let alone = Run(text: string, offsets: Array(0..<token.length))
        var starts = words(in: alone, context: string, hint: hint, latin: true).map(\.location)
        guard !starts.isEmpty else { return whole }
        starts[0] = 0
        starts = Array(Set(starts)).sorted()
        guard starts.count > 1 else { return whole }
        // Full-width characters take a whole cell, Latin letters about half of one.
        var prefix: [CGFloat] = [0]
        for unit in string.utf16 {
            let weight: CGFloat = (0xDC00...0xDFFF).contains(unit) ? 0 : (unit >= 0x1100 ? 1 : 0.55)
            prefix.append(prefix[prefix.count - 1] + weight)
        }
        let total = max(prefix[prefix.count - 1], 0.001)
        let vertical = box.height > box.width * 1.5
        var result: [Piece] = []
        for (i, start) in starts.enumerated() {
            let stop = i + 1 < starts.count ? starts[i + 1] : token.length
            let from = prefix[start] / total, to = prefix[stop] / total
            let slice = vertical
                ? CGRect(x: box.minX, y: box.maxY - box.height * to, width: box.width, height: box.height * (to - from))
                : CGRect(x: box.minX + box.width * from, y: box.minY, width: box.width * (to - from), height: box.height)
            result.append(Piece(range: NSRange(location: token.location + start, length: stop - start), box: slice))
        }
        return result
    }
}
