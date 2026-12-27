import Foundation

/// The services and models the AI can use, and the one it uses now. There is one choice, for
/// 问 AI, DD助手 and the companion alike. Before, DD助手 could have a model of its own; where one
/// is left from then it goes on using it until the reader picks again, so an update never moves
/// anything to another service by itself.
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

    /// A model picked for DD助手 alone in an earlier version. Nothing is written here any more.
    static let ownChoice = AISettingsStore(storageURL: ownChoiceURL())

    static func ownChoiceURL(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let custom = environment["DDREADER_ASSISTANT_MODEL_PATH"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !custom.isEmpty {
            return URL(fileURLWithPath: custom)
        }
        return AISettingsStore.defaultStorageURL(environment: environment).deletingLastPathComponent()
            .appendingPathComponent("assistant-model.json")
    }

    private static func services(_ presets: [AIServiceSettings.Preset]) -> [Service] {
        presets.map { Service(title: $0.title, baseURL: $0.settings.baseURL, suggested: $0.settings.model, keyPage: $0.keyPage) }
    }

    /// The services on offer: four that take the reader's own key, then the models of this Mac.
    static let cloud = services(AIServiceSettings.cloudPresets)
    static let ollama = Service(title: AIServiceSettings.localServers[0].name, baseURL: AIServiceSettings.localServers[0].baseURL)
    private static let earlier = services(AIServiceSettings.earlierPresets)

    /// Whether the models of this Mac can be used, and if not, what is missing.
    enum LocalState: Equatable, Sendable { case searching, ready, noModels, closed, missing }

    private let shared: AISettingsStore
    private let own: AISettingsStore
    private let keys: any AIKeyStore
    private let online: OnlineAccess
    private let catalog: AIModelCatalog
    private let probe: AIModelCatalog
    private var listings: [String: Listing] = [:]
    private var catalogVision: [String: VisionCapability] = [:]
    private var probedVision: [String: VisionCapability] = [:]
    private var withoutVision: Set<String> = []
    private(set) var localServers: [LocalServer] = []
    private(set) var searchedLocal = false
    /// Whether a host has a key, remembered so that drawing the panel does not ask the Keychain.
    private var keyKnown: [String: Bool] = [:]
    private var refreshing: Task<Void, Never>?
    /// Looks for Ollama on this Mac. Tests say what it finds.
    var findOllamaApp: @MainActor () -> URL? = { AssistantModels.ollamaApp() }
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
    /// 问 AI and the companion use this model too. Not so where an earlier version kept one for DD助手 alone.
    var servesAll: Bool {
        guard let mine = own.settings else { return true }
        guard let other = shared.settings else { return false }
        return mine.model == other.model && Self.same(mine.baseURL, other.baseURL)
    }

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
        func plain(_ url: URL) -> String { url.absoluteString.replacingOccurrences(of: "//localhost:", with: "//127.0.0.1:") }
        return plain(first) == plain(second)
    }

    /// The five on offer, then whatever else the reader set up before: a service with a saved key,
    /// or one whose address was typed by hand, also after another one was picked. Nothing that works is taken away.
    var services: [Service] {
        var out = Self.cloud + [Self.ollama] + Self.earlier.filter { hasKey($0.baseURL) }
        for settings in [own.settings, shared.settings].compactMap({ $0 }) + shared.used
        where !settings.baseURL.isEmpty && !out.contains(where: { Self.same($0.baseURL, settings.baseURL) }) {
            if let known = Self.earlier.first(where: { Self.same($0.baseURL, settings.baseURL) }) {
                out.append(known)
                continue
            }
            let endpoint = try? AIEndpoint.chatURL(from: settings.baseURL)
            out.append(Service(title: endpoint.map(Self.name(of:)) ?? settings.baseURL, baseURL: settings.baseURL,
                               suggested: settings.model))
        }
        return out
    }

    /// `llm.example.org`, or `本机 1234` for another server on this Mac.
    private nonisolated static func name(of endpoint: URL) -> String {
        let name = CompanionSendPreview.serviceName(for: endpoint)
        guard AIEndpoint.isLocal(endpoint), let port = endpoint.port else { return name }
        return "\(name) \(port)"
    }

    var local: LocalState {
        if let server = localServers.first(where: { Self.same($0.baseURL, Self.ollama.baseURL) }) {
            return Self.chatOnly(server.models).isEmpty ? .noModels : .ready
        }
        guard searchedLocal else { return .searching }
        return findOllamaApp() == nil ? .missing : .closed
    }

    /// The app, or the command where someone installed only that.
    static func ollamaApp() -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [URL(fileURLWithPath: "/Applications/Ollama.app"), home.appendingPathComponent("Applications/Ollama.app"),
                URL(fileURLWithPath: "/opt/homebrew/bin/ollama"), URL(fileURLWithPath: "/usr/local/bin/ollama")]
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    func listing(_ service: Service) -> Listing? {
        if let server = localServers.first(where: { Self.same($0.baseURL, service.baseURL) }) {
            return .ready(Self.chatOnly(server.models))
        }
        return listings[service.baseURL]
    }

    // MARK: Choosing

    func choose(_ base: String, _ model: String) {
        if let mine = own.settings { shared.remember(mine) }
        shared.save(AIServiceSettings(baseURL: base, model: model))
        if own.settings != nil { own.clear() }
        Task { [weak self] in await self?.probeVisionIfNeeded(for: base, model: model) }
    }

    // MARK: Vision capability

    static func normalizedServiceID(baseURL: String?, model: String?) -> String? {
        guard let baseURL = baseURL?.trimmingCharacters(in: .whitespacesAndNewlines), !baseURL.isEmpty,
              let model = model?.trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty else { return nil }
        let chat = (try? AIEndpoint.chatURL(from: baseURL))?.absoluteString
            .replacingOccurrences(of: "//localhost:", with: "//127.0.0.1:") ?? baseURL
        return "\(chat)|\(model)"
    }

    func visionCapability(for baseURL: String?, model: String?) -> VisionCapability {
        guard let model = model?.trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty else { return .unknown }
        if let key = Self.normalizedServiceID(baseURL: baseURL, model: model) {
            if withoutVision.contains(key) { return .unsupported }
            if let probed = probedVision[key], probed != .unknown { return probed }
            if let listed = catalogVision[key], listed != .unknown { return listed }
        }
        return Self.classifiedVisionCapability(for: model)
    }

    func probeVisionIfNeeded(for baseURL: String?, model: String?) async {
        guard let baseURL, let model,
              let key = Self.normalizedServiceID(baseURL: baseURL, model: model),
              let chat = try? AIEndpoint.chatURL(from: baseURL), AIEndpoint.isLocal(chat),
              probedVision[key] == nil else { return }
        if let result = await probe.ollamaVisionCapability(base: baseURL, model: model) {
            probedVision[key] = result
            onChange?()
        }
    }

    func markVisionUnsupported(for baseURL: String?, model: String?) {
        guard let key = Self.normalizedServiceID(baseURL: baseURL, model: model) else { return }
        withoutVision.insert(key)
        onChange?()
    }

    private static func classifiedVisionCapability(for rawModel: String) -> VisionCapability {
        let lower = rawModel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let bare = lower.split(separator: "/").last.map(String.init) ?? lower
        let tagFree = bare.split(separator: ":").first.map(String.init) ?? bare

        // 3. Explicit non-vision suffixes & legacy text models
        if tagFree == "fake-text"
            || tagFree.hasPrefix("o1-mini") || tagFree.hasPrefix("o3-mini") || tagFree.hasPrefix("o4-mini")
            || tagFree.hasPrefix("gpt-3.5")
            || tagFree.hasPrefix("text-")
            || tagFree.hasPrefix("claude-2")
            || tagFree.hasPrefix("claude-instant")
            || (tagFree.hasPrefix("gemini-1.0-pro") && !tagFree.contains("vision"))
            || (tagFree.hasPrefix("deepseek-") && !tagFree.contains("-vl") && !tagFree.contains("_vl") && !tagFree.contains("vision")) {
            return .unsupported
        }

        // 4. Explicit vision markers & vision families
        let visionMarkers = ["-vl", "_vl", "vision", "llava", "pixtral", "minicpm-v", "internvl", "molmo",
                             "gemma3", "gemma4", "llama-4", "llama4", "small-3.1", "ministral-3", "omni"]
        if visionMarkers.contains(where: { bare.contains($0) })
            || tagFree.hasPrefix("claude-3") || tagFree.hasPrefix("claude-4") || tagFree.hasPrefix("claude-5")
            || tagFree.hasPrefix("claude-sonnet-") || tagFree.hasPrefix("claude-opus-") || tagFree.hasPrefix("claude-haiku-")
            || tagFree.hasPrefix("gpt-4o") || tagFree.hasPrefix("gpt-4.1") || tagFree.hasPrefix("gpt-4.5")
            || tagFree.hasPrefix("gpt-5") || tagFree.hasPrefix("gpt-6")
            || tagFree.hasPrefix("gpt-4-turbo") || tagFree.hasPrefix("gpt-4-vision") || tagFree.hasPrefix("chatgpt-4o")
            || tagFree == "o1" || tagFree.hasPrefix("o1-")
            || tagFree == "o3" || tagFree.hasPrefix("o3-")
            || tagFree.hasPrefix("o4")
            || tagFree.hasPrefix("gemini-1.5") || tagFree.hasPrefix("gemini-2") || tagFree.hasPrefix("gemini-3")
            || tagFree.hasPrefix("gemini-pro-vision") {
            return .supported
        }

        // 5. Remaining known text-only families & generic -mini variants
        let textFamilies = ["qwen2.5", "qwen2", "qwen3", "llama3.2", "llama3.1", "llama3", "mistral", "codellama", "phi3", "gemma2"]
        if tagFree.hasSuffix("-mini") || tagFree.contains("-mini-")
            || textFamilies.contains(where: { tagFree == $0 || tagFree.hasPrefix("\($0)-") || tagFree.hasPrefix("\($0).") || tagFree.hasPrefix("\($0)_") }) {
            return .unsupported
        }

        // 6. Anything else
        return .unknown
    }

    // MARK: Looking

    /// Finds the models of this Mac and of every service that is set up. A cloud service is asked
    /// only when the reader has allowed it and gave a key for it.
    func refresh() {
        guard refreshing == nil else { return }
        refreshing = Task { [weak self] in
            await self?.findLocal()
            guard let self else { return }
            // The one in use first; the others are there when the reader wants to change.
            let inUse = self.service.map { [$0] } ?? []
            for service in inUse + self.services.filter({ !inUse.contains($0) }) where !Self.same(service.baseURL, Self.ollama.baseURL) {
                await self.list(service)
            }
            self.refreshing = nil
        }
    }

    func findLocal() async {
        localServers = await probe.detectLocalServers()
        searchedLocal = true
        onChange?()
        await probeVisionIfNeeded(for: baseURL, model: model)
    }

    /// Reads the models of a service once; `ready` lists are kept until the app quits.
    func list(_ service: Service) async {
        if case .ready = listing(service) { return }
        if listings[service.baseURL] == .loading { return }
        guard service.isLocal || (online.allows(.assistant) && hasKey(service.baseURL)) else { return }
        listings[service.baseURL] = .loading
        onChange?()
        do {
            var key: String?
            if !service.isLocal {
                key = try keys.loadKey(account: AIEndpoint.keyAccount(for: AIEndpoint.chatURL(from: service.baseURL)))
            }
            let infos = try await catalog.modelsWithCapabilities(base: service.baseURL, key: key)
            for info in infos where info.vision != .unknown {
                if let id = Self.normalizedServiceID(baseURL: service.baseURL, model: info.name) {
                    catalogVision[id] = info.vision
                }
            }
            listings[service.baseURL] = .ready(Self.chatOnly(infos.map(\.name)))
        } catch {
            listings[service.baseURL] = .failed((error as? AIError)?.message ?? AIError.keychain.message)
        }
        onChange?()
    }

    /// Tries a key by asking for the list of models, which costs nothing, and keeps it only when
    /// the service takes it. The reader has already agreed to use a cloud service.
    func connect(_ service: Service, key raw: String) async -> Connection {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return .failed(tr("先把 key 粘贴进来。")) }
        let endpoint: URL
        do {
            endpoint = try AIEndpoint.chatURL(from: service.baseURL)
        } catch {
            return .failed((error as? AIError ?? .invalidBaseURL).message)
        }
        var names: [String]?
        do {
            try await catalog.check(base: service.baseURL, key: key)
            names = Self.chatOnly(try await catalog.models(base: service.baseURL, key: key))
        } catch AIError.unauthorized, AIError.badRequest {
            // Gemini answers 400 to a key it does not know.
            return .failed(tr("\(service.title) 不认这个 key，没有保存。看看是不是少复制了几位，或者已经停用。"))
        } catch AIError.offline {
            return .failed(tr("连不上 \(service.title)，没有保存。检查一下网络再试。"))
        } catch {
            // The key may still be good: some services do not list their models.
            names = nil
        }
        // The reader closed the card while the service was being asked.
        guard !Task.isCancelled else { return .failed("") }
        do {
            try keys.saveKey(key, account: AIEndpoint.keyAccount(for: endpoint))
        } catch {
            return .failed(tr("key 没能存进钥匙串，请再试一次。"))
        }
        keyKnown = [:]
        if let names { listings[service.baseURL] = .ready(names) }
        guard let model = Self.firstChoice(service, among: names ?? []) else {
            onChange?()
            return names?.isEmpty == false ? .pickModel : .failed(tr("key 存好了，但没拿到模型列表。在「AI 设置」里填上模型名称就能用。"))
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
                      "babbage", "davinci", "embed", "rerank", "instruct-0914", "gpt-live", "-live-", "imagen", "veo-", "lyria", "aqa",
                      "robotics", "computer-use", "deep-research"]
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
