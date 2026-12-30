import PDFKit

// Both presentations use the same panel, editor, and in-flight dictionary request.
final class ReadingWorkspace: NSView {
    enum SidebarTab: Int { case query = 0, notes = 1, assistant = 2 }
    /// Tall enough for a regular-size segmented control with icons.
    static let sidebarHeaderHeight: CGFloat = 38
    static let minPaneWidth: CGFloat = 260
    static let minSplitCanvasWidth: CGFloat = 521

    private(set) var primaryPane: ReadingPane
    private(set) var secondaryPane: ReadingPane?
    private(set) var splitView: NSSplitView?
    private(set) var activeSide: PaneSide = .left
    var isSplit: Bool { secondaryPane != nil }
    var panes: [ReadingPane] { secondaryPane.map { [primaryPane, $0] } ?? [primaryPane] }
    var activePane: ReadingPane { pane(for: activeSide) ?? primaryPane }

    var reader: Reader { activePane.reader }
    let panel: PreviewBar
    let outline: OutlineSidebar
    var searchBar: SearchBar { activePane.searchBar }
    let notesSidebar: NotesSidebarView
    private let sidebarHeader = NSView()
    private var tabPictures: [Int: NSImage] = [:]
    let sidebarTabs = NSSegmentedControl(labels: [tr("查询"), tr("笔记")], trackingMode: .selectOne, target: nil, action: nil)
    private let sidebarClose = NSButton()
    private(set) var sidebarTab: SidebarTab = .query
    private var stacked = false
    /// DD助手, once the app has installed it. It has its own open state: lookups keep showing in
    /// the floating card while it is open, so an answer is never covered by a word.
    private(set) var assistant: NSView?
    private(set) var assistantOpen = false
    /// Something is docked on the right: the lookup panel, the notes or DD助手.
    var sidebarOpen: Bool { panel.pinned || assistantOpen }
    /// The width the reader dragged the sidebar to. Nil keeps the automatic width.
    var sidebarWidth: CGFloat? { didSet { if sidebarWidth != oldValue { arrange() } } }
    var onSidebarWidth: ((CGFloat) -> Void)?
    private let resizer = SidebarResizer()
    private let handle = SidebarHandle(label: tr("打开DD助手 ⌘J"))
    private var dragStart: CGFloat = 0
    private var currentCanvasRightX: CGFloat = 0
    private(set) var splitResizer: SplitDividerResizer?
    private var splitDragStart: CGFloat = 0
    let card = NSScrollView()
    private final class Content: NSView {
        override var isFlipped: Bool { true }
        var radius: CGFloat = 12
    }
    private let body = Content()
    /// Material, rounded corners and shadow live behind the scroll view, which clips.
    private let cardBackdrop = FloatingSurface(material: .popover, radius: 12)
    private let outlineBackdrop = TintedBackdrop(material: .sidebar)
    private let rightBackdrop = TintedBackdrop(material: .sidebar)
    private let outlineDivider = SurfaceView(fill: Theme.divider)
    private let rightDivider = SurfaceView(fill: Theme.divider)
    private var layingOut = false
    private var wasPinned = false
    private var anchorTopOnNextLayout = false
    nonisolated(unsafe) private weak var notesStoreForCleanup: NoteStore?
    nonisolated(unsafe) private var notesSidebarObserverToken: UUID?
    var onPin: ((Bool) -> Void)?
    var onNotesCount: ((Int) -> Void)?
    var onActivePaneChange: ((ReadingPane) -> Void)?
    var onSplitStateChange: (() -> Void)?
    var beforeClosingPane: ((ReadingPane, @escaping (Bool) -> Void) -> Void)?
    var makeSplitReader: (() -> Reader)?
    var onPaneCreated: ((ReadingPane) -> Void)?
    var onPaneClosed: ((ReadingPane) -> Void)?
    /// What stands over the page and would cover the card: the companion and her box.
    /// In the reader view's coordinates. Set by the app.
    var obstacles: (() -> [CGRect])?
    var hud: ReaderHUD? { activePane.hud }
    /// What figures, formulas and references look like, shown beside the links to them.
    var references: ReferencePreview { activePane.references }
    /// The card or the bar came, went or moved.
    var onFloating: (() -> Void)?

    /// What stands over the page and is needed for reading, the most important first: the lookup
    /// card, unless it is in the sidebar, then the previews and the page bar. In the window's coordinates.
    var floating: [CGRect] {
        floating(for: activePane.reader)
    }

    func floating(for targetReader: Reader) -> [CGRect] {
        guard !isHiddenOrHasHiddenAncestor,
              let targetPane = panes.first(where: { $0.reader === targetReader }) else { return [] }
        var frames: [CGRect] = []
        if activePane === targetPane && !panel.pinned && !card.isHidden { frames.append(card.frame) }
        frames += targetPane.references.frames
        if let hud = targetPane.hud, !hud.isHidden { frames.append(hud.frame) }
        return frames.map { convert($0, to: nil) }
    }

    init(reader: Reader, dictionary: DictionarySession = DictionarySession(),
         translation: TranslationModel? = nil, ai: AIExplainModel? = nil) {
        let searchBar = SearchBar(reader: reader)
        outline = OutlineSidebar(reader: reader)
        panel = PreviewBar(reader: reader, dictionary: dictionary, translation: translation, ai: ai)
        notesSidebar = NotesSidebarView(reader: reader)
        primaryPane = ReadingPane(side: .left, reader: reader, searchBar: searchBar, undoManager: nil)
        super.init(frame: reader.view.frame)
        primaryPane.references = ReferencePreview(workspace: self, reader: reader)
        addSubview(reader.view)
        addSubview(outlineBackdrop)
        addSubview(rightBackdrop)
        addSubview(outline)
        addSubview(searchBar)
        addSubview(cardBackdrop)
        addSubview(card)
        cardBackdrop.isHidden = true

        sidebarTabs.controlSize = .regular
        let tabIcons: [(tab: SidebarTab, symbol: String, label: String)] = [
            (.query, "character.book.closed", tr("查询")), (.notes, "note.text", tr("笔记"))
        ]
        for icon in tabIcons {
            let picture = Theme.symbol(icon.symbol, icon.label, size: 13)
            tabPictures[icon.tab.rawValue] = picture
            sidebarTabs.setImage(picture, forSegment: icon.tab.rawValue)
            sidebarTabs.setToolTip(icon.label, forSegment: icon.tab.rawValue)
        }
        sidebarTabs.selectedSegment = 0
        sidebarTabs.target = self
        sidebarTabs.action = #selector(sidebarTabChanged)
        sidebarTabs.setAccessibilityLabel(tr("右侧栏切换"))
        sidebarClose.isBordered = false
        sidebarClose.image = Theme.symbol("xmark", tr("收起侧栏"), size: 13)
        sidebarClose.toolTip = tr("收起侧栏")
        sidebarClose.target = self
        sidebarClose.action = #selector(closeRightSidebar)
        let headerRow = NSStackView(views: [sidebarTabs, NSView(), sidebarClose])
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 6
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        sidebarHeader.addSubview(headerRow)
        NSLayoutConstraint.activate([
            headerRow.leadingAnchor.constraint(equalTo: sidebarHeader.leadingAnchor, constant: 10),
            headerRow.trailingAnchor.constraint(equalTo: sidebarHeader.trailingAnchor, constant: -8),
            headerRow.centerYAnchor.constraint(equalTo: sidebarHeader.centerYAnchor)
        ])
        sidebarHeader.isHidden = true
        notesSidebar.isHidden = true
        addSubview(sidebarHeader)
        addSubview(notesSidebar)
        addSubview(outlineDivider)
        addSubview(rightDivider)
        addSubview(resizer)
        resizer.isHidden = true
        resizer.onStart = { [weak self] in
            guard let self else { return }
            self.dragStart = self.bounds.width - self.currentCanvasRightX
        }
        resizer.onDrag = { [weak self] moved in
            guard let self else { return }
            let minCanvas = self.isSplit ? Self.minSplitCanvasWidth : 360
            self.sidebarWidth = Self.width(asked: self.dragStart + moved, in: self.bounds.width, minimumCanvas: minCanvas)
        }
        resizer.onEnd = { [weak self] in
            guard let self, let width = self.sidebarWidth else { return }
            self.onSidebarWidth?(width)
        }
        addSubview(handle, positioned: .below, relativeTo: cardBackdrop)
        handle.isHidden = true
        handle.target = self
        handle.action = #selector(openAssistantFromEdge)

        notesSidebar.onNotesCountChange = { [weak self] count in
            self?.sidebarTabs.setLabel(count > 0 ? tr("笔记 (\(count))") : tr("笔记"), forSegment: 1)
            self?.fitTabs()
            self?.onNotesCount?(count)
        }
        notesStoreForCleanup = reader.notes
        notesSidebarObserverToken = reader.notes?.addObserver { [weak self] in
            self?.notesSidebar.reload()
        }
        outline.onOpenInOtherPane = { [weak self] destination in
            guard let self else { return }
            self.openInOtherPane(destination: destination, from: self.reader)
        }
        body.frame.size = CGSize(width: 360, height: 190)
        card.documentView = body
        card.borderType = .noBorder
        card.drawsBackground = true
        card.backgroundColor = .clear
        card.autohidesScrollers = true
        card.scrollerStyle = .overlay
        card.wantsLayer = true
        card.layer?.masksToBounds = true
        body.addSubview(panel)
        panel.translatesAutoresizingMaskIntoConstraints = false
        let bottom = panel.bottomAnchor.constraint(equalTo: body.bottomAnchor, constant: -10)
        bottom.priority = .init(180)
        NSLayoutConstraint.activate([
            panel.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: 12),
            panel.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -12),
            panel.topAnchor.constraint(equalTo: body.topAnchor, constant: 10), bottom
        ])
        card.isHidden = true
        panel.onLayout = { [weak self, weak bottom] in
            // Only the note being written, or an expanded entry in the sidebar, takes the spare
            // height; otherwise every row keeps its own height and the space stays below them.
            bottom?.priority = .init(self?.panel.stretches == true ? 180 : 50)
            if self?.panel.noteComposer.isHidden != false {
                self?.card.contentView.scroll(to: .zero)
            }
            self?.arrange()
        }
        panel.onUserPreview = { [weak self] in
            self?.activePane.suppressFloatingCardForSearch = false
        }
        wirePane(primaryPane)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        if let token = notesSidebarObserverToken, let store = notesStoreForCleanup {
            Task { @MainActor in
                store.removeObserver(token)
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    override func layout() {
        super.layout()
        arrange()
    }

    /// The HUD floats over the canvas but stays below the lookup card and side panels.
    func installHUD(_ hud: ReaderHUD) {
        installHUD(hud, on: primaryPane)
    }

    func installHUD(_ hud: ReaderHUD, on pane: ReadingPane) {
        pane.hud?.removeFromSuperview()
        pane.hud = hud
        addSubview(hud, positioned: .below, relativeTo: cardBackdrop)
        layoutHUD(for: pane)
    }

    /// Previews lie over the page and its bar, and under the lookup card and the side panels.
    func addReference(_ view: NSView) { addSubview(view, positioned: .below, relativeTo: cardBackdrop) }

    /// The search bar at the top of the page, when it is open.
    var referenceInset: CGFloat { referenceInset(for: reader) }

    func referenceInset(for targetReader: Reader) -> CGFloat {
        guard let pane = panes.first(where: { $0.reader === targetReader }) else {
            return searchBar.isOpen ? reader.search.safeTopInset : 0
        }
        return pane.searchBar.isOpen ? targetReader.search.safeTopInset : 0
    }

    func layoutHUD() {
        for pane in panes { layoutHUD(for: pane) }
        onFloating?()
    }

    func layoutHUD(for pane: ReadingPane) {
        defer { if !layingOut { onFloating?() } }
        guard let hud = pane.hud, !hud.isHidden else {
            pane.reader.view.noticeBottom = 18
            return
        }
        let canvas = pane.reader.view.frame
        let width = hud.width(fitting: max(120, canvas.width - 16))
        hud.frame = CGRect(x: floor(canvas.midX - width / 2), y: canvas.minY + ReaderHUD.bottomMargin,
                           width: width, height: ReaderHUD.height)
        pane.reader.view.noticeBottom = ReaderHUD.bottomMargin + ReaderHUD.height + 12
    }

    private func placeHandle() {
        handle.isHidden = sidebarOpen || assistant == nil || reader.view.document == nil
        // Always-on scroll bars sit at the same edge and must stay reachable.
        let scroller = NSScroller.preferredScrollerStyle == .legacy
            ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
        handle.frame = CGRect(origin: CGPoint(x: bounds.maxX - SidebarHandle.size.width - scroller, y: floor(bounds.height * 0.55)),
                              size: SidebarHandle.size)
    }

    @objc private func refreshOutline(_ notification: Notification? = nil) {
        placeHandle()
        if let view = notification?.object as? ReadingView,
           let pane = panes.first(where: { $0.reader.view === view }) {
            observeScroll(for: pane)
            pane.refreshHeader()
            if pane === activePane { outline.update() }
        } else {
            for pane in panes { observeScroll(for: pane) }
            outline.update()
        }
    }

    func toggleOutline() {
        if outline.isHidden && isSplit {
            guard ensureSpaceInSplit(outlineVisible: true, rightSidebarOpen: sidebarOpen) else { return }
        }
        outline.isHidden.toggle()
        arrange()
        outline.update()
    }

    // MARK: - Side-by-Side Split Reading (P9)

    func pane(for side: PaneSide) -> ReadingPane? {
        panes.first { $0.side == side }
    }

    func pane(containing view: NSView?) -> ReadingPane? {
        guard let view else { return nil }
        return panes.first { pane in
            view.isDescendant(of: pane.reader.view) ||
            (pane.headerBar.map { view.isDescendant(of: $0) } ?? false) ||
            view.isDescendant(of: pane.searchBar) ||
            (pane.hud.map { view.isDescendant(of: $0) } ?? false) ||
            pane.references.contains(view)
        }
    }

    func toggleSplit() {
        if isSplit {
            let sideToClose = activeSide.opposite
            guard let target = pane(for: sideToClose) else { return }
            if let beforeClosingPane {
                beforeClosingPane(target) { [weak self] allowed in
                    guard allowed else { return }
                    self?.closePane(sideToClose)
                }
            } else {
                closePane(sideToClose)
            }
            return
        }
        _ = openSecondaryPane(sourceReader: activePane.reader, copyPosition: true)
    }

    func switchActivePane() {
        guard isSplit else { return }
        setActiveSide(activeSide.opposite)
        window?.makeFirstResponder(activePane.reader.view)
    }

    func setActiveSide(_ side: PaneSide) {
        let target = pane(for: side) ?? primaryPane
        let previous = activePane
        if target !== previous {
            notesSidebar.flushPendingEdits()
            previous.reader.finishFormEditing()
            previous.reader.finishPageItemEditing()
            previous.reader.notes?.flushDrafts()
            previous.reader.view.returnMarker?.removeFromSuperview()
        }
        activeSide = target.side
        for pane in panes {
            pane.headerBar?.isActive = (pane === target)
        }
        rebindUI(to: target)
        arrange()
        if target !== previous {
            let currentEditor = window?.firstResponder as? NSTextView
            let editingInTargetSearch = currentEditor.map { target.searchBar.isEditing($0) } ?? false
            let editingInTargetHUD = (currentEditor?.delegate as? NSView).map { $0 === target.hud?.pageField } ?? false
            if !editingInTargetSearch && !editingInTargetHUD {
                window?.makeFirstResponder(target.reader.view)
            }
        }
    }

    func closePane(_ side: PaneSide) {
        guard isSplit, let secondary = secondaryPane else { return }
        let closingPane: ReadingPane = side == .right ? secondary : primaryPane
        let survivingPane: ReadingPane = side == .right ? primaryPane : secondary

        if closingPane.reader.currentRecordID != survivingPane.reader.currentRecordID {
            closingPane.reader.history?.flushCurrent()
        }
        if closingPane === activePane {
            notesSidebar.flushPendingEdits()
            (window as? ReadingWindow)?.cancelLookup()
        }
        closingPane.reader.finishFormEditing()
        closingPane.reader.finishPageItemEditing()
        closingPane.reader.search.reset()
        closingPane.opening.cancel()
        closingPane.reader.cleanupTransientAnnotations()

        NotificationCenter.default.removeObserver(self, name: .PDFViewDocumentChanged, object: closingPane.reader.view)
        NotificationCenter.default.removeObserver(self, name: .PDFViewPageChanged, object: closingPane.reader.view)
        NotificationCenter.default.removeObserver(self, name: .PDFViewScaleChanged, object: closingPane.reader.view)
        if let clip = closingPane.clip {
            NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: clip)
            closingPane.clip = nil
        }

        closingPane.undoManager?.removeAllActions()
        closingPane.undoManager = nil
        closingPane.reader.view.paneUndoManager = nil
        (window as? ReadingWindow)?.removeUndoActions(withTarget: closingPane.reader)
        closingPane.references.tearDown()
        closingPane.headerBar?.removeFromSuperview()
        closingPane.headerBar = nil
        closingPane.searchBar.removeFromSuperview()
        closingPane.hud?.removeFromSuperview()
        closingPane.hud = nil
        closingPane.reader.view.removeFromSuperview()
        closingPane.container?.removeFromSuperview()
        closingPane.container = nil
        closingPane.reader.detachObservers()
        onPaneClosed?(closingPane)

        if side == .left {
            if let token = notesSidebarObserverToken {
                closingPane.reader.notes?.removeObserver(token)
                notesSidebarObserverToken = nil
            }
            primaryPane = survivingPane
            notesStoreForCleanup = survivingPane.reader.notes
            notesSidebarObserverToken = survivingPane.reader.notes?.addObserver { [weak self] in
                self?.notesSidebar.reload()
            }
        }
        secondaryPane = nil
        splitResizer?.removeFromSuperview()
        splitResizer = nil
        splitView?.removeFromSuperview()
        splitView = nil

        survivingPane.side = .left
        survivingPane.headerBar?.removeFromSuperview()
        survivingPane.headerBar = nil
        survivingPane.container?.removeFromSuperview()
        survivingPane.container = nil
        activeSide = .left
        anchorTopOnNextLayout = true
        defer { anchorTopOnNextLayout = false }

        rebindUI(to: survivingPane)
        onSplitStateChange?()
        arrange()
        updateWindowMinimumWidth()
        if window?.firstResponder === closingPane.reader.view || window?.firstResponder == nil {
            window?.makeFirstResponder(survivingPane.reader.view)
        }
        survivingPane.reader.history?.flushCurrent()
    }

    private func isSameDocument(_ a: Reader, _ b: Reader) -> Bool {
        guard a.view.document != nil, b.view.document != nil else { return false }
        if let fpA = a.currentFingerprint, let fpB = b.currentFingerprint {
            return fpA == fpB
        }
        if let urlA = a.currentURL, let urlB = b.currentURL {
            return urlA == urlB
        }
        return false
    }

    func openInOtherPane(destination: PDFDestination, from sourceReader: Reader) {
        let sourcePane = panes.first(where: { $0.reader === sourceReader }) ?? activePane
        let sourceDoc = sourcePane.reader.view.document
        let targetPageIndex = destination.page.flatMap { sourceDoc?.index(for: $0) }
        let targetPoint = destination.point
        withTargetPaneForDocument(from: sourcePane, targetSameAsSource: true) { [weak self, weak sourcePane] targetPane in
            guard let self, let sourcePane else { return }
            if !self.isSameDocument(targetPane.reader, sourcePane.reader) {
                self.openClone(from: sourcePane.reader, into: targetPane, copyPosition: false)
            }
            self.navigate(targetPane.reader, toPageIndex: targetPageIndex, point: targetPoint)
        }
    }

    func openInOtherPane(from card: ReferenceCard, from sourceReader: Reader) {
        let sourcePane = panes.first(where: { $0.reader === sourceReader }) ?? activePane
        let sourceDoc = sourcePane.reader.view.document
        let target = card.reading.target
        let turnedDest = card.reading.isTurned
            ? (target.link.destination ?? (target.link.action as? PDFActionGoTo)?.destination)
            : nil
        let turnedPageIndex = turnedDest?.page.flatMap { sourceDoc?.index(for: $0) }
        let turnedPoint = turnedDest?.point
        let piece = card.reading.pieces.first

        withTargetPaneForDocument(from: sourcePane, targetSameAsSource: true) { [weak self, weak sourcePane] targetPane in
            guard let self, let sourcePane else { return }
            if !self.isSameDocument(targetPane.reader, sourcePane.reader) {
                self.openClone(from: sourcePane.reader, into: targetPane, copyPosition: false)
            }
            if let turnedPageIndex, let turnedPoint {
                self.navigate(targetPane.reader, toPageIndex: turnedPageIndex, point: turnedPoint)
            } else if let piece, let page = targetPane.reader.view.document?.page(at: piece.pageIndex) {
                targetPane.reader.navigation.visitRegion(page: page, rect: piece.rect, emphasisRegions: [])
            }
        }
    }

    func openInOtherPane(url: URL, protection: PDFProtection? = nil, from sourceReader: Reader) {
        let sourcePane = panes.first(where: { $0.reader === sourceReader }) ?? activePane
        withTargetPaneForDocument(from: sourcePane, targetSameAsSource: false) { [weak self, weak sourcePane] targetPane in
            guard let self, let sourcePane else { return }
            let effectiveProtection = protection ?? ((sourcePane.reader.currentURL == url) ? sourcePane.reader.protection : nil)
            _ = try? targetPane.reader.open(url, protection: effectiveProtection)
            targetPane.refreshHeader()
            self.setActiveSide(targetPane.side)
        }
    }

    func prepareOtherPane(from sourceReader: Reader, loadClone: Bool = false,
                          _ then: @escaping @MainActor (ReadingPane, Bool) -> Void) {
        let sourcePane = panes.first(where: { $0.reader === sourceReader }) ?? activePane
        if !isSplit {
            guard openSecondaryPane(sourceReader: sourcePane.reader, copyPosition: false, loadClone: loadClone),
                  let target = secondaryPane else { return }
            then(target, true)
            return
        }
        guard let target = sourcePane.side == .left ? secondaryPane : primaryPane else { return }
        if let beforeClosingPane, target.reader.hasUnsavedForm() {
            beforeClosingPane(target) { allowed in
                guard allowed else { return }
                then(target, false)
            }
        } else {
            then(target, false)
        }
    }

    private func withTargetPaneForDocument(from sourcePane: ReadingPane, targetSameAsSource: Bool,
                                           _ proceed: @escaping @MainActor (ReadingPane) -> Void) {
        if !isSplit {
            guard openSecondaryPane(sourceReader: sourcePane.reader, copyPosition: false, loadClone: targetSameAsSource),
                  let target = secondaryPane else { return }
            proceed(target)
            return
        }
        guard let target = sourcePane.side == .left ? secondaryPane : primaryPane else { return }
        let needsReplacement = !targetSameAsSource || !isSameDocument(target.reader, sourcePane.reader)
        if needsReplacement, let beforeClosingPane, target.reader.hasUnsavedForm() {
            beforeClosingPane(target) { allowed in
                guard allowed else { return }
                proceed(target)
            }
        } else {
            proceed(target)
        }
    }

    @discardableResult
    private func openSecondaryPane(sourceReader: Reader, copyPosition: Bool, loadClone: Bool = true) -> Bool {
        guard !isSplit else { return true }
        guard ensureRoomForNewSplit() else { return false }

        primaryPane.side = .left
        if primaryPane.headerBar == nil {
            let bar = makeHeaderBar(for: primaryPane)
            primaryPane.headerBar = bar
            addSubview(bar, positioned: .above, relativeTo: primaryPane.reader.view)
        }

        let newReader = makeSplitReader?() ?? Reader(history: primaryPane.reader.history, notes: primaryPane.reader.notes)
        let newSearchBar = SearchBar(reader: newReader)
        let rightPane = ReadingPane(side: .right, reader: newReader, searchBar: newSearchBar, undoManager: UndoManager())
        rightPane.references = ReferencePreview(workspace: self, reader: newReader)
        let rightBar = makeHeaderBar(for: rightPane)
        rightPane.headerBar = rightBar

        let split = NSSplitView()
        split.isVertical = true
        split.dividerStyle = .thin
        split.delegate = self
        let leftContainer = NSView()
        let rightContainer = NSView()
        primaryPane.container = leftContainer
        rightPane.container = rightContainer
        split.addArrangedSubview(leftContainer)
        split.addArrangedSubview(rightContainer)

        let dividerResizer = SplitDividerResizer()
        dividerResizer.onStart = { [weak self] in
            self?.splitDragStart = self?.splitView?.arrangedSubviews.first?.frame.width ?? Self.minPaneWidth
        }
        dividerResizer.onDrag = { [weak self] moved in
            guard let self, let split = self.splitView, split.arrangedSubviews.count == 2 else { return }
            let minX = self.splitView(split, constrainMinCoordinate: 0, ofSubviewAt: 0)
            let maxX = self.splitView(split, constrainMaxCoordinate: split.bounds.width, ofSubviewAt: 0)
            let clamped = min(max(minX, self.splitDragStart + moved), maxX)
            split.setPosition(clamped, ofDividerAt: 0)
            self.layoutPanesFromSplitView()
        }

        secondaryPane = rightPane
        splitView = split
        splitResizer = dividerResizer
        addSubview(split, positioned: .below, relativeTo: primaryPane.reader.view)
        addSubview(rightPane.reader.view, positioned: .above, relativeTo: primaryPane.reader.view)
        addSubview(rightBar, positioned: .above, relativeTo: rightPane.reader.view)
        addSubview(dividerResizer, positioned: .above, relativeTo: rightBar)
        addSubview(newSearchBar, positioned: .above, relativeTo: outline)
        if primaryPane.hud != nil {
            let rightHUD = ReaderHUD()
            installHUD(rightHUD, on: rightPane)
        }
        wirePane(rightPane)
        onPaneCreated?(rightPane)

        activeSide = primaryPane.side
        primaryPane.headerBar?.isActive = true
        rightPane.headerBar?.isActive = false
        arrange()
        updateWindowMinimumWidth()
        onSplitStateChange?()

        if loadClone {
            openClone(from: sourceReader, into: rightPane, copyPosition: copyPosition)
        }
        primaryPane.refreshHeader()
        rightPane.refreshHeader()
        if rightPane.hud != nil { layoutHUD(for: rightPane) }
        return true
    }

    private func openClone(from source: Reader, into targetPane: ReadingPane, copyPosition: Bool) {
        let savedPage = source.view.currentPage.flatMap { source.view.document?.index(for: $0) }
        let savedScale = source.view.scaleFactor
        let savedFitsWidth = source.fitsWidth
        let savedDimmed = source.view.isDimmed
        var savedPagePoint: CGPoint?
        if copyPosition, let idx = savedPage, let page = source.view.document?.page(at: idx) {
            let topLeft = CGPoint(x: source.view.bounds.minX, y: source.view.bounds.maxY)
            savedPagePoint = source.view.convert(topLeft, to: page)
        }

        if let url = source.currentURL {
            _ = try? targetPane.reader.open(url, protection: source.protection)
        } else if let doc = source.view.document, let copy = doc.dataRepresentation().flatMap(PDFDocument.init(data:)) {
            targetPane.reader.view.document = copy
        }

        if savedDimmed != targetPane.reader.view.isDimmed {
            targetPane.reader.view.repaintPages()
        }
        if copyPosition {
            targetPane.reader.fitsWidth = savedFitsWidth
            if !savedFitsWidth {
                targetPane.reader.view.scaleFactor = savedScale
            } else {
                targetPane.reader.fitWidth()
            }
            if let idx = savedPage, let page = targetPane.reader.view.document?.page(at: idx) {
                let pt = savedPagePoint ?? CGPoint(x: page.bounds(for: targetPane.reader.view.displayBox).minX,
                                                   y: page.bounds(for: targetPane.reader.view.displayBox).maxY)
                targetPane.reader.view.go(to: PDFDestination(page: page, at: pt))
            }
        } else {
            targetPane.reader.columns = ColumnReading()
            targetPane.reader.fitsWidth = true
            targetPane.reader.fitWidth()
        }
        targetPane.refreshHeader()
    }

    private func navigate(_ reader: Reader, toPageIndex index: Int?, point: CGPoint) {
        guard let index, index != NSNotFound,
              let doc = reader.view.document, index >= 0, index < doc.pageCount,
              let page = doc.page(at: index) else { return }
        reader.navigation.visit(PDFDestination(page: page, at: point))
    }

    private func makeHeaderBar(for pane: ReadingPane) -> PaneHeaderBar {
        let bar = PaneHeaderBar()
        bar.onActivate = { [weak self, weak pane] in
            guard let self, let pane else { return }
            self.setActiveSide(pane.side)
        }
        bar.onToggleColumn = { [weak self, weak pane] in
            guard let self, let pane else { return }
            self.setActiveSide(pane.side)
            pane.reader.toggleColumnReading()
            pane.refreshHeader()
        }
        bar.onClose = { [weak self, weak pane] in
            guard let self, let pane else { return }
            if let beforeClosingPane = self.beforeClosingPane {
                beforeClosingPane(pane) { [weak self, weak pane] allowed in
                    guard allowed, let self, let pane else { return }
                    self.closePane(pane.side)
                }
            } else {
                self.closePane(pane.side)
            }
        }
        bar.update(title: pane.headerTitle(), columnActive: pane.reader.columns.position != nil)
        return bar
    }

    private func wirePane(_ pane: ReadingPane) {
        pane.reader.navigation.onLocation = { [weak self, weak pane] in
            guard let self, let pane, self.activePane === pane else { return }
            self.outline.update()
        }
        pane.reader.onPreview = { [weak self, weak pane] result, message in
            guard let self, let pane, self.activePane === pane else { return }
            self.panel.show(result, message)
        }
        pane.reader.onColumnReadingChange = { [weak pane] in
            pane?.refreshHeader()
        }
        pane.reader.onDocumentStateChange = { [weak self, weak pane] in
            guard let self, let pane else { return }
            pane.refreshHeader()
            if self.activePane === pane {
                if let off = self.notesSidebar.offlineFingerprint, off == pane.reader.currentFingerprint {
                    self.notesSidebar.exitOfflineMode()
                } else {
                    self.notesSidebar.reload()
                }
            }
        }
        pane.reader.search.onNavigateMatch = { [weak self, weak pane] in
            guard let self, let pane else { return }
            pane.suppressFloatingCardForSearch = true
            if self.activePane === pane { self.repositionCard() }
        }
        pane.reader.search.onClose = { [weak self, weak pane] in
            guard let self, let pane else { return }
            pane.suppressFloatingCardForSearch = false
            if self.activePane === pane {
                self.outline.update()
                self.repositionCard()
            }
        }
        pane.searchBar.onLayout = { [weak self, weak pane] in
            guard let self, let pane else { return }
            if !pane.searchBar.isOpen || pane.reader.search.matches.isEmpty {
                pane.suppressFloatingCardForSearch = false
            }
            self.arrange()
        }
        pane.searchBar.onFocus = { [weak self, weak pane] in
            guard let self, let pane else { return }
            if self.activePane !== pane { self.setActiveSide(pane.side) }
            pane.reader.search.revealCurrentMatch()
        }
        pane.reader.view.onOpenInOtherPane = { [weak self, weak pane] destination in
            guard let self, let pane else { return }
            self.openInOtherPane(destination: destination, from: pane.reader)
        }
        for name in [Notification.Name.PDFViewDocumentChanged, .PDFViewPageChanged] {
            NotificationCenter.default.addObserver(self, selector: #selector(refreshOutline(_:)), name: name, object: pane.reader.view)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(reposition(_:)),
                                               name: .PDFViewScaleChanged, object: pane.reader.view)
    }

    private func rebindUI(to target: ReadingPane) {
        (window as? ReadingWindow)?.reader = target.reader
        outline.bind(to: target.reader)
        notesSidebar.bind(to: target.reader)
        panel.bind(to: target.reader)
        target.refreshHeader()
        onActivePaneChange?(target)
    }

    private func tryWidenWindow(toMinContentWidth targetWidth: CGFloat) -> Bool {
        guard bounds.width < targetWidth, let window else { return bounds.width >= targetWidth }
        let maxW = min(window.maxSize.width, window.screen?.visibleFrame.width ?? 4000)
        guard maxW >= targetWidth else { return false }
        window.setContentSize(NSSize(width: targetWidth, height: bounds.height))
        layoutSubtreeIfNeeded()
        return bounds.width >= targetWidth
    }

    private func requiredWidthForSplit(outlineVisible: Bool, rightSidebarOpen: Bool) -> CGFloat {
        if rightSidebarOpen {
            // Outline can stack above the right sidebar when both are open, so minimum extra width is 280pt.
            return Self.minSplitCanvasWidth + 280
        }
        if outlineVisible {
            return Self.minSplitCanvasWidth + 164
        }
        return Self.minSplitCanvasWidth
    }

    private func ensureSpaceInSplit(outlineVisible: Bool, rightSidebarOpen: Bool) -> Bool {
        let minNeeded = requiredWidthForSplit(outlineVisible: outlineVisible, rightSidebarOpen: rightSidebarOpen)
        if bounds.width >= minNeeded { return true }
        if tryWidenWindow(toMinContentWidth: minNeeded) { return true }
        activePane.reader.view.showNotice(tr("窗口太窄，放不下侧栏和左右两栏，请先加宽窗口或关闭一边"))
        return false
    }

    private func ensureRoomForNewSplit() -> Bool {
        let rightWidth = sidebarOpen ? dockedWidth : 0
        let unstackedOutline = min(245, max(164, floor(bounds.width * 0.22)))
        let wouldStack = !outline.isHidden && sidebarOpen && (bounds.width - rightWidth - unstackedOutline < Self.minSplitCanvasWidth)
        let outlineWidth = (outline.isHidden || wouldStack) ? 0 : unstackedOutline
        let availableCanvas = bounds.width - rightWidth - outlineWidth
        if availableCanvas >= Self.minSplitCanvasWidth { return true }
        activePane.reader.view.showNotice(tr("窗口太窄，放不下左右两栏，请先加宽窗口或收起侧栏"))
        return false
    }

    private func updateWindowMinimumWidth() {
        guard let window else { return }
        let target: CGFloat
        if isSplit {
            let sideMin: CGFloat = (sidebarOpen ? 280 : 0) + (!outline.isHidden && !stacked ? 164 : 0)
            target = max(520, Self.minSplitCanvasWidth + sideMin)
        } else {
            target = 520
        }
        if abs(window.contentMinSize.width - target) > 0.5 {
            window.contentMinSize.width = target
        }
    }

    private func enforceSplitConstraintsDuringLayout() {
        guard isSplit else { return }
        let minNeeded = requiredWidthForSplit(outlineVisible: !outline.isHidden, rightSidebarOpen: sidebarOpen)
        guard bounds.width < minNeeded else { return }
        if tryWidenWindow(toMinContentWidth: minNeeded) { return }
        if sidebarOpen && bounds.width < Self.minSplitCanvasWidth + 280 {
            if panel.pinned {
                notesSidebar.flushPendingEdits()
                sidebarTab = .query
                sidebarTabs.selectedSegment = SidebarTab.query.rawValue
                panel.togglePin()
            }
            if assistantOpen {
                assistantOpen = false
                sidebarTab = .query
                sidebarTabs.selectedSegment = SidebarTab.query.rawValue
            }
            activePane.reader.view.showNotice(tr("窗口太窄，放不下侧栏和左右两栏，请先加宽窗口或关闭一边"))
        }
        if !outline.isHidden && !sidebarOpen && bounds.width < Self.minSplitCanvasWidth + 164 {
            outline.isHidden = true
            activePane.reader.view.showNotice(tr("窗口太窄，放不下侧栏和左右两栏，请先加宽窗口或关闭一边"))
        }
    }

    private func resizeReaderViewport(for pane: ReadingPane, to frame: CGRect, docked: Bool,
                                      anchorTop: Bool = false) {
        let view = pane.reader.view
        guard view.frame != frame else { return }
        view.returnMarker?.removeFromSuperview()
        let before = pane.clip?.bounds.origin
        let saved = pane.returnPosition
        pane.returnPosition = nil
        let unchanged = wasPinned && !docked && pane.pinnedDocument === view.document &&
            saved?.pinned == pane.clip?.bounds && saved?.size == bounds.size && saved?.scale == view.scaleFactor
        let keepReadableFloor = !isSplit && panel.pinned && sidebarTab == .query
        pane.reader.resizeViewport(to: frame, pinned: docked, restoring: unchanged ? saved?.original : nil,
                                   keepReadableFloor: keepReadableFloor, anchorTop: anchorTop)
        if docked && !wasPinned, let before, let clip = pane.clip {
            pane.pinnedDocument = view.document
            pane.returnPosition = (before, clip.bounds, bounds.size, view.scaleFactor)
        }
    }

    private func layoutPanes(leftPane: ReadingPane, rightPane: ReadingPane, docked: Bool) {
        guard let split = splitView, split.arrangedSubviews.count == 2 else { return }
        let containers = split.arrangedSubviews
        for (pane, container) in [(leftPane, containers[0]), (rightPane, containers[1])] {
            let box = split.convert(container.frame, to: self)
            let headerH = min(PaneHeaderBar.height, box.height)
            pane.headerBar?.isHidden = false
            pane.headerBar?.isActive = (pane === activePane)
            pane.headerBar?.frame = CGRect(x: box.minX, y: max(box.minY, box.maxY - headerH), width: box.width, height: headerH)
            let viewFrame = CGRect(x: box.minX, y: box.minY, width: box.width, height: max(1, box.height - headerH))
            observeScroll(for: pane)
            resizeReaderViewport(for: pane, to: viewFrame, docked: docked)
            let searchWidth = min(340, max(200, viewFrame.width - 20))
            let searchHeight: CGFloat = 36
            pane.searchBar.frame = CGRect(
                x: max(viewFrame.minX + 10, viewFrame.maxX - searchWidth - 10),
                y: max(viewFrame.minY + 10, viewFrame.maxY - searchHeight - 10),
                width: min(searchWidth, max(1, viewFrame.width - 20)),
                height: searchHeight
            )
            pane.reader.search.safeTopInset = pane.searchBar.isOpen ? searchHeight + 20 : 0
            layoutHUD(for: pane)
            pane.references.arrange()
            pane.refreshHeader()
        }
        let leftBox = split.convert(containers[0].frame, to: self)
        splitResizer?.frame = CGRect(
            x: floor(leftBox.maxX - SplitDividerResizer.width / 2),
            y: leftBox.minY,
            width: SplitDividerResizer.width,
            height: leftBox.height
        )
        splitResizer?.isHidden = false
    }

    private func layoutPanesFromSplitView() {
        guard !layingOut, isSplit, let secondary = secondaryPane else { return }
        layingOut = true
        defer { layingOut = false }
        layoutPanes(leftPane: primaryPane, rightPane: secondary, docked: sidebarOpen)
        repositionCard()
    }

    func togglePin() {
        if !panel.pinned && !sidebarOpen && isSplit {
            guard ensureSpaceInSplit(outlineVisible: !outline.isHidden, rightSidebarOpen: true) else { return }
        }
        if panel.pinned && sidebarTab == .notes {
            notesSidebar.flushPendingEdits()
            sidebarTab = .query
            sidebarTabs.selectedSegment = 0
        }
        panel.togglePin()
    }

    func selectSidebarTab(_ tab: SidebarTab) {
        if tab == .assistant {
            showAssistant()
            return
        }
        let leavingAssistant = assistantOpen
        if (tab == .notes || leavingAssistant) && !panel.pinned && !sidebarOpen && isSplit {
            guard ensureSpaceInSplit(outlineVisible: !outline.isHidden, rightSidebarOpen: true) else { return }
        }
        if tab == .query {
            notesSidebar.flushPendingEdits()
        }
        assistantOpen = false
        sidebarTab = tab
        sidebarTabs.selectedSegment = tab.rawValue
        if (tab == .notes || leavingAssistant) && !panel.pinned {
            panel.togglePin()
        }
        if tab == .notes {
            notesSidebar.reload()
        }
        arrange()
    }

    func showNotesSidebar() {
        notesSidebar.exitOfflineMode()
        selectSidebarTab(.notes)
    }

    func showNotesOffline(fingerprint: String) {
        notesSidebar.showOffline(fingerprint: fingerprint)
        selectSidebarTab(.notes)
    }

    func toggleNotesSidebar() {
        if panel.pinned && sidebarTab == .notes {
            togglePin()
        } else {
            showNotesSidebar()
        }
    }

    @objc private func sidebarTabChanged() {
        let tab = SidebarTab(rawValue: sidebarTabs.selectedSegment) ?? .query
        selectSidebarTab(tab)
    }

    // MARK: DD助手

    /// Adds the third tab. Without this call the sidebar has only 查询 and 笔记.
    func installAssistant(_ view: NSView) {
        guard assistant == nil else { return }
        assistant = view
        view.isHidden = true
        addSubview(view, positioned: .below, relativeTo: resizer)
        sidebarTabs.segmentCount = 3
        sidebarTabs.setLabel(tr("DD助手", "标签"), forSegment: SidebarTab.assistant.rawValue)
        sidebarTabs.setToolTip(tr("DD助手 ⌘J"), forSegment: SidebarTab.assistant.rawValue)
        arrange()
    }

    func showAssistant() {
        guard assistant != nil else { return }
        if !sidebarOpen && isSplit {
            guard ensureSpaceInSplit(outlineVisible: !outline.isHidden, rightSidebarOpen: true) else { return }
        }
        notesSidebar.flushPendingEdits()
        if panel.pinned {
            // One layout for the whole switch, so the page does not jump twice.
            layingOut = true
            panel.togglePin()
            layingOut = false
        }
        assistantOpen = true
        sidebarTab = .assistant
        sidebarTabs.selectedSegment = SidebarTab.assistant.rawValue
        arrange()
    }

    func closeAssistant() {
        guard assistantOpen else { return }
        assistantOpen = false
        sidebarTab = .query
        sidebarTabs.selectedSegment = SidebarTab.query.rawValue
        arrange()
        window?.makeFirstResponder(reader.view)
    }

    @objc private func openAssistantFromEdge() { showAssistant() }

    /// Takes the panel back from beside the library.
    func reclaimAssistant() {
        guard let assistant, assistant.superview !== self else { return }
        addSubview(assistant, positioned: .below, relativeTo: resizer)
        arrange()
    }

    /// The sidebar's width as it is, or would be when it opens.
    var dockedWidth: CGFloat {
        let minCanvas = isSplit ? Self.minSplitCanvasWidth : 360
        return sidebarWidth.map { Self.width(asked: $0, in: bounds.width, minimumCanvas: minCanvas) }
            ?? Self.width(asked: floor(bounds.width * 0.34), in: bounds.width, minimumCanvas: minCanvas)
    }

    /// Wide enough for the tabs, never so wide that the page has no room.
    static func width(asked: CGFloat, in total: CGFloat, minimumCanvas: CGFloat = 360) -> CGFloat {
        floor(min(max(280, asked), 520, max(280, total - minimumCanvas)))
    }

    @objc private func closeRightSidebar() {
        if assistantOpen {
            closeAssistant()
        } else if panel.pinned {
            togglePin()
        }
    }

    private func observeScroll(for pane: ReadingPane) {
        guard let current = pane.reader.view.documentView?.enclosingScrollView?.contentView, current !== pane.clip else { return }
        let center = NotificationCenter.default
        if let prev = pane.clip {
            center.removeObserver(self, name: NSView.boundsDidChangeNotification, object: prev)
        }
        pane.clip = current
        current.postsBoundsChangedNotifications = true
        center.addObserver(self, selector: #selector(reposition(_:)), name: NSView.boundsDidChangeNotification, object: current)
    }

    private func anchor() -> CGRect? {
        let view = reader.view
        guard let result = reader.previewResult else {
            // A press that found no word: the card says so beside it.
            guard let missed = reader.missed, missed.page.document === view.document else { return nil }
            let point = view.convert(missed.point, from: missed.page)
            return view.bounds.contains(point) ? CGRect(x: point.x, y: point.y - 8, width: 0, height: 16) : nil
        }
        var rect = CGRect.null
        for line in result.lines {
            guard let page = view.document?.page(at: line.pageIndex) else { continue }
            let local = view.convert(line.bounds, from: page)
            if view.bounds.intersects(local) { rect = rect.union(local.intersection(view.bounds)) }
        }
        return rect.isNull ? nil : rect
    }

    /// How far the next one and two lines reach below the selection, in view points. A card that
    /// has to open below the selection leaves them free, so that reading can go on.
    private func nextLines(below selected: CGRect) -> [CGFloat] {
        let view = reader.view
        guard let last = reader.previewResult?.lines.last,
              let page = view.document?.page(at: last.pageIndex), page.rotation % 360 == 0 else { return [] }
        let tall = max(last.bounds.height, 4)
        var floor = last.bounds.minY
        var found: [CGFloat] = []
        // The rest of this line and two more; a longer way off is another part of the page.
        let start = NSMaxRange(last.range), end = min(page.numberOfCharacters, start + 500)
        guard start < end else { return [] }
        for index in start..<end {
            let glyph = page.characterBounds(at: index)
            guard !glyph.isNull, glyph.width > 0, glyph.height > 0, glyph.midY < floor else { continue }
            guard floor - glyph.maxY < tall * 3 else { break }
            floor = glyph.minY
            // Descenders reach a little lower than the first letter.
            let bottom = view.convert(CGPoint(x: glyph.midX, y: floor - tall * 0.15), from: page).y
            if selected.minY > bottom { found.append(selected.minY - bottom) }
            if found.count == 2 { break }
        }
        return found
    }

    /// The companion's box has opened: the card moves out from under it.
    func keepCardClear() {
        guard !panel.pinned, !panel.isHidden else { return }
        repositionCard()
    }

    private func arrange() {
        guard !layingOut, bounds.width > 0, bounds.height > 0 else { return }
        layingOut = true
        defer { layingOut = false }
        let view = activePane.reader.view
        // The lookup panel was pinned from its own button or with ⇧⌘S: it takes the sidebar.
        if assistantOpen && panel.pinned {
            assistantOpen = false
            sidebarTab = .query
            sidebarTabs.selectedSegment = SidebarTab.query.rawValue
        }
        if isSplit {
            enforceSplitConstraintsDuringLayout()
        }
        let docked = sidebarOpen
        let width = docked ? dockedWidth : 0
        let unstackedOutline = min(245, max(164, floor(bounds.width * 0.22)))
        stacked = !outline.isHidden && docked && (isSplit
            ? (bounds.width - width - unstackedOutline < Self.minSplitCanvasWidth)
            : (bounds.width - width < 410))
        let left = outline.isHidden || stacked ? 0 : unstackedOutline
        let frame = CGRect(x: left, y: 0, width: max(1, bounds.width - width - left), height: bounds.height)
        currentCanvasRightX = frame.maxX
        let top = min(220, floor(bounds.height * 0.38))
        outline.frame = stacked
            ? CGRect(x: frame.maxX, y: bounds.height - top, width: width, height: top)
            : CGRect(x: 0, y: 0, width: max(164, left), height: bounds.height)
        if let secondary = secondaryPane, let split = splitView {
            split.frame = frame
            if split.arrangedSubviews.count == 2 {
                let containers = split.arrangedSubviews
                let thickness = split.dividerThickness
                let avail = max(0, frame.width - thickness)
                var leftWidth = containers[0].frame.width
                if leftWidth <= 0 || abs(containers[0].frame.width + thickness + containers[1].frame.width - frame.width) > 0.5 {
                    let prevTotal = containers[0].frame.width + containers[1].frame.width
                    let ratio = prevTotal > 0 ? containers[0].frame.width / prevTotal : 0.5
                    leftWidth = floor(avail * ratio)
                }
                if avail >= 2 * Self.minPaneWidth {
                    leftWidth = min(max(Self.minPaneWidth, leftWidth), avail - Self.minPaneWidth)
                } else {
                    leftWidth = floor(avail / 2)
                }
                let rightWidth = max(0, avail - leftWidth)
                containers[0].frame = CGRect(x: 0, y: 0, width: leftWidth, height: frame.height)
                containers[1].frame = CGRect(x: leftWidth + thickness, y: 0, width: rightWidth, height: frame.height)
            }
            layoutPanes(leftPane: primaryPane, rightPane: secondary, docked: docked)
        } else {
            observeScroll(for: primaryPane)
            let shouldAnchorTop = anchorTopOnNextLayout
            if primaryPane.reader.view.frame != frame {
                anchorTopOnNextLayout = false
            }
            resizeReaderViewport(for: primaryPane, to: frame, docked: docked, anchorTop: shouldAnchorTop)
            let searchWidth = min(340, max(200, frame.width - 20))
            let searchHeight: CGFloat = 36
            primaryPane.searchBar.frame = CGRect(
                x: max(frame.minX + 10, frame.maxX - searchWidth - 10),
                y: max(10, bounds.height - searchHeight - 10),
                width: min(searchWidth, max(1, frame.width - 20)),
                height: searchHeight
            )
            primaryPane.reader.search.safeTopInset = primaryPane.searchBar.isOpen ? searchHeight + 20 : 0
            layoutHUD(for: primaryPane)
            primaryPane.references.arrange()
        }
        outlineBackdrop.frame = outline.frame
        outlineBackdrop.isHidden = outline.isHidden
        outlineDivider.isHidden = outline.isHidden || stacked
        outlineDivider.frame = CGRect(x: outline.frame.maxX - 1, y: 0, width: 1, height: bounds.height)
        rightBackdrop.isHidden = !docked
        rightBackdrop.frame = CGRect(x: frame.maxX, y: 0, width: width, height: stacked ? bounds.height - top : bounds.height)
        rightDivider.isHidden = !docked
        rightDivider.frame = CGRect(x: frame.maxX, y: 0, width: 1, height: bounds.height)
        resizer.isHidden = !docked
        resizer.frame = CGRect(x: frame.maxX - 3, y: 0, width: SidebarResizer.width, height: rightBackdrop.frame.height)
        placeHandle()
        outline.update()
        wasPinned = docked
        updateWindowMinimumWidth()
        onPin?(docked)
        _ = view
        repositionCard()
    }

    @objc private func reposition(_ notification: Notification? = nil) {
        if let clipObj = notification?.object as? NSClipView,
           let pane = panes.first(where: { $0.clip === clipObj }) {
            pane.reader.view.returnMarker?.removeFromSuperview()
            pane.reader.view.clearEmphasis()
            guard !layingOut else { return }
            pane.references.pageMoved()
            if pane === activePane {
                outline.update()
                guard !panel.pinned, !panel.isHidden else { return }
                repositionCard()
            }
            return
        }
        for pane in panes {
            pane.reader.view.returnMarker?.removeFromSuperview()
            pane.reader.view.clearEmphasis()
        }
        guard !layingOut else { return }
        for pane in panes { pane.references.pageMoved() }
        outline.update()
        guard !panel.pinned, !panel.isHidden else { return }
        repositionCard()
    }

    /// The tabs keep their words in the narrowest sidebar; their pictures give way.
    private func fitTabs() {
        for (index, picture) in tabPictures { sidebarTabs.setImage(picture, forSegment: index) }
        // 18 is the header's inset, 12 the gaps around the space before the close button.
        let room = sidebarHeader.frame.width - 18 - 12 - ceil(sidebarClose.intrinsicContentSize.width)
        guard room > 0, sidebarTabs.intrinsicContentSize.width > room else { return }
        for index in tabPictures.keys { sidebarTabs.setImage(nil, forSegment: index) }
    }

    private func syncCardBackdrop() {
        cardBackdrop.isHidden = card.isHidden || panel.pinned
        cardBackdrop.frame = card.frame
    }

    private func repositionCard() {
        defer {
            syncCardBackdrop()
            onFloating?()
        }
        let selected = anchor()
        let activeSearchBar = activePane.searchBar
        let hideFloatingForSearch = !panel.pinned && activePane.suppressFloatingCardForSearch &&
            activeSearchBar.isOpen && !reader.search.matches.isEmpty
        let showPinnedTabs = assistantOpen || (panel.pinned && reader.notes != nil)
        let showingNotes = showPinnedTabs && sidebarTab == .notes

        sidebarHeader.isHidden = !showPinnedTabs
        notesSidebar.isHidden = !showingNotes

        let rightEdge = currentCanvasRightX > 0 ? currentCanvasRightX : (bounds.width - (sidebarOpen ? dockedWidth : 0))
        let rightHeight = stacked ? outline.frame.minY : bounds.height
        let rightWidth = bounds.width - rightEdge
        let headerHeight: CGFloat = showPinnedTabs ? Self.sidebarHeaderHeight : 0
        if showPinnedTabs {
            sidebarHeader.frame = CGRect(x: rightEdge, y: max(0, rightHeight - headerHeight),
                                         width: rightWidth, height: headerHeight)
            fitTabs()
            notesSidebar.frame = CGRect(x: rightEdge, y: 0,
                                        width: rightWidth, height: max(0, rightHeight - headerHeight))
            notesSidebar.layoutSubtreeIfNeeded()
        }
        // While the library is on screen the panel stands beside it instead.
        if let assistant, assistant.superview === self {
            assistant.isHidden = !assistantOpen
            if assistantOpen {
                assistant.frame = CGRect(x: rightEdge, y: 0,
                                         width: rightWidth, height: max(0, rightHeight - headerHeight))
            }
        }

        if showingNotes {
            // Keep card.frame aligned with the right sidebar area so overlap checks stay valid, while hiding query scroll view.
            card.frame = CGRect(x: rightEdge, y: 0, width: rightWidth, height: rightHeight)
            card.isHidden = true
            return
        }

        card.isHidden = panel.isHidden || hideFloatingForSearch ||
            (!panel.pinned && (reader.previewResult != nil || reader.missed != nil) && selected == nil)
        guard !card.isHidden else { return }
        let frame: CGRect
        if panel.pinned {
            frame = CGRect(x: rightEdge, y: 0, width: rightWidth, height: max(0, rightHeight - headerHeight))
        } else {
            let topInset = activeSearchBar.isOpen ? reader.search.safeTopInset : 0
            let area = CGRect(x: 0, y: 0, width: reader.view.bounds.width,
                              height: max(120, reader.view.bounds.height - topInset))
            let fallback = CGRect(x: area.midX, y: area.maxY - 10, width: 0, height: 0)
            panel.fit(width: Self.cardWidth(in: area) - 24)
            let height = panel.preferredHeight
            let place = selected ?? fallback
            // Only a card with no room above the selection needs to know what comes next.
            let below = Self.fitsAbove(place, height: height, in: area) ? [] : nextLines(below: place)
            frame = Self.placement(in: area, anchor: place, height: height, nextLines: below,
                                   avoiding: (obstacles?() ?? []) + references.frames.map {
                                       $0.offsetBy(dx: -reader.view.frame.minX, dy: -reader.view.frame.minY)
                                   },
                                   least: panel.detailed ? 280 : 106)
                .offsetBy(dx: reader.view.frame.minX, dy: reader.view.frame.minY)
        }
        // A card in a side column can be narrower.
        panel.fit(width: frame.width - 24)
        body.radius = panel.pinned ? 0 : 12
        card.layer?.cornerRadius = body.radius
        card.frame = frame
        let height = max(frame.height, panel.preferredHeight)
        card.hasVerticalScroller = height > frame.height
        body.frame.size = CGSize(width: frame.width, height: height)
        body.layoutSubtreeIfNeeded()
        if !panel.noteComposer.isHidden && card.hasVerticalScroller {
            let composerFrame = body.convert(panel.noteComposer.bounds, from: panel.noteComposer)
            body.scrollToVisible(composerFrame)
        }
    }

    static func cardWidth(in bounds: CGRect) -> CGFloat { min(360, bounds.width - 16) }

    private static func fitsAbove(_ anchor: CGRect, height: CGFloat, in bounds: CGRect) -> Bool {
        bounds.maxY - 8 - anchor.maxY - 9 >= height
    }

    /// The card where it is, or moved sideways as little as needed to clear everything.
    private static func clear(_ card: CGRect, of obstacles: [CGRect], in safe: CGRect) -> CGRect? {
        let near = obstacles.filter { $0.maxY > card.minY && $0.minY < card.maxY }
        let places = [card.minX] + near.flatMap { [$0.minX - 6 - card.width, $0.maxX + 6] }
        return places.sorted { abs($0 - card.minX) < abs($1 - card.minX) }
            .map { CGRect(x: $0, y: card.minY, width: card.width, height: card.height) }
            .first { card in card.minX >= safe.minX && card.maxX <= safe.maxX && !near.contains { $0.intersects(card) } }
    }

    // PDFView and the workspace use bottom-left origins. Prefer the space above
    // a line, leaving the next line readable. Clamp horizontally at both edges.
    // Below, it leaves the lines that are read next free as long as it still fits. It moves
    // sideways, or to the other side of the line, when something stands over the page there.
    // Beside a selection that fills the window it is as tall as the room left, and at least
    // `least`: opened by the reader, it may cover some of what is selected rather than stay a slit.
    static func placement(in bounds: CGRect, anchor: CGRect, height: CGFloat,
                          nextLines: [CGFloat] = [], avoiding: [CGRect] = [],
                          least: CGFloat = 106) -> CGRect {
        let safe = bounds.insetBy(dx: 8, dy: 8)
        let width = cardWidth(in: bounds)
        let x = min(max(safe.minX, anchor.midX - width / 2), safe.maxX - width)
        let above = safe.maxY - anchor.maxY - 9
        let below = anchor.minY - safe.minY - 9
        var heights: [CGFloat] = []
        if above >= height { heights.append(anchor.maxY + 9) }
        heights += (nextLines.sorted(by: >) + [0]).filter { below - $0 >= height }.map { anchor.minY - $0 - height - 9 }
        if let first = heights.first {
            for y in heights {
                if let free = clear(CGRect(x: x, y: y, width: width, height: height), of: avoiding, in: safe) { return free }
            }
            return CGRect(x: x, y: first, width: width, height: height)
        }
        // For tall selections try the opposite column before compacting.
        let side = max(anchor.minX - safe.minX, safe.maxX - anchor.maxX) - 9
        if side >= 280 {
            let w = min(width, side), h = min(height, safe.height)
            let y = min(max(safe.minY, anchor.midY - h / 2), safe.maxY - h)
            return CGRect(x: anchor.midX < safe.midX ? safe.maxX - w : safe.minX, y: y, width: w, height: h)
        }
        let h = min(safe.height, max(above, below, min(height, least)))
        return CGRect(x: x, y: above > below ? safe.maxY - h : safe.minY, width: width, height: h)
    }
}

extension ReadingWorkspace: NSSplitViewDelegate {
    func splitView(_ splitView: NSSplitView, canCollapseSubview subview: NSView) -> Bool {
        false
    }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        Self.minPaneWidth
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        max(Self.minPaneWidth, splitView.bounds.width - splitView.dividerThickness - Self.minPaneWidth)
    }

    func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) {
        let views = splitView.arrangedSubviews
        guard views.count == 2 else {
            splitView.adjustSubviews()
            return
        }
        let thickness = splitView.dividerThickness
        let total = max(0, splitView.bounds.width - thickness)
        let oldAvail = max(1, oldSize.width - thickness)
        let prevLeft = views[0].frame.width
        let ratio = (prevLeft > 0 && oldSize.width > 0) ? (prevLeft / oldAvail) : 0.5
        var leftWidth = floor(total * ratio)
        if total >= 2 * Self.minPaneWidth {
            leftWidth = min(max(Self.minPaneWidth, leftWidth), total - Self.minPaneWidth)
        } else {
            leftWidth = floor(total / 2)
        }
        let rightWidth = max(0, total - leftWidth)
        views[0].frame = CGRect(x: 0, y: 0, width: leftWidth, height: splitView.bounds.height)
        views[1].frame = CGRect(x: leftWidth + thickness, y: 0, width: rightWidth, height: splitView.bounds.height)
    }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        guard isSplit, !layingOut else { return }
        if let split = splitView, split.arrangedSubviews.count == 2 {
            let views = split.arrangedSubviews
            let total = max(0, split.bounds.width - split.dividerThickness)
            if total >= 2 * Self.minPaneWidth {
                let clampedLeft = min(max(Self.minPaneWidth, views[0].frame.width), total - Self.minPaneWidth)
                if abs(clampedLeft - views[0].frame.width) > 0.5 {
                    let rightWidth = total - clampedLeft
                    views[0].frame = CGRect(x: 0, y: 0, width: clampedLeft, height: split.bounds.height)
                    views[1].frame = CGRect(x: clampedLeft + split.dividerThickness, y: 0, width: rightWidth, height: split.bounds.height)
                }
            }
        }
        layoutPanesFromSplitView()
    }
}
