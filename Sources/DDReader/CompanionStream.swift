import Foundation

// MARK: - Streaming transport

/// What a streamed HTTP answer delivers: its status and type first, then its lines.
enum AIStreamEvent: Equatable, Sendable {
    case head(status: Int, eventStream: Bool)
    case line(String)
}

/// Opens a request and hands back its body line by line. Tests give fixed lines.
protocol AILineTransport: Sendable {
    func stream(_ request: URLRequest) -> AsyncThrowingStream<AIStreamEvent, any Error>
}

/// Ephemeral session, like the one AI explanations use: no disk cache, no cookies.
struct URLSessionLineTransport: AILineTransport {
    private let session: URLSession

    /// Long enough for a local model to load into memory on its first request.
    init(timeout: TimeInterval = 300) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout * 2
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        session = URLSession(configuration: configuration)
    }

    func stream(_ request: URLRequest) -> AsyncThrowingStream<AIStreamEvent, any Error> {
        let session = self.session
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let (bytes, response) = try await session.bytes(for: request)
                    let http = response as? HTTPURLResponse
                    let type = http?.value(forHTTPHeaderField: "Content-Type") ?? ""
                    continuation.yield(.head(status: http?.statusCode ?? 0,
                                             eventStream: type.lowercased().contains("text/event-stream")))
                    for try await line in bytes.lines {
                        continuation.yield(.line(line))
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// What she shows of a reply that is still being written.
enum CompanionStreamText {
    /// The part to put in the balloon now: no thinking, no half-written `<think>` tag,
    /// tidied and cut the way a finished line is.
    static func visible(_ raw: String, persona: CompanionPersona) -> String {
        CompanionPrompt.tidy(dropPartialTag(raw), persona: persona)
    }

    /// True once the balloon is full, so the rest need not be fetched.
    static func isFull(_ raw: String, persona: CompanionPersona) -> Bool {
        let text = OpenAICompatibleExplainer.clean(dropPartialTag(raw))
        return text.count > CompanionPrompt.shownLimit(text) + 10
    }

    /// `好呀<thi` → `好呀`: the start of a tag that has not finished arriving.
    static func dropPartialTag(_ raw: String) -> String {
        for tag in ["<think>", "</think>"] {
            for length in stride(from: tag.count - 1, through: 1, by: -1) where raw.hasSuffix(String(tag.prefix(length))) {
                return String(raw.dropLast(length))
            }
        }
        return raw
    }
}

// MARK: - Send preview

/// The line under the box she listens in, so the reader sees what goes out and where.
enum CompanionSendPreview {
    /// `将发送：第 12 页 · 约 3100 字 · 本机`, or `… · Claude` for a cloud service.
    /// `memories` is how many things she remembers go along.
    static func line(context: CompanionContext, history: [ChatTurn], endpoint: URL, memories: [String] = [],
                     glossary: [GlossaryTerm] = []) -> String {
        let local = AIEndpoint.isLocal(endpoint)
        let page = CompanionPrompt.clip(context.pageText, CompanionContext.pageLimit(local: local))
        let selection = CompanionPrompt.clip(context.selection, CompanionContext.selectionLimit)
        let earlier = history.suffix(CompanionPrompt.historyLimit * 2).reduce(0) { $0 + $1.text.count }
        var what: String
        if context.pageNumber > 0 {
            what = page.isEmpty ? tr("第 \(context.pageNumber) 页（这页没有文字）") : tr("第 \(context.pageNumber) 页")
        } else {
            what = tr("你的话")
        }
        if !selection.isEmpty { what = tr("\(what)和选中的文字") }
        var more = [what]
        if earlier > 0 { more.append(tr("前面的对话")) }
        if !memories.isEmpty { more.append(tr("\(memories.count) 条记忆")) }
        if !glossary.isEmpty { more.append(tr("\(glossary.count) 条术语（\(Glossary.previewList(glossary))）")) }
        what = listed(more)
        let remembered = memories.reduce(0) { $0 + $1.count }
        let termsCount = Glossary.promptCharacterCount(glossary)
        return tr("将发送：\(what) · \(amount(page.count + selection.count + earlier + remembered + termsCount)) · \(serviceName(for: endpoint))")
    }

    /// Rounded to the hundred once it passes a hundred, since it is only a sense of size.
    static func amount(_ characters: Int) -> String {
        guard characters >= 100 else { return tr("\(characters) 字") }
        return tr("约 \(Int((Double(characters) / 100).rounded()) * 100) 字")
    }

    /// `本机` for this Mac, a known service by its name, otherwise its host.
    static func serviceName(for endpoint: URL) -> String {
        if AIEndpoint.isLocal(endpoint) { return tr("本机") }
        let host = endpoint.host?.lowercased() ?? ""
        for preset in AIServiceSettings.cloudPresets + AIServiceSettings.earlierPresets {
            if let presetHost = URLComponents(string: preset.settings.baseURL)?.host?.lowercased(), presetHost == host {
                return preset.title
            }
        }
        return host.isEmpty ? tr("云端服务") : host
    }
}

// MARK: - Saving what she said

/// One thing she said, with what it was about, so it can become a note later.
struct CompanionExchange: Equatable, Sendable {
    let question: String?
    let answer: String
    let speaker: String
    /// The book it was said over, so a note never lands in another book.
    let documentFingerprint: String?
    /// Zero-based page on screen when it was asked.
    let pageIndex: Int
    /// The selection when it was asked, as the note's quote; without one the note
    /// points at the start of the page.
    let source: SelectionSnapshot?
    /// She was stopped before she finished.
    let stopped: Bool
    /// Her answer without her habits of speech, when she has any.
    var plainAnswer: String?

    /// The note's text: the question, then her answer under her name, in plain words.
    var noteThought: String {
        var lines: [String] = []
        if let question, !question.isEmpty { lines.append(tr("我问：\(question)")) }
        let said = plainAnswer ?? answer
        lines.append(stopped ? tr("\(speaker)：\(said)（没说完）") : tr("\(speaker)：\(said)"))
        return lines.joined(separator: "\n")
    }

    /// What goes on the clipboard: her words alone.
    var copyText: String { answer }
}

/// The start of a page's text: the first sentence, kept short, as a quote a note can
/// point at when nothing was selected.
enum CompanionPageAnchor {
    static let maxLength = 60

    static func openingRange(of text: String) -> NSRange? {
        let ns = text as NSString
        let leading = ns.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.inverted)
        guard leading.location != NSNotFound else { return nil }
        let start = leading.location
        let ends = CharacterSet(charactersIn: "。！？.!?\n")
        var end = min(ns.length, start + maxLength)
        let stop = ns.rangeOfCharacter(from: ends, options: [], range: NSRange(location: start, length: end - start))
        if stop.location != NSNotFound { end = stop.location + stop.length }
        var range = NSRange(location: start, length: end - start)
        // Trailing spaces and line breaks make a poor quote.
        while range.length > 0,
              let scalar = Unicode.Scalar(ns.character(at: range.location + range.length - 1)),
              CharacterSet.whitespacesAndNewlines.contains(scalar) {
            range.length -= 1
        }
        return range.length > 0 ? range : nil
    }
}
