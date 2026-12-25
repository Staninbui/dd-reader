import Foundation

/// Features that send anything over the network. Each one is off until the
/// reader turns it on, and the choice is stored only on this Mac.
enum OnlineFeature: String, CaseIterable, Sendable {
    /// Send the looked-up word (never the sentence or the file) to en.wiktionary.org.
    case wiktionaryEtymology
    /// Send the selected text and a little of the same page to the AI service the reader set up.
    case aiExplanation
    /// Send the page on screen and the chat to the AI service when chatting with the companion.
    case readingCompanion
    /// Send the page, pages it looks up, library titles and the chat to the AI service when asking
    /// DD助手. Named anew whenever it can send something more (the library, then sticky notes and
    /// text boxes), so an earlier yes does not cover it.
    case assistant = "assistantLibraryAndPageNotes"

    var title: String {
        switch self {
        case .wiktionaryEtymology: tr("从维基词典查词源")
        case .aiExplanation: tr("AI 解释（云端服务）")
        case .readingCompanion: tr("读书精灵聊天（云端服务）")
        case .assistant: tr("DD助手（云端服务）")
        }
    }

    /// Shown once before the feature is turned on.
    var consent: String {
        switch self {
        case .wiktionaryEtymology:
            tr("打开后，在查词面板切到「词源」时，会把当前查询的单词或短语发送到 en.wiktionary.org。不会发送整句、笔记、PDF 或文件路径。维基词典的内容采用 CC BY-SA 4.0 许可。")
        case .aiExplanation:
            tr("打开后，可以用云端服务做 AI 解释。只有你点「AI 解释」时，才会把选中的文字和同一页前后各约 \(ExplainRequest.contextLimit) 字原文发送到你在「AI 解释设置」里填写的服务。不会发送文件名、路径、笔记或其他页面。费用由你的服务账户承担，AI 的解释可能出错。本机模型不需要打开这个开关。")
        case .readingCompanion:
            tr("打开后，读书精灵可以用你在「AI 解释设置」里填写的云端服务聊天。你和精灵说话时，以及精灵主动搭话时，会发送当前这一页的文字（约 \(CompanionContext.pageLimit(local: false)) 字以内）、选中的文字、页码、最近几轮对话，以及「关于你的记忆」里和你们聊的事有关的几条。不会发送文件名、路径或笔记。主动搭话可以在精灵的右键菜单里关掉。费用由你的服务账户承担，精灵说的话可能出错。本机模型不需要打开这个开关。")
        case .assistant:
            tr("打开后，DD助手可以用你选的云端服务回答。只有你提问时才会发送：你的问题和前面的对话、书名、当前这一页的文字、选中的文字，以及和问题有关的几条记忆。为了回答，它可能再读这本书的别的页，或者翻你的笔记、便签和文本框，读到的内容也会发过去。在书库里提问时，会发送书库里有多少份文件、最近读的几本的书名和进度；它找书时，还会看到找到的那几本的作者、合集和开头约 240 字。输入框里的「第几页」「整篇」「我的笔记」「书库」可以分别关掉。填 key 和选模型时，会向填过 key 的服务要一次模型列表。不会发送 PDF 文件、文件路径，也不会发送密码和 key。费用由你的服务账户承担，长对话和搜全书会多花一些，回答可能出错。本机模型不需要打开这个开关。")
        }
    }
}

/// The single on/off switch for network features. Later features (AI reading)
/// add a case to `OnlineFeature` and reuse the same storage and observers.
@MainActor
final class OnlineAccess {
    static let shared = OnlineAccess(storageURL: OnlineAccess.defaultStorageURL())

    private struct Payload: Codable {
        var version = 1
        var enabled: [String]
    }

    private let storageURL: URL
    private var enabled: Set<OnlineFeature> = []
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

    func setEnabled(_ feature: OnlineFeature, _ on: Bool) {
        guard isEnabled(feature) != on else { return }
        if on { enabled.insert(feature) } else { enabled.remove(feature) }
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
            return
        }
        enabled = Set(payload.enabled.compactMap(OnlineFeature.init(rawValue:)))
    }

    private func save() {
        let payload = Payload(enabled: OnlineFeature.allCases.filter(enabled.contains).map(\.rawValue))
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
