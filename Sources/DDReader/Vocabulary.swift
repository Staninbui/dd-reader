import Foundation

// MARK: - Records

/// Where a word was looked up: the book, the page and the sentence around it.
struct WordContext: Codable, Equatable, Sendable {
    let documentFingerprint: String
    /// The book's name without its extension.
    let bookTitle: String
    let pageIndex: Int
    let pageLabel: String?
    /// The sentence the word was read in, on one line.
    let sentence: String
    /// The text as it was selected, e.g. "running" when the dictionary answered with "run".
    let surface: String
    let lookedUpAt: Date

    /// "印刷页 42", or "PDF 第 43 页" when the page has no printed label.
    var pageDisplay: String {
        if let label = pageLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
            return tr("印刷页 \(label)")
        }
        return tr("PDF 第 \(pageIndex + 1) 页")
    }
}

/// One etymology kept with a word. The link is a string so the file stays plain JSON.
struct StoredEtymology: Codable, Equatable, Sendable {
    let text: String
    let source: String
    let link: String?

    init(text: String, source: String, link: String?) {
        self.text = text
        self.source = source
        self.link = link
    }

    init(_ entry: EtymologyEntry) {
        self.init(text: entry.text, source: entry.source, link: entry.link?.absoluteString)
    }

    var isWiktionary: Bool { source == WiktionaryEtymology.sourceLabel }
}

/// A word or short phrase the reader looked up, once per word however often it was looked up.
struct VocabularyEntry: Codable, Equatable, Identifiable, Sendable {
    static let maxContexts = 3

    let id: UUID
    /// Lowercased, single-spaced headword; one entry per key.
    let key: String
    /// The headword as the dictionary answered it.
    var term: String
    var definition: String
    var definitionSource: String
    var etymologies: [StoredEtymology]
    /// Newest first, at most `maxContexts`, one per sentence.
    var contexts: [WordContext]
    var lookupCount: Int
    let firstLookedUpAt: Date
    var lastLookedUpAt: Date
    /// When Wiktionary was last asked for this word, found or not, so an export does not ask again.
    var wiktionaryCheckedAt: Date?

    var hasWiktionaryEtymology: Bool { etymologies.contains(where: \.isWiktionary) }

    func appears(in fingerprint: String) -> Bool {
        contexts.contains { $0.documentFingerprint == fingerprint }
    }
}

/// Which looked-up terms are worth keeping, and under what key.
enum VocabularyKey {
    static let maxWords = 4

    /// A lowercased, single-spaced key for a word or a phrase of up to four words, or nil
    /// for anything else (sentences, formulas, identifiers, numbers).
    static func normalize(_ term: String) -> String? {
        let words = term.split(whereSeparator: { $0.isWhitespace })
        guard !words.isEmpty, words.count <= maxWords else { return nil }
        let joined = words.joined(separator: " ")
        guard WiktionaryEtymology.isQueryable(joined) else { return nil }
        return joined.lowercased()
    }
}

// MARK: - Sentence around a word

enum VocabularyContext {
    static let maxSentenceLength = 320

    /// The sentence around `range` in a page's text: back to the previous full stop,
    /// question or exclamation mark (or a blank line), forward to the next one. Used when
    /// the column-aware sentence finder cannot place the selection.
    static func sentence(in text: String, around range: NSRange) -> String {
        let source = text as NSString
        guard range.location != NSNotFound, range.location <= source.length else { return "" }
        let anchor = NSRange(location: range.location, length: min(range.length, source.length - range.location))
        var start = anchor.location
        while start > 0 {
            if isBoundary(source, endingAt: start - 1) { break }
            start -= 1
        }
        var end = NSMaxRange(anchor)
        while end < source.length {
            let character = source.character(at: end)
            end += 1
            if isTerminator(character) {
                // Keep a closing quote or bracket with its sentence.
                var after = end
                while after < source.length, isCloser(source.character(at: after)) { after += 1 }
                if after >= source.length || isWideStop(character) || isSpace(source.character(at: after)) {
                    end = after
                    break
                }
            }
            if isParagraphBreak(source, at: end - 1) { end -= 1; break }
        }
        return clean(source.substring(with: NSRange(location: start, length: end - start)),
                     focus: source.substring(with: anchor), keepingAround: anchor.location - start)
    }

    /// One line: hyphenation at line ends undone, whitespace collapsed, long sentences
    /// trimmed around the word with an ellipsis.
    static func clean(_ text: String, focus: String? = nil, keepingAround offset: Int? = nil) -> String {
        var joined = text.replacingOccurrences(of: #"(\p{Ll})[-\x{2010}\x{2011}\x{AD}][ \t]*\R\s*(\p{Ll})"#,
                                               with: "$1$2", options: .regularExpression)
        joined = joined.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        guard joined.count > maxSentenceLength else { return joined }
        let characters = Array(joined)
        var focusOffset = offset ?? 0
        if let focus, !focus.isEmpty, let found = joined.range(of: focus, options: .caseInsensitive) {
            focusOffset = joined.distance(from: joined.startIndex, to: found.lowerBound)
        }
        let center = min(max(focusOffset, 0), characters.count - 1)
        var lower = max(0, center - maxSentenceLength / 2)
        let upper = min(characters.count, lower + maxSentenceLength)
        lower = max(0, upper - maxSentenceLength)
        let slice = String(characters[lower..<upper]).trimmingCharacters(in: .whitespaces)
        return (lower > 0 ? "…" : "") + slice + (upper < characters.count ? "…" : "")
    }

    private static func isTerminator(_ c: unichar) -> Bool { c == 0x2E || c == 0x21 || c == 0x3F || isWideStop(c) }
    /// 。｡！？, after which Chinese and Japanese put no space.
    private static func isWideStop(_ c: unichar) -> Bool { [0x3002, 0xFF61, 0xFF01, 0xFF1F].contains(c) }
    private static func isSpace(_ c: unichar) -> Bool {
        c == 0x20 || c == 0x0A || c == 0x0D || c == 0x09 || c == 0xA0
    }
    private static func isCloser(_ c: unichar) -> Bool {
        [0x22, 0x27, 0x29, 0x5D, 0x201D, 0x2019, 0x300D, 0x300F, 0xFF63, 0xFF09].contains(c)
    }

    private static func isParagraphBreak(_ s: NSString, at index: Int) -> Bool {
        if s.character(at: index) == 0x2029 { return true }
        guard index + 1 < s.length else { return false }
        return s.character(at: index) == 0x0A && s.character(at: index + 1) == 0x0A
    }

    /// True when the character at `index` ends the sentence before the word.
    private static func isBoundary(_ s: NSString, endingAt index: Int) -> Bool {
        let c = s.character(at: index)
        // The end of a block on a recognized page (`ReadingOrder`).
        if c == 0x2029 { return true }
        if c == 0x0A, index > 0, s.character(at: index - 1) == 0x0A { return true }
        var stop = index
        while stop > 0, isCloser(s.character(at: stop)) { stop -= 1 }
        if isWideStop(s.character(at: stop)) { return index + 1 >= s.length || !isCloser(s.character(at: index + 1)) }
        guard isSpace(c), index > 0 else { return false }
        var back = index - 1
        while back > 0, isCloser(s.character(at: back)) { back -= 1 }
        return isTerminator(s.character(at: back))
    }
}

// MARK: - Store

/// The words the reader looked up, and the terms fixed for a book (`Glossary`), kept in
/// `vocabulary.json` next to the notes. Nothing here leaves the Mac unless the reader exports it.
///
/// Every change goes into the journal beside it at once, one line that is quick to write, so no word
/// is lost when the app crashes. The whole file, slow to write once there are thousands of words, is
/// written away from the main thread after a quiet while, and when the app quits.
@MainActor
final class VocabularyStore {
    nonisolated static let currentVersion = 1

    private struct Payload: Codable, Sendable {
        var version: Int = VocabularyStore.currentVersion
        var entries: [VocabularyEntry]
        /// Left out while there are none. Earlier versions have none and pass over them.
        var terms: [GlossaryTerm]?
    }

    let storageURL: URL
    /// How long after the last change the whole file is written. With 0 each change writes it at once.
    var debounceInterval: TimeInterval
    private(set) var entries: [VocabularyEntry] = []
    /// The glossaries of all books together.
    private(set) var terms: [GlossaryTerm] = []
    private(set) var loadFailed = false
    /// How often the whole file was written.
    private(set) var writeCount = 0
    private let journal: VocabularyJournal
    /// Writes the whole file, one at a time, so that an older one never lands on a newer one.
    private let writer = DispatchQueue(label: "DDReader.vocabulary", qos: .utility)
    private var pendingSave: DispatchWorkItem?
    /// True while something is not in the whole file yet.
    private var isDirty = false
    /// Counts the changes and the whole files written, to tell whether one still holds everything.
    private var changeCount = 0
    private var saveCount = 0
    private var observers: [@MainActor () -> Void] = []
    var onBeforeWrite: (() -> Void)?
    var shouldAllowWrite: (() -> Bool)?

    /// Told after a word was added, changed or removed.
    func addObserver(_ observer: @escaping @MainActor () -> Void) { observers.append(observer) }

    static func defaultStorageURL(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let custom = environment["DDREADER_VOCABULARY_PATH"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !custom.isEmpty {
            return URL(fileURLWithPath: custom)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("DDReader/vocabulary.json")
    }

    init(storageURL: URL, debounceInterval: TimeInterval = 20) {
        self.storageURL = storageURL
        journal = VocabularyJournal(beside: storageURL)
        self.debounceInterval = debounceInterval
    }

    func load() {
        pendingSave?.cancel()
        pendingSave = nil
        loadFailed = false
        isDirty = false
        saveCount += 1
        loadWholeFile()
        // What the last run did not get to write whole, because it crashed.
        let canWrite = shouldAllowWrite?() ?? true
        if canWrite {
            journal.mend()
        }
        if journal.length > 0 {
            VocabularyChange.replay(journal.changes(), entries: &entries, terms: &terms)
            if canWrite {
                isDirty = true
                planWholeSave()
            }
        }
        observers.forEach { $0() }
    }

    private func loadWholeFile() {
        guard let data = try? Data(contentsOf: storageURL) else {
            entries = []
            terms = []
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let payload = try? decoder.decode(Payload.self, from: data), payload.version == Self.currentVersion {
            entries = payload.entries
            terms = payload.terms ?? []
        } else {
            // Keep the unreadable file aside rather than writing over it.
            let backup = storageURL.deletingPathExtension()
                .appendingPathExtension("unreadable-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: storageURL, to: backup)
            entries = []
            terms = []
            loadFailed = true
        }
    }

    func entry(forKey key: String) -> VocabularyEntry? {
        entries.first { $0.key == key }
    }

    /// Newest lookups first.
    func sortedEntries(in fingerprint: String? = nil) -> [VocabularyEntry] {
        entries
            .filter { fingerprint == nil || $0.appears(in: fingerprint!) }
            .sorted { $0.lastLookedUpAt != $1.lastLookedUpAt ? $0.lastLookedUpAt > $1.lastLookedUpAt : $0.key < $1.key }
    }

    /// Records a successful lookup. A term that is not a word or short phrase is ignored.
    @discardableResult
    func record(term: String, definition: String, source: String, context: WordContext) -> VocabularyEntry? {
        guard let key = VocabularyKey.normalize(term) else { return nil }
        let display = term.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        let definition = definition.trimmingCharacters(in: .whitespacesAndNewlines)
        if let index = entries.firstIndex(where: { $0.key == key }) {
            var entry = entries[index]
            entry.term = display
            if !definition.isEmpty {
                entry.definition = definition
                entry.definitionSource = source
            }
            entry.contexts.removeAll { $0.sentence == context.sentence && $0.documentFingerprint == context.documentFingerprint }
            entry.contexts.insert(context, at: 0)
            if entry.contexts.count > VocabularyEntry.maxContexts {
                entry.contexts.removeLast(entry.contexts.count - VocabularyEntry.maxContexts)
            }
            entry.lookupCount += 1
            entry.lastLookedUpAt = max(entry.lastLookedUpAt, context.lookedUpAt)
            entries[index] = entry
        } else {
            entries.append(VocabularyEntry(id: UUID(), key: key, term: display, definition: definition,
                                           definitionSource: source, etymologies: [], contexts: [context],
                                           lookupCount: 1, firstLookedUpAt: context.lookedUpAt,
                                           lastLookedUpAt: context.lookedUpAt, wiktionaryCheckedAt: nil))
        }
        let kept = entry(forKey: key)
        keep(VocabularyChange(word: kept))
        return kept
    }

    /// Adds or replaces an etymology on a word that was already recorded; one per source.
    func attachEtymology(term: String, entries newEntries: [EtymologyEntry]) {
        guard let key = VocabularyKey.normalize(term),
              let index = entries.firstIndex(where: { $0.key == key }), !newEntries.isEmpty else { return }
        for item in newEntries {
            let stored = StoredEtymology(item)
            guard !stored.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            if let existing = entries[index].etymologies.firstIndex(where: { $0.source == stored.source }) {
                entries[index].etymologies[existing] = stored
            } else {
                entries[index].etymologies.append(stored)
            }
            if stored.isWiktionary { entries[index].wiktionaryCheckedAt = Date() }
        }
        keep(VocabularyChange(word: entries[index]))
    }

    /// Notes that Wiktionary was asked and had nothing, so later exports skip the word.
    func markWiktionaryChecked(key: String, at date: Date = Date()) {
        guard let index = entries.firstIndex(where: { $0.key == key }) else { return }
        entries[index].wiktionaryCheckedAt = date
        keep(VocabularyChange(word: entries[index]))
    }

    func remove(key: String) {
        entries.removeAll { $0.key == key }
        keep(VocabularyChange(removedWord: key))
    }

    /// Brings back a word that was just removed, unless it was looked up again meanwhile.
    func restore(_ entry: VocabularyEntry) {
        guard self.entry(forKey: entry.key) == nil else { return }
        entries.append(entry)
        keep(VocabularyChange(word: entry))
    }

    func removeAll() {
        entries = []
        keep(VocabularyChange(removedAllWords: true))
        // The words are not to stay behind in either file.
        flush()
    }

    // MARK: The glossary of a book

    /// The terms of a book, in the order of the alphabet. `books` is the open file first and then the
    /// earlier versions whose notes were taken over; what the open file says goes before them.
    func terms(in books: [String]) -> [GlossaryTerm] {
        var seen: Set<String> = []
        var found: [GlossaryTerm] = []
        for book in books {
            for term in terms where term.documentFingerprint == book && seen.insert(term.target + "\n" + term.key).inserted {
                found.append(term)
            }
        }
        return found.sorted { $0.key != $1.key ? $0.key < $1.key : $0.target < $1.target }
    }

    /// Fixes how a term of a book is translated, in place of what was fixed for it before.
    @discardableResult
    func fixTerm(_ term: String, as translation: String, target: String, book: String, title: String,
                 at date: Date = Date()) -> GlossaryTerm? {
        let translation = Glossary.oneLine(translation)
        guard let key = Glossary.key(term), !translation.isEmpty else { return nil }
        if let index = terms.firstIndex(where: { $0.documentFingerprint == book && $0.key == key && $0.target == target }) {
            guard terms[index].translation != translation else { return terms[index] }
            terms[index].translation = translation
            terms[index].updatedAt = date
            keep(VocabularyChange(term: terms[index]))
            return terms[index]
        }
        let new = GlossaryTerm(id: UUID(), documentFingerprint: book, bookTitle: title, key: key, term: Glossary.clean(term),
                               translation: translation, target: target, createdAt: date, updatedAt: date)
        terms.append(new)
        keep(VocabularyChange(term: new))
        return new
    }

    func removeTerm(id: UUID) {
        guard terms.contains(where: { $0.id == id }) else { return }
        terms.removeAll { $0.id == id }
        keep(VocabularyChange(removedTerm: id))
    }

    /// Brings back a term that was just removed, unless it was fixed again meanwhile.
    func restoreTerm(_ term: GlossaryTerm) {
        guard !terms.contains(where: { $0.documentFingerprint == term.documentFingerprint && $0.key == term.key
            && $0.target == term.target }) else { return }
        terms.append(term)
        keep(VocabularyChange(term: term))
    }

    /// Keeps a change: in the journal now, in the whole file later.
    private func keep(_ change: VocabularyChange) {
        guard shouldAllowWrite?() ?? true else { return }
        defer { observers.forEach { $0() } }
        onBeforeWrite?()
        isDirty = true
        changeCount += 1
        guard debounceInterval > 0 else {
            saveNow()
            return
        }
        do {
            try journal.append(change)
            planWholeSave()
        } catch {
            // No journal to rely on, so the whole file does not wait.
            saveInBackground()
        }
    }

    private func planWholeSave() {
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.saveInBackground() }
        }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + debounceInterval, execute: work)
    }

    private var payload: Payload { Payload(entries: entries, terms: terms.isEmpty ? nil : terms) }

    private func saveInBackground() {
        pendingSave?.cancel()
        pendingSave = nil
        guard shouldAllowWrite?() ?? true else { return }
        onBeforeWrite?()
        saveCount += 1
        let save = saveCount, changes = changeCount, covered = journal.length
        let payload = payload, url = storageURL
        writer.async { [weak self] in
            let written = Self.write(payload, to: url)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    // A later save, or loading again, took care of the journal already.
                    guard let self, written, save == self.saveCount else { return }
                    self.writeCount += 1
                    self.journal.drop(first: covered)
                    if changes == self.changeCount { self.isDirty = false }
                }
            }
        }
    }

    /// Writes the whole file now when something is not in it yet: before quitting, for one.
    func flush() {
        guard isDirty else { return }
        saveNow()
    }

    func drainWriter() {
        writer.sync {}
    }

    @discardableResult
    func saveNow() -> Bool {
        pendingSave?.cancel()
        pendingSave = nil
        guard shouldAllowWrite?() ?? true else { return false }
        onBeforeWrite?()
        saveCount += 1
        let payload = payload, url = storageURL
        // After one that is being written in the background, which is older.
        guard writer.sync(execute: { Self.write(payload, to: url) }) else { return false }
        writeCount += 1
        journal.drop(first: journal.length)
        isDirty = false
        return true
    }

    private nonisolated static func write(_ payload: Payload, to url: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(payload).write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    nonisolated static func materializedSnapshotData(from storageURL: URL) -> (data: Data, wordCount: Int, termCount: Int)? {
        let fm = FileManager.default
        let wholeFileData = fm.fileExists(atPath: storageURL.path) ? try? Data(contentsOf: storageURL) : nil
        let journalURL = VocabularyJournal(beside: storageURL).url
        let journalData = fm.fileExists(atPath: journalURL.path) ? try? Data(contentsOf: journalURL) : nil
        return materializedSnapshotData(wholeFileData: wholeFileData, journalData: journalData)
    }

    nonisolated static func materializedSnapshotData(wholeFileData: Data?, journalData: Data?) -> (data: Data, wordCount: Int, termCount: Int)? {
        let hasWhole = wholeFileData != nil
        let hasJournal = journalData != nil
        guard hasWhole || hasJournal else { return nil }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        var entries: [VocabularyEntry] = []
        var terms: [GlossaryTerm] = []
        if let wholeFileData {
            guard let payload = try? decoder.decode(Payload.self, from: wholeFileData),
                  payload.version == currentVersion else {
                return nil
            }
            entries = payload.entries
            terms = payload.terms ?? []
        }

        if let journalData, !journalData.isEmpty {
            let changes = journalData.split(separator: 0x0A).compactMap {
                try? decoder.decode(VocabularyChange.self, from: Data($0))
            }
            VocabularyChange.replay(changes, entries: &entries, terms: &terms)
        }

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let payload = Payload(version: currentVersion, entries: entries, terms: terms.isEmpty ? nil : terms)
        guard let data = try? encoder.encode(payload) else { return nil }
        return (data, entries.count, terms.count)
    }
}

// MARK: - Filling in etymologies before an export

/// Asks Wiktionary for the etymology of words that have none from it yet. Only runs when
/// the reader has switched on Wiktionary etymology; one word at a time, at most `limit`.
@MainActor
struct VocabularyEtymologyFiller {
    struct Outcome: Equatable, Sendable {
        var found = 0
        var missing = 0
        var failed = 0
        var skipped = 0
    }

    let service: any EtymologyService
    var limit = 60

    /// Words that still need asking: no Wiktionary etymology and never asked.
    static func candidates(_ entries: [VocabularyEntry]) -> [VocabularyEntry] {
        entries.filter { !$0.hasWiktionaryEtymology && $0.wiktionaryCheckedAt == nil
            && WiktionaryEtymology.isQueryable($0.term) }
    }

    func fill(_ entries: [VocabularyEntry], in store: VocabularyStore,
              progress: ((Int, Int) -> Void)? = nil) async -> Outcome {
        let pending = Self.candidates(entries)
        var outcome = Outcome()
        outcome.skipped = max(0, pending.count - limit)
        let batch = Array(pending.prefix(limit))
        for (position, entry) in batch.enumerated() {
            if Task.isCancelled { break }
            progress?(position + 1, batch.count)
            do {
                switch try await service.etymology(for: entry.term) {
                case let .found(found):
                    store.attachEtymology(term: entry.term, entries: [found])
                    outcome.found += 1
                case .missing:
                    store.markWiktionaryChecked(key: entry.key)
                    outcome.missing += 1
                }
            } catch {
                // Not marked: a later export tries again.
                outcome.failed += 1
            }
        }
        return outcome
    }
}
