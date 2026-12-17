import Foundation

@MainActor
final class DictionarySession {
    private let service: any DictionaryService
    private let speaker: any Pronouncing
    private var pending: Task<Void, Never>?
    private var requestedTerm = ""
    private(set) var term = ""
    private(set) var choices: [String] = []
    private(set) var definition = ""
    private(set) var source = ""
    var voices: [String] { speaker.voices }
    var onChange: (() -> Void)?

    init(service: any DictionaryService = LocalDictionary(), speaker: any Pronouncing = Pronunciation()) {
        self.service = service
        self.speaker = speaker
    }

    func clear() {
        pending?.cancel()
        pending = nil
        requestedTerm = ""
        stop()
        term = ""
        choices = []
        definition = ""
        source = ""
        onChange?()
    }

    @discardableResult
    func search(_ text: String) -> Task<Void, Never> {
        // Mouse-up can commit the same range that already settled during the hold.
        if let pending, text == choices.first, requestedTerm == text { return pending }
        choices = PhraseCandidates.choices(text)
        return select(choices.first ?? "")
    }

    @discardableResult
    func select(_ requested: String) -> Task<Void, Never> {
        pending?.cancel()
        stop()
        requestedTerm = requested
        term = requested
        source = ""
        definition = requested.isEmpty ? "" : "正在查词…"
        onChange?()
        let task = Task { [weak self, service] in
            guard !requested.isEmpty, !Task.isCancelled else { return }
            let result = await Self.resolve(requested, using: service)
            guard !Task.isCancelled, let self else { return }
            if let base = result.base, !choices.contains(base) { choices.append(base) }
            if term != result.match { stop() }
            term = result.match
            source = result.source
            definition = result.text
            onChange?()
        }
        pending = task
        return task
    }

    // Resolve text and morphology outside the main actor. A successful original
    // still exposes its lemma as a manual choice, without another dictionary call.
    private nonisolated static func resolve(_ term: String, using service: any DictionaryService) async
        -> (match: String, base: String?, source: String, text: String) {
        guard term.utf16.count <= 256 else {
            return (term, nil, "", "选区较长，请从菜单选择单词或缩小选区。")
        }
        let cleaned = PhraseCandidates.cleaned(term)
        let base = PhraseCandidates.normalized(cleaned)
        var candidates = [term]
        if !cleaned.isEmpty && cleaned != term { candidates.append(cleaned) }
        if let base, !candidates.contains(base) { candidates.append(base) }

        var sawMismatchedEntry = false
        for candidate in candidates {
            guard !Task.isCancelled else { break }
            switch await service.lookup(candidate) {
            case let .found(text, source):
                if let definition = await service.definition(for: candidate, in: text, parent: false) {
                    return (candidate, base, source, definition)
                }
                sawMismatchedEntry = true
            case .missing:
                // Some dictionaries only list the base phrase under its verb.
                guard sawMismatchedEntry, candidate == base else { continue }
            case .unavailable:
                return (term, base, "", "未检测到可用英语词典。请在系统「词典」设置中启用英语或英汉词典。")
            }
            guard let head = candidate.split(separator: " ").first, !Task.isCancelled,
                  case let .found(parent, origin) = await service.lookup(String(head)),
                  let definition = await service.definition(for: candidate, in: parent, parent: true) else { continue }
            return (candidate, base, origin, definition)
        }
        let message = term.contains(" ") ? "未找到可靠的短语释义。可从菜单切换到单词，或复制查询词。"
            : "未找到释义。可复制查询词，或在系统「词典」设置中启用其他词典。"
        return (term, base, "", message)
    }

    func play(_ language: String) {
        guard !term.isEmpty, voices.contains(language) else { return }
        speaker.speak(term, language: language)
    }

    func stop() { speaker.stop() }
}
