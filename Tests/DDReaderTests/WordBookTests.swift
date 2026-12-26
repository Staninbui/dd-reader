import AppKit
import Foundation
import Testing
@testable import DDReader

private let baseDate = Date(timeIntervalSince1970: 1_800_000_000)

private func context(_ sentence: String, surface: String = "", book: String = "Deep Learning",
                     fingerprint: String = "fp-a", page: Int = 4, at offset: TimeInterval = 0) -> WordContext {
    WordContext(documentFingerprint: fingerprint, bookTitle: book, pageIndex: page, pageLabel: nil,
                sentence: sentence, surface: surface, lookedUpAt: baseDate.addingTimeInterval(offset))
}

private let words = OfflineDictionary(data: Data((["embed\timˈbed\tvt. 使插入, 使嵌入\tv. fix or set securely\ti:embedding\tgre\t9000\t",
                                                   "gradient\tˈgreidiənt\tn. 倾斜度, 梯度\\na. 渐升的\tn. the graded change\ts:gradients\tcet6\t14325\t7370",
                                                   "throughput\tˈθruːput\tn. 生产量, 通过量\tn. output relative to input\t\t\t21109\t"]
    .joined(separator: "\n") + "\n").utf8))

@MainActor
private func store() -> VocabularyStore {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("DD-words-\(UUID().uuidString)")
    return VocabularyStore(storageURL: folder.appendingPathComponent("vocabulary.json"), debounceInterval: 0)
}

/// Three words from two books. "gradient" was looked up in both, and most often.
@MainActor
private func filled() -> VocabularyStore {
    let store = store()
    store.record(term: "gradient", definition: "n. 倾斜度", source: "s", context: context("The gradient vanishes.", surface: "gradient", at: 0))
    store.record(term: "gradient", definition: "n. 倾斜度", source: "s",
                 context: context("Gradients flow back.", surface: "Gradients", book: "Attention", fingerprint: "fp-b", page: 7, at: 5))
    store.record(term: "throughput", definition: "n. 生产量", source: "s", context: context("Throughput rises.", surface: "Throughput", at: 10))
    store.record(term: "embed", definition: "vt. 使嵌入", source: "s",
                 context: context("We embed tokens.", surface: "embed", book: "Attention", fingerprint: "fp-b", at: 20))
    return store
}

@MainActor
@Suite struct WordBookTests {
    @Test func wordsAreOrderedAsAsked() {
        let entries = filled().entries
        func keys(_ order: WordBook.Order) -> [String] { WordBook.shown(entries, order: order).map { $0.key } }
        #expect(keys(.recent) == ["embed", "throughput", "gradient"])
        #expect(keys(.often) == ["gradient", "embed", "throughput"])
        #expect(keys(.name) == ["embed", "gradient", "throughput"])
    }

    @Test func aBookShowsItsOwnWordsAndSentences() throws {
        let entries = filled().entries
        #expect(WordBook.shown(entries, book: "fp-a").map { $0.key } == ["throughput", "gradient"])
        let gradient = try #require(entries.first { $0.key == "gradient" })
        #expect(WordBook.contexts(of: gradient, in: "fp-a").map { $0.sentence } == ["The gradient vanishes."])
        #expect(WordBook.contexts(of: gradient, in: nil).first?.bookTitle == "Attention")
        let books = WordBook.books(in: entries)
        #expect(books.map { $0.title } == ["Attention", "Deep Learning"])
        #expect(books.map { $0.count } == [2, 2])
    }

    @Test func searchLooksAtTheWordItsMeaningAndTheSentence() {
        let entries = filled().entries
        func keys(_ query: String) -> [String] { WordBook.shown(entries, matching: query).map { $0.key } }
        #expect(keys("GRAD") == ["gradient"])
        #expect(keys("嵌入") == ["embed"])
        #expect(keys("tokens") == ["embed"])
        #expect(keys("attention") == ["embed", "gradient"])
        #expect(keys("attention flow") == ["gradient"])
        #expect(keys("  ").count == 3)
        #expect(keys("nothing").isEmpty)
        // The word itself comes before words that only mention it.
        let store = filled()
        store.record(term: "slope", definition: "n. 斜坡", source: "s", context: context("The slope is the gradient.", at: 99))
        #expect(WordBook.shown(store.entries, matching: "gradient").map { $0.key } == ["gradient", "slope"])
    }

    @Test func theMeaningComesFromTheOfflineDictionaryOrFromWhatWasKept() throws {
        let store = filled()
        let gradient = try WordBook.meaning(of: #require(store.entry(forKey: "gradient")), dictionary: words, target: "zh-Hans")
        #expect(gradient.lines == ["n.  倾斜度, 梯度", "a.  渐升的"] && gradient.sound == "ˈgreidiənt" && gradient.commonness == 3)
        // Words kept by earlier versions, or without the dictionary, show what macOS said.
        store.record(term: "ansatz", definition: "ansatz | ˈanzats | noun an assumption about the form of a function.",
                     source: "macOS", context: context("An ansatz."))
        let ansatz = try WordBook.meaning(of: #require(store.entry(forKey: "ansatz")), dictionary: words, target: "zh-Hans")
        #expect(ansatz.lines.first?.contains("an assumption") == true && ansatz.sound == "ˈanzats" && ansatz.commonness == 0)
        let alone = try WordBook.meaning(of: #require(store.entry(forKey: "gradient")), dictionary: nil, target: "zh-Hans")
        #expect(alone.lines == ["n.  倾斜度"])
    }

    @Test func theWordIsFoundAgainOnItsPage() throws {
        let page = "The gradient is large. Then the gra-\ndient vanishes and the gradient is gone. Gradients flow back."
        func place(_ sentence: String, _ surface: String) -> String? {
            guard let range = WordBook.place(of: context(sentence, surface: surface), in: page) else { return nil }
            let text = page as NSString
            return String(text.substring(to: range.location).suffix(4)) + "|" + text.substring(with: range)
        }
        #expect(place("Then the gradient vanishes and the gradient is gone.", "gradient") == "the |gradient")
        #expect(place("Gradients flow back.", "Gradients") == "ne. |Gradients")
        // Another sentence, as when the page was read differently: the first time the word stands there.
        #expect(place("Something else.", "gradient") == "The |gradient")
        #expect(place("Something else.", "attention") == nil)
        #expect(place("Something else.", "") == nil)
    }

    @Test func aRemovedWordCanBeBroughtBack() throws {
        let store = filled()
        var changes = 0
        store.addObserver { changes += 1 }
        let gradient = try #require(store.entry(forKey: "gradient"))
        store.remove(key: "gradient")
        #expect(store.entry(forKey: "gradient") == nil && changes == 1)
        store.restore(gradient)
        #expect(store.entry(forKey: "gradient") == gradient && changes == 2)
        // Looked up again meanwhile: the newer one stays.
        store.restore(gradient)
        #expect(store.entries.filter { $0.key == "gradient" }.count == 1 && changes == 2)
    }
}

@MainActor
@Suite(.exclusive) struct WordBookWindowTests {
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

    private func window(_ store: VocabularyStore) -> WordBookWindowController {
        _ = NSApplication.shared
        return WordBookWindowController(store: store, dictionary: words, speaker: Speaker())
    }

    @Test func itShowsTheWordsWithMeaningAndSentence() {
        let controller = window(filled())
        controller.reload()
        let shown = texts(in: controller.list)
        #expect(shown.filter { ["embed", "throughput", "gradient"].contains($0) } == ["embed", "throughput", "gradient"])
        #expect(shown.contains { $0.contains("n.  倾斜度, 梯度") })
        #expect(shown.contains { $0.contains("We embed tokens.") })
        #expect(shown.contains { $0.contains("★★★☆☆") && $0.contains("查过 2 次") })
    }

    @Test func removingShowsAWayBack() throws {
        let store = filled()
        let controller = window(store)
        controller.reload()
        #expect(press("去掉", in: controller.list))
        #expect(store.entry(forKey: "embed") == nil)
        #expect(!texts(in: controller.list).contains("embed"))
        let content = try #require(controller.window?.contentView)
        #expect(press("撤销", in: content))
        #expect(store.entry(forKey: "embed") != nil && texts(in: controller.list).contains("embed"))
    }

    @Test func aWordLeadsBackToItsPage() {
        let controller = window(filled())
        var asked: [Int] = []
        controller.onShow = { asked.append($0.pageIndex); return true }
        controller.reload()
        #expect(press("回到原文", in: controller.list) && asked == [4])
    }

    @Test func anEmptyBookSaysHowToFillIt() {
        let controller = window(store())
        controller.reload()
        #expect(texts(in: controller.list).contains { $0.contains("双击") })
        controller.searchField.stringValue = "x"
        controller.reload()
        #expect(texts(in: controller.list).contains { $0.contains("双击") })
        let full = window(filled())
        full.searchField.stringValue = "nothing"
        full.reload()
        #expect(texts(in: full.list) == ["没有找到"])
    }

    /// Thousands of words must not be laid out at once.
    @Test func aLongListComesInParts() {
        let store = store()
        for number in 0..<130 {
            let term = "word" + String(UnicodeScalar(UInt8(97 + number / 26))) + String(UnicodeScalar(UInt8(97 + number % 26)))
            store.record(term: term, definition: "n. 词", source: "s", context: context("S \(number).", at: TimeInterval(number)))
        }
        let controller = window(store)
        controller.reload()
        #expect(texts(in: controller.list).filter { $0.hasPrefix("word") }.count == WordBookWindowController.part)
        #expect(press("再显示 80 个", in: controller.list))
        #expect(texts(in: controller.list).filter { $0.hasPrefix("word") }.count == 130)
    }

    @Test func nothingIsCutInANarrowWindowInAnyLanguage() throws {
        for language in AppLanguage.allCases {
            try AppLanguage.$forNow.withValue(language) {
                let controller = window(filled())
                let shown = try #require(controller.window)
                shown.setContentSize(shown.contentMinSize)
                controller.reload()
                let content = try #require(shown.contentView)
                content.layoutSubtreeIfNeeded()
                func check(_ view: NSView) {
                    guard !view.isHidden else { return }
                    if let button = view as? PillButton {
                        #expect(button.frame.width >= button.intrinsicContentSize.width - 1, "\(language) \(button.title)")
                        let edge = button.convert(button.bounds, to: content).maxX
                        #expect(edge <= content.bounds.width + 1, "\(language) \(button.title)")
                    }
                    view.subviews.forEach(check)
                }
                check(content)
            }
        }
    }
}
