import Foundation

// MARK: - Settings

struct AnkiExportSettings: Codable, Equatable, Sendable {
    static var defaultDeckName: String { tr("DD Reader 生词") }
    static var fileName: String { tr("DD Reader 生词卡.txt") }

    /// The file for one book's words, or for all of them. A folder that already holds the file under
    /// its name in another language keeps that one, so an export never leaves a second copy.
    static func fileName(forBook title: String? = nil, in folder: URL?, files: FileManager = .default) -> String {
        func name() -> String { title.map(AnkiExporter.fileName(forBook:)) ?? fileName }
        let now = name()
        guard let folder else { return now }
        let names = [now] + AppLanguage.allCases.map { AppLanguage.$forNow.withValue($0) { name() } }
        return names.first { files.fileExists(atPath: folder.appendingPathComponent($0).path) } ?? now
    }

    /// The folder the card file is written to.
    var folderPath: String?
    /// The deck Anki puts the cards in; Anki makes it if it does not exist.
    var deckName: String = AnkiExportSettings.defaultDeckName

    init(folderPath: String? = nil, deckName: String = AnkiExportSettings.defaultDeckName) {
        self.folderPath = folderPath
        self.deckName = deckName
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        folderPath = try container.decodeIfPresent(String.self, forKey: .folderPath)
        deckName = try container.decodeIfPresent(String.self, forKey: .deckName) ?? Self.defaultDeckName
    }

    var folderURL: URL? {
        guard let path = folderPath?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    /// The deck name on one line, with Anki's "::" sub-deck separator kept; empty means the default.
    var cleanDeckName: String {
        let cleaned = deckName.components(separatedBy: .newlines).joined(separator: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? Self.defaultDeckName : cleaned
    }
}

/// Keeps the Anki settings in a small JSON file next to the notes.
@MainActor
final class AnkiExportSettingsStore {
    static let shared = AnkiExportSettingsStore(storageURL: AnkiExportSettingsStore.defaultStorageURL())

    let storageURL: URL
    private(set) var settings: AnkiExportSettings

    static func defaultStorageURL(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let custom = environment["DDREADER_ANKI_CONFIG_PATH"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !custom.isEmpty {
            return URL(fileURLWithPath: custom)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("DDReader/anki-export.json")
    }

    init(storageURL: URL) {
        self.storageURL = storageURL
        if let data = try? Data(contentsOf: storageURL),
           let saved = try? JSONDecoder().decode(AnkiExportSettings.self, from: data) {
            settings = saved
        } else {
            settings = AnkiExportSettings()
        }
    }

    @discardableResult
    func save(_ value: AnkiExportSettings) -> Bool {
        settings = value
        do {
            try FileManager.default.createDirectory(at: storageURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(value).write(to: storageURL, options: .atomic)
            return true
        } catch {
            return false
        }
    }
}

enum AnkiExportError: Error, Equatable, LocalizedError {
    case noFolderChosen
    case folderMissing(String)
    case nothingToExport
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .noFolderChosen: tr("还没选生词卡文件存放的文件夹。")
        case let .folderMissing(path): tr("找不到生词卡文件夹：\(path)。可能被移动或改名了，请重新选择。")
        case .nothingToExport: tr("还没有查过的词。在书里查词后，查到释义的单词和短语会自动记下来。")
        case let .writeFailed(reason): tr("写入失败：\(reason)")
        }
    }
}

// MARK: - Card text

/// Turns looked-up words into a text file that Anki's "导入文件" reads (Anki 2.1.55 or
/// later). Pure: no files, no clock.
///
/// Each line is one Basic note: a stable id, the front, the back and the tags, separated by
/// tabs. The id comes from the word, so the same word is always the same note: importing a
/// newer file updates the cards already in Anki instead of adding a second copy.
enum AnkiCards {
    static let maxDefinitionLength = 1200
    static let maxEtymologyLength = 900

    /// "ddr-" and 16 hex digits of a 64-bit FNV-1a hash of the word's key. Stable across
    /// runs and Macs, unlike Swift's own hashing.
    static func guid(forKey key: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in "dd-reader-vocabulary:\(key)".utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        let hex = String(hash, radix: 16)
        return "ddr-" + String(repeating: "0", count: 16 - hex.count) + hex
    }

    /// Text made safe for an HTML field on one line. Quotes are escaped too, so a field never
    /// starts or ends with a raw quote that Anki's reader could take for CSV quoting.
    static func escape(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        for character in text {
            switch character {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&#39;"
            case "\t": out += " "
            default: out.append(character)
            }
        }
        return out
    }

    /// Escaped text with line breaks as `<br>`; empty lines in a row collapse to one.
    static func escapeLines(_ text: String) -> String {
        text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .reduce(into: [String]()) { lines, line in
                if line.isEmpty, lines.last?.isEmpty ?? true { return }
                lines.append(line)
            }
            .map(escape)
            .joined(separator: "<br>")
            .replacingOccurrences(of: #"(<br>)+$"#, with: "", options: .regularExpression)
    }

    static func truncated(_ text: String, to limit: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > limit else { return trimmed }
        return String(trimmed.prefix(limit)).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }

    /// The sentence, escaped, with the looked-up word in bold. Tries the text as it was
    /// selected first ("running"), then the headword ("run"); whole words only, any case.
    static func highlighted(sentence: String, surface: String, term: String) -> String {
        for needle in [surface, term] {
            let trimmed = needle.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let words = trimmed.split(whereSeparator: { $0.isWhitespace }).map { NSRegularExpression.escapedPattern(for: String($0)) }
            let pattern = #"(?<![\p{L}\p{N}])"# + words.joined(separator: #"\s+"#) + #"(?![\p{L}\p{N}])"#
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
                  let match = regex.firstMatch(in: sentence, range: NSRange(location: 0, length: (sentence as NSString).length)),
                  let range = Range(match.range, in: sentence) else { continue }
            return escape(String(sentence[..<range.lowerBound])) + "<b>" + escape(String(sentence[range])) + "</b>"
                + escape(String(sentence[range.upperBound...]))
        }
        return escape(sentence)
    }

    /// The word, and the sentence it was read in to recall it by.
    static func front(_ entry: VocabularyEntry) -> String {
        var html = "<div style='font-size:1.6em'><b>\(escape(entry.term))</b></div>"
        if let context = entry.contexts.first, !context.sentence.isEmpty {
            html += "<div style='margin-top:0.8em;color:#666'>"
                + highlighted(sentence: context.sentence, surface: context.surface, term: entry.term) + "</div>"
        }
        return html
    }

    /// The meaning, the etymology with its source, the other sentences and where they came from.
    static func back(_ entry: VocabularyEntry) -> String {
        var parts: [String] = []
        let definition = truncated(entry.definition, to: maxDefinitionLength)
        if !definition.isEmpty {
            let source = entry.definitionSource.isEmpty ? "" : "<div style='color:#999;font-size:0.8em'>\(escape(entry.definitionSource))</div>"
            parts.append("<div>\(escapeLines(definition))</div>" + source)
        }
        for etymology in entry.etymologies {
            let text = truncated(etymology.text, to: maxEtymologyLength)
            guard !text.isEmpty else { continue }
            var credit = escape(etymology.source)
            if let link = etymology.link, let url = URL(string: link), url.scheme == "https" {
                credit += " · <a href='\(escape(link))'>\(tr("原页面"))</a>"
            }
            parts.append("<div><b>\(tr("词源"))</b><br>\(escapeLines(text))</div>"
                         + "<div style='color:#999;font-size:0.8em'>\(credit)</div>")
        }
        let others = entry.contexts.dropFirst().filter { !$0.sentence.isEmpty }
        if !others.isEmpty {
            let lines = others.map { context in
                highlighted(sentence: context.sentence, surface: context.surface, term: entry.term)
                    + " <span style='color:#999'>\(tr("（\(escape(context.bookTitle)) · \(escape(context.pageDisplay))）"))</span>"
            }
            parts.append("<div><b>\(tr("其他例句"))</b><br>" + lines.joined(separator: "<br>") + "</div>")
        }
        if let context = entry.contexts.first {
            parts.append("<div style='color:#999;font-size:0.8em'>\(tr("出自《\(escape(context.bookTitle))》\(escape(context.pageDisplay))"))</div>")
        }
        return parts.joined(separator: "<hr>")
    }

    /// "DD-Reader" plus one tag per book, e.g. "DD-Reader::Deep_Learning".
    static func tags(_ entry: VocabularyEntry) -> String {
        var tags = ["DD-Reader"]
        var seen = Set<String>()
        for context in entry.contexts {
            let name = tagName(context.bookTitle)
            guard !name.isEmpty, seen.insert(name).inserted else { continue }
            tags.append("DD-Reader::\(name)")
        }
        return tags.joined(separator: " ")
    }

    /// A book title as one Anki tag: spaces become underscores; quotes, colons and other
    /// characters that confuse tag search are dropped.
    static func tagName(_ title: String) -> String {
        let banned: Set<Character> = ["\"", "'", ":", "*", "_", "\\", "(", ")", "[", "]", "{", "}", "#", ","]
        var name = ""
        for character in title {
            if character.isWhitespace || character == "_" { name.append("_") }
            else if !banned.contains(character) { name.append(character) }
        }
        while name.contains("__") { name = name.replacingOccurrences(of: "__", with: "_") }
        name = name.trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        return String(name.prefix(60))
    }

    /// One line of the file.
    static func row(_ entry: VocabularyEntry) -> String {
        [guid(forKey: entry.key), front(entry), back(entry), tags(entry)]
            .map { field in field.replacingOccurrences(of: "\t", with: " ")
                .components(separatedBy: .newlines).joined(separator: " ") }
            .joined(separator: "\t")
    }

    /// The whole file: Anki's file headers, then one line per word.
    static func file(entries: [VocabularyEntry], deckName: String) -> String {
        var lines = [
            "#separator:tab",
            "#html:true",
            "#deck:\(deckName)",
            "#columns:GUID\t" + [tr("正面"), tr("背面"), tr("标签")].joined(separator: "\t"),
            "#guid column:1",
            "#tags column:4"
        ]
        lines.append(contentsOf: entries.map(row))
        return lines.joined(separator: "\n") + "\n"
    }
}

// MARK: - Writing the file

/// Writes all the cards to one file in the chosen folder, replacing the last export. Anki
/// does not watch folders, so the reader imports the file in Anki (导入文件).
struct AnkiExporter: NoteExportTarget {
    let settings: AnkiExportSettings
    var fileManager: FileManager = .default

    var name: String { "Anki" }

    func export(_ entries: [VocabularyEntry]) throws -> NoteExportResult {
        try export(entries, fileName: AnkiExportSettings.fileName(in: settings.folderURL, files: fileManager))
    }

    func export(_ entries: [VocabularyEntry], fileName: String) throws -> NoteExportResult {
        guard !entries.isEmpty else { throw AnkiExportError.nothingToExport }
        guard let folder = settings.folderURL else { throw AnkiExportError.noFolderChosen }
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw AnkiExportError.folderMissing(folder.path)
        }
        let url = folder.appendingPathComponent(fileName)
        let existed = fileManager.fileExists(atPath: url.path)
        let text = AnkiCards.file(entries: entries, deckName: settings.cleanDeckName)
        do {
            try Data(text.utf8).write(to: url, options: .atomic)
        } catch {
            throw AnkiExportError.writeFailed(error.localizedDescription)
        }
        return NoteExportResult(fileURL: url, noteCount: entries.count, created: !existed)
    }

    /// "DD Reader 生词卡 · 书名.txt" for one book's words.
    static func fileName(forBook title: String) -> String {
        tr("DD Reader 生词卡 · \(ObsidianMarkdown.safeName(title)).txt")
    }
}
