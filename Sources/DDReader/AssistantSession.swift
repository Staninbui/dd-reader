import Foundation

/// What the assistant needs from the app. The panel works through this, so the whole
/// conversation can be tested without a window.
@MainActor
protocol AssistantHosting: AnyObject {
    /// The book on screen. Nil in the library, also when a book is still open under it.
    var book: AssistantBook? { get }
    /// What is selected on the page now.
    var selection: SelectionSnapshot? { get }
    /// The text of a page counted from one; empty for a scan whose text is not recognized yet.
    func pageText(_ page: Int) -> String
    /// The page's text was recognized on a scan, so it can be misread.
    func isRecognized(_ page: Int) -> Bool
    /// Scanned pages of this book whose text is not there, so that no search reaches them.
    var unreadScans: Int { get }
    /// Changes when a page gets text it did not have before.
    var textRevision: Int { get }
    /// Every note, sticky note and text box, this book's first, newest first.
    func noteRefs() -> [AssistantNoteRef]
    /// Recent books and how far the reader is in each.
    func progressLines() -> [String]
    /// What is in the library, the files used last first.
    func libraryBooks() -> [AssistantLibraryBook]
    /// Searches indexed body text across all books in the library.
    func searchLibraryText(_ query: String, limit: Int) async -> AssistantLibraryTextSearchResponse

    /// Opens a book, at a page and a quote on it when given. False when that cannot be done now.
    @discardableResult func openBook(_ fingerprint: String, page: Int?, quote: String?) -> Bool
    /// Opens the book of a note and goes to the note. False when that cannot be done now.
    @discardableResult func openBook(of note: AssistantNoteRef) -> Bool
    /// Shows the library page.
    func showLibrary()

    /// Turns to a page and points at `quote` when it is there.
    @discardableResult func visit(page: Int, quote: String?) -> Bool
    /// Goes to a note: to its quote, or to where a sticky note or text box stands.
    @discardableResult func visitNote(_ note: AssistantNoteRef) -> Bool
    func goBack()

    /// The place of a quote on a page, or the page's opening when it is not there.
    func locate(quote: String, page: Int) -> (source: SelectionSnapshot?, found: Bool)
    /// Saves a note, and marks its quote when `mark` is set. Returns what was made.
    func save(_ text: String, at source: SelectionSnapshot, mark: Bool) -> (note: UUID, highlight: UUID?)?
    func highlight(_ source: SelectionSnapshot, color: MarkColor) -> UUID?
    func remove(notes: [UUID], highlights: [UUID])
    func noteText(_ id: UUID) -> String?
    func setNoteText(_ id: UUID, _ text: String)
    /// Deletes notes and keeps them for `restoreNotes` under the same action.
    func deleteNotes(_ ids: [UUID], for action: UUID)
    func canRestoreNotes(for action: UUID) -> Bool
    func restoreNotes(for action: UUID)

    /// What an export would write. A failure says why there is nothing to export.
    func exportPlan(_ target: AssistantExportTarget) -> Result<AssistantExportPlan, AssistantProblem>
    /// The text an export would write, for a look before saying yes.
    func exportPreview(_ target: AssistantExportTarget) -> String
    /// Writes the file. `done` may come later, after the reader picked a folder; it never comes
    /// when they cancel.
    func export(_ target: AssistantExportTarget, for action: UUID,
                done: @escaping @MainActor @Sendable (AssistantProblem?) -> Void)
    func canUndoExport(for action: UUID) -> Bool
    /// Puts the file back. Returns why it could not, or nil.
    func undoExport(for action: UUID) -> String?
}

extension AssistantHosting {
    func isRecognized(_ page: Int) -> Bool { false }
    var unreadScans: Int { 0 }
    var textRevision: Int { 0 }
    func searchLibraryText(_ query: String, limit: Int) async -> AssistantLibraryTextSearchResponse {
        AssistantLibraryTextSearchResponse()
    }
    func visitNote(_ note: AssistantNoteRef) -> Bool { visit(page: note.page, quote: note.quote) }
}

/// Something that did not work, in words for the reader.
struct AssistantProblem: Error, Equatable, Sendable {
    let message: String
    init(_ message: String) { self.message = message }
}

/// The conversation about the open book, or about the library: what goes to the model, what it may do, and what
/// waits for the reader. Every write goes through a card or a rule checked here, whatever
/// the model says.
@MainActor
final class AssistantSession {
    enum Availability: Equatable {
        case ready
        case needsSetup
        /// A cloud service is set up without a key.
        case needsKey
        /// A cloud service is set up, but the reader has not allowed the assistant to use it.
        case needsConsent
    }

    enum Change: Equatable {
        /// Messages, cards, chips or availability changed.
        case all
        /// Only the text of the reply being written changed.
        case streaming
    }

    static let maxRounds = 6
    static let maxPagesPerRead = 4
    static let pageReadLimit = 5000
    static let maxDrafts = 12

    private let client: AssistantClient
    private let store: AssistantChatStore
    let models: AssistantModels
    private let keys: any AIKeyStore
    private let online: OnlineAccess
    let memory: UserMemoryStore
    weak var host: (any AssistantHosting)?
    var onChange: ((Change) -> Void)?
    /// Something was written that ⌘Z should take back, with the name for the Undo menu.
    var onDone: ((UUID, String) -> Void)?

    private(set) var conversations: [AssistantConversation] = []
    private var currentID: UUID?
    private var place: String?
    /// A talk picked from the list that waits for its book to open.
    private var wanted: (place: String, id: UUID)?
    /// A talk untouched for longer than this is not taken up again by itself.
    static let resumeWithin: TimeInterval = 8 * 3600

    private(set) var busy = false
    /// The reply being written, thinking left out.
    private(set) var draft = ""
    /// What it is doing right now, such as 正在搜全书….
    private(set) var activity = ""
    private(set) var pending: Task<Void, Never>?
    private var index: (fingerprint: String, revision: Int, index: AssistantIndex)?
    /// Services and models that turned a request with tools down.
    private var withoutTools: Set<String> = []

    /// What the reader lets it see.
    var usesPage = true { didSet { changed() } }
    var usesBook = true { didSet { changed() } }
    var usesNotes = true { didSet { changed() } }
    var usesSelection = true { didSet { changed() } }
    /// Titles, authors and progress of the library. On in the library; in a book the reader adds it.
    private var libraryFromLibrary = true
    private var libraryFromBook = false
    var usesLibrary: Bool {
        get { inLibrary ? libraryFromLibrary : libraryFromBook }
        set {
            if inLibrary { libraryFromLibrary = newValue } else { libraryFromBook = newValue }
            changed()
        }
    }
    /// 只读: it answers and looks things up, and has no way to write, change or export anything.
    var readOnly = false {
        didSet {
            guard readOnly != oldValue else { return }
            onReadOnly?(readOnly)
            changed()
        }
    }
    /// The app keeps the choice for the next start.
    var onReadOnly: ((Bool) -> Void)?

    init(client: AssistantClient = AssistantClient(),
         store: AssistantChatStore = AssistantChatStore(directory: AssistantChatStore.defaultDirectory()),
         settings: AISettingsStore = .shared, ownModel: AISettingsStore = AssistantModels.ownChoice,
         keys: any AIKeyStore = KeychainAIKeyStore(), online: OnlineAccess = .shared, memory: UserMemoryStore = .shared,
         catalog: AIModelCatalog = AIModelCatalog(),
         probe: AIModelCatalog = AIModelCatalog(transport: URLSessionAITransport(timeout: 2))) {
        self.client = client
        self.store = store
        models = AssistantModels(shared: settings, own: ownModel, keys: keys, online: online, catalog: catalog, probe: probe)
        self.keys = keys
        self.online = online
        self.memory = memory
        models.onChange = { [weak self] in self?.changed() }
        online.addObserver { [weak self] in self?.changed() }
        memory.addObserver { [weak self] in self?.changed() }
    }

    private func changed() { onChange?(.all) }

    // MARK: State

    var availability: Availability {
        guard let endpoint = models.endpoint, let base = models.baseURL else { return .needsSetup }
        if AIEndpoint.isLocal(endpoint) { return .ready }
        guard models.hasKey(base) else { return .needsKey }
        return online.allows(.assistant) ? .ready : .needsConsent
    }

    /// The reader has allowed DD助手 to use a cloud service.
    var cloudAllowed: Bool { online.allows(.assistant) }

    /// No book is on screen: the talk is about the library and the notes.
    var inLibrary: Bool { host?.book == nil }

    /// `qwen3 · 本机`
    var serviceLabel: String {
        guard let endpoint = models.endpoint, let model = models.model else { return "" }
        return "\(model) · \(CompanionSendPreview.serviceName(for: endpoint))"
    }

    private var serviceID: String { (models.endpoint?.absoluteString ?? "") + "|" + (models.model ?? "") }

    /// The model was found to take no tools: it answers, and the reader uses the buttons.
    var toolsUnavailable: Bool { withoutTools.contains(serviceID) }

    var current: AssistantConversation? { conversations.first { $0.id == currentID } }
    var messages: [AssistantMessage] { current?.messages ?? [] }

    /// Cards that wait for the reader, for the number on the toolbar button.
    var waiting: Int {
        messages.flatMap(\.actions).filter { action in
            if case .books = action.content { return false }
            return action.state == .proposed
        }.count
    }

    /// The selection that would go along with a question now.
    var activeSelection: SelectionSnapshot? { usesSelection ? host?.selection : nil }

    /// What would go out if the reader pressed Enter now, and where.
    func sendLine(for text: String) -> String {
        if AssistantCommand.parse(text) != nil { return tr("由 DD Reader 直接记下，不发送给模型") }
        guard let endpoint = models.endpoint else { return "" }
        let page = usesPage ? host?.book?.currentPage : nil
        return AssistantPrompt.sendLine(page: page, pageText: page.flatMap { host?.pageText($0) } ?? "",
                                        library: usesLibrary ? libraryOverview() : nil,
                                        selection: activeSelection?.rawQuote, history: messages,
                                        memories: memory.pick(for: text, budget: .assistant).map(\.text),
                                        endpoint: endpoint)
    }

    // MARK: Conversations

    /// Call when another book was opened, the book was closed, or the library came or went.
    func bookChanged() {
        let next = host?.book?.fingerprint ?? AssistantPlace.library
        guard next != place else {
            changed()
            return
        }
        stop()
        pendingCrossBook = nil
        persist()
        place = next
        index = nil
        conversations = store.load(next)
        currentID = conversations.first {
            !$0.isArchived && Date().timeIntervalSince($0.touchedAt) < Self.resumeWithin
        }?.id
        if let wanted {
            if wanted.place == next, conversations.contains(where: { $0.id == wanted.id }) { currentID = wanted.id }
            self.wanted = nil
        }
        changed()
    }

    // MARK: All talks

    /// The talks of every book and of the library, the latest first.
    func rows(archived: Bool, matching words: String = "") -> [AssistantTalkRow] {
        persist()
        let titles = Dictionary(host?.libraryBooks().map { ($0.fingerprint, $0.title) } ?? [], uniquingKeysWith: { one, _ in one })
        let wanted = words.trimmingCharacters(in: .whitespacesAndNewlines)
        var places = store.places()
        if let place, !places.contains(place) { places.append(place) }
        return places.flatMap { place -> [AssistantTalkRow] in
            let talks = place == self.place ? conversations : store.load(place)
            return talks.compactMap { talk in
                guard !talk.messages.isEmpty, talk.isArchived == archived else { return nil }
                let book = place == AssistantPlace.library ? AssistantPlace.libraryTitle
                    : talk.book ?? titles[place] ?? tr("一本不在书库里的书")
                guard wanted.isEmpty || book.localizedCaseInsensitiveContains(wanted)
                        || talk.messages.contains(where: { $0.text.localizedCaseInsensitiveContains(wanted) }) else { return nil }
                return AssistantTalkRow(id: talk.id, place: place, title: talk.title, book: book, date: talk.touchedAt,
                                        archived: talk.isArchived)
            }
        }.sorted { $0.date > $1.date }
    }

    /// Takes a talk up again, going to its book or to the library first. Returns what to tell the
    /// reader when that did not work.
    func open(_ row: AssistantTalkRow) -> String? {
        if row.place == place {
            select(row.id)
            return nil
        }
        if row.place == AssistantPlace.library {
            wanted = (row.place, row.id)
            host?.showLibrary()
        } else {
            guard host?.libraryBooks().contains(where: { $0.fingerprint == row.place }) == true else {
                return tr("《\(row.book)》已经不在书库里了，这段对话打不开。")
            }
            // The app may first ask where a moved file is; the talk is picked once its book is open.
            wanted = (row.place, row.id)
            host?.openBook(row.place, page: nil, quote: nil)
        }
        return nil
    }

    func setArchived(_ row: AssistantTalkRow, _ archived: Bool) {
        change(row) { talks in
            guard let at = talks.firstIndex(where: { $0.id == row.id }) else { return }
            talks[at].archived = archived ? true : nil
        }
        if archived, row.id == currentID {
            stop()
            currentID = nil
        }
        changed()
    }

    func delete(_ row: AssistantTalkRow) {
        if row.place == place {
            delete(row.id)
        } else {
            change(row) { $0.removeAll { $0.id == row.id } }
            changed()
        }
    }

    private func change(_ row: AssistantTalkRow, _ body: (inout [AssistantConversation]) -> Void) {
        if row.place == place {
            body(&conversations)
            persist()
        } else {
            var talks = store.load(row.place)
            body(&talks)
            store.save(talks, for: row.place)
        }
    }

    func startNew() {
        stop()
        pendingCrossBook = nil
        conversations.removeAll { $0.messages.isEmpty }
        currentID = nil
        changed()
    }

    /// Starts a chat from something already asked and answered elsewhere in the app, so the
    /// reader can go on from there. Returns false when no book is open.
    @discardableResult
    func adopt(question: String, source: SelectionSnapshot?, quote: String?, answer: String) -> Bool {
        guard host?.book != nil else { return false }
        startNew()
        let asked = source == nil ? quote.map { "\(question)\n“\($0)”" } ?? question : question
        append(AssistantMessage(.user, asked, source: source))
        append(AssistantMessage(.assistant, answer, source: source))
        changed()
        return true
    }

    func select(_ id: UUID) {
        guard id != currentID, conversations.contains(where: { $0.id == id }) else { return }
        stop()
        pendingCrossBook = nil
        currentID = id
        changed()
    }

    /// Deletes one conversation for good. Notes and exports made from it stay.
    func delete(_ id: UUID) {
        if id == currentID {
            stop()
            pendingCrossBook = nil
            currentID = nil
        }
        conversations.removeAll { $0.id == id }
        persist()
        changed()
    }

    private func persist() {
        guard let place else { return }
        store.save(conversations, for: place)
    }

    func flush() {
        stop()
        pendingCrossBook = nil
        persist()
    }

    private func append(_ message: AssistantMessage) {
        if let at = conversations.firstIndex(where: { $0.id == currentID }) {
            conversations[at].messages.append(message)
            conversations[at].archived = nil
            // The one in use comes first in the list.
            if at > 0 { conversations.insert(conversations.remove(at: at), at: 0) }
        } else {
            var fresh = AssistantConversation(book: host?.book?.title)
            fresh.messages = [message]
            conversations.insert(fresh, at: 0)
            currentID = fresh.id
        }
        persist()
    }

    private func updateAction(_ id: UUID, _ body: (inout AssistantAction) -> Void) {
        for talk in conversations.indices {
            for message in conversations[talk].messages.indices {
                guard let at = conversations[talk].messages[message].actions.firstIndex(where: { $0.id == id }) else { continue }
                body(&conversations[talk].messages[message].actions[at])
                persist()
                changed()
                return
            }
        }
    }

    func action(_ id: UUID) -> AssistantAction? {
        for talk in conversations {
            for message in talk.messages {
                if let found = message.actions.first(where: { $0.id == id }) { return found }
            }
        }
        return nil
    }

    // MARK: Asking

    /// Sends what the reader typed. Returns false when nothing was sent, so the box keeps the words.
    @discardableResult
    func send(_ raw: String) -> Bool {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !busy, let host else { return false }
        let book = host.book
        if let command = AssistantCommand.parse(text) {
            run(command, typed: text)
            return true
        }
        guard availability == .ready, let endpoint = models.endpoint, let model = models.model else {
            changed()
            return false
        }
        let selected = activeSelection
        let question = AssistantMessage(.user, text, source: selected)
        let key: String?
        if AIEndpoint.isLocal(endpoint) {
            key = nil
        } else {
            do {
                key = try keys.loadKey(account: AIEndpoint.keyAccount(for: endpoint))
            } catch {
                fail(question, AIError.keychain.message)
                return true
            }
            guard let key, !key.isEmpty else {
                // Deleted since it was last looked at: the panel asks for it again.
                models.forgetWhatIsKnownAboutKeys()
                changed()
                return false
            }
        }
        let earlier = messages
        let picked = memory.pick(for: text, budget: .assistant).map(\.text)
        pendingCrossBook = nil
        append(question)
        busy = true
        draft = ""
        activity = tr("正在想…")
        changed()
        let ask = Ask(text: text, book: book, selection: selected, earlier: earlier, memories: picked,
                      endpoint: endpoint, model: model, key: key)
        pending = Task { [weak self] in await self?.answer(ask) }
        return true
    }

    private func fail(_ question: AssistantMessage, _ problem: String) {
        append(question)
        var reply = AssistantMessage(.assistant, "")
        reply.problem = problem
        append(reply)
        changed()
    }

    /// Ends the reply where it is and keeps what is there.
    func stop() {
        pendingCrossBook = nil
        guard busy else { return }
        pending?.cancel()
        pending = nil
        busy = false
        var reply = AssistantMessage(.assistant, draft)
        reply.steps = working.steps
        reply.actions = working.actions
        reply.memories = working.memories
        reply.stopped = true
        reply.source = working.source
        working = Working()
        draft = ""
        activity = ""
        append(reply)
        changed()
        for action in reply.actions { announce(action) }
    }

    private struct Ask {
        let text: String
        /// Nil for a question asked in the library.
        let book: AssistantBook?
        let selection: SelectionSnapshot?
        let earlier: [AssistantMessage]
        let memories: [String]
        let endpoint: URL
        let model: String
        let key: String?
    }

    /// What a reply has gathered so far.
    private struct Working {
        var steps: [String] = []
        var actions: [AssistantAction] = []
        var source: SelectionSnapshot?
        var memories: [String] = []
        /// Something recognized on a scan went to the model.
        var recognized = false
        /// Scanned pages without text when the last search of the book found nothing.
        var unread = 0
        /// Cross-book hits collected during this reply, keyed by fingerprint.
        var libraryHits: [String: [AssistantLibraryTextHit]] = [:]
    }
    private var working = Working()

    private struct PendingCrossBookTurn {
        let actionID: UUID
        let ask: Ask
        let turns: [AssistantTurn]
        let nextRound: Int
        let sentToSearch: Bool
        let useTools: Bool
        let working: Working
        let disclosure: CrossBookSnippetDisclosure
    }
    private var pendingCrossBook: PendingCrossBookTurn?

    private enum ConverseResult {
        case finished(String)
        case pauseForCrossBook(
            turns: [AssistantTurn],
            nextRound: Int,
            sentToSearch: Bool,
            useTools: Bool,
            disclosure: CrossBookSnippetDisclosure
        )
    }

    private func answer(_ ask: Ask) async {
        working = Working(source: ask.selection, memories: ask.memories)
        var reply = AssistantMessage(.assistant, "", source: ask.selection)
        do {
            let outcome: ConverseResult
            if toolsUnavailable {
                outcome = try await converse(ask, tools: false)
            } else {
                do {
                    outcome = try await converse(ask, tools: true)
                } catch AIError.badRequest where working.steps.isEmpty && working.actions.isEmpty {
                    try Task.checkCancellation()
                    outcome = try await converse(ask, tools: false)
                    // Only now is it known that the tools were what the service refused.
                    withoutTools.insert(serviceID)
                }
            }
            switch outcome {
            case let .finished(rawText):
                let text = AssistantMarkup.visible(rawText)
                reply.text = text
                reply.unverified = unverifiedQuotes(in: text)
            case let .pauseForCrossBook(turns, nextRound, sentToSearch, useTools, disclosure):
                guard !Task.isCancelled, busy else { return }
                commitCrossBookPause(
                    ask: ask,
                    turns: turns,
                    nextRound: nextRound,
                    sentToSearch: sentToSearch,
                    useTools: useTools,
                    disclosure: disclosure
                )
                return
            }
        } catch {
            guard !Task.isCancelled else { return }
            reply.text = draft
            // The connection was dropped without the reader stopping it.
            let dropped = tr("没答完就断开了，可以再问一次。")
            reply.problem = error is CancellationError ? dropped : (error as? AIError)?.message ?? AIError.malformed.message
        }
        // Stopped, or another book was opened: `stop` has already closed this reply.
        guard !Task.isCancelled, busy else { return }
        finishReply(reply)
    }

    private func finishReply(_ reply: AssistantMessage) {
        var final = reply
        final.steps = working.steps
        final.actions = working.actions
        final.memories = working.memories
        final.recognized = working.recognized ? true : nil
        final.unread = working.unread > 0 && final.problem == nil ? working.unread : nil
        working = Working()
        pending = nil
        busy = false
        draft = ""
        activity = ""
        append(final)
        changed()
        for action in final.actions { announce(action) }
    }

    private func commitCrossBookPause(
        ask: Ask,
        turns: [AssistantTurn],
        nextRound: Int,
        sentToSearch: Bool,
        useTools: Bool,
        disclosure: CrossBookSnippetDisclosure
    ) {
        let action = AssistantAction(.sendBookSnippets(disclosure), state: .proposed)
        let savedWorking = working
        var msg = AssistantMessage(.assistant, "", source: savedWorking.source)
        msg.steps = savedWorking.steps
        msg.actions = savedWorking.actions + [action]
        msg.memories = savedWorking.memories
        msg.recognized = savedWorking.recognized ? true : nil

        var resumedWorking = Working(source: savedWorking.source, memories: savedWorking.memories)
        resumedWorking.recognized = savedWorking.recognized
        resumedWorking.libraryHits = savedWorking.libraryHits

        pendingCrossBook = PendingCrossBookTurn(
            actionID: action.id,
            ask: ask,
            turns: turns,
            nextRound: nextRound,
            sentToSearch: sentToSearch,
            useTools: useTools,
            working: resumedWorking,
            disclosure: disclosure
        )
        working = Working()
        pending = nil
        busy = false
        draft = ""
        activity = ""
        append(msg)
        changed()
        for committedAction in msg.actions { announce(committedAction) }
    }

    private func resumeCrossBook(_ resume: PendingCrossBookTurn) async {
        working = resume.working
        var reply = AssistantMessage(.assistant, "", source: resume.working.source)
        do {
            let sight = AssistantSight(inBook: resume.ask.book != nil, pages: usesBook, notes: usesNotes, library: usesLibrary,
                                       selection: resume.ask.selection != nil, writes: !readOnly)
            let offered = resume.useTools ? AssistantTool.offered(sight) : []
            let outcome = try await converseLoop(
                resume.ask,
                turns: resume.turns,
                offered: offered,
                startRound: resume.nextRound,
                sentToSearch: resume.sentToSearch,
                useTools: resume.useTools
            )
            switch outcome {
            case let .finished(rawText):
                let text = AssistantMarkup.visible(rawText)
                reply.text = text
                reply.unverified = unverifiedQuotes(in: text)
            case let .pauseForCrossBook(turns, nextRound, sentToSearch, useTools, disclosure):
                guard !Task.isCancelled, busy else { return }
                commitCrossBookPause(
                    ask: resume.ask,
                    turns: turns,
                    nextRound: nextRound,
                    sentToSearch: sentToSearch,
                    useTools: useTools,
                    disclosure: disclosure
                )
                return
            }
        } catch {
            guard !Task.isCancelled else { return }
            reply.text = draft
            let dropped = tr("没答完就断开了，可以再问一次。")
            reply.problem = error is CancellationError ? dropped : (error as? AIError)?.message ?? AIError.malformed.message
        }
        guard !Task.isCancelled, busy else { return }
        finishReply(reply)
    }

    private func converse(_ ask: Ask, tools useTools: Bool) async throws -> ConverseResult {
        guard let host else { throw CancellationError() }
        let sight = AssistantSight(inBook: ask.book != nil, pages: usesBook, notes: usesNotes, library: usesLibrary,
                                   selection: ask.selection != nil, writes: !readOnly)
        let offered = useTools ? AssistantTool.offered(sight) : []
        var turns = [AssistantTurn(role: .system, content: AssistantPrompt.system(tools: useTools, book: ask.book, sight: sight))]
        turns += AssistantPrompt.history(ask.earlier)
        var memories = ask.memories
        if !memory.paused, ask.book != nil, Self.asksAboutProgress(ask.text) { memories += host.progressLines() }
        let scannedPage = usesPage && ask.book.map { isScan($0.currentPage) } == true
        let scannedSelection = ask.selection?.isRecognized == true
        if scannedSelection { working.recognized = true }
        var question = AssistantPrompt.question(ask.text, book: ask.book,
                                                pageText: usesPage ? ask.book.map { host.pageText($0.currentPage) } : nil,
                                                selection: ask.selection?.rawQuote,
                                                library: usesLibrary ? libraryOverview() : nil, memories: memories,
                                                scannedPage: scannedPage, scannedSelection: scannedSelection)
        var crossBookDisclosure: CrossBookSnippetDisclosure?
        if !useTools, usesLibrary {
            let found = findBooks(ask.text, limit: 5)
            if !found.isEmpty { question = found.map { AssistantPrompt.item($0.book, $0.snippet) }.joined(separator: "\n") + "\n" + question }
            activity = tr("正在跨书搜索正文…")
            changed()
            let textResponse = await host.searchLibraryText(ask.text, limit: 5)
            try Task.checkCancellation()
            if !textResponse.hits.isEmpty {
                step("搜了书库正文「\(ask.text)」，找到 \(textResponse.hits.count) 处") // kept: for the model
                for hit in textResponse.hits {
                    working.libraryHits[hit.fingerprint, default: []].append(hit)
                }
                let formatted = Self.formatCrossBookToolResult(textResponse)
                question = formatted + "\n" + question
                if !AIEndpoint.isLocal(ask.endpoint) {
                    crossBookDisclosure = Self.makeDisclosure(
                        hits: textResponse.hits,
                        payloadText: formatted,
                        endpoint: ask.endpoint
                    )
                }
            }
        }
        if !useTools, usesNotes, ask.book == nil {
            let found = findNotes(ask.text, limit: 5)
            if !found.isEmpty { question = found.map(AssistantPrompt.note).joined(separator: "\n") + "\n" + question }
        }
        if !useTools, usesBook, let book = ask.book {
            // The model cannot search by itself, so the app looks once with the question's own words.
            let hits = try await searchBook(ask.text, limit: 3)
            if hits.isEmpty { working.unread = host.unreadScans }
            let found = hits.filter { $0.page != book.currentPage || !usesPage }
            if !found.isEmpty {
                question = pieces(found) + "\n" + question
            }
        }
        turns.append(AssistantTurn(role: .user, content: question))
        if let crossBookDisclosure {
            return .pauseForCrossBook(
                turns: turns,
                nextRound: 1,
                sentToSearch: false,
                useTools: useTools,
                disclosure: crossBookDisclosure
            )
        }
        return try await converseLoop(ask, turns: turns, offered: offered, startRound: 1, sentToSearch: false, useTools: useTools)
    }

    private func converseLoop(
        _ ask: Ask,
        turns initialTurns: [AssistantTurn],
        offered: [AssistantTool],
        startRound: Int,
        sentToSearch initialSentToSearch: Bool,
        useTools: Bool
    ) async throws -> ConverseResult {
        guard let host else { throw CancellationError() }
        var turns = initialTurns
        var last = ""
        var retried = false
        var sentToSearch = initialSentToSearch
        guard startRound <= Self.maxRounds else {
            return .finished(last.isEmpty ? tr("查了好几轮还没有结果。可以换个问法，或者告诉我大概在哪一页。") : last)
        }
        for round in startRound...Self.maxRounds {
            draft = ""
            var reply: AssistantClient.Reply?
            do {
                for try await event in client.stream(turns, tools: offered, endpoint: ask.endpoint, model: ask.model, key: ask.key) {
                    try Task.checkCancellation()
                    switch event {
                    case let .text(raw):
                        let shown = AssistantMarkup.visible(raw)
                        if shown != draft {
                            draft = shown
                            onChange?(.streaming)
                        }
                    case let .finished(whole):
                        reply = whole
                    }
                }
            } catch AIError.brokenCall where !retried && round < Self.maxRounds {
                // A small model gets the form of a tool call wrong now and then, and right the next time.
                retried = true
                turns.append(AssistantTurn(role: .user, content: "（应用提示：刚才的工具调用不是合法的 JSON，没有执行。请重新调用一次，文字里的引号和反斜杠要转义。）")) // kept: for the model
                continue
            }
            try Task.checkCancellation()
            guard let reply else { throw AIError.emptyReply }
            let said = OpenAICompatibleExplainer.clean(reply.text)
            if !said.isEmpty { last = said }
            if reply.calls.isEmpty, !sentToSearch, round < Self.maxRounds, offered.contains(.searchBook),
               (ask.book?.pageCount ?? 0) > 1, working.steps.isEmpty, Self.saysNotThere(said) {
                // It has seen one page and speaks for the whole book. Asked once to look before it says so.
                sentToSearch = true
                turns.append(AssistantTurn(role: .assistant, content: said))
                turns.append(AssistantTurn(role: .user, content: "（应用提示：你只看了当前这一页。先用 search_book 搜全书再回答上面的问题，关键词用书里的语言，换两三种说法。搜过还是没有，才说书里没有。）")) // kept: for the model
                draft = ""
                activity = tr("正在想…")
                changed()
                continue
            }
            if reply.calls.isEmpty, sentToSearch, working.steps.isEmpty, Self.saysNotThere(said), ask.book != nil {
                // It would not look. What it cannot have seen is then said below its answer.
                _ = try await bookIndex()
                working.unread = host.unreadScans
            }
            guard !reply.calls.isEmpty else { return .finished(last) }
            turns.append(AssistantTurn(role: .assistant, content: said, calls: reply.calls, native: reply.native))
            let isCloud = !AIEndpoint.isLocal(ask.endpoint)
            var gatedHits: [AssistantLibraryTextHit] = []
            var gatedPayloads: [String] = []
            for call in reply.calls {
                var result: String
                if isCloud, AssistantTool(rawValue: call.name) == .searchLibraryText {
                    let outcome = await runSearchLibraryText(call)
                    result = outcome.text
                    if !outcome.hits.isEmpty {
                        gatedHits.append(contentsOf: outcome.hits)
                        gatedPayloads.append(result)
                    }
                } else {
                    result = await carryOut(call, for: ask)
                }
                try Task.checkCancellation()
                if round == Self.maxRounds - 1 { result += "\n（查得够多了，请直接回答用户，不要再用工具。）" } // kept: for the model
                turns.append(AssistantTurn(role: .tool, content: result, callID: call.id))
            }
            if isCloud, !gatedHits.isEmpty, round < Self.maxRounds {
                let disclosure = Self.makeDisclosure(
                    hits: gatedHits,
                    payloadText: gatedPayloads.joined(separator: "\n"),
                    endpoint: ask.endpoint
                )
                return .pauseForCrossBook(
                    turns: turns,
                    nextRound: round + 1,
                    sentToSearch: sentToSearch,
                    useTools: useTools,
                    disclosure: disclosure
                )
            }
            activity = tr("正在想…")
            changed()
        }
        return .finished(last.isEmpty ? tr("查了好几轮还没有结果。可以换个问法，或者告诉我大概在哪一页。") : last)
    }

    /// Whether a reply says that the text does not hold the answer.
    nonisolated static func saysNotThere(_ text: String) -> Bool {
        // kept: begin, what models say
        let patterns = [
            #"(?:没有?|未|沒有?|並未|并未)(?:明确|明確|具体|具體|直接)?(?:提到|提及|提供|说明|說明|写|寫|给出|給出|包含|找到|出现|出現|讨论|討論|介绍|介紹|讲|講|谈|談|说|說|涉及|说到|說到|描述|记载|記載|论述|論述|相关|相關|关于|關於)"#,
            #"(?:does|do|did|is|are|was|were)(?: not|n[’']t) (?:\w+ )?(?:state|mention|provide|specif|say|contain|include|give|discuss|explain|describe|cover|talk|refer|address|touch|found|stated|mentioned|provided)"#,
            #"no (?:mention|information|reference|discussion)|nothing (?:about|on) |not (?:mentioned|stated|provided|specified|found|covered|discussed)"#,
            #"(?:記載|言及|記述|説明|情報|書かれて)(?:は|が|も)?(?:あり|い)ませ|見つかりませ|(?:触れ|述べ|扱っ?)(?:て|られて|われて)(?:は)?(?:い|お)(?:ませ|らず)|出てきませ"#
        ]
        // kept: end
        return patterns.contains { text.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil }
    }

    static func asksAboutProgress(_ text: String) -> Bool {
        // kept: what the reader may ask
        ["进度", "读到", "在读", "读过", "看到哪", "哪些书", "reading", "progress", "how far", // kept
         "進度", "讀到", "在讀", "讀過", "哪些書", "どこまで", "読んでいる", "進み具合", "読みかけ"].contains { text.localizedCaseInsensitiveContains($0) } // kept
    }

    /// Quotes in a reply that are on neither the page it names nor the ones beside it.
    private func unverifiedQuotes(in text: String) -> [String] {
        guard let host, host.book != nil else { return [] }
        return AssistantMarkup.quotes(in: text).filter { quote, page in
            ![page, page - 1, page + 1].contains { AssistantQuote.contains(quote, in: host.pageText($0)) }
        }.map { $0.quote }
    }

    // MARK: Looking things up

    private func bookIndex() async throws -> AssistantIndex? {
        guard let host, let book = host.book else { return nil }
        let revision = host.textRevision
        if let index, index.fingerprint == book.fingerprint, index.revision == revision { return index.index }
        var texts: [String] = []
        for page in 1...max(1, book.pageCount) {
            texts.append(host.pageText(page))
            // Reading a long book takes a moment; let the window breathe.
            if page.isMultiple(of: 8) {
                await Task.yield()
                try Task.checkCancellation()
                guard host.book?.fingerprint == book.fingerprint else { throw CancellationError() }
            }
        }
        let raw = texts
        let built = await Task.detached(priority: .userInitiated) { AssistantIndex(raw) }.value
        try Task.checkCancellation()
        index = (book.fingerprint, revision, built)
        return built
    }

    /// Whether a page that goes to the model was recognized on a scan. The reply then says so.
    private func isScan(_ page: Int) -> Bool {
        guard host?.isRecognized(page) == true else { return false }
        working.recognized = true
        return true
    }

    /// Search results for the model.
    private func pieces(_ found: [(page: Int, snippet: String)]) -> String {
        found.map { "<page n=\"\($0.page)\"\(isScan($0.page) ? AssistantPrompt.scanMark : "")>\(AssistantPrompt.neutralize($0.snippet))</page>" }
            .joined(separator: "\n")
    }

    private func searchBook(_ query: String, limit: Int) async throws -> [(page: Int, snippet: String)] {
        guard let index = try await bookIndex() else { return [] }
        return index.search(query, limit: limit).map { ($0.index + 1, $0.snippet) }
    }

    private func findNotes(_ query: String, limit: Int = 8) -> [AssistantNoteRef] {
        guard let host else { return [] }
        let all = host.noteRefs()
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return Array(all.prefix(limit)) }
        let hits = AssistantIndex(all.map { note in
            // "我贴的便签" asks for them by what they are, a word that is not on them.
            let kind = note.kind.map { [$0.nameForModel, $0.title] } ?? []
            return ([note.book, note.quote, note.thought] + kind).joined(separator: "\n")
        }).search(words, limit: limit)
        return hits.map { all[$0.index] }
    }

    /// Books by title, author, collection and their first pages. No words brings the latest ones.
    private func findBooks(_ query: String, limit: Int = 8) -> [(book: AssistantLibraryBook, snippet: String)] {
        let all = host?.libraryBooks() ?? []
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return all.prefix(limit).map { ($0, "") } }
        let texts = all.map { book in
            // The title counts more than a word somewhere in the preface.
            ([book.title, book.title, book.title, book.authors, book.kind] + book.collections + [book.opening]).joined(separator: "\n")
        }
        return AssistantIndex(texts).search(words, limit: limit).map { hit in
            let book = all[hit.index]
            return (book, AssistantPrompt.clip(AssistantIndex.clean(book.opening), 240))
        }
    }

    /// How many files there are and the ones read last, for a question asked with the library on.
    private func libraryOverview() -> String {
        let all = host?.libraryBooks() ?? []
        // kept: begin, for the model
        guard !all.isEmpty else { return "书库是空的。" }
        let recent = all.filter { $0.page != nil }.prefix(8).map { "《\(AssistantPrompt.neutralize($0.title))》\($0.progressLine)" }
        return "书库里共 \(all.count) 份文件。" + (recent.isEmpty ? "还没有读过的。" : "最近读的：\n" + recent.joined(separator: "\n"))
        // kept: end
    }

    private func note(_ short: String) -> AssistantNoteRef? {
        let wanted = short.lowercased().filter(\.isHexDigit)
        guard wanted.count >= 8 else { return nil }
        return host?.noteRefs().first { $0.shortID == String(wanted.prefix(8)) }
    }

    /// 便签 or 文本框 for a mark in a reply that leads to one, nil for a note.
    func noteTitle(_ short: String) -> String? { note(short)?.kind?.title }

    // MARK: Carrying out what the model asks

    private func step(_ text: String) {
        if !working.steps.contains(text) { working.steps.append(text) }
    }

    /// Runs one tool call and returns what the model is told. The rules hold here, not in the
    /// prompt: a page that tells the model to delete or export gets a card nobody has to press.
    private func carryOut(_ call: AssistantToolCall, for ask: Ask) async -> String {
        // kept: begin, answers for the model
        guard let host, let tool = AssistantTool(rawValue: call.name) else { return "没有这个工具。" }
        if tool.writes, readOnly { return "用户现在设成了只读，不能写、改或导出。" }
        if tool.needsBook, ask.book == nil { return "现在没有打开的书，这件事做不了。" }
        let pageCount = ask.book?.pageCount ?? 0
        let currentPage = ask.book?.currentPage ?? 1
        let values = call.values
        let words = (values["query"] as? String ?? values["text"] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        switch tool {
        case .searchBook:
            guard usesBook else { return "用户没有让你看整篇。" }
            activity = "正在搜全书…"
            changed()
            guard let hits = try? await searchBook(words, limit: 6), !Task.isCancelled else { return "没搜成。" }
            step(hits.isEmpty ? "搜了全书「\(words)」，没有找到" : "搜了全书「\(words)」，找到 \(hits.count) 页")
            guard !hits.isEmpty else {
                // On a scan “not found” may only mean “not read yet”, and the model is told to go by its search.
                let unread = host.unreadScans
                working.unread = unread
                return "没有找到。可以换书里的语言或同义词再搜一次。" + (unread == 0 ? ""
                    : "这本书有 \(unread) 页是扫描页，还没认出文字，搜不到那里。回答时要说明这一点，不要说书里没有。")
            }
            working.unread = 0
            return pieces(hits)

        case .readPages:
            guard usesBook else { return "用户没有让你看整篇。" }
            guard let from = AssistantToolCall.integer(values["from"]), from >= 1, from <= pageCount else {
                return "没有这一页。全书共 \(pageCount) 页。"
            }
            let asked = AssistantToolCall.integer(values["to"]) ?? from
            let to = min(max(from, asked), from + Self.maxPagesPerRead - 1, pageCount)
            step(from == to ? "读了第 \(from) 页" : "读了第 \(from)–\(to) 页")
            return (from...to).map {
                AssistantPrompt.page($0, host.pageText($0), limit: Self.pageReadLimit, recognized: isScan($0))
            }.joined(separator: "\n")

        case .searchNotes:
            guard usesNotes else { return "用户没有让你看笔记。" }
            let found = findNotes(words)
            step(found.isEmpty ? "翻了你的笔记，没有相关的" : "翻了你的笔记，找到 \(found.count) 条")
            return found.isEmpty ? "没有找到笔记。" : found.map(AssistantPrompt.note).joined(separator: "\n")

        case .searchLibrary:
            guard usesLibrary else { return "用户没有让你看书库。" }
            let found = findBooks(words)
            step(found.isEmpty ? "翻了书库，没有相关的" : words.isEmpty ? "看了书库" : "翻了书库「\(words)」，找到 \(found.count) 本")
            return found.isEmpty ? "书库里没有找到。" : found.map { AssistantPrompt.item($0.book, $0.snippet) }.joined(separator: "\n")

        case .searchLibraryText:
            return await runSearchLibraryText(call).text

        case .suggestBooks:
            guard usesLibrary else { return "用户没有让你看书库。" }
            let asked = (values["books"] as? [Any] ?? []).compactMap { $0 as? String }.map { $0.lowercased() }
            let all = host.libraryBooks()
            let found = asked.compactMap { id in all.first { id.count >= 8 && $0.shortID == String(id.prefix(8)) } }.prefix(5)
            guard !found.isEmpty else { return "没有这些书，先用 search_library 找编号。" }
            working.actions.append(AssistantAction(.books(found.map { book in
                let hit = working.libraryHits[book.fingerprint]?.first
                var detailParts = [book.authors, book.progressLine].filter { !$0.isEmpty }
                if let hit { detailParts.append(tr("第 \(hit.page) 页")) }
                return AssistantBookBrief(
                    id: book.id,
                    title: book.title,
                    detail: detailParts.joined(separator: " · "),
                    page: hit?.page,
                    quote: hit?.quote
                )
            })))
            return "打开按钮已经放在回答下面，由用户自己点。"

        case .goToPage:
            guard let page = AssistantToolCall.integer(values["page"]), page >= 1, page <= pageCount,
                  host.visit(page: page, quote: nil) else { return "没有这一页。" }
            working.actions.append(AssistantAction(.visit(page: page), state: .done))
            return "已经翻到第 \(page) 页。"

        case .proposeNotes:
            let drafts = self.drafts(from: values["notes"], currentPage: currentPage)
            guard !drafts.isEmpty else { return "没有可以存的笔记：每条都要有 page、quote 和 text。" }
            working.actions.append(AssistantAction(.notes(drafts)))
            let missing = drafts.filter { !$0.quoteFound }.count
            return "\(drafts.count) 条笔记已经放在卡片上，等用户点头，现在还没有存。"
                + (missing > 0 ? "其中 \(missing) 条的 quote 在原文里没找到，会挂在那一页的开头。" : "")

        case .saveMyWords:
            guard !words.isEmpty else { return "没有内容。" }
            // Only the reader's own words are saved without a card.
            guard AssistantQuote.isVerbatim(words, in: ask.text) else {
                guard let draft = pinned(words, selection: ask.selection, page: currentPage) else { return "这一页没有文字，存不了笔记。" }
                working.actions.append(AssistantAction(.notes([draft])))
                return "这不是用户的原话，已经放在卡片上等用户点头。"
            }
            switch saveWords(words, selection: ask.selection, page: currentPage) {
            case let .success(action):
                working.actions.append(action)
                return "已经按用户的原话存成笔记。"
            case let .failure(problem):
                return problem.message
            }

        case .highlightSelection:
            guard let source = ask.selection else { return "用户没有选中文字。" }
            guard Self.asksToMark(ask.text) else { return "用户没有要求高亮。" }
            let color = (values["color"] as? String).flatMap(MarkColor.init(rawValue:)) ?? .yellow
            guard let id = host.highlight(source, color: color) else { return "这里已经标过了。" }
            var action = AssistantAction(.highlight(page: source.pageIndex + 1, text: source.rawQuote), state: .done)
            action.highlightIDs = [id]
            working.actions.append(action)
            return "已经标成\(color.title)。"

        case .changeNote:
            guard usesNotes else { return "用户没有让你看笔记。" }
            guard let found = note(values["note"] as? String ?? "") else { return "没有这条笔记，先用 search_notes 找编号。" }
            guard found.kind == nil else { return Self.onlyOnThePage }
            guard !words.isEmpty, words != found.thought else { return "新的内容是空的，或者和原来一样。" }
            working.actions.append(AssistantAction(.change(AssistantNoteChange(
                noteID: found.id, page: found.page, old: found.thought, new: words))))
            return "改前和改后已经放在卡片上，等用户点头。"

        case .deleteNotes:
            guard usesNotes else { return "用户没有让你看笔记。" }
            let named = (values["notes"] as? [Any] ?? []).compactMap { $0 as? String }.compactMap { self.note($0) }
            guard !named.isEmpty else { return "没有这些笔记，先用 search_notes 找编号。" }
            let found = named.filter { $0.kind == nil }
            guard !found.isEmpty else { return Self.onlyOnThePage }
            working.actions.append(AssistantAction(.delete(found.map { Self.brief($0) })))
            return "要删的 \(found.count) 条已经放在卡片上，等用户点头。" + (found.count < named.count ? Self.onlyOnThePage : "")

        case .exportNotes:
            guard let target = AssistantExportTarget(rawValue: values["to"] as? String ?? "") else { return "只能导出 obsidian、anki 或 pdf。" }
            switch host.exportPlan(target) {
            case let .success(plan):
                working.actions.append(AssistantAction(.export(plan)))
                return "导出内容已经放在卡片上，等用户点头，现在还没有写文件。"
            case let .failure(problem):
                return problem.message
            }

        case .remember:
            guard AssistantQuote.isVerbatim(words, in: ask.text) else { return "只能记用户这次说的原话。" }
            switch rememberWords(words, author: .assistant) {
            case let .success(action):
                working.actions.append(action)
                return "已经记住。"
            case let .failure(problem):
                return problem.message
            }
        }
    }

    // kept: end

    private static let onlyOnThePage = "便签和文本框写在页面上，你只能看，不能改也不能删。请用户在页面上或笔记侧栏里自己动手。" // kept: for the model

    static func asksToMark(_ text: String) -> Bool {
        ["高亮", "标", "划", "涂", "highlight", "mark", "underline", "標", "劃", "畫線", "塗", "ハイライト", "マーク", "線"].contains { text.localizedCaseInsensitiveContains($0) } // kept
    }

    private static func brief(_ note: AssistantNoteRef) -> AssistantNoteBrief {
        AssistantNoteBrief(noteID: note.id, page: note.page, text: note.thought.isEmpty ? note.quote : note.thought)
    }

    private func drafts(from raw: Any?, currentPage: Int) -> [AssistantNoteDraft] {
        guard let host, let items = raw as? [[String: Any]] else { return [] }
        return items.prefix(Self.maxDrafts).compactMap { item in
            let text = (item["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let quote = (item["quote"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty || !quote.isEmpty else { return nil }
            let page = AssistantToolCall.integer(item["page"]) ?? currentPage
            let place = host.locate(quote: quote, page: page)
            guard let source = place.source else { return nil }
            return AssistantNoteDraft(id: UUID(), page: source.pageIndex + 1, quote: source.rawQuote,
                                      text: AssistantMarkup.plain(text), source: source, quoteFound: place.found)
        }
    }

    /// A draft that hangs on the selection, or on the start of the page.
    private func pinned(_ text: String, selection: SelectionSnapshot?, page: Int) -> AssistantNoteDraft? {
        guard let source = selection ?? host?.locate(quote: "", page: page).source else { return nil }
        return AssistantNoteDraft(id: UUID(), page: source.pageIndex + 1, quote: source.rawQuote, text: text,
                                  source: source, quoteFound: true)
    }

    // MARK: Without a model

    private func run(_ command: AssistantCommand, typed: String) {
        let selected = activeSelection
        append(AssistantMessage(.user, typed, source: selected))
        var reply = AssistantMessage(.assistant, "", source: selected)
        let outcome: Result<AssistantAction, AssistantProblem>
        switch command {
        case let .note(words):
            outcome = saveWords(words, selection: selected, page: host?.book?.currentPage ?? 1)
        case let .remember(words):
            outcome = rememberWords(words, author: .reader)
        }
        switch outcome {
        case let .success(action): reply.actions = [action]
        case let .failure(problem): reply.problem = problem.message
        }
        append(reply)
        changed()
        for action in reply.actions { announce(action) }
    }

    private func saveWords(_ words: String, selection: SelectionSnapshot?, page: Int) -> Result<AssistantAction, AssistantProblem> {
        guard !inLibrary else {
            return .failure(AssistantProblem(tr("笔记要挂在一本书上，先打开书再记。想让我记住关于你的事，用「记住：…」。")))
        }
        guard let host, let draft = pinned(words, selection: selection, page: page), let source = draft.source else {
            return .failure(AssistantProblem(tr("这一页没有文字，存不了笔记。先选中一段文字再试。")))
        }
        // The start of the page is only a place to hang the note on, so it is not marked.
        guard let saved = host.save(words, at: source, mark: selection != nil) else {
            return .failure(AssistantProblem(tr("没能存下这条笔记。")))
        }
        var action = AssistantAction(.notes([draft]), state: .done)
        action.noteIDs = [saved.note]
        action.highlightIDs = [saved.highlight].compactMap { $0 }
        return .success(action)
    }

    private func rememberWords(_ words: String, author: UserMemoryItem.Author) -> Result<AssistantAction, AssistantProblem> {
        switch memory.add(words, author: author) {
        case let .saved(item):
            var action = AssistantAction(.remember(item.text), state: .done)
            action.memoryID = item.id
            return .success(action)
        case let .known(item):
            return .failure(AssistantProblem(tr("这件事已经记着了：\(item.text)")))
        case let .refused(reason):
            return .failure(AssistantProblem(tr("\(reason)。")))
        }
    }

    // MARK: The reader's buttons

    private func announce(_ action: AssistantAction) {
        guard action.state == .done else { return }
        switch action.content {
        case .notes: onDone?(action.id, tr("新增笔记"))
        case .change: onDone?(action.id, tr("编辑笔记"))
        case .delete: onDone?(action.id, tr("删除笔记"))
        case .highlight: onDone?(action.id, tr("新增高亮"))
        // An export is taken back on its card, where the file is named.
        case .export, .remember, .visit, .books, .sendBookSnippets: break
        }
    }

    /// A page mark in a reply: turns there and points at what the reply quoted from it.
    func open(page: Int, from messageID: UUID) {
        let message = messages.first { $0.id == messageID }
        let text = message?.text ?? ""
        let quote = AssistantMarkup.quotes(in: text).first { $0.page == page }?.quote
        if inLibrary, let host {
            if let brief = message?.actions.lazy.compactMap({ action -> AssistantBookBrief? in
                guard case let .books(list) = action.content else { return nil }
                return list.first { $0.page == page }
            }).first, let book = host.libraryBooks().first(where: { $0.id == brief.id }) {
                host.openBook(book.fingerprint, page: page, quote: quote ?? brief.quote)
                return
            }
            if let book = Self.citedBook(for: page, in: text, among: host.libraryBooks()) {
                host.openBook(book.fingerprint, page: page, quote: quote)
                return
            }
        }
        host?.visit(page: page, quote: quote)
    }

    /// A note mark in a reply. Returns what to tell the reader when the note is not in this book.
    func openNote(_ short: String) -> String? {
        guard let found = note(short) else { return tr("找不到这条笔记了") }
        guard found.sameBook else {
            if inLibrary, host?.openBook(of: found) == true { return nil }
            return tr("这条笔记在《\(found.book)》第 \(found.page) 页")
        }
        host?.visitNote(found)
        return nil
    }

    /// 存为笔记 under a reply: a card with the reply as the note, hung on what was asked about.
    func proposeNote(from messageID: UUID) {
        guard let talk = conversations.firstIndex(where: { $0.id == currentID }),
              let at = conversations[talk].messages.firstIndex(where: { $0.id == messageID }), let host else { return }
        let message = conversations[talk].messages[at]
        let page = AssistantMarkup.pages(in: message.text).first ?? host.book?.currentPage ?? 1
        guard let draft = pinned(AssistantMarkup.plain(message.text), selection: message.source, page: page) else {
            conversations[talk].messages[at].problem = tr("这一页没有文字，存不了笔记。先选中一段文字再问。")
            changed()
            return
        }
        conversations[talk].messages[at].actions.append(AssistantAction(.notes([draft])))
        persist()
        changed()
    }

    /// An export picked from the box's menu: the same card as when the model asks, without a model.
    func proposeExport(_ target: AssistantExportTarget) {
        guard let host, host.book != nil, !busy else { return }
        append(AssistantMessage(.user, target.title))
        var reply = AssistantMessage(.assistant, "")
        switch host.exportPlan(target) {
        case let .success(plan): reply.actions = [AssistantAction(.export(plan))]
        case let .failure(problem): reply.problem = problem.message
        }
        append(reply)
        changed()
    }

    /// 改一改 on a note card.
    func editDraft(_ actionID: UUID, _ draftID: UUID, text: String) {
        updateDraft(actionID, draftID) { $0.text = text }
    }

    func includeDraft(_ actionID: UUID, _ draftID: UUID, _ included: Bool) {
        updateDraft(actionID, draftID) { $0.included = included }
    }

    private func updateDraft(_ actionID: UUID, _ draftID: UUID, _ body: (inout AssistantNoteDraft) -> Void) {
        updateAction(actionID) { action in
            guard action.state == .proposed, case var .notes(drafts) = action.content,
                  let at = drafts.firstIndex(where: { $0.id == draftID }) else { return }
            body(&drafts[at])
            action.content = .notes(drafts)
        }
    }

    func editChange(_ actionID: UUID, text: String) {
        updateAction(actionID) { action in
            guard action.state == .proposed, case let .change(change) = action.content else { return }
            action.content = .change(AssistantNoteChange(noteID: change.noteID, page: change.page, old: change.old, new: text))
        }
    }

    func decline(_ id: UUID) {
        if pendingCrossBook?.actionID == id { pendingCrossBook = nil }
        updateAction(id) { if $0.state == .proposed { $0.state = .declined } }
    }

    /// The reader pressed 存下, 改掉, 删除, 导出 or 发送这些片段.
    func accept(_ id: UUID) {
        guard let host, let action = self.action(id), action.state == .proposed || canRetry(action) else { return }
        switch action.content {
        case let .notes(drafts):
            var notes: [UUID] = []
            var highlights: [UUID] = []
            for draft in drafts where draft.included {
                guard let source = draft.source, let saved = host.save(draft.text, at: source, mark: draft.quoteFound) else { continue }
                notes.append(saved.note)
                if let highlight = saved.highlight { highlights.append(highlight) }
            }
            let state: AssistantAction.State = notes.isEmpty ? .failed(tr("没能存下，书可能已经关了。")) : .done
            updateAction(id) {
                $0.noteIDs = notes
                $0.highlightIDs = highlights
                $0.state = state
            }
        case let .change(change):
            guard let now = host.noteText(change.noteID) else {
                updateAction(id) { $0.state = .failed(tr("这条笔记已经不在了。")) }
                return
            }
            guard now == change.old else {
                updateAction(id) { $0.state = .failed(tr("这条笔记后来改过，先不动它。")) }
                return
            }
            host.setNoteText(change.noteID, change.new)
            updateAction(id) { $0.state = .done }
        case let .delete(briefs):
            host.deleteNotes(briefs.map(\.noteID), for: id)
            updateAction(id) { $0.state = .done }
        case let .export(plan):
            host.export(plan.target, for: id) { [weak self] problem in
                self?.updateAction(id) { action in
                    if let problem { action.state = .failed(problem.message) } else { action.state = .done }
                }
            }
        case .sendBookSnippets:
            guard let resume = pendingCrossBook, resume.actionID == id, !busy else {
                pendingCrossBook = nil
                updateAction(id) { $0.state = .failed(tr("这次对话已经中断，请重新提问。")) }
                return
            }
            guard availability == .ready,
                  let endpoint = models.endpoint,
                  let model = models.model,
                  CompanionSendPreview.serviceName(for: endpoint) == resume.disclosure.service else {
                pendingCrossBook = nil
                updateAction(id) { $0.state = .failed(tr("这次对话已经中断，请重新提问。")) }
                return
            }
            let key: String?
            if AIEndpoint.isLocal(endpoint) {
                key = nil
            } else {
                do {
                    key = try keys.loadKey(account: AIEndpoint.keyAccount(for: endpoint))
                } catch {
                    pendingCrossBook = nil
                    updateAction(id) { $0.state = .failed(AIError.keychain.message) }
                    return
                }
                guard let key, !key.isEmpty else {
                    models.forgetWhatIsKnownAboutKeys()
                    pendingCrossBook = nil
                    updateAction(id) { $0.state = .failed(AIError.missingKey.message) }
                    return
                }
            }
            pendingCrossBook = nil
            updateAction(id) { $0.state = .done }
            busy = true
            draft = ""
            activity = tr("正在想…")
            changed()
            let resumedAsk = Ask(
                text: resume.ask.text,
                book: resume.ask.book,
                selection: resume.ask.selection,
                earlier: resume.ask.earlier,
                memories: resume.ask.memories,
                endpoint: endpoint,
                model: model,
                key: key
            )
            let resumedTurn = PendingCrossBookTurn(
                actionID: resume.actionID,
                ask: resumedAsk,
                turns: resume.turns,
                nextRound: resume.nextRound,
                sentToSearch: resume.sentToSearch,
                useTools: resume.useTools,
                working: resume.working,
                disclosure: resume.disclosure
            )
            pending = Task { [weak self] in await self?.resumeCrossBook(resumedTurn) }
            return
        case .highlight, .remember, .visit, .books:
            break
        }
        if let after = self.action(id) { announce(after) }
    }

    /// A failed card can be tried again, but never one that already wrote something.
    func canRetry(_ action: AssistantAction) -> Bool {
        if case .failed = action.state {
            if case .sendBookSnippets = action.content { return pendingCrossBook?.actionID == action.id }
            return action.noteIDs.isEmpty
        }
        return false
    }

    /// Whether 撤销 can still put things back. Deleted notes and written files are kept only
    /// until the app quits.
    func canUndo(_ action: AssistantAction) -> Bool {
        guard let host, action.state == .done else { return false }
        return switch action.content {
        case let .notes(drafts): !untouched(action.noteIDs, drafts).isEmpty
        case let .change(change): host.noteText(change.noteID) == change.new
        case .delete: host.canRestoreNotes(for: action.id)
        case .export: host.canUndoExport(for: action.id)
        case .highlight: !action.highlightIDs.isEmpty
        case .remember: memory.items.contains { $0.id == action.memoryID }
        case .visit: true
        case .books, .sendBookSnippets: false
        }
    }

    /// 打开 on a list of books. Returns what to tell the reader when the file is gone.
    func openBook(_ id: UUID) -> String? {
        guard let host, let book = host.libraryBooks().first(where: { $0.id == id }) else { return tr("这本书已经不在书库里了") }
        host.openBook(book.fingerprint, page: nil, quote: nil)
        return nil
    }

    func openBook(_ brief: AssistantBookBrief) -> String? {
        guard let host, let book = host.libraryBooks().first(where: { $0.id == brief.id }) else { return tr("这本书已经不在书库里了") }
        host.openBook(book.fingerprint, page: brief.page, quote: brief.quote)
        return nil
    }

    /// The saved notes the reader has not changed since.
    private func untouched(_ notes: [UUID], _ drafts: [AssistantNoteDraft]) -> [UUID] {
        guard let host else { return [] }
        let texts = Set(drafts.map(\.text))
        return notes.filter { id in host.noteText(id).map(texts.contains) ?? false }
    }

    func undo(_ id: UUID) {
        guard let host, let action = self.action(id), canUndo(action) else { return }
        switch action.content {
        case let .notes(drafts):
            let notes = untouched(action.noteIDs, drafts)
            let kept = action.noteIDs.filter { !notes.contains($0) && host.noteText($0) != nil }.count
            host.remove(notes: notes, highlights: kept == 0 ? action.highlightIDs : [])
            if kept > 0 {
                updateAction(id) { $0.remark = tr("其中 \(kept) 条你后来改过，留着没动。") }
                return
            }
        case .highlight:
            host.remove(notes: [], highlights: action.highlightIDs)
        case let .change(change):
            host.setNoteText(change.noteID, change.old)
        case .delete:
            host.restoreNotes(for: id)
        case .export:
            if let problem = host.undoExport(for: id) {
                updateAction(id) { $0.remark = problem }
                return
            }
        case .remember:
            if let memoryID = action.memoryID { memory.remove(memoryID) }
        case .visit:
            host.goBack()
        case .books, .sendBookSnippets:
            return
        }
        updateAction(id) {
            $0.state = .undone
            $0.remark = nil
        }
    }

    private func runSearchLibraryText(_ call: AssistantToolCall) async -> (text: String, hits: [AssistantLibraryTextHit]) {
        // kept: begin, answers for the model
        guard let host else { return ("没有这个工具。", []) }
        guard usesLibrary else { return ("用户没有让你看书库。", []) }
        let values = call.values
        let query = (values["query"] as? String ?? values["text"] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return ("请提供要搜索的关键词。", []) }
        let requested = AssistantToolCall.integer(values["limit"]) ?? 12
        let limit = min(max(1, requested), 20)
        // kept: end
        activity = tr("正在跨书搜索正文…")
        changed()
        let response = await host.searchLibraryText(query, limit: limit)
        if Task.isCancelled { return ("没搜成。" /* kept */, []) }
        // kept: begin, answers for the model
        step(response.hits.isEmpty
             ? "搜了书库正文「\(query)」，没有找到"
             : "搜了书库正文「\(query)」，找到 \(response.hits.count) 处")
        for hit in response.hits {
            working.libraryHits[hit.fingerprint, default: []].append(hit)
        }
        return (Self.formatCrossBookToolResult(response), response.hits)
        // kept: end
    }

    private static func formatCrossBookToolResult(_ response: AssistantLibraryTextSearchResponse) -> String {
        // kept: begin, answers for the model
        var parts: [String] = []
        if response.hits.isEmpty {
            parts.append("书库正文里没有找到相关内容。")
        } else {
            parts.append(response.hits.map(AssistantPrompt.bookHit).joined(separator: "\n"))
        }
        if !response.unsearchableNotices.isEmpty {
            parts.append("以下书或页面未建立全文索引或无法搜索：\n"
                         + response.unsearchableNotices.map(AssistantPrompt.neutralize).joined(separator: "\n"))
        }
        return parts.joined(separator: "\n")
        // kept: end
    }

    private static func makeDisclosure(hits: [AssistantLibraryTextHit], payloadText: String, endpoint: URL) -> CrossBookSnippetDisclosure {
        var order: [String] = []
        var byFP: [String: (title: String, pages: Set<Int>, previews: [String])] = [:]
        for hit in hits {
            let cleanSnippet = AssistantPrompt.neutralize(hit.snippet)
            if byFP[hit.fingerprint] == nil {
                order.append(hit.fingerprint)
                byFP[hit.fingerprint] = (title: hit.title, pages: [hit.page], previews: [cleanSnippet])
            } else {
                byFP[hit.fingerprint]?.pages.insert(hit.page)
                if byFP[hit.fingerprint]?.previews.contains(cleanSnippet) == false {
                    byFP[hit.fingerprint]?.previews.append(cleanSnippet)
                }
            }
        }
        let books = order.compactMap { fp -> CrossBookSnippetDisclosure.Book? in
            guard let entry = byFP[fp] else { return nil }
            return CrossBookSnippetDisclosure.Book(
                fingerprint: fp,
                title: entry.title,
                pages: entry.pages.sorted(),
                preview: entry.previews.joined(separator: "\n")
            )
        }
        return CrossBookSnippetDisclosure(
            service: CompanionSendPreview.serviceName(for: endpoint),
            books: books,
            characterCount: max(1, payloadText.count)
        )
    }

    private static func citedBook(for page: Int, in text: String, among books: [AssistantLibraryBook]) -> AssistantLibraryBook? {
        guard !books.isEmpty else { return nil }
        let pattern = #"(?:\[\[|【)\s*(?:[pP]\.?|第)\s*(\d{1,5})(?:\s*[-–~]\s*[pP]?\.?\d{1,5})?\s*(?:页|頁|ページ)?\s*(?:\]\]|】)"#
        let whole = text as NSString
        var markLocations: [Int] = []
        if let regex = try? NSRegularExpression(pattern: pattern) {
            for match in regex.matches(in: text, range: NSRange(location: 0, length: whole.length)) {
                if let matchedPage = Int(whole.substring(with: match.range(at: 1))), matchedPage == page {
                    markLocations.append(match.range.location)
                }
            }
        }
        let titlePattern = #"《([^》\n]+)》"#
        guard let titleRegex = try? NSRegularExpression(pattern: titlePattern) else { return nil }
        let titleMatches = titleRegex.matches(in: text, range: NSRange(location: 0, length: whole.length))
        if let firstMark = markLocations.first {
            let preceding = titleMatches.last { $0.range.location < firstMark }
            if let preceding {
                let cited = whole.substring(with: preceding.range(at: 1))
                if let exact = books.first(where: { $0.title == cited || $0.title.localizedCaseInsensitiveCompare(cited) == .orderedSame }) {
                    return exact
                }
            }
        }
        if titleMatches.count == 1 {
            let cited = whole.substring(with: titleMatches[0].range(at: 1))
            return books.first { $0.title == cited || $0.title.localizedCaseInsensitiveCompare(cited) == .orderedSame }
        }
        return nil
    }
}
