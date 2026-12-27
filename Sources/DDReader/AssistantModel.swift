import Foundation

// MARK: - What the assistant can see

/// The open book. Pages count from one, as the reader sees them.
struct AssistantBook: Equatable, Sendable {
    let fingerprint: String
    let title: String
    let currentPage: Int
    let pageCount: Int
}

/// One of the reader's notes, sticky notes or text boxes, from this book or another.
struct AssistantNoteRef: Equatable, Sendable {
    let id: UUID
    let book: String
    let sameBook: Bool
    let page: Int
    let quote: String
    let thought: String
    /// The book it hangs on, to open it from the library.
    var fingerprint = ""
    /// Set for a sticky note or text box: it has a place on the page and no quote. Those are
    /// read and shown here; the reader changes them on the page.
    var kind: PageItemKind?
    /// The quote was recognized on a scanned page.
    var recognized = false

    /// How the model names a note: short, and useless outside this app.
    var shortID: String { String(id.uuidString.prefix(8)).lowercased() }
}

/// A file in the library as the assistant sees it: what is known about it, not what is in it.
struct AssistantLibraryBook: Equatable, Sendable {
    let id: UUID
    let fingerprint: String
    let title: String
    var authors = ""
    var year: Int?
    var kind = ""
    /// Where reading stopped, counted from one. Nil when it was never opened.
    var page: Int?
    var pageCount = 0
    var finished = false
    var notes = 0
    var collections: [String] = []
    /// The first pages, only for searching and for a short piece in a search result.
    var opening = ""

    var shortID: String { String(id.uuidString.prefix(8)).lowercased() }

    /// `读到第 12 页，共 200 页`
    var progressLine: String {
        if finished { return tr("读完了") }
        guard let page else { return tr("还没开始读") }
        return pageCount > 0 ? tr("读到第 \(page) 页，共 \(pageCount) 页") : tr("读到第 \(page) 页")
    }
}

/// Where a conversation belongs: one book, or the library when no book is on screen.
enum AssistantPlace {
    static let library = "library"
    static var libraryTitle: String { tr("书库") }
}

// MARK: - What the assistant can propose or do

/// A note the assistant wrote. It is saved only after the reader agrees.
struct AssistantNoteDraft: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    /// One-based file page the note hangs on.
    var page: Int
    /// The original text the note hangs on, as found on the page.
    var quote: String
    var text: String
    /// Where the quote is. Without one the note cannot be saved.
    var source: SelectionSnapshot?
    /// False when the quote the model gave is not on the page, so the note hangs on the page's start.
    var quoteFound: Bool
    /// The reader can untick single notes of a longer list.
    var included = true
}

/// New wording for a note the reader already has.
struct AssistantNoteChange: Codable, Equatable, Sendable {
    let noteID: UUID
    let page: Int
    let old: String
    let new: String
}

/// An existing note as a card shows it.
struct AssistantNoteBrief: Codable, Equatable, Sendable {
    let noteID: UUID
    let page: Int
    let text: String
}

enum AssistantExportTarget: String, Codable, CaseIterable, Sendable {
    case obsidian, anki, pdf

    var title: String {
        switch self {
        case .obsidian: tr("导出到 Obsidian")
        case .anki: tr("导出生词卡到 Anki")
        case .pdf: tr("导出带批注的 PDF")
        }
    }
}

/// A book the assistant suggests, with a button that opens it.
struct AssistantBookBrief: Codable, Equatable, Sendable {
    let id: UUID
    let title: String
    let detail: String
}

/// What an export would write, worked out by the app before anything is written.
struct AssistantExportPlan: Codable, Equatable, Sendable {
    let target: AssistantExportTarget
    /// Folder and file name for the card. Empty for a PDF, whose place the reader picks.
    let file: String
    /// Notes, or cards for Anki.
    let count: Int
    /// Notes that are not in the file yet. Nil when that is not known.
    let newCount: Int?
    /// The file exists and will be updated.
    let updates: Bool
    /// No folder was chosen yet, so the reader is asked for one first.
    let needsFolder: Bool
}

/// One thing the assistant did or wants to do, with its card in the conversation.
struct AssistantAction: Codable, Equatable, Identifiable, Sendable {
    enum Content: Codable, Equatable, Sendable {
        case notes([AssistantNoteDraft])
        case change(AssistantNoteChange)
        case delete([AssistantNoteBrief])
        case export(AssistantExportPlan)
        case highlight(page: Int, text: String)
        case remember(String)
        case visit(page: Int)
        /// Books to open. Nothing waits for an answer: the button is there when the reader wants it.
        case books([AssistantBookBrief])
    }

    enum State: Codable, Equatable, Sendable {
        /// Waits for the reader.
        case proposed
        case done
        case declined
        case undone
        case failed(String)
    }

    let id: UUID
    var content: Content
    var state: State
    var noteIDs: [UUID] = []
    var highlightIDs: [UUID] = []
    var memoryID: UUID?
    /// Something the reader should know about what became of it.
    var remark: String?

    init(_ content: Content, state: State = .proposed) {
        id = UUID()
        self.content = content
        self.state = state
    }

    /// Told to the model in later turns, so it knows what became of a card.
    // kept: begin, for the model
    var summary: String {
        let what: String = switch content {
        case let .notes(drafts): "存 \(drafts.filter(\.included).count) 条笔记"
        case let .change(change): "改第 \(change.page) 页的一条笔记"
        case let .delete(briefs): "删 \(briefs.count) 条笔记"
        case let .export(plan): "导出 \(plan.target.rawValue)"
        case let .highlight(page, _): "高亮第 \(page) 页选中的文字"
        case .remember: "记住一件事"
        case let .visit(page): "翻到第 \(page) 页"
        case let .books(list): "列出 \(list.count) 本书的打开按钮"
        }
        if case .books = content { return what }
        let outcome: String = switch state {
        case .proposed: "等用户点头"
        case .done: "已完成"
        case .declined: "用户不要"
        case .undone: "已撤销"
        case .failed: "没做成"
        }
        return "\(what)：\(outcome)"
    }
    // kept: end
}

// MARK: - Conversation

struct AssistantRegionAttachment: Codable, Equatable, Sendable {
    let id: UUID
    let page: Int
    let rect: CodableRect
    let fileName: String?
    let pixelWidth: Int
    let pixelHeight: Int
    var nearbyText: String
    var recognized: Bool?
}

struct AssistantRegionRetry: Codable, Equatable, Sendable {
    let question: String
    let region: AssistantRegionAttachment?
    let source: SelectionSnapshot?
    let omitsHistoryImages: Bool
}

struct AssistantMessage: Codable, Equatable, Identifiable, Sendable {
    enum Role: String, Codable, Sendable { case user, assistant }

    let id: UUID
    let role: Role
    var text: String
    let createdAt: Date
    /// The selection a question was about, or where a reply can be pinned as a note.
    var source: SelectionSnapshot?
    var region: AssistantRegionAttachment?
    var fallbackRegionRetry: AssistantRegionRetry?
    /// What it looked at for this reply, such as "读了第 4 页".
    var steps: [String] = []
    /// The things about the reader that went along with the question.
    var memories: [String] = []
    var actions: [AssistantAction] = []
    /// Quotes in the reply that are not on the page it names.
    var unverified: [String] = []
    /// The answer rests on text recognized on scanned pages. Nil in files from before that was read.
    var recognized: Bool?
    /// Scanned pages whose text was not there when the book was searched in vain.
    var unread: Int?
    var problem: String?
    var stopped = false

    init(_ role: Role, _ text: String, source: SelectionSnapshot? = nil, region: AssistantRegionAttachment? = nil, at date: Date = Date()) {
        id = UUID()
        self.role = role
        self.text = text
        self.source = source
        self.region = region
        createdAt = date
    }
}

struct AssistantConversation: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let createdAt: Date
    var messages: [AssistantMessage]
    /// The book's title when the talk began. Files from the first version do not have it.
    var book: String?
    var archived: Bool?

    init(at date: Date = Date(), book: String? = nil) {
        id = UUID()
        createdAt = date
        messages = []
        self.book = book
    }

    var isArchived: Bool { archived == true }
    var touchedAt: Date { messages.last?.createdAt ?? createdAt }

    var title: String {
        let first = messages.first { $0.role == .user }?.text ?? tr("新对话")
        let line = ExplainRequest.collapse(first)
        return line.count > 24 ? String(line.prefix(24)) + "…" : line
    }
}

/// One line of 全部对话.
struct AssistantTalkRow: Equatable, Identifiable, Sendable {
    let id: UUID
    let place: String
    let title: String
    let book: String
    let date: Date
    let archived: Bool

    /// `刚刚`, `20 分钟前`, `3 小时前`, `昨天`, `3 天前`, then the date.
    static func when(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return tr("刚刚") }
        if seconds < 3600 { return tr("\(Int(seconds / 60)) 分钟前") }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if days <= 0 { return tr("\(Int(seconds / 3600)) 小时前") }
        if days == 1 { return tr("昨天") }
        if days < 7 { return tr("\(days) 天前") }
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        let thisYear = parts.year == calendar.component(.year, from: now)
        if AppLanguage.current == .english { return AppDate.english(date, year: !thisYear, calendar: calendar) }
        let day = tr("\(parts.month ?? 0) 月 \(parts.day ?? 0) 日")
        return thisYear ? day : tr("\(parts.year ?? 0) 年 \(day)")
    }
}

// MARK: - Things the reader can say without a model

/// 记一笔 and 记住 are carried out by the app itself, so they work with any model or none.
enum AssistantCommand: Equatable, Sendable {
    /// Save these exact words as a note.
    case note(String)
    /// Keep this about the reader.
    case remember(String)

    static func parse(_ raw: String) -> AssistantCommand? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Each language's words work in every language of the app.
        // kept: begin, what the reader may type
        let noteWords = ["帮我记一笔", "幫我記一筆", "记一笔", "記一筆", "take a note", "note", "メモして", "メモ"]
        let rememberWords = ["请你记住", "請你記住", "请记住", "請記住", "记住", "記住", "please remember", "remember", "覚えておいて", "覚えて"]
        let pageWords = ["这", "那", "這", "本页", "本頁", "本章", "上面", "下面", "选中", "選取", "this", "these", "the page", "the selected",
                         "この", "その", "ここ"]
        let asking = ["吗", "嗎", "？", "?"]
        // kept: end
        for prefix in noteWords where text.lowercased().hasPrefix(prefix) {
            // "记一笔这段的重点" asks for a note to be written; only words after a colon are the note itself.
            let rest = text.dropFirst(prefix.count)
            guard let mark = rest.first, "：:\n".contains(mark) else { return nil }
            let words = rest.dropFirst().trimmingCharacters(in: .whitespacesAndNewlines)
            return words.isEmpty ? nil : .note(words)
        }
        for prefix in rememberWords where text.lowercased().hasPrefix(prefix) {
            var rest = text.dropFirst(prefix.count)
            // "Remembering names is hard" is not addressed to the app.
            if let last = prefix.last, last.isASCII, let next = rest.first, next.isLetter { return nil }
            var explicit = false
            while let mark = rest.first, "：:，, \n".contains(mark) {
                explicit = explicit || "：:".contains(mark)
                rest = rest.dropFirst()
            }
            var words = rest.trimmingCharacters(in: .whitespacesAndNewlines)
            if !explicit, words.lowercased().hasPrefix("that i") { words = String(words.dropFirst("that ".count)) }
            guard words.count >= 2, words.count <= UserMemoryRules.longest else { return nil }
            // "记住这一页讲了什么" is about the page, not about the reader.
            let start = words.lowercased()
            let aboutPage = pageWords.contains { start.hasPrefix($0) } || (prefix.last?.isASCII == true && start.hasPrefix("that"))
            let question = asking.contains { words.hasSuffix($0) }
            return explicit || !(aboutPage || question) ? .remember(words) : nil
        }
        return nil
    }
}

// MARK: - Reading a reply

/// A reply cut into lines and pieces the panel can draw. Only a few marks are understood;
/// addresses stay plain text, so nothing in a reply can be opened by accident.
enum AssistantMarkup {
    enum Span: Equatable, Sendable {
        case text(String)
        case bold(String)
        case code(String)
        /// A one-based page the reply rests on.
        case page(Int)
        /// One of the reader's notes, by the first eight characters of its id.
        case note(String)
    }

    struct Line: Equatable, Sendable {
        enum Kind: Equatable, Sendable { case plain, heading, bullet, number(String) }
        let kind: Kind
        let spans: [Span]
    }

    private static let marks = try! NSRegularExpression(pattern: [
        #"\*\*([^*\n]+)\*\*"#,
        #"`([^`\n]+)`"#,
        #"(?:\[\[|【)\s*(?:[pP]\.?|第)\s*(\d{1,5})(?:\s*[-–~]\s*[pP]?\.?\d{1,5})?\s*(?:页|頁|ページ)?\s*(?:\]\]|】)"#,
        #"\[\[\s*[nN]\s*[:：]?\s*([0-9a-fA-F]{8})\s*\]\]"#
    ].joined(separator: "|"))

    static func lines(_ text: String) -> [Line] {
        text.components(separatedBy: .newlines).compactMap { raw in
            var line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { return nil }
            var kind = Line.Kind.plain
            if line.hasPrefix("#") {
                kind = .heading
                line = String(line.drop { $0 == "#" }).trimmingCharacters(in: .whitespaces)
            } else if let mark = ["- ", "* ", "• "].first(where: { line.hasPrefix($0) }) {
                kind = .bullet
                line = String(line.dropFirst(mark.count))
            } else if let range = line.range(of: #"^\d{1,2}[.、)]\s*"#, options: .regularExpression),
                      range.upperBound < line.endIndex, !line[range.upperBound].isNumber {
                kind = .number(String(line[range].prefix(while: { $0.isNumber })) + ".")
                line = String(line[range.upperBound...])
            }
            return Line(kind: kind, spans: spans(line))
        }
    }

    static func spans(_ line: String) -> [Span] {
        let whole = line as NSString
        var out: [Span] = []
        var end = 0
        for match in marks.matches(in: line, range: NSRange(location: 0, length: whole.length)) {
            if match.range.location > end {
                out.append(.text(whole.substring(with: NSRange(location: end, length: match.range.location - end))))
            }
            func group(_ index: Int) -> String? {
                let range = match.range(at: index)
                return range.location == NSNotFound ? nil : whole.substring(with: range)
            }
            if let bold = group(1) {
                out.append(.bold(bold))
            } else if let code = group(2) {
                out.append(.code(code))
            } else if let page = group(3).flatMap(Int.init) {
                out.append(.page(page))
            } else if let note = group(4) {
                out.append(.note(note.lowercased()))
            }
            end = NSMaxRange(match.range)
        }
        if end < whole.length { out.append(.text(whole.substring(from: end))) }
        return out
    }

    /// While a reply is still arriving: no thinking and no half-written mark at the end.
    static func visible(_ raw: String) -> String {
        var text = OpenAICompatibleExplainer.clean(CompanionStreamText.dropPartialTag(raw))
        if let open = text.range(of: "[[", options: .backwards), text.range(of: "]]", range: open.upperBound..<text.endIndex) == nil {
            text = String(text[..<open.lowerBound])
        } else if text.hasSuffix("[") {
            text.removeLast()
        }
        return PlainMath.plain(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// The reply as plain words for the clipboard and for notes: marks go, page numbers stay readable.
    static func plain(_ text: String) -> String {
        lines(PlainMath.plain(text)).map { line -> String in
            let words = line.spans.map { span -> String in
                switch span {
                case let .text(value), let .bold(value), let .code(value): return value
                case let .page(number): return tr("（第 \(number) 页）")
                case .note: return ""
                }
            }.joined()
            switch line.kind {
            case .plain, .heading: return words
            case .bullet: return "- " + words
            case let .number(mark): return mark + " " + words
            }
        }.joined(separator: "\n")
    }

    static func pages(in text: String) -> [Int] {
        lines(text).flatMap(\.spans).compactMap { span -> Int? in
            guard case let .page(number) = span else { return nil }
            return number
        }
    }

    /// Words in quotation marks right before a page mark, to check against that page.
    static func quotes(in text: String) -> [(quote: String, page: Int)] {
        let pattern = #"[“「"]([^”」"\n]{12,400})[”」"][^\[\]【】\n“「"]{0,12}(?:\[\[|【)\s*(?:[pP]\.?|第)\s*(\d{1,5})"#
        guard let finder = try? NSRegularExpression(pattern: pattern) else { return [] }
        let whole = text as NSString
        return finder.matches(in: text, range: NSRange(location: 0, length: whole.length)).compactMap { match in
            guard let page = Int(whole.substring(with: match.range(at: 2))) else { return nil }
            return (whole.substring(with: match.range(at: 1)), page)
        }
    }
}

// MARK: - Storage

/// Conversations, one file per book, only on this Mac.
@MainActor
final class AssistantChatStore {
    private struct Payload: Codable {
        var version = 1
        var conversations: [AssistantConversation]
    }

    /// Older talks beyond this many are dropped from a book's file. Archived ones count apart.
    static let keep = 30
    static let keepArchived = 100

    let directory: URL
    private(set) var lastSaveFailed = false

    static func defaultDirectory(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let custom = environment["DDREADER_ASSISTANT_PATH"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !custom.isEmpty {
            return URL(fileURLWithPath: custom, isDirectory: true)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("DDReader/assistant", isDirectory: true)
    }

    init(directory: URL) {
        self.directory = directory
    }

    private func placeName(_ fingerprint: String) -> String {
        // A fingerprint is a hex digest; anything else must not reach the path.
        let name = String(fingerprint.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.prefix(80))
        return name.isEmpty ? "unknown" : name
    }

    private func file(_ fingerprint: String) -> URL {
        directory.appendingPathComponent(placeName(fingerprint) + ".json")
    }

    private func imagesDirectory(for fingerprint: String) -> URL {
        directory.appendingPathComponent("images", isDirectory: true)
            .appendingPathComponent(placeName(fingerprint), isDirectory: true)
    }

    @discardableResult
    func saveImage(_ data: Data, id: UUID, mediaType: String, for fingerprint: String) -> String? {
        let ext = mediaType.lowercased().contains("jpeg") || mediaType.lowercased().contains("jpg") ? "jpg" : "png"
        let fileName = "\(id.uuidString).\(ext)"
        let folder = imagesDirectory(for: fingerprint)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: folder.appendingPathComponent(fileName), options: .atomic)
            return fileName
        } catch {
            return nil
        }
    }

    func imageURL(fileName: String, for fingerprint: String) -> URL? {
        guard !fileName.isEmpty,
              !fileName.contains("/"),
              !fileName.contains("\\"),
              !fileName.contains("..") else { return nil }
        return imagesDirectory(for: fingerprint).appendingPathComponent(fileName)
    }

    func imagePayload(for region: AssistantRegionAttachment, fingerprint: String) -> AssistantImagePayload? {
        guard let fileName = region.fileName,
              let url = imageURL(fileName: fileName, for: fingerprint),
              let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        let ext = url.pathExtension.lowercased()
        let mediaType = (ext == "jpg" || ext == "jpeg") ? "image/jpeg" : "image/png"
        return AssistantImagePayload(data: data, mediaType: mediaType)
    }

    /// Every place that has talks, by its fingerprint.
    func places() -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.map { $0.deletingPathExtension().lastPathComponent }
            // Files set aside have a second extension.
            .filter { !$0.contains(".") }.sorted()
    }

    /// Newest first.
    func load(_ fingerprint: String) -> [AssistantConversation] {
        let url = file(fingerprint)
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let payload = try? decoder.decode(Payload.self, from: data) else {
            // Keep a file this version cannot read instead of writing over it.
            let aside = url.deletingPathExtension().appendingPathExtension("unreadable-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: url, to: aside)
            return []
        }
        return payload.conversations
    }

    func save(_ conversations: [AssistantConversation], for fingerprint: String) {
        var open = 0
        var put = 0
        let kept = conversations.filter { talk in
            guard !talk.messages.isEmpty else { return false }
            if talk.isArchived {
                put += 1
                return put <= Self.keepArchived
            }
            open += 1
            return open <= Self.keep
        }
        let url = file(fingerprint)
        let imagesFolder = imagesDirectory(for: fingerprint)
        if kept.isEmpty {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: imagesFolder)
            return
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(Payload(conversations: kept)).write(to: url, options: .atomic)
            lastSaveFailed = false
            let liveFiles = Set(kept.flatMap(\.messages).compactMap(\.region?.fileName))
            cleanOrphanImages(in: imagesFolder, keeping: liveFiles)
        } catch {
            lastSaveFailed = true
        }
    }

    private func cleanOrphanImages(in folder: URL, keeping: Set<String>) {
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return }
        var remaining = 0
        for item in files {
            if keeping.contains(item.lastPathComponent) {
                remaining += 1
            } else {
                try? FileManager.default.removeItem(at: item)
            }
        }
        if remaining == 0 {
            try? FileManager.default.removeItem(at: folder)
        }
    }
}
