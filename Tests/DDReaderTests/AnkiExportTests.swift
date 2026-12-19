import Foundation
import Testing
@testable import DDReader

private let baseDate = Date(timeIntervalSince1970: 1_800_000_000)

private func context(_ sentence: String, surface: String = "", book: String = "Deep Learning",
                     fingerprint: String = "fp-a", page: Int = 41, label: String? = "42",
                     at offset: TimeInterval = 0) -> WordContext {
    WordContext(documentFingerprint: fingerprint, bookTitle: book, pageIndex: page, pageLabel: label,
                sentence: sentence, surface: surface, lookedUpAt: baseDate.addingTimeInterval(offset))
}

private func entry(_ term: String, definition: String = "the rate of work done", source: String = "牛津英汉",
                   etymologies: [StoredEtymology] = [], contexts: [WordContext]? = nil) -> VocabularyEntry {
    let contexts = contexts ?? [context("Throughput is measured in samples per second.", surface: term)]
    return VocabularyEntry(id: UUID(), key: term.lowercased(), term: term, definition: definition,
                           definitionSource: source, etymologies: etymologies, contexts: contexts,
                           lookupCount: 1, firstLookedUpAt: baseDate, lastLookedUpAt: baseDate,
                           wiktionaryCheckedAt: nil)
}

private func tempDir(_ name: String = "DD-Anki") throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

@MainActor
private func store(in dir: URL) -> VocabularyStore {
    VocabularyStore(storageURL: dir.appendingPathComponent("vocabulary.json"), debounceInterval: 0)
}

private let wiktionary = StoredEtymology(text: "From through + put.", source: WiktionaryEtymology.sourceLabel,
                                         link: "https://en.wiktionary.org/wiki/throughput#English")

/// Stands in for Wiktionary.
private actor FakeEtymology: EtymologyService {
    private(set) var requests: [String] = []
    let replies: [String: EtymologyLookup]
    let failing: Set<String>
    init(_ replies: [String: EtymologyLookup], failing: Set<String> = []) {
        self.replies = replies
        self.failing = failing
    }
    func etymology(for term: String) async throws -> EtymologyLookup {
        requests.append(term)
        if failing.contains(term) { throw EtymologyError.http(503) }
        return replies[term] ?? .missing
    }
}

// MARK: - Which lookups are kept

@Suite struct VocabularyKeyTests {
    @Test func wordsAndShortPhrasesAreKept() {
        #expect(VocabularyKey.normalize("Throughput") == "throughput")
        #expect(VocabularyKey.normalize("  level   off ") == "level off")
        #expect(VocabularyKey.normalize("state-of-the-art") == "state-of-the-art")
        #expect(VocabularyKey.normalize("in terms of it") == "in terms of it")
    }

    @Test func sentencesFormulasAndIdentifiersAreNot() {
        #expect(VocabularyKey.normalize("") == nil)
        #expect(VocabularyKey.normalize("the model levels off quickly") == nil)
        #expect(VocabularyKey.normalize("max_tokens") == nil)
        #expect(VocabularyKey.normalize("x^2 + 1") == nil)
        #expect(VocabularyKey.normalize("2024") == nil)
    }
}

// MARK: - Sentence around a word

@Suite struct VocabularyContextTests {
    private func range(of word: String, in text: String) -> NSRange {
        (text as NSString).range(of: word)
    }

    @Test func middleSentenceOnly() {
        let text = "Batch size matters. Throughput rises with it, up to a point. Then memory runs out."
        #expect(VocabularyContext.sentence(in: text, around: range(of: "Throughput", in: text))
                == "Throughput rises with it, up to a point.")
    }

    @Test func firstAndLastSentence() {
        let text = "Throughput rises. Memory runs out"
        #expect(VocabularyContext.sentence(in: text, around: range(of: "rises", in: text)) == "Throughput rises.")
        #expect(VocabularyContext.sentence(in: text, around: range(of: "Memory", in: text)) == "Memory runs out")
    }

    @Test func closingQuoteStaysAndLinesJoin() {
        let text = "He said \"the through-\nput is fine.\" Next one."
        #expect(VocabularyContext.sentence(in: text, around: range(of: "said", in: text))
                == "He said \"the throughput is fine.\"")
    }

    @Test func lineEndHyphensJoinWithAnyLineBreak() {
        #expect(VocabularyContext.clean("the repre-\r\nsentation and re-\nsult, soft\u{AD}\nware") ==
                "the representation and result, software")
        // A capital after the break is a name or a new item, not a broken word.
        #expect(VocabularyContext.clean("Anglo-\nSaxon") == "Anglo- Saxon")
    }

    @Test func blankLineEndsTheSentence() {
        let text = "Chapter 8\n\nOptimization matters here"
        #expect(VocabularyContext.sentence(in: text, around: range(of: "Optimization", in: text))
                == "Optimization matters here")
        #expect(VocabularyContext.sentence(in: text, around: range(of: "Chapter", in: text)) == "Chapter 8")
    }

    @Test func longSentenceIsTrimmedAroundTheWord() {
        let filler = Array(repeating: "word", count: 120).joined(separator: " ")
        let text = filler + " throughput " + filler + "."
        let sentence = VocabularyContext.sentence(in: text, around: range(of: "throughput", in: text))
        #expect(sentence.count <= VocabularyContext.maxSentenceLength + 2)
        #expect(sentence.contains("throughput"))
        #expect(sentence.hasPrefix("…"))
        #expect(sentence.hasSuffix("…"))
    }

    @Test func badRangeGivesEmpty() {
        #expect(VocabularyContext.sentence(in: "abc", around: NSRange(location: NSNotFound, length: 0)) == "")
        #expect(VocabularyContext.sentence(in: "abc", around: NSRange(location: 9, length: 1)) == "")
    }
}

// MARK: - Store

@MainActor
@Suite struct VocabularyStoreTests {
    @Test func sameWordStaysOneEntryWithNewestSentencesFirst() throws {
        let vocabulary = store(in: try tempDir())
        vocabulary.record(term: "throughput", definition: "rate", source: "牛津", context: context("One.", at: 0))
        vocabulary.record(term: "Throughput", definition: "rate of work", source: "牛津", context: context("Two.", at: 10))
        vocabulary.record(term: "throughput", definition: "", source: "", context: context("One.", at: 20))
        vocabulary.record(term: "throughput", definition: "rate", source: "牛津", context: context("Three.", at: 30))
        vocabulary.record(term: "throughput", definition: "rate", source: "牛津", context: context("Four.", at: 40))
        #expect(vocabulary.entries.count == 1)
        let kept = try #require(vocabulary.entry(forKey: "throughput"))
        #expect(kept.lookupCount == 5)
        #expect(kept.contexts.map(\.sentence) == ["Four.", "Three.", "One."])
        #expect(kept.definition == "rate")
        #expect(kept.firstLookedUpAt == baseDate)
        #expect(kept.lastLookedUpAt == baseDate.addingTimeInterval(40))
    }

    @Test func emptyDefinitionKeepsTheEarlierOne() throws {
        let vocabulary = store(in: try tempDir())
        vocabulary.record(term: "epoch", definition: "one pass", source: "牛津", context: context("A."))
        vocabulary.record(term: "epoch", definition: "  ", source: "", context: context("B.", at: 5))
        #expect(vocabulary.entry(forKey: "epoch")?.definition == "one pass")
        #expect(vocabulary.entry(forKey: "epoch")?.definitionSource == "牛津")
    }

    @Test func sentencesAreNotKept() throws {
        let vocabulary = store(in: try tempDir())
        #expect(vocabulary.record(term: "the model levels off quickly", definition: "x", source: "y",
                                  context: context("S.")) == nil)
        #expect(vocabulary.entries.isEmpty)
    }

    @Test func savesAndLoadsAgain() throws {
        let dir = try tempDir()
        let vocabulary = store(in: dir)
        vocabulary.record(term: "level off", definition: "become steady", source: "牛津", context: context("It levels off."))
        vocabulary.attachEtymology(term: "level off", entries: [EtymologyEntry(text: "From level.", source: "牛津", link: nil)])
        #expect(vocabulary.writeCount >= 1)
        let again = store(in: dir)
        again.load()
        #expect(again.entries == vocabulary.entries)
        #expect(!again.loadFailed)
    }

    @Test func unreadableFileIsSetAside() throws {
        let dir = try tempDir()
        let url = dir.appendingPathComponent("vocabulary.json")
        try Data("not json".utf8).write(to: url)
        let vocabulary = store(in: dir)
        vocabulary.load()
        #expect(vocabulary.loadFailed)
        #expect(vocabulary.entries.isEmpty)
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(files.contains { $0.hasPrefix("vocabulary.unreadable-") })
    }

    @Test func etymologyIsOnePerSourceAndOnlyForKeptWords() throws {
        let vocabulary = store(in: try tempDir())
        vocabulary.attachEtymology(term: "ghost", entries: [EtymologyEntry(text: "x", source: "s", link: nil)])
        #expect(vocabulary.entries.isEmpty)
        vocabulary.record(term: "throughput", definition: "rate", source: "牛津", context: context("A."))
        vocabulary.attachEtymology(term: "throughput", entries: [EtymologyEntry(text: "old", source: WiktionaryEtymology.sourceLabel, link: nil)])
        vocabulary.attachEtymology(term: "throughput", entries: [EtymologyEntry(text: "From through + put.", source: WiktionaryEtymology.sourceLabel,
                                                                               link: URL(string: "https://en.wiktionary.org/wiki/throughput"))])
        vocabulary.attachEtymology(term: "throughput", entries: [EtymologyEntry(text: "local", source: "牛津", link: nil)])
        let kept = try #require(vocabulary.entry(forKey: "throughput"))
        #expect(kept.etymologies.map(\.text) == ["From through + put.", "local"])
        #expect(kept.etymologies.first?.link == "https://en.wiktionary.org/wiki/throughput")
        #expect(kept.hasWiktionaryEtymology)
        #expect(kept.wiktionaryCheckedAt != nil)
    }

    @Test func entriesOfOneBookNewestFirst() throws {
        let vocabulary = store(in: try tempDir())
        vocabulary.record(term: "alpha", definition: "a", source: "s", context: context("A.", fingerprint: "fp-a", at: 0))
        vocabulary.record(term: "beta", definition: "b", source: "s", context: context("B.", fingerprint: "fp-b", at: 10))
        vocabulary.record(term: "gamma", definition: "c", source: "s", context: context("C.", fingerprint: "fp-a", at: 20))
        #expect(vocabulary.sortedEntries().map(\.key) == ["gamma", "beta", "alpha"])
        #expect(vocabulary.sortedEntries(in: "fp-a").map(\.key) == ["gamma", "alpha"])
        vocabulary.remove(key: "gamma")
        #expect(vocabulary.sortedEntries(in: "fp-a").map(\.key) == ["alpha"])
    }

    @Test func storagePathCanBeSetByEnvironment() {
        #expect(VocabularyStore.defaultStorageURL(environment: ["DDREADER_VOCABULARY_PATH": "/tmp/v.json"]).path == "/tmp/v.json")
        #expect(VocabularyStore.defaultStorageURL(environment: [:]).lastPathComponent == "vocabulary.json")
    }
}

// MARK: - Recording from the dictionary

@MainActor
@Suite(.exclusive) struct VocabularyRecordingTests {
    private func access(on: Bool) -> OnlineAccess {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("DDReader-online-anki-\(UUID().uuidString)")
            .appendingPathComponent("online-access.json")
        let access = OnlineAccess(storageURL: url)
        access.setEnabled(.wiktionaryEtymology, on)
        return access
    }

    @Test func foundWordWithContextIsKeptWithItsLocalOrigin() async throws {
        let vocabulary = store(in: try tempDir())
        let session = DictionarySession(service: TestDictionary(["water": "water noun liquid. ORIGIN Old English wæter."]),
                                        speaker: Speaker(), etymology: nil, online: access(on: false), etymologyDelay: .zero)
        session.vocabulary = vocabulary
        await session.search("water", context: context("Plants need water.", surface: "water")).value
        let kept = try #require(vocabulary.entry(forKey: "water"))
        #expect(kept.definition.contains("liquid"))
        #expect(kept.definitionSource == "Test")
        #expect(kept.contexts.first?.sentence == "Plants need water.")
        #expect(kept.etymologies == [StoredEtymology(text: "Old English wæter.", source: "Test", link: nil)])
    }

    @Test func lookupsWithoutContextOrWithoutAnswerAreNotKept() async throws {
        let vocabulary = store(in: try tempDir())
        let session = DictionarySession(service: TestDictionary(["water": "water noun liquid"]),
                                        speaker: Speaker(), etymology: nil, online: access(on: false), etymologyDelay: .zero)
        session.vocabulary = vocabulary
        await session.search("water").value
        await session.search("zzyzx", context: context("Unknown zzyzx here.")).value
        #expect(vocabulary.entries.isEmpty)
    }

    @Test func choosingAnotherTermKeepsTheSameSentence() async throws {
        let vocabulary = store(in: try tempDir())
        let session = DictionarySession(service: TestDictionary(["level off": "level off become steady",
                                                                 "levels": "levels plural of level"]),
                                        speaker: Speaker(), etymology: nil, online: access(on: false), etymologyDelay: .zero)
        session.vocabulary = vocabulary
        await session.search("levels off", context: context("Loss levels off later.", surface: "levels off")).value
        await session.select("levels").value
        #expect(vocabulary.entry(forKey: "level off")?.contexts.first?.sentence == "Loss levels off later.")
        #expect(vocabulary.entries.count == 2)
        session.clear()
        #expect(session.context == nil)
    }

    @Test func wiktionaryEtymologyShownInThePanelIsKept() async throws {
        let vocabulary = store(in: try tempDir())
        let entry = EtymologyEntry(text: "From through + put.", source: WiktionaryEtymology.sourceLabel,
                                   link: URL(string: "https://en.wiktionary.org/wiki/throughput#English"))
        let session = DictionarySession(service: TestDictionary(["throughput": "throughput 吞吐量"]),
                                        speaker: Speaker(), etymology: FakeEtymology(["throughput": .found(entry)]),
                                        online: access(on: true), etymologyDelay: .zero)
        session.vocabulary = vocabulary
        session.showEtymology(true)
        await session.search("throughput", context: context("Throughput rose.", surface: "throughput")).value
        await session.etymologyTask?.value
        #expect(vocabulary.entry(forKey: "throughput")?.etymologies == [StoredEtymology(entry)])
    }
}

// MARK: - Filling in etymologies

@MainActor
@Suite struct VocabularyEtymologyFillerTests {
    @Test func asksOnlyWordsWithoutWiktionaryAndRemembersMisses() async throws {
        let vocabulary = store(in: try tempDir())
        for (term, offset) in [("throughput", 0.0), ("epoch", 1.0), ("gradient", 2.0), ("tensor", 3.0)] {
            vocabulary.record(term: term, definition: "d", source: "s", context: context("\(term).", at: offset))
        }
        vocabulary.attachEtymology(term: "tensor", entries: [EtymologyEntry(text: "Latin.", source: WiktionaryEtymology.sourceLabel, link: nil)])
        let found = EtymologyEntry(text: "From through + put.", source: WiktionaryEtymology.sourceLabel, link: nil)
        let service = FakeEtymology(["throughput": .found(found)], failing: ["gradient"])
        var steps: [Int] = []
        let outcome = await VocabularyEtymologyFiller(service: service)
            .fill(vocabulary.sortedEntries(), in: vocabulary) { done, _ in steps.append(done) }
        #expect(outcome == .init(found: 1, missing: 1, failed: 1, skipped: 0))
        #expect(steps == [1, 2, 3])
        #expect(Set(await service.requests) == ["throughput", "epoch", "gradient"])
        #expect(vocabulary.entry(forKey: "throughput")?.hasWiktionaryEtymology == true)
        #expect(vocabulary.entry(forKey: "epoch")?.wiktionaryCheckedAt != nil)
        #expect(vocabulary.entry(forKey: "gradient")?.wiktionaryCheckedAt == nil)
        // Next time only the one that failed is asked again.
        #expect(VocabularyEtymologyFiller.candidates(vocabulary.sortedEntries()).map(\.key) == ["gradient"])
    }

    @Test func stopsAtTheLimit() async throws {
        let vocabulary = store(in: try tempDir())
        for (index, term) in ["alpha", "beta", "gamma"].enumerated() {
            vocabulary.record(term: term, definition: "d", source: "s", context: context("\(term).", at: Double(index)))
        }
        let service = FakeEtymology([:])
        let outcome = await VocabularyEtymologyFiller(service: service, limit: 2).fill(vocabulary.sortedEntries(), in: vocabulary)
        #expect(outcome.missing == 2)
        #expect(outcome.skipped == 1)
        #expect(await service.requests.count == 2)
    }
}

// MARK: - Card text

@Suite struct AnkiCardsTests {
    @Test func guidIsStablePerWordAndDiffersBetweenWords() {
        let a = AnkiCards.guid(forKey: "throughput")
        #expect(a == AnkiCards.guid(forKey: "throughput"))
        #expect(a != AnkiCards.guid(forKey: "epoch"))
        #expect(a.hasPrefix("ddr-"))
        #expect(a.count == 20)
        #expect(a.dropFirst(4).allSatisfy { $0.isHexDigit })
        // Pinned so a refactor never changes ids and duplicates every card in Anki.
        #expect(a == "ddr-491fc7f7a0ccd222")
    }

    @Test func escapingKeepsFieldsOnOneSafeLine() {
        #expect(AnkiCards.escape("a<b>&\"c\"\t'd'") == "a&lt;b&gt;&amp;&quot;c&quot; &#39;d&#39;")
        #expect(AnkiCards.escapeLines("one\n\n\ntwo\n") == "one<br><br>two")
        #expect(AnkiCards.truncated("abcdef", to: 3) == "abc…")
        #expect(AnkiCards.truncated(" abc ", to: 3) == "abc")
    }

    @Test func wordIsBoldInItsSentence() {
        #expect(AnkiCards.highlighted(sentence: "Loss Levels off later.", surface: "levels off", term: "level off")
                == "Loss <b>Levels off</b> later.")
        #expect(AnkiCards.highlighted(sentence: "We run it.", surface: "", term: "run") == "We <b>run</b> it.")
        // Whole words only: "run" is not inside "rerun".
        #expect(AnkiCards.highlighted(sentence: "A rerun <now>.", surface: "", term: "run") == "A rerun &lt;now&gt;.")
    }

    @Test func frontHasWordAndSentence() {
        let front = AnkiCards.front(entry("throughput"))
        #expect(front.contains("<b>throughput</b></div>"))
        #expect(front.contains("<b>Throughput</b> is measured in samples per second."))
        #expect(!front.contains("\t") && !front.contains("\n"))
    }

    @Test func backHasMeaningEtymologyWithCreditAndSource() {
        let older = context("Throughput doubled.", surface: "throughput", book: "Systems", fingerprint: "fp-b",
                            page: 9, label: nil, at: -100)
        let item = entry("throughput", definition: "the rate\nof work",
                         etymologies: [wiktionary],
                         contexts: [context("Throughput is measured.", surface: "throughput"), older])
        let back = AnkiCards.back(item)
        #expect(back.contains("<div>the rate<br>of work</div>"))
        #expect(back.contains("牛津英汉"))
        #expect(back.contains("<b>词源</b><br>From through + put."))
        #expect(back.contains("维基词典 · CC BY-SA 4.0 · <a href='https://en.wiktionary.org/wiki/throughput#English'>原页面</a>"))
        #expect(back.contains("<b>其他例句</b><br><b>Throughput</b> doubled."))
        #expect(back.contains("（Systems · PDF 第 10 页）"))
        #expect(back.contains("出自《Deep Learning》印刷页 42"))
        #expect(!back.contains("\t") && !back.contains("\n"))
    }

    @Test func linkThatIsNotHttpsIsLeftOut() {
        let item = entry("x", etymologies: [StoredEtymology(text: "t", source: "s", link: "javascript:alert(1)")])
        #expect(!AnkiCards.back(item).contains("<a "))
    }

    @Test func tagsPerBook() {
        let item = entry("epoch", contexts: [context("A.", book: "Deep Learning (2nd ed.)"),
                                              context("B.", book: "Deep Learning (2nd ed.)", at: 1),
                                              context("C.", book: "Systems: A \"Primer\"", fingerprint: "fp-b")])
        #expect(AnkiCards.tags(item) == "DD-Reader DD-Reader::Deep_Learning_2nd_ed. DD-Reader::Systems_A_Primer")
        #expect(AnkiCards.tagName("  __ ") == "")
    }

    @Test func fileHasHeadersAndOneLinePerWord() {
        let text = AnkiCards.file(entries: [entry("throughput"), entry("epoch")], deckName: "英语::DD Reader")
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        #expect(lines.prefix(6) == ["#separator:tab", "#html:true", "#deck:英语::DD Reader",
                                    "#columns:GUID\t正面\t背面\t标签", "#guid column:1", "#tags column:4"])
        #expect(lines.count == 9)
        #expect(lines.last == "")
        let row = lines[6].split(separator: "\t", omittingEmptySubsequences: false)
        #expect(row.count == 4)
        #expect(row[0] == Substring(AnkiCards.guid(forKey: "throughput")))
        #expect(row[3] == "DD-Reader DD-Reader::Deep_Learning")
        #expect(!row[1].hasPrefix("\"") && !row[2].hasPrefix("\""))
    }

    @Test func deckNameIsCleaned() {
        #expect(AnkiExportSettings(deckName: "  \n ").cleanDeckName == AnkiExportSettings.defaultDeckName)
        #expect(AnkiExportSettings(deckName: "a\tb\nc").cleanDeckName == "a b c")
    }
}

// MARK: - Writing the file

@Suite struct AnkiExporterTests {
    @Test func writesThenReplacesTheSameFile() throws {
        let dir = try tempDir()
        let exporter = AnkiExporter(settings: AnkiExportSettings(folderPath: dir.path))
        let first = try exporter.export([entry("throughput")])
        #expect(first.created)
        #expect(first.noteCount == 1)
        #expect(first.fileURL.lastPathComponent == AnkiExportSettings.fileName)
        let second = try exporter.export([entry("throughput"), entry("epoch")])
        #expect(!second.created)
        #expect(second.fileURL == first.fileURL)
        let text = try String(contentsOf: second.fileURL, encoding: .utf8)
        #expect(text.contains("#deck:\(AnkiExportSettings.defaultDeckName)"))
        #expect(text.components(separatedBy: "\n").filter { $0.hasPrefix("ddr-") }.count == 2)
    }

    @Test func refusesWithoutFolderOrWords() throws {
        #expect(throws: AnkiExportError.noFolderChosen) {
            try AnkiExporter(settings: AnkiExportSettings()).export([entry("x")])
        }
        #expect(throws: AnkiExportError.folderMissing("/nonexistent/dd-anki")) {
            try AnkiExporter(settings: AnkiExportSettings(folderPath: "/nonexistent/dd-anki")).export([entry("x")])
        }
        let dir = try tempDir()
        #expect(throws: AnkiExportError.nothingToExport) {
            try AnkiExporter(settings: AnkiExportSettings(folderPath: dir.path)).export([])
        }
    }

    @Test func bookFileNameIsSafe() {
        #expect(AnkiExporter.fileName(forBook: "a/b: c") == "DD Reader 生词卡 · a b c.txt")
    }

    @MainActor
    @Test func settingsRoundTrip() throws {
        let url = try tempDir().appendingPathComponent("anki-export.json")
        let saved = AnkiExportSettingsStore(storageURL: url)
        #expect(saved.settings == AnkiExportSettings())
        #expect(saved.save(AnkiExportSettings(folderPath: "/tmp/x", deckName: "英语")))
        #expect(AnkiExportSettingsStore(storageURL: url).settings == AnkiExportSettings(folderPath: "/tmp/x", deckName: "英语"))
        try Data("{\"folderPath\":\"/tmp/y\"}".utf8).write(to: url)
        #expect(AnkiExportSettingsStore(storageURL: url).settings.deckName == AnkiExportSettings.defaultDeckName)
        #expect(AnkiExportSettingsStore.defaultStorageURL(environment: ["DDREADER_ANKI_CONFIG_PATH": "/tmp/a.json"]).path == "/tmp/a.json")
    }
}
