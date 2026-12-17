import AppKit
import Foundation
import Testing
@testable import DDReader

private final class F16MemoryCredentialStore: NotionCredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var token: String?
    var loadDelay: TimeInterval = 0
    var shouldThrowOnLoad = false

    init(token: String? = "ntn_f16_secret_token") {
        self.token = token
    }

    func loadToken() throws -> String? {
        if loadDelay > 0 {
            Thread.sleep(forTimeInterval: loadDelay)
        }
        return try lock.withLock {
            if shouldThrowOnLoad { throw KeychainCredentialError.osStatus(-25300) }
            return token
        }
    }

    func saveToken(_ token: String) throws {
        lock.withLock { self.token = token }
    }

    func deleteToken() throws {
        lock.withLock { self.token = nil }
    }
}

private final class F16Clock: NotionClock, @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date = Date(timeIntervalSince1970: 1_765_000_000)) {
        self.current = start
    }

    var now: Date {
        lock.withLock { current }
    }

    func advance(by seconds: TimeInterval) {
        lock.withLock { current = current.addingTimeInterval(seconds) }
    }
}

@MainActor
private final class F16NetworkMonitor: NotionNetworkMonitoring {
    var isReachable: Bool
    var onReachabilityChange: ((Bool) -> Void)?
    private(set) var startCount = 0

    init(isReachable: Bool = true) {
        self.isReachable = isReachable
    }

    func start() {
        startCount += 1
    }

    func stop() {}

    func setReachable(_ reachable: Bool) {
        isReachable = reachable
        onReachabilityChange?(reachable)
    }
}

@MainActor
private final class F16QueueScheduler: NotionQueueScheduling {
    struct ScheduledOneShot {
        let delay: TimeInterval
        let action: @MainActor () -> Void
    }

    private(set) var oneShots: [ScheduledOneShot] = []
    private(set) var repeatingInterval: TimeInterval?
    private var repeatingAction: (@MainActor () -> Void)?

    func scheduleOneShot(after delay: TimeInterval, action: @escaping @MainActor () -> Void) {
        oneShots.append(ScheduledOneShot(delay: delay, action: action))
    }

    func scheduleRepeating(interval: TimeInterval, action: @escaping @MainActor () -> Void) {
        repeatingInterval = interval
        repeatingAction = action
    }

    func cancelAll() {
        oneShots.removeAll()
        repeatingAction = nil
    }

    func fireNextOneShot() {
        guard !oneShots.isEmpty else { return }
        let next = oneShots.removeFirst()
        next.action()
    }

    func fireRepeating() {
        repeatingAction?()
    }
}

private struct F16RecordedRequest: Sendable {
    let method: String
    let path: String
    let bodyData: Data?
    var bodyString: String? { bodyData.flatMap { String(data: $0, encoding: .utf8) } }
    var jsonObject: [String: Any]? {
        guard let bodyData else { return nil }
        return try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any]
    }
}

private final class F16MockTransport: NotionHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [F16RecordedRequest] = []
    private let handler: @Sendable (URLRequest, [F16RecordedRequest]) async throws -> (Data, HTTPURLResponse)

    init(handler: @escaping @Sendable (URLRequest, [F16RecordedRequest]) async throws -> (Data, HTTPURLResponse)) {
        self.handler = handler
    }

    var requests: [F16RecordedRequest] {
        lock.withLock { _requests }
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let rec = F16RecordedRequest(
            method: request.httpMethod ?? "GET",
            path: request.url?.path ?? "",
            bodyData: request.httpBody
        )
        let snapshot = lock.withLock { () -> [F16RecordedRequest] in
            _requests.append(rec)
            return _requests
        }
        return try await handler(request, snapshot)
    }
}

private final class F16AsyncGate: @unchecked Sendable {
    private let lock = NSLock()
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        await withCheckedContinuation { cont in
            let immediate: Bool = lock.withLock {
                if opened { return true }
                waiters.append(cont)
                return false
            }
            if immediate { cont.resume() }
        }
    }

    func open() {
        let list = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            opened = true
            let w = waiters
            waiters.removeAll()
            return w
        }
        for c in list { c.resume() }
    }
}

private final class F16Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ value: T) { self.value = value }
    func get() -> T { lock.withLock { value } }
    func set(_ newValue: T) { lock.withLock { value = newValue } }
}

@MainActor
@Suite(.serialized, .exclusive)
struct NotionF16Tests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("DDReader-F16-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeNote(
        in store: NoteStore,
        title: String = "SystemsBook.pdf",
        lastPath: String = "/Users/private/SECRET_PATH_99/SystemsBook.pdf",
        chapter: String? = "Chapter 2",
        quote: String = "Batch size affects throughput.",
        thought: String = "Initial thought"
    ) -> ReadingNote {
        let snap = SelectionSnapshot(
            pageIndex: 1,
            printedPageLabel: "15",
            chapterTitle: chapter,
            rawQuote: quote,
            normalizedQuote: quote,
            prefix: "PREFIX_CANARY",
            suffix: "SUFFIX_CANARY",
            lineRects: [CodableRect(CGRect(x: 40, y: 600, width: 180, height: 14))],
            lineRanges: [CodableRange(NSRange(location: 0, length: quote.count))],
            columnFractionX: 0.25,
            columnSide: "left"
        )
        return store.addNote(
            documentFingerprint: "fp-f16-\(title)",
            documentTitle: title,
            pageCount: 50,
            lastPath: lastPath,
            source: snap,
            thought: thought,
            translation: nil,
            translationSource: nil
        )
    }

    private func schemaJSON(id: String = "ds-1", includeLocalID: Bool = true, bookType: String = "rich_text") -> Data {
        var props: [String: Any] = [
            "Name": ["id": "title", "name": "Name", "type": "title", "title": [:]],
            "Book": ["id": "prop_book", "name": "Book", "type": bookType, bookType: [:]],
            "Chapter": ["id": "prop_chapter", "name": "Chapter", "type": "rich_text", "rich_text": [:]],
            "Page": ["id": "prop_page", "name": "Page", "type": "rich_text", "rich_text": [:]],
            "Quote": ["id": "prop_quote", "name": "Quote", "type": "rich_text", "rich_text": [:]],
            "Thought": ["id": "prop_thought", "name": "Thought", "type": "rich_text", "rich_text": [:]]
        ]
        if includeLocalID {
            props["Local ID"] = ["id": "prop_local_id", "name": "Local ID", "type": "rich_text", "rich_text": [:]]
        }
        let obj: [String: Any] = [
            "object": "data_source",
            "id": id,
            "title": [["plain_text": "Notes DB \(id)"]],
            "in_trash": false,
            "properties": props
        ]
        return try! JSONSerialization.data(withJSONObject: obj)
    }

    private func makeStack(
        dir: URL,
        token: String? = "ntn_f16_secret_token",
        target: NotionTarget? = NotionTarget(id: "ds-1", title: "Notes DB ds-1", kind: .dataSource, parentTitle: nil, url: nil),
        clock: F16Clock = F16Clock(),
        networkMonitor: F16NetworkMonitor = F16NetworkMonitor(isReachable: true),
        scheduler: F16QueueScheduler = F16QueueScheduler(),
        waitWindow: TimeInterval = 15,
        keychainTimeout: TimeInterval = 5.0,
        transport: F16MockTransport
    ) throws -> (NoteStore, NotionConfigStore, NotionSendQueueStore, NotionConnectionController, NotionSendCoordinator, F16MemoryCredentialStore) {
        let base = URL(string: "http://127.0.0.1:18160")!
        let creds = F16MemoryCredentialStore(token: token)
        let cfgStore = NotionConfigStore(storageURL: dir.appendingPathComponent("notion-config.json"))
        if token != nil {
            cfgStore.save(NotionConfig(
                version: NotionConfig.currentVersion,
                workspace: NotionWorkspaceInfo(botID: "bot-1", botName: "DD Bot", workspaceName: "WS"),
                selectedTarget: target
            ))
        }
        let readClient = NotionReadOnlyClient(baseURL: base, transport: transport)
        let writeClient = NotionWriteClient(baseURL: base, transport: transport)
        let controller = NotionConnectionController(client: readClient, credentials: creds, configStore: cfgStore, keychainTimeout: keychainTimeout)
        controller.loadSavedState()
        let noteStore = NoteStore(storageURL: dir.appendingPathComponent("notes.json"))
        noteStore.load()
        let queueStore = NotionSendQueueStore(storageURL: dir.appendingPathComponent("notion-send-queue.json"))
        let coordinator = NotionSendCoordinator(
            connection: controller,
            schemaReader: readClient,
            queryClient: readClient,
            writeClient: writeClient,
            noteStore: noteStore,
            queueStore: queueStore,
            clock: clock,
            networkMonitor: networkMonitor,
            scheduler: scheduler,
            backoffPolicy: NotionBackoffPolicy(baseDelay: 5, maxDelay: 60, jitterFraction: 0.2, jitterProvider: { $0.upperBound * 0.5 }),
            reconciliationWaitWindow: waitWindow
        )
        coordinator.loadQueueAndReconcileOnLaunch()
        return (noteStore, cfgStore, queueStore, controller, coordinator, creds)
    }

    // 1. Offline enqueue (cached schema) -> restart -> recover -> exactly-once write using snapshot + serial processing
    @Test func offlineEnqueueRestartRecoverExactlyOnceWithSnapshot() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let clock = F16Clock()
        let net1 = F16NetworkMonitor(isReachable: true)
        let schema1 = schemaJSON(id: "ds-1")
        let transport1 = F16MockTransport { req, _ in
            if req.httpMethod == "GET" && req.url?.path == "/v1/data_sources/ds-1" {
                return (schema1, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            return (Data("{}".utf8), HTTPURLResponse(url: req.url!, statusCode: 500, httpVersion: "HTTP/1.1", headerFields: nil)!)
        }

        let (noteStore1, _, queueStore1, controller1, coord1, _) = try makeStack(
            dir: dir, clock: clock, networkMonitor: net1, transport: transport1
        )
        // Cache schema while online
        _ = try await coord1.loadFreshDataSourceSchema(dataSourceID: "ds-1")
        let n1 = makeNote(in: noteStore1, quote: "Offline Quote 1", thought: "Approved Snapshot Thought")
        let n2 = makeNote(in: noteStore1, quote: "Offline Quote 2", thought: "Second Queued Thought")
        let unselectedNote = makeNote(in: noteStore1, quote: "CANARY_UNSELECTED_QUOTE", thought: "CANARY_UNSELECTED_THOUGHT")
        _ = unselectedNote

        // Go offline & open confirmation panel -> falls back to cached schema
        net1.setReachable(false)
        let panel = NotionSendConfirmationWindowController(note: n1, coordinator: coord1, connection: controller1)
        panel.showWindow(nil)
        await panel.reloadSchema()
        #expect(panel.confirmSendButton.isEnabled)
        #expect(panel.statusBannerLabel.stringValue.contains("缓存"))

        // Confirm enqueue while offline -> 0 POST requests, persisted to separate queue file without tokens/paths
        panel.confirmSendClicked()
        try await waitUntil { queueStore1.tasks.contains { $0.noteID == n1.id } }
        let res2 = await coord1.confirmAndSend(noteID: n2.id, includeTranslation: false)
        #expect(res2.queuedOffline)
        #expect(transport1.requests.filter { $0.method == "POST" && $0.path == "/v1/pages" }.isEmpty)
        #expect(queueStore1.tasks.count == 2)
        #expect(queueStore1.tasks.allSatisfy { $0.status == .pending })

        let queueRaw = try String(contentsOf: queueStore1.storageURL, encoding: .utf8)
        #expect(!queueRaw.contains("ntn_f16_secret_token"))
        #expect(!queueRaw.contains("/Users/private/SECRET_PATH_99"))
        #expect(!queueRaw.contains("CANARY_UNSELECTED_QUOTE"))

        // Edit n1 locally AFTER enqueue: sent payload MUST still be the approved snapshot!
        _ = noteStore1.updateNoteThought(id: n1.id, thought: "LOCAL_EDIT_AFTER_ENQUEUE")

        // Simulate full app restart (new NoteStore, ConfigStore, QueueStore, Coordinator) while still offline
        let net2 = F16NetworkMonitor(isReachable: false)
        let maxConcurrentPosts = F16Box(0)
        let currentConcurrentPosts = F16Box(0)
        let postGate = F16AsyncGate()
        let postedThoughts = F16Box<[String]>([])

        let transport2 = F16MockTransport { req, _ in
            if req.httpMethod == "GET" && req.url?.path == "/v1/data_sources/ds-1" {
                return (schema1, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            if req.httpMethod == "POST" && req.url?.path == "/v1/pages" {
                let c = currentConcurrentPosts.get() + 1
                currentConcurrentPosts.set(c)
                if c > maxConcurrentPosts.get() { maxConcurrentPosts.set(c) }
                await postGate.wait()
                currentConcurrentPosts.set(currentConcurrentPosts.get() - 1)
                let bodyStr = req.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                postedThoughts.set(postedThoughts.get() + [bodyStr])
                let idx = postedThoughts.get().count
                return (Data(#"{"object":"page","id":"pg-\#(idx)","url":"https://www.notion.so/pg-\#(idx)"}"#.utf8),
                        HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            return (Data("{}".utf8), HTTPURLResponse(url: req.url!, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!)
        }

        let (noteStore2, _, queueStore2, _, coord2, _) = try makeStack(
            dir: dir, clock: clock, networkMonitor: net2, transport: transport2
        )
        coord2.startMonitoring()
        #expect(queueStore2.tasks.count == 2)
        #expect(queueStore2.tasks.allSatisfy { $0.status == .pending })

        // Recover network -> sequential execution (never concurrent burst!)
        net2.setReachable(true)
        postGate.open()
        try await waitUntil { queueStore2.tasks.allSatisfy { $0.status == .sent } }

        let posts = transport2.requests.filter { $0.method == "POST" && $0.path == "/v1/pages" }
        #expect(posts.count == 2)
        #expect(maxConcurrentPosts.get() == 1)
        let firstPostedBody = try #require(postedThoughts.get().first)
        #expect(firstPostedBody.contains("Approved Snapshot Thought"))
        #expect(!firstPostedBody.contains("LOCAL_EDIT_AFTER_ENQUEUE"))
        #expect(!postedThoughts.get().joined().contains("CANARY_UNSELECTED_QUOTE"))
        #expect(queueStore2.tasks.allSatisfy { $0.status == .sent })
        #expect(NoteStore.isModifiedAfterSend(try #require(noteStore2.notes.first(where: { $0.id == n1.id }))))
    }

    // 2. Server wrote page but response lost (timeout) -> wait window -> query finds record -> .sent with 0 duplicate POSTs
    @Test func timeoutWithRemoteWriteReconcilesToSentWithinOrAfterWindowWithoutSecondPost() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let clock = F16Clock()
        let schema = schemaJSON(id: "ds-1", includeLocalID: true)
        let queryEmptyFirst = F16Box(true)
        let targetNoteID = F16Box<UUID?>(nil)

        let transport = F16MockTransport { req, _ in
            if req.httpMethod == "GET" && req.url?.path == "/v1/data_sources/ds-1" {
                return (schema, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            if req.httpMethod == "POST" && req.url?.path == "/v1/pages" {
                // Simulate server created the page, then client timed out before receiving response!
                throw URLError(.timedOut)
            }
            if req.httpMethod == "POST" && req.url?.path == "/v1/data_sources/ds-1/query" {
                if queryEmptyFirst.get() {
                    return (Data(#"{"object":"list","results":[],"has_more":false,"next_cursor":null}"#.utf8),
                            HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
                }
                let nid = targetNoteID.get()?.uuidString ?? ""
                let resp: [String: Any] = [
                    "object": "list",
                    "results": [
                        [
                            "object": "page",
                            "id": "pg-reconciled-1",
                            "url": "https://www.notion.so/pg-reconciled-1",
                            "in_trash": false,
                            "properties": [
                                "Local ID": [
                                    "id": "prop_local_id",
                                    "type": "rich_text",
                                    "rich_text": [["plain_text": nid]]
                                ]
                            ]
                        ]
                    ],
                    "has_more": false
                ]
                let data = try JSONSerialization.data(withJSONObject: resp)
                return (data, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            return (Data("{}".utf8), HTTPURLResponse(url: req.url!, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!)
        }

        let (noteStore, _, queueStore, _, coord, _) = try makeStack(dir: dir, clock: clock, waitWindow: 15, transport: transport)
        let note = makeNote(in: noteStore)
        targetNoteID.set(note.id)

        let outcome = await coord.confirmAndSend(noteID: note.id, includeTranslation: false)
        #expect(!outcome.succeeded)
        let task = try #require(queueStore.tasks.first)
        #expect(task.status == .unconfirmed)
        #expect(transport.requests.filter { $0.method == "POST" && $0.path == "/v1/pages" }.count == 1)

        // Immediately after timeout, query returns empty within 15s wait window -> MUST stay .unconfirmed and NOT resend!
        await coord.reconcileTask(taskID: task.id)
        #expect(queueStore.tasks.first?.status == .unconfirmed)
        #expect(transport.requests.filter { $0.method == "POST" && $0.path == "/v1/pages" }.count == 1)

        // Later (within window) query finds the page -> transitions to .sent with remotePageID & URL, 0 second POST!
        queryEmptyFirst.set(false)
        await coord.reconcileTask(taskID: task.id)
        let reconciledTask = try #require(queueStore.tasks.first)
        #expect(reconciledTask.status == .sent)
        #expect(reconciledTask.remotePageID == "pg-reconciled-1")
        #expect(reconciledTask.remotePageURL == "https://www.notion.so/pg-reconciled-1")
        #expect(noteStore.notes.first?.notionRecord?.status == .sent)
        #expect(noteStore.notes.first?.notionRecord?.remotePageID == "pg-reconciled-1")
        #expect(transport.requests.filter { $0.method == "POST" && $0.path == "/v1/pages" }.count == 1)
    }

    // 3. Unmapped Local ID & query failure -> stays .unconfirmed, upfront warning, manual confirmation, 0 auto-retries
    @Test func unmappedLocalIDAndQueryFailureStayUnconfirmedWithoutSecondPost() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let clock = F16Clock()
        let schemaNoLocalID = schemaJSON(id: "ds-no-lid", includeLocalID: false)
        let schemaWithLocalID = schemaJSON(id: "ds-with-lid", includeLocalID: true)

        let transport = F16MockTransport { req, _ in
            if req.httpMethod == "GET" && req.url?.path == "/v1/data_sources/ds-no-lid" {
                return (schemaNoLocalID, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            if req.httpMethod == "GET" && req.url?.path == "/v1/data_sources/ds-with-lid" {
                return (schemaWithLocalID, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            if req.httpMethod == "POST" && req.url?.path == "/v1/pages" {
                return (Data(#"{"object":"error","status":502,"code":"bad_gateway"}"#.utf8),
                        HTTPURLResponse(url: req.url!, statusCode: 502, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            if req.httpMethod == "POST" && req.url?.path == "/v1/data_sources/ds-with-lid/query" {
                return (Data(#"{"object":"error","status":403,"code":"restricted_resource"}"#.utf8),
                        HTTPURLResponse(url: req.url!, statusCode: 403, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            return (Data("{}".utf8), HTTPURLResponse(url: req.url!, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!)
        }

        // Case A: No Local ID column -> panel warns upfront, 502 -> unconfirmed, stays unconfirmed, manual confirm sent
        let targetNoLID = NotionTarget(id: "ds-no-lid", title: "No LID DB", kind: .dataSource, parentTitle: nil, url: nil)
        let (noteStore, _, queueStore, controller, coord, _) = try makeStack(dir: dir, target: targetNoLID, clock: clock, waitWindow: 10, transport: transport)
        let n1 = makeNote(in: noteStore, quote: "No LID quote")

        let panel = NotionSendConfirmationWindowController(note: n1, coordinator: coord, connection: controller)
        panel.showWindow(nil)
        await panel.reloadSchema()
        #expect(panel.confirmSendButton.isEnabled)
        #expect(panel.statusBannerLabel.stringValue.contains("Local ID"))

        _ = await coord.confirmAndSend(noteID: n1.id, includeTranslation: false)
        let t1 = try #require(queueStore.tasks.first)
        #expect(t1.status == .unconfirmed)

        clock.advance(by: 60)
        await coord.reconcileTask(taskID: t1.id)
        #expect(queueStore.tasks.first?.status == .unconfirmed)
        #expect(queueStore.tasks.first?.reconcileBlockedReason?.contains("Local ID") == true)
        #expect(transport.requests.filter { $0.method == "POST" && $0.path == "/v1/pages" }.count == 1)
        #expect(transport.requests.filter { $0.path.hasSuffix("/query") }.isEmpty)

        // User manually confirms as sent -> .sent with 0 extra POSTs
        coord.confirmUnconfirmedAsSent(taskID: t1.id, remotePageID: "pg-manual-1", pageURL: "https://www.notion.so/pg-manual-1")
        #expect(queueStore.tasks.first?.status == .sent)
        #expect(noteStore.notes.first?.notionRecord?.status == .sent)
        #expect(transport.requests.filter { $0.method == "POST" && $0.path == "/v1/pages" }.count == 1)
        panel.close()

        // Case B: Local ID mapped, 502 -> unconfirmed, query returns 403 -> stays unconfirmed, 0 second POST
        let targetWithLID = NotionTarget(id: "ds-with-lid", title: "With LID DB", kind: .dataSource, parentTitle: nil, url: nil)
        await controller.selectTarget(targetWithLID)
        let n2 = makeNote(in: noteStore, quote: "Query fail quote")
        _ = await coord.confirmAndSend(noteID: n2.id, includeTranslation: false)
        let t2 = try #require(queueStore.tasks.first(where: { $0.noteID == n2.id }))
        #expect(t2.status == .unconfirmed)

        clock.advance(by: 60)
        await coord.reconcileTask(taskID: t2.id)
        let updatedT2 = try #require(queueStore.tasks.first(where: { $0.noteID == n2.id }))
        #expect(updatedT2.status == .unconfirmed)
        #expect(updatedT2.reconcileBlockedReason != nil)
        #expect(transport.requests.filter { $0.method == "POST" && $0.path == "/v1/pages" }.count == 2)
    }

    // 4. Launch with leftover .sending task -> immediately becomes .unconfirmed and reconciles before any POST
    @Test func launchConvertsSendingTaskToUnconfirmedAndReconcilesFirst() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let noteStore = NoteStore(storageURL: dir.appendingPathComponent("notes.json"))
        let note = makeNote(in: noteStore)
        noteStore.markNotionSending(noteID: note.id, targetTitle: "Notes DB", dataSourceID: "ds-1", payloadHash: NoteStore.contentHash(for: note))

        let queueURL = dir.appendingPathComponent("notion-send-queue.json")
        let queueStore1 = NotionSendQueueStore(storageURL: queueURL)
        let req = NotionDatabasePageCreateRequest(
            parentDataSourceID: "ds-1",
            properties: ["title": .title(["Title"]), "prop_local_id": .richText([note.id.uuidString])]
        )
        let task = NotionSendTask(
            id: UUID(),
            noteID: note.id,
            noteContentHash: NoteStore.contentHash(for: note),
            targetDataSourceID: "ds-1",
            targetTitle: "Notes DB",
            requestSnapshot: req,
            localIDPropertyID: "prop_local_id",
            status: .sending,
            attemptCount: 1,
            nextAttemptAt: nil,
            lastError: nil,
            remotePageID: nil,
            remotePageURL: nil,
            createdAt: Date(),
            updatedAt: Date(),
            unconfirmedAt: nil
        )
        try queueStore1.upsert(task)

        // Relaunch with transport where query finds the already-written page
        let schema = schemaJSON(id: "ds-1")
        let transport = F16MockTransport { req, _ in
            if req.httpMethod == "GET" && req.url?.path == "/v1/data_sources/ds-1" {
                return (schema, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            if req.httpMethod == "POST" && req.url?.path == "/v1/data_sources/ds-1/query" {
                let data = Data(#"{"object":"list","results":[{"object":"page","id":"pg-recovered","url":"https://www.notion.so/pg-recovered","in_trash":false}],"has_more":false}"#.utf8)
                return (data, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            return (Data("{}".utf8), HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
        }

        let (noteStore2, _, queueStore2, _, coord2, _) = try makeStack(dir: dir, transport: transport)
        #expect(queueStore2.tasks.first?.status == .unconfirmed)
        #expect(noteStore2.notes.first?.notionRecord?.status == .unconfirmed)
        #expect(transport.requests.filter { $0.method == "POST" && $0.path == "/v1/pages" }.isEmpty)

        await coord2.processQueueIfNeeded()
        #expect(queueStore2.tasks.first?.status == .sent)
        #expect(queueStore2.tasks.first?.remotePageID == "pg-recovered")
        #expect(transport.requests.filter { $0.method == "POST" && $0.path == "/v1/pages" }.isEmpty)
    }

    // 5. 429 with and without Retry-After, persisted nextAttemptAt respected across restart
    @Test func rateLimit429WithAndWithoutRetryAfterPersistedAcrossRestart() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let clock = F16Clock()
        let schema = schemaJSON(id: "ds-1")
        let mode = F16Box("429_header")
        let transport = F16MockTransport { req, _ in
            if req.httpMethod == "GET" {
                return (schema, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            switch mode.get() {
            case "429_header":
                return (Data(#"{"object":"error","status":429,"code":"rate_limited"}"#.utf8),
                        HTTPURLResponse(url: req.url!, statusCode: 429, httpVersion: "HTTP/1.1", headerFields: ["Retry-After": "30"])!)
            case "429_no_header":
                return (Data(#"{"object":"error","status":429,"code":"rate_limited"}"#.utf8),
                        HTTPURLResponse(url: req.url!, statusCode: 429, httpVersion: "HTTP/1.1", headerFields: nil)!)
            default:
                return (Data(#"{"object":"page","id":"pg-429-ok","url":"https://www.notion.so/pg-429-ok"}"#.utf8),
                        HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
        }

        let (noteStore1, _, queueStore1, _, coord1, _) = try makeStack(dir: dir, clock: clock, transport: transport)
        let n1 = makeNote(in: noteStore1, quote: "Rate limit 1")
        _ = await coord1.confirmAndSend(noteID: n1.id, includeTranslation: false)

        let task1 = try #require(queueStore1.tasks.first)
        #expect(task1.status == .pending)
        let expectedAt = clock.now.addingTimeInterval(30)
        #expect(task1.nextAttemptAt == expectedAt)

        // Restart 10 seconds later -> MUST NOT retry inside 30s Retry-After window!
        clock.advance(by: 10)
        let (_, _, queueStore2, _, coord2, _) = try makeStack(dir: dir, clock: clock, transport: transport)
        #expect(queueStore2.tasks.first?.nextAttemptAt == expectedAt)
        await coord2.processQueueIfNeeded()
        #expect(transport.requests.filter { $0.method == "POST" && $0.path == "/v1/pages" }.count == 1)

        // Advance past 30s -> next 429 WITHOUT Retry-After uses exponential backoff + jitter
        clock.advance(by: 21)
        mode.set("429_no_header")
        await coord2.processQueueIfNeeded()
        #expect(transport.requests.filter { $0.method == "POST" && $0.path == "/v1/pages" }.count == 2)
        let afterNoHeader = try #require(queueStore2.tasks.first)
        #expect(afterNoHeader.status == .pending)
        let backoffNext = try #require(afterNoHeader.nextAttemptAt)
        #expect(backoffNext.timeIntervalSince(clock.now) >= 5)

        // Inside backoff window -> blocked; past backoff window -> succeeds
        await coord2.processQueueIfNeeded()
        #expect(transport.requests.filter { $0.method == "POST" && $0.path == "/v1/pages" }.count == 2)

        clock.advance(by: backoffNext.timeIntervalSince(clock.now) + 1)
        mode.set("ok")
        await coord2.processQueueIfNeeded()
        #expect(transport.requests.filter { $0.method == "POST" && $0.path == "/v1/pages" }.count == 3)
        #expect(queueStore2.tasks.first?.status == .sent)
    }

    // 6. 401 pauses entire queue -> reconnect -> verify workspace & targets -> user resumes (inaccessible target -> needsAction)
    @Test func unauthorized401PausesWholeQueueAndResumeVerifiesWorkspaceAndTargets() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let clock = F16Clock()
        let net = F16NetworkMonitor(isReachable: false)
        let schema1 = schemaJSON(id: "ds-1")
        let schema2 = schemaJSON(id: "ds-2")
        let authValid = F16Box(false)
        let ds1MissingAfterReconnect = F16Box(true)

        let transport = F16MockTransport { req, _ in
            if req.httpMethod == "GET" && req.url?.path == "/v1/users/me" {
                let tok = req.value(forHTTPHeaderField: "Authorization")
                if tok == "Bearer new_valid_token" || authValid.get() {
                    return (Data(#"{"object":"user","id":"bot-1","name":"DD Bot","bot":{"workspace_name":"WS"}}"#.utf8),
                            HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
                }
                return (Data(#"{"object":"error","status":401,"code":"unauthorized"}"#.utf8),
                        HTTPURLResponse(url: req.url!, statusCode: 401, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            if req.httpMethod == "POST" && req.url?.path == "/v1/search" {
                return (Data(#"{"object":"list","results":[],"has_more":false}"#.utf8),
                        HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            if req.httpMethod == "GET" && req.url?.path == "/v1/data_sources/ds-1" {
                if authValid.get() && ds1MissingAfterReconnect.get() {
                    return (Data(#"{"object":"error","status":404,"code":"object_not_found"}"#.utf8),
                            HTTPURLResponse(url: req.url!, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!)
                }
                return (schema1, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            if req.httpMethod == "GET" && req.url?.path == "/v1/data_sources/ds-2" {
                return (schema2, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            if req.httpMethod == "POST" && req.url?.path == "/v1/pages" {
                if !authValid.get() {
                    return (Data(#"{"object":"error","status":401,"code":"unauthorized"}"#.utf8),
                            HTTPURLResponse(url: req.url!, statusCode: 401, httpVersion: "HTTP/1.1", headerFields: nil)!)
                }
                return (Data(#"{"object":"page","id":"pg-after-auth","url":"https://www.notion.so/pg-after-auth"}"#.utf8),
                        HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            return (Data("{}".utf8), HTTPURLResponse(url: req.url!, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!)
        }

        let (noteStore, _, queueStore, controller, coord, _) = try makeStack(dir: dir, clock: clock, networkMonitor: net, transport: transport)
        net.setReachable(true)
        _ = try await coord.loadFreshDataSourceSchema(dataSourceID: "ds-1")
        let target2 = NotionTarget(id: "ds-2", title: "Notes DB ds-2", kind: .dataSource, parentTitle: nil, url: nil)
        await controller.selectTarget(target2)
        _ = try await coord.loadFreshDataSourceSchema(dataSourceID: "ds-2")

        // Enqueue n1 -> ds-1, n2 -> ds-2 while offline
        net.setReachable(false)
        await controller.selectTarget(NotionTarget(id: "ds-1", title: "Notes DB ds-1", kind: .dataSource, parentTitle: nil, url: nil))
        let n1 = makeNote(in: noteStore, quote: "Note 1 ds-1")
        _ = await coord.enqueueOfflineFromCachedSchema(noteID: n1.id, includeTranslation: false)
        await controller.selectTarget(target2)
        let n2 = makeNote(in: noteStore, quote: "Note 2 ds-2")
        _ = await coord.enqueueOfflineFromCachedSchema(noteID: n2.id, includeTranslation: false)

        // Online -> Task 1 gets 401 -> ENTIRE queue pauses, Task 2 does NOT fire!
        net.setReachable(true)
        await coord.processQueueIfNeeded()
        #expect(controller.state == .needsReconnect)
        #expect(queueStore.pauseReason != nil)
        #expect(transport.requests.filter { $0.method == "POST" && $0.path == "/v1/pages" }.count == 1)

        // Reconnect with new token -> queue stays paused awaiting user resume!
        authValid.set(true)
        await controller.connect(token: "new_valid_token")
        #expect(controller.state == .connected)
        #expect(queueStore.pauseReason != nil)
        #expect(transport.requests.filter { $0.method == "POST" && $0.path == "/v1/pages" }.count == 1)

        // User explicitly resumes queue -> verifies workspace & targets:
        // ds-1 is 404 -> Task 1 becomes .needsAction; ds-2 is accessible -> Task 2 succeeds!
        await coord.resumeQueueAfterReconnect()
        let t1 = try #require(queueStore.tasks.first(where: { $0.noteID == n1.id }))
        let t2 = try #require(queueStore.tasks.first(where: { $0.noteID == n2.id }))
        #expect(t1.status == .needsAction)
        #expect(t2.status == .sent)
        let postForT2 = try #require(transport.requests.last(where: { $0.method == "POST" && $0.path == "/v1/pages" }))
        #expect((postForT2.jsonObject?["parent"] as? [String: String])?["data_source_id"] == "ds-2")
    }

    // 7. Target switch/disconnect mid-flight or while queued does NOT redirect existing tasks
    @Test func switchingOrDisconnectingCurrentTargetDoesNotRedirectQueuedTask() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let net = F16NetworkMonitor(isReachable: true)
        let schema1 = schemaJSON(id: "ds-1")
        let schema2 = schemaJSON(id: "ds-2")
        let transport = F16MockTransport { req, _ in
            if req.httpMethod == "GET" && req.url?.path == "/v1/data_sources/ds-1" {
                return (schema1, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            if req.httpMethod == "GET" && req.url?.path == "/v1/data_sources/ds-2" {
                return (schema2, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            if req.httpMethod == "POST" && req.url?.path == "/v1/pages" {
                return (Data(#"{"object":"page","id":"pg-bound","url":"https://www.notion.so/pg-bound"}"#.utf8),
                        HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            return (Data("{}".utf8), HTTPURLResponse(url: req.url!, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!)
        }

        let (noteStore, _, queueStore, controller, coord, _) = try makeStack(dir: dir, networkMonitor: net, transport: transport)
        _ = try await coord.loadFreshDataSourceSchema(dataSourceID: "ds-1")
        let note = makeNote(in: noteStore)

        // Enqueue offline for ds-1
        net.setReachable(false)
        _ = await coord.enqueueOfflineFromCachedSchema(noteID: note.id, includeTranslation: false)
        #expect(queueStore.tasks.first?.targetDataSourceID == "ds-1")

        // Switch F14 current target to ds-2 while task is queued
        await controller.selectTarget(NotionTarget(id: "ds-2", title: "New DB", kind: .dataSource, parentTitle: nil, url: nil))
        #expect(controller.selectedTarget?.id == "ds-2")
        #expect(queueStore.tasks.first?.targetDataSourceID == "ds-1")

        // Recover network -> Task MUST write to ds-1, NEVER ds-2!
        net.setReachable(true)
        await coord.processQueueIfNeeded()
        let post = try #require(transport.requests.first(where: { $0.method == "POST" && $0.path == "/v1/pages" }))
        #expect((post.jsonObject?["parent"] as? [String: String])?["data_source_id"] == "ds-1")
        #expect(noteStore.notes.first?.notionRecord?.dataSourceID == "ds-1")
        #expect(noteStore.notes.first?.notionRecord?.targetTitle == "Notes DB ds-1")
    }

    // 8. Cancel pending (immediate) vs cancel in-flight sending (must reconcile first!)
    @Test func cancelPendingImmediateAndCancelInFlightReconcilesBeforeCancelling() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let clock = F16Clock()
        let net = F16NetworkMonitor(isReachable: false)
        let schema = schemaJSON(id: "ds-1")
        let gate1 = F16AsyncGate()
        let gate2 = F16AsyncGate()
        let postIndex = F16Box(0)
        let remoteHasWritten = F16Box(true)

        let transport = F16MockTransport { req, _ in
            if req.httpMethod == "GET" {
                return (schema, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            if req.httpMethod == "POST" && req.url?.path == "/v1/pages" {
                let idx = postIndex.get() + 1
                postIndex.set(idx)
                if idx == 1 {
                    await gate1.wait()
                } else {
                    await gate2.wait()
                }
                throw URLError(.timedOut)
            }
            if req.httpMethod == "POST" && req.url?.path == "/v1/data_sources/ds-1/query" {
                if remoteHasWritten.get() {
                    return (Data(#"{"object":"list","results":[{"object":"page","id":"pg-cancel-actually-sent","url":"https://www.notion.so/pg-cancel-actually-sent","in_trash":false}],"has_more":false}"#.utf8),
                            HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
                }
                return (Data(#"{"object":"list","results":[],"has_more":false}"#.utf8),
                        HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            return (Data("{}".utf8), HTTPURLResponse(url: req.url!, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!)
        }

        let (noteStore, _, queueStore, _, coord, _) = try makeStack(dir: dir, clock: clock, networkMonitor: net, waitWindow: 10, transport: transport)
        net.setReachable(true)
        _ = try await coord.loadFreshDataSourceSchema(dataSourceID: "ds-1")

        // Pending cancel -> immediately cancelled, 0 POSTs
        net.setReachable(false)
        let nPending = makeNote(in: noteStore, quote: "Cancel pending")
        let pendingRes = await coord.enqueueOfflineFromCachedSchema(noteID: nPending.id, includeTranslation: false)
        let pendingTaskID = try #require(pendingRes.taskID)
        await coord.cancelTask(taskID: pendingTaskID)
        #expect(queueStore.tasks.first(where: { $0.id == pendingTaskID })?.status == .cancelled)
        #expect(noteStore.notes.first(where: { $0.id == nPending.id })?.notionRecord?.status == .cancelled)
        #expect(transport.requests.filter { $0.method == "POST" && $0.path == "/v1/pages" }.isEmpty)

        func waitUntilSending(noteID: UUID) async throws -> NotionSendTask {
            try await waitUntil {
                queueStore.tasks.contains { $0.noteID == noteID && $0.status == .sending }
            }
            return try #require(queueStore.tasks.first(where: { $0.noteID == noteID }))
        }

        // In-flight cancel when server actually wrote -> must reconcile and become .sent!
        net.setReachable(true)
        let nInFlightSent = makeNote(in: noteStore, quote: "Cancel inflight sent")
        let sendTask1 = Task { @MainActor in
            await coord.confirmAndSend(noteID: nInFlightSent.id, includeTranslation: false)
        }
        let inflightTask1 = try await waitUntilSending(noteID: nInFlightSent.id)
        #expect(inflightTask1.status == .sending)

        await coord.cancelTask(taskID: inflightTask1.id)
        #expect(queueStore.tasks.first(where: { $0.id == inflightTask1.id })?.status != .cancelled)
        gate1.open()
        _ = await sendTask1.value
        clock.advance(by: 15)
        await coord.reconcileTask(taskID: inflightTask1.id)
        #expect(queueStore.tasks.first(where: { $0.id == inflightTask1.id })?.status == .sent)
        #expect(queueStore.tasks.first(where: { $0.id == inflightTask1.id })?.remotePageID == "pg-cancel-actually-sent")

        // In-flight cancel when server did NOT write -> after wait window + empty query -> .cancelled!
        remoteHasWritten.set(false)
        let nInFlightNotSent = makeNote(in: noteStore, quote: "Cancel inflight empty")
        let sendTask2 = Task { @MainActor in
            await coord.confirmAndSend(noteID: nInFlightNotSent.id, includeTranslation: false)
        }
        let inflightTask2 = try await waitUntilSending(noteID: nInFlightNotSent.id)
        #expect(inflightTask2.status == .sending)
        await coord.cancelTask(taskID: inflightTask2.id)
        gate2.open()
        _ = await sendTask2.value
        clock.advance(by: 15)
        await coord.reconcileTask(taskID: inflightTask2.id)
        #expect(queueStore.tasks.first(where: { $0.id == inflightTask2.id })?.status == .cancelled)
    }

    // 9. Deleting notes with pending vs unconfirmed/in-flight tasks
    @Test func deletingNoteCancelsPendingAndRetainsUnconfirmedUntilReconciled() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let clock = F16Clock()
        let net = F16NetworkMonitor(isReachable: false)
        let schema = schemaJSON(id: "ds-1")
        let transport = F16MockTransport { req, _ in
            if req.httpMethod == "GET" {
                return (schema, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            if req.httpMethod == "POST" && req.url?.path == "/v1/pages" {
                throw URLError(.timedOut)
            }
            if req.httpMethod == "POST" && req.url?.path == "/v1/data_sources/ds-1/query" {
                return (Data(#"{"object":"list","results":[{"object":"page","id":"pg-deleted-note-orphan-avoided","url":"https://www.notion.so/pg-orphan","in_trash":false}],"has_more":false}"#.utf8),
                        HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            return (Data("{}".utf8), HTTPURLResponse(url: req.url!, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!)
        }

        let (noteStore, _, queueStore, _, coord, _) = try makeStack(dir: dir, clock: clock, networkMonitor: net, waitWindow: 5, transport: transport)
        net.setReachable(true)
        _ = try await coord.loadFreshDataSourceSchema(dataSourceID: "ds-1")

        // Note 1: pending -> delete note cancels task
        net.setReachable(false)
        let nPending = makeNote(in: noteStore, quote: "Delete pending")
        _ = await coord.enqueueOfflineFromCachedSchema(noteID: nPending.id, includeTranslation: false)
        _ = noteStore.deleteNote(id: nPending.id)
        #expect(queueStore.tasks.first(where: { $0.noteID == nPending.id })?.status == .cancelled)

        // Note 2: unconfirmed -> delete note retains task until reconciled!
        net.setReachable(true)
        let nUnconf = makeNote(in: noteStore, quote: "Delete unconfirmed")
        _ = await coord.confirmAndSend(noteID: nUnconf.id, includeTranslation: false)
        #expect(queueStore.tasks.first(where: { $0.noteID == nUnconf.id })?.status == .unconfirmed)
        _ = noteStore.deleteNote(id: nUnconf.id)
        #expect(noteStore.notes.first(where: { $0.id == nUnconf.id }) == nil)
        let retained = try #require(queueStore.tasks.first(where: { $0.noteID == nUnconf.id }))
        #expect(retained.status == .unconfirmed)
        #expect(retained.noteDeletedLocally)

        // Reconcile retained task -> recovers remote page ID so it is NOT an untracked orphan!
        await coord.reconcileTask(taskID: retained.id)
        let finished = try #require(queueStore.tasks.first(where: { $0.noteID == nUnconf.id }))
        #expect(finished.status == .sent)
        #expect(finished.remotePageID == "pg-deleted-note-orphan-avoided")
    }

    // 10. Query endpoint read-only, write whitelist strict, dedup by Local ID + status, schema incompatibility -> needsAction
    @Test func whitelistsDedupAndSchemaIncompatibilityNeedsAction() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Whitelist assertions
        #expect(NotionReadOnlyClient.isWhitelistedReadOnly(method: "POST", path: "/v1/data_sources/ds-1/query"))
        #expect(!NotionReadOnlyClient.isWhitelistedReadOnly(method: "POST", path: "/v1/pages"))
        #expect(NotionWriteClient.isWhitelistedWrite(method: "POST", path: "/v1/pages"))
        #expect(!NotionWriteClient.isWhitelistedWrite(method: "POST", path: "/v1/data_sources/ds-1/query"))
        #expect(!NotionWriteClient.isWhitelistedWrite(method: "PATCH", path: "/v1/pages/p1"))
        #expect(!NotionWriteClient.isWhitelistedWrite(method: "DELETE", path: "/v1/blocks/b1"))

        let net = F16NetworkMonitor(isReachable: true)
        let validSchema = schemaJSON(id: "ds-1", bookType: "rich_text")
        let incompatibleSchema = schemaJSON(id: "ds-1", bookType: "number") // Book changed to unsupported number!
        let useIncompatible = F16Box(false)

        let transport = F16MockTransport { req, _ in
            if req.httpMethod == "GET" && req.url?.path == "/v1/data_sources/ds-1" {
                let d = useIncompatible.get() ? incompatibleSchema : validSchema
                return (d, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            if req.httpMethod == "POST" && req.url?.path == "/v1/pages" {
                return (Data(#"{"object":"page","id":"pg-ok","url":"https://www.notion.so/pg-ok"}"#.utf8),
                        HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            return (Data("{}".utf8), HTTPURLResponse(url: req.url!, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!)
        }

        let (noteStore, _, queueStore, _, coord, _) = try makeStack(dir: dir, networkMonitor: net, transport: transport)
        _ = try await coord.loadFreshDataSourceSchema(dataSourceID: "ds-1")
        let note1 = makeNote(in: noteStore, quote: "Dedup & Incompat")
        let unselected = makeNote(in: noteStore, quote: "UNCHECKED_NOTE_CANARY")
        _ = unselected

        // Enqueue offline, then try duplicate enqueue -> blocked (only 1 task!)
        net.setReachable(false)
        let first = await coord.enqueueOfflineFromCachedSchema(noteID: note1.id, includeTranslation: false)
        #expect(first.queuedOffline)
        let dup = await coord.enqueueOfflineFromCachedSchema(noteID: note1.id, includeTranslation: false)
        #expect(!dup.succeeded && !dup.queuedOffline)
        #expect(queueStore.tasks.count == 1)

        // Remote schema becomes incompatible before delivery -> transitions to .needsAction with 0 POSTs (no silent rebuild!)
        useIncompatible.set(true)
        net.setReachable(true)
        await coord.processQueueIfNeeded()
        #expect(queueStore.tasks.first?.status == .needsAction)
        #expect(transport.requests.filter { $0.method == "POST" && $0.path == "/v1/pages" }.isEmpty)

        // Verify unselected note never appeared in any request
        let allBodies = transport.requests.compactMap(\.bodyString).joined()
        #expect(!allBodies.contains("UNCHECKED_NOTE_CANARY"))
    }

    // 11. Background Keychain timeout/error pauses queue without looping prompts
    @Test func backgroundKeychainFailurePausesQueueWithoutLooping() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let net = F16NetworkMonitor(isReachable: true)
        let scheduler = F16QueueScheduler()
        let schema = schemaJSON(id: "ds-1")
        let transport = F16MockTransport { req, _ in
            if req.httpMethod == "GET" && req.url?.path == "/v1/users/me" {
                return (Data(#"{"object":"user","id":"bot-1","name":"DD Bot","bot":{"workspace_name":"WS"}}"#.utf8),
                        HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            if req.httpMethod == "GET" && req.url?.path == "/v1/data_sources/ds-1" {
                return (schema, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            return (Data(#"{"object":"page","id":"pg-kc-ok","url":"https://www.notion.so/pg-kc-ok"}"#.utf8),
                    HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
        }

        let (noteStore, _, queueStore, _, coord, creds) = try makeStack(
            dir: dir, networkMonitor: net, scheduler: scheduler, keychainTimeout: 0.2, transport: transport
        )
        _ = try await coord.loadFreshDataSourceSchema(dataSourceID: "ds-1")

        net.setReachable(false)
        let note = makeNote(in: noteStore, quote: "Keychain pause quote")
        _ = await coord.enqueueOfflineFromCachedSchema(noteID: note.id, includeTranslation: false)

        // Simulate Keychain timeout during background recovery -> queue pauses and stops retrying!
        creds.loadDelay = 0.6
        net.setReachable(true)
        await coord.processQueueIfNeeded()
        #expect(queueStore.pauseReason != nil)
        #expect(queueStore.tasks.first?.status == .pending)
        #expect(transport.requests.filter { $0.method == "POST" && $0.path == "/v1/pages" }.isEmpty)

        // Timer ticks must NOT re-prompt Keychain while paused!
        let countBeforeTick = transport.requests.count
        scheduler.fireRepeating()
        try await Task.sleep(for: .milliseconds(30))
        #expect(transport.requests.count == countBeforeTick)
        #expect(queueStore.pauseReason != nil)

        // Once user fixes Keychain and explicitly resumes queue -> succeeds!
        creds.loadDelay = 0
        await coord.resumeQueueAfterReconnect()
        #expect(queueStore.pauseReason == nil)
        #expect(queueStore.tasks.first?.status == .sent)
    }

    // 12. DDREADER_NOTION_QUEUE_PATH env var, corrupt queue isolation, and manual confirm-unsent-and-retry
    @Test func queuePathEnvOverrideCorruptBackupAndManualRetryUnconfirmed() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let customQueuePath = dir.appendingPathComponent("custom-queue.json").path
        #expect(NotionSendQueueStore.defaultStorageURL(environment: [
            "DDREADER_NOTION_QUEUE_PATH": customQueuePath
        ]).path == customQueuePath)

        // Corrupt queue file -> backed up, notes unaffected
        let corruptURL = dir.appendingPathComponent("corrupt-queue.json")
        try Data("{corrupt json".utf8).write(to: corruptURL)
        let corruptStore = NotionSendQueueStore(storageURL: corruptURL)
        corruptStore.load()
        #expect(corruptStore.lastLoadIssue != nil)
        #expect(corruptStore.tasks.isEmpty)

        // Manual "确认未发送并重试" on unmapped-Local-ID unconfirmed task
        let schemaNoLID = schemaJSON(id: "ds-no-lid", includeLocalID: false)
        let failOnce = F16Box(true)
        let transport = F16MockTransport { req, _ in
            if req.httpMethod == "GET" {
                return (schemaNoLID, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            if req.httpMethod == "POST" && req.url?.path == "/v1/pages" {
                if failOnce.get() {
                    failOnce.set(false)
                    throw URLError(.timedOut)
                }
                return (Data(#"{"object":"page","id":"pg-manual-retry","url":"https://www.notion.so/pg-manual-retry"}"#.utf8),
                        HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            return (Data("{}".utf8), HTTPURLResponse(url: req.url!, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!)
        }

        let target = NotionTarget(id: "ds-no-lid", title: "No LID", kind: .dataSource, parentTitle: nil, url: nil)
        let (noteStore, _, queueStore, _, coord, _) = try makeStack(dir: dir, target: target, transport: transport)
        let note = makeNote(in: noteStore, quote: "Manual unsent retry")
        _ = await coord.confirmAndSend(noteID: note.id, includeTranslation: false)
        let task = try #require(queueStore.tasks.first)
        #expect(task.status == .unconfirmed)

        await coord.confirmUnconfirmedAsUnsentAndRetry(taskID: task.id)
        #expect(queueStore.tasks.first?.status == .sent)
        #expect(queueStore.tasks.first?.remotePageID == "pg-manual-retry")
        #expect(noteStore.notes.first?.notionRecord?.status == .sent)
    }

    // 13. Queue window & sidebar controls + delete confirmation copy for pending vs unconfirmed
    @Test func queueWindowAndSidebarControlsRenderBoundTargetAndActions() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let net = F16NetworkMonitor(isReachable: false)
        let schema = schemaJSON(id: "ds-bound")
        let transport = F16MockTransport { req, _ in
            (schema, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
        }
        let target = NotionTarget(id: "ds-bound", title: "Bound DB", kind: .dataSource, parentTitle: nil, url: nil)
        let (noteStore, _, queueStore, controller, coord, _) = try makeStack(dir: dir, target: target, networkMonitor: net, transport: transport)
        net.setReachable(true)
        _ = try await coord.loadFreshDataSourceSchema(dataSourceID: "ds-bound")

        net.setReachable(false)
        let n1 = makeNote(in: noteStore, quote: "UI Queue Quote")
        _ = await coord.enqueueOfflineFromCachedSchema(noteID: n1.id, includeTranslation: false)
        let pendingTask = try #require(queueStore.tasks.first)

        // Switch F14 current target away -> queue window & sidebar delete text still show "Bound DB"
        await controller.selectTarget(NotionTarget(id: "ds-other", title: "Other DB", kind: .dataSource, parentTitle: nil, url: nil))
        let delPendingText = NotesSidebarView.localDeleteConfirmationText(for: n1, activeTask: pendingTask)
        #expect(delPendingText.message.contains("取消该待发送任务"))
        #expect(delPendingText.message.contains("Bound DB"))

        let queueWC = NotionSendQueueWindowController(coordinator: coord)
        queueWC.showWindow(nil)
        queueWC.reload()
        #expect(queueWC.numberOfRows(in: queueWC.tableViewForTest) == 1)
        queueWC.close()

        let reader = Reader(notes: noteStore)
        let sidebar = NotesSidebarView(reader: reader)
        sidebar.notionSendCoordinator = coord
        sidebar.showOffline(fingerprint: n1.documentFingerprint)
        #expect(sidebar.displayedNotes.count == 1)
        #expect(!sidebar.openQueueButton.isHidden)
    }

    // 14. F16-03a: Queue-wide 429 rate limit deadline blocks new sends, queries, and survives restart
    @Test func f16_03a_queueWideRateLimitBlocksNewSendsQueriesAndSurvivesRestart() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let clock = F16Clock()
        let scheduler = F16QueueScheduler()
        let schema = schemaJSON(id: "ds-1")
        let postMode = F16Box("429")
        let queryMode = F16Box("ok")
        let getMode = F16Box("ok")

        let transport = F16MockTransport { req, _ in
            if req.httpMethod == "GET" && req.url?.path == "/v1/data_sources/ds-1" {
                if getMode.get() == "429" {
                    return (Data(#"{"object":"error","status":429,"code":"rate_limited"}"#.utf8),
                            HTTPURLResponse(url: req.url!, statusCode: 429, httpVersion: "HTTP/1.1", headerFields: ["Retry-After": "45"])!)
                }
                return (schema, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            if req.httpMethod == "POST" && req.url?.path == "/v1/pages" {
                if postMode.get() == "429" {
                    return (Data(#"{"object":"error","status":429,"code":"rate_limited"}"#.utf8),
                            HTTPURLResponse(url: req.url!, statusCode: 429, httpVersion: "HTTP/1.1", headerFields: ["Retry-After": "60"])!)
                }
                return (Data(#"{"object":"page","id":"pg-\#(UUID().uuidString.prefix(6))","url":"https://www.notion.so/pg-ok"}"#.utf8),
                        HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            if req.httpMethod == "POST" && req.url?.path == "/v1/data_sources/ds-1/query" {
                if queryMode.get() == "429" {
                    return (Data(#"{"object":"error","status":429,"code":"rate_limited"}"#.utf8),
                            HTTPURLResponse(url: req.url!, statusCode: 429, httpVersion: "HTTP/1.1", headerFields: ["Retry-After": "50"])!)
                }
                return (Data(#"{"object":"list","results":[],"has_more":false}"#.utf8),
                        HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            return (Data("{}".utf8), HTTPURLResponse(url: req.url!, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!)
        }

        let (noteStore1, _, queueStore1, _, coord1, _) = try makeStack(
            dir: dir, clock: clock, scheduler: scheduler, waitWindow: 5, transport: transport
        )
        _ = try await coord1.loadFreshDataSourceSchema(dataSourceID: "ds-1")
        let noteA = makeNote(in: noteStore1, quote: "Note A 429")
        let noteB = makeNote(in: noteStore1, quote: "Note B during 429 window")

        // Create an unconfirmed task C (persisted before 429) to verify query is also blocked in 429 window
        let noteC = makeNote(in: noteStore1, quote: "Note C unconfirmed")
        let taskC = NotionSendTask(
            noteID: noteC.id,
            noteContentHash: NoteStore.contentHash(for: noteC),
            targetDataSourceID: "ds-1",
            targetTitle: "Notes DB ds-1",
            requestSnapshot: NotionDatabasePageCreateRequest(
                parentDataSourceID: "ds-1",
                properties: ["title": .title(["C"]), "prop_local_id": .richText([noteC.id.uuidString])]
            ),
            localIDPropertyID: "prop_local_id",
            status: .unconfirmed,
            attemptCount: 1,
            createdAt: clock.now,
            updatedAt: clock.now,
            unconfirmedAt: clock.now.addingTimeInterval(-30)
        )
        try queueStore1.upsert(taskC)

        // Note A POST returns 429 with Retry-After: 60
        _ = await coord1.confirmAndSend(noteID: noteA.id, includeTranslation: false)
        let deadline = clock.now.addingTimeInterval(60)
        #expect(queueStore1.rateLimitedUntil == deadline)

        // 16 seconds later (still inside 60s window): confirm-send on Note B must NOT send GET or POST!
        clock.advance(by: 16)
        let reqsBeforeB = transport.requests.count
        let resB = await coord1.confirmAndSend(noteID: noteB.id, includeTranslation: false)
        #expect(resB.queuedOffline)
        #expect(transport.requests.count == reqsBeforeB)
        #expect(queueStore1.tasks.first(where: { $0.noteID == noteB.id })?.status == .pending)

        // Timer / processQueueIfNeeded and manual reconcileTask on C must emit ZERO requests in window!
        await coord1.processQueueIfNeeded()
        await coord1.reconcileTask(taskID: taskC.id)
        #expect(transport.requests.count == reqsBeforeB)

        // Restart 10s later (t+26s, still inside 60s window) -> deadline persisted, still blocks requests!
        clock.advance(by: 10)
        let (noteStore2, _, queueStore2, _, coord2, _) = try makeStack(
            dir: dir, clock: clock, scheduler: scheduler, waitWindow: 5, transport: transport
        )
        #expect(queueStore2.rateLimitedUntil == deadline)
        await coord2.processQueueIfNeeded()
        await coord2.reconcileTask(taskID: taskC.id)
        #expect(transport.requests.count == reqsBeforeB)

        // Advance past 60s -> A and B send in order, C reconciles
        clock.advance(by: 35)
        postMode.set("ok")
        await coord2.processQueueIfNeeded()
        #expect(queueStore2.tasks.first(where: { $0.noteID == noteA.id })?.status == .sent)
        #expect(queueStore2.tasks.first(where: { $0.noteID == noteB.id })?.status == .sent)
        #expect(queueStore2.rateLimitedUntil == nil)

        // Also verify 429 from schema GET sets queue-wide rateLimitedUntil
        let noteD = makeNote(in: noteStore2, quote: "Note D schema GET 429")
        let noteE = makeNote(in: noteStore2, quote: "Note E after schema GET 429")
        getMode.set("429")
        _ = await coord2.confirmAndSend(noteID: noteD.id, includeTranslation: false)
        #expect(queueStore2.rateLimitedUntil == clock.now.addingTimeInterval(45))
        let reqsBeforeE = transport.requests.count
        _ = await coord2.confirmAndSend(noteID: noteE.id, includeTranslation: false)
        #expect(transport.requests.count == reqsBeforeE)

        // Also verify 429 from query sets queue-wide rateLimitedUntil
        clock.advance(by: 50)
        getMode.set("ok")
        queryMode.set("429")
        let taskC2 = NotionSendTask(
            noteID: UUID(),
            noteContentHash: "h-c2",
            targetDataSourceID: "ds-1",
            targetTitle: "Notes DB ds-1",
            requestSnapshot: NotionDatabasePageCreateRequest(
                parentDataSourceID: "ds-1",
                properties: ["title": .title(["C2"]), "prop_local_id": .richText([UUID().uuidString])]
            ),
            localIDPropertyID: "prop_local_id",
            status: .unconfirmed,
            attemptCount: 1,
            createdAt: clock.now,
            updatedAt: clock.now,
            unconfirmedAt: clock.now.addingTimeInterval(-20)
        )
        try queueStore2.upsert(taskC2)
        await coord2.reconcileTask(taskID: taskC2.id)
        #expect(queueStore2.rateLimitedUntil == clock.now.addingTimeInterval(50))
    }

    // 15. F16-03b: Pre-write network errors increment attemptCount, grow delay with cap, reset failure streak on recovery
    @Test func f16_03b_preWriteFailuresIncrementAttemptsBackoffWithCapAndResetOnRecovery() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let clock = F16Clock()
        let net = F16NetworkMonitor(isReachable: true)
        let scheduler = F16QueueScheduler()
        let schema = schemaJSON(id: "ds-1")
        let schemaShouldFail = F16Box(true)
        let postShould429 = F16Box(false)

        let transport = F16MockTransport { req, _ in
            if req.httpMethod == "GET" && req.url?.path == "/v1/data_sources/ds-1" {
                if schemaShouldFail.get() {
                    throw URLError(.timedOut)
                }
                return (schema, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            if req.httpMethod == "POST" && req.url?.path == "/v1/pages" {
                if postShould429.get() {
                    return (Data(#"{"object":"error","status":429,"code":"rate_limited"}"#.utf8),
                            HTTPURLResponse(url: req.url!, statusCode: 429, httpVersion: "HTTP/1.1", headerFields: nil)!)
                }
                return (Data(#"{"object":"page","id":"pg-recovered-b","url":"https://www.notion.so/pg-recovered-b"}"#.utf8),
                        HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            return (Data("{}".utf8), HTTPURLResponse(url: req.url!, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!)
        }

        // base=5, max=20, deterministic midpoint jitter (0.2 * 0.5 = +10%) => 5.5, 11.0, 20.0, 20.0
        let base = URL(string: "http://127.0.0.1:18160")!
        let creds = F16MemoryCredentialStore(token: "ntn_f16_secret_token")
        let cfgStore = NotionConfigStore(storageURL: dir.appendingPathComponent("notion-config.json"))
        cfgStore.save(NotionConfig(
            version: NotionConfig.currentVersion,
            workspace: NotionWorkspaceInfo(botID: "bot-1", botName: "DD Bot", workspaceName: "WS"),
            selectedTarget: NotionTarget(id: "ds-1", title: "Notes DB ds-1", kind: .dataSource, parentTitle: nil, url: nil)
        ))
        let readClient = NotionReadOnlyClient(baseURL: base, transport: transport)
        let writeClient = NotionWriteClient(baseURL: base, transport: transport)
        let controller = NotionConnectionController(client: readClient, credentials: creds, configStore: cfgStore, keychainTimeout: 5.0)
        controller.loadSavedState()
        let noteStore = NoteStore(storageURL: dir.appendingPathComponent("notes.json"))
        noteStore.load()
        let queueStore = NotionSendQueueStore(storageURL: dir.appendingPathComponent("notion-send-queue.json"))
        let coord = NotionSendCoordinator(
            connection: controller,
            schemaReader: readClient,
            queryClient: readClient,
            writeClient: writeClient,
            noteStore: noteStore,
            queueStore: queueStore,
            clock: clock,
            networkMonitor: net,
            scheduler: scheduler,
            backoffPolicy: NotionBackoffPolicy(baseDelay: 5, maxDelay: 20, jitterFraction: 0.2, jitterProvider: { $0.upperBound * 0.5 }),
            reconciliationWaitWindow: 15
        )
        coord.loadQueueAndReconcileOnLaunch()

        // Cache schema first while working, then fail pre-write GET
        schemaShouldFail.set(false)
        _ = try await coord.loadFreshDataSourceSchema(dataSourceID: "ds-1")
        schemaShouldFail.set(true)

        net.setReachable(false)
        let note = makeNote(in: noteStore, quote: "Pre-write backoff note")
        _ = await coord.enqueueOfflineFromCachedSchema(noteID: note.id, includeTranslation: false)
        net.setReachable(true)

        var recordedDelays: [TimeInterval] = []
        for expectedAttempt in 1...4 {
            await coord.processQueueIfNeeded()
            let t = try #require(queueStore.tasks.first)
            #expect(t.attemptCount == expectedAttempt)
            #expect(t.preWriteFailureCount == expectedAttempt)
            let nextAt = try #require(t.nextAttemptAt)
            let delay = nextAt.timeIntervalSince(clock.now)
            recordedDelays.append(delay)
            clock.advance(by: delay + 0.1)
        }

        // Delays strictly grow then cap at maxDelay (5.5 < 11.0 < 20.0 == 20.0)
        #expect(recordedDelays[0] < recordedDelays[1])
        #expect(recordedDelays[1] < recordedDelays[2])
        #expect(recordedDelays[2] == 20.0)
        #expect(recordedDelays[3] == 20.0)

        // Verify Queue window displays matching attempt count (4)
        _ = NSApplication.shared
        let queueWC = NotionSendQueueWindowController(coordinator: coord)
        let targetText = queueWC.rowTargetSummaryForTest(at: 0)
        #expect(targetText?.contains("尝试 4 次") == true)
        queueWC.close()

        // Recover pre-write schema GET -> preWriteFailureCount clears to 0 and write succeeds!
        schemaShouldFail.set(false)
        await coord.processQueueIfNeeded()
        let finalTask = try #require(queueStore.tasks.first)
        #expect(finalTask.status == .sent)
        #expect(finalTask.preWriteFailureCount == 0)
        #expect(finalTask.attemptCount >= 1)
    }

    // 16. F16-04: Read-only queue directory surfaces errors, blocks enqueue/pre-sending POST, and guards post-sending
    @Test func f16_04_readOnlyQueueDirSurfacesErrorsBlocksPreSendingPostAndProtectsPostSending() async throws {
        let dir = try makeTempDir()
        defer {
            let queueDir = dir.appendingPathComponent("qdir")
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: queueDir.path)
            try? FileManager.default.removeItem(at: dir)
        }

        let queueDir = dir.appendingPathComponent("qdir")
        try FileManager.default.createDirectory(at: queueDir, withIntermediateDirectories: true)

        let clock = F16Clock()
        let schema = schemaJSON(id: "ds-1")
        let makeReadOnlyDuringPost = F16Box(false)
        let transport = F16MockTransport { req, _ in
            if req.httpMethod == "GET" && req.url?.path == "/v1/data_sources/ds-1" {
                return (schema, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            if req.httpMethod == "POST" && req.url?.path == "/v1/pages" {
                if makeReadOnlyDuringPost.get() {
                    try? FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: queueDir.path)
                }
                return (Data(#"{"object":"page","id":"pg-ro-1","url":"https://www.notion.so/pg-ro-1"}"#.utf8),
                        HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            return (Data("{}".utf8), HTTPURLResponse(url: req.url!, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!)
        }

        let base = URL(string: "http://127.0.0.1:18160")!
        let creds = F16MemoryCredentialStore(token: "ntn_f16_secret_token")
        let cfgStore = NotionConfigStore(storageURL: dir.appendingPathComponent("notion-config.json"))
        cfgStore.save(NotionConfig(
            version: NotionConfig.currentVersion,
            workspace: NotionWorkspaceInfo(botID: "bot-1", botName: "DD Bot", workspaceName: "WS"),
            selectedTarget: NotionTarget(id: "ds-1", title: "Notes DB ds-1", kind: .dataSource, parentTitle: nil, url: nil)
        ))
        let readClient = NotionReadOnlyClient(baseURL: base, transport: transport)
        let writeClient = NotionWriteClient(baseURL: base, transport: transport)
        let controller = NotionConnectionController(client: readClient, credentials: creds, configStore: cfgStore, keychainTimeout: 5.0)
        controller.loadSavedState()
        let noteStore = NoteStore(storageURL: dir.appendingPathComponent("notes.json"))
        noteStore.load()
        let queueStore = NotionSendQueueStore(storageURL: queueDir.appendingPathComponent("notion-send-queue.json"))
        let net = F16NetworkMonitor(isReachable: true)
        let coord = NotionSendCoordinator(
            connection: controller,
            schemaReader: readClient,
            queryClient: readClient,
            writeClient: writeClient,
            noteStore: noteStore,
            queueStore: queueStore,
            clock: clock,
            networkMonitor: net,
            scheduler: F16QueueScheduler(),
            reconciliationWaitWindow: 15
        )
        coord.loadQueueAndReconcileOnLaunch()
        _ = try await coord.loadFreshDataSourceSchema(dataSourceID: "ds-1")

        let note1 = makeNote(in: noteStore, quote: "Readonly enqueue quote", thought: "Keep local note intact")

        // Case 1: Queue dir is read-only at enqueue -> must NOT create task, 0 POSTs, surface error, local note untouched!
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: queueDir.path)
        let roEnqueue = await coord.confirmAndSend(noteID: note1.id, includeTranslation: false)
        #expect(!roEnqueue.succeeded)
        #expect(!roEnqueue.queuedOffline)
        #expect(queueStore.tasks.isEmpty)
        #expect(queueStore.lastSaveError != nil)
        #expect(transport.requests.filter { $0.method == "POST" && $0.path == "/v1/pages" }.isEmpty)
        #expect(noteStore.notes.first(where: { $0.id == note1.id })?.thought == "Keep local note intact")
        #expect(noteStore.notes.first(where: { $0.id == note1.id })?.notionRecord == nil)

        // Restore writable -> enqueue offline -> then make read-only before transitioning to .sending
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: queueDir.path)
        net.setReachable(false)
        let okEnqueue = await coord.enqueueOfflineFromCachedSchema(noteID: note1.id, includeTranslation: false)
        #expect(okEnqueue.queuedOffline)
        #expect(queueStore.lastSaveError == nil)

        // Case 2: Read-only when transitioning .pending -> .sending -> must NOT emit POST, task stays .pending!
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: queueDir.path)
        net.setReachable(true)
        await coord.processQueueIfNeeded()
        #expect(transport.requests.filter { $0.method == "POST" && $0.path == "/v1/pages" }.isEmpty)
        #expect(queueStore.tasks.first?.status == .pending)
        #expect(queueStore.lastSaveError != nil)

        // Case 3: Writable for .sending, then becomes read-only during POST -> post-send save error surfaced & auto-resend blocked!
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: queueDir.path)
        makeReadOnlyDuringPost.set(true)
        await coord.processQueueIfNeeded()
        #expect(transport.requests.filter { $0.method == "POST" && $0.path == "/v1/pages" }.count == 1)
        #expect(queueStore.lastSaveError != nil)
        #expect(queueStore.hasUnpersistedPostSendState)
        #expect(noteStore.notes.first(where: { $0.id == note1.id })?.thought == "Keep local note intact")

        // When permissions recover, retrying persistence clears error and saves .sent state without resending POST
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: queueDir.path)
        let saved = coord.retryPersistQueue()
        #expect(saved)
        #expect(queueStore.lastSaveError == nil)
        #expect(!queueStore.hasUnpersistedPostSendState)
        #expect(queueStore.tasks.first?.status == .sent)
        #expect(transport.requests.filter { $0.method == "POST" && $0.path == "/v1/pages" }.count == 1)

        // Attempting processQueueIfNeeded while unpersisted post-send state exists emits 0 POSTs!
        await coord.processQueueIfNeeded()
        #expect(transport.requests.filter { $0.method == "POST" && $0.path == "/v1/pages" }.count == 1)
    }
}
