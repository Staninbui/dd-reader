import AppKit

/// 全部对话: the talks of every book and of the library, with a search and the archive.
@MainActor
final class AssistantTalkList: NSView, NSSearchFieldDelegate {
    private let session: AssistantSession
    var onOpen: ((AssistantTalkRow) -> Void)?
    var onArchive: (() -> Void)?
    var onCancel: (() -> Void)?
    private(set) var archived = false

    let search = NSSearchField()
    private let scroll = NSScrollView()
    private let list = AssistantFlippedView()
    private let stack = NSStackView()
    private static let limit = 200

    init(session: AssistantSession) {
        self.session = session
        super.init(frame: .zero)
        search.placeholderString = tr("搜对话")
        search.font = .systemFont(ofSize: 12)
        search.sendsSearchStringImmediately = true
        search.target = self
        search.action = #selector(searched)
        search.delegate = self
        search.setAccessibilityLabel(tr("搜对话"))
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        list.translatesAutoresizingMaskIntoConstraints = false
        list.addSubview(stack)
        scroll.documentView = list
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        for view in [search, scroll] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            view.leadingAnchor.constraint(equalTo: leadingAnchor).isActive = true
            view.trailingAnchor.constraint(equalTo: trailingAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            search.topAnchor.constraint(equalTo: topAnchor),
            scroll.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 8),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            list.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            list.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            list.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            stack.topAnchor.constraint(equalTo: list.topAnchor),
            stack.leadingAnchor.constraint(equalTo: list.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: list.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: list.bottomAnchor, constant: -8)
        ])
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    func show(archived: Bool) {
        self.archived = archived
        search.stringValue = ""
        reload()
        scroll.contentView.scroll(to: .zero)
    }

    @objc private func searched() { reload() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        // The first Esc clears the words, the next one goes back.
        guard selector == #selector(NSResponder.cancelOperation(_:)), search.stringValue.isEmpty else { return false }
        onCancel?()
        return true
    }

    func reload() {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let rows = session.rows(archived: archived, matching: search.stringValue)
        for row in rows.prefix(Self.limit) { add(rowView(row)) }
        if rows.isEmpty {
            let words = !search.stringValue.isEmpty ? tr("没有找到。换个词，或者用书名找。")
                : archived ? tr("还没有归档的对话。") : tr("还没有对话。问过的都会留在这里，按书分开。")
            let label = AssistantStyle.label(words, font: .systemFont(ofSize: 12.5))
            label.alignment = .center
            add(label)
        }
        guard !archived, search.stringValue.isEmpty else { return }
        let count = session.rows(archived: true).count
        guard count > 0 else { return }
        add(AssistantTalkRowView(symbol: "archivebox", title: tr("归档"), detail: "", trailing: "\(count) ›", menu: nil) { [weak self] in
            self?.onArchive?()
        })
    }

    private func add(_ view: NSView) {
        stack.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    private func rowView(_ row: AssistantTalkRow) -> NSView {
        let view = AssistantTalkRowView(
            symbol: row.place == AssistantPlace.library ? "books.vertical" : "bubble.left", title: row.title, detail: row.book,
            trailing: AssistantTalkRow.when(row.date), menu: { [weak self] in self?.rowMenu(row) }) { [weak self] in self?.onOpen?(row) }
        view.toolTip = "\(row.title)\n\(row.book)"
        return view
    }

    private func rowMenu(_ row: AssistantTalkRow) -> NSMenu {
        let menu = NSMenu()
        menu.addItem(LibraryMenuItem(tr("打开")) { [weak self] in self?.onOpen?(row) })
        menu.addItem(LibraryMenuItem(row.archived ? tr("取消归档") : tr("归档")) { [weak self] in
            self?.session.setArchived(row, !row.archived)
            self?.reload()
        })
        menu.addItem(.separator())
        menu.addItem(LibraryMenuItem(tr("删除…")) { [weak self] in self?.delete(row) })
        return menu
    }

    private func delete(_ row: AssistantTalkRow) {
        let alert = NSAlert()
        alert.messageText = tr("删除「\(row.title)」？")
        alert.informativeText = tr("这段对话会从这台 Mac 上删掉，不能恢复。用它存下的笔记和导出的文件不受影响。只是不想看到它的话，可以归档。")
        alert.addButton(withTitle: tr("删除"))
        alert.addButton(withTitle: tr("取消"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        session.delete(row)
        reload()
    }
}

/// One line of the list. The whole line can be pressed; a right click or ⋯ has the rest.
@MainActor
final class AssistantTalkRowView: NSView {
    private let run: () -> Void
    private let makeMenu: (() -> NSMenu?)?
    private let more = IconButton(symbol: "ellipsis", label: tr("更多"))
    private let time = NSTextField(labelWithString: "")
    private var hovering = false { didSet { showMore() } }
    let title: String

    init(symbol: String, title: String, detail: String, trailing: String, menu: (() -> NSMenu?)?, run: @escaping () -> Void) {
        self.run = run
        self.title = title
        makeMenu = menu
        super.init(frame: .zero)
        let icon = NSImageView(image: Theme.symbol(symbol, "", size: 13))
        icon.contentTintColor = Theme.textSecondary
        icon.setAccessibilityElement(false)
        let name = NSTextField(labelWithString: title)
        name.font = .systemFont(ofSize: 12.5, weight: .medium)
        name.lineBreakMode = .byTruncatingTail
        let place = NSTextField(labelWithString: detail)
        place.font = .systemFont(ofSize: 11)
        place.textColor = Theme.textSecondary
        place.lineBreakMode = .byTruncatingTail
        place.isHidden = detail.isEmpty
        time.stringValue = trailing
        time.font = .systemFont(ofSize: 11)
        time.textColor = Theme.textSecondary
        time.setContentCompressionResistancePriority(.required, for: .horizontal)
        // The title takes all the room that is left.
        time.setContentHuggingPriority(.required, for: .horizontal)
        more.target = self
        more.action = #selector(showMenu)
        more.isHidden = true
        let words = NSStackView(views: [name, place])
        words.orientation = .vertical
        words.alignment = .leading
        words.spacing = 1
        words.setHuggingPriority(.init(1), for: .horizontal)
        for label in [name, place] { label.setContentCompressionResistancePriority(.init(1), for: .horizontal) }
        for view in [icon, words, time, more] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            view.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: detail.isEmpty ? 34 : 44),
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            icon.widthAnchor.constraint(equalToConstant: 20),
            words.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            words.trailingAnchor.constraint(equalTo: time.leadingAnchor, constant: -8),
            time.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            more.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4)
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel([title, detail, trailing].filter { !$0.isEmpty }.joined(separator: tr("，")))
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    private func showMore() {
        let canMore = hovering && makeMenu != nil
        more.isHidden = !canMore
        time.alphaValue = canMore ? 0 : 1
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { run() }
    }

    override func menu(for event: NSEvent) -> NSMenu? { makeMenu?() }

    @objc private func showMenu() {
        makeMenu?()?.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: more)
    }

    override func accessibilityPerformPress() -> Bool {
        run()
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard hovering else { return }
        Theme.hoverSurface.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
    }
}

/// The panel's place beside the library, with the same width as in the reading page.
@MainActor
final class AssistantDock: NSView {
    private let backdrop = TintedBackdrop(material: .sidebar)
    private let divider = SurfaceView(fill: Theme.divider)
    let resizer = SidebarResizer()
    private weak var panel: NSView?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        for view in [backdrop, divider, resizer] as [NSView] { addSubview(view) }
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    func hold(_ view: NSView) {
        guard view.superview !== self else { return }
        panel = view
        addSubview(view, positioned: .below, relativeTo: resizer)
        view.isHidden = false
        needsLayout = true
    }

    override func layout() {
        super.layout()
        backdrop.frame = bounds
        divider.frame = CGRect(x: 0, y: 0, width: 1, height: bounds.height)
        resizer.frame = CGRect(x: 0, y: 0, width: SidebarResizer.width, height: bounds.height)
        if let panel, panel.superview === self {
            panel.frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - 8))
        }
    }
}
