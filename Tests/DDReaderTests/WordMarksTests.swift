import AppKit
import Foundation
import PDFKit
import Testing
@testable import ColumnSamples
@testable import DDReader

private let words = OfflineDictionary(data: Data(([
    "analyses\t\tpl. 分析, 检验\t\t0:analysis/1:s\t\t\t",
    "analyses\t>analysis:s",
    "analysis\təˈnælisis\tn. 分析\tn. an investigation\ts:analyses\tcet4\t900\t1200",
    "embed\timˈbed\tvt. 使嵌入\tv. fix or set securely\ti:embedding/p:embedded\tgre\t9000\t",
    "gradient\tˈgreidiənt\tn. 梯度\tn. the graded change\ts:gradients\tcet6\t14325\t7370",
    "less\tles\ta. 较少的\ta. smaller\t\t\t477\t379",
    "lessing\t\tn. 莱辛\tn. German playwright\t\t\t\t",
    "meet\tmiːt\tvt. 遇见\tv. come together\ti:meeting/p:met\tzk gk\t300\t200",
    "meeting\tˈmiːtiŋ\tn. 会议\tn. a gathering\ts:meetings\t\t772\t457",
    "meeting\t>meet:i",
    "model\tˈmɒdl\tn. 模型\tn. a simplified description\ts:models/i:modelling/p:modelled\tzk gk\t500\t600",
    "run\trʌn\tn. 跑\tv. move fast\tp:ran/i:running/3:runs\tzk gk\t200\t210"
].joined(separator: "\n") + "\n").utf8))

/// What is found in `text`, as "word: what it was found for".
private func found(_ text: String, seen: [String] = [], terms: [String] = [], dictionary: OfflineDictionary? = words) -> [String] {
    var forms = WordForms(dictionary: dictionary)
    let items = terms.map { WordMatcher.Item(words: $0, kind: .term) } + seen.map { WordMatcher.Item(words: $0, kind: .seen) }
    let matcher = WordMatcher(items: items, forms: &forms)
    return matcher.matches(in: text).map { match in
        (text as NSString).substring(with: match.range) + ": " + items[match.item].words
    }
}

@Suite struct WordFormsTests {
    private func forms(_ word: String, _ dictionary: OfflineDictionary? = words) -> Set<String> {
        var forms = WordForms(dictionary: dictionary)
        return forms.all(of: word)
    }

    @Test func theDictionarySaysWhatTheFormsAre() {
        #expect(forms("run").isSuperset(of: ["run", "ran", "running", "runs"]))
        #expect(forms("gradient") == ["gradient", "gradients"])
        // Kept as a plural, it still leads to its singular, and the other way round.
        #expect(forms("analyses").contains("analysis") && forms("analysis").contains("analyses"))
        // A tense counts, also where it is a noun of its own; that noun does not lead back to the verb.
        #expect(forms("meet").contains("meeting"))
        #expect(!forms("meeting").contains("met"))
        #expect(forms("embed").contains("embeddings"))
    }

    @Test func americanSpellingIsKnown() {
        #expect(forms("model").isSuperset(of: ["models", "modelling", "modeling", "modelled", "modeled"]))
    }

    @Test func wordsWithoutFormsGetTheRegularOnes() {
        #expect(forms("tokenizer").contains("tokenizers"))
        #expect(WordForms.regular("query") == ["queries", "queried", "querying"])
        #expect(WordForms.regular("array") == ["arrays", "arrayed", "arraying"])
        #expect(WordForms.regular("cache") == ["caches", "cached", "caching"])
        #expect(WordForms.regular("batch").first == "batches")
        #expect(WordForms.regular("embedding") == ["embeddings"])
        // “lessing” is another word.
        #expect(!forms("less").contains("lessing"))
        // Without the dictionary there are only these.
        #expect(forms("run", nil).contains("runs") && !forms("run", nil).contains("ran"))
        // Too short, or not written in plain letters: only as it is.
        #expect(forms("ai") == ["ai"] && forms("café") == ["café"])
    }
}

@Suite struct WordMatcherTests {
    @Test func everyFormOfALookedUpWordIsFound() {
        #expect(found("He ran two models. Modeling runs on.", seen: ["run", "model"])
            == ["ran: run", "models: model", "Modeling: model", "runs: run"])
        #expect(found("A remodel of the rerun.", seen: ["run", "model"]).isEmpty)
    }

    @Test func aWordBrokenAtTheEndOfALineIsOneWord() {
        #expect(found("the gra-\ndients vanish", seen: ["gradient"]) == ["gra-\ndients: gradient"])
        #expect(found("the gra\u{AD}dient", seen: ["gradient"]) == ["gra\u{AD}dient: gradient"])
        // Two halves of another word, and a name after a dash, are left alone.
        #expect(found("the gra-\nded gradient", seen: ["gradient"]) == ["gradient: gradient"])
        #expect(found("Gra-\nDient", seen: ["gradient"]).isEmpty)
        var forms = WordForms(dictionary: words)
        let matcher = WordMatcher(items: [.init(words: "gradient", kind: .seen)], forms: &forms)
        #expect(matcher.matches(in: "gra-\ndient gradient").map(\.isBroken) == [true, false])
    }

    @Test func theLongerPhraseCounts() {
        let kept = ["gradient", "gradient descent"]
        #expect(found("Gradient descent follows the gradient.", seen: kept) == ["Gradient descent: gradient descent", "gradient: gradient"])
        #expect(found("gradient-descent and gradient\ndescent", seen: kept).count == 2)
        #expect(found("gradient. Descent", seen: ["gradient descent"]).isEmpty)
        // The ends of a phrase change.
        #expect(found("two loss functions", seen: ["loss function"]) == ["loss functions: loss function"])
        #expect(found("pre-\ntrained", seen: ["pre-train"]) == ["pre-\ntrained: pre-train"])
    }

    @Test func wordsOnEveryLineAreNotMarked() {
        #expect(found("The model is in it.", seen: ["the", "is", "it", "in", "a", "model"]) == ["model: model"])
        // Fixed on purpose, they are.
        #expect(found("What is IT? It is IT.", terms: ["IT"]) == ["IT: IT", "IT: IT"])
        #expect(found("LLMs beat an LLM", terms: ["LLM"]) == ["LLMs: LLM", "LLM: LLM"])
    }

    @Test func aTermComesBeforeTheSameWordLookedUp() {
        #expect(found("models", seen: ["model"], terms: ["model"]) == ["models: model"])
        var forms = WordForms(dictionary: words)
        let matcher = WordMatcher(items: [.init(words: "model", kind: .seen), .init(words: "model", kind: .term)], forms: &forms)
        #expect(matcher.matches(in: "models").map(\.item) == [1])
    }

    @Test func chineseJapaneseAndSignsAreLookedForAsTheyAre() {
        #expect(found("這個注意力機制，注意力。", terms: ["注意力"]) == ["注意力: 注意力", "注意力: 注意力"])
        #expect(found("注意力机制和注意力", terms: ["注意力", "注意力机制"]) == ["注意力机制: 注意力机制", "注意力: 注意力"])
        #expect(found("BERT模型", terms: ["BERT"]) == ["BERT: BERT"])
        #expect(found("C and C++ but not C++11", terms: ["C++"]) == ["C++: C++"])
        // One character looked up would be found inside too many other words.
        #expect(found("学生学习", seen: ["学"]).isEmpty)
    }

    @Test func aLongPageAndALongListAreQuick() {
        var forms = WordForms(dictionary: words)
        let letters = Array("abcdefghijklmnopqrstuvwxyz").map(String.init)
        let many = letters.flatMap { a in letters.flatMap { b in letters.prefix(6).map { "zq\(a)\(b)\($0)" } } }
        let matcher = WordMatcher(items: many.map { .init(words: $0, kind: .seen) }, forms: &forms)
        let page = String(repeating: "Some words of a page that zqabc nobody knows. ", count: 200)
        let clock = ContinuousClock()
        let time = clock.measure { #expect(matcher.matches(in: page).count == 200) }
        // Far more than it should take, so that a busy machine does not fail.
        #expect(time < .milliseconds(500), "\(time)")
    }
}

@MainActor
@Suite(.exclusive)
struct WordMarksTests {
    @MainActor private struct Rig {
        let reader: Reader
        let store: VocabularyStore
        let choice: WordMarkChoice
        let url: URL
        var marks: WordMarks { reader.wordMarks }
        var overlay: WordMarkOverlay? { reader.view.subviews.compactMap { $0 as? WordMarkOverlay }.first }
    }

    private func rig(looking up: [String] = ["throughput"], in sample: ColumnSample = .rows) throws -> Rig {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("DD-marks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("Paper.pdf")
        try sample.pdf().write(to: url)
        let store = VocabularyStore(storageURL: folder.appendingPathComponent("vocabulary.json"), debounceInterval: 0)
        for word in up { look(up: word, in: store) }
        let choice = WordMarkChoice(defaults: try #require(UserDefaults(suiteName: "DDReader-marks-\(UUID().uuidString)")))
        let reader = Reader(notes: NoteStore(storageURL: folder.appendingPathComponent("notes.json")))
        reader.wordMarks.delay = 0
        reader.wordMarks.start(with: store, dictionary: words, choice: choice)
        try reader.open(url)
        reader.view.layoutDocumentView()
        return Rig(reader: reader, store: store, choice: choice, url: url)
    }

    private func look(up word: String, in store: VocabularyStore) {
        store.record(term: word, definition: "n. 词", source: "s",
                     context: WordContext(documentFingerprint: "elsewhere", bookTitle: "B", pageIndex: 0, pageLabel: nil,
                                          sentence: "S " + word, surface: word, lookedUpAt: Date()))
    }

    /// Waits until the first page has this many marked words and terms.
    private func expect(_ rig: Rig, seen: Int, terms: Int = 0) async throws {
        try await waitUntil {
            guard let lines = rig.marks.lines(onPage: 0) else { return false }
            return lines.seen.count == seen && lines.terms.count == terms
        }
        let lines = rig.marks.lines(onPage: 0)
        #expect(lines?.seen.count == seen && lines?.terms.count == terms, "\(String(describing: lines))")
    }

    @Test func lookedUpWordsAreMarkedWhereTheyStand() async throws {
        let rig = try rig()
        try await expect(rig, seen: 2)
        let page = try #require(rig.reader.view.document?.page(at: 0))
        let text = try #require(page.string) as NSString
        let word = try #require(page.selection(for: text.range(of: "throughput"))).bounds(for: page)
        #expect(rig.marks.lines(onPage: 0)?.seen.contains { abs($0.minX - word.minX) < 1 && abs($0.minY - word.minY) < 1 } == true)
        let overlay = try #require(rig.overlay)
        #expect(!overlay.isHidden && overlay.layer?.sublayers?.isEmpty == false)
        // The page below gets every click.
        #expect(overlay.hitTest(NSPoint(x: 10, y: 10)) == nil)
    }

    /// “self-atten-” and “tion” on the next line.
    @Test func aBrokenWordGetsALineUnderBothHalves() async throws {
        let rig = try rig(looking: ["attention"], in: .columns)
        try await expect(rig, seen: 2)
    }

    @Test func aNewWordAndTheSwitchShowAtOnce() async throws {
        let rig = try rig()
        try await expect(rig, seen: 2)
        look(up: "memory", in: rig.store)
        try await expect(rig, seen: 5)
        rig.store.remove(key: "memory")
        try await expect(rig, seen: 2)
        rig.choice.setOn(false)
        #expect(rig.marks.lines(onPage: 0) == nil && rig.overlay?.isHidden == true)
        rig.choice.setOn(true)
        try await expect(rig, seen: 2)
        #expect(rig.overlay?.isHidden == false)
    }

    @Test func aTermOfTheBookIsMarkedAsOne() async throws {
        let rig = try rig()
        let book = try #require(rig.reader.currentFingerprint)
        rig.store.fixTerm("throughput", as: "吞吐量", target: "zh-Hans", book: book, title: "Paper")
        try await expect(rig, seen: 0, terms: 2)
        rig.store.fixTerm("memory", as: "内存", target: "zh-Hans", book: "another book", title: "Other")
        try await Task.sleep(for: .milliseconds(80))
        try await expect(rig, seen: 0, terms: 2)
    }

    @Test func nothingOfItReachesTheDocumentOrAFile() async throws {
        let rig = try rig()
        let before = try Data(contentsOf: rig.url)
        let page = try #require(rig.reader.view.document?.page(at: 0))
        let annotations = page.annotations.count
        try await expect(rig, seen: 2)
        #expect(page.annotations.count == annotations)
        #expect(rig.reader.view.highlightedSelections == nil, "that is where search results are")
        #expect(rig.reader.notes?.highlights.isEmpty == true)
        #expect(try Data(contentsOf: rig.url) == before)
        #expect(rig.reader.annotatedExportPlan().marks.isEmpty)
    }

    @Test func theMarksGoAlongWhenThePageMoves() async throws {
        let rig = try rig()
        try await expect(rig, seen: 2)
        let page = try #require(rig.reader.view.document?.page(at: 0))
        func gap() throws -> CGPoint {
            let base = try #require(rig.overlay?.layer?.sublayers?.first)
            let corner = rig.reader.view.convert(page.bounds(for: rig.reader.view.displayBox), from: page).origin
            return CGPoint(x: base.position.x - corner.x, y: base.position.y - corner.y)
        }
        #expect(try abs(gap().x) < 0.5 && abs(gap().y) < 0.5)
        rig.reader.zoom(by: 1.6)
        rig.reader.view.layoutDocumentView()
        if let clip = rig.reader.view.documentView?.enclosingScrollView?.contentView {
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: clip.bounds.minY + 40))
        }
        #expect(try abs(gap().x) < 0.5 && abs(gap().y) < 0.5)
    }

    @Test func anotherBookStartsClean() async throws {
        let rig = try rig()
        try await expect(rig, seen: 2)
        let other = rig.url.deletingLastPathComponent().appendingPathComponent("Other.pdf")
        try ColumnSample.textbook.pdf().write(to: other)
        try rig.reader.open(other)
        try await expect(rig, seen: 1)
    }

    @Test func aReaderWithoutWordsHasNoOverlay() throws {
        _ = NSApplication.shared
        let reader = Reader()
        reader.view.document = PDFDocument(data: ColumnSample.rows.pdf())
        reader.wordMarks.wordsChanged()
        #expect(!reader.view.subviews.contains { $0 is WordMarkOverlay })
    }

    @Test func theChoiceIsRememberedAndStartsOn() throws {
        let name = "DDReader-marks-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let choice = WordMarkChoice(defaults: defaults)
        var told = 0
        choice.addObserver { told += 1 }
        #expect(choice.isOn)
        choice.setOn(true)
        #expect(told == 0)
        choice.setOn(false)
        #expect(told == 1 && !WordMarkChoice(defaults: defaults).isOn)
    }

    /// Faint, but there: against white paper, and against the dimmed page, which the marks are not filtered with.
    @Test func theLinesCanBeSeenOnWhiteAndOnDimmedPages() throws {
        func parts(_ color: NSColor) throws -> (SIMD3<Double>, Double) {
            let c = try #require(color.usingColorSpace(.sRGB))
            return (SIMD3(Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent)), Double(c.alphaComponent))
        }
        func luminance(_ c: SIMD3<Double>) -> Double {
            func channel(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
            return 0.2126 * channel(c.x) + 0.7152 * channel(c.y) + 0.0722 * channel(c.z)
        }
        for (dimmed, paper) in [(false, SIMD3<Double>(1, 1, 1)), (true, PageLight.paper)] {
            for kind in [WordMatcher.Kind.seen, .term] {
                let (color, alpha) = try parts(WordMarks.color(kind, dimmed: dimmed))
                let line: SIMD3<Double> = color * alpha, below: SIMD3<Double> = paper * (1 - alpha)
                let (a, b) = (luminance(line + below), luminance(paper))
                let contrast = (max(a, b) + 0.05) / (min(a, b) + 0.05)
                #expect(contrast > 2.2 && contrast < 5, "\(kind), dimmed \(dimmed): \(contrast)")
            }
        }
    }
}
