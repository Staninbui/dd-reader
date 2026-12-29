import PDFKit

// Both presentations use the same panel, editor, and in-flight dictionary request.
final class ReadingWorkspace: NSView {
    enum SidebarTab: Int { case query = 0, notes = 1, assistant = 2 }
    /// Tall enough for a regular-size segmented control with icons.
    static let sidebarHeaderHeight: CGFloat = 38

    let reader: Reader
    let panel: PreviewBar
    let outline: OutlineSidebar
    let searchBar: SearchBar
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
    private var suppressFloatingCardForSearch = false
    private weak var pinnedDocument: PDFDocument?
    private var returnPosition: (original: CGPoint, pinned: CGRect, size: CGSize, scale: CGFloat)?
    private weak var clip: NSClipView?
    var onPin: ((Bool) -> Void)?
    var onNotesCount: ((Int) -> Void)?
    /// What stands over the page and would cover the card: the companion and her box.
    /// In the reader view's coordinates. Set by the app.
    var obstacles: (() -> [CGRect])?
    private(set) weak var hud: ReaderHUD?
    /// What figures, formulas and references look like, shown beside the links to them.
    private(set) lazy var references = ReferencePreview(workspace: self)
    /// The card or the bar came, went or moved.
    var onFloating: (() -> Void)?

    /// What stands over the page and is needed for reading, the most important first: the lookup
    /// card, unless it is in the sidebar, then the previews and the page bar. In the window's coordinates.
    var floating: [CGRect] {
        guard !isHiddenOrHasHiddenAncestor else { return [] }
        var frames: [CGRect] = []
        if !panel.pinned, !card.isHidden { frames.append(card.frame) }
        frames += references.frames
        if let hud, !hud.isHidden { frames.append(hud.frame) }
        return frames.map { convert($0, to: nil) }
    }

    init(reader: Reader, dictionary: DictionarySession = DictionarySession(),
         translation: TranslationModel? = nil, ai: AIExplainModel? = nil) {
        self.reader = reader
        outline = OutlineSidebar(reader: reader)
        panel = PreviewBar(reader: reader, dictionary: dictionary, translation: translation, ai: ai)
        searchBar = SearchBar(reader: reader)
        notesSidebar = NotesSidebarView(reader: reader)
        super.init(frame: reader.view.frame)
        addSubview(reader.view)
        addSubview(outlineBackdrop)
        addSubview(rightBackdrop)
        addSubview(outline)
        addSubview(searchBar)
        reader.navigation.onLocation = { [weak self] in self?.outline.update() }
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
            self.dragStart = self.bounds.width - self.reader.view.frame.maxX
        }
        resizer.onDrag = { [weak self] moved in
            guard let self else { return }
            self.sidebarWidth = Self.width(asked: self.dragStart + moved, in: self.bounds.width)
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
        reader.notes?.onChange = { [weak self] in
            self?.notesSidebar.reload()
        }
        reader.onDocumentStateChange = { [weak self] in
            guard let self else { return }
            if let off = self.notesSidebar.offlineFingerprint, off == self.reader.currentFingerprint {
                self.notesSidebar.exitOfflineMode()
            } else {
                self.notesSidebar.reload()
            }
            self.references.scheduleIndexingIfNeeded()
        }
        reader.onTextArrived = { [weak self] page, index in
            self?.references.finder.textArrived(on: page, at: index)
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
            self?.suppressFloatingCardForSearch = false
        }
        searchBar.onLayout = { [weak self] in
            guard let self else { return }
            if !self.searchBar.isOpen || self.reader.search.matches.isEmpty {
                self.suppressFloatingCardForSearch = false
            }
            self.arrange()
        }
        searchBar.onFocus = { [weak self] in
            self?.reader.search.revealCurrentMatch()
        }
        reader.search.onNavigateMatch = { [weak self] in
            self?.suppressFloatingCardForSearch = true
            self?.repositionCard()
        }
        reader.search.onClose = { [weak self] in
            self?.suppressFloatingCardForSearch = false
            self?.outline.update()
            self?.repositionCard()
        }
        for name in [Notification.Name.PDFViewDocumentChanged, .PDFViewPageChanged] {
            NotificationCenter.default.addObserver(self, selector: #selector(refreshOutline), name: name, object: reader.view)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(reposition),
                                               name: .PDFViewScaleChanged, object: reader.view)
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    override func layout() {
        super.layout()
        arrange()
    }

    /// The HUD floats over the canvas but stays below the lookup card and side panels.
    func installHUD(_ hud: ReaderHUD) {
        self.hud = hud
        addSubview(hud, positioned: .below, relativeTo: cardBackdrop)
        layoutHUD()
    }

    /// Previews lie over the page and its bar, and under the lookup card and the side panels.
    func addReference(_ view: NSView) { addSubview(view, positioned: .below, relativeTo: cardBackdrop) }

    /// The search bar at the top of the page, when it is open.
    var referenceInset: CGFloat { searchBar.isOpen ? reader.search.safeTopInset : 0 }

    func layoutHUD() {
        defer { onFloating?() }
        guard let hud, !hud.isHidden else {
            reader.view.noticeBottom = 18
            return
        }
        let canvas = reader.view.frame
        let width = hud.width(fitting: canvas.width - 16)
        hud.frame = CGRect(x: floor(canvas.midX - width / 2), y: canvas.minY + ReaderHUD.bottomMargin,
                           width: width, height: ReaderHUD.height)
        reader.view.noticeBottom = ReaderHUD.bottomMargin + ReaderHUD.height + 12
    }

    private func placeHandle() {
        handle.isHidden = sidebarOpen || assistant == nil || reader.view.document == nil
        // Always-on scroll bars sit at the same edge and must stay reachable.
        let scroller = NSScroller.preferredScrollerStyle == .legacy
            ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
        handle.frame = CGRect(origin: CGPoint(x: bounds.maxX - SidebarHandle.size.width - scroller, y: floor(bounds.height * 0.55)),
                              size: SidebarHandle.size)
    }

    @objc private func refreshOutline() {
        placeHandle()
        observeScroll()
        outline.update()
    }

    func toggleOutline() {
        outline.isHidden.toggle()
        arrange()
        outline.update()
    }

    func togglePin() {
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
        if tab == .query {
            notesSidebar.flushPendingEdits()
        }
        let leavingAssistant = assistantOpen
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
        sidebarWidth.map { Self.width(asked: $0, in: bounds.width) } ?? min(360, max(280, floor(bounds.width * 0.34)))
    }

    /// Wide enough for the tabs, never so wide that the page has no room.
    static func width(asked: CGFloat, in total: CGFloat) -> CGFloat {
        floor(min(max(280, asked), 520, max(280, total - 360)))
    }

    @objc private func closeRightSidebar() {
        if assistantOpen {
            closeAssistant()
        } else if panel.pinned {
            togglePin()
        }
    }

    private func observeScroll() {
        guard let current = reader.view.documentView?.enclosingScrollView?.contentView, current !== clip else { return }
        let center = NotificationCenter.default
        center.removeObserver(self, name: NSView.boundsDidChangeNotification, object: clip)
        clip = current
        current.postsBoundsChangedNotifications = true
        center.addObserver(self, selector: #selector(reposition), name: NSView.boundsDidChangeNotification, object: current)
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
        let view = reader.view
        // The lookup panel was pinned from its own button or with ⇧⌘S: it takes the sidebar.
        if assistantOpen && panel.pinned {
            assistantOpen = false
            sidebarTab = .query
            sidebarTabs.selectedSegment = SidebarTab.query.rawValue
        }
        let docked = sidebarOpen
        let width = docked ? dockedWidth : 0
        stacked = !outline.isHidden && docked && bounds.width - width < 410
        let left = outline.isHidden || stacked ? 0 : min(245, max(164, floor(bounds.width * 0.22)))
        let frame = CGRect(x: left, y: 0, width: max(1, bounds.width - width - left), height: bounds.height)
        let top = min(220, floor(bounds.height * 0.38))
        outline.frame = stacked
            ? CGRect(x: frame.maxX, y: bounds.height - top, width: width, height: top)
            : CGRect(x: 0, y: 0, width: max(164, left), height: bounds.height)
        observeScroll()
        if view.frame != frame {
            view.returnMarker?.removeFromSuperview()
            // A page can become shorter than the viewport when fitted to the
            // sidebar. Recover the exact origin on return unless the user moved.
            let before = clip?.bounds.origin
            let saved = returnPosition
            returnPosition = nil
            let unchanged = wasPinned && !docked && pinnedDocument === view.document &&
                saved?.pinned == clip?.bounds && saved?.size == bounds.size && saved?.scale == view.scaleFactor
            reader.resizeViewport(to: frame, pinned: docked, restoring: unchanged ? saved?.original : nil)
            if docked && !wasPinned, let before, let clip {
                pinnedDocument = view.document
                returnPosition = (before, clip.bounds, bounds.size, view.scaleFactor)
            }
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
        onPin?(docked)
        let searchWidth = min(340, max(200, frame.width - 20))
        let searchHeight: CGFloat = 36
        searchBar.frame = CGRect(
            x: max(frame.minX + 10, frame.maxX - searchWidth - 10),
            y: max(10, bounds.height - searchHeight - 10),
            width: min(searchWidth, max(1, frame.width - 20)),
            height: searchHeight
        )
        reader.search.safeTopInset = searchBar.isOpen ? searchHeight + 20 : 0
        layoutHUD()
        references.arrange()
        repositionCard()
    }

    @objc private func reposition() {
        reader.view.returnMarker?.removeFromSuperview()
        reader.view.clearEmphasis()
        guard !layingOut else { return }
        references.pageMoved()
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
        let hideFloatingForSearch = !panel.pinned && suppressFloatingCardForSearch &&
            searchBar.isOpen && !reader.search.matches.isEmpty
        let showPinnedTabs = assistantOpen || (panel.pinned && reader.notes != nil)
        let showingNotes = showPinnedTabs && sidebarTab == .notes

        sidebarHeader.isHidden = !showPinnedTabs
        notesSidebar.isHidden = !showingNotes

        let rightHeight = stacked ? outline.frame.minY : bounds.height
        let rightWidth = bounds.width - reader.view.frame.maxX
        let headerHeight: CGFloat = showPinnedTabs ? Self.sidebarHeaderHeight : 0
        if showPinnedTabs {
            sidebarHeader.frame = CGRect(x: reader.view.frame.maxX, y: max(0, rightHeight - headerHeight),
                                         width: rightWidth, height: headerHeight)
            fitTabs()
            notesSidebar.frame = CGRect(x: reader.view.frame.maxX, y: 0,
                                        width: rightWidth, height: max(0, rightHeight - headerHeight))
            notesSidebar.layoutSubtreeIfNeeded()
        }
        // While the library is on screen the panel stands beside it instead.
        if let assistant, assistant.superview === self {
            assistant.isHidden = !assistantOpen
            if assistantOpen {
                assistant.frame = CGRect(x: reader.view.frame.maxX, y: 0,
                                         width: rightWidth, height: max(0, rightHeight - headerHeight))
            }
        }

        if showingNotes {
            // Keep card.frame aligned with the right sidebar area so overlap checks stay valid, while hiding query scroll view.
            card.frame = CGRect(x: reader.view.frame.maxX, y: 0, width: rightWidth, height: rightHeight)
            card.isHidden = true
            return
        }

        card.isHidden = panel.isHidden || hideFloatingForSearch ||
            (!panel.pinned && (reader.previewResult != nil || reader.missed != nil) && selected == nil)
        guard !card.isHidden else { return }
        let frame: CGRect
        if panel.pinned {
            frame = CGRect(x: reader.view.frame.maxX, y: 0, width: rightWidth, height: max(0, rightHeight - headerHeight))
        } else {
            let topInset = searchBar.isOpen ? reader.search.safeTopInset : 0
            let area = CGRect(x: 0, y: 0, width: reader.view.bounds.width,
                              height: max(120, reader.view.bounds.height - topInset))
            let fallback = CGRect(x: area.midX, y: area.maxY - 10, width: 0, height: 0)
            panel.fit(width: Self.cardWidth(in: area) - 24)
            let height = panel.preferredHeight
            let place = selected ?? fallback
            // Only a card with no room above the selection needs to know what comes next.
            let below = Self.fitsAbove(place, height: height, in: area) ? [] : nextLines(below: place)
            frame = Self.placement(in: area, anchor: place, height: height, nextLines: below,
                                   avoiding: (obstacles?() ?? []) + references.frames.map { $0.offsetBy(dx: -reader.view.frame.minX, dy: 0) },
                                   least: panel.detailed ? 280 : 106)
                .offsetBy(dx: reader.view.frame.minX, dy: 0)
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
