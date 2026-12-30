import Foundation

/// Expands English query words to their plural/tense/inflected forms using `OfflineDictionary`,
/// `WordForms`, reverse stemming, and a compact built-in irregular verb/noun fallback table.
struct SearchWordExpander: Sendable {
    let dictionary: OfflineDictionary?

    init(dictionary: OfflineDictionary? = OfflineDictionary.shared) {
        self.dictionary = dictionary
    }

    func expand(_ word: String) -> [String] {
        let lower = word.lowercased()
        guard !lower.isEmpty, lower.allSatisfy({ $0.isASCII && $0.isLetter }) else {
            return lower.isEmpty ? [] : [lower]
        }
        let irregularGroup = Self.irregulars[lower]
        guard lower.count >= 3 || irregularGroup != nil else { return [lower] }

        var prioritized: [String] = [lower]
        var seen: Set<String> = [lower]
        func add(_ form: String) {
            let clean = form.lowercased()
            guard !clean.isEmpty, clean.allSatisfy({ $0.isASCII && $0.isLetter }), seen.insert(clean).inserted else { return }
            prioritized.append(clean)
        }

        if let irregularGroup {
            for form in irregularGroup { add(form) }
        }

        if let dict = dictionary {
            var wf = WordForms(dictionary: dict)
            for form in wf.all(of: lower).sorted() { add(form) }

            if let entry = dict.entry(for: lower) {
                add(entry.word)
                for form in Self.listedForms(of: entry) { add(form) }
                // Traverse ALL ECDICT inflection kinds (p, d, i, 3, s, r, t), not just "s".
                for base in entry.bases {
                    let baseWord = base.word.lowercased()
                    add(baseWord)
                    for form in wf.all(of: baseWord).sorted() { add(form) }
                    if let baseEntry = dict.entry(for: baseWord) {
                        add(baseEntry.word)
                        for form in Self.listedForms(of: baseEntry) { add(form) }
                    }
                }
            }

            // Reverse-stem fallback against dictionary entries when direct lookup didn't link.
            for stem in OfflineDictionary.stems(lower) + [AssistantTerms.stem(lower)] where stem != lower && stem.count >= 3 {
                if let stemEntry = dict.entry(for: stem) {
                    let stemForms = Self.listedForms(of: stemEntry)
                    if stemEntry.word.lowercased() == lower || stemForms.contains(lower) || WordForms.regular(stem).contains(lower) {
                        add(stemEntry.word)
                        for form in stemForms { add(form) }
                        for form in wf.all(of: stem).sorted() { add(form) }
                    }
                }
            }
        }

        if prioritized.count == 1 || dictionary == nil {
            for guess in WordForms.regular(lower) { add(guess) }
            for stem in OfflineDictionary.stems(lower) + [AssistantTerms.stem(lower)] where stem != lower && stem.count >= 3 {
                let guesses = WordForms.regular(stem)
                if guesses.contains(lower) || stem + "s" == lower || stem + "es" == lower || stem + "ed" == lower || stem + "ing" == lower {
                    add(stem)
                    for guess in guesses { add(guess) }
                }
            }
        }

        return Array(prioritized.prefix(16))
    }

    private static func listedForms(of entry: OfflineEntry) -> [String] {
        let head = entry.word.lowercased()
        guard head.allSatisfy({ $0.isASCII && $0.isLetter }) else { return [] }
        var result: [String] = [head]
        for form in entry.forms {
            let text = form.word.lowercased()
            guard text.allSatisfy({ $0.isASCII && $0.isLetter }) else { continue }
            result.append(text)
            if form.kind == "i" { result.append(text + "s") }
            for ending in ["led", "ling"] where head.hasSuffix("l") && !head.hasSuffix("ll") && text == head + ending {
                result.append(head + String(ending.dropFirst()))
            }
        }
        return result
    }

    private static let irregularGroups: [[String]] = [
        ["be", "am", "is", "are", "was", "were", "been", "being"],
        ["do", "does", "did", "done", "doing"],
        ["have", "has", "had", "having"],
        ["go", "goes", "went", "gone", "going"],
        ["run", "runs", "ran", "running"],
        ["teach", "teaches", "taught", "teaching"],
        ["child", "children"],
        ["see", "sees", "saw", "seen", "seeing"],
        ["write", "writes", "wrote", "written", "writing"],
        ["make", "makes", "made", "making"],
        ["take", "takes", "took", "taken", "taking"],
        ["give", "gives", "gave", "given", "giving"],
        ["find", "finds", "found", "finding"],
        ["think", "thinks", "thought", "thinking"],
        ["know", "knows", "knew", "known", "knowing"],
        ["get", "gets", "got", "gotten", "getting"],
        ["come", "comes", "came", "coming"],
        ["say", "says", "said", "saying"],
        ["tell", "tells", "told", "telling"],
        ["become", "becomes", "became", "becoming"],
        ["begin", "begins", "began", "begun", "beginning"],
        ["break", "breaks", "broke", "broken", "breaking"],
        ["bring", "brings", "brought", "bringing"],
        ["build", "builds", "built", "building"],
        ["buy", "buys", "bought", "buying"],
        ["catch", "catches", "caught", "catching"],
        ["choose", "chooses", "chose", "chosen", "choosing"],
        ["draw", "draws", "drew", "drawn", "drawing"],
        ["drive", "drives", "drove", "driven", "driving"],
        ["eat", "eats", "ate", "eaten", "eating"],
        ["fall", "falls", "fell", "fallen", "falling"],
        ["feel", "feels", "felt", "feeling"],
        ["fight", "fights", "fought", "fighting"],
        ["fly", "flies", "flew", "flown", "flying"],
        ["forget", "forgets", "forgot", "forgotten", "forgetting"],
        ["grow", "grows", "grew", "grown", "growing"],
        ["hear", "hears", "heard", "hearing"],
        ["hold", "holds", "held", "holding"],
        ["keep", "keeps", "kept", "keeping"],
        ["lead", "leads", "led", "leading"],
        ["learn", "learns", "learned", "learnt", "learning"],
        ["leave", "leaves", "left", "leaving"],
        ["lose", "loses", "lost", "losing"],
        ["mean", "means", "meant", "meaning"],
        ["meet", "meets", "met", "meeting"],
        ["pay", "pays", "paid", "paying"],
        ["send", "sends", "sent", "sending"],
        ["show", "shows", "showed", "shown", "showing"],
        ["sit", "sits", "sat", "sitting"],
        ["speak", "speaks", "spoke", "spoken", "speaking"],
        ["spend", "spends", "spent", "spending"],
        ["stand", "stands", "stood", "standing"],
        ["understand", "understands", "understood", "understanding"],
        ["win", "wins", "won", "winning"],
        ["man", "men"],
        ["woman", "women"],
        ["person", "people"],
        ["foot", "feet"],
        ["tooth", "teeth"],
        ["mouse", "mice"],
        ["goose", "geese"],
        ["analysis", "analyses"],
        ["basis", "bases"],
        ["datum", "data"],
        ["criterion", "criteria"],
        ["phenomenon", "phenomena"],
        ["index", "indices", "indexes"],
        ["matrix", "matrices", "matrixes"],
        ["thesis", "theses"],
        ["hypothesis", "hypotheses"]
    ]

    private static let irregulars: [String: [String]] = {
        var map: [String: [String]] = [:]
        for group in irregularGroups {
            for word in group { map[word] = group }
        }
        return map
    }()
}

// MARK: - Tokenization & Query Parsing

enum SearchTokenizer {
    struct TokenizedPage: Sendable {
        let words: String
        let cjkGrams: String
        let cjkChars: String
    }

    nonisolated static func isCJKWordChar(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.properties.isIdeographic || LanguageDetector.isKana(scalar) { return true }
        switch scalar.value {
        case 0x2E80...0x2FD5, 0x3005...0x3007, 0x303B, 0x3040...0x30FF, 0x31F0...0x31FF, 0xAC00...0xD7AF, 0xF900...0xFAFF:
            return true
        default:
            return false
        }
    }

    nonisolated static func normalizeForIndex(_ text: String) -> String {
        let unified = ScanText.unified(text)
        let dehyphenated = unified.replacingOccurrences(
            of: #"(\p{L})[-\u00AD][ \t]*\R[ \t]*(\p{Ll})"#,
            with: "$1$2",
            options: .regularExpression
        )
        return dehyphenated.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    nonisolated static func tokenizePage(_ rawText: String, languageHint: String? = nil) -> TokenizedPage {
        let folded = normalizeForIndex(rawText)
        guard !folded.isEmpty else { return TokenizedPage(words: "", cjkGrams: "", cjkChars: "") }

        var wordTokens: [String] = []
        var gramTokens: [String] = []
        var charTokens: [String] = []

        var latinBuffer = ""
        var cjkBuffer = ""
        // Keep current line context around CJK runs for ZH/JA disambiguation.
        let lines = folded.components(separatedBy: .newlines)

        func flushLatin() {
            guard !latinBuffer.isEmpty else { return }
            wordTokens.append(latinBuffer)
            latinBuffer = ""
        }

        func flushCJK(lineContext: String) {
            guard !cjkBuffer.isEmpty else { return }
            let chars = Array(cjkBuffer)
            for ch in chars {
                charTokens.append(String(ch))
            }
            if chars.count >= 2 {
                for i in 0..<(chars.count - 1) {
                    gramTokens.append(String(chars[i...(i + 1)]))
                }
            }
            let ns = cjkBuffer as NSString
            let run = CJKWords.Run(text: cjkBuffer, offsets: Array(0..<ns.length))
            let ranges = CJKWords.words(in: run, context: lineContext, hint: languageHint, latin: false)
            if ranges.isEmpty {
                for ch in chars { wordTokens.append(String(ch)) }
            } else {
                for r in ranges {
                    wordTokens.append(ns.substring(with: r))
                }
            }
            cjkBuffer = ""
        }

        for line in lines {
            for scalar in line.unicodeScalars {
                if isCJKWordChar(scalar) {
                    flushLatin()
                    cjkBuffer.unicodeScalars.append(scalar)
                } else if scalar.properties.isAlphabetic || scalar.properties.numericType != nil {
                    flushCJK(lineContext: line)
                    latinBuffer.unicodeScalars.append(scalar)
                } else {
                    flushLatin()
                    flushCJK(lineContext: line)
                }
            }
            flushLatin()
            flushCJK(lineContext: line)
        }

        return TokenizedPage(
            words: wordTokens.joined(separator: " "),
            cjkGrams: gramTokens.joined(separator: " "),
            cjkChars: charTokens.joined(separator: " ")
        )
    }

    nonisolated static func cjkBigrams(of text: String) -> [String] {
        let chars = Array(text)
        guard chars.count >= 2 else { return [] }
        return (0..<(chars.count - 1)).map { String(chars[$0...($0 + 1)]) }
    }

    nonisolated static func alphanumericTokens(in text: String) -> [String] {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        var tokens: [String] = []
        var buf = ""
        for scalar in folded.unicodeScalars {
            if !isCJKWordChar(scalar), scalar.properties.isAlphabetic || scalar.properties.numericType != nil {
                buf.unicodeScalars.append(scalar)
            } else if !buf.isEmpty {
                tokens.append(buf)
                buf = ""
            }
        }
        if !buf.isEmpty { tokens.append(buf) }
        return tokens
    }
}

// MARK: - Query Parser

enum SearchQueryParser {
    enum Clause: Equatable, Sendable {
        case exactPhrase(String)
        case english(String)
        case cjk(String)
        case literal(String)
        /// Unsplit mixed-script token (e.g. "Transformer模型") for exact DocumentSearch parity.
        case mixed(parts: [Clause], raw: String)
    }

    nonisolated static func parse(_ rawQuery: String) -> [Clause] {
        let trimmed = ScanText.unified(rawQuery).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        var clauses: [Clause] = []
        var index = trimmed.startIndex

        while index < trimmed.endIndex {
            let ch = trimmed[index]
            if ch.isWhitespace {
                index = trimmed.index(after: index)
                continue
            }
            if ch == "\"" || ch == "“" {
                let closer: Character = ch == "\"" ? "\"" : "”"
                let start = trimmed.index(after: index)
                if let end = trimmed[start...].firstIndex(of: closer) ?? (ch == "“" ? trimmed[start...].firstIndex(of: "\"") : nil) {
                    let phrase = String(trimmed[start..<end]).split(whereSeparator: \.isWhitespace).joined(separator: " ")
                    if !phrase.isEmpty { clauses.append(.exactPhrase(phrase)) }
                    index = trimmed.index(after: end)
                    continue
                }
                index = start
                continue
            }
            var end = index
            while end < trimmed.endIndex, !trimmed[end].isWhitespace {
                if trimmed[end] == "\"" || trimmed[end] == "“" { break }
                end = trimmed.index(after: end)
            }
            let rawToken = String(trimmed[index..<end])
            index = end
            if !rawToken.isEmpty {
                clauses.append(contentsOf: clausesForToken(rawToken))
            }
        }
        return clauses
    }

    private nonisolated static func clausesForToken(_ token: String) -> [Clause] {
        let clean = token.trimmingCharacters(in: CharacterSet(charactersIn: "\"“”"))
        guard !clean.isEmpty else { return [] }

        var parts: [Clause] = []
        var buffer = ""
        enum Kind { case none, cjk, latin, other }
        var currentKind = Kind.none

        func flush() {
            guard !buffer.isEmpty else { return }
            let folded = buffer.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            switch currentKind {
            case .cjk:
                parts.append(.cjk(folded))
            case .latin:
                if folded.allSatisfy({ $0.isASCII && $0.isLetter }) {
                    parts.append(.english(folded.lowercased()))
                } else {
                    parts.append(.literal(folded))
                }
            case .other:
                let stripped = folded.trimmingCharacters(in: .punctuationCharacters.union(.symbols))
                if !stripped.isEmpty {
                    parts.append(.literal(folded))
                }
            case .none:
                break
            }
            buffer = ""
            currentKind = .none
        }

        for ch in clean {
            let scalar = ch.unicodeScalars.first
            let kind: Kind
            if let scalar, SearchTokenizer.isCJKWordChar(scalar) {
                kind = .cjk
            } else if ch.isLetter || ch.isNumber {
                kind = .latin
            } else {
                // Keep internal connectors like '_' or '-' inside a literal token (e.g. marker_1).
                kind = .other
            }

            if kind == .other {
                if currentKind == .latin && (ch == "_" || ch == "-") {
                    currentKind = .other
                    buffer.append(ch)
                } else if currentKind == .other {
                    buffer.append(ch)
                } else {
                    flush()
                    currentKind = .other
                    buffer.append(ch)
                }
                continue
            }

            if currentKind == .other && (buffer.contains("_") || buffer.contains("-")) && kind == .latin {
                buffer.append(ch)
                continue
            }

            if kind != currentKind {
                flush()
                currentKind = kind
            }
            buffer.append(ch)
        }
        flush()

        if parts.count > 1 {
            return [.mixed(parts: parts, raw: clean)]
        }
        return parts
    }
    nonisolated static func ftsMatchExpression(for clauses: [Clause], expander: SearchWordExpander) -> String? {
        let subQueries = clauses.compactMap { ftsSubquery(for: $0, expander: expander) }
        guard !subQueries.isEmpty else { return nil }
        return subQueries.count == 1 ? subQueries[0] : subQueries.map { "(\($0))" }.joined(separator: " AND ")
    }

    private nonisolated static func ftsSubquery(for clause: Clause, expander: SearchWordExpander) -> String? {
        func ftsQuote(_ token: String) -> String {
            "\"" + token.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }

        func cjkClauses(in text: String) -> [String] {
            let folded = ScanText.unified(text)
                .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            var runs: [String] = []
            var buf = ""
            for scalar in folded.unicodeScalars {
                if SearchTokenizer.isCJKWordChar(scalar) {
                    buf.unicodeScalars.append(scalar)
                } else if !buf.isEmpty {
                    runs.append(buf)
                    buf = ""
                }
            }
            if !buf.isEmpty { runs.append(buf) }

            return runs.compactMap { run in
                let chars = Array(run)
                if chars.count == 1 {
                    return "cjk_chars : \(ftsQuote(String(chars[0])))"
                }
                let grams = SearchTokenizer.cjkBigrams(of: run)
                guard !grams.isEmpty else { return nil }
                return "cjk_grams : \(ftsQuote(grams.joined(separator: " ")))"
            }
        }

        switch clause {
        case let .english(word):
            let forms = expander.expand(word)
            guard !forms.isEmpty else { return nil }
            if forms.count == 1 {
                return "words : \(ftsQuote(forms[0]))"
            }
            return "words : (" + forms.map(ftsQuote).joined(separator: " OR ") + ")"

        case let .cjk(sub):
            let parts = cjkClauses(in: sub)
            guard !parts.isEmpty else { return nil }
            return parts.count == 1 ? parts[0] : parts.map { "(\($0))" }.joined(separator: " AND ")

        case let .literal(lit):
            var parts: [String] = []
            let tokens = SearchTokenizer.alphanumericTokens(in: lit)
            if !tokens.isEmpty {
                parts.append("words : \(ftsQuote(tokens.joined(separator: " ")))")
            }
            parts.append(contentsOf: cjkClauses(in: lit))
            guard !parts.isEmpty else { return nil }
            return parts.count == 1 ? parts[0] : parts.map { "(\($0))" }.joined(separator: " AND ")

        case let .exactPhrase(phrase):
            var parts: [String] = []
            let tokens = SearchTokenizer.alphanumericTokens(in: phrase)
            if !tokens.isEmpty {
                parts.append("words : \(ftsQuote(tokens.joined(separator: " ")))")
            }
            parts.append(contentsOf: cjkClauses(in: phrase))
            guard !parts.isEmpty else { return nil }
            return parts.count == 1 ? parts[0] : parts.map { "(\($0))" }.joined(separator: " AND ")

        case let .mixed(parts, _):
            let sub = parts.compactMap { ftsSubquery(for: $0, expander: expander) }
            guard !sub.isEmpty else { return nil }
            return sub.count == 1 ? sub[0] : sub.map { "(\($0))" }.joined(separator: " AND ")
        }
    }
}

// MARK: - Phase 2 Page Verification & Snippet Extraction

enum SearchPageMatcher {
    struct SurfaceHit: Equatable, Sendable {
        let range: NSRange
        let matchedText: String
    }

    struct NormalizedView {
        let text: String
        let origStarts: [Int]
        let origEnds: [Int]

        init(rawText: String, bridgeLineHyphens: Bool) {
            let source = ScanText.unified(rawText)
            let units = Array(source.utf16)
            var out: [UInt16] = []
            var starts: [Int] = []
            var ends: [Int] = []
            out.reserveCapacity(units.count)
            starts.reserveCapacity(units.count)
            ends.reserveCapacity(units.count)

            func isWS(_ u: UInt16) -> Bool {
                u == 32 || u == 10 || u == 13 || u == 9 || u == 0xA0 || u == 0x2029
            }
            func isHyphen(_ u: UInt16) -> Bool {
                u == 0x2D || u == 0xAD || u == 0x2010 || u == 0x2011
            }
            func isASCIILetter(_ u: UInt16) -> Bool {
                (65...90).contains(u) || (97...122).contains(u)
            }
            func isASCIIAlphaNum(_ u: UInt16) -> Bool {
                (48...57).contains(u) || isASCIILetter(u)
            }
            func isLowerASCIILetter(_ u: UInt16) -> Bool {
                (97...122).contains(u)
            }

            var i = 0
            var inSpace = false
            while i < units.count {
                let u = units[i]
                if bridgeLineHyphens, isHyphen(u), !out.isEmpty, isASCIILetter(out[out.count - 1]) {
                    var j = i + 1
                    while j < units.count, units[j] == 32 || units[j] == 9 { j += 1 }
                    if j < units.count, units[j] == 10 || units[j] == 13 {
                        while j < units.count, isWS(units[j]) { j += 1 }
                        if j < units.count, isLowerASCIILetter(units[j]) {
                            // Bridge hyphen + newline + spaces: skip hyphen and whitespace.
                            i = j
                            continue
                        }
                    }
                }
                if bridgeLineHyphens, u == 0x5F, !out.isEmpty, isASCIIAlphaNum(out[out.count - 1]) {
                    var j = i + 1
                    while j < units.count, units[j] == 32 || units[j] == 9 { j += 1 }
                    if j < units.count, units[j] == 10 || units[j] == 13 {
                        while j < units.count, isWS(units[j]) { j += 1 }
                        if j < units.count, isASCIIAlphaNum(units[j]) {
                            // Keep '_' and skip PDFKit-inserted line break / spaces after it.
                            out.append(u)
                            starts.append(i)
                            ends.append(i + 1)
                            inSpace = false
                            i = j
                            continue
                        }
                    }
                }
                if isWS(u) {
                    if !inSpace && !out.isEmpty {
                        out.append(32)
                        starts.append(i)
                        ends.append(i + 1)
                        inSpace = true
                    }
                    i += 1
                    continue
                }
                out.append(u)
                starts.append(i)
                ends.append(i + 1)
                inSpace = false
                i += 1
            }
            self.text = String(utf16CodeUnits: out, count: out.count)
            self.origStarts = starts
            self.origEnds = ends
        }

        func originalRange(for normRange: NSRange) -> NSRange? {
            guard normRange.location != NSNotFound, normRange.length > 0,
                  normRange.location < origStarts.count else { return nil }
            let endIdx = min(origEnds.count - 1, normRange.location + normRange.length - 1)
            let origStart = origStarts[normRange.location]
            let origEnd = origEnds[endIdx]
            guard origEnd > origStart else { return nil }
            return NSRange(location: origStart, length: origEnd - origStart)
        }
    }

    enum CompiledClause: Sendable {
        case exactPhrase(normPhrase: String, latinEdgeBoundary: Bool)
        case cjk(String)
        case literal(text: String, latinEdgeBoundary: Bool)
        case english(forms: [String])
        case mixed(collapsedToken: String)
    }

    nonisolated static func compile(clauses: [SearchQueryParser.Clause], expander: SearchWordExpander) -> [CompiledClause] {
        clauses.map { clause in
            switch clause {
            case let .exactPhrase(phrase):
                let norm = phrase.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                return .exactPhrase(normPhrase: norm, latinEdgeBoundary: hasLatinEdge(norm))
            case let .cjk(sub):
                return .cjk(sub)
            case let .literal(lit):
                return .literal(text: lit, latinEdgeBoundary: hasLatinEdge(lit))
            case let .english(word):
                return .english(forms: expander.expand(word))
            case let .mixed(_, raw):
                return .mixed(collapsedToken: raw.split(whereSeparator: \.isWhitespace).joined(separator: " "))
            }
        }
    }

    nonisolated static func findHits(clauses: [SearchQueryParser.Clause], in rawText: String, expander: SearchWordExpander) -> [SurfaceHit] {
        let compiled = compile(clauses: clauses, expander: expander)
        return findHits(compiled: compiled, in: rawText, maxHits: Int.max).hits
    }

    nonisolated static func findHits(
        compiled: [CompiledClause],
        in rawText: String,
        maxHits: Int
    ) -> (hits: [SurfaceHit], hasMore: Bool) {
        guard !compiled.isEmpty, !rawText.isEmpty, maxHits > 0 else { return ([], false) }
        let rawNS = rawText as NSString
        var collapsedCache: NormalizedView?
        var dehyphenatedCache: NormalizedView?

        func collapsedView() -> NormalizedView {
            if let collapsedCache { return collapsedCache }
            let v = NormalizedView(rawText: rawText, bridgeLineHyphens: false)
            collapsedCache = v
            return v
        }
        func dehyphenatedView() -> NormalizedView {
            if let dehyphenatedCache { return dehyphenatedCache }
            let v = NormalizedView(rawText: rawText, bridgeLineHyphens: true)
            dehyphenatedCache = v
            return v
        }

        // Verify secondary clauses exist on the page first with limit = 1 (early exit).
        for clause in compiled.dropFirst() {
            let check = hitsForCompiled(clause, collapsed: collapsedView, dehyphenated: dehyphenatedView, rawNS: rawNS, limit: 1)
            guard !check.hits.isEmpty else { return ([], false) }
        }

        // Collect primary hits up to `maxHits + 1` so we know accurately whether more occurrences exist.
        let primaryLimit = maxHits == Int.max ? Int.max : maxHits + 1
        let primaryResult = hitsForCompiled(compiled[0], collapsed: collapsedView, dehyphenated: dehyphenatedView, rawNS: rawNS, limit: primaryLimit)
        guard !primaryResult.hits.isEmpty else { return ([], false) }

        var primary = primaryResult.hits
        primary.sort { $0.range.location < $1.range.location }
        var deduped: [SurfaceHit] = []
        deduped.reserveCapacity(min(primary.count, maxHits))
        var hasMore = primaryResult.hasMore
        for hit in primary {
            if let last = deduped.last, NSIntersectionRange(last.range, hit.range).length > 0 { continue }
            if deduped.count >= maxHits {
                hasMore = true
                break
            }
            deduped.append(hit)
        }
        return (deduped, hasMore)
    }

    private nonisolated static func hitsForCompiled(
        _ clause: CompiledClause,
        collapsed: () -> NormalizedView,
        dehyphenated: () -> NormalizedView,
        rawNS: NSString,
        limit: Int
    ) -> (hits: [SurfaceHit], hasMore: Bool) {
        switch clause {
        case let .exactPhrase(normPhrase, latinEdgeBoundary):
            let direct = substringHits(of: normPhrase, in: collapsed(), rawNS: rawNS, requireWordBoundaryForASCII: latinEdgeBoundary, diacriticInsensitive: false, limit: limit)
            if !direct.hits.isEmpty { return direct }
            return substringHits(of: normPhrase, in: dehyphenated(), rawNS: rawNS, requireWordBoundaryForASCII: latinEdgeBoundary, diacriticInsensitive: false, limit: limit)

        case let .cjk(sub):
            return substringHits(of: sub, in: collapsed(), rawNS: rawNS, requireWordBoundaryForASCII: false, diacriticInsensitive: false, limit: limit)

        case let .literal(lit, latinEdgeBoundary):
            let direct = substringHits(of: lit, in: collapsed(), rawNS: rawNS, requireWordBoundaryForASCII: latinEdgeBoundary, diacriticInsensitive: true, limit: limit)
            if !direct.hits.isEmpty { return direct }
            return substringHits(of: lit, in: dehyphenated(), rawNS: rawNS, requireWordBoundaryForASCII: latinEdgeBoundary, diacriticInsensitive: true, limit: limit)

        case let .english(forms):
            let view = dehyphenated()
            var found: [SurfaceHit] = []
            var anyMore = false
            for form in forms {
                let res = substringHits(of: form, in: view, rawNS: rawNS, requireWordBoundaryForASCII: true, diacriticInsensitive: true, limit: limit)
                found.append(contentsOf: res.hits)
                if res.hasMore { anyMore = true }
                if limit == 1 && !found.isEmpty { break }
            }
            return (found, anyMore)

        case let .mixed(collapsedToken):
            let direct = substringHits(of: collapsedToken, in: collapsed(), rawNS: rawNS, requireWordBoundaryForASCII: false, diacriticInsensitive: true, limit: limit)
            if !direct.hits.isEmpty { return direct }
            return substringHits(of: collapsedToken, in: dehyphenated(), rawNS: rawNS, requireWordBoundaryForASCII: false, diacriticInsensitive: true, limit: limit)
        }
    }

    private nonisolated static func substringHits(
        of needle: String,
        in view: NormalizedView,
        rawNS: NSString,
        requireWordBoundaryForASCII: Bool,
        diacriticInsensitive: Bool,
        limit: Int
    ) -> (hits: [SurfaceHit], hasMore: Bool) {
        guard !needle.isEmpty, !view.text.isEmpty, limit > 0 else { return ([], false) }
        let hay = view.text as NSString
        var options: NSString.CompareOptions = [.caseInsensitive, .widthInsensitive]
        if diacriticInsensitive { options.insert(.diacriticInsensitive) }
        var results: [SurfaceHit] = []
        var from = 0
        while from < hay.length {
            let found = hay.range(of: needle, options: options, range: NSRange(location: from, length: hay.length - from))
            if found.location == NSNotFound || found.length == 0 { break }
            from = found.location + max(1, found.length)
            if requireWordBoundaryForASCII, !isLatinWordBoundary(range: found, in: hay) { continue }
            if let orig = view.originalRange(for: found), NSMaxRange(orig) <= rawNS.length {
                if results.count >= limit {
                    return (results, true)
                }
                results.append(SurfaceHit(range: orig, matchedText: rawNS.substring(with: orig)))
            }
        }
        return (results, false)
    }

    private nonisolated static func isLatinAlphaNumCodeUnit(_ u: UInt16) -> Bool {
        (48...57).contains(u)
            || (65...90).contains(u)
            || (97...122).contains(u)
            || (0x00C0...0x024F).contains(u)
            || (0x0300...0x036F).contains(u)
    }

    nonisolated static func hasLatinEdge(_ text: String) -> Bool {
        let units = Array(text.utf16)
        guard let first = units.first, let last = units.last else { return false }
        return isLatinAlphaNumCodeUnit(first) || isLatinAlphaNumCodeUnit(last)
    }

    private nonisolated static func isLatinWordBoundary(range: NSRange, in hay: NSString) -> Bool {
        func isLatinAlphaNum(_ idx: Int) -> Bool {
            guard idx >= 0, idx < hay.length else { return false }
            return isLatinAlphaNumCodeUnit(hay.character(at: idx))
        }
        let checkLeft = isLatinAlphaNum(range.location)
        let checkRight = isLatinAlphaNum(NSMaxRange(range) - 1)
        return (!checkLeft || !isLatinAlphaNum(range.location - 1))
            && (!checkRight || !isLatinAlphaNum(NSMaxRange(range)))
    }
}

// MARK: - Snippet Builder

enum SearchSnippetBuilder {
    struct Snippet: Sendable {
        let text: String
        let highlightRanges: [NSRange]
    }

    nonisolated static func build(around rawRange: NSRange, in rawText: String, maxLength: Int = 220) -> Snippet {
        // Slice a local window around the hit before whitespace normalization & sentence splitting
        // so common words on multi-kilobyte pages stay O(maxLength) instead of O(pageLength * hits).
        let fullNS = rawText as NSString
        let fullLen = fullNS.length
        guard fullLen > 0 else { return Snippet(text: "", highlightRanges: []) }
        let clampedStart = min(max(0, rawRange.location), fullLen)
        let clampedEnd = min(max(clampedStart, NSMaxRange(rawRange)), fullLen)
        let margin = max(240, maxLength + 40)
        var winStart = max(0, clampedStart - margin)
        var winEnd = min(fullLen, clampedEnd + margin)
        // Avoid splitting a UTF-16 surrogate pair at the slice boundary.
        if winStart > 0 && (0xDC00...0xDFFF).contains(fullNS.character(at: winStart)) {
            winStart -= 1
        }
        if winEnd < fullLen && winEnd > 0 && (0xD800...0xDBFF).contains(fullNS.character(at: winEnd - 1)) {
            winEnd += 1
        }
        let clippedLead = winStart > 0
        let clippedTail = winEnd < fullLen
        let windowRaw = fullNS.substring(with: NSRange(location: winStart, length: winEnd - winStart))
        let localRange = NSRange(location: clampedStart - winStart, length: clampedEnd - clampedStart)

        let unified = ScanText.unified(windowRaw)
        let units = Array(unified.utf16)
        var cleanUnits: [UInt16] = []
        var rawToClean = [Int](repeating: 0, count: units.count + 1)
        cleanUnits.reserveCapacity(units.count)

        var inSpace = false
        for (idx, u) in units.enumerated() {
            rawToClean[idx] = cleanUnits.count
            let isWS = u == 32 || u == 10 || u == 13 || u == 9 || u == 0xA0 || u == 0x2029
            if isWS {
                if !inSpace && !cleanUnits.isEmpty {
                    cleanUnits.append(32)
                    inSpace = true
                }
            } else {
                cleanUnits.append(u)
                inSpace = false
            }
        }
        rawToClean[units.count] = cleanUnits.count

        let displayText = String(utf16CodeUnits: cleanUnits, count: cleanUnits.count)
        let displayNS = displayText as NSString
        guard displayNS.length > 0 else { return Snippet(text: "", highlightRanges: []) }

        let safeStart = min(max(0, localRange.location), units.count)
        let safeEnd = min(max(safeStart, NSMaxRange(localRange)), units.count)
        let matchStart = rawToClean[safeStart]
        let matchEnd = max(matchStart + (safeEnd > safeStart ? 1 : 0), rawToClean[safeEnd])
        let cleanMatch = NSRange(location: matchStart, length: min(displayNS.length - matchStart, matchEnd - matchStart))

        let sentenceRanges = sentences(in: displayText)
        let hitIdx = sentenceRanges.firstIndex { NSIntersectionRange($0, cleanMatch).length > 0 || $0.location >= cleanMatch.location } ?? 0

        let fromIdx = max(0, hitIdx - 1)
        let toIdx = min(sentenceRanges.count - 1, hitIdx + 1)
        var span = sentenceRanges.isEmpty
            ? NSRange(location: 0, length: displayNS.length)
            : NSUnionRange(sentenceRanges[fromIdx], sentenceRanges[toIdx])

        if span.length > maxLength {
            // Focus on the hit sentence, and clip around match if even that sentence is very long.
            let hitSentence = sentenceRanges.isEmpty ? span : sentenceRanges[hitIdx]
            if hitSentence.length <= maxLength {
                span = hitSentence
                if hitIdx > 0, span.length + sentenceRanges[hitIdx - 1].length + 1 <= maxLength {
                    span = NSUnionRange(sentenceRanges[hitIdx - 1], span)
                } else if hitIdx + 1 < sentenceRanges.count, span.length + sentenceRanges[hitIdx + 1].length + 1 <= maxLength {
                    span = NSUnionRange(span, sentenceRanges[hitIdx + 1])
                }
            } else {
                let before = max(0, cleanMatch.location - 70)
                let after = min(displayNS.length, NSMaxRange(cleanMatch) + 120)
                span = NSRange(location: before, length: after - before)
            }
        }

        let rawSnippet = displayNS.substring(with: span).trimmingCharacters(in: .whitespaces)
        let leadEllipsis = (clippedLead || span.location > 0) ? "…" : ""
        let tailEllipsis = (clippedTail || NSMaxRange(span) < displayNS.length) ? "…" : ""
        let snippetText = leadEllipsis + rawSnippet + tailEllipsis

        var highlights: [NSRange] = []
        if cleanMatch.location >= span.location && NSMaxRange(cleanMatch) <= NSMaxRange(span) {
            let leadingTrim = displayNS.substring(with: NSRange(location: span.location, length: cleanMatch.location - span.location))
            let trimmedLeadCount = leadingTrim.utf16.count - leadingTrim.drop(while: { $0 == " " }).utf16.count
            let loc = leadEllipsis.utf16.count + (cleanMatch.location - span.location) - trimmedLeadCount
            let maxLen = (snippetText as NSString).length - loc
            if loc >= 0 && maxLen > 0 {
                highlights.append(NSRange(location: loc, length: min(cleanMatch.length, maxLen)))
            }
        }
        return Snippet(text: snippetText, highlightRanges: highlights)
    }

    private nonisolated static func sentences(in text: String) -> [NSRange] {
        let units = SentenceUnits.split(text)
        guard !units.isEmpty else { return [] }
        let ns = text as NSString
        let words = units.map { ns.substring(with: $0) }
        var result: [NSRange] = []
        var startIdx = 0
        for idx in units.indices {
            let boundary = SentenceUnits.boundary(after: idx, in: words)
            if boundary == .stop || idx == units.count - 1 {
                result.append(NSUnionRange(units[startIdx], units[idx]))
                startIdx = idx + 1
            }
        }
        return result
    }
}
