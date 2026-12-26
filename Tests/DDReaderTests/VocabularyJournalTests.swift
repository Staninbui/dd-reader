import Foundation
import Testing
@testable import DDReader

private let baseDate = Date(timeIntervalSince1970: 1_800_000_000)

private func folder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("DD-journal-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

/// A store as the app has it: the whole file waits, here longer than any test takes.
@MainActor
private func store(in folder: URL, wholeFileAfter seconds: TimeInterval = 600) -> VocabularyStore {
    VocabularyStore(storageURL: folder.appendingPathComponent("vocabulary.json"), debounceInterval: seconds)
}

/// The store the app has after it was started again.
@MainActor
private func reopened(_ folder: URL) -> VocabularyStore {
    let store = store(in: folder)
    store.load()
    return store
}

private func context(_ sentence: String, at seconds: TimeInterval = 0) -> WordContext {
    WordContext(documentFingerprint: "fp-a", bookTitle: "Paper", pageIndex: 3, pageLabel: nil, sentence: sentence,
                surface: "word", lookedUpAt: baseDate.addingTimeInterval(seconds))
}

private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

@MainActor
@Suite(.exclusive) struct VocabularyJournalTests {
    @Test func aWordIsSafeAtOnceWithoutWritingTheWholeFile() throws {
        let place = try folder()
        let running = store(in: place)
        running.record(term: "throughput", definition: "rate", source: "s", context: context("A."))
        running.record(term: "latency", definition: "delay", source: "s", context: context("B.", at: 1))
        running.record(term: "throughput", definition: "rate", source: "s", context: context("C.", at: 2))
        #expect(running.writeCount == 0 && !exists(running.storageURL))
        // The app crashes here: nothing gets to tidy up.
        let after = reopened(place)
        #expect(after.entries == running.entries && after.entry(forKey: "throughput")?.lookupCount == 2)
    }

    @Test func everyKindOfChangeComesBack() throws {
        let place = try folder()
        let running = store(in: place)
        for word in ["alpha", "beta", "gamma"] {
            running.record(term: word, definition: word, source: "s", context: context("\(word)."))
        }
        running.attachEtymology(term: "alpha", entries: [EtymologyEntry(text: "Greek.", source: "s", link: nil)])
        running.markWiktionaryChecked(key: "beta", at: baseDate)
        let gamma = try #require(running.entry(forKey: "gamma"))
        running.remove(key: "gamma")
        running.remove(key: "beta")
        running.restore(gamma)
        let head = try #require(running.fixTerm("attention head", as: "注意力头", target: "zh-Hans", book: "fp-a", title: "P", at: baseDate))
        running.fixTerm("attention head", as: "注意头", target: "zh-Hans", book: "fp-a", title: "P", at: baseDate)
        let loss = try #require(running.fixTerm("loss", as: "损失", target: "zh-Hans", book: "fp-a", title: "P", at: baseDate))
        running.removeTerm(id: loss.id)
        let after = reopened(place)
        #expect(after.entries == running.entries && after.entries.map(\.key) == ["alpha", "gamma"])
        #expect(after.terms == running.terms && after.terms.map(\.id) == [head.id])
        #expect(after.terms.first?.translation == "注意头")
    }

    @Test func changesGoOnTopOfTheWholeFile() throws {
        let place = try folder()
        let first = store(in: place)
        first.record(term: "alpha", definition: "old", source: "s", context: context("A."))
        first.record(term: "beta", definition: "b", source: "s", context: context("B."))
        first.saveNow()
        let second = reopened(place)
        second.record(term: "alpha", definition: "new", source: "s", context: context("C.", at: 1))
        second.remove(key: "beta")
        let third = reopened(place)
        #expect(third.entries == second.entries && third.entries.map(\.definition) == ["new"])
        // The crash came after the whole file was written and before the journal was emptied.
        let journal = VocabularyJournal(beside: third.storageURL)
        let lines = try Data(contentsOf: journal.url)
        third.saveNow()
        #expect(!exists(journal.url))
        try lines.write(to: journal.url)
        #expect(reopened(place).entries == second.entries)
    }

    @Test func aLineCutShortCostsOnlyItself() throws {
        let place = try folder()
        let running = store(in: place)
        running.record(term: "alpha", definition: "a", source: "s", context: context("A."))
        let journal = VocabularyJournal(beside: running.storageURL)
        let cut = try Data(contentsOf: journal.url) + Data(#"{"word":{"key":"be"#.utf8)
        try cut.write(to: journal.url)
        let next = reopened(place)
        #expect(next.entries == running.entries)
        next.record(term: "gamma", definition: "c", source: "s", context: context("C."))
        #expect(reopened(place).entries.map(\.key) == ["alpha", "gamma"])
    }

    @Test func theWordsOutliveADamagedWholeFile() throws {
        let place = try folder()
        let running = store(in: place)
        running.record(term: "alpha", definition: "a", source: "s", context: context("A."))
        try Data("not json".utf8).write(to: running.storageURL)
        let after = reopened(place)
        #expect(after.loadFailed && after.entries.map(\.key) == ["alpha"])
    }

    @Test func quittingWritesTheWholeFileOnce() throws {
        let place = try folder()
        let running = store(in: place)
        running.flush()
        #expect(running.writeCount == 0 && !exists(running.storageURL))
        running.record(term: "alpha", definition: "a", source: "s", context: context("A."))
        running.flush()
        running.flush()
        #expect(running.writeCount == 1)
        #expect(!exists(VocabularyJournal(beside: running.storageURL).url))
        #expect(reopened(place).entries == running.entries)
        // After a crash the next start finds words that are only in the journal, and quitting writes them too.
        running.record(term: "beta", definition: "b", source: "s", context: context("B."))
        let after = reopened(place)
        after.flush()
        #expect(after.writeCount == 1 && reopened(place).entries.count == 2)
    }

    @Test func aQuietWhileWritesTheWholeFile() async throws {
        let place = try folder()
        let running = store(in: place, wholeFileAfter: 0.02)
        let journal = VocabularyJournal(beside: running.storageURL)
        running.record(term: "alpha", definition: "a", source: "s", context: context("A."))
        #expect(running.writeCount == 0 && journal.length > 0)
        try await waitUntil { running.writeCount == 1 }
        #expect(running.writeCount == 1 && !exists(journal.url))
        running.flush()
        #expect(running.writeCount == 1, "nothing is left to write")
        #expect(reopened(place).entries == running.entries)
    }

    /// Words looked up while the whole file is being written are in the journal alone.
    @Test func wordsDuringAWholeWriteStay() async throws {
        let place = try folder()
        let running = store(in: place, wholeFileAfter: 0.001)
        for number in 0..<150 {
            running.record(term: "word \(letters(number))", definition: "d", source: "s", context: context("S \(number).", at: Double(number)))
            if number % 5 == 0 { try await Task.sleep(for: .milliseconds(2)) }
            if number % 50 == 49 { #expect(reopened(place).entries == running.entries) }
        }
        #expect(running.entries.count == 150)
        try await waitUntil { running.writeCount > 0 && VocabularyJournal(beside: running.storageURL).length == 0 }
        #expect(reopened(place).entries == running.entries)
    }

    private func letters(_ number: Int) -> String {
        String(number).map { String(UnicodeScalar(UInt8(97 + $0.wholeNumberValue!))) }.joined()
    }

    @Test func onlyWhatTheWholeFileHasLeavesTheJournal() throws {
        let journal = VocabularyJournal(beside: try folder().appendingPathComponent("vocabulary.json"))
        #expect(journal.url.lastPathComponent == "vocabulary-recent.jsonl")
        try journal.append(VocabularyChange(removedWord: "one"))
        let covered = journal.length
        try journal.append(VocabularyChange(removedWord: "two"))
        journal.drop(first: covered)
        #expect(journal.changes() == [VocabularyChange(removedWord: "two")])
        journal.drop(first: journal.length)
        #expect(!exists(journal.url) && journal.changes().isEmpty)
    }

    @Test func removingAllWordsLeavesNoneOnDisk() throws {
        let place = try folder()
        let running = store(in: place)
        running.record(term: "secretly", definition: "a", source: "s", context: context("A."))
        running.fixTerm("loss", as: "损失", target: "zh-Hans", book: "fp-a", title: "P", at: baseDate)
        running.removeAll()
        for file in try FileManager.default.contentsOfDirectory(at: place, includingPropertiesForKeys: nil) {
            #expect(!(try String(contentsOf: file, encoding: .utf8)).contains("secretly"))
        }
        #expect(reopened(place).entries.isEmpty && reopened(place).terms == running.terms)
    }

    @Test func withoutAJournalTheWholeFileDoesNotWait() async throws {
        let place = try folder()
        let running = store(in: place)
        // A folder stands where the journal would go.
        try FileManager.default.createDirectory(at: VocabularyJournal(beside: running.storageURL).url, withIntermediateDirectories: true)
        running.record(term: "alpha", definition: "a", source: "s", context: context("A."))
        try await waitUntil { running.writeCount == 1 }
        #expect(running.writeCount == 1)
        #expect(reopened(place).entries == running.entries)
    }
}
