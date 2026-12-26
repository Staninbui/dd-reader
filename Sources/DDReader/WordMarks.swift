import Foundation

/// The spellings on a page that count as one word: “network” and “networks”, “run” and “ran”.
///
/// A looked-up word is kept once, under its headword. From there ECDICT lists its forms: the plural,
/// the tenses, the comparison. A word kept as a plural leads to its singular too. A form that also
/// has a meaning of its own (“meeting” beside “meet”) still counts, since it is the same word in
/// another tense. Only for words that ECDICT does not have, or lists without any form, are the
/// regular endings added here.
struct WordForms: Sendable {
    let dictionary: OfflineDictionary?
    private var known: [String: Set<String>] = [:]

    init(dictionary: OfflineDictionary?) { self.dictionary = dictionary }

    /// `word` is in small letters. It is always among the answers.
    mutating func all(of word: String) -> Set<String> {
        if let forms = known[word] { return forms }
        let forms = find(word)
        known[word] = forms
        return forms
    }

    private func find(_ word: String) -> Set<String> {
        guard word.count >= 3, word.allSatisfy({ $0.isASCII && $0.isLetter }) else { return [word] }
        var forms: Set<String> = [word]
        if let entry = dictionary?.entry(for: word) {
            forms.formUnion(Self.listed(in: entry))
            // “analyses” has an entry beside “analysis”, and is still only its plural.
            for base in entry.bases where base.kinds.contains("s") {
                if let singular = dictionary?.entry(for: base.word) { forms.formUnion(Self.listed(in: singular)) }
            }
        }
        guard forms.count == 1 else { return forms }
        for guess in Self.regular(word) {
            // “less” has no “lessing”: that is a name with an entry of its own.
            if let other = dictionary?.entry(for: guess), other.word.lowercased() != word { continue }
            forms.insert(guess)
        }
        return forms
    }

    /// The headword and the forms the dictionary gives for it.
    private static func listed(in entry: OfflineEntry) -> Set<String> {
        let head = entry.word.lowercased()
        // Of one word only: “trainset” must not lead to an entry of two words.
        guard head.allSatisfy({ $0.isLetter }) else { return [] }
        var forms: Set<String> = [head]
        for form in entry.forms {
            let text = form.word.lowercased()
            guard text.allSatisfy({ $0.isLetter }) else { continue }
            forms.insert(text)
            // “embeddings” and “settings” go with “embed” and “set”.
            if form.kind == "i" { forms.insert(text + "s") }
            // ECDICT has “modelled” and “modelling”; American books write “modeling”.
            for ending in ["led", "ling"] where head.hasSuffix("l") && !head.hasSuffix("ll") && text == head + ending {
                forms.insert(head + String(ending.dropFirst()))
            }
        }
        return forms
    }

    /// The regular plural and tenses of a word that no dictionary lists forms for.
    static func regular(_ word: String) -> [String] {
        guard let last = word.last else { return [] }
        let hisses = ["s", "x", "z", "ch", "sh"].contains { word.hasSuffix($0) }
        // “query” but not “array”
        let turnsToI = last == "y" && !"aeiou".contains(word.dropLast().last ?? "a")
        let stem = turnsToI ? String(word.dropLast()) + "i" : word
        var forms = [turnsToI || hisses ? stem + "es" : word + "s"]
        // “batches”, but “epochs”: nothing in the spelling tells them apart.
        if word.hasSuffix("ch") { forms.append(word + "s") }
        // “embedding” and “embedded” are forms already.
        guard !word.hasSuffix("ing"), !word.hasSuffix("ed") else { return forms }
        if last == "e" {
            forms.append(word + "d")
            forms.append((word.hasSuffix("ee") ? word : String(word.dropLast())) + "ing")
        } else {
            forms.append(stem + "ed")
            forms.append(word + "ing")
        }
        return forms
    }
}

/// Finds looked-up words and the terms of a book's glossary in the text of a page. All the spellings
/// are worked out beforehand, so a page is read once, word by word, whatever the number of words kept.
struct WordMatcher: Sendable {
    enum Kind: Int, Sendable { case term, seen }

    struct Item: Hashable, Sendable {
        let words: String
        let kind: Kind
    }

    struct Match: Equatable, Sendable {
        let range: NSRange
        /// Which of `items` it is.
        let item: Int
        /// It runs over the end of a line.
        let isBroken: Bool
    }

    private struct Part: Sendable {
        let forms: Set<String>
        /// Set for a term in capitals: “IT” is not “it”.
        let capitals: String?

        func takes(_ word: String) -> Bool {
            if let capitals { return word == capitals || word == capitals + "s" }
            return forms.contains(word.lowercased())
        }
    }

    private struct Pattern: Sendable {
        let item: Int
        let parts: [Part]
    }

    private struct Word {
        let range: NSRange
        let text: String
    }

    let items: [Item]
    private var patterns: [Pattern] = []
    /// From every spelling of a first word to the patterns that start with it, the longest first.
    private var starts: [String: [Int]] = [:]
    /// Written without spaces, or with signs such as those of “C++”: looked for as they are.
    private var literals: [(text: String, item: Int)] = []

    init(items: [Item], forms: inout WordForms) {
        self.items = items
        for (index, item) in items.enumerated() {
            let words = Self.words(in: item.words)
            guard Self.isPlain(item.words, words) else {
                // One character of Chinese or Japanese stands in too many other words.
                if item.words.count > 1 || item.kind == .term { literals.append((item.words, index)) }
                continue
            }
            if item.kind == .seen, words.count == 1 {
                let word = words[0].text.lowercased()
                if word.count < 2 || Self.common.contains(word) { continue }
            }
            var parts: [Part] = []
            for (place, word) in words.enumerated() {
                let text = word.text, lower = text.lowercased()
                let isCapital = item.kind == .term && text == text.uppercased() && text != lower
                // The ends of a phrase change (“levels off”, “loss functions”), what is between them does not.
                let changes = place == 0 || place == words.count - 1
                let spellings: Set<String> = changes ? forms.all(of: lower) : [lower]
                parts.append(Part(forms: spellings, capitals: isCapital ? text : nil))
            }
            patterns.append(Pattern(item: index, parts: parts))
        }
        for (index, pattern) in patterns.enumerated() {
            guard let first = pattern.parts.first else { continue }
            var spellings = first.forms
            if let capitals = first.capitals { spellings = [capitals.lowercased(), capitals.lowercased() + "s"] }
            for spelling in spellings { starts[spelling, default: []].append(index) }
        }
        let made = patterns
        func isBefore(_ a: Int, _ b: Int) -> Bool {
            let (one, other) = (made[a], made[b])
            if one.parts.count != other.parts.count { return one.parts.count > other.parts.count }
            let (first, second) = (items[one.item].kind.rawValue, items[other.item].kind.rawValue)
            return first != second ? first < second : a < b
        }
        for spelling in Array(starts.keys) { starts[spelling]?.sort(by: isBefore) }
        literals.sort { $0.text.count != $1.text.count ? $0.text.count > $1.text.count : $0.item < $1.item }
    }

    /// Words looked up by accident, or once at the very start. On every line of a page they would
    /// say nothing.
    static let common: Set<String> = Set("""
        a an the and or but nor so yet if then than as of in on at to by for from with into onto upon over under off out up down \
        about after before between through during without within against among i you he she it we they me him her us them my your \
        his its our their mine yours hers ours theirs this that these those who whom whose which what when where why how there here \
        is am are was were be been being do does did done doing have has had having can could will would shall should may might must \
        not no yes all any some each every both few more most other such only own same too very just also
        """.split(separator: " ").map(String.init))

    // MARK: Reading a text

    // Letters and digits, but nothing from Chinese or Japanese, which can touch an English word.
    private static let word = try! NSRegularExpression(
        pattern: #"(?:(?![\x{2E80}-\x{30FF}\x{3400}-\x{9FFF}\x{F900}-\x{FAFF}])[\p{L}\p{M}\p{N}])+"#)

    private static func words(in text: String) -> [Word] {
        let source = text as NSString
        return word.matches(in: text, range: NSRange(location: 0, length: source.length))
            .map { Word(range: $0.range, text: source.substring(with: $0.range)) }
    }

    private static let joiners: Set<unichar> = [0x20, 0x09, 0x0A, 0x0D, 0xA0, 0x2D, 0x2010, 0x2011, 0xAD, 0x27, 0x2019]
    private static let hyphens: Set<unichar> = [0x2D, 0x2010, 0x2011, 0xAD]

    /// Only words, with spaces, hyphens or apostrophes between them.
    private static func isPlain(_ text: String, _ words: [Word]) -> Bool {
        guard let first = words.first, let last = words.last else { return false }
        let source = text as NSString
        guard first.range.location == 0, NSMaxRange(last.range) == source.length else { return false }
        return zip(words, words.dropFirst()).allSatisfy { isJoined($0, $1, source) }
    }

    private static func isJoined(_ one: Word, _ next: Word, _ source: NSString) -> Bool {
        let start = NSMaxRange(one.range), length = next.range.location - start
        // A gap longer than a hyphen, a line break and some spaces is no phrase any more.
        guard length > 0, length <= 6 else { return false }
        return (start..<start + length).allSatisfy { joiners.contains(source.character(at: $0)) }
    }

    /// “net-” at the end of a line and “work” on the next one, put together.
    private static func whole(_ one: Word, _ next: Word, _ source: NSString) -> String? {
        let start = NSMaxRange(one.range)
        guard start < source.length, hyphens.contains(source.character(at: start)), isJoined(one, next, source),
              next.text.first?.isLowercase == true else { return nil }
        let gap = (start + 1..<next.range.location).map { source.character(at: $0) }
        let isSoft = source.character(at: start) == 0xAD && gap.isEmpty
        let isLineEnd = gap.contains { $0 == 0x0A || $0 == 0x0D } && !gap.contains { hyphens.contains($0) || $0 == 0x27 || $0 == 0x2019 }
        return isSoft || isLineEnd ? one.text + next.text : nil
    }

    /// The first word after the pattern when it stands at `index`.
    private func end(of pattern: Pattern, at index: Int, in words: [Word], _ source: NSString) -> Int? {
        var at = index
        for (place, part) in pattern.parts.enumerated() {
            guard at < words.count else { return nil }
            if place > 0, !Self.isJoined(words[at - 1], words[at], source) { return nil }
            if at + 1 < words.count, let whole = Self.whole(words[at], words[at + 1], source), part.takes(whole) {
                at += 2
            } else if part.takes(words[at].text) {
                at += 1
            } else {
                return nil
            }
        }
        return at
    }

    /// Where the words stand, in order. Of two that overlap the longer one counts.
    func matches(in text: String, limit: Int = 600) -> [Match] {
        let source = text as NSString
        let words = Self.words(in: text)
        var found: [Match] = []
        func add(_ range: NSRange, _ item: Int) {
            let isBroken = (range.location..<NSMaxRange(range)).contains { source.character(at: $0) == 0x0A || source.character(at: $0) == 0x0D }
            found.append(Match(range: range, item: item, isBroken: isBroken))
        }
        var index = 0
        while index < words.count, found.count < limit {
            var candidates = starts[words[index].text.lowercased()] ?? []
            if index + 1 < words.count, let whole = Self.whole(words[index], words[index + 1], source) {
                candidates = (starts[whole.lowercased()] ?? []) + candidates
            }
            var next = index + 1
            for candidate in candidates {
                guard let after = end(of: patterns[candidate], at: index, in: words, source) else { continue }
                let start = words[index].range.location
                add(NSRange(location: start, length: NSMaxRange(words[after - 1].range) - start), patterns[candidate].item)
                next = after
                break
            }
            index = next
        }
        for literal in literals {
            var from = 0
            while from < source.length, found.count < limit {
                let range = source.range(of: literal.text, options: .caseInsensitive,
                                         range: NSRange(location: from, length: source.length - from))
                guard range.location != NSNotFound, range.length > 0 else { break }
                from = NSMaxRange(range)
                guard Self.standsAlone(range, in: source),
                      !found.contains(where: { NSIntersectionRange($0.range, range).length > 0 }) else { continue }
                add(range, literal.item)
            }
        }
        return found.sorted { $0.range.location < $1.range.location }
    }

    /// “C++” in “C++11” is another thing. Between Chinese or Japanese characters there is no such edge.
    private static func standsAlone(_ range: NSRange, in source: NSString) -> Bool {
        func isLetter(_ index: Int) -> Bool {
            guard index >= 0, index < source.length, let scalar = Unicode.Scalar(source.character(at: index)) else { return false }
            return scalar.isASCII && (scalar.properties.isAlphabetic || scalar.properties.numericType != nil)
        }
        let last = NSMaxRange(range) - 1
        if isLetter(range.location), isLetter(range.location - 1) { return false }
        return !isLetter(last + 1) || !(isLetter(last) || source.character(at: last) < 0x80)
    }
}
