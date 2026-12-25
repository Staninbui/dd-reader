import Foundation

/// The words of a text, for finding pages and notes. No model and no network: Latin words
/// lose common endings, Chinese and Japanese are cut into pairs of characters.
enum AssistantTerms {
    static func all(in text: String) -> [String] {
        var terms: [String] = []
        var word = ""
        var run: [Character] = []
        func endWord() {
            if word.count > 1 || word.first?.isNumber == true { terms.append(stem(word)) }
            word = ""
        }
        func endRun() {
            if run.count == 1 {
                terms.append(String(run[0]))
            } else if run.count > 1 {
                for index in 0..<(run.count - 1) { terms.append(String(run[index...(index + 1)])) }
            }
            run = []
        }
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        for character in folded {
            if let scalar = character.unicodeScalars.first, DocumentIdentity.isCJK(scalar) {
                endWord()
                run.append(character)
            } else if character.isLetter || character.isNumber {
                endRun()
                word.append(character)
            } else {
                endWord()
                endRun()
            }
        }
        endWord()
        endRun()
        return terms
    }

    static func stem(_ word: String) -> String {
        guard word.count > 4 else { return word }
        if word.hasSuffix("ies") { return String(word.dropLast(3)) + "y" }
        for ending in ["ing", "ed", "es", "s"] where word.hasSuffix(ending) && word.count - ending.count >= 4 {
            return ending == "s" && word.hasSuffix("ss") ? word : String(word.dropLast(ending.count))
        }
        return word
    }

    /// Words too common to say anything about a page.
    static let common: Set<String> = [
        "the", "and", "for", "that", "this", "with", "from", "are", "was", "were", "what", "why", "how", "does", "did",
        "of", "to", "in", "is", "it", "on", "as", "by", "an", "be", "or", "at", "we", "can", "which",
        // kept: begin
        "什么", "怎么", "为什", "这个", "那个", "一下", "的是", "是什", "么意", "意思", "这一", "一页",
        "什麼", "怎麼", "為什", "這個", "那個", "麼意", "這一", "一頁"
        // kept: end
    ]
}

/// Every page of a book, ready to be searched.
struct AssistantIndex: Equatable, Sendable {
    struct Hit: Equatable, Sendable {
        /// Position in `texts`.
        let index: Int
        let score: Double
        let snippet: String
    }

    let texts: [String]
    private let counts: [[String: Int]]
    private let documentFrequency: [String: Int]

    init(_ raw: [String]) {
        texts = raw.map(Self.clean)
        var pages: [[String: Int]] = []
        var spread: [String: Int] = [:]
        for text in texts {
            var page: [String: Int] = [:]
            for term in AssistantTerms.all(in: text) { page[term, default: 0] += 1 }
            for term in page.keys { spread[term, default: 0] += 1 }
            pages.append(page)
        }
        counts = pages
        documentFrequency = spread
    }

    var characterCount: Int { texts.reduce(0) { $0 + $1.count } }

    /// Line-end hyphens and hard line breaks of PDF text undone.
    static func clean(_ text: String) -> String {
        ExplainRequest.collapse(text.replacingOccurrences(of: #"(\p{L})[-\u00AD]\s*\n\s*(\p{Ll})"#, with: "$1$2",
                                                          options: .regularExpression))
    }

    func search(_ query: String, limit: Int = 6) -> [Hit] {
        var wanted = Array(Set(AssistantTerms.all(in: query)))
        let telling = wanted.filter { !AssistantTerms.common.contains($0) }
        if !telling.isEmpty { wanted = telling }
        guard !wanted.isEmpty, !texts.isEmpty else { return [] }
        var hits: [(index: Int, score: Double, best: String)] = []
        for (index, page) in counts.enumerated() {
            var score = 0.0
            var best = (term: "", weight: 0.0)
            for term in wanted {
                guard let count = page[term] else { continue }
                let rarity = log(1 + Double(texts.count) / Double(documentFrequency[term] ?? 1))
                let weight = rarity * Double(count) / (Double(count) + 1.2)
                score += weight
                if weight > best.weight { best = (term, weight) }
            }
            if score > 0 { hits.append((index, score, best.term)) }
        }
        return hits.sorted { $0.score != $1.score ? $0.score > $1.score : $0.index < $1.index }
            .prefix(limit)
            .map { Hit(index: $0.index, score: $0.score, snippet: Self.snippet(of: $0.best, in: texts[$0.index])) }
    }

    static func snippet(of term: String, in text: String, before: Int = 140, after: Int = 320) -> String {
        guard let found = text.range(of: term, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) else {
            return String(text.prefix(before + after))
        }
        let start = text.index(found.lowerBound, offsetBy: -before, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(found.upperBound, offsetBy: after, limitedBy: text.endIndex) ?? text.endIndex
        return (start > text.startIndex ? "…" : "") + String(text[start..<end]) + (end < text.endIndex ? "…" : "")
    }
}

/// Finds words a model quoted in the text a page really has. Line breaks, hyphens, ligatures,
/// letter case and curly quotes may differ; the letters may not.
enum AssistantQuote {
    static let shortest = 6

    static func range(of quote: String, in raw: String) -> NSRange? {
        // A model shortens long quotes with an ellipsis; the longest piece is enough to find the place.
        let piece = quote.replacingOccurrences(of: "...", with: "…").components(separatedBy: "…")
            .max { $0.count < $1.count } ?? quote
        let needle = skeleton(piece).letters
        guard needle.count >= shortest else { return nil }
        let page = skeleton(raw)
        guard page.letters.count >= needle.count else { return nil }
        for start in 0...(page.letters.count - needle.count) where page.letters[start] == needle[0] {
            var offset = 1
            while offset < needle.count, page.letters[start + offset] == needle[offset] { offset += 1 }
            if offset == needle.count {
                let from = page.starts[start]
                return NSRange(location: from, length: page.ends[start + needle.count - 1] - from)
            }
        }
        return nil
    }

    static func contains(_ quote: String, in raw: String) -> Bool { range(of: quote, in: raw) != nil }

    /// Whether `words`, however short, stand letter for letter in `text`. Tells the reader's own
    /// words from a rewrite.
    static func isVerbatim(_ words: String, in text: String) -> Bool {
        let needle = skeleton(words).letters
        let hay = skeleton(text).letters
        guard !needle.isEmpty, hay.count >= needle.count else { return false }
        return (0...(hay.count - needle.count)).contains { start in
            needle.indices.allSatisfy { hay[start + $0] == needle[$0] }
        }
    }

    /// The letters alone, each with its UTF-16 place in the original.
    private static func skeleton(_ text: String) -> (letters: [Unicode.Scalar], starts: [Int], ends: [Int]) {
        var letters: [Unicode.Scalar] = []
        var starts: [Int] = []
        var ends: [Int] = []
        var place = 0
        for scalar in text.unicodeScalars {
            let next = place + (scalar.value > 0xFFFF ? 2 : 1)
            defer { place = next }
            let plain = scalar.isASCII ? String(scalar).lowercased()
                : String(scalar).decomposedStringWithCompatibilityMapping.lowercased()
            for part in plain.unicodeScalars {
                switch part.properties.generalCategory {
                case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
                     .decimalNumber, .letterNumber, .otherNumber, .mathSymbol, .currencySymbol:
                    letters.append(part)
                    starts.append(place)
                    ends.append(next)
                default:
                    continue
                }
            }
        }
        return (letters, starts, ends)
    }
}
