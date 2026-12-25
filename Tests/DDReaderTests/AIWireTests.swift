import Foundation
import Testing
@testable import DDReader

private func object(_ request: URLRequest) -> [String: Any] {
    guard let data = request.httpBody else { return [:] }
    return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
}

private func list(_ value: Any?) -> [[String: Any]] { value as? [[String: Any]] ?? [] }

/// Reads events the way a stream brings them, blank lines and names included.
private func read(_ wire: AIWire, _ events: [String]) throws -> AIReplyReader {
    var reader = AIReplyReader(wire)
    for event in events {
        _ = try reader.take("event: something")
        _ = try reader.take("data: " + event)
        _ = try reader.take("")
    }
    return reader
}

/// The three ways services speak: what goes out and how an answer is put together.
struct AIWireTests {
    private let openAI = try! AIEndpoint.chatURL(from: "https://api.openai.com/v1")
    private let claude = try! AIEndpoint.chatURL(from: "https://api.anthropic.com/v1")
    private let gemini = try! AIEndpoint.chatURL(from: "https://generativelanguage.googleapis.com/v1beta/openai")
    private let other = try! AIEndpoint.chatURL(from: "https://llm.example.org/v1")

    // MARK: Addresses

    @Test func everyServiceIsAskedAtItsOwnAddress() throws {
        #expect(openAI.absoluteString == "https://api.openai.com/v1/responses")
        #expect(claude.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(gemini.absoluteString == "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions")
        #expect(other.absoluteString == "https://llm.example.org/v1/chat/completions")
        // Addresses saved by an earlier version, or typed without the last part.
        #expect(try AIEndpoint.chatURL(from: "https://api.openai.com/v1/chat/completions") == openAI)
        #expect(try AIEndpoint.chatURL(from: "https://api.openai.com") == openAI)
        #expect(try AIEndpoint.chatURL(from: "https://api.anthropic.com/") == claude)
        #expect(AIWire(try AIEndpoint.chatURL(from: "http://127.0.0.1:11999/v1/messages")) == .messages)
        #expect(try AIEndpoint.modelsURL(from: "https://api.openai.com/v1").absoluteString == "https://api.openai.com/v1/models")
        #expect(try AIEndpoint.modelsURL(from: "https://api.anthropic.com/v1").absoluteString
                == "https://api.anthropic.com/v1/models?limit=1000")
        #expect(AIEndpoint.keyAccount(for: openAI) == "api.openai.com", "a key saved before is still found")
    }

    @Test func theKeyGoesWhereEachServiceLooksForIt() throws {
        let turns = [AssistantTurn(role: .user, content: "hi")]
        let toClaude = try AIWire.request(.init(turns: turns, model: "m", limit: 1), endpoint: claude, key: "k")
        #expect(toClaude.value(forHTTPHeaderField: "x-api-key") == "k")
        #expect(toClaude.value(forHTTPHeaderField: "anthropic-version") != nil)
        #expect(toClaude.value(forHTTPHeaderField: "Authorization") == nil)
        for endpoint in [openAI, gemini, other] {
            let request = try AIWire.request(.init(turns: turns, model: "m", limit: 1), endpoint: endpoint, key: "k")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer k")
            #expect(request.value(forHTTPHeaderField: "x-api-key") == nil)
        }
    }

    // MARK: Claude

    @Test func claudeGetsItsOwnShape() throws {
        let turns = [AssistantTurn(role: .system, content: "rules"), AssistantTurn(role: .assistant, content: "earlier"),
                     AssistantTurn(role: .user, content: "question")]
        let body = object(try AIWire.request(.init(turns: turns, tools: [.searchBook], model: "m", temperature: 0.3, limit: 5),
                                             endpoint: claude, key: "k"))
        #expect(body["system"] as? String == "rules")
        #expect(list(body["messages"]).map { $0["role"] as? String } == ["user", "assistant", "user"], "it has to start with the reader")
        #expect(body["temperature"] == nil)
        #expect((body["max_tokens"] as? Int ?? 0) > 4096, "thinking counts against the limit")
        let tool = try #require(list(body["tools"]).first)
        #expect(tool["name"] as? String == "search_book")
        #expect((tool["input_schema"] as? [String: Any])?["type"] as? String == "object")
    }

    @Test func claudesThoughtGoesBackUnchangedWithTheResults() throws {
        let reader = try read(.messages, [
            #"{"type":"message_start","message":{"content":[]}}"#,
            #"{"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":"","signature":""}}"#,
            #"{"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"seal"}}"#,
            #"{"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}}"#,
            #"{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"我找"}}"#,
            #"{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"一下"}}"#,
            #"{"type":"content_block_start","index":2,"content_block":{"type":"tool_use","id":"t1","name":"search_book","input":{}}}"#,
            #"{"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"{\"query\":"}}"#,
            #"{"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"\"garden\"}"}}"#,
            #"{"type":"content_block_start","index":3,"content_block":{"type":"tool_use","id":"t2","name":"search_notes","input":{}}}"#,
            #"{"type":"message_delta","delta":{"stop_reason":"tool_use"}}"#, #"{"type":"message_stop"}"#
        ])
        let reply = try reader.reply()
        #expect(reply.text == "我找一下")
        #expect(reply.calls.map(\.id) == ["t1", "t2"])
        #expect(reply.calls[0].values["query"] as? String == "garden")

        let turns = [AssistantTurn(role: .user, content: "q"),
                     AssistantTurn(role: .assistant, content: reply.text, calls: reply.calls, native: reply.native),
                     AssistantTurn(role: .tool, content: "found", callID: "t1"), AssistantTurn(role: .tool, content: "none", callID: "t2")]
        let messages = list(object(try AIWire.request(.init(turns: turns, model: "m", limit: 1), endpoint: claude, key: "k"))["messages"])
        #expect(messages.count == 3, "both results are in one message")
        let said = list(messages[1]["content"])
        #expect(said.map { $0["type"] as? String } == ["thinking", "text", "tool_use", "tool_use"])
        #expect(said[0]["signature"] as? String == "seal")
        #expect((said[2]["input"] as? [String: Any])?["query"] as? String == "garden")
        #expect(list(messages[2]["content"]).map { $0["tool_use_id"] as? String } == ["t1", "t2"])
    }

    @Test func aCallThatWasCutOffIsNotCarriedOut() throws {
        let reader = try read(.messages, [
            #"{"type":"content_block_start","index":0,"content_block":{"type":"tool_use","id":"t","name":"delete_notes","input":{}}}"#,
            #"{"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"{\"notes\":[\"a\""}}"#,
            #"{"type":"message_delta","delta":{"stop_reason":"max_tokens"}}"#
        ])
        #expect(throws: AIError.outOfTokens) { try reader.reply() }
    }

    @Test func aRefusalAndABrokenStreamAreSaidPlainly() throws {
        let refused = try read(.messages, [#"{"type":"message_delta","delta":{"stop_reason":"refusal"}}"#])
        #expect(throws: AIError.refused) { try refused.reply() }
        #expect(throws: AIError.interrupted) {
            try read(.messages, [#"{"type":"error","error":{"type":"overloaded_error","message":"secret words"}}"#])
        }
        #expect(throws: AIError.rateLimited) {
            try read(.responses, [#"{"type":"response.failed","response":{"error":{"code":"rate_limit_exceeded"}}}"#])
        }
    }

    // MARK: OpenAI

    @Test func openAIGetsItsNewerShape() throws {
        let turns = [AssistantTurn(role: .system, content: "rules"), AssistantTurn(role: .user, content: "question")]
        let ask = AIWire.Ask(turns: turns, tools: [.highlightSelection], model: "m", temperature: 0.3, limit: 5, brief: true)
        let body = object(try AIWire.request(ask, endpoint: openAI, key: "k"))
        #expect(body["instructions"] as? String == "rules")
        #expect(list(body["input"]).count == 1)
        #expect(body["store"] as? Bool == false, "nothing is kept at the service")
        #expect(body["temperature"] == nil && body["messages"] == nil && body["max_tokens"] == nil)
        #expect((body["reasoning"] as? [String: Any])?["effort"] as? String == "low")
        let tool = try #require(list(body["tools"]).first)
        #expect(tool["name"] as? String == "highlight_selection" && tool["function"] == nil)
        // A model that takes no such setting is asked again without it.
        var bare = ask
        bare.minimal = true
        #expect(object(try AIWire.request(bare, endpoint: openAI, key: "k"))["reasoning"] == nil)
    }

    @Test func openAIsSealedThoughtGoesBackAndAnUnsealedOneDoesNot() throws {
        func events(_ thought: String) -> [String] {
            [#"{"type":"response.output_item.done","item":\#(thought)}"#,
             #"{"type":"response.function_call_arguments.delta","delta":"{\"query\""}"#,
             #"{"type":"response.output_item.done","item":{"type":"function_call","id":"f","call_id":"c1","name":"search_book","arguments":"{\"query\":\"x\"}"}}"#,
             #"{"type":"response.completed","response":{"status":"completed"}}"#]
        }
        func input(_ thought: String) throws -> [[String: Any]] {
            let reply = try read(.responses, events(thought)).reply()
            #expect(reply.calls == [AssistantToolCall(id: "c1", name: "search_book", arguments: #"{"query":"x"}"#)])
            let turns = [AssistantTurn(role: .user, content: "q"),
                         AssistantTurn(role: .assistant, content: "", calls: reply.calls, native: reply.native),
                         AssistantTurn(role: .tool, content: "found", callID: "c1")]
            return list(object(try AIWire.request(.init(turns: turns, model: "m", limit: 1), endpoint: openAI, key: "k"))["input"])
        }
        let sealed = try input(#"{"type":"reasoning","id":"r","summary":[],"encrypted_content":"seal"}"#)
        #expect(sealed.map { $0["type"] as? String } == [nil, "reasoning", "function_call", "function_call_output"])
        #expect(sealed[1]["encrypted_content"] as? String == "seal")
        #expect(sealed[3]["output"] as? String == "found")
        let open = try input(#"{"type":"reasoning","id":"r","summary":[]}"#)
        #expect(open.map { $0["type"] as? String } == [nil, "function_call", "function_call_output"])
    }

    @Test func openAIsWordsArriveAndALimitIsSaid() throws {
        let said = try read(.responses, [
            #"{"type":"response.output_item.added","item":{"type":"message"}}"#,
            #"{"type":"response.output_text.delta","delta":"你"}"#, #"{"type":"response.output_text.delta","delta":"好"}"#,
            #"{"type":"response.incomplete","response":{"status":"incomplete","incomplete_details":{"reason":"max_output_tokens"}}}"#
        ])
        #expect(said.text == "你好")
        #expect(try said.reply().cut)
        let silent = try read(.responses, [
            #"{"type":"response.incomplete","response":{"status":"incomplete","incomplete_details":{"reason":"max_output_tokens"}}}"#
        ])
        #expect(throws: AIError.outOfTokens) { try silent.reply() }
    }

    @Test func answersInOnePieceAreReadToo() throws {
        var claude = AIReplyReader(.messages)
        try claude.take(whole: #"{"stop_reason":"end_turn","content":[{"type":"thinking","thinking":"","signature":"s"},{"type":"text","text":"好"}]}"#)
        #expect(try claude.reply().text == "好")
        var openAI = AIReplyReader(.responses)
        try openAI.take(whole: #"{"status":"completed","output":[{"type":"reasoning"},{"type":"message","content":[{"type":"output_text","text":"好"}]}]}"#)
        #expect(try openAI.reply().text == "好")
        #expect(throws: AIError.malformed) {
            var broken = AIReplyReader(.messages)
            try broken.take(whole: "not json")
        }
    }

    // MARK: Gemini

    @Test func geminisSignatureStaysWithItsCall() throws {
        let first = #"{"choices":[{"index":0,"delta":{"tool_calls":[{"id":"a","type":"function","function":{"name":"search_book","arguments":"{}"},"extra_content":{"google":{"thought_signature":"sig"}}}]}}]}"#
        let second = #"{"choices":[{"index":0,"delta":{"tool_calls":[{"id":"b","type":"function","function":{"name":"search_notes","arguments":"{}"}}]}}]}"#
        let reply = try read(.chat, [first, second]).reply()
        #expect(reply.calls.map(\.id) == ["a", "b"])
        let turns = [AssistantTurn(role: .user, content: "q"), AssistantTurn(role: .assistant, content: "", calls: reply.calls)]
        let ask = AIWire.Ask(turns: turns, model: "m", temperature: 0.3, limit: 5)
        let body = object(try AIWire.request(ask, endpoint: gemini, key: "k"))
        let calls = list(list(body["messages"]).last?["tool_calls"])
        let extra = calls[0]["extra_content"] as? [String: Any]
        #expect((extra?["google"] as? [String: Any])?["thought_signature"] as? String == "sig")
        #expect(calls[1]["extra_content"] == nil)
        #expect(body["temperature"] == nil)
        #expect((body["max_tokens"] as? Int ?? 0) > 4096)
    }

    @Test func otherServicesAreAskedAsBefore() throws {
        let turns = [AssistantTurn(role: .system, content: "rules"), AssistantTurn(role: .user, content: "q")]
        let body = object(try AIWire.request(.init(turns: turns, model: "m", temperature: 0.3, limit: 77, brief: true),
                                             endpoint: other, key: "k"))
        #expect(body["max_tokens"] as? Int == 77)
        #expect(body["temperature"] as? Double == 0.3)
        #expect(body["reasoning_effort"] == nil)
        #expect(list(body["messages"]).map { $0["role"] as? String } == ["system", "user"])
    }
}
