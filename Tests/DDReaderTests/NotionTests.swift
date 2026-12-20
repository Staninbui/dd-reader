import AppKit
import Foundation
import PDFKit
import Testing
@testable import DDReader

private struct SilentDict: DictionaryService {
    func lookup(_ term: String) async -> DictionaryReply { .missing }
}

@MainActor
private final class SilentSpeaker: Pronouncing {
    func voices(for language: String) -> [String] { [] }
    func speak(_ term: String, language: String) {}
    func stop() {}
}

private final class InMemoryCredentialStore: NotionCredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var token: String?
    private(set) var saveCount = 0
    private(set) var deleteCount = 0

    init(initialToken: String? = nil) {
        self.token = initialToken
    }

    func loadToken() throws -> String? {
        lock.withLock { token }
    }

    func saveToken(_ token: String) throws {
        lock.withLock {
            self.token = token
            self.saveCount += 1
        }
    }

    func deleteToken() throws {
        lock.withLock {
            self.token = nil
            self.deleteCount += 1
        }
    }
}

private struct RecordedHTTPRequest: Sendable {
    let method: String
    let path: String
    let query: String?
    let authorization: String?
    let notionVersion: String?
    let bodyString: String?
}

private final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    static let lock = NSLock()
    nonisolated(unsafe) static var handler: ((URLRequest, String?) throws -> (HTTPURLResponse, Data))?
    nonisolated(unsafe) static var recorded: [RecordedHTTPRequest] = []

    static func reset(handler: @escaping (URLRequest, String?) throws -> (HTTPURLResponse, Data)) {
        lock.withLock {
            self.recorded = []
            self.handler = handler
        }
    }

    static func snapshot() -> [RecordedHTTPRequest] {
        lock.withLock { recorded }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let bodyData: Data?
        if let direct = request.httpBody {
            bodyData = direct
        } else if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buf = Data()
            var chunk = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&chunk, maxLength: chunk.count)
                if n > 0 { buf.append(chunk, count: n) } else { break }
            }
            bodyData = buf.isEmpty ? nil : buf
        } else {
            bodyData = nil
        }

        let bodyStr = bodyData.flatMap { String(data: $0, encoding: .utf8) }
        let rec = RecordedHTTPRequest(
            method: request.httpMethod ?? "GET",
            path: request.url?.path ?? "",
            query: request.url?.query,
            authorization: request.value(forHTTPHeaderField: "Authorization"),
            notionVersion: request.value(forHTTPHeaderField: "Notion-Version"),
            bodyString: bodyStr
        )
        let currentHandler: ((URLRequest, String?) throws -> (HTTPURLResponse, Data))? = Self.lock.withLock {
            Self.recorded.append(rec)
            return Self.handler
        }

        do {
            guard let currentHandler else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            let (resp, data) = try currentHandler(request, bodyStr)
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private final class ProgrammableTransport: NotionHTTPTransport, @unchecked Sendable {
    private let handler: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    init(handler: @escaping @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)) {
        self.handler = handler
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await handler(request)
    }
}

@MainActor
@Suite(.serialized, .exclusive)
struct NotionTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("DDReader-F14-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makePDF(_ pages: [[String]], to url: URL) throws {
        let data = NSMutableData()
        var mediaBox = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12),
            .foregroundColor: NSColor.black
        ]
        for lines in pages {
            ctx.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            var y: CGFloat = 760
            for line in lines {
                (line as NSString).draw(at: NSPoint(x: 50, y: y), withAttributes: attrs)
                y -= 24
            }
            NSGraphicsContext.restoreGraphicsState()
            ctx.endPDFPage()
        }
        ctx.closePDF()
        try data.write(to: url, options: .atomic)
    }

    private func makeResponse(url: URL, status: Int, headers: [String: String] = [:]) -> HTTPURLResponse {
        HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
    }

    // 1. Constraints A.3 & E.12: API version constant, loopback-only base URL override, corrupt/unknown config safety
    @Test func endpointBaseURLValidationAndCorruptConfigNeverOverwrites() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        #expect(!NotionReadOnlyClient.apiVersion.isEmpty)
        #expect(NotionEndpointConfiguration.officialBaseURL.absoluteString == "https://api.notion.com")

        // Accepted loopback overrides
        #expect(NotionEndpointConfiguration.resolvedBaseURL(environment: [
            "DDREADER_NOTION_BASE_URL": "http://127.0.0.1:8765"
        ]).absoluteString == "http://127.0.0.1:8765")
        #expect(NotionEndpointConfiguration.resolvedBaseURL(environment: [
            "DDREADER_NOTION_BASE_URL": "https://localhost:9001"
        ]).absoluteString == "https://localhost:9001")
        #expect(NotionEndpointConfiguration.resolvedBaseURL(environment: [
            "DDREADER_NOTION_BASE_URL": "http://[::1]:8080"
        ]).absoluteString == "http://[::1]:8080")

        // Rejected non-loopback or non-http(s) overrides fall back to official URL
        for bad in ["https://evil.example.com", "http://192.168.1.5:8080", "file:///etc/passwd", "ftp://127.0.0.1", "not a url", ""] {
            #expect(NotionEndpointConfiguration.resolvedBaseURL(environment: [
                "DDREADER_NOTION_BASE_URL": bad
            ]) == NotionEndpointConfiguration.officialBaseURL, "Should reject \(bad)")
        }

        // Corrupt config -> disconnected, no crash, original file NOT overwritten!
        let corruptURL = dir.appendingPathComponent("corrupt-notion.json")
        let corruptRaw = Data("{invalid notion config".utf8)
        try corruptRaw.write(to: corruptURL)
        let store1 = NotionConfigStore(storageURL: corruptURL)
        store1.load()
        #expect(store1.config.workspace == nil)
        #expect(store1.config.selectedTarget == nil)
        #expect(store1.lastLoadIssue != nil)
        #expect(try Data(contentsOf: corruptURL) == corruptRaw)

        // Unknown future version -> disconnected, no crash, original file NOT overwritten!
        let futureURL = dir.appendingPathComponent("future-notion.json")
        let futureRaw = Data(#"{"version":99,"workspace":{"botID":"b1"}}"#.utf8)
        try futureRaw.write(to: futureURL)
        let store2 = NotionConfigStore(storageURL: futureURL)
        store2.load()
        #expect(store2.config.workspace == nil)
        #expect(store2.config.selectedTarget == nil)
        #expect(store2.lastLoadIssue != nil)
        #expect(try Data(contentsOf: futureURL) == futureRaw)
    }

    // 2. Constraints B.4, C.5, C.6, C.7, E.11: URLProtocol whitelist audit across Connect -> Search/Select -> Preview -> Disconnect
    @Test func readOnlyEndpointWhitelistAcrossConnectSelectPreviewAndDisconnect() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let token = "ntn_test_secret_token_alpha_9988"
        let configURL = dir.appendingPathComponent("notion-config.json")
        let notesURL = dir.appendingPathComponent("notes.json")
        let noteStore = NoteStore(storageURL: notesURL)
        let snap = SelectionSnapshot(
            pageIndex: 0, printedPageLabel: "12", chapterTitle: "Introduction",
            rawQuote: "Original quote.", normalizedQuote: "Original quote.",
            prefix: "", suffix: "",
            lineRects: [CodableRect(CGRect(x: 40, y: 700, width: 100, height: 12))],
            lineRanges: [CodableRange(NSRange(location: 0, length: 15))],
            columnFractionX: 0.2, columnSide: "left"
        )
        let localNote = noteStore.addNote(
            documentFingerprint: "fp-local-1", documentTitle: "TestBook.pdf", pageCount: 10,
            lastPath: "/tmp/TestBook.pdf", source: snap,
            thought: "Local thought must survive disconnect", translation: "本地译文", translationSource: "Apple 设备端翻译"
        )
        _ = noteStore.addHighlight(
            documentFingerprint: "fp-local-1", displayName: "TestBook.pdf", pageCount: 10,
            lastPath: "/tmp/TestBook.pdf", source: snap
        )

        let sessionConfig = URLSessionNotionTransport.makeEphemeralConfiguration()
        #expect(sessionConfig.urlCache == nil)
        #expect(sessionConfig.httpCookieStorage == nil)
        #expect(sessionConfig.httpShouldSetCookies == false)
        sessionConfig.protocolClasses = [StubURLProtocol.self]

        let stubBase = URL(string: "http://127.0.0.1:18080")!
        StubURLProtocol.reset { req, reqBodyStr in
            let url = req.url ?? stubBase
            let path = url.path
            if req.httpMethod == "GET" && path == "/v1/users/me" {
                let body = """
                {"object":"user","id":"bot-1","type":"bot","name":"DD Bot","bot":{"workspace_name":"Personal Reading"}}
                """
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!, Data(body.utf8))
            }
            if req.httpMethod == "POST" && path == "/v1/search" {
                let reqBody = reqBodyStr ?? ""
                if reqBody.contains("cursor-2") {
                    let body = """
                    {"object":"list","results":[{"object":"data_source","id":"ds-2","title":[{"plain_text":"Reading Notes DB"}],"in_trash":false}],"next_cursor":null,"has_more":false}
                    """
                    return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!, Data(body.utf8))
                } else {
                    let body = """
                    {"object":"list","results":[{"object":"page","id":"page-1","in_trash":false,"properties":{"title":{"type":"title","title":[{"plain_text":"Book Hub"}]}}}],"next_cursor":"cursor-2","has_more":true}
                    """
                    return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!, Data(body.utf8))
                }
            }
            if req.httpMethod == "GET" && path == "/v1/data_sources/ds-2" {
                let body = """
                {"object":"data_source","id":"ds-2","title":[{"plain_text":"Reading Notes DB"}],"in_trash":false}
                """
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!, Data(body.utf8))
            }
            return (HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!,
                    Data(#"{"object":"error","status":404,"code":"object_not_found","message":"Not found"}"#.utf8))
        }

        let transport = URLSessionNotionTransport(configuration: sessionConfig)
        let client = NotionReadOnlyClient(baseURL: stubBase, transport: transport)
        let creds = InMemoryCredentialStore()
        let configStore = NotionConfigStore(storageURL: configURL)
        let controller = NotionConnectionController(client: client, credentials: creds, configStore: configStore)

        // Path 1: Connect
        await controller.connect(token: token)
        #expect(controller.state == .connected)
        #expect(controller.workspace?.workspaceName == "Personal Reading")
        #expect(try creds.loadToken() == token)
        #expect(controller.searchResults.count == 1)
        #expect(controller.hasMoreTargets == true)

        // Path 2: Load next page of targets & select data_source target
        await controller.loadMoreTargets()
        #expect(controller.searchResults.count == 2)
        let dsTarget = try #require(controller.searchResults.first(where: { $0.id == "ds-2" }))
        #expect(dsTarget.kind == .dataSource)
        await controller.selectTarget(dsTarget)
        #expect(controller.selectedTarget?.id == "ds-2")
        #expect(controller.selectedTarget?.kind == .dataSource)

        // Config JSON on disk must persist target/workspace and NEVER contain token!
        let savedConfigRaw = try String(contentsOf: configURL, encoding: .utf8)
        #expect(savedConfigRaw.contains("ds-2"))
        #expect(!savedConfigRaw.contains(token))

        // Path 3: Preview (must emit ZERO HTTP requests)
        let requestsBeforePreview = StubURLProtocol.snapshot().count
        let payload = NotionNoteSendPayload.build(from: localNote, target: controller.selectedTarget, includeTranslation: true)
        #expect(payload.target?.id == "ds-2")
        #expect(StubURLProtocol.snapshot().count == requestsBeforePreview)

        // Path 4: Disconnect (deletes keychain token, clears workspace & target, keeps NoteStore intact)
        controller.disconnect()
        #expect(controller.state == .disconnected)
        #expect(controller.workspace == nil)
        #expect(controller.selectedTarget == nil)
        #expect(try creds.loadToken() == nil)
        #expect(noteStore.notes.count == 1 && noteStore.highlights.count == 1)

        // Attempting target search after disconnect must send ZERO requests with old token!
        let countAfterDisconnect = StubURLProtocol.snapshot().count
        await controller.searchTargets(query: "anything")
        #expect(StubURLProtocol.snapshot().count == countAfterDisconnect)

        // Whitelist audit: EVERY recorded request across all 4 paths must be read-only whitelisted,
        // carry Notion-Version constant, and send token ONLY in Authorization header!
        let allRecorded = StubURLProtocol.snapshot()
        #expect(allRecorded.count >= 4)
        for req in allRecorded {
            #expect(NotionReadOnlyClient.isWhitelistedReadOnly(method: req.method, path: req.path),
                    "Non-whitelisted request detected: \(req.method) \(req.path)")
            #expect(req.notionVersion == NotionReadOnlyClient.apiVersion)
            #expect(req.authorization == "Bearer \(token)")
            #expect(req.query?.contains(token) != true)
            #expect(req.bodyString?.contains(token) != true)
        }
        // Explicitly assert write endpoints are rejected by the whitelist!
        #expect(!NotionReadOnlyClient.isWhitelistedReadOnly(method: "POST", path: "/v1/pages"))
        #expect(!NotionReadOnlyClient.isWhitelistedReadOnly(method: "PATCH", path: "/v1/blocks/abc/children"))
        #expect(!NotionReadOnlyClient.isWhitelistedReadOnly(method: "PATCH", path: "/v1/pages/abc"))
        #expect(!NotionReadOnlyClient.isWhitelistedReadOnly(method: "DELETE", path: "/v1/blocks/abc"))
    }

    // 3. Constraints C.6 & D.9: Error classification, official error codes, failed connect never saves token, no auto-retry on 429
    @Test func errorClassificationMappingAndNoTokenSavedOnFailure() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let secretToken = "ntn_do_not_save_or_leak_777"
        let base = URL(string: "http://127.0.0.1:18081")!

        // 401 unauthorized -> invalidCredentials, token NOT saved, token NOT leaked in feedback
        do {
            let creds = InMemoryCredentialStore()
            let transport = ProgrammableTransport { req in
                let data = Data(#"{"object":"error","status":401,"code":"unauthorized","message":"API token is invalid."}"#.utf8)
                return (data, HTTPURLResponse(url: req.url!, statusCode: 401, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            let controller = NotionConnectionController(
                client: NotionReadOnlyClient(baseURL: base, transport: transport),
                credentials: creds,
                configStore: NotionConfigStore(storageURL: dir.appendingPathComponent("c401.json"))
            )
            await controller.connect(token: secretToken)
            #expect(controller.state == .disconnected)
            #expect(controller.feedback.category == .invalidCredentials)
            #expect(try creds.loadToken() == nil)
            #expect(creds.saveCount == 0)
            #expect(!controller.feedback.message.contains(secretToken))
        }

        // 403 restricted_resource -> insufficientPermissions, token NOT saved
        do {
            let creds = InMemoryCredentialStore()
            let transport = ProgrammableTransport { req in
                let data = Data(#"{"object":"error","status":403,"code":"restricted_resource","message":"Forbidden"}"#.utf8)
                return (data, HTTPURLResponse(url: req.url!, statusCode: 403, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            let controller = NotionConnectionController(
                client: NotionReadOnlyClient(baseURL: base, transport: transport),
                credentials: creds,
                configStore: NotionConfigStore(storageURL: dir.appendingPathComponent("c403.json"))
            )
            await controller.connect(token: secretToken)
            #expect(controller.feedback.category == .insufficientPermissions)
            #expect(try creds.loadToken() == nil)
        }

        // 404 object_not_found & trashed target -> targetInaccessible (mentions 添加连接), no silent redirect
        do {
            let creds = InMemoryCredentialStore(initialToken: secretToken)
            let target = NotionTarget(id: "page-missing", title: "Old Page", kind: .page, parentTitle: nil, url: nil)
            let cfgStore = NotionConfigStore(storageURL: dir.appendingPathComponent("c404.json"))
            cfgStore.save(NotionConfig(version: NotionConfig.currentVersion,
                                       workspace: NotionWorkspaceInfo(botID: "b", botName: "Bot", workspaceName: "WS"),
                                       selectedTarget: target))
            let transport = ProgrammableTransport { req in
                let data = Data(#"{"object":"error","status":404,"code":"object_not_found","message":"Not found"}"#.utf8)
                return (data, HTTPURLResponse(url: req.url!, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            let controller = NotionConnectionController(
                client: NotionReadOnlyClient(baseURL: base, transport: transport),
                credentials: creds,
                configStore: cfgStore
            )
            controller.loadSavedState()
            await controller.verifySelectedTarget()
            #expect(controller.feedback.category == .targetInaccessible)
            #expect(controller.feedback.nextStep.contains("添加连接"))
            #expect(controller.selectedTarget?.id == "page-missing")
        }

        // Trashed / archived target (in_trash: true) -> targetInaccessible, no silent redirect
        do {
            let creds = InMemoryCredentialStore(initialToken: secretToken)
            let target = NotionTarget(id: "ds-trashed", title: "Deleted DB", kind: .dataSource, parentTitle: nil, url: nil)
            let cfgStore = NotionConfigStore(storageURL: dir.appendingPathComponent("ctrashed.json"))
            cfgStore.save(NotionConfig(version: NotionConfig.currentVersion,
                                       workspace: NotionWorkspaceInfo(botID: "b", botName: "Bot", workspaceName: "WS"),
                                       selectedTarget: target))
            let transport = ProgrammableTransport { req in
                let data = Data(#"{"object":"data_source","id":"ds-trashed","title":[{"plain_text":"Deleted DB"}],"in_trash":true}"#.utf8)
                return (data, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            let controller = NotionConnectionController(
                client: NotionReadOnlyClient(baseURL: base, transport: transport),
                credentials: creds,
                configStore: cfgStore
            )
            controller.loadSavedState()
            await controller.verifySelectedTarget()
            #expect(controller.feedback.category == .targetInaccessible)
            #expect(controller.selectedTarget?.id == "ds-trashed")
        }

        // 429 rate_limited -> rateLimited, NO auto-retry (request count == 1)
        do {
            let counter = LockedCounter()
            let creds = InMemoryCredentialStore()
            let transport = ProgrammableTransport { req in
                counter.increment()
                let data = Data(#"{"object":"error","status":429,"code":"rate_limited","message":"Rate limited"}"#.utf8)
                return (data, HTTPURLResponse(url: req.url!, statusCode: 429, httpVersion: "HTTP/1.1", headerFields: ["Retry-After": "12"])!)
            }
            let controller = NotionConnectionController(
                client: NotionReadOnlyClient(baseURL: base, transport: transport),
                credentials: creds,
                configStore: NotionConfigStore(storageURL: dir.appendingPathComponent("c429.json"))
            )
            await controller.connect(token: secretToken)
            #expect(controller.feedback.category == .rateLimited)
            #expect(counter.value == 1)
        }

        // Network timeout / offline -> networkUnavailableOrTimeout
        do {
            let creds = InMemoryCredentialStore()
            let transport = ProgrammableTransport { _ in
                throw URLError(.timedOut)
            }
            let controller = NotionConnectionController(
                client: NotionReadOnlyClient(baseURL: base, transport: transport),
                credentials: creds,
                configStore: NotionConfigStore(storageURL: dir.appendingPathComponent("ctimeout.json"))
            )
            await controller.connect(token: secretToken)
            #expect(controller.feedback.category == .networkUnavailableOrTimeout)
            #expect(try creds.loadToken() == nil)
        }
    }

    // 4. Constraint C.8: Race conditions (disconnect / replace token / overlapping search) never overwrite with stale results
    @Test func raceConditionsNeverWriteStaleTokenOrRevertState() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let base = URL(string: "http://127.0.0.1:18082")!

        // Case A: Connect in flight -> disconnect before response -> late response MUST NOT save token or mark connected!
        let gateA = AsyncGate()
        let credsA = InMemoryCredentialStore()
        let inFlightA = LockedCounter()
        let transportA = ProgrammableTransport { req in
            inFlightA.increment()
            await gateA.wait()
            let body = Data(#"{"object":"user","id":"b1","type":"bot","name":"LateBot","bot":{"workspace_name":"StaleWS"}}"#.utf8)
            return (body, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
        }
        let controllerA = NotionConnectionController(
            client: NotionReadOnlyClient(baseURL: base, transport: transportA),
            credentials: credsA,
            configStore: NotionConfigStore(storageURL: dir.appendingPathComponent("race-a.json"))
        )
        let t1 = Task { @MainActor in await controllerA.connect(token: "ntn_stale_token") }
        try await waitUntil { inFlightA.value > 0 }
        controllerA.disconnect()
        gateA.open()
        await t1.value
        #expect(controllerA.state == .disconnected)
        #expect(controllerA.workspace == nil)
        #expect(try credsA.loadToken() == nil)

        // Case B: Slow Token A replaced by fast Token B -> Token B wins, late Token A cannot overwrite Keychain or workspace!
        let gateSlow = AsyncGate()
        let credsB = InMemoryCredentialStore()
        let inFlightB = LockedCounter()
        let transportB = ProgrammableTransport { req in
            let auth = req.value(forHTTPHeaderField: "Authorization") ?? ""
            if req.url?.path == "/v1/users/me" {
                if auth.contains("token_A") {
                    inFlightB.increment()
                    await gateSlow.wait()
                    let body = Data(#"{"object":"user","id":"bA","type":"bot","name":"BotA","bot":{"workspace_name":"WS_A"}}"#.utf8)
                    return (body, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
                } else {
                    let body = Data(#"{"object":"user","id":"bB","type":"bot","name":"BotB","bot":{"workspace_name":"WS_B"}}"#.utf8)
                    return (body, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
                }
            }
            let empty = Data(#"{"object":"list","results":[],"next_cursor":null,"has_more":false}"#.utf8)
            return (empty, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
        }
        let controllerB = NotionConnectionController(
            client: NotionReadOnlyClient(baseURL: base, transport: transportB),
            credentials: credsB,
            configStore: NotionConfigStore(storageURL: dir.appendingPathComponent("race-b.json"))
        )
        let taskA = Task { @MainActor in await controllerB.connect(token: "token_A") }
        try await waitUntil { inFlightB.value > 0 }
        await controllerB.connect(token: "token_B")
        #expect(controllerB.workspace?.workspaceName == "WS_B")
        #expect(try credsB.loadToken() == "token_B")
        gateSlow.open()
        await taskA.value
        #expect(controllerB.workspace?.workspaceName == "WS_B")
        #expect(try credsB.loadToken() == "token_B")

        // Case C: Overlapping target search ("old" slow vs "new" fast) -> late "old" result MUST NOT overwrite "new"!
        let gateOldSearch = AsyncGate()
        let inFlightC = LockedCounter()
        let transportC = ProgrammableTransport { req in
            let bodyStr = req.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            if bodyStr.contains("old") {
                inFlightC.increment()
                await gateOldSearch.wait()
                let data = Data(#"{"object":"list","results":[{"object":"page","id":"p-old","in_trash":false,"properties":{"title":{"type":"title","title":[{"plain_text":"Old Match"}]}}}],"next_cursor":null,"has_more":false}"#.utf8)
                return (data, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            let data = Data(#"{"object":"list","results":[{"object":"page","id":"p-new","in_trash":false,"properties":{"title":{"type":"title","title":[{"plain_text":"New Match"}]}}}],"next_cursor":null,"has_more":false}"#.utf8)
            return (data, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
        }
        let credsC = InMemoryCredentialStore(initialToken: "token_C")
        let cfgC = NotionConfigStore(storageURL: dir.appendingPathComponent("race-c.json"))
        cfgC.save(NotionConfig(version: NotionConfig.currentVersion,
                               workspace: NotionWorkspaceInfo(botID: "bC", botName: "BotC", workspaceName: "WS_C"),
                               selectedTarget: nil))
        let controllerC = NotionConnectionController(
            client: NotionReadOnlyClient(baseURL: base, transport: transportC),
            credentials: credsC,
            configStore: cfgC
        )
        controllerC.loadSavedState()
        let oldSearchTask = Task { @MainActor in await controllerC.searchTargets(query: "old") }
        try await waitUntil { inFlightC.value > 0 }
        await controllerC.searchTargets(query: "new")
        #expect(controllerC.searchResults.map(\.id) == ["p-new"])
        gateOldSearch.open()
        await oldSearchTask.value
        #expect(controllerC.searchResults.map(\.id) == ["p-new"])
    }

    // 5. Constraint D.10: Hanging network never blocks highlighting, saving notes, or page turning on main thread
    @Test func hangingNetworkDoesNotBlockReadingHighlightingSavingOrPageTurn() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let pdfURL = dir.appendingPathComponent("NonBlocking.pdf")
        try makePDF([
            ["Page one technical sentence for highlight and note."],
            ["Page two target sentence after turning page."]
        ], to: pdfURL)

        let cancelled = LockedCounter()
        let hangingTransport = ProgrammableTransport { _ in
            try await withTaskCancellationHandler {
                try await Task.sleep(for: .seconds(60))
                throw URLError(.timedOut)
            } onCancel: {
                cancelled.increment()
            }
        }
        let controller = NotionConnectionController(
            client: NotionReadOnlyClient(baseURL: URL(string: "http://127.0.0.1:18083")!, transport: hangingTransport),
            credentials: InMemoryCredentialStore(),
            configStore: NotionConfigStore(storageURL: dir.appendingPathComponent("hang.json"))
        )

        // Start hanging connection in background Task
        let hangingTask = Task { @MainActor in
            await controller.connect(token: "ntn_hanging")
        }
        try await waitUntil { controller.state == .connecting }
        #expect(controller.state == .connecting)

        // While network hangs, reading, highlighting, saving notes, and turning pages MUST work smoothly!
        let noteStore = NoteStore(storageURL: dir.appendingPathComponent("notes.json"))
        let r = Reader(notes: noteStore)
        let w = ReadingWindow(contentRect: NSRect(x: 0, y: 0, width: 880, height: 680),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        let space = ReadingWorkspace(reader: r, dictionary: DictionarySession(service: SilentDict(), speaker: SilentSpeaker()))
        w.contentView = space
        w.reader = r
        try r.open(pdfURL)

        let p1 = try #require(r.view.document?.page(at: 0))
        let range = (try #require(p1.string) as NSString).range(of: "technical sentence")
        r.view.currentSelection = p1.selection(for: range)
        let hl = r.highlightCurrentSelection(undoManager: w.undoManager)
        #expect(hl != nil && noteStore.highlights.count == 1)
        let snap = try #require(r.currentSelectionSnapshot())
        let note = r.saveNote(from: snap, thought: "网络卡住时依然流畅保存", translation: nil, translationSource: nil)
        #expect(note != nil && noteStore.notes.count == 1)
        r.jump("2")
        #expect(r.pageNumber == 2)

        // Disconnect cancels hanging request cleanly!
        controller.disconnect()
        await hangingTask.value
        #expect(cancelled.value >= 1)
        #expect(controller.state == .disconnected)
    }

    // 6. Constraints E.13, E.14, E.15: Pure payload, both preview forms, raw vs normalized quote, missing chapter, cross-page printed pages, translation toggle, and CANARY leak check
    @Test func previewPayloadBothFormsTranslationToggleAndCanaryExclusion() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let pathCanary = "/Users/canary/SECRET_PATH_CANARY_9911/Paper.pdf"
        let fpCanary = "FINGERPRINT_CANARY_8822"
        let prefixCanary = "PREFIX_CANARY_7733"
        let suffixCanary = "SUFFIX_CANARY_6644"
        let secondNoteCanary = "SECOND_NOTE_CANARY_5555"
        let tokenCanary = "ntn_TOKEN_CANARY_4466"

        let store = NoteStore(storageURL: dir.appendingPathComponent("canary-notes.json"))
        let snap1 = SelectionSnapshot(
            pageIndex: 2, printedPageLabel: "14", chapterTitle: nil,
            rawQuote: "repre-\nsentation learning",
            normalizedQuote: "representation learning",
            prefix: prefixCanary, suffix: suffixCanary,
            lineRects: [CodableRect(CGRect(x: 40, y: 600, width: 140, height: 12))],
            lineRanges: [CodableRange(NSRange(location: 10, length: 24))],
            columnFractionX: 0.25, columnSide: "left",
            pageRegions: [
                PageRegion(pageIndex: 2, printedPageLabel: "14", lineRects: [CodableRect(CGRect(x: 40, y: 100, width: 100, height: 12))], lineRanges: [CodableRange(NSRange(location: 10, length: 12))]),
                PageRegion(pageIndex: 3, printedPageLabel: "15", lineRects: [CodableRect(CGRect(x: 40, y: 740, width: 100, height: 12))], lineRanges: [CodableRange(NSRange(location: 0, length: 12))])
            ]
        )
        let note1 = store.addNote(
            documentFingerprint: fpCanary, documentTitle: "DeepLearning.pdf", pageCount: 200,
            lastPath: pathCanary, source: snap1,
            thought: "核心表示学习观点", translation: "表示学习译文", translationSource: "Apple 设备端翻译"
        )
        _ = store.addNote(
            documentFingerprint: fpCanary, documentTitle: "DeepLearning.pdf", pageCount: 200,
            lastPath: pathCanary, source: snap1,
            thought: secondNoteCanary, translation: nil, translationSource: nil
        )

        // Build payload without connection (target == nil)
        let payloadWithTr = NotionNoteSendPayload.build(from: note1, target: nil, includeTranslation: true)
        #expect(payloadWithTr.target == nil)
        #expect(payloadWithTr.localNoteID == note1.id)
        #expect(payloadWithTr.bookTitle == "DeepLearning")
        #expect(payloadWithTr.chapter.isEmpty)
        #expect(payloadWithTr.pageDisplay.contains("14") && payloadWithTr.pageDisplay.contains("15"))
        #expect(payloadWithTr.hasDistinctRawQuote == true)
        #expect(payloadWithTr.rawQuote == "repre-\nsentation learning")
        #expect(payloadWithTr.normalizedQuote == "representation learning")
        #expect(payloadWithTr.translation == "表示学习译文")

        // Uncheck translation -> removes from preview ONLY, local ReadingNote untouched!
        let payloadNoTr = NotionNoteSendPayload.build(from: note1, target: nil, includeTranslation: false)
        #expect(payloadNoTr.translation == nil)
        #expect(store.notes.first(where: { $0.id == note1.id })?.translation == "表示学习译文")

        // No printed page label -> falls back to "PDF 第 N 页"
        let snapPdfOnly = SelectionSnapshot(
            pageIndex: 4, printedPageLabel: nil, chapterTitle: "Chapter 5",
            rawQuote: "Same quote", normalizedQuote: "Same quote",
            prefix: "", suffix: "", lineRects: [], lineRanges: [],
            columnFractionX: 0.5, columnSide: nil
        )
        let notePdfOnly = ReadingNote(
            id: UUID(), documentFingerprint: "fp", documentTitle: "Book.pdf", pageCount: 10,
            source: snapPdfOnly, thought: "", translation: nil, translationSource: nil,
            createdAt: Date(), updatedAt: Date()
        )
        let payloadPdfOnly = NotionNoteSendPayload.build(from: notePdfOnly, target: nil, includeTranslation: true)
        #expect(payloadPdfOnly.pageDisplay == "PDF 第 5 页")
        #expect(payloadPdfOnly.chapter == "Chapter 5")
        #expect(payloadPdfOnly.hasDistinctRawQuote == false)

        // Render BOTH forms & encode payload JSON -> verify contents & CANARY exclusion!
        let pageText = NotionPreviewFormatter.renderPerBookPagePreview(payloadWithTr)
        let dbRows = NotionPreviewFormatter.renderDatabaseItemPreview(payloadWithTr)
        let dbText = dbRows.map { "\($0.field): \($0.value)" }.joined(separator: "\n")
        let encoded = try String(data: JSONEncoder().encode(payloadWithTr), encoding: .utf8) ?? ""

        // Required visible elements
        #expect(pageText.contains("未选择"))
        #expect(pageText.contains("repre-\nsentation learning"))
        #expect(pageText.contains("representation learning"))
        #expect(pageText.contains("核心表示学习观点"))
        #expect(!pageText.contains("未识别"))
        #expect(pageText.contains(note1.id.uuidString))
        #expect(dbText.contains("未选择"))
        #expect(dbText.contains("核心表示学习观点"))
        #expect(dbText.contains("表示学习译文"))

        // Canary exclusion across payload JSON + both preview renderings + NoteStore JSON (token)!
        let allOutputs = [encoded, pageText, dbText]
        for canary in [pathCanary, fpCanary, prefixCanary, suffixCanary, secondNoteCanary, tokenCanary] {
            for output in allOutputs {
                #expect(!output.contains(canary), "Canary leaked: \(canary)")
            }
        }
        let notesDisk = try String(contentsOf: dir.appendingPathComponent("canary-notes.json"), encoding: .utf8)
        #expect(!notesDisk.contains(tokenCanary))
    }

    // 7. Constraints A.1, C.5, E.13: Real SettingsWindow & PreviewWindow UI (secure input, cleared after connect, aux window close preserves reading window)
    @Test func settingsAndPreviewWindowsBehaveAsNonModalAuxiliaryWindows() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let base = URL(string: "http://127.0.0.1:18084")!
        let creds = InMemoryCredentialStore()
        let transport = ProgrammableTransport { req in
            if req.url?.path == "/v1/users/me" {
                let body = Data(#"{"object":"user","id":"b1","type":"bot","name":"Bot","bot":{"workspace_name":"MyWS"}}"#.utf8)
                return (body, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            let list = Data(#"{"object":"list","results":[],"next_cursor":null,"has_more":false}"#.utf8)
            return (list, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
        }
        let controller = NotionConnectionController(
            client: NotionReadOnlyClient(baseURL: base, transport: transport),
            credentials: creds,
            configStore: NotionConfigStore(storageURL: dir.appendingPathComponent("ui-cfg.json"))
        )

        // Reading window stays open when Settings auxiliary window closes!
        let readingWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
                                     styleMask: [.titled, .closable], backing: .buffered, defer: false)
        readingWindow.orderFront(nil)
        defer { readingWindow.orderOut(nil) }

        let settingsWC = NotionSettingsWindowController(controller: controller)
        settingsWC.showWindow(nil)
        let fieldAsControl: NSControl = settingsWC.tokenField
        #expect(fieldAsControl is NSSecureTextField)
        settingsWC.tokenField.stringValue = "ntn_secret_ui_token"
        await controller.connect(token: settingsWC.tokenField.stringValue)
        settingsWC.refresh()
        // After successful connection, token field is cleared and never shows the token!
        #expect(settingsWC.tokenField.stringValue.isEmpty)
        #expect(!settingsWC.statusLabel.stringValue.contains("ntn_secret_ui_token"))
        settingsWC.close()
        #expect(readingWindow.isVisible)

        // Preview window works without connection & toggles translation live without modifying ReadingNote!
        let snap = SelectionSnapshot(
            pageIndex: 0, printedPageLabel: "1", chapterTitle: "Sec 1",
            rawQuote: "Quote A", normalizedQuote: "Quote A",
            prefix: "", suffix: "", lineRects: [], lineRanges: [],
            columnFractionX: 0.3, columnSide: nil
        )
        let note = ReadingNote(
            id: UUID(), documentFingerprint: "fp", documentTitle: "Sample.pdf", pageCount: 2,
            source: snap, thought: "Idea", translation: "译文内容", translationSource: "Apple 设备端翻译",
            createdAt: Date(), updatedAt: Date()
        )
        let previewWC = NotionPreviewWindowController(note: note, target: nil)
        previewWC.showWindow(nil)
        #expect(previewWC.includeTranslationCheckbox.state == .on)
        #expect(previewWC.pagePreviewView.string.contains("译文内容"))
        #expect(previewWC.databasePreviewView.string.contains("译文内容"))
        previewWC.setIncludeTranslation(false)
        #expect(!previewWC.pagePreviewView.string.contains("译文内容"))
        #expect(!previewWC.databasePreviewView.string.contains("译文内容"))
        #expect(note.translation == "译文内容")
        previewWC.close()
    }

    // 8. Constraint F.16: Opt-in real macOS Keychain round-trip (skipped in default swift test)
    @Test func realKeychainRoundTripWhenExplicitlyEnabled() throws {
        guard ProcessInfo.processInfo.environment["DDREADER_RUN_REAL_KEYCHAIN_TEST"] == "1" else { return }
        let uniqueService = "com.ddreader.notion.test.\(UUID().uuidString)"
        let store = KeychainNotionCredentialStore(service: uniqueService, account: "test-token")
        defer { try? store.deleteToken() }

        #expect(try store.loadToken() == nil)
        try store.saveToken("ntn_keychain_roundtrip_probe")
        #expect(try store.loadToken() == "ntn_keychain_roundtrip_probe")
        try store.saveToken("ntn_keychain_updated_probe")
        #expect(try store.loadToken() == "ntn_keychain_updated_probe")
        try store.deleteToken()
        #expect(try store.loadToken() == nil)
    }

    // 9. F14-A regression: Launch loadSavedState() must NEVER touch Keychain; off-main-thread Keychain read with timeout never blocks UI/reading
    @Test func blockingKeychainDoesNotBlockStartupWindowReadingHighlightingOrSaving() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let pdfURL = dir.appendingPathComponent("KeychainNonBlock.pdf")
        try makePDF([
            ["Page one sentence while keychain prompts."],
            ["Page two sentence after page turn."]
        ], to: pdfURL)

        let cfgURL = dir.appendingPathComponent("notion-with-ws.json")
        let cfgStore = NotionConfigStore(storageURL: cfgURL)
        cfgStore.save(NotionConfig(
            version: NotionConfig.currentVersion,
            workspace: NotionWorkspaceInfo(botID: "bot-1", botName: "DD Bot", workspaceName: "SavedWS"),
            selectedTarget: NotionTarget(id: "p-1", title: "Saved Page", kind: .page, parentTitle: nil, url: nil)
        ))

        let blockingCreds = BlockingCredentialStore(blockDuration: 0.6)
        let client = ScriptedNotionClient()
        let controller = NotionConnectionController(
            client: client,
            credentials: blockingCreds,
            configStore: cfgStore,
            keychainTimeout: 0.15
        )

        // 1) Startup loadSavedState() MUST NOT call Keychain at all and must complete immediately!
        let t0 = CFAbsoluteTimeGetCurrent()
        controller.loadSavedState()
        let startupElapsed = CFAbsoluteTimeGetCurrent() - t0
        #expect(startupElapsed < 0.1, "Startup loadSavedState blocked for \(startupElapsed)s")
        #expect(blockingCreds.loadCallCount == 0, "loadSavedState must not access Keychain during launch")
        #expect(controller.state == .connected)
        #expect(controller.workspace?.workspaceName == "SavedWS")
        #expect(controller.selectedTarget?.id == "p-1")

        // 2) When config has NO workspace, operations must NEVER touch Keychain either!
        let emptyCfgStore = NotionConfigStore(storageURL: dir.appendingPathComponent("empty-cfg.json"))
        let emptyCreds = BlockingCredentialStore(blockDuration: 0.6)
        let emptyController = NotionConnectionController(
            client: client,
            credentials: emptyCreds,
            configStore: emptyCfgStore,
            keychainTimeout: 0.15
        )
        emptyController.loadSavedState()
        await emptyController.recheckSavedConnection()
        await emptyController.searchTargets(query: "test")
        #expect(emptyCreds.loadCallCount == 0)

        // 3) First real Keychain read (recheckSavedConnection) runs OFF the main thread, shows reading banner,
        //    never blocks opening PDF / highlighting / saving note / page turning, and times out cleanly!
        let recheckTask = Task { @MainActor in
            await controller.recheckSavedConnection()
        }
        try await waitUntil { blockingCreds.loadCallCount == 1 }
        #expect(blockingCreds.loadCallCount == 1)
        #expect(blockingCreds.calledOnMainThread == false, "Keychain loadToken must never run on the main thread")
        #expect(controller.feedback.title.contains("钥匙串"))

        // Perform full local reading workflow while Keychain is blocked!
        let noteStore = NoteStore(storageURL: dir.appendingPathComponent("notes.json"))
        let r = Reader(notes: noteStore)
        let w = ReadingWindow(contentRect: NSRect(x: 0, y: 0, width: 880, height: 680),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        let space = ReadingWorkspace(reader: r, dictionary: DictionarySession(service: SilentDict(), speaker: SilentSpeaker()))
        w.contentView = space
        w.reader = r
        try r.open(pdfURL)
        let p1 = try #require(r.view.document?.page(at: 0))
        let range = (try #require(p1.string) as NSString).range(of: "keychain prompts")
        r.view.currentSelection = p1.selection(for: range)
        let hl = r.highlightCurrentSelection(undoManager: w.undoManager)
        #expect(hl != nil && noteStore.highlights.count == 1)
        let snap = try #require(r.currentSelectionSnapshot())
        let note = r.saveNote(from: snap, thought: "钥匙串阻塞时仍能正常记笔记", translation: nil, translationSource: nil)
        #expect(note != nil && noteStore.notes.count == 1)
        r.jump("2")
        #expect(r.pageNumber == 2)

        await recheckTask.value
        // Timed out cleanly with clear Chinese feedback about Keychain failure/timeout
        #expect(controller.feedback.title.contains("钥匙串"))
        #expect(controller.feedback.nextStep.contains("本地阅读"))
    }

    // 10. F14-B regression: Saved token 401 during recheck must NOT say "未保存", must transition out of .connected,
    //     and subsequent successful searchTargets must clear the stale error banner!
    @Test func savedTokenRecheck401UpdatesStateWithoutUnsavedWordingAndSuccessClearsErrorBanner() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let creds = InMemoryCredentialStore()
        let cfgStore = NotionConfigStore(storageURL: dir.appendingPathComponent("f14b-cfg.json"))
        let client = ScriptedNotionClient()
        let controller = NotionConnectionController(client: client, credentials: creds, configStore: cfgStore)

        // Step 1: Initial connect succeeds -> token saved in Keychain, state == .connected
        client.verifyResult = .success(NotionWorkspaceInfo(botID: "bot-1", botName: "DD Bot", workspaceName: "WS"))
        client.searchResult = .success(NotionTargetPage(targets: [], nextCursor: nil, hasMore: false))
        await controller.connect(token: "ntn_saved_valid_1")
        #expect(controller.state == .connected)
        #expect(try creds.loadToken() == "ntn_saved_valid_1")

        // Step 2: Notion starts returning 401 -> user clicks "重新检查"
        client.verifyResult = .failure(.invalidCredentials)
        await controller.recheckSavedConnection()
        #expect(controller.state == .needsReconnect, "State must not remain .connected after saved token 401")
        #expect(controller.feedback.category == .invalidCredentials)
        #expect(!controller.feedback.message.contains("未保存"), "Saved token rejection must not say 未保存: \(controller.feedback.message)")
        #expect(controller.feedback.message.contains("已保存"))
        #expect(try creds.loadToken() == "ntn_saved_valid_1")

        // Step 3: Server recovers -> user clicks "搜索目标" and succeeds -> stale red banner MUST be cleared!
        let foundTarget = NotionTarget(id: "p-ok", title: "Recovered Page", kind: .page, parentTitle: nil, url: nil)
        client.searchResult = .success(NotionTargetPage(targets: [foundTarget], nextCursor: nil, hasMore: false))
        await controller.searchTargets(query: "Recovered")
        #expect(controller.searchResults.map(\.id) == ["p-ok"])
        #expect(controller.state == .connected)
        #expect(controller.feedback.category == .connected, "Stale error banner was not cleared after successful searchTargets")

        // Contrast: First-time connect failure on a fresh disconnected controller STILL says "令牌未保存" & does not save!
        let freshCreds = InMemoryCredentialStore()
        let freshClient = ScriptedNotionClient()
        freshClient.verifyResult = .failure(.invalidCredentials)
        let freshController = NotionConnectionController(
            client: freshClient,
            credentials: freshCreds,
            configStore: NotionConfigStore(storageURL: dir.appendingPathComponent("f14b-fresh.json"))
        )
        await freshController.connect(token: "ntn_bad_initial")
        #expect(freshController.state == .disconnected)
        #expect(freshController.feedback.message.contains("令牌未保存"))
        #expect(try freshCreds.loadToken() == nil)
    }
}

private final class BlockingCredentialStore: NotionCredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private let blockDuration: TimeInterval
    private(set) var loadCallCount = 0
    private(set) var calledOnMainThread = false

    init(blockDuration: TimeInterval) {
        self.blockDuration = blockDuration
    }

    func loadToken() throws -> String? {
        let onMain = Thread.isMainThread
        lock.withLock {
            loadCallCount += 1
            if onMain { calledOnMainThread = true }
        }
        Thread.sleep(forTimeInterval: blockDuration)
        return "ntn_late_keychain_token"
    }

    func saveToken(_ token: String) throws {}
    func deleteToken() throws {}
}

private final class ScriptedNotionClient: NotionReadOnlyClientProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var _verifyResult: Result<NotionWorkspaceInfo, NotionClientError> = .success(
        NotionWorkspaceInfo(botID: "b", botName: "Bot", workspaceName: "WS")
    )
    private var _searchResult: Result<NotionTargetPage, NotionClientError> = .success(
        NotionTargetPage(targets: [], nextCursor: nil, hasMore: false)
    )
    private var _targetResult: Result<NotionTarget, NotionClientError> = .failure(.targetInaccessible(reason: .notFoundOrUnshared))

    var verifyResult: Result<NotionWorkspaceInfo, NotionClientError> {
        get { lock.withLock { _verifyResult } }
        set { lock.withLock { _verifyResult = newValue } }
    }

    var searchResult: Result<NotionTargetPage, NotionClientError> {
        get { lock.withLock { _searchResult } }
        set { lock.withLock { _searchResult = newValue } }
    }

    var targetResult: Result<NotionTarget, NotionClientError> {
        get { lock.withLock { _targetResult } }
        set { lock.withLock { _targetResult = newValue } }
    }

    func verifyConnection(token: String) async throws -> NotionWorkspaceInfo {
        try verifyResult.get()
    }

    func searchTargets(token: String, query: String?, startCursor: String?, pageSize: Int) async throws -> NotionTargetPage {
        try searchResult.get()
    }

    func verifyTarget(token: String, target: NotionTarget) async throws -> NotionTarget {
        try targetResult.get()
    }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}

private final class AsyncGate: @unchecked Sendable {
    private let lock = NSLock()
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        await withCheckedContinuation { cont in
            let resumeNow: Bool = lock.withLock {
                if opened { return true }
                waiters.append(cont)
                return false
            }
            if resumeNow { cont.resume() }
        }
    }

    func open() {
        let toResume: [CheckedContinuation<Void, Never>] = lock.withLock {
            opened = true
            let list = waiters
            waiters.removeAll()
            return list
        }
        for cont in toResume { cont.resume() }
    }
}
