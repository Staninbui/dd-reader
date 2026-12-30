import AppKit
import PDFKit

/// 我的书库, the page the app starts on: everything opened or added, books by their covers and
/// papers by their titles, with one search over titles, people, first pages and notes.
@MainActor
final class LibraryView: NSView, NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout, NSSearchFieldDelegate {
    static let contentInset: CGFloat = 18
    /// Below this width the left column folds into a menu.
    static let sidebarMinimum: CGFloat = 720
    /// Room for the category menu, a search of a useful width, the switch and 添加 on one line.
    private static let oneLineMinimum: CGFloat = 400
    private static let tileGap: CGFloat = 8
    private static let tileWidth: CGFloat = 144
    /// A small shelf ends with a place to drop more.
    private static let addTileLimit = 12

    enum Mode: String { case grid, list }

    var onOpen: ((LibraryItem) -> Void)?
    var onOpenMatch: ((LibraryItem, PageSearchHit) -> Void)?
    var onIndexLockedBook: ((LibraryItem) -> Void)?
    var onIndexLockedBooks: (() -> Void)?
    var onOpenURL: ((URL) -> Void)?
    var onAdd: (([URL]) -> Void)?
    var onChooseFiles: (() -> Void)?
    var onRemove: ((Set<UUID>) -> Void)?
    var onWordBook: (() -> Void)?
    /// How many looked-up words there are, for the count in the left column.
    var wordCount: (() -> Int)?

    let store: LibraryStore
    private let notes: NoteStore?
    private let defaults: UserDefaults
    private let covers: LibraryCovers
    private let welcome: WelcomeView

    let sidebar = LibrarySidebar()
    let searchField = NSSearchField()
    private let filterMenu = NSPopUpButton(frame: .zero, pullsDown: true)
    let sortMenu = NSPopUpButton(frame: .zero, pullsDown: false)
    let modeControl = NSSegmentedControl()
    private let addButton: PillButton
    let issueLabel = NSTextField(wrappingLabelWithString: "")
    let collectionView: NSCollectionView = Shelf()
    private let scroll = NSScrollView()
    let searchResultsView = LibrarySearchResultsView()
    private let resultsDivider = SurfaceView(fill: Theme.divider)
    private let indexFooter = NarrowIndexFooter()
    private let emptyTitle = NSTextField(labelWithString: "")
    private let emptyDetail = NSTextField(wrappingLabelWithString: "")
    private let emptyButton: PillButton

    private(set) var query = LibraryQuery()
    private(set) var result = LibraryResult()
    private(set) var selected: Set<UUID> = []
    private var anchor: UUID?
    private var reloadScheduled = false
    private var shownIDs: [[UUID]] = [[], []]
    private var shownMode = Mode.grid
    private var textResult = LibraryTextSearchResult()
    private var textSearchTask: Task<Void, Never>?
    private var textSearchGeneration: UInt64 = 0
    private var isTextSearchPending = false
    private var lastTextSearchSignature: (words: String, shelf: LibraryShelf, filter: LibraryFilter?, fingerprints: [String])?
    private var lastIndexedCompletedBooks = -1

    private enum Cell {
        static let tile = NSUserInterfaceItemIdentifier("tile")
        static let row = NSUserInterfaceItemIdentifier("row")
        static let card = NSUserInterfaceItemIdentifier("card")
        static let add = NSUserInterfaceItemIdentifier("add")
        static let header = NSUserInterfaceItemIdentifier("header")
    }

    /// A click between the files clears the selection.
    private final class Shelf: NSCollectionView {
        var onBlank: (() -> Void)?
        override func mouseDown(with event: NSEvent) { onBlank?() }
    }

    private final class TileItem: NSCollectionViewItem { override func loadView() { view = LibraryTileView(frame: .zero) } }
    private final class RowItem: NSCollectionViewItem { override func loadView() { view = LibraryRowView(frame: .zero) } }
    private final class CardItem: NSCollectionViewItem { override func loadView() { view = LibraryCardView(frame: .zero) } }
    private final class AddItem: NSCollectionViewItem { override func loadView() { view = LibraryAddTileView(frame: .zero) } }

    init(store: LibraryStore, notes: NoteStore?, welcome: WelcomeView, defaults: UserDefaults = .standard) {
        self.store = store
        self.notes = notes
        self.welcome = welcome
        self.defaults = defaults
        covers = LibraryCovers(directory: store.coverDirectory)
        addButton = PillButton(title: tr("添加"), target: nil, action: nil)
        emptyButton = PillButton(title: "", target: nil, action: nil)
        super.init(frame: .zero)
        registerForDraggedTypes([.fileURL])
        covers.onMissing = { [weak store] id in store?.needCover(id) }
        query.sort = defaults.string(forKey: "DDReader.librarySort").flatMap(LibrarySort.init(rawValue:)) ?? .recent

        searchField.placeholderString = Self.searchHints.first
        searchField.font = .systemFont(ofSize: 13)
        searchField.controlSize = .large
        searchField.sendsSearchStringImmediately = true
        searchField.target = self
        searchField.action = #selector(searchChanged)
        searchField.delegate = self
        searchField.setAccessibilityLabel(tr("搜索书库"))

        for sort in LibrarySort.allCases {
            sortMenu.addItem(withTitle: sort.label)
            sortMenu.lastItem?.representedObject = sort.rawValue
        }
        sortMenu.target = self
        sortMenu.action = #selector(sortChanged)
        sortMenu.setAccessibilityLabel(tr("排序"))
        sortMenu.toolTip = tr("排序")

        modeControl.segmentCount = 2
        modeControl.trackingMode = .selectOne
        for (index, part) in [("square.grid.2x2", tr("封面")), ("list.bullet", tr("列表"))].enumerated() {
            modeControl.setImage(Theme.symbol(part.0, part.1, size: 13), forSegment: index)
            modeControl.setToolTip(part.1, forSegment: index)
            modeControl.setWidth(34, forSegment: index)
        }
        modeControl.target = self
        modeControl.action = #selector(modeChanged)
        modeControl.setAccessibilityLabel(tr("封面或列表"))

        addButton.prominent = true
        addButton.controlSize = .large
        addButton.restyle(symbol: "plus")
        addButton.toolTip = tr("添加 PDF，或者整个文件夹")
        addButton.target = self
        addButton.action = #selector(chooseFiles)
        filterMenu.setAccessibilityLabel(tr("分类"))

        issueLabel.font = .systemFont(ofSize: 11.5)
        issueLabel.textColor = Theme.statusRed
        issueLabel.isSelectable = true
        issueLabel.maximumNumberOfLines = 2
        issueLabel.isHidden = true

        let layout = NSCollectionViewFlowLayout()
        layout.minimumLineSpacing = 8
        layout.minimumInteritemSpacing = Self.tileGap
        collectionView.collectionViewLayout = layout
        collectionView.backgroundColors = [.clear]
        collectionView.isSelectable = false
        (collectionView as? Shelf)?.onBlank = { [weak self] in self?.clearSelection() }
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.register(TileItem.self, forItemWithIdentifier: Cell.tile)
        collectionView.register(RowItem.self, forItemWithIdentifier: Cell.row)
        collectionView.register(CardItem.self, forItemWithIdentifier: Cell.card)
        collectionView.register(AddItem.self, forItemWithIdentifier: Cell.add)
        collectionView.register(LibraryHeaderView.self, forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader,
                                withIdentifier: Cell.header)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = collectionView

        emptyTitle.font = .systemFont(ofSize: 15, weight: .semibold)
        emptyTitle.alignment = .center
        emptyTitle.lineBreakMode = .byTruncatingMiddle
        emptyDetail.font = .systemFont(ofSize: 12.5)
        emptyDetail.textColor = Theme.textSecondary
        emptyDetail.alignment = .center
        emptyButton.controlSize = .large
        emptyButton.target = self
        emptyButton.action = #selector(widenSearch)

        sidebar.onShelf = { [weak self] in self?.choose(shelf: $0) }
        sidebar.onFilter = { [weak self] in self?.choose(filter: $0) }
        sidebar.onWordBook = { [weak self] in self?.onWordBook?() }
        sidebar.onNewCollection = { [weak self] in self?.askForCollection(adding: []) }
        sidebar.onToggleIndexPause = { [weak self] in self?.toggleIndexPause() }
        sidebar.onIndexLockedBooks = { [weak self] in self?.onIndexLockedBooks?() }
        sidebar.collectionMenu = { [weak self] in self?.menu(forCollection: $0) }

        searchResultsView.onOpenMatch = { [weak self] item, hit in self?.onOpenMatch?(item, hit) }
        searchResultsView.onIndexLockedBook = { [weak self] item in self?.onIndexLockedBook?(item) }
        searchResultsView.onShowAllForBook = { [weak self] item in self?.expandSearchResults(for: item) }
        searchResultsView.menuProvider = { [weak self] id in self?.menu(for: id) }
        searchResultsView.isHidden = true
        resultsDivider.isHidden = true

        indexFooter.onTogglePause = { [weak self] in self?.toggleIndexPause() }
        indexFooter.onIndexLocked = { [weak self] in self?.onIndexLockedBooks?() }
        indexFooter.isHidden = true

        for view in [scroll, resultsDivider, searchResultsView, indexFooter, sidebar, searchField, filterMenu, sortMenu,
                     modeControl, addButton, issueLabel, emptyTitle, emptyDetail, emptyButton, welcome] as [NSView] {
            addSubview(view)
        }
        reload()
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        Theme.canvas.setFill()
        bounds.fill()
    }

    // MARK: Showing

    /// Several changes in a row (a folder being read) become one update.
    func setNeedsReload() {
        // Hidden behind the page it would be made again when it comes back.
        guard !reloadScheduled, !isHidden else { return }
        reloadScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.reloadScheduled else { return }
                self.reload()
            }
        }
    }

    func reload() {
        reloadScheduled = false
        let entries = store.entries(notes: notes)
        if case let .collection(name) = query.shelf, !store.collections.contains(name) { query.shelf = .all }
        result = query.run(on: entries, collections: store.collections)
        selected.formIntersection(entries.map(\.id))

        let isEmpty = entries.isEmpty && store.remaining == 0
        welcome.isHidden = !isEmpty
        for view in [scroll, searchField, sortMenu, modeControl, addButton] as [NSView] { view.isHidden = isEmpty }
        sidebar.show(result, query: query, collections: store.collections, words: wordCount?() ?? 0)
        sidebar.status = statusText
        let progress = store.searchIndex?.progress ?? IndexProgress()
        sidebar.indexProgress = progress
        indexFooter.progress = progress
        lastIndexedCompletedBooks = progress.completedBooks
        refreshControls()
        syncTextSearch(entries: entries, isEmpty: isEmpty)
        refreshEmptyState(isEmpty: isEmpty)

        let ids = [result.continueReading.map(\.id), result.matches.map(\.id) + (showsAddTile ? [Self.addTileID] : [])]
        if ids == shownIDs, mode == shownMode {
            refreshVisibleCells()
        } else {
            shownIDs = ids
            shownMode = mode
            collectionView.reloadData()
        }
        needsLayout = true
    }

    func refreshSearchIndexProgress() {
        let progress = store.searchIndex?.progress ?? IndexProgress()
        sidebar.indexProgress = progress
        indexFooter.progress = progress
        if query.isSearching, store.searchIndex != nil, progress.completedBooks != lastIndexedCompletedBooks {
            lastIndexedCompletedBooks = progress.completedBooks
            rerunTextSearchIfActive()
        } else {
            lastIndexedCompletedBooks = progress.completedBooks
        }
        needsLayout = true
    }

    func rerunTextSearchIfActive() {
        guard query.isSearching, store.searchIndex != nil else { return }
        let entries = store.entries(notes: notes)
        let scoped = scopedItems(from: entries)
        scheduleTextSearch(clearExisting: false, scopedItems: scoped)
    }

    private func toggleIndexPause() {
        guard let searchIndex = store.searchIndex else { return }
        if searchIndex.progress.state == .paused {
            searchIndex.resumeIndexing()
        } else {
            searchIndex.pauseIndexing()
        }
        refreshSearchIndexProgress()
    }

    private func scopedItems(from entries: [LibraryEntry]) -> [LibraryItem] {
        entries.filter { entry in
            let inShelf: Bool = switch query.shelf {
            case .all: true
            case let .kind(kind): entry.item.shownKind == kind
            case let .collection(name): entry.item.collections.contains(name)
            }
            return inShelf && (query.filter?.accepts(entry) ?? true)
        }.map(\.item)
    }

    private func syncTextSearch(entries: [LibraryEntry], isEmpty: Bool) {
        guard !isEmpty, query.isSearching, store.searchIndex != nil else {
            textSearchTask?.cancel()
            textSearchTask = nil
            textSearchGeneration &+= 1
            isTextSearchPending = false
            lastTextSearchSignature = nil
            if !textResult.groups.isEmpty || !textResult.unsearchable.isEmpty {
                textResult = LibraryTextSearchResult()
                searchResultsView.update(query: "", result: textResult)
            }
            return
        }
        let scoped = scopedItems(from: entries)
        let fingerprints = scoped.map(\.fingerprint)
        if let sig = lastTextSearchSignature,
           sig.words == query.words,
           sig.shelf == query.shelf,
           sig.filter == query.filter,
           sig.fingerprints == fingerprints {
            return
        }
        let queryChanged = lastTextSearchSignature?.words != query.words
        lastTextSearchSignature = (query.words, query.shelf, query.filter, fingerprints)
        scheduleTextSearch(clearExisting: queryChanged, scopedItems: scoped)
    }

    private func scheduleTextSearch(clearExisting: Bool, scopedItems: [LibraryItem]) {
        guard let searchIndex = store.searchIndex else { return }
        textSearchTask?.cancel()
        textSearchGeneration &+= 1
        let gen = textSearchGeneration
        let rawQuery = query.words
        if clearExisting {
            textResult = LibraryTextSearchResult()
            searchResultsView.update(query: rawQuery, result: textResult)
        }
        isTextSearchPending = true
        textSearchTask = Task { [weak self] in
            let found = await searchIndex.search(rawQuery, items: scopedItems, limit: 50)
            guard let self, !Task.isCancelled, self.textSearchGeneration == gen, self.query.isSearching else { return }
            self.isTextSearchPending = false
            self.textResult = found
            self.searchResultsView.update(query: rawQuery, result: found)
            let currentEmpty = self.store.items.isEmpty && self.store.remaining == 0
            self.refreshEmptyState(isEmpty: currentEmpty)
            self.needsLayout = true
        }
    }

    private func expandSearchResults(for item: LibraryItem) {
        guard let searchIndex = store.searchIndex, query.isSearching else { return }
        let gen = textSearchGeneration
        let rawQuery = query.words
        Task { [weak self] in
            let expanded = await searchIndex.searchAllInBook(rawQuery, item: item)
            guard let self, !Task.isCancelled, self.textSearchGeneration == gen, self.query.isSearching else { return }
            self.searchResultsView.replaceGroup(expanded)
            self.textResult = self.searchResultsView.result
            self.needsLayout = true
        }
    }

    private static let addTileID = UUID()

    private var showsAddTile: Bool {
        mode == .grid && query.shelf == .all && query.filter == nil && !query.isSearching && result.matches.count <= Self.addTileLimit
    }

    private var statusText: String {
        if store.remaining > 0 { return tr("正在整理 \(store.total - store.remaining + 1) / \(store.total)…") }
        guard !store.unreadable.isEmpty else { return "" }
        return store.unreadable.count == 1 ? tr("「\(store.unreadable[0])」打不开，没有加入")
            : tr("\(store.unreadable.count) 个文件打不开，没有加入")
    }

    /// Papers are read as titles, everything else as covers, until the reader chooses otherwise.
    /// Search results are always a list: the line under the title says why a file was found.
    var mode: Mode {
        if query.isSearching { return .list }
        return defaults.string(forKey: modeKey).flatMap(Mode.init(rawValue:)) ?? (query.shelf == .kind(.paper) ? .list : .grid)
    }

    private var modeKey: String {
        switch query.shelf {
        case .all: "DDReader.libraryMode.all"
        case let .kind(kind): "DDReader.libraryMode.\(kind.rawValue)"
        case .collection: "DDReader.libraryMode.collection"
        }
    }

    private func refreshControls() {
        modeControl.selectedSegment = mode == .grid ? 0 : 1
        modeControl.isEnabled = !query.isSearching
        sortMenu.isEnabled = !query.isSearching
        sortMenu.toolTip = query.isSearching ? tr("搜索结果按相关程度排") : tr("排序")
        sortMenu.selectItem(at: LibrarySort.allCases.firstIndex(of: query.sort) ?? 0)

        let menu = NSMenu()
        let name = [query.shelf.title, query.filter?.title].compactMap { $0 }.joined(separator: " · ")
        menu.addItem(withTitle: name, action: nil, keyEquivalent: "")
        for shelf in [LibraryShelf.all] + LibraryKind.allCases.map(LibraryShelf.kind) {
            menu.addItem(LibraryMenuItem("\(shelf.title)  \(result.shelfCounts[shelf] ?? 0)", on: query.shelf == shelf) { [weak self] in
                self?.choose(shelf: shelf)
            })
        }
        menu.addItem(.separator())
        for filter in LibraryFilter.allCases {
            let chosen = query.filter == filter
            menu.addItem(LibraryMenuItem("\(filter.title)  \(result.filterCounts[filter] ?? 0)", on: chosen) { [weak self] in
                self?.choose(filter: chosen ? nil : filter)
            })
        }
        menu.addItem(.separator())
        for collection in store.collections {
            let shelf = LibraryShelf.collection(collection)
            menu.addItem(LibraryMenuItem("\(collection)  \(result.shelfCounts[shelf] ?? 0)", on: query.shelf == shelf) { [weak self] in
                self?.choose(shelf: shelf)
            })
        }
        menu.addItem(LibraryMenuItem(tr("新建合集…")) { [weak self] in self?.askForCollection(adding: []) })
        filterMenu.menu = menu
    }

    private func refreshEmptyState(isEmpty: Bool) {
        let hasTextResults = query.isSearching && (!textResult.groups.isEmpty || !textResult.unsearchable.isEmpty)
        let nothing = !isEmpty && result.matches.isEmpty && !hasTextResults && !isTextSearchPending
        for view in [emptyTitle, emptyDetail] { view.isHidden = !nothing }
        emptyButton.isHidden = true
        guard nothing else { return }
        if query.isSearching {
            emptyTitle.stringValue = tr("没有找到「\(query.words.trimmingCharacters(in: .whitespaces))」")
            if result.matchesEverywhere > 0 {
                emptyDetail.stringValue = tr("现在只在「\(shelfTitle)」里找，整个书库里有 \(result.matchesEverywhere) 个。")
                emptyButton.title = tr("在全部里看")
                emptyButton.restyle()
                emptyButton.isHidden = false
            } else {
                emptyDetail.stringValue = tr("少打几个字，或者换成作者、文件名、笔记里写过的话。")
            }
        } else if store.remaining > 0 {
            emptyTitle.stringValue = tr("正在整理…")
            emptyDetail.stringValue = tr("读出标题和作者之后就会出现在这里。")
        } else {
            emptyTitle.stringValue = tr("这里还没有文件")
            if case .collection = query.shelf {
                emptyDetail.stringValue = tr("在一本书上点右键，选「加入合集」。")
            } else {
                emptyDetail.stringValue = tr("分错类的文件，可以点右键，在「类型」里改。")
            }
        }
    }

    private var shelfTitle: String {
        [query.shelf.title, query.filter?.title].compactMap { $0 }.joined(separator: " · ")
    }

    override func layout() {
        super.layout()
        let wide = bounds.width >= Self.sidebarMinimum && welcome.isHidden
        sidebar.isHidden = !wide
        filterMenu.isHidden = wide || !welcome.isHidden
        welcome.frame = bounds
        sidebar.frame = CGRect(x: 0, y: 0, width: LibrarySidebar.width, height: bounds.height)
        let left = wide ? LibrarySidebar.width : 0
        let inset = Self.contentInset
        let row = CGRect(x: left + inset, y: 14, width: max(0, bounds.width - left - inset * 2), height: 30)

        func place(_ view: NSView, x: CGFloat, width: CGFloat) {
            let height = min(row.height, max(22, view.intrinsicContentSize.height))
            view.frame = CGRect(x: x, y: row.midY - height / 2, width: max(0, width), height: height)
        }
        // Beside DD助手 in a small window the search gets a line of its own.
        let folded = !wide && row.width < Self.oneLineMinimum
        var right = row.maxX
        for (view, width) in [(addButton, addButton.intrinsicContentSize.width), (modeControl, 78), (sortMenu, 132)] as [(NSView, CGFloat)] {
            // A very narrow window keeps the search and gives up the sorting first.
            let fits = view === addButton || row.width >= (view === sortMenu ? 520 : 290)
            if view !== addButton { view.isHidden = !fits || !welcome.isHidden }
            guard fits else { continue }
            place(view, x: right - width, width: width)
            right -= width + 10
        }
        var start = row.minX
        if !wide {
            place(filterMenu, x: start, width: min(116, right - start))
            start += 126
        }
        var top = row.maxY + 12
        if folded {
            searchField.frame = CGRect(x: row.minX, y: row.maxY + 8, width: row.width, height: row.height)
            top += row.height + 8
        } else {
            place(searchField, x: start, width: right - start)
        }
        // 52 is the magnifier before the words and the clear button after them.
        let hint = FittingText.pick(Self.searchHints, font: searchField.font ?? .systemFont(ofSize: 13), width: searchField.frame.width - 52)
        if searchField.placeholderString != hint { searchField.placeholderString = hint }
        if !issueLabel.isHidden {
            let height = ceil(issueLabel.sizeThatFits(NSSize(width: row.width, height: 60)).height)
            issueLabel.frame = CGRect(x: row.minX, y: top, width: row.width, height: height)
            top += height + 8
        }
        let showsNarrowFooter = !wide && welcome.isHidden && indexFooter.isNeeded && bounds.height >= 160
        indexFooter.isHidden = !showsNarrowFooter
        let footerHeight: CGFloat = showsNarrowFooter ? indexFooter.preferredHeight(forWidth: max(0, bounds.width - left)) : 0
        if showsNarrowFooter {
            let fy = max(100, bounds.height - footerHeight)
            indexFooter.frame = CGRect(x: left, y: fy, width: max(0, bounds.width - left), height: bounds.height - fy)
        }

        let area = CGRect(x: left, y: top, width: max(0, bounds.width - left),
                          height: max(0, bounds.height - top - (showsNarrowFooter ? indexFooter.frame.height : 0)))
        let libraryIsEmpty = !welcome.isHidden
        let hasTextResults = query.isSearching && !libraryIsEmpty && (!textResult.groups.isEmpty || !textResult.unsearchable.isEmpty)
        if !hasTextResults {
            searchResultsView.isHidden = true
            resultsDivider.isHidden = true
            scroll.isHidden = libraryIsEmpty
            if scroll.frame != area {
                scroll.frame = area
                collectionView.collectionViewLayout?.invalidateLayout()
            }
        } else if result.matches.isEmpty {
            scroll.isHidden = true
            resultsDivider.isHidden = true
            let collapsed = CGRect(x: area.minX, y: area.minY, width: area.width, height: 0)
            if scroll.frame != collapsed {
                scroll.frame = collapsed
                collectionView.collectionViewLayout?.invalidateLayout()
            }
            searchResultsView.isHidden = false
            searchResultsView.frame = area
        } else {
            scroll.isHidden = false
            let estimatedMeta = CGFloat(result.matches.count) * LibraryRowView.height + LibraryHeaderView.titleHeight + LibraryHeaderView.columnsHeight + 20
            let metaHeight = min(floor(area.height * 0.42), max(110, estimatedMeta))
            let topArea = CGRect(x: area.minX, y: area.minY, width: area.width, height: metaHeight)
            if scroll.frame != topArea {
                scroll.frame = topArea
                collectionView.collectionViewLayout?.invalidateLayout()
            }
            resultsDivider.isHidden = false
            resultsDivider.frame = CGRect(x: area.minX, y: topArea.maxY, width: area.width, height: 1)
            searchResultsView.isHidden = false
            searchResultsView.frame = CGRect(x: area.minX, y: topArea.maxY + 1, width: area.width,
                                             height: max(0, area.height - metaHeight - 1))
        }
        let middle = area.minY + area.height * 0.36
        emptyTitle.frame = CGRect(x: area.minX + 20, y: middle, width: max(0, area.width - 40), height: 22)
        emptyDetail.frame = CGRect(x: area.minX + 20, y: middle + 28, width: max(0, area.width - 40), height: 36)
        let button = emptyButton.intrinsicContentSize
        emptyButton.frame = CGRect(x: area.midX - button.width / 2, y: middle + 58, width: button.width, height: button.height)
    }

    private static var searchHints: [String] {
        [tr("搜书名、作者、关键词，也搜你的笔记"), tr("搜书名、作者、笔记"), tr("搜索书库")]
    }

    // MARK: Choosing

    func choose(shelf: LibraryShelf) {
        query.shelf = shelf
        selected = []
        store.forgetUnreadable()
        reload()
        scrollToTop()
    }

    func choose(filter: LibraryFilter?) {
        query.filter = filter
        selected = []
        store.forgetUnreadable()
        reload()
        scrollToTop()
    }

    func search(for words: String) {
        if searchField.stringValue != words { searchField.stringValue = words }
        guard words != query.words else { return }
        query.words = words
        selected = []
        store.forgetUnreadable()
        reload()
        scrollToTop()
    }

    private func scrollToTop() {
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    func focusSearch() {
        guard welcome.isHidden else { return }
        window?.makeFirstResponder(searchField)
        searchField.currentEditor()?.selectAll(nil)
    }

    @objc private func searchChanged() { search(for: searchField.stringValue) }

    @objc private func sortChanged() {
        guard let raw = sortMenu.selectedItem?.representedObject as? String, let sort = LibrarySort(rawValue: raw) else { return }
        query.sort = sort
        defaults.set(raw, forKey: "DDReader.librarySort")
        reload()
        scrollToTop()
    }

    @objc private func modeChanged() {
        defaults.set((modeControl.selectedSegment == 0 ? Mode.grid : .list).rawValue, forKey: modeKey)
        reload()
    }

    @objc private func chooseFiles() { onChooseFiles?() }

    @objc private func widenSearch() {
        query.shelf = .all
        query.filter = nil
        reload()
    }

    /// Return opens the best match.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard command == #selector(NSResponder.insertNewline(_:)), !textView.hasMarkedText(), query.isSearching else { return false }
        search(for: searchField.stringValue)
        if let first = result.matches.first {
            onOpen?(first.entry.item)
            return true
        }
        if let group = textResult.groups.first, let hit = group.hits.first {
            onOpenMatch?(group.item, hit)
            return true
        }
        return true
    }

    private func clicked(_ id: UUID, _ modifiers: NSEvent.ModifierFlags) {
        if modifiers.contains(.shift), let anchor, let from = result.matches.firstIndex(where: { $0.id == anchor }),
           let to = result.matches.firstIndex(where: { $0.id == id }) {
            selected.formUnion(result.matches[min(from, to)...max(from, to)].map(\.id))
        } else if modifiers.contains(.command) || modifiers.contains(.shift) {
            if selected.remove(id) == nil { selected.insert(id) }
            anchor = id
        } else {
            let hadSelection = !selected.isEmpty
            selected = []
            if hadSelection { refreshVisibleCells() }
            if let item = store.item(id) { onOpen?(item) }
            return
        }
        refreshVisibleCells()
    }

    override func mouseDown(with event: NSEvent) { clearSelection() }

    private func clearSelection() {
        window?.makeFirstResponder(self)
        guard !selected.isEmpty else { return }
        selected = []
        refreshVisibleCells()
    }

    override var acceptsFirstResponder: Bool { true }

    // MARK: Cells

    func numberOfSections(in collectionView: NSCollectionView) -> Int { 2 }

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        shownIDs[section].count
    }

    private func match(at path: IndexPath) -> LibraryMatch? {
        if path.section == 0 {
            return result.continueReading.indices.contains(path.item) ? LibraryMatch(entry: result.continueReading[path.item]) : nil
        }
        return result.matches.indices.contains(path.item) ? result.matches[path.item] : nil
    }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt path: IndexPath) -> NSCollectionViewItem {
        guard let match = self.match(at: path) else {
            let item = collectionView.makeItem(withIdentifier: Cell.add, for: path)
            (item.view as? LibraryAddTileView)?.onClick = { [weak self] in self?.onChooseFiles?() }
            return item
        }
        let kind = path.section == 0 ? Cell.card : shownMode == .grid ? Cell.tile : Cell.row
        let item = collectionView.makeItem(withIdentifier: kind, for: path)
        configure(item.view, match, at: path)
        return item
    }

    private func configure(_ view: NSView, _ match: LibraryMatch, at path: IndexPath) {
        guard let cell = view as? LibraryCellView else { return }
        let id = match.id
        cell.show(match, terms: query.terms, chosen: selected.contains(id))
        cell.onClick = { [weak self] in self?.clicked($0, $1) }
        cell.menuProvider = { [weak self] in self?.menu(for: $0) }
        (cell as? LibraryRowView)?.striped = path.item % 2 == 1
        guard !(cell is LibraryRowView), match.entry.item.shownKind != .paper else {
            cell.cover = nil
            return
        }
        cell.cover = covers.cover(for: match.entry.item) { [weak cell] image in
            if cell?.match?.id == id { cell?.cover = image }
        }
    }

    private func refreshVisibleCells() {
        for item in collectionView.visibleItems() {
            guard let path = collectionView.indexPath(for: item), let match = self.match(at: path) else { continue }
            configure(item.view, match, at: path)
        }
        for path in collectionView.indexPathsForVisibleSupplementaryElements(ofKind: NSCollectionView.elementKindSectionHeader) {
            guard let header = collectionView.supplementaryView(forElementKind: NSCollectionView.elementKindSectionHeader, at: path) else { continue }
            configure(header, section: path.section)
        }
    }

    func collectionView(_ collectionView: NSCollectionView, viewForSupplementaryElementOfKind kind: NSCollectionView.SupplementaryElementKind,
                        at path: IndexPath) -> NSView {
        let view = collectionView.makeSupplementaryView(ofKind: kind, withIdentifier: Cell.header, for: path)
        configure(view, section: path.section)
        return view
    }

    private func configure(_ view: NSView, section: Int) {
        guard let header = view as? LibraryHeaderView else { return }
        if section == 0 {
            header.show(title: tr("继续阅读"), detail: "", columns: false)
        } else {
            header.show(title: headerTitle, detail: headerDetail, columns: shownMode == .list)
        }
    }

    var headerTitle: String { query.isSearching ? tr("找到 \(result.matches.count) 个") : shelfTitle }

    var headerDetail: String {
        if !selected.isEmpty { return tr("已选 \(selected.count) 个，点右键一起处理") }
        guard query.isSearching else { return tr("\(result.matches.count) 个") }
        let kinds = Dictionary(grouping: result.matches, by: { $0.entry.item.shownKind }).mapValues(\.count)
        return LibraryKind.allCases.compactMap { kind in kinds[kind].map { "\(kind.title) \($0)" } }.joined(separator: " · ")
    }

    private var contentWidth: CGFloat { max(200, scroll.contentSize.width - Self.contentInset * 2) }

    func collectionView(_ collectionView: NSCollectionView, layout: NSCollectionViewLayout, sizeForItemAt path: IndexPath) -> NSSize {
        // Tiles reach a little past the text edge, because each one has room for its shadow.
        let width = contentWidth
        if path.section == 0 {
            let columns: CGFloat = width >= 620 ? 3 : width >= 400 ? 2 : 1
            return NSSize(width: ((width - 12 * (columns - 1)) / columns).rounded(.down), height: LibraryCardView.height)
        }
        guard shownMode == .grid else { return NSSize(width: width, height: LibraryRowView.height) }
        let room = width + LibraryTileView.margin * 2
        let columns = max(2, ((room + Self.tileGap) / (Self.tileWidth + Self.tileGap)).rounded(.down))
        let tile = ((room - Self.tileGap * (columns - 1)) / columns).rounded(.down)
        return NSSize(width: tile, height: LibraryTileView.height(forWidth: tile))
    }

    func collectionView(_ collectionView: NSCollectionView, layout: NSCollectionViewLayout, insetForSectionAt section: Int) -> NSEdgeInsets {
        let inset = Self.contentInset
        if section == 0 {
            return shownIDs[0].isEmpty ? NSEdgeInsets() : NSEdgeInsets(top: 0, left: inset, bottom: 18, right: inset)
        }
        let side = shownMode == .grid ? inset - LibraryTileView.margin : inset
        return NSEdgeInsets(top: 0, left: side, bottom: 24, right: side)
    }

    func collectionView(_ collectionView: NSCollectionView, layout: NSCollectionViewLayout,
                        minimumLineSpacingForSectionAt section: Int) -> CGFloat {
        section == 0 ? 12 : shownMode == .grid ? 14 : 0
    }

    func collectionView(_ collectionView: NSCollectionView, layout: NSCollectionViewLayout,
                        minimumInteritemSpacingForSectionAt section: Int) -> CGFloat {
        section == 0 ? 12 : shownMode == .grid ? Self.tileGap : 0
    }

    func collectionView(_ collectionView: NSCollectionView, layout: NSCollectionViewLayout, referenceSizeForHeaderInSection section: Int) -> NSSize {
        if section == 0, shownIDs[0].isEmpty { return .zero }
        if section == 1, result.matches.isEmpty { return .zero }
        let columns = section == 1 && shownMode == .list ? LibraryHeaderView.columnsHeight : 0
        return NSSize(width: scroll.contentSize.width, height: LibraryHeaderView.titleHeight + columns)
    }

    // MARK: Menus

    /// The menu acts on the whole selection when the file clicked is part of it.
    func menu(for id: UUID) -> NSMenu? {
        guard let item = store.item(id) else { return nil }
        let ids = selected.contains(id) ? selected : [id]
        let chosen = store.items.filter { ids.contains($0.id) }
        let menu = NSMenu()
        if ids.count == 1 {
            menu.addItem(LibraryMenuItem(tr("打开")) { [weak self] in self?.onOpen?(item) })
            menu.addItem(LibraryMenuItem(tr("编辑标题和作者…")) { [weak self] in self?.editDetails(of: item) })
        } else {
            menu.addItem(withTitle: tr("已选 \(ids.count) 个"), action: nil, keyEquivalent: "").isEnabled = false
        }
        menu.addItem(.separator())

        let kinds = NSMenu()
        for kind in LibraryKind.allCases {
            kinds.addItem(LibraryMenuItem(kind.title, on: chosen.allSatisfy { $0.shownKind == kind }) { [weak self] in
                self?.store.setKind(kind, for: ids)
            })
        }
        menu.addItem(withTitle: tr("类型"), action: nil, keyEquivalent: "").submenu = kinds

        let collections = NSMenu()
        for name in store.collections {
            let member = chosen.allSatisfy { $0.collections.contains(name) }
            collections.addItem(LibraryMenuItem(name, on: member) { [weak self] in
                self?.store.setCollection(name, contains: !member, for: ids)
            })
        }
        if !store.collections.isEmpty { collections.addItem(.separator()) }
        collections.addItem(LibraryMenuItem(tr("新建合集…")) { [weak self] in self?.askForCollection(adding: ids) })
        menu.addItem(withTitle: tr("加入合集"), action: nil, keyEquivalent: "").submenu = collections

        if !chosen.allSatisfy({ $0.progress == .finished }) {
            menu.addItem(LibraryMenuItem(tr("标为读完")) { [weak self] in self?.store.setMark(.finished, for: ids) })
        }
        if chosen.contains(where: { $0.mark == .finished }) {
            menu.addItem(LibraryMenuItem(tr("取消「读完」标记")) { [weak self] in self?.store.setMark(nil, for: ids) })
        }
        if !chosen.allSatisfy({ $0.progress == .unread }) {
            menu.addItem(LibraryMenuItem(tr("标为未读")) { [weak self] in self?.store.setMark(.unread, for: ids) })
        }
        if ids.count == 1, store.searchIndex != nil, !item.path.isEmpty, !store.missing.contains(id) {
            let url = URL(fileURLWithPath: item.path)
            if LibraryFiles.isOnThisMac(url), PDFDocument(url: url)?.isLocked == true {
                menu.addItem(LibraryMenuItem(tr("为加密 PDF 建立索引…")) { [weak self] in
                    self?.onIndexLockedBook?(item)
                })
            }
        }
        if ids.count == 1, !item.path.isEmpty, !store.missing.contains(id) {
            menu.addItem(LibraryMenuItem(tr("在访达中显示")) {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)])
            })
        }
        menu.addItem(.separator())
        menu.addItem(LibraryMenuItem(tr("从书库移除…")) { [weak self] in self?.confirmRemoval(of: chosen) })
        return menu
    }

    private func menu(forCollection name: String) -> NSMenu {
        let menu = NSMenu()
        menu.addItem(LibraryMenuItem(tr("改名…")) { [weak self] in
            self?.askForName(tr("给「\(name)」改个名字"), initial: name, button: tr("改名")) { [weak self] in
                guard let self else { return }
                let isShown = self.query.shelf == .collection(name)
                self.store.renameCollection(name, to: $0)
                let new = $0.trimmingCharacters(in: .whitespacesAndNewlines)
                if isShown, self.store.collections.contains(new) { self.choose(shelf: .collection(new)) }
            }
        })
        menu.addItem(LibraryMenuItem(tr("删除合集")) { [weak self] in
            guard let self, let window = self.window else { return }
            let alert = NSAlert()
            alert.messageText = tr("删除合集「\(name)」？")
            alert.informativeText = tr("里面的文件还在书库里，只是不再归在一起。")
            alert.addButton(withTitle: tr("删除合集"))
            alert.addButton(withTitle: tr("取消"))
            alert.beginSheetModal(for: window) { [weak self] response in
                if response == .alertFirstButtonReturn { self?.store.removeCollection(name) }
            }
        })
        return menu
    }

    private func askForCollection(adding ids: Set<UUID>) {
        askForName(tr("新建合集"), initial: "", button: tr("新建")) { [weak self] in
            guard let self, let name = self.store.addCollection($0) else { return }
            if ids.isEmpty {
                self.choose(shelf: .collection(name))
            } else {
                self.store.setCollection(name, contains: true, for: ids)
            }
        }
    }

    private func askForName(_ message: String, initial: String, button: String, then: @escaping @MainActor @Sendable (String) -> Void) {
        guard let window else { return }
        let field = NSTextField(string: initial)
        field.frame = CGRect(x: 0, y: 0, width: 260, height: 24)
        field.setAccessibilityLabel(tr("合集名称"))
        let alert = NSAlert()
        alert.messageText = message
        alert.accessoryView = field
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: tr("取消"))
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { response in
            if response == .alertFirstButtonReturn { then(field.stringValue) }
        }
    }

    private func editDetails(of item: LibraryItem) {
        guard let window else { return }
        let title = NSTextField(string: item.shownTitle)
        let authors = NSTextField(string: item.shownAuthors.joined(separator: ", "))
        let year = NSTextField(string: item.shownYear.map(String.init) ?? "")
        let form = NSGridView(numberOfColumns: 2, rows: 0)
        for (name, field) in [(tr("标题"), title), (tr("作者"), authors), (tr("年份"), year)] {
            field.setAccessibilityLabel(name)
            form.addRow(with: [NSTextField(labelWithString: name), field])
        }
        form.rowSpacing = 8
        form.column(at: 0).xPlacement = .trailing
        form.rowAlignment = .firstBaseline
        title.widthAnchor.constraint(equalToConstant: 300).isActive = true
        form.setFrameSize(form.fittingSize)
        let alert = NSAlert()
        alert.messageText = tr("编辑标题和作者")
        alert.informativeText = tr("只改书库里的显示，不会改动文件。作者之间用逗号隔开；清空一栏就恢复自动识别的结果。")
        alert.accessoryView = form
        alert.addButton(withTitle: tr("保存"))
        alert.addButton(withTitle: tr("取消"))
        alert.window.initialFirstResponder = title
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.store.setDetails(title: title.stringValue, authors: authors.stringValue, year: year.stringValue, for: item.id)
        }
    }

    private func confirmRemoval(of items: [LibraryItem]) {
        guard let window, let first = items.first else { return }
        let alert = NSAlert()
        alert.messageText = items.count == 1 ? tr("从书库移除「\(first.shownTitle)」？") : tr("从书库移除这 \(items.count) 个文件？")
        alert.informativeText = tr("原 PDF 和你的笔记都会保留，阅读进度会清掉。重新打开它，就会再回到书库。")
        alert.addButton(withTitle: tr("移除"))
        alert.addButton(withTitle: tr("取消"))
        let ids = Set(items.map(\.id))
        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertFirstButtonReturn { self?.onRemove?(ids) }
        }
    }

    // MARK: Dropping files

    private func files(_ sender: NSDraggingInfo) -> [URL] {
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.filter { LibraryFiles.isPDF($0) || $0.hasDirectoryPath }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !files(sender).isEmpty else { return [] }
        alphaValue = 0.75
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { alphaValue = 1 }
    override func draggingEnded(_ sender: NSDraggingInfo) { alphaValue = 1 }

    /// One PDF opens, as it always did. More than one, or a folder, goes into the library.
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        alphaValue = 1
        let urls = files(sender)
        guard let first = urls.first else { return false }
        if urls.count == 1, LibraryFiles.isPDF(first) { onOpenURL?(first) } else { onAdd?(urls) }
        return true
    }
}

/// A menu item that runs a closure.
@MainActor
final class LibraryMenuItem: NSMenuItem {
    private let run: () -> Void

    init(_ title: String, on: Bool = false, run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(LibraryMenuItem.chosen), keyEquivalent: "")
        target = self
        state = on ? .on : .off
    }

    required init(coder: NSCoder) { fatalError("Programmatic item") }

    @objc private func chosen() { run() }
}

/// Compact bottom bar shown only in narrow windows (when the sidebar is folded away) to surface
/// full-text indexing status, Pause/Resume, and encrypted-PDF indexing opt-in without entering `y < 100`.
@MainActor
private final class NarrowIndexFooter: NSView {
    var progress = IndexProgress() {
        didSet {
            guard progress != oldValue else { return }
            refresh()
        }
    }
    var onTogglePause: (() -> Void)?
    var onIndexLocked: (() -> Void)?

    var isNeeded: Bool { progress.state != .idle || progress.skippedLockedCount > 0 }

    private let divider = SurfaceView(fill: Theme.divider)
    private let statusLabel = NSTextField(labelWithString: "")
    private let pauseButton = PillButton(title: "", target: nil, action: nil)
    private let lockedButton = PillButton(title: "", target: nil, action: nil)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        statusLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        statusLabel.textColor = Theme.textSecondary
        statusLabel.lineBreakMode = .byTruncatingTail

        pauseButton.controlSize = .small
        pauseButton.target = self
        pauseButton.action = #selector(togglePause)
        pauseButton.restyle()

        lockedButton.controlSize = .small
        lockedButton.title = tr("为加密 PDF 建立索引…")
        lockedButton.target = self
        lockedButton.action = #selector(indexLocked)
        lockedButton.restyle()

        for child in [divider, statusLabel, pauseButton, lockedButton] as [NSView] {
            addSubview(child)
        }
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }
    override var isFlipped: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.chrome.setFill()
        bounds.fill()
    }

    func preferredHeight(forWidth width: CGFloat) -> CGFloat { 36 }

    private func refresh() {
        let hasProgress = progress.state != .idle
        let hasLocked = progress.skippedLockedCount > 0
        pauseButton.isHidden = !hasProgress
        lockedButton.isHidden = !hasLocked

        if progress.state == .indexing {
            statusLabel.stringValue = tr("正在建立全文索引 \(progress.completedBooks) / \(progress.totalBooks)…")
            pauseButton.title = tr("暂停")
            pauseButton.restyle()
        } else if progress.state == .paused {
            statusLabel.stringValue = tr("全文索引已暂停（\(progress.completedBooks) / \(progress.totalBooks)）")
            pauseButton.title = tr("继续")
            pauseButton.restyle()
        } else if hasLocked {
            statusLabel.stringValue = tr("\(progress.skippedLockedCount) 本加密 PDF 未建索引")
        } else {
            statusLabel.stringValue = ""
        }

        if hasLocked {
            lockedButton.title = tr("为加密 PDF 建立索引…")
            lockedButton.restyle()
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        divider.frame = CGRect(x: 0, y: 0, width: bounds.width, height: 1)
        var right = bounds.width - 14
        if !lockedButton.isHidden {
            let size = lockedButton.intrinsicContentSize
            let width = min(ceil(size.width), bounds.width * 0.48)
            lockedButton.frame = CGRect(x: right - width, y: (bounds.height - size.height) / 2, width: width, height: size.height)
            right -= width + 8
        }
        if !pauseButton.isHidden {
            let size = pauseButton.intrinsicContentSize
            let width = min(ceil(size.width), max(48, right - 14))
            pauseButton.frame = CGRect(x: right - width, y: (bounds.height - size.height) / 2, width: width, height: size.height)
            right -= width + 8
        }
        statusLabel.frame = CGRect(x: 14, y: 10, width: max(20, right - 14), height: 16)
    }

    @objc private func togglePause() { onTogglePause?() }
    @objc private func indexLocked() { onIndexLocked?() }
}
