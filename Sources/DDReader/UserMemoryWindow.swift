import AppKit

/// 关于你的记忆: everything DD助手 and the reading companion remember about the reader, to look
/// through, correct and delete.
@MainActor
final class UserMemoryWindowController: NSWindowController, NSSearchFieldDelegate {
    private let store: UserMemoryStore
    private let progress: () -> [String]
    let searchField = NSSearchField()
    let newField = NSTextField()
    let pauseBox = NSButton(checkboxWithTitle: tr("暂停：不再记新的，也不使用已经记下的"), target: nil, action: nil)
    let learnBox = NSButton(checkboxWithTitle: tr("精灵可以从聊天里记下你说的习惯和在学的东西，每次都告诉你，能马上撤销"), target: nil, action: nil)
    private let status = NSTextField(wrappingLabelWithString: "")
    private let list = NSStackView()
    private let scroll = NSScrollView()
    private var editingID: UUID?
    private weak var editingField: NSTextField?

    init(store: UserMemoryStore = .shared, progress: @escaping () -> [String]) {
        self.store = store
        self.progress = progress
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 560),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = tr("关于你的记忆")
        window.backgroundColor = Theme.chrome
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 420, height: 400)
        super.init(window: window)
        build()
        store.addObserver { [weak self] in self?.reload() }
        reload()
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("Programmatic window controller") }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        reload()
        window?.makeKeyAndOrderFront(sender)
    }

    private func build() {
        guard let content = window?.contentView else { return }
        let caption = NSTextField(wrappingLabelWithString:
            tr("DD助手和精灵共用这一份记忆，只存在这台 Mac 上。提问时，和问题有关的几条会一起交给你设置的模型。"
            + "健康、财务、证件、密码和住址不记，书里的文字也不会被当成你说的话记下来。"))
        caption.font = .systemFont(ofSize: 11.5)
        caption.textColor = Theme.textSecondary
        searchField.placeholderString = tr("搜索记忆")
        searchField.delegate = self
        searchField.setAccessibilityLabel(tr("搜索记忆"))
        newField.placeholderString = tr("写一条想让它记住的，例如「例子用做饭来打比方」")
        newField.target = self
        newField.action = #selector(addItem)
        newField.setAccessibilityLabel(tr("新的记忆"))
        let add = NSButton(title: tr("记住"), target: self, action: #selector(addItem))
        let addRow = NSStackView(views: [newField, add])
        addRow.orientation = .horizontal
        addRow.distribution = .fill
        add.setContentHuggingPriority(.required, for: .horizontal)
        pauseBox.target = self
        pauseBox.action = #selector(togglePause)
        learnBox.target = self
        learnBox.action = #selector(toggleLearning)
        status.font = .systemFont(ofSize: 11.5)
        status.textColor = Theme.statusOrange
        status.isHidden = true

        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 8
        list.translatesAutoresizingMaskIntoConstraints = false
        let holder = UserMemoryListView()
        holder.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(list)
        scroll.documentView = holder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let well = scrollWell(scroll)

        let clear = NSButton(title: tr("全部清空…"), target: self, action: #selector(clearAll))
        let bottom = NSStackView(views: [pauseBox, NSView(), clear])
        bottom.orientation = .horizontal
        bottom.distribution = .fill

        let column = fullWidthStack([caption, addRow, status, searchField, well, learnBox, bottom], spacing: 10)
        column.distribution = .fill
        column.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(column)
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            column.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
            column.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 18),
            column.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -18),
            holder.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            holder.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            holder.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            list.topAnchor.constraint(equalTo: holder.topAnchor, constant: 8),
            list.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: 8),
            list.trailingAnchor.constraint(equalTo: holder.trailingAnchor, constant: -8),
            list.bottomAnchor.constraint(equalTo: holder.bottomAnchor, constant: -8)
        ])
    }

    /// The items that match the search box, newest first.
    var shownItems: [UserMemoryItem] {
        let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return store.items }
        return store.items.filter { CompanionLearning.shown($0).localizedCaseInsensitiveContains(query) }
    }

    func reload() {
        pauseBox.state = store.paused ? .on : .off
        learnBox.state = store.learns ? .on : .off
        learnBox.isEnabled = !store.paused
        newField.isEnabled = !store.paused
        list.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let items = shownItems
        for item in items { add(row(item)) }
        if items.isEmpty {
            add(AssistantStyle.label(store.items.isEmpty ? tr("还没有记下什么。对精灵或 DD助手说「记住…」，或者在上面写一条。") : tr("没有找到")))
        }
        let lines = searchField.stringValue.isEmpty ? progress() : []
        if !lines.isEmpty {
            add(AssistantStyle.label(tr("读书进度（来自阅读记录，不另外存）"), font: .systemFont(ofSize: 11, weight: .semibold)))
            for line in lines { add(AssistantStyle.label(line, font: .systemFont(ofSize: 12))) }
        }
    }

    private func add(_ view: NSView) {
        list.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
    }

    private func row(_ item: UserMemoryItem) -> NSView {
        let day = DateFormatter()
        day.locale = AppLanguage.current == .simplified ? Locale(identifier: "zh_CN") : AppLanguage.current.locale
        day.setLocalizedDateFormatFromTemplate("yMMMd")
        let about = AssistantStyle.label("\(item.kind.title) · \(item.author.title) · \(day.string(from: item.updatedAt))")
        let id = item.id
        let words: NSView
        let buttons: [NSView]
        if editingID == id {
            let field = NSTextField(string: CompanionLearning.shown(item))
            field.setAccessibilityLabel(tr("修改这条记忆"))
            field.target = self
            field.action = #selector(finishEditing)
            editingField = field
            words = field
            buttons = [AssistantPill.make(tr("存好"), prominent: true) { [weak self] in self?.finishEditing() },
                       AssistantPill.make(tr("取消"), tint: Theme.textSecondary) { [weak self] in
                           self?.editingID = nil
                           self?.reload()
                       }]
        } else {
            words = AssistantStyle.label(CompanionLearning.shown(item), color: .labelColor, font: .systemFont(ofSize: 13))
            buttons = [AssistantPill.make(tr("修改"), tint: Theme.textSecondary) { [weak self] in
                self?.editingID = id
                self?.reload()
                self?.window?.makeFirstResponder(self?.editingField)
            }, AssistantPill.make(tr("删除"), tint: Theme.statusRed) { [weak self] in self?.store.remove(id) }]
        }
        let bottom = NSStackView(views: [about] + buttons)
        bottom.orientation = .horizontal
        bottom.distribution = .fill
        bottom.spacing = 6
        about.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return CardView(fullWidthStack([words, bottom], spacing: 5), inset: 9)
    }

    private func say(_ text: String) {
        status.stringValue = text
        status.isHidden = text.isEmpty
    }

    func controlTextDidChange(_ notification: Notification) {
        if notification.object as? NSSearchField === searchField { reload() }
    }

    @objc func addItem() {
        let text = newField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        switch store.add(text, author: .reader) {
        case .saved:
            newField.stringValue = ""
            say(store.lastSaveFailed ? tr("没能写到硬盘上，重启后这一条会丢") : "")
        case .known: say(tr("这一条已经记着了"))
        case let .refused(reason): say(reason)
        }
    }

    @objc private func finishEditing() {
        guard let id = editingID, let field = editingField else { return }
        if let problem = store.update(id, text: field.stringValue) {
            say(problem)
            return
        }
        editingID = nil
        say("")
        reload()
    }

    @objc private func togglePause() {
        store.setPaused(pauseBox.state == .on)
    }

    @objc private func toggleLearning() {
        store.setLearns(learnBox.state == .on)
    }

    @objc private func clearAll() {
        guard !store.items.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = tr("清空 \(store.items.count) 条记忆？")
        alert.informativeText = tr("清空后不能恢复。笔记、对话和读书进度不受影响。")
        alert.addButton(withTitle: tr("清空"))
        alert.addButton(withTitle: tr("取消"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        store.removeAll()
    }
}

private final class UserMemoryListView: NSView {
    override var isFlipped: Bool { true }
}
