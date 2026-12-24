import AppKit

/// Native Mac toolbar, laid out like Preview and PDF Expert: large SF Symbols with a
/// short text label under each item. Right-click the toolbar to switch to icons only,
/// labels only, or to rearrange and hide items; AppKit remembers the choice.
///
/// Navigation sits on the leading edge, the document title and selection mode in the
/// center, find and notes on the trailing edge. Shortcuts live in the menu bar and in
/// each item's tooltip.
@MainActor
final class MainToolbar: NSObject, NSToolbarDelegate {
    struct Actions {
        let target: AnyObject
        let library: Selector
        let outline: Selector
        let history: Selector
        let recent: Selector
        let open: Selector
        let mode: Selector
        let window: AnyObject
        let find: Selector
        let notes: Selector
        let assistant: Selector
    }

    enum ID {
        static let library = NSToolbarItem.Identifier("library")
        static let outline = NSToolbarItem.Identifier("outline")
        static let history = NSToolbarItem.Identifier("history")
        static let recent = NSToolbarItem.Identifier("recent")
        static let open = NSToolbarItem.Identifier("open")
        static let title = NSToolbarItem.Identifier("title")
        static let mode = NSToolbarItem.Identifier("mode")
        static let find = NSToolbarItem.Identifier("find")
        static let notes = NSToolbarItem.Identifier("notes")
        static let assistant = NSToolbarItem.Identifier("assistant")
    }

    /// One segment of the selection-mode control, in `Reader.Mode` raw-value order.
    struct ModeSegment {
        let mode: Reader.Mode
        let symbol: String
        let label: String
        let toolTip: String
    }

    static let modeSegments: [ModeSegment] = [
        .init(mode: .normal, symbol: "text.cursor", label: "普通",
              toolTip: "普通：长按滑查，⌥ 单击取词"),
        .init(mode: .column, symbol: "rectangle.split.2x1", label: "同栏",
              toolTip: "同栏：拖选只在同一栏内查询"),
        .init(mode: .free, symbol: "rectangle.dashed", label: "自由",
              toolTip: "自由：拖出任意选区查询")
    ]

    /// Every SF Symbol the toolbar shows, so a test can check that each one exists.
    static let symbolNames: [String] = ["books.vertical", "sidebar.left", "chevron.left", "chevron.right",
                                        "clock.arrow.circlepath", "doc.badge.plus",
                                        "magnifyingglass", "note.text", "text.bubble"] + modeSegments.map(\.symbol)

    /// Larger than AppKit's default toolbar glyph, close to Preview's unified toolbar.
    static func symbol(_ name: String, _ description: String) -> NSImage {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: description) ?? NSImage()
        let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular, scale: .large)
        return image.withSymbolConfiguration(config) ?? image
    }

    /// Width the window needs for everything except the title, per display mode.
    /// The title gets what is left. Estimated, not measured: tune on a real Mac.
    static func reservedWidth(for mode: NSToolbar.DisplayMode) -> CGFloat {
        switch mode {
        case .iconOnly: 690
        case .labelOnly: 745
        default: 803
        }
    }

    let toolbar = NSToolbar(identifier: "DDReaderMain")
    private(set) var recentItem = NSToolbarItem(itemIdentifier: ID.recent)
    private var outlineItem = NSToolbarItem(itemIdentifier: ID.outline)
    private var findItem = NSToolbarItem(itemIdentifier: ID.find)
    private var historyGroup: NSToolbarItemGroup?
    private(set) var modeGroup: NSToolbarItemGroup?
    private let titleLabel = NSTextField(labelWithString: "DD Reader")
    private lazy var titleWidth = titleLabel.widthAnchor.constraint(equalToConstant: 80)
    let notesButton = NSButton()
    let assistantButton = NSButton()
    private let actions: Actions
    private var documentOpen = false
    private var canGoBack = false
    private var canGoForward = false
    private var windowWidth: CGFloat = 940

    init(actions: Actions) {
        self.actions = actions
        super.init()
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.alignment = .center
        titleLabel.lineBreakMode = .byTruncatingMiddle
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        notesButton.bezelStyle = .toolbar
        notesButton.controlSize = .large
        notesButton.setButtonType(.pushOnPushOff)
        notesButton.image = Self.symbol("note.text", "笔记")
        notesButton.imagePosition = .imageOnly
        notesButton.title = ""
        notesButton.toolTip = "笔记侧栏 ⇧⌘L"
        notesButton.setAccessibilityLabel("笔记侧栏")
        notesButton.target = actions.window
        notesButton.action = actions.notes

        assistantButton.bezelStyle = .toolbar
        assistantButton.controlSize = .large
        assistantButton.setButtonType(.pushOnPushOff)
        assistantButton.image = Self.symbol("text.bubble", "DD助手")
        assistantButton.imagePosition = .imageOnly
        assistantButton.title = ""
        assistantButton.toolTip = "DD助手 ⌘J"
        assistantButton.setAccessibilityLabel("DD助手")
        assistantButton.target = actions.target
        assistantButton.action = actions.assistant

        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = true
        toolbar.autosavesConfiguration = true
        toolbar.centeredItemIdentifiers = [ID.title, ID.mode]
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [ID.library, ID.outline, ID.history, ID.recent, ID.open, .flexibleSpace, ID.title, ID.mode,
         .flexibleSpace, ID.find, ID.notes, ID.assistant]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [ID.library, ID.outline, ID.history, ID.recent, ID.open, ID.title, ID.mode, ID.find, ID.notes, ID.assistant,
         .space, .flexibleSpace]
    }

    /// `flag` is false when the customization sheet asks for a preview copy; only the
    /// item that goes into the toolbar is kept and updated.
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch identifier {
        case ID.library:
            let item = NSToolbarItem(itemIdentifier: identifier)
            configure(item, "books.vertical", "书库", "我的书库 ⌘B", actions.library)
            item.visibilityPriority = .high
            return item
        case ID.outline:
            let item = flag ? outlineItem : NSToolbarItem(itemIdentifier: identifier)
            configure(item, "sidebar.left", "目录", "显示或隐藏目录 ⌘T", actions.outline)
            item.isEnabled = !flag || documentOpen
            return item
        case ID.recent:
            let item = flag ? recentItem : NSToolbarItem(itemIdentifier: identifier)
            configure(item, "clock.arrow.circlepath", "最近", "最近阅读", actions.recent)
            item.visibilityPriority = .high
            return item
        case ID.open:
            let item = NSToolbarItem(itemIdentifier: identifier)
            configure(item, "doc.badge.plus", "打开", "打开 PDF… ⌘O", actions.open)
            item.paletteLabel = "打开 PDF"
            item.visibilityPriority = .high
            return item
        case ID.find:
            let item = flag ? findItem : NSToolbarItem(itemIdentifier: identifier)
            configure(item, "magnifyingglass", "查找", "文内查找 ⌘F", actions.find, target: actions.window)
            item.isEnabled = !flag || documentOpen
            item.visibilityPriority = .high
            return item
        case ID.history:
            let group = NSToolbarItemGroup(
                itemIdentifier: identifier,
                images: [Self.symbol("chevron.left", "后退"), Self.symbol("chevron.right", "前进")],
                selectionMode: .momentary, labels: ["后退", "前进"],
                target: actions.target, action: actions.history)
            group.label = "后退/前进"
            group.paletteLabel = "后退与前进"
            group.toolTip = "后退 ⌘[ · 前进 ⌘]"
            group.controlRepresentation = .expanded
            group.autovalidates = false
            for (item, tip) in zip(group.subitems, ["后退 ⌘[", "前进 ⌘]"]) {
                item.toolTip = tip
                item.autovalidates = false
            }
            if flag {
                historyGroup = group
                applyHistoryState()
            }
            return group
        case ID.mode:
            let segments = Self.modeSegments
            let group = NSToolbarItemGroup(
                itemIdentifier: identifier,
                images: segments.map { Self.symbol($0.symbol, $0.label) },
                selectionMode: .selectOne, labels: segments.map(\.label),
                target: actions.target, action: actions.mode)
            group.label = "选择模式"
            group.paletteLabel = "选择模式"
            group.toolTip = "选择模式"
            group.controlRepresentation = .expanded
            group.autovalidates = false
            group.visibilityPriority = .high
            for (item, segment) in zip(group.subitems, segments) {
                item.toolTip = segment.toolTip
                item.autovalidates = false
            }
            // Keep the chosen mode when the user rearranges the toolbar.
            group.selectedIndex = modeGroup?.selectedIndex ?? 0
            if flag {
                modeGroup = group
                group.isEnabled = documentOpen
            }
            return group
        case ID.title:
            let item = NSToolbarItem(itemIdentifier: identifier)
            // No label under the title: the file name speaks for itself.
            item.label = ""
            item.paletteLabel = "当前文档"
            if flag {
                titleWidth.isActive = true
                item.view = titleLabel
            } else {
                item.view = NSTextField(labelWithString: "文档名")
            }
            item.visibilityPriority = .low
            return item
        case ID.notes:
            let item = NSToolbarItem(itemIdentifier: identifier)
            item.label = "笔记"
            item.paletteLabel = "笔记侧栏"
            item.toolTip = "笔记侧栏 ⇧⌘L"
            if flag {
                item.view = notesButton
            } else {
                item.image = Self.symbol("note.text", "笔记")
            }
            item.visibilityPriority = .high
            let menu = NSMenuItem(title: "笔记侧栏", action: actions.notes, keyEquivalent: "")
            menu.target = actions.window
            item.menuFormRepresentation = menu
            return item
        case ID.assistant:
            let item = NSToolbarItem(itemIdentifier: identifier)
            item.label = "DD助手"
            item.paletteLabel = "DD助手"
            item.toolTip = "DD助手 ⌘J"
            if flag {
                item.view = assistantButton
            } else {
                item.image = Self.symbol("text.bubble", "DD助手")
            }
            item.visibilityPriority = .high
            let menu = NSMenuItem(title: "DD助手", action: actions.assistant, keyEquivalent: "")
            menu.target = actions.target
            item.menuFormRepresentation = menu
            return item
        default:
            return nil
        }
    }

    /// Toolbars arranged before there was a library are restored without its button. Adds it once;
    /// after that, a reader who takes it out keeps it out.
    func addLibraryItemOnce(defaults: UserDefaults = .standard) {
        let key = "DDReader.toolbarHasLibrary"
        guard !defaults.bool(forKey: key) else { return }
        defaults.set(true, forKey: key)
        guard !toolbar.items.contains(where: { $0.itemIdentifier == ID.library }) else { return }
        toolbar.insertItem(withItemIdentifier: ID.library, at: 0)
    }

    /// The same for DD助手, which goes to the trailing end.
    func addAssistantItemOnce(defaults: UserDefaults = .standard) {
        let key = "DDReader.toolbarHasAssistant"
        guard !defaults.bool(forKey: key) else { return }
        defaults.set(true, forKey: key)
        guard !toolbar.items.contains(where: { $0.itemIdentifier == ID.assistant }) else { return }
        toolbar.insertItem(withItemIdentifier: ID.assistant, at: toolbar.items.count)
    }

    private func configure(_ item: NSToolbarItem, _ symbol: String, _ label: String, _ toolTip: String,
                           _ action: Selector, target: AnyObject? = nil) {
        item.image = Self.symbol(symbol, label)
        item.label = label
        item.paletteLabel = label
        item.toolTip = toolTip
        item.isBordered = true
        item.autovalidates = false
        item.target = target ?? actions.target
        item.action = action
    }

    var selectedModeIndex: Int { modeGroup?.selectedIndex ?? 0 }

    func update(documentName: String?, canGoBack: Bool, canGoForward: Bool, inLibrary: Bool = false) {
        documentOpen = documentName != nil
        self.canGoBack = canGoBack
        self.canGoForward = canGoForward
        outlineItem.isEnabled = documentOpen
        findItem.isEnabled = documentOpen || inLibrary
        findItem.toolTip = inLibrary ? "搜索书库 ⌘F" : "文内查找 ⌘F"
        notesButton.isEnabled = !inLibrary
        assistantButton.isEnabled = !inLibrary
        modeGroup?.isEnabled = documentOpen
        applyHistoryState()
        let name = documentName.map {
            $0.lowercased().hasSuffix(".pdf") ? String($0.dropLast(4)) : $0
        } ?? (inLibrary ? "我的书库" : "DD Reader")
        if titleLabel.stringValue != name {
            titleLabel.stringValue = name
            titleLabel.toolTip = documentName
        }
        // Also picks up a display-mode change made from the toolbar's context menu.
        fitTitle()
    }

    private func applyHistoryState() {
        historyGroup?.subitems.first?.isEnabled = canGoBack
        historyGroup?.subitems.last?.isEnabled = canGoForward
    }

    func updateNotes(count: Int, showing: Bool) {
        notesButton.title = count > 0 ? "\(count)" : ""
        notesButton.imagePosition = count > 0 ? .imageLeading : .imageOnly
        notesButton.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        notesButton.state = showing ? .on : .off
        notesButton.setAccessibilityLabel(count > 0 ? "笔记侧栏，\(count) 条笔记" : "笔记侧栏")
    }

    /// `waiting` counts the cards that need a yes or a no.
    func updateAssistant(waiting: Int, showing: Bool) {
        assistantButton.title = waiting > 0 ? "\(waiting)" : ""
        assistantButton.imagePosition = waiting > 0 ? .imageLeading : .imageOnly
        assistantButton.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        assistantButton.state = showing ? .on : .off
        assistantButton.setAccessibilityLabel(waiting > 0 ? "DD助手，\(waiting) 件事等你决定" : "DD助手")
    }

    /// The title is the only elastic item: it truncates, then disappears, before
    /// any control would be pushed into the overflow menu.
    func fit(windowWidth: CGFloat) {
        self.windowWidth = windowWidth
        fitTitle()
    }

    private func fitTitle() {
        let available = min(240, windowWidth - Self.reservedWidth(for: toolbar.displayMode))
        let wanted = ceil(titleLabel.intrinsicContentSize.width) + 4
        titleLabel.isHidden = available < 44
        titleWidth.constant = titleLabel.isHidden ? 0 : max(0, min(wanted, available))
    }
}
