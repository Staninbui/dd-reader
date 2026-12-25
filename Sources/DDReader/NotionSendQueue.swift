import Foundation
import Network

// MARK: - Clock, Network Monitor & Scheduler Abstractions (Testable Doubles)

protocol NotionClock: Sendable {
    var now: Date { get }
}

struct SystemNotionClock: NotionClock {
    var now: Date { Date() }
}

@MainActor
protocol NotionNetworkMonitoring: AnyObject {
    var isReachable: Bool { get }
    var onReachabilityChange: ((Bool) -> Void)? { get set }
    func start()
    func stop()
}

@MainActor
final class NWPathNetworkMonitor: NotionNetworkMonitoring {
    private var monitor: NWPathMonitor?
    private let queue = DispatchQueue(label: "com.ddreader.notion.nwpath")
    private var hasReceivedUpdate = false
    private(set) var isReachable: Bool = true
    var onReachabilityChange: ((Bool) -> Void)?

    func start() {
        guard monitor == nil else { return }
        let m = NWPathMonitor()
        m.pathUpdateHandler = { [weak self] path in
            let reachable = (path.status == .satisfied)
            DispatchQueue.main.async {
                guard let self else { return }
                let changed = !self.hasReceivedUpdate || (self.isReachable != reachable)
                self.hasReceivedUpdate = true
                self.isReachable = reachable
                if changed {
                    self.onReachabilityChange?(reachable)
                }
            }
        }
        monitor = m
        m.start(queue: queue)
    }

    func stop() {
        monitor?.cancel()
        monitor = nil
    }
}

@MainActor
protocol NotionQueueScheduling: AnyObject {
    func scheduleOneShot(after delay: TimeInterval, action: @escaping @MainActor () -> Void)
    func scheduleRepeating(interval: TimeInterval, action: @escaping @MainActor () -> Void)
    func cancelAll()
}

@MainActor
final class DispatchNotionQueueScheduler: NotionQueueScheduling {
    private var oneShotTask: Task<Void, Never>?
    private var repeatingTask: Task<Void, Never>?

    func scheduleOneShot(after delay: TimeInterval, action: @escaping @MainActor () -> Void) {
        oneShotTask?.cancel()
        let clamped = max(0.05, delay)
        oneShotTask = Task { @MainActor in
            do {
                try await Task.sleep(for: .seconds(clamped))
                guard !Task.isCancelled else { return }
                action()
            } catch {}
        }
    }

    func scheduleRepeating(interval: TimeInterval, action: @escaping @MainActor () -> Void) {
        repeatingTask?.cancel()
        let clamped = max(1.0, interval)
        repeatingTask = Task { @MainActor in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(clamped))
                    guard !Task.isCancelled else { return }
                    action()
                } catch {
                    return
                }
            }
        }
    }

    func cancelAll() {
        oneShotTask?.cancel()
        oneShotTask = nil
        repeatingTask?.cancel()
        repeatingTask = nil
    }
}

// MARK: - Rate Limit Backoff Policy

struct NotionBackoffPolicy: Sendable {
    let baseDelay: TimeInterval
    let maxDelay: TimeInterval
    let jitterFraction: Double
    let jitterProvider: @Sendable (ClosedRange<Double>) -> Double

    init(baseDelay: TimeInterval = 5.0,
         maxDelay: TimeInterval = 300.0,
         jitterFraction: Double = 0.25,
         jitterProvider: @escaping @Sendable (ClosedRange<Double>) -> Double = { Double.random(in: $0) }) {
        self.baseDelay = max(0.5, baseDelay)
        self.maxDelay = max(self.baseDelay, maxDelay)
        self.jitterFraction = max(0, jitterFraction)
        self.jitterProvider = jitterProvider
    }

    func delay(attemptCount: Int, retryAfterSeconds: Int?) -> TimeInterval {
        if let retryAfterSeconds, retryAfterSeconds > 0 {
            return TimeInterval(retryAfterSeconds)
        }
        let exponent = max(0, attemptCount - 1)
        let raw = min(maxDelay, baseDelay * pow(2.0, Double(min(exponent, 10))))
        let maxJitter = raw * jitterFraction
        let jitter = maxJitter > 0 ? jitterProvider(0...maxJitter) : 0
        return min(maxDelay, raw + max(0, jitter))
    }
}

// MARK: - Persistent Send Task & Queue Models

enum NotionSendTaskStatus: String, Codable, Equatable, Sendable {
    case pending = "pending"
    case sending = "sending"
    case sent = "sent"
    case needsAction = "needs_action"
    case unconfirmed = "unconfirmed"
    case cancelled = "cancelled"

    var displayText: String {
        switch self {
        case .pending: tr("待发送")
        case .sending: tr("发送中")
        case .sent: tr("已发送")
        case .needsAction: tr("需要处理")
        case .unconfirmed: tr("待确认（结果未知）")
        case .cancelled: tr("已取消")
        }
    }

    var isActiveOrUnreconciled: Bool {
        switch self {
        case .pending, .sending, .unconfirmed: true
        case .sent, .needsAction, .cancelled: false
        }
    }
}

enum NotionQueuePauseReason: Codable, Equatable, Sendable {
    case authRequired(message: String)
    case awaitingUserResumeAfterReconnect(message: String)
    case keychainError(message: String)

    var message: String {
        switch self {
        case let .authRequired(m), let .awaitingUserResumeAfterReconnect(m), let .keychainError(m):
            return m
        }
    }
}

struct NotionSendTask: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let noteID: UUID
    let noteContentHash: String
    let targetDataSourceID: String
    let targetTitle: String
    let requestSnapshot: NotionDatabasePageCreateRequest
    let localIDPropertyID: String?
    var status: NotionSendTaskStatus
    var attemptCount: Int
    var preWriteFailureCount: Int
    var nextAttemptAt: Date?
    var rateLimitedUntil: Date?
    var lastError: String?
    var remotePageID: String?
    var remotePageURL: String?
    let createdAt: Date
    var updatedAt: Date
    var unconfirmedAt: Date?
    var cancelRequestedDuringSend: Bool
    var noteDeletedLocally: Bool
    var reconcileBlockedReason: String?

    init(id: UUID = UUID(),
         noteID: UUID,
         noteContentHash: String,
         targetDataSourceID: String,
         targetTitle: String,
         requestSnapshot: NotionDatabasePageCreateRequest,
         localIDPropertyID: String?,
         status: NotionSendTaskStatus = .pending,
         attemptCount: Int = 0,
         preWriteFailureCount: Int = 0,
         nextAttemptAt: Date? = nil,
         rateLimitedUntil: Date? = nil,
         lastError: String? = nil,
         remotePageID: String? = nil,
         remotePageURL: String? = nil,
         createdAt: Date = Date(),
         updatedAt: Date = Date(),
         unconfirmedAt: Date? = nil,
         cancelRequestedDuringSend: Bool = false,
         noteDeletedLocally: Bool = false,
         reconcileBlockedReason: String? = nil) {
        self.id = id
        self.noteID = noteID
        self.noteContentHash = noteContentHash
        self.targetDataSourceID = targetDataSourceID
        self.targetTitle = targetTitle
        self.requestSnapshot = requestSnapshot
        self.localIDPropertyID = localIDPropertyID
        self.status = status
        self.attemptCount = attemptCount
        self.preWriteFailureCount = preWriteFailureCount
        self.nextAttemptAt = nextAttemptAt
        self.rateLimitedUntil = rateLimitedUntil
        self.lastError = lastError
        self.remotePageID = remotePageID
        self.remotePageURL = remotePageURL
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.unconfirmedAt = unconfirmedAt
        self.cancelRequestedDuringSend = cancelRequestedDuringSend
        self.noteDeletedLocally = noteDeletedLocally
        self.reconcileBlockedReason = reconcileBlockedReason
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        noteID = try c.decode(UUID.self, forKey: .noteID)
        noteContentHash = try c.decode(String.self, forKey: .noteContentHash)
        targetDataSourceID = try c.decode(String.self, forKey: .targetDataSourceID)
        targetTitle = try c.decode(String.self, forKey: .targetTitle)
        requestSnapshot = try c.decode(NotionDatabasePageCreateRequest.self, forKey: .requestSnapshot)
        localIDPropertyID = try c.decodeIfPresent(String.self, forKey: .localIDPropertyID)
        status = try c.decode(NotionSendTaskStatus.self, forKey: .status)
        attemptCount = try c.decode(Int.self, forKey: .attemptCount)
        preWriteFailureCount = try c.decodeIfPresent(Int.self, forKey: .preWriteFailureCount) ?? 0
        nextAttemptAt = try c.decodeIfPresent(Date.self, forKey: .nextAttemptAt)
        rateLimitedUntil = try c.decodeIfPresent(Date.self, forKey: .rateLimitedUntil)
        lastError = try c.decodeIfPresent(String.self, forKey: .lastError)
        remotePageID = try c.decodeIfPresent(String.self, forKey: .remotePageID)
        remotePageURL = try c.decodeIfPresent(String.self, forKey: .remotePageURL)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        unconfirmedAt = try c.decodeIfPresent(Date.self, forKey: .unconfirmedAt)
        cancelRequestedDuringSend = try c.decodeIfPresent(Bool.self, forKey: .cancelRequestedDuringSend) ?? false
        noteDeletedLocally = try c.decodeIfPresent(Bool.self, forKey: .noteDeletedLocally) ?? false
        reconcileBlockedReason = try c.decodeIfPresent(String.self, forKey: .reconcileBlockedReason)
    }
}

private struct NotionQueuePayload: Codable {
    var version: Int = 1
    var pauseReason: NotionQueuePauseReason?
    var rateLimitedUntil: Date?
    var tasks: [NotionSendTask]
}

private struct NotionQueueVersionProbe: Decodable {
    let version: Int
}

/// Persists Notion send tasks separately from `notes.json` using atomic writes.
/// Structurally stores NO tokens, NO credentials, and NO local file paths.
@MainActor
final class NotionSendQueueStore {
    static let currentVersion = 1

    enum LoadIssue: Equatable, Sendable {
        case corruptData(backupURL: URL)
        case unsupportedVersion(Int, backupURL: URL)

        var message: String {
            switch self {
            case let .corruptData(url):
                tr("发送队列文件损坏，已备份至 \(url.lastPathComponent)，当前以空队列继续（本地笔记未受影响）。")
            case let .unsupportedVersion(ver, url):
                tr("发送队列版本（v\(ver)）不受支持，已备份至 \(url.lastPathComponent)，当前以空队列继续（本地笔记未受影响）。")
            }
        }
    }

    let storageURL: URL
    private(set) var tasks: [NotionSendTask] = []
    private(set) var pauseReason: NotionQueuePauseReason?
    private(set) var rateLimitedUntil: Date?
    private(set) var lastLoadIssue: LoadIssue?
    private(set) var lastSaveError: String?
    private(set) var hasUnpersistedPostSendState: Bool = false
    private var observers: [@MainActor () -> Void] = []

    static func defaultStorageURL(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let custom = environment["DDREADER_NOTION_QUEUE_PATH"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !custom.isEmpty {
            return URL(fileURLWithPath: custom)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("DDReader/notion-send-queue.json")
    }

    init(storageURL: URL = NotionSendQueueStore.defaultStorageURL()) {
        self.storageURL = storageURL
    }

    func addObserver(_ observer: @escaping @MainActor () -> Void) {
        observers.append(observer)
    }

    private func notifyChange() {
        for obs in observers { obs() }
    }

    /// Loads persisted queue and immediately converts any leftover `.sending` task to `.unconfirmed`
    /// so no interrupted write is ever blindly resent after restart.
    @discardableResult
    func load(now: Date = Date()) -> [NotionSendTask] {
        lastLoadIssue = nil
        guard FileManager.default.fileExists(atPath: storageURL.path) else {
            tasks = []
            pauseReason = nil
            rateLimitedUntil = nil
            lastSaveError = nil
            hasUnpersistedPostSendState = false
            notifyChange()
            return []
        }

        do {
            let data = try Data(contentsOf: storageURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            if let probe = try? decoder.decode(NotionQueueVersionProbe.self, from: data),
               probe.version != Self.currentVersion {
                let backup = backupCorruptFile()
                lastLoadIssue = .unsupportedVersion(probe.version, backupURL: backup)
                tasks = []
                pauseReason = nil
                rateLimitedUntil = nil
                notifyChange()
                return []
            }
            let payload = try decoder.decode(NotionQueuePayload.self, from: data)
            guard payload.version == Self.currentVersion else {
                let backup = backupCorruptFile()
                lastLoadIssue = .unsupportedVersion(payload.version, backupURL: backup)
                tasks = []
                pauseReason = nil
                rateLimitedUntil = nil
                notifyChange()
                return []
            }
            var loaded = payload.tasks
            var convertedSending: [NotionSendTask] = []
            for idx in loaded.indices where loaded[idx].status == .sending {
                loaded[idx].status = .unconfirmed
                loaded[idx].unconfirmedAt = loaded[idx].unconfirmedAt ?? now
                loaded[idx].updatedAt = now
                loaded[idx].lastError = tr("上次发送尚未确认结果即已退出，需先核对远端状态，禁止自动重发。")
                if loaded[idx].localIDPropertyID == nil {
                    loaded[idx].reconcileBlockedReason = tr("未映射 Local ID 列，无法自动核对；请在 Notion 中查看后手动确认。")
                }
                convertedSending.append(loaded[idx])
            }
            tasks = loaded
            pauseReason = payload.pauseReason
            rateLimitedUntil = payload.rateLimitedUntil
            if !convertedSending.isEmpty {
                do {
                    try saveNow()
                } catch {
                    hasUnpersistedPostSendState = true
                }
            }
            notifyChange()
            return convertedSending
        } catch {
            let backup = backupCorruptFile()
            lastLoadIssue = .corruptData(backupURL: backup)
            tasks = []
            pauseReason = nil
            rateLimitedUntil = nil
            notifyChange()
            return []
        }
    }

    func saveNow() throws {
        do {
            let dir = storageURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let payload = NotionQueuePayload(
                version: Self.currentVersion,
                pauseReason: pauseReason,
                rateLimitedUntil: rateLimitedUntil,
                tasks: tasks
            )
            let data = try encoder.encode(payload)
            try data.write(to: storageURL, options: .atomic)
            lastSaveError = nil
            hasUnpersistedPostSendState = false
        } catch {
            lastSaveError = tr("无法写入发送队列文件（\(error.localizedDescription)），本地笔记未受影响。")
            notifyChange()
            throw error
        }
    }

    private func backupCorruptFile() -> URL {
        let fm = FileManager.default
        let basePath = storageURL.path + ".corrupt"
        var backupURL = URL(fileURLWithPath: basePath)
        if fm.fileExists(atPath: backupURL.path) {
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyyMMdd-HHmmss"
            let stamp = formatter.string(from: Date())
            var candidate = URL(fileURLWithPath: "\(basePath)-\(stamp)")
            var suffix = 2
            while fm.fileExists(atPath: candidate.path) {
                candidate = URL(fileURLWithPath: "\(basePath)-\(stamp)-\(suffix)")
                suffix += 1
            }
            backupURL = candidate
        }
        if (try? fm.moveItem(at: storageURL, to: backupURL)) == nil {
            try? fm.copyItem(at: storageURL, to: backupURL)
        }
        return backupURL
    }

    func upsert(_ task: NotionSendTask) throws {
        let previousTasks = tasks
        if let idx = tasks.firstIndex(where: { $0.id == task.id }) {
            tasks[idx] = task
        } else {
            tasks.append(task)
        }
        do {
            try saveNow()
            notifyChange()
        } catch {
            tasks = previousTasks
            notifyChange()
            throw error
        }
    }

    func update(taskID: UUID, rollbackOnFailure: Bool = true, _ mutate: (inout NotionSendTask) -> Void) throws -> NotionSendTask? {
        guard let idx = tasks.firstIndex(where: { $0.id == taskID }) else { return nil }
        let previousTasks = tasks
        mutate(&tasks[idx])
        let updated = tasks[idx]
        do {
            try saveNow()
            notifyChange()
            return updated
        } catch {
            if rollbackOnFailure {
                tasks = previousTasks
            } else {
                hasUnpersistedPostSendState = true
            }
            notifyChange()
            throw error
        }
    }

    /// Updates a task after `.sending` has already been dispatched. Never rolls back in-memory
    /// post-send state (to avoid duplicate retries), and records persistence failure clearly.
    @discardableResult
    func updatePostSend(taskID: UUID, _ mutate: (inout NotionSendTask) -> Void) -> (task: NotionSendTask?, saveError: Error?) {
        do {
            let t = try update(taskID: taskID, rollbackOnFailure: false, mutate)
            return (t, nil)
        } catch {
            return (task(for: taskID), error)
        }
    }

    func setPauseReason(_ reason: NotionQueuePauseReason?) {
        guard pauseReason != reason else { return }
        pauseReason = reason
        do {
            try saveNow()
        } catch {
            // Keep safety pause active in memory even when disk fails.
        }
        notifyChange()
    }

    func recordRateLimitDeadline(_ date: Date) {
        if let existing = rateLimitedUntil, existing >= date {
            return
        }
        rateLimitedUntil = date
        do {
            try saveNow()
        } catch {
            // Keep safety deadline active in memory even when disk fails.
        }
        notifyChange()
    }

    func clearExpiredRateLimitDeadline(now: Date) {
        guard let existing = rateLimitedUntil, existing <= now else { return }
        rateLimitedUntil = nil
        do {
            try saveNow()
        } catch {
            // Non-fatal: already expired; lastSaveError remains visible if disk is still unwritable.
        }
        notifyChange()
    }

    @discardableResult
    func retryPersist() -> Bool {
        do {
            try saveNow()
            notifyChange()
            return true
        } catch {
            return false
        }
    }

    func task(for id: UUID) -> NotionSendTask? {
        tasks.first(where: { $0.id == id })
    }

    func activeOrSentTask(forNoteID noteID: UUID) -> NotionSendTask? {
        if let active = tasks.last(where: { $0.noteID == noteID && ($0.status == .sending || $0.status == .unconfirmed || $0.status == .pending) }) {
            return active
        }
        if let sent = tasks.last(where: { $0.noteID == noteID && $0.status == .sent }) {
            return sent
        }
        return tasks.last(where: { $0.noteID == noteID })
    }

    func blockingTaskForNewEnqueue(noteID: UUID) -> NotionSendTask? {
        tasks.first(where: {
            $0.noteID == noteID && ($0.status == .pending || $0.status == .sending || $0.status == .unconfirmed || $0.status == .sent)
        })
    }

    var unfinishedCount: Int {
        tasks.filter { $0.status == .pending || $0.status == .sending || $0.status == .unconfirmed || $0.status == .needsAction }.count
    }
}
