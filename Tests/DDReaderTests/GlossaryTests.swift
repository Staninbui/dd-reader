import AppKit
import Foundation
import PDFKit
import Testing
@testable import ColumnSamples
@testable import DDReader

private let baseDate = Date(timeIntervalSince1970: 1_800_000_000)

private func folder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("DD-glossary-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

@MainActor
private func store(in folder: URL) -> VocabularyStore {
    VocabularyStore(storageURL: folder.appendingPathComponent("vocabulary.json"), debounceInterval: 0)
}

private func term(_ term: String, _ translation: String, book: String = "fp-a", target: String = "zh-Hans") -> GlossaryTerm {
    GlossaryTerm(id: UUID(), documentFingerprint: book, bookTitle: "Paper", key: term.lowercased(), term: term,
                 translation: translation, target: target, createdAt: baseDate, updatedAt: baseDate)
}

@MainActor
@Suite struct GlossaryStoreTests {
    @Test func aTermIsKeptPerBookAndLanguage() throws {
        let store = store(in: try folder())
        store.fixTerm(" Attention  head ", as: "注意力头", target: "zh-Hans", book: "fp-a", title: "Paper", at: baseDate)
        store.fixTerm("attention head", as: " 注意力\n分支 ", target: "zh-Hans", book: "fp-a", title: "Paper", at: baseDate.addingTimeInterval(5))
        store.fixTerm("attention head", as: "アテンションヘッド", target: "ja", book: "fp-a", title: "Paper")
        store.fixTerm("attention head", as: "注意头", target: "zh-Hans", book: "fp-b", title: "Other")
        #expect(store.terms.count == 3)
        let own = store.terms(in: ["fp-a"])
        #expect(own.map(\.target) == ["ja", "zh-Hans"])
        #expect(own.last?.term == "Attention head" && own.last?.translation == "注意力 分支")
        #expect(own.last?.createdAt == baseDate && own.last?.updatedAt == baseDate.addingTimeInterval(5))
        #expect(store.terms(in: []).isEmpty)
    }

    @Test func whatIsNoTermIsNotKept() throws {
        let store = store(in: try folder())
        for text in ["", "  ", "42", "()", String(repeating: "word ", count: 9), String(repeating: "x", count: 90)] {
            #expect(store.fixTerm(text, as: "x", target: "zh-Hans", book: "fp-a", title: "") == nil, "\(text)")
        }
        #expect(store.fixTerm("attention", as: "  ", target: "zh-Hans", book: "fp-a", title: "") == nil)
        #expect(store.terms.isEmpty && store.writeCount == 0)
    }

    @Test func anEarlierVersionOfTheFileLendsItsTerms() throws {
        let store = store(in: try folder())
        store.fixTerm("attention", as: "关注", target: "zh-Hans", book: "old", title: "Paper")
        store.fixTerm("epoch", as: "轮次", target: "zh-Hans", book: "old", title: "Paper")
        store.fixTerm("attention", as: "注意力", target: "zh-Hans", book: "new", title: "Paper")
        #expect(store.terms(in: ["new", "old"]).map(\.translation) == ["注意力", "轮次"])
    }

    @Test func aRemovedTermCanBeBroughtBack() throws {
        let store = store(in: try folder())
        let kept = try #require(store.fixTerm("attention", as: "注意力", target: "zh-Hans", book: "fp-a", title: "Paper"))
        store.removeTerm(id: kept.id)
        #expect(store.terms.isEmpty)
        store.restoreTerm(kept)
        store.restoreTerm(kept)
        #expect(store.terms == [kept])
    }

    /// The file of 1.7.0 opens with all its words, and without terms it is written as it was.
    @Test func filesFromBeforeOpenAndStayTheSame() throws {
        let place = try folder()
        let old = #"""
        {"version": 1, "entries": [{"id": "6F9619FF-8B86-D011-B42D-00C04FC964FF", "key": "throughput", "term": "throughput",
          "definition": "n. 吞吐量", "definitionSource": "s", "etymologies": [], "lookupCount": 2, "contexts": [],
          "firstLookedUpAt": "2026-12-20T00:00:00Z", "lastLookedUpAt": "2026-12-21T00:00:00Z"}]}
        """#
        try Data(old.utf8).write(to: place.appendingPathComponent("vocabulary.json"))
        let store = store(in: place)
        store.load()
        #expect(!store.loadFailed && store.entries.map(\.key) == ["throughput"] && store.terms.isEmpty)
        store.saveNow()
        let written = try String(contentsOf: store.storageURL, encoding: .utf8)
        #expect(!written.contains("terms"))
        store.fixTerm("attention", as: "注意力", target: "zh-Hans", book: "fp-a", title: "Paper", at: baseDate)
        let again = VocabularyStore(storageURL: store.storageURL, debounceInterval: 0)
        again.load()
        #expect(again.entries == store.entries && again.terms == store.terms && again.terms.count == 1)
    }
}

@MainActor
@Suite struct GlossaryTranslationTests {
    private final class Engine {
        var asked: [String] = []
        let answer: (String) -> String
        init(_ answer: @escaping (String) -> String) { self.answer = answer }
        func translate(_ text: String) -> String {
            asked.append(text)
            return answer(text)
        }
    }

    private func run(_ source: String, _ terms: [GlossaryTerm], _ engine: Engine) async throws -> (text: String, missed: [GlossaryTerm]) {
        try await Glossary.translate(source, terms: terms, dictionary: nil) { engine.translate($0) }
    }

    @Test func fixedWordsAreInPlaceBeforeTheEngineIsAsked() async throws {
        let engine = Engine { "译：" + $0 }
        let result = try await run("Each head computes attention over tokens.", [term("attention", "注意力"), term("token", "词元"), term("epoch", "轮次")], engine)
        #expect(engine.asked == ["Each head computes 注意力 over 词元."])
        #expect(result.text == "译：Each head computes 注意力 over 词元." && result.missed.isEmpty)
    }

    @Test func aSentenceWithoutTermsGoesInAsItIs() async throws {
        let engine = Engine { "译：" + $0 }
        let result = try await run("Nothing here.", [term("attention", "注意力")], engine)
        #expect(engine.asked == ["Nothing here."] && result.text == "译：Nothing here." && result.missed.isEmpty)
    }

    @Test func aTermAloneNeedsNoEngine() async throws {
        let engine = Engine { "译：" + $0 }
        #expect(try await run("Tokens.", [term("token", "词元")], engine).text == "词元")
        #expect(engine.asked.isEmpty)
    }

    /// When the engine drops the word, a translation of the untouched sentence is better than a broken one.
    @Test func whenTheWordIsLostTheSentenceIsTranslatedPlainly() async throws {
        let engine = Engine { $0.contains("注意力") ? "坏了" : "每个头都计算关注度。" }
        let result = try await run("Each head computes attention.", [term("attention", "注意力")], engine)
        #expect(engine.asked == ["Each head computes 注意力.", "Each head computes attention."])
        #expect(result.text == "每个头都计算关注度。" && result.missed.map(\.term) == ["attention"])
    }

    @Test func anotherFormOfATermIsTheSameTerm() {
        let terms = [term("attention head", "注意力头"), term("LLM", "大语言模型"), term("epoch", "轮次")]
        func found(_ names: String...) -> String? { Glossary.term(for: names, among: terms, dictionary: nil)?.translation }
        #expect(found("Attention Heads") == "注意力头")
        #expect(found("", "epochs") == "轮次")
        #expect(found("llm") == "大语言模型" && found("LLMs") == "大语言模型")
        #expect(found("attention") == nil && found("attention head size") == nil && found("") == nil)
    }
}

@MainActor
@Suite(.exclusive)
struct GlossaryCardTests {
    private struct Rig {
        let reader: Reader
        let store: VocabularyStore
        let session: DictionarySession
        let service: FixtureTranslator
        let model: TranslationModel
        let space: ReadingWorkspace
        var panel: PreviewBar { space.panel }
    }

    private func rig(_ entries: [String: String] = ["throughput": "throughput | ˈθruːpʊt | noun 生产量"]) throws -> Rig {
        _ = NSApplication.shared
        let place = try folder()
        let url = place.appendingPathComponent("Paper.pdf")
        try ColumnSample.rows.pdf().write(to: url)
        let store = store(in: place)
        let reader = Reader(notes: NoteStore(storageURL: place.appendingPathComponent("notes.json")))
        let session = DictionarySession(service: TestDictionary(entries), speaker: Speaker())
        session.vocabulary = store
        let service = FixtureTranslator()
        let model = TranslationModel(service: service)
        let space = ReadingWorkspace(reader: reader, dictionary: session, translation: model)
        space.frame.size = CGSize(width: 900, height: 760)
        space.layoutSubtreeIfNeeded()
        try reader.open(url)
        reader.view.layoutDocumentView()
        return Rig(reader: reader, store: store, session: session, service: service, model: model, space: space)
    }

    private func select(_ text: String, in rig: Rig) async throws {
        let page = try #require(rig.reader.view.currentPage)
        let range = (try #require(page.string) as NSString).range(of: text)
        try #require(range.location != NSNotFound)
        rig.reader.view.currentSelection = page.selection(for: range)
        rig.reader.previewSelection()
        try await settle(rig)
    }

    private func settle(_ rig: Rig) async throws {
        try await waitUntil { !rig.session.searching }
        await rig.model.pending?.value
        rig.space.layoutSubtreeIfNeeded()
    }

    @Test func aWordCanBeFixedInTheDetails() async throws {
        let rig = try rig()
        try await select("throughput", in: rig)
        #expect(rig.panel.termRow.isHidden && rig.panel.lead.content.fixed.isEmpty)
        rig.panel.showDetails(true)
        #expect(!rig.panel.termRow.isHidden && rig.panel.termRow.term == "throughput")
        rig.panel.termRow.field.stringValue = " 吞吐量 "
        _ = rig.panel.termRow.control(rig.panel.termRow.field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:)))
        let kept = try #require(rig.store.terms.first)
        #expect(kept.term == "throughput" && kept.translation == "吞吐量" && kept.bookTitle == "Paper")
        #expect(kept.documentFingerprint == rig.reader.currentFingerprint && kept.target == "zh-Hans")
        #expect(rig.panel.lead.content.fixed == "本书译法：吞吐量")
        // Emptied, it is gone.
        rig.panel.termRow.field.stringValue = ""
        rig.panel.termRow.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification))
        #expect(rig.store.terms.isEmpty && rig.panel.lead.content.fixed.isEmpty)
    }

    @Test func escapePutsBackWhatWasThere() async throws {
        let rig = try rig()
        rig.store.fixTerm("throughput", as: "吞吐量", target: "zh-Hans", book: try #require(rig.reader.currentFingerprint), title: "Paper")
        try await select("throughput", in: rig)
        rig.panel.showDetails(true)
        #expect(rig.panel.termRow.field.stringValue == "吞吐量")
        rig.panel.termRow.field.stringValue = "别的"
        _ = rig.panel.termRow.control(rig.panel.termRow.field, textView: NSTextView(), doCommandBy: #selector(NSResponder.cancelOperation(_:)))
        #expect(rig.panel.termRow.field.stringValue == "吞吐量" && rig.store.terms.first?.translation == "吞吐量")
    }

    @Test func theFixedWordComesFirstOnTheCard() async throws {
        let rig = try rig()
        rig.store.fixTerm("throughput", as: "吞吐量", target: "zh-Hans", book: try #require(rig.reader.currentFingerprint), title: "Paper")
        try await select("throughput", in: rig)
        #expect(rig.panel.lead.content.fixed == "本书译法：吞吐量")
        #expect(rig.panel.lead.content.gloss.contains("生产量"), "the dictionary still says what it says")
        // Another language has terms of its own, and so has another book.
        rig.store.removeTerm(id: try #require(rig.store.terms.first).id)
        rig.store.fixTerm("throughput", as: "スループット", target: "ja", book: try #require(rig.reader.currentFingerprint), title: "Paper")
        rig.store.fixTerm("throughput", as: "通过量", target: "zh-Hans", book: "other", title: "Other")
        #expect(rig.panel.lead.content.fixed.isEmpty)
    }

    /// No dictionary has it: the reader's own word is answer enough, and nothing is asked of the engine.
    @Test func aFixedWordNeedsNoTranslation() async throws {
        let rig = try rig(["other": "other noun"])
        rig.store.fixTerm("throughput", as: "吞吐量", target: "zh-Hans", book: try #require(rig.reader.currentFingerprint), title: "Paper")
        try await select("throughput", in: rig)
        #expect(rig.panel.lead.content.fixed == "本书译法：吞吐量" && rig.panel.lead.translatedText.isEmpty)
        #expect(rig.service.inputs.isEmpty)
    }

    @Test func aSentenceUsesTheFixedWord() async throws {
        let rig = try rig()
        rig.store.fixTerm("throughput", as: "吞吐量", target: "zh-Hans", book: try #require(rig.reader.currentFingerprint), title: "Paper")
        try await select("throughput", in: rig)
        rig.reader.expandSentence()
        try await settle(rig)
        #expect(rig.service.inputs.last?.contains("吞吐量") == true)
        #expect(rig.panel.lead.translatedText.contains("吞吐量") && rig.panel.lead.content.note.isEmpty)
        // A sentence is no term.
        rig.panel.showDetails(true)
        #expect(rig.panel.termRow.isHidden)
    }

    /// Typed, and then another word was looked up with the mouse.
    @Test func whatWasTypedBelongsToItsWord() async throws {
        let rig = try rig(["throughput": "throughput noun 生产量", "memory": "memory noun 记忆"])
        try await select("throughput", in: rig)
        rig.panel.showDetails(true)
        rig.panel.termRow.field.stringValue = "吞吐量"
        try await select("memory", in: rig)
        #expect(rig.store.terms.map(\.term) == ["throughput"])
        rig.panel.showDetails(true)
        #expect(rig.panel.termRow.term == "memory" && rig.panel.termRow.field.stringValue.isEmpty)
    }

    @Test func theRowHasItsPlaceInTheCard() async throws {
        let rig = try rig()
        try await select("throughput", in: rig)
        rig.panel.showDetails(true)
        rig.space.layoutSubtreeIfNeeded()
        let frame = rig.panel.termRow.convert(rig.panel.termRow.bounds, to: rig.panel)
        #expect(abs(frame.height - TermRow.height) < 1 && frame.width > 200)
        let entry = try #require(rig.panel.arrangedSubviews.first { $0 is DictionaryBar })
        #expect(!entry.frame.intersects(rig.panel.termRow.frame))
    }
}

@MainActor
@Suite(.exclusive)
struct GlossaryWindowTests {
    private func texts(in root: NSView) -> [String] {
        guard !root.isHidden else { return [] }
        let own = [(root as? NSTextField)?.stringValue, (root as? NSButton)?.title]
        return own.compactMap { $0 }.filter { !$0.isEmpty } + root.subviews.flatMap { texts(in: $0) }
    }

    private func press(_ title: String, in root: NSView) -> Bool {
        if let button = root as? NSButton, button.title == title, !button.isHidden {
            button.sendAction(button.action, to: button.target)
            return true
        }
        return root.subviews.contains { press(title, in: $0) }
    }

    private func fields(in root: NSView) -> [NSTextField] {
        ((root as? NSTextField).map { $0.isEditable ? [$0] : [] } ?? []) + root.subviews.flatMap { fields(in: $0) }
    }

    private func window(_ store: VocabularyStore, book: String? = "fp-a") throws -> GlossaryWindowController {
        _ = NSApplication.shared
        let languages = TranslationLanguages(storageURL: try folder().appendingPathComponent("languages.json"))
        let controller = GlossaryWindowController(store: store, languages: languages)
        controller.openBook = { book.map { GlossaryWindowController.Book(fingerprints: [$0], title: "Paper") } }
        controller.reload()
        return controller
    }

    @Test func aTermIsAddedCorrectedAndRemoved() throws {
        let store = store(in: try folder())
        let controller = try window(store)
        #expect(!controller.addButton.isEnabled)
        controller.termField.stringValue = "attention"
        controller.translationField.stringValue = "注意力"
        controller.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        #expect(controller.addButton.isEnabled)
        controller.addButton.performClick(nil)
        #expect(store.terms.map(\.translation) == ["注意力"] && controller.termField.stringValue.isEmpty)
        let box = try #require(fields(in: controller.list).first)
        #expect(box.stringValue == "注意力")
        box.stringValue = "关注"
        controller.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: box))
        #expect(store.terms.map(\.translation) == ["关注"])
        // An emptied box takes nothing away.
        box.stringValue = " "
        controller.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: box))
        #expect(box.stringValue == "关注" && store.terms.count == 1)
        #expect(press("去掉", in: controller.list) && store.terms.isEmpty)
        let content = try #require(controller.window?.contentView)
        #expect(press("撤销", in: content))
        #expect(store.terms.map(\.translation) == ["关注"])
    }

    @Test func onlyTheOpenBookIsShown() throws {
        let store = store(in: try folder())
        store.fixTerm("attention", as: "注意力", target: "zh-Hans", book: "fp-a", title: "Paper")
        store.fixTerm("epoch", as: "轮次", target: "zh-Hans", book: "fp-b", title: "Other")
        store.fixTerm("token", as: "トークン", target: "ja", book: "fp-a", title: "Paper")
        let shown = texts(in: try window(store).list)
        #expect(shown.contains("attention") && shown.contains("token") && !shown.contains("epoch"))
        #expect(shown.contains { $0.contains("日语") }, "\(shown)")
        let none = try window(store, book: nil)
        #expect(!none.termField.isEnabled && texts(in: none.list).contains { $0.contains("先打开一本书") })
    }

    @Test func nothingIsCutInANarrowWindowInAnyLanguage() throws {
        for language in AppLanguage.allCases {
            try AppLanguage.$forNow.withValue(language) {
                let store = store(in: try folder())
                store.fixTerm("a rather long term of many words here", as: "长", target: "ja", book: "fp-a", title: "Paper")
                let controller = try window(store)
                let shown = try #require(controller.window)
                shown.setContentSize(shown.contentMinSize)
                let content = try #require(shown.contentView)
                content.layoutSubtreeIfNeeded()
                func check(_ view: NSView) {
                    guard !view.isHidden else { return }
                    if let button = view as? NSButton {
                        #expect(button.frame.width >= button.intrinsicContentSize.width - 1, "\(language) \(button.title)")
                        #expect(button.convert(button.bounds, to: content).maxX <= content.bounds.width + 1, "\(language) \(button.title)")
                    }
                    view.subviews.forEach(check)
                }
                check(content)
            }
        }
    }
}
