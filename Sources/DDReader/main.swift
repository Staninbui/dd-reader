import AppKit
import PDFKit
import UniformTypeIdentifiers

@MainActor
final class Application: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    private let window = ReadingWindow(contentRect: NSRect(x: 0, y: 0, width: 940, height: 740),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                  backing: .buffered, defer: false)
    private let history = ReadingHistory(storageURL: ReadingHistory.defaultStorageURL())
    private let notes = NoteStore(storageURL: NoteStore.defaultStorageURL())
    private let library = LibraryStore(storageURL: LibraryStore.defaultStorageURL(),
                                       coverDirectory: LibraryStore.defaultCoverDirectory())
    private let notion = NotionConnectionController()
    private lazy var notionSendCoordinator = NotionSendCoordinator(connection: notion, noteStore: notes)
    private var settingsWindow: NotionSettingsWindowController?
    private var previewWindow: NotionPreviewWindowController?
    private var sendConfirmationWindow: NotionSendConfirmationWindowController?
    private var sendQueueWindow: NotionSendQueueWindowController?
    private var aiSettingsWindow: AISettingsWindowController?
    private var live2DPanel: Live2DPanelController?
    private lazy var obsidianExport = ObsidianExportController(window: window, reader: { [weak self] in self?.reader ?? Reader() }, notes: notes)
    private let vocabulary = VocabularyStore(storageURL: VocabularyStore.defaultStorageURL())
    private lazy var ankiExport = AnkiExportController(window: window, reader: { [weak self] in self?.reader ?? Reader() }, vocabulary: vocabulary)
    private var initialReader: Reader?
    private var reader: Reader { workspace?.reader ?? initialReader ?? Reader() }
    private lazy var annotatedPDFExport = AnnotatedPDFExportController(window: window, reader: { [weak self] in self?.reader ?? Reader() })
    private lazy var formSave = FormSaveController(window: window, reader: { [weak self] in self?.reader ?? Reader() })
    /// Reads a file through before it opens, so that a long one does not hold up the window.
    private lazy var opening = BookOpening(fingerprints: FileFingerprints())
    private var openingNotice: NSView?
    private var initialHUD: ReaderHUD?
    private var hud: ReaderHUD? { workspace?.hud ?? initialHUD }
    private let lookupGestureMenu = LookupGestureMenu()
    private lazy var referenceMenu = ReferenceMenu(preview: { [weak self] in self?.workspace?.references }, isOnPage: { [weak self] in
        guard let self else { return false }
        return self.reader.view.document != nil && !self.window.showsLibrary
    })
    private let translationLanguageMenu = TranslationLanguageMenu()
    private let recentMenu = NSMenu(title: tr("最近打开"))
    private let recentPopover = NSPopover()
    private var popoverList: RecentListView?
    private lazy var toolbar = MainToolbar(actions: .init(
        target: self, library: #selector(toggleLibrary), outline: #selector(toggleOutline), history: #selector(travelHistory(_:)),
        recent: #selector(toggleRecentPopover), open: #selector(choose), mode: #selector(changeMode),
        window: window, split: #selector(toggleSplit), find: #selector(ReadingWindow.openSearch),
        notes: #selector(ReadingWindow.toggleNotesSidebar), assistant: #selector(toggleAssistant)))
    private let assistantSession = AssistantSession()
    private lazy var assistantBridge = AssistantBridge(reader: { [weak self] in self?.reader ?? Reader() },
                                                       allReaders: { [weak self] in self?.workspace?.panes.map(\.reader) ?? [] },
                                                       notes: notes, history: history, vocabulary: vocabulary,
                                                       obsidian: obsidianExport, anki: ankiExport, annotatedPDF: annotatedPDFExport)
    private lazy var assistantPanel = AssistantPanel(session: assistantSession)
    private var memoryWindow: UserMemoryWindowController?
    private var wordBookWindow: WordBookWindowController?
    private var glossaryWindow: GlossaryWindowController?
    private lazy var welcome = WelcomeView(openTarget: self, openAction: #selector(choose), sampleAction: #selector(openSample))
    private lazy var libraryView = LibraryView(store: library, notes: notes, welcome: welcome)
    /// Holds DD助手 while the library is on screen.
    private let assistantDock = AssistantDock()
    private var libraryTrailing: NSLayoutConstraint?
    private let languageMenu = AppLanguageMenu()
    private var reopens = false
    private var notesCount = 0
    private var workspace: ReadingWorkspace?

    func applicationDidFinishLaunching(_ notification: Notification) {
        applyFallbackIcon()
        ScanReadiness().repairIfAsked()
        history.load()
        notes.load()
        library.load()
        library.sync(with: history.records)
        library.takeOver(documents: notes.notedDocuments())
        vocabulary.load()
        notion.loadSavedState()
        notionSendCoordinator.loadQueueAndReconcileOnLaunch()
        notionSendCoordinator.startMonitoring()
        notion.addObserver { [weak self] in
            guard let self else { return }
            self.previewWindow?.updateTarget(self.notion.selectedTarget)
            self.sendConfirmationWindow?.refreshState()
        }
        let menu = NSMenu()
        func submenu(_ title: String) -> NSMenu {
            let item = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
            let sub = NSMenu(title: title)
            item.submenu = sub
            return sub
        }
        let appMenu = submenu("DD Reader")
        appMenu.addItem(withTitle: tr("关于 DD Reader"), action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: tr("设置…"), action: #selector(openSettings), keyEquivalent: ",").target = self
        appMenu.addItem(withTitle: tr("Notion 发送队列…"), action: #selector(openNotionSendQueueMenu), keyEquivalent: "").target = self
        appMenu.addItem(withTitle: tr("AI 设置…"), action: #selector(openAISettings(_:)), keyEquivalent: "").target = self
        appMenu.addItem(withTitle: tr("Obsidian 导出设置…"), action: #selector(chooseObsidianVault), keyEquivalent: "").target = self
        appMenu.addItem(withTitle: tr("Anki 生词卡设置…"), action: #selector(chooseAnkiFolder), keyEquivalent: "").target = self
        let onlineItem = appMenu.addItem(withTitle: tr("联网功能"), action: nil, keyEquivalent: "")
        let onlineMenu = NSMenu(title: tr("联网功能"))
        onlineItem.submenu = onlineMenu
        for feature in OnlineFeature.allCases {
            let item = onlineMenu.addItem(withTitle: feature.title, action: #selector(toggleOnlineFeature(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = feature.rawValue
            item.state = OnlineConsent.mark(feature)
            OnlineAccess.shared.addObserver { [weak item] in item?.state = OnlineConsent.mark(feature) }
        }
        languageMenu.install(in: appMenu)
        languageMenu.onReopen = { [weak self] in
            self?.reopens = true
            NSApp.terminate(nil)
        }
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: tr("退出 DD Reader"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let file = submenu(tr("文件"))
        file.addItem(withTitle: tr("打开…"), action: #selector(choose), keyEquivalent: "o").target = self
        let addToLibrary = file.addItem(withTitle: tr("添加到书库…"), action: #selector(chooseForLibrary), keyEquivalent: "o")
        addToLibrary.keyEquivalentModifierMask = [.command, .shift]
        addToLibrary.target = self
        let recentItem = file.addItem(withTitle: tr("最近打开"), action: nil, keyEquivalent: "")
        recentItem.submenu = recentMenu
        file.addItem(.separator())
        file.addItem(withTitle: tr("存储填好的表单"), action: #selector(saveForm), keyEquivalent: "s").target = self
        file.addItem(.separator())
        let exportBook = file.addItem(withTitle: tr("导出本书笔记到 Obsidian"), action: #selector(exportBookToObsidian), keyEquivalent: "e")
        exportBook.keyEquivalentModifierMask = [.command, .shift]
        exportBook.target = self
        file.addItem(withTitle: tr("导出全部笔记到 Obsidian"), action: #selector(exportAllToObsidian), keyEquivalent: "").target = self
        let exportWords = file.addItem(withTitle: tr("导出全部生词卡到 Anki"), action: #selector(exportAllToAnki), keyEquivalent: "e")
        exportWords.keyEquivalentModifierMask = [.command, .option]
        exportWords.target = self
        file.addItem(withTitle: tr("导出本书生词卡到 Anki"), action: #selector(exportBookToAnki), keyEquivalent: "").target = self
        file.addItem(withTitle: tr("导出带批注的 PDF…"), action: #selector(exportAnnotatedPDF), keyEquivalent: "").target = self
        file.addItem(.separator())
        file.addItem(withTitle: tr("关闭"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let edit = submenu(tr("编辑"))
        edit.addItem(withTitle: tr("撤销"), action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: tr("重做"), action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: tr("剪切"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: tr("复制"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: tr("粘贴"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: tr("全选"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(.separator())
        let find = edit.addItem(withTitle: tr("查找…"), action: #selector(ReadingWindow.openSearch), keyEquivalent: "f")
        find.target = window
        let findNext = edit.addItem(withTitle: tr("查找下一处"), action: #selector(ReadingWindow.nextSearchMatch), keyEquivalent: "g")
        findNext.target = window
        findNext.keyEquivalentModifierMask = [.command, .option]
        let findPrev = edit.addItem(withTitle: tr("查找上一处"), action: #selector(ReadingWindow.previousSearchMatch), keyEquivalent: "g")
        findPrev.target = window
        findPrev.keyEquivalentModifierMask = [.command, .option, .shift]
        let navigation = submenu(tr("导航"))
        for (title, command, key) in [(tr("我的书库"), #selector(toggleLibrary), "b"),
                                      (tr("后退"), #selector(previousLocation), "["),
                                      (tr("前进"), #selector(nextLocation), "]"),
                                      (tr("显示或隐藏目录"), #selector(toggleOutline), "t"),
                                      (tr("前往文件页"), #selector(editPage), "g")] {
            let item = navigation.addItem(withTitle: title, action: command, keyEquivalent: key)
            item.target = self
        }
        navigation.addItem(.separator())
        let columns = navigation.addItem(withTitle: tr("按栏阅读"), action: #selector(toggleColumns), keyEquivalent: "c")
        columns.keyEquivalentModifierMask = [.command, .shift]
        columns.target = self
        let splitItem = navigation.addItem(withTitle: tr("左右并排阅读"), action: #selector(toggleSplit), keyEquivalent: "\\")
        splitItem.target = self
        let switchSplitItem = navigation.addItem(withTitle: tr("切换到另一边"), action: #selector(switchActivePane), keyEquivalent: "\\")
        switchSplitItem.keyEquivalentModifierMask = [.command, .option]
        switchSplitItem.target = self
        let night = navigation.addItem(withTitle: tr("页面变暗"), action: #selector(toggleNightPages), keyEquivalent: "m")
        night.keyEquivalentModifierMask = [.command, .shift]
        night.target = self
        referenceMenu.install(in: navigation)
        let lookup = submenu(tr("查询"))
        func action(_ title: String, _ selector: Selector, _ key: String, shift: Bool = false) {
            let item = lookup.addItem(withTitle: title, action: selector, keyEquivalent: key)
            item.target = window
            item.keyEquivalentModifierMask = shift ? [.command, .shift] : .command
        }
        action(tr("查询选区"), #selector(ReadingWindow.querySelection), "d")
        action(tr("整句 / 恢复选区"), #selector(ReadingWindow.toggleSentence), "d", shift: true)
        action(tr("固定 / 浮动"), #selector(ReadingWindow.toggleSidebar), "s", shift: true)
        action(tr("显示或隐藏笔记侧栏"), #selector(ReadingWindow.toggleNotesSidebar), "l", shift: true)
        action(tr("高亮选区"), #selector(ReadingWindow.highlightSelection), "h", shift: true)
        let markAs = lookup.addItem(withTitle: tr("标记选区为"), action: nil, keyEquivalent: "")
        let markMenu = NSMenu(title: tr("标记选区为"))
        for kind in MarkKind.menuChoices {
            let item = markMenu.addItem(withTitle: kind.title, action: #selector(ReadingWindow.markSelectionAs(_:)), keyEquivalent: "")
            item.target = window
            item.representedObject = kind.token
            item.image = MarkSwatch.image(for: kind)
        }
        markAs.submenu = markMenu
        let removeHL = lookup.addItem(withTitle: tr("移除选区内的高亮"), action: #selector(ReadingWindow.removeHighlightsInSelection), keyEquivalent: "")
        removeHL.target = window
        action(tr("记一笔"), #selector(ReadingWindow.composeNote), "n", shift: true)
        for (title, selector, key) in [(tr("加便签"), #selector(ReadingWindow.addStickyNote), "n"),
                                       (tr("加文本框"), #selector(ReadingWindow.addTextBox), "t")] {
            let item = lookup.addItem(withTitle: title, action: selector, keyEquivalent: key)
            item.target = window
            item.keyEquivalentModifierMask = [.command, .option]
        }
        action(tr("返回正文"), #selector(ReadingWindow.returnToText), "\r", shift: true)
        let wordBook = lookup.addItem(withTitle: tr("生词本…"), action: #selector(openWordBook), keyEquivalent: "b")
        wordBook.keyEquivalentModifierMask = [.command, .shift]
        wordBook.target = self
        let glossary = lookup.addItem(withTitle: tr("本书术语表…"), action: #selector(openGlossary), keyEquivalent: "b")
        glossary.keyEquivalentModifierMask = [.command, .option]
        glossary.target = self
        let wordMarks = lookup.addItem(withTitle: tr("标出查过的词"), action: #selector(toggleWordMarks), keyEquivalent: "u")
        wordMarks.keyEquivalentModifierMask = [.command, .shift]
        wordMarks.target = self
        lookupGestureMenu.install(in: lookup)
        translationLanguageMenu.install(in: lookup)
        let assistantMenu = submenu(tr("DD助手"))
        assistantMenu.addItem(withTitle: tr("显示或隐藏DD助手"), action: #selector(toggleAssistant), keyEquivalent: "j").target = self
        assistantMenu.addItem(withTitle: tr("新对话"), action: #selector(newAssistantChat), keyEquivalent: "").target = self
        assistantMenu.addItem(.separator())
        assistantMenu.addItem(withTitle: tr("关于你的记忆…"), action: #selector(openMemoryWindow), keyEquivalent: "").target = self
        let companion = submenu(tr("精灵"))
        let live2D = companion.addItem(withTitle: tr("显示或隐藏精灵（Live2D 原型）"), action: #selector(toggleLive2DPrototype), keyEquivalent: "j")
        live2D.keyEquivalentModifierMask = [.command, .shift]
        live2D.target = self
        let talk = companion.addItem(withTitle: tr("和精灵说话…"), action: #selector(talkToCompanion), keyEquivalent: "k")
        talk.keyEquivalentModifierMask = [.command, .shift]
        talk.target = self
        let help = submenu(tr("帮助"))
        help.addItem(withTitle: tr("快速上手"), action: #selector(showQuickStart), keyEquivalent: "").target = self
        help.addItem(withTitle: tr("打开示例文档"), action: #selector(openSample), keyEquivalent: "").target = self
        help.addItem(withTitle: tr("快捷键一览"), action: #selector(showShortcuts), keyEquivalent: "").target = self
        help.addItem(.separator())
        help.addItem(withTitle: tr("DD Reader 项目主页"), action: #selector(openHomepage), keyEquivalent: "").target = self
        NSApp.helpMenu = help
        NSApp.mainMenu = menu

        window.title = "DD Reader"
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 520, height: 320)
        let content = window.contentView!
        let firstReader = Reader(history: history, notes: notes)
        initialReader = firstReader
        window.reader = firstReader
        let dictionary = DictionarySession(offline: OfflineDictionary.shared)
        dictionary.vocabulary = vocabulary
        let workspace = ReadingWorkspace(reader: firstReader, dictionary: dictionary)
        self.workspace = workspace
        initialReader = nil
        history.activeReader = { [weak self] in self?.workspace?.reader }
        workspace.makeSplitReader = { [weak self] in
            guard let self else { return Reader() }
            return Reader(history: self.history, notes: self.notes)
        }
        workspace.onPaneCreated = { [weak self] pane in
            self?.wireReader(pane.reader, hud: pane.hud)
        }
        workspace.onPaneClosed = { [weak self] pane in
            self?.unwireReader(pane.reader)
        }
        workspace.beforeClosingPane = { [weak self] pane, proceed in
            guard let self else { proceed(true); return }
            self.formSave.beforeLosingForm(in: pane.reader) { proceed(true) }
        }
        workspace.onActivePaneChange = { [weak self] pane in
            guard let self else { return }
            self.refresh()
            self.assistantSession.bookChanged()
            self.assistantPanel.pageOrSelectionChanged()
            self.live2DPanel?.retarget(reader: pane.reader)
            self.keepCompanionOffAssistant()
            self.updateNotesButton()
        }
        workspace.onSplitStateChange = { [weak self] in
            guard let self else { return }
            self.refresh()
            self.keepCompanionOffAssistant()
            self.live2DPanel?.keepClear(settling: true)
        }
        workspace.notesSidebar.onRequestRelinkFile = { [weak self] expectedFP in
            self?.chooseFileForOfflineNotes(expectedFingerprint: expectedFP)
        }
        workspace.notesSidebar.notionSendCoordinator = notionSendCoordinator
        workspace.notesSidebar.onPreviewNote = { [weak self] note in
            self?.openNotionPreview(for: note)
        }
        workspace.notesSidebar.onSendNote = { [weak self] note in
            self?.openNotionSendConfirmation(for: note)
        }
        workspace.notesSidebar.onOpenSendQueue = { [weak self] in
            self?.openNotionSendQueue()
        }
        workspace.notesSidebar.onExportToObsidian = { [weak self] in
            self?.exportBookToObsidian()
        }
        opening.onSlow = { [weak self] name in self?.showOpening(name) }
        welcome.onDrop = { [weak self] url in self?.open(url) }
        welcome.onAdd = { [weak self] urls in self?.library.add(urls) }
        libraryView.onOpen = { [weak self] item in self?.open(item) }
        libraryView.onOpenInOtherPane = { [weak self] item in self?.openInOtherPane(item) }
        libraryView.onOpenURL = { [weak self] url in self?.open(url) }
        libraryView.onAdd = { [weak self] urls in self?.library.add(urls) }
        libraryView.onChooseFiles = { [weak self] in self?.chooseForLibrary() }
        libraryView.onRemove = { [weak self] ids in self?.removeFromLibrary(ids) }
        libraryView.onWordBook = { [weak self] in self?.openWordBook() }
        libraryView.wordCount = { [weak self] in self?.vocabulary.entries.count ?? 0 }
        library.onChange = { [weak self] in self?.libraryView.setNeedsReload() }
        notes.addObserver { [weak self] in
            guard let self, self.window.showsLibrary else { return }
            self.libraryView.setNeedsReload()
        }
        vocabulary.addObserver { [weak self] in self?.libraryView.setNeedsReload() }
        history.onChange = { [weak self] in
            guard let self else { return }
            self.library.sync(with: self.history.records)
            self.library.readNewItems()
            self.rebuildRecentUI()
        }
        setupRecentViews()

        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .line
        window.backgroundColor = Theme.chrome
        // Full-height unified toolbar, as in Preview: room for large icons with labels.
        window.toolbarStyle = .unified
        window.toolbar = toolbar.toolbar
        toolbar.addLibraryItemOnce()
        toolbar.addAssistantItemOnce()
        toolbar.addSplitItemOnce()

        let firstHUD = ReaderHUD()
        workspace.installHUD(firstHUD)
        wireReader(firstReader, hud: firstHUD)
        workspace.onFloating = { [weak self] in self?.live2DPanel?.clearSoon() }
        workspace.onNotesCount = { [weak self] count in
            self?.notesCount = count
            self?.updateNotesButton()
        }
        workspace.onPin = { [weak self] _ in self?.updateNotesButton() }
        workspace.notesSidebar.reload()
        workspace.panel.onOpenGlossary = { [weak self] in self?.openGlossary() }
        workspace.panel.onAskCompanion = { [weak self] in self?.askCompanionAboutSelection() }
        workspace.obstacles = { [weak self] in
            guard let self, let panel = self.live2DPanel else { return [] }
            return panel.occupied.map { self.reader.view.convert(self.window.convertFromScreen($0), from: nil) }
        }
        installAssistant(in: workspace)

        window.library = libraryView
        for item in [workspace, libraryView, assistantDock] as [NSView] { item.translatesAutoresizingMaskIntoConstraints = false }
        content.addSubview(workspace)
        content.addSubview(assistantDock)
        content.addSubview(libraryView)
        workspace.isHidden = true
        let libraryTrailing = libraryView.trailingAnchor.constraint(equalTo: content.trailingAnchor)
        self.libraryTrailing = libraryTrailing
        NSLayoutConstraint.activate([
            workspace.topAnchor.constraint(equalTo: content.topAnchor),
            workspace.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            workspace.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            workspace.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            libraryView.topAnchor.constraint(equalTo: content.topAnchor),
            libraryView.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            libraryView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            libraryTrailing,
            assistantDock.topAnchor.constraint(equalTo: content.topAnchor),
            assistantDock.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            assistantDock.leadingAnchor.constraint(equalTo: libraryView.trailingAnchor),
            assistantDock.trailingAnchor.constraint(equalTo: content.trailingAnchor)
        ])
        refresh()
        NotificationCenter.default.addObserver(self, selector: #selector(flushProgress),
                                               name: NSApplication.willResignActiveNotification, object: nil)
        rebuildRecentUI()
        window.center()
        toolbar.fit(windowWidth: window.frame.width)
        content.layoutSubtreeIfNeeded()
        placeAssistant()
        assistantSession.bookChanged()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if let path = ProcessInfo.processInfo.environment["DDREADER_OPEN_PATH"], !path.isEmpty {
            open(URL(fileURLWithPath: path))
        }
        if HelpCenter.shouldShowQuickStart() {
            HelpCenter.markQuickStartSeen()
            HelpCenter.showQuickStart(in: window)
        }
        window.title = windowTitle
        library.checkFiles()
    }

    @objc func showQuickStart() {
        HelpCenter.showQuickStart(in: window)
    }

    @objc func showShortcuts() {
        HelpCenter.showShortcuts(in: window)
    }

    @objc func openHomepage() {
        NSWorkspace.shared.open(HelpCenter.homepage)
    }

    @objc func openSample() {
        guard let url = HelpCenter.sampleURL() else {
            let alert = NSAlert()
            alert.messageText = tr("找不到示例文档")
            alert.informativeText = tr("这个版本没有带示例 PDF。可以打开任意一个带文字的英文 PDF 试试。")
            alert.beginSheetModal(for: window)
            return
        }
        open(url)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if let first = urls.first(where: { $0.pathExtension.lowercased() == "pdf" }) {
            open(first)
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        let panes = workspace?.panes.map(\.reader) ?? [reader]
        guard let dirty = panes.first(where: { $0.hasUnsavedForm() }) else { return true }
        opening.cancel()
        confirmCleanForms(for: Array(panes.drop(while: { $0 !== dirty }))[...]) { [weak self] in
            self?.window.close()
        }
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let panes = workspace?.panes.map(\.reader) ?? [reader]
        guard let dirty = panes.first(where: { $0.hasUnsavedForm() }) else { return .terminateNow }
        opening.cancel()
        // When the reader decides to stay, a later quit is an ordinary one.
        let again = reopens
        reopens = false
        confirmCleanForms(for: Array(panes.drop(while: { $0 !== dirty }))[...]) { [weak self] in
            self?.reopens = again
            NSApp.terminate(nil)
        }
        return .terminateCancel
    }

    private func confirmCleanForms(for readers: ArraySlice<Reader>, then: @escaping @MainActor () -> Void) {
        guard let first = readers.first else { then(); return }
        formSave.beforeLosingForm(in: first) { [weak self] in
            self?.confirmCleanForms(for: readers.dropFirst(), then: then)
        }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(toggleColumns) {
            menuItem.state = reader.columns.position == nil ? .off : .on
            return !window.showsLibrary && reader.view.document != nil && !reader.search.isActive
        }
        if menuItem.action == #selector(toggleSplit) {
            menuItem.state = workspace?.isSplit == true ? .on : .off
            return !window.showsLibrary && (reader.view.document != nil || workspace?.isSplit == true)
        }
        if menuItem.action == #selector(switchActivePane) {
            return !window.showsLibrary && workspace?.isSplit == true
        }
        if menuItem.action == #selector(saveForm) { return formSave.canSave }
        // These work on the page, which the library covers.
        let onPage = [#selector(previousLocation), #selector(nextLocation), #selector(toggleOutline), #selector(editPage),
                      #selector(toggleNightPages)]
        if menuItem.action == #selector(toggleWordMarks) { menuItem.state = WordMarkChoice.shared.isOn ? .on : .off }
        if menuItem.action == #selector(openGlossary) { return reader.view.document != nil }
        if menuItem.action == #selector(toggleNightPages) { menuItem.state = reader.view.isDimmed ? .on : .off }
        if window.showsLibrary, let action = menuItem.action, onPage.contains(action) { return false }
        return true
    }

    @objc private func saveForm() { formSave.save() }

    func windowWillClose(_ notification: Notification) {
        opening.cancel()
        workspace?.notesSidebar.flushPendingEdits()
        history.flushCurrent()
        notes.flushDrafts()
        vocabulary.flush()
        library.flush()
        for pane in (workspace?.panes ?? []) { pane.reader.cleanupTransientAnnotations() }
        if workspace == nil { reader.cleanupTransientAnnotations() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        opening.cancel()
        workspace?.notesSidebar.flushPendingEdits()
        history.flushCurrent()
        notes.flushDrafts()
        vocabulary.flush()
        library.flush()
        assistantSession.flush()
        notionSendCoordinator.stopMonitoring()
        if reopens { AppReopener.reopenAfterQuit() }
    }

    @objc private func flushProgress() {
        workspace?.notesSidebar.flushPendingEdits()
        history.flushCurrent()
        notes.flushDrafts()
    }

    private func setupRecentViews() {
        let popList = RecentListView(history: history, notes: notes, preferredWidth: 340)
        popList.currentRecordID = { [weak self] in self?.reader.currentRecordID }
        popList.onSelect = { [weak self] record in
            self?.recentPopover.close()
            self?.openRecent(record)
        }
        popList.onOpenInOtherPane = { [weak self] record in
            self?.recentPopover.close()
            self?.openRecentInOtherPane(record)
        }
        popList.onRemove = { [weak self] record in self?.history.remove(id: record.id) }
        popList.onClear = { [weak self] in self?.history.clearAll() }
        popList.onSelectNotedDocument = { [weak self] summary in
            self?.recentPopover.close()
            self?.openNotedDocument(summary)
        }
        popoverList = popList

        let vc = NSViewController()
        vc.view = popList
        vc.preferredContentSize = NSSize(width: 340, height: popList.preferredHeight)
        recentPopover.contentViewController = vc
        recentPopover.behavior = .transient
    }

    private func rebuildRecentUI() {
        popoverList?.reload()
        if let popList = popoverList {
            let size = NSSize(width: 340, height: popList.preferredHeight)
            recentPopover.contentViewController?.preferredContentSize = size
            recentPopover.contentSize = size
        }
        for label in [welcome.issueLabel, libraryView.issueLabel] {
            label.stringValue = notes.lastLoadIssue?.message ?? ""
            label.isHidden = notes.lastLoadIssue == nil
        }

        recentMenu.removeAllItems()
        if history.records.isEmpty {
            let empty = recentMenu.addItem(withTitle: tr("暂无最近阅读记录"), action: nil, keyEquivalent: "")
            empty.isEnabled = false
        } else {
            for record in history.records.prefix(20) {
                let label = tr("\(history.displayLabel(for: record))  ·  第 \(record.location.pageIndex + 1) / \(record.pageCount) 页")
                let item = recentMenu.addItem(withTitle: label, action: #selector(openRecentMenuItem(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = record.id
                item.toolTip = record.lastPath
            }
            recentMenu.addItem(.separator())
            let clear = recentMenu.addItem(withTitle: tr("清空最近记录（书库里的文件和进度都还在）"),
                                           action: #selector(clearRecentRecords), keyEquivalent: "")
            clear.target = self
        }
    }

    @objc private func toggleRecentPopover() {
        if recentPopover.isShown {
            recentPopover.close()
        } else {
            rebuildRecentUI()
            recentPopover.show(relativeTo: toolbar.recentItem)
        }
    }

    @objc private func openRecentMenuItem(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID,
              let record = history.records.first(where: { $0.id == id }) else { return }
        openRecent(record)
    }

    @objc private func clearRecentRecords() {
        history.clearAll()
    }

    func windowDidResize(_ notification: Notification) {
        toolbar.fit(windowWidth: window.frame.width)
        fitAssistantDock()
    }

    @objc private func toggleOutline() {
        guard let space = workspace, reader.view.document != nil,
              !window.showsLibrary else { return }
        window.makeFirstResponder(reader.view)
        space.toggleOutline()
    }

    @objc private func toggleSplit() {
        guard let space = workspace, !window.showsLibrary, (reader.view.document != nil || space.isSplit) else { return }
        space.toggleSplit()
        refresh()
    }

    @objc private func switchActivePane() {
        guard let space = workspace, space.isSplit, !window.showsLibrary else { return }
        space.switchActivePane()
    }

    private func wireReader(_ r: Reader, hud h: ReaderHUD?) {
        let view = r.view
        view.registerForDraggedTypes([.fileURL])
        view.onDrop = { [weak self, weak r] url in
            guard let self, let r else { return }
            if let ws = self.workspace, let pane = ws.panes.first(where: { $0.reader === r }), pane !== ws.activePane {
                ws.setActiveSide(pane.side)
            }
            self.open(url)
        }
        r.navigation.onChange = { [weak self] in self?.refresh() }
        let docChange = r.onDocumentStateChange
        r.onDocumentStateChange = { [weak self, weak r] in
            docChange?()
            guard let self, let r else { return }
            if self.reader === r {
                self.assistantSession.bookChanged()
            }
            r.wordMarks.wordsChanged()
            self.refresh()
        }
        view.onPageLight = { [weak self, weak r] in
            guard let self else { return }
            self.refresh()
            if let ws = self.workspace, let pane = ws.panes.first(where: { $0.reader === r }) {
                pane.references.pageLightChanged()
            } else {
                self.workspace?.references.pageLightChanged()
            }
        }
        r.wordMarks.start(with: vocabulary)
        for name in [Notification.Name.PDFViewPageChanged, .PDFViewScaleChanged] {
            NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: name, object: view)
        }
        for name in [Notification.Name.PDFViewPageChanged, .PDFViewSelectionChanged] {
            NotificationCenter.default.addObserver(self, selector: #selector(assistantViewChanged), name: name, object: view)
        }
        if let h { wireHUD(h, for: r) }
    }

    private func unwireReader(_ r: Reader) {
        NotificationCenter.default.removeObserver(self, name: nil, object: r.view)
    }

    private func wireHUD(_ h: ReaderHUD, for targetReader: Reader) {
        h.pageField.target = self
        h.pageField.action = #selector(jump(_:))
        for (button, action) in [(h.smallerButton as NSButton, #selector(smaller(_:))),
                                 (h.largerButton, #selector(larger(_:))), (h.fitButton, #selector(fit(_:))),
                                 (h.nightButton, #selector(toggleNightPages(_:)))] {
            button.target = self
            button.action = action
        }
        _ = targetReader
    }

    @objc private func travelHistory(_ sender: NSToolbarItemGroup) {
        if sender.selectedIndex == 0 { previousLocation() } else { nextLocation() }
    }

    private func updateNotesButton() {
        let showing = workspace.map { $0.panel.pinned && $0.sidebarTab == .notes } ?? false
        toolbar.updateNotes(count: notesCount, showing: showing)
        toolbar.updateAssistant(waiting: assistantSession.waiting, showing: workspace?.assistantOpen ?? false)
    }

    // MARK: - DD助手

    private static let assistantOpenKey = "DDReader.assistantOpen"
    private static let sidebarWidthKey = "DDReader.sidebarWidth"
    private static let assistantReadOnlyKey = "DDReader.assistantReadOnly"

    private func installAssistant(in workspace: ReadingWorkspace) {
        let defaults = UserDefaults.standard
        let wasOpen = defaults.bool(forKey: Self.assistantOpenKey)
        assistantSession.host = assistantBridge
        assistantSession.readOnly = defaults.bool(forKey: Self.assistantReadOnlyKey)
        assistantSession.onReadOnly = { UserDefaults.standard.set($0, forKey: Self.assistantReadOnlyKey) }
        assistantBridge.beforeNotes = { [weak workspace] in workspace?.notesSidebar.flushPendingEdits() }
        let panel = assistantPanel
        assistantBridge.library = library
        assistantBridge.libraryIsShown = { [weak self] in self?.window.showsLibrary ?? false }
        assistantBridge.onOpenBook = { [weak self] item, then in
            guard let self else { return false }
            self.open(item, then: then)
            return self.opening.url != nil || (self.reader.currentFingerprint == item.fingerprint && !self.window.showsLibrary)
        }
        assistantBridge.onShowLibrary = { [weak self] in self?.showLibrary() }
        panel.onAskConsent = { OnlineConsent.ask(.ai) }
        panel.onOpenMemory = { [weak self] in self?.openMemoryWindow() }
        panel.onReveal = { [weak self] action in self?.assistantBridge.reveal(action) }
        panel.onLeave = { [weak self] in
            guard let self else { return }
            self.window.makeFirstResponder(self.window.showsLibrary ? nil : self.reader.view)
        }
        assistantSession.onDone = { [weak self] id, name in
            guard let self, let undoManager = self.window.undoManager else { return }
            // ⌘Z does what 撤销 on the card does, and nothing when that was already pressed.
            undoManager.registerUndo(withTarget: self.assistantSession) { $0.undo(id) }
            undoManager.setActionName(name)
        }
        panel.onWaiting = { [weak self] _ in self?.updateNotesButton() }
        workspace.installAssistant(panel)
        if let width = defaults.object(forKey: Self.sidebarWidthKey) as? Double { workspace.sidebarWidth = CGFloat(width) }
        workspace.onSidebarWidth = { UserDefaults.standard.set(Double($0), forKey: Self.sidebarWidthKey) }
        notes.addObserver { [weak self] in self?.assistantPanel.notesChanged() }
        workspace.panel.onAskAssistant = { [weak self] in self?.showAssistant() }
        workspace.panel.onAskConsent = { OnlineConsent.ask(.ai) }
        workspace.panel.onSetUpAI = { [weak self] in self?.setUpAI() }
        workspace.panel.onContinueInAssistant = { [weak self] request, answer in
            self?.continueInAssistant(question: tr("这段是什么意思？"), source: self?.reader.currentSelectionSnapshot(),
                                      quote: request.selection, answer: answer)
        }
        if wasOpen { workspace.showAssistant() }
        let pinned = workspace.onPin
        workspace.onPin = { [weak self, weak workspace] docked in
            pinned?(docked)
            self?.keepCompanionOffAssistant()
            UserDefaults.standard.set(workspace?.assistantOpen ?? false, forKey: Self.assistantOpenKey)
        }
        var dragStart: CGFloat = 0
        assistantDock.resizer.onStart = { [weak self] in dragStart = self?.assistantDock.frame.width ?? 0 }
        assistantDock.resizer.onDrag = { [weak self, weak workspace] moved in
            guard let self, let workspace else { return }
            workspace.sidebarWidth = ReadingWorkspace.width(asked: dragStart + moved, in: workspace.bounds.width)
            self.fitAssistantDock()
        }
        assistantDock.resizer.onEnd = { [weak workspace] in
            if let width = workspace?.sidebarWidth { UserDefaults.standard.set(Double(width), forKey: Self.sidebarWidthKey) }
        }
        updateNotesButton()
    }

    /// The panel stands beside the page or beside the library, whichever is on screen. It is the
    /// same panel, so what is typed or being answered goes along.
    private func placeAssistant() {
        guard let workspace else { return }
        let beside = window.showsLibrary && workspace.assistantOpen
        if beside { assistantDock.hold(assistantPanel) } else { workspace.reclaimAssistant() }
        assistantDock.isHidden = !beside
        assistantPanel.onClose = beside ? { [weak self] in self?.closeAssistant() } : nil
        fitAssistantDock()
        updateNotesButton()
    }

    private func fitAssistantDock() {
        guard let workspace else { return }
        libraryTrailing?.constant = assistantDock.isHidden ? 0 : -workspace.dockedWidth
    }

    private func keepCompanionOffAssistant() {
        guard let workspace, let live2DPanel else { return }
        let canvasRight = workspace.bounds.width - (workspace.assistantOpen ? workspace.dockedWidth : 0)
        live2DPanel.hostInset = workspace.assistantOpen ? workspace.bounds.width - canvasRight : 0
    }

    @objc private func assistantViewChanged() { assistantPanel.pageOrSelectionChanged() }

    /// DD助手 (⌘J): opens the panel ready for typing, or puts it away.
    @objc private func toggleAssistant() {
        if workspace?.assistantOpen == true { closeAssistant() } else { showAssistant() }
    }

    private func closeAssistant() {
        workspace?.closeAssistant()
        placeAssistant()
        if window.showsLibrary { window.makeFirstResponder(nil) }
    }

    private func showAssistant() {
        workspace?.showAssistant()
        placeAssistant()
        assistantPanel.render()
        assistantPanel.focus()
    }

    /// 去设置… under 问 AI: the panel of DD助手 has the services to pick from and the card for a key.
    /// When nothing is missing there, it is the settings that need a look.
    private func setUpAI() {
        switch assistantSession.availability {
        case .needsSetup:
            showAssistant()
            assistantPanel.show(page: .talk)
        case .needsKey:
            showAssistant()
            assistantPanel.openKeyCard(assistantSession.models.service)
        case .ready, .needsConsent:
            openAISettings(nil)
        }
    }

    @objc private func newAssistantChat() {
        assistantSession.startNew()
        showAssistant()
    }

    /// 接着问 and 让DD助手细说: what was already said comes along as the start of a new chat.
    private func continueInAssistant(question: String, source: SelectionSnapshot?, quote: String?, answer: String) {
        // It is about the open book, which the library may cover.
        if window.showsLibrary, reader.view.document != nil { hideLibrary() }
        guard assistantSession.adopt(question: question, source: source, quote: quote, answer: answer) else { return }
        showAssistant()
    }

    @objc private func openMemoryWindow() {
        if memoryWindow == nil {
            memoryWindow = UserMemoryWindowController { [weak self] in self?.assistantBridge.progressLines() ?? [] }
        }
        memoryWindow?.showWindow(self)
    }

    // MARK: - 生词本

    @objc private func openWordBook() {
        if wordBookWindow == nil {
            let controller = WordBookWindowController(store: vocabulary)
            controller.openBook = { [weak self] in self?.reader.currentFingerprint }
            controller.onShow = { [weak self] context in self?.show(context) ?? true }
            controller.onExport = { [weak self] book in
                guard let self else { return }
                // The questions of the export belong to the main window.
                self.window.makeKeyAndOrderFront(nil)
                if let book {
                    self.ankiExport.exportBook(fingerprint: book.fingerprint, title: book.title)
                } else {
                    self.ankiExport.exportAll()
                }
            }
            wordBookWindow = controller
        }
        wordBookWindow?.showWindow(self)
    }

    @objc private func openGlossary() {
        if glossaryWindow == nil {
            let controller = GlossaryWindowController(store: vocabulary)
            controller.openBook = { [weak self] in
                guard let reader = self?.reader, reader.view.document != nil, !reader.glossaryBooks.isEmpty else { return nil }
                return GlossaryWindowController.Book(fingerprints: reader.glossaryBooks, title: reader.bookTitle)
            }
            glossaryWindow = controller
        }
        glossaryWindow?.showWindow(self)
    }

    /// 标出查过的词 (⇧⌘U): one press puts the marks away, another brings them back.
    @objc private func toggleWordMarks() {
        let marks = WordMarkChoice.shared
        marks.setOn(!marks.isOn)
        guard reader.view.document != nil, !window.showsLibrary else { return }
        reader.view.showNotice(marks.isOn ? tr("用淡淡的点线标出查过的词") : tr("不再标出查过的词，按 ⇧⌘U 换回来"))
    }

    /// Turns to the page a word was read on and marks it there. False when the library does not have the book.
    private func show(_ context: WordContext) -> Bool {
        let fingerprint = context.documentFingerprint
        if reader.view.document == nil || reader.currentFingerprint != fingerprint {
            guard let item = library.item(fingerprint: fingerprint) else { return false }
            window.makeKeyAndOrderFront(nil)
            // An unsaved form or a password is asked about first, and then the word is still shown.
            open(item) { [weak self] in self?.point(at: context) }
        } else {
            opening.cancel()
            window.makeKeyAndOrderFront(nil)
            if window.showsLibrary { hideLibrary() }
            point(at: context)
        }
        return true
    }

    /// Turns the open book to the word. After a missing file was asked about, the page stays where it is.
    private func point(at context: WordContext) {
        guard reader.currentFingerprint == context.documentFingerprint, !window.showsLibrary,
              let page = reader.view.document?.page(at: context.pageIndex) else { return }
        let recognized = PageReading.of(page)
        let range = WordBook.place(of: context, in: recognized?.text ?? page.string ?? "")
        if let word = range.flatMap({ recognized == nil ? page.selection(for: $0) : recognized?.selection($0, on: page) }) {
            let lines = word.selectionsByLine().map { $0.bounds(for: page) }.filter { !$0.isEmpty }
            let box = lines.reduce(CGRect.null) { $0.union($1) }
            if !box.isNull {
                reader.navigation.visitRegion(page: page, rect: box,
                                              emphasisRegions: [NoteEmphasisRegion(pageIndex: context.pageIndex, lineRects: lines)])
                return
            }
        }
        reader.jump("\(context.pageIndex + 1)")
    }

    /// `swift run` has no bundle, so load the checked-in icon from the source tree.
    private func applyFallbackIcon() {
        // Only in debug builds: #filePath would write this folder's path into a released app.
        #if DEBUG
        guard Bundle.main.url(forResource: "AppIcon", withExtension: "icns") == nil else { return }
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Resources/AppIcon.icns").standardizedFileURL
        if let image = NSImage(contentsOf: url) { NSApp.applicationIconImage = image }
        #endif
    }

    @objc private func previousLocation() { reader.view.goBack(nil) }
    @objc private func nextLocation() { reader.view.goForward(nil) }
    @objc private func toggleNightPages(_ sender: Any? = nil) {
        if let sender = sender as? NSView, let pane = workspace?.pane(containing: sender), pane !== workspace?.activePane {
            workspace?.setActiveSide(pane.side)
        }
        guard reader.view.document != nil, !window.showsLibrary else { return }
        reader.view.toggleNightPages()
        for pane in (workspace?.panes ?? []) where pane.reader !== reader {
            pane.reader.view.repaintPages()
        }
    }
    @objc private func editPage() {
        guard reader.view.document != nil, let hud else { return }
        window.makeFirstResponder(hud.pageField)
        hud.pageField.selectText(nil)
    }

    @objc private func changeMode() {
        window.makeFirstResponder(reader.view)
        reader.mode = Reader.Mode(rawValue: toolbar.selectedModeIndex) ?? .normal
    }

    @objc private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.beginSheetModal(for: window) { [weak self] response in
            if response == .OK, let url = panel.url { self?.open(url) }
        }
    }

    // MARK: - Library

    private var windowTitle: String {
        if !window.showsLibrary, let name = reader.currentURL?.lastPathComponent, reader.view.document != nil {
            return name + " — DD Reader"
        }
        return tr("我的书库 — DD Reader")
    }

    /// 书库 (⌘B): to the library, and back to the page that is still open.
    @objc private func toggleLibrary() {
        if window.showsLibrary {
            if reader.view.document != nil { hideLibrary() }
        } else {
            showLibrary()
        }
    }

    private func showLibrary() {
        guard !window.showsLibrary else { return }
        window.suspendLookup()
        reader.finishFormEditing()
        workspace?.notesSidebar.flushPendingEdits()
        history.flushCurrent()
        library.sync(with: history.records)
        window.makeFirstResponder(nil)
        libraryView.isHidden = false
        workspace?.isHidden = true
        libraryView.reload()
        window.title = windowTitle
        placeAssistant()
        assistantSession.bookChanged()
        refresh()
        library.checkFiles()
    }

    private func hideLibrary() {
        workspace?.isHidden = false
        libraryView.isHidden = true
        placeAssistant()
        assistantSession.bookChanged()
        window.title = windowTitle
        window.makeFirstResponder(reader.view)
        refresh()
    }

    /// `then` runs once the book is open, which can be after its password was typed.
    private func open(_ item: LibraryItem, then: (@MainActor () -> Void)? = nil) {
        // Still open under the library: nothing to load.
        if reader.view.document != nil, reader.currentFingerprint == item.fingerprint {
            opening.cancel()
            hideLibrary()
            then?()
            return
        }
        if let record = history.records.first(where: { $0.fingerprint == item.fingerprint }) {
            openRecent(record, then: then)
            return
        }
        // Never opened, or gone from the recent list: the library knows the file and the page.
        let record = ReadingRecord(
            id: item.id, fingerprint: item.fingerprint, displayName: item.fileName, lastPath: item.path,
            bookmarkData: item.bookmarkData, pageCount: item.pageCount,
            location: ReadingLocation(pageIndex: item.page ?? 0, pointX: 0, pointY: 0, fractionX: 0.5, fractionY: 0.5,
                                      scale: 1, fitsWidth: true, chapterY: nil, anchor: nil),
            lastOpenedAt: item.openedAt ?? item.addedAt)
        if item.path.isEmpty {
            opening.cancel()
            promptRelink(for: record, reason: .missingFile)
        } else {
            openRecent(record, then: then)
        }
    }

    private func openInOtherPane(_ item: LibraryItem) {
        if let record = history.records.first(where: { $0.fingerprint == item.fingerprint }) {
            openRecentInOtherPane(record)
            return
        }
        let record = ReadingRecord(
            id: item.id, fingerprint: item.fingerprint, displayName: item.fileName, lastPath: item.path,
            bookmarkData: item.bookmarkData, pageCount: item.pageCount,
            location: ReadingLocation(pageIndex: item.page ?? 0, pointX: 0, pointY: 0, fractionX: 0.5, fractionY: 0.5,
                                      scale: 1, fitsWidth: true, chapterY: nil, anchor: nil),
            lastOpenedAt: item.openedAt ?? item.addedAt)
        if item.path.isEmpty {
            promptRelink(for: record, reason: .missingFile)
        } else {
            openRecentInOtherPane(record)
        }
    }

    private func openRecentInOtherPane(_ record: ReadingRecord, password: String? = nil) {
        guard reader.view.document != nil, let ws = workspace else {
            openRecent(record)
            return
        }
        if window.showsLibrary {
            hideLibrary()
            window.contentView?.layoutSubtreeIfNeeded()
        }
        let known = history.records.contains { $0.id == record.id }
        let sourceReader = reader
        ws.prepareOtherPane(from: sourceReader, loadClone: false) { [weak self, weak ws] targetPane, createdNewSplit in
            guard let self, let ws else { return }
            let rollbackEmptySplit: @MainActor () -> Void = {
                if createdNewSplit, ws.isSplit, targetPane.reader.view.document == nil {
                    ws.closePane(targetPane.side)
                }
            }
            let sameProtection = (record.fingerprint == sourceReader.currentFingerprint) ? sourceReader.protection : nil
            do {
                switch try targetPane.reader.openRecent(record, password: password, protection: sameProtection) {
                case let .opened(outcome):
                    if !known, outcome == .fresh, record.location.pageIndex > 0 {
                        targetPane.reader.jump("\(record.location.pageIndex + 1)")
                    }
                    targetPane.refreshHeader()
                    ws.setActiveSide(targetPane.side)
                    self.rebuildRecentUI()
                case let .needsRelink(staleRecord, reason):
                    self.promptRelink(for: staleRecord, reason: reason, targetPane: targetPane, onCancel: rollbackEmptySplit)
                }
            } catch {
                if self.askForPassword(after: error, fileName: record.displayName, { [weak self] typed in
                    self?.openRecentInOtherPane(record, password: typed)
                }, onCancel: rollbackEmptySplit) { return }
                rollbackEmptySplit()
                let alert = NSAlert()
                alert.messageText = tr("无法打开「\(record.displayName)」")
                alert.informativeText = error.localizedDescription
                alert.beginSheetModal(for: self.window)
            }
        }
    }

    private func libraryItem(forRecord id: UUID) -> LibraryItem? {
        library.item(id) ?? history.records.first { $0.id == id }.flatMap { library.item(fingerprint: $0.fingerprint) }
    }

    /// The history goes first: as long as it knows a file, the library would take it back.
    private func removeFromLibrary(_ ids: Set<UUID>) {
        let fingerprints = Set(library.items.filter { ids.contains($0.id) }.map(\.fingerprint))
        history.remove(ids: Set(history.records.filter { fingerprints.contains($0.fingerprint) }.map(\.id)))
        library.remove(ids)
    }

    @objc private func chooseForLibrary() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = tr("添加")
        panel.message = tr("选 PDF，可以多选；选文件夹会把里面的 PDF 都加进来，并按文件夹名归成合集。")
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK else { return }
            let urls = panel.urls
            self.showLibrary()
            self.library.add(urls)
        }
    }

    /// Opening lays out the page, so the page has to be on screen while it happens.
    private func whileShowingPage(_ body: () throws -> Void) rethrows {
        let wasInLibrary = window.showsLibrary
        if wasInLibrary {
            workspace?.isHidden = false
            window.contentView?.layoutSubtreeIfNeeded()
        }
        defer { if wasInLibrary, window.showsLibrary { workspace?.isHidden = true } }
        try body()
    }

    private func openNotedDocument(_ summary: NotedDocumentSummary) {
        if summary.fileAvailable {
            open(URL(fileURLWithPath: summary.lastPath)) { [weak self] in self?.workspace?.showNotesSidebar() }
        } else {
            opening.cancel()
            hideLibrary()
            workspace?.showNotesOffline(fingerprint: summary.fingerprint)
        }
    }

    private func chooseFileForOfflineNotes(expectedFingerprint: String) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.message = tr("重新选择对应 PDF 文件以恢复原文跳转")
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            self.open(url) { [weak self] in
                guard let self else { return }
                self.workspace?.notesSidebar.exitOfflineMode()
                if self.reader.currentFingerprint != expectedFingerprint {
                    self.reader.setPendingOldVersionHint(expectedFingerprint)
                    self.workspace?.showNotesSidebar()
                }
            }
        }
    }

    /// The file is read first, which may take a while and leaves the open book alone. From the question
    /// about an unsaved form on, everything happens as if it had been read at once.
    /// `then` runs once the file is open.
    private func open(_ url: URL, relinking recordID: UUID? = nil, then: (@MainActor () -> Void)? = nil) {
        opening.prepare(url) { [weak self] in
            self?.formSave.beforeLosingForm { [weak self] in self?.openNow(url, relinking: recordID, then: then) }
        }
    }

    /// Says which file is on its way when that takes a moment. `nil` takes the notice away.
    private func showOpening(_ name: String?) {
        openingNotice?.removeFromSuperview()
        openingNotice = nil
        guard let name, let content = window.contentView else { return }
        openingNotice = content.addNotice(tr("正在打开「\(name)」…"), bottom: 72)
    }

    /// A file with a password is no error: ask for it and try again. False for every other error.
    private func askForPassword(after error: Error, fileName: String,
                                _ retry: @escaping @MainActor (String) -> Void,
                                onCancel: (@MainActor () -> Void)? = nil) -> Bool {
        switch error as? Reader.OpenError {
        case .locked: PasswordPrompt.ask(in: window, fileName: fileName, again: false, then: retry, onCancel: onCancel)
        case .wrongPassword: PasswordPrompt.ask(in: window, fileName: fileName, again: true, then: retry, onCancel: onCancel)
        default: return false
        }
        return true
    }

    /// `then` runs once the file is open, which can be after its password was typed.
    private func openNow(_ url: URL, relinking recordID: UUID? = nil, password: String? = nil,
                         in targetPane: ReadingPane? = nil,
                         then: (@MainActor () -> Void)? = nil) {
        workspace?.notesSidebar.flushPendingEdits()
        let relinked = recordID.flatMap { libraryItem(forRecord: $0)?.id }
        let targetReader = targetPane?.reader ?? reader
        do {
            try whileShowingPage {
                try targetReader.open(url, relinking: recordID, password: password)
                hideLibrary()
                if let targetPane {
                    targetPane.refreshHeader()
                    workspace?.setActiveSide(targetPane.side)
                }
            }
            if let relinked, let fingerprint = targetReader.currentFingerprint {
                library.relink(relinked, to: url, fingerprint: fingerprint)
            }
            rebuildRecentUI()
            then?()
        } catch {
            if askForPassword(after: error, fileName: url.lastPathComponent, { [weak self] typed in
                self?.openNow(url, relinking: recordID, password: typed, in: targetPane, then: then)
            }) { return }
            let alert = NSAlert()
            alert.messageText = tr("无法打开「\(url.lastPathComponent)」")
            alert.informativeText = error.localizedDescription
            alert.beginSheetModal(for: window)
        }
    }

    private func openRecent(_ record: ReadingRecord, then: (@MainActor () -> Void)? = nil) {
        let open: @MainActor () -> Void = { [weak self] in
            self?.formSave.beforeLosingForm { [weak self] in self?.openRecentNow(record, then: then) }
        }
        // Where the file is now. When it cannot be found, opening asks for it.
        guard case let .resolved(url, _, securityScoped) = history.resolve(record) else {
            opening.cancel()
            open()
            return
        }
        if securityScoped { url.stopAccessingSecurityScopedResource() }
        opening.prepare(url, then: open)
    }

    private func openRecentNow(_ record: ReadingRecord, password: String? = nil, then: (@MainActor () -> Void)? = nil) {
        var opened = false
        let known = history.records.contains { $0.id == record.id }
        do {
            try whileShowingPage {
                switch try reader.openRecent(record, password: password) {
                case let .opened(outcome):
                    opened = true
                    hideLibrary()
                    if !known, outcome == .fresh, record.location.pageIndex > 0 {
                        reader.jump("\(record.location.pageIndex + 1)")
                    }
                    rebuildRecentUI()
                case let .needsRelink(staleRecord, reason):
                    promptRelink(for: staleRecord, reason: reason)
                }
            }
            if opened { then?() }
        } catch {
            if askForPassword(after: error, fileName: record.displayName, { [weak self] typed in
                self?.openRecentNow(record, password: typed, then: then)
            }) { return }
            let alert = NSAlert()
            alert.messageText = tr("无法打开「\(record.displayName)」")
            alert.informativeText = error.localizedDescription
            alert.beginSheetModal(for: window)
        }
    }

    private func promptRelink(for record: ReadingRecord, reason: RelinkReason,
                              targetPane: ReadingPane? = nil,
                              onCancel: (@MainActor () -> Void)? = nil) {
        let alert = NSAlert()
        switch reason {
        case .missingFile:
            alert.messageText = tr("找不到「\(record.displayName)」")
            alert.informativeText = tr("文件可能已被移动、重命名或删除。可重新选择该 PDF 以恢复阅读进度；取消将保留此记录。")
        case .authorizationFailed:
            alert.messageText = tr("「\(record.displayName)」的访问授权已失效")
            alert.informativeText = tr("请重新选择该 PDF 文件以恢复访问授权与上次阅读进度；取消将保留此记录。")
        }
        let hasNotes = !notes.notes(for: record.fingerprint).isEmpty
            || notes.pageItems(for: record.fingerprint).contains(where: \.isWritten)
        alert.addButton(withTitle: tr("重新选择文件…"))
        alert.addButton(withTitle: tr("取消"))
        if hasNotes {
            alert.addButton(withTitle: tr("查看笔记"))
        }
        if reason == .missingFile {
            alert.addButton(withTitle: tr("从书库移除"))
        }
        alert.beginSheetModal(for: window) { [weak self, weak targetPane] response in
            guard let self else { return }
            if response == .alertFirstButtonReturn {
                let panel = NSOpenPanel()
                panel.allowedContentTypes = [.pdf]
                panel.message = tr("重新关联「\(record.displayName)」")
                panel.beginSheetModal(for: self.window) { [weak self, weak targetPane] panelResponse in
                    if panelResponse == .OK, let url = panel.url {
                        if let targetPane {
                            self?.openNow(url, relinking: record.id, in: targetPane)
                        } else {
                            self?.open(url, relinking: record.id)
                        }
                    } else {
                        onCancel?()
                    }
                }
            } else if hasNotes && response == .alertThirdButtonReturn {
                onCancel?()
                self.hideLibrary()
                self.workspace?.showNotesOffline(fingerprint: record.fingerprint)
            } else if (!hasNotes && response == .alertThirdButtonReturn) ||
                        (hasNotes && response.rawValue == NSApplication.ModalResponse.alertThirdButtonReturn.rawValue + 1) {
                onCancel?()
                if let item = self.libraryItem(forRecord: record.id) {
                    self.removeFromLibrary([item.id])
                } else {
                    self.history.remove(id: record.id)
                }
            } else {
                onCancel?()
            }
        }
    }

    @objc private func refresh() {
        let open = reader.view.document != nil
        let inLibrary = window.showsLibrary
        toolbar.update(documentName: open && !inLibrary ? reader.currentDisplayName : nil,
                       canGoBack: reader.view.canGoBack && !inLibrary,
                       canGoForward: reader.view.canGoForward && !inLibrary,
                       inLibrary: inLibrary,
                       isSplit: workspace?.isSplit ?? false)
        toolbar.modeGroup?.selectedIndex = reader.mode.rawValue
        window.title = windowTitle
        if let panes = workspace?.panes {
            for pane in panes {
                updateHUD(pane.hud, for: pane.reader)
            }
        } else {
            updateHUD(initialHUD, for: reader)
        }
        workspace?.layoutHUD()
    }

    private func updateHUD(_ targetHUD: ReaderHUD?, for targetReader: Reader) {
        guard let targetHUD else { return }
        let open = targetReader.view.document != nil
        targetHUD.isHidden = !open
        targetHUD.printedLabel.stringValue = targetReader.printedLabel.map { tr("· 印刷页 \($0)") } ?? ""
        if targetHUD.pageField.currentEditor() == nil { targetHUD.pageField.integerValue = targetReader.pageNumber }
        targetHUD.totalLabel.stringValue = "/ \(targetReader.view.document?.pageCount ?? 0)"
        targetHUD.scaleLabel.stringValue = "\(Int((targetReader.view.scaleFactor * 100).rounded()))%"
        targetHUD.showDimmed(targetReader.view.isDimmed)
    }

    @objc private func jump(_ sender: Any? = nil) {
        if let sender = sender as? NSView, let pane = workspace?.pane(containing: sender), pane !== workspace?.activePane {
            workspace?.setActiveSide(pane.side)
        }
        guard let hud else { return }
        let input = hud.pageField.stringValue
        window.makeFirstResponder(reader.view)
        reader.jump(input)
        refresh()
    }

    @objc private func openSettings() {
        if settingsWindow == nil {
            settingsWindow = NotionSettingsWindowController(controller: notion)
        }
        settingsWindow?.showWindow(self)
    }

    /// Also reached from the lookup panel through the responder chain.
    @objc func openAISettings(_ sender: Any?) {
        if aiSettingsWindow == nil {
            aiSettingsWindow = AISettingsWindowController()
        }
        aiSettingsWindow?.showWindow(self)
    }

    @objc private func chooseObsidianVault() {
        obsidianExport.chooseVault()
    }

    /// The book whose notes the sidebar shows: the open one, or one read offline.
    @objc private func exportBookToObsidian() {
        workspace?.notesSidebar.flushPendingEdits()
        obsidianExport.exportBook(fingerprint: workspace?.notesSidebar.activeFingerprint ?? reader.currentFingerprint)
    }

    @objc private func exportAnnotatedPDF() {
        workspace?.notesSidebar.flushPendingEdits()
        annotatedPDFExport.export()
    }

    @objc private func exportAllToObsidian() {
        workspace?.notesSidebar.flushPendingEdits()
        obsidianExport.exportAll()
    }

    @objc private func chooseAnkiFolder() {
        ankiExport.chooseFolder()
    }

    @objc private func exportAllToAnki() {
        ankiExport.exportAll()
    }

    /// The open book's looked-up words.
    @objc private func exportBookToAnki() {
        let title = reader.currentURL.map { NotionNoteSendPayload.strippedBookName(from: $0.lastPathComponent) }
        ankiExport.exportBook(fingerprint: reader.currentFingerprint, title: title)
    }

    /// Prototype: a Live2D character standing on the reading window, from the sample
    /// models the reader installed.
    @objc private func toggleLive2DPrototype() {
        if let panel = live2DPanel, panel.isShown {
            panel.hide()
            return
        }
        companionPanel().showWindow(self)
    }

    /// Open her speech balloon for typing, showing her first if she is hidden.
    @objc private func talkToCompanion() {
        companionPanel().talk()
    }

    /// 带去问读书精灵 in the menu of 问 AI: her box opens, and an empty Enter asks about the selection.
    private func askCompanionAboutSelection() {
        companionPanel().askAboutSelection()
        workspace?.keepCardClear()
    }

    private func companionPanel() -> Live2DPanelController {
        if let live2DPanel { return live2DPanel }
        let panel = Live2DPanelController(host: window, pdfView: reader.view)
        panel.reader = reader
        panel.onAskAssistant = { [weak self] exchange in
            guard let self else { return }
            guard exchange.documentFingerprint == self.reader.currentFingerprint else {
                self.reader.view.showNotice(tr("换了一本书，先回到原来那本再问"))
                return
            }
            self.continueInAssistant(question: exchange.question ?? tr("说说这一页"), source: exchange.source, quote: nil,
                                     answer: exchange.answer)
        }
        panel.onAskConsent = { OnlineConsent.ask(.ai) }
        panel.hostBounds = { [weak self] in
            guard let self, let ws = self.workspace else { return self?.window.frame }
            guard ws.isSplit else { return self.window.frame }
            return self.window.convertToScreen(ws.convert(ws.activePane.reader.view.frame, to: nil))
        }
        panel.inactiveHostBounds = { [weak self] in
            guard let self, let ws = self.workspace, ws.isSplit,
                  let other = ws.pane(for: ws.activeSide.opposite) else { return nil }
            return self.window.convertToScreen(ws.convert(other.reader.view.frame, to: nil))
        }
        panel.obstacles = { [weak self] in
            guard let self, let workspace = self.workspace else { return [] }
            return workspace.floating.map { self.window.convertToScreen($0) }
        }
        panel.progressLines = { [weak self] in self?.assistantBridge.progressLines() ?? [] }
        panel.earlierVisit = { [weak self] in self?.history.earlierVisit }
        panel.onOpenMemory = { [weak self] in self?.openMemoryWindow() }
        live2DPanel = panel
        window.closeAnswer = { [weak panel] in panel?.closeAnswer() == true }
        keepCompanionOffAssistant()
        return panel
    }

    @objc private func toggleOnlineFeature(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let feature = OnlineFeature(rawValue: raw) else { return }
        let access = OnlineAccess.shared
        if access.isEnabled(feature) {
            access.setEnabled(feature, false)
            return
        }
        _ = OnlineConsent.ask(feature, offersOff: true)
    }

    @objc private func openNotionSendQueueMenu() {
        openNotionSendQueue()
    }

    private func openNotionSendQueue() {
        if sendQueueWindow == nil {
            sendQueueWindow = NotionSendQueueWindowController(coordinator: notionSendCoordinator)
        }
        sendQueueWindow?.showWindow(self)
    }

    private func openNotionPreview(for note: ReadingNote) {
        previewWindow?.close()
        let preview = NotionPreviewWindowController(note: note, target: notion.selectedTarget)
        previewWindow = preview
        preview.showWindow(self)
    }

    private func openNotionSendConfirmation(for note: ReadingNote) {
        sendConfirmationWindow?.close()
        let panel = NotionSendConfirmationWindowController(
            note: note,
            coordinator: notionSendCoordinator,
            connection: notion
        )
        sendConfirmationWindow = panel
        panel.showWindow(self)
    }

    @objc private func smaller(_ sender: Any? = nil) {
        if let sender = sender as? NSView, let pane = workspace?.pane(containing: sender), pane !== workspace?.activePane {
            workspace?.setActiveSide(pane.side)
        }
        reader.zoom(by: 1 / 1.2)
    }
    @objc private func larger(_ sender: Any? = nil) {
        if let sender = sender as? NSView, let pane = workspace?.pane(containing: sender), pane !== workspace?.activePane {
            workspace?.setActiveSide(pane.side)
        }
        reader.zoom(by: 1.2)
    }
    @objc private func toggleColumns() {
        window.makeFirstResponder(reader.view)
        let cursor = reader.view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        reader.toggleColumnReading(pointer: cursor)
    }

    @objc private func fit(_ sender: Any? = nil) {
        if let sender = sender as? NSView, let pane = workspace?.pane(containing: sender), pane !== workspace?.activePane {
            workspace?.setActiveSide(pane.side)
        }
        reader.fitWidth()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

AppLanguage.startUp()
let app = NSApplication.shared
let delegate = Application()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
