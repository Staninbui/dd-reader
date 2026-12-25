import Foundation

enum NotionFeedbackCategory: Equatable, Sendable {
    case disconnected
    case connected
    case connecting
    case invalidCredentials
    case insufficientPermissions
    case targetInaccessible
    case rateLimited
    case networkUnavailableOrTimeout
}

struct NotionUserFeedback: Equatable, Sendable {
    let category: NotionFeedbackCategory
    let title: String
    let message: String
    let nextStep: String

    static var disconnected: NotionUserFeedback {
        NotionUserFeedback(
            category: .disconnected,
            title: tr("未连接"),
            message: tr("当前尚未连接 Notion。本地阅读、高亮与笔记保存均不受影响。"),
            nextStep: tr("如需预览目标或准备后续发送，请粘贴个人集成令牌后点击「连接并检查」。")
        )
    }

    static var connecting: NotionUserFeedback {
        NotionUserFeedback(
            category: .connecting,
            title: tr("正在检查连接…"),
            message: tr("正在向 Notion 发起只读连接检查，可继续阅读和记笔记。"),
            nextStep: tr("如需中断，可随时点击「断开连接」。")
        )
    }

    static var readingKeychain: NotionUserFeedback {
        NotionUserFeedback(
            category: .connecting,
            title: tr("正在读取钥匙串…"),
            message: tr("正在后台读取本机系统钥匙串中保存的 Notion 令牌，不影响本地阅读与记笔记。"),
            nextStep: tr("如系统弹出钥匙串授权提示，请点击允许；或随时点击「断开连接」中断。")
        )
    }

    static func keychainUnavailable(isTimeout: Bool) -> NotionUserFeedback {
        NotionUserFeedback(
            category: .invalidCredentials,
            title: isTimeout ? tr("读取钥匙串超时") : tr("无法读取钥匙串令牌"),
            message: isTimeout
                ? tr("等待本机系统钥匙串响应超时，已停止等待（未阻塞阅读）。")
                : tr("未能从本机系统钥匙串读取令牌（可能取消了授权或缺少访问权限）。"),
            nextStep: tr("请在系统授权弹窗中允许访问，或重新粘贴个人集成令牌连接；本地阅读与笔记不受影响。")
        )
    }

    static var savedTokenMissing: NotionUserFeedback {
        NotionUserFeedback(
            category: .invalidCredentials,
            title: tr("未找到已保存令牌（需重新连接）"),
            message: tr("本机系统钥匙串中未找到已保存的令牌，可能已被移除。"),
            nextStep: tr("请重新粘贴个人集成令牌并点击「连接并检查」，或点击「断开连接」清理旧配置。")
        )
    }

    static var savedTokenRejected: NotionUserFeedback {
        NotionUserFeedback(
            category: .invalidCredentials,
            title: tr("凭证已失效（需重新连接）"),
            message: tr("已保存的令牌已被 Notion 拒绝（401 unauthorized），可能已失效或被撤销；本机钥匙串中的原令牌暂未删除。"),
            nextStep: tr("请重新粘贴新令牌并点击「连接并检查」，或点击「断开连接」清除原令牌；若服务端已恢复，也可点击「重新检查」。")
        )
    }

    static func connected(workspaceName: String?) -> NotionUserFeedback {
        let name = workspaceName.flatMap { $0.isEmpty ? nil : $0 } ?? tr("已授权工作区")
        return NotionUserFeedback(
            category: .connected,
            title: tr("已连接（\(name)）"),
            message: tr("凭证已安全保存至本机系统钥匙串，只有在你确认发送后才会向 Notion 写入。"),
            nextStep: tr("请在下方搜索并选择目标页面或数据源。")
        )
    }
}

enum TargetInaccessibleReason: Equatable, Sendable {
    case notFoundOrUnshared
    case trashedOrArchived
}

enum NotionClientError: Error, Equatable, Sendable {
    case invalidCredentials
    case insufficientPermissions(code: String?)
    case targetInaccessible(reason: TargetInaccessibleReason)
    case rateLimited(retryAfterSeconds: Int?)
    case networkUnavailableOrTimeout(isTimeout: Bool)
    case badRequest(code: String?)
    case endpointNotAllowed(method: String, path: String)
    case decodingFailed
    case cancelled

    func toUserFeedback() -> NotionUserFeedback {
        switch self {
        case .invalidCredentials:
            return NotionUserFeedback(
                category: .invalidCredentials,
                title: tr("凭证无效"),
                message: tr("Notion 拒绝了该集成令牌（401 unauthorized），令牌未保存。"),
                nextStep: tr("请在 Notion「我的集成」中核对或重新生成令牌后再试。")
            )
        case .insufficientPermissions:
            return NotionUserFeedback(
                category: .insufficientPermissions,
                title: tr("权限不足"),
                message: tr("当前集成缺少读取工作区或目标所需的权限（403 restricted_resource）。"),
                nextStep: tr("请在 Notion 集成能力设置中开启读取内容权限，并在目标页面授权连接。")
            )
        case let .targetInaccessible(reason):
            let detail: String
            switch reason {
            case .notFoundOrUnshared:
                detail = tr("找不到所选目标，或尚未将其分享给当前集成（404 object_not_found）。")
            case .trashedOrArchived:
                detail = tr("所选目标已被移至废纸篓或归档，当前无法访问。")
            }
            return NotionUserFeedback(
                category: .targetInaccessible,
                title: tr("目标不可访问"),
                message: detail,
                nextStep: tr("请前往 Notion 目标页面右上角「…」→「添加连接」授权此集成，或重新选择其他目标。")
            )
        case let .rateLimited(retryAfter):
            let waitHint = retryAfter.map { tr("（建议等待约 \($0) 秒）") } ?? ""
            return NotionUserFeedback(
                category: .rateLimited,
                title: tr("请求过于频繁（限流）"),
                message: tr("Notion 已暂时限制请求频率（429 rate_limited）\(waitHint)，本功能不会自动重试。"),
                nextStep: tr("请稍后再手动重试，不影响本地阅读与保存笔记。")
            )
        case let .networkUnavailableOrTimeout(isTimeout):
            let desc = isTimeout
                ? tr("连接 Notion 超时，已停止等待。")
                : tr("当前网络不可用或 Notion 服务暂时不可达。")
            return NotionUserFeedback(
                category: .networkUnavailableOrTimeout,
                title: isTimeout ? tr("请求超时") : tr("网络不可用"),
                message: desc,
                nextStep: tr("请检查网络连接后稍后重试；本地阅读、高亮与笔记均正常可用。")
            )
        case .badRequest, .decodingFailed, .endpointNotAllowed:
            return NotionUserFeedback(
                category: .networkUnavailableOrTimeout,
                title: tr("接口响应异常"),
                message: tr("未能完成本次只读请求，请确认接口版本与配置。"),
                nextStep: tr("请稍后重试或重新检查连接。")
            )
        case .cancelled:
            return .disconnected
        }
    }
}

struct NotionTargetPage: Equatable, Sendable {
    let targets: [NotionTarget]
    let nextCursor: String?
    let hasMore: Bool
}

protocol NotionHTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// Ephemeral URLSession transport with no persistent disk cache and no persistent cookie storage.
final class URLSessionNotionTransport: NotionHTTPTransport, @unchecked Sendable {
    private let session: URLSession

    static func makeEphemeralConfiguration(timeout: TimeInterval = 15) -> URLSessionConfiguration {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        cfg.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        cfg.timeoutIntervalForRequest = timeout
        cfg.timeoutIntervalForResource = max(timeout + 10, 25)
        return cfg
    }

    init(configuration: URLSessionConfiguration = URLSessionNotionTransport.makeEphemeralConfiguration()) {
        self.session = URLSession(configuration: configuration)
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        return (data, http)
    }
}

/// Strictly read-only Notion API client interface (F14). Contains NO create/append/update/delete operations.
protocol NotionReadOnlyClientProtocol: Sendable {
    func verifyConnection(token: String) async throws -> NotionWorkspaceInfo
    func searchTargets(token: String, query: String?, startCursor: String?, pageSize: Int) async throws -> NotionTargetPage
    func verifyTarget(token: String, target: NotionTarget) async throws -> NotionTarget
}

final class NotionReadOnlyClient: NotionReadOnlyClientProtocol, Sendable {
    /// Single Notion API version constant matching current official Notion documentation.
    /// Uses 2026-12-01 (data_source architecture from 2025-09-03, in_trash from 2026-03-11, slim search title payloads).
    static let apiVersion = "2026-12-01"

    let baseURL: URL
    private let transport: any NotionHTTPTransport
    let requestTimeout: TimeInterval

    init(baseURL: URL = NotionEndpointConfiguration.resolvedBaseURL(),
         transport: any NotionHTTPTransport = URLSessionNotionTransport(),
         requestTimeout: TimeInterval = 15) {
        self.baseURL = baseURL
        self.transport = transport
        self.requestTimeout = requestTimeout
    }

    /// Endpoint whitelist defining strictly read-only Notion requests (Constraint B.4 & F16).
    /// POST /v1/search and POST /v1/data_sources/{id}/query are read-only;
    /// write paths such as POST /v1/pages or PATCH /v1/blocks/... are rejected.
    static func isWhitelistedReadOnly(method: String, path: String) -> Bool {
        let normalizedMethod = method.uppercased()
        let trimmedPath = path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
        if normalizedMethod == "GET" && trimmedPath == "/v1/users/me" {
            return true
        }
        if normalizedMethod == "POST" && trimmedPath == "/v1/search" {
            return true
        }
        if normalizedMethod == "POST" {
            let parts = trimmedPath.split(separator: "/")
            if parts.count == 4 && parts[0] == "v1" && parts[1] == "data_sources" && !parts[2].isEmpty && parts[3] == "query" {
                return true
            }
        }
        if normalizedMethod == "GET" {
            let parts = trimmedPath.split(separator: "/")
            if parts.count == 3 && parts[0] == "v1" && (parts[1] == "pages" || parts[1] == "data_sources") && !parts[2].isEmpty {
                return true
            }
        }
        return false
    }

    func verifyConnection(token: String) async throws -> NotionWorkspaceInfo {
        let req = try buildRequest(method: "GET", path: "/v1/users/me", token: token, body: nil)
        let data = try await execute(req)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = json["id"] as? String else {
            throw NotionClientError.decodingFailed
        }
        let botName = json["name"] as? String
        let bot = json["bot"] as? [String: Any]
        let workspaceName = bot?["workspace_name"] as? String
        return NotionWorkspaceInfo(botID: id, botName: botName, workspaceName: workspaceName)
    }

    func searchTargets(token: String, query: String?, startCursor: String?, pageSize: Int = 20) async throws -> NotionTargetPage {
        var payload: [String: Any] = ["page_size": max(1, min(pageSize, 100))]
        if let q = query?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty {
            payload["query"] = q
        }
        if let cursor = startCursor, !cursor.isEmpty {
            payload["start_cursor"] = cursor
        }
        let body = try JSONSerialization.data(withJSONObject: payload, options: [])
        let req = try buildRequest(method: "POST", path: "/v1/search", token: token, body: body)
        let data = try await execute(req)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = json["results"] as? [[String: Any]] else {
            throw NotionClientError.decodingFailed
        }
        let targets = results.compactMap { Self.parseTarget(from: $0, includeTrashed: false) }
        let nextCursor = json["next_cursor"] as? String
        let hasMore = (json["has_more"] as? Bool) ?? (nextCursor != nil)
        return NotionTargetPage(targets: targets, nextCursor: nextCursor, hasMore: hasMore)
    }

    func verifyTarget(token: String, target: NotionTarget) async throws -> NotionTarget {
        let sanitizedID = target.id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? target.id
        let path = target.kind == .page ? "/v1/pages/\(sanitizedID)" : "/v1/data_sources/\(sanitizedID)"
        let req = try buildRequest(method: "GET", path: path, token: token, body: nil)
        let data = try await execute(req)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NotionClientError.decodingFailed
        }
        if Self.isTrashedOrArchived(json) {
            throw NotionClientError.targetInaccessible(reason: .trashedOrArchived)
        }
        guard let parsed = Self.parseTarget(from: json, includeTrashed: true) else {
            throw NotionClientError.decodingFailed
        }
        return parsed
    }

    func buildRequest(method: String, path: String, token: String, body: Data?) throws -> URLRequest {
        guard Self.isWhitelistedReadOnly(method: method, path: path) else {
            throw NotionClientError.endpointNotAllowed(method: method, path: path)
        }
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw NotionClientError.badRequest(code: "invalid_base_url")
        }
        components.path = path
        components.query = nil
        guard let url = components.url else {
            throw NotionClientError.badRequest(code: "invalid_url")
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: requestTimeout)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(Self.apiVersion, forHTTPHeaderField: "Notion-Version")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        return request
    }

    func execute(_ request: URLRequest) async throws -> Data {
        do {
            try Task.checkCancellation()
            let (data, response) = try await transport.send(request)
            try Task.checkCancellation()
            if (200..<300).contains(response.statusCode) {
                return data
            }
            throw Self.mapHTTPError(status: response.statusCode, headers: response.allHeaderFields, body: data)
        } catch let err as NotionClientError {
            throw err
        } catch is CancellationError {
            throw NotionClientError.cancelled
        } catch let urlError as URLError {
            if urlError.code == .cancelled {
                throw NotionClientError.cancelled
            }
            let isTimeout = urlError.code == .timedOut
            throw NotionClientError.networkUnavailableOrTimeout(isTimeout: isTimeout)
        } catch {
            throw NotionClientError.networkUnavailableOrTimeout(isTimeout: false)
        }
    }

    static func mapHTTPError(status: Int, headers: [AnyHashable: Any], body: Data) -> NotionClientError {
        let code = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["code"] as? String
        if status == 401 || code == "unauthorized" {
            return .invalidCredentials
        }
        if status == 403 || code == "restricted_resource" {
            return .insufficientPermissions(code: code)
        }
        if status == 404 || code == "object_not_found" {
            return .targetInaccessible(reason: .notFoundOrUnshared)
        }
        if status == 429 || code == "rate_limited" {
            let retryRaw = (headers["Retry-After"] ?? headers["retry-after"]) as? String
            let retrySeconds = retryRaw.flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            return .rateLimited(retryAfterSeconds: retrySeconds)
        }
        if status >= 500 || code == "internal_server_error" || code == "service_unavailable" || code == "gateway_timeout" {
            return .networkUnavailableOrTimeout(isTimeout: status == 504 || code == "gateway_timeout")
        }
        return .badRequest(code: code)
    }

    static func isTrashedOrArchived(_ json: [String: Any]) -> Bool {
        if let inTrash = json["in_trash"] as? Bool, inTrash { return true }
        if let archived = json["archived"] as? Bool, archived { return true }
        return false
    }

    private static func parseTarget(from json: [String: Any], includeTrashed: Bool) -> NotionTarget? {
        guard let objectType = json["object"] as? String,
              let id = json["id"] as? String else { return nil }
        if !includeTrashed && isTrashedOrArchived(json) { return nil }

        let kind: NotionTargetKind
        switch objectType {
        case "page":
            kind = .page
        case "data_source", "database":
            kind = .dataSource
        default:
            return nil
        }

        let title = extractTitle(from: json, kind: kind)
        let url = json["url"] as? String
        return NotionTarget(id: id, title: title.isEmpty ? tr("无标题\(kind.displayName)") : title,
                            kind: kind, parentTitle: nil, url: url)
    }

    static func extractTitle(from json: [String: Any], kind: NotionTargetKind) -> String {
        // Data sources / databases carry top-level rich_text array in "title".
        if let titleArray = json["title"] as? [[String: Any]] {
            let joined = titleArray.compactMap { $0["plain_text"] as? String }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty { return joined }
        }
        // Pages carry title inside properties.<any>.title when type == "title".
        if let props = json["properties"] as? [String: Any] {
            for value in props.values {
                guard let prop = value as? [String: Any],
                      (prop["type"] as? String) == "title",
                      let arr = prop["title"] as? [[String: Any]] else { continue }
                let joined = arr.compactMap { $0["plain_text"] as? String }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
                if !joined.isEmpty { return joined }
            }
        }
        return ""
    }
}
