import Foundation

@MainActor
final class NotionConnectionController {
    enum ConnectionState: Equatable, Sendable {
        case disconnected
        case connecting
        case connected
        case needsReconnect
    }

    fileprivate enum KeychainLoadOutcome: Sendable {
        case token(String)
        case missing
        case timedOut
        case failed
        case cancelled
    }

    private let client: any NotionReadOnlyClientProtocol
    private let credentials: any NotionCredentialStore
    let configStore: NotionConfigStore
    let keychainTimeout: TimeInterval

    private(set) var state: ConnectionState = .disconnected
    private(set) var workspace: NotionWorkspaceInfo?
    private(set) var selectedTarget: NotionTarget?
    private(set) var searchResults: [NotionTarget] = []
    private(set) var nextCursor: String?
    private(set) var hasMoreTargets: Bool = false
    private(set) var isSearchingTargets: Bool = false
    private(set) var feedback: NotionUserFeedback = .disconnected

    private var generation: UInt64 = 0
    private var searchGeneration: UInt64 = 0
    private var currentSearchQuery: String = ""
    private var activeConnectTask: Task<Void, Never>?
    private var activeSearchTask: Task<Void, Never>?
    private var activeVerifyTargetTask: Task<Void, Never>?

    var onChange: (() -> Void)?
    private var observers: [@MainActor () -> Void] = []

    func addObserver(_ observer: @escaping @MainActor () -> Void) {
        observers.append(observer)
    }

    private func notifyChange() {
        onChange?()
        for obs in observers { obs() }
    }

    init(client: any NotionReadOnlyClientProtocol = NotionReadOnlyClient(),
         credentials: any NotionCredentialStore = KeychainNotionCredentialStore(),
         configStore: NotionConfigStore = NotionConfigStore(),
         keychainTimeout: TimeInterval = 5.0) {
        self.client = client
        self.credentials = credentials
        self.configStore = configStore
        self.keychainTimeout = max(0.05, keychainTimeout)
    }

    /// Loads ONLY non-sensitive local config at app launch (F14-A).
    /// NEVER accesses macOS Keychain on the main thread during startup.
    func loadSavedState() {
        configStore.load()
        if let issue = configStore.lastLoadIssue {
            state = .disconnected
            workspace = nil
            selectedTarget = nil
            feedback = NotionUserFeedback(
                category: .disconnected,
                title: tr("未连接"),
                message: issue.message,
                nextStep: tr("请重新输入个人集成令牌并连接，不影响本地阅读与笔记。")
            )
            notifyChange()
            return
        }
        if let ws = configStore.config.workspace {
            workspace = ws
            selectedTarget = configStore.config.selectedTarget
            state = .connected
            feedback = .connected(workspaceName: ws.workspaceName)
        } else {
            workspace = nil
            selectedTarget = nil
            state = .disconnected
            feedback = .disconnected
        }
        notifyChange()
    }

    /// Verifies a user-provided personal integration token via read-only GET /v1/users/me.
    /// Token is saved to Keychain ONLY after verification succeeds AND generation still matches.
    func connect(token rawToken: String) async {
        let token = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            feedback = NotionUserFeedback(
                category: .invalidCredentials,
                title: tr("请输入令牌"),
                message: tr("集成令牌为空，未发起连接请求。"),
                nextStep: tr("请粘贴个人集成令牌后再点击「连接并检查」。")
            )
            notifyChange()
            return
        }

        generation &+= 1
        let opGen = generation
        cancelInFlightTasks()

        let priorState = state
        state = .connecting
        feedback = .connecting
        notifyChange()

        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            do {
                let ws = try await self.client.verifyConnection(token: token)
                guard !Task.isCancelled, self.generation == opGen else { return }
                try await Self.saveTokenOffMainThread(store: self.credentials, token: token)
                guard !Task.isCancelled, self.generation == opGen else {
                    try? self.credentials.deleteToken()
                    return
                }
                let previousBot = self.configStore.config.workspace?.botID
                let preservedTarget = (previousBot == ws.botID) ? self.configStore.config.selectedTarget : nil
                self.workspace = ws
                self.selectedTarget = preservedTarget
                self.state = .connected
                self.feedback = .connected(workspaceName: ws.workspaceName)
                self.configStore.save(NotionConfig(
                    version: NotionConfig.currentVersion,
                    workspace: ws,
                    selectedTarget: preservedTarget,
                    dataSourceMappings: self.configStore.config.dataSourceMappings,
                    cachedSchemas: self.configStore.config.cachedSchemas
                ))
                self.notifyChange()
                await self.searchTargetsInternal(
                    query: "",
                    startCursor: nil,
                    append: false,
                    expectedConnectionGen: opGen,
                    preloadedToken: token
                )
            } catch let err as NotionClientError {
                guard !Task.isCancelled, self.generation == opGen else { return }
                self.handleConnectFailure(err, isSavedTokenRecheck: false, priorState: priorState)
            } catch {
                guard !Task.isCancelled, self.generation == opGen else { return }
                self.handleConnectFailure(.networkUnavailableOrTimeout(isTimeout: false),
                                          isSavedTokenRecheck: false,
                                          priorState: priorState)
            }
        }
        activeConnectTask = task
        await task.value
    }

    /// Re-verifies the currently saved Keychain token off the main thread without exposing it in UI.
    /// Does not touch Keychain when no workspace is configured.
    func recheckSavedConnection() async {
        guard workspace != nil else {
            state = .disconnected
            feedback = .disconnected
            notifyChange()
            return
        }

        generation &+= 1
        let opGen = generation
        cancelInFlightTasks()

        let priorState = state
        state = .connecting
        notifyChange()

        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            guard let token = await self.resolveSavedToken(expectedGen: opGen, priorState: priorState) else {
                return
            }
            guard !Task.isCancelled, self.generation == opGen else { return }

            self.feedback = .connecting
            self.notifyChange()

            do {
                let ws = try await self.client.verifyConnection(token: token)
                guard !Task.isCancelled, self.generation == opGen else { return }
                let previousBot = self.configStore.config.workspace?.botID
                let preservedTarget = (previousBot == ws.botID) ? self.configStore.config.selectedTarget : nil
                self.workspace = ws
                self.selectedTarget = preservedTarget
                self.state = .connected
                self.feedback = .connected(workspaceName: ws.workspaceName)
                self.configStore.save(NotionConfig(
                    version: NotionConfig.currentVersion,
                    workspace: ws,
                    selectedTarget: preservedTarget,
                    dataSourceMappings: self.configStore.config.dataSourceMappings,
                    cachedSchemas: self.configStore.config.cachedSchemas
                ))
                self.notifyChange()
            } catch let err as NotionClientError {
                guard !Task.isCancelled, self.generation == opGen else { return }
                self.handleConnectFailure(err, isSavedTokenRecheck: true, priorState: priorState)
            } catch {
                guard !Task.isCancelled, self.generation == opGen else { return }
                self.handleConnectFailure(.networkUnavailableOrTimeout(isTimeout: false),
                                          isSavedTokenRecheck: true,
                                          priorState: priorState)
            }
        }
        activeConnectTask = task
        await task.value
    }

    /// Cancels in-flight requests, deletes Keychain token, clears workspace & target.
    /// Never touches local NoteStore (notes, highlights, drafts).
    func disconnect() {
        generation &+= 1
        searchGeneration &+= 1
        cancelInFlightTasks()
        try? credentials.deleteToken()
        workspace = nil
        selectedTarget = nil
        searchResults = []
        nextCursor = nil
        hasMoreTargets = false
        isSearchingTargets = false
        state = .disconnected
        feedback = .disconnected
        configStore.clear()
        notifyChange()
    }

    func searchTargets(query: String = "") async {
        let opGen = generation
        await searchTargetsInternal(query: query, startCursor: nil, append: false, expectedConnectionGen: opGen, preloadedToken: nil)
    }

    func loadMoreTargets() async {
        guard hasMoreTargets, let cursor = nextCursor else { return }
        let opGen = generation
        await searchTargetsInternal(query: currentSearchQuery, startCursor: cursor, append: true, expectedConnectionGen: opGen, preloadedToken: nil)
    }

    func selectTarget(_ target: NotionTarget) async {
        guard canUseSavedConnection else {
            feedback = .disconnected
            notifyChange()
            return
        }
        let opGen = generation
        let priorState = state
        activeVerifyTargetTask?.cancel()
        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            guard let token = await self.resolveSavedToken(expectedGen: opGen, priorState: priorState) else {
                return
            }
            guard !Task.isCancelled, self.generation == opGen else { return }
            do {
                let verified = try await self.client.verifyTarget(token: token, target: target)
                guard !Task.isCancelled, self.generation == opGen else { return }
                self.state = .connected
                self.selectedTarget = verified
                self.configStore.save(NotionConfig(
                    version: NotionConfig.currentVersion,
                    workspace: self.workspace,
                    selectedTarget: verified,
                    dataSourceMappings: self.configStore.config.dataSourceMappings,
                    cachedSchemas: self.configStore.config.cachedSchemas
                ))
                self.feedback = NotionUserFeedback(
                    category: .connected,
                    title: tr("已选择目标"),
                    message: tr("目标「\(verified.title)」（\(verified.kind.displayName)）可只读访问。"),
                    nextStep: tr("可在笔记卡片的「⋯」菜单中选择「Notion 发送预览」查看待发送内容。")
                )
                self.notifyChange()
            } catch let err as NotionClientError {
                guard !Task.isCancelled, self.generation == opGen else { return }
                self.applySavedOperationError(err)
            } catch {
                guard !Task.isCancelled, self.generation == opGen else { return }
                self.feedback = NotionClientError.networkUnavailableOrTimeout(isTimeout: false).toUserFeedback()
                self.notifyChange()
            }
        }
        activeVerifyTargetTask = task
        await task.value
    }

    /// Re-verifies the previously saved target. If inaccessible, reports feedback without silently redirecting.
    func verifySelectedTarget() async {
        guard let target = selectedTarget else { return }
        guard canUseSavedConnection else {
            feedback = .disconnected
            notifyChange()
            return
        }
        let opGen = generation
        let priorState = state
        activeVerifyTargetTask?.cancel()
        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            guard let token = await self.resolveSavedToken(expectedGen: opGen, priorState: priorState) else {
                return
            }
            guard !Task.isCancelled, self.generation == opGen else { return }
            do {
                let verified = try await self.client.verifyTarget(token: token, target: target)
                guard !Task.isCancelled, self.generation == opGen else { return }
                self.state = .connected
                self.selectedTarget = verified
                self.configStore.save(NotionConfig(
                    version: NotionConfig.currentVersion,
                    workspace: self.workspace,
                    selectedTarget: verified,
                    dataSourceMappings: self.configStore.config.dataSourceMappings,
                    cachedSchemas: self.configStore.config.cachedSchemas
                ))
                self.feedback = NotionUserFeedback(
                    category: .connected,
                    title: tr("目标正常可访问"),
                    message: tr("已确认目标「\(verified.title)」（\(verified.kind.displayName)）可用。"),
                    nextStep: tr("可在笔记侧栏预览待发送内容。")
                )
                self.notifyChange()
            } catch let err as NotionClientError {
                guard !Task.isCancelled, self.generation == opGen else { return }
                // Keep selectedTarget intact and report exact reason without silently switching targets!
                self.applySavedOperationError(err)
            } catch {
                guard !Task.isCancelled, self.generation == opGen else { return }
                self.feedback = NotionClientError.networkUnavailableOrTimeout(isTimeout: false).toUserFeedback()
                self.notifyChange()
            }
        }
        activeVerifyTargetTask = task
        await task.value
    }

    func savedMapping(forDataSourceID dataSourceID: String) -> NotionDataSourceFieldMapping? {
        configStore.config.dataSourceMappings?[dataSourceID]
    }

    func updateDataSourceMapping(_ mapping: NotionDataSourceFieldMapping, forDataSourceID dataSourceID: String) {
        var current = configStore.config
        var mappings = current.dataSourceMappings ?? [:]
        mappings[dataSourceID] = mapping
        current.dataSourceMappings = mappings
        configStore.save(current)
        notifyChange()
    }

    func cachedSchema(forDataSourceID dataSourceID: String) -> NotionCachedDataSourceSchema? {
        configStore.config.cachedSchemas?[dataSourceID]
    }

    func saveCachedSchema(_ schema: NotionDataSourceSchema, cachedAt: Date = Date()) {
        var current = configStore.config
        var schemas = current.cachedSchemas ?? [:]
        schemas[schema.id] = NotionCachedDataSourceSchema(schema: schema, cachedAt: cachedAt)
        current.cachedSchemas = schemas
        configStore.save(current)
    }

    /// Reuses F14's background Keychain token loader with timeout without blocking the main thread.
    func acquireSavedTokenForOperation() async -> (token: String?, errorMessage: String?) {
        guard canUseSavedConnection else {
            return (nil, NotionUserFeedback.disconnected.message)
        }
        let opGen = generation
        let priorState = state
        let previousFeedback = feedback
        if let token = await resolveSavedToken(expectedGen: opGen, priorState: priorState) {
            if feedback == .readingKeychain {
                feedback = previousFeedback
                notifyChange()
            }
            return (token, nil)
        }
        return (nil, tr("\(feedback.title)：\(feedback.message)"))
    }

    /// Transitions connection state to `.needsReconnect` on 401 without deleting the saved Keychain token.
    func markNeedsReconnectPreservingToken() {
        state = .needsReconnect
        feedback = .savedTokenRejected
        notifyChange()
    }

    func verifyWorkspaceAccessible(token: String) async throws -> NotionWorkspaceInfo {
        try await client.verifyConnection(token: token)
    }

    private var canUseSavedConnection: Bool {
        workspace != nil && (state == .connected || state == .needsReconnect)
    }

    private func searchTargetsInternal(query: String,
                                       startCursor: String?,
                                       append: Bool,
                                       expectedConnectionGen: UInt64,
                                       preloadedToken: String?) async {
        guard canUseSavedConnection, generation == expectedConnectionGen else {
            return
        }
        searchGeneration &+= 1
        let sGen = searchGeneration
        let priorState = state
        activeSearchTask?.cancel()
        currentSearchQuery = query
        isSearchingTargets = true
        notifyChange()

        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            let resolvedToken: String
            if let preloadedToken {
                resolvedToken = preloadedToken
            } else {
                guard let loaded = await self.resolveSavedToken(expectedGen: expectedConnectionGen, priorState: priorState) else {
                    self.isSearchingTargets = false
                    self.notifyChange()
                    return
                }
                guard !Task.isCancelled, self.generation == expectedConnectionGen, self.searchGeneration == sGen else {
                    return
                }
                resolvedToken = loaded
            }

            do {
                let page = try await self.client.searchTargets(token: resolvedToken, query: query, startCursor: startCursor, pageSize: 20)
                guard !Task.isCancelled, self.generation == expectedConnectionGen, self.searchGeneration == sGen else { return }
                if append {
                    let existing = Set(self.searchResults.map(\.id))
                    self.searchResults.append(contentsOf: page.targets.filter { !existing.contains($0.id) })
                } else {
                    self.searchResults = page.targets
                }
                self.nextCursor = page.nextCursor
                self.hasMoreTargets = page.hasMore && page.nextCursor != nil
                self.isSearchingTargets = false
                self.state = .connected
                // Clear any stale error/reading banner once an operation succeeds (F14-B).
                if self.feedback.category != .connected {
                    self.feedback = .connected(workspaceName: self.workspace?.workspaceName)
                }
                self.notifyChange()
            } catch let err as NotionClientError {
                guard !Task.isCancelled, self.generation == expectedConnectionGen, self.searchGeneration == sGen else { return }
                self.isSearchingTargets = false
                if err != .cancelled {
                    self.applySavedOperationError(err)
                } else {
                    self.notifyChange()
                }
            } catch {
                guard !Task.isCancelled, self.generation == expectedConnectionGen, self.searchGeneration == sGen else { return }
                self.isSearchingTargets = false
                self.feedback = NotionClientError.networkUnavailableOrTimeout(isTimeout: false).toUserFeedback()
                self.notifyChange()
            }
        }
        activeSearchTask = task
        await task.value
    }

    /// Reads the saved token off the main thread with timeout and non-modal "正在读取钥匙串…" feedback (F14-A).
    private func resolveSavedToken(expectedGen: UInt64, priorState: ConnectionState) async -> String? {
        guard workspace != nil, generation == expectedGen else { return nil }
        feedback = .readingKeychain
        notifyChange()

        let outcome = await Self.loadTokenOffMainThread(store: credentials, timeout: keychainTimeout)
        guard !Task.isCancelled, generation == expectedGen else { return nil }

        switch outcome {
        case let .token(tok):
            return tok
        case .missing:
            state = .needsReconnect
            feedback = .savedTokenMissing
            notifyChange()
            return nil
        case .timedOut:
            state = (priorState == .connecting) ? .needsReconnect : priorState
            feedback = .keychainUnavailable(isTimeout: true)
            notifyChange()
            return nil
        case .failed:
            state = (priorState == .connecting) ? .needsReconnect : priorState
            feedback = .keychainUnavailable(isTimeout: false)
            notifyChange()
            return nil
        case .cancelled:
            return nil
        }
    }

    private nonisolated static func loadTokenOffMainThread(store: any NotionCredentialStore,
                                                           timeout: TimeInterval) async -> KeychainLoadOutcome {
        let box = OneShotOutcomeBox()

        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<KeychainLoadOutcome, Never>) in
                box.setContinuation(continuation)

                let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .userInitiated))
                timer.schedule(deadline: .now() + timeout)
                timer.setEventHandler {
                    timer.cancel()
                    box.finish(.timedOut)
                }
                box.setTimer(timer)
                timer.resume()

                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        let tok = try store.loadToken()
                        timer.cancel()
                        if let tok, !tok.isEmpty {
                            box.finish(.token(tok))
                        } else {
                            box.finish(.missing)
                        }
                    } catch {
                        timer.cancel()
                        box.finish(.failed)
                    }
                }
            }
        } onCancel: {
            box.finish(.cancelled)
        }
    }

    private nonisolated static func saveTokenOffMainThread(store: any NotionCredentialStore, token: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try store.saveToken(token)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func handleConnectFailure(_ error: NotionClientError, isSavedTokenRecheck: Bool, priorState: ConnectionState) {
        if case .cancelled = error { return }
        if isSavedTokenRecheck {
            if case .invalidCredentials = error {
                state = .needsReconnect
                feedback = .savedTokenRejected
            } else {
                state = (priorState == .connecting) ? .connected : priorState
                feedback = error.toUserFeedback()
            }
            notifyChange()
            return
        }

        // Initial or replacement token connect failure: new token was NOT saved.
        if workspace == nil {
            state = .disconnected
            feedback = error.toUserFeedback()
        } else {
            state = (priorState == .needsReconnect) ? .needsReconnect : .connected
            if case .invalidCredentials = error {
                feedback = NotionUserFeedback(
                    category: .invalidCredentials,
                    title: tr("新令牌无效"),
                    message: tr("Notion 拒绝了新输入的集成令牌（401 unauthorized），新令牌未保存。"),
                    nextStep: tr("请核对新令牌后再试，或保留/断开现有连接。")
                )
            } else {
                feedback = error.toUserFeedback()
            }
        }
        notifyChange()
    }

    private func applySavedOperationError(_ error: NotionClientError) {
        if case .cancelled = error { return }
        if case .invalidCredentials = error {
            state = .needsReconnect
            feedback = .savedTokenRejected
        } else {
            feedback = error.toUserFeedback()
        }
        notifyChange()
    }

    private func cancelInFlightTasks() {
        activeConnectTask?.cancel()
        activeConnectTask = nil
        activeSearchTask?.cancel()
        activeSearchTask = nil
        activeVerifyTargetTask?.cancel()
        activeVerifyTargetTask = nil
        isSearchingTargets = false
    }
}

private final class OneShotOutcomeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<NotionConnectionController.KeychainLoadOutcome, Never>?
    private var timer: DispatchSourceTimer?
    private var completed = false
    private var pendingOutcome: NotionConnectionController.KeychainLoadOutcome?

    func setContinuation(_ cont: CheckedContinuation<NotionConnectionController.KeychainLoadOutcome, Never>) {
        let immediate: NotionConnectionController.KeychainLoadOutcome? = lock.withLock {
            if let pending = pendingOutcome {
                pendingOutcome = nil
                completed = true
                return pending
            }
            continuation = cont
            return nil
        }
        if let immediate { cont.resume(returning: immediate) }
    }

    func setTimer(_ t: DispatchSourceTimer) {
        lock.withLock { timer = t }
    }

    func finish(_ outcome: NotionConnectionController.KeychainLoadOutcome) {
        let cont: CheckedContinuation<NotionConnectionController.KeychainLoadOutcome, Never>? = lock.withLock {
            guard !completed else { return nil }
            completed = true
            timer?.cancel()
            timer = nil
            if let c = continuation {
                continuation = nil
                return c
            }
            pendingOutcome = outcome
            return nil
        }
        cont?.resume(returning: outcome)
    }
}
