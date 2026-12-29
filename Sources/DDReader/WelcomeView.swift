import AppKit

/// What the library shows while it is empty: brand, a drop target and the sample document.
/// It scrolls when the window is shorter than its content.
@MainActor
final class WelcomeView: NSView {
    let issueLabel = NSTextField(wrappingLabelWithString: "")
    var onDrop: ((URL) -> Void)?
    var onAdd: (([URL]) -> Void)?

    private let dropZone = DropZoneView()
    private let caption = NSTextField(labelWithString: WelcomeView.idleCaption)
    private static var idleCaption: String { tr("把一个 PDF 拖进来直接读，把整个文件夹拖进来建书库") }
    private static var hoverCaption: String { tr("松开鼠标就好") }

    init(openTarget: AnyObject, openAction: Selector, sampleAction: Selector? = nil) {
        super.init(frame: .zero)
        registerForDraggedTypes([.fileURL])

        let icon = NSImageView(image: NSApp.applicationIconImage ?? NSImage())
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.setAccessibilityLabel(tr("DD Reader 应用图标"))

        let heading = NSTextField(labelWithString: "DD Reader")
        heading.font = .systemFont(ofSize: 24, weight: .semibold)
        let subtitle = NSTextField(wrappingLabelWithString: tr("双栏英文技术阅读 · 长按滑查 · 整句翻译 · Notion 随读随记"))
        subtitle.font = .systemFont(ofSize: 12)
        subtitle.textColor = Theme.textSecondary
        subtitle.alignment = .center

        let openButton = PillButton(title: tr("打开 PDF…  ⌘O"), target: openTarget, action: openAction)
        openButton.prominent = true
        openButton.controlSize = .large
        openButton.restyle(symbol: "doc.badge.plus")
        openButton.setAccessibilityLabel(tr("打开 PDF…"))

        caption.font = .systemFont(ofSize: 11.5)
        caption.textColor = Theme.textSecondary
        caption.alignment = .center
        caption.lineBreakMode = .byTruncatingTail
        caption.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        var dropViews: [NSView] = [openButton]
        if let sampleAction {
            // For a first look without a PDF at hand: a short easy page and a short paper page.
            let sampleButton = PillButton(title: tr("先用示例试试"), target: openTarget, action: sampleAction)
            sampleButton.controlSize = .large
            sampleButton.restyle(symbol: "book")
            sampleButton.setAccessibilityLabel(tr("打开示例文档"))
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

        let column = NSStackView(views: [icon, heading, subtitle, dropZone, issueLabel])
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
            issueLabel.widthAnchor.constraint(lessThanOrEqualTo: column.widthAnchor),
            dropStack.topAnchor.constraint(equalTo: dropZone.topAnchor, constant: 16),
            dropStack.bottomAnchor.constraint(equalTo: dropZone.bottomAnchor, constant: -14),
            dropStack.centerXAnchor.constraint(equalTo: dropZone.centerXAnchor),
            dropStack.widthAnchor.constraint(lessThanOrEqualTo: dropZone.widthAnchor, constant: -20)
        ])
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    private func files(_ sender: NSDraggingInfo) -> [URL] {
        let urls = sender.draggingPasteboard.readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]
        ) as? [URL]
        return urls ?? []
    }

    private func setHovering(_ hovering: Bool) {
        dropZone.hovering = hovering
        caption.stringValue = hovering ? Self.hoverCaption : Self.idleCaption
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let urls = files(sender)
        guard !urls.isEmpty else { return [] }
        let singleEPUB = urls.count == 1 && urls[0].pathExtension.lowercased() == "epub"
        setHovering(singleEPUB || urls.contains { LibraryFiles.isPDF($0) || $0.hasDirectoryPath })
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { setHovering(false) }
    override func draggingEnded(_ sender: NSDraggingInfo) { setHovering(false) }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        setHovering(false)
        let urls = files(sender)
        guard let first = urls.first else { return false }
        if urls.count == 1, !first.hasDirectoryPath,
           LibraryFiles.isPDF(first) || first.pathExtension.lowercased() == "epub" {
            onDrop?(first)
            return true
        }
        let libraryURLs = urls.filter { LibraryFiles.isPDF($0) || $0.hasDirectoryPath }
        guard !libraryURLs.isEmpty else { return false }
        onAdd?(libraryURLs)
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
