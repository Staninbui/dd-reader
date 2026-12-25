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
    private static let leadingMarks = #"^(?:\d{1,2}[.)]?\s+|[①-⑳]\s*|\[[^\]]{1,80}\]\s*|\([^)]{1,80}\)\s+)+"#
    private static let partsOfSpeech = DefinitionLayout.partsOfSpeech.sorted { $0.count > $1.count }
        .map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")

    static func short(_ definition: String) -> Short {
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
        default: return LanguageDetector.detect(String(definition.prefix(300))) == ReadingLanguage.named(target).code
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
        for item in DefinitionLayout.lines(text) {
            switch item.kind {
            case .headword: continue
            case .partOfSpeech: part = item.text
            case .section: return found
            case .bullet: continue
            case .sense, .plain:
                var rest = item.text
                // "noun the amount of material …" and "water noun liquid."
                if item.kind == .plain, let hit = rest.range(of: #"^(?:\S+\s+){0,3}?(?:\#(partsOfSpeech))\s+"#, options: .regularExpression) {
                    let head = rest[hit].trimmingCharacters(in: .whitespaces)
                    if let name = head.range(of: "(?:\(partsOfSpeech))$", options: .regularExpression) { part = String(head[name]) }
                    rest = String(rest[hit.upperBound...])
                }
                // ひと【人】 ①人間。② 世間の人。
                let pieces = rest.components(separatedBy: CharacterSet(charactersIn: "①②③④⑤⑥⑦⑧⑨⑩⑪⑫"))
                for piece in pieces.count > 1 ? Array(pieces.dropFirst()) : pieces {
                    let words = Self.meaning(of: piece)
                    if !words.isEmpty { found.append((part: part, text: words)) }
                }
            }
        }
        return found
    }

    /// Without its number, its labels and its examples.
    private static func meaning(of sense: String) -> String {
        var text = sense.trimmingCharacters(in: .whitespacesAndNewlines)
        if let marks = text.range(of: leadingMarks, options: .regularExpression), marks.upperBound < text.endIndex {
            text = String(text[marks.upperBound...])
        }
        if let example = text.range(of: ": ") { text = String(text[..<example.lowerBound]) }
        return text.trimmingCharacters(in: CharacterSet(charactersIn: " .;:"))
    }
}
