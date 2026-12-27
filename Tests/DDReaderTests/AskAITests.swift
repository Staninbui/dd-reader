import AppKit
import PDFKit
import Testing
@testable import ColumnSamples
@testable import DDReader

private actor CountingExplainer: AIExplaining {
    private(set) var selections: [String] = []
    private(set) var models: [String] = []

    func explain(_ request: ExplainRequest, endpoint: URL, model: String, key: String?) async throws -> String {
        selections.append(request.selection)
        models.append(model)
        return "一句话的解释。"
    }
}

private final class HeldKeys: AIKeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var held: [String: String]
    init(_ held: [String: String] = [:]) { self.held = held }
    func loadKey(account: String) throws -> String? { lock.withLock { held[account] } }
    func hasKey(account: String) -> Bool { lock.withLock { held[account] != nil } }
    func saveKey(_ key: String, account: String) throws { lock.withLock { held[account] = key } }
    func deleteKey(account: String) throws { lock.withLock { held[account] = nil } }
}

private struct NoNetwork: AIHTTPTransport {
    func send(_ request: URLRequest) async throws -> (Data, Int) { throw URLError(.cannotConnectToHost) }
}

private func folder() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("DD-ask-\(UUID().uuidString)")
}

private let cloud = AIServiceSettings(baseURL: "https://api.deepseek.com", model: "deepseek-chat")
private let local = AIServiceSettings(baseURL: "http://127.0.0.1:11434/v1", model: "gemma4")

/// One way to the AI from a selection, one yes for the cloud, one choice of a model, and nothing
/// lost or widened for a reader who comes from the three of each.
@MainActor
@Suite(.exclusive)
struct AskAITests {
    // MARK: One yes

    private func stored(_ enabled: [String]) throws -> (OnlineAccess, URL) {
        let url = folder().appendingPathComponent("online-access.json")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let payload: [String: Any] = ["version": 1, "enabled": enabled]
        try JSONSerialization.data(withJSONObject: payload).write(to: url)
        return (OnlineAccess(storageURL: url), url)
    }

    @Test func aYesToOnePartIsNotAYesToAll() throws {
        for use in AIUse.allCases {
            let (access, _) = try stored([use.rawValue, "wiktionaryEtymology"])
            #expect(!access.isEnabled(.ai) && access.allowsPartOfAI, "\(use)")
            #expect(AIUse.allCases.filter { access.allows($0) } == [use], "what worked goes on working: \(use)")
            #expect(access.isEnabled(.wiktionaryEtymology))
            #expect(OnlineConsent.mark(.ai, access) == .mixed)
        }
        let (two, _) = try stored(["aiExplanation", "readingCompanion"])
        #expect(!two.isEnabled(.ai) && !two.allows(.assistant))
    }

    @Test func aYesToEachOfTheThreeIsAYesToAll() throws {
        let (access, _) = try stored(["aiExplanation", "readingCompanion", "assistantLibraryAndPageNotes"])
        #expect(access.isEnabled(.ai) && !access.allowsPartOfAI)
        #expect(AIUse.allCases.allSatisfy { access.allows($0) })
        #expect(OnlineConsent.mark(.ai, access) == .on)
        // From before the library was added: that one did not cover it.
        let (old, _) = try stored(["aiExplanation", "readingCompanion", "assistant"])
        #expect(!old.isEnabled(.ai) && !old.allows(.assistant))
        // Nor from before sticky notes and text boxes went along: the one question is asked again.
        let (before, _) = try stored(["aiExplanation", "readingCompanion", "assistantAndLibrary"])
        #expect(!before.isEnabled(.ai) && !before.allows(.assistant) && before.allows(.companion))
        for word in ["便签", "文本框"] { #expect(OnlineFeature.ai.consent.contains(word)) }
    }

    @Test func anEarlierPartialYesOutlivesOtherChanges() throws {
        let (access, url) = try stored(["readingCompanion"])
        access.setEnabled(.wiktionaryEtymology, true)
        let again = OnlineAccess(storageURL: url)
        #expect(again.isEnabled(.wiktionaryEtymology))
        #expect(again.allows(.companion) && !again.allows(.explanation) && !again.isEnabled(.ai))
    }

    @Test func turningItOnOrOffSettlesWhatWasLeft() throws {
        let (on, onURL) = try stored(["aiExplanation"])
        on.setEnabled(.ai, true)
        #expect(AIUse.allCases.allSatisfy { on.allows($0) } && !on.allowsPartOfAI)
        #expect(OnlineAccess(storageURL: onURL).isEnabled(.ai))
        on.setEnabled(.ai, false)
        #expect(!AIUse.allCases.contains { on.allows($0) }, "nothing comes back from before")

        let (off, offURL) = try stored(["aiExplanation"])
        var told = 0
        off.addObserver { told += 1 }
        off.setEnabled(.ai, false)
        #expect(told == 1 && !off.allows(.explanation))
        #expect(!OnlineAccess(storageURL: offURL).allows(.explanation))
    }

    @Test func theWordsBeforeTheYesNameAllThree() {
        #expect(OnlineFeature.allCases == [.wiktionaryEtymology, .ai, .citationLookup])
        for language in AppLanguage.allCases {
            AppLanguage.$forNow.withValue(language) {
                let words = OnlineFeature.ai.consent
                #expect(words.components(separatedBy: "\n· ").count == 4, "\(language)")
                #expect(words.contains("\(ExplainRequest.contextLimit)") && words.contains("240"), "\(language)")
                #expect(!words.contains("{"), "\(language)")
            }
        }
        #expect(OnlineFeature.ai.consent.contains("笔记") && OnlineFeature.ai.consent.contains("主动搭话"))
    }

    // MARK: One model

    private struct Choice {
        let shared: AISettingsStore
        let own: AISettingsStore
        let models: AssistantModels
    }

    /// `own` is what 1.4 to 1.6 kept for DD助手 alone.
    private func choice(shared: AIServiceSettings?, own: AIServiceSettings?) -> Choice {
        let dir = folder()
        let first = AISettingsStore(storageURL: dir.appendingPathComponent("ai-service.json"))
        let second = AISettingsStore(storageURL: dir.appendingPathComponent("assistant-model.json"))
        if let shared { first.save(shared) }
        if let own { second.save(own) }
        let models = AssistantModels(shared: first, own: second, keys: HeldKeys(),
                                     online: OnlineAccess(storageURL: dir.appendingPathComponent("online.json")),
                                     catalog: AIModelCatalog(transport: NoNetwork()), probe: AIModelCatalog(transport: NoNetwork()))
        return Choice(shared: first, own: second, models: models)
    }

    @Test func twoModelsFromBeforeStayUntilTheReaderPicks() {
        let two = choice(shared: local, own: cloud)
        #expect(two.models.model == cloud.model && two.shared.settings == local, "an update sends nothing to another service")
        #expect(!two.models.servesAll)
        two.models.choose(cloud.baseURL, cloud.model)
        #expect(two.shared.settings == cloud && two.own.settings == nil && two.models.servesAll)
        #expect(!FileManager.default.fileExists(atPath: two.own.storageURL.path))
    }

    @Test func theSameModelTwiceIsOneChoice() {
        #expect(choice(shared: cloud, own: AIServiceSettings(baseURL: cloud.baseURL + "/", model: cloud.model)).models.servesAll)
        #expect(choice(shared: cloud, own: nil).models.servesAll)
        #expect(!choice(shared: nil, own: cloud).models.servesAll)
    }

    @Test func aTypedAddressIsNotLostWhenAnotherServiceIsPicked() {
        let typed = AIServiceSettings(baseURL: "https://llm.example.org/v1", model: "house-model")
        let other = AIServiceSettings(baseURL: "http://127.0.0.1:1234/v1", model: "qwen3")
        let two = choice(shared: typed, own: other)
        two.models.choose(local.baseURL, local.model)
        #expect(two.models.model == local.model)
        let titles = two.models.services.map(\.title)
        #expect(titles.contains("llm.example.org") && titles.contains("本机 1234"), "\(titles)")
        // Also after a restart, and going back takes it off the list of earlier ones.
        let again = AISettingsStore(storageURL: two.shared.storageURL)
        #expect(again.settings == local && Set(again.used.map(\.baseURL)) == [typed.baseURL, other.baseURL])
        again.save(typed)
        #expect(again.used.map(\.baseURL).contains(local.baseURL) && !again.used.map(\.baseURL).contains(typed.baseURL))
    }

    @Test func theFileIsStillReadableForAnEarlierVersion() throws {
        let store = choice(shared: local, own: nil).shared
        store.save(cloud)
        let read = try JSONDecoder().decode(AIServiceSettings.self, from: Data(contentsOf: store.storageURL))
        #expect(read == cloud)
        // And the other way round.
        let url = folder().appendingPathComponent("ai-service.json")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(local).write(to: url)
        let old = AISettingsStore(storageURL: url)
        #expect(old.settings == local && old.used.isEmpty)
        store.clear()
        #expect(AISettingsStore(storageURL: store.storageURL).settings == nil)
    }

    // MARK: One button

    private struct Rig {
        let space: ReadingWorkspace
        let reader: Reader
        let session: DictionarySession
        let translation: TranslationModel
        let explainer: CountingExplainer
        let settings: AISettingsStore
        let online: OnlineAccess
        let keys: HeldKeys
        let ai: AIExplainModel
        var panel: PreviewBar { space.panel }

        @MainActor var row: AIExplainBar? { panel.arrangedSubviews.compactMap { $0 as? AIExplainBar }.first }
    }

    private func rig(_ service: AIServiceSettings?, key: Bool = false) throws -> Rig {
        _ = NSApplication.shared
        let dir = folder()
        let settings = AISettingsStore(storageURL: dir.appendingPathComponent("ai-service.json"))
        if let service { settings.save(service) }
        let online = OnlineAccess(storageURL: dir.appendingPathComponent("online.json"))
        let keys = HeldKeys(key ? ["api.deepseek.com": "k"] : [:])
        let explainer = CountingExplainer()
        let ai = AIExplainModel(explainer: explainer, settings: settings, keys: keys, online: online)
        let reader = Reader()
        let session = DictionarySession(service: TestDictionary(["throughput": "throughput noun 吞吐量"]), speaker: Speaker())
        let translation = TranslationModel(service: FixtureTranslator())
        let space = ReadingWorkspace(reader: reader, dictionary: session, translation: translation, ai: ai)
        space.panel.onAskCompanion = {}
        space.panel.onAskAssistant = {}
        space.frame.size = CGSize(width: 900, height: 760)
        space.layoutSubtreeIfNeeded()
        reader.view.document = try #require(PDFDocument(data: ColumnSample.rows.pdf()))
        reader.view.layoutDocumentView()
        return Rig(space: space, reader: reader, session: session, translation: translation, explainer: explainer,
                   settings: settings, online: online, keys: keys, ai: ai)
    }

    private func select(_ text: String, in rig: Rig) async throws {
        let page = try #require(rig.reader.view.currentPage)
        rig.reader.view.currentSelection = page.selection(for: (try #require(page.string) as NSString).range(of: text))
        rig.reader.previewSelection()
        try await waitUntil { !rig.session.searching }
        rig.space.layoutSubtreeIfNeeded()
    }

    private func settle(_ rig: Rig) async throws {
        await rig.ai.pending?.value
        // The row learns its width in the first pass and reports its height in the next turn.
        for _ in 0..<2 {
            rig.space.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
        }
        rig.space.layoutSubtreeIfNeeded()
    }

    private func buttons(in root: NSView) -> [NSButton] {
        guard !root.isHidden else { return [] }
        return ((root as? NSButton).map { [$0] } ?? []) + root.subviews.flatMap(buttons(in:))
    }

    @Test func theCardHasOneWayToTheAI() async throws {
        let rig = try rig(local)
        try await select("throughput", in: rig)
        for open in [false, true] {
            rig.panel.showDetails(open)
            let titles = buttons(in: rig.panel).map(\.title)
            #expect(titles.filter { $0.contains("AI") || $0.contains("精灵") || $0.contains("助手") } == ["问 AI"], "\(titles)")
        }
        #expect(rig.panel.askButton.menu?.items.map(\.title) == ["解释这段", "带去问DD助手", "带去问读书精灵"])
        #expect(await rig.explainer.selections.isEmpty)
    }

    @Test func onePressExplainsInTheCard() async throws {
        let rig = try rig(local)
        try await select("throughput", in: rig)
        let small = rig.panel.preferredHeight
        rig.panel.askButton.performClick(nil)
        try await settle(rig)
        #expect(rig.ai.state == .result("一句话的解释。"))
        #expect(await rig.explainer.selections == ["throughput"])
        #expect(!rig.panel.detailed && rig.row?.isHidden == false, "without opening the details")
        // A short answer takes a short row, and the card is as tall as what is in it.
        #expect(rig.panel.preferredHeight < small + 120, "\(small) \(rig.panel.preferredHeight)")
        let rows = rig.panel.arrangedSubviews.filter { !$0.isHidden }.map { rig.panel.convert($0.bounds, from: $0) }
        let used = try #require(rows.map(\.maxY).max()) - (try #require(rows.map(\.minY).min()))
        #expect(abs(rig.panel.preferredHeight - 20 - used) < 14, "\(rig.panel.preferredHeight) for \(used)")
        rig.panel.askButton.performClick(nil)
        try await settle(rig)
        #expect(await rig.explainer.selections.count == 1, "an answer that is there is not paid for again")
        rig.reader.dismissPreview()
        try await select("levels", in: rig)
        #expect(rig.row?.isHidden == true)
    }

    @Test func withoutAModelItLeadsToOne() async throws {
        let rig = try rig(nil)
        var led = 0
        rig.panel.onSetUpAI = { led += 1 }
        rig.panel.onAskConsent = {
            Issue.record("nothing to allow yet")
            return false
        }
        try await select("throughput", in: rig)
        rig.panel.askButton.performClick(nil)
        let row = try #require(rig.row)
        #expect(!row.isHidden)
        try #require(buttons(in: row).first { $0.title == "去设置…" }).performClick(nil)
        #expect(led == 1)
        // Set up now: the question is still there and waits for a press.
        rig.settings.save(local)
        #expect(rig.ai.state == .ready && !row.isHidden)
        #expect(await rig.explainer.selections.isEmpty)
        try #require(buttons(in: row).first { $0.title == "问 AI" }).performClick(nil)
        try await settle(rig)
        #expect(await rig.explainer.selections == ["throughput"])
    }

    @Test func theCloudIsAskedForOnceAndANoSendsNothing() async throws {
        let rig = try rig(cloud, key: true)
        var asked = 0
        var answer = false
        rig.panel.onAskConsent = {
            asked += 1
            if answer { rig.online.setEnabled(.ai, true) }
            return answer
        }
        try await select("throughput", in: rig)
        rig.panel.askButton.performClick(nil)
        try await settle(rig)
        #expect(asked == 1 && rig.row?.isHidden == true)
        #expect(await rig.explainer.selections.isEmpty)
        answer = true
        rig.panel.askButton.performClick(nil)
        try await settle(rig)
        #expect(asked == 2)
        #expect(await rig.explainer.selections == ["throughput"])
        rig.reader.dismissPreview()
        try await select("levels", in: rig)
        rig.panel.askButton.performClick(nil)
        try await settle(rig)
        #expect(asked == 2, "one yes is enough")
        #expect(await rig.explainer.selections == ["throughput", "levels"])
        // Withdrawn: the answer goes, and the next press asks again.
        rig.online.setEnabled(.ai, false)
        #expect(rig.row?.isHidden == true && rig.ai.state == .needsConsent)
    }

    @Test func aMissingKeyComesBeforeTheYes() async throws {
        let rig = try rig(cloud)
        rig.panel.onAskConsent = {
            Issue.record("without a key a yes is of no use")
            return false
        }
        try await select("throughput", in: rig)
        rig.panel.askButton.performClick(nil)
        #expect(rig.ai.state == .needsSetup(AIError.missingKey.message))
        #expect(rig.row?.isHidden == false)
    }

    @Test func anEarlierYesToTheCompanionDoesNotOpenIt() async throws {
        let (partly, _) = try stored(["readingCompanion", "assistantLibraryAndPageNotes"])
        let settings = AISettingsStore(storageURL: folder().appendingPathComponent("ai-service.json"))
        settings.save(cloud)
        let explainer = CountingExplainer()
        let model = AIExplainModel(explainer: explainer, settings: settings, keys: HeldKeys(["api.deepseek.com": "k"]), online: partly)
        model.prepare(ExplainRequest(selection: "x", before: "", after: ""))
        #expect(model.explain() == nil && model.state == .needsConsent)
        #expect(await explainer.selections.isEmpty)
    }

    @Test func theMenuSaysWhenTheOthersUseAnotherModel() {
        _ = NSApplication.shared
        let dir = folder()
        let shared = AISettingsStore(storageURL: dir.appendingPathComponent("ai-service.json"))
        let own = AISettingsStore(storageURL: dir.appendingPathComponent("assistant-model.json"))
        shared.save(local)
        own.save(AIServiceSettings(baseURL: local.baseURL, model: "qwen3:8b"))
        let session = AssistantSession(store: AssistantChatStore(directory: dir.appendingPathComponent("chats")), settings: shared, ownModel: own,
                                       keys: HeldKeys(), online: OnlineAccess(storageURL: dir.appendingPathComponent("online.json")),
                                       memory: UserMemoryStore(storageURL: dir.appendingPathComponent("memory.json")),
                                       catalog: AIModelCatalog(transport: NoNetwork()), probe: AIModelCatalog(transport: NoNetwork()))
        let panel = AssistantPanel(session: session)
        #expect(panel.makeModelMenu().items.contains { $0.title == "问 AI 和精灵也用 qwen3:8b" })
        session.models.choose(local.baseURL, "qwen3:8b")
        let titles = panel.makeModelMenu().items.map(\.title)
        #expect(titles.contains("问 AI、DD助手和精灵都用它") && !titles.contains { $0.hasPrefix("问 AI 和精灵也用") })
        #expect(shared.settings?.model == "qwen3:8b")
    }

    @Test func theSettingsReplaceBothEarlierChoices() throws {
        _ = NSApplication.shared
        let dir = folder()
        let shared = AISettingsStore(storageURL: dir.appendingPathComponent("ai-service.json"))
        let own = AISettingsStore(storageURL: dir.appendingPathComponent("assistant-model.json"))
        shared.save(cloud)
        own.save(local)
        let window = AISettingsWindowController(settings: shared, own: own, keys: HeldKeys(["api.deepseek.com": "k"]),
                                                online: OnlineAccess(storageURL: dir.appendingPathComponent("online.json")),
                                                catalog: AIModelCatalog(transport: NoNetwork()), probe: AIModelCatalog(transport: NoNetwork()))
        window.modeSwitch.selectedSegment = AISettingsWindowController.Mode.cloud.rawValue
        window.baseField.stringValue = cloud.baseURL
        window.modelBox.stringValue = "deepseek-reasoner"
        window.saveButton.performClick(nil)
        #expect(shared.settings?.model == "deepseek-reasoner" && own.settings == nil)
        #expect(!window.caption.stringValue.contains("单独用"))
        window.clearButton.performClick(nil)
        #expect(shared.settings == nil && own.settings == nil)
        #expect(shared.used.map(\.baseURL).contains(cloud.baseURL), "it can be found again")
    }
}
