import AppKit

/// A quiet button that opens a menu: the model in use, or what DD助手 may do.
final class AssistantMenuButton: NSButton {
    enum Look { case quiet, framed, calling }
    private var hovering = false { didSet { needsDisplay = true } }
    /// `calling` is for a choice that has to be made before anything works.
    var look = Look.quiet {
        didSet {
            guard look != oldValue else { return }
            contentTintColor = look == .calling ? Theme.statusBlue : look == .framed ? .labelColor : Theme.textSecondary
            font = .systemFont(ofSize: 11.5, weight: look == .calling ? .semibold : .regular)
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    static func make(label: String, target: AnyObject, action: Selector) -> AssistantMenuButton {
        let button = AssistantMenuButton(title: "", target: target, action: action)
        button.isBordered = false
        button.bezelStyle = .regularSquare
        button.font = .systemFont(ofSize: 11.5)
        button.contentTintColor = Theme.textSecondary
        button.image = Theme.symbol("chevron.down", "", size: 8, weight: .semibold)
        button.imagePosition = .imageTrailing
        button.imageHugsTitle = true
        button.cell?.lineBreakMode = .byTruncatingMiddle
        button.setAccessibilityLabel(label)
        button.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        return button
    }

    override var intrinsicContentSize: NSSize {
        let size = super.intrinsicContentSize
        return NSSize(width: size.width + 12, height: 22)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func draw(_ dirtyRect: NSRect) {
        let frame = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        if look == .calling {
            Theme.statusBlue.withAlphaComponent(0.12).setFill()
            frame.fill()
        }
        if hovering {
            Theme.hoverSurface.setFill()
            frame.fill()
        }
        if look != .quiet {
            (look == .calling ? Theme.statusBlue.withAlphaComponent(0.35) : Theme.cardBorder).setStroke()
            frame.stroke()
        }
        super.draw(dirtyRect)
    }
}

/// The round button that sends, and stops while a reply is being written.
final class AssistantSendButton: NSButton {
    static let side: CGFloat = 26

    static func make(target: AnyObject, action: Selector) -> AssistantSendButton {
        let button = AssistantSendButton(title: "", target: target, action: action)
        button.isBordered = false
        button.bezelStyle = .regularSquare
        button.contentTintColor = .white
        for axis in [NSLayoutConstraint.Orientation.horizontal, .vertical] {
            button.setContentHuggingPriority(.required, for: axis)
            button.setContentCompressionResistancePriority(.required, for: axis)
        }
        button.show(busy: false, enabled: false)
        return button
    }

    func show(busy: Bool, enabled: Bool) {
        let name = busy ? tr("停下") : tr("发送")
        image = Theme.symbol(busy ? "stop.fill" : "arrow.up", name, size: busy ? 10 : 12, weight: .bold)
        // Set after the image, or the button would go back to showing its title beside it.
        imagePosition = .imageOnly
        toolTip = busy ? tr("停下") : tr("发送 ↩")
        setAccessibilityLabel(name)
        isEnabled = enabled
        needsDisplay = true
    }

    override var intrinsicContentSize: NSSize { NSSize(width: Self.side, height: Self.side) }

    override func draw(_ dirtyRect: NSRect) {
        Theme.accentFill.withAlphaComponent(isEnabled ? (isHighlighted ? 0.8 : 1) : 0.35).setFill()
        NSBezierPath(ovalIn: bounds.insetBy(dx: 0.5, dy: 0.5)).fill()
        super.draw(dirtyRect)
    }
}

/// The rounded box with everything that makes a question: what goes along, the words, the model.
final class AssistantComposerBox: SurfaceView {
    var onPress: (() -> Void)?
    var focused = false {
        didSet {
            stroke = focused ? NSColor.controlAccentColor : Theme.cardBorder
            strokeWidth = focused ? 1.5 : 0.5
        }
    }

    init() { super.init(fill: Theme.inputSurface, stroke: Theme.cardBorder, radius: 13) }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    /// A click anywhere on the box starts typing.
    override func mouseDown(with event: NSEvent) { onPress?() }
}

/// Where the reader pastes an API key. It goes to the Keychain of this Mac and to the service it
/// belongs to, and nowhere else; the panel never sees it again.
@MainActor
final class AssistantKeyCard: SurfaceView {
    private let choices = AssistantModels.cloud
    private let picker = NSPopUpButton()
    let keyField = NSSecureTextField()
    private let note = AssistantStyle.label("")
    private let problem = AssistantStyle.label("", color: Theme.statusRed)
    private let onConnect: (AssistantModels.Service, String) -> Void
    private let onOther: () -> Void
    private var connectButton: AssistantPill?
    private var custom: AssistantModels.Service?

    init(service: AssistantModels.Service?, onConnect: @escaping (AssistantModels.Service, String) -> Void,
         onOther: @escaping () -> Void, onClose: @escaping () -> Void) {
        self.onConnect = onConnect
        self.onOther = onOther
        super.init(fill: Theme.cardSurface, stroke: Theme.cardBorder, radius: 10)
        for choice in choices { picker.addItem(withTitle: choice.title) }
        if let service {
            if let at = choices.firstIndex(where: { AssistantModels.same($0.baseURL, service.baseURL) }) {
                picker.selectItem(at: at)
            } else {
                custom = service
                picker.addItem(withTitle: service.title)
                picker.selectItem(at: choices.count)
            }
        }
        picker.addItem(withTitle: tr("其他服务…"))
        picker.controlSize = .small
        picker.font = .systemFont(ofSize: 11.5)
        picker.target = self
        picker.action = #selector(picked)
        picker.setAccessibilityLabel(tr("服务"))
        keyField.placeholderString = tr("粘贴 API key")
        keyField.setAccessibilityLabel("API key")
        keyField.font = .systemFont(ofSize: 12)
        keyField.target = self
        keyField.action = #selector(connect)
        keyField.cell?.sendsActionOnEndEditing = false

        let go = AssistantPill.make(tr("保存并连接"), prominent: true) { [weak self] in self?.connect() }
        connectButton = go
        let row = NSStackView(views: [
            go, AssistantPill.make(tr("取消"), tint: Theme.textSecondary) { onClose() }, NSView(),
            AssistantPill.make(tr("去哪拿 key"), tint: Theme.textSecondary) { [weak self] in self?.openKeyPage() }
        ])
        row.orientation = .horizontal
        row.distribution = .fill
        row.spacing = 6
        let title = AssistantStyle.label(tr("填 API key"), color: .labelColor, font: .systemFont(ofSize: 12.5, weight: .semibold))
        embed(fullWidthStack([title, picker, keyField, note, problem, row], spacing: 7),
              insets: NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10))
        problem.isHidden = true
        describe()
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    private var service: AssistantModels.Service? {
        let at = picker.indexOfSelectedItem
        if choices.indices.contains(at) { return choices[at] }
        return at == choices.count ? custom : nil
    }

    private func describe() {
        guard let service else { return }
        note.stringValue = tr("先向 \(service.host) 要一次模型列表来验证，不花钱。key 只存在这台 Mac 的钥匙串里，聊天的费用由你的账户承担。")
        window?.recalculateKeyViewLoop()
    }

    @objc private func picked() {
        guard service != nil else {
            onOther()
            return
        }
        show(problem: "")
        describe()
    }

    @objc private func connect() {
        guard let service, connectButton?.isEnabled == true else { return }
        let key = keyField.stringValue
        show(problem: "")
        setBusy(true)
        onConnect(service, key)
    }

    private func openKeyPage() {
        guard let page = service?.keyPage, let url = URL(string: page) else {
            show(problem: tr("在这个服务自己的网站上创建。"))
            return
        }
        NSWorkspace.shared.open(url)
    }

    func setBusy(_ busy: Bool) {
        connectButton?.isEnabled = !busy
        connectButton?.title = busy ? tr("正在验证…") : tr("保存并连接")
        keyField.isEnabled = !busy
        picker.isEnabled = !busy
    }

    func show(problem text: String) {
        setBusy(false)
        problem.stringValue = text
        problem.isHidden = text.isEmpty
    }
}
