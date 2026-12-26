import PDFKit

/// Writes a PDF next to its destination first and then swaps it in, so a failed write never
/// leaves half a file behind.
enum PDFFileWriter {
    enum Failure: Error { case notWritten, checkFailed, passwordLost }

    /// `finish` may still change the written file; `check` sees it before it takes its place.
    /// With `protection` the file asks for the same password as the one it was made from, or it is not kept.
    static func write(_ document: PDFDocument, to destination: URL, protection: PDFProtection? = nil,
                      finish: ((URL) throws -> Void)? = nil, check: ((URL) -> Bool)? = nil) throws {
        let staging = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(destination.lastPathComponent).ddreader-\(UUID().uuidString)")
        let written = protection.map { document.write(to: staging, withOptions: $0.writeOptions) } ?? document.write(to: staging)
        guard written else {
            try? FileManager.default.removeItem(at: staging)
            throw Failure.notWritten
        }
        do {
            try finish?(staging)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw Failure.notWritten
        }
        if let protection, !protection.isKept(in: staging) {
            try? FileManager.default.removeItem(at: staging)
            throw Failure.passwordLost
        }
        if let check, !check(staging) {
            try? FileManager.default.removeItem(at: staging)
            throw Failure.checkFailed
        }
        do {
            if FileManager.default.fileExists(atPath: destination.path) {
                _ = try FileManager.default.replaceItemAt(destination, withItemAt: staging)
            } else {
                try FileManager.default.moveItem(at: staging, to: destination)
            }
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw Failure.notWritten
        }
    }
}
