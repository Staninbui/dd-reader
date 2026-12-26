import Foundation
import Testing
@testable import DDReader

private func folder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("DD-fingerprint-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

@Suite(.exclusive) struct FileFingerprintTests {
    /// Progress, notes and bookmarks are kept under this very value.
    @Test func theFingerprintIsStillTheHashOfTheFile() throws {
        let file = try folder().appendingPathComponent("a.pdf")
        try Data("abc".utf8).write(to: file)
        let hash = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        #expect(try ReadingHistory.fingerprint(of: file) == hash)
        #expect(try FileFingerprints().fingerprint(of: file) == hash)
        // Longer than one piece.
        try Data(repeating: 0x61, count: 3_000_000).write(to: file)
        #expect(try FileFingerprints().fingerprint(of: file) == "2a152c894398719c0570f83fac34ac03a0f6e8e474b995c2403aa5434f7b9dd4")
    }

    @Test func aFileIsReadOnceUntilItChanges() throws {
        let place = try folder()
        let file = place.appendingPathComponent("a.pdf"), other = place.appendingPathComponent("b.pdf")
        try Data("first".utf8).write(to: file)
        try Data("other".utf8).write(to: other)
        let fingerprints = FileFingerprints()
        #expect(fingerprints.known(file) == nil)
        let first = try fingerprints.fingerprint(of: file)
        #expect(fingerprints.known(file) == first)
        #expect(try fingerprints.fingerprint(of: file, stop: { true }) == first, "not read again")
        // Written over in place, with the same length.
        let handle = try FileHandle(forWritingTo: file)
        try handle.write(contentsOf: Data("later".utf8))
        try handle.close()
        #expect(fingerprints.known(file) == nil)
        #expect(try fingerprints.fingerprint(of: file) == ReadingHistory.fingerprint(of: file))
        // Another file in its place, as after saving or downloading again.
        try FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: other, to: file)
        #expect(fingerprints.known(file) == nil)
        #expect(try fingerprints.fingerprint(of: file) == ReadingHistory.fingerprint(of: file))
        #expect(try fingerprints.fingerprint(of: file) != first)
    }

    @Test func aFileWrittenWhileItIsReadIsReadAgain() throws {
        let file = try folder().appendingPathComponent("a.pdf")
        try Data(repeating: 1, count: 2_500_000).write(to: file)
        let fingerprints = FileFingerprints()
        var pieces = 0
        _ = try fingerprints.fingerprint(of: file) {
            pieces += 1
            if pieces == 2, let handle = try? FileHandle(forWritingTo: file) {
                try? handle.write(contentsOf: Data([2]))
                try? handle.close()
            }
            return false
        }
        #expect(pieces > 2 && fingerprints.known(file) == nil)
        #expect(try fingerprints.fingerprint(of: file) == ReadingHistory.fingerprint(of: file))
    }

    @Test func givingUpLeavesNothingBehind() throws {
        let file = try folder().appendingPathComponent("a.pdf")
        try Data("first".utf8).write(to: file)
        let fingerprints = FileFingerprints()
        #expect(throws: CancellationError.self) { try fingerprints.fingerprint(of: file, stop: { true }) }
        #expect(fingerprints.known(file) == nil)
        #expect(throws: (any Error).self) { try fingerprints.fingerprint(of: file.appendingPathExtension("gone")) }
    }

    /// A disk that notes times to the second cannot tell two writes within one second apart.
    @Test func coarseTimesAreNotTrustedRightAfterAWrite() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let second: Int64 = 1_000_000_000
        #expect(FileStamp.canMissAWrite(changed: 1_800_000_000 * second, now: now))
        #expect(!FileStamp.canMissAWrite(changed: 1_799_999_990 * second, now: now))
        #expect(!FileStamp.canMissAWrite(changed: 1_800_000_000 * second - 123_456_789, now: now))
    }
}

@MainActor
@Suite(.exclusive) struct BookOpeningTests {
    /// Files that take a moment to read; they need no room on disk.
    private func files(_ names: String...) throws -> [URL] {
        let place = try folder()
        return try names.enumerated().map { number, name in
            let file = place.appendingPathComponent(name)
            try Data("\(number)".utf8).write(to: file)
            let handle = try FileHandle(forWritingTo: file)
            try handle.truncate(atOffset: 40_000_000)
            try handle.close()
            return file
        }
    }

    @Test func aNewFileOpensOnceItWasRead() async throws {
        let file = try files("a.pdf")[0]
        let fingerprints = FileFingerprints()
        let opening = BookOpening(fingerprints: fingerprints)
        var opened = 0
        opening.prepare(file) {
            #expect(fingerprints.known(file) != nil, "the main thread need not read it")
            opened += 1
        }
        #expect(opened == 0 && opening.url == file)
        try await waitUntil { opened > 0 }
        #expect(opened == 1 && opening.url == nil)
        opening.prepare(file) { opened += 1 }
        #expect(opened == 2, "at once the second time")
    }

    @Test func onlyTheBookAskedForLastOpens() async throws {
        let books = try files("a.pdf", "b.pdf")
        let opening = BookOpening(fingerprints: FileFingerprints())
        var opened: [String] = []
        opening.prepare(books[0]) { opened.append("a") }
        opening.prepare(books[1]) { opened.append("b") }
        opening.prepare(books[1]) { opened.append("b again") }
        try await waitUntil { !opened.isEmpty }
        try await Task.sleep(for: .milliseconds(150))
        #expect(opened == ["b again"])
    }

    @Test func aKnownBookTakesOverFromOneOnItsWay() async throws {
        let books = try files("a.pdf", "b.pdf")
        let fingerprints = FileFingerprints()
        _ = try fingerprints.fingerprint(of: books[1])
        let opening = BookOpening(fingerprints: fingerprints)
        var opened: [String] = []
        opening.prepare(books[0]) { opened.append("a") }
        opening.prepare(books[1]) { opened.append("b") }
        #expect(opened == ["b"] && opening.url == nil)
        try await Task.sleep(for: .milliseconds(200))
        #expect(opened == ["b"])
    }

    @Test func closingTheWindowGivesUp() async throws {
        let file = try files("a.pdf")[0]
        let opening = BookOpening(fingerprints: FileFingerprints(), patience: .zero)
        var opened = false
        var told: [String?] = []
        opening.onSlow = { told.append($0) }
        opening.prepare(file) { opened = true }
        opening.cancel()
        #expect(opening.url == nil)
        try await Task.sleep(for: .milliseconds(200))
        #expect(!opened && told.isEmpty)
    }

    @Test func aFileThatIsGoneGoesOnToItsError() throws {
        let opening = BookOpening(fingerprints: FileFingerprints())
        var asked = false
        opening.prepare(try folder().appendingPathComponent("gone.pdf")) { asked = true }
        #expect(asked)
    }

    @Test func theReaderIsToldWhenItTakesLong() async throws {
        let file = try files("a.pdf")[0]
        let opening = BookOpening(fingerprints: FileFingerprints(), patience: .zero)
        var told: [String?] = []
        var toldWhenOpened: [String?] = []
        var opened = false
        opening.onSlow = { told.append($0) }
        opening.prepare(file) {
            toldWhenOpened = told
            opened = true
        }
        try await waitUntil { opened }
        #expect(toldWhenOpened == ["a.pdf", nil], "and the notice is gone when the book is there")
        try await Task.sleep(for: .milliseconds(50))
        #expect(told == ["a.pdf", nil])
    }
}
