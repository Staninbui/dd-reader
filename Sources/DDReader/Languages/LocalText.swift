import Foundation

/// A piece of the interface, written in the code in Simplified Chinese. The words with `{0}`, `{1}`
/// in place of what was filled in are its key in the tables.
struct LocalText: ExpressibleByStringInterpolation, Sendable {
    var key: String
    var arguments: [String]

    init(stringLiteral value: String) {
        key = value
        arguments = []
    }

    init(stringInterpolation: StringInterpolation) {
        key = stringInterpolation.key
        arguments = stringInterpolation.arguments
    }

    struct StringInterpolation: StringInterpolationProtocol {
        var key = ""
        var arguments: [String] = []

        init(literalCapacity: Int, interpolationCount: Int) {}

        mutating func appendLiteral(_ literal: String) { key += literal }

        mutating func appendInterpolation<T>(_ value: T) {
            key += "{\(arguments.count)}"
            arguments.append(String(describing: value))
        }
    }

    /// A long text in the code can stand on several lines.
    static func + (left: LocalText, right: LocalText) -> LocalText {
        var whole = left
        var rest = right.key
        for index in right.arguments.indices.reversed() {
            rest = rest.replacingOccurrences(of: "{\(index)}", with: "{\(index + left.arguments.count)}")
        }
        whole.key += rest
        whole.arguments += right.arguments
        return whole
    }
}

/// The words for the reader in the app's language. `context` tells apart two uses of the same
/// Chinese, such as 打开 for a file and for a switch.
func tr(_ text: LocalText, _ context: String? = nil) -> String {
    LanguageTable.words(for: text.key, context: context, arguments: text.arguments, in: AppLanguage.current)
}

/// Words that are not written at the call: a language's name kept in a list, or something an
/// earlier version stored in Chinese. What the tables don't know stays as it is.
func tr(stored text: String) -> String {
    LanguageTable.words(for: text, context: nil, arguments: [], in: AppLanguage.current)
}

/// Every text in Traditional Chinese, English and Japanese. The files `Words*.swift` hold them:
/// the Chinese of the code on one line, and a line for each language under it.
enum LanguageTable {
    struct Entry: Equatable, Sendable {
        var words: [AppLanguage: String] = [:]
    }

    static let sources = [reading, library, lookup, assistant, companion, notes, notion, spoken, askAI, page, wordBook, glossary, scan, reference, backup]

    static let entries: [String: Entry] = {
        var entries: [String: Entry] = [:]
        for source in sources { read(source, into: &entries) }
        return entries
    }()

    static func name(_ key: String, _ context: String?) -> String { context.map { "\(key)⟦\($0)⟧" } ?? key }

    static func words(for key: String, context: String?, arguments: [String], in language: AppLanguage) -> String {
        guard language != .simplified else { return fill(key, arguments) }
        let entry = entries[name(key, context)]
        return fill(entry?.words[language] ?? key, arguments)
    }

    private static let marks: [(mark: String, language: AppLanguage)] = [
        ("繁 ", .traditional), ("en ", .english), ("ja ", .japanese), // kept
    ]

    /// Blocks parted by empty lines. `\n` is a line break, `␣` a space at either end.
    static func read(_ source: String, into entries: inout [String: Entry]) {
        var key: String?
        for line in source.components(separatedBy: "\n") {
            if line.isEmpty {
                key = nil
            } else if let open = key {
                if let (mark, language) = marks.first(where: { line.hasPrefix($0.mark) }) {
                    entries[open, default: Entry()].words[language] = plain(String(line.dropFirst(mark.count)))
                }
            } else {
                key = plain(line)
            }
        }
    }

    private static func plain(_ line: String) -> String {
        line.replacingOccurrences(of: "\\n", with: "\n").replacingOccurrences(of: "\\t", with: "\t")
            .replacingOccurrences(of: "␣", with: " ")
    }

    /// Puts the values in. `{0|page|pages}` is the word that fits the number in `{0}`. Only the
    /// text itself is read for marks, never what was filled in.
    static func fill(_ text: String, _ arguments: [String]) -> String {
        guard !arguments.isEmpty, text.contains("{") else { return text }
        var out = ""
        var rest = Substring(text)
        while let open = rest.firstIndex(of: "{") {
            out += rest[..<open]
            rest = rest[open...]
            guard let close = rest.firstIndex(of: "}") else { break }
            let parts = rest[rest.index(after: open)..<close].split(separator: "|", omittingEmptySubsequences: false)
            if let index = parts.first.flatMap({ Int($0) }), arguments.indices.contains(index) {
                switch parts.count {
                case 1: out += arguments[index]
                case 3: out += arguments[index] == "1" ? parts[1] : parts[2]
                default: out += rest[open...close]
                }
            } else {
                out += rest[open...close]
            }
            rest = rest[rest.index(after: close)...]
        }
        return out + rest
    }
}
