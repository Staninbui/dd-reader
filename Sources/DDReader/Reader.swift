import PDFKit

enum NoteJumpOutcome: Equatable, Sendable {
    case jumpedOriginal(pageIndex: Int)
    case jumpedFallback(pageIndex: Int)
    case ambiguous([AnchorCandidate])
    case notFound
    case noDocument
}

struct PendingOldVersion: Equatable, Sendable {
    let sourceFingerprint: String
    let targetFingerprint: String
    let noteCount: Int
    let standaloneHighlightCount: Int
}

struct VersionAssociationSummary: Equatable, Sendable {
    let linkID: UUID
    let locatedCount: Int
    let ambiguousCount: Int
    let notFoundCount: Int
    let migratedHighlightCount: Int
    let unmigratedHighlightCount: Int
}

@MainActor
final class Reader: NSObject {
    enum OpenError: LocalizedError {
        case unreadable, locked, wrongPassword

        var errorDescription: String? {
            switch self {
            case .unreadable: tr("无法读取 PDF，请选择有效的本地 PDF 文件。")
            case .locked: tr("这个 PDF 有密码，要输入密码才能打开。")
            case .wrongPassword: tr("密码不对。")
            }
        }
    }

    let view = ReadingView(frame: NSRect(x: 0, y: 0, width: 900, height: 650))
    /// Text that PDFKit recognized on scanned pages, told apart from the text in the file.
    private(set) lazy var scans = ScannedPages(self)
    /// Set while the open file is one that asked for a password.
    private(set) var protection: PDFProtection?
    var fitsWidth = false
    let history: ReadingHistory?
    let notes: NoteStore?
    private(set) var currentURL: URL?
    private(set) var currentFingerprint: String?
    private(set) var currentRecordID: UUID?
    private(set) var lastResumeOutcome: ResumeOutcome = .fresh
    private(set) var pendingOldVersion: PendingOldVersion?
    private(set) var lastAssociationSummary: VersionAssociationSummary?
    var onDocumentStateChange: (() -> Void)?
    private var columnLayoutCache: [Int: PageColumnLayout] = [:]
    private var securityScopedURL: URL?
    var columns = ColumnReading()
    lazy var navigation = Navigation(self)
    lazy var search = DocumentSearch(self)
    lazy var wordMarks = WordMarks(self)

    enum Mode: Int { case normal, column, free }
    var mode: Mode = .normal {
        didSet { resetPreview() }
    }

    private(set) var previewResult: WordPreview?
    private(set) var previewMessage: String = ""
    private(set) var sentence: SentenceScope?
    private(set) var needsConfirmation = false
    /// True while the preview being shown comes from resting the pointer with the hover key.
    private(set) var previewingHover = false
    var onPreview: ((WordPreview?, String) -> Void)?
    var onColumnReadingChange: (() -> Void)?
    private weak var previewedSelection: PDFSelection?
    weak var querySelection: PDFSelection?
    private var noteObserverToken: UUID?
    private var syncedHighlights: [UUID: (kind: MarkKind, regions: [PageRegion])] = [:]
    private var syncedPageItems: [UUID: PageItem] = [:]

    func hasSyncedHighlight(_ id: UUID) -> Bool {
        syncedHighlights[id] != nil
    }

    /// The app has files read here before they open; see `BookOpening`.
    let fingerprints = FileFingerprints()

    init(history: ReadingHistory? = nil, notes: NoteStore? = nil) {
        self.history = history
        self.notes = notes
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(pageChanged),
                                               name: .PDFViewPageChanged, object: view)
        NotificationCenter.default.addObserver(self, selector: #selector(selectionChanged),
                                               name: .PDFViewSelectionChanged, object: view)
        view.reader = self
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.autoScales = false
        view.minScaleFactor = 0.05
        view.maxScaleFactor = 10
        history?.attach(to: self)
        noteObserverToken = notes?.addObserver { [weak self] in
            self?.syncAnnotationsFromStore()
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    func detachObservers() {
        NotificationCenter.default.removeObserver(self)
        if let token = noteObserverToken {
            notes?.removeObserver(token)
            noteObserverToken = nil
        }
        history?.detach(self)
        onDocumentStateChange = nil
        onPreview = nil
        noteSaved = nil
        onColumnReadingChange = nil
        view.onDrop = nil
        view.onPageLight = nil
        view.onOpenInOtherPane = nil
        view.paneUndoManager = nil
    }

    var pageNumber: Int {
        guard let document = view.document, let page = view.currentPage else { return 0 }
        return document.index(for: page) + 1
    }

    func clearCurrentRecordAssociation() {
        currentRecordID = nil
    }

    private func releaseSecurityScope() {
        if let scoped = securityScopedURL {
            scoped.stopAccessingSecurityScopedResource()
            securityScopedURL = nil
        }
    }

    @discardableResult
    func open(_ url: URL, relinking recordID: UUID? = nil, password: String? = nil,
              protection knownProtection: PDFProtection? = nil) throws -> ResumeOutcome {
        try openInternal(url, relinking: recordID, adoptSecurityScope: false, password: password,
                         knownProtection: knownProtection)
    }

    private func openInternal(_ url: URL, relinking recordID: UUID?, adoptSecurityScope: Bool,
                              password: String?, knownProtection: PDFProtection? = nil) throws -> ResumeOutcome {
        guard url.isFileURL, let pdf = PDFDocument(url: url) else { throw OpenError.unreadable }
        var protection: PDFProtection?
        if pdf.isLocked {
            if let password {
                guard pdf.unlock(withPassword: password), !pdf.isLocked else { throw OpenError.wrongPassword }
                protection = PDFProtection(pdf, password: password)
            } else if let knownProtection, knownProtection.unlock(pdf), !pdf.isLocked {
                protection = knownProtection
            } else {
                throw OpenError.locked
            }
        }
        // Before the first page is handed out: PDFKit asks it which class each field gets.
        let formDelegate = FormDocumentDelegate.attach(to: pdf)
        guard pdf.pageCount > 0, let first = pdf.page(at: 0) else { throw OpenError.unreadable }
        let fingerprint = try fingerprints.fingerprint(of: url)

        history?.flushCurrent()
        columns = ColumnReading()
        notes?.flushDrafts()
        finishPageItemEditing()
        finishFormEditing()
        lastFormField = nil
        pendingPageItem = nil
        cleanupTransientAnnotations()
        view.paneUndoManager?.removeAllActions()
        view.window?.undoManager?.removeAllActions(withTarget: self)
        (view.window as? ReadingWindow)?.removeUndoActions(withTarget: self)
        releaseSecurityScope()
        if adoptSecurityScope {
            securityScopedURL = url
        }

        (view.window as? ReadingWindow)?.cancelLookup()
        self.protection = protection
        scans.reset(to: PDFProtection.document(at: url, protection))
        formSession = formDelegate.map {
            let values = FormFilling.values(of: pdf)
            return FormSession(delegate: $0, original: values, saved: values)
        }
        dismissPreview()
        view.clearSelection()
        view.document = pdf
        view.updatePageLight()
        currentURL = url
        currentFingerprint = fingerprint
        currentRecordID = nil
        pendingOldVersion = nil
        lastAssociationSummary = nil
        columnLayoutCache.removeAll()
        search.reset()
        wordMarks.reset()
        navigation.reset()
        fitWidth()
        view.go(to: first)

        var previousFingerprint: String?
        if let history {
            let result = history.registerOpened(
                url: url, fingerprint: fingerprint, pageCount: pdf.pageCount,
                relinking: recordID, reader: self
            )
            currentRecordID = result.recordID
            lastResumeOutcome = result.outcome
            previousFingerprint = result.previousFingerprint
        } else {
            lastResumeOutcome = .fresh
        }

        if let notes {
            HighlightRenderer.applyAll(notes.highlights(for: fingerprint), store: notes,
                                       documentFingerprint: fingerprint, to: pdf)
            drawPageItems()
            recordSyncedSnapshot(for: fingerprint, in: notes)
            refreshPendingOldVersion(url: url, currentFingerprint: fingerprint,
                                     preferredPreviousFingerprint: previousFingerprint)
        }
        onDocumentStateChange?()
        return lastResumeOutcome
    }

    func setPendingOldVersionHint(_ previousFingerprint: String) {
        guard let url = currentURL, let fp = currentFingerprint else { return }
        refreshPendingOldVersion(url: url, currentFingerprint: fp, preferredPreviousFingerprint: previousFingerprint)
        onDocumentStateChange?()
    }

    private func refreshPendingOldVersion(url: URL, currentFingerprint: String, preferredPreviousFingerprint: String?) {
        guard let notes,
              let found = notes.findOldVersionCandidates(
                for: url, currentFingerprint: currentFingerprint,
                preferredPreviousFingerprint: preferredPreviousFingerprint
              ) else {
            pendingOldVersion = nil
            return
        }
        pendingOldVersion = PendingOldVersion(
            sourceFingerprint: found.sourceFingerprint,
            targetFingerprint: currentFingerprint,
            noteCount: found.noteCount,
            standaloneHighlightCount: found.standaloneHighlightCount
        )
    }

    func columnLayouts(forPageIndices indices: Set<Int>) -> [Int: PageColumnLayout] {
        guard let doc = view.document else { return [:] }
        var out: [Int: PageColumnLayout] = [:]
        for idx in indices {
            if let cached = columnLayoutCache[idx] {
                out[idx] = cached
            } else if idx >= 0 && idx < doc.pageCount, let page = doc.page(at: idx) {
                let layout = NoteOrdering.detectPageColumns(on: page, displayBox: view.displayBox)
                columnLayoutCache[idx] = layout
                out[idx] = layout
            }
        }
        return out
    }

    /// A scanned page got its text: what was worked out while it had none is worked out again.
    func textArrived(on page: PDFPage, at index: Int) {
        columnLayoutCache[index] = nil
        DocumentLanguageCache.shared.learned(from: page)
        wordMarks.textArrived(onPage: index)
    }

    func openRecent(_ record: ReadingRecord, password: String? = nil,
                    protection knownProtection: PDFProtection? = nil) throws -> OpenRecordOutcome {
        guard let history else { return .needsRelink(record: record, reason: .missingFile) }
        switch history.resolve(record) {
        case let .missing(rec):
            return .needsRelink(record: rec, reason: .missingFile)
        case let .authorizationFailed(rec):
            return .needsRelink(record: rec, reason: .authorizationFailed)
        case let .resolved(url, refreshedBookmark, securityScoped):
            do {
                let outcome = try openInternal(url, relinking: record.id, adoptSecurityScope: securityScoped,
                                               password: password, knownProtection: knownProtection)
                if let refreshedBookmark {
                    history.updateBookmark(for: record.id, url: url, bookmark: refreshedBookmark)
                }
                return .opened(outcome)
            } catch {
                if securityScoped { url.stopAccessingSecurityScopedResource() }
                throw error
            }
        }
    }

    var suppressSelectionNotifications = false

    @objc private func selectionChanged() {
        guard !suppressSelectionNotifications else { return }
        if previewResult != nil && (previewedSelection == nil || previewedSelection !== view.currentSelection) {
            dismissPreview()
        }
    }

    private var resizingViewport = false
    var isResizingViewport: Bool { resizingViewport }
    var navigatingSearch = false

    @objc private func pageChanged() {
        guard !resizingViewport, !navigatingSearch else { return }
        // PDFKit can repeat this notification while the preview bar lays out.
        if let sentence, sentence.page === view.currentPage { return }
        if let result = previewResult, let page = view.currentPage,
           let index = view.document?.index(for: page),
           result.lines.contains(where: { $0.pageIndex == index }) { return }
        if let page = view.currentPage, scans.owesWord(on: page) { return }
        resetPreview()
    }

    func restoreAfterSearch(selection: PDFSelection?, wasQuery: Bool, sentence: SentenceScope?, hadPreview: Bool) {
        guard let selection else {
            clearQuery()
            view.clearSelection()
            return
        }
        if hadPreview {
            if previewResult != nil, let current = view.currentSelection,
               current.string == selection.string, current.pages.first === selection.pages.first {
                return
            }
            apply(selection, scope: sentence, owned: wasQuery)
        } else {
            dismissPreview()
            view.currentSelection = selection
            querySelection = wasQuery ? view.currentSelection : nil
        }
    }

    private func resetPreview() {
        if let previewedSelection, previewedSelection === view.currentSelection { view.clearSelection() }
        dismissPreview()
    }

    /// Where a press found no word, so that the card saying so opens there.
    private(set) var missed: (page: PDFPage, point: CGPoint)?

    private func emitPreview(_ result: WordPreview?, _ message: String) {
        previewMessage = message
        onPreview?(result, message)
    }

    /// Says why nothing was picked up at a point of the view, after `dismissPreview`.
    func miss(at point: CGPoint, _ message: String) {
        missed = view.page(for: point, nearest: true).map { ($0, view.convert(point, to: $0)) }
        emitPreview(nil, message)
    }

    var hasQuery: Bool {
        previewResult != nil || (querySelection != nil && querySelection === view.currentSelection)
    }

    func clearQuery() {
        // Previewing a native selection does not transfer ownership to the query.
        let owned = querySelection
        querySelection = nil
        dismissPreview()
        if let owned, owned === view.currentSelection { view.clearSelection() }
    }

    func dismissPreview() {
        scans.forgetAsked()
        sentence = nil
        needsConfirmation = false
        previewedSelection = nil
        previewResult = nil
        missed = nil
        emitPreview(nil, "")
    }

    func expandSentence() {
        guard sentence == nil, let document = view.document, let selection = view.currentSelection,
              !selection.pages.isEmpty else {
            if sentence == nil { emitPreview(nil, tr("请先选择单词或短语")) }
            return
        }
        guard selection.pages.allSatisfy(hasTextLayer) else {
            previewSelection()
            return
        }
        guard let scope = SentenceScope(selection, wasQuery: selection === querySelection, document: document),
              let candidate = scope.selection() else {
            needsConfirmation = true
            previewSelection(message: tr("可能跨页、跨栏或跨区，请在同栏重新选择"))
            return
        }
        apply(candidate, scope: scope, owned: true)
    }

    func adjustSentence(startEdge: Bool, by delta: Int) {
        guard var scope = sentence, scope.page.document === view.document,
              scope.canMove(startEdge: startEdge, by: delta) else { return }
        scope.move(startEdge: startEdge, by: delta)
        guard let selection = scope.selection() else { return }
        apply(selection, scope: scope, owned: true)
    }

    func confirmSentence() {
        guard sentence != nil, needsConfirmation else { return }
        sentence?.warning = nil
        needsConfirmation = false
        previewSelection(message: tr("已确认范围"))
    }

    func restoreSelection() {
        guard let scope = sentence, scope.page.document === view.document else { return }
        apply(scope.original, scope: nil, owned: scope.wasQuery)
    }

    private func apply(_ selection: PDFSelection, scope: SentenceScope?, owned: Bool) {
        // PDFKit posts a synchronous selection change. Invalidate the previous
        // preview before replacing it so it cannot dismiss our restoration state.
        previewResult = nil
        sentence = scope
        needsConfirmation = scope?.warning != nil
        view.currentSelection = selection
        querySelection = owned ? view.currentSelection : nil
        previewSelection(message: scope?.warning ?? "")
    }

    /// Text can be picked on the page: the file's own, or recognized on a scan (`scans.isRecognized`).
    func hasTextLayer(_ page: PDFPage) -> Bool { scans.hasText(page) }

    /// What is looked up now was recognized on a scan, so it can be misread.
    var previewIsRecognized: Bool {
        guard let document = view.document, let lines = previewResult?.lines else { return false }
        return Set(lines.map(\.pageIndex)).contains { document.page(at: $0).map(scans.isRecognized) == true }
    }

    func preview(at point: CGPoint) {
        dismissPreview()
        view.clearSelection()
        if let page = view.page(for: point, nearest: false), !hasTextLayer(page) {
            miss(at: point, scans.ask(for: view.convert(point, to: page), on: page))
            return
        }
        guard let selection = WordPreview.word(at: point, in: view) else {
            miss(at: point, view.page(for: point, nearest: false).map(scans.messageWithoutWord) ?? tr("此处没有可提取的词"))
            return
        }
        view.currentSelection = selection
        querySelection = view.currentSelection
        previewSelection()
    }

    /// Looks up the word under a pointer held with the hover key. Unlike a click it
    /// stays quiet over blank space and leaves an unchanged word's preview alone.
    @discardableResult
    func hoverPreview(at point: CGPoint) -> Bool {
        guard let page = view.page(for: point, nearest: false), hasTextLayer(page),
              let word = WordPreview.word(at: point, in: view) else { return false }
        if previewResult != nil, let current = view.currentSelection, current.coversSameText(as: word) {
            return false
        }
        dismissPreview()
        view.currentSelection = word
        querySelection = view.currentSelection
        previewingHover = true
        defer { previewingHover = false }
        previewSelection()
        return true
    }

    /// Opens the preview for a plain drag that PDFKit has just finished selecting.
    /// The selection stays native, so copying and closing the preview keep it.
    @discardableResult
    func lookUpNativeSelection(message: String? = nil) -> Bool {
        guard view.document != nil, let selection = view.currentSelection,
              LookupGestures.worthLookingUp(selection.string) else { return false }
        querySelection = nil
        previewSelection(message: message)
        return true
    }

    func previewSelection(message: String? = nil) {
        let selection = view.currentSelection
        let pages = selection?.pages ?? [view.currentPage].compactMap { $0 }
        if let bare = pages.first(where: { !hasTextLayer($0) }) {
            dismissPreview()
            emitPreview(nil, scans.message(for: bare))
            return
        }
        guard let document = view.document, let selection,
              let result = WordPreview(selection, document: document) else {
            dismissPreview()
            emitPreview(nil, tr("未找到可提取的选区"))
            return
        }
        previewedSelection = selection
        previewResult = result
        missed = nil
        if let message {
            emitPreview(result, message)
            return
        }
        // A native manual selection has no known starting column. Keep it intact.
        func fullLine(_ line: WordPreview.Line) -> CGRect {
            guard let page = document.page(at: line.pageIndex) else { return line.bounds }
            let center = CGPoint(x: line.bounds.midX, y: line.bounds.midY)
            return page.selectionForLine(at: center)?.bounds(for: page) ?? line.bounds
        }
        let jumps = zip(result.lines, result.lines.dropFirst()).contains { a, b in
            let gap = a.bounds.midY - b.bounds.midY
            if a.pageIndex != b.pageIndex || gap <= 0 ||
                gap > max(a.bounds.height, b.bounds.height) * 3 { return true }
            // A line-end fragment and the next line's first word need not overlap.
            guard a.bounds.maxX < b.bounds.minX || b.bounds.maxX < a.bounds.minX else { return false }
            let first = fullLine(a), second = fullLine(b)
            return first.maxX < second.minX || second.maxX < first.minX
        }
        emitPreview(result, jumps ? tr("请确认跨栏或跨区选区") : "")
    }

    func jump(_ text: String) {
        guard let document = view.document, let number = Int(text),
              number > 0, number <= document.pageCount,
              let page = document.page(at: number - 1) else { return }
        let box = page.bounds(for: view.displayBox)
        navigation.visit(PDFDestination(page: page, at: CGPoint(x: box.minX, y: box.maxY)))
    }

    func zoom(by factor: CGFloat) {
        fitsWidth = false
        view.scaleFactor *= factor
    }

    func fitWidth() {
        if columns.position != nil {
            toggleColumnReading()
            return
        }
        fitsWidth = true
        resize()
    }

    // Keep the selected point (or the viewport center, or the top visible edge when exiting split)
    // in page coordinates. In manual zoom mode PDFKit may need horizontal scrolling after pinning.
    func resizeViewport(to frame: CGRect, pinned: Bool, restoring origin: CGPoint?,
                        keepReadableFloor: Bool = true, anchorTop: Bool = false) {
        resizingViewport = true
        defer { resizingViewport = false }
        if let position = currentColumn() {
            columns.manualScale = nil
            view.frame = frame
            showColumn(position)
            return
        }
        let center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        let lines = (previewResult?.lines ?? []).compactMap { line -> (page: PDFPage, rect: CGRect)? in
            guard let page = view.document?.page(at: line.pageIndex) else { return nil }
            return (page, line.bounds)
        }
        let selected = lines.first { view.convert($0.rect, from: $0.page).intersects(view.bounds) }
        let point: CGPoint
        let page: PDFPage?
        let target: CGPoint
        if let selected {
            let visible = view.convert(selected.rect, from: selected.page).intersection(view.bounds)
            point = CGPoint(x: visible.midX, y: visible.midY)
            page = selected.page
            target = CGPoint(x: point.x * frame.width / max(1, view.bounds.width),
                             y: point.y * frame.height / max(1, view.bounds.height))
        } else if anchorTop {
            // Preserve the top reading line (or top of the current page when already near it)
            // so widening from split view does not push the top quarter of the page offscreen.
            let topProbe = CGPoint(x: view.bounds.midX, y: max(view.bounds.minY, view.bounds.maxY - 2))
            if let current = view.currentPage {
                let currentBox = current.bounds(for: view.displayBox)
                let currentTopInView = view.convert(CGPoint(x: currentBox.midX, y: currentBox.maxY), from: current).y
                if currentTopInView <= view.bounds.maxY + 2 &&
                    currentTopInView >= view.bounds.maxY - view.bounds.height * 0.25 {
                    let topGap = min(12, max(0, view.bounds.maxY - currentTopInView))
                    point = CGPoint(x: view.bounds.midX, y: currentTopInView)
                    page = current
                    target = CGPoint(x: frame.width / 2, y: frame.height - topGap)
                } else {
                    point = topProbe
                    page = view.page(for: topProbe, nearest: false) ?? current
                    target = CGPoint(x: frame.width / 2, y: max(0, frame.height - 2))
                }
            } else {
                point = topProbe
                page = view.page(for: topProbe, nearest: true)
                target = CGPoint(x: frame.width / 2, y: max(0, frame.height - 2))
            }
        } else {
            point = center
            page = view.page(for: center, nearest: true)
            target = CGPoint(x: point.x * frame.width / max(1, view.bounds.width),
                             y: point.y * frame.height / max(1, view.bounds.height))
        }
        let anchor = page.map { view.convert(point, to: $0) }
        // Fitting a whole paper into a narrow query sidebar split can make a looked-up
        // selection illegible. Keep the current zoom up to 80% only when panning to a selection.
        let floor = (pinned && keepReadableFloor && selected != nil) ? min(view.scaleFactor, 0.8) : 0
        view.frame = frame
        resize(minimum: floor)
        view.layoutSubtreeIfNeeded()
        guard let page, let anchor, let clip = view.documentView?.enclosingScrollView?.contentView else { return }
        let actual = clip.convert(view.convert(anchor, from: page), from: view)
        let desired = clip.convert(target, from: view)
        var bounds = clip.bounds
        bounds.origin.x += actual.x - desired.x
        bounds.origin.y += actual.y - desired.y
        if let origin {
            var saved = clip.bounds
            saved.origin = origin
            if selected == nil || saved.contains(actual) { bounds = saved }
        }
        // The first line's relative center can leave either end of a wider
        // line outside the clip. Limit the pan on each axis that can fit.
        if selected != nil {
            let extent = lines.reduce(CGRect.null) { union, line in
                union.union(clip.convert(view.convert(line.rect, from: line.page), from: view))
            }
            func containedOrigin(_ origin: CGFloat, length: CGFloat, low: CGFloat, high: CGFloat) -> CGFloat {
                let spare = length - (high - low)
                guard spare >= 0 else { return origin }
                let inset = pinned ? min(6, spare / 2) : 0
                return min(low - inset, max(high + inset - length, origin))
            }
            bounds.origin.x = containedOrigin(bounds.minX, length: bounds.width, low: extent.minX, high: extent.maxX)
            bounds.origin.y = containedOrigin(bounds.minY, length: bounds.height, low: extent.minY, high: extent.maxY)
        }
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
    }

    func cleanupTransientAnnotations() {
        syncedHighlights.removeAll()
        syncedPageItems.removeAll()
        if let doc = view.document {
            HighlightRenderer.clearAll(from: doc)
            PageItemRenderer.clearAll(from: doc)
        }
    }

    private func recordSyncedSnapshot(for fingerprint: String, in notes: NoteStore) {
        var hlMap: [UUID: (kind: MarkKind, regions: [PageRegion])] = [:]
        for hl in notes.highlights(for: fingerprint) {
            hlMap[hl.id] = (hl.kind, notes.effectiveRegions(for: hl, inDocument: fingerprint))
        }
        syncedHighlights = hlMap
        var itemMap: [UUID: PageItem] = [:]
        for item in notes.pageItems(for: fingerprint) {
            itemMap[item.id] = item
        }
        syncedPageItems = itemMap
    }

    func syncAnnotationsFromStore() {
        guard let notes, let fp = currentFingerprint, let doc = view.document else { return }
        var changedPages: Set<Int> = []

        let currentHighlights = notes.highlights(for: fp)
        var targetHighlights: [UUID: (highlight: Highlight, kind: MarkKind, regions: [PageRegion])] = [:]
        for hl in currentHighlights {
            targetHighlights[hl.id] = (hl, hl.kind, notes.effectiveRegions(for: hl, inDocument: fp))
        }
        for (id, old) in syncedHighlights where targetHighlights[id] == nil {
            HighlightRenderer.remove(highlightID: id, from: doc)
            for region in old.regions { changedPages.insert(region.pageIndex) }
        }
        for (id, target) in targetHighlights {
            if let old = syncedHighlights[id] {
                if old.kind != target.kind || old.regions != target.regions {
                    HighlightRenderer.replace(target.highlight, regions: target.regions, in: doc)
                    for region in old.regions { changedPages.insert(region.pageIndex) }
                    for region in target.regions { changedPages.insert(region.pageIndex) }
                }
            } else {
                HighlightRenderer.apply(target.highlight, regions: target.regions, to: doc)
                for region in target.regions { changedPages.insert(region.pageIndex) }
            }
        }
        syncedHighlights = targetHighlights.mapValues { ($0.kind, $0.regions) }

        let storeItems = notes.pageItems(for: fp)
        var targetItems: [UUID: PageItem] = [:]
        for item in storeItems {
            targetItems[item.id] = item
        }
        for (id, old) in syncedPageItems where targetItems[id] == nil {
            if pendingPageItem?.id != id {
                PageItemRenderer.remove(id: id, from: doc)
                changedPages.insert(old.pageIndex)
            }
        }
        for (id, target) in targetItems {
            if let old = syncedPageItems[id] {
                if old.pageIndex != target.pageIndex || old.kind != target.kind ||
                    old.frame != target.frame || old.text != target.text ||
                    old.colorName != target.colorName || old.updatedAt != target.updatedAt {
                    PageItemRenderer.remove(id: id, from: doc)
                    PageItemRenderer.apply(target, to: doc)
                    changedPages.insert(old.pageIndex)
                    changedPages.insert(target.pageIndex)
                }
            } else {
                PageItemRenderer.remove(id: id, from: doc)
                PageItemRenderer.apply(target, to: doc)
                changedPages.insert(target.pageIndex)
            }
        }
        syncedPageItems = targetItems

        for pageIndex in changedPages {
            if let page = doc.page(at: pageIndex) {
                view.annotationsChanged(on: page)
            }
        }
    }

    var currentDisplayName: String {
        currentURL?.lastPathComponent ?? tr("未命名文档")
    }

    func currentSelectionSnapshot() -> SelectionSnapshot? {
        guard let selection = view.currentSelection else { return nil }
        return snapshot(of: selection)
    }

    /// A quote at the start of a page, for a note made when nothing was selected, such
    /// as one of the companion's replies.
    func pageOpeningSnapshot(pageIndex: Int) -> SelectionSnapshot? {
        guard let doc = view.document, pageIndex >= 0, pageIndex < doc.pageCount,
              let page = doc.page(at: pageIndex), let text = page.string else { return nil }
        if let recognized = PageReading.of(page) {
            return CompanionPageAnchor.openingRange(of: recognized.text)
                .flatMap { recognized.selection($0, on: page) }.flatMap { snapshot(of: $0) }
        }
        guard let range = CompanionPageAnchor.openingRange(of: text),
              let selection = page.selection(for: range) else { return nil }
        return snapshot(of: selection)
    }

    func snapshot(of selection: PDFSelection) -> SelectionSnapshot? {
        guard let doc = view.document else { return nil }
        let rawQuote = selection.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !rawQuote.isEmpty else { return nil }
        let normalizedQuote = DocumentAnchor.normalizeWhitespace(rawQuote)

        struct PageBucket {
            let page: PDFPage
            let pageIndex: Int
            var lineRects: [CodableRect] = []
            var lineRanges: [CodableRange] = []
            var unionRect: CGRect = .null
            var spanStart: Int = .max
            var spanEnd: Int = 0
        }

        var bucketsByPage: [Int: PageBucket] = [:]
        for piece in selection.selectionsByLine() {
            guard let page = piece.pages.first, page.document === doc, hasTextLayer(page) else { continue }
            let pageIndex = doc.index(for: page)
            guard pageIndex != NSNotFound else { continue }
            var bucket = bucketsByPage[pageIndex] ?? PageBucket(page: page, pageIndex: pageIndex)

            let count = piece.numberOfTextRanges(on: page)
            var pieceRect = piece.bounds(for: page)
            for idx in 0..<count {
                let r = piece.range(at: idx, on: page)
                guard r.location != NSNotFound, r.length > 0 else { continue }
                bucket.lineRanges.append(CodableRange(r))
                bucket.spanStart = min(bucket.spanStart, r.location)
                bucket.spanEnd = max(bucket.spanEnd, NSMaxRange(r))
                if pieceRect.isNull || pieceRect.isEmpty {
                    pieceRect = pieceRect.union(WordPreview.bounds(of: r, on: page, selection: piece))
                }
            }
            if !pieceRect.isNull && !pieceRect.isEmpty {
                bucket.lineRects.append(CodableRect(pieceRect))
                bucket.unionRect = bucket.unionRect.union(pieceRect)
            }
            bucketsByPage[pageIndex] = bucket
        }

        // Fallback if selectionsByLine yielded no rects on a page that belongs to the selection.
        for page in selection.pages where page.document === doc && hasTextLayer(page) {
            let pageIndex = doc.index(for: page)
            guard pageIndex != NSNotFound else { continue }
            var bucket = bucketsByPage[pageIndex] ?? PageBucket(page: page, pageIndex: pageIndex)
            if bucket.lineRects.isEmpty {
                let whole = selection.bounds(for: page)
                if !whole.isNull && !whole.isEmpty {
                    bucket.lineRects.append(CodableRect(whole))
                    bucket.unionRect = whole
                    bucketsByPage[pageIndex] = bucket
                }
            }
        }

        let orderedBuckets = bucketsByPage.values
            .filter { !$0.lineRects.isEmpty && !$0.unionRect.isNull }
            .sorted { $0.pageIndex < $1.pageIndex }
        guard let firstBucket = orderedBuckets.first,
              let lastBucket = orderedBuckets.last else { return nil }

        let regions = orderedBuckets.map { bucket in
            PageRegion(
                pageIndex: bucket.pageIndex,
                printedPageLabel: printedLabel(for: bucket.page),
                lineRects: bucket.lineRects,
                lineRanges: bucket.lineRanges
            )
        }

        let firstText = firstBucket.page.string ?? ""
        let firstSpan = firstBucket.spanStart < firstBucket.spanEnd
            ? NSRange(location: firstBucket.spanStart, length: firstBucket.spanEnd - firstBucket.spanStart)
            : (firstText as NSString).range(of: rawQuote)
        let prefix = DocumentAnchor.contextAround(range: firstSpan, in: firstText).prefix

        let lastText = lastBucket.page.string ?? ""
        let lastSpan = lastBucket.spanStart < lastBucket.spanEnd
            ? NSRange(location: lastBucket.spanStart, length: lastBucket.spanEnd - lastBucket.spanStart)
            : (lastText as NSString).range(of: rawQuote)
        let suffix = DocumentAnchor.contextAround(range: lastSpan, in: lastText).suffix

        let firstPageBox = firstBucket.page.bounds(for: view.displayBox)
        let colFrac = Double((firstBucket.unionRect.midX - firstPageBox.minX) / max(1, firstPageBox.width))
        let columnSide: String?
        if firstBucket.unionRect.width < firstPageBox.width * 0.56 {
            if firstBucket.unionRect.maxX <= firstPageBox.midX + 14 {
                columnSide = "left"
            } else if firstBucket.unionRect.minX >= firstPageBox.midX - 14 {
                columnSide = "right"
            } else {
                columnSide = nil
            }
        } else {
            columnSide = nil
        }

        let chapter = ChapterMatcher.chapterTitle(in: doc, pageIndex: firstBucket.pageIndex, y: firstBucket.unionRect.maxY)
        // A quote from a scan is found again by its place, so it can be kept the way it reads.
        let recognized = orderedBuckets.contains { scans.isRecognized($0.page) }

        return SelectionSnapshot(
            pageIndex: firstBucket.pageIndex,
            printedPageLabel: regions[0].printedPageLabel,
            chapterTitle: chapter,
            rawQuote: recognized ? PageReading.text(of: selection) ?? ScanText.cleaned(rawQuote) : rawQuote,
            normalizedQuote: recognized ? ScanText.cleaned(normalizedQuote) : normalizedQuote,
            prefix: recognized ? ScanText.cleaned(prefix) : prefix,
            suffix: recognized ? ScanText.cleaned(suffix) : suffix,
            lineRects: firstBucket.lineRects,
            lineRanges: firstBucket.lineRanges,
            columnFractionX: colFrac,
            columnSide: columnSide,
            pageRegions: regions,
            recognized: recognized ? true : nil
        )
    }

    /// Where the last picked mark kind is kept. Tests swap in their own defaults.
    var markPreferences: MarkPreferences = .shared

    /// Set while the open file has form fields.
    var formSession: FormSession?
    /// The open form field editor, and the field typed into last, for Tab.
    var formEditor: FormTextEditor?
    var lastFormField: FormFieldKey?

    /// A sticky note or text box placed but not yet given text; saved once it has some.
    var pendingPageItem: PageItem?
    /// The open sticky note / text box editor.
    var pageItemEditor: PageItemEditor?

    /// Marks the selection with `kind`, or with the last kind the reader picked.
    /// A selection already marked the same way only shows a notice; marked another way, it is restyled.
    @discardableResult
    func highlightCurrentSelection(undoManager: UndoManager?, kind: MarkKind? = nil) -> Highlight? {
        guard let notes, let fingerprint = currentFingerprint, let doc = view.document,
              let snapshot = currentSelectionSnapshot() else { return nil }
        let kind = kind ?? markPreferences.lastKind
        let existing = notes.highlights(for: fingerprint).filter { $0.anchorKey == snapshot.anchorKey }
        if !existing.isEmpty {
            if existing.allSatisfy({ $0.kind == kind }) {
                view.showNotice(tr("此处已高亮"))
            } else {
                restyleHighlights(ids: existing.map(\.id), to: kind, undoManager: undoManager)
            }
            return nil
        }
        let highlight = notes.addHighlight(
            documentFingerprint: fingerprint,
            displayName: currentDisplayName,
            pageCount: doc.pageCount,
            lastPath: currentURL?.standardizedFileURL.path ?? "",
            source: snapshot,
            colorName: kind.color.rawValue,
            style: kind.style
        )
        if syncedHighlights[highlight.id] == nil {
            HighlightRenderer.apply(highlight, to: doc)
            syncedHighlights[highlight.id] = (highlight.kind, notes.effectiveRegions(for: highlight, inDocument: fingerprint))
        }
        registerUndoAddHighlight(highlight, undoManager: undoManager)
        return highlight
    }

    /// Menu action "标记选区为…". A selection on an existing mark (same text, or lying inside it)
    /// restyles that mark; any other selection gets a new mark. The pick becomes the default for ⌘⇧H.
    @discardableResult
    func markSelection(as kind: MarkKind, undoManager: UndoManager?) -> Int {
        let preferenceBefore = markPreferences.lastKind
        markPreferences.lastKind = kind
        guard let notes, let fp = currentFingerprint, let snap = currentSelectionSnapshot() else { return 0 }
        let hits = notes.highlightsIntersecting(documentFingerprint: fp, selection: snap)
        let onMark = hits.contains { $0.anchorKey == snap.anchorKey }
            || (!hits.isEmpty && Self.selection(snap, liesInside: hits.flatMap {
                notes.effectiveRegions(for: $0, inDocument: fp) }))
        guard onMark else {
            return highlightCurrentSelection(undoManager: undoManager, kind: kind) == nil ? 0 : 1
        }
        let changed = restyleHighlights(ids: hits.map(\.id), to: kind, undoManager: undoManager,
                                        preferenceBefore: preferenceBefore)
        if changed == 0 { view.showNotice(tr("此处已是\(kind.title)")) }
        return changed
    }

    /// True when the middle of every selected line falls on one of the regions' line boxes.
    nonisolated static func selection(_ snap: SelectionSnapshot, liesInside regions: [PageRegion]) -> Bool {
        let selRegions = snap.allPageRegions
        guard !selRegions.isEmpty else { return false }
        for sr in selRegions {
            for rect in sr.lineRects {
                let mid = CGPoint(x: rect.cgRect.midX, y: rect.cgRect.midY)
                let covered = regions.contains { region in
                    region.pageIndex == sr.pageIndex && region.lineRects.contains {
                        $0.cgRect.insetBy(dx: -1, dy: -1).contains(mid)
                    }
                }
                if !covered { return false }
            }
        }
        return true
    }

    /// Context-menu action on a mark: restyles the newest mark under the click.
    @discardableResult
    func restyleMarkAt(pageIndex: Int, pagePoint: CGPoint, to kind: MarkKind, undoManager: UndoManager?) -> Int {
        guard let notes, let fp = currentFingerprint else { return 0 }
        let hits = notes.highlightsHit(documentFingerprint: fp, pageIndex: pageIndex, pagePoint: pagePoint)
        guard let newest = hits.max(by: { $0.createdAt < $1.createdAt }) else { return 0 }
        let preferenceBefore = markPreferences.lastKind
        markPreferences.lastKind = kind
        let group = hits.filter { $0.anchorKey == newest.anchorKey }
        return restyleHighlights(ids: group.map(\.id), to: kind, undoManager: undoManager,
                                 preferenceBefore: preferenceBefore)
    }

    /// Kind of the newest mark under a point, for the context menu's check mark.
    func markKindAt(pageIndex: Int, pagePoint: CGPoint) -> MarkKind? {
        guard let notes, let fp = currentFingerprint else { return nil }
        return notes.highlightsHit(documentFingerprint: fp, pageIndex: pageIndex, pagePoint: pagePoint)
            .max(by: { $0.createdAt < $1.createdAt })?.kind
    }

    /// `preferenceBefore` is the default style before this change picked `kind`; undo puts it back too,
    /// so ⇧⌘H after an undo repeats what it did before.
    @discardableResult
    func restyleHighlights(ids: [UUID], to kind: MarkKind, undoManager: UndoManager?,
                           preferenceBefore: MarkKind? = nil) -> Int {
        guard let notes else { return 0 }
        let previous = notes.restyleHighlights(ids: ids, to: kind)
        guard !previous.isEmpty else { return 0 }
        if noteObserverToken == nil { redrawMarks(ids: Array(previous.keys)) }
        let preference = preferenceBefore.map { MarkPreferenceSwap(restore: $0, redo: kind) }
        undoManager?.registerUndo(withTarget: self) { target in
            target.restoreMarkKinds(previous, preference: preference, undoManager: undoManager)
        }
        if undoManager?.isUndoing != true && undoManager?.isRedoing != true {
            undoManager?.setActionName(tr("更改标记样式"))
            view.showUndoNotice(tr("已改为\(kind.title)")) { [weak undoManager] in undoManager?.undo() }
        }
        return previous.count
    }

    private struct MarkPreferenceSwap: Sendable {
        let restore: MarkKind
        let redo: MarkKind
    }

    private func restoreMarkKinds(_ kinds: [UUID: MarkKind], preference: MarkPreferenceSwap?,
                                  undoManager: UndoManager?) {
        guard let notes else { return }
        var redo: [UUID: MarkKind] = [:]
        for (id, kind) in kinds {
            redo.merge(notes.restyleHighlights(ids: [id], to: kind)) { $1 }
        }
        if noteObserverToken == nil { redrawMarks(ids: Array(kinds.keys)) }
        if let preference { markPreferences.lastKind = preference.restore }
        let flipped = preference.map { MarkPreferenceSwap(restore: $0.redo, redo: $0.restore) }
        undoManager?.registerUndo(withTarget: self) { target in
            target.restoreMarkKinds(redo, preference: flipped, undoManager: undoManager)
        }
        if undoManager?.isUndoing != true && undoManager?.isRedoing != true {
            undoManager?.setActionName(tr("更改标记样式"))
        }
    }

    private func redrawMarks(ids: [UUID]) {
        guard let notes, let doc = view.document, let fp = currentFingerprint else { return }
        let wanted = Set(ids)
        for hl in notes.highlights(for: fp) where wanted.contains(hl.id) {
            HighlightRenderer.replace(hl, regions: notes.effectiveRegions(for: hl, inDocument: fp), in: doc)
        }
    }

    func highlightsHit(on page: PDFPage, at pagePoint: CGPoint) -> [Highlight] {
        guard let notes, let fp = currentFingerprint, let doc = view.document,
              page.document === doc else { return [] }
        let idx = doc.index(for: page)
        guard idx != NSNotFound else { return [] }
        return notes.highlightsHit(documentFingerprint: fp, pageIndex: idx, pagePoint: pagePoint)
    }

    var hasHighlightsInCurrentSelection: Bool {
        guard let notes, let fp = currentFingerprint,
              let snap = currentSelectionSnapshot() else { return false }
        return !notes.highlightsIntersecting(documentFingerprint: fp, selection: snap).isEmpty
    }

    @discardableResult
    func removeHighlightAt(pageIndex: Int, pagePoint: CGPoint, undoManager: UndoManager?) -> Int {
        guard let notes, let fp = currentFingerprint else { return 0 }
        let hits = notes.highlightsHit(documentFingerprint: fp, pageIndex: pageIndex, pagePoint: pagePoint)
        guard let newest = hits.max(by: { $0.createdAt < $1.createdAt }) else { return 0 }
        // Group legacy duplicate entries sharing the same anchorKey into one atomic removal.
        let group = hits.filter { $0.anchorKey == newest.anchorKey }
        let remaining = hits.filter { $0.anchorKey != newest.anchorKey }
        return removeHighlightsBatch(ids: group.map(\.id), undoManager: undoManager, remainingAtPoint: remaining.count)
    }

    @discardableResult
    func removeHighlightsInCurrentSelection(undoManager: UndoManager?) -> Int {
        guard let notes, let fp = currentFingerprint,
              let snap = currentSelectionSnapshot() else { return 0 }
        let hits = notes.highlightsIntersecting(documentFingerprint: fp, selection: snap)
        guard !hits.isEmpty else { return 0 }
        return removeHighlightsBatch(ids: hits.map(\.id), undoManager: undoManager, remainingAtPoint: 0)
    }

    @discardableResult
    func removeHighlightsBatch(ids: [UUID], undoManager: UndoManager?, remainingAtPoint: Int = 0) -> Int {
        guard let notes else { return 0 }
        let removed = notes.removeHighlights(ids: ids)
        guard !removed.isEmpty else { return 0 }
        if noteObserverToken == nil, let doc = view.document, let fp = currentFingerprint {
            for entry in removed where entry.highlight.documentFingerprint == fp ||
                notes.linkedSourceFingerprints(for: fp).contains(entry.highlight.documentFingerprint) {
                HighlightRenderer.remove(highlightID: entry.highlight.id, from: doc)
            }
        }
        undoManager?.registerUndo(withTarget: self) { target in
            target.restoreHighlightsBatch(removed, undoManager: undoManager)
        }
        if undoManager?.isUndoing != true && undoManager?.isRedoing != true {
            undoManager?.setActionName(tr("移除高亮"))
            let msg = remainingAtPoint > 0
                ? tr("已移除高亮（此处还有 \(remainingAtPoint) 条高亮）")
                : tr("已移除高亮")
            view.showUndoNotice(msg) { [weak undoManager] in undoManager?.undo() }
        }
        return removed.count
    }

    private func restoreHighlightsBatch(_ entries: [RemovedHighlightEntry], undoManager: UndoManager?) {
        guard let notes else { return }
        notes.restoreHighlights(entries)
        if noteObserverToken == nil, let doc = view.document, let fp = currentFingerprint {
            let activeLinked = notes.linkedSourceFingerprints(for: fp)
            for entry in entries where entry.highlight.documentFingerprint == fp ||
                activeLinked.contains(entry.highlight.documentFingerprint) {
                let regions = notes.effectiveRegions(for: entry.highlight, inDocument: fp)
                HighlightRenderer.apply(entry.highlight, regions: regions, to: doc)
            }
        }
        undoManager?.registerUndo(withTarget: self) { target in
            _ = target.removeHighlightsBatch(ids: entries.map(\.highlight.id), undoManager: undoManager)
        }
        if undoManager?.isUndoing != true && undoManager?.isRedoing != true {
            undoManager?.setActionName(tr("移除高亮"))
        }
    }

    func removeHighlight(id: UUID, undoManager: UndoManager?) {
        _ = removeHighlightsBatch(ids: [id], undoManager: undoManager)
    }

    private func registerUndoAddHighlight(_ highlight: Highlight, undoManager: UndoManager?) {
        undoManager?.registerUndo(withTarget: self) { target in
            _ = target.removeHighlightsBatch(ids: [highlight.id], undoManager: undoManager)
        }
        if undoManager?.isUndoing != true && undoManager?.isRedoing != true {
            undoManager?.setActionName(tr("新增高亮"))
        }
    }

    /// Told when a note is saved, for the companion.
    var noteSaved: (() -> Void)?

    @discardableResult
    func saveNote(from snapshot: SelectionSnapshot, thought: String,
                  translation: String?, translationSource: String?) -> ReadingNote? {
        guard let notes, let fingerprint = currentFingerprint, let doc = view.document else { return nil }
        let note = notes.addNote(
            documentFingerprint: fingerprint,
            documentTitle: currentDisplayName,
            pageCount: doc.pageCount,
            lastPath: currentURL?.standardizedFileURL.path ?? "",
            source: snapshot,
            thought: thought,
            translation: translation,
            translationSource: translationSource
        )
        noteSaved?()
        return note
    }

    func updateNoteThought(id: UUID, thought: String, undoManager: UndoManager?) {
        guard let notes, let prev = notes.updateNoteThought(id: id, thought: thought) else { return }
        registerUndoEditNote(id: id, previousThought: prev.previousThought,
                             previousUpdatedAt: prev.previousUpdatedAt, undoManager: undoManager)
    }

    private func restoreNoteThought(id: UUID, thought: String, updatedAt: Date, undoManager: UndoManager?) {
        guard let notes, let prev = notes.updateNoteThought(id: id, thought: thought, updatedAt: updatedAt) else { return }
        registerUndoEditNote(id: id, previousThought: prev.previousThought,
                             previousUpdatedAt: prev.previousUpdatedAt, undoManager: undoManager)
    }

    private func registerUndoEditNote(id: UUID, previousThought: String, previousUpdatedAt: Date, undoManager: UndoManager?) {
        undoManager?.registerUndo(withTarget: self) { target in
            target.restoreNoteThought(id: id, thought: previousThought, updatedAt: previousUpdatedAt, undoManager: undoManager)
        }
        if undoManager?.isUndoing != true && undoManager?.isRedoing != true {
            undoManager?.setActionName(tr("编辑笔记"))
        }
    }

    func deleteNote(id: UUID, undoManager: UndoManager?) {
        guard let notes, let removed = notes.deleteNote(id: id) else { return }
        undoManager?.registerUndo(withTarget: self) { target in
            target.restoreNote(removed.note, at: removed.index, undoManager: undoManager)
        }
        if undoManager?.isUndoing != true && undoManager?.isRedoing != true {
            undoManager?.setActionName(tr("删除笔记"))
            view.showUndoNotice(tr("已删除笔记")) { [weak undoManager] in undoManager?.undo() }
        }
    }

    private func restoreNote(_ note: ReadingNote, at index: Int, undoManager: UndoManager?) {
        guard let notes else { return }
        notes.restoreNote(note, at: index)
        undoManager?.registerUndo(withTarget: self) { target in
            target.deleteNote(id: note.id, undoManager: undoManager)
        }
        if undoManager?.isUndoing != true && undoManager?.isRedoing != true {
            undoManager?.setActionName(tr("删除笔记"))
        }
    }

    // MARK: - Jump to Note Source & Old-Version Migration

    func jumpToNote(_ note: ReadingNote) async -> NoteJumpOutcome {
        guard let doc = view.document, let fp = currentFingerprint else { return .noDocument }
        // Priority 1: Same fingerprint -> O(1) check on ONLY target page(s), never full-doc scan.
        if note.documentFingerprint == fp,
           let emphasis = DocumentAnchor.verifyOriginalPosition(of: note.source, in: doc, reader: self),
           let first = emphasis.first,
           let page = doc.page(at: first.pageIndex) {
            let union = first.lineRects.reduce(CGRect.null) { $0.union($1) }
            if !union.isNull {
                navigation.visitRegion(page: page, rect: union, emphasisRegions: emphasis)
                return .jumpedOriginal(pageIndex: first.pageIndex)
            }
        }
        // Priority 2: Non-blocking async fallback using quote + prefix + suffix.
        let anchor = ReadingAnchor(
            quote: note.source.rawQuote,
            prefix: note.source.prefix,
            suffix: note.source.suffix,
            columnFractionX: note.source.columnFractionX
        )
        switch await DocumentAnchor.locateAnchorAsync(anchor, in: doc, reader: self) {
        case let .unique(pageIndex, bounds):
            guard let page = doc.page(at: pageIndex) else { return .notFound }
            let emphasis = [NoteEmphasisRegion(pageIndex: pageIndex, lineRects: [bounds])]
            navigation.visitRegion(page: page, rect: bounds, emphasisRegions: emphasis)
            return .jumpedFallback(pageIndex: pageIndex)
        case let .ambiguous(_, candidates):
            return .ambiguous(candidates)
        case .notFound:
            view.showNotice(tr("未能在此文档中找到该笔记的原文位置"))
            return .notFound
        }
    }

    func jumpToCandidate(_ candidate: AnchorCandidate) {
        guard let doc = view.document, let page = doc.page(at: candidate.pageIndex) else { return }
        let rects = candidate.lineRects.isEmpty ? [candidate.bounds] : candidate.lineRects
        navigation.visitRegion(
            page: page,
            rect: candidate.bounds,
            emphasisRegions: [NoteEmphasisRegion(pageIndex: candidate.pageIndex, lineRects: rects)]
        )
    }

    @discardableResult
    func associatePendingOldVersion(undoManager: UndoManager?) async -> VersionAssociationSummary? {
        guard let notes, let pending = pendingOldVersion,
              let doc = view.document, currentFingerprint == pending.targetFingerprint else { return nil }
        let oldNotes = notes.directNotes(for: pending.sourceFingerprint)
        let oldHighlights = notes.directHighlights(for: pending.sourceFingerprint)
        let noteAnchors = Set(oldNotes.map(\.source.anchorKey))

        var located = 0
        var ambiguous = 0
        var notFound = 0
        var relocatedByAnchor: [String: [PageRegion]] = [:]

        for note in oldNotes {
            let anchor = ReadingAnchor(
                quote: note.source.rawQuote,
                prefix: note.source.prefix,
                suffix: note.source.suffix,
                columnFractionX: note.source.columnFractionX
            )
            switch await DocumentAnchor.locateAnchorAsync(anchor, in: doc, reader: self) {
            case let .unique(pageIndex, bounds):
                located += 1
                let printed = doc.page(at: pageIndex).flatMap { printedLabel(for: $0) }
                relocatedByAnchor[note.source.anchorKey] = [
                    PageRegion(pageIndex: pageIndex, printedPageLabel: printed,
                               lineRects: [CodableRect(bounds)], lineRanges: [])
                ]
            case .ambiguous:
                ambiguous += 1
            case .notFound:
                notFound += 1
            }
        }

        // Only migrate highlights whose anchorKey matches a linked note; leave standalone highlights on old version.
        var migratedIDs: [UUID] = []
        var relocatedHighlights: [UUID: [PageRegion]] = [:]
        var unmigratedCount = 0
        for hl in oldHighlights {
            if noteAnchors.contains(hl.anchorKey) {
                migratedIDs.append(hl.id)
                if let relocated = relocatedByAnchor[hl.anchorKey] {
                    relocatedHighlights[hl.id] = relocated
                }
            } else {
                unmigratedCount += 1
            }
        }

        let link = DocumentVersionLink(
            id: UUID(),
            targetFingerprint: pending.targetFingerprint,
            sourceFingerprint: pending.sourceFingerprint,
            migratedHighlightIDs: migratedIDs,
            relocatedHighlights: relocatedHighlights.isEmpty ? nil : relocatedHighlights,
            unmigratedHighlightCount: unmigratedCount,
            createdAt: Date()
        )
        let summary = VersionAssociationSummary(
            linkID: link.id,
            locatedCount: located,
            ambiguousCount: ambiguous,
            notFoundCount: notFound,
            migratedHighlightCount: migratedIDs.count,
            unmigratedHighlightCount: unmigratedCount
        )
        applyDocumentLink(link, summary: summary, undoManager: undoManager)
        return summary
    }

    private func applyDocumentLink(_ link: DocumentVersionLink, summary: VersionAssociationSummary?, undoManager: UndoManager?) {
        guard let notes else { return }
        notes.addDocumentLink(link)
        if let doc = view.document, currentFingerprint == link.targetFingerprint {
            if noteObserverToken == nil {
                for hlID in link.migratedHighlightIDs {
                    if let hl = notes.highlights.first(where: { $0.id == hlID }) {
                        let regions = notes.effectiveRegions(for: hl, inDocument: link.targetFingerprint)
                        HighlightRenderer.apply(hl, regions: regions, to: doc)
                    }
                }
            }
            if let url = currentURL {
                refreshPendingOldVersion(url: url, currentFingerprint: link.targetFingerprint, preferredPreviousFingerprint: nil)
            }
        }
        lastAssociationSummary = summary
        undoManager?.registerUndo(withTarget: self) { target in
            target.revertDocumentLink(link, summary: summary, undoManager: undoManager)
        }
        if undoManager?.isUndoing != true && undoManager?.isRedoing != true {
            undoManager?.setActionName(tr("关联旧版本笔记"))
        }
        onDocumentStateChange?()
    }

    private func revertDocumentLink(_ link: DocumentVersionLink, summary: VersionAssociationSummary?, undoManager: UndoManager?) {
        guard let notes else { return }
        notes.removeDocumentLink(id: link.id)
        if let doc = view.document, currentFingerprint == link.targetFingerprint {
            if noteObserverToken == nil {
                for hlID in link.migratedHighlightIDs {
                    HighlightRenderer.remove(highlightID: hlID, from: doc)
                }
            }
            if let url = currentURL {
                refreshPendingOldVersion(url: url, currentFingerprint: link.targetFingerprint,
                                         preferredPreviousFingerprint: link.sourceFingerprint)
            }
        }
        lastAssociationSummary = nil
        undoManager?.registerUndo(withTarget: self) { target in
            target.applyDocumentLink(link, summary: summary, undoManager: undoManager)
        }
        if undoManager?.isUndoing != true && undoManager?.isRedoing != true {
            undoManager?.setActionName(tr("关联旧版本笔记"))
        }
        onDocumentStateChange?()
    }

    func updateDraft(for snapshot: SelectionSnapshot, thought: String,
                     includeTranslation: Bool, translation: String?) {
        guard let notes, let fingerprint = currentFingerprint, let doc = view.document else { return }
        notes.upsertDraft(
            documentFingerprint: fingerprint,
            displayName: currentDisplayName,
            pageCount: doc.pageCount,
            lastPath: currentURL?.standardizedFileURL.path ?? "",
            source: snapshot,
            thought: thought,
            includeTranslation: includeTranslation,
            translation: translation,
            translationSource: translation != nil ? ReadingNote.appleTranslation : nil
        )
    }

    func discardDraft(for snapshot: SelectionSnapshot) {
        guard let notes, let fingerprint = currentFingerprint else { return }
        notes.removeDraft(documentFingerprint: fingerprint, anchorKey: snapshot.anchorKey)
    }

    func draft(for snapshot: SelectionSnapshot) -> NoteDraft? {
        guard let notes, let fingerprint = currentFingerprint else { return nil }
        return notes.draft(for: fingerprint, anchorKey: snapshot.anchorKey)
    }

    private func resize(minimum: CGFloat = 0) {
        guard fitsWidth, let page = view.currentPage else { return }
        let width = view.convert(page.bounds(for: view.displayBox), from: page).width
        let available = view.bounds.width - 32
        guard width > 0, available > 0 else { return }
        view.scaleFactor = max(minimum, view.scaleFactor * available / width)
    }
}

final class ReadingView: PDFView {
    private final class ContextHighlightHit: NSObject {
        let pageIndex: Int
        let pagePoint: CGPoint
        init(pageIndex: Int, pagePoint: CGPoint) {
            self.pageIndex = pageIndex
            self.pagePoint = pagePoint
        }
    }

    weak var reader: Reader?
    weak var returnMarker: NSView?
    weak var navigationNotice: NSView?
    weak var emphasisOverlay: NSView?
    weak var undoNotice: NSView?
    /// Keeps transient notices above the floating reader HUD when it is showing.
    var noticeBottom: CGFloat = 18
    /// Which look has its pages dimmed, and whether they are now. See `updatePageLight`.
    var nightPages = NightPages.shared
    var isDimmed = false
    var undimmedAppearance: NSAppearance?
    var onPageLight: (() -> Void)?
    var paneUndoManager: UndoManager?
    var onOpenInOtherPane: ((PDFDestination) -> Void)?

    override var undoManager: UndoManager? {
        paneUndoManager ?? super.undoManager
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        backgroundColor = Theme.canvas
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        repaintPages()
    }
    override var canGoBack: Bool { reader?.navigation.canGoBack ?? false }
    override var canGoForward: Bool { reader?.navigation.canGoForward ?? false }
    /// Text from a scan is copied the way it reads, without a blank after every character.
    override func copy(_ sender: Any?) {
        super.copy(sender)
        guard document?.allowsCopying == true, let selection = currentSelection, let text = selection.string, !text.isEmpty else { return }
        let clean = PageReading.text(of: selection) ?? ScanText.cleaned(text)
        guard clean != text else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(clean, forType: .string)
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.keyCode == 49, flags.isEmpty || flags == .shift, let reader, reader.columns.position != nil {
            reader.stepColumn(forward: flags.isEmpty)
            return
        }
        super.keyDown(with: event)
    }

    override func goBack(_ sender: Any?) { reader?.navigation.travel(back: true) }
    override func goForward(_ sender: Any?) { reader?.navigation.travel(back: false) }

    private func highlightContextHit(for event: NSEvent) -> (pageIndex: Int, pagePoint: CGPoint)? {
        guard let reader, let doc = document else { return nil }
        let viewPoint = convert(event.locationInWindow, from: nil)
        guard let page = page(for: viewPoint, nearest: false), page.document === doc else { return nil }
        let pagePoint = convert(viewPoint, to: page)
        guard !reader.highlightsHit(on: page, at: pagePoint).isEmpty else { return nil }
        let idx = doc.index(for: page)
        guard idx != NSNotFound else { return nil }
        return (idx, pagePoint)
    }

    override func rightMouseDown(with event: NSEvent) {
        if let item = pageItemContextHit(for: event) {
            NSMenu.popUpContextMenu(pageItemMenu(for: item), with: event, for: self)
            return
        }
        if highlightContextHit(for: event) != nil, let menu = self.menu(for: event) {
            NSMenu.popUpContextMenu(menu, with: event, for: self)
            return
        }
        super.rightMouseDown(with: event)
    }

    private static func isPDFKitAnnotationMutationItem(_ item: NSMenuItem) -> Bool {
        if let view = item.view {
            let cls = NSStringFromClass(type(of: view)).lowercased()
            if cls.contains("markup") || cls.contains("highlight") || cls.contains("annotation") {
                return true
            }
        }
        if let action = item.action {
            let sel = NSStringFromSelector(action)
            let blockedSelectors: Set<String> = [
                "_removeMarkup:", "_addNote:", "_removeNote:", "_editNote:",
                "_addMarkup:", "_highlight:", "_highlightSelection:", "_removeAnnotation:"
            ]
            if blockedSelectors.contains(sel) { return true }
            let lower = sel.lowercased()
            if lower.contains("markup") || lower.contains("highlight") || lower.contains("addnote") || lower.contains("removenote") {
                return true
            }
        }
        let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let blockedTitles: Set<String> = [
            "remove highlight", "add note", "remove note", "remove underline", "remove strikethrough",
            // kept: begin, PDFKit's own menu titles
            "移除高亮", "删除高亮", "添加注释", "移除注释", "删除注释", "添加附注", "移除附注",
            "移除醒目標示", "移除標示", "加入備註", "移除備註", "移除底線", "移除刪除線",
            "ハイライトを削除", "ハイライトを取り除く", "メモを追加", "メモを削除", "注釈を追加", "注釈を削除", "下線を削除", "取り消し線を削除"
            // kept: end
        ]
        return blockedTitles.contains(title)
    }

    private static func normalizeSeparators(in menu: NSMenu) {
        while let first = menu.items.first, first.isSeparatorItem {
            menu.removeItem(at: 0)
        }
        while let last = menu.items.last, last.isSeparatorItem {
            menu.removeItem(at: menu.items.count - 1)
        }
        var idx = 1
        while idx < menu.items.count {
            if menu.items[idx].isSeparatorItem && menu.items[idx - 1].isSeparatorItem {
                menu.removeItem(at: idx)
            } else {
                idx += 1
            }
        }
    }

    private func internalLinkDestination(for event: NSEvent) -> PDFDestination? {
        guard let doc = document else { return nil }
        let viewPoint = convert(event.locationInWindow, from: nil)
        guard let page = page(for: viewPoint, nearest: false), page.document === doc else { return nil }
        let pagePoint = convert(viewPoint, to: page)
        guard let link = page.annotations.reversed().first(where: {
            ReferenceFinder.isInternal($0) && $0.bounds.insetBy(dx: -1, dy: -1).contains(pagePoint)
        }) else { return nil }
        let dest = link.destination ?? (link.action as? PDFActionGoTo)?.destination
        guard let dest, dest.page?.document === doc else { return nil }
        return dest
    }

    @objc private func openLinkInOtherPane(_ sender: NSMenuItem) {
        guard let dest = sender.representedObject as? PDFDestination else { return }
        if let onOpenInOtherPane {
            onOpenInOtherPane(dest)
            return
        }
        guard let reader else { return }
        var current = superview
        while let view = current {
            if let workspace = view as? ReadingWorkspace {
                workspace.openInOtherPane(destination: dest, from: reader)
                return
            }
            current = view.superview
        }
    }

    private static func prependOpenInOtherPane(_ dest: PDFDestination?, to menu: NSMenu, target: ReadingView) {
        guard let dest else { return }
        let openOther = NSMenuItem(title: tr("在另一边打开"), action: #selector(openLinkInOtherPane(_:)), keyEquivalent: "")
        openOther.target = target
        openOther.representedObject = dest
        if !menu.items.isEmpty { menu.insertItem(.separator(), at: 0) }
        menu.insertItem(openOther, at: 0)
        Self.normalizeSeparators(in: menu)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        if let item = pageItemContextHit(for: event) { return pageItemMenu(for: item) }
        let linkDest = internalLinkDestination(for: event)
        guard let reader, let hit = highlightContextHit(for: event) else {
            // On a bare spot of a page: offer a sticky note or text box right there.
            let base = super.menu(for: event)
            if reader?.notes != nil, let spot = pageSpot(for: event) {
                let menu = (base?.copy() as? NSMenu) ?? NSMenu()
                for idx in stride(from: menu.items.count - 1, through: 0, by: -1)
                where Self.isPDFKitAnnotationMutationItem(menu.items[idx]) {
                    menu.removeItem(at: idx)
                }
                let adds = addPageItemMenuItems(pageIndex: spot.pageIndex, pagePoint: spot.pagePoint)
                if !menu.items.isEmpty { menu.insertItem(.separator(), at: 0) }
                for item in adds.reversed() { menu.insertItem(item, at: 0) }
                Self.prependOpenInOtherPane(linkDest, to: menu, target: self)
                Self.normalizeSeparators(in: menu)
                return menu
            }
            if let linkDest {
                let menu = (base?.copy() as? NSMenu) ?? NSMenu()
                Self.prependOpenInOtherPane(linkDest, to: menu, target: self)
                return menu
            }
            return base
        }
        // Preserve selection, preview, composer, and scroll position: PDFView.menu(for:) may otherwise clear selection.
        let savedSelection = currentSelection
        let savedClip = documentView?.enclosingScrollView?.contentView
        let savedOrigin = savedClip?.bounds.origin
        reader.suppressSelectionNotifications = true
        let baseMenu = super.menu(for: event)
        if currentSelection !== savedSelection {
            currentSelection = savedSelection
        }
        if let savedClip, let savedOrigin, savedClip.bounds.origin != savedOrigin {
            savedClip.scroll(to: savedOrigin)
            savedClip.enclosingScrollView?.reflectScrolledClipView(savedClip)
        }
        reader.suppressSelectionNotifications = false

        let menu = (baseMenu?.copy() as? NSMenu) ?? NSMenu()
        // Strip PDFKit's built-in annotation mutators (Remove Highlight / Add Note / PDFMarkupStylePicker)
        // that modify in-memory PDFAnnotation without syncing NoteStore or UndoManager.
        for idx in stride(from: menu.items.count - 1, through: 0, by: -1) {
            if Self.isPDFKitAnnotationMutationItem(menu.items[idx]) {
                menu.removeItem(at: idx)
            }
        }
        Self.normalizeSeparators(in: menu)

        let item = NSMenuItem(title: tr("移除高亮"), action: #selector(removeHighlightFromContextMenu(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = ContextHighlightHit(pageIndex: hit.pageIndex, pagePoint: hit.pagePoint)
        let restyle = Self.markStyleMenuItem(
            current: reader.markKindAt(pageIndex: hit.pageIndex, pagePoint: hit.pagePoint),
            target: self, action: #selector(restyleMarkFromContextMenu(_:)),
            hit: ContextHighlightHit(pageIndex: hit.pageIndex, pagePoint: hit.pagePoint))
        if menu.items.isEmpty {
            menu.addItem(restyle)
            menu.addItem(item)
        } else {
            menu.insertItem(NSMenuItem.separator(), at: 0)
            menu.insertItem(item, at: 0)
            menu.insertItem(restyle, at: 0)
        }
        Self.prependOpenInOtherPane(linkDest, to: menu, target: self)
        return menu
    }

    /// "改为" submenu on a mark: five highlight colors, underline, strikethrough; the mark's own kind is checked.
    private static func markStyleMenuItem(current: MarkKind?, target: AnyObject, action: Selector,
                                          hit: ContextHighlightHit) -> NSMenuItem {
        let parent = NSMenuItem(title: tr("改为"), action: nil, keyEquivalent: "")
        let sub = NSMenu(title: tr("改为"))
        for kind in MarkKind.menuChoices {
            let choice = sub.addItem(withTitle: kind.title, action: action, keyEquivalent: "")
            choice.target = target
            choice.image = MarkSwatch.image(for: kind)
            choice.state = kind == current ? .on : .off
            choice.representedObject = ContextMarkChoice(hit: hit, kind: kind)
        }
        parent.submenu = sub
        return parent
    }

    private final class ContextMarkChoice: NSObject {
        let hit: ContextHighlightHit
        let kind: MarkKind
        init(hit: ContextHighlightHit, kind: MarkKind) {
            self.hit = hit
            self.kind = kind
        }
    }

    @objc private func restyleMarkFromContextMenu(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? ContextMarkChoice else { return }
        reader?.restyleMarkAt(pageIndex: choice.hit.pageIndex, pagePoint: choice.hit.pagePoint,
                              to: choice.kind, undoManager: undoManager)
    }

    @objc private func removeHighlightFromContextMenu(_ sender: NSMenuItem) {
        guard let hit = sender.representedObject as? ContextHighlightHit else { return }
        reader?.removeHighlightAt(pageIndex: hit.pageIndex, pagePoint: hit.pagePoint, undoManager: undoManager)
    }

    override func perform(_ action: PDFAction) {
        if let jump = action as? PDFActionGoTo, let reader {
            reader.navigation.visit(jump.destination)
        } else {
            super.perform(action)
        }
    }
    var onDrop: ((URL) -> Void)?

    private func file(_ sender: NSDraggingInfo) -> URL? {
        let urls = sender.draggingPasteboard.readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]
        ) as? [URL]
        guard let urls, urls.count == 1 else { return nil }
        return urls.first
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        file(sender) == nil ? [] : .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        draggingEntered(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let url = file(sender) else { return false }
        onDrop?(url)
        return true
    }
}
