import PDFKit

private final class SearchField: NSTextField {
    var onFocus: (() -> Void)?

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onFocus?() }
        return accepted
    }

    override func mouseDown(with event: NSEvent) {
        onFocus?()
        super.mouseDown(with: event)
    }
}

final class SearchBar: FloatingSurface, NSTextFieldDelegate {
    private let searchField = SearchField()
    var field: NSTextField { searchField }
    let status = NSTextField(labelWithString: "")
    let previousButton = NSButton()
    let nextButton = NSButton()
    let closeButton = NSButton()
    private let icon = NSImageView()
    private let row = NSStackView()
    private let statusPill = SurfaceView(fill: Theme.insetSurface, radius: 9)
    private weak var reader: Reader?
    var onLayout: (() -> Void)?
    var onFocus: (() -> Void)?

    var isOpen: Bool { !isHidden }

    init(reader: Reader) {
        self.reader = reader
        super.init(material: .hudWindow, radius: 14)
        isHidden = true

        icon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: tr("查找"))
        icon.contentTintColor = Theme.textSecondary
        icon.setContentHuggingPriority(.required, for: .horizontal)

        field.usesSingleLineMode = true
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 13)
        field.placeholderString = tr("查找文内内容")
        field.setAccessibilityLabel(tr("搜索关键词"))
        field.delegate = self
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        searchField.onFocus = { [weak self] in self?.handleFocus() }

        status.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        status.textColor = Theme.textSecondary
        status.alignment = .right
        status.lineBreakMode = .byClipping
        status.setContentHuggingPriority(.required, for: .horizontal)
        status.setContentCompressionResistancePriority(.required, for: .horizontal)

        func configure(_ button: NSButton, _ symbol: String, _ label: String, _ tip: String, _ action: Selector) {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            button.toolTip = tip
            button.setAccessibilityLabel(label)
            button.isBordered = false
            button.bezelStyle = .regularSquare
            button.imagePosition = .imageOnly
            button.target = self
            button.action = action
            button.widthAnchor.constraint(equalToConstant: 22).isActive = true
            button.heightAnchor.constraint(equalToConstant: 22).isActive = true
        }
        configure(previousButton, "chevron.up", tr("上一处"), tr("上一处 (⇧↩ / ⇧⌥⌘G)"), #selector(goPrevious))
        configure(nextButton, "chevron.down", tr("下一处"), tr("下一处 (↩ / ⌥⌘G)"), #selector(goNext))
        configure(closeButton, "xmark", tr("关闭搜索"), tr("关闭搜索并恢复原位 (Esc)"), #selector(dismiss))

        statusPill.embed(status, insets: NSEdgeInsets(top: 2, left: 7, bottom: 2, right: 7))
        statusPill.setContentHuggingPriority(.required, for: .horizontal)

        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 4
        row.translatesAutoresizingMaskIntoConstraints = false
        for item in [icon, field, statusPill, previousButton, nextButton, closeButton] {
            row.addArrangedSubview(item)
        }
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4)
        ])

        reader.search.onChange = { [weak self] in self?.sync() }
        sync()
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    func isEditing(_ responder: NSResponder? = nil) -> Bool {
        guard let editor = field.currentEditor() else { return false }
        if let responder { return responder === editor }
        return true
    }

    private func handleFocus() {
        guard let search = reader?.search, search.isActive,
              !search.matches.isEmpty, search.currentIndex != nil else { return }
        onFocus?()
    }

    override func mouseDown(with event: NSEvent) {
        focus()
    }

    func focus() {
        guard let reader, reader.view.document != nil else { return }
        let wasHidden = isHidden
        isHidden = false
        reader.search.open()
        if wasHidden {
            field.stringValue = reader.search.query
            onLayout?()
            fadeIn()
        }
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
        sync()
        handleFocus()
    }

    func close() {
        guard !isHidden || reader?.search.isActive == true else { return }
        isHidden = true
        field.stringValue = ""
        reader?.search.close(restore: true)
        window?.makeFirstResponder(reader?.view)
        onLayout?()
    }

    func sync() {
        guard let search = reader?.search else { return }
        if !search.isActive && !isHidden {
            isHidden = true
            field.stringValue = ""
            onLayout?()
        } else if search.isActive && field.stringValue != search.query {
            if let editor = field.currentEditor() as? NSTextView, editor.hasMarkedText() {
                // Keep active IME composition intact.
            } else {
                field.stringValue = search.query
            }
        }
        status.stringValue = search.statusText
        statusPill.isHidden = search.statusText.isEmpty
        status.textColor = (search.state == .noMatches || search.state == .noTextLayer)
            ? Theme.statusOrange
            : Theme.textSecondary
        status.toolTip = search.unreadScans > 0
            ? tr("\(search.unreadScans) 页扫描页还没认出文字，没有搜到那里。横排的页翻到那里，等认出来就能搜")
            : search.state == .noTextLayer ? tr("此文档无文字层，无法搜索") : nil
        let hadMatches = nextButton.isEnabled
        let hasMatches = !search.matches.isEmpty
        previousButton.isEnabled = hasMatches
        nextButton.isEnabled = hasMatches
        if hadMatches != hasMatches {
            onLayout?()
        }
    }

    func controlTextDidChange(_ notification: Notification) {
        reader?.search.search(field.stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if textView.hasMarkedText() { return false }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                reader?.search.previous()
            } else {
                reader?.search.next()
            }
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            close()
            return true
        }
        return false
    }

    @objc private func goPrevious() {
        reader?.search.previous()
    }

    @objc private func goNext() {
        reader?.search.next()
    }

    @objc private func dismiss() {
        close()
    }
}
