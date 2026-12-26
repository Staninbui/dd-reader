import Foundation
import Testing
@testable import DDReader

/// Plays back fixed answers, one per request, and records what was sent.
private final class ScriptedLines: AILineTransport, @unchecked Sendable {
    struct Answer {
        let status: Int
        let eventStream: Bool
        let lines: [String]
    }

    private let lock = NSLock()
    private var answers: [Answer]
    private var sent: [URLRequest] = []

    init(_ answers: [Answer]) { self.answers = answers }

    var requests: [URLRequest] { lock.withLock { sent } }

    func stream(_ request: URLRequest) -> AsyncThrowingStream<AIStreamEvent, any Error> {
        let answer: Answer = lock.withLock {
            sent.append(request)
            return answers.isEmpty ? Answer(status: 500, eventStream: false, lines: ["{}"]) : answers.removeFirst()
        }
        return AsyncThrowingStream { continuation in
            continuation.yield(.head(status: answer.status, eventStream: answer.eventStream))
            for line in answer.lines { continuation.yield(.line(line)) }
            continuation.finish()
        }
    }
}

private func delta(_ content: String) -> String {
    let object: [String: Any] = ["choices": [["index": 0, "delta": ["content": content], "finish_reason": NSNull()]]]
    let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
    return "data: " + String(decoding: data, as: UTF8.self)
}

private func finished(_ reason: String) -> String {
    "data: {\"choices\":[{\"index\":0,\"delta\":{},\"finish_reason\":\"\(reason)\"}]}"
}

private func events(_ pieces: [String], finish: String = "stop") -> ScriptedLines.Answer {
    ScriptedLines.Answer(status: 200, eventStream: true,
                         lines: pieces.map(delta) + [finished(finish), "data: [DONE]"])
}

private func body(_ request: URLRequest) -> [String: Any] {
    guard let data = request.httpBody,
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
    return object
}

private func collect(_ stream: AsyncThrowingStream<String, any Error>) async throws -> [String] {
    var out: [String] = []
    for try await text in stream { out.append(text) }
    return out
}

struct CompanionStreamTests {
    private let hiyori = CompanionPersona.forModel("Hiyori")
    private let cloud = URL(string: "https://api.deepseek.com/chat/completions")!
    private let local = URL(string: "http://127.0.0.1:11434/v1/chat/completions")!

    // MARK: Reading the event stream

    @Test func onlyLinesWithWordsAddToTheReply() throws {
        var reader = AIReplyReader(.chat)
        #expect(try reader.take(delta("你好")))
        for line in [finished("stop"), "data: [DONE]", ": keep-alive", "", "event: message"] {
            #expect(try !reader.take(line))
        }
        #expect(reader.text == "你好")
    }

    @Test func thinkingInItsOwnFieldIsNotShown() throws {
        let line = "data: {\"choices\":[{\"delta\":{\"reasoning_content\":\"先想想\"}}]}"
        var reader = AIReplyReader(.chat)
        #expect(try !reader.take(line))
    }

    @Test func anErrorInTheStreamOrBrokenJSONIsAnError() {
        for (line, problem) in [("data: {\"error\":{\"message\":\"no\"}}", AIError.interrupted), ("data: {not json", .malformed),
                                ("data: {\"error\":{\"message\":\"error parsing tool call: raw='{'\"}}", .brokenCall)] {
            #expect(throws: problem) {
                var reader = AIReplyReader(.chat)
                _ = try reader.take(line)
            }
        }
    }

    // MARK: What the balloon shows while she writes

    @Test func thinkingStaysHiddenUntilItCloses() {
        #expect(CompanionStreamText.visible("<think>嗯，这页讲", persona: hiyori) == "")
        #expect(CompanionStreamText.visible("<think>嗯</think>好呀", persona: hiyori) == "好呀")
    }

    @Test func aHalfArrivedTagIsNotShown() {
        #expect(CompanionStreamText.dropPartialTag("好呀<thi") == "好呀")
        #expect(CompanionStreamText.dropPartialTag("好呀</thin") == "好呀")
        #expect(CompanionStreamText.dropPartialTag("a < b") == "a < b")
        #expect(CompanionStreamText.visible("日和：诶嘿<", persona: hiyori) == "诶嘿")
    }

    @Test func aFullBalloonStopsTheFetch() {
        let long = String(repeating: "字", count: CompanionPrompt.replyLimit * 2 + 20)
        #expect(CompanionStreamText.isFull(long, persona: hiyori))
        #expect(!CompanionStreamText.isFull("短短一句", persona: hiyori))
        #expect(!CompanionStreamText.isFull("<think>" + long, persona: hiyori))
    }

    // MARK: Client

    @Test func theReplyArrivesPieceByPiece() async throws {
        let lines = ScriptedLines([events(["好", "呀", "！"])])
        let client = CompanionChatClient(lines: lines)
        let seen = try await collect(client.stream([("user", "hi")], endpoint: cloud, model: "m", key: "sk"))
        #expect(seen == ["好", "好呀", "好呀！"])
        let sent = lines.requests
        #expect(sent.count == 1)
        #expect(body(sent[0])["stream"] as? Bool == true)
        #expect(sent[0].value(forHTTPHeaderField: "Accept") == "text/event-stream")
        #expect(sent[0].value(forHTTPHeaderField: "Authorization") == "Bearer sk")
    }

    @Test func aServiceThatIgnoresStreamingStillAnswers() async throws {
        let json = "{\"choices\":[{\"message\":{\"role\":\"assistant\",\"content\":\"一次说完\"}}]}"
        let lines = ScriptedLines([.init(status: 200, eventStream: false, lines: [json])])
        let client = CompanionChatClient(lines: lines)
        let seen = try await collect(client.stream([("user", "hi")], endpoint: local, model: "qwen", key: nil))
        #expect(seen == ["一次说完"])
        #expect(lines.requests[0].value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func badRequestRetriesWithoutExtraFieldsAndStillStreams() async throws {
        let lines = ScriptedLines([.init(status: 400, eventStream: false, lines: ["{}"]), events(["好"])])
        let client = CompanionChatClient(lines: lines)
        let seen = try await collect(client.stream([("user", "hi")], endpoint: cloud, model: "m", key: "k"))
        #expect(seen == ["好"])
        let sent = lines.requests
        #expect(sent.count == 2)
        #expect(body(sent[1])["max_tokens"] == nil)
        #expect(body(sent[1])["stream"] as? Bool == true)
    }

    @Test func aRefusedKeyIsSaidPlainly() async throws {
        let lines = ScriptedLines([.init(status: 401, eventStream: false, lines: ["{\"error\":\"bad key\"}"])])
        let client = CompanionChatClient(lines: lines)
        await #expect(throws: AIError.unauthorized) {
            _ = try await collect(client.stream([("user", "hi")], endpoint: cloud, model: "m", key: "k"))
        }
    }

    @Test func onlyThinkingIsEmptyOrOutOfRoom() async throws {
        let client = CompanionChatClient(lines: ScriptedLines([events(["<think>嗯", "</think>"])]))
        await #expect(throws: AIError.emptyReply) {
            _ = try await collect(client.stream([("user", "hi")], endpoint: cloud, model: "m", key: "k"))
        }
        let cut = CompanionChatClient(lines: ScriptedLines([events(["<think>想了很久"], finish: "length")]))
        await #expect(throws: AIError.outOfTokens) {
            _ = try await collect(cut.stream([("user", "hi")], endpoint: local, model: "m", key: nil))
        }
    }

    // MARK: Send preview

    @Test func thePreviewSaysWhatGoesAndWhere() {
        let page = String(repeating: "字", count: 3120)
        let context = CompanionContext(pageNumber: 12, pageCount: 300, pageText: page, selection: "")
        #expect(CompanionSendPreview.line(context: context, history: [], endpoint: local)
            == "将发送：第 12 页 · 约 3100 字 · 本机")
        // A cloud service gets at most 3000 characters of the page.
        #expect(CompanionSendPreview.line(context: context, history: [], endpoint: cloud)
            == "将发送：第 12 页 · 约 3000 字 · DeepSeek")
    }

    @Test func thePreviewNamesTheSelectionAndEarlierTalk() {
        let context = CompanionContext(pageNumber: 3, pageCount: 9, pageText: "短短一页", selection: "选中")
        let history = [ChatTurn(role: .user, text: "前面问的"), ChatTurn(role: .assistant, text: "前面答的")]
        let line = CompanionSendPreview.line(context: context, history: history, endpoint: local)
        #expect(line == "将发送：第 3 页和选中的文字、前面的对话 · 14 字 · 本机")
    }

    @Test func aScannedPageOrNoBookIsSaidToo() {
        let scanned = CompanionContext(pageNumber: 4, pageCount: 9, pageText: "", selection: "")
        #expect(CompanionSendPreview.line(context: scanned, history: [], endpoint: local).contains("第 4 页（这页没有文字）"))
        let none = CompanionContext(pageNumber: 0, pageCount: 0, pageText: "", selection: "")
        #expect(CompanionSendPreview.line(context: none, history: [], endpoint: local) == "将发送：你的话 · 0 字 · 本机")
    }

    @Test func servicesGoByTheirOwnName() {
        #expect(CompanionSendPreview.serviceName(for: URL(string: "https://api.openai.com/v1/responses")!) == "ChatGPT")
        #expect(CompanionSendPreview.serviceName(for: URL(string: "https://api.anthropic.com/v1/messages")!) == "Claude")
        #expect(CompanionSendPreview.serviceName(for: URL(string: "https://llm.example.org/v1/chat/completions")!) == "llm.example.org")
        #expect(CompanionSendPreview.amount(86) == "86 字")
        #expect(CompanionSendPreview.amount(3149) == "约 3100 字")
        #expect(CompanionSendPreview.amount(3150) == "约 3200 字")
    }

    // MARK: Notes

    @Test func aNoteKeepsTheQuestionAndHerName() {
        let asked = CompanionExchange(question: "这段在讲什么？", answer: "在讲注意力哦", speaker: "日和",
                                      documentFingerprint: "f", pageIndex: 11, source: nil, stopped: false)
        #expect(asked.noteThought == "我问：这段在讲什么？\n日和：在讲注意力哦")
        #expect(asked.copyText == "在讲注意力哦")
        let herOwn = CompanionExchange(question: nil, answer: "这页停了好久呢", speaker: "春",
                                       documentFingerprint: "f", pageIndex: 0, source: nil, stopped: true)
        #expect(herOwn.noteThought == "春：这页停了好久呢（没说完）")
    }

    @Test func aPageWithoutSelectionIsQuotedFromItsFirstSentence() {
        let text = "  \n第一章 引言。后面还有很多字。"
        let range = CompanionPageAnchor.openingRange(of: text)
        #expect(range.map { (text as NSString).substring(with: $0) } == "第一章 引言。")
        let long = String(repeating: "长", count: 200)
        #expect(CompanionPageAnchor.openingRange(of: long)?.length == CompanionPageAnchor.maxLength)
        #expect(CompanionPageAnchor.openingRange(of: "   \n ") == nil)
    }

    // MARK: Balloon

    @Test func aLineWithVoiceStaysUpUntilTheVoiceEnds() {
        #expect(CompanionBubble.holdTime(for: "短", voice: 0) == CompanionBubble.readingTime(for: "短"))
        #expect(CompanionBubble.holdTime(for: "短", voice: 20) == 21)
    }
}
