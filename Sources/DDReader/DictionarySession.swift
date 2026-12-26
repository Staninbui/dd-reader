import Foundation

@MainActor
final class DictionarySession {
    private let service: any DictionaryService
    private let speaker: any Pronouncing
    private let etymologyService: (any EtymologyService)?
    private let online: OnlineAccess
    private let languages: TranslationLanguages
    private let etymologyDelay: Duration
    /// The English dictionary that comes with the app. Nil leaves everything to macOS.
    private let offline: OfflineDictionary?
    private var pending: Task<Void, Never>?
    private(set) var etymologyTask: Task<Void, Never>?
    private var localOrigin: EtymologyEntry?
    private var definitionReady = false
    private var requestedTerm = ""
    private(set) var term = ""
    private(set) var choices: [String] = []
    private(set) var definition = ""
    /// The part of `definition` that says what the word means, from the dictionary that comes
    /// first. The top of the card is made from it.
    var leading: String { summary ?? definition }
    private var summary: String?
    private(set) var source = ""
    /// A whole sentence is on show. The dictionary has no entry for one and is not asked;
    /// its words can be picked from `choices`.
    private(set) var isSentence = false
    /// The sentence itself, with no word of it picked yet.
    var isIdleSentence: Bool { isSentence && term == choices.first }
    /// The dictionary is still being asked.
    private(set) var searching = false
    /// The dictionary had an entry.
    var found: Bool { !source.isEmpty }
    /// Whether the panel is showing the etymology tab. Wiktionary is only asked while it is.
    private(set) var etymologyVisible = false
    private(set) var etymologyEntries: [EtymologyEntry] = []
    private(set) var etymologyNote = ""
    private(set) var etymologyLoading = false
    /// The language of the current term, which picks its pronunciation voices.
    private(set) var language = ReadingLanguage.english.code
    /// The open book's language, for terms too short to tell on their own.
    var languageHint: (@MainActor () -> String?)?
    var voices: [String] { speaker.voices(for: language) }
    var onChange: (() -> Void)?
    /// Where looked-up words are kept for the Anki export. A lookup is kept only when it
    /// came with a context and the dictionary found it.
    var vocabulary: VocabularyStore?
    /// The book, page and sentence of the current lookup; nil for lookups not to keep.
    private(set) var context: WordContext?

    init(service: any DictionaryService = LocalDictionary.shared, speaker: any Pronouncing = Pronunciation(),
         etymology: (any EtymologyService)? = WiktionaryEtymology(), online: OnlineAccess = .shared,
         etymologyDelay: Duration = .milliseconds(350), languages: TranslationLanguages = .shared,
         offline: OfflineDictionary? = nil) {
        self.service = service
        self.languages = languages
        self.speaker = speaker
        self.etymologyService = etymology
        self.online = online
        self.etymologyDelay = etymologyDelay
        self.offline = offline
        online.addObserver { [weak self] in
            guard let self else { return }
            self.refreshEtymology()
            self.onChange?()
        }
    }

    func clear() {
        pending?.cancel()
        pending = nil
        requestedTerm = ""
        context = nil
        isSentence = false
        searching = false
        stop()
        term = ""
        choices = []
        definition = ""
        summary = nil
        source = ""
        resetEtymology()
        onChange?()
    }

    @discardableResult
    func search(_ text: String, context: WordContext? = nil) -> Task<Void, Never> {
        // Mouse-up can commit the same range that already settled during the hold.
        if let pending, text == choices.first, requestedTerm == text {
            if self.context == nil, let context { self.context = context }
            return pending
        }
        self.context = context
        let language = languages.language(of: text, hint: languageHint?())
        choices = PhraseCandidates.choices(text, language: language)
        isSentence = ReadingLanguage.isWholeSentence(text)
        // The sentence without its full stop is no word to pick.
        if isSentence, let whole = choices.first { choices = [whole] + choices.dropFirst().filter { !$0.contains(" ") } }
        return select(choices.first ?? "")
    }

    @discardableResult
    func select(_ requested: String) -> Task<Void, Never> {
        pending?.cancel()
        stop()
        requestedTerm = requested
        term = requested
        if !requested.isEmpty { language = languages.language(of: requested, hint: languageHint?()) }
        source = ""
        searching = !requested.isEmpty && !isIdleSentence
        definition = searching ? tr("正在查词…") : ""
        summary = nil
        resetEtymology()
        onChange?()
        guard searching else {
            let nothing = Task<Void, Never> {}
            pending = nothing
            return nothing
        }
        // It is a dictionary of English; the word can be in a German book.
        let offline = ReadingLanguage.named(language).code == ReadingLanguage.english.code ? self.offline : nil
        let target = languages.target
        let task = Task { [weak self, service, language] in
            guard !requested.isEmpty, !Task.isCancelled else { return }
            let system = await Self.resolve(requested, using: service, language: language, hasOffline: offline != nil)
            let result = await Self.combine(system, with: offline, term: requested, target: target)
            guard !Task.isCancelled, let self else { return }
            // Read after the reply: the context can arrive while the lookup is running.
            let context = self.context
            for base in result.bases where !choices.contains(base) { choices.append(base) }
            if term != result.match { stop() }
            term = result.match
            source = result.source
            definition = result.text
            summary = result.summary
            searching = false
            definitionReady = true
            // A phrase can be answered by its headword's entry, whose origin is the headword's.
            if !system.source.isEmpty, !system.match.contains(" "),
               let origin = LocalOrigin.extract(from: system.text) {
                localOrigin = EtymologyEntry(text: origin, source: system.source, link: nil)
            }
            if !result.source.isEmpty, let context, let vocabulary {
                vocabulary.record(term: result.match, definition: result.text, source: result.source, context: context)
                if let localOrigin { vocabulary.attachEtymology(term: result.match, entries: [localOrigin]) }
            }
            refreshEtymology()
            onChange?()
        }
        pending = task
        return task
    }

    private typealias SystemAnswer = (match: String, base: String?, source: String, text: String)

    private struct Answer: Sendable {
        var match: String
        /// Words to offer in the menu beside the one that was asked for.
        var bases: [String]
        var source: String
        var text: String
        var summary: String?
    }

    /// Puts the offline entry and the macOS one under each other. The offline one goes first, since
    /// it is short and in the reader's language, unless macOS explains the word in a language the
    /// offline one does not have.
    private nonisolated static func combine(_ system: SystemAnswer, with offline: OfflineDictionary?,
                                            term: String, target: String) async -> Answer {
        var answer = Answer(match: system.match, bases: system.base.map { [$0] } ?? [], source: system.source, text: system.text)
        guard let entry = offline?.entry(for: term), let own = OfflineAnswer(entry, target: target) else { return answer }
        // A form is kept under its word, however macOS answered: “models” and “model” are one word to learn.
        answer.match = entry.lookedUp == nil ? PhraseCandidates.cleaned(term) : entry.word
        if answer.match.isEmpty { answer.match = entry.word }
        // The menu lists the word on show, and the words it is a form of.
        for word in [answer.match] + entry.bases.map(\.word) where !answer.bases.contains(word) { answer.bases.append(word) }
        guard !system.source.isEmpty else {
            answer.source = OfflineAnswer.source
            answer.text = own.text
            answer.summary = own.short
            return answer
        }
        if !OfflineAnswer.isChinese(target), Gloss.explains(system.text, in: target) {
            answer.source = system.source + " ＋ " + OfflineAnswer.source
            answer.text = system.text + "\n\n" + OfflineAnswer.source + "\n" + own.text
            answer.summary = system.text
        } else {
            answer.source = OfflineAnswer.source + " ＋ " + system.source
            answer.text = own.text + "\n\n" + system.source + "\n" + system.text
            answer.summary = own.short
        }
        return answer
    }

    // Resolve text and morphology outside the main actor. A successful original
    // still exposes its lemma as a manual choice, without another dictionary call.
    private nonisolated static func resolve(_ term: String, using service: any DictionaryService,
                                            language: String, hasOffline: Bool) async -> SystemAnswer {
        guard term.utf16.count <= 256 else {
            return (term, nil, "", tr("选区较长，请从菜单选择单词或缩小选区。"))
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
            case .unavailable where hasOffline:
                // Nothing to ask the reader to switch on: there is a dictionary, and it may know the word.
                continue
            case .unavailable:
                let name = ReadingLanguage.named(language).name
                let advice = language == "en" ? tr("英语或英汉词典") : tr("\(name)词典")
                return (term, base, "", tr("未检测到可用\(name)词典。请在系统「词典」设置中启用\(advice)。"))
            }
            guard let head = candidate.split(separator: " ").first, !Task.isCancelled,
                  case let .found(parent, origin) = await service.lookup(String(head)),
                  let definition = await service.definition(for: candidate, in: parent, parent: true) else { continue }
            return (candidate, base, origin, definition)
        }
        let message = term.contains(" ") ? tr("未找到可靠的短语释义。可从菜单切换到单词，或复制查询词。")
            : tr("未找到释义。可复制查询词，或在系统「词典」设置中启用其他词典。")
        return (term, base, "", message)
    }

    // MARK: Etymology

    func showEtymology(_ visible: Bool) {
        guard etymologyVisible != visible else { return }
        etymologyVisible = visible
        refreshEtymology()
        onChange?()
    }

    private func resetEtymology() {
        etymologyTask?.cancel()
        etymologyTask = nil
        localOrigin = nil
        definitionReady = false
        etymologyEntries = []
        etymologyNote = ""
        etymologyLoading = false
    }

    /// Local origin first, then Wiktionary when the reader has allowed it.
    /// Never asks the network while the etymology tab is hidden.
    private func refreshEtymology() {
        etymologyTask?.cancel()
        etymologyTask = nil
        etymologyLoading = false
        let local = localOrigin.map { [$0] } ?? []
        etymologyEntries = local
        etymologyNote = ""
        guard definitionReady, !term.isEmpty else { return }
        guard let etymologyService, online.isEnabled(.wiktionaryEtymology) else {
            if local.isEmpty {
                etymologyNote = tr("本地词典没有这个词的词源。在菜单「DD Reader › 联网功能」中打开「从维基词典查词源」后，可以联网查询。")
            }
            return
        }
        guard etymologyVisible else { return }
        guard WiktionaryEtymology.isQueryable(term) else {
            if local.isEmpty { etymologyNote = tr("这个查询词不适合查词源。") }
            return
        }
        etymologyLoading = true
        let requested = term
        let delay = etymologyDelay
        etymologyTask = Task { [weak self, etymologyService] in
            // Wait for the selection to settle before sending anything.
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            let outcome: Result<EtymologyLookup, any Error>
            do {
                outcome = .success(try await etymologyService.etymology(for: requested))
            } catch {
                outcome = .failure(error)
            }
            guard !Task.isCancelled, let self, self.term == requested else { return }
            self.etymologyLoading = false
            switch outcome {
            case let .success(.found(entry)):
                self.etymologyEntries = local + [entry]
                // Only words already kept get it; a lookup without context stays unrecorded.
                self.vocabulary?.attachEtymology(term: requested, entries: [entry])
            case .success(.missing):
                if local.isEmpty { self.etymologyNote = tr("维基词典没有收录这个词的英语词源。") }
            case .failure:
                self.etymologyNote = tr("暂时连不上维基词典，稍后切回「词源」会再试一次。")
            }
            self.onChange?()
        }
    }

    func play(_ language: String) {
        guard !term.isEmpty, voices.contains(language) else { return }
        speaker.speak(term, language: language)
    }

    func stop() { speaker.stop() }
}
