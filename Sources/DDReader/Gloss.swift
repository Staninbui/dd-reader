import Foundation

/// The first line or two of a dictionary entry, for the card that opens next to a word.
/// Display only: the whole entry stays one press away.
@MainActor
enum Gloss {
    struct Short: Equatable {
        /// ˈpēp(ə)l, or empty when the entry has none.
        var sound = ""
        /// At most two, each one a part of speech and what the word means.
        var lines: [String] = []
    }

    private static let longest = 160
    private static let leadingMarks = #"^(?:\d{1,2}[.)]?\s+|[①-⑳]\s*|〘[^〙]{1,20}〙\s*|｟[^｠]{1,20}｠\s*|\[[^\]]{1,80}\]\s*|\([^)]{1,80}\)\s+)+"#
    private static let partsOfSpeech = DefinitionLayout.partsOfSpeech.sorted { $0.count > $1.count }
        .map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")

    /// Bilingual dictionaries letter their blocks: “… wǎngluò B. transitive verb ① …”.
    private static let letteredBlock = #"[A-H]\.\s*(?:(?:in)?transitive\s+|reflexive\s+)?(\#(partsOfSpeech))(?=[\s(\[（〔①])"#
    /// “n.”, “vt.” and 名詞, as other dictionaries write a part of speech, at the start of a line.
    /// ECDICT writes “a. 渐升的” for an adjective; before other letters “a.” can be a numbered sense.
    private static let shortParts = #"^(?:(?:(?:n|v|vt|vi|adj|a(?=\.\s+[\p{Han}(（\[<])|adv|ad|prep|conj|pron|int|interj|aux|art|num|abbr|det|pl|pref|suff|vbl)\.(?:\s*[,/&]\s*)?)+(?=\s)|(?:自|他|助)?動詞|代?名詞|形容詞|副詞|前置詞|接続詞|間投詞|冠詞|(?:名|动|形|副|代|数|量|介|连|助|叹)(?=\s))"#
    /// The next of those further along the line: “… 修飾] v. 1 聯播”.
    private static let laterPart = #"(?<=[\]］〕。])\s+(?=(?:n|v|vt|vi|adj|adv)\.\s+[(（\d])"#
    /// “图书馆 túshūguǎn 名 …”: the word is already at the top of the card.
    private static let chineseHead = #"(?m)^\p{Han}{1,8}\s+(?:[^\s\p{Han}]*[\#(tones)][^\s\p{Han}]*\s+){1,4}(?=(?:名|动|形|副|代|数|量|介|连|助|叹)\s)"#
    /// A pronunciation, with at most a few letters of inflection before it: “| 英 ˈnet | ” or “複〜s | -s | ”.
    private static let bars = #"^[^|\n]{0,20}\|[^|\n]{1,80}\|\s*"#
    /// “ 2 ” before a meaning in Chinese or Japanese.
    private static let wideNumbers = #"(?:^\s*[CU]\s?|^|\s)\d{1,2}\s+(?=[(（\[［〔〘｟]|[CU](?=[\s,(（\p{Han}\p{Hiragana}\p{Katakana}])|[\p{Han}\p{Hiragana}\p{Katakana}])"#
    /// 大辞林 on a loan word: “スループット 4【throughput】 入力から …”, an accent and the spelling after the word.
    private static let loanHead = #"^([\p{Katakana}ー・]{2,})\s*\d{0,2}\s*(?:【[^】]*】|[A-Za-z][A-Za-z '-]*)\s*(?=\S)"#
    /// “ずしょ づ―【図書】”: an old spelling and the characters, both known already.
    private static let kanaHead = #"^\p{Hiragana}+[ 　]+[\p{Hiragana}―‐・]*\s*【[^】]*】\s*"#
    /// “〈子項目〉図書頭…” and “〈親項目〉フレーム” point to other entries.
    private static let otherEntries = #"\s*〈[子親]項目〉.*$"#
    /// “more ～; most ～/” and “は比較なし” say how an adverb is compared, not what it means.
    private static let comparison = #"^(?:(?:more|most)\s*[～~〜]\s*[;,/；，]?\s*|[\s,，、\d]*は(?:また)?比較なし\s*[)）]?\s*)+"#
    private static let tones = "āáǎàēéěèīíǐìōóǒòūúǔùǖǘǚǜ"

    static func short(_ entry: String) -> Short {
        let definition = entry.replacingOccurrences(of: letteredBlock, with: "\n$1", options: .regularExpression)
            .replacingOccurrences(of: laterPart, with: "\n", options: .regularExpression)
            .replacingOccurrences(of: chineseHead, with: "", options: .regularExpression)
        var short = Short(sound: sound(in: definition))
        // `DictionaryText.present` puts the Chinese it found on top, with an empty line under it.
        let parts = definition.components(separatedBy: "\n\n")
        if parts.count > 1, !parts[0].contains("|"), !parts[0].isEmpty {
            let rest = parts.dropFirst().joined(separator: "\n\n")
            let part = senses(rest).first?.part ?? ""
            short.lines = [line(part, parts[0])]
            return short
        }
        let all = senses(definition)
        if let first = all.first {
            // Another part of speech says more than a second sense of the same one.
            let second = all.dropFirst().first { $0.part != first.part } ?? all.dropFirst().first
            short.lines = [line(first.part, first.text)]
            if let second { short.lines.append(line(second.part, second.text)) }
        } else {
            let flat = definition.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            short.lines = flat.isEmpty ? [] : [clipped(flat)]
        }
        return short
    }

    /// Whether an entry already explains the word in the reader's language. Without that, a
    /// translation says it sooner than a definition in another language.
    nonisolated static func explains(_ definition: String, in target: String) -> Bool {
        let scalars = definition.unicodeScalars
        let kana = scalars.contains(where: LanguageDetector.isKana)
        switch ReadingLanguage.named(target).code {
        case "zh-Hans", "zh-Hant": return !kana && scalars.contains { $0.properties.isIdeographic }
        case "ja": return kana
        case "ko": return scalars.contains(where: LanguageDetector.isHangul)
        default:
            // An English entry with its Chinese or Japanese in between still counts as English to the detector.
            let start = String(definition.prefix(300))
            guard !start.unicodeScalars.contains(where: {
                $0.properties.isIdeographic || LanguageDetector.isKana($0) || LanguageDetector.isHangul($0)
            }) else { return false }
            return LanguageDetector.detect(start) == ReadingLanguage.named(target).code
        }
    }

    private static func line(_ part: String, _ text: String) -> String {
        let flat = clipped(text.split(whereSeparator: \.isWhitespace).joined(separator: " "))
        return part.isEmpty ? flat : part + "  " + flat
    }

    private static func clipped(_ text: String) -> String {
        text.count > longest ? text.prefix(longest).trimmingCharacters(in: .whitespaces) + "…" : text
    }

    /// Between the two bars after the headword. An entry with both accents gives the American one,
    /// the voice the panel picks first.
    private static func sound(in definition: String) -> String {
        let head = String(definition.prefix(400))
        guard let bars = head.range(of: #"\|\s*[^|\n]{1,80}?\s*\|"#, options: .regularExpression) else { return "" }
        var value = head[bars].trimmingCharacters(in: CharacterSet(charactersIn: "| "))
        if let american = value.range(of: "AmE ") {
            value = String(value[american.upperBound...].prefix { !",;".contains($0) })
        }
        value = value.trimmingCharacters(in: .whitespaces)
        return value.count > 32 ? "" : value
    }

    private static func senses(_ text: String) -> [(part: String, text: String)] {
        var part = ""
        var found: [(part: String, text: String)] = []
        var afterPart = false
        for item in DefinitionLayout.lines(text) {
            defer { afterPart = item.kind == .partOfSpeech }
            switch item.kind {
            case .headword: continue
            case .partOfSpeech: part = item.text
            case .section: return found
            case .bullet: continue
            case .sense, .plain:
                var rest = item.text
                var named = afterPart
                // "noun the amount of material …" and "water noun liquid."
                if item.kind == .plain, let hit = rest.range(of: #"^(?:\S+\s+){0,3}?(?:\#(partsOfSpeech))(?:\s+|(?=①))"#, options: .regularExpression) {
                    let head = rest[hit].trimmingCharacters(in: .whitespaces)
                    if let name = head.range(of: "(?:\(partsOfSpeech))$", options: .regularExpression) { part = String(head[name]) }
                    rest = String(rest[hit.upperBound...])
                    named = true
                } else if item.kind == .plain {
                    // “| 英 ˈnet | n. (plural nets) 1 網 …” and “名詞複〜s | -s | 1 ネットワーク …”
                    if rest.hasPrefix("|") { rest = without(bars, in: rest) }
                    rest = rest.replacingOccurrences(of: loanHead, with: "$1 ", options: .regularExpression)
                    rest = without(kanaHead, in: rest)
                    // “[计] 吞吐量” in ECDICT names a field and says nothing about the part of speech above it.
                    if rest.range(of: #"^\[\p{Han}{1,3}\]"#, options: .regularExpression) != nil { part = "" }
                    if let hit = rest.range(of: shortParts, options: .regularExpression) {
                        part = rest[hit].trimmingCharacters(in: .whitespaces)
                        rest = without(bars, in: rest[hit.upperBound...].trimmingCharacters(in: .whitespaces))
                        named = true
                    }
                }
                // ひと【人】 ①人間。② 世間の人。 What stands before the first number is the headword,
                // or after a part of speech a meaning of its own.
                let marked = rest.unicodeScalars.contains(where: { $0.properties.isIdeographic })
                    ? rest.replacingOccurrences(of: wideNumbers, with: "①", options: .regularExpression) : rest
                let pieces = marked.components(separatedBy: CharacterSet(charactersIn: "①②③④⑤⑥⑦⑧⑨⑩⑪⑫"))
                let headed = pieces.count > 1 && !(named && saysSomething(pieces[0]))
                for piece in headed ? Array(pieces.dropFirst()) : pieces {
                    let words = Self.meaning(of: piece)
                    if !words.isEmpty { found.append((part: part, text: words)) }
                }
            }
        }
        return found
    }

    private static func without(_ pattern: String, in text: String) -> String {
        text.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
    }

    /// More than “(plural networks)”.
    private static func saysSomething(_ text: String) -> Bool {
        without(#"\([^)]*\)|（[^）]*）|\[[^\]]*\]"#, in: text).contains { $0.isLetter }
    }

    /// Without its number, its labels and its examples.
    private static func meaning(of sense: String) -> String {
        var text = sense.trimmingCharacters(in: .whitespacesAndNewlines)
        if let marks = text.range(of: leadingMarks, options: .regularExpression), marks.upperBound < text.endIndex {
            text = String(text[marks.upperBound...])
        }
        if let example = text.range(of: #": |[▸▶►‣]"#, options: .regularExpression) { text = String(text[..<example.lowerBound]) }
        text = without(otherEntries, in: without(comparison, in: text))
        if text.unicodeScalars.contains(where: { $0.properties.isIdeographic }) {
            // [可數名詞，可以用a/an/one修飾 …], a countable C, and the pinyin after the Chinese.
            text = without(#"\s*[\[［〔][^\]］〕]*(?:名詞|名词|動詞|动词)[^\]］〕]*(?:[\]］〕]|$)"#, in: text)
            text = without(#"^\s*[CU](?:\s*[,/]\s*[CU])?\s*(?=[(（\[〔\p{Han}\p{Hiragana}\p{Katakana}])"#, in: text)
            text = without(#"(?<=[\p{Han}…)）])\s+[^\s\p{Han}]*[\#(tones)][^\s\p{Han}]*(?:\s+[^\s\p{Han}]*[\#(tones)][^\s\p{Han}]*)*"#, in: text)
        }
        return text.trimmingCharacters(in: CharacterSet(charactersIn: " .;:"))
    }
}
