import AppKit
import PDFKit

/// Connects the assistant to the open book, the notes and the exports DD Reader already has.
@MainActor
final class AssistantBridge: AssistantHosting {
    private let activeReader: @MainActor () -> Reader
    private let openReaders: @MainActor () -> [Reader]
    private var pinnedFingerprint: String?
    private var reader: Reader {
        if let fp = pinnedFingerprint,
           let pinned = openReaders().first(where: { $0.currentFingerprint == fp && $0.view.document != nil }) {
            return pinned
        }
        return activeReader()
    }
    private let notes: NoteStore
    private let history: ReadingHistory
    private let vocabulary: VocabularyStore
    private let obsidian: ObsidianExportController
    private let anki: AnkiExportController
    private let annotatedPDF: AnnotatedPDFExportController
    private let obsidianSettings: ObsidianExportSettingsStore
    private let ankiSettings: AnkiExportSettingsStore
    /// Lets the notes sidebar store what is being typed before notes are read or written.
    var beforeNotes: (() -> Void)?
    var library: LibraryStore?
    /// The library covers the page, so what is said now is not about the book under it.
    var libraryIsShown: () -> Bool = { false }
    /// Opens a file of the library. False when it is not open afterwards.
    /// Opens a file and calls back once it is on screen, which can be after a long file was read.
    /// False when it is neither open nor on its way.
    var onOpenBook: ((LibraryItem, _ then: @escaping @MainActor () -> Void) -> Bool)?
    var onShowLibrary: (() -> Void)?

    private struct WrittenFile {
        let url: URL
        /// Nil when the export made the file.
        let before: Data?
        let after: Data
    }
    private var written: [UUID: WrittenFile] = [:]
    private var deleted: [UUID: [(note: ReadingNote, index: Int)]] = [:]

    convenience init(reader: Reader, notes: NoteStore, history: ReadingHistory, vocabulary: VocabularyStore,
                     obsidian: ObsidianExportController, anki: AnkiExportController, annotatedPDF: AnnotatedPDFExportController,
                     obsidianSettings: ObsidianExportSettingsStore = .shared, ankiSettings: AnkiExportSettingsStore = .shared) {
        self.init(reader: { reader }, notes: notes, history: history, vocabulary: vocabulary,
                  obsidian: obsidian, anki: anki, annotatedPDF: annotatedPDF,
                  obsidianSettings: obsidianSettings, ankiSettings: ankiSettings)
    }

    init(reader: @escaping @MainActor () -> Reader,
         allReaders: (@MainActor () -> [Reader])? = nil,
         notes: NoteStore, history: ReadingHistory, vocabulary: VocabularyStore,
         obsidian: ObsidianExportController, anki: AnkiExportController, annotatedPDF: AnnotatedPDFExportController,
         obsidianSettings: ObsidianExportSettingsStore = .shared, ankiSettings: AnkiExportSettingsStore = .shared) {
        self.activeReader = reader
        self.openReaders = allReaders ?? { [reader()] }
        self.notes = notes
        self.history = history
        self.vocabulary = vocabulary
        self.obsidian = obsidian
        self.anki = anki
        self.annotatedPDF = annotatedPDF
        self.obsidianSettings = obsidianSettings
        self.ankiSettings = ankiSettings
    }

    // MARK: Reading

    var book: AssistantBook? {
        guard !libraryIsShown(), let document = reader.view.document, let fingerprint = reader.currentFingerprint else { return nil }
        return AssistantBook(fingerprint: fingerprint,
                             title: NotionNoteSendPayload.strippedBookName(from: reader.currentDisplayName),
                             currentPage: max(1, reader.pageNumber), pageCount: document.pageCount)
    }

    var activeBookFingerprint: String? {
        guard !libraryIsShown() else { return nil }
        let current = activeReader()
        guard current.view.document != nil else { return nil }
        return current.currentFingerprint
    }

    func isBookStillOpen(_ fingerprint: String) -> Bool {
        guard !libraryIsShown() else { return false }
        return openReaders().contains { $0.currentFingerprint == fingerprint && $0.view.document != nil }
    }

    func pinBook(_ fingerprint: String?) {
        pinnedFingerprint = fingerprint
    }

    var selection: SelectionSnapshot? {
        guard !libraryIsShown(), let text = reader.view.currentSelection?.string,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return reader.currentSelectionSnapshot()
    }

    func pageText(_ page: Int) -> String {
        guard let document = reader.view.document, page >= 1, page <= document.pageCount,
              let found = document.page(at: page - 1), reader.hasTextLayer(found) else { return "" }
        return PageReading.of(found)?.plain ?? ScanText.cleaned(found.string ?? "")
    }

    func isRecognized(_ page: Int) -> Bool {
        guard let document = reader.view.document, page >= 1, page <= document.pageCount else { return false }
        return document.page(at: page - 1).map(reader.scans.isRecognized) == true
    }

    var unreadScans: Int {
        guard let document = reader.view.document else { return 0 }
        return (0..<document.pageCount).filter { document.page(at: $0).map(reader.scans.isUnread) == true }.count
    }

    var textRevision: Int { reader.scans.revision }

    func noteRefs() -> [AssistantNoteRef] {
        beforeNotes?()
        let here = libraryIsShown() ? [] : reader.currentFingerprint.map { notes.notes(for: $0) } ?? []
        let known = Set(here.map(\.id))
        let open = libraryIsShown() ? nil : reader.currentFingerprint
        var refs: [(ref: AssistantNoteRef, at: Date)] = (here + notes.notes.filter { !known.contains($0.id) }).map { note in
            (ref: AssistantNoteRef(id: note.id, book: NotionNoteSendPayload.strippedBookName(from: note.documentTitle),
                                   sameBook: known.contains(note.id), page: note.source.pageIndex + 1,
                                   quote: note.source.normalizedQuote, thought: note.thought,
                                   fingerprint: note.documentFingerprint,
                                   recognized: note.source.isRecognized), at: note.updatedAt)
        }
        for item in notes.writtenPageItems {
            let name = notes.documents[item.documentFingerprint]?.displayName ?? tr("未命名文档")
            let ref = AssistantNoteRef(id: item.id, book: NotionNoteSendPayload.strippedBookName(from: name),
                                       sameBook: item.documentFingerprint == open, page: item.pageIndex + 1, quote: "",
                                       thought: item.text, fingerprint: item.documentFingerprint, kind: item.kind)
            refs.append((ref: ref, at: item.updatedAt))
        }
        return refs.sorted { $0.ref.sameBook != $1.ref.sameBook ? $0.ref.sameBook : $0.at > $1.at }.map(\.ref)
    }

    func progressLines() -> [String] { ReadingProgressMemory.lines(history.records, limit: 6) }

    func libraryBooks() -> [AssistantLibraryBook] {
        guard let library else { return [] }
        var counts: [String: Int] = [:]
        for note in notes.notes { counts[note.documentFingerprint, default: 0] += 1 }
        for item in notes.writtenPageItems { counts[item.documentFingerprint, default: 0] += 1 }
        return library.items.sorted { $0.lastTouched > $1.lastTouched }.map { item in
            AssistantLibraryBook(
                id: item.id, fingerprint: item.fingerprint, title: item.shownTitle, authors: item.authorLine,
                year: item.shownYear, kind: item.shownKind.title,
                page: item.progress == .unread ? nil : item.page.map { $0 + 1 }, pageCount: item.pageCount,
                finished: item.progress == .finished, notes: counts[item.fingerprint] ?? 0,
                collections: item.collections, opening: item.text ?? "")
        }
    }

    // MARK: Moving through the book

    @discardableResult
    func openBook(_ fingerprint: String, page: Int?, quote: String?) -> Bool {
        openBook(fingerprint) { [weak self] in
            if let page { self?.visit(page: page, quote: quote) }
        }
    }

    @discardableResult
    func openBook(of note: AssistantNoteRef) -> Bool {
        openBook(note.fingerprint) { [weak self] in self?.visitNote(note) }
    }

    /// `then` runs only when that very book is open: the reader may have picked another file for it.
    private func openBook(_ fingerprint: String, then: @escaping @MainActor () -> Void) -> Bool {
        guard let item = library?.item(fingerprint: fingerprint), let onOpenBook else { return false }
        return onOpenBook(item) { [weak self] in
            if self?.reader.currentFingerprint == fingerprint { then() }
        }
    }

    func showLibrary() { onShowLibrary?() }

    /// Moving takes the keyboard to the page; the reader is still typing here, so it comes back.
    private func keepingFocus(_ body: () -> Void) {
        let typing = reader.view.window?.firstResponder as? AssistantInputView
        body()
        if let typing { typing.window?.makeFirstResponder(typing) }
    }

    @discardableResult
    func visit(page: Int, quote: String?) -> Bool {
        guard let document = reader.view.document, page >= 1, page <= document.pageCount else { return false }
        if let quote, let place = find(quote, near: page - 1, in: document) {
            let regions = place.selection.selectionsByLine().compactMap { $0.pages.first == nil ? nil : $0.bounds(for: place.page) }
                .filter { !$0.isNull && !$0.isEmpty }
            let whole = regions.reduce(CGRect.null) { $0.union($1) }
            if !whole.isNull {
                keepingFocus {
                    reader.navigation.visitRegion(page: place.page, rect: whole, emphasisRegions: [
                        NoteEmphasisRegion(pageIndex: document.index(for: place.page), lineRects: regions)
                    ])
                }
                return true
            }
        }
        keepingFocus { reader.jump("\(page)") }
        return true
    }

    @discardableResult
    func visitNote(_ note: AssistantNoteRef) -> Bool {
        guard note.kind != nil else { return visit(page: note.page, quote: note.quote) }
        var found = false
        keepingFocus { found = reader.jumpToPageItem(id: note.id) }
        return found
    }

    func goBack() {
        keepingFocus { reader.navigation.travel(back: true) }
    }

    /// Looks for a quote on a page and the ones beside it.
    private func find(_ quote: String, near index: Int, in document: PDFDocument) -> (page: PDFPage, selection: PDFSelection)? {
        for candidate in [index, index + 1, index - 1] where candidate >= 0 && candidate < document.pageCount {
            guard let page = document.page(at: candidate), reader.hasTextLayer(page), let text = page.string else { continue }
            if let recognized = PageReading.of(page) {
                if let range = AssistantQuote.range(of: quote, in: recognized.text),
                   let selection = recognized.selection(range, on: page) { return (page, selection) }
                continue
            }
            guard let range = AssistantQuote.range(of: quote, in: ScanText.unified(text)),
                  let selection = page.selection(for: range) else { continue }
            return (page, selection)
        }
        return nil
    }

    // MARK: Notes

    func locate(quote: String, page: Int) -> (source: SelectionSnapshot?, found: Bool) {
        guard let document = reader.view.document else { return (nil, false) }
        let index = min(max(0, page - 1), document.pageCount - 1)
        if !quote.isEmpty, let place = find(quote, near: index, in: document),
           let source = reader.snapshot(of: place.selection) {
            return (source, true)
        }
        return (reader.pageOpeningSnapshot(pageIndex: index), false)
    }

    func save(_ text: String, at source: SelectionSnapshot, mark: Bool) -> (note: UUID, highlight: UUID?)? {
        beforeNotes?()
        // Saving a note clears the draft kept for the same place; one the reader is writing must stay.
        let draft = reader.draft(for: source)
        guard let note = reader.saveNote(from: source, thought: text, translation: nil, translationSource: nil) else { return nil }
        if let draft {
            reader.updateDraft(for: source, thought: draft.thought, includeTranslation: draft.includeTranslation,
                               translation: draft.translation)
        }
        return (note.id, mark ? highlight(source, color: .yellow) : nil)
    }

    func highlight(_ source: SelectionSnapshot, color: MarkColor) -> UUID? {
        guard let fingerprint = reader.currentFingerprint, let document = reader.view.document,
              !notes.hasHighlight(documentFingerprint: fingerprint, anchorKey: source.anchorKey) else { return nil }
        let highlight = notes.addHighlight(
            documentFingerprint: fingerprint, displayName: reader.currentDisplayName, pageCount: document.pageCount,
            lastPath: reader.currentURL?.standardizedFileURL.path ?? "", source: source, colorName: color.rawValue)
        if !reader.hasSyncedHighlight(highlight.id) {
            HighlightRenderer.apply(highlight, to: document)
        }
        return highlight.id
    }

    func remove(notes ids: [UUID], highlights: [UUID]) {
        beforeNotes?()
        for id in ids { notes.deleteNote(id: id) }
        notes.removeHighlights(ids: highlights)
        if let document = reader.view.document {
            for id in highlights { HighlightRenderer.remove(highlightID: id, from: document) }
        }
    }

    private func note(_ id: UUID) -> ReadingNote? { notes.notes.first { $0.id == id } }

    func noteText(_ id: UUID) -> String? { note(id)?.thought }

    func setNoteText(_ id: UUID, _ text: String) {
        beforeNotes?()
        notes.updateNoteThought(id: id, thought: text)
    }

    func deleteNotes(_ ids: [UUID], for action: UUID) {
        beforeNotes?()
        deleted[action] = ids.compactMap { notes.deleteNote(id: $0) }
    }

    func canRestoreNotes(for action: UUID) -> Bool { deleted[action]?.isEmpty == false }

    func restoreNotes(for action: UUID) {
        // Last deleted first, so every note gets its old place back.
        for entry in (deleted.removeValue(forKey: action) ?? []).reversed() {
            notes.restoreNote(entry.note, at: entry.index)
        }
    }

    // MARK: Exports

    private func obsidianBook() -> NoteExportBook? {
        guard let fingerprint = reader.currentFingerprint else { return nil }
        beforeNotes?()
        let pages = Set(notes.notes(for: fingerprint).map(\.source.pageIndex))
        return notes.exportBook(for: fingerprint, pageLayouts: reader.columnLayouts(forPageIndices: pages))
    }

    private func ankiEntries() -> [VocabularyEntry] {
        guard let fingerprint = reader.currentFingerprint else { return [] }
        vocabulary.flush()
        return vocabulary.sortedEntries(in: fingerprint)
    }

    func exportPlan(_ target: AssistantExportTarget) -> Result<AssistantExportPlan, AssistantProblem> {
        switch target {
        case .obsidian:
            guard let book = obsidianBook() else { return .failure(AssistantProblem(tr("这本书还没有笔记，没有可以导出的。"))) }
            let settings = obsidianSettings.settings
            let count = book.notes.count + book.writtenPageItems.count
            guard let folder = settings.folderURL else {
                return .success(AssistantExportPlan(target: target, file: "", count: count, newCount: nil, updates: false, needsFolder: true))
            }
            let place = try? ObsidianExporter(settings: settings).destination(for: book, in: folder)
            let existing = place?.1
            let fresh = existing.map { text in
                book.notes.filter { !text.contains("^" + ObsidianMarkdown.blockID(for: $0)) }.count
            }
            let name = place?.0.lastPathComponent ?? ObsidianMarkdown.fileName(forTitle: book.title)
            return .success(AssistantExportPlan(target: target, file: settings.folderDisplayPrefix + name, count: count,
                                                newCount: fresh, updates: existing != nil, needsFolder: false))
        case .anki:
            let entries = ankiEntries()
            guard !entries.isEmpty else { return .failure(AssistantProblem(tr("这本书里还没有查过的词，没有生词卡可以导出。"))) }
            let name = AnkiExportSettings.fileName(forBook: book?.title ?? tr("未命名文档"), in: ankiSettings.settings.folderURL)
            let folder = ankiSettings.settings.folderURL
            let exists = folder.map { FileManager.default.fileExists(atPath: $0.appendingPathComponent(name).path) } ?? false
            return .success(AssistantExportPlan(target: target, file: name, count: entries.count, newCount: nil,
                                                updates: exists, needsFolder: folder == nil))
        case .pdf:
            let count = reader.annotatedExportPlan().marks.count
            guard count > 0 else { return .failure(AssistantProblem(tr("这本书还没有标记或笔记，没有可以导出的。"))) }
            return .success(AssistantExportPlan(target: target, file: "", count: count, newCount: nil, updates: false, needsFolder: false))
        }
    }

    func exportPreview(_ target: AssistantExportTarget) -> String {
        switch target {
        case .obsidian:
            guard let book = obsidianBook() else { return "" }
            let settings = obsidianSettings.settings
            let existing = settings.folderURL.flatMap { try? ObsidianExporter(settings: settings).destination(for: book, in: $0) }?.1
            return ObsidianMarkdown.document(existing: existing, book: book, includeTranslation: settings.includeTranslation)
        case .anki:
            return AnkiCards.file(entries: ankiEntries(), deckName: ankiSettings.settings.cleanDeckName)
        case .pdf:
            return ""
        }
    }

    func export(_ target: AssistantExportTarget, for action: UUID,
                done: @escaping @MainActor @Sendable (AssistantProblem?) -> Void) {
        do {
            switch target {
            case .obsidian:
                guard obsidianSettings.settings.vaultURL != nil else {
                    obsidian.chooseVault { [weak self] in self?.export(target, for: action, done: done) }
                    return
                }
                guard let book = obsidianBook(), let folder = obsidianSettings.settings.folderURL else {
                    done(AssistantProblem(tr("这本书还没有笔记，没有可以导出的。")))
                    return
                }
                let exporter = ObsidianExporter(settings: obsidianSettings.settings)
                let before = try exporter.destination(for: book, in: folder)
                let old = before.1 == nil ? nil : (try? Data(contentsOf: before.0))
                let result = try exporter.export(book)
                try keep(result.fileURL, before: old, for: action)
            case .anki:
                guard let folder = ankiSettings.settings.folderURL else {
                    anki.chooseFolder { [weak self] in self?.export(target, for: action, done: done) }
                    return
                }
                let name = AnkiExportSettings.fileName(forBook: book?.title ?? tr("未命名文档"), in: ankiSettings.settings.folderURL)
                let old = try? Data(contentsOf: folder.appendingPathComponent(name))
                let result = try AnkiExporter(settings: ankiSettings.settings).export(ankiEntries(), fileName: name)
                try keep(result.fileURL, before: old, for: action)
            case .pdf:
                annotatedPDF.export { done(nil) }
                return
            }
            done(nil)
        } catch {
            done(AssistantProblem(tr("没能导出：\(error.localizedDescription)")))
        }
    }

    private func keep(_ url: URL, before: Data?, for action: UUID) throws {
        written[action] = WrittenFile(url: url, before: before, after: try Data(contentsOf: url))
    }

    func canUndoExport(for action: UUID) -> Bool { written[action] != nil }

    func undoExport(for action: UUID) -> String? {
        guard let file = written[action] else { return tr("已经不能撤销了。") }
        guard let now = try? Data(contentsOf: file.url) else { return tr("文件已经不在原来的地方了。") }
        guard now == file.after else { return tr("导出以后文件又改过，没有动它。") }
        do {
            if let before = file.before {
                try before.write(to: file.url, options: .atomic)
            } else {
                try FileManager.default.trashItem(at: file.url, resultingItemURL: nil)
            }
        } catch {
            return tr("没能把文件放回去。")
        }
        written[action] = nil
        return nil
    }

    /// Shows an exported file in Finder.
    func reveal(_ action: UUID) {
        guard let url = written[action]?.url else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}
