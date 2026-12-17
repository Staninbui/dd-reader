import Testing
@testable import DDReader

@MainActor
@Suite(.exclusive)
struct PhraseContrastTests {
    @Test func foreignHeadwordFallsBackWithoutChangingSelectionCandidate() async {
        let dictionary = TestDictionary([
            "coming out": "カミングアウト 5coming-out（名）スル 公表すること。",
            "come out": "come verb approach. come out 1 (of a fact) emerge or become known: the facts came out.",
            "going out": "外出（名）出かけること。",
            "go out": "go verb move. go out 1 leave home."
        ])
        let speaker = Speaker()
        let session = DictionarySession(service: dictionary, speaker: speaker)
        for (selection, base, meaning) in [("coming out","come out","become known"), ("going out","go out","leave home")] {
            await session.search(selection).value
            #expect(session.choices.first == selection)
            #expect(session.term == base)
            #expect(session.definition.prefix(90).contains(meaning))
            session.play("en-US")
            #expect(speaker.spoken == base)
        }
    }

    @Test func preferIndependentEntryOverLongerExpressions() async {
        let parent = "make verb create. PHRASES make up one's mind make a decision: he made up his mind. " +
            "PHRASAL VERBS make up 1 (make something up) invent a story: she made up a story. " +
            "make up for compensate for a loss. make up to seek favour."
        let service = TestDictionary(["make up":"makeup noun cosmetics.", "make":parent,
                                      "make up for":parent, "make up one's mind":parent])
        let session = DictionarySession(service: service, speaker: Speaker())
        for raw in ["making up", "make up"] {
            await session.search(raw).value
            let first = session.definition.prefix { $0 != "\n" }
            #expect(session.term == "make up")
            #expect(first.contains("invent a story"))
            #expect(!first.contains("one's mind"))
            #expect(session.choices.first == raw)
        }
        await session.search("make up for").value
        #expect(session.definition.hasPrefix("make up for compensate"))
        await session.search("make up one's mind").value
        #expect(session.definition.hasPrefix("make up one's mind make a decision"))
    }

    @Test func longerEntriesAloneDoNotQualify() async {
        let service = TestDictionary([
            "look up":"lookup noun retrieval.", "look":"look verb see. look up to (look up to someone) admire.",
            "give up":"give up on 1 lose hope.",
            "take off":"take verb carry. take off one's hat express respect."
        ])
        let session = DictionarySession(service: service, speaker: Speaker())
        for term in ["look up", "give up", "take off"] {
            await session.search(term).value
            #expect(session.definition.contains("未找到可靠的短语释义"))
            #expect(session.source.isEmpty)
        }
    }

    @Test func matchingBilingualHeadwordStillWins() async {
        let service = TestDictionary(["coming out":"coming out become known 公开披露。", "come out":"unwanted"])
        let session = DictionarySession(service: service, speaker: Speaker())
        await session.search("coming out").value
        #expect(session.term == "coming out")
        #expect(session.definition.contains("公开披露"))
        #expect(await service.requests == ["coming out"])
    }
}

extension PhraseContrastTests {
    @Test func summaryEndsBeforeNextLongerHeading() async {
        let service = TestDictionary([
            "bring up":"bring up 1 raise a topic. bring up to date inform someone.",
            "call on":"call verb speak. call on request help. call on someone to do something ask them to act."
        ])
        let session = DictionarySession(service: service, speaker: Speaker())
        for term in ["bring up", "call on"] {
            await session.search(term).value
            let lead = String(session.definition.prefix { $0 != "\n" })
            #expect(lead.hasPrefix(term))
            #expect(!lead.contains(". " + term))
        }
    }
}
