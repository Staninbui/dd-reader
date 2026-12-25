import Foundation

/// The services and models DD助手 can use, and the one it uses now. It follows the model of
/// AI 解释 until the reader picks one for it here, so a choice in the panel never moves the
/// other features to another service.
@MainActor
final class AssistantModels {
    struct Service: Equatable, Sendable {
        let title: String
        let baseURL: String
        /// Used when the service offers it. Empty when there is no sensible first choice.
        var suggested = ""
        /// Where the reader makes a key, on the service's own site.
        var keyPage: String?

        var isLocal: Bool { AIServiceSettings(baseURL: baseURL, model: "").isLocal }
        var host: String { (try? AIEndpoint.chatURL(from: baseURL))?.host ?? baseURL }
    }

    enum Listing: Equatable, Sendable {
        case loading
        case ready([String])
        case failed(String)
    }

    enum Connection: Equatable, Sendable {
        case ready
        /// The key works, but the reader has to say which model.
        case pickModel
        case failed(String)
    }

    /// The reader's own choice for DD助手, next to the settings of AI 解释.
    static let ownChoice = AISettingsStore(storageURL: ownChoiceURL())

    static func ownChoiceURL(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let custom = environment["DDREADER_ASSISTANT_MODEL_PATH"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !custom.isEmpty {
            return URL(fileURLWithPath: custom)
        }
        return AISettingsStore.defaultStorageURL(environment: environment).deletingLastPathComponent()
            .appendingPathComponent("assistant-model.json")
    }

    static let cloud: [Service] = zip(AIServiceSettings.cloudPresets, [
        "https://platform.deepseek.com/api_keys", "https://platform.openai.com/api-keys", "https://openrouter.ai/settings/keys"
    ]).map { Service(title: $0.title, baseURL: $0.settings.baseURL, suggested: $0.settings.model, keyPage: $1) }

    private let shared: AISettingsStore
    private let own: AISettingsStore
    private let keys: any AIKeyStore
    private let online: OnlineAccess
    private let catalog: AIModelCatalog
    private let probe: AIModelCatalog
    private var listings: [String: Listing] = [:]
    private(set) var localServers: [LocalServer] = []
    private(set) var searchedLocal = false
    /// Whether a host has a key, remembered so that drawing the panel does not ask the Keychain.
    private var keyKnown: [String: Bool] = [:]
    private var refreshing: Task<Void, Never>?
    var onChange: (() -> Void)?

    init(shared: AISettingsStore, own: AISettingsStore, keys: any AIKeyStore, online: OnlineAccess,
         catalog: AIModelCatalog = AIModelCatalog(),
         probe: AIModelCatalog = AIModelCatalog(transport: URLSessionAITransport(timeout: 2))) {
        self.shared = shared
        self.own = own
        self.keys = keys
        self.online = online
        self.catalog = catalog
        self.probe = probe
        for store in [shared, own] {
            store.addObserver { [weak self] in
                self?.keyKnown = [:]
                self?.onChange?()
            }
        }
    }

    // MARK: Now

    private var active: AISettingsStore { own.settings == nil ? shared : own }
    var endpoint: URL? { active.endpoint }
    var model: String? { active.settings?.model }
    var baseURL: String? { active.settings?.baseURL }
    /// The reader picked a model for DD助手 alone.
    var hasOwnChoice: Bool { own.settings != nil }

    var service: Service? {
        guard let base = baseURL else { return nil }
        return services.first { Self.same($0.baseURL, base) }
    }

    func hasKey(_ base: String) -> Bool {
        guard let endpoint = try? AIEndpoint.chatURL(from: base) else { return false }
        if AIEndpoint.isLocal(endpoint) { return true }
        let account = AIEndpoint.keyAccount(for: endpoint)
        if let known = keyKnown[account] { return known }
        let has = keys.hasKey(account: account)
        keyKnown[account] = has
        return has
    }

    func forgetWhatIsKnownAboutKeys() { keyKnown = [:] }

    /// Two spellings of one address: `https://api.deepseek.com` and `https://api.deepseek.com/`.
    static func same(_ one: String, _ other: String) -> Bool {
        guard let first = try? AIEndpoint.chatURL(from: one), let second = try? AIEndpoint.chatURL(from: other) else {
            return one == other
        }
        return first == second
    }

    /// Every service worth showing: this Mac's first, then the well-known ones, then one typed by hand.
    var services: [Service] {
        var out = localServers.map { Service(title: "\($0.name) · 本机", baseURL: $0.baseURL, suggested: $0.models.first ?? "") }
        out += Self.cloud
        for settings in [own.settings, shared.settings].compactMap({ $0 })
        where !settings.baseURL.isEmpty && !out.contains(where: { Self.same($0.baseURL, settings.baseURL) }) {
            let endpoint = try? AIEndpoint.chatURL(from: settings.baseURL)
            let title = endpoint.map(CompanionSendPreview.serviceName(for:)) ?? settings.baseURL
            out.append(Service(title: title, baseURL: settings.baseURL, suggested: settings.model))
        }
        return out
    }

    func listing(_ service: Service) -> Listing? {
        if let server = localServers.first(where: { Self.same($0.baseURL, service.baseURL) }) {
            return .ready(Self.chatOnly(server.models))
        }
        return listings[service.baseURL]
    }

    // MARK: Choosing

    func choose(_ base: String, _ model: String) {
        let value = AIServiceSettings(baseURL: base, model: model)
        // With nothing set up yet the first choice serves the whole app.
        if shared.settings == nil, own.settings == nil {
            shared.save(value)
        } else if let known = shared.settings, Self.same(known.baseURL, base), known.model == model {
            own.clear()
        } else {
            own.save(value)
        }
    }

    /// Back to the model of AI 解释.
    func follow() { own.clear() }

    // MARK: Looking

    /// Finds the model servers of this Mac and the models of the service in use. A cloud service is
    /// asked only when the reader has allowed DD助手 to use it and gave a key.
    func refresh() {
        guard refreshing == nil else { return }
        let base = baseURL
        refreshing = Task { [weak self] in
            await self?.findLocal()
            guard let self else { return }
            if let base, let service = self.services.first(where: { Self.same($0.baseURL, base) }) { await self.list(service) }
            self.refreshing = nil
        }
    }

    func findLocal() async {
        localServers = await probe.detectLocalServers()
        searchedLocal = true
        onChange?()
    }

    /// Reads the models of a service once; `ready` lists are kept until the app quits.
    func list(_ service: Service) async {
        if case .ready = listing(service) { return }
        if listings[service.baseURL] == .loading { return }
        guard service.isLocal || (online.isEnabled(.assistant) && hasKey(service.baseURL)) else { return }
        listings[service.baseURL] = .loading
        onChange?()
        do {
            var key: String?
            if !service.isLocal {
                key = try keys.loadKey(account: AIEndpoint.keyAccount(for: AIEndpoint.chatURL(from: service.baseURL)))
            }
            listings[service.baseURL] = .ready(Self.chatOnly(try await catalog.models(base: service.baseURL, key: key)))
        } catch {
            listings[service.baseURL] = .failed((error as? AIError)?.message ?? AIError.keychain.message)
        }
        onChange?()
    }

    /// Tries a key by asking for the list of models, which costs nothing, and keeps it only when
    /// the service takes it. The reader has already agreed to use a cloud service.
    func connect(_ service: Service, key raw: String) async -> Connection {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return .failed("先把 key 粘贴进来。") }
        let endpoint: URL
        do {
            endpoint = try AIEndpoint.chatURL(from: service.baseURL)
        } catch {
            return .failed((error as? AIError ?? .invalidBaseURL).message)
        }
        var names: [String]?
        do {
            names = Self.chatOnly(try await catalog.models(base: service.baseURL, key: key))
        } catch AIError.unauthorized {
            return .failed("\(service.title) 不认这个 key，没有保存。看看是不是少复制了几位，或者已经停用。")
        } catch AIError.offline {
            return .failed("连不上 \(service.title)，没有保存。检查一下网络再试。")
        } catch {
            // The key may still be good: some services do not list their models.
            names = nil
        }
        // The reader closed the card while the service was being asked.
        guard !Task.isCancelled else { return .failed("") }
        do {
            try keys.saveKey(key, account: AIEndpoint.keyAccount(for: endpoint))
        } catch {
            return .failed("key 没能存进钥匙串，请再试一次。")
        }
        keyKnown = [:]
        if let names { listings[service.baseURL] = .ready(names) }
        guard let model = Self.firstChoice(service, among: names ?? []) else {
            onChange?()
            return names?.isEmpty == false ? .pickModel : .failed("key 存好了，但没拿到模型列表。在「AI 解释设置」里填上模型名称就能用。")
        }
        choose(service.baseURL, model)
        onChange?()
        return .ready
    }

    static func firstChoice(_ service: Service, among names: [String]) -> String? {
        if names.isEmpty { return service.suggested.isEmpty ? nil : service.suggested }
        if names.contains(service.suggested) { return service.suggested }
        return names.count <= 5 ? names.first : nil
    }

    /// Services list everything they run; a panel for talking needs only what can talk.
    static func chatOnly(_ names: [String]) -> [String] {
        let others = ["whisper", "tts", "dall-e", "image", "audio", "realtime", "transcribe", "moderation", "sora",
                      "babbage", "davinci", "embed", "rerank", "instruct-0914"]
        return names.filter { name in !others.contains { name.lowercased().contains($0) } }
    }

    /// A long list by vendor (`openai/…`), a short one as it is.
    static func groups(_ names: [String]) -> [(vendor: String, models: [String])] {
        guard names.count > 25, names.filter({ $0.contains("/") }).count * 2 > names.count else { return [("", names)] }
        var out: [(vendor: String, models: [String])] = []
        for name in names {
            let vendor = name.split(separator: "/").first.map(String.init) ?? name
            if let at = out.firstIndex(where: { $0.vendor == vendor }) {
                out[at].models.append(name)
            } else {
                out.append((vendor, [name]))
            }
        }
        return out
    }
}
