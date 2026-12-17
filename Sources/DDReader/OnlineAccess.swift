import Foundation

/// Features that send anything over the network. Each one is off until the
/// reader turns it on, and the choice is stored only on this Mac.
enum OnlineFeature: String, CaseIterable, Sendable {
    /// Send the looked-up word (never the sentence or the file) to en.wiktionary.org.
    case wiktionaryEtymology

    var title: String {
        switch self {
        case .wiktionaryEtymology: "从维基词典查词源"
        }
    }

    /// Shown once before the feature is turned on.
    var consent: String {
        switch self {
        case .wiktionaryEtymology:
            "打开后，在查词面板切到「词源」时，会把当前查询的单词或短语发送到 en.wiktionary.org。不会发送整句、笔记、PDF 或文件路径。维基词典的内容采用 CC BY-SA 4.0 许可。"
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
