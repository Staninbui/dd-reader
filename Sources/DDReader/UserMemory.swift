import Foundation

/// One thing DD Reader remembers about the reader. The assistant and the reading companion
/// share the same list, so neither has to be told twice.
struct UserMemoryItem: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable {
        /// The reader said "记住…".
        case told
        /// How the reader likes things done.
        case habit
        /// Picked up from the reader's own words in a chat.
        case learned

        var title: String {
            switch self {
            case .told: tr("你让我记的")
            case .habit: tr("做事习惯")
            case .learned: tr("关于你")
            }
        }
    }

    /// Who wrote it down.
    enum Author: String, Codable, Sendable {
        case reader, assistant, companion

        var title: String {
            switch self {
            case .reader: tr("你写的")
            case .assistant: tr("DD助手记下")
            case .companion: tr("精灵记下")
            }
        }
    }

    let id: UUID
    var kind: Kind
    var text: String
    var author: Author
    let createdAt: Date
    var updatedAt: Date
}

/// What must never be kept, whoever asks.
enum UserMemoryRules {
    static let longest = 200

    /// Why `text` is not remembered, or nil when it may be.
    static func refusal(_ text: String) -> String? {
        let folded = Script.simplified(text).folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
        if folded.range(of: #"密码(?!学)|口令|验证码|password|passcode|api key|パスワ[ーｰ]ド|暗証番号"#, options: .regularExpression) != nil {
            return tr("密码和验证码不能记")
        }
        if folded.range(of: #"身份证|护照号|社保号|驾照号|银行卡|信用卡|卡号|passport (no|number)|social security|driver.?s licen[cs]e (no|number)|credit card|パスポート番号|マイナンバー|クレジットカ[ーｰ]ド|\d[\d\s-]{9,}\d"#, options: .regularExpression) != nil {
            return tr("证件和卡号不能记")
        }
        if folded.range(of: #"确诊|诊断为|病历|工资|薪水|存款|欠款|负债|家庭住址|住址|家住|\b(diagnosed|salary|in debt|home address|i live at)\b|診断され|年収|給料|借金|住所"#, options: .regularExpression) != nil {
            return tr("健康、收入和住址这类事不记")
        }
        return nil
    }
}

/// The shared memory, in one file that never leaves this Mac by itself. Only the few items
/// picked for a question go along with it.
@MainActor
final class UserMemoryStore {
    static let shared = UserMemoryStore(storageURL: UserMemoryStore.defaultStorageURL())

    private struct Payload: Codable {
        var version = 1
        var paused = false
        /// Left out by 1.2.0 and before, which means yes.
        var learns: Bool?
        var items: [UserMemoryItem]
    }

    enum Outcome: Equatable {
        case saved(UserMemoryItem)
        case known(UserMemoryItem)
        case refused(String)
    }

    /// How much goes along with one question.
    struct Budget: Sendable {
        let items: Int
        let characters: Int
        static let assistant = Budget(items: 12, characters: 800)
        /// The companion speaks in one or two sentences and needs less.
        static let companion = Budget(items: 6, characters: 300)
    }

    let storageURL: URL
    private(set) var items: [UserMemoryItem] = []
    /// Paused: nothing new is written down and nothing is used.
    private(set) var paused = false
    /// The companion may note what the reader says about themselves, without being told to.
    private(set) var learns = true
    /// What she picked up herself fades: beyond this many, the ones untouched longest go.
    static let learnedLimit = 60
    private(set) var lastSaveFailed = false
    private var observers: [@MainActor () -> Void] = []

    static func defaultStorageURL(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let custom = environment["DDREADER_USER_MEMORY_PATH"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !custom.isEmpty {
            return URL(fileURLWithPath: custom)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("DDReader/user-memory.json")
    }

    init(storageURL: URL) {
        self.storageURL = storageURL
        guard let data = try? Data(contentsOf: storageURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let payload = try? decoder.decode(Payload.self, from: data) {
            items = payload.items
            paused = payload.paused
            learns = payload.learns ?? true
        } else {
            // Written by a newer version or damaged: set it aside instead of writing over it.
            let aside = storageURL.appendingPathExtension("unreadable-\(Int(Date().timeIntervalSince1970))")
            try? FileManager.default.moveItem(at: storageURL, to: aside)
        }
    }

    func addObserver(_ observer: @escaping @MainActor () -> Void) {
        observers.append(observer)
    }

    @discardableResult
    func add(_ raw: String, kind: UserMemoryItem.Kind = .told, author: UserMemoryItem.Author,
             at now: Date = Date()) -> Outcome {
        guard !paused else { return .refused(tr("记忆已经暂停，可以在「关于你的记忆」里打开")) }
        let text = String(ExplainRequest.collapse(raw).prefix(UserMemoryRules.longest))
        guard !text.isEmpty else { return .refused(tr("没有内容可以记")) }
        if let reason = UserMemoryRules.refusal(text) { return .refused(reason) }
        if let known = items.first(where: { $0.text == text }) { return .known(known) }
        let item = UserMemoryItem(id: UUID(), kind: kind, text: text, author: author, createdAt: now, updatedAt: now)
        items.insert(item, at: 0)
        save()
        return .saved(item)
    }

    /// Returns why the new wording was not taken, or nil.
    @discardableResult
    func update(_ id: UUID, text raw: String, at now: Date = Date()) -> String? {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return tr("这一条已经不在了") }
        let text = String(ExplainRequest.collapse(raw).prefix(UserMemoryRules.longest))
        guard !text.isEmpty else { return tr("没有内容可以记") }
        if let reason = UserMemoryRules.refusal(text) { return reason }
        items[index].text = text
        items[index].author = .reader
        items[index].updatedAt = now
        save()
        return nil
    }

    @discardableResult
    func remove(_ id: UUID) -> Bool {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return false }
        items.remove(at: index)
        save()
        return true
    }

    func removeAll() {
        items = []
        save()
    }

    func setPaused(_ value: Bool) {
        guard paused != value else { return }
        paused = value
        save()
    }

    func setLearns(_ value: Bool) {
        guard learns != value else { return }
        learns = value
        save()
    }

    /// Puts back an item exactly as it was.
    func restore(_ item: UserMemoryItem) {
        guard !items.contains(where: { $0.id == item.id || $0.text == item.text }) else { return }
        items.insert(item, at: items.firstIndex { $0.updatedAt <= item.updatedAt } ?? items.endIndex)
        save()
    }

    func dropOldLearned() {
        let learned = items.filter { $0.author == .companion }.sorted { $0.updatedAt > $1.updatedAt }
        guard learned.count > Self.learnedLimit else { return }
        let old = Set(learned.dropFirst(Self.learnedLimit).map(\.id))
        items.removeAll { old.contains($0.id) }
        save()
    }

    /// The items that go along with a question: what shares words with it first, then what
    /// the reader wrote or asked to be remembered, then habits, then the newest, within the budget.
    func pick(for question: String, budget: Budget) -> [UserMemoryItem] {
        guard !paused else { return [] }
        let wanted = Set(AssistantTerms.all(in: question)).subtracting(AssistantTerms.common)
        func weight(_ item: UserMemoryItem) -> Int {
            let shared = wanted.intersection(AssistantTerms.all(in: item.text)).count
            return shared * 10 + (item.author == .reader ? 6 : item.kind == .habit ? 5 : 0)
        }
        let ranked = items.map { ($0, weight($0)) }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.updatedAt > $1.0.updatedAt }
        var left = budget.characters
        var picked: [UserMemoryItem] = []
        for (item, _) in ranked where picked.count < budget.items && item.text.count <= left {
            picked.append(item)
            left -= item.text.count
        }
        return picked
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: storageURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(Payload(paused: paused, learns: learns, items: items)).write(to: storageURL, options: .atomic)
            lastSaveFailed = false
        } catch {
            lastSaveFailed = true
        }
        for observer in observers { observer() }
    }
}

/// How far the reader is in recent books. Not stored a second time: it is read from the
/// reading history whenever it is needed.
enum ReadingProgressMemory {
    static func line(_ record: ReadingRecord) -> String {
        let title = NotionNoteSendPayload.strippedBookName(from: record.displayName)
        return tr("《\(title)》读到第 \(record.location.pageIndex + 1) 页，共 \(record.pageCount) 页")
    }

    static func lines(_ records: [ReadingRecord], limit: Int) -> [String] {
        records.sorted { $0.lastOpenedAt > $1.lastOpenedAt }.prefix(limit).map(line)
    }
}
