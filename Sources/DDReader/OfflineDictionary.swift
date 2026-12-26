import Foundation

/// What the offline dictionary knows about a word.
struct OfflineEntry: Equatable, Sendable {
    /// One changed form of the word. `kind` is ECDICT's letter for it.
    struct Form: Equatable, Sendable {
        let kind: Character
        let word: String
    }

    /// The word this one is a form of: "ran" is the past tense ("p") of "run".
    struct Base: Equatable, Sendable {
        let word: String
        let kinds: String
    }

    let word: String
    let sound: String
    /// One line for each part of speech or field: "n. 生产量", "[计] 吞吐量".
    var chinese: [String]
    let english: [String]
    let forms: [Form]
    /// The Chinese and English exams that list the word: zk, gk, cet4 …
    let exams: [String]
    /// 5 for the two thousand most used words down to 1, and 0 when nobody counted.
    let commonness: Int
    var bases: [Base] = []
    /// What was asked for, when that is a form of this word.
    var lookedUp: String?
}

/// ECDICT, an English–Chinese dictionary with 730,000 words and phrases (MIT licence), as
/// Scripts/build-dictionary.py writes it. The file is mapped, not read, and a word is found by
/// halving, so it is ready at once and costs next to no memory. Nothing here uses the network.
final class OfflineDictionary: Sendable {
    /// Nil when the app was built without the dictionary; lookups then go to macOS alone, as before.
    static let shared: OfflineDictionary? = fileURL().flatMap { OfflineDictionary(url: $0) }

    private let data: Data

    init(data: Data) { self.data = data }

    convenience init?(url: URL) {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped), !data.isEmpty else { return nil }
        self.init(data: data)
    }

    /// Inside the app bundle, or in the source tree when run with `swift run`.
    static func fileURL(bundle: Bundle = .main) -> URL? {
        if let url = bundle.url(forResource: "ecdict", withExtension: "tsv", subdirectory: "Dictionary") { return url }
        // Only debug builds know where their source is, as in HelpCenter.sourceTreeFile.
        #if DEBUG
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/Dictionary/ecdict.tsv")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
        #else
        return nil
        #endif
    }

    // MARK: Looking up

    func entry(for term: String) -> OfflineEntry? {
        for text in Self.spellings(term) {
            if let entry = find(text) { return entry }
        }
        guard let word = Self.spellings(term).last else { return nil }
        let parts = word.split(separator: " ").map(String.init)
        var guesses: [String] = []
        if parts.count == 1 {
            guesses = Self.stems(word)
        } else if parts.count <= 4, let first = parts.first, let last = parts.last {
            // "levels off" and "loss functions": one end of the phrase changes.
            guesses = plain(first).map { ([$0] + parts.dropFirst()).joined(separator: " ") }
                + plain(last).map { (parts.dropLast() + [$0]).joined(separator: " ") }
        }
        // "trade off", "loss-function" and "back-propagation" are written in several ways.
        if parts.count > 1 { guesses.append(parts.joined(separator: "-")) }
        if word.contains("-") {
            guesses.append(word.replacingOccurrences(of: "-", with: " "))
            guesses.append(word.replacingOccurrences(of: "-", with: ""))
        }
        for guess in guesses {
            guard var entry = find(guess) else { continue }
            if entry.lookedUp == nil { entry.lookedUp = word }
            return entry
        }
        return nil
    }

    /// The entry under exactly this spelling, or under the word it is a form of.
    private func find(_ text: String) -> OfflineEntry? {
        let (own, bases) = read(text)
        guard var entry = own else {
            // Several words can share a form; the most used one is the likeliest.
            let found = bases.compactMap { base in read(base.word).own.map { (base, $0) } }
            guard let best = found.max(by: { $0.1.commonness < $1.1.commonness }) else { return nil }
            var word = best.1
            word.bases = [best.0]
            word.lookedUp = text
            return word
        }
        if let base = Self.base(replacing: entry, among: bases), var better = read(base.word).own {
            better.bases = [base]
            better.lookedUp = text
            return better
        }
        entry.bases = bases
        explainForm(&entry)
        return entry
    }

    /// “saw” is a tool and the past tense of “see”, and the dictionary only names “see” at the end.
    /// Where that word is at least as common, it goes first, with what it means.
    private func explainForm(_ entry: inout OfflineEntry) {
        guard let index = entry.chinese.firstIndex(where: { $0.range(of: "^" + Self.note, options: .regularExpression) != nil }),
              let base = entry.bases.first(where: { entry.chinese[index].hasPrefix($0.word) }),
              let word = read(base.word).own, word.commonness >= entry.commonness,
              let line = word.chinese.first(where: { $0.hasPrefix("v") }) ?? word.chinese.first else { return }
        let meaning = line.replacingOccurrences(of: #"^[a-z]+\.\s*"#, with: "", options: .regularExpression)
        let note = entry.chinese.remove(at: index)
        entry.chinese.insert(note + "：" + OfflineAnswer.condensed(meaning, to: 6), at: 0)
    }

    private func read(_ text: String) -> (own: OfflineEntry?, bases: [OfflineEntry.Base]) {
        var entries: [OfflineEntry] = []
        var bases: [OfflineEntry.Base] = []
        for row in rows(for: text) {
            let fields = row.components(separatedBy: "\t")
            if fields.count == 2, fields[1].hasPrefix(">") {
                let link = fields[1].dropFirst().split(separator: ":", omittingEmptySubsequences: false)
                if let word = link.first, !word.isEmpty {
                    bases.append(.init(word: String(word), kinds: link.count > 1 ? String(link[1]) : ""))
                }
            } else if let entry = Self.entry(fields) {
                entries.append(entry)
            }
        }
        // Polish and polish are two words; POLISH in a heading is the ordinary one.
        let lower = text.lowercased()
        return (entries.first { $0.word == text } ?? entries.first { $0.word == lower } ?? entries.first, bases)
    }

    private static func entry(_ fields: [String]) -> OfflineEntry? {
        guard fields.count >= 3 else { return nil }
        func field(_ index: Int) -> String { fields.indices.contains(index) ? fields[index] : "" }
        func lines(_ index: Int) -> [String] {
            field(index).components(separatedBy: "\\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        let forms = field(4).split(separator: "/").compactMap { part -> OfflineEntry.Form? in
            let pair = part.split(separator: ":", maxSplits: 1)
            guard pair.count == 2, let kind = pair[0].first, pair[0].count == 1, OfflineAnswer.kinds.contains(kind) else { return nil }
            return .init(kind: kind, word: String(pair[1]))
        }
        let ranks = [Int(field(6)), Int(field(7))].compactMap { $0 }.filter { $0 > 0 }
        let commonness = switch ranks.min() {
        case nil: 0
        case let rank? where rank <= 2_000: 5
        case let rank? where rank <= 5_000: 4
        case let rank? where rank <= 10_000: 3
        case let rank? where rank <= 20_000: 2
        default: 1
        }
        return OfflineEntry(word: fields[0], sound: field(1), chinese: lines(2), english: lines(3),
                            forms: forms.filter { $0.word.lowercased() != fields[0].lowercased() },
                            exams: field(5).split(separator: " ").map(String.init), commonness: commonness)
    }

    /// "run的过去式", "模型( model的名词复数 )"
    private static let note = #"([A-Za-z][A-Za-z'-]*)\s*的?(?:名词|动词|形容词|副词)?(?:复数|过去|现在分词|第三人称|比较级|最高级)"# // kept: ECDICT's own words

    /// The word to show in place of a form that has nothing of its own to say. A word like
    /// "meeting" does, and stays.
    private static func base(replacing entry: OfflineEntry, among bases: [OfflineEntry.Base]) -> OfflineEntry.Base? {
        guard !bases.isEmpty else { return nil }
        let notes = entry.chinese.map { $0.range(of: note, options: .regularExpression) != nil }
        if !notes.contains(false), let line = entry.chinese.first,
           let named = bases.first(where: { line.contains($0.word) }) { return named }
        guard bases.count == 1 else { return nil }
        // Only seen in chemistry or medicine, or never counted as a word of its own.
        let bare = zip(entry.chinese, notes).allSatisfy { $0.hasPrefix("[") || $1 }
        return bare || entry.commonness == 0 ? bases[0] : nil
    }

    /// The plain word or words behind an inflected one, with the word itself left out.
    private func plain(_ word: String) -> [String] {
        let known = read(word).bases.map(\.word)
        return known.isEmpty ? Self.stems(word) : known
    }

    // MARK: Spelling

    /// How the selection may be written in the dictionary: as it is, and without the marks around it.
    static func spellings(_ term: String) -> [String] {
        guard term.utf16.count <= 256 else { return [] }
        let text = term.replacingOccurrences(of: "\u{AD}", with: "")
            .replacingOccurrences(of: #"(\p{L})[-\x{2010}\x{2011}][ \t]*\R\s*(\p{Ll})"#, with: "$1$2", options: .regularExpression)
            .replacingOccurrences(of: #"[\x{2018}\x{2019}]"#, with: "'", options: .regularExpression)
            .replacingOccurrences(of: #"[\x{2010}\x{2011}]"#, with: "-", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        // A full stop can belong to the word: etc., e.g.
        let first = text.replacingOccurrences(of: #"^[^\p{L}\p{N}]+|[^\p{L}\p{N}.]+$"#, with: "", options: .regularExpression)
        let second = first.replacingOccurrences(of: #"[^\p{L}\p{N}]+$"#, with: "", options: .regularExpression)
        return (first == second ? [first] : [first, second]).filter { $0.contains { $0.isASCII && $0.isLetter } }
    }

    /// Guesses at the word behind an ending the dictionary does not list, likeliest first.
    static func stems(_ word: String) -> [String] {
        let word = word.lowercased()
        var found: [String] = []
        func add(_ stem: some StringProtocol) {
            if stem.count >= 3, !found.contains(String(stem)) { found.append(String(stem)) }
        }
        func doubled(_ stem: Substring) -> Bool { stem.count > 3 && stem.last == stem.dropLast().last }
        for ending in ["'s", "s'"] where word.hasSuffix(ending) { add(word.dropLast(2)) }
        if word.hasSuffix("ies") || word.hasSuffix("ied") { add(word.dropLast(3) + "y") }
        if word.hasSuffix("es"), let last = word.dropLast(2).last, "sxzoh".contains(last) { add(word.dropLast(2)) }
        if word.hasSuffix("s"), !word.hasSuffix("ss"), !word.hasSuffix("'s") { add(word.dropLast()) }
        for ending in ["ed", "ing"] where word.hasSuffix(ending) {
            let stem = word.dropLast(ending.count)
            if doubled(stem) { add(stem.dropLast()) }
            add(stem)
            add(stem + "e")
        }
        return found
    }

    // MARK: The file

    /// Every line whose first column is `key`, whatever its capitals.
    func rows(for key: String) -> [String] {
        let key = Array(key.utf8).map(Self.lower)
        guard !key.isEmpty else { return [] }
        return data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> [String] in
            /// Before (-1), at (0) or after (1) the key, reading the line's first column.
            func compare(lineAt start: Int) -> Int {
                var at = start
                for wanted in key {
                    guard at < bytes.count, bytes[at] != 0x09, bytes[at] != 0x0A else { return -1 }
                    let byte = Self.lower(bytes[at])
                    if byte != wanted { return byte < wanted ? -1 : 1 }
                    at += 1
                }
                return at >= bytes.count || bytes[at] == 0x09 || bytes[at] == 0x0A ? 0 : 1
            }
            func end(ofLineAt start: Int) -> Int {
                var at = start
                while at < bytes.count, bytes[at] != 0x0A { at += 1 }
                return at
            }
            // Both ends always stand at the start of a line, or at the end of the file.
            var low = 0
            var high = bytes.count
            while low < high {
                var start = low + (high - low) / 2
                while start > low, bytes[start - 1] != 0x0A { start -= 1 }
                if compare(lineAt: start) < 0 { low = min(end(ofLineAt: start) + 1, high) } else { high = start }
            }
            var found: [String] = []
            while low < bytes.count, compare(lineAt: low) == 0 {
                let stop = end(ofLineAt: low)
                found.append(String(decoding: bytes[low..<stop], as: UTF8.self))
                low = stop + 1
            }
            return found
        }
    }

    private static func lower(_ byte: UInt8) -> UInt8 { (0x41...0x5A).contains(byte) ? byte + 0x20 : byte }
}

// MARK: - The entry as text

/// An entry of the offline dictionary, worded for the reader.
struct OfflineAnswer: Equatable, Sendable {
    static var source: String { tr("离线词典 ECDICT") }
    static let kinds: Set<Character> = ["p", "d", "i", "3", "s", "r", "t"]

    /// How it is said and what it means, for the top of the card: long lines keep their first senses.
    let short: String
    /// The same with every sense.
    let whole: String
    /// How common it is, its forms, and what it is a form of. May be empty.
    let more: String

    var text: String { more.isEmpty ? whole : whole + "\n\n" + more }

    /// Nil when the dictionary has nothing in a language this reader reads: Chinese for a Chinese
    /// reader, and for everyone else the English definition.
    init?(_ entry: OfflineEntry, target: String) {
        let code = ReadingLanguage.named(target).code
        let chinese = Self.isChinese(target)
        var lines = chinese ? entry.chinese : entry.english
        guard !lines.isEmpty else { return nil }
        if code == "zh-Hant" { lines = lines.map(Self.traditional) }
        if !chinese { lines = lines.map(Self.spelledOut) }
        // DefinitionLayout and Gloss read "word | sound |" as the headword.
        let head = entry.sound.isEmpty ? [] : ["\(entry.word) | \(entry.sound) |"]
        whole = (head + lines).joined(separator: "\n")
        short = (head + (chinese ? lines.map { Self.condensed($0) } : lines)).joined(separator: "\n")

        var more: [String] = []
        let exams = entry.exams.filter { chinese || ["toefl", "ielts", "gre"].contains($0) }.compactMap(Self.exam)
        if entry.commonness > 0 {
            more.append(([tr("常用度 \(Self.stars(entry.commonness))")] + exams).joined(separator: " · "))
        } else if !exams.isEmpty {
            more.append(exams.joined(separator: " · "))
        }
        if !entry.forms.isEmpty {
            let forms = entry.forms.map { Self.name($0.kind) + " " + $0.word }.joined(separator: tr("，"))
            more.append(tr("词形：\(forms)"))
        }
        for base in entry.bases where !base.kinds.isEmpty {
            let kinds = base.kinds.map(Self.name).joined(separator: tr("、"))
            if let form = entry.lookedUp {
                more.append(tr("\(form) 是 \(base.word) 的\(kinds)"))
            } else {
                more.append(tr("也是 \(base.word) 的\(kinds)"))
            }
        }
        self.more = more.joined(separator: "\n")
    }

    /// The first senses of a line, as many as `length` characters hold, and at least one.
    static func condensed(_ line: String, to length: Int = 20) -> String {
        guard line.count > length else { return line }
        var kept = ""
        for sense in line.components(separatedBy: ", ") {
            let next = kept.isEmpty ? sense : kept + ", " + sense
            if !kept.isEmpty, next.count > length { break }
            kept = next
        }
        return kept
    }

    static func isChinese(_ target: String) -> Bool { ReadingLanguage.named(target).code.hasPrefix("zh") }

    /// The English side marks parts of speech with one letter of its own: "s. forsaken by its owner", "r fast".
    static func spelledOut(_ line: String) -> String {
        let marks = [("n", "n."), ("v", "v."), ("[as]", "adj."), ("r", "adv.")]
        for (letter, name) in marks {
            // "v. t." is already the longer way to write it.
            guard let mark = line.range(of: "^\(letter)\\.?\\s+(?![ti]\\.)", options: .regularExpression) else { continue }
            return name + " " + line[mark.upperBound...]
        }
        return line
    }

    /// ECDICT is written in Simplified Chinese.
    static func traditional(_ text: String) -> String {
        text.applyingTransform(StringTransform("Hans-Hant"), reverse: false) ?? text
    }

    /// "★★★★☆ 很常用": the stars to compare, the words for whoever sees them for the first time.
    static func stars(_ commonness: Int) -> String {
        let count = min(max(commonness, 0), 5)
        let word = switch count {
        case 5: tr("最常用")
        case 4: tr("很常用")
        case 3: tr("较常用")
        case 2: tr("不太常用")
        default: tr("少见")
        }
        return String(repeating: "★", count: count) + String(repeating: "☆", count: 5 - count) + " " + word
    }

    static func name(_ kind: Character) -> String {
        switch kind {
        case "p": tr("过去式")
        case "d": tr("过去分词")
        case "i": tr("现在分词")
        case "3": tr("第三人称单数")
        case "s": tr("复数")
        case "r": tr("比较级")
        case "t": tr("最高级")
        default: ""
        }
    }

    static func exam(_ code: String) -> String? {
        switch code {
        case "zk": tr("中考")
        case "gk": tr("高考")
        case "cet4": tr("四级")
        case "cet6": tr("六级")
        case "ky": tr("考研")
        case "toefl": tr("托福")
        case "ielts": tr("雅思")
        case "gre": "GRE"
        default: nil
        }
    }
}
