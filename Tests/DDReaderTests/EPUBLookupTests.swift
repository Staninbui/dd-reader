import AppKit
import Foundation
import Network
import os
import PDFKit
import Testing
import WebKit
@testable import DDReader

private actor EPUBStubExplainer: AIExplaining {
    struct Call: Sendable, Equatable {
        let request: ExplainRequest
        let endpoint: URL
        let model: String
        let key: String?
    }

    private(set) var calls: [Call] = []
    let reply: String
    let holdFirst: Bool
    let started = AsyncStream<Void>.makeStream()
    private var continuation: CheckedContinuation<Void, Never>?

    init(reply: String = "这是 EPUB 上下文解释。", holdFirst: Bool = false) {
        self.reply = reply
        self.holdFirst = holdFirst
    }

    func release() {
        continuation?.resume()
        continuation = nil
    }

    func explain(_ request: ExplainRequest, endpoint: URL, model: String, key: String?) async throws -> String {
        calls.append(Call(request: request, endpoint: endpoint, model: model, key: key))
        if holdFirst, calls.count == 1 {
            try await withTaskCancellationHandler {
                await withCheckedContinuation { cont in
                    continuation = cont
                    started.continuation.yield(())
                }
                try Task.checkCancellation()
            } onCancel: {
                Task { await self.release() }
            }
        }
        return reply + " [" + request.selection + "]"
    }
}

private actor EPUBCaptureTransport: AIHTTPTransport {
    private(set) var requests: [URLRequest] = []
    let replyContent: String

    init(replyContent: String = "这段话的意思是模型在长句中保持准确。") {
        self.replyContent = replyContent
    }

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        requests.append(request)
        let payload: [String: Any] = [
            "choices": [[
                "index": 0,
                "message": ["role": "assistant", "content": replyContent]
            ]]
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        return (data, 200)
    }
}

private actor EPUBSpyEtymologyService: EtymologyService {
    private(set) var calls: [String] = []
    func etymology(for term: String) async throws -> EtymologyLookup {
        calls.append(term)
        return .missing
    }
}

private final class EPUBMemoryKeyStore: AIKeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String]

    init(_ values: [String: String] = [:]) { self.values = values }

    func loadKey(account: String) throws -> String? { lock.withLock { values[account] } }
    func hasKey(account: String) -> Bool { lock.withLock { values[account] != nil } }
    func saveKey(_ key: String, account: String) throws { lock.withLock { values[account] = key } }
    func deleteKey(account: String) throws { lock.withLock { values[account] = nil } }
}

@MainActor
@Suite(.serialized, .exclusive)
struct EPUBLookupTests {
    private func hostInReadingWindow(
        _ view: EPUBReaderView,
        size: CGSize = CGSize(width: 900, height: 680)
    ) -> ReadingWindow {
        _ = NSApplication.shared
        let window = ReadingWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.isViewingEPUB = true
        window.epubReaderView = view
        view.frame = NSRect(origin: .zero, size: size)
        view.autoresizingMask = [.width, .height]
        window.contentView = view
        window.layoutIfNeeded()
        return window
    }

    private func waitForChapterText(_ substring: String, in view: EPUBReaderView) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(10)
        while clock.now < deadline {
            if let text = await view.renderedChapterText(), text.contains(substring) {
                return
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        let finalText = await view.renderedChapterText() ?? "<nil>"
        Issue.record("Timed out waiting for chapter text containing '\(substring)'; got: \(finalText.prefix(200))")
    }

    private func makeSampleEPUB(in dir: URL, filename: String = "secret-book-title-sample.epub") throws -> URL {
        try TestEPUBBuilder.makeEPUB(
            in: dir,
            filename: filename,
            title: "Lookup Test Book",
            language: "en",
            chapters: [
                TestEPUBChapter(
                    id: "ch1",
                    href: "ch1.xhtml",
                    title: "Chapter One",
                    xhtml: """
                    <?xml version="1.0" encoding="UTF-8"?>
                    <html xmlns="http://www.w3.org/1999/xhtml">
                    <head><title>Chapter One</title></head>
                    <body>
                      <h1>Chapter One</h1>
                      <p>Earlier context appears before the key paragraph in chapter one.</p>
                      <p>She read a naïve résumé in Paris. Fig. 4 shows 3.14 works well.</p>
                      <p>Later context follows immediately after the key paragraph in chapter one.</p>
                    </body>
                    </html>
                    """
                ),
                TestEPUBChapter(
                    id: "ch2",
                    href: "ch2.xhtml",
                    title: "Chapter Two",
                    xhtml: """
                    <?xml version="1.0" encoding="UTF-8"?>
                    <html xmlns="http://www.w3.org/1999/xhtml">
                    <head><title>Chapter Two</title></head>
                    <body>
                      <h1>Chapter Two</h1>
                      <p>CHAPTER_TWO_SECRET_MARKER must never leak into chapter one context.</p>
                    </body>
                    </html>
                    """
                )
            ]
        )
    }

    private func makeJapaneseEPUB(in dir: URL) throws -> URL {
        try TestEPUBBuilder.makeEPUB(
            in: dir,
            filename: "japanese-ruby.epub",
            title: "日本語サンプル",
            language: "ja",
            chapters: [
                TestEPUBChapter(
                    id: "ja1",
                    href: "ja1.xhtml",
                    title: "第1章",
                    xhtml: """
                    <?xml version="1.0" encoding="UTF-8"?>
                    <html xmlns="http://www.w3.org/1999/xhtml">
                    <head><title>第1章</title></head>
                    <body>
                      <p>注意機構を用いた翻訳モデルは精度が高い。</p>
                      <p><ruby>漢<rt>かん</rt>字<rt>じ</rt></ruby>の読み方を確認する。</p>
                    </body>
                    </html>
                    """
                )
            ]
        )
    }

    private func makeIsolatedAI(
        in dir: URL,
        service: AIServiceSettings?,
        explainer: any AIExplaining,
        onlineAllowed: Bool = false,
        key: String? = nil
    ) -> (model: AIExplainModel, settings: AISettingsStore, online: OnlineAccess) {
        let settings = AISettingsStore(storageURL: dir.appendingPathComponent("ai-service.json"))
        if let service { settings.save(service) }
        let online = OnlineAccess(storageURL: dir.appendingPathComponent("online-access.json"))
        if onlineAllowed { online.setEnabled(.ai, true) }
        let keys = EPUBMemoryKeyStore()
        if let key, let endpoint = settings.endpoint {
            try? keys.saveKey(key, account: AIEndpoint.keyAccount(for: endpoint))
        }
        let model = AIExplainModel(explainer: explainer, settings: settings, keys: keys, online: online)
        return (model, settings, online)
    }

    // MARK: - Test 1: Word lookup (English, accented, CJK/ruby) without VocabularyStore writes

    @Test func wordLookupPopulatesDictionaryAndSpeechWithoutWritingVocabulary() async throws {
        let dir = try TestEPUBBuilder.makeTempDir(prefix: "DD-EPUB-Lookup-Word")
        defer { try? FileManager.default.removeItem(at: dir) }

        let bookURL = try makeSampleEPUB(in: dir)
        let jaURL = try makeJapaneseEPUB(in: dir)

        let vocabURL = dir.appendingPathComponent("vocab.json")
        let vocab = VocabularyStore(storageURL: vocabURL)

        let speaker = Speaker()
        speaker.voices = ["en-US", "ja-JP"]
        let dictService = TestDictionary([
            "Paris": "Paris noun 巴黎",
            "naïve": "naïve adjective 天真的",
            "翻訳": "翻訳 名詞 ほんやく",
            "漢字": "漢字 名詞 かんじ"
        ])
        let dictionary = DictionarySession(service: dictService, speaker: speaker, etymology: nil)
        let translator = FixtureTranslator()
        let translation = TranslationModel(service: translator)
        let languages = TranslationLanguages(storageURL: dir.appendingPathComponent("translation-languages.json"))

        let session = EPUBSession()
        try session.open(bookURL)
        let readerView = EPUBReaderView(
            session: session,
            dictionary: dictionary,
            translation: translation,
            ai: makeIsolatedAI(in: dir, service: nil, explainer: EPUBStubExplainer()).model,
            translationLanguages: languages
        )
        let window = hostInReadingWindow(readerView)
        defer { window.close() }

        try await waitForChapterText("naïve", in: readerView)

        // Hover lookup on accented Latin word
        let naivePoint = try #require(await readerView.pointInView(forFirstOccurrenceOf: "naïve"))
        await readerView.hoverLookUpAndWait(at: naivePoint)
        try await waitUntil { !dictionary.searching && dictionary.term == "naïve" }

        #expect(!readerView.lookupCard.isHidden)
        #expect(readerView.lookupPanel.queryText == "naïve")
        #expect(dictionary.found)
        #expect(dictionary.definition.contains("天真的"))
        #expect(!readerView.lookupPanel.lead.content.gloss.isEmpty)

        // Speak pronunciation
        readerView.lookupPanel.speakCurrentWord()
        #expect(speaker.spoken == "naïve")

        // Selection lookup via ⌘D (querySelection)
        let selected = await readerView.selectSubstringInDOM("Paris")
        #expect(selected)
        await readerView.queryCurrentSelectionAndWait()
        try await waitUntil { !dictionary.searching && dictionary.term == "Paris" }
        #expect(readerView.lookupPanel.queryText == "Paris")
        #expect(dictionary.definition.contains("巴黎"))

        // Switch to Japanese EPUB with <ruby><rt> and verify furigana exclusion
        try session.open(jaURL)
        try await waitForChapterText("翻訳", in: readerView)
        #expect(readerView.lookupCard.isHidden)
        #expect(dictionary.term.isEmpty)

        let kanjiPoint = try #require(await readerView.pointInView(forFirstOccurrenceOf: "漢"))
        await readerView.hoverLookUpAndWait(at: kanjiPoint)
        try await waitUntil { !dictionary.searching && !dictionary.term.isEmpty }
        #expect(readerView.lookupPanel.queryText.contains("漢"))
        #expect(!readerView.lookupPanel.queryText.contains("かん"))
        #expect(!readerView.lookupPanel.queryText.contains("じ"))

        // Step 2 boundary: zero writes to VocabularyStore
        #expect(dictionary.vocabulary == nil)
        #expect(vocab.entries.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: vocabURL.path))
    }

    // MARK: - Test 2: Sentence expansion (整句 / ⇧⌘D) & restore trigger automatic translation

    @Test func sentenceExpansionAndRestoreTriggerAutomaticTranslation() async throws {
        let dir = try TestEPUBBuilder.makeTempDir(prefix: "DD-EPUB-Lookup-Sentence")
        defer { try? FileManager.default.removeItem(at: dir) }

        // Pure Swift unit check for EPUBTextExtractor.sentence(covering:in:)
        let block = "She read a naïve résumé in Paris. Fig. 4 shows 3.14 works well."
        let showsRange = (block as NSString).range(of: "shows")
        let expanded = try #require(EPUBTextExtractor.sentence(covering: showsRange, in: block))
        #expect(expanded.sentence == "Fig. 4 shows 3.14 works well.")

        let phraseRange = (block as NSString).range(of: "naïve résumé")
        let expandedPhrase = try #require(EPUBTextExtractor.sentence(covering: phraseRange, in: block))
        #expect(expandedPhrase.sentence == "She read a naïve résumé in Paris.")

        let bookURL = try makeSampleEPUB(in: dir)
        let dictionary = DictionarySession(service: TestDictionary(["shows": "shows verb 展示"]), speaker: Speaker(), etymology: nil)
        let translator = FixtureTranslator()
        let translation = TranslationModel(service: translator)
        let languages = TranslationLanguages(storageURL: dir.appendingPathComponent("translation-languages.json"))

        let session = EPUBSession()
        try session.open(bookURL)
        let readerView = EPUBReaderView(
            session: session,
            dictionary: dictionary,
            translation: translation,
            ai: makeIsolatedAI(in: dir, service: nil, explainer: EPUBStubExplainer()).model,
            translationLanguages: languages
        )
        let window = hostInReadingWindow(readerView)
        defer { window.close() }

        try await waitForChapterText("3.14", in: readerView)

        let showsPoint = try #require(await readerView.pointInView(forFirstOccurrenceOf: "shows"))
        await readerView.hoverLookUpAndWait(at: showsPoint)
        try await waitUntil { !dictionary.searching && dictionary.term == "shows" }
        #expect(readerView.lookupPanel.queryText == "shows")
        #expect(!readerView.lookupPanel.isSentenceExpanded)

        // Expand to whole sentence via ⇧⌘D
        await readerView.toggleSentenceExpansionAndWait()
        try await waitUntil {
            if case .result = translation.state { return true }
            return false
        }
        #expect(readerView.lookupPanel.isSentenceExpanded)
        #expect(readerView.lookupPanel.queryText == "Fig. 4 shows 3.14 works well.")
        #expect(translator.inputs.last == "Fig. 4 shows 3.14 works well.")
        #expect(readerView.lookupPanel.lead.translatedText == "译：Fig. 4 shows 3.14 works well.")

        // Restore original word selection via ⇧⌘D again
        await readerView.toggleSentenceExpansionAndWait()
        try await waitUntil { !dictionary.searching && readerView.lookupPanel.queryText == "shows" }
        #expect(!readerView.lookupPanel.isSentenceExpanded)
    }

    // MARK: - Test 3: Drag selection filtering, hover modifier setting, and manual query edit

    @Test func dragSelectionFilteringAndManualQueryEdit() async throws {
        let dir = try TestEPUBBuilder.makeTempDir(prefix: "DD-EPUB-Lookup-Gestures")
        defer { try? FileManager.default.removeItem(at: dir) }

        let punctBook = try TestEPUBBuilder.makeEPUB(
            in: dir,
            filename: "punct.epub",
            title: "Punctuation Book",
            language: "en",
            chapters: [
                TestEPUBChapter(
                    id: "p1",
                    href: "p1.xhtml",
                    title: "One",
                    xhtml: """
                    <?xml version="1.0" encoding="UTF-8"?>
                    <html xmlns="http://www.w3.org/1999/xhtml">
                    <body><p>... throughput levels off quickly.</p></body>
                    </html>
                    """
                )
            ]
        )

        let dictionary = DictionarySession(
            service: TestDictionary(["throughput": "throughput noun 吞吐量", "quickly": "quickly adv 迅速地"]),
            speaker: Speaker(),
            etymology: nil
        )
        let translator = FixtureTranslator()
        let translation = TranslationModel(service: translator)
        let languages = TranslationLanguages(storageURL: dir.appendingPathComponent("translation-languages.json"))

        let session = EPUBSession()
        try session.open(punctBook)
        let readerView = EPUBReaderView(
            session: session,
            dictionary: dictionary,
            translation: translation,
            ai: makeIsolatedAI(in: dir, service: nil, explainer: EPUBStubExplainer()).model,
            translationLanguages: languages
        )
        let window = hostInReadingWindow(readerView)
        defer { window.close() }

        try await waitForChapterText("throughput", in: readerView)

        // Punctuation-only selection should not trigger lookup after drag
        #expect(await readerView.selectSubstringInDOM("..."))
        await readerView.lookUpCurrentSelectionIfWorthwhileAndWait()
        #expect(readerView.lookupCard.isHidden)
        #expect(dictionary.term.isEmpty)

        // Meaningful selection triggers lookup
        #expect(await readerView.selectSubstringInDOM("throughput"))
        await readerView.lookUpCurrentSelectionIfWorthwhileAndWait()
        try await waitUntil { !dictionary.searching && dictionary.term == "throughput" }
        #expect(!readerView.lookupCard.isHidden)

        // Manual edit in query field re-runs dictionary + updates AI request
        readerView.lookupPanel.submitEditedQuery("quickly")
        try await waitUntil { !dictionary.searching && dictionary.term == "quickly" }
        #expect(readerView.lookupPanel.queryText == "quickly")
        #expect(dictionary.definition.contains("迅速地"))
        #expect(readerView.lookupPanel.aiBar.model.request?.selection == "quickly")
    }

    // MARK: - Test 4: Ask AI chapter-only context, tooltip preview, consent gate, wire body, chapter cancel

    @Test func askAIUsesChapterOnlyContextRespectsConsentAndCancelsOnChapterSwitch() async throws {
        let dir = try TestEPUBBuilder.makeTempDir(prefix: "DD-EPUB-Lookup-AI")
        defer { try? FileManager.default.removeItem(at: dir) }

        let bookURL = try makeSampleEPUB(in: dir, filename: "PRIVATE_FILENAME_TOKEN.epub")
        let cloud = AIServiceSettings(baseURL: "https://api.deepseek.com", model: "deepseek-chat")
        let explainer = EPUBStubExplainer(reply: "这是云端解释。")
        let (aiModel, settings, online) = makeIsolatedAI(
            in: dir,
            service: cloud,
            explainer: explainer,
            onlineAllowed: false,
            key: "sk-test-epub-key"
        )

        let session = EPUBSession()
        try session.open(bookURL)
        let readerView = EPUBReaderView(
            session: session,
            dictionary: DictionarySession(service: TestDictionary([:]), speaker: Speaker(), etymology: nil),
            translation: TranslationModel(service: FixtureTranslator()),
            ai: aiModel,
            translationLanguages: TranslationLanguages(storageURL: dir.appendingPathComponent("translation-languages.json"))
        )
        let window = hostInReadingWindow(readerView)
        defer { window.close() }

        try await waitForChapterText("naïve", in: readerView)

        #expect(await readerView.selectSubstringInDOM("naïve résumé in Paris"))
        await readerView.queryCurrentSelectionAndWait()

        let request = try #require(aiModel.request)
        #expect(request.selection == "naïve résumé in Paris")
        #expect(request.before.contains("Earlier context appears"))
        #expect(request.after.contains("Later context follows"))
        #expect(request.before.count <= ExplainRequest.contextLimit)
        #expect(request.after.count <= ExplainRequest.contextLimit)
        // Must NEVER leak chapter 2, filename, or book path
        let combined = request.before + "\n" + request.selection + "\n" + request.after
        #expect(!combined.contains("CHAPTER_TWO_SECRET_MARKER"))
        #expect(!combined.contains("PRIVATE_FILENAME_TOKEN"))
        #expect(!combined.contains(dir.path))

        // Tooltip preview shows exact sent payload
        let tooltip = readerView.lookupPanel.askButton.toolTip ?? ""
        #expect(tooltip.contains(AIExplainBar.preview(request)))
        #expect(tooltip.contains("naïve résumé in Paris"))

        // Cloud consent declined -> zero requests sent
        var consentPrompts = 0
        readerView.lookupPanel.onAskConsent = {
            consentPrompts += 1
            return false
        }
        readerView.lookupPanel.askButton.performClick(nil)
        #expect(consentPrompts == 1)
        #expect(await explainer.calls.isEmpty)
        #expect(readerView.lookupPanel.aiBar.isHidden)

        // Cloud consent granted -> request sent and answer rendered
        readerView.lookupPanel.onAskConsent = {
            consentPrompts += 1
            online.setEnabled(.ai, true)
            return true
        }
        readerView.lookupPanel.askButton.performClick(nil)
        await aiModel.pending?.value
        #expect(consentPrompts == 2)
        #expect(await explainer.calls.count == 1)
        #expect(await explainer.calls.first?.request == request)
        #expect(aiModel.state == .result("这是云端解释。 [naïve résumé in Paris]"))
        #expect(!readerView.lookupPanel.aiBar.isHidden)

        // Verify exact OpenAICompatibleExplainer HTTP wire payload on local endpoint
        let transport = EPUBCaptureTransport()
        let wireExplainer = OpenAICompatibleExplainer(transport: transport)
        let localSettings = AIServiceSettings(baseURL: "http://127.0.0.1:11999/v1", model: "fake")
        let localAI = AIExplainModel(
            explainer: wireExplainer,
            settings: settings,
            keys: EPUBMemoryKeyStore(),
            online: online
        )
        settings.save(localSettings)
        localAI.prepare(request)
        await localAI.explain()?.value
        let wireRequests = await transport.requests
        #expect(wireRequests.count == 1)
        let wireBodyData = try #require(wireRequests.first?.httpBody)
        let wireJSON = try #require(JSONSerialization.jsonObject(with: wireBodyData) as? [String: Any])
        let wireMessages = try #require(wireJSON["messages"] as? [[String: Any]])
        let wireUser = try #require(wireMessages.last?["content"] as? String)
        #expect(wireUser.contains("<selection>naïve résumé in Paris</selection>"))
        #expect(wireUser.contains("<before>"))
        #expect(wireUser.contains("<after>"))
        #expect(!wireUser.contains("CHAPTER_TWO_SECRET_MARKER"))
        #expect(!wireUser.contains("PRIVATE_FILENAME_TOKEN"))

        // Chapter switch cancels in-flight AI request cleanly
        let slowExplainer = EPUBStubExplainer(reply: "迟到的第一章回答", holdFirst: true)
        let slowAI = AIExplainModel(
            explainer: slowExplainer,
            settings: settings,
            keys: EPUBMemoryKeyStore(),
            online: online
        )
        let slowReader = EPUBReaderView(
            session: session,
            dictionary: DictionarySession(service: TestDictionary([:]), speaker: Speaker(), etymology: nil),
            translation: TranslationModel(service: FixtureTranslator()),
            ai: slowAI,
            translationLanguages: TranslationLanguages(storageURL: dir.appendingPathComponent("translation-languages-2.json"))
        )
        let slowWindow = hostInReadingWindow(slowReader)
        defer { slowWindow.close() }
        try await waitForChapterText("naïve", in: slowReader)
        #expect(await slowReader.selectSubstringInDOM("Paris"))
        await slowReader.queryCurrentSelectionAndWait()
        slowReader.lookupPanel.askButton.performClick(nil)
        for await _ in slowExplainer.started.stream { break }
        #expect(slowAI.state == .explaining)

        // Switch chapter while AI is in-flight
        session.nextChapter()
        await slowExplainer.release()
        await slowAI.pending?.value
        try await waitForChapterText("CHAPTER_TWO_SECRET_MARKER", in: slowReader)
        #expect(slowAI.request == nil)
        #expect(slowReader.lookupCard.isHidden)
        if case .result = slowAI.state {
            Issue.record("Stale chapter 1 AI answer must not appear after switching to chapter 2")
        }
    }

    // MARK: - Test 5: Floating card bounds, pinned right sidebar, narrow 4-language layout, Esc dismissal

    @Test func floatingCardBoundsPinnedSidebarNarrowLayoutAndEscapeDismissal() async throws {
        let dir = try TestEPUBBuilder.makeTempDir(prefix: "DD-EPUB-Lookup-Layout")
        defer { try? FileManager.default.removeItem(at: dir) }

        let bookURL = try makeSampleEPUB(in: dir)
        let dictionary = DictionarySession(service: TestDictionary(["Paris": "Paris noun 巴黎"]), speaker: Speaker(), etymology: nil)
        let session = EPUBSession()
        try session.open(bookURL)
        let readerView = EPUBReaderView(
            session: session,
            dictionary: dictionary,
            translation: TranslationModel(service: FixtureTranslator()),
            ai: makeIsolatedAI(in: dir, service: nil, explainer: EPUBStubExplainer()).model,
            translationLanguages: TranslationLanguages(storageURL: dir.appendingPathComponent("translation-languages.json"))
        )
        let window = hostInReadingWindow(readerView, size: CGSize(width: 860, height: 640))
        defer { window.close() }

        try await waitForChapterText("Paris", in: readerView)

        let parisPoint = try #require(await readerView.pointInView(forFirstOccurrenceOf: "Paris"))
        await readerView.hoverLookUpAndWait(at: parisPoint)
        try await waitUntil { !dictionary.searching && dictionary.term == "Paris" }
        readerView.layoutSubtreeIfNeeded()

        // Floating card fits strictly within webView frame (never overlaps top/bottom bar or overflows)
        #expect(!readerView.lookupCard.isHidden)
        #expect(readerView.webView.frame.contains(readerView.lookupCard.frame))

        // Pin right sidebar via ⇧⌘S
        let unpinnedWebWidth = readerView.webView.frame.width
        window.toggleSidebar()
        readerView.layoutSubtreeIfNeeded()
        #expect(readerView.lookupPanel.pinned)
        #expect(readerView.webView.frame.width < unpinnedWebWidth - 200)
        #expect(readerView.lookupCard.frame.minX >= readerView.webView.frame.maxX - 1)
        #expect(!readerView.lookupCard.isHidden)

        // Window resize while pinned keeps webView and sidebar flush in the same layout pass (P2-1)
        window.setContentSize(NSSize(width: 760, height: 640))
        readerView.layoutSubtreeIfNeeded()
        #expect(abs(readerView.webView.frame.maxX - readerView.lookupCard.frame.minX) <= 1)
        window.setContentSize(NSSize(width: 860, height: 640))
        readerView.layoutSubtreeIfNeeded()

        // Unpin via ⇧⌘S restores full webView width
        window.toggleSidebar()
        readerView.layoutSubtreeIfNeeded()
        #expect(!readerView.lookupPanel.pinned)
        #expect(abs(readerView.webView.frame.width - unpinnedWebWidth) < 2)

        // Return to text / Esc dismisses floating card and restores focus to webView
        window.returnToText()
        #expect(readerView.lookupCard.isHidden)
        #expect(dictionary.term.isEmpty)
        #expect(window.firstResponder === readerView.webView || (window.firstResponder as? NSView)?.isDescendant(of: readerView.webView) == true)

        // Narrow 280pt sidebar check across all 4 languages
        for language in AppLanguage.allCases {
            AppLanguage.$forNow.withValue(language) {
                let panel = EPUBLookupPanel(
                    dictionary: DictionarySession(service: TestDictionary(["Paris": "Paris noun 巴黎"]), speaker: Speaker(), etymology: nil),
                    translation: TranslationModel(service: FixtureTranslator()),
                    ai: AIExplainModel(
                        explainer: EPUBStubExplainer(),
                        settings: AISettingsStore(storageURL: dir.appendingPathComponent("ai-\(language.rawValue).json")),
                        keys: EPUBMemoryKeyStore(),
                        online: OnlineAccess(storageURL: dir.appendingPathComponent("online-\(language.rawValue).json"))
                    )
                )
                let host = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 600))
                panel.translatesAutoresizingMaskIntoConstraints = false
                host.addSubview(panel)
                NSLayoutConstraint.activate([
                    panel.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 12),
                    panel.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -12),
                    panel.topAnchor.constraint(equalTo: host.topAnchor, constant: 10)
                ])
                panel.show(EPUBLookupTarget(
                    text: "Paris",
                    sentence: "She read a naïve résumé in Paris.",
                    chapterIndex: 0,
                    chapterCount: 2,
                    chapterTitle: "Chapter One",
                    blockIndex: 1,
                    blockText: "She read a naïve résumé in Paris.",
                    blockStartInChapter: 0,
                    selectionRangeInBlock: NSRange(location: 27, length: 5),
                    sentenceRangeInBlock: NSRange(location: 0, length: 33),
                    chapterPlainText: "She read a naïve résumé in Paris.",
                    rangeInChapter: NSRange(location: 27, length: 5),
                    anchorRectInView: CGRect(x: 100, y: 200, width: 40, height: 18),
                    isSentenceExpanded: false,
                    original: nil,
                    isHover: false
                ))
                for isPinned in [false, true] {
                    if panel.pinned != isPinned { panel.togglePin() }
                    panel.fit(width: 256)
                    host.layoutSubtreeIfNeeded()
                    #expect(!panel.askButton.isHidden, "\(language) pinned=\(isPinned)")
                    #expect(panel.askButton.frame.maxX <= panel.bounds.width + 1, "\(language) pinned=\(isPinned)")
                    #expect(panel.askButton.frame.width >= panel.askButton.intrinsicContentSize.width - 1, "\(language) pinned=\(isPinned)")
                    if isPinned {
                        #expect(!panel.dictionaryBar.isHidden, "\(language)")
                        #expect(panel.dictionaryBar.frame.maxX <= panel.bounds.width + 1, "\(language)")
                        #expect(!panel.translationBar.isHidden, "\(language)")
                        #expect(panel.translationBar.frame.maxX <= panel.bounds.width + 1, "\(language)")
                    }
                }
            }
        }
    }

    // MARK: - Test 6: Security isolation holds during hover lookup, selection, expansion, and Ask AI

    @Test func hostileEPUBLookupMaintainsZeroExternalNetworkAndScriptIsolation() async throws {
        let dir = try TestEPUBBuilder.makeTempDir(prefix: "DD-EPUB-Lookup-Sec")
        defer { try? FileManager.default.removeItem(at: dir) }

        let connectionCount = OSAllocatedUnfairLock(initialState: 0)
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: params)
        let queue = DispatchQueue(label: "ddreader.test.epub.lookup.loopback")
        let portReady = OSAllocatedUnfairLock(initialState: Optional<UInt16>.none)

        listener.newConnectionHandler = { conn in
            connectionCount.withLock { $0 += 1 }
            conn.cancel()
        }
        listener.stateUpdateHandler = { state in
            if case .ready = state, let port = listener.port?.rawValue {
                portReady.withLock { $0 = port }
            }
        }
        listener.start(queue: queue)
        defer { listener.cancel() }

        let clock = ContinuousClock()
        let listenDeadline = clock.now + .seconds(5)
        while portReady.withLock({ $0 }) == nil, clock.now < listenDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let port = try #require(portReady.withLock { $0 })

        let hostileXHTML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml">
        <head>
          <title>Hostile Lookup</title>
          <script>window.__pwned = 1; fetch('http://127.0.0.1:\(port)/script');</script>
          <link rel="stylesheet" href="http://127.0.0.1:\(port)/ext.css"/>
        </head>
        <body onload="window.__pwned = 2">
          <p onclick="window.__pwned = 3">Sanitized prose contains throughput cleanly.</p>
          <img src="http://127.0.0.1:\(port)/tracker.png" alt="ext"/>
        </body>
        </html>
        """

        let hostileEPUB = try TestEPUBBuilder.makeEPUB(
            in: dir,
            filename: "hostile-lookup.epub",
            title: "Hostile",
            chapters: [TestEPUBChapter(id: "c1", href: "c1.xhtml", title: "C1", xhtml: hostileXHTML)]
        )

        let localSettings = AIServiceSettings(baseURL: "http://127.0.0.1:11999/v1", model: "fake")
        let explainer = EPUBStubExplainer(reply: "安全解释")
        let (aiModel, _, _) = makeIsolatedAI(in: dir, service: localSettings, explainer: explainer)
        let dictionary = DictionarySession(service: TestDictionary(["throughput": "throughput noun 吞吐量"]), speaker: Speaker(), etymology: nil)

        let session = EPUBSession()
        try session.open(hostileEPUB)
        let readerView = EPUBReaderView(
            session: session,
            dictionary: dictionary,
            translation: TranslationModel(service: FixtureTranslator()),
            ai: aiModel,
            translationLanguages: TranslationLanguages(storageURL: dir.appendingPathComponent("translation-languages.json"))
        )
        let window = hostInReadingWindow(readerView)
        defer { window.close() }

        try await waitForChapterText("throughput", in: readerView)

        // Perform hover lookup, sentence expansion, and Ask AI
        let wordPoint = try #require(await readerView.pointInView(forFirstOccurrenceOf: "throughput"))
        await readerView.hoverLookUpAndWait(at: wordPoint)
        try await waitUntil { !dictionary.searching && dictionary.term == "throughput" }
        await readerView.toggleSentenceExpansionAndWait()
        readerView.lookupPanel.askButton.performClick(nil)
        await aiModel.pending?.value

        try await Task.sleep(for: .milliseconds(250))

        #expect(connectionCount.withLock { $0 } == 0)
        #expect(readerView.webView.configuration.defaultWebpagePreferences.allowsContentJavaScript == false)
        let pwned = try await readerView.webView.evaluateJavaScript("Boolean(window.__pwned)", in: nil, contentWorld: .page) as? Bool
        #expect(pwned == false)
        let hostPwned = try await readerView.webView.evaluateJavaScript("Boolean(window.__pwned)", in: nil, contentWorld: EPUBReaderView.hostWorld) as? Bool
        #expect(hostPwned == false)
        // Verify script content is absent from ExplainRequest context
        let req = try #require(aiModel.request)
        #expect(!req.before.contains("__pwned") && !req.after.contains("__pwned"))
    }

    // MARK: - Test 7: Menu validation enables Step 2 commands only & preserves PDF mode

    @Test func menuValidationEnablesStep2OnlyAndSwitchingToPDFDismissesEPUBLookup() async throws {
        let dir = try TestEPUBBuilder.makeTempDir(prefix: "DD-EPUB-Lookup-Menu")
        defer { try? FileManager.default.removeItem(at: dir) }

        let bookURL = try makeSampleEPUB(in: dir)
        let session = EPUBSession()
        try session.open(bookURL)
        let dictionary = DictionarySession(service: TestDictionary(["Paris": "Paris noun 巴黎"]), speaker: Speaker(), etymology: nil)
        let epubView = EPUBReaderView(
            session: session,
            dictionary: dictionary,
            translation: TranslationModel(service: FixtureTranslator()),
            ai: makeIsolatedAI(in: dir, service: nil, explainer: EPUBStubExplainer()).model,
            translationLanguages: TranslationLanguages(storageURL: dir.appendingPathComponent("translation-languages.json"))
        )

        let window = ReadingWindow(
            contentRect: NSRect(x: 0, y: 0, width: 860, height: 640),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }

        let reader = Reader()
        window.reader = reader
        let workspace = ReadingWorkspace(reader: reader)
        let libraryStore = LibraryStore(
            storageURL: dir.appendingPathComponent("library.json"),
            coverDirectory: dir.appendingPathComponent("covers", isDirectory: true)
        )
        let noteStore = NoteStore(storageURL: dir.appendingPathComponent("notes.json"))
        let welcome = WelcomeView(openTarget: window, openAction: #selector(ReadingWindow.openSearch), sampleAction: #selector(ReadingWindow.openSearch))
        let libraryView = LibraryView(store: libraryStore, notes: noteStore, welcome: welcome)
        window.library = libraryView

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 860, height: 640))
        epubView.frame = container.bounds
        workspace.frame = container.bounds
        libraryView.frame = container.bounds
        container.addSubview(workspace)
        container.addSubview(epubView)
        container.addSubview(libraryView)
        window.contentView = container

        var state = ReaderDocumentState()
        state.activateEPUB(window: window, workspace: workspace, epubReaderView: epubView, libraryView: libraryView)

        func makeItem(_ selector: Selector) -> NSMenuItem {
            let item = NSMenuItem(title: "Item", action: selector, keyEquivalent: "")
            item.target = window
            return item
        }

        // Step 2 commands enabled in EPUB mode
        #expect(window.validateMenuItem(makeItem(#selector(ReadingWindow.querySelection))))
        #expect(window.validateMenuItem(makeItem(#selector(ReadingWindow.toggleSentence))))
        #expect(window.validateMenuItem(makeItem(#selector(ReadingWindow.toggleSidebar))))
        #expect(window.validateMenuItem(makeItem(#selector(ReadingWindow.returnToText))))

        // Step 3/4 PDF commands remain disabled in EPUB mode
        #expect(!window.validateMenuItem(makeItem(#selector(ReadingWindow.highlightSelection))))
        #expect(!window.validateMenuItem(makeItem(#selector(ReadingWindow.markSelectionAs(_:)))))
        #expect(!window.validateMenuItem(makeItem(#selector(ReadingWindow.removeHighlightsInSelection))))
        #expect(!window.validateMenuItem(makeItem(#selector(ReadingWindow.composeNote))))
        #expect(!window.validateMenuItem(makeItem(#selector(ReadingWindow.addStickyNote))))
        #expect(!window.validateMenuItem(makeItem(#selector(ReadingWindow.addTextBox))))
        #expect(!window.validateMenuItem(makeItem(#selector(ReadingWindow.toggleNotesSidebar))))
        #expect(!window.validateMenuItem(makeItem(#selector(ReadingWindow.openSearch))))

        // Open an EPUB lookup, then switch to PDF mode -> EPUB lookup is dismissed
        try await waitForChapterText("Paris", in: epubView)
        let point = try #require(await epubView.pointInView(forFirstOccurrenceOf: "Paris"))
        await epubView.hoverLookUpAndWait(at: point)
        #expect(!epubView.lookupCard.isHidden)

        state.activatePDF(window: window, workspace: workspace, epubReaderView: epubView, libraryView: libraryView)
        #expect(!window.isViewingEPUB)
        #expect(epubView.lookupCard.isHidden)
        #expect(dictionary.term.isEmpty)
    }

    // MARK: - Test 8: ReadingWindow events (hover modifier, Esc), auto-translate unexplained, etymology, overlong AI guard

    @Test func windowEventsUnexplainedAutoTranslateEtymologyAndOverlongGuard() async throws {
        let dir = try TestEPUBBuilder.makeTempDir(prefix: "DD-EPUB-Lookup-Extra")
        defer { try? FileManager.default.removeItem(at: dir) }

        let longBody = String(repeating: "word ", count: 500)
        let epubURL = try TestEPUBBuilder.makeEPUB(
            in: dir,
            filename: "extra.epub",
            title: "Extra Test",
            language: "en",
            chapters: [
                TestEPUBChapter(
                    id: "e1",
                    href: "e1.xhtml",
                    title: "Extra",
                    xhtml: """
                    <?xml version="1.0" encoding="UTF-8"?>
                    <html xmlns="http://www.w3.org/1999/xhtml">
                    <body>
                      <p>unexplainedword appears inside throughput levels off here.</p>
                      <p>\(longBody)</p>
                    </body>
                    </html>
                    """
                )
            ]
        )

        let online = OnlineAccess(storageURL: dir.appendingPathComponent("online.json"))
        let etymologySpy = EPUBSpyEtymologyService()
        let dictService = TestDictionary([
            "throughput": "throughput noun 吞吐量",
            "levels": "levels noun 水平",
            "off": "off adv 离开"
        ])
        let dictionary = DictionarySession(service: dictService, speaker: Speaker(), etymology: etymologySpy, online: online)
        let translator = FixtureTranslator()
        let translation = TranslationModel(service: translator)
        let languages = TranslationLanguages(storageURL: dir.appendingPathComponent("langs.json"))
        let aiExplainer = EPUBStubExplainer(reply: "编辑后解释")
        let (aiModel, _, _) = makeIsolatedAI(
            in: dir,
            service: AIServiceSettings(baseURL: "http://127.0.0.1:11999/v1", model: "fake"),
            explainer: aiExplainer
        )

        let session = EPUBSession()
        try session.open(epubURL)
        let readerView = EPUBReaderView(
            session: session,
            dictionary: dictionary,
            translation: translation,
            ai: aiModel,
            translationLanguages: languages
        )
        let window = hostInReadingWindow(readerView)
        defer { window.close() }
        window.scheduleLookup = { _, work in work.perform() }

        let gestures = LookupGestures(storageURL: dir.appendingPathComponent("gestures.json"))
        window.gestures = gestures

        try await waitForChapterText("unexplainedword", in: readerView)

        // 1. Hover modifier OFF does not trigger lookup card on mouseMoved
        gestures.setHoverModifier(.off)
        let unexplainedPoint = try #require(await readerView.pointInView(forFirstOccurrenceOf: "unexplainedword"))
        let ptInWindow = readerView.convert(unexplainedPoint, to: nil)
        if let moveOff = NSEvent.mouseEvent(
            with: .mouseMoved,
            location: ptInWindow,
            modifierFlags: .option,
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 0,
            pressure: 0
        ) {
            window.sendEvent(moveOff)
        }
        try await Task.sleep(for: .milliseconds(80))
        #expect(readerView.lookupCard.isHidden)

        // 2. Hover modifier OPTION triggers lookup card and auto-translates unexplained word
        gestures.setHoverModifier(.option)
        if let moveOn = NSEvent.mouseEvent(
            with: .mouseMoved,
            location: ptInWindow,
            modifierFlags: .option,
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 0,
            pressure: 0
        ) {
            window.sendEvent(moveOn)
        }
        try await waitUntil {
            if case .result = translation.state { return true }
            return false
        }
        #expect(!readerView.lookupCard.isHidden)
        #expect(readerView.lookupPanel.queryText == "unexplainedword")
        #expect(readerView.lookupPanel.lead.translatedText == "译：unexplainedword")

        // 2b. Re-hovering the exact same word does not re-trigger translation (P2-2)
        let translateCountBeforeJitter = translator.inputs.count
        await readerView.hoverLookUpAndWait(at: unexplainedPoint)
        #expect(translator.inputs.count == translateCountBeforeJitter)

        // 3. Esc key event dismisses floating card and clears temporary hover DOM selection
        if let esc = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            characters: "\u{1B}",
            charactersIgnoringModifiers: "\u{1B}",
            isARepeat: false,
            keyCode: 53
        ) {
            window.sendEvent(esc)
        }
        #expect(readerView.lookupCard.isHidden)
        let clearClock = ContinuousClock()
        let clearDeadline = clearClock.now + .seconds(3)
        var cleared = false
        while clearClock.now < clearDeadline {
            if let sel = try? await readerView.webView.evaluateJavaScript(
                "window.getSelection() ? window.getSelection().toString() : ''",
                in: nil,
                contentWorld: EPUBReaderView.hostWorld
            ) as? String, sel.isEmpty {
                cleared = true
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(cleared)

        // 4. Phrase lookup + switching to word via DictionaryBar + offline etymology tab makes 0 network calls (P2-5c)
        #expect(await readerView.selectSubstringInDOM("throughput levels"))
        await readerView.queryCurrentSelectionAndWait()
        try await waitUntil { !dictionary.searching }
        #expect(dictionary.choices.contains("throughput"))
        #expect(dictionary.choices.contains("levels"))
        await dictionary.select("levels").value
        #expect(dictionary.term == "levels")
        #expect(dictionary.definition.contains("水平"))
        dictionary.showEtymology(true)
        #expect(dictionary.etymologyLoading == false)
        #expect(!dictionary.etymologyNote.isEmpty)
        #expect(await etymologySpy.calls.isEmpty)

        // 5. Overlong selection (> 2000 chars) disables Ask AI button cleanly with guidance tooltip
        let overlong = String(repeating: "word ", count: 450).trimmingCharacters(in: .whitespaces)
        #expect(overlong.count > ExplainRequest.selectionLimit)
        #expect(await readerView.selectSubstringInDOM(overlong))
        await readerView.queryCurrentSelectionAndWait()
        #expect(aiModel.request == nil)
        #expect(!readerView.lookupPanel.askButton.isEnabled)
        #expect(!(readerView.lookupPanel.askButton.toolTip ?? "").isEmpty)

        // 6. P1-1: Empty margin hover / empty query clears lookupTask so hasActiveLookup returns false
        window.returnToText()
        readerView.hoverLookUp(at: NSPoint(x: 2, y: readerView.bounds.height - 60))
        try await waitUntil { !readerView.hasActiveLookup }
        #expect(!readerView.hasActiveLookup)
        #expect(readerView.lookupCard.isHidden)

        // 7. P1-2: Editing query field keeps Ask AI button enabled so clicking Ask AI without Return works
        #expect(await readerView.selectSubstringInDOM("throughput"))
        await readerView.queryCurrentSelectionAndWait()
        readerView.lookupPanel.showDetails(true)
        readerView.layoutSubtreeIfNeeded()
        func findTextField(in view: NSView) -> NSTextField? {
            if let tf = view as? NSTextField, tf.isEditable { return tf }
            return view.subviews.lazy.compactMap { findTextField(in: $0) }.first
        }
        let queryField = try #require(findTextField(in: readerView.lookupPanel))
        window.makeFirstResponder(queryField)
        queryField.stringValue = "levels"
        readerView.lookupPanel.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: queryField))
        #expect(readerView.lookupPanel.askButton.isEnabled)
        readerView.lookupPanel.askButton.performClick(nil)
        await aiModel.pending?.value
        #expect(await aiExplainer.calls.last?.request.selection == "levels")

        // 8. P1-3: Double-click-and-drag preserves multi-word selection instead of overwriting with single word
        window.returnToText()
        #expect(await readerView.selectSubstringInDOM("throughput levels"))
        let startPt = try #require(await readerView.pointInView(forFirstOccurrenceOf: "throughput"))
        let endPt = try #require(await readerView.pointInView(forFirstOccurrenceOf: "levels"))
        let downWin = readerView.convert(startPt, to: nil)
        let upWin = readerView.convert(endPt, to: nil)
        if let downEvt = NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: downWin,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 2,
            pressure: 1
        ), let upEvt = NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: upWin,
            modifierFlags: [],
            timestamp: 0.05,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 2,
            clickCount: 2,
            pressure: 0
        ) {
            window.sendEvent(downEvt)
            // Keep multi-word DOM selection intact as WebKit would during double-click-and-drag
            _ = await readerView.selectSubstringInDOM("throughput levels")
            window.sendEvent(upEvt)
        }
        try await waitUntil { readerView.lookupPanel.queryText == "throughput levels" }
        #expect(readerView.lookupPanel.queryText == "throughput levels")

        // 9. P2-5a: ⇧⌘D (toggleSentence) with a DOM selection and NO open card expands directly to sentence
        window.returnToText()
        #expect(readerView.lookupCard.isHidden)
        #expect(await readerView.selectSubstringInDOM("levels"))
        await readerView.toggleSentenceExpansionAndWait()
        #expect(!readerView.lookupCard.isHidden)
        #expect(readerView.lookupPanel.isSentenceExpanded)
        #expect(readerView.lookupPanel.queryText == "unexplainedword appears inside throughput levels off here.")
    }
}
