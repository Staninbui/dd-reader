import Foundation

enum NotionTargetKind: String, Codable, Equatable, Sendable {
    case page
    case dataSource = "data_source"

    var displayName: String {
        switch self {
        case .page: tr("页面")
        case .dataSource: tr("数据源")
        }
    }
}

struct NotionTarget: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let title: String
    let kind: NotionTargetKind
    let parentTitle: String?
    let url: String?
}

struct NotionWorkspaceInfo: Codable, Equatable, Sendable {
    let botID: String
    let botName: String?
    let workspaceName: String?
}

enum NotionLogicalField: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case title
    case book
    case chapter
    case page
    case quote
    case rawQuote
    case thought
    case translation
    case localID

    var defaultColumnName: String {
        switch self {
        case .title: "Name"
        case .book: "Book"
        case .chapter: "Chapter"
        case .page: "Page"
        case .quote: "Quote"
        case .rawQuote: "Raw Quote"
        case .thought: "Thought"
        case .translation: "Translation"
        case .localID: "Local ID"
        }
    }

    var displayName: String {
        switch self {
        case .title: tr("标题 (Name)")
        case .book: tr("书名 (Book)")
        case .chapter: tr("章节 (Chapter)")
        case .page: tr("页码 (Page)")
        case .quote: tr("引文 (Quote)")
        case .rawQuote: tr("原始引文 (Raw Quote)")
        case .thought: tr("想法 (Thought)")
        case .translation: tr("译文 (Translation)")
        case .localID: tr("本地 ID (Local ID)")
        }
    }

    var isRequired: Bool {
        switch self {
        case .title: true
        case .localID, .book, .chapter, .page, .quote, .rawQuote, .thought, .translation: false
        }
    }

    var allowedPropertyTypes: Set<String> {
        switch self {
        case .title: ["title"]
        case .book, .chapter: ["rich_text", "select"]
        case .page, .quote, .rawQuote, .thought, .translation, .localID: ["rich_text"]
        }
    }
}

/// Persisted per-dataSource field mapping stored by Notion property ID (never secret).
struct NotionDataSourceFieldMapping: Codable, Equatable, Sendable {
    var propertyIDByField: [String: String]
    var explicitlyUnmappedFields: Set<String>

    init(propertyIDByField: [String: String] = [:], explicitlyUnmappedFields: Set<String> = []) {
        self.propertyIDByField = propertyIDByField
        self.explicitlyUnmappedFields = explicitlyUnmappedFields
    }

    func propertyID(for field: NotionLogicalField) -> String? {
        propertyIDByField[field.rawValue]
    }

    func isExplicitlyUnmapped(_ field: NotionLogicalField) -> Bool {
        explicitlyUnmappedFields.contains(field.rawValue)
    }

    mutating func setPropertyID(_ propertyID: String?, for field: NotionLogicalField) {
        if let propertyID, !propertyID.isEmpty {
            propertyIDByField[field.rawValue] = propertyID
            explicitlyUnmappedFields.remove(field.rawValue)
        } else {
            propertyIDByField.removeValue(forKey: field.rawValue)
            if !field.isRequired {
                explicitlyUnmappedFields.insert(field.rawValue)
            }
        }
    }
}

struct NotionCachedDataSourceSchema: Codable, Equatable, Sendable {
    let schema: NotionDataSourceSchema
    let cachedAt: Date
}

/// Non-secret Notion configuration persisted in Application Support.
/// Structurally contains NO credentials or tokens.
struct NotionConfig: Codable, Equatable, Sendable {
    static let currentVersion = 1

    let version: Int
    var workspace: NotionWorkspaceInfo?
    var selectedTarget: NotionTarget?
    var dataSourceMappings: [String: NotionDataSourceFieldMapping]?
    var cachedSchemas: [String: NotionCachedDataSourceSchema]?

    init(version: Int = currentVersion,
         workspace: NotionWorkspaceInfo?,
         selectedTarget: NotionTarget?,
         dataSourceMappings: [String: NotionDataSourceFieldMapping]? = nil,
         cachedSchemas: [String: NotionCachedDataSourceSchema]? = nil) {
        self.version = version
        self.workspace = workspace
        self.selectedTarget = selectedTarget
        self.dataSourceMappings = dataSourceMappings
        self.cachedSchemas = cachedSchemas
    }

    static var empty: NotionConfig {
        NotionConfig(version: currentVersion, workspace: nil, selectedTarget: nil, dataSourceMappings: nil, cachedSchemas: nil)
    }
}

enum NotionEndpointConfiguration {
    static let officialBaseURL = URL(string: "https://api.notion.com")!

    /// Resolves DDREADER_NOTION_BASE_URL only when it is a valid http(s) loopback address
    /// (127.0.0.1, localhost, or [::1]). Any other value is ignored and falls back to officialBaseURL.
    static func resolvedBaseURL(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        guard let raw = environment["DDREADER_NOTION_BASE_URL"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              let components = URLComponents(string: raw),
              let scheme = components.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = components.host?.lowercased(),
              isLoopbackHost(host),
              let url = components.url else {
            return officialBaseURL
        }
        return url
    }

    private static func isLoopbackHost(_ host: String) -> Bool {
        host == "127.0.0.1" || host == "localhost" || host == "::1" || host == "[::1]"
    }
}

@MainActor
final class NotionConfigStore {
    enum LoadIssue: Equatable, Sendable {
        case corruptData
        case unsupportedVersion(Int)

        var message: String {
            switch self {
            case .corruptData:
                tr("Notion 配置文件无法解析，已按未连接处理（原配置文件未被覆盖）。")
            case let .unsupportedVersion(ver):
                tr("Notion 配置文件版本（v\(ver)）不受支持，已按未连接处理（原配置文件未被覆盖）。")
            }
        }
    }

    private struct VersionProbe: Decodable {
        let version: Int
    }

    let storageURL: URL
    private(set) var config: NotionConfig = .empty
    private(set) var lastLoadIssue: LoadIssue?

    static func defaultStorageURL(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let custom = environment["DDREADER_NOTION_CONFIG_PATH"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !custom.isEmpty {
            return URL(fileURLWithPath: custom)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("DDReader/notion-config.json")
    }

    init(storageURL: URL = NotionConfigStore.defaultStorageURL()) {
        self.storageURL = storageURL
    }

    func load() {
        lastLoadIssue = nil
        guard FileManager.default.fileExists(atPath: storageURL.path) else {
            config = .empty
            return
        }
        do {
            let data = try Data(contentsOf: storageURL)
            let decoder = JSONDecoder()
            if let probe = try? decoder.decode(VersionProbe.self, from: data),
               probe.version != NotionConfig.currentVersion {
                lastLoadIssue = .unsupportedVersion(probe.version)
                config = .empty
                return
            }
            let decoded = try decoder.decode(NotionConfig.self, from: data)
            guard decoded.version == NotionConfig.currentVersion else {
                lastLoadIssue = .unsupportedVersion(decoded.version)
                config = .empty
                return
            }
            config = decoded
        } catch {
            // Constraint E.12: treat corrupt config as disconnected without crashing or overwriting the file.
            lastLoadIssue = .corruptData
            config = .empty
        }
    }

    func save(_ newConfig: NotionConfig) {
        config = newConfig
        lastLoadIssue = nil
        do {
            let dir = storageURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(newConfig)
            try data.write(to: storageURL, options: .atomic)
        } catch {
            // Best-effort persistence; never blocks reading or crashes.
        }
    }

    func clear() {
        config = .empty
        // Do not overwrite an unrecognized/corrupt file if one was detected during load.
        if lastLoadIssue == nil && FileManager.default.fileExists(atPath: storageURL.path) {
            save(.empty)
        }
    }
}
