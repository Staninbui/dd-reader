import AppKit
import Foundation
import Testing
@testable import DDReader

@MainActor
@Suite(.exclusive)
struct LanguageTests {
    private func temporaryLanguages() -> (TranslationLanguages, URL) {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("DDReader-language-\(UUID().uuidString)/translation-languages.json")
        return (TranslationLanguages(storageURL: url), url)
    }

    @Test nonisolated func scriptDecidesCJKLanguages() {
        #expect(LanguageDetector.detect("注意機構を用いた翻訳モデルは、長い文でも精度が落ちにくい。") == "ja")
        // English terms inside Japanese prose stay Japanese.
        #expect(LanguageDetector.detect("Transformer の self-attention は系列全体を見る。") == "ja")
        #expect(LanguageDetector.detect("注意力机制让模型在长句里也能找到关键的词。") == "zh-Hans")
        #expect(LanguageDetector.detect("這個模型的注意力機制讓長句裡的關鍵詞更容易被找到。") == "zh-Hant")
        #expect(LanguageDetector.detect("주의 메커니즘은 긴 문장에서도 중요한 단어를 찾는다.") == "ko")
        #expect(LanguageDetector.detect("Transformer 的自注意力机制") == "zh-Hans")
        // A Japanese name inside a long English paragraph does not make it Japanese.
        #expect(LanguageDetector.detect("We thank 山田さん for helpful comments on the attention experiments in this paper.") == "en")
        #expect(LanguageDetector.detect("Механизм внимания помогает модели") == "ru")
    }

    @Test nonisolated func latinTextUsesRecognizerOrBookLanguage() {
        #expect(LanguageDetector.detect("As the batch size increases, throughput levels off long before memory runs out.") == "en")
        #expect(LanguageDetector.detect("Der Durchsatz steigt mit der Batchgröße, bis der Speicher der Grafikkarte voll ist.") == "de")
        // One or two Latin words follow the book.
        #expect(LanguageDetector.detect("Durchsatz", hint: "de") == "de")
        #expect(LanguageDetector.detect("throughput") == "en")
        // An English term inside a Japanese book is still English.
        #expect(LanguageDetector.detect("attention", hint: "ja") == "en")
        // Kanji alone inside a Japanese book is Japanese, not Chinese.
        #expect(LanguageDetector.detect("注意機構", hint: "ja") == "ja")
        #expect(LanguageDetector.detect("  12 + 3 ", hint: "ja") == "ja")
        #expect(LanguageDetector.detect("") == "en")
    }

    @Test nonisolated func codesFallBackSafely() {
        #expect(ReadingLanguage.named("ja-JP") == .japanese)
        #expect(ReadingLanguage.named("zh-TW") == .traditionalChinese)
        #expect(ReadingLanguage.named("zh") == .simplifiedChinese)
        #expect(ReadingLanguage.named("xx") == .english)
        #expect(ReadingLanguage.named(nil) == .english)
    }

    @Test nonisolated func voicesFollowLanguage() {
        let installed = ["en-AU", "en-GB", "en-US", "ja-JP", "zh-CN", "zh-HK", "zh-TW", "fr-CA", "fr-FR"]
        #expect(ReadingLanguage.english.voices(among: installed) == ["en-US", "en-GB", "en-AU"])
        #expect(ReadingLanguage.japanese.voices(among: installed) == ["ja-JP"])
        #expect(ReadingLanguage.simplifiedChinese.voices(among: installed) == ["zh-CN"])
        #expect(ReadingLanguage.traditionalChinese.voices(among: installed) == ["zh-TW", "zh-HK"])
        #expect(ReadingLanguage.korean.voices(among: installed).isEmpty)
        #expect(ReadingLanguage.voiceTitle("ja-JP") == "日语")
        #expect(ReadingLanguage.voiceTitle("xx-YY") == "xx-YY")
    }

    @Test nonisolated func sentenceLengthCountsCharactersWithoutSpaces() {
        #expect(ReadingLanguage.isSentenceLike("levels off long before"))
        #expect(!ReadingLanguage.isSentenceLike("level off"))
        #expect(ReadingLanguage.isSentenceLike("注意機構を用いた翻訳モデル"))
        #expect(!ReadingLanguage.isSentenceLike("注意機構"))
    }

    @Test nonisolated func japaneseSelectionOffersWords() {
        let choices = PhraseCandidates.choices("「注意機構を用いた」", language: "ja")
        #expect(choices.first == "注意機構を用いた")
        #expect(choices.count >= 2)
        #expect(!choices.contains("を"))
        // Space-separated text keeps its old choices.
        #expect(PhraseCandidates.choices("levels off") == ["levels off", "levels", "off"])
    }

    @Test nonisolated func cjkLinesJoinWithoutSpace() {
        #expect(WordPreview.joinsWithoutSpace("機") && WordPreview.joinsWithoutSpace("を"))
        #expect(WordPreview.joinsWithoutSpace("。") && WordPreview.joinsWithoutSpace("，"))
        #expect(!WordPreview.joinsWithoutSpace("a") && !WordPreview.joinsWithoutSpace("한"))
    }

    @Test func pairLabelAndIdentity() {
        let pair = TranslationPair(source: "ja", target: "zh-Hans")
        #expect(pair.label == "日→简中" && !pair.isIdentity)
        #expect(TranslationPair.englishToChinese.label == "英→简中")
        #expect(TranslationPair(source: "zh-Hans", target: "zh-Hans").isIdentity)
    }

    @Test func preferencesPersistAndOverrideDetection() {
        let (languages, url) = temporaryLanguages()
        #expect(languages.target == "zh-Hans" && languages.sourceOverride == nil)
        #expect(languages.pair(for: "注意機構を用いた", hint: nil) == TranslationPair(source: "ja", target: "zh-Hans"))
        languages.setTarget("en")
        languages.setSourceOverride("de")
        languages.setTarget("fr") // Not offered as a target: ignored.
        let reloaded = TranslationLanguages(storageURL: url)
        #expect(reloaded.target == "en" && reloaded.sourceOverride == "de")
        #expect(reloaded.pair(for: "attention", hint: "ja") == TranslationPair(source: "de", target: "en"))
        reloaded.setSourceOverride(nil)
        #expect(TranslationLanguages(storageURL: url).sourceOverride == nil)
    }

    @Test func menuChangesLanguages() throws {
        _ = NSApplication.shared
        let (languages, _) = temporaryLanguages()
        let menu = NSMenu(title: "查询")
        // Menu items hold their target weakly; the app keeps the controller, so must the test.
        let controller = TranslationLanguageMenu(languages: languages)
        defer { withExtendedLifetime(controller) {} }
        controller.install(in: menu)
        let target = try #require(menu.item(withTitle: "翻译成")?.submenu)
        let source = try #require(menu.item(withTitle: "原文语言")?.submenu)
        target.performActionForItem(at: target.indexOfItem(withTitle: "繁体中文"))
        source.performActionForItem(at: source.indexOfItem(withTitle: "日语"))
        #expect(languages.target == "zh-Hant" && languages.sourceOverride == "ja")
        #expect(source.item(withTitle: "日语")?.state == .on && source.item(withTitle: "自动识别")?.state == .off)
        source.performActionForItem(at: source.indexOfItem(withTitle: "自动识别"))
        #expect(languages.sourceOverride == nil && source.item(withTitle: "自动识别")?.state == .on)
    }

    @Test func modelSendsPairToService() async {
        let service = FixtureTranslator()
        let model = TranslationModel(service: service)
        let pair = TranslationPair(source: "ja", target: "zh-Hans")
        await model.request("こんにちは", pair: pair).value
        #expect(service.pairs == [pair] && model.state == .result("译：こんにちは"))
    }

    @Test func barTranslatesJapaneseAndSkipsTextAlreadyInTarget() async {
        _ = NSApplication.shared
        let (languages, _) = temporaryLanguages()
        let service = FixtureTranslator()
        let model = TranslationModel(service: service)
        let bar = TranslationBar(model: model, languages: languages)
        bar.show("注意機構を用いた翻訳モデルは精度が高い。", automatic: true)
        await model.pending?.value
        #expect(service.pairs == [TranslationPair(source: "ja", target: "zh-Hans")])
        #expect(bar.pair.label == "日→简中")

        bar.show("注意力机制让模型在长句里也能找到关键的词。", automatic: true)
        #expect(bar.pair.isIdentity && model.state == .idle && service.inputs.count == 1)

        // Changing the target applies to the selection on screen.
        languages.setTarget("en")
        await model.pending?.value
        #expect(bar.pair == TranslationPair(source: "zh-Hans", target: "en"))
        #expect(service.pairs.last == TranslationPair(source: "zh-Hans", target: "en"))
    }

    @Test func dictionaryVoicesFollowTermLanguage() async {
        let (languages, _) = temporaryLanguages()
        let speaker = LanguageSpeaker()
        let session = DictionarySession(service: TestDictionary(["注意機構":"注意機構 ちゅういきこう", "attention":"attention noun"]),
                                        speaker: speaker, etymology: nil, languages: languages)
        session.languageHint = { "ja" }
        await session.search("注意機構").value
        #expect(session.language == "ja" && session.voices == ["ja-JP"])
        session.play("ja-JP")
        #expect(speaker.spoken == ["ja-JP": "注意機構"])
        await session.search("attention").value
        #expect(session.language == "en" && session.voices == ["en-US", "en-GB"])
        session.play("ja-JP") // Not a voice for this term.
        #expect(speaker.spoken.count == 1)
    }
}

@MainActor private final class LanguageSpeaker: Pronouncing {
    var spoken: [String: String] = [:]
    func voices(for language: String) -> [String] {
        ["en": ["en-US", "en-GB"], "ja": ["ja-JP"]][language] ?? []
    }
    func speak(_ term: String, language: String) { spoken[language] = term }
    func stop() {}
}
