import AppKit

/// Start page: brand, a dashed drop target and the recent / noted document card.
/// It scrolls when the window is shorter than its content.
@MainActor
final class WelcomeView: NSView {
    let issueLabel = NSTextField(wrappingLabelWithString: "")
    let recentCard = SurfaceView(fill: Theme.cardSurface, stroke: Theme.cardBorder, radius: 10)
    var onDrop: ((URL) -> Void)?

    private let dropZone = DropZoneView()
    private let caption = NSTextField(labelWithString: "将 PDF 文件拖放到此处即可直接开始阅读")
    private static let idleCaption = "将 PDF 文件拖放到此处即可直接开始阅读"
    private static let hoverCaption = "松开鼠标即可打开该 PDF 文档"

    init(openTarget: AnyObject, openAction: Selector, sampleAction: Selector? = nil) {
        super.init(frame: .zero)
        registerForDraggedTypes([.fileURL])

        let icon = NSImageView(image: NSApp.applicationIconImage ?? NSImage())
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.setAccessibilityLabel("DD Reader 应用图标")

        let heading = NSTextField(labelWithString: "DD Reader")
        heading.font = .systemFont(ofSize: 24, weight: .semibold)
        let subtitle = NSTextField(wrappingLabelWithString: "双栏英文技术阅读 · 长按滑查 · 整句翻译 · Notion 随读随记")
        subtitle.font = .systemFont(ofSize: 12)
        subtitle.textColor = Theme.textSecondary
        subtitle.alignment = .center

        let openButton = PillButton(title: "打开 PDF…  ⌘O", target: openTarget, action: openAction)
        openButton.prominent = true
        openButton.controlSize = .large
        openButton.restyle(symbol: "doc.badge.plus")
        openButton.setAccessibilityLabel("打开 PDF…")

        caption.font = .systemFont(ofSize: 11.5)
        caption.textColor = Theme.textSecondary
        caption.alignment = .center
        caption.lineBreakMode = .byTruncatingTail
        caption.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        var dropViews: [NSView] = [openButton]
        if let sampleAction {
            // For a first look without a PDF at hand: a short easy page and a short paper page.
            let sampleButton = PillButton(title: "先用示例试试", target: openTarget, action: sampleAction)
            sampleButton.controlSize = .large
            sampleButton.restyle(symbol: "book")
            sampleButton.setAccessibilityLabel("打开示例文档")
            dropViews.append(sampleButton)
        }
        dropViews.append(caption)
        let dropStack = NSStackView(views: dropViews)
        dropStack.orientation = .vertical
        dropStack.alignment = .centerX
        dropStack.spacing = 8
        dropStack.translatesAutoresizingMaskIntoConstraints = false
        dropZone.addSubview(dropStack)

        issueLabel.font = .systemFont(ofSize: 11.5)
        issueLabel.textColor = Theme.statusRed
        issueLabel.alignment = .center
        issueLabel.isSelectable = true
        issueLabel.maximumNumberOfLines = 3
        issueLabel.isHidden = true

        let column = NSStackView(views: [icon, heading, subtitle, dropZone, issueLabel, recentCard])
        column.orientation = .vertical
        column.alignment = .centerX
        column.spacing = 10
        column.setCustomSpacing(4, after: heading)
        column.setCustomSpacing(16, after: subtitle)
        column.translatesAutoresizingMaskIntoConstraints = false

        let document = FlippedView()
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(column)

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = document
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)

        let preferredWidth = column.widthAnchor.constraint(equalToConstant: 420)
        preferredWidth.priority = .defaultHigh
        let centerY = column.centerYAnchor.constraint(equalTo: document.centerYAnchor)
        centerY.priority = .defaultLow
        let fitHeight = document.heightAnchor.constraint(equalTo: scroll.contentView.heightAnchor)
        fitHeight.priority = .defaultLow
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            document.heightAnchor.constraint(greaterThanOrEqualTo: scroll.contentView.heightAnchor),
            fitHeight,
            column.centerXAnchor.constraint(equalTo: document.centerXAnchor),
            centerY,
            column.topAnchor.constraint(greaterThanOrEqualTo: document.topAnchor, constant: 20),
            column.bottomAnchor.constraint(lessThanOrEqualTo: document.bottomAnchor, constant: -20),
            column.widthAnchor.constraint(lessThanOrEqualTo: document.widthAnchor, constant: -28),
            preferredWidth,
            icon.widthAnchor.constraint(equalToConstant: 72),
            icon.heightAnchor.constraint(equalToConstant: 72),
            subtitle.widthAnchor.constraint(equalTo: column.widthAnchor),
            dropZone.widthAnchor.constraint(equalTo: column.widthAnchor),
            recentCard.widthAnchor.constraint(equalTo: column.widthAnchor),
            issueLabel.widthAnchor.constraint(lessThanOrEqualTo: column.widthAnchor),
            dropStack.topAnchor.constraint(equalTo: dropZone.topAnchor, constant: 16),
            dropStack.bottomAnchor.constraint(equalTo: dropZone.bottomAnchor, constant: -14),
            dropStack.centerXAnchor.constraint(equalTo: dropZone.centerXAnchor),
            dropStack.widthAnchor.constraint(lessThanOrEqualTo: dropZone.widthAnchor, constant: -20)
        ])
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    private func file(_ sender: NSDraggingInfo) -> URL? {
        let urls = sender.draggingPasteboard.readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]
        ) as? [URL]
        guard let urls, urls.count == 1 else { return nil }
        return urls.first
    }

    private func setHovering(_ hovering: Bool) {
        dropZone.hovering = hovering
        caption.stringValue = hovering ? Self.hoverCaption : Self.idleCaption
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let url = file(sender) else { return [] }
        setHovering(url.pathExtension.lowercased() == "pdf")
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { setHovering(false) }
    override func draggingEnded(_ sender: NSDraggingInfo) { setHovering(false) }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        setHovering(false)
        guard let url = file(sender) else { return false }
        onDrop?(url)
        return true
    }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

private final class DropZoneView: NSView {
    var hovering = false { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 14, yRadius: 14)
        (hovering ? NSColor.controlAccentColor.withAlphaComponent(0.10) : Theme.dropZoneFill).setFill()
        path.fill()
        (hovering ? NSColor.controlAccentColor : Theme.dropZoneBorder).setStroke()
        path.lineWidth = hovering ? 2 : 1.25
        path.setLineDash([6, 4], count: 2, phase: 0)
        path.stroke()
    }
}
