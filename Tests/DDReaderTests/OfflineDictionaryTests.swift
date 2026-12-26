import AppKit
import Foundation
import Testing
@testable import DDReader

/// A few lines as Scripts/build-dictionary.py writes them.
private let lines = [
    "analyses\t\tpl. 分析, 检验\t\t0:analysis/1:s\t\t\t",
    "analyses\t>analyse:3",
    "analyses\t>analysis:s",
    "analysis\təˈnælisis\tn. 分析, 分解\tn. an investigation of the parts of a whole\ts:analyses\tcet4\t900\t1200",
    "embed\timˈbed\tvt. 使插入, 使嵌入\tv. fix or set securely\ti:embedding\tgre\t9000\t",
    "embedding\temˈbediŋ\t[化] 埋置\\n[医] 包埋, 植入\tv fix or set securely\t0:embed/1:i\t\t27523\t27600",
    "embedding\t>embed:i",
    "etc.\t\t以及其他等等\tr continuing in the same way\t\t\t\t",
    "find\tfaind\tvt. 找到, 发现, 查明\tv. come upon\tp:found/d:found\tzk gk\t200\t150",
    "found\tfaund\tvt. 建立, 创立\\nfind的过去式和过去分词\tv. set up\t0:find/1:pd\t\t2664\t2608",
    "found\t>find:pd",
    "level\tˈlevl\tn. 水平, 水准\\nvt. 弄平\tn. height above ground\ti:leveling/3:levels\tgk\t800\t700",
    "level off\t\t平整, 变平, 稳定\t\t\t\t\t",
    "leveling\t>level:i",
    "levels\t>level:3",
    "loss function\t\t[计] 损失函数\\n[经] 功能损失\t\t\t\t\t",
    "meet\tmiːt\tvt. 遇见, 会见\tv. come together\ti:meeting\tzk gk\t300\t200",
    "meeting\tˈmiːtiŋ\tn. 会议, 会面\tn. a formally arranged gathering\ti:meeting/s:meetings\t\t772\t457",
    "meeting\t>meet:i",
    "model\tˈmɒdl\tn. 模型, 模特儿\tn. a simplified description\ts:models\tzk gk toefl\t500\t600",
    "models\tˈmɒdlz\tn. 模型( model的名词复数 )\t\t0:model/1:s\t\t\t",
    "models\t>model:3s",
    "Polish\tˈpəʊliʃ\ta. 波兰的\ta. of Poland\t\t\t4000\t",
    "polish\tˈpɔliʃ\tn. 光泽, 上光剂\\nvt. 擦亮\tv. make shiny\t\tcet6\t5200\t",
    "ran\træn\trun的过去式\tv move fast by using one's feet\t0:run/1:p\t\t\t",
    "ran\t>run:p",
    "run\trʌn\tn. 跑, 赛跑\\nvi. 跑, 奔跑\tn. a score in baseball\\nv. move fast\tp:ran/d:run/i:running/3:runs\tzk gk\t200\t210",
    "running\t>run:i",
    "state-of-the-art\t\ta. 已经发展的, 最新型的\ts. the highest level of development\t\t\t\t",
    "throughput\tˈθruːput\tn. 生产量, 通过量\\n[化] 通过量; 产量\tn. output relative to input\ts:throughputs\t\t21109\t21800"
]

private func dictionary(_ entries: [String] = lines) -> OfflineDictionary {
    OfflineDictionary(data: Data((entries.joined(separator: "\n") + "\n").utf8))
}

@Suite struct OfflineDictionaryTests {
    @Test func everyLineIsFound() throws {
        let words = dictionary()
        for line in lines where !line.contains("\t>") {
            let word = line.components(separatedBy: "\t")[0]
            #expect(words.rows(for: word).contains { $0.hasPrefix(word + "\t") }, "\(word)")
        }
        #expect(words.rows(for: "analyses").count == 3)
        #expect(words.rows(for: "THROUGHPUT").count == 1)
    }

    @Test func whatIsNotThereIsNotFound() {
        let words = dictionary()
        for word in ["", "a", "aardvark", "zzz", "xzqq", "through", "throughputs!", "level of", "\t", ">run"] {
            #expect(words.rows(for: word).isEmpty, "\(word)")
        }
        #expect(OfflineDictionary(data: Data()).entry(for: "run") == nil)
        #expect(dictionary(["run\trʌn\tn. 跑\t\t\t\t\t"]).entry(for: "walk") == nil)
    }

    /// A download cut short or a file from another version must not crash the reader.
    @Test func aDamagedFileIsHarmless() {
        for text in ["\n\n\n", "run", "run\t", "\trun\t", "run\t>", "run\t>walk", "run\t>run:p", "no newline\tat the end"] {
            _ = OfflineDictionary(data: Data(text.utf8)).entry(for: "run")
        }
        var bytes = Data("run\t".utf8)
        bytes.append(contentsOf: [0xFF, 0xFE, 0x0A])
        _ = OfflineDictionary(data: bytes).entry(for: "run")
    }

    @Test func anEntryHasItsParts() throws {
        let entry = try #require(dictionary().entry(for: "model"))
        #expect(entry.word == "model" && entry.sound == "ˈmɒdl" && entry.lookedUp == nil)
        #expect(entry.chinese == ["n. 模型, 模特儿"])
        #expect(entry.english == ["n. a simplified description"])
        #expect(entry.forms == [.init(kind: "s", word: "models")])
        #expect(entry.exams == ["zk", "gk", "toefl"])
        #expect(entry.commonness == 5)
    }

    @Test func commonnessGoesByTheBetterRank() {
        for (now, bnc, stars) in [("200", "", 5), ("", "2000", 5), ("30000", "4999", 4), ("9000", "", 3),
                                  ("19999", "0", 2), ("60000", "60000", 1), ("", "", 0), ("x", "-3", 0)] {
            let entry = dictionary(["word\t\t释义\t\t\t\t\(now)\t\(bnc)"]).entry(for: "word")
            #expect(entry?.commonness == stars, "\(now) \(bnc)")
        }
    }

    @Test func punctuationAndLineBreaksAroundAWordDoNotMatter() {
        let words = dictionary()
        for text in ["throughput", "Throughput", " throughput, ", "“throughput”", "(throughput).", "through-\nput", "through\u{AD}put", "throughput’s"] {
            #expect(words.entry(for: text)?.word == "throughput", "\(text)")
        }
        // The full stop belongs to an abbreviation.
        #expect(words.entry(for: "etc.")?.word == "etc.")
        #expect(words.entry(for: "state-of-the-art")?.word == "state-of-the-art")
        #expect(words.entry(for: "State of the art")?.word == "state-of-the-art")
        #expect(words.entry(for: "level  off")?.word == "level off")
    }

    @Test func capitalsChooseBetweenTwoWords() {
        let words = dictionary()
        #expect(words.entry(for: "Polish")?.chinese == ["a. 波兰的"])
        #expect(words.entry(for: "polish")?.chinese.first == "n. 光泽, 上光剂")
        #expect(words.entry(for: "POLISH")?.chinese.first == "n. 光泽, 上光剂")
    }

    // MARK: Inflected words

    @Test func aBareFormLeadsToItsWord() throws {
        let words = dictionary()
        for (form, word) in [("ran", "run"), ("models", "model"), ("levels", "level"), ("Running", "run")] {
            let entry = try #require(words.entry(for: form), "\(form)")
            #expect(entry.word == word && entry.lookedUp == form, "\(form)")
        }
        #expect(words.entry(for: "ran")?.bases == [.init(word: "run", kinds: "p")])
    }

    /// 会议 must not turn into 遇见.
    @Test func aWordOfItsOwnIsKept() throws {
        let meeting = try #require(dictionary().entry(for: "meeting"))
        #expect(meeting.word == "meeting" && meeting.lookedUp == nil)
        #expect(meeting.chinese == ["n. 会议, 会面"])
        #expect(meeting.bases == [.init(word: "meet", kinds: "i")])
    }

    /// “We found that …” is about 找到, not 建立.
    @Test func theCommonerReadingOfAFormComesFirst() throws {
        let found = try #require(dictionary().entry(for: "found"))
        #expect(found.word == "found" && found.bases == [.init(word: "find", kinds: "pd")])
        #expect(found.chinese == ["find的过去式和过去分词：找到, 发现", "vt. 建立, 创立"])
        // Rarer than the word itself: the order of the dictionary stays.
        let rare = dictionary(["bore\t\tvt. 使厌烦\\nbear的过去式\t\t0:bear/1:p\t\t100\t", "bore\t>bear:p", "bear\t\tvt. 忍受\t\t\t\t9000\t"].sorted())
        #expect(rare.entry(for: "bore")?.chinese == ["vt. 使厌烦", "bear的过去式"])
    }

    /// Only 埋置 in chemistry says nothing about an embedding in a paper.
    @Test func aFormKnownOnlyInOtherFieldsLeadsToItsWord() {
        #expect(dictionary().entry(for: "embedding")?.word == "embed")
    }

    @Test func aFormOfTwoWordsStaysAndNamesBoth() throws {
        let entry = try #require(dictionary().entry(for: "analyses"))
        #expect(entry.word == "analyses" && entry.chinese == ["pl. 分析, 检验"])
        #expect(entry.bases.map { $0.word } == ["analyse", "analysis"])
    }

    @Test func phrasesAreFoundInTheirForms() {
        let words = dictionary()
        #expect(words.entry(for: "levels off")?.word == "level off")
        #expect(words.entry(for: "leveling off")?.word == "level off")
        #expect(words.entry(for: "loss functions")?.word == "loss function")
        #expect(words.entry(for: "loss-function")?.word == "loss function")
        #expect(words.entry(for: "loss of function") == nil)
    }

    @Test func endingsAreGuessedOnlyWhenNothingElseHelps() {
        let words = dictionary()
        #expect(words.entry(for: "throughputs")?.word == "throughput")
        #expect(words.entry(for: "embedded")?.word == "embed")
        #expect(words.entry(for: "modeling")?.word == "model")
        #expect(words.entry(for: "runes") == nil)
    }
}

// MARK: - The text on the card

@Suite struct OfflineAnswerTests {
    private func answer(_ term: String, target: String = "zh-Hans") throws -> OfflineAnswer {
        let entry = try #require(dictionary().entry(for: term))
        return try #require(OfflineAnswer(entry, target: target))
    }

    @Test @MainActor func theCardGetsOneOrTwoShortLines() throws {
        let short = Gloss.short(try answer("throughput").short)
        #expect(short.sound == "ˈθruːput")
        #expect(short.lines == ["n.  生产量, 通过量", "通过量; 产量"])
        let level = Gloss.short(try answer("levels").short)
        #expect(level.lines == ["n.  水平, 水准", "vt.  弄平"])
        // A phrase has no sound and stands alone.
        let phrase = Gloss.short(try answer("level off").short)
        #expect(phrase.sound.isEmpty && phrase.lines == ["平整, 变平, 稳定"])
    }

    /// The card has room for two lines. A long first one would push the verb out.
    @Test @MainActor func longLinesAreCutOnTheCardAndWholeInTheDetails() throws {
        let line = "run\t\tn. 跑, 赛跑, 奔跑, 奔跑的路程, 趋向, 流出, 运转时间, 连续\\nvi. 跑\t\t\t\t\t"
        let entry = try #require(dictionary([line]).entry(for: "run"))
        let answer = try #require(OfflineAnswer(entry, target: "zh-Hans"))
        #expect(Gloss.short(answer.short).lines == ["n.  跑, 赛跑, 奔跑, 奔跑的路程", "vi.  跑"])
        #expect(answer.text.contains("运转时间, 连续"))
    }

    @Test func theDetailsSayHowCommonItIsAndItsForms() throws {
        let more = try answer("levels").more
        #expect(more.contains("常用度 ★★★★★ 最常用"))
        #expect(more.contains("高考"))
        #expect(more.contains("词形：现在分词 leveling，第三人称单数 levels"))
        #expect(more.contains("levels 是 level 的第三人称单数"))
        // Nothing is known about how often a phrase is used, so nothing is said.
        let phrase = try answer("level off")
        #expect(phrase.more.isEmpty)
    }

    @Test func aWordOfItsOwnStillNamesWhereItComesFrom() throws {
        let meeting = try answer("meeting").more
        #expect(meeting.contains("也是 meet 的现在分词"))
        let two = try answer("analyses").more
        #expect(two.contains("analyse 的第三人称单数") && two.contains("analysis 的复数"))
    }

    @Test func traditionalReadersGetTraditionalChinese() throws {
        let text = try answer("throughput", target: "zh-Hant").short
        #expect(text.contains("生產量") && !text.contains("产"))
    }

    @Test func otherReadersGetTheEnglishDefinition() throws {
        for target in ["en", "ja", "ko"] {
            let short = try answer("throughput", target: target).short
            #expect(short.contains("output relative to input") && !short.contains("生产量"), "\(target)")
        }
        // The dictionary's own letters for the parts of speech are spelled out.
        #expect(OfflineAnswer.spelledOut("s. forsaken by its owner") == "adj. forsaken by its owner")
        #expect(OfflineAnswer.spelledOut("r in the open") == "adv. in the open")
        #expect(OfflineAnswer.spelledOut("v. t. To transfer") == "v. t. To transfer")
        #expect(OfflineAnswer.spelledOut("A kind of divorce") == "A kind of divorce")
        // Without one there is nothing to show them.
        let phrase = try #require(dictionary().entry(for: "loss function"))
        #expect(OfflineAnswer(phrase, target: "ja") == nil)
        // Chinese school exams mean nothing to them.
        let more = try answer("model", target: "en").more
        #expect(!more.contains("高考") && more.contains("托福"))
    }
}

// MARK: - Together with the macOS dictionary

@MainActor
@Suite(.exclusive) struct OfflineSessionTests {
    private func languages(_ target: String) -> TranslationLanguages {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("DD-target-\(UUID().uuidString).json")
        let languages = TranslationLanguages(storageURL: url)
        languages.setTarget(target)
        return languages
    }

    private func session(_ system: [String: String], target: String = "zh-Hans", offline: OfflineDictionary? = dictionary())
        -> DictionarySession {
        DictionarySession(service: TestDictionary(system), speaker: Speaker(), etymology: nil,
                          languages: languages(target), offline: offline)
    }

    @Test func aWordIsExplainedWithoutAnyDictionaryOfTheMac() async {
        let session = session([:])
        await session.search("Throughput").value
        #expect(session.found && session.source == "离线词典 ECDICT")
        #expect(session.definition.contains("生产量") && session.definition.contains("常用度"))
        #expect(session.leading.contains("生产量") && !session.leading.contains("常用度"))
        #expect(Gloss.explains(session.leading, in: "zh-Hans"))
    }

    @Test func bothDictionariesAreShownTheOfflineOneFirst() async throws {
        let session = session(["throughput": "throughput noun the amount of material passing through."])
        await session.search("throughput").value
        #expect(session.source == "离线词典 ECDICT ＋ Test")
        let offline = try #require(session.definition.range(of: "生产量"))
        let system = try #require(session.definition.range(of: "material passing through"))
        #expect(offline.lowerBound < system.lowerBound)
        #expect(session.definition.contains("\n\nTest\n"))
        #expect(!session.leading.contains("material"))
    }

    /// 英和 on a Japanese Mac explains more to a Japanese reader than an English definition.
    @Test func aDictionaryInTheReadersLanguageGoesFirst() async throws {
        let session = session(["throughput": "throughput 名詞 スループット、処理量。"], target: "ja")
        await session.search("throughput").value
        #expect(session.leading.contains("スループット") && !session.leading.contains("output relative"))
        #expect(session.definition.contains("output relative to input"))
        #expect(session.source == "Test ＋ 离线词典 ECDICT")
    }

    @Test func aFormIsKeptUnderItsWord() async {
        let session = session(["models": "models noun plural."])
        await session.search("models").value
        #expect(session.term == "model" && session.choices.contains("model"))
        await session.search("analyses").value
        #expect(session.term == "analyses")
        #expect(session.choices.contains("analyse") && session.choices.contains("analysis"))
        await session.select("analysis").value
        #expect(session.term == "analysis" && session.definition.contains("分解"))
    }

    @Test func aPhraseIsFoundWhereTheMacHasNone() async {
        let session = session(["loss": "loss noun losing.", "function": "function noun purpose."])
        await session.search("loss functions").value
        #expect(session.term == "loss function" && session.leading.contains("损失函数"))
    }

    @Test func aMissSaysSoAndDoesNotAskForADictionaryAnEnglishReaderHas() async {
        let session = session([:])
        await session.search("xzqq").value
        #expect(!session.found && session.definition.contains("未找到"))
        #expect(!session.definition.contains("未检测到"))
    }

    @Test func otherLanguagesAndSentencesAreLeftAlone() async {
        let session = session([:])
        session.languageHint = { "de" }
        await session.search("model").value
        #expect(!session.found)
        session.languageHint = nil
        await session.search("the model runs a level off analyses of throughput").value
        #expect(session.isSentence && !session.found)
    }

    @Test func withoutTheFileEverythingIsAsBefore() async {
        let session = session(["throughput": "throughput noun rate."], offline: nil)
        await session.search("throughput").value
        #expect(session.definition == "throughput noun rate." && session.leading == session.definition)
        #expect(session.source == "Test")
        session.clear()
        #expect(session.leading.isEmpty)
    }

    @Test func whatWasLookedUpIsRememberedWithBothEntries() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("DD-offline-\(UUID().uuidString)")
        let store = VocabularyStore(storageURL: folder.appendingPathComponent("vocabulary.json"), debounceInterval: 0)
        let session = session(["throughput": "throughput noun amount. ORIGIN from through and put."])
        session.vocabulary = store
        let context = WordContext(documentFingerprint: "a", bookTitle: "Paper", pageIndex: 2, pageLabel: nil,
                                  sentence: "Throughput rises.", surface: "Throughput", lookedUpAt: Date())
        await session.search("Throughput", context: context).value
        let entry = try #require(store.entry(forKey: "throughput"))
        #expect(entry.definition.contains("生产量") && entry.definition.contains("amount"))
        // The origin is the Mac's, without what came from the other dictionary.
        #expect(entry.etymologies == [StoredEtymology(text: "from through and put.", source: "Test", link: nil)])
    }
}

// MARK: - The file that comes with the app

@Suite struct OfflineDictionaryFileTests {
    /// Only where Scripts/build-dictionary.py has run; a plain checkout has no dictionary.
    @Test func theRealDictionaryAnswersAtOnce() throws {
        guard let url = OfflineDictionary.fileURL(), let words = OfflineDictionary(url: url) else { return }
        for (term, word, meaning) in [("throughput", "throughput", "通过量"), ("models", "model", "模型"), ("ran", "run", "跑"),
                                      ("gradient descent", "gradient descent", "梯度下降"), ("loss functions", "loss function", "损失函数"),
                                      ("in terms of", "in terms of", "根据"), ("e.g.", "e.g.", "举例"), ("Attention", "attention", "注意")] {
            let entry = try #require(words.entry(for: term), "\(term)")
            #expect(entry.word == word && entry.chinese.joined().contains(meaning), "\(term): \(entry)")
        }
        #expect(words.entry(for: "xzqq") == nil)
        let clock = ContinuousClock()
        let time = clock.measure { for _ in 0..<200 { _ = words.entry(for: "heteroscedasticity") } }
        #expect(time < .milliseconds(400), "\(time)")
    }

    @Test func theLicenceIsBesideIt() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let licence = try String(contentsOf: root.appendingPathComponent("Resources/Dictionary/ECDICT-LICENSE.txt"), encoding: .utf8)
        #expect(licence.contains("MIT License") && licence.contains("Linwei"))
    }
}
