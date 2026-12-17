import AppKit

/// Unified compact toolbar: navigation on the leading edge, document + selection
/// mode centered, find and notes on the trailing edge. It never wraps.
@MainActor
final class MainToolbar: NSObject, NSToolbarDelegate {
    struct Actions {
        let target: AnyObject
        let outline: Selector
        let history: Selector
        let recent: Selector
        let open: Selector
        let mode: Selector
        let window: AnyObject
        let find: Selector
        let notes: Selector
    }

    private enum ID {
        static let outline = NSToolbarItem.Identifier("outline")
        static let history = NSToolbarItem.Identifier("history")
        static let recent = NSToolbarItem.Identifier("recent")
        static let open = NSToolbarItem.Identifier("open")
        static let title = NSToolbarItem.Identifier("title")
        static let mode = NSToolbarItem.Identifier("mode")
        static let find = NSToolbarItem.Identifier("find")
        static let notes = NSToolbarItem.Identifier("notes")
    }

    let toolbar = NSToolbar(identifier: "DDReaderMain")
    private(set) var recentItem = NSToolbarItem(itemIdentifier: ID.recent)
    private var outlineItem = NSToolbarItem(itemIdentifier: ID.outline)
    private var historyGroup: NSToolbarItemGroup?
    private var modeGroup: NSToolbarItemGroup?
    private var findItem = NSToolbarItem(itemIdentifier: ID.find)
    private let titleLabel = NSTextField(labelWithString: "DD Reader")
    private lazy var titleWidth = titleLabel.widthAnchor.constraint(equalToConstant: 80)
    private let notesButton = NSButton()
    private let actions: Actions
    private var availableTitleWidth: CGFloat = 220

    init(actions: Actions) {
        self.actions = actions
        super.init()
        titleLabel.font = .systemFont(ofSize: 12.5, weight: .semibold)
        titleLabel.alignment = .center
        titleLabel.lineBreakMode = .byTruncatingMiddle
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        notesButton.bezelStyle = .toolbar
        notesButton.setButtonType(.pushOnPushOff)
        notesButton.image = Theme.symbol("note.text", "笔记侧栏")
        notesButton.imagePosition = .imageOnly
        notesButton.title = ""
        notesButton.toolTip = "笔记侧栏 ⇧⌘L"
        notesButton.setAccessibilityLabel("笔记侧栏")
        notesButton.target = actions.window
        notesButton.action = actions.notes

        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        toolbar.centeredItemIdentifiers = [ID.title, ID.mode]
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [ID.outline, ID.history, ID.recent, ID.open, .flexibleSpace, ID.title, ID.mode,
         .flexibleSpace, ID.find, ID.notes]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch identifier {
        case ID.outline:
            configure(outlineItem, "sidebar.left", "目录 ⌘T", actions.outline)
            outlineItem.isEnabled = false
            return outlineItem
        case ID.recent:
            configure(recentItem, "clock.arrow.circlepath", "最近阅读", actions.recent)
            recentItem.visibilityPriority = .high
            return recentItem
        case ID.open:
            let item = NSToolbarItem(itemIdentifier: identifier)
            configure(item, "doc.badge.plus", "打开 PDF… ⌘O", actions.open)
            item.visibilityPriority = .high
            return item
        case ID.find:
            configure(findItem, "magnifyingglass", "文内查找 ⌘F", actions.find, target: actions.window)
            findItem.isEnabled = false
            findItem.visibilityPriority = .high
            return findItem
        case ID.history:
            let group = NSToolbarItemGroup(
                itemIdentifier: identifier,
                images: [Theme.symbol("chevron.left", "后退 ⌘["), Theme.symbol("chevron.right", "前进 ⌘]")],
                selectionMode: .momentary, labels: ["后退", "前进"],
                target: actions.target, action: actions.history)
            group.label = "后退与前进"
            group.controlRepresentation = .expanded
            group.autovalidates = false
            for (item, tip) in zip(group.subitems, ["后退 ⌘[", "前进 ⌘]"]) {
                item.toolTip = tip
                item.autovalidates = false
                item.isEnabled = false
            }
            historyGroup = group
            return group
        case ID.mode:
            let group = NSToolbarItemGroup(
                itemIdentifier: identifier, titles: ["普通", "同栏", "自由"],
                selectionMode: .selectOne, labels: ["普通", "同栏查询", "自由选区"],
                target: actions.target, action: actions.mode)
            group.label = "选择模式"
            group.toolTip = "选择模式 · 普通模式下长按滑查，⌥ 单击取词"
            group.selectedIndex = 0
            group.autovalidates = false
            group.visibilityPriority = .high
            modeGroup = group
            return group
        case ID.title:
            let item = NSToolbarItem(itemIdentifier: identifier)
            item.label = "当前文档"
            titleWidth.isActive = true
            item.view = titleLabel
            item.visibilityPriority = .low
            return item
        case ID.notes:
            let item = NSToolbarItem(itemIdentifier: identifier)
            item.label = "笔记侧栏"
            item.view = notesButton
            item.visibilityPriority = .high
            let menu = NSMenuItem(title: "笔记侧栏", action: actions.notes, keyEquivalent: "")
            menu.target = actions.window
            item.menuFormRepresentation = menu
            return item
        default:
            return nil
        }
    }

    private func configure(_ item: NSToolbarItem, _ symbol: String, _ label: String, _ action: Selector,
                           target: AnyObject? = nil) {
        item.image = Theme.symbol(symbol, label)
        item.label = label
        item.toolTip = label
        item.isBordered = true
        item.autovalidates = false
        item.target = target ?? actions.target
        item.action = action
    }

    var selectedModeIndex: Int { modeGroup?.selectedIndex ?? 0 }

    func update(documentName: String?, canGoBack: Bool, canGoForward: Bool) {
        let open = documentName != nil
        outlineItem.isEnabled = open
        findItem.isEnabled = open
        modeGroup?.isEnabled = open
        historyGroup?.subitems.first?.isEnabled = canGoBack
        historyGroup?.subitems.last?.isEnabled = canGoForward
        let name = documentName.map {
            $0.lowercased().hasSuffix(".pdf") ? String($0.dropLast(4)) : $0
        } ?? "DD Reader"
        if titleLabel.stringValue != name {
            titleLabel.stringValue = name
            titleLabel.toolTip = documentName
            fitTitle()
        }
    }

    func updateNotes(count: Int, showing: Bool) {
        notesButton.title = count > 0 ? "\(count)" : ""
        notesButton.imagePosition = count > 0 ? .imageLeading : .imageOnly
        notesButton.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
        notesButton.state = showing ? .on : .off
        notesButton.setAccessibilityLabel(count > 0 ? "笔记侧栏，\(count) 条笔记" : "笔记侧栏")
    }

    /// The title is the only elastic item: it truncates, then disappears, before
    /// any control would be pushed into the overflow menu.
    func fit(windowWidth: CGFloat) {
        availableTitleWidth = min(240, windowWidth - 590)
        fitTitle()
    }

    private func fitTitle() {
        let wanted = ceil(titleLabel.intrinsicContentSize.width) + 4
        titleWidth.constant = max(0, min(wanted, availableTitleWidth))
        titleLabel.isHidden = availableTitleWidth < 44
        if titleLabel.isHidden { titleWidth.constant = 0 }
    }
}
