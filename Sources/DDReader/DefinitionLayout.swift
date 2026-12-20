import AppKit

/// Breaks the single paragraph the macOS dictionary returns into lines a reader can scan:
/// the headword and pronunciation, each part of speech, numbered senses, • sub-senses, and the
/// PHRASES / DERIVATIVES / ORIGIN blocks. Display only: the stored definition is unchanged.
@MainActor
enum DefinitionLayout {
    enum Kind: Equatable { case headword, partOfSpeech, sense, bullet, section, plain }
    struct Line: Equatable {
        let kind: Kind
        let text: String
    }

    static let partsOfSpeech = [
        "noun", "plural noun", "verb", "phrasal verb", "modal verb", "auxiliary verb", "adjective",
        "adverb", "pronoun", "preposition", "conjunction", "exclamation", "determiner",
        "abbreviation", "prefix", "suffix", "combining form", "contraction", "symbol"
    ]
    static let sections = ["PHRASAL VERBS", "PHRASES", "DERIVATIVES", "ORIGIN", "USAGE", "NOTE"]

    private static let pos = partsOfSpeech.sorted { $0.count > $1.count }
        .map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
    private static let section = sections.joined(separator: "|")

    /// (pattern, template), applied in order. Each one only inserts line breaks.
    private static let rules: [(NSRegularExpression, String)] = [
        // "people peo·ple | ˈpēp(ə)l | noun …": the headword and pronunciation get their own line.
        (#"(?m)^([^\n|]{1,80}?\|[^|\n]{1,80}\|)[ \t]*(?=\S)"#, "$1\n"),
        // A section heading starts a block.
        (#"[ \t]+(\#(section))(?=[ \t:])"#, "\n$1"),
        // A part of speech after the end of a sense starts a block: "… Virginia. verb [with object]".
        (#"(?<=[.!?)\]])[ \t]+(\#(pos))(?=[ \t]+[\[(\d])"#, "\n$1"),
        // A part of speech at a line start stands alone above its first sense.
        (#"(?m)^(\#(pos))[ \t]+(?=[\[(\d])"#, "$1\n"),
        // Numbered senses: "… people. 2 [treated as …" and "… Canada. 3 (one's people) …".
        (#"([.;!?)\]])[ \t]+(\d{1,2})[ \t]+(?=[\[(\p{Ll}])"#, "$1\n$2 "),
        // Sub-senses.
        (#"(?m)(?<=\S)[ \t]*•[ \t]*"#, "\n• "),
        (#"\n{3,}"#, "\n\n")
    ].map { (try! NSRegularExpression(pattern: $0.0), $0.1) }

    static func formatted(_ text: String) -> String {
        var value = text
        for (rule, template) in rules {
            value = rule.stringByReplacingMatches(in: value, range: NSRange(value.startIndex..., in: value),
                                                  withTemplate: template)
        }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func lines(_ text: String) -> [Line] {
        formatted(text).components(separatedBy: "\n").map { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            let kind: Kind
            if line.filter({ $0 == "|" }).count == 2, line.hasSuffix("|") {
                kind = .headword
            } else if partsOfSpeech.contains(line) {
                kind = .partOfSpeech
            } else if sections.contains(where: { line.hasPrefix($0 + " ") || line == $0 }) {
                kind = .section
            } else if line.hasPrefix("• ") {
                kind = .bullet
            } else if line.range(of: #"^\d{1,2} "#, options: .regularExpression) != nil {
                kind = .sense
            } else {
                kind = .plain
            }
            return Line(kind: kind, text: line)
        }
    }

    /// The formatted definition, styled for the lookup panel.
    static func attributed(_ text: String, size: CGFloat = 13) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let body = NSFont.systemFont(ofSize: size)
        let strong = NSFont.systemFont(ofSize: size, weight: .semibold)
        let all = lines(text)
        for (index, line) in all.enumerated() {
            let style = NSMutableParagraphStyle()
            style.paragraphSpacing = 2
            var attributes: [NSAttributedString.Key: Any] = [.font: body, .foregroundColor: NSColor.labelColor]
            switch line.kind {
            case .headword:
                attributes[.font] = NSFont.systemFont(ofSize: size + 1, weight: .semibold)
                style.paragraphSpacing = 4
            case .partOfSpeech:
                attributes[.font] = NSFont.systemFont(ofSize: size - 1, weight: .semibold)
                attributes[.foregroundColor] = Theme.textSecondary
                style.paragraphSpacingBefore = index == 0 ? 0 : 6
            case .section:
                attributes[.foregroundColor] = Theme.textSecondary
                style.paragraphSpacingBefore = 8
            case .sense:
                style.headIndent = 14
            case .bullet:
                style.firstLineHeadIndent = 14
                style.headIndent = 24
            case .plain:
                break
            }
            attributes[.paragraphStyle] = style
            let piece = NSMutableAttributedString(string: line.text + (index == all.count - 1 ? "" : "\n"),
                                                  attributes: attributes)
            // The sense number and the section heading read as labels.
            if line.kind == .sense, let space = line.text.firstIndex(of: " ") {
                piece.addAttribute(.font, value: strong, range: NSRange(line.text.startIndex..<space, in: line.text))
            } else if line.kind == .section,
                      let name = sections.first(where: { line.text.hasPrefix($0) }) {
                piece.addAttribute(.font, value: NSFont.systemFont(ofSize: size - 1, weight: .semibold),
                                   range: NSRange(location: 0, length: (name as NSString).length))
            }
            result.append(piece)
        }
        return result
    }
}

extension NSScrollView {
    /// The height the text view's text takes when wrapped at the scroll view's current width,
    /// or nil while the scroll view has no width yet.
    @MainActor func wrappedTextHeight() -> CGFloat? {
        guard let text = documentView as? NSTextView, let layout = text.layoutManager,
              let container = text.textContainer else { return nil }
        let width = contentSize.width
        guard width > 20 else { return nil }
        if abs(container.size.width - width) > 0.5 {
            container.size = NSSize(width: width, height: .greatestFiniteMagnitude)
        }
        layout.ensureLayout(for: container)
        return ceil(layout.usedRect(for: container).height + text.textContainerInset.height * 2)
    }

    /// The height down to the bottom of the first `count` wrapped lines, or nil without a width.
    @MainActor func heightOfFirstLines(_ count: Int) -> CGFloat? {
        guard wrappedTextHeight() != nil, let text = documentView as? NSTextView,
              let layout = text.layoutManager, let container = text.textContainer else { return nil }
        let glyphs = layout.glyphRange(for: container)
        var seen = 0
        var bottom: CGFloat = 0
        layout.enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, _, stop in
            seen += 1
            bottom = rect.maxY
            if seen >= count { stop.pointee = true }
        }
        guard seen > 0 else { return nil }
        return ceil(bottom + text.textContainerInset.height * 2)
    }
}
