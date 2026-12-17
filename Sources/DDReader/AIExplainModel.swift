import Foundation

/// One AI explanation at a time, for the current selection. Nothing is sent until
/// the reader presses the button; a new selection cancels the request in flight.
@MainActor
final class AIExplainModel {
    enum State: Equatable {
        /// The feature is off: the panel row stays hidden.
        case off
        /// The feature is on but the service is not set up yet.
        case needsSetup(String)
        /// Ready to send the current selection.
        case ready
        case explaining
        case result(String)
        case failed(String)
    }

    private let explainer: any AIExplaining
    private let settings: AISettingsStore
    private let keys: any AIKeyStore
    private let online: OnlineAccess
    private(set) var request: ExplainRequest?
    private(set) var pending: Task<Void, Never>?
    private(set) var state = State.off { didSet { if state != oldValue { onChange?() } } }
    var onChange: (() -> Void)?

    init(explainer: any AIExplaining = OpenAICompatibleExplainer(),
         settings: AISettingsStore = .shared,
         keys: any AIKeyStore = KeychainAIKeyStore(),
         online: OnlineAccess = .shared) {
        self.explainer = explainer
        self.settings = settings
        self.keys = keys
        self.online = online
        online.addObserver { [weak self] in self?.refreshAvailability() }
        settings.addObserver { [weak self] in self?.refreshAvailability() }
        refreshAvailability()
    }

    /// Host and model shown next to the answer, so it is never mistaken for the dictionary.
    var serviceLabel: String {
        guard let endpoint = settings.endpoint, let model = settings.settings?.model else { return "" }
        return "\(model) · \(endpoint.host ?? "")"
    }

    var host: String { settings.endpoint?.host ?? "" }

    /// A new selection, or nil when the panel has none. Never sends anything.
    func prepare(_ request: ExplainRequest?) {
        guard request != self.request else { return }
        pending?.cancel()
        pending = nil
        self.request = request
        state = availability()
    }

    func cancel() {
        pending?.cancel()
        pending = nil
        state = availability()
    }

    @discardableResult
    func explain() -> Task<Void, Never>? {
        pending?.cancel()
        pending = nil
        guard let request else { return nil }
        let available = availability()
        guard available == .ready, let endpoint = settings.endpoint,
              let model = settings.settings?.model else {
            state = available
            return nil
        }
        let key: String?
        do {
            key = try keys.loadKey(account: AIEndpoint.keyAccount(for: endpoint))
        } catch {
            state = .failed(AIError.keychain.message)
            return nil
        }
        if (key ?? "").isEmpty && !AIEndpoint.isLocal(endpoint) {
            state = .failed(AIError.missingKey.message)
            return nil
        }
        state = .explaining
        let task = Task { [weak self, explainer] in
            let outcome: Result<String, any Error>
            do {
                outcome = .success(try await explainer.explain(request, endpoint: endpoint, model: model, key: key))
            } catch {
                outcome = .failure(error)
            }
            // A newer selection or a cancel owns the panel now.
            guard !Task.isCancelled, let self, self.request == request else { return }
            self.pending = nil
            switch outcome {
            case let .success(text): self.state = .result(text)
            case let .failure(error as AIError): self.state = .failed(error.message)
            case let .failure(error) where error is CancellationError: self.state = self.availability()
            case .failure: self.state = .failed(AIError.malformed.message)
            }
        }
        pending = task
        return task
    }

    private func refreshAvailability() {
        switch state {
        case .explaining, .result:
            // Turning the feature off stops and hides everything at once.
            if !online.isEnabled(.aiExplanation) {
                pending?.cancel()
                pending = nil
                state = .off
            }
        default:
            state = availability()
        }
    }

    private func availability() -> State {
        guard online.isEnabled(.aiExplanation) else { return .off }
        guard let current = settings.settings else {
            return .needsSetup("还没有设置 AI 服务。打开「AI 解释设置」填写服务地址、模型和 API key。")
        }
        if current.model.isEmpty { return .needsSetup(AIError.missingModel.message) }
        do {
            _ = try AIEndpoint.chatURL(from: current.baseURL)
        } catch let error as AIError {
            return .needsSetup(error.message)
        } catch {
            return .needsSetup(AIError.invalidBaseURL.message)
        }
        return .ready
    }
}
