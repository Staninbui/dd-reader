import Foundation
import os

enum SnapshotKind: String, Codable, Equatable, Sendable {
    case daily
    case preRestore
}

enum SnapshotDisplayKind: Equatable, Sendable {
    case daily
    case weekly
    case preRestore
}

struct BackupManifest: Codable, Equatable, Sendable {
    var version: Int = 1
    let kind: SnapshotKind
    let day: String
    let createdAt: Date
    let files: [String]
    let noteCount: Int?
    let highlightCount: Int?
    let wordCount: Int?
    let termCount: Int?
    let historyCount: Int?
    let libraryCount: Int?
    var pageItemCount: Int? = nil
}

struct BackupSnapshot: Equatable, Sendable {
    let url: URL
    let manifest: BackupManifest
}

enum BackupRetention {
    private struct WeekKey: Hashable, Comparable {
        let year: Int
        let week: Int

        static func < (lhs: WeekKey, rhs: WeekKey) -> Bool {
            if lhs.year != rhs.year { return lhs.year < rhs.year }
            return lhs.week < rhs.week
        }
    }

    nonisolated static func isoCalendar(from calendar: Calendar) -> Calendar {
        var iso = Calendar(identifier: .iso8601)
        iso.timeZone = calendar.timeZone
        return iso
    }

    nonisolated static func isValidDayString(_ value: String) -> Bool {
        guard value.count == 10,
              value.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil else {
            return false
        }
        var cal = Calendar(identifier: .iso8601)
        cal.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        return parseDay(value, calendar: cal) != nil
    }

    nonisolated static func dayString(from date: Date, calendar: Calendar) -> String {
        let iso = isoCalendar(from: calendar)
        let comps = iso.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 0, comps.month ?? 0, comps.day ?? 0)
    }

    nonisolated static func parseDay(_ value: String, calendar: Calendar) -> Date? {
        guard value.count == 10,
              value.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil else {
            return nil
        }
        let parts = value.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]) else {
            return nil
        }
        let iso = isoCalendar(from: calendar)
        var comps = DateComponents()
        comps.calendar = iso
        comps.timeZone = iso.timeZone
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = 12
        guard let date = iso.date(from: comps) else { return nil }
        return dayString(from: date, calendar: iso) == value ? iso.startOfDay(for: date) : nil
    }

    nonisolated static func isWithinDailyWindow(
        day: String,
        referenceDay: String,
        dailyLimit: Int = 14,
        calendar: Calendar
    ) -> Bool {
        let iso = isoCalendar(from: calendar)
        guard let d = parseDay(day, calendar: iso),
              let ref = parseDay(referenceDay, calendar: iso),
              let delta = iso.dateComponents([.day], from: d, to: ref).day else {
            return false
        }
        return delta >= 0 && delta < dailyLimit
    }

    nonisolated static func snapshotsToDelete(
        dailyDays: [String],
        referenceDay: String,
        dailyLimit: Int = 14,
        weeklyLimit: Int = 8,
        calendar: Calendar
    ) -> [String] {
        let iso = isoCalendar(from: calendar)
        var parsedByDay: [String: Date] = [:]
        for day in dailyDays {
            if let date = parseDay(day, calendar: iso) {
                parsedByDay[day] = date
            }
        }
        guard !parsedByDay.isEmpty else { return [] }

        let refCandidates = [parseDay(referenceDay, calendar: iso)].compactMap { $0 } + parsedByDay.values
        guard let effectiveReference = refCandidates.max() else { return [] }

        var keptDays: Set<String> = []
        var coveredWeeks: Set<WeekKey> = []
        var olderCandidates: [(day: String, date: Date, week: WeekKey)] = []

        for (day, date) in parsedByDay {
            let daysAgo = iso.dateComponents([.day], from: date, to: effectiveReference).day ?? Int.max
            let comps = iso.dateComponents([.yearForWeekOfYear, .weekOfYear], from: date)
            let week = WeekKey(year: comps.yearForWeekOfYear ?? 0, week: comps.weekOfYear ?? 0)
            if daysAgo >= 0 && daysAgo < dailyLimit {
                keptDays.insert(day)
                coveredWeeks.insert(week)
            } else if daysAgo >= dailyLimit {
                olderCandidates.append((day, date, week))
            }
        }

        var latestByWeek: [WeekKey: (day: String, date: Date)] = [:]
        for item in olderCandidates where !coveredWeeks.contains(item.week) {
            if let existing = latestByWeek[item.week] {
                if item.date > existing.date || (item.date == existing.date && item.day > existing.day) {
                    latestByWeek[item.week] = (item.day, item.date)
                }
            } else {
                latestByWeek[item.week] = (item.day, item.date)
            }
        }

        for week in latestByWeek.keys.sorted(by: >).prefix(max(0, weeklyLimit)) {
            if let winner = latestByWeek[week] {
                keptDays.insert(winner.day)
            }
        }

        return parsedByDay.keys.filter { !keptDays.contains($0) }.sorted()
    }
}

private enum RestorePhase: String, Codable, Equatable, Sendable {
    case preparing
    case committing
}

private struct RestoreTarget: Codable, Equatable, Sendable {
    let key: String
    let livePath: String
    let stagedFilename: String?
    let deleteIfMissingInBackup: Bool
}

private struct RestoreTransaction: Codable, Equatable, Sendable {
    var version: Int = 1
    var phase: RestorePhase
    let snapshotName: String
    let preRestoreSnapshotName: String?
    let targets: [RestoreTarget]
}

private struct RestoreWriteLock: Codable, Equatable, Sendable {
    var version: Int = 1
    let preRestoreSnapshotName: String?
    let isIncompleteRecovery: Bool
    let createdAt: Date
}

@MainActor
final class BackupManager {
    private enum BackupOutcome: Sendable {
        case succeeded(day: String, createdAt: Date)
        case failed(day: String)
    }

    private struct SnapshotCapture: Sendable {
        let day: String
        let createdAt: Date
        let backupDirectory: URL
        let calendar: Calendar
        let notesData: Data?
        let vocabularyData: Data?
        let journalData: Data?
        let historyData: Data?
        let libraryData: Data?
    }

    private enum RestoreControlFailure: Error {
        case simulatedCrash(Error)
        case targetIOError(index: Int, replacedCount: Int, underlying: Error)
    }

    enum BackupError: LocalizedError, Equatable {
        case restoreFailed
        case restoreFailedRolledBack
        case restorePartiallyFailed(preRestoreSnapshotName: String?)
        case restoreIncompleteWriteStopped(preRestoreSnapshotName: String?)
        case folderOpenFailed

        var errorDescription: String? {
            switch self {
            case .restoreFailed:
                tr("恢复失败，当前数据未被改动。请检查备份文件夹权限或磁盘空间。")
            case .restoreFailedRolledBack:
                tr("恢复失败，已回退到恢复前的数据。请检查文件权限或磁盘空间。")
            case let .restorePartiallyFailed(snapshotName):
                if let snapshotName, !snapshotName.isEmpty {
                    tr("恢复中途失败，部分文件未能回退，已停止写入以保护数据。恢复前的备份已保存在「\(snapshotName)」，请检查磁盘空间或文件权限后在「备份与恢复」中处理。")
                } else {
                    tr("恢复中途失败，部分文件未能完成，已停止写入以保护数据。请检查磁盘空间或文件权限后，在「备份与恢复」中从「恢复前备份」恢复。")
                }
            case let .restoreIncompleteWriteStopped(snapshotName):
                if let snapshotName, !snapshotName.isEmpty {
                    tr("上次恢复未能完成，已停止写入以保护数据。恢复前的备份已保存在「\(snapshotName)」，请检查文件权限或磁盘空间后在「备份与恢复」中处理。")
                } else {
                    tr("上次恢复未能完成，已停止写入以保护数据。请检查文件权限或磁盘空间后，在「备份与恢复」中重新恢复。")
                }
            case .folderOpenFailed:
                tr("无法打开备份文件夹，请检查文件夹权限。")
            }
        }
    }

    nonisolated static let notesFilename = "notes.json"
    nonisolated static let vocabularyFilename = "vocabulary.json"
    nonisolated static let journalFilename = "vocabulary-recent.jsonl"
    nonisolated static let historyFilename = "reading-history.json"
    nonisolated static let libraryFilename = "library.json"
    nonisolated static let manifestFilename = "manifest.json"
    private nonisolated static let stagingDirName = ".staging"
    private nonisolated static let restoreTxDirName = ".restore-tx"
    private nonisolated static let pendingTxFilename = "pending.json"
    private nonisolated static let stagedTxDirName = "staged"
    private nonisolated static let writeLockFilename = ".restore-write-lock.json"

    static func defaultBackupDirectory(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        if let custom = environment["DDREADER_BACKUP_DIR"], !custom.isEmpty {
            return URL(fileURLWithPath: custom, isDirectory: true)
        }
        for key in ["DDREADER_NOTES_PATH", "DDREADER_VOCABULARY_PATH", "DDREADER_HISTORY_PATH", "DDREADER_LIBRARY_PATH"] {
            if let path = environment[key], !path.isEmpty {
                return URL(fileURLWithPath: path)
                    .deletingLastPathComponent()
                    .appendingPathComponent("backups", isDirectory: true)
            }
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("DDReader/backups", isDirectory: true)
    }

    let backupDirectory: URL
    let notesURL: URL
    let vocabularyURL: URL
    let journalURL: URL
    let historyURL: URL
    let libraryURL: URL
    let calendar: Calendar
    private let now: () -> Date

    private(set) var lastBackupDate: Date?
    private(set) var lastErrorMessage: String?
    private(set) var isWriteLocked = false
    var onErrorNotice: ((String) -> Void)?
    var onWriteBlocked: ((String) -> Void)?
    var onStateChange: (() -> Void)?
    var isRestoring = false
    var onRestorePrepareCompletedForTesting: (() throws -> Void)?
    var onRestoreCommitStepForTesting: ((Int) throws -> Void)?

    private var writeLockURL: URL {
        backupDirectory.appendingPathComponent(Self.writeLockFilename)
    }

    func allowStoreWrite() -> Bool {
        guard !isWriteLocked else {
            if let message = lastErrorMessage {
                onWriteBlocked?(message)
            }
            return false
        }
        return true
    }

    private let queue = DispatchQueue(label: "DDReader.backup", qos: .utility)
    private let pendingOutcomes = OSAllocatedUnfairLock<[BackupOutcome]>(initialState: [])
    private var inFlightDay: String?
    private var completedDay: String?
    private var failedAttemptDay: String?

    init(
        backupDirectory: URL = BackupManager.defaultBackupDirectory(),
        notesURL: URL = NoteStore.defaultStorageURL(),
        vocabularyURL: URL = VocabularyStore.defaultStorageURL(),
        historyURL: URL = ReadingHistory.defaultStorageURL(),
        libraryURL: URL = LibraryStore.defaultStorageURL(),
        calendar: Calendar = .current,
        now: @escaping () -> Date = { Date() }
    ) {
        self.backupDirectory = backupDirectory
        self.notesURL = notesURL
        self.vocabularyURL = vocabularyURL
        self.journalURL = VocabularyJournal(beside: vocabularyURL).url
        self.historyURL = historyURL
        self.libraryURL = libraryURL
        self.calendar = BackupRetention.isoCalendar(from: calendar)
        self.now = now
        refreshStateFromDisk()
    }

    var hasPendingCommitTransaction: Bool {
        let pendingURL = backupDirectory
            .appendingPathComponent(Self.restoreTxDirName, isDirectory: true)
            .appendingPathComponent(Self.pendingTxFilename)
        guard let data = try? Data(contentsOf: pendingURL),
              let tx = try? Self.decoder().decode(RestoreTransaction.self, from: data) else {
            return false
        }
        return tx.phase == .committing
    }

    func refreshStateFromDisk() {
        let snapshots = listSnapshots()
        lastBackupDate = snapshots.map(\.manifest.createdAt).max()
        let today = BackupRetention.dayString(from: now(), calendar: calendar)
        let todayURL = backupDirectory.appendingPathComponent(today, isDirectory: true)
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: todayURL.path, isDirectory: &isDir), isDir.boolValue {
            completedDay = today
        } else if completedDay == today {
            completedDay = nil
        }
    }

    func backupIfNeededBeforeMutation() {
        guard !isRestoring, !isWriteLocked else { return }
        let currentNow = now()
        let today = BackupRetention.dayString(from: currentNow, calendar: calendar)
        guard inFlightDay != today, completedDay != today, failedAttemptDay != today else { return }

        let fm = FileManager.default
        let todayDir = backupDirectory.appendingPathComponent(today, isDirectory: true)
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: todayDir.path, isDirectory: &isDir), isDir.boolValue {
            completedDay = today
            return
        }

        let notesData = fm.fileExists(atPath: notesURL.path) ? try? Data(contentsOf: notesURL) : nil
        let vocabData = fm.fileExists(atPath: vocabularyURL.path) ? try? Data(contentsOf: vocabularyURL) : nil
        let journalData = fm.fileExists(atPath: journalURL.path) ? try? Data(contentsOf: journalURL) : nil
        let historyData = fm.fileExists(atPath: historyURL.path) ? try? Data(contentsOf: historyURL) : nil
        let libraryData = fm.fileExists(atPath: libraryURL.path) ? try? Data(contentsOf: libraryURL) : nil

        guard notesData != nil || vocabData != nil || journalData != nil || historyData != nil || libraryData != nil else {
            return
        }

        inFlightDay = today
        let capture = SnapshotCapture(
            day: today,
            createdAt: currentNow,
            backupDirectory: backupDirectory,
            calendar: calendar,
            notesData: notesData,
            vocabularyData: vocabData,
            journalData: journalData,
            historyData: historyData,
            libraryData: libraryData
        )

        queue.async { [weak self] in
            let outcome = Self.performDailyBackup(capture)
            guard let self else { return }
            self.pendingOutcomes.withLock { $0.append(outcome) }
            DispatchQueue.main.async { [weak self] in
                self?.applyPendingOutcomeIfNeeded()
            }
        }
    }

    func flush() {
        queue.sync {}
        applyPendingOutcomeIfNeeded()
    }

    func listSnapshots() -> [BackupSnapshot] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: backupDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let decoder = Self.decoder()
        var snapshots: [BackupSnapshot] = []
        for url in items {
            let name = url.lastPathComponent
            if name.hasPrefix(".") { continue }
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            let manifestURL = url.appendingPathComponent(Self.manifestFilename)
            guard let data = try? Data(contentsOf: manifestURL),
                  let manifest = try? decoder.decode(BackupManifest.self, from: data) else {
                continue
            }
            snapshots.append(BackupSnapshot(url: url, manifest: manifest))
        }

        return snapshots.sorted { lhs, rhs in
            if lhs.manifest.createdAt != rhs.manifest.createdAt {
                return lhs.manifest.createdAt > rhs.manifest.createdAt
            }
            return lhs.url.lastPathComponent > rhs.url.lastPathComponent
        }
    }

    func displayKind(for snapshot: BackupSnapshot, among snapshots: [BackupSnapshot]? = nil) -> SnapshotDisplayKind {
        if snapshot.manifest.kind == .preRestore {
            return .preRestore
        }
        let all = snapshots ?? listSnapshots()
        let dailyDays = all.filter { $0.manifest.kind == .daily }.map(\.manifest.day)
        let todayDay = BackupRetention.dayString(from: now(), calendar: calendar)
        let effectiveReference = ([todayDay] + dailyDays)
            .filter { BackupRetention.isValidDayString($0) }
            .max() ?? todayDay
        return BackupRetention.isWithinDailyWindow(
            day: snapshot.manifest.day,
            referenceDay: effectiveReference,
            dailyLimit: 14,
            calendar: calendar
        ) ? .daily : .weekly
    }

    func ensureBackupDirectoryExists() throws {
        try FileManager.default.createDirectory(at: backupDirectory, withIntermediateDirectories: true)
    }

    func validateSnapshotForRestore(_ snapshot: BackupSnapshot) throws {
        let fm = FileManager.default
        var snapshotIsDir: ObjCBool = false
        guard fm.fileExists(atPath: snapshot.url.path, isDirectory: &snapshotIsDir),
              snapshotIsDir.boolValue else {
            throw BackupError.restoreFailed
        }

        let manifestURL = snapshot.url.appendingPathComponent(Self.manifestFilename)
        guard Self.isRegularReadableNonEmptyFile(at: manifestURL),
              let manifestData = try? Data(contentsOf: manifestURL),
              let diskManifest = try? Self.decoder().decode(BackupManifest.self, from: manifestData),
              Set(diskManifest.files) == Set(snapshot.manifest.files) else {
            throw BackupError.restoreFailed
        }

        for filename in snapshot.manifest.files {
            guard Self.isSafeSnapshotFilename(filename) else {
                throw BackupError.restoreFailed
            }
            let fileURL = snapshot.url.appendingPathComponent(filename)
            guard Self.isRegularReadableNonEmptyFile(at: fileURL) else {
                throw BackupError.restoreFailed
            }
        }
    }

    func restore(snapshot: BackupSnapshot) throws {
        try validateSnapshotForRestore(snapshot)

        let fm = FileManager.default
        Self.cleanOrphanedStaging(in: backupDirectory)

        // 1. Pre-restore snapshot of current live data via atomic staging.
        let preRestore: (name: String, capture: SnapshotCapture)
        do {
            preRestore = try createPreRestoreSnapshot()
        } catch let backupError as BackupError {
            throw backupError
        } catch {
            throw BackupError.restoreFailed
        }

        // 2. Phase 1 — .preparing
        let txDir = backupDirectory.appendingPathComponent(Self.restoreTxDirName, isDirectory: true)
        let stagedDir = txDir.appendingPathComponent(Self.stagedTxDirName, isDirectory: true)
        let pendingURL = txDir.appendingPathComponent(Self.pendingTxFilename)

        var txTargets: [RestoreTarget] = []
        do {
            if fm.fileExists(atPath: txDir.path) {
                try fm.removeItem(at: txDir)
            }
            try fm.createDirectory(at: stagedDir, withIntermediateDirectories: true)

            let trackedSpecs: [(key: String, liveURL: URL, filename: String)] = [
                ("notes", notesURL, Self.notesFilename),
                ("vocabulary", vocabularyURL, Self.vocabularyFilename),
                ("vocabularyJournal", journalURL, Self.journalFilename),
                ("history", historyURL, Self.historyFilename),
                ("library", libraryURL, Self.libraryFilename)
            ]

            var targets: [RestoreTarget] = []
            for spec in trackedSpecs {
                let sourceURL = snapshot.url.appendingPathComponent(spec.filename)
                let stagedFilename: String?
                if snapshot.manifest.files.contains(spec.filename) {
                    let destinationURL = stagedDir.appendingPathComponent(spec.filename)
                    try fm.copyItem(at: sourceURL, to: destinationURL)
                    stagedFilename = spec.filename
                } else {
                    stagedFilename = nil
                }
                targets.append(RestoreTarget(
                    key: spec.key,
                    livePath: spec.liveURL.path,
                    stagedFilename: stagedFilename,
                    deleteIfMissingInBackup: true
                ))
            }
            txTargets = targets

            // Pre-validate all staged files and live parent directories before committing.
            for target in targets {
                if let stagedFilename = target.stagedFilename {
                    let stagedURL = stagedDir.appendingPathComponent(stagedFilename)
                    _ = try Data(contentsOf: stagedURL)
                }
                let liveParent = URL(fileURLWithPath: target.livePath).deletingLastPathComponent()
                try fm.createDirectory(at: liveParent, withIntermediateDirectories: true)
                var parentIsDir: ObjCBool = false
                guard fm.fileExists(atPath: liveParent.path, isDirectory: &parentIsDir),
                      parentIsDir.boolValue,
                      fm.isWritableFile(atPath: liveParent.path) else {
                    throw BackupError.restoreFailed
                }
            }

            var tx = RestoreTransaction(
                phase: .preparing,
                snapshotName: snapshot.url.lastPathComponent,
                preRestoreSnapshotName: preRestore.name,
                targets: targets
            )
            try Self.encoder().encode(tx).write(to: pendingURL, options: .atomic)

            if let onPrepareCompleted = onRestorePrepareCompletedForTesting {
                do {
                    try onPrepareCompleted()
                } catch {
                    throw RestoreControlFailure.simulatedCrash(error)
                }
            }

            // 3. Phase 2 — .committing
            tx.phase = .committing
            try Self.encoder().encode(tx).write(to: pendingURL, options: .atomic)

            try applyTargets(tx.targets, stagedDir: stagedDir, onStep: onRestoreCommitStepForTesting)

            // 4. Phase 3 — .done
            removeRestoreTxDirectory(txDir, pendingURL: pendingURL)
            clearWriteLock()
            failedAttemptDay = nil
            lastErrorMessage = nil
            refreshStateFromDisk()
            onStateChange?()
        } catch let RestoreControlFailure.simulatedCrash(crashError) {
            // Simulate abrupt process death (SIGKILL/power loss): leave .restore-tx untouched on disk
            // so launch-time recoverIncompleteRestoreIfNeeded() can verify crash recovery.
            throw crashError
        } catch let RestoreControlFailure.targetIOError(failedIndex, replacedCount, _) {
            let failedTarget = txTargets[failedIndex]
            let failedUntouched = diskMatches(
                target: failedTarget,
                expected: originalData(for: failedTarget.key, in: preRestore.capture)
            )
            if replacedCount == 0 && failedUntouched {
                removeRestoreTxDirectory(txDir, pendingURL: pendingURL)
                refreshStateFromDisk()
                onStateChange?()
                throw BackupError.restoreFailed
            }

            let rolledBackCleanly = rollbackTargets(txTargets[0...failedIndex], from: preRestore.capture)
            removeRestoreTxDirectory(txDir, pendingURL: pendingURL)
            if rolledBackCleanly {
                refreshStateFromDisk()
                onStateChange?()
                throw BackupError.restoreFailedRolledBack
            } else {
                let err = BackupError.restorePartiallyFailed(preRestoreSnapshotName: preRestore.name)
                engageWriteLock(
                    preRestoreSnapshotName: preRestore.name,
                    isIncompleteRecovery: false,
                    message: err.localizedDescription
                )
                refreshStateFromDisk()
                onStateChange?()
                throw err
            }
        } catch let backupError as BackupError {
            removeRestoreTxDirectory(txDir, pendingURL: pendingURL)
            refreshStateFromDisk()
            onStateChange?()
            throw backupError
        } catch {
            removeRestoreTxDirectory(txDir, pendingURL: pendingURL)
            refreshStateFromDisk()
            onStateChange?()
            throw BackupError.restoreFailed
        }
    }

    func recoverIncompleteRestoreIfNeeded() {
        let fm = FileManager.default
        Self.cleanOrphanedStaging(in: backupDirectory)

        let txDir = backupDirectory.appendingPathComponent(Self.restoreTxDirName, isDirectory: true)
        if fm.fileExists(atPath: txDir.path) {
            let pendingURL = txDir.appendingPathComponent(Self.pendingTxFilename)
            let stagedDir = txDir.appendingPathComponent(Self.stagedTxDirName, isDirectory: true)

            if let data = try? Data(contentsOf: pendingURL),
               let tx = try? Self.decoder().decode(RestoreTransaction.self, from: data) {
                switch tx.phase {
                case .preparing:
                    try? fm.removeItem(at: txDir)
                case .committing:
                    do {
                        try applyTargets(tx.targets, stagedDir: stagedDir, onStep: nil)
                        removeRestoreTxDirectory(txDir, pendingURL: pendingURL)
                        clearWriteLock()
                        failedAttemptDay = nil
                        lastErrorMessage = nil
                    } catch {
                        // Do not keep `.restore-tx` around to silently overwrite live files on a later launch;
                        // remove it and engage the persistent fail-closed write lock until the user explicitly
                        // resolves it in Backup & Restore (which always snapshots current data before restoring).
                        removeRestoreTxDirectory(txDir, pendingURL: pendingURL)
                        let msg = BackupError.restoreIncompleteWriteStopped(
                            preRestoreSnapshotName: tx.preRestoreSnapshotName
                        ).localizedDescription
                        engageWriteLock(
                            preRestoreSnapshotName: tx.preRestoreSnapshotName,
                            isIncompleteRecovery: true,
                            message: msg
                        )
                    }
                }
            } else {
                try? fm.removeItem(at: txDir)
            }
        }

        // Restore persisted fail-closed write lock if an earlier partial rollback or recovery failure was not resolved.
        if !isWriteLocked,
           let lockData = try? Data(contentsOf: writeLockURL),
           let lock = try? Self.decoder().decode(RestoreWriteLock.self, from: lockData) {
            isWriteLocked = true
            let err: BackupError = lock.isIncompleteRecovery
                ? .restoreIncompleteWriteStopped(preRestoreSnapshotName: lock.preRestoreSnapshotName)
                : .restorePartiallyFailed(preRestoreSnapshotName: lock.preRestoreSnapshotName)
            let msg = err.localizedDescription
            lastErrorMessage = msg
            onErrorNotice?(msg)
        }

        refreshStateFromDisk()
        onStateChange?()
    }

    private func engageWriteLock(preRestoreSnapshotName: String?, isIncompleteRecovery: Bool, message: String) {
        isWriteLocked = true
        lastErrorMessage = message
        let lock = RestoreWriteLock(
            preRestoreSnapshotName: preRestoreSnapshotName,
            isIncompleteRecovery: isIncompleteRecovery,
            createdAt: now()
        )
        if let encoded = try? Self.encoder().encode(lock) {
            try? FileManager.default.createDirectory(at: backupDirectory, withIntermediateDirectories: true)
            try? encoded.write(to: writeLockURL, options: .atomic)
        }
        onErrorNotice?(message)
    }

    private func clearWriteLock() {
        isWriteLocked = false
        try? FileManager.default.removeItem(at: writeLockURL)
    }

    // MARK: - Private helpers

    private func applyPendingOutcomeIfNeeded() {
        let outcomes = pendingOutcomes.withLock { items -> [BackupOutcome] in
            let copy = items
            items.removeAll()
            return copy
        }
        guard !outcomes.isEmpty else { return }

        for outcome in outcomes {
            switch outcome {
            case let .succeeded(day, createdAt):
                if inFlightDay == day { inFlightDay = nil }
                completedDay = day
                failedAttemptDay = nil
                lastErrorMessage = nil
                if let existing = lastBackupDate {
                    lastBackupDate = max(existing, createdAt)
                } else {
                    lastBackupDate = createdAt
                }
            case let .failed(day):
                if inFlightDay == day { inFlightDay = nil }
                let message = tr("自动备份失败，请检查备份文件夹权限或磁盘空间（正常阅读和笔记不受影响）")
                let shouldNotify = (failedAttemptDay != day)
                failedAttemptDay = day
                lastErrorMessage = message
                if shouldNotify {
                    onErrorNotice?(message)
                }
            }
        }
        onStateChange?()
    }

    private func createPreRestoreSnapshot() throws -> (name: String, capture: SnapshotCapture) {
        let fm = FileManager.default
        let createdAt = now()
        let day = BackupRetention.dayString(from: createdAt, calendar: calendar)
        let notesData = try readLiveFileIfPresent(at: notesURL)
        let vocabData = try readLiveFileIfPresent(at: vocabularyURL)
        let journalData = try readLiveFileIfPresent(at: journalURL)
        let historyData = try readLiveFileIfPresent(at: historyURL)
        let libraryData = try readLiveFileIfPresent(at: libraryURL)

        let capture = SnapshotCapture(
            day: day,
            createdAt: createdAt,
            backupDirectory: backupDirectory,
            calendar: calendar,
            notesData: notesData,
            vocabularyData: vocabData,
            journalData: journalData,
            historyData: historyData,
            libraryData: libraryData
        )

        let stamp = Self.preRestoreTimestamp(from: createdAt, calendar: calendar)
        let baseName = "pre-restore-\(stamp)"
        var targetName = baseName
        var suffix = 2
        while fm.fileExists(atPath: backupDirectory.appendingPathComponent(targetName, isDirectory: true).path) {
            targetName = "\(baseName)-\(suffix)"
            suffix += 1
        }
        let targetDir = backupDirectory.appendingPathComponent(targetName, isDirectory: true)
        try Self.writeSnapshot(capture, kind: .preRestore, to: targetDir)
        return (targetName, capture)
    }

    private func readLiveFileIfPresent(at url: URL) throws -> Data? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try Data(contentsOf: url)
    }

    private func originalData(for key: String, in capture: SnapshotCapture) -> Data? {
        switch key {
        case "notes": capture.notesData
        case "vocabulary": capture.vocabularyData
        case "vocabularyJournal": capture.journalData
        case "history": capture.historyData
        case "library": capture.libraryData
        default: nil
        }
    }

    private func diskMatches(target: RestoreTarget, expected: Data?) -> Bool {
        let fm = FileManager.default
        let liveURL = URL(fileURLWithPath: target.livePath)
        guard let expected else {
            return !fm.fileExists(atPath: liveURL.path)
        }
        guard fm.fileExists(atPath: liveURL.path),
              let current = try? Data(contentsOf: liveURL) else {
            return false
        }
        return current == expected
    }

    private func rollbackTargets(
        _ targets: ArraySlice<RestoreTarget>,
        from capture: SnapshotCapture
    ) -> Bool {
        let fm = FileManager.default
        var allRestored = true
        for target in targets {
            let expected = originalData(for: target.key, in: capture)
            if diskMatches(target: target, expected: expected) {
                continue
            }
            let liveURL = URL(fileURLWithPath: target.livePath)
            do {
                if let expected {
                    try fm.createDirectory(at: liveURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try expected.write(to: liveURL, options: .atomic)
                } else if fm.fileExists(atPath: liveURL.path) {
                    try fm.removeItem(at: liveURL)
                }
                if !diskMatches(target: target, expected: expected) {
                    allRestored = false
                }
            } catch {
                allRestored = false
            }
        }
        return allRestored
    }

    private func removeRestoreTxDirectory(_ txDir: URL, pendingURL: URL) {
        let fm = FileManager.default
        try? fm.removeItem(at: txDir)
        if fm.fileExists(atPath: pendingURL.path) {
            try? fm.removeItem(at: pendingURL)
        }
    }

    private func applyTargets(
        _ targets: [RestoreTarget],
        stagedDir: URL,
        onStep: ((Int) throws -> Void)?
    ) throws {
        let fm = FileManager.default
        var replacedCount = 0
        for (index, target) in targets.enumerated() {
            do {
                let liveURL = URL(fileURLWithPath: target.livePath)
                if let stagedFilename = target.stagedFilename {
                    let stagedURL = stagedDir.appendingPathComponent(stagedFilename)
                    let data = try Data(contentsOf: stagedURL)
                    try fm.createDirectory(at: liveURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try data.write(to: liveURL, options: .atomic)
                    replacedCount += 1
                } else if target.deleteIfMissingInBackup, fm.fileExists(atPath: liveURL.path) {
                    try fm.removeItem(at: liveURL)
                    replacedCount += 1
                }
            } catch {
                throw RestoreControlFailure.targetIOError(index: index, replacedCount: replacedCount, underlying: error)
            }
            if let onStep {
                do {
                    try onStep(index)
                } catch {
                    throw RestoreControlFailure.simulatedCrash(error)
                }
            }
        }
    }

    private nonisolated static func performDailyBackup(_ capture: SnapshotCapture) -> BackupOutcome {
        cleanOrphanedStaging(in: capture.backupDirectory)
        let finalDir = capture.backupDirectory.appendingPathComponent(capture.day, isDirectory: true)
        do {
            try writeSnapshot(capture, kind: .daily, to: finalDir)
            pruneOldDailySnapshots(in: capture.backupDirectory, referenceDay: capture.day, calendar: capture.calendar)
            return .succeeded(day: capture.day, createdAt: capture.createdAt)
        } catch {
            return .failed(day: capture.day)
        }
    }

    private nonisolated static func writeSnapshot(
        _ capture: SnapshotCapture,
        kind: SnapshotKind,
        to finalDir: URL
    ) throws {
        let fm = FileManager.default
        let stagingRoot = capture.backupDirectory.appendingPathComponent(stagingDirName, isDirectory: true)
        let stagingDir = stagingRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer {
            if fm.fileExists(atPath: stagingDir.path) {
                try? fm.removeItem(at: stagingDir)
            }
        }

        var files: [String] = []
        var noteCount: Int?
        var highlightCount: Int?
        var pageItemCount: Int?
        var wordCount: Int?
        var termCount: Int?
        var historyCount: Int?
        var libraryCount: Int?

        if let notesData = capture.notesData {
            try notesData.write(to: stagingDir.appendingPathComponent(notesFilename), options: .atomic)
            files.append(notesFilename)
            if let counts = NoteStore.snapshotCounts(from: notesData) {
                noteCount = counts.noteCount
                highlightCount = counts.highlightCount
                pageItemCount = counts.pageItemCount
            }
        }

        if capture.vocabularyData != nil || capture.journalData != nil {
            if let materialized = VocabularyStore.materializedSnapshotData(
                wholeFileData: capture.vocabularyData,
                journalData: capture.journalData
            ) {
                try materialized.data.write(to: stagingDir.appendingPathComponent(vocabularyFilename), options: .atomic)
                files.append(vocabularyFilename)
                wordCount = materialized.wordCount
                termCount = materialized.termCount
            } else {
                if let rawVocab = capture.vocabularyData {
                    try rawVocab.write(to: stagingDir.appendingPathComponent(vocabularyFilename), options: .atomic)
                    files.append(vocabularyFilename)
                }
                if let rawJournal = capture.journalData {
                    try rawJournal.write(to: stagingDir.appendingPathComponent(journalFilename), options: .atomic)
                    files.append(journalFilename)
                }
            }
        }

        if let historyData = capture.historyData {
            try historyData.write(to: stagingDir.appendingPathComponent(historyFilename), options: .atomic)
            files.append(historyFilename)
            historyCount = ReadingHistory.snapshotCounts(from: historyData)
        }

        if let libraryData = capture.libraryData {
            try libraryData.write(to: stagingDir.appendingPathComponent(libraryFilename), options: .atomic)
            files.append(libraryFilename)
            libraryCount = LibraryStore.snapshotCounts(from: libraryData)
        }

        let manifest = BackupManifest(
            version: 1,
            kind: kind,
            day: capture.day,
            createdAt: capture.createdAt,
            files: files,
            noteCount: noteCount,
            highlightCount: highlightCount,
            wordCount: wordCount,
            termCount: termCount,
            historyCount: historyCount,
            libraryCount: libraryCount,
            pageItemCount: pageItemCount
        )
        let manifestData = try encoder().encode(manifest)
        try manifestData.write(to: stagingDir.appendingPathComponent(manifestFilename), options: .atomic)

        var dirCheck: ObjCBool = false
        guard fm.fileExists(atPath: stagingDir.path, isDirectory: &dirCheck), dirCheck.boolValue else {
            throw CocoaError(.fileWriteUnknown)
        }
        try fm.moveItem(at: stagingDir, to: finalDir)
    }

    private nonisolated static func pruneOldDailySnapshots(
        in backupDirectory: URL,
        referenceDay: String,
        calendar: Calendar
    ) {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: backupDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        var dailyDays: [String] = []
        for url in entries {
            let name = url.lastPathComponent
            guard !name.hasPrefix("."),
                  BackupRetention.isValidDayString(name),
                  (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
                continue
            }
            dailyDays.append(name)
        }

        let toDelete = BackupRetention.snapshotsToDelete(
            dailyDays: dailyDays,
            referenceDay: referenceDay,
            dailyLimit: 14,
            weeklyLimit: 8,
            calendar: calendar
        )
        for day in toDelete {
            try? fm.removeItem(at: backupDirectory.appendingPathComponent(day, isDirectory: true))
        }
    }

    private nonisolated static func cleanOrphanedStaging(in backupDirectory: URL) {
        let fm = FileManager.default
        let stagingRoot = backupDirectory.appendingPathComponent(stagingDirName, isDirectory: true)
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: stagingRoot.path, isDirectory: &isDir), isDir.boolValue else {
            return
        }
        guard let children = try? fm.contentsOfDirectory(at: stagingRoot, includingPropertiesForKeys: nil) else {
            return
        }
        for child in children {
            try? fm.removeItem(at: child)
        }
    }

    private nonisolated static func preRestoreTimestamp(from date: Date, calendar: Calendar) -> String {
        let iso = BackupRetention.isoCalendar(from: calendar)
        let comps = iso.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(
            format: "%04d-%02d-%02d-%02d%02d%02d",
            comps.year ?? 0, comps.month ?? 0, comps.day ?? 0,
            comps.hour ?? 0, comps.minute ?? 0, comps.second ?? 0
        )
    }

    private nonisolated static func isSafeSnapshotFilename(_ filename: String) -> Bool {
        !filename.isEmpty
            && !filename.contains("/")
            && !filename.contains("\\")
            && filename != "."
            && filename != ".."
    }

    private nonisolated static func isRegularReadableNonEmptyFile(at url: URL) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path),
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey]),
              values.isRegularFile == true,
              values.isDirectory != true,
              fm.isReadableFile(atPath: url.path),
              let data = try? Data(contentsOf: url),
              !data.isEmpty else {
            return false
        }
        return true
    }

    private nonisolated static func encoder() -> JSONEncoder {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return enc
    }

    private nonisolated static func decoder() -> JSONDecoder {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return dec
    }
}

@MainActor
enum BackupRestoreCoordinator {
    static func restore(
        snapshot: BackupSnapshot,
        manager: BackupManager,
        notes: NoteStore,
        vocabulary: VocabularyStore,
        history: ReadingHistory,
        library: LibraryStore,
        reader: Reader?,
        notesSidebar: NotesSidebarView?,
        beforeStoreReload: (() -> Void)? = nil,
        afterStoreReloadBeforeLibrary: (() -> Void)? = nil,
        onUIStateReload: ((_ succeeded: Bool) -> Void)? = nil,
        onFinished: (() -> Void)? = nil
    ) throws {
        try manager.validateSnapshotForRestore(snapshot)

        manager.isRestoring = true
        defer {
            manager.isRestoring = false
            manager.refreshStateFromDisk()
            onFinished?()
        }

        // 1. Flush active editors & debounced saves so the pre-restore snapshot captures
        //    uncommitted sidebar edits, page items, form values, and drafts (skip while write-locked).
        if !manager.isWriteLocked {
            notesSidebar?.flushPendingEdits()
            reader?.finishPageItemEditing()
            reader?.finishFormEditing()
            reader?.dismissPreview()
            notes.flushDrafts()
            history.flushCurrent()
            vocabulary.flush()
        } else {
            reader?.dismissPreview()
        }

        // 2. Drain async store writers/workers.
        vocabulary.drainWriter()
        library.suspendAndDrainForRestore()
        manager.flush()

        func reloadStoresAndViews(succeeded: Bool) {
            // Reload all stores (suppressing history -> library sync during reload).
            beforeStoreReload?()
            notes.load()
            vocabulary.load()
            history.load()
            afterStoreReloadBeforeLibrary?()
            library.load()

            // Rebind open document & overlays.
            if let reader, reader.view.document != nil, reader.currentFingerprint != nil {
                reader.rebindRecordAfterRestore(history: history, notes: notes)
                reader.reloadStoredOverlays()
            }

            // Refresh all UI controllers/views.
            notesSidebar?.cancelActiveEdit()
            if let notesSidebar, let offFP = notesSidebar.offlineFingerprint {
                let hasOfflineData = !notes.notes(for: offFP).isEmpty || !notes.pageItems(for: offFP).isEmpty
                if reader?.view.document != nil || !hasOfflineData {
                    notesSidebar.exitOfflineMode()
                }
            }
            notesSidebar?.reload()
            onUIStateReload?(succeeded)
        }

        // 3. Save pre-restore snapshot and execute crash-safe two-phase restore.
        do {
            try manager.restore(snapshot: snapshot)
        } catch {
            // Always reload stores and UI after a mid-restore failure so in-memory state
            // matches disk reality (whether rolled back cleanly or partially modified).
            reloadStoresAndViews(succeeded: false)
            throw error
        }

        // 4. Reload all stores & views after successful restore.
        reloadStoresAndViews(succeeded: true)
    }
}
