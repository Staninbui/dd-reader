import AppKit
import Foundation
import Testing
@testable import DDReader

private final class F15MemoryCredentialStore: NotionCredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var token: String?
    var loadDelay: TimeInterval = 0
    private(set) var deleteCount = 0

    init(token: String? = nil) {
        self.token = token
    }

    func loadToken() throws -> String? {
        if loadDelay > 0 {
            Thread.sleep(forTimeInterval: loadDelay)
        }
        return lock.withLock { token }
    }

    func saveToken(_ token: String) throws {
        lock.withLock { self.token = token }
    }

    func deleteToken() throws {
        lock.withLock {
            self.token = nil
            self.deleteCount += 1
        }
    }
}

private struct F15RecordedRequest: Sendable {
    let method: String
    let path: String
    let authorization: String?
    let notionVersion: String?
    let bodyData: Data?
    let bodyString: String?

    var jsonObject: [String: Any]? {
        guard let bodyData else { return nil }
        return try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any]
    }

    init(method: String, path: String, authorization: String?, notionVersion: String?, bodyData: Data?) {
        self.method = method
        self.path = path
        self.authorization = authorization
        self.notionVersion = notionVersion
        self.bodyData = bodyData
        self.bodyString = bodyData.flatMap { String(data: $0, encoding: .utf8) }
    }
}

private final class F15MockTransport: NotionHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [F15RecordedRequest] = []
    private let handler: @Sendable (URLRequest, [F15RecordedRequest]) async throws -> (Data, HTTPURLResponse)

    init(handler: @escaping @Sendable (URLRequest, [F15RecordedRequest]) async throws -> (Data, HTTPURLResponse)) {
        self.handler = handler
    }

    var requests: [F15RecordedRequest] {
        lock.withLock { _requests }
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let recorded = F15RecordedRequest(
            method: request.httpMethod ?? "GET",
            path: request.url?.path ?? "",
            authorization: request.value(forHTTPHeaderField: "Authorization"),
            notionVersion: request.value(forHTTPHeaderField: "Notion-Version"),
            bodyData: request.httpBody
        )
        let snapshot = lock.withLock { () -> [F15RecordedRequest] in
            _requests.append(recorded)
            return _requests
        }
        return try await handler(request, snapshot)
    }
}

private final class F15AsyncGate: @unchecked Sendable {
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
        let list: [CheckedContinuation<Void, Never>] = lock.withLock {
            opened = true
            let w = waiters
            waiters.removeAll()
            return w
        }
        for c in list { c.resume() }
    }
}

@MainActor
@Suite(.serialized, .exclusive)
struct NotionF15Tests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("DDReader-F15-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeHTTPResponse(url: URL, status: Int, headers: [String: String] = [:]) -> HTTPURLResponse {
        HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
    }

    private func makeNote(
        id: UUID = UUID(),
        fingerprint: String = "fp-default",
        title: String = "DeepLearning.pdf",
        lastPath: String = "/tmp/DeepLearning.pdf",
        pageIndex: Int = 0,
        printedPage: String? = "14",
        chapter: String? = "Chapter 1",
        rawQuote: String = "Original quote",
        normalizedQuote: String = "Original quote",
        prefix: String = "pre",
        suffix: String = "suf",
        thought: String = "My thought",
        translation: String? = nil,
        translationSource: String? = nil,
        notionRecord: NotionNoteRecord? = nil
    ) -> ReadingNote {
        let snap = SelectionSnapshot(
            pageIndex: pageIndex,
            printedPageLabel: printedPage,
            chapterTitle: chapter,
            rawQuote: rawQuote,
            normalizedQuote: normalizedQuote,
            prefix: prefix,
            suffix: suffix,
            lineRects: [CodableRect(CGRect(x: 42, y: 610, width: 180, height: 14))],
            lineRanges: [CodableRange(NSRange(location: 5, length: 14))],
            columnFractionX: 0.25,
            columnSide: "left"
        )
        return ReadingNote(
            id: id,
            documentFingerprint: fingerprint,
            documentTitle: title,
            pageCount: 100,
            source: snap,
            thought: thought,
            translation: translation,
            translationSource: translationSource,
            createdAt: Date(),
            updatedAt: Date(),
            notionRecord: notionRecord
        )
    }

    private func standardSchemaJSON(id: String = "ds-1",
                                    titleName: String = "Name",
                                    bookType: String = "rich_text",
                                    chapterType: String = "rich_text",
                                    includeRawQuote: Bool = true,
                                    includeThought: Bool = true,
                                    includeTranslation: Bool = true,
                                    includeLocalID: Bool = true) -> Data {
        var props: [String: Any] = [
            titleName: ["id": "title", "name": titleName, "type": "title", "title": [:]],
            "Book": ["id": "prop_book", "name": "Book", "type": bookType, bookType: [:]],
            "Chapter": ["id": "prop_chapter", "name": "Chapter", "type": chapterType, chapterType: [:]],
            "Page": ["id": "prop_page", "name": "Page", "type": "rich_text", "rich_text": [:]],
            "Quote": ["id": "prop_quote", "name": "Quote", "type": "rich_text", "rich_text": [:]]
        ]
        if includeRawQuote {
            props["Raw Quote"] = ["id": "prop_raw_quote", "name": "Raw Quote", "type": "rich_text", "rich_text": [:]]
        }
        if includeThought {
            props["Thought"] = ["id": "prop_thought", "name": "Thought", "type": "rich_text", "rich_text": [:]]
        }
        if includeTranslation {
            props["Translation"] = ["id": "prop_translation", "name": "Translation", "type": "rich_text", "rich_text": [:]]
        }
        if includeLocalID {
            props["Local ID"] = ["id": "prop_local_id", "name": "Local ID", "type": "rich_text", "rich_text": [:]]
        }
        let obj: [String: Any] = [
            "object": "data_source",
            "id": id,
            "title": [["plain_text": "Reading Notes DB"]],
            "in_trash": false,
            "properties": props
        ]
        return try! JSONSerialization.data(withJSONObject: obj)
    }

    private func makeStack(dir: URL,
                           token: String? = "ntn_f15_test_token",
                           target: NotionTarget? = NotionTarget(id: "ds-1", title: "Reading Notes DB", kind: .dataSource, parentTitle: nil, url: nil),
                           transport: F15MockTransport) throws -> (NoteStore, NotionConfigStore, NotionConnectionController, NotionSendCoordinator, F15MemoryCredentialStore) {
        let base = URL(string: "http://127.0.0.1:18150")!
        let creds = F15MemoryCredentialStore(token: token)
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
        let controller = NotionConnectionController(client: readClient, credentials: creds, configStore: cfgStore, keychainTimeout: 0.2)
        controller.loadSavedState()
        let noteStore = NoteStore(storageURL: dir.appendingPathComponent("notes.json"))
        let queueStore = NotionSendQueueStore(storageURL: dir.appendingPathComponent("notion-send-queue.json"))
        let coordinator = NotionSendCoordinator(
            connection: controller,
            schemaReader: readClient,
            queryClient: readClient,
            writeClient: writeClient,
            noteStore: noteStore,
            queueStore: queueStore
        )
        return (noteStore, cfgStore, controller, coordinator, creds)
    }

    // 1. Write channel strict whitelist & Read client stays read-only
    @Test func writeChannelWhitelistAndReadClientIsolation() async throws {
        let base = URL(string: "http://127.0.0.1:18151")!
        #expect(NotionWriteClient.isWhitelistedWrite(method: "POST", path: "/v1/pages"))
        #expect(!NotionWriteClient.isWhitelistedWrite(method: "PATCH", path: "/v1/pages/p1"))
        #expect(!NotionWriteClient.isWhitelistedWrite(method: "PATCH", path: "/v1/blocks/b1/children"))
        #expect(!NotionWriteClient.isWhitelistedWrite(method: "DELETE", path: "/v1/blocks/b1"))
        #expect(!NotionWriteClient.isWhitelistedWrite(method: "GET", path: "/v1/pages/p1"))
        #expect(!NotionReadOnlyClient.isWhitelistedReadOnly(method: "POST", path: "/v1/pages"))

        let transport = F15MockTransport { req, _ in
            let body = Data(#"{"object":"page","id":"pg-1","url":"https://www.notion.so/pg-1"}"#.utf8)
            return (body, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
        }
        let writeClient = NotionWriteClient(baseURL: base, transport: transport)
        let req = NotionDatabasePageCreateRequest(
            parentDataSourceID: "ds-1",
            properties: [
                "title": .title(["Book · 印刷页 1"]),
                "prop_local_id": .richText([UUID().uuidString])
            ]
        )
        let res = try await writeClient.createPage(token: "tok", request: req)
        #expect(res.pageID == "pg-1")
        #expect(transport.requests.count == 1)
        let sent = try #require(transport.requests.first)
        #expect(sent.method == "POST")
        #expect(sent.path == "/v1/pages")
        #expect(sent.notionVersion == NotionReadOnlyClient.apiVersion)
        let keys = Set((sent.jsonObject ?? [:]).keys)
        #expect(keys == ["parent", "properties"])
        let parent = sent.jsonObject?["parent"] as? [String: Any]
        #expect(parent?["type"] as? String == "data_source_id")
        #expect(parent?["data_source_id"] as? String == "ds-1")
    }

    // The sidebar banner must fit its content in every state, leaving the note list visible.
    @Test(arguments: ["page", "paused", "rateLimited"])
    func sidebarBannerFitsItsContent(state: String) throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let queue = switch state {
        case "paused": #"{"version":1,"tasks":[],"pauseReason":{"authRequired":{"message":"Token expired"}}}"#
        case "rateLimited": #"{"version":1,"tasks":[],"rateLimitedUntil":"2099-01-01T00:00:00Z"}"#
        default: #"{"version":1,"tasks":[]}"#
        }
        try Data(queue.utf8).write(to: dir.appendingPathComponent("notion-send-queue.json"))
        let target = NotionTarget(id: "t-1", title: "Target", kind: state == "page" ? .page : .dataSource,
                                  parentTitle: nil, url: nil)
        let transport = F15MockTransport { req, _ in
            (Data("{}".utf8), HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
        }
        let (noteStore, _, _, coordinator, _) = try makeStack(dir: dir, target: target, transport: transport)
        coordinator.loadQueueAndReconcileOnLaunch()
        _ = noteStore.addNote(
            documentFingerprint: "fp1", documentTitle: "Book.pdf", pageCount: 10, lastPath: "/tmp/Book.pdf",
            source: makeNote().source, thought: "Idea", translation: nil, translationSource: nil
        )

        let sidebar = NotesSidebarView(reader: Reader(notes: noteStore))
        sidebar.notionSendCoordinator = coordinator
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 700),
                              styleMask: [.titled], backing: .buffered, defer: true)
        window.contentView = sidebar
        sidebar.showOffline(fingerprint: "fp1")
        window.layoutIfNeeded()
        // An open document shows no offline banner; the freed height must go to the list, not the banner.
        sidebar.offlineBanner.isHidden = true
        window.layoutIfNeeded()

        #expect(!sidebar.notionTargetBanner.isHidden)
        #expect(sidebar.notionTargetBanner.frame.height < 100)
        let list = try #require(sidebar.firstDescendant(where: { ($0 as? NSScrollView)?.documentView is NSTableView }))
        #expect(list.frame.height > 400)
        let textOnlyHeight = sidebar.notionTargetLabel.frame.height + 14
        if state == "paused" {
            #expect(sidebar.openQueueButton.window != nil && sidebar.resumeQueueButton.window != nil)
            #expect(sidebar.notionTargetBanner.frame.height > textOnlyHeight)
        } else {
            #expect(sidebar.notionTargetBanner.frame.height == textOnlyHeight)
        }
    }

    // 2. Page target disables send entry and asks for a data source
    @Test func pageTargetDisablesSendWithOptionBExplanation() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let pageTarget = NotionTarget(id: "page-1", title: "Book Page", kind: .page, parentTitle: nil, url: nil)
        let transport = F15MockTransport { req, _ in
            (Data("{}".utf8), HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
        }
        let (noteStore, _, controller, coordinator, _) = try makeStack(dir: dir, target: pageTarget, transport: transport)
        let note = noteStore.addNote(
            documentFingerprint: "fp1", documentTitle: "Book.pdf", pageCount: 10,
            lastPath: "/tmp/Book.pdf",
            source: makeNote().source, thought: "Idea", translation: nil, translationSource: nil
        )

        let eligibility = coordinator.sendEligibility(for: note)
        if case let .disabled(reason) = eligibility {
            #expect(reason.contains("当前目标是页面，请在「设置…」中改选一个数据源"))
        } else {
            Issue.record("Expected disabled eligibility for page target")
        }

        let panel = NotionSendConfirmationWindowController(note: note, coordinator: coordinator, connection: controller)
        #expect(!panel.confirmSendButton.isEnabled)
        #expect(panel.statusBannerLabel.stringValue.contains("当前目标是页面，请在「设置…」中改选一个数据源"))
        #expect(transport.requests.isEmpty)
    }

    // 3. Auto-match (case-insensitive) + Manual mapping saved by property ID + Missing required fields
    @Test func autoMatchAndManualMappingPersistedByPropertyID() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Custom column names that don't match defaults: "标题", "书目", "笔记编号"
        let customSchemaObj: [String: Any] = [
            "object": "data_source",
            "id": "ds-custom",
            "title": [["plain_text": "Custom DB"]],
            "in_trash": false,
            "properties": [
                "标题": ["id": "title_col_id", "name": "标题", "type": "title", "title": [:]],
                "书目": ["id": "book_col_id", "name": "书目", "type": "select", "select": ["options": []]],
                "quote": ["id": "quote_col_id", "name": "quote", "type": "rich_text", "rich_text": [:]], // case-insensitive match!
                "笔记编号": ["id": "lid_col_id", "name": "笔记编号", "type": "rich_text", "rich_text": [:]]
            ]
        ]
        let schemaData = try JSONSerialization.data(withJSONObject: customSchemaObj)
        let transport = F15MockTransport { req, _ in
            if req.httpMethod == "GET" && req.url?.path == "/v1/data_sources/ds-custom" {
                return (schemaData, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            let pageResp = Data(#"{"object":"page","id":"pg-custom","url":"https://www.notion.so/pg-custom"}"#.utf8)
            return (pageResp, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
        }

        let target = NotionTarget(id: "ds-custom", title: "Custom DB", kind: .dataSource, parentTitle: nil, url: nil)
        let (noteStore, cfgStore, controller, coordinator, _) = try makeStack(dir: dir, target: target, transport: transport)
        let note = noteStore.addNote(
            documentFingerprint: "fp1", documentTitle: "Paper.pdf", pageCount: 10,
            lastPath: "/tmp/Paper.pdf",
            source: makeNote(chapter: "Method", rawQuote: "repre-\nsentation", normalizedQuote: "representation").source,
            thought: "Idea", translation: nil, translationSource: nil
        )

        let schema = try await coordinator.loadFreshDataSourceSchema(dataSourceID: "ds-custom")
        // Auto-match finds "quote" (case-insensitive) ONLY; required title and Local ID are missing!
        let initialPlan = coordinator.buildPlan(note: note, target: target, schema: schema, includeTranslation: false)
        #expect(!initialPlan.isReadyToSend)
        #expect(initialPlan.resolvedMapping.propertyID(for: .quote) == "quote_col_id")
        #expect(initialPlan.resolvedMapping.propertyID(for: .title) == nil)
        #expect(initialPlan.resolvedMapping.propertyID(for: .localID) == nil)

        // Manual mapping saved by property ID in non-sensitive config
        var mapping = initialPlan.resolvedMapping
        mapping.setPropertyID("title_col_id", for: .title)
        mapping.setPropertyID("book_col_id", for: .book)
        mapping.setPropertyID("lid_col_id", for: .localID)
        coordinator.saveMapping(mapping, forDataSourceID: "ds-custom")

        // Verify persisted by property ID and no token in config file
        let savedConfigRaw = try String(contentsOf: cfgStore.storageURL, encoding: .utf8)
        #expect(savedConfigRaw.contains("title_col_id"))
        #expect(savedConfigRaw.contains("lid_col_id"))
        #expect(!savedConfigRaw.contains("ntn_f15_test_token"))

        // Reload config store from disk -> manual mapping restored!
        controller.loadSavedState()
        let planAfterReload = coordinator.buildPlan(note: note, target: target, schema: schema, includeTranslation: false)
        #expect(planAfterReload.isReadyToSend)
        // Raw Quote is distinct ("repre-\nsentation" != "representation") & unmapped -> omitted and marked in preview!
        #expect(planAfterReload.previewText.contains("Raw Quote"))
        #expect(planAfterReload.previewText.contains("未映射"))

        let result = await coordinator.confirmAndSend(noteID: note.id, includeTranslation: false)
        #expect(result.succeeded)
        let postReq = try #require(transport.requests.last(where: { $0.method == "POST" && $0.path == "/v1/pages" }))
        let props = postReq.jsonObject?["properties"] as? [String: Any]
        #expect(props?["title_col_id"] != nil)
        #expect((props?["book_col_id"] as? [String: Any])?["select"] as? [String: String] == ["name": "Paper"])
        #expect(props?["quote_col_id"] != nil)
        #expect(props?["lid_col_id"] != nil)
    }

    // 4. Unsupported property types & select comma / >100 char validation (no silent conversion, no POST)
    @Test func typeMismatchAndInvalidSelectRejectedWithoutPost() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Book is "number" (unsupported!), Chapter is "select"
        let badTypeSchema = standardSchemaJSON(id: "ds-1", bookType: "number", chapterType: "select")
        let transport1 = F15MockTransport { req, _ in
            (badTypeSchema, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
        }
        let (noteStore1, _, _, coord1, _) = try makeStack(dir: dir, transport: transport1)
        let n1 = noteStore1.addNote(
            documentFingerprint: "fp", documentTitle: "Book.pdf", pageCount: 5, lastPath: "/tmp/Book.pdf",
            source: makeNote(chapter: "Ch1").source, thought: "T", translation: nil, translationSource: nil
        )
        let res1 = await coord1.confirmAndSend(noteID: n1.id, includeTranslation: false)
        #expect(!res1.succeeded)
        #expect(transport1.requests.allSatisfy { $0.method == "GET" })
        #expect(!transport1.requests.contains { $0.method == "POST" })

        // Select option containing comma -> rejected before POST
        let selectSchema = standardSchemaJSON(id: "ds-1", bookType: "select", chapterType: "select")
        let transport2 = F15MockTransport { req, _ in
            (selectSchema, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
        }
        let (noteStore2, _, _, coord2, _) = try makeStack(dir: dir.appendingPathComponent("sub2"), transport: transport2)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("sub2"), withIntermediateDirectories: true)
        let n2 = noteStore2.addNote(
            documentFingerprint: "fp", documentTitle: "Paper, Vol 1.pdf", pageCount: 5, lastPath: "/tmp/Paper, Vol 1.pdf",
            source: makeNote(chapter: "Intro").source, thought: "T", translation: nil, translationSource: nil
        )
        let res2 = await coord2.confirmAndSend(noteID: n2.id, includeTranslation: false)
        #expect(!res2.succeeded)
        #expect(res2.errorMessage?.contains("逗号") == true)
        #expect(!transport2.requests.contains { $0.method == "POST" })

        // Select option > 100 chars -> rejected before POST
        let longChapter = String(repeating: "A", count: 101)
        let n3 = noteStore2.addNote(
            documentFingerprint: "fp", documentTitle: "CleanBook.pdf", pageCount: 5, lastPath: "/tmp/CleanBook.pdf",
            source: makeNote(chapter: longChapter).source, thought: "T", translation: nil, translationSource: nil
        )
        let res3 = await coord2.confirmAndSend(noteID: n3.id, includeTranslation: false)
        #expect(!res3.succeeded)
        #expect(!transport2.requests.contains { $0.method == "POST" })
    }

    // 5. 2000-char chunking, emoji/surrogate boundaries, and 100-segment official array cap
    @Test func richText2000CharEmojiBoundaryAndArrayLimit() throws {
        // Exact 2000 -> 1 segment
        let exact2000 = String(repeating: "a", count: 2000)
        let chunksExact = try NotionRichTextChunker.split(exact2000)
        #expect(chunksExact.count == 1)
        #expect(chunksExact[0].count == 2000)

        // 1999 'a' + emoji (UTF-16 length 2, e.g. 😀) -> must NOT split inside emoji!
        // First chunk gets 1999 'a', second chunk gets "😀" + trailing text
        let nearBoundary = String(repeating: "a", count: 1999) + "😀" + "end"
        let chunksEmoji = try NotionRichTextChunker.split(nearBoundary)
        #expect(chunksEmoji.count == 2)
        #expect(chunksEmoji[0] == String(repeating: "a", count: 1999))
        #expect(chunksEmoji[1] == "😀end")
        #expect(chunksEmoji.joined() == nearBoundary)

        // ZWJ family emoji near boundary -> preserved intact!
        let zwjEmoji = "👨‍👩‍👧‍👦"
        let nearZWJ = String(repeating: "b", count: 1995) + zwjEmoji + "z"
        let chunksZWJ = try NotionRichTextChunker.split(nearZWJ)
        #expect(chunksZWJ.count == 2)
        #expect(chunksZWJ[0] == String(repeating: "b", count: 1995))
        #expect(chunksZWJ[1] == zwjEmoji + "z")
        #expect(chunksZWJ.joined() == nearZWJ)

        // Exceeding 100 * 2000 = 200,000 chars -> explicit error, NOT truncated!
        let tooLong = String(repeating: "x", count: 200_001)
        #expect(throws: NotionRichTextChunkError.self) {
            _ = try NotionRichTextChunker.split(tooLong)
        }
    }

    // 6. Missing chapter & empty thought omitted (no "未识别" / "（仅摘录）"), book extension stripped, deterministic title
    @Test func missingChapterAndEmptyThoughtOmittedAndBookExtensionStripped() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let schema = standardSchemaJSON()
        let transport = F15MockTransport { req, _ in
            if req.methodNameForTest == "GET" {
                return (schema, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            let pageResp = Data(#"{"object":"page","id":"pg-omit","url":"https://www.notion.so/pg-omit"}"#.utf8)
            return (pageResp, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
        }
        let (noteStore, _, _, coordinator, _) = try makeStack(dir: dir, transport: transport)
        let note = noteStore.addNote(
            documentFingerprint: "fp1", documentTitle: "AttentionIsAllYouNeed.pdf", pageCount: 15,
            lastPath: "/tmp/AttentionIsAllYouNeed.pdf",
            source: makeNote(printedPage: nil, chapter: nil, rawQuote: "Same quote", normalizedQuote: "Same quote").source,
            thought: "   ", translation: nil, translationSource: nil
        )
        let fetchedSchema = try await coordinator.loadFreshDataSourceSchema(dataSourceID: "ds-1")
        let plan = coordinator.buildPlan(
            note: note,
            target: NotionTarget(id: "ds-1", title: "Reading Notes DB", kind: .dataSource, parentTitle: nil, url: nil),
            schema: fetchedSchema,
            includeTranslation: false
        )
        #expect(plan.isReadyToSend)
        #expect(!plan.previewText.contains("AttentionIsAllYouNeed.pdf"))
        #expect(plan.previewText.contains("AttentionIsAllYouNeed · PDF 第 1 页"))
        #expect(!plan.previewText.contains("未识别"))
        #expect(!plan.previewText.contains("（仅摘录）"))

        let res = await coordinator.confirmAndSend(noteID: note.id, includeTranslation: false)
        #expect(res.succeeded)
        let postReq = try #require(transport.requests.last(where: { $0.method == "POST" }))
        let props = try #require(postReq.jsonObject?["properties"] as? [String: Any])
        #expect(props["prop_chapter"] == nil)
        #expect(props["prop_thought"] == nil)
        #expect(props["prop_raw_quote"] == nil) // raw == normalized -> omitted!
        #expect(props["prop_translation"] == nil)
        let bodyStr = postReq.bodyString ?? ""
        #expect(!bodyStr.contains("AttentionIsAllYouNeed.pdf"))
        #expect(!bodyStr.contains("未识别"))
        #expect(!bodyStr.contains("（仅摘录）"))
        #expect(bodyStr.contains("AttentionIsAllYouNeed · PDF 第 1 页"))
    }

    // 7. Pick 1 out of 3 notes -> request & preview match field-by-field, canary exclusion, translation unchecked by default
    @Test func sendOneOfThreeNotesMatchesPreviewAndExcludesCanaries() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let schema = standardSchemaJSON()
        let transport = F15MockTransport { req, _ in
            if req.httpMethod == "GET" {
                return (schema, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            return (Data(#"{"object":"page","id":"pg-selected","url":"https://www.notion.so/pg-selected"}"#.utf8),
                    HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
        }

        let (noteStore, _, controller, coordinator, _) = try makeStack(dir: dir, transport: transport)
        let pathCanary = "/Users/secret/CANARY_PATH_111/Book.pdf"
        let fpCanary = "CANARY_FINGERPRINT_222"
        let prefixCanary = "CANARY_PREFIX_333"
        let suffixCanary = "CANARY_SUFFIX_444"
        let note2Canary = "CANARY_OTHER_NOTE_TWO_555"
        let note3Canary = "CANARY_OTHER_NOTE_THREE_666"

        let n1 = noteStore.addNote(
            documentFingerprint: fpCanary, documentTitle: "SystemsBook.pdf", pageCount: 200, lastPath: pathCanary,
            source: makeNote(printedPage: "42", chapter: "Concurrency",
                             rawQuote: "repre-\nsentation", normalizedQuote: "representation",
                             prefix: prefixCanary, suffix: suffixCanary).source,
            thought: "Selected note thought", translation: "表示方法译文", translationSource: "Apple 设备端翻译"
        )
        _ = noteStore.addNote(
            documentFingerprint: fpCanary, documentTitle: "SystemsBook.pdf", pageCount: 200, lastPath: pathCanary,
            source: makeNote(rawQuote: note2Canary, normalizedQuote: note2Canary).source,
            thought: note2Canary, translation: nil, translationSource: nil
        )
        _ = noteStore.addNote(
            documentFingerprint: fpCanary, documentTitle: "SystemsBook.pdf", pageCount: 200, lastPath: pathCanary,
            source: makeNote(rawQuote: note3Canary, normalizedQuote: note3Canary).source,
            thought: note3Canary, translation: nil, translationSource: nil
        )

        // Default translation checkbox in confirmation panel is OFF
        let panel = NotionSendConfirmationWindowController(note: n1, coordinator: coordinator, connection: controller)
        #expect(panel.includeTranslationCheckbox.state == .off)

        let fetchedSchema = try await coordinator.loadFreshDataSourceSchema(dataSourceID: "ds-1")
        let plan = coordinator.buildPlan(note: n1, target: controller.selectedTarget!, schema: fetchedSchema, includeTranslation: false)
        #expect(plan.isReadyToSend)
        #expect(plan.previewText.contains("ds-1"))
        #expect(plan.previewText.contains("SystemsBook · 印刷页 42"))
        #expect(plan.previewText.contains("SystemsBook"))
        #expect(plan.previewText.contains("Concurrency"))
        #expect(plan.previewText.contains("representation"))
        #expect(plan.previewText.contains("repre-\nsentation"))
        #expect(plan.previewText.contains("Selected note thought"))
        #expect(plan.previewText.contains(n1.id.uuidString))
        #expect(!plan.previewText.contains("表示方法译文"))

        let res = await coordinator.confirmAndSend(noteID: n1.id, includeTranslation: false)
        #expect(res.succeeded)

        let postRequests = transport.requests.filter { $0.method == "POST" && $0.path == "/v1/pages" }
        #expect(postRequests.count == 1)
        let bodyStr = postRequests[0].bodyString ?? ""

        // Request and preview match target ID and every field value!
        #expect(postRequests[0].jsonObject?["parent"] as? [String: String] == ["type": "data_source_id", "data_source_id": "ds-1"])
        let props = try #require(postRequests[0].jsonObject?["properties"] as? [String: Any])
        #expect(Set(props.keys) == ["title", "prop_book", "prop_chapter", "prop_page", "prop_quote", "prop_raw_quote", "prop_thought", "prop_local_id"])
        func extractText(_ propKey: String) -> String? {
            guard let prop = props[propKey] as? [String: Any] else { return nil }
            if let arr = prop["title"] as? [[String: Any]] {
                return arr.compactMap { ($0["text"] as? [String: Any])?["content"] as? String }.joined()
            }
            if let arr = prop["rich_text"] as? [[String: Any]] {
                return arr.compactMap { ($0["text"] as? [String: Any])?["content"] as? String }.joined()
            }
            return nil
        }
        #expect(extractText("title") == "SystemsBook · 印刷页 42")
        #expect(extractText("prop_book") == "SystemsBook")
        #expect(extractText("prop_chapter") == "Concurrency")
        #expect(extractText("prop_page") == "印刷页 42")
        #expect(extractText("prop_quote") == "representation")
        #expect(extractText("prop_raw_quote") == "repre-\nsentation")
        #expect(extractText("prop_thought") == "Selected note thought")
        #expect(extractText("prop_local_id") == n1.id.uuidString)
        #expect(props["prop_translation"] == nil)
        #expect(!bodyStr.contains("表示方法译文"))

        // Canary isolation check: no paths, fingerprints, surrounding text, other notes, or tokens
        for canary in [pathCanary, fpCanary, prefixCanary, suffixCanary, note2Canary, note3Canary, "ntn_f15_test_token"] {
            #expect(!bodyStr.contains(canary), "Leaked canary: \(canary)")
            #expect(!plan.previewText.contains(canary), "Leaked canary in preview: \(canary)")
        }
    }

    // 8. Cancel confirmation panel emits zero write requests
    @Test func cancelConfirmationEmitsZeroWriteRequests() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let schema = standardSchemaJSON()
        let transport = F15MockTransport { req, _ in
            (schema, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
        }
        let (noteStore, _, controller, coordinator, _) = try makeStack(dir: dir, transport: transport)
        let note = noteStore.addNote(
            documentFingerprint: "fp1", documentTitle: "Book.pdf", pageCount: 10, lastPath: "/tmp/Book.pdf",
            source: makeNote().source, thought: "Idea", translation: nil, translationSource: nil
        )
        let panel = NotionSendConfirmationWindowController(note: note, coordinator: coordinator, connection: controller)
        panel.showWindow(nil)
        panel.cancelSend()
        #expect(!transport.requests.contains { $0.method == "POST" })
        #expect(noteStore.notes.first?.notionRecord == nil)
    }

    // 9. Rapid duplicate clicks / Enter / multi-entry trigger produce strictly 1 POST + .sending persisted first
    @Test func rapidDuplicateTriggersProduceSinglePostAndPersistSendingFirst() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let schema = standardSchemaJSON()
        let postGate = F15AsyncGate()
        let diskStatusDuringInFlight = LockBox<NotionNoteSyncStatus?>(nil)
        let notesURL = dir.appendingPathComponent("notes.json")

        let transport = F15MockTransport { req, _ in
            if req.httpMethod == "GET" {
                return (schema, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            // Inspect raw notes.json on disk WHILE POST is blocked in flight!
            if let data = try? Data(contentsOf: notesURL),
               let rawStr = String(data: data, encoding: .utf8),
               rawStr.contains("\"sending\"") {
                diskStatusDuringInFlight.set(.sending)
            }
            await postGate.wait()
            return (Data(#"{"object":"page","id":"pg-once","url":"https://www.notion.so/pg-once"}"#.utf8),
                    HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
        }

        let (noteStore, _, _, coordinator, _) = try makeStack(dir: dir, transport: transport)
        let note = noteStore.addNote(
            documentFingerprint: "fp1", documentTitle: "Book.pdf", pageCount: 10, lastPath: "/tmp/Book.pdf",
            source: makeNote().source, thought: "Idea", translation: nil, translationSource: nil
        )

        // Fire 3 concurrent triggers for the same note!
        let t1 = Task { @MainActor in await coordinator.confirmAndSend(noteID: note.id, includeTranslation: false) }
        let t2 = Task { @MainActor in await coordinator.confirmAndSend(noteID: note.id, includeTranslation: false) }
        let t3 = Task { @MainActor in await coordinator.confirmAndSend(noteID: note.id, includeTranslation: false) }

        try await waitUntil { diskStatusDuringInFlight.get() == .sending }
        try await Task.sleep(for: .milliseconds(50))
        #expect(noteStore.notes.first?.notionRecord?.status == .sending)
        #expect(diskStatusDuringInFlight.get() == .sending)
        #expect(transport.requests.filter { $0.method == "POST" }.count == 1)

        postGate.open()
        _ = await (t1.value, t2.value, t3.value)
        #expect(transport.requests.filter { $0.method == "POST" }.count == 1)
        #expect(noteStore.notes.first?.notionRecord?.status == .sent)
        #expect(noteStore.notes.first?.notionRecord?.remotePageID == "pg-once")
    }

    // 10. Error handling: 400/401/403/404/429 -> needsAction; timeout/5xx/bad-json/missing-id -> unconfirmed & send disabled
    @Test func errorStatusClassification401403429AndUnconfirmedDisablesResend() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let schema = standardSchemaJSON()
        let mode = LockBox<String>("429")

        let transport = F15MockTransport { req, _ in
            if req.httpMethod == "GET" {
                return (schema, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            switch mode.get() {
            case "429":
                return (Data(#"{"object":"error","status":429,"code":"rate_limited"}"#.utf8),
                        HTTPURLResponse(url: req.url!, statusCode: 429, httpVersion: "HTTP/1.1", headerFields: ["Retry-After": "18"])!)
            case "403":
                return (Data(#"{"object":"error","status":403,"code":"restricted_resource"}"#.utf8),
                        HTTPURLResponse(url: req.url!, statusCode: 403, httpVersion: "HTTP/1.1", headerFields: nil)!)
            case "401":
                return (Data(#"{"object":"error","status":401,"code":"unauthorized"}"#.utf8),
                        HTTPURLResponse(url: req.url!, statusCode: 401, httpVersion: "HTTP/1.1", headerFields: nil)!)
            case "timeout":
                throw URLError(.timedOut)
            case "500":
                return (Data(#"{"object":"error","status":500,"code":"internal_server_error"}"#.utf8),
                        HTTPURLResponse(url: req.url!, statusCode: 500, httpVersion: "HTTP/1.1", headerFields: nil)!)
            case "missing_id":
                return (Data(#"{"object":"page","url":"https://www.notion.so/no-id"}"#.utf8),
                        HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            default:
                return (Data("{bad json".utf8),
                        HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
        }

        let (noteStore, _, controller, coordinator, creds) = try makeStack(dir: dir, transport: transport)
        let n429 = noteStore.addNote(documentFingerprint: "fp", documentTitle: "B.pdf", pageCount: 1, lastPath: "/tmp/B.pdf",
                                      source: makeNote(rawQuote: "Q429", normalizedQuote: "Q429").source, thought: "429", translation: nil, translationSource: nil)
        let n403 = noteStore.addNote(documentFingerprint: "fp", documentTitle: "B.pdf", pageCount: 1, lastPath: "/tmp/B.pdf",
                                      source: makeNote(rawQuote: "Q403", normalizedQuote: "Q403").source, thought: "403", translation: nil, translationSource: nil)
        let n401 = noteStore.addNote(documentFingerprint: "fp", documentTitle: "B.pdf", pageCount: 1, lastPath: "/tmp/B.pdf",
                                      source: makeNote(rawQuote: "Q401", normalizedQuote: "Q401").source, thought: "401", translation: nil, translationSource: nil)
        let nA = noteStore.addNote(documentFingerprint: "fp", documentTitle: "B.pdf", pageCount: 1, lastPath: "/tmp/B.pdf",
                                   source: makeNote().source, thought: "A", translation: nil, translationSource: nil)

        // 403 -> needsAction, mentions 插入内容 and 目标未共享给集成
        mode.set("403")
        let r403 = await coordinator.confirmAndSend(noteID: n403.id, includeTranslation: false)
        #expect(r403.errorMessage?.contains("插入内容") == true)
        #expect(r403.errorMessage?.contains("目标未共享给集成") == true)
        #expect(noteStore.notes.first(where: { $0.id == n403.id })?.notionRecord?.status == .needsAction)

        // 401 -> pauses queue + controller enters .needsReconnect WITHOUT deleting token!
        mode.set("401")
        _ = await coordinator.confirmAndSend(noteID: n401.id, includeTranslation: false)
        #expect(noteStore.notes.first(where: { $0.id == n401.id })?.notionRecord?.status == .pending)
        #expect(controller.state == .needsReconnect)
        #expect(coordinator.queueStore.pauseReason != nil)
        #expect(try creds.loadToken() == "ntn_f15_test_token")

        // Clear pause & restore connection state for remaining unconfirmed assertions
        coordinator.queueStore.setPauseReason(nil)
        controller.loadSavedState()

        // Timeout -> unconfirmed, send disabled, no resend entry!
        mode.set("timeout")
        let rTimeout = await coordinator.confirmAndSend(noteID: nA.id, includeTranslation: false)
        #expect(!rTimeout.succeeded)
        let updatedA = try #require(noteStore.notes.first(where: { $0.id == nA.id }))
        #expect(updatedA.notionRecord?.status == .unconfirmed)
        if case let .disabled(reason) = coordinator.sendEligibility(for: updatedA) {
            #expect(reason.contains("核对"))
        } else {
            Issue.record("Expected send disabled for unconfirmed note")
        }
        // Attempting to call confirmAndSend on unconfirmed note must emit 0 POSTs!
        let postsBefore = transport.requests.filter { $0.method == "POST" }.count
        _ = await coordinator.confirmAndSend(noteID: nA.id, includeTranslation: false)
        #expect(transport.requests.filter { $0.method == "POST" }.count == postsBefore)

        // 200 missing page ID -> unconfirmed
        let nB = noteStore.addNote(documentFingerprint: "fp", documentTitle: "B.pdf", pageCount: 1, lastPath: "/tmp/B.pdf",
                                   source: makeNote(rawQuote: "B", normalizedQuote: "B").source, thought: "B", translation: nil, translationSource: nil)
        mode.set("missing_id")
        _ = await coordinator.confirmAndSend(noteID: nB.id, includeTranslation: false)
        #expect(noteStore.notes.first(where: { $0.id == nB.id })?.notionRecord?.status == .unconfirmed)

        // 500 -> unconfirmed
        let nC = noteStore.addNote(documentFingerprint: "fp", documentTitle: "B.pdf", pageCount: 1, lastPath: "/tmp/B.pdf",
                                   source: makeNote(rawQuote: "C", normalizedQuote: "C").source, thought: "C", translation: nil, translationSource: nil)
        mode.set("500")
        _ = await coordinator.confirmAndSend(noteID: nC.id, includeTranslation: false)
        #expect(noteStore.notes.first(where: { $0.id == nC.id })?.notionRecord?.status == .unconfirmed)

        // 429 -> F16 queues as .pending with queue-wide Retry-After backoff window
        mode.set("429")
        let postsBefore429 = transport.requests.filter { $0.method == "POST" }.count
        let r429 = await coordinator.confirmAndSend(noteID: n429.id, includeTranslation: false)
        #expect(!r429.succeeded)
        #expect(r429.errorMessage?.contains("18") == true)
        #expect(noteStore.notes.first(where: { $0.id == n429.id })?.notionRecord?.status == .pending)
        #expect(transport.requests.filter { $0.method == "POST" }.count == postsBefore429 + 1)
    }

    // 11. Restart converts leftover .sending to .unconfirmed
    @Test func restartConvertsLeftoverSendingToUnconfirmed() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let notesURL = dir.appendingPathComponent("notes.json")
        let store1 = NoteStore(storageURL: notesURL)
        let note = store1.addNote(
            documentFingerprint: "fp1", documentTitle: "Book.pdf", pageCount: 10, lastPath: "/tmp/Book.pdf",
            source: makeNote().source, thought: "Idea", translation: nil, translationSource: nil
        )
        store1.markNotionSending(noteID: note.id, targetTitle: "DB", dataSourceID: "ds-1", payloadHash: "hash1")
        #expect(store1.notes.first?.notionRecord?.status == .sending)

        // Simulate app restart
        let store2 = NoteStore(storageURL: notesURL)
        store2.load()
        #expect(store2.notes.first?.notionRecord?.status == .unconfirmed)
    }

    // 12. In-flight request survives disconnect, window close, and target switch using confirmation snapshot
    @Test func inFlightRequestSurvivesDisconnectWindowCloseAndTargetSwitch() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let schema1 = standardSchemaJSON(id: "ds-1")
        let schema2 = standardSchemaJSON(id: "ds-2")
        let postGate = F15AsyncGate()

        let transport = F15MockTransport { req, _ in
            if req.httpMethod == "GET" && req.url?.path == "/v1/data_sources/ds-1" {
                return (schema1, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            if req.httpMethod == "GET" && req.url?.path == "/v1/data_sources/ds-2" {
                return (schema2, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            await postGate.wait()
            return (Data(#"{"object":"page","id":"pg-inflight","url":"https://www.notion.so/pg-inflight"}"#.utf8),
                    HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
        }

        let (noteStore, _, controller, coordinator, _) = try makeStack(dir: dir, transport: transport)
        let note = noteStore.addNote(
            documentFingerprint: "fp1", documentTitle: "Book.pdf", pageCount: 10, lastPath: "/tmp/Book.pdf",
            source: makeNote().source, thought: "Idea", translation: nil, translationSource: nil
        )

        var panel: NotionSendConfirmationWindowController? = NotionSendConfirmationWindowController(
            note: note, coordinator: coordinator, connection: controller
        )
        panel?.showWindow(nil)

        let sendTask = Task { @MainActor in
            await coordinator.confirmAndSend(noteID: note.id, includeTranslation: false)
        }
        try await waitUntil { transport.requests.contains { $0.method == "POST" } }

        // While POST /v1/pages is in flight: switch target, close panel, and disconnect!
        let otherTarget = NotionTarget(id: "ds-2", title: "Other DB", kind: .dataSource, parentTitle: nil, url: nil)
        await controller.selectTarget(otherTarget)
        panel?.close()
        panel = nil
        controller.disconnect()

        postGate.open()
        let result = await sendTask.value
        #expect(result.succeeded)

        // Persisted to local NoteStore with original target snapshot ("ds-1"), NOT "ds-2"!
        let saved = try #require(noteStore.notes.first)
        #expect(saved.notionRecord?.status == .sent)
        #expect(saved.notionRecord?.dataSourceID == "ds-1")
        #expect(saved.notionRecord?.targetTitle == "Reading Notes DB")
        #expect(saved.notionRecord?.remotePageID == "pg-inflight")

        // Also check POST parent used ds-1
        let postReq = try #require(transport.requests.first(where: { $0.method == "POST" }))
        let parent = postReq.jsonObject?["parent"] as? [String: String]
        #expect(parent?["data_source_id"] == "ds-1")
    }

    // 13. Legacy NoteStore v1 JSON compatibility & new fields round-trip
    @Test func legacyV1NoteFileCompatibilityAndNewFieldsRoundTrip() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let legacyID = UUID()
        let legacyJSON = """
        {
          "version": 1,
          "documents": {},
          "highlights": [],
          "drafts": [],
          "notes": [
            {
              "id": "\(legacyID.uuidString)",
              "documentFingerprint": "fp-old",
              "documentTitle": "OldBook.pdf",
              "pageCount": 12,
              "source": {
                "pageIndex": 0,
                "rawQuote": "Legacy quote",
                "normalizedQuote": "Legacy quote",
                "prefix": "",
                "suffix": "",
                "lineRects": [],
                "lineRanges": [],
                "columnFractionX": 0.5
              },
              "thought": "Old thought",
              "createdAt": "2026-12-01T00:00:00Z",
              "updatedAt": "2026-12-01T00:00:00Z"
            }
          ]
        }
        """
        let url = dir.appendingPathComponent("legacy-notes.json")
        try Data(legacyJSON.utf8).write(to: url)

        let store1 = NoteStore(storageURL: url)
        store1.load()
        #expect(store1.lastLoadIssue == nil)
        #expect(NoteStore.currentVersion == 1)
        #expect(store1.notes.count == 1)
        #expect(store1.notes[0].id == legacyID)
        #expect(store1.notes[0].notionRecord == nil)

        // Update with remote record and verify round-trip + version remains 1
        let sentAt = Date(timeIntervalSince1970: 1_765_000_000)
        store1.markNotionSent(
            noteID: legacyID,
            targetTitle: "Notes DB",
            dataSourceID: "ds-1",
            remotePageID: "pg-1",
            pageURL: "https://www.notion.so/pg-1",
            sentAt: sentAt,
            payloadHash: "sha256-abc"
        )
        let store2 = NoteStore(storageURL: url)
        store2.load()
        let reloaded = try #require(store2.notes.first)
        #expect(reloaded.notionRecord?.status == .sent)
        #expect(reloaded.notionRecord?.targetTitle == "Notes DB")
        #expect(reloaded.notionRecord?.dataSourceID == "ds-1")
        #expect(reloaded.notionRecord?.remotePageID == "pg-1")
        #expect(reloaded.notionRecord?.pageURL == "https://www.notion.so/pg-1")
        #expect(reloaded.notionRecord?.payloadHash == "sha256-abc")
        let rawDisk = try String(contentsOf: url, encoding: .utf8)
        #expect(rawDisk.contains("\"version\" : 1"))
    }

    // 14. Re-clicking sent note sends 0 requests, editing thought marks modified-after-send, check remote & URL validation, keychain timeout preserves status
    @Test func sentNoteReclickModifiedAfterSendRemoteCheckAndURLValidation() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let schema = standardSchemaJSON()
        let remotePageMode = LockBox<String>("active")
        let transport = F15MockTransport { req, _ in
            if req.httpMethod == "GET" && req.url?.path == "/v1/data_sources/ds-1" {
                return (schema, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            if req.httpMethod == "GET" && req.url?.path == "/v1/pages/pg-sent" {
                if remotePageMode.get() == "trashed" {
                    return (Data(#"{"object":"page","id":"pg-sent","url":"https://www.notion.so/pg-sent","in_trash":true}"#.utf8),
                            HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
                }
                return (Data(#"{"object":"page","id":"pg-sent","url":"https://www.notion.so/pg-sent","in_trash":false}"#.utf8),
                        HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            return (Data(#"{"object":"page","id":"pg-sent","url":"https://www.notion.so/pg-sent"}"#.utf8),
                    HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
        }

        let (noteStore, _, _, coordinator, creds) = try makeStack(dir: dir, transport: transport)
        let note = noteStore.addNote(
            documentFingerprint: "fp1", documentTitle: "Book.pdf", pageCount: 10, lastPath: "/tmp/Book.pdf",
            source: makeNote().source, thought: "Original thought", translation: nil, translationSource: nil
        )

        // Send once
        let res = await coordinator.confirmAndSend(noteID: note.id, includeTranslation: false)
        #expect(res.succeeded)
        let countAfterSend = transport.requests.count

        // Re-send same sent note -> 0 requests!
        let reRes = await coordinator.confirmAndSend(noteID: note.id, includeTranslation: false)
        #expect(!reRes.succeeded)
        #expect(transport.requests.count == countAfterSend)

        // Modify thought locally -> marked as "发送后已修改，远端未更新", remote NOT updated
        _ = noteStore.updateNoteThought(id: note.id, thought: "Edited thought locally")
        let editedNote = try #require(noteStore.notes.first)
        #expect(NoteStore.isModifiedAfterSend(editedNote))
        #expect(transport.requests.count == countAfterSend)

        // Check remote active vs trashed
        let check1 = await coordinator.checkRemotePage(noteID: note.id)
        #expect(check1.existsAndActive)
        remotePageMode.set("trashed")
        let check2 = await coordinator.checkRemotePage(noteID: note.id)
        #expect(!check2.existsAndActive)
        #expect(check2.message.contains("回收站"))

        // URL validation: only https + notion.so / notion.site
        #expect(NotionURLValidator.validatedNotionHTTPSURL("https://www.notion.so/pg-sent") != nil)
        #expect(NotionURLValidator.validatedNotionHTTPSURL("https://myteam.notion.site/page-1") != nil)
        #expect(NotionURLValidator.validatedNotionHTTPSURL("http://www.notion.so/pg-sent") == nil)
        #expect(NotionURLValidator.validatedNotionHTTPSURL("https://evilnotion.so/pg-sent") == nil)
        #expect(NotionURLValidator.validatedNotionHTTPSURL("javascript:alert(1)") == nil)

        // Keychain timeout on new unsent note keeps note status unchanged
        let n2 = noteStore.addNote(
            documentFingerprint: "fp1", documentTitle: "Book.pdf", pageCount: 10, lastPath: "/tmp/Book.pdf",
            source: makeNote(rawQuote: "Q2", normalizedQuote: "Q2").source, thought: "T2", translation: nil, translationSource: nil
        )
        creds.loadDelay = 0.5
        let timeoutRes = await coordinator.confirmAndSend(noteID: n2.id, includeTranslation: false)
        #expect(!timeoutRes.succeeded)
        #expect(noteStore.notes.first(where: { $0.id == n2.id })?.notionRecord == nil)
    }

    // 15. Fresh GET /v1/data_sources/{id} on confirm catches schema changes made after panel opened
    @Test func confirmClickUsesFreshSchemaNotCache() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let validSchema = standardSchemaJSON(id: "ds-1", bookType: "rich_text")
        let changedSchema = standardSchemaJSON(id: "ds-1", bookType: "formula") // changed in Notion to unsupported formula!
        let useChanged = LockBox<Bool>(false)

        let transport = F15MockTransport { req, _ in
            if req.httpMethod == "GET" && req.url?.path == "/v1/data_sources/ds-1" {
                let d = useChanged.get() ? changedSchema : validSchema
                return (d, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            return (Data(#"{"object":"page","id":"pg-unexpected"}"#.utf8),
                    HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
        }

        let (noteStore, _, _, coordinator, _) = try makeStack(dir: dir, transport: transport)
        let note = noteStore.addNote(
            documentFingerprint: "fp1", documentTitle: "Book.pdf", pageCount: 10, lastPath: "/tmp/Book.pdf",
            source: makeNote().source, thought: "T", translation: nil, translationSource: nil
        )

        // Panel opens with valid schema
        let initial = try await coordinator.loadFreshDataSourceSchema(dataSourceID: "ds-1")
        #expect(coordinator.buildPlan(note: note, target: NotionTarget(id: "ds-1", title: "DB", kind: .dataSource, parentTitle: nil, url: nil), schema: initial, includeTranslation: false).isReadyToSend)

        // Remote schema changes before user clicks Confirm Send
        useChanged.set(true)
        let res = await coordinator.confirmAndSend(noteID: note.id, includeTranslation: false)
        #expect(!res.succeeded)
        #expect(transport.requests.filter { $0.method == "GET" && $0.path == "/v1/data_sources/ds-1" }.count == 2)
        #expect(!transport.requests.contains { $0.method == "POST" })
    }

    // 16. Write client rejects PATCH/DELETE/blocks, error messages never echo token or full body, and UI flows work end-to-end
    @Test func uiConfirmationWindowSidebarControlsAndWriteSecurityGuards() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let base = URL(string: "http://127.0.0.1:18155")!
        let schema = standardSchemaJSON(id: "ds-1")
        let openedURLs = LockBox<[URL]>([])

        let transport = F15MockTransport { req, _ in
            if req.httpMethod == "GET" && req.url?.path == "/v1/data_sources/ds-1" {
                return (schema, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            if req.httpMethod == "POST" && req.url?.path == "/v1/pages" {
                return (Data(#"{"object":"page","id":"pg-ui-1","url":"https://www.notion.so/pg-ui-1"}"#.utf8),
                        HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            if req.httpMethod == "GET" && req.url?.path == "/v1/pages/pg-ui-1" {
                return (Data(#"{"object":"page","id":"pg-ui-1","url":"https://www.notion.so/pg-ui-1","in_trash":false}"#.utf8),
                        HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            return (Data("{}".utf8), HTTPURLResponse(url: req.url!, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!)
        }

        // Write client runtime whitelist check for PATCH / DELETE / blocks
        let writeClient = NotionWriteClient(baseURL: base, transport: transport)
        do {
            _ = try writeClient.buildWriteRequest(method: "PATCH", path: "/v1/blocks/b1/children", token: "tok", body: Data("{}".utf8))
            Issue.record("PATCH /v1/blocks should be rejected")
        } catch let err as NotionWriteError {
            #expect(err == .endpointNotAllowed(method: "PATCH", path: "/v1/blocks/b1/children"))
        }
        do {
            _ = try writeClient.buildWriteRequest(method: "DELETE", path: "/v1/pages/p1", token: "tok", body: Data("{}".utf8))
            Issue.record("DELETE /v1/pages should be rejected")
        } catch let err as NotionWriteError {
            #expect(err == .endpointNotAllowed(method: "DELETE", path: "/v1/pages/p1"))
        }

        let (noteStore, _, controller, coordinator, _) = try makeStack(dir: dir, transport: transport)
        coordinator.openExternalURL = { url in
            openedURLs.set(openedURLs.get() + [url])
            return true
        }

        let note = noteStore.addNote(
            documentFingerprint: "fp-ui", documentTitle: "UIBook.pdf", pageCount: 20, lastPath: "/tmp/UIBook.pdf",
            source: makeNote(chapter: "Sec 2", rawQuote: "Quote text", normalizedQuote: "Quote text").source,
            thought: "UNIQUE_THOUGHT_BODY_CHECK", translation: "译文可选内容", translationSource: "Apple 设备端翻译"
        )

        // NotesSidebarView integrates coordinator and renders row + delete confirmation text
        let reader = Reader(notes: noteStore)
        let sidebar = NotesSidebarView(reader: reader)
        sidebar.notionSendCoordinator = coordinator
        sidebar.showOffline(fingerprint: "fp-ui")
        #expect(sidebar.displayedNotes.count == 1)

        // Confirmation window: translation defaults OFF; toggling ON includes translation in preview & POST
        let panel = NotionSendConfirmationWindowController(note: note, coordinator: coordinator, connection: controller)
        await panel.reloadSchema()
        #expect(panel.includeTranslationCheckbox.state == .off)
        #expect(!panel.previewTextView.string.contains("译文可选内容"))

        panel.includeTranslationCheckbox.state = .on
        panel.refreshState()
        #expect(panel.previewTextView.string.contains("译文可选内容"))

        // Rapid double click + Enter on confirmation panel produces strictly 1 POST
        panel.confirmSendClicked()
        panel.confirmSendClicked()
        panel.confirmSendButton.performClick(nil)
        try await waitUntil { noteStore.notes.first?.notionRecord?.status == .sent }
        try await Task.sleep(for: .milliseconds(80))

        let postRequests = transport.requests.filter { $0.method == "POST" }
        #expect(postRequests.count == 1)
        let post = try #require(postRequests.first)
        #expect(post.bodyString?.contains("译文可选内容") == true)
        let sentNote = try #require(noteStore.notes.first)
        #expect(sentNote.notionRecord?.status == .sent)

        // Opening confirmation panel for an already-sent note emits 0 network requests & shows sent location
        let beforeReopen = transport.requests.count
        let sentPanel = NotionSendConfirmationWindowController(note: sentNote, coordinator: coordinator, connection: controller)
        sentPanel.showWindow(nil)
        try await Task.sleep(for: .milliseconds(30))
        #expect(transport.requests.count == beforeReopen)
        #expect(sentPanel.confirmSendButton.isHidden)
        #expect(sentPanel.statusBannerLabel.stringValue.contains("pg-ui-1"))
        sentPanel.close()

        // User-triggered "在 Notion 中查看" opens validated https URL
        #expect(openedURLs.get().isEmpty)
        let opened = coordinator.openInNotion(note: sentNote)
        #expect(opened)
        #expect(openedURLs.get().map(\.absoluteString) == ["https://www.notion.so/pg-ui-1"])

        // Delete confirmation wording explicitly clarifies remote record is NOT deleted
        let delInfo = NotesSidebarView.localDeleteConfirmationText(for: sentNote)
        #expect(delInfo.message.contains("不会删除"))
        #expect(delInfo.message.contains("远端"))

        // Error message never echoes token or full request body
        let rejectErr = NotionWriteError.explicitRejection(status: 400, code: "validation_error", retryAfterSeconds: nil)
        let errText = rejectErr.userMessage()
        #expect(!errText.contains("ntn_f15_test_token"))
        #expect(!errText.contains("UNIQUE_THOUGHT_BODY_CHECK"))
    }

    // 17. Acceptance Fix (1): Target switch after preview disables confirm and blocks POST to target B
    @Test func previewMismatchOnTargetSwitchRejectsSendAndRequiresRepreview() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let schemaA = standardSchemaJSON(id: "ds-A")
        let schemaB = standardSchemaJSON(id: "ds-B")
        let transport = F15MockTransport { req, _ in
            if req.httpMethod == "GET" && req.url?.path == "/v1/data_sources/ds-A" {
                return (schemaA, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            if req.httpMethod == "GET" && req.url?.path == "/v1/data_sources/ds-B" {
                return (schemaB, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            return (Data(#"{"object":"page","id":"pg-unexpected"}"#.utf8),
                    HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
        }

        let targetA = NotionTarget(id: "ds-A", title: "DB A", kind: .dataSource, parentTitle: nil, url: nil)
        let targetB = NotionTarget(id: "ds-B", title: "DB B", kind: .dataSource, parentTitle: nil, url: nil)
        let (noteStore, _, controller, coordinator, _) = try makeStack(dir: dir, target: targetA, transport: transport)
        let note = noteStore.addNote(
            documentFingerprint: "fp1", documentTitle: "Book.pdf", pageCount: 10, lastPath: "/tmp/Book.pdf",
            source: makeNote().source, thought: "Idea A", translation: nil, translationSource: nil
        )

        let panel = NotionSendConfirmationWindowController(note: note, coordinator: coordinator, connection: controller)
        panel.showWindow(nil)
        await panel.reloadSchema()
        #expect(panel.confirmSendButton.isEnabled)
        #expect(panel.previewTextView.string.contains("ds-A"))

        // Switch target to B while panel is open
        await controller.selectTarget(targetB)
        #expect(!panel.confirmSendButton.isEnabled)

        // Clicking confirm must NOT write to B and must prompt re-preview
        panel.confirmSendClicked()
        try await waitUntil { panel.statusBannerLabel.stringValue.contains("内容已变化，请重新确认") }
        #expect(!transport.requests.contains { $0.method == "POST" })
        #expect(panel.statusBannerLabel.stringValue.contains("内容已变化，请重新确认") || panel.statusBannerLabel.stringValue.contains("重新"))
    }

    // 18. Acceptance Fix (2): Local note edit after preview disables confirm, blocks stale POST, and refreshes preview
    @Test func previewMismatchOnLocalThoughtEditRejectsStaleSendAndRefreshesPreview() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let schema = standardSchemaJSON(id: "ds-1")
        let transport = F15MockTransport { req, _ in
            if req.httpMethod == "GET" && req.url?.path == "/v1/data_sources/ds-1" {
                return (schema, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            return (Data(#"{"object":"page","id":"pg-edited","url":"https://www.notion.so/pg-edited"}"#.utf8),
                    HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
        }

        let (noteStore, _, controller, coordinator, _) = try makeStack(dir: dir, transport: transport)
        let note = noteStore.addNote(
            documentFingerprint: "fp1", documentTitle: "Book.pdf", pageCount: 10, lastPath: "/tmp/Book.pdf",
            source: makeNote().source, thought: "Original thought", translation: nil, translationSource: nil
        )

        let panel = NotionSendConfirmationWindowController(note: note, coordinator: coordinator, connection: controller)
        panel.showWindow(nil)
        await panel.reloadSchema()
        #expect(panel.confirmSendButton.isEnabled)
        #expect(panel.previewTextView.string.contains("Original thought"))

        // Modify note thought while panel is open
        _ = noteStore.updateNoteThought(id: note.id, thought: "Updated thought")
        #expect(!panel.confirmSendButton.isEnabled)

        // First confirm click must NOT send stale "Original thought"; it refreshes preview instead
        panel.confirmSendClicked()
        try await waitUntil { panel.statusBannerLabel.stringValue.contains("内容已变化，请重新确认") }
        #expect(!transport.requests.contains { $0.method == "POST" })
        #expect(panel.previewTextView.string.contains("Updated thought"))
        #expect(panel.statusBannerLabel.stringValue.contains("内容已变化，请重新确认"))

        // Confirming again on the refreshed preview sends "Updated thought"
        #expect(panel.confirmSendButton.isEnabled)
        panel.confirmSendClicked()
        try await waitUntil { noteStore.notes.first?.notionRecord?.status == .sent }
        let post = try #require(transport.requests.first(where: { $0.method == "POST" }))
        #expect(post.bodyString?.contains("Updated thought") == true)
        #expect(post.bodyString?.contains("Original thought") == false)
    }

    // 19. Acceptance Fix (3): Remote schema adds Chapter column after preview -> confirm rejects POST and refreshes preview
    @Test func previewMismatchWhenRemoteAddsChapterColumnRejectsPostAndRefreshesPreview() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let schemaWithoutChapterObj: [String: Any] = [
            "object": "data_source",
            "id": "ds-1",
            "title": [["plain_text": "Reading Notes DB"]],
            "in_trash": false,
            "properties": [
                "Name": ["id": "title", "name": "Name", "type": "title", "title": [:]],
                "Book": ["id": "prop_book", "name": "Book", "type": "rich_text", "rich_text": [:]],
                "Page": ["id": "prop_page", "name": "Page", "type": "rich_text", "rich_text": [:]],
                "Quote": ["id": "prop_quote", "name": "Quote", "type": "rich_text", "rich_text": [:]],
                "Thought": ["id": "prop_thought", "name": "Thought", "type": "rich_text", "rich_text": [:]],
                "Local ID": ["id": "prop_local_id", "name": "Local ID", "type": "rich_text", "rich_text": [:]]
            ]
        ]
        let schemaWithoutChapter = try JSONSerialization.data(withJSONObject: schemaWithoutChapterObj)
        let schemaWithChapter = standardSchemaJSON(id: "ds-1")
        let addChapter = LockBox<Bool>(false)

        let transport = F15MockTransport { req, _ in
            if req.httpMethod == "GET" && req.url?.path == "/v1/data_sources/ds-1" {
                let d = addChapter.get() ? schemaWithChapter : schemaWithoutChapter
                return (d, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            return (Data(#"{"object":"page","id":"pg-unexpected"}"#.utf8),
                    HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
        }

        let (noteStore, _, controller, coordinator, _) = try makeStack(dir: dir, transport: transport)
        let note = noteStore.addNote(
            documentFingerprint: "fp1", documentTitle: "Book.pdf", pageCount: 10, lastPath: "/tmp/Book.pdf",
            source: makeNote(chapter: "Method").source, thought: "Idea", translation: nil, translationSource: nil
        )

        let panel = NotionSendConfirmationWindowController(note: note, coordinator: coordinator, connection: controller)
        panel.showWindow(nil)
        await panel.reloadSchema()
        #expect(panel.confirmSendButton.isEnabled)
        #expect(!panel.previewTextView.string.contains("Method"))

        // Remote adds Chapter column after preview was displayed
        addChapter.set(true)

        // Clicking confirm fetches fresh schema, detects request mismatch, sends ZERO POSTs, and refreshes preview!
        panel.confirmSendClicked()
        try await waitUntil { panel.statusBannerLabel.stringValue.contains("内容已变化，请重新确认") }
        #expect(!transport.requests.contains { $0.method == "POST" })
        #expect(panel.statusBannerLabel.stringValue.contains("内容已变化，请重新确认"))
        #expect(panel.previewTextView.string.contains("Method"))
    }

    // 20. Acceptance Fix (4): F14 Preview (NotionNoteSendPayload) and F15 Write share identical single source of truth
    @Test func f14PreviewAndF15WriteShareNotionNoteSendPayloadSingleSource() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let schema = standardSchemaJSON(id: "ds-1")
        let transport = F15MockTransport { req, _ in
            if req.httpMethod == "GET" && req.url?.path == "/v1/data_sources/ds-1" {
                return (schema, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            return (Data(#"{"object":"page","id":"pg-shared","url":"https://www.notion.so/pg-shared"}"#.utf8),
                    HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
        }

        let target = NotionTarget(id: "ds-1", title: "Reading Notes DB", kind: .dataSource, parentTitle: nil, url: nil)
        let (noteStore, _, _, coordinator, _) = try makeStack(dir: dir, target: target, transport: transport)
        let note = noteStore.addNote(
            documentFingerprint: "fp1",
            documentTitle: "DeepLearning.pdf",
            pageCount: 100,
            lastPath: "/tmp/DeepLearning.pdf",
            source: makeNote(
                printedPage: "14",
                chapter: nil,
                rawQuote: "repre-\nsentation",
                normalizedQuote: "representation"
            ).source,
            thought: "   ",
            translation: "表示学习",
            translationSource: "Apple 设备端翻译"
        )

        let f14Payload = NotionNoteSendPayload.build(from: note, target: target, includeTranslation: true)
        let f14DbRows = NotionPreviewFormatter.renderDatabaseItemPreview(f14Payload)
        let f14PageText = NotionPreviewFormatter.renderPerBookPagePreview(f14Payload)

        // Single source: F14 payload must already strip extension and omit missing chapter / empty thought
        #expect(f14Payload.bookTitle == "DeepLearning")
        #expect(f14Payload.chapter.isEmpty)
        #expect(f14Payload.thought.isEmpty)
        #expect(!f14PageText.contains("DeepLearning.pdf"))
        #expect(!f14PageText.contains("未识别"))
        #expect(!f14PageText.contains("（仅摘录）"))
        let f14Map = Dictionary(uniqueKeysWithValues: f14DbRows.map { ($0.field, $0.value) })
        #expect(f14Map["书名 (Book)"] == "DeepLearning")
        #expect(f14Map["章节 (Chapter)"] == nil)
        #expect(f14Map["想法 (Thought)"] == nil)

        // F15 actual POST /v1/pages must match F14 database preview values identically
        let res = await coordinator.confirmAndSend(noteID: note.id, includeTranslation: true)
        #expect(res.succeeded)
        let post = try #require(transport.requests.first(where: { $0.method == "POST" }))
        let props = try #require(post.jsonObject?["properties"] as? [String: Any])
        func extractText(_ key: String) -> String? {
            guard let p = props[key] as? [String: Any] else { return nil }
            if let arr = p["title"] as? [[String: Any]] {
                return arr.compactMap { ($0["text"] as? [String: Any])?["content"] as? String }.joined()
            }
            if let arr = p["rich_text"] as? [[String: Any]] {
                return arr.compactMap { ($0["text"] as? [String: Any])?["content"] as? String }.joined()
            }
            return nil
        }

        #expect(extractText("title") == f14Map["标题 (Name)"])
        #expect(extractText("prop_book") == f14Map["书名 (Book)"])
        #expect(extractText("prop_page") == f14Map["页码 (Page)"])
        #expect(extractText("prop_quote") == f14Map["整理后引文 (Quote)"])
        #expect(extractText("prop_raw_quote") == f14Map["原始引文 (Raw Quote)"])
        #expect(extractText("prop_translation") == f14Map["译文 (Translation)"])
        #expect(extractText("prop_local_id") == f14Map["本地笔记 ID (Local ID)"])
        #expect(props["prop_chapter"] == nil)
        #expect(props["prop_thought"] == nil)
    }
}

private final class LockBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ value: T) { self.value = value }
    func get() -> T { lock.withLock { value } }
    func set(_ newValue: T) { lock.withLock { value = newValue } }
}

private extension URLRequest {
    var methodNameForTest: String { httpMethod ?? "GET" }
}

private extension NSView {
    func firstDescendant(where matches: (NSView) -> Bool) -> NSView? {
        if matches(self) { return self }
        for view in subviews {
            if let found = view.firstDescendant(where: matches) { return found }
        }
        return nil
    }
}
