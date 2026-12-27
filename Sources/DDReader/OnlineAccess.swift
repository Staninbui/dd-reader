import Foundation

/// Features that send anything over the network. Each one is off until the
/// reader turns it on, and the choice is stored only on this Mac.
enum OnlineFeature: String, CaseIterable, Sendable {
    /// Send the looked-up word (never the sentence or the file) to en.wiktionary.org.
    case wiktionaryEtymology
    /// Send what is read and asked to the cloud service the reader picked: 问 AI, DD助手 and the
    /// companion alike. One yes for all three.
    case ai = "aiServices"
    /// Send only the DOI or arXiv ID on page 0 to api.crossref.org or export.arxiv.org.
    case citationLookup

    var title: String {
        switch self {
        case .wiktionaryEtymology: tr("从维基词典查词源")
        case .ai: tr("AI（云端服务）")
        case .citationLookup: tr("从 Crossref / arXiv 补全引用信息")
        }
    }

    /// Shown once before the feature is turned on.
    var consent: String {
        switch self {
        case .wiktionaryEtymology:
            tr("打开后，在查词面板切到「词源」时，会把当前查询的单词或短语发送到 en.wiktionary.org。不会发送整句、笔记、PDF 或文件路径。维基词典的内容采用 CC BY-SA 4.0 许可。")
        case .ai:
            tr("打开后，AI 可以用你选的云端服务回答。「问 AI」、DD助手和读书精灵都算在内，只问这一次。会发送：\n\n· 问 AI：你点它时，选中的文字和同一页前后各约 \(ExplainRequest.contextLimit) 字原文。\n· DD助手：你提问时，你的问题和前面的对话、书名、当前这一页的文字、选中的文字和有关的几条记忆。为了回答，它可能再读这本书的别的页，或者翻你的笔记、便签和文本框。在书库里还会用到文件的数量、书名、作者、合集、进度和开头约 240 字。\n· 读书精灵：你和精灵说话时，当前这一页的文字（约 \(CompanionContext.pageLimit(local: false)) 字以内）、选中的文字、页码、最近几轮对话，以及「关于你的记忆」里有关的几条。精灵主动搭话时也会发送，可以在精灵的右键菜单里关掉。\n\n填 key 和选模型时，会向填过 key 的服务要一次模型列表。不会发送 PDF 文件、文件路径，也不会发送密码。key 只交给它自己的服务。费用由你的服务账户承担，回答可能出错。本机模型不需要打开这个开关。")
        case .citationLookup:
            tr("打开后，在复制引文或 BibTeX 时，如果论文首页含有 DOI 或 arXiv 编号，会把该编号分别发送到 api.crossref.org 或 export.arxiv.org 补全作者、年份、期刊和标题。不会发送 PDF 内容、引文选区、笔记或文件路径。")
        }
    }
}

/// What uses the AI service. Before 问 AI became the one way in, each had a switch of its own,
/// stored under these names.
enum AIUse: String, CaseIterable, Sendable {
    /// The selected text and a little of the same page.
    case explanation = "aiExplanation"
    /// The page on screen and the chat, also when the companion speaks up by itself.
    case companion = "readingCompanion"
    /// The page, pages it looks up, notes, sticky notes, library titles and the chat. Named anew
    /// whenever it can send something more (the library, then sticky notes and text boxes), so a
    /// yes from before that does not cover it.
    case assistant = "assistantLibraryAndPageNotes"
}

/// The single on/off switch for network features. Later features add a case to
/// `OnlineFeature` and reuse the same storage and observers.
@MainActor
final class OnlineAccess {
    static let shared = OnlineAccess(storageURL: OnlineAccess.defaultStorageURL())

    private struct Payload: Codable {
        var version = 1
        var enabled: [String]
    }

    private let storageURL: URL
    private var enabled: Set<OnlineFeature> = []
    /// What the reader agreed to when each use of the AI had its own switch. It goes on covering
    /// just that use, until the one switch is turned on or off.
    private var earlier: Set<AIUse> = []
    private var observers: [@MainActor () -> Void] = []
    private(set) var lastSaveFailed = false

    static func defaultStorageURL(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let custom = environment["DDREADER_ONLINE_ACCESS_PATH"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !custom.isEmpty {
            return URL(fileURLWithPath: custom)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("DDReader/online-access.json")
    }

    init(storageURL: URL) {
        self.storageURL = storageURL
        load()
    }

    func isEnabled(_ feature: OnlineFeature) -> Bool { enabled.contains(feature) }

    /// Whether this use of the AI may go to a cloud service.
    func allows(_ use: AIUse) -> Bool { enabled.contains(.ai) || earlier.contains(use) }

    /// An earlier yes covers a part of the AI features and not the rest.
    var allowsPartOfAI: Bool { !enabled.contains(.ai) && !earlier.isEmpty }

    func setEnabled(_ feature: OnlineFeature, _ on: Bool) {
        guard isEnabled(feature) != on || (feature == .ai && !earlier.isEmpty) else { return }
        if on { enabled.insert(feature) } else { enabled.remove(feature) }
        if feature == .ai { earlier = [] }
        save()
        for observer in observers { observer() }
    }

    func addObserver(_ observer: @escaping @MainActor () -> Void) {
        observers.append(observer)
    }

    // A missing or unreadable file means every feature stays off.
    private func load() {
        guard let data = try? Data(contentsOf: storageURL),
              let payload = try? JSONDecoder().decode(Payload.self, from: data) else {
            enabled = []
            earlier = []
            return
        }
        enabled = Set(payload.enabled.compactMap(OnlineFeature.init(rawValue:)))
        earlier = enabled.contains(.ai) ? [] : Set(payload.enabled.compactMap(AIUse.init(rawValue:)))
        // A yes to each of the three is a yes to all of it; one or two of them are not.
        if earlier.count == AIUse.allCases.count {
            enabled.insert(.ai)
            earlier = []
        }
    }

    private func save() {
        let payload = Payload(enabled: OnlineFeature.allCases.filter(enabled.contains).map(\.rawValue)
                              + AIUse.allCases.filter(earlier.contains).map(\.rawValue))
        do {
            try FileManager.default.createDirectory(at: storageURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(payload)
            try data.write(to: storageURL, options: .atomic)
            lastSaveFailed = false
        } catch {
            lastSaveFailed = true
        }
    }
}
