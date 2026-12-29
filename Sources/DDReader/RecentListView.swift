import AppKit

final class RecentListView: NSView {
    private static let rowHeight: CGFloat = 46
    private static let notedHeight: CGFloat = 40
    /// Older files are found in the library.
    private static let maxRows = 50
    private let history: ReadingHistory
    private let notes: NoteStore?
    private let maxVisible: Int?
    private let preferredWidth: CGFloat?
    private let stack = NSStackView()
    private let scroll = NSScrollView()
    private let list = NSStackView()
    private let header = NSStackView()
    private let titleLabel = NSTextField(labelWithString: tr("最近阅读"))
    let clearButton = NSButton(title: tr("清空记录"), target: nil, action: nil)
    private let caption = NSTextField(labelWithString: tr("只清空这个列表，书库里的文件和进度都还在"))
    private let emptyLabel = NSTextField(labelWithString: tr("暂无最近阅读记录"))
    let notedSectionHeader = NSTextField(labelWithString: tr("有笔记的文档"))
    let notedList = NSStackView()
    private lazy var scrollHeightConstraint = scroll.heightAnchor.constraint(equalToConstant: 0)
    var currentRecordID: (() -> UUID?)?
    var onSelect: ((ReadingRecord) -> Void)?
    var onOpenInOtherPane: ((ReadingRecord) -> Void)?
    var onRemove: ((ReadingRecord) -> Void)?
    var onClear: (() -> Void)?
    var onSelectNotedDocument: ((NotedDocumentSummary) -> Void)?
    private var rowRecords: [UUID: ReadingRecord] = [:]
    private var notedMap: [String: NotedDocumentSummary] = [:]

    private static let formatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.locale = AppLanguage.current.locale
        f.unitsStyle = .short
        return f
    }()

    init(history: ReadingHistory, notes: NoteStore? = nil, maxVisible: Int? = nil, preferredWidth: CGFloat? = nil) {
        self.history = history
        self.notes = notes
        self.maxVisible = maxVisible
        self.preferredWidth = preferredWidth
        super.init(frame: .zero)

        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        clearButton.controlSize = .small
        clearButton.bezelStyle = .recessed
        clearButton.isBordered = false
        clearButton.contentTintColor = Theme.textSecondary
        clearButton.toolTip = tr("仅清空最近阅读记录，不会删除本地 PDF 文件")
        clearButton.setAccessibilityLabel(tr("清空最近记录"))
        clearButton.target = self
        clearButton.action = #selector(clearClicked)

        caption.font = .systemFont(ofSize: 11)
        caption.textColor = Theme.textSecondary
        emptyLabel.font = .systemFont(ofSize: 12)
        emptyLabel.textColor = Theme.textSecondary
        emptyLabel.alignment = .center

        header.orientation = .horizontal
        header.alignment = .centerY
        header.addArrangedSubview(titleLabel)
        header.addArrangedSubview(NSView())
        header.addArrangedSubview(clearButton)

        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 4
        list.translatesAutoresizingMaskIntoConstraints = false

        let docContainer = FlippedContainer()
        docContainer.translatesAutoresizingMaskIntoConstraints = false
        docContainer.addSubview(list)
        NSLayoutConstraint.activate([
            list.topAnchor.constraint(equalTo: docContainer.topAnchor),
            list.leadingAnchor.constraint(equalTo: docContainer.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: docContainer.trailingAnchor),
            list.bottomAnchor.constraint(equalTo: docContainer.bottomAnchor)
        ])

        scroll.documentView = docContainer
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        NSLayoutConstraint.activate([
            docContainer.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor)
        ])

        notedSectionHeader.font = .systemFont(ofSize: 12, weight: .semibold)
        notedSectionHeader.textColor = Theme.textSecondary
        notedList.orientation = .vertical
        notedList.alignment = .leading
        notedList.spacing = 4

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        for view in [header, caption, scroll, emptyLabel, notedSectionHeader, notedList] {
            stack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
            scrollHeightConstraint
        ])
        if let preferredWidth {
            widthAnchor.constraint(equalToConstant: preferredWidth).isActive = true
        } else {
            let minWidth = widthAnchor.constraint(greaterThanOrEqualToConstant: 340)
            minWidth.priority = .defaultHigh
            minWidth.isActive = true
        }
        reload()
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    var preferredHeight: CGFloat {
        let shown = min(history.records.count, maxVisible ?? 7)
        let base: CGFloat = shown == 0 ? 86 : CGFloat(64 + CGFloat(shown) * Self.rowHeight + CGFloat(max(0, shown - 1)) * 4)
        let notedCount = min(notes?.notedDocuments().count ?? 0, maxVisible ?? 5)
        if notedCount == 0 { return base }
        let notedExtra = CGFloat(28 + CGFloat(notedCount) * Self.notedHeight + CGFloat(max(0, notedCount - 1)) * 4)
        return min(520, base + notedExtra)
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: preferredWidth ?? NSView.noIntrinsicMetric, height: preferredHeight)
    }

    func reload() {
        for sub in list.arrangedSubviews {
            list.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }
        for sub in notedList.arrangedSubviews {
            notedList.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }
        rowRecords.removeAll()
        notedMap.removeAll()
        let items = Array(history.records.prefix(maxVisible ?? Self.maxRows))
        let hasItems = !items.isEmpty
        clearButton.isHidden = !hasItems
        caption.isHidden = !hasItems
        scroll.isHidden = !hasItems
        emptyLabel.isHidden = hasItems

        let shown = min(items.count, maxVisible ?? 7)
        scrollHeightConstraint.constant = shown == 0 ? 0 : CGFloat(shown) * Self.rowHeight + CGFloat(max(0, shown - 1)) * 4

        let activeID = currentRecordID?()
        let now = Date()
        for record in items {
            rowRecords[record.id] = record
            let row = makeRow(for: record, isCurrent: record.id == activeID, now: now)
            list.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
        }

        let notedDocs = notes.map { Array($0.notedDocuments().prefix(maxVisible ?? 5)) } ?? []
        let hasNoted = !notedDocs.isEmpty
        notedSectionHeader.isHidden = !hasNoted
        notedList.isHidden = !hasNoted
        for summary in notedDocs {
            notedMap[summary.fingerprint] = summary
            let row = makeNotedRow(for: summary)
            notedList.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: notedList.widthAnchor).isActive = true
        }
        invalidateIntrinsicContentSize()
    }

    private func makeNotedRow(for summary: NotedDocumentSummary) -> NSView {
        let box = HoverRowView()
        box.toolTip = summary.lastPath

        let openButton = NSButton(title: "", target: self, action: #selector(openNotedRow(_:)))
        openButton.isBordered = false
        openButton.identifier = NSUserInterfaceItemIdentifier(summary.fingerprint)
        openButton.setAccessibilityLabel(tr("查看有笔记的文档 \(summary.displayName)"))
        openButton.translatesAutoresizingMaskIntoConstraints = false

        let icon = rowIcon("note.text", tint: summary.fileAvailable ? Theme.accentAmber : Theme.statusOrange)
        let nameLabel = label(summary.displayName, font: .systemFont(ofSize: 12, weight: .medium),
                              breakMode: .byTruncatingMiddle)
        let subLabel = label(summary.fileAvailable ? tr("文件可用") : tr("文件不可访问 · 可读笔记"),
                             font: .systemFont(ofSize: 10.5),
                             color: summary.fileAvailable ? Theme.textSecondary : Theme.statusOrange)

        let countLabel = NSTextField(labelWithString: tr("\(summary.noteCount) 条笔记"))
        countLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
        countLabel.textColor = .labelColor
        let pill = SurfaceView(fill: Theme.insetSurface, radius: 9)
        pill.embed(countLabel, insets: NSEdgeInsets(top: 2, left: 7, bottom: 2, right: 7))
        pill.translatesAutoresizingMaskIntoConstraints = false

        let labels = NSStackView(views: [nameLabel, subLabel])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 1
        labels.translatesAutoresizingMaskIntoConstraints = false

        for view in [icon, labels, pill, openButton] { box.addSubview(view) }
        NSLayoutConstraint.activate([
            box.heightAnchor.constraint(equalToConstant: Self.notedHeight),
            icon.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 8),
            icon.centerYAnchor.constraint(equalTo: box.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 20),
            labels.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            labels.trailingAnchor.constraint(lessThanOrEqualTo: pill.leadingAnchor, constant: -8),
            labels.centerYAnchor.constraint(equalTo: box.centerYAnchor),
            pill.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -8),
            pill.centerYAnchor.constraint(equalTo: box.centerYAnchor),
            openButton.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            openButton.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            openButton.topAnchor.constraint(equalTo: box.topAnchor),
            openButton.bottomAnchor.constraint(equalTo: box.bottomAnchor)
        ])
        return box
    }

    private func rowIcon(_ symbol: String, tint: NSColor) -> NSImageView {
        let icon = NSImageView(image: Theme.symbol(symbol, tr("文档"), size: 14))
        icon.contentTintColor = tint
        icon.setAccessibilityElement(false)
        icon.translatesAutoresizingMaskIntoConstraints = false
        return icon
    }

    private func label(_ text: String, font: NSFont, color: NSColor = .labelColor,
                       breakMode: NSLineBreakMode = .byTruncatingTail) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = font
        field.textColor = color
        field.lineBreakMode = breakMode
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    @objc private func openNotedRow(_ sender: NSButton) {
        guard let fp = sender.identifier?.rawValue, let summary = notedMap[fp] else { return }
        onSelectNotedDocument?(summary)
    }

    private func makeRow(for record: ReadingRecord, isCurrent: Bool, now: Date) -> NSView {
        let box = HoverRowView()
        box.toolTip = record.lastPath

        let name = history.displayLabel(for: record)
        let zoomPct = Int((record.location.scale * 100).rounded())
        let rel = abs(now.timeIntervalSince(record.lastOpenedAt)) < 60
            ? tr("刚刚")
            : Self.formatter.localizedString(for: record.lastOpenedAt, relativeTo: now)
        let currentTag = isCurrent ? tr("  ·  当前") : ""
        let subtitleText = tr("第 \(record.location.pageIndex + 1) / \(record.pageCount) 页  ·  缩放 \(zoomPct)%  ·  \(rel)\(currentTag)")

        let openButton = NSButton(title: "", target: self, action: #selector(openRow(_:)))
        openButton.isBordered = false
        openButton.identifier = NSUserInterfaceItemIdentifier(record.id.uuidString)
        openButton.setAccessibilityLabel(tr("打开 \(name)"))
        openButton.translatesAutoresizingMaskIntoConstraints = false
        if onOpenInOtherPane != nil {
            let menu = NSMenu()
            menu.addItem(LibraryMenuItem(tr("在另一边打开")) { [weak self] in self?.onOpenInOtherPane?(record) })
            box.menu = menu
            openButton.menu = menu
        }

        let icon = rowIcon("doc.richtext", tint: isCurrent ? .controlAccentColor : Theme.textSecondary)
        let nameLabel = label(name, font: .systemFont(ofSize: 12.5, weight: .medium), breakMode: .byTruncatingMiddle)
        let subLabel = label(subtitleText, font: .monospacedDigitSystemFont(ofSize: 11, weight: .regular),
                             color: Theme.textSecondary)
        let progress = ProgressLine(fraction: record.pageCount > 0
            ? CGFloat(record.location.pageIndex + 1) / CGFloat(record.pageCount) : 0)

        let labels = NSStackView(views: [nameLabel, subLabel, progress])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 2
        labels.translatesAutoresizingMaskIntoConstraints = false
        progress.widthAnchor.constraint(equalTo: labels.widthAnchor).isActive = true

        let removeButton = NSButton()
        removeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: tr("移除记录"))
        removeButton.isBordered = false
        removeButton.contentTintColor = Theme.textSecondary
        removeButton.toolTip = tr("仅移除记录，不删除原 PDF 文件")
        removeButton.setAccessibilityLabel(tr("移除记录 \(name)"))
        removeButton.identifier = NSUserInterfaceItemIdentifier(record.id.uuidString)
        removeButton.target = self
        removeButton.action = #selector(removeRow(_:))
        removeButton.translatesAutoresizingMaskIntoConstraints = false
        // Kept in the view tree and clickable for keyboard / accessibility; only its opacity follows hover.
        removeButton.alphaValue = 0
        box.hoverControls = [removeButton]

        box.addSubview(icon)
        box.addSubview(labels)
        box.addSubview(openButton)
        box.addSubview(removeButton)
        NSLayoutConstraint.activate([
            box.heightAnchor.constraint(equalToConstant: Self.rowHeight),
            icon.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 8),
            icon.centerYAnchor.constraint(equalTo: box.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 20),
            labels.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            labels.trailingAnchor.constraint(equalTo: removeButton.leadingAnchor, constant: -6),
            labels.centerYAnchor.constraint(equalTo: box.centerYAnchor),
            openButton.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            openButton.trailingAnchor.constraint(equalTo: removeButton.leadingAnchor),
            openButton.topAnchor.constraint(equalTo: box.topAnchor),
            openButton.bottomAnchor.constraint(equalTo: box.bottomAnchor),
            removeButton.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -6),
            removeButton.centerYAnchor.constraint(equalTo: box.centerYAnchor),
            removeButton.widthAnchor.constraint(equalToConstant: 20),
            removeButton.heightAnchor.constraint(equalToConstant: 20)
        ])
        return box
    }

    @objc private func openRow(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue, let id = UUID(uuidString: raw),
              let record = rowRecords[id] else { return }
        onSelect?(record)
    }

    @objc private func removeRow(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue, let id = UUID(uuidString: raw),
              let record = rowRecords[id] else { return }
        onRemove?(record)
    }

    @objc private func clearClicked() {
        onClear?()
    }
}

/// Rounded list row that washes on hover and reveals its secondary controls.
private final class HoverRowView: NSView {
    var hoverControls: [NSView] = []
    private var hovering = false

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 7
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = (hovering ? Theme.hoverSurface : Theme.insetSurface).cgColor
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                       owner: self))
    }

    override func mouseEntered(with event: NSEvent) { setHovering(true) }
    override func mouseExited(with event: NSEvent) { setHovering(false) }

    private func setHovering(_ value: Bool) {
        hovering = value
        needsDisplay = true
        hoverControls.forEach { $0.alphaValue = value ? 1 : 0 }
    }
}

private final class ProgressLine: NSView {
    private let fraction: CGFloat

    init(fraction: CGFloat) {
        self.fraction = min(1, max(0, fraction))
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.progressIndicator)
        setAccessibilityLabel(tr("阅读进度"))
        setAccessibilityValue("\(Int((self.fraction * 100).rounded()))%")
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 3) }

    override func draw(_ dirtyRect: NSRect) {
        Theme.divider.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 1.5, yRadius: 1.5).fill()
        guard fraction > 0 else { return }
        Theme.accentAmber.setFill()
        let filled = NSRect(x: 0, y: 0, width: max(3, bounds.width * fraction), height: bounds.height)
        NSBezierPath(roundedRect: filled, xRadius: 1.5, yRadius: 1.5).fill()
    }
}

private final class FlippedContainer: NSView {
    override var isFlipped: Bool { true }
}
