import Foundation
import Synchronization

/// Tells whether a file is still the one that was read: any write, replacement or move of other
/// content to its place changes one of these.
struct FileStamp: Hashable, Sendable {
    let device: Int64
    let inode: UInt64
    let size: Int64
    let modified: Int64
    let changed: Int64

    /// Nil when there is no file. A link stands for the file it leads to.
    init?(of url: URL) {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        #if canImport(Darwin)
        let (written, touched) = (info.st_mtimespec, info.st_ctimespec)
        #else
        let (written, touched) = (info.st_mtim, info.st_ctim)
        #endif
        device = Int64(info.st_dev)
        inode = UInt64(info.st_ino)
        size = Int64(info.st_size)
        modified = Int64(written.tv_sec) * 1_000_000_000 + Int64(written.tv_nsec)
        changed = Int64(touched.tv_sec) * 1_000_000_000 + Int64(touched.tv_nsec)
    }

    /// Some disks, such as FAT ones, note times to the second or so. Right after a write, another
    /// write of the same length would leave such a stamp as it is.
    var canMissAWrite: Bool { Self.canMissAWrite(changed: changed, now: Date()) }

    static func canMissAWrite(changed: Int64, now: Date) -> Bool {
        changed % 1_000_000 == 0 && now.timeIntervalSince1970 - Double(changed) / 1_000_000_000 < 3
    }
}

/// The fingerprints of the files read since the app started. The fingerprint is the SHA-256 of the
/// whole file, as it always was, so progress, notes and bookmarks from before still belong to it.
/// Reading a long scan takes a while; `BookOpening` does that ahead, away from the main thread, and
/// opening the file then finds the answer here.
final class FileFingerprints: Sendable {
    private let table = Mutex<[FileStamp: String]>([:])
    /// Forgetting is harmless: the file is read again.
    private static let limit = 200

    /// Nil when the file was not read yet, or was changed since.
    func known(_ url: URL) -> String? {
        guard let stamp = FileStamp(of: url) else { return nil }
        return table.withLock { $0[stamp] }
    }

    /// Reads the file unless it is known. `stop` is asked between pieces of it.
    func fingerprint(of url: URL, stop: () -> Bool = { false }) throws -> String {
        let before = FileStamp(of: url)
        if let before, let found = table.withLock({ $0[before] }) { return found }
        let fingerprint = try ReadingHistory.fingerprint(of: url, stop: stop)
        // Written while it was being read: what was read may be neither the old file nor the new one.
        if let before, before == FileStamp(of: url), !before.canMissAWrite {
            table.withLock {
                if $0.count >= Self.limit { $0.removeAll() }
                $0[before] = fingerprint
            }
        }
        return fingerprint
    }
}

/// Reads a file through before it opens, away from the main thread, so the book on screen stays usable
/// meanwhile. Nothing of the reader changes until then: the opening itself happens in one go
/// afterwards, and what is read or noted until then still belongs to the book on screen.
@MainActor
final class BookOpening {
    private struct Waiting {
        let id = UUID()
        let url: URL
        var open: @MainActor () -> Void
        let stop = StopFlag()
        var noticed = false
    }

    private final class StopFlag: Sendable {
        private let flag = Mutex(false)
        var isUp: Bool { flag.withLock { $0 } }
        func raise() { flag.withLock { $0 = true } }
    }

    private let fingerprints: FileFingerprints
    /// How long a file may take before the reader is told that it is being opened.
    private let patience: Duration
    private var waiting: Waiting?
    /// The name of a file that takes long, and nil once that is over.
    var onSlow: ((String?) -> Void)?

    init(fingerprints: FileFingerprints, patience: Duration = .milliseconds(400)) {
        self.fingerprints = fingerprints
        self.patience = patience
    }

    /// The file on its way, if any.
    var url: URL? { waiting?.url }

    /// Calls `open` once `url` was read, at once when it is known already. Only the file asked for
    /// last opens. A file that cannot be read goes on as well: opening it says what is wrong.
    func prepare(_ url: URL, then open: @escaping @MainActor () -> Void) {
        if let waiting, waiting.url.standardizedFileURL == url.standardizedFileURL {
            self.waiting?.open = open
            return
        }
        cancel()
        guard FileStamp(of: url) != nil, fingerprints.known(url) == nil else {
            open()
            return
        }
        let new = Waiting(url: url, open: open)
        waiting = new
        let id = new.id, stop = new.stop, fingerprints = fingerprints, patience = patience
        Task { [weak self] in
            try? await Task.sleep(for: patience)
            guard let self, self.waiting?.id == id else { return }
            self.waiting?.noticed = true
            self.onSlow?(url.lastPathComponent)
        }
        Task { [weak self] in
            await withCheckedContinuation { done in
                DispatchQueue.global(qos: .userInitiated).async {
                    _ = try? fingerprints.fingerprint(of: url, stop: { stop.isUp })
                    done.resume()
                }
            }
            guard let self, let ready = self.waiting, ready.id == id else { return }
            self.end()
            ready.open()
        }
    }

    /// Gives up on the file on its way: the window closes, or the reader went somewhere else.
    func cancel() {
        waiting?.stop.raise()
        end()
    }

    private func end() {
        let noticed = waiting?.noticed == true
        waiting = nil
        if noticed { onSlow?(nil) }
    }
}
