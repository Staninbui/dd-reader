import Foundation

// MARK: - Export targets

/// One book's notes, in reading order, ready to leave the app.
struct NoteExportBook: Equatable, Sendable {
    let fingerprint: String
    /// The book's name as the reader sees it (file name or display name; an extension is dropped).
    let title: String
    let pageCount: Int
    let notes: [ReadingNote]
    /// Sticky notes and text boxes placed on the pages; written after the notes.
    var pageItems: [PageItem] = []

    /// Page items with text, by page and then top to bottom.
    var writtenPageItems: [PageItem] {
        pageItems
            .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted { $0.pageIndex != $1.pageIndex ? $0.pageIndex < $1.pageIndex : $0.frame.y + $0.frame.height > $1.frame.y + $1.frame.height }
    }
}

/// What a finished export wrote.
struct NoteExportResult: Equatable, Sendable {
    let fileURL: URL
    /// Notes for Obsidian, cards for Anki.
    let noteCount: Int
    /// The file did not exist before this export.
    let created: Bool
}

/// Somewhere notes can go besides the app's own store. A target writes a whole batch at a
/// time: Obsidian a book's notes, Anki the looked-up words. Notion stays on its own send
/// queue (one note per request, network, retries and remote status), so it is not one of
/// these; local, synchronous files fit here.
protocol NoteExportTarget {
    associatedtype Payload
    /// Shown to the reader, e.g. "Obsidian".
    var name: String { get }
    func export(_ payload: Payload) throws -> NoteExportResult
}

enum NoteExportError: Error, Equatable, LocalizedError {
    case noFolderChosen
    case folderMissing(String)
    case nothingToExport
    case noFreeFileName(String)
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .noFolderChosen:
            return tr("还没选 Obsidian 库文件夹。")
        case let .folderMissing(path):
            return tr("找不到 Obsidian 库文件夹：\(path)。可能被移动或改名了，请重新选择。")
        case .nothingToExport:
            return tr("这本书还没有笔记。")
        case let .noFreeFileName(name):
            return tr("库里已经有很多叫「\(name)」的文件，没有找到可用的文件名。")
        case let .writeFailed(reason):
            return tr("写入失败：\(reason)")
        }
    }
}

// MARK: - Settings

struct ObsidianExportSettings: Codable, Equatable, Sendable {
    static let defaultSubfolder = "DD Reader"

    /// The vault folder the reader picked.
    var vaultPath: String?
    /// A folder inside the vault for the book files; empty means the vault's top level.
    var subfolder: String = ObsidianExportSettings.defaultSubfolder
    var includeTranslation: Bool = true

    init(vaultPath: String? = nil, subfolder: String = ObsidianExportSettings.defaultSubfolder,
         includeTranslation: Bool = true) {
        self.vaultPath = vaultPath
        self.subfolder = subfolder
        self.includeTranslation = includeTranslation
    }

    /// A file written by an older or newer version may lack a field; it then takes its default.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        vaultPath = try container.decodeIfPresent(String.self, forKey: .vaultPath)
        subfolder = try container.decodeIfPresent(String.self, forKey: .subfolder) ?? Self.defaultSubfolder
        includeTranslation = try container.decodeIfPresent(Bool.self, forKey: .includeTranslation) ?? true
    }

    var vaultURL: URL? {
        guard let path = vaultPath?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    /// The subfolder split into safe path parts: no "..", no "." and no empty parts, so a
    /// typed path can never point outside the vault.
    var subfolderComponents: [String] {
        subfolder.split(separator: "/").compactMap { part in
            let cleaned = ObsidianMarkdown.safeName(String(part), fallback: "")
            return cleaned.isEmpty ? nil : cleaned
        }
    }

    /// Where the book files go, or nil before a vault is chosen.
    var folderURL: URL? {
        guard var url = vaultURL else { return nil }
        for part in subfolderComponents { url.appendPathComponent(part, isDirectory: true) }
        return url
    }

    /// "DD Reader/" for messages, or "" when the files go in the vault's top level.
    var folderDisplayPrefix: String {
        let parts = subfolderComponents
        return parts.isEmpty ? "" : parts.joined(separator: "/") + "/"
    }
}

/// Keeps the Obsidian settings in a small JSON file next to the notes.
@MainActor
final class ObsidianExportSettingsStore {
    static let shared = ObsidianExportSettingsStore(storageURL: ObsidianExportSettingsStore.defaultStorageURL())

    let storageURL: URL
    private(set) var settings: ObsidianExportSettings

    static func defaultStorageURL(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let custom = environment["DDREADER_OBSIDIAN_CONFIG_PATH"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !custom.isEmpty {
            return URL(fileURLWithPath: custom)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("DDReader/obsidian-export.json")
    }

    init(storageURL: URL) {
        self.storageURL = storageURL
        if let data = try? Data(contentsOf: storageURL),
           let saved = try? JSONDecoder().decode(ObsidianExportSettings.self, from: data) {
            settings = saved
        } else {
            settings = ObsidianExportSettings()
        }
    }

    @discardableResult
    func save(_ value: ObsidianExportSettings) -> Bool {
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

// MARK: - Markdown

/// Turns a book's notes into an Obsidian Markdown file. Pure: no files, no clock.
///
/// The file has YAML front matter and a title, written once when the file is created, and
/// a block between two HTML comment markers that DD Reader owns. A later export replaces
/// only that block, so whatever the reader writes in Obsidian above or below it, and any
/// tags they add to the front matter, are kept.
enum ObsidianMarkdown {
    static let endMarker = "<!-- dd-reader:end -->"
    private static let startPrefix = "<!-- dd-reader:start"

    static func startMarker(fingerprint: String) -> String {
        "\(startPrefix) fingerprint=\(fingerprint) -->"
    }

    /// The fingerprint in a file's start marker, if DD Reader wrote the file.
    static func ownerFingerprint(of text: String) -> String? {
        guard let start = text.range(of: startPrefix) else { return nil }
        let rest = text[start.upperBound...]
        guard let close = rest.range(of: "-->") else { return nil }
        let inside = rest[..<close.lowerBound].trimmingCharacters(in: .whitespaces)
        guard inside.hasPrefix("fingerprint=") else { return nil }
        let value = inside.dropFirst("fingerprint=".count).trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? nil : value
    }

    /// A file or folder name that is safe on macOS and in Obsidian links: no path
    /// separators, none of the characters Obsidian refuses in note names (# ^ [ ] |),
    /// no leading dot, at most 120 characters.
    static func safeName(_ raw: String, fallback: String = tr("未命名文档")) -> String {
        let banned: Set<Character> = ["/", "\\", ":", "*", "?", "\"", "<", ">", "|", "#", "^", "[", "]"]
        var name = String(raw.map { banned.contains($0) || $0.isNewline || $0 == "\t" ? " " : $0 })
        while name.contains("  ") { name = name.replacingOccurrences(of: "  ", with: " ") }
        // A leading dot hides the file in Finder and Obsidian; ".." could climb out of the folder.
        while let first = name.first, first == "." || first == " " { name.removeFirst() }
        name = name.trimmingCharacters(in: .whitespaces)
        if name.count > 120 { name = String(name.prefix(120)).trimmingCharacters(in: .whitespaces) }
        return name.isEmpty ? fallback : name
    }

    /// "书名.md", then "书名 (2).md" and so on for `attempt` 2, 3, …
    static func fileName(forTitle title: String, attempt: Int = 1) -> String {
        let base = safeName(title)
        return attempt <= 1 ? "\(base).md" : "\(base) (\(attempt)).md"
    }

    /// A short, stable block id for a note, so `[[书名#^ddr-1a2b3c4d]]` links to it.
    static func blockID(for note: ReadingNote) -> String {
        "ddr-" + note.id.uuidString.replacingOccurrences(of: "-", with: "").prefix(8).lowercased()
    }

    static func frontMatter(for book: NoteExportBook) -> String {
        """
        ---
        title: \(yamlQuoted(book.title))
        source: DD Reader
        pages: \(book.pageCount)
        tags:
          - dd-reader
        ---
        """
    }

    /// The block DD Reader owns, markers included.
    static func notesBlock(for book: NoteExportBook, includeTranslation: Bool) -> String {
        var lines = [startMarker(fingerprint: book.fingerprint),
                     tr("%% 这一段由 DD Reader 导出，再次导出时会整段替换。写在结束标记之外的内容会保留。 %%"),
                     ""]
        for note in book.notes {
            lines.append(contentsOf: noteLines(note, includeTranslation: includeTranslation))
            lines.append("")
        }
        let items = book.writtenPageItems
        if !items.isEmpty {
            lines.append(tr("### 便签和文本框"))
            lines.append("")
            for item in items {
                let text = item.text.components(separatedBy: .newlines)
                    .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
                lines.append(tr("- PDF 第 \(item.pageIndex + 1) 页 · \(item.kind.title)：\(text)"))
            }
            lines.append("")
        }
        lines.append(endMarker)
        return lines.joined(separator: "\n")
    }

    static func noteLines(_ note: ReadingNote, includeTranslation: Bool) -> [String] {
        var lines: [String] = []
        let page = NotionNoteSendPayload.formatPageDisplay(for: note.source)
        let chapter = oneLine(note.source.chapterTitle ?? "")
        lines.append(chapter.isEmpty ? "### \(page)" : "### \(page) · \(chapter)")
        lines.append("")
        if let status = note.laterStatus {
            lines.append(status == .pending ? tr("- [ ] **稍后弄懂**") : tr("- [x] **已弄懂**"))
            lines.append("")
        }
        let quote = note.source.normalizedQuote.trimmingCharacters(in: .whitespacesAndNewlines)
        if !quote.isEmpty {
            for line in quote.components(separatedBy: .newlines) {
                lines.append(line.isEmpty ? ">" : "> \(line)")
            }
            lines.append("")
        }
        let thought = note.thought.trimmingCharacters(in: .whitespacesAndNewlines)
        if !thought.isEmpty {
            lines.append(contentsOf: thought.components(separatedBy: .newlines))
            lines.append("")
        }
        if note.laterStatus != nil,
           let answer = note.laterAnswer?.trimmingCharacters(in: .whitespacesAndNewlines), !answer.isEmpty {
            lines.append(tr("**解答**：\(oneLine(answer))"))
            lines.append("")
        }
        if includeTranslation,
           let translation = note.translation?.trimmingCharacters(in: .whitespacesAndNewlines), !translation.isEmpty {
            let source = note.translationSource.map { oneLine($0) }.flatMap { $0.isEmpty ? nil : tr("（\(tr(stored: $0))）") } ?? ""
            lines.append(tr("**译文**\(source)：\(oneLine(translation))"))
            lines.append("")
        }
        // On its own line after a blank line, Obsidian attaches the id to the block above.
        lines.append("^\(blockID(for: note))")
        return lines
    }

    /// The whole new file text. `existing` is the file's current text, or nil for a new file.
    /// A file that has no DD Reader block is never passed here; the exporter picks another name.
    static func document(existing: String?, book: NoteExportBook, includeTranslation: Bool) -> String {
        let block = notesBlock(for: book, includeTranslation: includeTranslation)
        if let existing, let range = ownedRange(in: existing) {
            return existing.replacingCharacters(in: range, with: block)
        }
        return frontMatter(for: book) + "\n\n# \(oneLine(book.title))\n\n" + block + "\n"
    }

    /// From the start marker through the end marker, or nil if either is missing.
    static func ownedRange(in text: String) -> Range<String.Index>? {
        guard let start = text.range(of: startPrefix),
              let end = text.range(of: endMarker, range: start.upperBound..<text.endIndex) else { return nil }
        return start.lowerBound..<end.upperBound
    }

    private static func oneLine(_ text: String) -> String {
        text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func yamlQuoted(_ text: String) -> String {
        let escaped = oneLine(text)
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }
}

// MARK: - Obsidian target

/// Writes one Markdown file per book into the vault. No network and no sign-in: Obsidian
/// picks the files up from the folder by itself.
struct ObsidianExporter: NoteExportTarget {
    let settings: ObsidianExportSettings
    var fileManager: FileManager = .default

    var name: String { "Obsidian" }

    /// A vault has a `.obsidian` folder once Obsidian has opened it.
    static func looksLikeVault(_ url: URL, fileManager: FileManager = .default) -> Bool {
        var isDirectory: ObjCBool = false
        return fileManager.fileExists(atPath: url.appendingPathComponent(".obsidian").path, isDirectory: &isDirectory)
            && isDirectory.boolValue
    }

    func export(_ book: NoteExportBook) throws -> NoteExportResult {
        guard !book.notes.isEmpty || !book.writtenPageItems.isEmpty else { throw NoteExportError.nothingToExport }
        guard let vault = settings.vaultURL, let folder = settings.folderURL else { throw NoteExportError.noFolderChosen }
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: vault.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw NoteExportError.folderMissing(vault.path)
        }
        do {
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            throw NoteExportError.writeFailed(error.localizedDescription)
        }
        let (url, existing) = try destination(for: book, in: folder)
        let text = ObsidianMarkdown.document(existing: existing, book: book,
                                             includeTranslation: settings.includeTranslation)
        do {
            try Data(text.utf8).write(to: url, options: .atomic)
        } catch {
            throw NoteExportError.writeFailed(error.localizedDescription)
        }
        return NoteExportResult(fileURL: url, noteCount: book.notes.count + book.writtenPageItems.count, created: existing == nil)
    }

    /// The file this book goes to and its current text. A file DD Reader already wrote for
    /// this book wins, even if the book's name changed since; otherwise the first free name.
    /// A file with the same name that DD Reader did not write for this book is left alone.
    func destination(for book: NoteExportBook, in folder: URL) throws -> (URL, String?) {
        let files = (try? fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
        where file.pathExtension.lowercased() == "md" {
            if let text = try? String(contentsOf: file, encoding: .utf8),
               ObsidianMarkdown.ownerFingerprint(of: text) == book.fingerprint,
               ObsidianMarkdown.ownedRange(in: text) != nil {
                return (folder.appendingPathComponent(file.lastPathComponent), text)
            }
        }
        for attempt in 1...50 {
            let url = folder.appendingPathComponent(ObsidianMarkdown.fileName(forTitle: book.title, attempt: attempt))
            if !fileManager.fileExists(atPath: url.path) { return (url, nil) }
        }
        throw NoteExportError.noFreeFileName(ObsidianMarkdown.safeName(book.title))
    }
}

// MARK: - Gathering books from the store

extension NoteStore {
    /// Every book with notes, once each. A book whose notes were carried over to a newer
    /// version of the file is exported as that newer version, not as a second file.
    func exportBooks() -> [NoteExportBook] {
        let sources = Set(documentLinks.map(\.sourceFingerprint))
        var fingerprints = Set(notes.map(\.documentFingerprint))
        fingerprints.formUnion(pageItems.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.map(\.documentFingerprint))
        fingerprints.formUnion(documentLinks.map(\.targetFingerprint))
        fingerprints.subtract(sources)
        return fingerprints.sorted().compactMap { exportBook(for: $0, pageLayouts: [:]) }
    }

    /// One book's notes in reading order, or nil when it has none. `pageLayouts` comes from
    /// the open PDF; without it two-column pages sort top to bottom.
    func exportBook(for fingerprint: String, pageLayouts: [Int: PageColumnLayout]) -> NoteExportBook? {
        let bookNotes = notes(for: fingerprint)
        let items = pageItems(for: fingerprint)
        guard !bookNotes.isEmpty || items.contains(where: { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else { return nil }
        let meta = documents[fingerprint]
        let rawTitle = meta?.displayName ?? bookNotes.first?.documentTitle ?? tr("未命名文档")
        return NoteExportBook(fingerprint: fingerprint,
                              title: NotionNoteSendPayload.strippedBookName(from: rawTitle),
                              pageCount: meta?.pageCount ?? bookNotes.first?.pageCount ?? 1,
                              notes: NoteOrdering.sortNotes(bookNotes, pageLayouts: pageLayouts),
                              pageItems: items)
    }
}
