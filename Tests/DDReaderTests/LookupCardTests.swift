import PDFKit
import Testing
@testable import ColumnSamples
@testable import DDReader

/// The card beside a selection opens with the answer, stays small, and leaves the next line readable.
@MainActor
@Suite(.exclusive)
struct LookupCardTests {
    private static let sentence = ColumnSample.left.joined(separator: " ")

    private struct Rig {
        let reader: Reader
        let dictionary: TestDictionary
        let session: DictionarySession
        let service: FixtureTranslator
        let model: TranslationModel
        let space: ReadingWorkspace
        var panel: PreviewBar { space.panel }
    }

    private func rig(_ entries: [String: String], document: PDFDocument? = nil,
                     size: CGSize = CGSize(width: 900, height: 760)) throws -> Rig {
        _ = NSApplication.shared
        let reader = Reader()
        let dictionary = TestDictionary(entries)
        let session = DictionarySession(service: dictionary, speaker: Speaker())
        let service = FixtureTranslator()
        let model = TranslationModel(service: service)
        let space = ReadingWorkspace(reader: reader, dictionary: session, translation: model)
        // The buttons under a selection, as in the app.
        space.panel.onAskCompanion = {}
        space.panel.onAskAssistant = {}
        space.frame.size = size
        space.layoutSubtreeIfNeeded()
        reader.view.document = try #require(document ?? PDFDocument(data: ColumnSample.rows.pdf()))
        reader.view.layoutDocumentView()
        return Rig(reader: reader, dictionary: dictionary, session: session, service: service, model: model, space: space)
    }

    private func select(_ text: String, in rig: Rig) throws {
        let page = try #require(rig.reader.view.currentPage)
        let range = (try #require(page.string) as NSString).range(of: text)
        try #require(range.location != NSNotFound)
        rig.reader.view.currentSelection = page.selection(for: range)
        rig.reader.previewSelection()
    }

    /// Waits for the dictionary, and for the translation it may lead to.
    private func settle(_ rig: Rig) async throws {
        try await waitUntil { !rig.session.searching }
        await rig.model.pending?.value
        rig.space.layoutSubtreeIfNeeded()
    }

    private func views<T: NSView>(_ type: T.Type, in root: NSView) -> [T] {
        guard !root.isHidden else { return [] }
        return ((root as? T).map { [$0] } ?? []) + root.subviews.flatMap { views(type, in: $0) }
    }

    private func texts(in root: NSView) -> [String] {
        guard !root.isHidden else { return [] }
        let own = [(root as? NSTextField)?.stringValue, (root as? NSTextView)?.string, (root as? NSPopUpButton)?.titleOfSelectedItem]
        return own.compactMap { $0 }.filter { !$0.isEmpty } + root.subviews.flatMap(texts(in:))
    }

    @Test func aMissOpensBesideThePress() throws {
        let rig = try rig([:])
        let view = rig.reader.view
        let point = CGPoint(x: view.bounds.midX, y: view.bounds.height * 0.3)
        rig.reader.miss(at: point, "此处没有可提取的词")
        rig.space.layoutSubtreeIfNeeded()
        let card = rig.space.convert(rig.space.card.frame, to: view)
        #expect(!rig.space.card.isHidden)
        #expect(min(abs(card.minY - point.y), abs(card.maxY - point.y)) < 30, "\(card) \(point)")
        #expect(card.minX <= point.x && card.maxX >= point.x)
    }

    // MARK: What comes first

    @Test func aSentenceShowsItsTranslationAndNothingElse() async throws {
        let rig = try rig([:])
        try select("throughput", in: rig)
        rig.reader.expandSentence()
        try await settle(rig)
        #expect(rig.panel.lead.translatedText == "译：" + Self.sentence)
        let shown = texts(in: rig.panel)
        #expect(!shown.contains { $0.contains("未找到") || $0.contains("未检测到") }, "\(shown)")
        // The sentence is marked on the page; the card does not repeat it.
        #expect(!shown.contains { $0.hasPrefix("As the batch") }, "\(shown)")
        #expect(rig.panel.arrangedSubviews.compactMap { $0 as? DictionaryBar }.allSatisfy { $0.isHidden })
        #expect(rig.space.card.frame.height < 180, "\(rig.space.card.frame.height)")
        #expect(await !rig.dictionary.requests.contains { $0.hasPrefix("As the batch") }, "no dictionary holds a sentence")
    }

    @Test func aWordShowsAShortDefinition() async throws {
        let rig = try rig(["throughput": "throughput | ˈθruːpʊt | noun 吞吐量；生产能力 the amount of material passing through: high throughput."])
        try select("throughput", in: rig)
        try await settle(rig)
        #expect(rig.panel.lead.content.gloss.contains("吞吐量"))
        #expect(rig.panel.lead.content.translation.isEmpty && rig.service.inputs.isEmpty)
        #expect(texts(in: rig.panel).contains { $0.contains("ˈθruːpʊt") })
        #expect(rig.space.card.frame.height < 140, "\(rig.space.card.frame.height)")
    }

    @Test func anEntryInAnotherLanguageGetsATranslationOnTop() async throws {
        let rig = try rig(["throughput": peopleEntry])
        try select("throughput", in: rig)
        try await settle(rig)
        #expect(rig.panel.lead.translatedText == "译：throughput")
        #expect(rig.panel.lead.content.gloss.contains("human beings in general"))
        #expect(rig.space.card.frame.height < 170, "\(rig.space.card.frame.height)")
    }

    @Test func aWordNoDictionaryHasIsTranslated() async throws {
        let rig = try rig(["other": "other noun"])
        try select("throughput", in: rig)
        try await settle(rig)
        #expect(rig.panel.lead.translatedText == "译：throughput")
        #expect(!texts(in: rig.panel).contains { $0.contains("未找到") })
    }

    @Test func aTranslationThatChangesNothingIsNotShownAsOne() async throws {
        let rig = try rig(["other": "other noun"])
        rig.service.echoes = true
        try select("throughput", in: rig)
        try await settle(rig)
        #expect(rig.panel.lead.translatedText.isEmpty)
        #expect(rig.panel.lead.content.note == rig.session.definition && !rig.session.definition.isEmpty)
        rig.reader.expandSentence()
        try await settle(rig)
        #expect(rig.panel.lead.translatedText.isEmpty && rig.panel.lead.content.note.contains("原文语言"))
    }

    @Test func withoutAnyAnswerItSaysWhyAndOffersTheDownload() async throws {
        let rig = try rig(["other": "other noun"])
        rig.service.availability = .missing
        try select("throughput", in: rig)
        try await settle(rig)
        #expect(rig.panel.lead.content.note.contains("语言包"))
        #expect(rig.panel.lead.content.action == "下载语言包")
        rig.panel.lead.onAction?()
        await rig.model.pending?.value
        #expect(rig.service.downloads == 1)
        #expect(rig.panel.lead.translatedText == "译：throughput")
    }

    @Test func aFailedTranslationCanBeTriedAgainFromTheCard() async throws {
        let rig = try rig([:])
        rig.service.availability = .unsupported
        try select("throughput", in: rig)
        rig.reader.expandSentence()
        try await settle(rig)
        #expect(!rig.panel.lead.isHidden && rig.panel.lead.content.action == "重新检查")
        rig.service.availability = .installed
        rig.panel.lead.onAction?()
        await rig.model.pending?.value
        #expect(rig.panel.lead.translatedText.hasPrefix("译："))
    }

    @Test func anIdiomIsStillLookedUp() async throws {
        let session = DictionarySession(service: TestDictionary(["on the other hand": "on the other hand 另一方面"]), speaker: Speaker())
        await session.search("on the other hand").value
        #expect(session.found && !session.isSentence)
        await session.search("On the other hand the device has seven words").value
        #expect(session.isSentence && !session.found && !session.searching)
        #expect(session.choices.contains("device") && session.choices.filter { $0.contains(" ") }.count == 1)
        await session.search("注意力机制让模型找到关键的词").value
        #expect(session.isSentence)
    }

    /// Real papers break words at line ends all the time, often with nothing on the page to
    /// tell a hyphen from a break. That must not keep a sentence from being translated.
    @Test func anUncertainBreakInASentenceStillShowsTheTranslationFirst() async throws {
        let lines = ["We compare the blor-", "vex layers with VGG-", "16 on every image."]
        let rig = try rig([:], document: try WordTests().sample(lines))
        let page = try #require(rig.reader.view.currentPage)
        rig.reader.view.currentSelection = page.selection(for: NSRange(location: 0, length: page.numberOfCharacters))
        rig.reader.previewSelection()
        try #require(rig.reader.previewResult?.needsReview == true)
        try await settle(rig)
        #expect(rig.panel.lead.translatedText == "译：We compare the blorvex layers with VGG-16 on every image.")
        #expect(!texts(in: rig.panel).contains { $0.contains("请核对断词") })
        #expect(rig.space.card.frame.height < 140, "\(rig.space.card.frame.height)")
        // The words can still be checked and corrected in the details.
        rig.panel.showDetails(true)
        #expect(texts(in: rig.panel).contains("请核对断词"))
    }

    @Test func anUncertainBreakInAWordIsCorrectedFirst() async throws {
        let rig = try rig([:], document: try WordTests().sample(["A blor-", "vex example"]))
        try select("blor-\nvex", in: rig)
        try #require(rig.reader.previewResult?.needsReview == true)
        try await settle(rig)
        #expect(rig.service.inputs.isEmpty)
        let shown = texts(in: rig.panel)
        // Both halves are there to be joined.
        #expect(shown.contains("请核对断词") && shown.contains("blor- vex"), "\(shown)")
        let box = try #require(views(NSTextField.self, in: rig.panel).first { $0.isEditable })
        #expect(box.frame.height < 24, "one line: \(box.frame.height)")
    }

    // MARK: 详情

    @Test func detailsHoldTheRestAndCloseWithTheNextWord() async throws {
        let rig = try rig(["throughput": peopleEntry, "levels": peopleEntry])
        try select("throughput", in: rig)
        try await settle(rig)
        let entry = try #require(rig.panel.arrangedSubviews.compactMap { $0 as? DictionaryBar }.first)
        #expect(entry.isHidden && !rig.panel.detailed)
        let small = rig.space.card.frame.height
        rig.panel.showDetails(true)
        rig.space.layoutSubtreeIfNeeded()
        #expect(!entry.isHidden && rig.panel.preferredHeight > small + 100)
        #expect(rig.panel.lead.content.gloss.isEmpty, "the entry is right below")
        rig.reader.dismissPreview()
        try select("levels", in: rig)
        #expect(!rig.panel.detailed && entry.isHidden)
        // The pinned sidebar has the room for everything.
        rig.space.togglePin()
        #expect(!entry.isHidden && rig.panel.showsDetails)
        rig.space.togglePin()
        #expect(entry.isHidden)
    }

    @Test func aSentencesEdgesStayOpenWhileTheyAreMoved() async throws {
        let rig = try rig(["throughput": "throughput noun 吞吐量"])
        try select("throughput", in: rig)
        rig.reader.expandSentence()
        rig.panel.showDetails(true)
        rig.reader.adjustSentence(startEdge: true, by: 1)
        #expect(rig.panel.detailed)
        #expect(!views(NSSegmentedControl.self, in: rig.panel).filter { $0.segmentCount == 4 }.isEmpty)
        try await settle(rig)
        // Its words are offered one by one, without the sentence as the first of them.
        let menu = try #require(views(NSPopUpButton.self, in: rig.panel).first)
        #expect(menu.titleOfSelectedItem == "选一个词查释义")
        menu.selectItem(withTitle: "throughput")
        menu.sendAction(menu.action, to: menu.target)
        try await settle(rig)
        #expect(rig.session.term == "throughput" && rig.session.found)
        #expect(rig.panel.lead.translatedText.hasPrefix("译："), "the sentence's translation stays")
    }

    @Test func aCandidateAsksForItsRangeFirst() throws {
        let rig = try rig([:], document: PDFDocument(data: SentenceSample.pdf()))
        try select("calculation", in: rig)
        rig.reader.expandSentence()
        try #require(rig.reader.needsConfirmation)
        #expect(rig.panel.lead.isHidden)
        #expect(!views(NSSegmentedControl.self, in: rig.panel).filter { $0.segmentCount == 4 }.isEmpty)
        #expect(views(NSButton.self, in: rig.panel).contains { $0.title == "确认范围" })
    }

    // MARK: Size and place

    /// The height is worked out before the rows are laid out, so the two must agree.
    @Test func theCardIsAsTallAsItsRows() async throws {
        for (entry, sentence, open) in [(peopleEntry, false, false), (peopleEntry, false, true), (peopleEntry, true, false),
                                        (peopleEntry, true, true), ("throughput noun 吞吐量", false, false)] {
            let rig = try rig(["throughput": entry])
            try select("throughput", in: rig)
            if sentence { rig.reader.expandSentence() }
            rig.panel.showDetails(open)
            try await settle(rig)
            // A row that learns its width in the first pass reports its height in the next turn.
            try await Task.sleep(for: .milliseconds(50))
            rig.space.layoutSubtreeIfNeeded()
            let rows = rig.panel.arrangedSubviews.filter { !$0.isHidden }.map { rig.panel.convert($0.bounds, from: $0) }
            let used = try #require(rows.map(\.maxY).max()) - (try #require(rows.map(\.minY).min()))
            let spare = rig.panel.preferredHeight - 20 - used
            #expect(spare > -2 && spare < 14, "sentence \(sentence), open \(open): \(spare) to spare")
        }
    }

    @Test func aLongTranslationIsFoldedAndCanBeOpened() {
        _ = NSApplication.shared
        let lead = LookupLead()
        lead.fit(width: 336)
        lead.show(.init(translation: String(repeating: "很长的译文，", count: 80)))
        let folded = lead.height
        #expect(lead.isCut && folded < 200)
        lead.expanded = true
        #expect(!lead.isCut && lead.height > folded + 100)
        lead.expanded = false
        lead.show(.init(translation: "短译文。"))
        #expect(!lead.isCut && lead.height < 30)
        lead.show(.init(gloss: "noun  " + String(repeating: "long meaning ", count: 30) + "\nverb  another"))
        #expect(lead.height < 44, "two lines: \(lead.height)")
    }

    @Test func belowTheLineItLeavesTheNextOnesFree() {
        let bounds = CGRect(x: 0, y: 0, width: 900, height: 700)
        let line = CGRect(x: 100, y: 640, width: 500, height: 18)
        let card = ReadingWorkspace.placement(in: bounds, anchor: line, height: 130, nextLines: [26, 52])
        #expect(card.maxY == line.minY - 52 - 9)
        // With less room one line, and in the end none, rather than covering the selection.
        for (height, free) in [(590, 26), (610, 0)] as [(CGFloat, CGFloat)] {
            let tight = ReadingWorkspace.placement(in: bounds, anchor: line, height: height, nextLines: [26, 52])
            #expect(tight.maxY == line.minY - free - 9 && bounds.contains(tight), "\(height)")
        }
        // Lower on the page it stands above, over what has been read.
        let middle = line.offsetBy(dx: 0, dy: -300)
        #expect(ReadingWorkspace.placement(in: bounds, anchor: middle, height: 130, nextLines: [26, 52]).minY == middle.maxY + 9)
    }

    @Test func openedBesideALongSelectionItIsTallEnoughToRead() {
        let bounds = CGRect(x: 0, y: 0, width: 800, height: 760)
        let paragraph = CGRect(x: 100, y: 10, width: 600, height: 600)
        let closed = ReadingWorkspace.placement(in: bounds, anchor: paragraph, height: 220)
        #expect(!closed.intersects(paragraph) && closed.height < 140)
        let opened = ReadingWorkspace.placement(in: bounds, anchor: paragraph, height: 420, least: 280)
        #expect(opened.height == 280 && bounds.contains(opened))
        // Never taller than what is in it.
        #expect(ReadingWorkspace.placement(in: bounds, anchor: paragraph, height: 200, least: 280).height == 200)
    }

    @Test func itMovesOutFromUnderTheCompanion() {
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 700)
        let line = CGRect(x: 520, y: 300, width: 200, height: 18)
        let box = CGRect(x: 640, y: 330, width: 260, height: 120)
        let card = ReadingWorkspace.placement(in: bounds, anchor: line, height: 130, avoiding: [box])
        #expect(!card.intersects(box) && bounds.contains(card) && !card.intersects(line))
        #expect(card.width == 360)
        // Nowhere to go: it stays by its line.
        let everywhere = ReadingWorkspace.placement(in: bounds, anchor: line, height: 130, avoiding: [bounds])
        #expect(everywhere.minY == line.maxY + 9)
    }

    @Test func atTheTopOfThePageTheNextLinesStayReadable() async throws {
        let lines = ["The first line has a word to look up here.", "The second line is what comes next.",
                     "The third line goes on from there.", "The fourth line may be covered."]
        let rig = try rig(["word": "word noun 词；单词"], document: try WordTests().sample(lines))
        let view = rig.reader.view
        view.scaleFactor = 1.4
        let page = try #require(view.currentPage)
        view.go(to: PDFDestination(page: page, at: CGPoint(x: 0, y: 724)))
        view.layoutDocumentView()
        let text = try #require(page.string) as NSString
        func onScreen(_ words: String) throws -> CGRect {
            let part = try #require(page.selection(for: text.range(of: words)))
            return rig.space.convert(view.convert(part.bounds(for: page), from: page), from: view)
        }
        try select("word", in: rig)
        try await settle(rig)
        let word = try onScreen("word")
        try #require(rig.space.bounds.maxY - word.maxY < 100, "the word is near the top: \(word)")
        let card = rig.space.card.frame
        #expect(card.maxY < word.minY)
        let second = try onScreen(lines[1]), third = try onScreen(lines[2])
        #expect(!card.intersects(second) && !card.intersects(third), "\(card)")
    }

    // MARK: Four languages

    @Test func theTopRowFitsInEveryLanguage() async throws {
        for language in AppLanguage.allCases {
            try await AppLanguage.$forNow.withValue(language) {
                for sentence in [false, true] {
                    let rig = try rig(["throughput": peopleEntry])
                    try select("throughput", in: rig)
                    if sentence { rig.reader.expandSentence() }
                    try await settle(rig)
                    for pinned in [false, true] {
                        if pinned {
                            rig.space.sidebarWidth = 280
                            rig.space.togglePin()
                            rig.space.layoutSubtreeIfNeeded()
                        }
                        let row = try #require(rig.panel.arrangedSubviews.first)
                        let buttons = views(NSButton.self, in: row)
                        #expect(buttons.count >= (pinned ? 4 : 5), "\(language)")
                        for button in buttons {
                            let frame = row.convert(button.bounds, from: button)
                            #expect(frame.width >= button.intrinsicContentSize.width - 1, "\(language) \(pinned) \(button.title)")
                            #expect(frame.minX >= 0 && frame.maxX <= row.bounds.width + 1, "\(language) \(pinned) \(button.title)")
                        }
                        let word = try #require(views(NSTextField.self, in: row).first)
                        #expect(word.frame.width >= min(40, word.intrinsicContentSize.width - 1), "\(language) \(pinned)")
                    }
                }
            }
        }
    }

    // MARK: The short definition

    @Test func theShortDefinitionKeepsTheMeaning() {
        let people = Gloss.short(peopleEntry)
        #expect(people.sound == "ˈpēp(ə)l")
        #expect(people.lines.count == 2)
        #expect(people.lines.first == "noun  human beings in general or considered collectively")
        #expect(people.lines.last?.hasPrefix("verb  inhabit") == true, "\(people.lines)")

        let chinese = Gloss.short("吞吐量；生产能力\n\nthroughput | BrE ˈθruːpʊt, AmE ˈθruˌpʊt | noun 吞吐量；生产能力")
        #expect(chinese.sound == "ˈθruˌpʊt")
        #expect(chinese.lines.first?.hasSuffix("吞吐量；生产能力") == true && chinese.lines.count == 1)

        #expect(Gloss.short("water noun liquid. ORIGIN Old English wæter.").lines == ["noun  liquid"])
        #expect(Gloss.short("ひと【人】 ①人間。人類。② 世間の人。").lines == ["人間。人類。", "世間の人。"])
        #expect(Gloss.short("steady").lines == ["steady"])
        #expect(Gloss.short("").lines.isEmpty)
        #expect(Gloss.short(String(repeating: "word ", count: 200)).lines.first.map { $0.count < 170 } == true)
    }

    /// The bilingual dictionaries of macOS each write an entry their own way. Only the meaning is
    /// wanted: no second pronunciation, grammar note, pinyin or example.
    @Test func theShortDefinitionReadsTheBilingualDictionaries() {
        let simplified = Gloss.short("network | BrE ˈnɛtwəːk, AmE ˈnɛtˌwərk | A. noun 网络 wǎngluò▸ a road network 道路网B. transitive verb ① Computing (link) 把…联网 bǎ… liánwǎng ② British (broadcast) 联播 liánbō ‹programme›C. intransitive verb 建立关系网 jiànlì guānxìwǎng")
        #expect(simplified.sound == "ˈnɛtˌwərk")
        #expect(simplified.lines == ["noun  网络", "verb  Computing (link) 把…联网"])
        let traditional = Gloss.short("network | 美 ˈnɛt,wɝk | | 英 ˈnet,wə:k | n. (plural networks) 1 網眼織物　[可數名詞，可以用a/an/one修飾, 亦可加-(e)s構成複數] 2 網狀系統 [可數名詞] v. 1 聯播")
        #expect(traditional.lines == ["n.  網眼織物", "v.  聯播"])
        let japanese = Gloss.short("net・work | nétwə̀ːrk | 名詞複〜s | -s | 1 C(テレビ・ラジオの)ネットワーク, 放送網 ▸ the three major networks 3大ネットワーク 2 C網状組織")
        let chinese = Gloss.short("图书馆 túshūguǎn 名 搜集、整理、收藏各种图书的机构。")
        #expect(chinese.lines == ["名  搜集、整理、收藏各种图书的机构。"])
        #expect(japanese.lines == ["名詞  (テレビ・ラジオの)ネットワーク, 放送網", "名詞  網状組織"])
    }

    /// What a Japanese reader gets from 英和 and 大辞林. Written after what the card showed on a Mac.
    @Test func theShortDefinitionLeavesOutTheMarksOfJapaneseDictionaries() {
        let adverb = Gloss.short("sub・stan・tial・ly | səbstǽnʃəli | 副詞more ～; most ～/ 2 は比較なし 1 かなり, 相当に ▸ substantially higher 2 実質的に.")
        #expect(adverb.lines == ["副詞  かなり, 相当に", "副詞  実質的に"])
        let noun = Gloss.short("gra・di・ent | ɡréɪdiənt | 名詞C1 ｟主に英｠ (道路・線路などの)傾斜(の角度), 勾配. 2 〘理〙 (気温・気圧などの)勾配")
        #expect(noun.lines == ["名詞  (道路・線路などの)傾斜(の角度), 勾配", "名詞  (気温・気圧などの)勾配"])
        let loan = Gloss.short("スループット 4【throughput】 入力から出力までを含めたシステムの総合的な処理能力。")
        #expect(loan.lines == ["スループット 入力から出力までを含めたシステムの総合的な処理能力。"])
        let frame = Gloss.short("フレームワーク 5【framework】 ①骨組み。骨格。枠組み。 ② 体制。組織。〈親項目〉フレーム")
        #expect(frame.lines == ["骨組み。骨格。枠組み。", "体制。組織。"])
        #expect(Gloss.short("ずしょ づ―【図書】 → としょ(図書)〈子項目〉図書頭図書寮").lines == ["→ としょ(図書)"])
    }

    @Test nonisolated func anEntryExplainsOnlyInItsOwnLanguage() {
        // A bilingual entry is read as English by the detector, and says nothing in English.
        #expect(!Gloss.explains("throughput noun (of a machine or system) 吞吐量 the throughput of the machine", in: "en"))
        #expect(Gloss.explains("throughput noun 吞吐量", in: "zh-Hans"))
        #expect(!Gloss.explains("throughput noun the amount of material", in: "zh-Hans"))
        #expect(!Gloss.explains("throughput 名詞 処理量のこと", in: "zh-Hans"))
        #expect(Gloss.explains("throughput 名詞 処理量のこと", in: "ja"))
        #expect(Gloss.explains("throughput noun the amount of material or items passing through a system", in: "en"))
        #expect(!Gloss.explains("ひと【人】 人間。人類。世間の人。", in: "en"))
    }
}
