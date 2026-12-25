import PDFKit
import Testing
@testable import ColumnSamples
@testable import DDReader

@MainActor
@Suite(.exclusive)
struct DictionaryTests {
    @Test func phraseMenuKeepsOriginalSelection() throws {
        _ = NSApplication.shared
        let reader = Reader()
        let footer = PreviewBar(reader: reader)
        reader.view.document = PDFDocument(data: ColumnSample.columns.pdf())
        let page = try #require(reader.view.currentPage)
        let start = reader.view.convert(CGPoint(x: 55, y: 692), from: page)
        let end = reader.view.convert(CGPoint(x: 89, y: 692), from: page)
        reader.preview(from: start, to: end)
        #expect(reader.previewResult?.raw == "levels off")
        footer.showDetails(true)
        func menu(in view: NSView) -> NSPopUpButton? {
            if let popup = view as? NSPopUpButton, popup.itemTitles.contains("levels off") { return popup }
            return view.subviews.lazy.compactMap { menu(in: $0) }.first
        }
        let options = try #require(menu(in: footer))
        #expect(options.itemTitles.contains("levels"))
        #expect(options.itemTitles.contains("off"))
        options.selectItem(withTitle: "off")
        options.sendAction(options.action, to: options.target)
        #expect(reader.view.currentSelection?.string == "levels off")
        #expect(reader.previewResult?.query == "levels off")
        reader.clearQuery()
        #expect(!options.isEnabled)
    }
}

actor TestDictionary: DictionaryService {
    let entries: [String: String]
    var requests: [String] = []
    init(_ entries: [String: String]) { self.entries = entries }

    func lookup(_ term: String) -> DictionaryReply {
        requests.append(term)
        if entries.isEmpty { return .unavailable }
        guard let text = entries[term] else { return .missing }
        return .found(text: text, source: "Test")
    }
}

@MainActor final class Speaker: Pronouncing {
    var voices = ["en-US"]
    var spoken: String?
    func voices(for language: String) -> [String] { voices }
    func speak(_ term: String, language: String) { spoken = term }
    func stop() { spoken = nil }
}

private actor SlowDictionary: DictionaryService {
    let started = AsyncStream<Void>.makeStream()
    private var release: CheckedContinuation<Void, Never>?
    func finish() { release?.resume() }
    func lookup(_ term: String) async -> DictionaryReply {
        if term == "old" {
            await withCheckedContinuation { release = $0; started.continuation.yield(()) }
        }
        return .found(text: term, source: "Test")
    }
}

extension DictionaryTests {
    @Test func originalBeforeLemma() async {
        let service = TestDictionary(["running":"running noun", "run":"run verb", "study":"study verb",
                               "walk":"walk verb", "book":"book noun"])
        let session = DictionarySession(service: service, speaker: Speaker())
        await session.search("running").value
        #expect(await service.requests == ["running"])
        #expect(session.choices.contains("run"))
        for (query, term) in [("studies","study"), ("walked","walk"), ("books","book")] {
            await session.search(query).value
            #expect(session.term == term)
            #expect(session.source == "Test")
        }
        #expect(await service.requests == ["running","studies","study","walked","walk","books","book"])
    }

    @Test func phrasesAndSpeech() async {
        let service = TestDictionary(["level off":"steady", "make out":"distinguish", "make":"create",
                               "in terms of":"with respect to"])
        let speaker = Speaker()
        let session = DictionarySession(service: service, speaker: speaker)
        await session.search("levels off").value
        #expect(await service.requests == ["levels off","level off"])
        #expect(session.term == "level off")
        #expect(session.definition.contains("steady"))
        #expect(speaker.spoken == nil)
        session.play("en-US")
        #expect(speaker.spoken == "level off")
        await session.search("make out").value
        #expect(speaker.spoken == nil)
        #expect(session.choices.contains("out"))
        await session.select("make").value
        #expect(session.definition.contains("create"))
        #expect(session.choices.contains("make out"))
        await session.select("make out").value
        #expect(session.definition.contains("distinguish"))
        await session.search("in terms of").value
        #expect(session.definition.contains("with respect to"))
        session.play("en-US")
        session.stop()
        #expect(speaker.spoken == nil)
        session.play("en-US")
        session.clear()
        #expect(speaker.spoken == nil)
        #expect(session.definition.isEmpty)
    }

    @Test func staleRepliesAfterSwitchAndCancel() async {
        for clear in [false, true] {
            let service = SlowDictionary()
            let session = DictionarySession(service: service, speaker: Speaker())
            let old = session.search("old")
            for await _ in service.started.stream { break }
            if clear { session.clear() } else { await session.search("new").value }
            await service.finish()
            await old.value
            #expect(session.definition == (clear ? "" : "new"))
        }
    }

    @Test func absentAndUnknown() async {
        let empty = DictionarySession(service: TestDictionary([:]), speaker: Speaker())
        await empty.search("books").value
        #expect(empty.definition.contains("词典"))
        let unknown = DictionarySession(service: TestDictionary(["other":"test"]), speaker: Speaker())
        await unknown.search("xzqq").value
        #expect(unknown.definition.contains("未找到"))
        #expect(unknown.term == "xzqq")
    }

    @Test func phraseExcerptAndBilingualText() {
        let entry = "act | ækt | verb perform. act on take action: act on advice. • influence: it acts on cells."
        let preview = DictionaryText.present(entry, for: "act on")
        #expect(preview.hasPrefix("act on take action"))
        #expect(preview.contains("influence"))
        #expect(preview.contains(entry))
        let bilingual = "book | bʊk | noun written work\n书籍；著作"
        let result = DictionaryText.present(bilingual, for: "book")
        #expect(result.hasPrefix("书籍"))
        #expect(result.contains(bilingual))
    }
}

extension DictionaryTests {
    @Test func phraseDoesNotBorrowHeadwordTranslation() {
        let entry = "look 注视，观看。look after 照料；照顾。"
        #expect(DictionaryText.present(entry, for: "look after").hasPrefix("照料"))
    }

    @Test func repeatedPreviewAndNoVoice() async {
        let speaker = Speaker()
        speaker.voices = []
        let service = TestDictionary(["trees":"trees noun"])
        let session = DictionarySession(service: service, speaker: speaker)
        await session.search("trees").value
        await session.search("trees").value
        #expect(await service.requests == ["trees"])
        session.play("en-US")
        #expect(speaker.spoken == nil)
        #expect(session.definition == "trees noun")
    }
}

extension DictionaryTests {
    @Test func joinedNounsRequireAnActualPhraseEntry() async {
        let service = TestDictionary([
            "work out": "workout noun an exercise session.",
            "work": "work verb perform tasks. work out calculate the answer: work out a cost.",
            "look up": "lookup noun information retrieval.",
            "look": "look verb see. look up find information in a book.",
            "break down": "breakdown noun a failure.",
            "break": "break verb split. break down cease functioning.",
            "take off": "takeoff noun departure.",
            "take": "take verb carry. take off become airborne.",
            "turn on": "turn-on noun a stimulus.",
            "turn": "turn verb rotate. at every turn on every occasion. turn on activate a device.",
            "put off": "put-off noun a delay.",
            "put": "put verb place: never put off your work. put offers forward."
        ])
        let session = DictionarySession(service: service, speaker: Speaker())
        for (phrase, meaning) in [("work out","calculate"), ("look up","find information"),
                                  ("break down","cease"), ("take off","become airborne"), ("turn on","activate")] {
            await session.search(phrase).value
            #expect(session.term == phrase)
            #expect(session.definition.hasPrefix(phrase + " " + meaning))
        }
        await session.search("put off").value
        #expect(session.definition.contains("未找到"))
        #expect(session.choices.contains("put"))
        await session.select("put").value
        #expect(session.definition.contains("place"))
    }

    @Test func punctuationThenLemmaKeepsMeaningfulMarks() async {
        let service = TestDictionary(["level off":"steady", "make out":"discern", "U.S.":"country",
                                      "don't":"do not", "self-attention":"compound", "exact!":"original"])
        let speaker = Speaker()
        let session = DictionarySession(service: service, speaker: speaker)
        for (raw, expected, meaning) in [("levels off.","level off","steady"), ("make out,","make out","discern"),
                                        ("（“levels off!”）","level off","steady"), ("‘U.S.’","U.S.","country"),
                                        ("don't","don't","do not"), ("self-attention","self-attention","compound"),
                                        ("exact!","exact!","original")] {
            await session.search(raw).value
            #expect(session.choices.first == raw)
            #expect(session.choices.contains(expected))
            #expect(session.term == expected)
            #expect(session.definition == meaning)
            session.play("en-US")
            #expect(speaker.spoken == expected)
        }
        #expect(await service.requests.prefix(3) == ["levels off.", "levels off", "level off"])
    }

    @Test func adjacentTranslationsStayInTheirOwnSense() async {
        for separator in [" ", "\n"] {
            let entry = ["look verb 看。", "look after take care of someone.", "look ahead 展望未来。"].joined(separator: separator)
            let session = DictionarySession(service: TestDictionary(["look after":entry]), speaker: Speaker())
            await session.search("look after").value
            #expect(session.definition.hasPrefix("look after take care of someone"))
            #expect(!session.definition.contains("展望未来"))
            #expect(!DictionaryText.present(entry, for: "look").hasPrefix("展望未来"))
        }
        let japanese = "search verb find. 検索する。"
        #expect(DictionaryText.present(japanese, for: "search") == japanese)
        let kanji = "search verb find\n検索"
        #expect(DictionaryText.present(kanji, for: "search") == kanji)
        let good = "look 看。look after 照顾某人。look ahead 展望未来。"
        #expect(DictionaryText.present(good, for: "look after").hasPrefix("照顾某人"))
    }
}

extension DictionaryTests {
    @Test func numberedAndFlattenedBilingualSenses() {
        let numbered = "move verb 移动。move on 1 continue walking 2 change a subject 改变话题。"
        let result = DictionaryText.present(numbered, for: "move on")
        #expect(result.contains("continue walking"))
        #expect(!result.contains("改变话题"))
        let flat = "look after care for a child look ahead 展望未来。"
        #expect(!DictionaryText.present(flat, for: "look after").contains("展望未来"))
    }
}

extension DictionaryTests {
    @Test func accentedJoinedEntryFallsBackToVerbPhrase() async {
        let service = TestDictionary([
            "working out": "wo\u{300}rking-o\u{301}ut名詞U算出; トレーニング",
            "work out": "workout noun an exercise session.",
            "work": "work verb perform tasks. work out calculate the cost.",
            "taking off": "tàking‑óff名詞 departure",
            "take off": "take off become airborne.",
            "looking up": "looking up finding information.",
            "look up": "look up search."
        ])
        let session = DictionarySession(service: service, speaker: Speaker())
        for (raw, term, meaning) in [("working out","work out","calculate"), ("taking off","take off","airborne"),
                                     ("looking up","looking up","finding information")] {
            await session.search(raw).value
            #expect(session.choices.first == raw)
            #expect(session.term == term)
            #expect(session.definition.contains(meaning))
        }
        #expect(!(await service.requests).contains("look up"))
    }

    @Test func semicolonSeparatesAdjacentPhrasesButNotChineseGlosses() {
        for next in ["look ahead: 展望未来。", "look forward to 期待某事。", "turn around 转身离开。"] {
            let text = "look after take care of someone; " + next
            let result = DictionaryText.present(text, for: "look after")
            #expect(result.hasPrefix("look after take care of someone"))
            #expect(!result.contains(next.prefix(8)))
        }
        let bilingual = "look after 照料；照顾; look ahead: 展望未来。"
        #expect(DictionaryText.present(bilingual, for: "look after").hasPrefix("照料；照顾"))
        #expect(DictionaryText.present(bilingual, for: "look ahead").hasPrefix("展望未来"))
    }

    @Test func dottedSenseNumbersPreserveFirstExplanation() {
        let text = "look after 1. take care of someone 2. protect something 保护某物。"
        let result = DictionaryText.present(text, for: "look after")
        #expect(result.contains("take care of someone"))
        #expect(!result.contains("保护某物"))
        let bilingual = "care for 1. provide care 照料；照顾 2. like 喜欢。"
        #expect(DictionaryText.present(bilingual, for: "care for").hasPrefix("照料；照顾"))
    }
}

extension DictionaryTests {
    @Test func joinedInflectionCanUseLemmaParentWithoutDirectPhraseHit() async {
        let service = TestDictionary([
            "setting up": "sètting-úp名詞 establishment",
            "set": "set verb place. set up establish a system."
        ])
        let session = DictionarySession(service: service, speaker: Speaker())
        await session.search("setting up").value
        #expect(session.term == "set up")
        #expect(session.definition.hasPrefix("set up establish"))
    }
}
