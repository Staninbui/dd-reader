import PDFKit
import Testing
@testable import ColumnSamples
@testable import DDReader

@MainActor
@Suite(.exclusive)
struct TranslationTests {
    func button(_ name: String, _ view: NSView) -> NSButton? {
        if let b = view as? NSButton, b.title == name { return b }
        return view.subviews.lazy.compactMap { button(name, $0) }.first
    }

    @Test func selectionOffersTranslationWithoutChangingPDF() async throws {
        _ = NSApplication.shared
        let reader = Reader()
        let session = DictionarySession(service: TestDictionary(["throughput": "throughput noun 吞吐量"]), speaker: Speaker())
        let service = FixtureTranslator()
        let model = TranslationModel(service: service)
        let panel = PreviewBar(reader: reader, dictionary: session, translation: model)
        reader.view.document = PDFDocument(data: ColumnSample.rows.pdf())
        let page = try #require(reader.view.currentPage)
        reader.preview(at: reader.view.convert(CGPoint(x: 230, y: 714), from: page))
        let selection = try #require(reader.view.currentSelection)
        await session.search("throughput").value
        // The entry explains it already, so nothing is translated until asked for.
        #expect(service.inputs.isEmpty)
        panel.showDetails(true)
        try #require(button("翻译选区", panel)).performClick(nil)
        await model.pending?.value
        #expect(service.inputs == ["throughput"])
        #expect(reader.view.currentSelection === selection)
        reader.expandSentence()
        #expect(reader.previewResult?.raw == ColumnSample.left.joined(separator: "\n"))
        reader.restoreSelection()
        #expect(reader.view.currentSelection === selection)
    }
}

@MainActor
final class FixtureTranslator: DeviceTranslating {
    var availability = TranslationSupport.installed
    var downloads = 0
    var deny = false
    /// Gives the text back as it was, as Apple's does with names and a wrongly detected language.
    var echoes = false
    var waitForSheet = false
    var sheet: CheckedContinuation<Void, Never>?
    var inputs: [String] = []
    var pairs: [TranslationPair] = []
    let started = AsyncStream<Void>.makeStream()
    var held: CheckedContinuation<String, Never>?
    func status(_ pair: TranslationPair) async -> TranslationSupport { availability }
    func prepare(_ pair: TranslationPair) async throws {
        downloads += 1
        if waitForSheet {
            await withCheckedContinuation { sheet = $0; started.continuation.yield(()) }
        }
        if deny { throw CancellationError() }
        availability = .installed
    }
    func translate(_ source: String, pair: TranslationPair) async throws -> String {
        inputs.append(source)
        pairs.append(pair)
        if source == "First." { return await withCheckedContinuation { held = $0; started.continuation.yield(()) } }
        return echoes ? source + "。" : "译：" + source
    }
}

extension TranslationTests {
    @Test func packageOnlyOnRequest() async {
        let service = FixtureTranslator()
        let model = TranslationModel(service: service)
        service.availability = .unsupported
        await model.request("Hello").value
        #expect(model.state == .unsupported && service.inputs.isEmpty)
        service.availability = .missing
        await model.request("Hello").value
        #expect(model.state == .missing && service.downloads == 0)
        service.deny = true
        await model.request("Hello", download: true).value
        #expect(model.state == .declined && service.downloads == 1 && service.inputs.isEmpty)
        service.deny = false
        await model.request("Hello", download: true).value
        #expect(model.state == .result("译：Hello") && service.downloads == 2)
    }

    @Test(arguments: [true, false])
    func staleReply(replace: Bool) async {
        let service = FixtureTranslator()
        let model = TranslationModel(service: service)
        let old = model.request("First.")
        for await _ in service.started.stream { break }
        if replace { await model.request("Second.").value } else { model.clear() }
        service.held?.resume(returning: "迟到")
        await old.value
        #expect(model.state == (replace ? .result("译：Second.") : .idle))
    }

    @Test nonisolated func technicalSpansSurviveDamagedTranslation() async throws {
        let input = "See Fig. 4 for the O(n log n) case. Set max_tokens to 128 [7]. Let y = a + x. Use 3.14%."
        let result = try await TechnicalTranslation.translate(input) { text in
            text == input ? "丢失变量" : "译"
        }
        for token in ["4", "O(n log n)", "max_tokens", "128", "[7]", "y = a + x", "3.14%"] {
            #expect(result.contains(token))
        }
        #expect(result.contains("译"))
    }
}

extension TranslationTests {
    @Test func technicalRangeChangesAndConfirmation() async throws {
        _ = NSApplication.shared
        let reader = Reader()
        let service = FixtureTranslator()
        let model = TranslationModel(service: service)
        let panel = PreviewBar(reader: reader, translation: model)
        reader.view.document = PDFDocument(data: SentenceSample.pdf())
        let page = try #require(reader.view.currentPage)
        let text = try #require(page.string as NSString?)
        for word in ["Fig", "max_tokens", "calculation"] {
            let seed = try #require(page.selection(for: text.range(of: word)))
            reader.view.currentSelection = seed
            reader.expandSentence()
            let query = try #require(reader.previewResult?.query)
            if word == "calculation" {
                #expect(reader.needsConfirmation && model.state == .idle)
                try #require(button("确认范围", panel)).performClick(nil)
            } else {
                #expect(query == (word == "Fig" ? SentenceSample.first : SentenceSample.second))
            }
            await model.pending?.value
            #expect(model.state == .result("译：" + query))
            reader.adjustSentence(startEdge: true, by: 1)
            let changed = try #require(reader.previewResult?.query)
            await model.pending?.value
            #expect(changed != query && model.state == .result("译：" + changed))
            reader.restoreSelection()
            #expect(reader.view.currentSelection === seed && model.state == .idle)
        }
    }
}

extension TranslationTests {
    @Test func downloadSheetKeepsQueryUntilRefusal() async throws {
        _ = NSApplication.shared
        let r = Reader()
        let service = FixtureTranslator()
        service.availability = .missing
        service.deny = true
        service.waitForSheet = true
        let model = TranslationModel(service: service)
        let window = ReadingWindow(contentRect: r.view.bounds, styleMask: .titled, backing: .buffered, defer: false)
        window.reader = r
        // Other tests broadcast synthetic application deactivation while we await a reply.
        NotificationCenter.default.removeObserver(window, name: NSApplication.didResignActiveNotification, object: nil)
        let space = ReadingWorkspace(reader: r, translation: model)
        window.contentView = space
        r.view.document = PDFDocument(data: SentenceSample.pdf())
        let page = try #require(r.view.currentPage)
        r.view.currentSelection = page.selection(for: (page.string! as NSString).range(of: "max_tokens"))
        r.expandSentence()
        await model.pending?.value
        try #require(button("下载语言包", space.panel)).performClick(nil)
        for await _ in service.started.stream { break }
        let task = model.pending
        let sheet = NSPanel()
        window.beginSheet(sheet, completionHandler: nil)
        window.resignKey()
        #expect(model.state == .preparing && r.previewResult?.query == SentenceSample.second)
        window.endSheet(sheet)
        service.sheet?.resume()
        await task?.value
        #expect(model.state == .declined && r.previewResult?.query == SentenceSample.second)
        // Switching away keeps the sentence and its panel; the reader closes it with Esc.
        window.resignKey()
        #expect(model.state == .declined && r.previewResult?.query == SentenceSample.second)
    }
}

extension TranslationTests {
    @Test func pinnedTranslationStaysNearOriginal() async throws {
        _ = NSApplication.shared
        let r = Reader()
        let model = TranslationModel(service: FixtureTranslator())
        let space = ReadingWorkspace(reader: r, translation: model)
        let window = ReadingWindow(contentRect: r.view.bounds, styleMask: .titled, backing: .buffered, defer: false)
        window.contentView = space
        r.view.document = PDFDocument(data: ColumnSample.rows.pdf())
        let page = try #require(r.view.currentPage)
        r.view.currentSelection = page.selection(for: (page.string! as NSString).range(of: "throughput"))
        r.expandSentence()
        await model.pending?.value
        space.togglePin()
        space.layoutSubtreeIfNeeded()
        let lead = space.panel.lead
        #expect(lead.translatedText.hasPrefix("译："))
        let offset = space.panel.convert(lead.bounds, from: lead)
        let distance = space.panel.isFlipped ? offset.minY : space.panel.bounds.maxY - offset.maxY
        #expect(distance < 40)
    }

    @Test nonisolated func numericPrefixIsNotAnExactMatch() async throws {
        let result = try await TechnicalTranslation.translate("Limit to 128.") { text in
            text.contains("128") ? "限制为1280。" : "限制为"
        }
        #expect(result.contains("128") && !result.contains("1280"))
    }
}

extension TranslationTests {
    @Test nonisolated func equationsAndStandaloneVariables() async throws {
        let source = "Map from A to B. Evaluate f(x) = 3.5 [12] and x_i = 0.5."
        let result = try await TechnicalTranslation.translate(source) { _ in "译" }
        for token in ["A", "B", "f(x) = 3.5", "[12]", "x_i = 0.5"] {
            #expect(result.contains(token))
        }
    }
}

extension TranslationTests {
    @Test(arguments: [
        ("The assignment total += value updates the sum.", "total += value"),
        ("Run git status to view local changes.", "git status"),
        (#"Run git commit -m "Fix broken tests" to record the changes."#, #"git commit -m "Fix broken tests""#),
        ("Execute npm run build --silent before shipping.", "npm run build --silent"),
        ("Type python3 tools/check.py --name 'Test suite' in the terminal.", "python3 tools/check.py --name 'Test suite'"),
        ("Run ./verify --label=“Local changes” and inspect the report.", "./verify --label=“Local changes”"),
        ("Run git log --oneline, then inspect the output.", "git log --oneline"),
        ("Use counter-=step to adjust the count.", "counter-=step"),
        ("Apply mask <<= 2 before storing it.", "mask <<= 2"),
        ("The operation ratio *= scale(x) changes the result.", "ratio *= scale(x)")
    ])
    nonisolated func inlineCodeSurvivesTranslation(_ source: String, _ literal: String) async throws {
        let result = try await TechnicalTranslation.translate(source) { part in
            if part == source { return "已改写代码和参数" }
            let prose = source.components(separatedBy: literal).map { $0.trimmingCharacters(in: .whitespaces) }
            if part == prose.first { return "前文" }
            if part == prose.last { return "后文" }
            return "片段边界错误"
        }
        #expect(result.contains(literal))
        #expect(result.hasPrefix("前文") && result.hasSuffix("后文"))
    }

    @Test(arguments: ["Run the tests to confirm the changes.", "Execute a simple plan before lunch.",
                      "Run daily to improve your health.", "Type your full name in the box.",
                      "Use the current status to decide.", "We run local checks every day."])
    nonisolated func ordinaryProseIsNotACommand(_ text: String) async throws {
        let result = try await TechnicalTranslation.translate(text) { _ in "完整译文" }
        #expect(result == "完整译文")
    }
}

extension TranslationTests {
    @Test nonisolated func commandKeepsSurroundingContext() async throws {
        let source = "Run git diff to inspect changes."
        let result = try await TechnicalTranslation.translate(source) { input in
            if input == source { return "运行差异查看更改。" }
            guard input.hasPrefix("Run "), input.hasSuffix(" to inspect changes.") else { return "孤立片段" }
            return input.replacingOccurrences(of: "Run ", with: "运行 ")
                .replacingOccurrences(of: " to inspect changes.", with: " 查看更改。")
        }
        #expect(result == "运行 git diff 查看更改。")
    }
}

extension TranslationTests {
    @Test(arguments: [
        ("Use git status to view local changes.", "git status"),
        ("The git status command shows local changes.", "git status"),
        ("The git log --oneline command lists commits.", "git log --oneline"),
        ("Use npm run build --silent before shipping.", "npm run build --silent"),
        (#"Use git commit -m "Update the docs" to save changes."#, #"git commit -m "Update the docs""#),
        ("The cargo test command checks the crate.", "cargo test"),
        ("Use python3 tools/check.py --verbose to check the files.", "python3 tools/check.py --verbose"),
        ("Use ./verify --quiet to check the files.", "./verify --quiet"),
        ("After git diff, inspect the files.", "git diff"),
        ("Use git status every morning.", "git status"),
        ("The git rebase command rewrites history.", "git rebase"),
        ("Use kubectl apply -f deployment.yaml to update the service.", "kubectl apply -f deployment.yaml"),
        ("Use docker ps --all to list containers.", "docker ps --all"),
        ("Run the git status command before editing.", "git status")
    ])
    nonisolated func commandContextProtectsOnlyTheInvocation(_ source: String, _ literal: String) async throws {
        let expected = source.replacingOccurrences(of: literal, with: "⟦0⟧")
        let result = try await TechnicalTranslation.translate(source) { input in
            #expect(input == expected)
            return input
        }
        #expect(result == source)
    }

    @Test(arguments: [
        "Use git repositories to share changes.", "Use python code to sort the list.",
        "Use go as a verb.", "The status command shows local changes.",
        "The chain of command is clear.", "The cargo ship is in port.",
        "The cargo ship needs a command.", "Use swift action to regain command.",
        "Use the current status to plan our next steps.", "The digital status command is available."
    ])
    nonisolated func ordinaryCommandContextsRemainProse(_ source: String) async throws {
        let result = try await TechnicalTranslation.translate(source) { input in
            #expect(input == source)
            return "完整译文"
        }
        #expect(result == "完整译文")
    }
}
