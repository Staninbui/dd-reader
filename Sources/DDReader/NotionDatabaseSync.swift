import AppKit
import Foundation

// MARK: - Schema & Remote Page Models

struct NotionDataSourceProperty: Codable, Equatable, Sendable {
    let id: String
    let name: String
    let type: String
    let selectOptionNames: [String]
}

struct NotionDataSourceSchema: Codable, Equatable, Sendable {
    let id: String
    let title: String
    let url: String?
    let inTrash: Bool
    let properties: [NotionDataSourceProperty]

    func property(withID id: String) -> NotionDataSourceProperty? {
        properties.first { $0.id == id }
    }

    func property(matchingNameInsensitive name: String) -> NotionDataSourceProperty? {
        properties.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }
}

struct NotionRemotePageStatus: Equatable, Sendable {
    let id: String
    let url: String?
    let inTrash: Bool
}

struct NotionDataSourceQueryMatch: Equatable, Sendable {
    let pageID: String
    let url: String?
}

// MARK: - Read-Only Schema, Page Status & Data Source Query Extensions

protocol NotionSchemaPageReadingClient: Sendable {
    func fetchDataSourceSchema(token: String, dataSourceID: String) async throws -> NotionDataSourceSchema
    func fetchPageStatus(token: String, pageID: String) async throws -> NotionRemotePageStatus
}

protocol NotionDataSourceQueryClient: Sendable {
    func queryPagesByLocalID(token: String, dataSourceID: String, propertyID: String, localID: String) async throws -> [NotionDataSourceQueryMatch]
}

extension NotionReadOnlyClient: NotionSchemaPageReadingClient {
    func fetchDataSourceSchema(token: String, dataSourceID: String) async throws -> NotionDataSourceSchema {
        let sanitizedID = dataSourceID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? dataSourceID
        let req = try buildRequest(method: "GET", path: "/v1/data_sources/\(sanitizedID)", token: token, body: nil)
        let data = try await execute(req)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = json["id"] as? String else {
            throw NotionClientError.decodingFailed
        }
        if let objType = json["object"] as? String, objType != "data_source" && objType != "database" {
            throw NotionClientError.badRequest(code: "expected_data_source")
        }
        if Self.isTrashedOrArchived(json) {
            throw NotionClientError.targetInaccessible(reason: .trashedOrArchived)
        }
        let title = Self.extractTitle(from: json, kind: .dataSource)
        let url = json["url"] as? String
        let propsDict = (json["properties"] as? [String: Any]) ?? [:]
        var properties: [NotionDataSourceProperty] = []
        for (dictKey, rawVal) in propsDict {
            guard let prop = rawVal as? [String: Any],
                  let propType = prop["type"] as? String else { continue }
            let propID = (prop["id"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? dictKey
            let propName = (prop["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? dictKey
            var optionNames: [String] = []
            if propType == "select",
               let selectObj = prop["select"] as? [String: Any],
               let opts = selectObj["options"] as? [[String: Any]] {
                optionNames = opts.compactMap { $0["name"] as? String }
            }
            properties.append(NotionDataSourceProperty(
                id: propID,
                name: propName,
                type: propType,
                selectOptionNames: optionNames
            ))
        }
        properties.sort { lhs, rhs in
            if lhs.type == "title" && rhs.type != "title" { return true }
            if lhs.type != "title" && rhs.type == "title" { return false }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
        return NotionDataSourceSchema(
            id: id,
            title: title.isEmpty ? tr("无标题数据源") : title,
            url: url,
            inTrash: false,
            properties: properties
        )
    }

    func fetchPageStatus(token: String, pageID: String) async throws -> NotionRemotePageStatus {
        let sanitizedID = pageID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? pageID
        let req = try buildRequest(method: "GET", path: "/v1/pages/\(sanitizedID)", token: token, body: nil)
        let data = try await execute(req)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = json["id"] as? String,
              !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw NotionClientError.decodingFailed
        }
        let url = json["url"] as? String
        let inTrash = Self.isTrashedOrArchived(json)
        return NotionRemotePageStatus(id: id, url: url, inTrash: inTrash)
    }
}

extension NotionReadOnlyClient: NotionDataSourceQueryClient {
    /// Queries a data source using the official read-only `POST /v1/data_sources/{id}/query` endpoint
    /// with a `rich_text.equals` filter on the mapped Local ID property.
    func queryPagesByLocalID(token: String, dataSourceID: String, propertyID: String, localID: String) async throws -> [NotionDataSourceQueryMatch] {
        let sanitizedID = dataSourceID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? dataSourceID
        let path = "/v1/data_sources/\(sanitizedID)/query"
        var matches: [NotionDataSourceQueryMatch] = []
        var cursor: String?
        let maxPages = 5

        for _ in 0..<maxPages {
            var payload: [String: Any] = [
                "filter": [
                    "property": propertyID,
                    "rich_text": [
                        "equals": localID
                    ]
                ],
                "page_size": 10
            ]
            if let cursor, !cursor.isEmpty {
                payload["start_cursor"] = cursor
            }
            let body = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
            let req = try buildRequest(method: "POST", path: path, token: token, body: body)
            let data = try await execute(req)
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let results = json["results"] as? [[String: Any]] else {
                throw NotionClientError.decodingFailed
            }

            for pageObj in results {
                if let objType = pageObj["object"] as? String, objType != "page" { continue }
                if Self.isTrashedOrArchived(pageObj) { continue }
                guard let pageID = (pageObj["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !pageID.isEmpty else { continue }
                if let props = pageObj["properties"] as? [String: Any],
                   let extracted = Self.extractRichTextValue(from: props, matchingPropertyID: propertyID),
                   extracted != localID {
                    continue
                }
                let rawURL = (pageObj["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let cleanURL = (rawURL?.isEmpty == false) ? rawURL : nil
                matches.append(NotionDataSourceQueryMatch(pageID: pageID, url: cleanURL))
            }

            if !matches.isEmpty {
                break
            }
            let hasMore = (json["has_more"] as? Bool) ?? false
            let nextCursor = json["next_cursor"] as? String
            if hasMore, let nextCursor, !nextCursor.isEmpty {
                cursor = nextCursor
            } else {
                break
            }
        }
        return matches
    }

    private static func extractRichTextValue(from properties: [String: Any], matchingPropertyID propertyID: String) -> String? {
        for (key, rawVal) in properties {
            guard let prop = rawVal as? [String: Any] else { continue }
            let propID = prop["id"] as? String
            guard key == propertyID || propID == propertyID else { continue }
            guard let arr = prop["rich_text"] as? [[String: Any]] else { return nil }
            return arr.compactMap { item in
                if let plain = item["plain_text"] as? String { return plain }
                return (item["text"] as? [String: Any])?["content"] as? String
            }.joined()
        }
        return nil
    }
}

// MARK: - Rich Text Chunking & URL Validation

enum NotionRichTextChunkError: Error, Equatable, Sendable {
    case graphemeExceedsSegmentLimit
    case exceedsArrayLimit(segmentCount: Int, maxSegments: Int)

    var message: String {
        switch self {
        case .graphemeExceedsSegmentLimit:
            return tr("单段文本字符组合过长，超出 Notion 单段 2000 字符上限，未发送。")
        case let .exceedsArrayLimit(count, max):
            return tr("文本拆分后共 \(count) 段，超出 Notion 单字段 \(max) 段上限（不自动截断），请精简内容后再试。")
        }
    }
}

enum NotionRichTextChunker {
    static let maxCharactersPerSegment = 2000
    static let maxSegmentsPerProperty = 100

    /// Splits text into segments of at most 2000 characters/UTF-16 units strictly on Swift
    /// extended grapheme cluster (`Character`) boundaries so surrogate pairs and multi-codepoint
    /// emojis are never split. Throws if total segments exceed Notion's 100-element array limit.
    static func split(_ text: String) throws -> [String] {
        guard !text.isEmpty else { return [] }
        var segments: [String] = []
        var current = ""
        var currentUTF16 = 0
        var currentChars = 0

        for ch in text {
            let chUTF16 = ch.utf16.count
            if chUTF16 > maxCharactersPerSegment {
                throw NotionRichTextChunkError.graphemeExceedsSegmentLimit
            }
            if !current.isEmpty && (currentUTF16 + chUTF16 > maxCharactersPerSegment || currentChars + 1 > maxCharactersPerSegment) {
                segments.append(current)
                current = ""
                currentUTF16 = 0
                currentChars = 0
            }
            current.append(ch)
            currentUTF16 += chUTF16
            currentChars += 1
        }
        if !current.isEmpty {
            segments.append(current)
        }
        if segments.count > maxSegmentsPerProperty {
            throw NotionRichTextChunkError.exceedsArrayLimit(
                segmentCount: segments.count,
                maxSegments: maxSegmentsPerProperty
            )
        }
        return segments
    }
}

enum NotionURLValidator {
    static func validatedNotionHTTPSURL(_ raw: String?) -> URL? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              let comps = URLComponents(string: trimmed),
              comps.scheme?.lowercased() == "https",
              let host = comps.host?.lowercased(),
              !host.isEmpty else {
            return nil
        }
        let allowedHost = host == "notion.so"
            || host.hasSuffix(".notion.so")
            || host == "notion.site"
            || host.hasSuffix(".notion.site")
        guard allowedHost else { return nil }
        return comps.url
    }
}

// MARK: - Dedicated Write Channel (POST /v1/pages only)

struct NotionWritePageResult: Equatable, Sendable {
    let pageID: String
    let url: String?
}

enum NotionWriteUnconfirmedReason: Equatable, Sendable {
    case timeout
    case networkDisconnected
    case serverError(status: Int)
    case unparseableResponse
    case missingPageID
}

enum NotionWriteError: Error, Equatable, Sendable {
    case endpointNotAllowed(method: String, path: String)
    case explicitRejection(status: Int, code: String?, retryAfterSeconds: Int?)
    case unconfirmed(reason: NotionWriteUnconfirmedReason)

    func userMessage() -> String {
        switch self {
        case .endpointNotAllowed:
            return tr("请求被写入通道白名单拦截（仅允许 POST /v1/pages）。")
        case let .explicitRejection(status, code, retryAfter):
            if status == 401 || code == "unauthorized" {
                return tr("凭证已失效（401 unauthorized），请重新连接 Notion 后重试（原令牌未删除，本地笔记已保留）。")
            }
            if status == 403 || code == "restricted_resource" {
                return tr("权限不足（403）：写入记录需要 Notion 集成具备「插入内容」能力；请同时排查是否「目标未共享给集成」（在目标数据库右上角「…」→「添加连接」授权此集成）。")
            }
            if status == 404 || code == "object_not_found" {
                return tr("目标不可访问（404）：找不到目标数据源，或目标未共享给集成，请授权后重试。")
            }
            if status == 429 || code == "rate_limited" {
                let wait = retryAfter.map { tr("建议等待 \($0) 秒后再手动重试") } ?? tr("请稍后再手动重试")
                return tr("请求过于频繁（429 限流）：\(wait)，本功能不会自动重试。")
            }
            let codeSuffix = code.map { tr("（\($0)）") } ?? ""
            return tr("Notion 拒绝了本次写入（HTTP \(status)\(codeSuffix)），请核对字段映射与内容后重试。")
        case let .unconfirmed(reason):
            switch reason {
            case .timeout:
                return tr("写入请求超时，结果未确认；需先核对远端状态，已禁用自动重发。")
            case .networkDisconnected:
                return tr("写入请求发出后网络断开，结果未确认；需先核对远端状态，已禁用自动重发。")
            case let .serverError(status):
                return tr("Notion 服务异常（HTTP \(status)），结果未确认；需先核对远端状态，已禁用自动重发。")
            case .unparseableResponse:
                return tr("写入响应无法解析，结果未确认；需先核对远端状态，已禁用自动重发。")
            case .missingPageID:
                return tr("服务返回成功但缺少远端页面 ID，结果未确认；需先核对远端状态，已禁用自动重发。")
            }
        }
    }
}

struct NotionDatabasePageCreateRequest: Codable, Equatable, Sendable {
    enum PropertyWriteValue: Codable, Equatable, Sendable {
        case title([String])
        case richText([String])
        case select(name: String)

        var joinedDisplayText: String {
            switch self {
            case let .title(chunks), let .richText(chunks):
                return chunks.joined()
            case let .select(name):
                return name
            }
        }

        var kindLabel: String {
            switch self {
            case .title: "title"
            case .richText: "rich_text"
            case .select: "select"
            }
        }

        fileprivate func toJSONObject() -> [String: Any] {
            switch self {
            case let .title(chunks):
                return [
                    "title": chunks.map { chunk in
                        ["type": "text", "text": ["content": chunk]]
                    }
                ]
            case let .richText(chunks):
                return [
                    "rich_text": chunks.map { chunk in
                        ["type": "text", "text": ["content": chunk]]
                    }
                ]
            case let .select(name):
                return [
                    "select": ["name": name]
                ]
            }
        }
    }

    let parentDataSourceID: String
    /// Keyed strictly by Notion property ID (`id` from GET /v1/data_sources/{id}).
    let properties: [String: PropertyWriteValue]

    /// Encodes the exact POST /v1/pages JSON body containing ONLY `parent` and `properties`
    /// (no `children`, no `template`).
    func jsonData() throws -> Data {
        var encodedProps: [String: Any] = [:]
        for (propID, val) in properties {
            encodedProps[propID] = val.toJSONObject()
        }
        let body: [String: Any] = [
            "parent": [
                "type": "data_source_id",
                "data_source_id": parentDataSourceID
            ],
            "properties": encodedProps
        ]
        return try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    }
}

protocol NotionWriteClientProtocol: Sendable {
    func createPage(token: String, request: NotionDatabasePageCreateRequest) async throws -> NotionWritePageResult
}

/// Strictly scoped write-only channel for Option B (one database record per note).
/// Whitelists ONLY `POST /v1/pages`. Rejects PATCH, DELETE, blocks paths, etc.
final class NotionWriteClient: NotionWriteClientProtocol, Sendable {
    static let apiVersion = NotionReadOnlyClient.apiVersion

    let baseURL: URL
    private let transport: any NotionHTTPTransport
    let requestTimeout: TimeInterval

    init(baseURL: URL = NotionEndpointConfiguration.resolvedBaseURL(),
         transport: any NotionHTTPTransport = URLSessionNotionTransport(),
         requestTimeout: TimeInterval = 20) {
        self.baseURL = baseURL
        self.transport = transport
        self.requestTimeout = requestTimeout
    }

    static func isWhitelistedWrite(method: String, path: String) -> Bool {
        let normalizedMethod = method.uppercased()
        let trimmedPath = path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
        return normalizedMethod == "POST" && trimmedPath == "/v1/pages"
    }

    func buildWriteRequest(method: String, path: String, token: String, body: Data) throws -> URLRequest {
        guard Self.isWhitelistedWrite(method: method, path: path) else {
            throw NotionWriteError.endpointNotAllowed(method: method, path: path)
        }
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw NotionWriteError.explicitRejection(status: 400, code: "invalid_base_url", retryAfterSeconds: nil)
        }
        components.path = path
        components.query = nil
        guard let url = components.url else {
            throw NotionWriteError.explicitRejection(status: 400, code: "invalid_url", retryAfterSeconds: nil)
        }
        var urlRequest = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: requestTimeout)
        urlRequest.httpMethod = method
        urlRequest.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        urlRequest.setValue(Self.apiVersion, forHTTPHeaderField: "Notion-Version")
        urlRequest.setValue("application/json", forHTTPHeaderField: "Accept")
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = body
        return urlRequest
    }

    func createPage(token: String, request: NotionDatabasePageCreateRequest) async throws -> NotionWritePageResult {
        let bodyData = try request.jsonData()
        let urlReq = try buildWriteRequest(method: "POST", path: "/v1/pages", token: token, body: bodyData)

        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.send(urlReq)
        } catch let urlError as URLError {
            if urlError.code == .timedOut {
                throw NotionWriteError.unconfirmed(reason: .timeout)
            }
            throw NotionWriteError.unconfirmed(reason: .networkDisconnected)
        } catch is CancellationError {
            throw NotionWriteError.unconfirmed(reason: .networkDisconnected)
        } catch {
            throw NotionWriteError.unconfirmed(reason: .networkDisconnected)
        }

        let status = response.statusCode
        if (200..<300).contains(status) {
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw NotionWriteError.unconfirmed(reason: .unparseableResponse)
            }
            guard let rawID = json["id"] as? String else {
                throw NotionWriteError.unconfirmed(reason: .missingPageID)
            }
            let pageID = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !pageID.isEmpty else {
                throw NotionWriteError.unconfirmed(reason: .missingPageID)
            }
            let pageURL = (json["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return NotionWritePageResult(pageID: pageID, url: pageURL?.isEmpty == true ? nil : pageURL)
        }

        let code = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["code"] as? String
        if status >= 500 || code == "internal_server_error" || code == "service_unavailable" || code == "gateway_timeout" {
            if status == 504 || code == "gateway_timeout" {
                throw NotionWriteError.unconfirmed(reason: .timeout)
            }
            throw NotionWriteError.unconfirmed(reason: .serverError(status: status))
        }

        if status == 400 || status == 401 || status == 403 || status == 404 || status == 429 {
            let retryRaw = (response.allHeaderFields["Retry-After"] ?? response.allHeaderFields["retry-after"]) as? String
            let retryAfter = retryRaw.flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            throw NotionWriteError.explicitRejection(status: status, code: code, retryAfterSeconds: retryAfter)
        }

        throw NotionWriteError.unconfirmed(reason: .serverError(status: status))
    }
}

// MARK: - Field Mapping, Validation & Request-First Preview Rendering

struct NotionResolvedFieldEntry: Equatable, Sendable {
    let field: NotionLogicalField
    let mappedProperty: NotionDataSourceProperty?
    let disposition: Disposition

    enum Disposition: Equatable, Sendable {
        case willWrite(propertyID: String, propertyName: String, propertyType: String)
        case omittedMissingValue(reason: String)
        case omittedUnmapped(reason: String)
        case invalid(reason: String)
    }
}

struct NotionDatabaseSendPlan: Equatable, Sendable {
    let target: NotionTarget
    let resolvedMapping: NotionDataSourceFieldMapping
    let fieldEntries: [NotionResolvedFieldEntry]
    let validationIssues: [String]
    /// Constructed FIRST; preview is rendered directly from this exact request.
    let request: NotionDatabasePageCreateRequest?
    let previewText: String
    let previewRows: [(field: String, value: String)]

    var isReadyToSend: Bool {
        request != nil && validationIssues.isEmpty
    }

    var localIDPropertyID: String? {
        resolvedMapping.propertyID(for: .localID)
    }

    var hasMappedLocalID: Bool {
        guard let lid = localIDPropertyID else { return false }
        return !lid.isEmpty
    }

    static func == (lhs: NotionDatabaseSendPlan, rhs: NotionDatabaseSendPlan) -> Bool {
        lhs.target == rhs.target
            && lhs.resolvedMapping == rhs.resolvedMapping
            && lhs.fieldEntries == rhs.fieldEntries
            && lhs.validationIssues == rhs.validationIssues
            && lhs.request == rhs.request
            && lhs.previewText == rhs.previewText
    }
}

enum NotionDatabasePageBuilder {
    static let selectOptionMaxLength = 100

    static func strippedBookName(from documentTitle: String) -> String {
        NotionNoteSendPayload.strippedBookName(from: documentTitle)
    }

    static func deterministicRecordTitle(bookName: String, pageDisplay: String) -> String {
        "\(bookName) · \(pageDisplay)"
    }

    static func resolveMapping(saved: NotionDataSourceFieldMapping?,
                               schema: NotionDataSourceSchema) -> NotionDataSourceFieldMapping {
        var resolved = NotionDataSourceFieldMapping()
        for field in NotionLogicalField.allCases {
            if let saved, saved.isExplicitlyUnmapped(field), !field.isRequired {
                resolved.setPropertyID(nil, for: field)
                continue
            }
            if let savedID = saved?.propertyID(for: field),
               schema.property(withID: savedID) != nil {
                resolved.setPropertyID(savedID, for: field)
                continue
            }
            if let autoMatched = schema.property(matchingNameInsensitive: field.defaultColumnName) {
                resolved.setPropertyID(autoMatched.id, for: field)
            }
        }
        return resolved
    }

    static func build(note: ReadingNote,
                      target: NotionTarget,
                      schema: NotionDataSourceSchema,
                      savedMapping: NotionDataSourceFieldMapping?,
                      includeTranslation: Bool) -> NotionDatabaseSendPlan {
        let resolvedMapping = resolveMapping(saved: savedMapping, schema: schema)
        // Single source of truth shared with F14 NotionPreviewFormatter.
        let payload = NotionNoteSendPayload.build(from: note, target: target, includeTranslation: includeTranslation)

        let bookName = payload.bookTitle
        let pageDisplay = payload.pageDisplay
        let titleValue = payload.recordTitle
        let chapterValue: String? = payload.chapter.isEmpty ? nil : payload.chapter
        let normalizedQuote = payload.normalizedQuote
        let rawQuote = payload.rawQuote
        let hasDistinctRawQuote = payload.hasDistinctRawQuote
        let thoughtValue: String? = payload.thought.isEmpty ? nil : payload.thought
        let hasNoteTranslation = !(note.translation?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let translationValue: String? = payload.formattedTranslation

        var issues: [String] = []
        var propertiesToWrite: [String: NotionDatabasePageCreateRequest.PropertyWriteValue] = [:]
        var entries: [NotionResolvedFieldEntry] = []

        // Detect duplicate property ID mappings across fields
        var seenPropIDs: [String: NotionLogicalField] = [:]
        for field in NotionLogicalField.allCases {
            if let propID = resolvedMapping.propertyID(for: field),
               let prop = schema.property(withID: propID) {
                if let existingField = seenPropIDs[prop.id] {
                    issues.append(tr("字段映射冲突：「\(existingField.displayName)」与「\(field.displayName)」同时指向了字段「\(prop.name)」。"))
                } else {
                    seenPropIDs[prop.id] = field
                }
            }
        }

        func valueForField(_ field: NotionLogicalField) -> (value: String?, omittedReason: String?) {
            switch field {
            case .title:
                return (titleValue, nil)
            case .book:
                return (bookName, nil)
            case .chapter:
                return chapterValue != nil ? (chapterValue, nil) : (nil, tr("无章节信息（已省略）"))
            case .page:
                return (pageDisplay, nil)
            case .quote:
                return normalizedQuote.isEmpty ? (nil, tr("引文为空（已省略）")) : (normalizedQuote, nil)
            case .rawQuote:
                if !hasDistinctRawQuote {
                    return (nil, tr("与整理后引文相同（不单独发送）"))
                }
                return (rawQuote, nil)
            case .thought:
                return thoughtValue != nil ? (thoughtValue, nil) : (nil, tr("想法为空（已省略）"))
            case .translation:
                if let translationValue {
                    return (translationValue, nil)
                }
                if hasNoteTranslation && !includeTranslation {
                    return (nil, tr("未勾选发送译文（已省略）"))
                }
                return (nil, tr("无译文（已省略）"))
            case .localID:
                return (payload.localNoteID.uuidString, nil)
            }
        }

        for field in NotionLogicalField.allCases {
            let mappedProp = resolvedMapping.propertyID(for: field).flatMap { schema.property(withID: $0) }
            let (rawVal, omittedReason) = valueForField(field)

            guard let prop = mappedProp else {
                if field.isRequired {
                    let msg = tr("缺少必填字段映射：\(field.displayName)（请手动选择对应列）")
                    issues.append(msg)
                    entries.append(NotionResolvedFieldEntry(
                        field: field, mappedProperty: nil, disposition: .invalid(reason: msg)
                    ))
                } else if field == .rawQuote && hasDistinctRawQuote {
                    entries.append(NotionResolvedFieldEntry(
                        field: field, mappedProperty: nil, disposition: .omittedUnmapped(reason: tr("未映射 Raw Quote 列（已省略）"))
                    ))
                } else {
                    let reason = omittedReason ?? tr("未映射该列（已省略）")
                    entries.append(NotionResolvedFieldEntry(
                        field: field, mappedProperty: nil, disposition: .omittedUnmapped(reason: reason)
                    ))
                }
                continue
            }

            // Type check (NO silent type conversion)
            guard field.allowedPropertyTypes.contains(prop.type) else {
                let allowedText = field.allowedPropertyTypes.sorted().joined(separator: " / ")
                let msg = tr("字段「\(prop.name)」类型为 \(prop.type)，不受「\(field.displayName)」支持（仅支持 \(allowedText)，请重新映射或取消映射）。")
                issues.append(msg)
                entries.append(NotionResolvedFieldEntry(
                    field: field, mappedProperty: prop, disposition: .invalid(reason: msg)
                ))
                continue
            }

            guard let value = rawVal else {
                entries.append(NotionResolvedFieldEntry(
                    field: field,
                    mappedProperty: prop,
                    disposition: .omittedMissingValue(reason: omittedReason ?? tr("无内容（已省略）"))
                ))
                continue
            }

            if prop.type == "select" {
                if value.contains(",") {
                    let msg = tr("字段「\(prop.name)」为 select 类型，值「\(value)」包含英文逗号（,），Notion 不允许 select 选项含逗号；请修正或改为映射 rich_text 字段。")
                    issues.append(msg)
                    entries.append(NotionResolvedFieldEntry(
                        field: field, mappedProperty: prop, disposition: .invalid(reason: msg)
                    ))
                    continue
                }
                if value.utf16.count > selectOptionMaxLength {
                    let msg = tr("字段「\(prop.name)」为 select 类型，值长度（\(value.utf16.count)）超出 \(selectOptionMaxLength) 字符限制；请修正或改为映射 rich_text 字段。")
                    issues.append(msg)
                    entries.append(NotionResolvedFieldEntry(
                        field: field, mappedProperty: prop, disposition: .invalid(reason: msg)
                    ))
                    continue
                }
                propertiesToWrite[prop.id] = .select(name: value)
                entries.append(NotionResolvedFieldEntry(
                    field: field,
                    mappedProperty: prop,
                    disposition: .willWrite(propertyID: prop.id, propertyName: prop.name, propertyType: prop.type)
                ))
            } else if prop.type == "title" {
                do {
                    let chunks = try NotionRichTextChunker.split(value)
                    propertiesToWrite[prop.id] = .title(chunks)
                    entries.append(NotionResolvedFieldEntry(
                        field: field,
                        mappedProperty: prop,
                        disposition: .willWrite(propertyID: prop.id, propertyName: prop.name, propertyType: prop.type)
                    ))
                } catch let err as NotionRichTextChunkError {
                    let msg = tr("字段「\(prop.name)」：\(err.message)")
                    issues.append(msg)
                    entries.append(NotionResolvedFieldEntry(
                        field: field, mappedProperty: prop, disposition: .invalid(reason: msg)
                    ))
                } catch {
                    issues.append(tr("字段「\(prop.name)」拆分失败"))
                }
            } else {
                do {
                    let chunks = try NotionRichTextChunker.split(value)
                    propertiesToWrite[prop.id] = .richText(chunks)
                    entries.append(NotionResolvedFieldEntry(
                        field: field,
                        mappedProperty: prop,
                        disposition: .willWrite(propertyID: prop.id, propertyName: prop.name, propertyType: prop.type)
                    ))
                } catch let err as NotionRichTextChunkError {
                    let msg = tr("字段「\(prop.name)」：\(err.message)")
                    issues.append(msg)
                    entries.append(NotionResolvedFieldEntry(
                        field: field, mappedProperty: prop, disposition: .invalid(reason: msg)
                    ))
                } catch {
                    issues.append(tr("字段「\(prop.name)」拆分失败"))
                }
            }
        }

        let constructedRequest: NotionDatabasePageCreateRequest? = issues.isEmpty
            ? NotionDatabasePageCreateRequest(parentDataSourceID: target.id, properties: propertiesToWrite)
            : nil

        let (rows, text) = NotionDatabasePreviewRenderer.render(
            request: constructedRequest,
            targetTitle: target.title,
            targetID: target.id,
            entries: entries,
            issues: issues
        )

        return NotionDatabaseSendPlan(
            target: target,
            resolvedMapping: resolvedMapping,
            fieldEntries: entries,
            validationIssues: issues,
            request: constructedRequest,
            previewText: text,
            previewRows: rows
        )
    }

    static func validateSnapshotCompatibility(request: NotionDatabasePageCreateRequest,
                                            against schema: NotionDataSourceSchema) -> [String] {
        var issues: [String] = []
        for (propID, value) in request.properties.sorted(by: { $0.key < $1.key }) {
            guard let prop = schema.property(withID: propID) else {
                issues.append(tr("目标数据源中已找不到快照引用的属性（ID: \(propID)），请检查目标列后重新确认发送。"))
                continue
            }
            let expectedType: String
            switch value {
            case .title: expectedType = "title"
            case .richText: expectedType = "rich_text"
            case .select: expectedType = "select"
            }
            if prop.type != expectedType {
                issues.append(tr("字段「\(prop.name)」类型已变为 \(prop.type)，与已批准快照（\(expectedType)）不兼容，请修正后重新确认发送。"))
                continue
            }
            if case let .select(name) = value {
                if name.contains(",") {
                    issues.append(tr("字段「\(prop.name)」为 select 类型，快照值包含逗号，无法写入。"))
                } else if name.utf16.count > selectOptionMaxLength {
                    issues.append(tr("字段「\(prop.name)」为 select 类型，快照值超出 \(selectOptionMaxLength) 字符限制。"))
                }
            }
        }
        return issues
    }
}

enum NotionDatabasePreviewRenderer {
    /// Renders preview strictly FROM the constructed `NotionDatabasePageCreateRequest` when ready,
    /// guaranteeing 1:1 correspondence between preview text and actual POST /v1/pages JSON body.
    static func render(request: NotionDatabasePageCreateRequest?,
                       targetTitle: String,
                       targetID: String,
                       entries: [NotionResolvedFieldEntry],
                       issues: [String]) -> (rows: [(field: String, value: String)], text: String) {
        var rows: [(String, String)] = []
        let actualTargetID = request?.parentDataSourceID ?? targetID
        rows.append((tr("目标数据源"), "\(targetTitle) (ID: \(actualTargetID))"))

        var lines: [String] = []
        lines.append(tr("目标数据源：\(targetTitle) (ID: \(actualTargetID))"))
        lines.append(tr("写入接口：POST /v1/pages（parent.type = data_source_id）"))
        lines.append("")

        if !issues.isEmpty {
            lines.append(tr("【需先修正以下问题（不会发出写请求）】"))
            for issue in issues {
                lines.append("- \(issue)")
            }
            lines.append("")
        }

        lines.append(tr("【将发送的属性值】"))
        var omittedLines: [String] = []

        for entry in entries {
            switch entry.disposition {
            case let .willWrite(propID, propName, propType):
                if let req = request, let propVal = req.properties[propID] {
                    let renderedValue = propVal.joinedDisplayText
                    let label = "\(entry.field.displayName) → \(propName) [\(propType)]"
                    rows.append((label, renderedValue))
                    lines.append(tr("\(label)：\(renderedValue)"))
                } else {
                    lines.append(tr("\(entry.field.displayName) → \(propName) [\(propType)]：（待修正后生成）"))
                }
            case let .omittedMissingValue(reason):
                omittedLines.append(tr("\(entry.field.displayName)：\(reason)"))
            case let .omittedUnmapped(reason):
                omittedLines.append(tr("\(entry.field.displayName)：\(reason)"))
            case let .invalid(reason):
                lines.append(tr("\(entry.field.displayName)：[无效] \(reason)"))
            }
        }

        if !omittedLines.isEmpty {
            lines.append("")
            lines.append(tr("【省略项（不写入本次请求）】"))
            for omitted in omittedLines {
                lines.append("- \(omitted)")
            }
        }

        return (rows, lines.joined(separator: "\n"))
    }
}

// MARK: - Send Coordinator (Single-Note, Snapshot-Safe, Persistent Queue & Reconciliation)

@MainActor
final class NotionSendCoordinator {
    enum SendEligibility: Equatable {
        case ready
        case alreadySent(NotionNoteRecord, isModified: Bool)
        case disabled(reason: String)
    }

    struct SendOutcome: Equatable {
        let succeeded: Bool
        let remotePageID: String?
        let pageURL: String?
        let errorMessage: String?
        let contentChangedRequiresReconfirm: Bool
        let refreshedSchema: NotionDataSourceSchema?
        let queuedOffline: Bool
        let taskID: UUID?

        init(succeeded: Bool,
             remotePageID: String?,
             pageURL: String?,
             errorMessage: String?,
             contentChangedRequiresReconfirm: Bool = false,
             refreshedSchema: NotionDataSourceSchema? = nil,
             queuedOffline: Bool = false,
             taskID: UUID? = nil) {
            self.succeeded = succeeded
            self.remotePageID = remotePageID
            self.pageURL = pageURL
            self.errorMessage = errorMessage
            self.contentChangedRequiresReconfirm = contentChangedRequiresReconfirm
            self.refreshedSchema = refreshedSchema
            self.queuedOffline = queuedOffline
            self.taskID = taskID
        }
    }

    struct RemoteCheckOutcome: Equatable {
        let existsAndActive: Bool
        let isTrashed: Bool
        let pageURL: String?
        let message: String
    }

    static func resolvedReconciliationWaitWindow(
        explicit: TimeInterval?,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> TimeInterval {
        if let explicit { return max(0, explicit) }
        if let raw = environment["DDREADER_NOTION_RECONCILE_WAIT_SECONDS"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           let val = TimeInterval(raw), val >= 0 {
            return val
        }
        return 15.0
    }

    let connection: NotionConnectionController
    let schemaReader: any NotionSchemaPageReadingClient
    let queryClient: any NotionDataSourceQueryClient
    let writeClient: any NotionWriteClientProtocol
    let noteStore: NoteStore
    let queueStore: NotionSendQueueStore
    let clock: any NotionClock
    let networkMonitor: any NotionNetworkMonitoring
    let scheduler: any NotionQueueScheduling
    let backoffPolicy: NotionBackoffPolicy
    let reconciliationWaitWindow: TimeInterval
    var openExternalURL: (URL) -> Bool

    private(set) var inFlightNoteIDs: Set<UUID> = []
    private(set) var inFlightTaskIDs: Set<UUID> = []
    private(set) var isProcessingQueue = false
    private var isExecutingNetworkStep = false
    private(set) var lastStatusFeedback: String?
    private var observers: [@MainActor () -> Void] = []

    init(connection: NotionConnectionController,
         schemaReader: any NotionSchemaPageReadingClient = NotionReadOnlyClient(),
         queryClient: any NotionDataSourceQueryClient = NotionReadOnlyClient(),
         writeClient: any NotionWriteClientProtocol = NotionWriteClient(),
         noteStore: NoteStore,
         queueStore: NotionSendQueueStore = NotionSendQueueStore(),
         clock: any NotionClock = SystemNotionClock(),
         networkMonitor: any NotionNetworkMonitoring = NWPathNetworkMonitor(),
         scheduler: any NotionQueueScheduling = DispatchNotionQueueScheduler(),
         backoffPolicy: NotionBackoffPolicy = NotionBackoffPolicy(),
         reconciliationWaitWindow: TimeInterval? = nil,
         openExternalURL: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) }) {
        self.connection = connection
        self.schemaReader = schemaReader
        self.queryClient = queryClient
        self.writeClient = writeClient
        self.noteStore = noteStore
        self.queueStore = queueStore
        self.clock = clock
        self.networkMonitor = networkMonitor
        self.scheduler = scheduler
        self.backoffPolicy = backoffPolicy
        self.reconciliationWaitWindow = Self.resolvedReconciliationWaitWindow(explicit: reconciliationWaitWindow)
        self.openExternalURL = openExternalURL

        self.queueStore.addObserver { [weak self] in
            self?.notifyChange()
        }
        self.noteStore.onNoteDeleted = { [weak self] note in
            self?.handleLocalNoteDeleted(note)
        }
        self.noteStore.onNoteRestored = { [weak self] note in
            self?.handleLocalNoteRestored(note)
        }
        self.networkMonitor.onReachabilityChange = { [weak self] reachable in
            guard let self else { return }
            if reachable {
                Task { @MainActor [weak self] in
                    await self?.processQueueIfNeeded()
                }
            } else {
                self.notifyChange()
            }
        }
        self.connection.addObserver { [weak self] in
            guard let self else { return }
            if self.connection.state == .connected,
               case .authRequired = self.queueStore.pauseReason {
                self.queueStore.setPauseReason(.awaitingUserResumeAfterReconnect(
                    message: tr("Notion 已重新连接，请点击「恢复队列」先复核工作区与目标再继续发送。")
                ))
            }
            self.notifyChange()
        }
    }

    func addObserver(_ observer: @escaping @MainActor () -> Void) {
        observers.append(observer)
    }

    private func notifyChange() {
        for obs in observers { obs() }
    }

    // MARK: - Launch, Monitoring & Scheduling

    func loadQueueAndReconcileOnLaunch() {
        let converted = queueStore.load(now: clock.now)
        for task in queueStore.tasks {
            syncNoteRecord(from: task)
        }
        if !converted.isEmpty {
            lastStatusFeedback = tr("检测到 \(converted.count) 条未完成发送任务，已转为待确认状态，将在核对远端后继续。")
        }
        scheduleNextWakeupIfNeeded()
        notifyChange()
    }

    func startMonitoring() {
        networkMonitor.start()
        scheduler.scheduleRepeating(interval: 10.0) { [weak self] in
            guard let self else { return }
            Task { @MainActor [weak self] in
                await self?.processQueueIfNeeded()
            }
        }
        if networkMonitor.isReachable {
            Task { @MainActor [weak self] in
                await self?.processQueueIfNeeded()
            }
        }
    }

    func stopMonitoring() {
        networkMonitor.stop()
        scheduler.cancelAll()
    }

    var activeRateLimitUntil: Date? {
        guard let rl = queueStore.rateLimitedUntil, rl > clock.now else { return nil }
        return rl
    }

    @discardableResult
    func retryPersistQueue() -> Bool {
        let ok = queueStore.retryPersist()
        if ok {
            lastStatusFeedback = tr("队列文件已重新保存。")
        } else {
            lastStatusFeedback = queueStore.lastSaveError ?? tr("队列文件保存失败。")
        }
        notifyChange()
        return ok
    }

    private func scheduleNextWakeupIfNeeded() {
        guard queueStore.pauseReason == nil,
              !queueStore.hasUnpersistedPostSendState,
              connection.state == .connected else { return }
        let now = clock.now
        var earliest: Date?
        if let rl = queueStore.rateLimitedUntil, rl > now {
            earliest = rl
        }
        for task in queueStore.tasks {
            switch task.status {
            case .pending:
                if let next = task.nextAttemptAt, next > now {
                    earliest = min(earliest ?? next, next)
                }
            case .unconfirmed:
                guard task.localIDPropertyID != nil, task.reconcileBlockedReason == nil else { continue }
                let windowReady = (task.unconfirmedAt ?? task.updatedAt).addingTimeInterval(reconciliationWaitWindow)
                let candidate = max(task.nextAttemptAt ?? .distantPast, windowReady)
                if candidate > now {
                    earliest = min(earliest ?? candidate, candidate)
                }
            case .sending, .sent, .needsAction, .cancelled:
                break
            }
        }
        if let earliest {
            let delay = max(0.05, earliest.timeIntervalSince(now))
            scheduler.scheduleOneShot(after: delay) { [weak self] in
                guard let self else { return }
                Task { @MainActor [weak self] in
                    await self?.processQueueIfNeeded()
                }
            }
        }
    }

    // MARK: - Eligibility & Schema Helpers

    func sendEligibility(for note: ReadingNote) -> SendEligibility {
        if let task = queueStore.activeOrSentTask(forNoteID: note.id) {
            switch task.status {
            case .sent:
                let record = note.notionRecord ?? NotionNoteRecord(
                    targetTitle: task.targetTitle,
                    dataSourceID: task.targetDataSourceID,
                    remotePageID: task.remotePageID,
                    pageURL: task.remotePageURL,
                    sentAt: task.updatedAt,
                    status: .sent,
                    payloadHash: task.noteContentHash
                )
                return .alreadySent(record, isModified: NoteStore.isModifiedAfterSend(note))
            case .unconfirmed:
                return .disabled(reason: tr("结果未确认，需先核对远端状态，已禁用重发（可在侧栏或队列中点击「核对远端」）"))
            case .sending:
                return .disabled(reason: tr("正在发送中，请等待结果"))
            case .pending:
                return .disabled(reason: tr("已加入发送队列（待发送），请等待或先取消"))
            case .needsAction, .cancelled:
                break
            }
        }
        if let record = note.notionRecord {
            switch record.status {
            case .sent:
                return .alreadySent(record, isModified: NoteStore.isModifiedAfterSend(note))
            case .unconfirmed:
                return .disabled(reason: tr("结果未确认，需先核对远端状态，已禁用重发"))
            case .sending:
                return .disabled(reason: tr("正在发送中，请等待结果"))
            case .pending:
                return .disabled(reason: tr("已加入发送队列（待发送），请等待或先取消"))
            case .unsent, .needsAction, .cancelled:
                break
            }
        }
        if inFlightNoteIDs.contains(note.id) {
            return .disabled(reason: tr("正在发送中，请等待结果"))
        }
        guard connection.state == .connected || connection.state == .needsReconnect,
              connection.workspace != nil else {
            return .disabled(reason: tr("请先在「设置…」中连接 Notion"))
        }
        guard let target = connection.selectedTarget else {
            return .disabled(reason: tr("请先在「设置…」中选择目标数据源"))
        }
        if target.kind == .page {
            return .disabled(reason: tr("当前目标是页面，请在「设置…」中改选一个数据源"))
        }
        return .ready
    }

    func cachedDataSourceSchema(forDataSourceID dataSourceID: String) -> NotionCachedDataSourceSchema? {
        connection.cachedSchema(forDataSourceID: dataSourceID)
    }

    func loadFreshDataSourceSchema(dataSourceID: String) async throws -> NotionDataSourceSchema {
        let tokenOutcome = await connection.acquireSavedTokenForOperation()
        guard let token = tokenOutcome.token else {
            throw NotionClientError.invalidCredentials
        }
        do {
            let schema = try await schemaReader.fetchDataSourceSchema(token: token, dataSourceID: dataSourceID)
            connection.saveCachedSchema(schema, cachedAt: clock.now)
            return schema
        } catch let err as NotionClientError {
            if case .invalidCredentials = err {
                connection.markNeedsReconnectPreservingToken()
            } else if case let .rateLimited(retryAfter) = err {
                let delay = backoffPolicy.delay(attemptCount: 1, retryAfterSeconds: retryAfter)
                queueStore.recordRateLimitDeadline(clock.now.addingTimeInterval(delay))
                scheduleNextWakeupIfNeeded()
            }
            throw err
        }
    }

    func savedMapping(forDataSourceID dataSourceID: String) -> NotionDataSourceFieldMapping? {
        connection.savedMapping(forDataSourceID: dataSourceID)
    }

    func saveMapping(_ mapping: NotionDataSourceFieldMapping, forDataSourceID dataSourceID: String) {
        connection.updateDataSourceMapping(mapping, forDataSourceID: dataSourceID)
    }

    func buildPlan(note: ReadingNote,
                   target: NotionTarget,
                   schema: NotionDataSourceSchema,
                   includeTranslation: Bool) -> NotionDatabaseSendPlan {
        let saved = savedMapping(forDataSourceID: target.id)
        return NotionDatabasePageBuilder.build(
            note: note,
            target: target,
            schema: schema,
            savedMapping: saved,
            includeTranslation: includeTranslation
        )
    }

    // MARK: - Enqueue & Confirm Send

    /// Offline-capable enqueue using cached schema (or fresh schema if available).
    @discardableResult
    func enqueueOfflineFromCachedSchema(noteID: UUID, includeTranslation: Bool) async -> SendOutcome {
        guard let note = noteStore.notes.first(where: { $0.id == noteID }) else {
            return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil, errorMessage: tr("未找到该笔记。"))
        }
        if let blocking = queueStore.blockingTaskForNewEnqueue(noteID: noteID) {
            return outcomeForBlockingTask(blocking)
        }
        switch sendEligibility(for: note) {
        case .ready:
            break
        case let .alreadySent(record, _):
            return SendOutcome(succeeded: false, remotePageID: record.remotePageID, pageURL: record.pageURL,
                               errorMessage: tr("该笔记已发送，不会重复发送。"))
        case let .disabled(reason):
            return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil, errorMessage: reason)
        }
        guard let target = connection.selectedTarget, target.kind == .dataSource else {
            return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil, errorMessage: tr("当前目标是页面，请在「设置…」中改选一个数据源。"))
        }
        guard let cached = cachedDataSourceSchema(forDataSourceID: target.id) else {
            return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil,
                               errorMessage: tr("当前离线且尚无数据源「\(target.title)」的缓存字段，请先在联网状态下刷新字段。"))
        }
        let plan = buildPlan(note: note, target: target, schema: cached.schema, includeTranslation: includeTranslation)
        guard let request = plan.request, plan.isReadyToSend else {
            return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil,
                               errorMessage: plan.validationIssues.first ?? tr("字段映射校验未通过，无法入队。"))
        }
        return await confirmAndSend(
            noteID: noteID,
            includeTranslation: includeTranslation,
            expectedTargetID: target.id,
            expectedRequest: request,
            expectedLocalIDPropertyID: plan.localIDPropertyID
        )
    }

    /// Confirms and enqueues/sends a SINGLE note to the selected dataSource target.
    /// Guarantees:
    /// 1. Deduplication by Local ID (`noteID`) + active/sent task status.
    /// 2. Preserves F15 live drift check when online before creating task snapshot.
    /// 3. Falls back to offline `.pending` queue when offline with an approved `expectedRequest` snapshot.
    /// 4. Persists `.pending` and `.sending` to queue & `NoteStore` on disk BEFORE issuing `POST /v1/pages`.
    /// 5. Sends ONLY the approved snapshot; never rebuilds from mutated notes or switched targets.
    @discardableResult
    func confirmAndSend(noteID: UUID,
                        includeTranslation: Bool,
                        expectedTargetID: String? = nil,
                        expectedRequest: NotionDatabasePageCreateRequest? = nil,
                        expectedLocalIDPropertyID: String? = nil) async -> SendOutcome {
        guard !inFlightNoteIDs.contains(noteID) else {
            return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil, errorMessage: tr("该笔记正在发送中，已忽略重复操作。"))
        }
        guard let note = noteStore.notes.first(where: { $0.id == noteID }) else {
            return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil, errorMessage: tr("未找到该笔记。"))
        }
        if let blocking = queueStore.blockingTaskForNewEnqueue(noteID: noteID) {
            return outcomeForBlockingTask(blocking)
        }
        switch sendEligibility(for: note) {
        case .ready:
            break
        case let .alreadySent(record, _):
            let loc = record.pageURL ?? record.remotePageID ?? record.targetTitle ?? tr("已发送目标")
            return SendOutcome(succeeded: false, remotePageID: record.remotePageID, pageURL: record.pageURL,
                               errorMessage: tr("该笔记已发送（位置：\(loc)），不会重复发送。"))
        case let .disabled(reason):
            return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil, errorMessage: reason)
        }

        guard let targetSnapshot = connection.selectedTarget, targetSnapshot.kind == .dataSource else {
            return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil, errorMessage: tr("当前目标是页面，请在「设置…」中改选一个数据源。"))
        }
        if let expectedTargetID, targetSnapshot.id != expectedTargetID {
            return SendOutcome(
                succeeded: false,
                remotePageID: nil,
                pageURL: nil,
                errorMessage: tr("内容已变化，请重新确认"),
                contentChangedRequiresReconfirm: true
            )
        }

        inFlightNoteIDs.insert(noteID)
        notifyChange()
        defer {
            inFlightNoteIDs.remove(noteID)
            notifyChange()
        }

        // Queue-wide 429 rate-limit fast-path: emit ZERO requests inside the window; enqueue for later.
        if let rl = activeRateLimitUntil {
            let waitSec = Int(ceil(rl.timeIntervalSince(clock.now)))
            if let approvedRequest = resolveApprovedRequestForOfflineEnqueue(
                note: note,
                target: targetSnapshot,
                includeTranslation: includeTranslation,
                expectedRequest: expectedRequest
            ) {
                let lidPropID = expectedLocalIDPropertyID ?? resolveLocalIDPropertyID(targetID: targetSnapshot.id, request: approvedRequest)
                do {
                    let task = try persistNewPendingTask(
                        note: note,
                        target: targetSnapshot,
                        request: approvedRequest,
                        localIDPropertyID: lidPropID
                    )
                    let msg = tr("当前处于 Notion 限流等待窗口（约 \(waitSec) 秒），已保存至发送队列，窗口结束后按顺序发送。")
                    lastStatusFeedback = msg
                    scheduleNextWakeupIfNeeded()
                    notifyChange()
                    return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil,
                                       errorMessage: msg, queuedOffline: true, taskID: task.id)
                } catch {
                    let errMsg = queueStore.lastSaveError ?? tr("无法保存发送队列，未创建任务（本地笔记未受影响）。")
                    lastStatusFeedback = errMsg
                    notifyChange()
                    return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil, errorMessage: errMsg)
                }
            }
            let msg = tr("当前处于 Notion 限流等待窗口（约 \(waitSec) 秒），且尚无缓存字段，请等待窗口结束后再试。")
            lastStatusFeedback = msg
            notifyChange()
            return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil, errorMessage: msg)
        }

        // Offline fast-path: enqueue approved snapshot without touching Keychain or network if offline.
        if !networkMonitor.isReachable {
            if let approvedRequest = resolveApprovedRequestForOfflineEnqueue(
                note: note,
                target: targetSnapshot,
                includeTranslation: includeTranslation,
                expectedRequest: expectedRequest
            ) {
                let lidPropID = expectedLocalIDPropertyID ?? resolveLocalIDPropertyID(targetID: targetSnapshot.id, request: approvedRequest)
                do {
                    let task = try persistNewPendingTask(
                        note: note,
                        target: targetSnapshot,
                        request: approvedRequest,
                        localIDPropertyID: lidPropID
                    )
                    let msg = tr("当前离线，已保存至发送队列（待发送），联网恢复后将按顺序发送。")
                    lastStatusFeedback = msg
                    notifyChange()
                    return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil,
                                       errorMessage: msg, queuedOffline: true, taskID: task.id)
                } catch {
                    let errMsg = queueStore.lastSaveError ?? tr("无法保存发送队列，未创建任务（本地笔记未受影响）。")
                    lastStatusFeedback = errMsg
                    notifyChange()
                    return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil, errorMessage: errMsg)
                }
            }
            let msg = tr("当前离线且尚无缓存数据源字段，无法生成发送快照。")
            lastStatusFeedback = msg
            notifyChange()
            return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil, errorMessage: msg)
        }

        // 1. Acquire token off main thread (F14 mechanism). Timeout/missing preserves note status unchanged!
        let tokenResult = await connection.acquireSavedTokenForOperation()
        guard let token = tokenResult.token else {
            let msg = tokenResult.errorMessage ?? tr("无法读取钥匙串令牌，笔记状态保持不变。")
            lastStatusFeedback = msg
            notifyChange()
            return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil, errorMessage: msg)
        }

        // 2. Fetch fresh schema via GET /v1/data_sources/{id} before creating/sending task.
        let freshSchema: NotionDataSourceSchema
        do {
            freshSchema = try await schemaReader.fetchDataSourceSchema(token: token, dataSourceID: targetSnapshot.id)
            connection.saveCachedSchema(freshSchema, cachedAt: clock.now)
        } catch let clientErr as NotionClientError {
            if case .invalidCredentials = clientErr {
                connection.markNeedsReconnectPreservingToken()
                queueStore.setPauseReason(.authRequired(message: tr("凭证已失效（401 unauthorized），队列已暂停；请重新连接后恢复。")))
            }
            if case let .rateLimited(retryAfter) = clientErr {
                let delay = backoffPolicy.delay(attemptCount: 1, retryAfterSeconds: retryAfter)
                let deadline = clock.now.addingTimeInterval(delay)
                queueStore.recordRateLimitDeadline(deadline)
                scheduleNextWakeupIfNeeded()
                if let approvedRequest = resolveApprovedRequestForOfflineEnqueue(
                    note: note, target: targetSnapshot, includeTranslation: includeTranslation, expectedRequest: expectedRequest
                ) {
                    let lidPropID = expectedLocalIDPropertyID ?? resolveLocalIDPropertyID(targetID: targetSnapshot.id, request: approvedRequest)
                    do {
                        let task = try persistNewPendingTask(
                            note: note,
                            target: targetSnapshot,
                            request: approvedRequest,
                            localIDPropertyID: lidPropID
                        )
                        let msg = tr("遇到限流（429），已设置全队列等待 \(Int(ceil(delay))) 秒并入队等待恢复发送。")
                        lastStatusFeedback = msg
                        notifyChange()
                        return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil,
                                           errorMessage: msg, queuedOffline: true, taskID: task.id)
                    } catch {
                        let errMsg = queueStore.lastSaveError ?? tr("无法保存发送队列，未创建任务（本地笔记未受影响）。")
                        lastStatusFeedback = errMsg
                        notifyChange()
                        return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil, errorMessage: errMsg)
                    }
                }
            }
            if case .networkUnavailableOrTimeout = clientErr,
               let approvedRequest = resolveApprovedRequestForOfflineEnqueue(
                   note: note, target: targetSnapshot, includeTranslation: includeTranslation, expectedRequest: expectedRequest
               ) {
                let lidPropID = expectedLocalIDPropertyID ?? resolveLocalIDPropertyID(targetID: targetSnapshot.id, request: approvedRequest)
                do {
                    let task = try persistNewPendingTask(
                        note: note,
                        target: targetSnapshot,
                        request: approvedRequest,
                        localIDPropertyID: lidPropID
                    )
                    let msg = tr("网络不可用，已保存至发送队列（待发送），联网恢复后将按顺序发送。")
                    lastStatusFeedback = msg
                    notifyChange()
                    return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil,
                                       errorMessage: msg, queuedOffline: true, taskID: task.id)
                } catch {
                    let errMsg = queueStore.lastSaveError ?? tr("无法保存发送队列，未创建任务（本地笔记未受影响）。")
                    lastStatusFeedback = errMsg
                    notifyChange()
                    return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil, errorMessage: errMsg)
                }
            }
            let fb = clientErr.toUserFeedback()
            let msg = tr("\(fb.title)：\(fb.message)")
            switch clientErr {
            case .invalidCredentials, .insufficientPermissions, .targetInaccessible, .rateLimited, .badRequest:
                noteStore.markNotionNeedsAction(noteID: noteID, targetTitle: targetSnapshot.title,
                                                dataSourceID: targetSnapshot.id, message: msg)
            case .networkUnavailableOrTimeout, .decodingFailed, .endpointNotAllowed, .cancelled:
                break
            }
            lastStatusFeedback = msg
            notifyChange()
            return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil, errorMessage: msg)
        } catch {
            let msg = tr("核对目标数据源字段失败，未发送写入请求。")
            lastStatusFeedback = msg
            notifyChange()
            return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil, errorMessage: msg)
        }

        // 3. Re-read latest note & verify F15 preview-to-confirm consistency before creating task.
        guard let latestNote = noteStore.notes.first(where: { $0.id == noteID }) else {
            return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil, errorMessage: tr("笔记已不存在。"))
        }
        let plan = buildPlan(note: latestNote, target: targetSnapshot, schema: freshSchema, includeTranslation: includeTranslation)
        guard let request = plan.request, plan.isReadyToSend else {
            let msg = plan.validationIssues.first ?? tr("字段映射或内容校验未通过，请先修正。")
            lastStatusFeedback = msg
            notifyChange()
            return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil, errorMessage: msg)
        }
        if let expectedTargetID, targetSnapshot.id != expectedTargetID {
            let msg = tr("内容已变化，请重新确认")
            lastStatusFeedback = msg
            notifyChange()
            return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil, errorMessage: msg,
                               contentChangedRequiresReconfirm: true, refreshedSchema: freshSchema)
        }
        if let expectedRequest, request != expectedRequest {
            let msg = tr("内容已变化，请重新确认")
            lastStatusFeedback = msg
            notifyChange()
            return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil, errorMessage: msg,
                               contentChangedRequiresReconfirm: true, refreshedSchema: freshSchema)
        }

        // 4. Create and persist task snapshot BEFORE issuing write.
        let task: NotionSendTask
        do {
            task = try persistNewPendingTask(
                note: latestNote,
                target: targetSnapshot,
                request: request,
                localIDPropertyID: plan.localIDPropertyID
            )
        } catch {
            let errMsg = queueStore.lastSaveError ?? tr("无法保存发送队列，未创建任务，未发送写入请求（本地笔记未受影响）。")
            lastStatusFeedback = errMsg
            notifyChange()
            return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil, errorMessage: errMsg)
        }

        if let pause = queueStore.pauseReason {
            let msg = tr("队列已暂停（\(pause.message)），任务已入队等待恢复。")
            lastStatusFeedback = msg
            notifyChange()
            return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil, errorMessage: msg, taskID: task.id)
        }

        if queueStore.hasUnpersistedPostSendState {
            let msg = queueStore.lastSaveError ?? tr("存在未落盘的状态更新，已暂停自动发送，任务已保留在待发送队列。")
            lastStatusFeedback = msg
            notifyChange()
            return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil, errorMessage: msg, taskID: task.id)
        }

        if isExecutingNetworkStep {
            // Queue runner is already active; task is persisted as .pending and will be processed serially next.
            let msg = tr("已加入发送队列，将按顺序发送。")
            lastStatusFeedback = msg
            notifyChange()
            return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil, errorMessage: msg, queuedOffline: true, taskID: task.id)
        }

        return await deliverTask(task.id, preacquiredToken: token, prefetchedSchema: freshSchema)
    }

    private func resolveApprovedRequestForOfflineEnqueue(note: ReadingNote,
                                                         target: NotionTarget,
                                                         includeTranslation: Bool,
                                                         expectedRequest: NotionDatabasePageCreateRequest?) -> NotionDatabasePageCreateRequest? {
        if let expectedRequest, expectedRequest.parentDataSourceID == target.id {
            return expectedRequest
        }
        if let cached = cachedDataSourceSchema(forDataSourceID: target.id) {
            let plan = buildPlan(note: note, target: target, schema: cached.schema, includeTranslation: includeTranslation)
            return plan.isReadyToSend ? plan.request : nil
        }
        return nil
    }

    private func resolveLocalIDPropertyID(targetID: String, request: NotionDatabasePageCreateRequest) -> String? {
        if let mapped = savedMapping(forDataSourceID: targetID)?.propertyID(for: .localID),
           request.properties[mapped] != nil {
            return mapped
        }
        if let cached = cachedDataSourceSchema(forDataSourceID: targetID)?.schema {
            if let auto = cached.property(matchingNameInsensitive: NotionLogicalField.localID.defaultColumnName),
               request.properties[auto.id] != nil {
                return auto.id
            }
        }
        return nil
    }

    private func persistNewPendingTask(note: ReadingNote,
                                       target: NotionTarget,
                                       request: NotionDatabasePageCreateRequest,
                                       localIDPropertyID: String?) throws -> NotionSendTask {
        let payloadHash = NoteStore.contentHash(for: note)
        let now = clock.now
        let task = NotionSendTask(
            id: UUID(),
            noteID: note.id,
            noteContentHash: payloadHash,
            targetDataSourceID: target.id,
            targetTitle: target.title,
            requestSnapshot: request,
            localIDPropertyID: localIDPropertyID,
            status: .pending,
            attemptCount: 0,
            preWriteFailureCount: 0,
            nextAttemptAt: nil,
            lastError: nil,
            remotePageID: nil,
            remotePageURL: nil,
            createdAt: now,
            updatedAt: now
        )
        try queueStore.upsert(task)
        // Supersede any stale .needsAction task for the same note only after new task persisted cleanly.
        for existing in queueStore.tasks where existing.id != task.id && existing.noteID == note.id && existing.status == .needsAction {
            _ = queueStore.updatePostSend(taskID: existing.id) { t in
                t.status = .cancelled
                t.updatedAt = clock.now
                t.lastError = tr("已被新的发送确认替换")
            }
        }
        noteStore.markNotionPending(
            noteID: note.id,
            targetTitle: target.title,
            dataSourceID: target.id,
            payloadHash: payloadHash,
            message: nil
        )
        return task
    }

    private func outcomeForBlockingTask(_ task: NotionSendTask) -> SendOutcome {
        switch task.status {
        case .sent:
            let loc = task.remotePageURL ?? task.remotePageID ?? task.targetTitle
            return SendOutcome(succeeded: false, remotePageID: task.remotePageID, pageURL: task.remotePageURL,
                               errorMessage: tr("该笔记已发送（位置：\(loc)），不会重复发送。"), taskID: task.id)
        case .sending:
            return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil,
                               errorMessage: tr("该笔记正在发送中，已忽略重复操作。"), taskID: task.id)
        case .unconfirmed:
            return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil,
                               errorMessage: tr("该笔记处于待确认状态，需先核对远端，禁止重复发送。"), taskID: task.id)
        case .pending:
            return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil,
                               errorMessage: tr("该笔记已在发送队列中（待发送），不会重复入队。"), taskID: task.id)
        case .needsAction, .cancelled:
            return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil,
                               errorMessage: tr("请先处理或重试当前任务。"), taskID: task.id)
        }
    }

    // MARK: - Serial Queue Processing

    func processQueueIfNeeded() async {
        guard !isProcessingQueue else { return }
        guard queueStore.pauseReason == nil else { return }
        guard !queueStore.hasUnpersistedPostSendState else { return }
        guard connection.state == .connected else { return }
        guard networkMonitor.isReachable else { return }

        isProcessingQueue = true
        defer {
            isProcessingQueue = false
            scheduleNextWakeupIfNeeded()
        }

        while queueStore.pauseReason == nil
                && !queueStore.hasUnpersistedPostSendState
                && connection.state == .connected
                && networkMonitor.isReachable {
            let now = clock.now
            if let rl = queueStore.rateLimitedUntil {
                if rl > now {
                    break
                } else {
                    queueStore.clearExpiredRateLimitDeadline(now: now)
                }
            }

            // Priority 1: Reconcile any .unconfirmed task eligible for auto-query
            if let unconfirmedTask = queueStore.tasks.first(where: { task in
                task.status == .unconfirmed
                    && !inFlightTaskIDs.contains(task.id)
                    && task.localIDPropertyID != nil
                    && task.reconcileBlockedReason == nil
                    && (task.nextAttemptAt == nil || task.nextAttemptAt! <= now)
            }) {
                await reconcileTask(taskID: unconfirmedTask.id, respectAutomaticSchedule: true)
                continue
            }

            // Priority 2: Deliver oldest eligible .pending task sequentially (never concurrent!)
            if let pendingTask = queueStore.tasks.first(where: { task in
                task.status == .pending
                    && !inFlightTaskIDs.contains(task.id)
                    && (task.nextAttemptAt == nil || task.nextAttemptAt! <= now)
            }) {
                let outcome = await deliverTask(pendingTask.id, preacquiredToken: nil, prefetchedSchema: nil)
                // If disk persistence failed before sending, stop spinning the loop immediately.
                if !outcome.succeeded && queueStore.lastSaveError != nil {
                    break
                }
                continue
            }

            break
        }
    }

    // MARK: - Single Task Delivery (Snapshot Only)

    @discardableResult
    private func deliverTask(_ taskID: UUID,
                             preacquiredToken: String?,
                             prefetchedSchema: NotionDataSourceSchema?) async -> SendOutcome {
        guard !isExecutingNetworkStep else {
            return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil, errorMessage: tr("队列正在执行其他请求，请稍候。"), taskID: taskID)
        }
        guard let task = queueStore.task(for: taskID), task.status == .pending else {
            return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil, errorMessage: tr("任务不存在或已不在待发送状态。"), taskID: taskID)
        }
        guard !inFlightTaskIDs.contains(taskID) else {
            return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil, errorMessage: tr("该任务正在发送中。"), taskID: taskID)
        }
        if let rl = activeRateLimitUntil {
            let waitSec = Int(ceil(rl.timeIntervalSince(clock.now)))
            return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil,
                               errorMessage: tr("全队列限流等待窗口中，还需等待约 \(waitSec) 秒。"), taskID: taskID)
        }
        if let nextAt = task.nextAttemptAt, nextAt > clock.now {
            let waitSec = Int(ceil(nextAt.timeIntervalSince(clock.now)))
            return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil,
                               errorMessage: tr("限流退避窗口中，还需等待约 \(waitSec) 秒。"), taskID: taskID)
        }

        // Deduplicate by Local ID (noteID) + task status before any POST!
        if let duplicateSent = queueStore.tasks.first(where: { $0.id != task.id && $0.noteID == task.noteID && $0.status == .sent }) {
            let now = clock.now
            _ = queueStore.updatePostSend(taskID: task.id) { t in
                t.status = .sent
                t.remotePageID = duplicateSent.remotePageID
                t.remotePageURL = duplicateSent.remotePageURL
                t.updatedAt = now
                t.lastError = nil
            }
            if let updated = queueStore.task(for: task.id) { syncNoteRecord(from: updated) }
            return SendOutcome(succeeded: true, remotePageID: duplicateSent.remotePageID, pageURL: duplicateSent.remotePageURL, errorMessage: nil, taskID: task.id)
        }
        if queueStore.tasks.contains(where: { $0.id != task.id && $0.noteID == task.noteID && ($0.status == .sending || $0.status == .unconfirmed) }) {
            return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil,
                               errorMessage: tr("同一笔记已有在途或待确认任务，阻止重复写入。"), taskID: task.id)
        }

        isExecutingNetworkStep = true
        inFlightTaskIDs.insert(taskID)
        notifyChange()
        defer {
            inFlightTaskIDs.remove(taskID)
            isExecutingNetworkStep = false
            notifyChange()
        }

        // 1. Acquire token (or pause queue on Keychain failure/timeout without looping).
        let token: String
        if let preacquiredToken {
            token = preacquiredToken
        } else {
            let tokenOutcome = await connection.acquireSavedTokenForOperation()
            guard let acquired = tokenOutcome.token else {
                let msg = tokenOutcome.errorMessage ?? tr("后台读取钥匙串令牌失败，已暂停发送队列。")
                if connection.state == .needsReconnect {
                    queueStore.setPauseReason(.authRequired(message: msg))
                } else {
                    queueStore.setPauseReason(.keychainError(message: msg))
                }
                lastStatusFeedback = msg
                return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil, errorMessage: msg, taskID: taskID)
            }
            token = acquired
        }

        // 2. Verify task's OWN bound targetDataSourceID & snapshot compatibility (never use current selectedTarget!).
        let freshSchema: NotionDataSourceSchema
        if let prefetchedSchema, prefetchedSchema.id == task.targetDataSourceID {
            freshSchema = prefetchedSchema
        } else {
            do {
                freshSchema = try await schemaReader.fetchDataSourceSchema(token: token, dataSourceID: task.targetDataSourceID)
                connection.saveCachedSchema(freshSchema, cachedAt: clock.now)
            } catch let clientErr as NotionClientError {
                return handlePreWriteClientError(clientErr, for: task)
            } catch {
                return handlePreWriteClientError(.networkUnavailableOrTimeout(isTimeout: false), for: task)
            }
        }

        let compatIssues = NotionDatabasePageBuilder.validateSnapshotCompatibility(
            request: task.requestSnapshot,
            against: freshSchema
        )
        if !compatIssues.isEmpty {
            let msg = compatIssues.joined(separator: " ")
            _ = queueStore.updatePostSend(taskID: task.id) { t in
                t.status = .needsAction
                t.preWriteFailureCount = 0
                t.lastError = msg
                t.updatedAt = clock.now
            }
            if let updated = queueStore.task(for: task.id) { syncNoteRecord(from: updated) }
            lastStatusFeedback = msg
            return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil, errorMessage: msg, taskID: task.id)
        }

        // Re-check cancellation before entering .sending
        guard let currentTask = queueStore.task(for: taskID), currentTask.status == .pending else {
            return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil, errorMessage: tr("任务状态已变更，未发送。"), taskID: taskID)
        }

        // 3. Persist `.sending` BEFORE issuing POST /v1/pages. If write fails, roll back to `.pending` and NEVER POST!
        let sendingNow = clock.now
        do {
            _ = try queueStore.update(taskID: taskID, rollbackOnFailure: true) { t in
                t.status = .sending
                t.attemptCount += 1
                t.preWriteFailureCount = 0
                t.nextAttemptAt = nil
                t.rateLimitedUntil = nil
                t.lastError = nil
                t.updatedAt = sendingNow
            }
        } catch {
            let msg = queueStore.lastSaveError ?? tr("无法将发送状态落盘为「发送中」，已取消本次请求以防重复写入（任务保持待发送）。")
            lastStatusFeedback = msg
            return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil, errorMessage: msg, taskID: taskID)
        }
        noteStore.markNotionSending(
            noteID: currentTask.noteID,
            targetTitle: currentTask.targetTitle,
            dataSourceID: currentTask.targetDataSourceID,
            payloadHash: currentTask.noteContentHash
        )

        // 4. Execute POST /v1/pages with the exact approved requestSnapshot!
        let writeClientRef = self.writeClient
        let snapshotRequest = currentTask.requestSnapshot
        let writeTask = Task<Result<NotionWritePageResult, NotionWriteError>, Never> {
            do {
                let res = try await writeClientRef.createPage(token: token, request: snapshotRequest)
                return .success(res)
            } catch let writeErr as NotionWriteError {
                return .failure(writeErr)
            } catch {
                return .failure(.unconfirmed(reason: .networkDisconnected))
            }
        }

        let outcome = await writeTask.value
        let latestTask = queueStore.task(for: taskID) ?? currentTask
        let finishTime = clock.now

        switch outcome {
        case let .success(created):
            let res = queueStore.updatePostSend(taskID: taskID) { t in
                t.status = .sent
                t.preWriteFailureCount = 0
                t.remotePageID = created.pageID
                t.remotePageURL = created.url
                t.lastError = nil
                t.nextAttemptAt = nil
                t.rateLimitedUntil = nil
                t.cancelRequestedDuringSend = false
                t.reconcileBlockedReason = nil
                t.updatedAt = finishTime
            }
            noteStore.markNotionSent(
                noteID: latestTask.noteID,
                targetTitle: latestTask.targetTitle,
                dataSourceID: latestTask.targetDataSourceID,
                remotePageID: created.pageID,
                pageURL: created.url,
                sentAt: finishTime,
                payloadHash: latestTask.noteContentHash
            )
            if res.saveError != nil {
                let msg = tr("已发送至「\(latestTask.targetTitle)」，但队列写盘失败（已暂停自动发送，请检查磁盘权限并重试保存）。")
                lastStatusFeedback = msg
            } else {
                lastStatusFeedback = tr("已发送至「\(latestTask.targetTitle)」")
            }
            return SendOutcome(succeeded: true, remotePageID: created.pageID, pageURL: created.url, errorMessage: nil, taskID: taskID)

        case let .failure(writeErr):
            return handleWriteFailure(writeErr, task: latestTask, now: finishTime)
        }
    }

    private func handlePreWriteClientError(_ clientErr: NotionClientError, for task: NotionSendTask) -> SendOutcome {
        let now = clock.now
        let fb = clientErr.toUserFeedback()
        switch clientErr {
        case .invalidCredentials:
            connection.markNeedsReconnectPreservingToken()
            let msg = tr("凭证已失效（401 unauthorized），队列已暂停；请重新连接 Notion 后恢复。")
            queueStore.setPauseReason(.authRequired(message: msg))
            _ = queueStore.updatePostSend(taskID: task.id) { t in
                t.status = .pending
                t.lastError = msg
                t.updatedAt = now
            }
            if let updated = queueStore.task(for: task.id) { syncNoteRecord(from: updated) }
            lastStatusFeedback = msg
            return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil, errorMessage: msg, taskID: task.id)

        case let .rateLimited(retryAfter):
            let nextAttempt = task.attemptCount + 1
            let nextFailure = task.preWriteFailureCount + 1
            let delay = backoffPolicy.delay(attemptCount: nextFailure, retryAfterSeconds: retryAfter)
            let nextDate = now.addingTimeInterval(delay)
            let waitSec = Int(ceil(delay))
            let msg = tr("请求过于频繁（429 限流）：将等待 \(waitSec) 秒后再试。")
            queueStore.recordRateLimitDeadline(nextDate)
            _ = queueStore.updatePostSend(taskID: task.id) { t in
                t.status = .pending
                t.attemptCount = nextAttempt
                t.preWriteFailureCount = nextFailure
                t.nextAttemptAt = nextDate
                t.rateLimitedUntil = nextDate
                t.lastError = msg
                t.updatedAt = now
            }
            if let updated = queueStore.task(for: task.id) { syncNoteRecord(from: updated) }
            lastStatusFeedback = msg
            return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil, errorMessage: msg, taskID: task.id)

        case .insufficientPermissions, .targetInaccessible, .badRequest:
            let msg = tr("\(fb.title)：\(fb.message)")
            _ = queueStore.updatePostSend(taskID: task.id) { t in
                t.status = .needsAction
                t.preWriteFailureCount = 0
                t.lastError = msg
                t.updatedAt = now
            }
            if let updated = queueStore.task(for: task.id) { syncNoteRecord(from: updated) }
            lastStatusFeedback = msg
            return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil, errorMessage: msg, taskID: task.id)

        case .networkUnavailableOrTimeout, .decodingFailed, .endpointNotAllowed, .cancelled:
            let nextAttempt = task.attemptCount + 1
            let nextFailure = task.preWriteFailureCount + 1
            let delay = backoffPolicy.delay(attemptCount: nextFailure, retryAfterSeconds: nil)
            let nextDate = now.addingTimeInterval(delay)
            let waitSec = Int(ceil(delay))
            let msg = tr("\(fb.title)：\(fb.message)（第 \(nextFailure) 次发送前失败，将于 \(waitSec) 秒后重试）")
            _ = queueStore.updatePostSend(taskID: task.id) { t in
                t.status = .pending
                t.attemptCount = nextAttempt
                t.preWriteFailureCount = nextFailure
                t.nextAttemptAt = nextDate
                t.lastError = msg
                t.updatedAt = now
            }
            if let updated = queueStore.task(for: task.id) { syncNoteRecord(from: updated) }
            lastStatusFeedback = msg
            return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil, errorMessage: msg, taskID: task.id)
        }
    }

    private func handleWriteFailure(_ writeErr: NotionWriteError, task: NotionSendTask, now: Date) -> SendOutcome {
        func applyPostSendUpdate(_ mutate: (inout NotionSendTask) -> Void) -> Error? {
            let res = queueStore.updatePostSend(taskID: task.id, mutate)
            if let updated = res.task { syncNoteRecord(from: updated) }
            return res.saveError
        }

        switch writeErr {
        case let .explicitRejection(status, code, retryAfter):
            if status == 401 || code == "unauthorized" {
                connection.markNeedsReconnectPreservingToken()
                let msg = tr("凭证已失效（401 unauthorized），队列已暂停；请重新连接 Notion 后恢复。")
                queueStore.setPauseReason(.authRequired(message: msg))
                let saveErr: Error?
                if task.cancelRequestedDuringSend {
                    saveErr = applyPostSendUpdate { t in
                        t.status = .cancelled
                        t.lastError = tr("发送因 401 被拒绝且用户已请求取消，已标记取消。")
                        t.cancelRequestedDuringSend = false
                        t.updatedAt = now
                    }
                } else {
                    saveErr = applyPostSendUpdate { t in
                        t.status = .pending
                        t.lastError = msg
                        t.updatedAt = now
                    }
                }
                lastStatusFeedback = saveErr == nil ? msg : tr("\(msg)（另：队列写盘失败，已暂停自动发送）")
                return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil, errorMessage: lastStatusFeedback, taskID: task.id)
            }

            if status == 429 || code == "rate_limited" {
                if task.cancelRequestedDuringSend {
                    let msg = tr("发送被限流拒绝且用户已请求取消（未写入远端），已取消。")
                    let saveErr = applyPostSendUpdate { t in
                        t.status = .cancelled
                        t.lastError = msg
                        t.cancelRequestedDuringSend = false
                        t.updatedAt = now
                    }
                    lastStatusFeedback = saveErr == nil ? msg : tr("\(msg)（另：队列写盘失败，已暂停自动发送）")
                    return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil, errorMessage: lastStatusFeedback, taskID: task.id)
                }
                let delay = backoffPolicy.delay(attemptCount: task.attemptCount, retryAfterSeconds: retryAfter)
                let nextDate = now.addingTimeInterval(delay)
                let waitSec = Int(ceil(delay))
                let msg = retryAfter != nil
                    ? tr("请求过于频繁（429 限流）：遵守 Retry-After 等待 \(waitSec) 秒后重试。")
                    : tr("请求过于频繁（429 限流）：将退避等待 \(waitSec) 秒后重试。")
                queueStore.recordRateLimitDeadline(nextDate)
                let saveErr = applyPostSendUpdate { t in
                    t.status = .pending
                    t.nextAttemptAt = nextDate
                    t.rateLimitedUntil = nextDate
                    t.lastError = msg
                    t.updatedAt = now
                }
                lastStatusFeedback = saveErr == nil ? msg : tr("\(msg)（另：队列写盘失败，已暂停自动发送）")
                return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil, errorMessage: lastStatusFeedback, taskID: task.id)
            }

            if task.cancelRequestedDuringSend {
                let msg = tr("写入被拒绝（未写入远端）且已取消。")
                let saveErr = applyPostSendUpdate { t in
                    t.status = .cancelled
                    t.lastError = msg
                    t.cancelRequestedDuringSend = false
                    t.updatedAt = now
                }
                lastStatusFeedback = saveErr == nil ? msg : tr("\(msg)（另：队列写盘失败，已暂停自动发送）")
                return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil, errorMessage: lastStatusFeedback, taskID: task.id)
            }

            let msg = writeErr.userMessage()
            let saveErr = applyPostSendUpdate { t in
                t.status = .needsAction
                t.lastError = msg
                t.updatedAt = now
            }
            lastStatusFeedback = saveErr == nil ? msg : tr("\(msg)（另：队列写盘失败，已暂停自动发送）")
            return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil, errorMessage: lastStatusFeedback, taskID: task.id)

        case .endpointNotAllowed:
            let msg = writeErr.userMessage()
            let saveErr = applyPostSendUpdate { t in
                t.status = .needsAction
                t.lastError = msg
                t.updatedAt = now
            }
            lastStatusFeedback = saveErr == nil ? msg : tr("\(msg)（另：队列写盘失败，已暂停自动发送）")
            return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil, errorMessage: lastStatusFeedback, taskID: task.id)

        case .unconfirmed:
            let msg = writeErr.userMessage()
            let blockedReason = task.localIDPropertyID == nil
                ? tr("未映射 Local ID 列，无法自动查询 Notion 核对是否已写入；请前往 Notion 查看后手动选择「确认已发送」或「确认未发送并重试」。")
                : nil
            let finalMsg = blockedReason ?? msg
            let saveErr = applyPostSendUpdate { t in
                t.status = .unconfirmed
                t.unconfirmedAt = now
                t.lastError = finalMsg
                t.reconcileBlockedReason = blockedReason
                t.updatedAt = now
            }
            lastStatusFeedback = saveErr == nil ? finalMsg : tr("\(finalMsg)（另：队列写盘失败，已暂停自动发送）")
            return SendOutcome(succeeded: false, remotePageID: nil, pageURL: nil, errorMessage: lastStatusFeedback, taskID: task.id)
        }
    }

    // MARK: - Reconciliation (Read-Only Query + Wait Window + Manual Confirm)

    func reconcileNote(noteID: UUID) async {
        guard let task = queueStore.tasks.first(where: { $0.noteID == noteID && $0.status == .unconfirmed }) else {
            return
        }
        await reconcileTask(taskID: task.id)
    }

    func reconcileTask(taskID: UUID, respectAutomaticSchedule: Bool = false) async {
        guard let task = queueStore.task(for: taskID), task.status == .unconfirmed else { return }
        guard !inFlightTaskIDs.contains(taskID) else { return }

        let now = clock.now
        guard let lidPropID = task.localIDPropertyID, !lidPropID.isEmpty else {
            let reason = tr("未映射 Local ID 列，无法自动核对远端状态；请前往 Notion 查看后手动选择「确认已发送」或「确认未发送并重试」。")
            _ = queueStore.updatePostSend(taskID: taskID) { t in
                t.reconcileBlockedReason = reason
                t.lastError = reason
                t.updatedAt = now
            }
            if let updated = queueStore.task(for: taskID) { syncNoteRecord(from: updated) }
            lastStatusFeedback = reason
            return
        }

        if let qrl = activeRateLimitUntil {
            let waitSec = Int(ceil(qrl.timeIntervalSince(now)))
            lastStatusFeedback = tr("全队列处于 429 限流等待窗口，请在 \(waitSec) 秒后再核对。")
            return
        }
        if let rl = task.rateLimitedUntil, rl > now {
            let waitSec = Int(ceil(rl.timeIntervalSince(now)))
            lastStatusFeedback = tr("核对请求受 429 限流限制，请在 \(waitSec) 秒后再试。")
            return
        }
        if respectAutomaticSchedule, let nextAt = task.nextAttemptAt, nextAt > now {
            let waitSec = Int(ceil(nextAt.timeIntervalSince(now)))
            lastStatusFeedback = tr("核对请求仍在等待窗口内，请在 \(waitSec) 秒后再试。")
            return
        }

        guard networkMonitor.isReachable else {
            lastStatusFeedback = tr("当前离线，联网后将自动核对远端状态。")
            return
        }

        inFlightTaskIDs.insert(taskID)
        notifyChange()
        defer {
            inFlightTaskIDs.remove(taskID)
            notifyChange()
        }

        let tokenOutcome = await connection.acquireSavedTokenForOperation()
        guard let token = tokenOutcome.token else {
            let msg = tokenOutcome.errorMessage ?? tr("无法读取钥匙串令牌，已暂停核对。")
            if connection.state == .needsReconnect {
                queueStore.setPauseReason(.authRequired(message: msg))
            } else {
                queueStore.setPauseReason(.keychainError(message: msg))
            }
            lastStatusFeedback = msg
            return
        }

        do {
            let matches = try await queryClient.queryPagesByLocalID(
                token: token,
                dataSourceID: task.targetDataSourceID,
                propertyID: lidPropID,
                localID: task.noteID.uuidString
            )
            let checkNow = clock.now
            if let match = matches.first {
                let res = queueStore.updatePostSend(taskID: taskID) { t in
                    t.status = .sent
                    t.preWriteFailureCount = 0
                    t.remotePageID = match.pageID
                    t.remotePageURL = match.url
                    t.lastError = nil
                    t.nextAttemptAt = nil
                    t.rateLimitedUntil = nil
                    t.reconcileBlockedReason = nil
                    t.cancelRequestedDuringSend = false
                    t.updatedAt = checkNow
                }
                noteStore.markNotionSent(
                    noteID: task.noteID,
                    targetTitle: task.targetTitle,
                    dataSourceID: task.targetDataSourceID,
                    remotePageID: match.pageID,
                    pageURL: match.url,
                    sentAt: checkNow,
                    payloadHash: task.noteContentHash
                )
                lastStatusFeedback = res.saveError == nil
                    ? tr("核对成功：远端已存在记录（页面 ID：\(match.pageID)），已恢复为「已发送」。")
                    : tr("核对成功（页面 ID：\(match.pageID)），但队列写盘失败（已暂停自动发送）。")
                return
            }

            // Empty result: must wait until reconciliationWaitWindow has elapsed before proving it wasn't written!
            let baseTime = task.unconfirmedAt ?? task.updatedAt
            let elapsed = checkNow.timeIntervalSince(baseTime)
            if elapsed < reconciliationWaitWindow {
                let readyAt = baseTime.addingTimeInterval(reconciliationWaitWindow)
                let remain = Int(ceil(readyAt.timeIntervalSince(checkNow)))
                let msg = tr("远端暂未查到记录，仍在核对等待窗口内（还需等待 \(remain) 秒后再次确认，禁止提前重发）。")
                _ = queueStore.updatePostSend(taskID: taskID) { t in
                    t.nextAttemptAt = readyAt
                    t.reconcileBlockedReason = nil
                    t.lastError = msg
                    t.updatedAt = checkNow
                }
                if let updated = queueStore.task(for: taskID) { syncNoteRecord(from: updated) }
                lastStatusFeedback = msg
                return
            }

            // Wait window elapsed AND query returned empty -> confirmed NOT written!
            if task.cancelRequestedDuringSend || task.noteDeletedLocally {
                let msg = task.noteDeletedLocally
                    ? tr("核对确认远端未写入，已保留记录并完结为已取消（无远端孤儿页）。")
                    : tr("核对确认远端未写入，已取消发送。")
                _ = queueStore.updatePostSend(taskID: taskID) { t in
                    t.status = .cancelled
                    t.nextAttemptAt = nil
                    t.rateLimitedUntil = nil
                    t.reconcileBlockedReason = nil
                    t.cancelRequestedDuringSend = false
                    t.lastError = msg
                    t.updatedAt = checkNow
                }
                if let updated = queueStore.task(for: taskID) { syncNoteRecord(from: updated) }
                lastStatusFeedback = msg
                return
            }

            let msg = tr("核对确认远端未写入该笔记，已转为待发送准备重试。")
            _ = queueStore.updatePostSend(taskID: taskID) { t in
                t.status = .pending
                t.nextAttemptAt = checkNow
                t.rateLimitedUntil = nil
                t.unconfirmedAt = nil
                t.reconcileBlockedReason = nil
                t.lastError = msg
                t.updatedAt = checkNow
            }
            if let updated = queueStore.task(for: taskID) { syncNoteRecord(from: updated) }
            lastStatusFeedback = msg

        } catch let err as NotionClientError {
            let errNow = clock.now
            switch err {
            case .invalidCredentials:
                connection.markNeedsReconnectPreservingToken()
                let msg = tr("核对远端时凭证失效（401），队列已暂停；请重新连接后恢复。")
                queueStore.setPauseReason(.authRequired(message: msg))
                _ = queueStore.updatePostSend(taskID: taskID) { t in
                    t.lastError = msg
                    t.updatedAt = errNow
                }
                lastStatusFeedback = msg
            case let .rateLimited(retryAfter):
                let delay = backoffPolicy.delay(attemptCount: max(1, task.attemptCount), retryAfterSeconds: retryAfter)
                let nextAt = errNow.addingTimeInterval(delay)
                let msg = tr("核对远端遇到限流（429），将等待 \(Int(ceil(delay))) 秒后再核对，期间保持待确认。")
                queueStore.recordRateLimitDeadline(nextAt)
                _ = queueStore.updatePostSend(taskID: taskID) { t in
                    t.nextAttemptAt = nextAt
                    t.rateLimitedUntil = nextAt
                    t.lastError = msg
                    t.updatedAt = errNow
                }
                lastStatusFeedback = msg
            default:
                let fb = err.toUserFeedback()
                let reason = tr("无法查询远端数据源（\(fb.title)：\(fb.message)），保持待确认且不自动重发；可稍后再核对，或在 Notion 中查看后手动确认。")
                _ = queueStore.updatePostSend(taskID: taskID) { t in
                    t.reconcileBlockedReason = reason
                    t.lastError = reason
                    t.updatedAt = errNow
                }
                lastStatusFeedback = reason
            }
            if let updated = queueStore.task(for: taskID) { syncNoteRecord(from: updated) }
        } catch {
            let reason = tr("核对远端查询失败，保持待确认且不自动重发；可稍后再核对，或在 Notion 中查看后手动确认。")
            _ = queueStore.updatePostSend(taskID: taskID) { t in
                t.reconcileBlockedReason = reason
                t.lastError = reason
                t.updatedAt = clock.now
            }
            if let updated = queueStore.task(for: taskID) { syncNoteRecord(from: updated) }
            lastStatusFeedback = reason
        }
    }

    func confirmUnconfirmedAsSent(taskID: UUID, remotePageID: String? = nil, pageURL: String? = nil) {
        guard let task = queueStore.task(for: taskID), task.status == .unconfirmed else { return }
        let now = clock.now
        let cleanID = remotePageID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanURL = NotionURLValidator.validatedNotionHTTPSURL(pageURL)?.absoluteString
        let res = queueStore.updatePostSend(taskID: taskID) { t in
            t.status = .sent
            t.preWriteFailureCount = 0
            t.remotePageID = (cleanID?.isEmpty == false) ? cleanID : t.remotePageID
            t.remotePageURL = cleanURL ?? t.remotePageURL
            t.lastError = nil
            t.reconcileBlockedReason = nil
            t.cancelRequestedDuringSend = false
            t.nextAttemptAt = nil
            t.rateLimitedUntil = nil
            t.updatedAt = now
        }
        noteStore.markNotionSent(
            noteID: task.noteID,
            targetTitle: task.targetTitle,
            dataSourceID: task.targetDataSourceID,
            remotePageID: (cleanID?.isEmpty == false) ? cleanID! : (task.remotePageID ?? "manual-confirmed"),
            pageURL: cleanURL,
            sentAt: now,
            payloadHash: task.noteContentHash
        )
        lastStatusFeedback = res.saveError == nil
            ? tr("已手动确认为「已发送」（不会重复写入）。")
            : tr("已手动确认为「已发送」，但队列写盘失败（已暂停自动发送）。")
    }

    func confirmUnconfirmedAsUnsentAndRetry(taskID: UUID) async {
        guard let task = queueStore.task(for: taskID), task.status == .unconfirmed else { return }
        let now = clock.now
        if task.cancelRequestedDuringSend || task.noteDeletedLocally {
            _ = queueStore.updatePostSend(taskID: taskID) { t in
                t.status = .cancelled
                t.lastError = tr("已手动确认远端未写入，任务已取消。")
                t.reconcileBlockedReason = nil
                t.cancelRequestedDuringSend = false
                t.updatedAt = now
            }
            if let updated = queueStore.task(for: taskID) { syncNoteRecord(from: updated) }
            return
        }
        let res = queueStore.updatePostSend(taskID: taskID) { t in
            t.status = .pending
            t.unconfirmedAt = nil
            t.reconcileBlockedReason = nil
            t.lastError = nil
            t.nextAttemptAt = now
            t.rateLimitedUntil = nil
            t.updatedAt = now
        }
        if let updated = queueStore.task(for: taskID) { syncNoteRecord(from: updated) }
        if res.saveError != nil {
            lastStatusFeedback = queueStore.lastSaveError ?? tr("队列写盘失败，已暂停自动发送。")
            return
        }
        lastStatusFeedback = tr("已确认远端未写入，任务已重新加入待发送队列。")
        await processQueueIfNeeded()
    }

    // MARK: - Cancel, Manual Retry & Queue Resume

    func cancelNoteTask(noteID: UUID) async {
        guard let task = queueStore.tasks.last(where: { $0.noteID == noteID && ($0.status == .pending || $0.status == .sending || $0.status == .unconfirmed || $0.status == .needsAction) }) else {
            return
        }
        await cancelTask(taskID: task.id)
    }

    func cancelTask(taskID: UUID) async {
        guard let task = queueStore.task(for: taskID) else { return }
        let now = clock.now
        switch task.status {
        case .pending, .needsAction:
            do {
                _ = try queueStore.update(taskID: taskID, rollbackOnFailure: true) { t in
                    t.status = .cancelled
                    t.lastError = tr("用户已取消发送（未写入远端）")
                    t.nextAttemptAt = nil
                    t.cancelRequestedDuringSend = false
                    t.updatedAt = now
                }
                if let updated = queueStore.task(for: taskID) { syncNoteRecord(from: updated) }
                lastStatusFeedback = tr("已取消待发送任务（未写入 Notion）。")
            } catch {
                lastStatusFeedback = queueStore.lastSaveError ?? tr("取消任务写盘失败，状态保持不变。")
            }

        case .sending:
            _ = queueStore.updatePostSend(taskID: taskID) { t in
                t.cancelRequestedDuringSend = true
                t.lastError = tr("已请求取消，等待当前发送结果并核对远端后再确定是否已取消…")
                t.updatedAt = now
            }
            if let updated = queueStore.task(for: taskID) { syncNoteRecord(from: updated) }
            lastStatusFeedback = tr("任务正在发送中，不能直接视为未发；将先等待结果并核对远端。")

        case .unconfirmed:
            _ = queueStore.updatePostSend(taskID: taskID) { t in
                t.cancelRequestedDuringSend = true
                t.lastError = tr("已请求取消，需先核对远端确认未写入后才能取消…")
                t.updatedAt = now
            }
            if let updated = queueStore.task(for: taskID) { syncNoteRecord(from: updated) }
            await reconcileTask(taskID: taskID)

        case .sent, .cancelled:
            break
        }
    }

    func retryNoteTask(noteID: UUID) async {
        guard let task = queueStore.tasks.last(where: { $0.noteID == noteID && ($0.status == .needsAction || $0.status == .pending) }) else {
            return
        }
        await retryTask(taskID: task.id)
    }

    func retryTask(taskID: UUID) async {
        guard let task = queueStore.task(for: taskID) else { return }
        let now = clock.now
        if let rl = activeRateLimitUntil {
            let waitSec = Int(ceil(rl.timeIntervalSince(now)))
            lastStatusFeedback = tr("全队列处于 429 限流等待窗口（还需约 \(waitSec) 秒），不得在窗口内重试。")
            notifyChange()
            return
        }
        if let nextAt = task.nextAttemptAt, nextAt > now {
            let waitSec = Int(ceil(nextAt.timeIntervalSince(now)))
            lastStatusFeedback = tr("限流等待窗口尚未结束（还需约 \(waitSec) 秒），不得在窗口内重试。")
            notifyChange()
            return
        }
        guard task.status == .needsAction || task.status == .pending else {
            if task.status == .unconfirmed {
                lastStatusFeedback = tr("任务处于待确认状态，请先点击「核对远端」或手动确认。")
                notifyChange()
            }
            return
        }
        do {
            _ = try queueStore.update(taskID: taskID, rollbackOnFailure: true) { t in
                t.status = .pending
                t.lastError = nil
                t.nextAttemptAt = nil
                t.rateLimitedUntil = nil
                t.updatedAt = now
            }
            if let updated = queueStore.task(for: taskID) { syncNoteRecord(from: updated) }
            await processQueueIfNeeded()
        } catch {
            lastStatusFeedback = queueStore.lastSaveError ?? tr("队列写盘失败，无法重试。")
        }
    }

    /// Resumes a paused queue ONLY after user action, verifying workspace and every pending target first.
    /// Inaccessible or incompatible targets transition their tasks to `.needsAction`.
    func resumeQueueAfterReconnect() async {
        if queueStore.hasUnpersistedPostSendState && !queueStore.retryPersist() {
            lastStatusFeedback = queueStore.lastSaveError ?? tr("队列写盘仍失败，请先修复磁盘权限后再恢复。")
            notifyChange()
            return
        }
        guard connection.state == .connected else {
            lastStatusFeedback = tr("Notion 尚未完成连接，请先在「设置…」中连接并检查。")
            notifyChange()
            return
        }
        guard networkMonitor.isReachable else {
            lastStatusFeedback = tr("当前离线，请恢复网络后再恢复队列。")
            notifyChange()
            return
        }

        let tokenOutcome = await connection.acquireSavedTokenForOperation()
        guard let token = tokenOutcome.token else {
            let msg = tokenOutcome.errorMessage ?? tr("无法读取钥匙串令牌，队列保持暂停。")
            queueStore.setPauseReason(.keychainError(message: msg))
            lastStatusFeedback = msg
            return
        }

        // 1. Verify workspace is accessible
        do {
            _ = try await connection.verifyWorkspaceAccessible(token: token)
        } catch let err as NotionClientError {
            if case .invalidCredentials = err {
                connection.markNeedsReconnectPreservingToken()
                let msg = tr("工作区凭证仍无效（401），请重新粘贴有效令牌后再恢复队列。")
                queueStore.setPauseReason(.authRequired(message: msg))
                lastStatusFeedback = msg
                return
            }
            let fb = err.toUserFeedback()
            lastStatusFeedback = tr("复核工作区失败（\(fb.title)）：\(fb.message)")
            notifyChange()
            return
        } catch {
            lastStatusFeedback = tr("复核工作区失败：网络异常。")
            notifyChange()
            return
        }

        // 2. Verify every unique targetDataSourceID for active .pending / .unconfirmed tasks
        let activeTasks = queueStore.tasks.filter { $0.status == .pending || $0.status == .unconfirmed }
        var checkedSchemas: [String: Result<NotionDataSourceSchema, NotionClientError>] = [:]
        for dsID in Set(activeTasks.map(\.targetDataSourceID)) {
            do {
                let schema = try await schemaReader.fetchDataSourceSchema(token: token, dataSourceID: dsID)
                connection.saveCachedSchema(schema, cachedAt: clock.now)
                checkedSchemas[dsID] = .success(schema)
            } catch let err as NotionClientError {
                if case .invalidCredentials = err {
                    connection.markNeedsReconnectPreservingToken()
                    let msg = tr("复核目标时凭证失效（401），队列保持暂停。")
                    queueStore.setPauseReason(.authRequired(message: msg))
                    lastStatusFeedback = msg
                    return
                }
                checkedSchemas[dsID] = .failure(err)
            } catch {
                checkedSchemas[dsID] = .failure(.networkUnavailableOrTimeout(isTimeout: false))
            }
        }

        let now = clock.now
        for task in activeTasks {
            guard let res = checkedSchemas[task.targetDataSourceID] else { continue }
            switch res {
            case let .success(schema):
                let issues = NotionDatabasePageBuilder.validateSnapshotCompatibility(
                    request: task.requestSnapshot,
                    against: schema
                )
                if !issues.isEmpty && task.status == .pending {
                    let msg = issues.joined(separator: " ")
                    _ = queueStore.updatePostSend(taskID: task.id) { t in
                        t.status = .needsAction
                        t.lastError = msg
                        t.updatedAt = now
                    }
                    if let updated = queueStore.task(for: task.id) { syncNoteRecord(from: updated) }
                }
            case let .failure(err):
                if task.status == .pending {
                    switch err {
                    case .targetInaccessible, .insufficientPermissions, .badRequest:
                        let fb = err.toUserFeedback()
                        let msg = tr("目标数据源不可访问（\(fb.title)）：\(fb.message)")
                        _ = queueStore.updatePostSend(taskID: task.id) { t in
                            t.status = .needsAction
                            t.lastError = msg
                            t.updatedAt = now
                        }
                        if let updated = queueStore.task(for: task.id) { syncNoteRecord(from: updated) }
                    default:
                        break
                    }
                }
            }
        }

        queueStore.setPauseReason(nil)
        lastStatusFeedback = tr("已完成工作区与目标复核，正在按顺序恢复发送队列。")
        await processQueueIfNeeded()
    }

    // MARK: - NoteStore Sync & Deletion Lifecycle

    func handleLocalNoteDeleted(_ note: ReadingNote) {
        let now = clock.now
        var cancelledPending = false
        var retainedActive = false
        for task in queueStore.tasks where task.noteID == note.id {
            switch task.status {
            case .pending, .needsAction:
                _ = queueStore.updatePostSend(taskID: task.id) { t in
                    t.status = .cancelled
                    t.noteDeletedLocally = true
                    t.lastError = tr("本地笔记已删除，待发送任务已取消（未写入远端）。")
                    t.nextAttemptAt = nil
                    t.updatedAt = now
                }
                cancelledPending = true
            case .sending, .unconfirmed:
                _ = queueStore.updatePostSend(taskID: task.id) { t in
                    t.noteDeletedLocally = true
                    t.updatedAt = now
                }
                retainedActive = true
            case .sent, .cancelled:
                break
            }
        }
        if retainedActive {
            lastStatusFeedback = tr("本地笔记已删除；在途或待确认任务已保留，直至核对完毕（避免留下无人认领的远端页面）。")
        } else if cancelledPending {
            lastStatusFeedback = tr("本地笔记已删除，关联的待发送任务已取消。")
        }
        notifyChange()
    }

    func handleLocalNoteRestored(_ note: ReadingNote) {
        for task in queueStore.tasks where task.noteID == note.id {
            _ = queueStore.updatePostSend(taskID: task.id) { t in
                t.noteDeletedLocally = false
            }
        }
        if let latest = queueStore.activeOrSentTask(forNoteID: note.id) {
            syncNoteRecord(from: latest)
        }
    }

    private func syncNoteRecord(from task: NotionSendTask) {
        guard noteStore.notes.contains(where: { $0.id == task.noteID }) else { return }
        switch task.status {
        case .pending:
            noteStore.markNotionPending(
                noteID: task.noteID,
                targetTitle: task.targetTitle,
                dataSourceID: task.targetDataSourceID,
                payloadHash: task.noteContentHash,
                message: task.lastError
            )
        case .sending:
            noteStore.markNotionSending(
                noteID: task.noteID,
                targetTitle: task.targetTitle,
                dataSourceID: task.targetDataSourceID,
                payloadHash: task.noteContentHash
            )
        case .sent:
            noteStore.markNotionSent(
                noteID: task.noteID,
                targetTitle: task.targetTitle,
                dataSourceID: task.targetDataSourceID,
                remotePageID: task.remotePageID ?? "confirmed",
                pageURL: task.remotePageURL,
                sentAt: task.updatedAt,
                payloadHash: task.noteContentHash
            )
        case .needsAction:
            noteStore.markNotionNeedsAction(
                noteID: task.noteID,
                targetTitle: task.targetTitle,
                dataSourceID: task.targetDataSourceID,
                message: task.lastError ?? tr("需要处理")
            )
        case .unconfirmed:
            noteStore.markNotionUnconfirmed(
                noteID: task.noteID,
                targetTitle: task.targetTitle,
                dataSourceID: task.targetDataSourceID,
                payloadHash: task.noteContentHash,
                message: task.reconcileBlockedReason ?? task.lastError ?? tr("结果未确认")
            )
        case .cancelled:
            noteStore.markNotionCancelled(
                noteID: task.noteID,
                targetTitle: task.targetTitle,
                dataSourceID: task.targetDataSourceID,
                message: task.lastError
            )
        }
    }

    func checkRemotePage(noteID: UUID) async -> RemoteCheckOutcome {
        let taskMatch = queueStore.tasks.last(where: { $0.noteID == noteID && !($0.remotePageID?.isEmpty ?? true) })
        let noteMatch = noteStore.notes.first(where: { $0.id == noteID })?.notionRecord
        guard let remotePageID = noteMatch?.remotePageID ?? taskMatch?.remotePageID,
              !remotePageID.isEmpty else {
            return RemoteCheckOutcome(existsAndActive: false, isTrashed: false, pageURL: nil,
                                      message: tr("该笔记尚无远端页面 ID，无法检查远端。"))
        }

        let existingURL = noteMatch?.pageURL ?? taskMatch?.remotePageURL
        let tokenResult = await connection.acquireSavedTokenForOperation()
        guard let token = tokenResult.token else {
            let msg = tokenResult.errorMessage ?? tr("无法读取钥匙串令牌，未检查远端。")
            lastStatusFeedback = msg
            notifyChange()
            return RemoteCheckOutcome(existsAndActive: false, isTrashed: false, pageURL: existingURL, message: msg)
        }

        do {
            let status = try await schemaReader.fetchPageStatus(token: token, pageID: remotePageID)
            if let url = status.url {
                noteStore.updateNotionRemoteMetadata(noteID: noteID, pageURL: url)
            }
            if status.inTrash {
                let msg = tr("远端页面已进入回收站或归档（本地笔记未受影响）。")
                lastStatusFeedback = msg
                notifyChange()
                return RemoteCheckOutcome(existsAndActive: false, isTrashed: true,
                                          pageURL: status.url ?? existingURL, message: msg)
            }
            let msg = tr("远端页面存在且正常（未进回收站）。")
            lastStatusFeedback = msg
            notifyChange()
            return RemoteCheckOutcome(existsAndActive: true, isTrashed: false,
                                      pageURL: status.url ?? existingURL, message: msg)
        } catch let err as NotionClientError {
            if case .invalidCredentials = err {
                connection.markNeedsReconnectPreservingToken()
            }
            let fb = err.toUserFeedback()
            let msg = tr("检查远端失败（\(fb.title)）：\(fb.message)")
            lastStatusFeedback = msg
            notifyChange()
            return RemoteCheckOutcome(existsAndActive: false, isTrashed: false, pageURL: existingURL, message: msg)
        } catch {
            let msg = tr("检查远端失败：网络异常。")
            lastStatusFeedback = msg
            notifyChange()
            return RemoteCheckOutcome(existsAndActive: false, isTrashed: false, pageURL: existingURL, message: msg)
        }
    }

    @discardableResult
    func openInNotion(note: ReadingNote) -> Bool {
        let rawURL = note.notionRecord?.pageURL ?? queueStore.activeOrSentTask(forNoteID: note.id)?.remotePageURL
        guard let url = NotionURLValidator.validatedNotionHTTPSURL(rawURL) else {
            lastStatusFeedback = tr("没有有效的 https Notion 页面链接，无法打开。")
            notifyChange()
            return false
        }
        return openExternalURL(url)
    }

    @discardableResult
    func openTaskInNotion(_ task: NotionSendTask) -> Bool {
        guard let url = NotionURLValidator.validatedNotionHTTPSURL(task.remotePageURL) else {
            lastStatusFeedback = tr("没有有效的 https Notion 页面链接，无法打开。")
            notifyChange()
            return false
        }
        return openExternalURL(url)
    }
}
