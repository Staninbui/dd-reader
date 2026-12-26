import AppKit
import Foundation
import PDFKit
import Testing
@testable import DDReader

/// Real papers, a real textbook and a real model on this Mac. `swift test` skips all of it unless
/// DDREADER_REAL_PAPERS names the folder with the three PDFs of `Tests/RealPapers/README.md`.
/// The places and questions, with answers read off the pages by eye, are in `cases.json` beside it.
///
/// The runs measure, they do not judge: each writes a report to DDREADER_REAL_OUT (or next to the
/// PDFs) and fails only when it could not measure.
enum RealPapers {
    static let environment = ProcessInfo.processInfo.environment
    static var folder: URL? { path("DDREADER_REAL_PAPERS") }
    static var out: URL? { path("DDREADER_REAL_OUT") ?? folder }
    /// The model's name in Ollama. Only 127.0.0.1 is ever asked.
    static var model: String? { environment["DDREADER_REAL_MODEL"].flatMap { $0.isEmpty ? nil : $0 } }

    private static func path(_ name: String) -> URL? {
        environment[name].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
    }

    struct Place: Decodable {
        let id, kind, gesture, file, near, press: String
        let page: Int
        var until, expect, starts, ends: String?
        var contains, avoid: [String]?
    }

    struct Question: Decodable {
        let id, who, file, ask, answer: String
        let page: Int
        let must: [String]
        let pages: [Int]
        var select: String?
        var trap, card: Bool?
    }

    struct Cases: Decodable {
        let places: [Place]
        let questions: [Question]
    }

    static func cases() throws -> Cases {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("RealPapers/cases.json")
        return try JSONDecoder().decode(Cases.self, from: Data(contentsOf: url))
    }

    static func write(_ text: String, _ name: String) throws {
        guard let out else { return }
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: out.appendingPathComponent(name))
    }

    /// The letters and digits of a text, each with its UTF-16 place. Ligatures count as their letters.
    private static func letters(_ text: String) -> [(letter: Unicode.Scalar, start: Int, end: Int)] {
        var out: [(letter: Unicode.Scalar, start: Int, end: Int)] = []
        var place = 0
        for scalar in text.unicodeScalars {
            let next = place + (scalar.value > 0xFFFF ? 2 : 1)
            for part in String(scalar).decomposedStringWithCompatibilityMapping.lowercased().unicodeScalars
            where part.properties.isAlphabetic || part.properties.numericType != nil {
                out.append((part, place, next))
            }
            place = next
        }
        return out
    }

    /// Where `words` stand in a text or a part of it, line breaks, hyphens and punctuation aside.
    static func ranges(of words: String, in text: String, within limit: NSRange? = nil) -> [NSRange] {
        let needle = letters(words).map(\.letter)
        let hay = letters(text).filter { letter in limit.map { letter.start >= $0.location && letter.end <= NSMaxRange($0) } ?? true }
        guard !needle.isEmpty, hay.count >= needle.count else { return [] }
        var found: [NSRange] = []
        for start in 0...(hay.count - needle.count) where needle.indices.allSatisfy({ hay[start + $0].letter == needle[$0] }) {
            let from = hay[start].start
            found.append(NSRange(location: from, length: hay[start + needle.count - 1].end - from))
        }
        return found
    }

    /// Letters compared as a reader sees them: ligatures, curly quotes and kinds of dashes aside.
    static func plain(_ text: String) -> String {
        let folded = text.precomposedStringWithCompatibilityMapping
            .replacingOccurrences(of: "[\u{2018}\u{2019}]", with: "'", options: .regularExpression)
            .replacingOccurrences(of: "[\u{201C}\u{201D}]", with: "\"", options: .regularExpression)
            .replacingOccurrences(of: "[\u{2010}\u{2011}]", with: "-", options: .regularExpression)
            .replacingOccurrences(of: "[\u{2013}\u{2014}]", with: "–", options: .regularExpression)
        return folded.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// The same without the marks around it, for a phrase that ends at a comma.
    static func bare(_ text: String) -> String {
        plain(text).trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
    }

    static func cell(_ text: String) -> String {
        text.replacingOccurrences(of: "|", with: "¦").replacingOccurrences(of: "\n", with: "⏎")
    }
}

@MainActor
@Suite(.exclusive, .enabled(if: RealPapers.folder != nil))
struct RealPapersTests {
    private struct Rig {
        let reader: Reader
        let window: ReadingWindow
        let notes: NoteStore
        let directory: URL
    }

    private func rig() throws -> Rig {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("DD-real-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let notes = NoteStore(storageURL: directory.appendingPathComponent("notes.json"))
        let reader = Reader(notes: notes)
        let window = ReadingWindow(contentRect: CGRect(x: 0, y: 0, width: 1000, height: 800),
                                   styleMask: .titled, backing: .buffered, defer: false)
        window.reader = reader
        window.contentView?.addSubview(reader.view)
        reader.view.frame = CGRect(x: 0, y: 0, width: 1000, height: 800)
        return Rig(reader: reader, window: window, notes: notes, directory: directory)
    }

    private func open(_ file: String, in rig: Rig) async throws {
        let url = try #require(RealPapers.folder).appendingPathComponent(file)
        guard rig.reader.currentURL?.lastPathComponent != file else { return }
        try rig.reader.open(url)
        rig.reader.view.scaleFactor = 1.3
        try await stabilizePDFLayout(of: rig.reader.view)
    }

    // MARK: Selecting

    /// A double-click, and with `end` the drag that follows it, through the window's own events.
    private func press(_ start: CGPoint, to end: CGPoint?, on page: PDFPage, in rig: Rig) throws {
        let view = rig.reader.view
        func send(_ type: NSEvent.EventType, _ point: CGPoint) throws {
            let location = view.convert(view.convert(point, from: page), to: nil)
            let event = try #require(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                timestamp: 0, windowNumber: rig.window.windowNumber, context: nil, eventNumber: 1,
                clickCount: 2, pressure: 1))
            rig.window.sendEvent(event)
        }
        try send(.leftMouseDown, start)
        if let end {
            for step in 1...6 {
                let part = CGFloat(step) / 6
                try send(.leftMouseDragged, CGPoint(x: start.x + (end.x - start.x) * part, y: start.y + (end.y - start.y) * part))
            }
        }
        try send(.leftMouseUp, end ?? start)
    }

    private struct Outcome {
        var query = ""
        var warning = ""
        var needsReview = false
        var bounds: [CGRect] = []
        var problem = ""
    }

    private struct Judged {
        let ok: Bool
        let why: String
        var shown: String { ok ? "对" : "**\(why)**" }
    }

    private func row(_ cells: [String]) -> String {
        "| " + cells.map(RealPapers.cell).joined(separator: " | ") + " |\n"
    }

    private func judge(_ place: RealPapers.Place, _ outcome: Outcome, native: Bool = false) -> Judged {
        if !outcome.problem.isEmpty { return Judged(ok: false, why: outcome.problem) }
        let got = RealPapers.plain(outcome.query)
        if let expect = place.expect {
            let same = place.gesture == "sentence" && !native ? got == RealPapers.plain(expect)
                : RealPapers.bare(outcome.query) == RealPapers.bare(expect)
            if same, place.gesture == "word", outcome.needsReview { return Judged(ok: false, why: "词对，但要读者核对断词") }
            return Judged(ok: same, why: same ? "" : outcome.needsReview ? "断词不确定" : "范围不对")
        }
        if let starts = place.starts, !got.hasPrefix(RealPapers.plain(starts)) { return Judged(ok: false, why: "开头不对") }
        if let ends = place.ends, !RealPapers.bare(got).hasSuffix(RealPapers.bare(ends)) { return Judged(ok: false, why: "结尾不对") }
        for part in place.contains ?? [] where !got.contains(RealPapers.plain(part)) { return Judged(ok: false, why: "缺一段") }
        for part in place.avoid ?? [] where got.contains(RealPapers.plain(part)) { return Judged(ok: false, why: "多选了「\(part)」") }
        return Judged(ok: true, why: "")
    }

    /// The lines around a point as the column code sees them, to see why a paragraph was cut short.
    private func neighbours(of point: CGPoint, on page: PDFPage) -> String {
        let lines = ColumnSelection.readLines(page, splitCJK: true)
        guard let origin = lines.first(where: { $0.box.contains(point) }) else { return "（按下的地方不在任何一行里）" }
        let text = (page.string ?? "") as NSString
        let near = lines.filter { line in
            min(line.box.maxX, origin.box.maxX) - max(line.box.minX, origin.box.minX) > 0 &&
                abs(line.box.midY - origin.box.midY) < origin.box.height * 9
        }
        func number(_ value: CGFloat) -> String { String(format: "%.1f", Double(value)) }
        return near.map { line -> String in
            let heights = line.words.map(\.box.height).sorted()
            let words = line.words.map { text.substring(with: $0.range) }.joined(separator: " ")
            var out = line.box == origin.box ? "▶" : " "
            out += " x \(number(line.box.minX))–\(number(line.box.maxX)) y \(number(line.box.midY)) 高 \(number(line.box.height))"
            out += " 词高中位 \(number(heights[heights.count / 2]))" + (line.isCaption ? " [图注]" : "")
            return out + "  " + String(words.prefix(90))
        }.joined(separator: "\n")
    }

    private func run(_ place: RealPapers.Place, native: Bool, in rig: Rig) async throws -> (Outcome, String) {
        try await open(place.file, in: rig)
        let reader = rig.reader
        let page = try #require(reader.view.document?.page(at: place.page - 1))
        let text = page.string ?? ""
        let whole = text as NSString
        var outcome = Outcome()
        let spots = RealPapers.ranges(of: place.near, in: text)
        guard let spot = spots.first else {
            outcome.problem = "没找到标注的位置，标注要核对"
            return (outcome, String(text.prefix(300)))
        }
        if spots.count > 1 { outcome.warning = "（标注的位置出现 \(spots.count) 次，用第 1 处）" }
        guard let first = RealPapers.ranges(of: place.press, in: text, within: spot).first else {
            outcome.problem = "没找到要按的字，标注要核对"
            return (outcome, whole.substring(with: spot))
        }
        let last = place.until.flatMap { RealPapers.ranges(of: $0, in: text, within: spot).last }
        if place.until != nil, last == nil {
            outcome.problem = "没找到终点的字，标注要核对"
            return (outcome, whole.substring(with: spot))
        }
        func middle(_ range: NSRange) -> CGPoint {
            let box = WordPreview.bounds(of: NSRange(location: range.location + range.length / 2, length: 1), on: page)
            return CGPoint(x: box.midX, y: box.midY)
        }
        let start = middle(first)
        reader.clearQuery()
        reader.view.clearSelection()
        reader.view.go(to: CGRect(x: 0, y: start.y - 150, width: 300, height: 300), on: page)
        reader.view.layoutSubtreeIfNeeded()
        var message = ""
        reader.onPreview = { _, words in message = words }
        defer { reader.onPreview = nil }

        if native {
            // What PDFKit's own drag picks from the first letter to the last.
            guard let wanted = place.expect ?? place.starts, let end = place.expect ?? place.ends,
                  let from = RealPapers.ranges(of: String(wanted.prefix(60)), in: text).first,
                  let to = RealPapers.ranges(of: String(end.suffix(60)), in: text).first(where: { $0.location >= from.location }) else {
                outcome.problem = "没找到首尾"
                return (outcome, "")
            }
            let head = WordPreview.bounds(of: NSRange(location: from.location, length: 1), on: page)
            let tail = WordPreview.bounds(of: NSRange(location: NSMaxRange(to) - 1, length: 1), on: page)
            reader.view.currentSelection = page.selection(from: CGPoint(x: head.minX + 0.5, y: head.midY),
                                                          to: CGPoint(x: tail.maxX - 0.3, y: tail.midY))
            _ = reader.lookUpNativeSelection()
        } else {
            try press(start, to: place.gesture == "slide" ? last.map(middle) : nil, on: page, in: rig)
            if place.gesture == "sentence" {
                if reader.previewResult == nil { outcome.problem = "双击没有取到词：\(message)" }
                rig.window.toggleSentence()
            }
        }
        if let result = reader.previewResult {
            outcome.query = ReadingLanguage.isSentenceLike(result.flowing) ? result.flowing : result.query
            outcome.needsReview = result.needsReview
            outcome.bounds = result.lines.map(\.bounds)
        } else if outcome.problem.isEmpty {
            outcome.problem = "没有结果：\(message)"
        }
        outcome.warning += message
        return (outcome, neighbours(of: start, on: page))
    }

    @Test func thirtyPlaces() async throws {
        let places = try RealPapers.cases().places
        let rig = try rig()
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        try await WordPreview.$dictionary.withValue(OfflineDictionary.shared) {
            var table = "| 编号 | 类型 | 手势 | 结果 | 提示 | 选到的 | 应为 |\n|---|---|---|---|---|---|---|\n"
            var details = ""
            var good = 0, silent = 0
            for place in places {
                let (outcome, around) = try await run(place, native: false, in: rig)
                let verdict = judge(place, outcome)
                if verdict.ok { good += 1 } else if outcome.warning.isEmpty, outcome.problem.isEmpty, !outcome.needsReview { silent += 1 }
                let wanted = place.expect ?? [place.starts, place.ends].compactMap { $0 }.joined(separator: " … ")
                table += row([place.id, place.kind, place.gesture, verdict.shown, outcome.warning, outcome.query, wanted])
                if !verdict.ok {
                    details += "\n### \(place.id) \(place.file) 第 \(place.page) 页：\(verdict.why)\n\n```\n\(around)\n```\n"
                }
            }
            let long = places.filter { $0.gesture != "word" && ($0.expect != nil || $0.ends != nil) }
            var drags = "| 编号 | 结果 | 提示 | 选到的 |\n|---|---|---|---|\n"
            var goodDrags = 0
            for place in long {
                let (outcome, _) = try await run(place, native: true, in: rig)
                let verdict = judge(place, outcome, native: true)
                if verdict.ok { goodDrags += 1 }
                drags += row([place.id, verdict.shown, outcome.warning, verdict.ok ? "" : outcome.query])
            }
            let dictionary = WordPreview.dictionary == nil ? "没有离线词典" : "有离线词典"
            let report = [
                "# 30 处选词",
                "双击、按住滑选、双击再整句：\(good)/\(places.count) 处不用重选；选错又没有任何提示的 \(silent) 处。\(dictionary)。",
                table,
                "## 普通拖选（同一段文字，首字拖到末字）：\(goodDrags)/\(long.count)",
                drags,
                "## 没选对的地方附近的行",
                details
            ].joined(separator: "\n\n")
            try RealPapers.write(report, "places.md")
            print(report)
        }
    }

    // MARK: The model

    private func seconds(_ body: () async throws -> Void) async rethrows -> Double {
        let clock = ContinuousClock()
        let start = clock.now
        try await body()
        let time = start.duration(to: clock.now).components
        return Double(time.seconds) + Double(time.attoseconds) / 1e18
    }

    private func missing(_ question: RealPapers.Question, in answer: String) -> [String] {
        question.must.filter { answer.range(of: $0, options: .regularExpression) == nil }
    }

    @Test(.enabled(if: RealPapers.model != nil)) func realAnswers() async throws {
        let model = try #require(RealPapers.model)
        let endpoint = try AIEndpoint.chatURL(from: AssistantModels.ollama.baseURL)
        try #require(AIEndpoint.isLocal(endpoint), "only this Mac's own model")
        let questions = try RealPapers.cases().questions
        let rig = try rig()
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        let reader = rig.reader
        func store(_ name: String) -> URL { rig.directory.appendingPathComponent(name) }
        let vocabulary = VocabularyStore(storageURL: store("vocabulary.json"))
        let bridge = AssistantBridge(
            reader: reader, notes: rig.notes, history: ReadingHistory(storageURL: store("history.json")), vocabulary: vocabulary,
            obsidian: ObsidianExportController(window: rig.window, reader: reader, notes: rig.notes),
            anki: AnkiExportController(window: rig.window, reader: reader, vocabulary: vocabulary),
            annotatedPDF: AnnotatedPDFExportController(window: rig.window, reader: reader))
        let settings = AISettingsStore(storageURL: store("ai.json"))
        settings.save(AIServiceSettings(baseURL: AssistantModels.ollama.baseURL, model: model))
        let session = AssistantSession(store: AssistantChatStore(directory: store("talks")), settings: settings,
                                       ownModel: AISettingsStore(storageURL: store("own.json")),
                                       online: OnlineAccess(storageURL: store("online.json")),
                                       memory: UserMemoryStore(storageURL: store("memory.json")))
        session.host = bridge
        // The session holds its host weakly.
        defer { withExtendedLifetime(bridge) {} }

        var report = "# 真模型回答（\(model)，只连本机）\n\n「自动核对」只看关键词和页码，对错要再读一遍原话。\n"
        var hits = 0, cited = 0, wanted = 0
        for question in questions {
            try await open(question.file, in: rig)
            reader.clearQuery()
            reader.view.clearSelection()
            reader.jump("\(question.page)")
            try await waitUntil(timeout: .seconds(5)) { reader.pageNumber == question.page }
            let page = try #require(reader.view.document?.page(at: question.page - 1))
            let text = page.string ?? ""
            var answer = "", extra: [String] = []
            var chosen: NSRange?
            if let select = question.select {
                chosen = RealPapers.ranges(of: select, in: text).first
                if chosen == nil { extra.append("没找到要选的文字，标注要核对") }
            }
            let time = await seconds {
                switch question.who {
                case "assistant":
                    session.bookChanged()
                    session.startNew()
                    guard session.send(question.ask) else {
                        extra.append("没有发出去：\(session.availability)")
                        return
                    }
                    try? await waitUntil(timeout: .seconds(900)) { !session.busy }
                    session.stop()
                    guard let reply = session.messages.last else { return }
                    answer = reply.text
                    if !reply.steps.isEmpty { extra.append("查了什么：" + reply.steps.joined(separator: "；")) }
                    if let problem = reply.problem { extra.append("报错：\(problem)") }
                    if reply.stopped { extra.append("15 分钟没答完，停掉了") }
                    if !reply.unverified.isEmpty { extra.append("界面会提示引文对不上：" + reply.unverified.joined(separator: " / ")) }
                    if session.toolsUnavailable { extra.append("模型不收工具，退回了没有工具的问法") }
                    for case let .notes(drafts) in reply.actions.map(\.content) {
                        extra += drafts.map { "卡片：第 \($0.page) 页，引文\($0.quoteFound ? "在" : "不在")原文里「\($0.quote)」→ \($0.text)" }
                    }
                case "companion":
                    let context = CompanionContext(pageNumber: question.page, pageCount: reader.view.document?.pageCount ?? 0, pageText: text,
                                                   selection: chosen.map { (text as NSString).substring(with: $0) } ?? "")
                    let persona = CompanionPersona.forModel("cat")
                    let messages = CompanionPrompt.messages(persona: persona, context: context, history: [], userLine: question.ask,
                                                            nudge: nil, local: true)
                    do {
                        var raw = ""
                        for try await part in CompanionChatClient().stream(messages, endpoint: endpoint, model: model, key: nil) { raw = part }
                        answer = CompanionStreamText.visible(raw, persona: persona)
                    } catch { extra.append("报错：\((error as? AIError)?.message ?? "\(error)")") }
                default:
                    guard let chosen, let request = ExplainRequest.make(
                        selection: (text as NSString).substring(with: chosen), beforeIn: text, at: chosen.location,
                        afterIn: text, at: NSMaxRange(chosen)) else { return }
                    do {
                        answer = try await OpenAICompatibleExplainer().explain(request, endpoint: endpoint, model: model, key: nil)
                    } catch { extra.append("报错：\((error as? AIError)?.message ?? "\(error)")") }
                }
            }
            let lacking = missing(question, in: answer)
            let pages = AssistantMarkup.pages(in: answer)
            let carded = question.card != true || extra.contains { $0.hasPrefix("卡片：") }
            let right = !answer.isEmpty && lacking.isEmpty && carded
            if right { hits += 1 }
            if question.who == "assistant", !question.pages.isEmpty, question.card != true {
                wanted += 1
                if pages.contains(where: question.pages.contains) { cited += 1 }
            }
            let absent = lacking + (carded ? [] : ["笔记卡片"])
            var lines = ["", "## \(question.id) \(question.who) · \(question.file) 第 \(question.page) 页 · \(Int(time.rounded())) 秒", ""]
            lines.append("- 问：" + question.ask + (question.select.map { "（选中：" + $0 + "）" } ?? ""))
            lines.append("- 标准答案：" + question.answer)
            lines.append("- 自动核对：" + (right ? "关键词都在" : "缺 " + absent.joined(separator: "，")))
            lines.append("- 标的页码 \(pages)，应为 \(question.pages)")
            lines += extra.map { "- " + $0 }
            lines += ["", "> " + answer.replacingOccurrences(of: "\n", with: "\n> "), ""]
            report += lines.joined(separator: "\n")
            // Written after every answer: a slow model may not finish them all.
            let tally = "\n---\n关键词都在 \(hits)/\(questions.count)，页码标对 \(cited)/\(wanted)，已问到 \(question.id)\n"
            try RealPapers.write(report + tally, "answers.md")
        }
        print(report)
    }
}
