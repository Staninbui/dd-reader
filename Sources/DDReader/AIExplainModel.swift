import Foundation

/// One AI explanation at a time, for the current selection. Nothing is sent until
/// the reader presses the button; a new selection cancels the request in flight.
@MainActor
final class AIExplainModel {
    enum State: Equatable {
        /// No model has been picked, or its key is missing.
        case needsSetup(String)
        /// A cloud service is set up, but the reader has not allowed it.
        case needsConsent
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
    private var generation: UInt64 = 0
    private(set) var state = State.needsConsent { didSet { if state != oldValue { onChange?() } } }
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
        return isLocal ? tr("本机 · \(model)") : "\(model) · \(endpoint.host ?? "")"
    }

    var host: String { settings.endpoint?.host ?? "" }

    /// The service runs on this Mac: nothing leaves it and there is no per-query cost.
    var isLocal: Bool { settings.endpoint.map(AIEndpoint.isLocal) ?? false }

    /// A new selection, or nil when the panel has none. Never sends anything.
    /// When only the book's glossary changes for the same passage, keep any active or
    /// finished explanation so the card does not lose its answer; the updated glossary
    /// takes effect on the next explanation.
    func prepare(_ request: ExplainRequest?) {
        guard request != self.request else { return }
        if let request, let current = self.request, request.samePassage(as: current) {
            self.request = request
            onChange?()
            return
        }
        generation &+= 1
        pending?.cancel()
        pending = nil
        self.request = request
        state = availability()
    }

    func cancel() {
        generation &+= 1
        pending?.cancel()
        pending = nil
        state = availability()
    }

    @discardableResult
    func explain() -> Task<Void, Never>? {
        generation &+= 1
        pending?.cancel()
        pending = nil
        guard let request else { return nil }
        let available = availability(withKey: true)
        guard available == .ready, let endpoint = settings.endpoint,
              let model = settings.settings?.model else {
            state = available
            return nil
        }
        // A model on this Mac never gets a key, so the Keychain is not touched for it.
        let key: String?
        if AIEndpoint.isLocal(endpoint) {
            key = nil
        } else {
            let saved: String?
            do {
                saved = try keys.loadKey(account: AIEndpoint.keyAccount(for: endpoint))
            } catch {
                state = .failed(AIError.keychain.message)
                return nil
            }
            guard let saved, !saved.isEmpty else {
                state = .needsSetup(AIError.missingKey.message)
                return nil
            }
            key = saved
        }
        let id = generation
        state = .explaining
        let task = Task { [weak self, explainer] in
            let outcome: Result<String, any Error>
            do {
                outcome = .success(try await explainer.explain(request, endpoint: endpoint, model: model, key: key))
            } catch {
                outcome = .failure(error)
            }
            // A newer selection or a cancel owns the panel now.
            guard !Task.isCancelled, let self, self.generation == id,
                  self.request?.samePassage(as: request) == true else { return }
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
        let available = availability()
        switch state {
        case .explaining, .result:
            // Turning the feature off or changing the service stops and clears the answer.
            if available != .ready {
                generation &+= 1
                pending?.cancel()
                pending = nil
                state = available
            }
        default:
            state = available
        }
    }

    /// A local service needs no internet switch, since nothing leaves the Mac. A cloud service
    /// needs the reader's yes. The key is looked for only when the reader asks, so that selecting
    /// text never touches the Keychain.
    private func availability(withKey: Bool = false) -> State {
        guard let current = settings.settings else {
            return .needsSetup(tr("还没有选 AI 模型。选一次，「问 AI」、DD助手和读书精灵就都能用。"))
        }
        if current.model.isEmpty { return .needsSetup(AIError.missingModel.message) }
        let endpoint: URL
        do {
            endpoint = try AIEndpoint.chatURL(from: current.baseURL)
        } catch let error as AIError {
            return .needsSetup(error.message)
        } catch {
            return .needsSetup(AIError.invalidBaseURL.message)
        }
        if AIEndpoint.isLocal(endpoint) || online.allows(.explanation) { return .ready }
        // Without a key a yes would be of no use yet, so that comes first.
        if withKey, !keys.hasKey(account: AIEndpoint.keyAccount(for: endpoint)) {
            return .needsSetup(AIError.missingKey.message)
        }
        return .needsConsent
    }
}
