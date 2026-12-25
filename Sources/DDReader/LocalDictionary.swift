import CoreServices
import NaturalLanguage

enum DictionaryReply: Sendable {
    case found(text: String, source: String)
    case missing
    case unavailable
}

protocol DictionaryService: Sendable {
    func lookup(_ term: String) async -> DictionaryReply
    func definition(for term: String, in text: String, parent: Bool) async -> String?
}

extension DictionaryService {
    // Some providers return just a gloss, without a headword.
    func definition(for term: String, in text: String, parent: Bool) async -> String? {
        DictionaryText.definition(text, for: term, allowGloss: !parent)
    }
}

// Serialize synchronous Dictionary Services calls away from the PDF event loop.
// Dictionary Services is not safe to call from two threads at once, so every
// caller shares one instance and its calls queue up.
actor LocalDictionary: DictionaryService {
    static let shared = LocalDictionary()

    func definition(for term: String, in text: String, parent: Bool) async -> String? {
        // DCS returns whole entries. Ask it whether the text at each potential
        // heading actually starts a longer expression than the requested one.
        DictionaryText.definition(text, for: term, allowGloss: false) { passage in
            let range = DCSGetTermRangeInString(nil, String(passage.prefix(160)) as CFString, 0)
            return range.location == 0 && range.length > term.utf16.count
        }
    }

    func lookup(_ term: String) -> DictionaryReply {
        guard !Task.isCancelled, !term.isEmpty else { return .missing }
        let range = CFRange(location: 0, length: term.utf16.count)
        if let value = DCSCopyTextDefinition(nil, term as CFString, range)?.takeRetainedValue() {
            let text = (value as String).trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                let hasHan = text.unicodeScalars.contains { $0.properties.isIdeographic }
                return .found(text: text, source: hasHan ? tr("macOS 词典") : tr("macOS 词典 · 未见中文释义"))
            }
        }
        // The public API cannot enumerate installed dictionaries. Probe common
        // English headwords only on a miss, without inferring a dictionary title.
        let english = ["the", "water", "book"].contains {
            DCSGetTermRangeInString(nil, $0 as CFString, 0).length > 0
        }
        return english ? .missing : .unavailable
    }
}

enum EnglishForms {
    static func lemma(_ word: String) -> String? {
        guard !word.isEmpty, word.allSatisfy({ $0.isASCII && $0.isLetter }) else { return nil }
        let tagger = NLTagger(tagSchemes: [.lemma])
        tagger.string = word
        tagger.setLanguage(.english, range: word.startIndex..<word.endIndex)
        let base = tagger.tag(at: word.startIndex, unit: .word, scheme: .lemma).0?.rawValue
        return base == word ? nil : base
    }
}

enum PhraseCandidates {
    static func cleaned(_ text: String) -> String {
        // Strip only outer delimiters. Keep a final initial's period (U.S., e.g.).
        let wrappers = CharacterSet(charactersIn: "“”‘’«»‹›\"'()[]{}<>（）【】「」『』,;:!?，。；：！？…")
            .union(.whitespacesAndNewlines)
        var value = text[...]
        while let first = value.first, first == "." || first.unicodeScalars.allSatisfy(wrappers.contains) {
            value.removeFirst()
        }
        while let last = value.last, last == "." || last.unicodeScalars.allSatisfy(wrappers.contains) {
            if last == ".", value.suffix(4).range(of: #"[A-Za-z]\.[A-Za-z]\.$"#, options: .regularExpression) != nil {
                break
            }
            value.removeLast()
        }
        return String(value)
    }

    static func choices(_ text: String, language: String? = nil) -> [String] {
        let words = text.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return [] }
        // Chinese and Japanese have no spaces: offer the words the tokenizer finds instead.
        if words.count == 1, text.unicodeScalars.contains(where: LanguageDetector.isCJK) {
            let whole = cleaned(String(words[0]))
            guard !whole.isEmpty else { return [String(words[0])] }
            let found = LanguageDetector.words(in: whole, language: language ?? LanguageDetector.detect(whole))
            return [whole] + found.filter { $0 != whole }
        }
        var result = [words.joined(separator: " ")]
        let phrase = cleaned(result[0])
        if !phrase.isEmpty && phrase != result[0] { result.append(phrase) }
        for word in words.prefix(64) {
            let part = cleaned(String(word))
            if !part.isEmpty && !result.contains(part) { result.append(part) }
        }
        return result
    }

    static func normalized(_ term: String) -> String? {
        let parts = term.split(separator: " ", maxSplits: 1)
        guard let first = parts.first, let base = EnglishForms.lemma(String(first)) else { return nil }
        return ([base] + parts.dropFirst().map(String.init)).joined(separator: " ")
    }
}

enum DictionaryText {
    // A phrase in an example or inside a longer word is not a subentry.
    private static func phraseRange(_ term: String, in text: String,
                                    isLonger: (Substring) -> Bool) -> Range<String.Index>? {
        guard term.contains(" ") else { return nil }
        let literal = NSRegularExpression.escapedPattern(for: term)
        let pattern = #"(?:^|[.!?。！？;；\n•]|\bphrasal verbs|\bphrases)\s*("# + literal + #")(?=\s|$|[:：(（])"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return nil }
        var best: Range<String.Index>?
        var bestRank = 0
        for hit in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(hit.range(at: 1), in: text) else { continue }
            let tail = text[range.upperBound...].prefix(80)
            // Plain text may lack structural metadata. Exclude possessive idioms
            // and additional particles, then prefer a numbered or marked sense.
            let continuation = #"^\s+(?:[a-z]+['’]s|my|your|his|her|our|their|someone|something|to|for|on|with|into|from|at|of|in|by)\b"#
            guard tail.range(of: continuation, options: [.caseInsensitive, .regularExpression]) == nil,
                  !isLonger(text[range.lowerBound...]) else { continue }
            let rank = tail.range(of: #"^\s*(?:\d+\b|[|(:：（\[])"#, options: .regularExpression) == nil ? 1 : 2
            if rank > bestRank {
                best = range
                bestRank = rank
            } else if rank == bestRank {
                best = nil // Equally plausible headings: do not guess.
            }
        }
        return best
    }

    static func definition(_ text: String, for term: String, allowGloss: Bool,
                           isLonger: (Substring) -> Bool = { _ in false }) -> String? {
        guard term.contains(" ") else { return present(text, for: term) }
        if let phrase = phraseRange(term, in: text, isLonger: isLonger) {
            return render(text, for: term, phrase: phrase)
        }
        guard allowGloss, text.range(of: term, options: .caseInsensitive) == nil,
              let head = text.split(whereSeparator: \.isWhitespace).first else { return nil }
        // Reject other headwords and joined spellings, including those preceded
        // by a foreign title or followed immediately by a part-of-speech label.
        let folded = text.prefix(128).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        let requested = term.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        let joined = requested.split(separator: " ").map { NSRegularExpression.escapedPattern(for: String($0)) }
            .joined(separator: #"[\p{Pd}·]*"#)
        let header = #"^\S+\s+(?:\||(?:\S+\s+)?(?:noun|verb|adjective|adverb)\b)"#
        guard head.first?.isASCII == true,
              folded.range(of: #"(?<![a-z])"# + joined + #"(?![a-z])"#, options: .regularExpression) == nil,
              folded.range(of: header, options: .regularExpression) == nil else { return nil }
        return text
    }

    // Stop at a sense boundary before looking for Chinese, even in flattened DCS text.
    private static func sense(_ passage: Substring, term: String) -> String {
        let body = passage.hasPrefix(term) ? passage.dropFirst(term.count) : passage
        let head = NSRegularExpression.escapedPattern(for: String(term.prefix { !$0.isWhitespace }))
        // A period after the first sense number introduces its explanation.
        // A semicolon between Chinese glosses stays within the same sense.
        let sentence = #"[。！？•]|(?:[!?]|(?<!\d)\.)(?=\s|$)|\n(?!\h*\p{sc=Han})"#
        let nextSense = #"\s+(?:[2-9]|[1-9]\d+)\.?\s+|[;；](?=\s*[a-z])"#
        let nextPhrase = #"\s+"# + head + #"\s+[a-z]+\s+\p{sc=Han}"#
        let pattern = [sentence, nextSense, nextPhrase].joined(separator: "|")
        let boundary = body.range(of: pattern, options: [.caseInsensitive, .regularExpression])
        return String(passage[..<(boundary?.lowerBound ?? passage.endIndex)])
    }

    private static func translation(in sense: String) -> String? {
        guard sense.range(of: #"[\p{sc=Hiragana}\p{sc=Katakana}\p{sc=Hangul}]"#, options: .regularExpression) == nil,
              let range = sense.range(of: #"[\p{sc=Han}][\p{sc=Han}，、；;]{1,67}"#, options: .regularExpression) else { return nil }
        let candidate = String(sense[range])
        let language = NLLanguageRecognizer.dominantLanguage(for: candidate)
        guard language == .simplifiedChinese || (language == .traditionalChinese && candidate.count >= 3) else { return nil }
        return candidate
    }

    static func present(_ text: String, for term: String) -> String {
        render(text, for: term, phrase: phraseRange(term, in: text, isLonger: { _ in false }))
    }

    private static func render(_ text: String, for term: String, phrase: Range<String.Index>?) -> String {
        let passage = text[(phrase?.lowerBound ?? text.startIndex)...].prefix(650)
        let hasHan = text.unicodeScalars.contains { $0.properties.isIdeographic }
        let local = hasHan ? sense(passage, term: term) : ""
        // The full bilingual parent can contain translations of unrelated phrases.
        if phrase != nil && hasHan && !local.isEmpty {
            if let chinese = translation(in: local) { return chinese + "\n\n" + local }
            return local
        }
        if hasHan, !term.contains(" "), let chinese = translation(in: local), !text.hasPrefix(chinese) {
            return chinese + "\n\n" + text
        }
        guard let phrase else { return text }
        let nextPhrase = ". " + term.prefix(while: { !$0.isWhitespace }) + " "
        let boundary = passage.range(of: nextPhrase, options: .caseInsensitive)
        guard phrase.lowerBound != text.startIndex || boundary != nil else { return text }
        let entry = passage[..<(boundary?.lowerBound ?? passage.endIndex)]
        var senses: [String] = []
        for part in entry.split(separator: "•").prefix(5) {
            let gloss = part.prefix { $0 != ":" && $0 != "\n" }
            senses.append(gloss.trimmingCharacters(in: .whitespaces))
            if !part.contains(":") { break }
        }
        return senses.joined(separator: " • ") + "\n\n" + text
    }
}
