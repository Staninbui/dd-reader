import AppKit
import Foundation
import Testing
@testable import DDReader

@MainActor
@Suite(.exclusive)
struct AppLanguageTests {
    private static let others: [AppLanguage] = [.traditional, .english, .japanese]

    private func inLanguage<T>(_ language: AppLanguage, _ work: () throws -> T) rethrows -> T {
        try AppLanguage.$forNow.withValue(language) { try work() }
    }

    private func sources() throws -> [(name: String, text: String)] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/DDReader")
        let files = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        return try files.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
            .map { ($0.lastPathComponent, try String(contentsOf: $0, encoding: .utf8)) }
            .sorted { $0.0 < $1.0 }
    }

    /// `{0}` and `{0|page|pages}` both stand for the first value.
    private func places(_ text: String) -> Set<String> {
        Set(text.matches(of: /\{(\d+)[}|]/).map { String($0.output.1) })
    }

    // MARK: The tables

    /// Reads the code the way the tables were filled: every `tr("…")`, with `\(…)` as a numbered place.
    /// `ranges` are the calls themselves.
    private func calls(in source: String) -> (keys: [String], ranges: [Range<String.Index>]) {
        var keys: [String] = []
        var ranges: [Range<String.Index>] = []
        for start in source.ranges(of: "tr(") {
            if let before = source[..<start.lowerBound].last, before.isLetter || before.isNumber || "_.`".contains(before) { continue }
            var at = start.upperBound
            var key = "", count = 0, read = false
            func skipSpace() { while at < source.endIndex, source[at].isWhitespace { at = source.index(after: at) } }
            func literal() -> String? {
                skipSpace()
                guard at < source.endIndex, source[at] == "\"" else { return nil }
                at = source.index(after: at)
                var text = ""
                while at < source.endIndex, source[at] != "\"" {
                    if source[at] == "\\" {
                        at = source.index(after: at)
                        switch source[at] {
                        case "(":
                            var depth = 0
                            repeat {
                                if source[at] == "(" { depth += 1 } else if source[at] == ")" { depth -= 1 }
                                at = source.index(after: at)
                            } while depth > 0
                            text += "{\(count)}"
                            count += 1
                            continue
                        case "n": text += "\n"
                        case "t": text += "\t"
                        default: text.append(source[at])
                        }
                    } else {
                        text.append(source[at])
                    }
                    at = source.index(after: at)
                }
                at = source.index(after: at)
                return text
            }
            while let part = literal() {
                key += part
                read = true
                skipSpace()
                guard at < source.endIndex, source[at] == "+" else { break }
                at = source.index(after: at)
            }
            guard read else { continue }
            if at < source.endIndex, source[at] == "," {
                at = source.index(after: at)
                if let context = literal() { key = LanguageTable.name(key, context) }
            }
            keys.append(key)
            ranges.append(start.lowerBound..<at)
        }
        return (keys, ranges)
    }

    @Test func everyTextOfTheAppIsInEveryLanguage() throws {
        var found: Set<String> = []
        for (name, text) in try sources() where !name.hasPrefix("Words") && name != "LocalText.swift" {
            for key in calls(in: text).keys {
                found.insert(key)
                let entry = LanguageTable.entries[key]
                for language in Self.others {
                    guard let words = entry?.words[language] else {
                        Issue.record("\(name): no \(language) for “\(key)”")
                        continue
                    }
                    #expect(places(words) == places(key), "\(name), \(language): \(words)")
                }
            }
        }
        #expect(found.count > 1_400)
    }

    @Test func theTablesHoldNoLeftovers() {
        for (key, entry) in LanguageTable.entries {
            for (language, words) in entry.words {
                #expect(!words.isEmpty, "\(language): \(key)")
                #expect(places(words) == places(key), "\(language): \(key)")
            }
            if let english = entry.words[.english] {
                #expect(!english.unicodeScalars.contains(where: LanguageDetector.isCJK), "\(english)")
                #expect(!english.contains(where: { "，。；：？！（）「」《》、".contains($0) }), "\(english)")
            }
            // Characters written only in Simplified Chinese.
            if let traditional = entry.words[.traditional] {
                #expect(!traditional.contains(where: { "们这说书页图设开关问读记笔词译语选择联网发现时间".contains($0) }), "\(traditional)")
            }
        }
    }

    /// Chinese outside `tr` would show in every language. What is meant to stay Chinese says `kept` beside it.
    @Test func noChineseIsLeftOutsideTheTables() throws {
        let literal = /"(?:[^"\\]|\\.)*"/
        for (name, text) in try sources() where !name.hasPrefix("Words") && !text.contains("// kept: file") {
            // What stands in tr( ) is looked after by the tables; only its line breaks stay, for the numbers.
            var rest = ""
            var at = text.startIndex
            for range in calls(in: text).ranges where range.lowerBound >= at {
                rest += text[at..<range.lowerBound] + text[range].filter { $0 == "\n" }
                at = range.upperBound
            }
            rest += text[at...]
            var keeping = false
            for (number, line) in rest.components(separatedBy: "\n").enumerated() {
                if line.contains("// kept: begin") { keeping = true }
                defer { if line.contains("// kept: end") { keeping = false } }
                // Patterns the reader's words are matched against are raw strings.
                guard !keeping, !line.contains("kept"), !line.contains("#\"") else { continue }
                let code = line.components(separatedBy: "// ")[0]
                for match in code.matches(of: literal) where match.output.unicodeScalars.contains(where: LanguageDetector.isCJK) {
                    Issue.record("\(name):\(number + 1): \(match.output)")
                }
            }
        }
    }

    @Test func valuesAreFilledIn() {
        #expect(LanguageTable.fill("{0} {0|page|pages}", ["1"]) == "1 page")
        #expect(LanguageTable.fill("{0} {0|page|pages}", ["12"]) == "12 pages")
        #expect(LanguageTable.fill("{1} of {0}", ["9", "3"]) == "3 of 9")
        // What was filled in is never read for marks, and unknown marks stay.
        #expect(LanguageTable.fill("“{0}” {7}", ["{0} and {1}"]) == "“{0} and {1}” {7}")
        var entries: [String: LanguageTable.Entry] = [:]
        LanguageTable.read("你好\\n{0}\n繁 您好\\n{0}\nen Hello,␣\nja こんにちは\n\n再见\nen Bye", into: &entries)
        #expect(entries["你好\n{0}"]?.words == [.traditional: "您好\n{0}", .english: "Hello, ", .japanese: "こんにちは"])
        #expect(entries["再见"]?.words == [.english: "Bye"])
        let long: LocalText = "甲\(1)" + "乙\(2)丙\(3)"
        #expect(long.key == "甲{0}乙{1}丙{2}" && long.arguments == ["1", "2", "3"])
    }

    @Test func theSameWordCanDependOnItsPlace() {
        #expect(inLanguage(.english) { tr("打开") } == "Open")
        #expect(inLanguage(.english) { tr("打开", "开关") } == "Turn On")
        #expect(tr("打开", "开关") == "打开")
        // Something no table knows, such as a value from a newer version, stays as it is.
        #expect(inLanguage(.japanese) { tr(stored: "别的来源") } == "别的来源")
    }

    // MARK: Choosing

    @Test func theFirstLanguageItSpeaksIsUsed() {
        #expect(AppLanguage.best(among: ["zh-Hans-CN", "en-US"]) == .simplified)
        #expect(AppLanguage.best(among: ["zh-Hant-TW"]) == .traditional)
        #expect(AppLanguage.best(among: ["zh-HK", "ja"]) == .traditional)
        #expect(AppLanguage.best(among: ["zh_CN"]) == .simplified)
        #expect(AppLanguage.best(among: ["fr-FR", "ja-JP", "en"]) == .japanese)
        #expect(AppLanguage.best(among: ["ko-KR", "fr"]) == .english)
        #expect(AppLanguage.best(among: []) == .english)
    }

    private func choice() throws -> (LanguageChoice, UserDefaults, String) {
        let name = "DDReader-language-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        return (LanguageChoice(defaults: defaults, domain: name), defaults, name)
    }

    @Test func aReaderFromBeforeKeepsSimplifiedChinese() throws {
        let (choice, defaults, name) = try choice()
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(true, forKey: HelpCenter.seenQuickStartKey)
        #expect(choice.settle(startedWithLanguage: false))
        #expect(choice.chosen == .simplified && choice.language == .simplified)
        // Going back to the system's language is not undone at the next start.
        choice.choose(nil)
        #expect(!choice.settle(startedWithLanguage: false))
        #expect(choice.chosen == nil)
    }

    @Test func aNewReaderGoesByTheSystem() throws {
        let (choice, defaults, name) = try choice()
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(!choice.settle(startedWithLanguage: false))
        #expect(choice.chosen == nil)
        defaults.set(true, forKey: HelpCenter.seenQuickStartKey)
        #expect(!choice.settle(startedWithLanguage: false))
        #expect(choice.chosen == nil)
        choice.choose(.japanese)
        #expect(choice.chosen == .japanese && choice.next == .japanese)
    }

    @Test func tryingALanguageWritesNothing() throws {
        let (choice, defaults, name) = try choice()
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(true, forKey: HelpCenter.seenQuickStartKey)
        #expect(!choice.settle(startedWithLanguage: true))
        #expect(choice.chosen == nil && defaults.object(forKey: LanguageChoice.settledKey) == nil)
    }

    @Test func theMenuNamesEachLanguageInItself() throws {
        _ = NSApplication.shared
        let (choice, defaults, name) = try choice()
        defer { defaults.removePersistentDomain(forName: name) }
        choice.choose(.simplified)
        for language in AppLanguage.allCases {
            let menu = NSMenu(title: "DD Reader")
            let controller = AppLanguageMenu(choice: choice)
            inLanguage(language) { controller.install(in: menu) }
            defer { withExtendedLifetime(controller) {} }
            let item = try #require(menu.items.first)
            #expect(item.title.contains("Language"))
            let titles = item.submenu?.items.map(\.title) ?? []
            #expect(titles.suffix(4) == ["简体中文", "繁體中文", "English", "日本語"])
            #expect(item.submenu?.item(withTitle: "简体中文")?.state == .on)
        }
    }

    // MARK: What must not change with the language

    @Test func aSentNoteDoesNotLookChanged() {
        let source = SelectionSnapshot(pageIndex: 3, printedPageLabel: "ii", chapterTitle: nil, rawQuote: "attention",
                                       normalizedQuote: "attention", prefix: "", suffix: "", lineRects: [], lineRanges: [],
                                       columnFractionX: 0, columnSide: nil)
        let note = ReadingNote(id: UUID(), documentFingerprint: "f", documentTitle: "", pageCount: 9, source: source, thought: "想法",
                               translation: "注意力", translationSource: ReadingNote.appleTranslation, createdAt: Date(), updatedAt: Date())
        let hash = NoteStore.contentHash(for: note)
        for language in Self.others {
            #expect(inLanguage(language) { NoteStore.contentHash(for: note) } == hash)
        }
        #expect(inLanguage(.english) { NotionNoteSendPayload.formatPageDisplay(for: source) } == "Printed page ii")
        #expect(inLanguage(.english) { NotionNoteSendPayload.build(from: note, target: nil, includeTranslation: true).formattedTranslation }
            == "注意力 (Apple on-device translation)")
    }

    @Test func anExportKeepsTheFileItMadeBefore() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("DDReader-export-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let old = AnkiExporter.fileName(forBook: "Paper")
        #expect(inLanguage(.english) { AnkiExportSettings.fileName(forBook: "Paper", in: folder) } == "DD Reader Vocabulary · Paper.txt")
        try Data().write(to: folder.appendingPathComponent(old))
        for language in Self.others {
            #expect(inLanguage(language) { AnkiExportSettings.fileName(forBook: "Paper", in: folder) } == old)
        }
    }

    @Test func aFilledFormIsNumberedInAnyLanguage() {
        func next(_ name: String, _ language: AppLanguage) -> String {
            inLanguage(language) { FormFilling.suggestedFileName(for: URL(fileURLWithPath: "/tmp/\(name).pdf")) }
        }
        #expect(next("Form", .english) == "Form (filled).pdf")
        #expect(next("Form (filled)", .english) == "Form (filled 2).pdf")
        #expect(next("Form（已填写）", .english) == "Form (filled 2).pdf")
        #expect(next("Form (filled 2)", .simplified) == "Form（已填写 3）.pdf")
        #expect(next("Form（已填写）", .simplified) == "Form（已填写 2）.pdf")
    }

    // MARK: The companion

    @Test func herLinesAreWrittenInTraditionalToo() {
        for id in PixelLibrary.builtIn.map(\.id) + ["Hiyori", "Mao", "Haru"] {
            let persona = CompanionPersona.forModel(id)
            let known = LanguageTable.entries[persona.name]?.words[.traditional]
            #expect(known != nil, "\(persona.name)")
            guard let speech = persona.chinese else { continue }
            for line in [speech.sample, speech.greeting, speech.returning, speech.lingering, speech.selection, speech.fastReading] {
                #expect(LanguageTable.entries[line]?.words[.traditional] != nil, "\(line)")
            }
        }
        for line in CompanionLine.everyLine {
            #expect(LanguageTable.entries[line.chinese]?.words[.traditional] != nil, "\(line.chinese)")
        }
        let cat = CompanionPersona.forModel("cat")
        #expect(inLanguage(.traditional) { CompanionNudge.greeting.offlineLine(persona: cat, page: 1) } == "我是味增，今天也陪你一起看書喵！")
        #expect(CompanionNudge.lingering(minutes: 7).offlineLine(persona: cat, page: 12, language: .english)
            == "Page 12: 7 minutes already. Blink and have a stretch, meow.")
        #expect(CompanionNudge.lingering(minutes: 7).offlineLine(persona: .forModel("yuanbao"), page: 12, language: .english)
            .hasPrefix("Mmm… page 12, 7 minutes."))
    }

    @Test func sheStartsInTheLanguageOfTheMenus() {
        #expect(inLanguage(.english) { CompanionLanguage.firstChoice } == .english)
        #expect(inLanguage(.japanese) { CompanionLanguage.firstChoice } == .japanese)
        #expect(inLanguage(.traditional) { CompanionLanguage.firstChoice } == .chinese)
        #expect(inLanguage(.traditional) { CompanionPrompt.system(persona: .forModel("cat")) }.contains("繁体中文"))
        #expect(CompanionPrompt.system(persona: .forModel("cat"), language: .english).contains("Miso"))
        #expect(CompanionLanguage.detect("The word 注意力 means attention here.", latin: .english) == .english)
        #expect(CompanionLanguage.detect("この式は attention の計算だよ。", latin: .english) == .japanese)
    }

    @Test func whatTheReaderTypesIsUnderstoodInEveryLanguage() {
        for (line, words) in [("记住：我喜欢短的回答", "我喜欢短的回答"), ("記住：我喜歡短的回答", "我喜歡短的回答"),
                              ("Remember: I like short answers", "I like short answers"),
                              ("remember that I like short answers", "I like short answers"),
                              ("覚えて：短い答えが好き", "短い答えが好き")] {
            #expect(AssistantCommand.parse(line) == .remember(words), "\(line)")
        }
        #expect(AssistantCommand.parse("Take a note: check table 2") == .note("check table 2"))
        #expect(AssistantCommand.parse("記一筆：看表二") == .note("看表二"))
        #expect(AssistantCommand.parse("メモ：表2を見る") == .note("表2を見る"))
        #expect(AssistantCommand.parse("Remembering names is hard") == nil)
        #expect(AssistantCommand.parse("Notes on this page?") == nil)
        #expect(CompanionRecall.parse("What do you remember about me?") == .memory)
        #expect(CompanionRecall.parse("What have I been reading?") == .progress)
        #expect(CompanionRecall.parse("你還記得我什麼？") == .memory)
        #expect(CompanionLearning.fact(in: "我比較喜歡先看例子")?.kind == .habit)
        #expect(CompanionLearning.fact(in: "I prefer short examples")?.kind == .habit)
        #expect(UserMemoryRules.refusal("我的密碼是貓") != nil && UserMemoryRules.refusal("my salary is high") != nil)
    }

    @Test func pageMarksAreReadInEveryLanguage() {
        for reply in ["见【第 12 页】。", "見【第 12 頁】。", "See [[p. 12]].", "【第12ページ】を見て。"] {
            #expect(AssistantMarkup.pages(in: reply) == [12], "\(reply)")
        }
    }

    // MARK: Layout

    /// Every button under a selection stays in the row, however narrow the sidebar; with room each shows its words.
    @Test func theSelectionButtonsFitANarrowSidebar() {
        _ = NSApplication.shared
        for language in AppLanguage.allCases {
            inLanguage(language) {
                let bar = PreviewBar(reader: Reader())
                let buttons = [bar.highlightButton, bar.noteButton, bar.askButton, bar.assistantButton]
                // What a selection in an open book shows.
                bar.noteActionRow.isHidden = false
                for button in buttons { button.isHidden = false }
                let sidebar = NSView()
                sidebar.translatesAutoresizingMaskIntoConstraints = false
                bar.translatesAutoresizingMaskIntoConstraints = false
                sidebar.addSubview(bar)
                let width = sidebar.widthAnchor.constraint(equalToConstant: 280)
                NSLayoutConstraint.activate([
                    width,
                    sidebar.heightAnchor.constraint(equalToConstant: 600),
                    bar.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 12),
                    bar.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -12),
                    bar.topAnchor.constraint(equalTo: sidebar.topAnchor, constant: 10)
                ])
                // Wide first and wide last: a button that gives way must come back by itself.
                for wide in [520, 280, 340, 280, 520] as [CGFloat] {
                    width.constant = wide
                    // The second pass follows the buttons that changed in the first.
                    for _ in 0..<2 {
                        bar.needsLayout = true
                        sidebar.layoutSubtreeIfNeeded()
                    }
                    #expect(abs(bar.bounds.width - (wide - 24)) < 1, "\(language) \(wide): \(bar.bounds.width)")
                    #expect(bar.noteActionRow.detachedViews.isEmpty, "\(language) \(wide)")
                    #expect(buttons.allSatisfy { !$0.isHidden }, "\(language) \(wide)")
                    for button in buttons {
                        #expect(button.frame.width >= button.intrinsicContentSize.width - 1, "\(language) \(wide) \(button.title)")
                        #expect(button.frame.maxX <= bar.noteActionRow.bounds.width + 1, "\(language) \(wide) \(button.title)")
                    }
                }
                #expect(bar.askButton.imagePosition == .imageLeading, "\(language)")
                #expect(bar.assistantButton.imagePosition == .noImage, "\(language)")
            }
        }
    }

    @Test func theFirstWordingThatFitsIsTaken() {
        let font = NSFont.systemFont(ofSize: 13)
        let words = ["a rather long hint", "a hint", "hint"]
        #expect(FittingText.pick(words, font: font, width: 400) == words[0])
        #expect(FittingText.pick(words, font: font, width: 50) == words[1])
        #expect(FittingText.pick(words, font: font, width: 1) == words[2])
        #expect(FittingText.pick([], font: font, width: 1).isEmpty)
    }

    /// The quick questions go on in a second row instead of being cut at the sides.
    @Test func smallButtonsGoOnInTheNextRow() {
        _ = NSApplication.shared
        inLanguage(.english) {
            let flow = CenteredFlow()
            flow.items = [AssistantPanel.quickPage, AssistantPanel.quickSimpler, AssistantPanel.quickNote].map { AssistantPill.make($0) {} }
            for width in [256, 336, 480] as [CGFloat] {
                flow.frame = CGRect(x: 0, y: 0, width: width, height: 100)
                flow.needsLayout = true
                flow.layoutSubtreeIfNeeded()
                for item in flow.items {
                    #expect(item.frame.minX >= 0 && item.frame.maxX <= width, "\(width)")
                    #expect(item.frame.width >= item.intrinsicContentSize.width - 1, "\(width)")
                    #expect(item.frame.maxY <= flow.intrinsicContentSize.height, "\(width)")
                }
            }
        }
    }

    /// These stand in a file that is otherwise written for the model.
    @Test func howOftenTheCompanionSpeaksUpIsTranslated() {
        for choice in CompanionInitiative.Frequency.allCases {
            let titles = AppLanguage.allCases.map { language in inLanguage(language) { choice.title } }
            #expect(Set(titles).count == AppLanguage.allCases.count, "\(titles)")
        }
    }
}
