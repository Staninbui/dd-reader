import AppKit

/// A sticky note or text box in the notes sidebar. Its bar has the color it has on the page.
final class PageItemRowView: NSTableCellView {
    private static let textFont = NSFont.systemFont(ofSize: 12)
    private static let lines = 4
    /// Color bar (3) + leading gap (9) + trailing padding (8), as on a note's card.
    private static let horizontalChrome: CGFloat = 20
    private static let measure: NSTextField = {
        let field = NSTextField(wrappingLabelWithString: "")
        field.isSelectable = false
        field.font = PageItemRowView.textFont
        return field
    }()

    private static func textHeight(_ text: String, width: CGFloat) -> CGFloat {
        let area = NSRect(x: 0, y: 0, width: max(40, width), height: 10_000)
        measure.stringValue = "测" /* kept: measured */
        let line = ceil(measure.cell?.cellSize(forBounds: area).height ?? 16)
        measure.stringValue = text
        let full = ceil(measure.cell?.cellSize(forBounds: area).height ?? line)
        return min(full, line * CGFloat(lines))
    }

    private static func words(_ item: PageItem) -> String { item.text.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// 1pt card inset + 8pt padding top and bottom, the header, 4pt, the text.
    static func height(for item: PageItem, width: CGFloat) -> CGFloat {
        18 + 22 + 4 + textHeight(words(item), width: width - horizontalChrome)
    }

    var onJump: ((UUID) -> Void)?
    var onEdit: ((UUID) -> Void)?
    var onDelete: ((UUID) -> Void)?

    let metaLabel = NSTextField(labelWithString: "")
    let textLabel = NSTextField(wrappingLabelWithString: "")
    let jumpButton = IconButton(symbol: "arrow.uturn.backward", label: tr("回原文"))
    let editButton = IconButton(symbol: "pencil", label: tr("编辑"))
    let deleteButton = IconButton(symbol: "trash", label: tr("删除"))
    private let card = SurfaceView(fill: Theme.cardSurface, stroke: Theme.cardBorder, radius: 10)
    private let colorBar = SurfaceView(fill: Theme.accentAmber, radius: 1.5)
    private let icon = NSImageView()
    private lazy var textHeightConstraint = textLabel.heightAnchor.constraint(equalToConstant: 16)
    private var itemID: UUID?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        icon.contentTintColor = Theme.textSecondary
        icon.setAccessibilityElement(false)
        icon.setContentHuggingPriority(.required, for: .horizontal)
        metaLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
        metaLabel.textColor = Theme.textSecondary
        metaLabel.lineBreakMode = .byTruncatingTail
        metaLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textLabel.font = Self.textFont
        textLabel.textColor = .labelColor
        textLabel.isSelectable = false
        textLabel.maximumNumberOfLines = Self.lines
        textLabel.cell?.truncatesLastVisibleLine = true
        textLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textLabel.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        for (button, action) in [(jumpButton, #selector(jumpClicked)), (editButton, #selector(editClicked)),
                                 (deleteButton, #selector(deleteClicked))] {
            button.target = self
            button.action = action
        }

        let header = NSStackView(views: [icon, metaLabel, NSView(), jumpButton, editButton, deleteButton])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 2
        header.setCustomSpacing(4, after: icon)
        header.setHuggingPriority(.defaultLow, for: .horizontal)
        let stack = NSStackView(views: [header, textLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        for view in [card, colorBar, stack] as [NSView] { view.translatesAutoresizingMaskIntoConstraints = false }
        card.addSubview(colorBar)
        card.addSubview(stack)
        addSubview(card)
        let bottom = stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -8)
        bottom.priority = .defaultHigh
        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: topAnchor, constant: 1),
            card.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1),
            card.leadingAnchor.constraint(equalTo: leadingAnchor),
            card.trailingAnchor.constraint(equalTo: trailingAnchor),
            colorBar.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 4),
            colorBar.topAnchor.constraint(equalTo: card.topAnchor, constant: 8),
            colorBar.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -8),
            colorBar.widthAnchor.constraint(equalToConstant: 3),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 8),
            bottom,
            stack.leadingAnchor.constraint(equalTo: colorBar.trailingAnchor, constant: 5),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -8),
            header.heightAnchor.constraint(equalToConstant: 22),
            header.widthAnchor.constraint(equalTo: stack.widthAnchor),
            textLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            textHeightConstraint
        ])
        setHovering(false)
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    /// `canEdit` is false while the book itself is not open: there is no page to write on.
    func configure(_ item: PageItem, width: CGFloat, canEdit: Bool) {
        itemID = item.id
        let kind = item.kind.title
        icon.image = Theme.symbol(item.kind == .sticky ? "note" : "character.textbox", kind, size: 10.5)
        metaLabel.stringValue = [tr("第 \(item.pageIndex + 1) 页"), kind].joined(separator: " · ")
        let words = Self.words(item)
        let textWidth = width - Self.horizontalChrome
        textLabel.stringValue = words
        textLabel.toolTip = words
        textLabel.preferredMaxLayoutWidth = textWidth
        textHeightConstraint.constant = Self.textHeight(words, width: textWidth)
        colorBar.fill = Theme.stickyInk(item.color)
        editButton.isHidden = !canEdit
        for (button, label) in [(editButton, tr("编辑\(kind)")), (deleteButton, tr("删除\(kind)"))] {
            button.toolTip = label
            button.setAccessibilityLabel(label)
        }
        setHovering(isPointerInside)
    }

    // MARK: Hover

    private var isPointerInside: Bool {
        guard let window else { return false }
        return visibleRect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    /// The buttons stay in the view tree (keyboard and VoiceOver reach them); only opacity changes.
    private func setHovering(_ hovering: Bool) {
        for button in [jumpButton, editButton, deleteButton] { button.alphaValue = hovering ? 1 : 0 }
        card.stroke = hovering ? Theme.divider : Theme.cardBorder
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                       owner: self))
        setHovering(isPointerInside)
    }

    override func mouseEntered(with event: NSEvent) { setHovering(true) }
    override func mouseExited(with event: NSEvent) { setHovering(false) }

    @objc private func jumpClicked() { if let itemID { onJump?(itemID) } }
    @objc private func editClicked() { if let itemID { onEdit?(itemID) } }
    @objc private func deleteClicked() { if let itemID { onDelete?(itemID) } }
}
