import Foundation

/// How a service speaks. Most take OpenAI's older chat/completions, Gemini and OpenRouter
/// included. OpenAI's current models take tools only through their newer Responses address,
/// and Claude has an address of its own. The last part of the endpoint says which one it is.
enum AIWire: CaseIterable, Equatable, Sendable {
    case chat, responses, messages

    var path: String {
        switch self {
        case .chat: "/chat/completions"
        case .responses: "/responses"
        case .messages: "/messages"
        }
    }

    init(_ endpoint: URL) {
        let path = endpoint.path
        self = AIWire.allCases.first { path.hasSuffix($0.path) } ?? .chat
    }

    /// Hosts whose own way of speaking is known, and where their addresses begin.
    static let homes: [String: (wire: AIWire, root: String)] = [
        "api.openai.com": (.responses, "/v1"),
        "api.anthropic.com": (.messages, "/v1"),
        "generativelanguage.googleapis.com": (.chat, "/v1beta/openai")
    ]

    static func isGemini(_ url: URL) -> Bool { url.host?.lowercased() == "generativelanguage.googleapis.com" }
    static func isOpenRouter(_ url: URL) -> Bool { url.host?.lowercased() == "openrouter.ai" }

    /// Room for an answer when thinking counts against the same limit. It is a ceiling: only what
    /// is written is paid for.
    static let room = 16_000

    /// The key goes where the service looks for it.
    func sign(_ request: inout URLRequest, key: String?) {
        if self == .messages { request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version") }
        guard let key, !key.isEmpty else { return }
        if self == .messages {
            request.setValue(key, forHTTPHeaderField: "x-api-key")
        } else {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
    }

    // MARK: Asking

    struct Ask {
        var turns: [AssistantTurn]
        var tools: [AssistantTool] = []
        var model: String
        var stream = true
        var temperature: Double?
        /// The length limit for services where thinking is not a concern.
        var limit: Int
        /// A line or two that should come at once: ask for little thinking.
        var brief = false
        /// Only what every service takes, for one that refused the first try.
        var minimal = false
    }

    static func request(_ ask: Ask, endpoint: URL, key: String?) throws -> URLRequest {
        let wire = AIWire(endpoint)
        let body: [String: Any] = switch wire {
        case .chat: chatBody(ask, endpoint: endpoint)
        case .responses: responsesBody(ask)
        case .messages: messagesBody(ask)
        }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(ask.stream ? "text/event-stream" : "application/json", forHTTPHeaderField: "Accept")
        request.setValue("DDReader", forHTTPHeaderField: "User-Agent")
        wire.sign(&request, key: key)
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return request
    }

    private static func object(_ json: String) -> Any? {
        try? JSONSerialization.jsonObject(with: Data(json.utf8))
    }

    static func text(_ object: Any) -> String {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    private static func chatBody(_ ask: Ask, endpoint: URL) -> [String: Any] {
        var body: [String: Any] = ["model": ask.model, "stream": ask.stream]
        body["messages"] = ask.turns.map { turn -> [String: Any] in
            let content: Any
            if turn.role == .user, !turn.images.isEmpty {
                var parts: [[String: Any]] = [["type": "text", "text": turn.content]]
                parts += turn.images.map { image in
                    ["type": "image_url", "image_url": ["url": image.dataURI] as [String: Any]] as [String: Any]
                }
                content = parts
            } else {
                content = turn.content
            }
            var message: [String: Any] = ["role": turn.role.rawValue, "content": content]
            if !turn.calls.isEmpty {
                message["tool_calls"] = turn.calls.map { call -> [String: Any] in
                    var out: [String: Any] = ["id": call.id, "type": "function",
                                              "function": ["name": call.name, "arguments": call.arguments] as [String: Any]]
                    if let extra = call.extra.flatMap(object) { out["extra_content"] = extra }
                    return out
                }
            }
            if let callID = turn.callID { message["tool_call_id"] = callID }
            return message
        }
        if !ask.minimal {
            if isGemini(endpoint) {
                // Gemini thinks before it answers and is meant to run at its own temperature.
                body["max_tokens"] = room
                if ask.brief { body["reasoning_effort"] = "low" }
            } else {
                body["max_tokens"] = ask.limit
                if let temperature = ask.temperature { body["temperature"] = temperature }
            }
        }
        if !ask.tools.isEmpty {
            body["tools"] = ask.tools.map { tool -> [String: Any] in
                ["type": "function",
                 "function": ["name": tool.rawValue, "description": tool.purpose,
                              "parameters": object(tool.parameters) ?? [String: Any]()] as [String: Any]]
            }
            // DeepSeek thinks by default and then refuses a request with tools unless all earlier
            // thinking is sent back. Answers about a page do not need it.
            if endpoint.host?.lowercased() == "api.deepseek.com" { body["thinking"] = ["type": "disabled"] }
        }
        return body
    }

    /// `store` is off: nothing of the talk is kept at the service for later requests.
    private static func responsesBody(_ ask: Ask) -> [String: Any] {
        var body: [String: Any] = ["model": ask.model, "stream": ask.stream, "store": false]
        var input: [[String: Any]] = []
        var rules: [String] = []
        for turn in ask.turns {
            switch turn.role {
            case .system:
                rules.append(turn.content)
            case .user:
                if turn.images.isEmpty {
                    input.append(["role": "user", "content": turn.content])
                } else {
                    var parts: [[String: Any]] = [["type": "input_text", "text": turn.content]]
                    parts += turn.images.map { image in
                        ["type": "input_image", "image_url": image.dataURI] as [String: Any]
                    }
                    input.append(["role": "user", "content": parts])
                }
            case .assistant:
                if let native = turn.native.flatMap(object) as? [[String: Any]] {
                    // Thinking that did not come sealed cannot be handed back when nothing is stored.
                    input += native.filter { $0["type"] as? String != "reasoning" || $0["encrypted_content"] is String }
                } else {
                    if !turn.content.isEmpty { input.append(["role": "assistant", "content": turn.content]) }
                    input += turn.calls.map { call -> [String: Any] in
                        ["type": "function_call", "call_id": call.id, "name": call.name, "arguments": call.arguments]
                    }
                }
            case .tool:
                input.append(["type": "function_call_output", "call_id": turn.callID ?? "", "output": turn.content])
            }
        }
        body["input"] = input
        if !rules.isEmpty { body["instructions"] = rules.joined(separator: "\n\n") }
        if !ask.minimal {
            body["max_output_tokens"] = room
            if ask.brief { body["reasoning"] = ["effort": "low"] }
        }
        if !ask.tools.isEmpty {
            body["tools"] = ask.tools.map { tool -> [String: Any] in
                ["type": "function", "name": tool.rawValue, "description": tool.purpose, "strict": false,
                 "parameters": object(tool.parameters) ?? [String: Any]()]
            }
        }
        return body
    }

    private static func messagesBody(_ ask: Ask) -> [String: Any] {
        var body: [String: Any] = ["model": ask.model, "stream": ask.stream, "max_tokens": room]
        var rules: [String] = []
        var messages: [(role: String, content: Any)] = []
        for turn in ask.turns {
            switch turn.role {
            case .system:
                rules.append(turn.content)
            case .user:
                if turn.images.isEmpty {
                    messages.append(("user", turn.content))
                } else {
                    var blocks: [[String: Any]] = turn.images.map { image in
                        [
                            "type": "image",
                            "source": [
                                "type": "base64",
                                "media_type": image.mediaType,
                                "data": image.base64
                            ] as [String: Any]
                        ]
                    }
                    blocks.append(["type": "text", "text": turn.content])
                    messages.append(("user", blocks))
                }
            case .assistant:
                if let native = turn.native.flatMap(object) as? [[String: Any]], !native.isEmpty {
                    messages.append(("assistant", native))
                } else if turn.calls.isEmpty {
                    messages.append(("assistant", turn.content))
                } else {
                    var blocks: [[String: Any]] = turn.content.isEmpty ? [] : [["type": "text", "text": turn.content]]
                    blocks += turn.calls.map { call -> [String: Any] in
                        ["type": "tool_use", "id": call.id, "name": call.name, "input": call.values]
                    }
                    messages.append(("assistant", blocks))
                }
            case .tool:
                // All answers to one turn's calls belong in one message.
                let result: [String: Any] = ["type": "tool_result", "tool_use_id": turn.callID ?? "", "content": turn.content]
                if messages.last?.role == "user", let earlier = messages.last?.content as? [[String: Any]] {
                    messages[messages.count - 1].content = earlier + [result]
                } else {
                    messages.append(("user", [result]))
                }
            }
        }
        // A talk has to begin with the reader; an old one may have been cut just after a question.
        if messages.first?.role == "assistant" { messages.insert(("user", "（前面的对话）" /* kept: for the model */), at: 0) }
        body["messages"] = messages.map { message -> [String: Any] in ["role": message.role, "content": message.content] }
        if !rules.isEmpty { body["system"] = rules.joined(separator: "\n\n") }
        if ask.brief, !ask.minimal { body["output_config"] = ["effort": "low"] }
        if !ask.tools.isEmpty {
            body["tools"] = ask.tools.map { tool -> [String: Any] in
                ["name": tool.rawValue, "description": tool.purpose, "input_schema": object(tool.parameters) ?? [String: Any]()]
            }
        }
        return body
    }
}

// MARK: - Reading an answer

/// Puts an answer together, from the lines of a stream or from one piece of JSON.
struct AIReplyReader {
    private let wire: AIWire
    /// What was said so far, `<think>` blocks included.
    private(set) var text = ""
    private var finish: String?
    private var parts = AssistantCallParts()
    /// The answer in the service's own form, to hand back unchanged after a tool was used.
    private var items: [[String: Any]] = []
    private var blocks: [Int: [String: Any]] = [:]
    private var inputs: [Int: String] = [:]
    private var calls: [AssistantToolCall] = []

    init(_ wire: AIWire) { self.wire = wire }

    /// One line of an event stream. True when there is more text to show.
    mutating func take(_ line: String) throws -> Bool {
        let before = text.utf8.count
        if wire == .chat {
            if let chunk = try AssistantChunk.parse(line) { add(chunk) }
            return text.utf8.count != before
        }
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        // The name of an event is also inside its data.
        guard trimmed.hasPrefix("data:") else { return false }
        let payload = trimmed.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard !payload.isEmpty, payload != "[DONE]" else { return false }
        let event = try Self.object(payload)
        if wire == .responses { try takeResponses(event) } else { try takeMessages(event) }
        return text.utf8.count != before
    }

    /// The whole answer at once, from a service that was not asked to stream or did not.
    mutating func take(whole json: String) throws {
        switch wire {
        case .chat:
            guard let chunk = try AssistantChunk.whole(json) else { throw AIError.malformed }
            add(chunk)
        case .responses:
            let reply = try Self.object(json)
            guard let output = reply["output"] as? [[String: Any]] else { throw AIError.malformed }
            for item in output {
                for part in item["content"] as? [[String: Any]] ?? [] where item["type"] as? String == "message" {
                    startParagraph()
                    text += part["text"] as? String ?? part["refusal"] as? String ?? ""
                }
                close(item)
            }
            end(reply)
        case .messages:
            let reply = try Self.object(json)
            guard let content = reply["content"] as? [[String: Any]] else { throw AIError.malformed }
            for (index, block) in content.enumerated() { open(block, at: index) }
            finish = reply["stop_reason"] as? String
        }
    }

    /// The finished answer, or why there is none.
    func reply() throws -> AssistantClient.Reply {
        let cut = finish == "length" || finish == "max_tokens"
        if finish == "refusal" { throw AIError.refused }
        var calls: [AssistantToolCall]
        var native: String?
        switch wire {
        case .chat:
            calls = parts.finished
        case .responses:
            calls = self.calls
            native = AIWire.text(items)
        case .messages:
            let used = blocks.keys.sorted().compactMap { index -> [String: Any]? in
                guard var block = blocks[index] else { return nil }
                if block["type"] as? String == "text", (block["text"] as? String ?? "").isEmpty { return nil }
                if block["type"] as? String == "tool_use", let written = inputs[index], !written.isEmpty {
                    block["input"] = (try? Self.object(written)) ?? [String: Any]()
                }
                return block
            }
            calls = used.compactMap { block in
                guard block["type"] as? String == "tool_use", let id = block["id"] as? String,
                      let name = block["name"] as? String else { return nil }
                return AssistantToolCall(id: id, name: name, arguments: AIWire.text(block["input"] ?? [String: Any]()))
            }
            native = AIWire.text(used)
        }
        // A call that was cut off in the middle may say something else than was meant.
        if cut, wire != .chat { calls = [] }
        if calls.isEmpty, OpenAICompatibleExplainer.clean(text).isEmpty {
            if finish == "content_filter" { throw AIError.refused }
            throw cut ? AIError.outOfTokens : AIError.emptyReply
        }
        return AssistantClient.Reply(text: text, calls: calls, native: calls.isEmpty ? nil : native, cut: cut)
    }

    private static func object(_ json: String) throws -> [String: Any] {
        guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else {
            throw AIError.malformed
        }
        return object
    }

    private mutating func add(_ chunk: AssistantChunk) {
        text += chunk.text
        parts.add(chunk.calls)
        if let reason = chunk.finish { finish = reason }
    }

    /// A second piece of prose in one answer starts on its own line.
    private mutating func startParagraph() {
        if !text.isEmpty, !text.hasSuffix("\n") { text += "\n\n" }
    }

    private static func problem(_ error: Any?) -> AIError {
        let code = (error as? [String: Any]).flatMap { $0["code"] as? String ?? $0["type"] as? String }
        return switch code {
        case "rate_limit_exceeded", "rate_limit_error": .rateLimited
        case "insufficient_quota", "billing_error": .paymentRequired
        default: .interrupted
        }
    }

    // MARK: OpenAI

    private mutating func takeResponses(_ event: [String: Any]) throws {
        switch event["type"] as? String {
        case "response.output_item.added":
            if (event["item"] as? [String: Any])?["type"] as? String == "message" { startParagraph() }
        case "response.output_text.delta", "response.refusal.delta":
            text += event["delta"] as? String ?? ""
        case "response.output_item.done":
            if let item = event["item"] as? [String: Any] { close(item) }
        case "response.completed", "response.incomplete":
            end(event["response"] as? [String: Any] ?? [:])
        case "response.failed":
            throw Self.problem((event["response"] as? [String: Any])?["error"])
        case "error":
            throw Self.problem(event["error"] ?? event)
        default:
            break
        }
    }

    private mutating func close(_ item: [String: Any]) {
        items.append(item)
        guard item["type"] as? String == "function_call", let id = item["call_id"] as? String,
              let name = item["name"] as? String else { return }
        let arguments = item["arguments"] as? String ?? ""
        calls.append(AssistantToolCall(id: id, name: name, arguments: arguments.isEmpty ? "{}" : arguments))
    }

    private mutating func end(_ reply: [String: Any]) {
        guard reply["status"] as? String == "incomplete" else { return }
        let reason = (reply["incomplete_details"] as? [String: Any])?["reason"] as? String
        finish = reason == "content_filter" ? "content_filter" : "length"
    }

    // MARK: Claude

    private mutating func takeMessages(_ event: [String: Any]) throws {
        let index = (event["index"] as? NSNumber)?.intValue ?? 0
        switch event["type"] as? String {
        case "content_block_start":
            open(event["content_block"] as? [String: Any] ?? [:], at: index)
        case "content_block_delta":
            let delta = event["delta"] as? [String: Any] ?? [:]
            switch delta["type"] as? String {
            case "text_delta":
                extend("text", of: index, with: delta)
                text += delta["text"] as? String ?? ""
            case "input_json_delta":
                inputs[index, default: ""] += delta["partial_json"] as? String ?? ""
            case "thinking_delta":
                extend("thinking", of: index, with: delta)
            case "signature_delta":
                extend("signature", of: index, with: delta)
            default:
                break
            }
        case "message_delta":
            if let reason = (event["delta"] as? [String: Any])?["stop_reason"] as? String { finish = reason }
        case "error":
            throw Self.problem(event["error"])
        default:
            break
        }
    }

    private mutating func extend(_ field: String, of index: Int, with delta: [String: Any]) {
        guard var block = blocks[index] else { return }
        block[field] = (block[field] as? String ?? "") + (delta[field] as? String ?? "")
        blocks[index] = block
    }

    private mutating func open(_ block: [String: Any], at index: Int) {
        blocks[index] = block
        guard block["type"] as? String == "text" else { return }
        startParagraph()
        text += block["text"] as? String ?? ""
    }
}
