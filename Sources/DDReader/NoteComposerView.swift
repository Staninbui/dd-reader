import AppKit

final class NoteTextView: NSTextView {
    var onSubmit: (() -> Void)?
    var onCancel: (() -> Void)?
    var onFocusChange: ((Bool) -> Void)?
    var placeholderText = tr("写下想法（可选，留空可仅摘录）… ⌘↩ 保存")

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onFocusChange?(true) }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { onFocusChange?(false) }
        return accepted
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command && (event.keyCode == 36 || event.keyCode == 76) {
            if hasMarkedText() {
                return false
            }
            onSubmit?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command && (event.keyCode == 36 || event.keyCode == 76) {
            if hasMarkedText() {
                super.keyDown(with: event)
                return
            }
            onSubmit?()
            return
        }
        if event.keyCode == 53 {
            if hasMarkedText() {
                super.keyDown(with: event)
            } else {
                onCancel?()
            }
            return
        }
        super.keyDown(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if string.isEmpty && !hasMarkedText() {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font ?? NSFont.systemFont(ofSize: 13),
                .foregroundColor: NSColor.placeholderTextColor
            ]
            let origin = textContainerOrigin
            let padding = textContainer?.lineFragmentPadding ?? 5
            let area = NSRect(x: origin.x + padding, y: origin.y,
                              width: max(0, bounds.width - 2 * (origin.x + padding)), height: bounds.height)
            (placeholderText as NSString).draw(with: area, options: [.usesLineFragmentOrigin], attributes: attrs)
        }
    }
}

final class NoteComposerView: NSStackView, NSTextViewDelegate {
    let provenanceLabel = NSTextField(labelWithString: "")
    let draftStatusLabel = NSTextField(labelWithString: tr("草稿 · 未保存为笔记"))
    let textView = NoteTextView()
    let scrollView = NSScrollView()
    let attachTranslationCheckbox = NSButton(checkboxWithTitle: tr("附加译文（Apple 设备端翻译）"), target: nil, action: nil)
    let saveButton = PillButton(title: tr("保存笔记 (⌘↩)"), target: nil, action: nil)
    let collapseButton = NSButton(title: tr("收起"), target: nil, action: nil)
    let discardButton = NSButton(title: tr("清空草稿"), target: nil, action: nil)

    private(set) var activeSnapshot: SelectionSnapshot?
    private(set) var availableTranslation: String?
    private var suppressChangeCallback = false
    private let editorUndoManager = UndoManager()

    var onDraftChange: ((SelectionSnapshot, String, Bool, String?) -> Void)?
    var onSave: ((SelectionSnapshot, String, String?, String?) -> Void)?
    var onCollapse: (() -> Void)?
    var onDiscardDraft: ((SelectionSnapshot) -> Void)?
    var onLayout: (() -> Void)?

    var extraHeight: CGFloat {
        guard !isHidden else { return 0 }
        return 82 + Self.editorHeight + (attachTranslationCheckbox.isHidden ? 0 : 24)
    }

    /// The editor's smallest height, about eight lines. In the pinned sidebar it grows into
    /// whatever height the panel has to spare.
    static let editorHeight: CGFloat = 140

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        orientation = .vertical
        alignment = .leading
        spacing = 6

        provenanceLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
        provenanceLabel.textColor = Theme.textSecondary
        provenanceLabel.lineBreakMode = .byTruncatingTail
        provenanceLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        draftStatusLabel.font = .systemFont(ofSize: 11, weight: .medium)
        draftStatusLabel.textColor = Theme.statusOrange
        draftStatusLabel.setAccessibilityLabel(tr("草稿状态"))

        let draftPill = SurfaceView(fill: Theme.statusOrange.withAlphaComponent(0.13), radius: 9)
        draftPill.embed(draftStatusLabel, insets: NSEdgeInsets(top: 2, left: 7, bottom: 2, right: 7))
        let header = NSStackView(views: [provenanceLabel, NSView(), draftPill])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 6

        textView.isRichText = false
        textView.isEditable = true
        textView.isSelectable = true
        textView.allowsUndo = true
        textView.font = .systemFont(ofSize: 13)
        textView.textColor = .labelColor
        textView.drawsBackground = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainerInset = NSSize(width: 4, height: 4)
        textView.delegate = self
        textView.setAccessibilityLabel(tr("笔记想法"))
        textView.onSubmit = { [weak self] in self?.submit() }
        textView.onCancel = { [weak self] in self?.collapse() }

        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.heightAnchor.constraint(greaterThanOrEqualToConstant: Self.editorHeight).isActive = true
        // Weaker than every other height in the panel, so spare height lands here.
        let grow = scrollView.heightAnchor.constraint(equalToConstant: Self.editorHeight)
        grow.priority = .init(90)
        grow.isActive = true
        let inputWell = SurfaceView(fill: Theme.inputSurface, stroke: Theme.cardBorder, radius: 8)
        inputWell.embed(scrollView, insets: NSEdgeInsets(top: 2, left: 2, bottom: 2, right: 2))
        textView.onFocusChange = { [weak inputWell] focused in
            inputWell?.stroke = focused ? .controlAccentColor : Theme.cardBorder
            inputWell?.strokeWidth = focused ? 1.5 : 0.5
        }

        attachTranslationCheckbox.controlSize = .small
        attachTranslationCheckbox.target = self
        attachTranslationCheckbox.action = #selector(translationOptionToggled)
        attachTranslationCheckbox.isHidden = true
        attachTranslationCheckbox.setAccessibilityLabel(tr("附加译文"))

        saveButton.controlSize = .small
        saveButton.prominent = true
        saveButton.restyle()
        saveButton.target = self
        saveButton.action = #selector(saveClicked)
        saveButton.setAccessibilityLabel(tr("保存笔记"))

        collapseButton.controlSize = .small
        collapseButton.bezelStyle = .rounded
        collapseButton.target = self
        collapseButton.action = #selector(collapseClicked)
        collapseButton.setAccessibilityLabel(tr("收起笔记编辑"))

        discardButton.controlSize = .small
        discardButton.isBordered = false
        discardButton.contentTintColor = Theme.textSecondary
        discardButton.target = self
        discardButton.action = #selector(discardClicked)
        discardButton.setAccessibilityLabel(tr("清空草稿"))

        let buttons = NSStackView(views: [discardButton, NSView(), collapseButton, saveButton])
        buttons.orientation = .horizontal
        buttons.alignment = .centerY
        buttons.spacing = 6

        for row in [header, inputWell, attachTranslationCheckbox, buttons] {
            addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        }
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    override func layout() {
        super.layout()
        // A click anywhere in the grown editor should place the caret, not land on bare clip view.
        let height = scrollView.contentSize.height
        if abs(textView.minSize.height - height) > 0.5 {
            textView.minSize = NSSize(width: 0, height: height)
            textView.sizeToFit()
        }
    }

    func open(snapshot: SelectionSnapshot, documentTitle: String, draft: NoteDraft?, availableTranslation: String?) {
        activeSnapshot = snapshot
        self.availableTranslation = availableTranslation
        suppressChangeCallback = true
        defer { suppressChangeCallback = false }

        var parts = [documentTitle]
        if let chapter = snapshot.chapterTitle, !chapter.isEmpty {
            parts.append(chapter)
        }
        let regions = snapshot.allPageRegions
        var pagePart: String
        if regions.count > 1, let first = regions.first, let last = regions.last {
            pagePart = tr("第 \(first.pageIndex + 1)–\(last.pageIndex + 1) 页")
            if let fp = first.printedPageLabel, !fp.isEmpty,
               let lp = last.printedPageLabel, !lp.isEmpty {
                pagePart += fp == lp ? tr(" (印刷页 \(fp))") : tr(" (印刷页 \(fp)–\(lp))")
            } else if let fp = first.printedPageLabel, !fp.isEmpty {
                pagePart += tr(" (印刷页 \(fp))")
            }
        } else {
            pagePart = tr("第 \(snapshot.pageIndex + 1) 页")
            if let printed = snapshot.printedPageLabel, !printed.isEmpty {
                pagePart += tr(" (印刷页 \(printed))")
            }
        }
        parts.append(pagePart)
        if snapshot.isRecognized { parts.append(tr("识别自扫描页")) }
        provenanceLabel.stringValue = parts.joined(separator: "  ·  ")

        textView.string = draft?.thought ?? ""
        editorUndoManager.removeAllActions()
        updateTranslationControl(availableTranslation: availableTranslation,
                                 checked: draft?.includeTranslation ?? false)
        updateDraftStatus()
        isHidden = false
        onLayout?()
    }

    func undoManager(for view: NSTextView) -> UndoManager? {
        editorUndoManager
    }

    func updateAvailableTranslation(_ text: String?) {
        availableTranslation = text
        let wasHidden = attachTranslationCheckbox.isHidden
        updateTranslationControl(availableTranslation: text, checked: attachTranslationCheckbox.state == .on)
        if wasHidden != attachTranslationCheckbox.isHidden {
            onLayout?()
        }
    }

    private func updateTranslationControl(availableTranslation: String?, checked: Bool) {
        let trimmed = availableTranslation?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let available = !trimmed.isEmpty
        attachTranslationCheckbox.isHidden = !available
        attachTranslationCheckbox.state = available && checked ? .on : .off
    }

    private func updateDraftStatus() {
        let hasText = !textView.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        draftStatusLabel.stringValue = hasText ? tr("草稿 · 未保存为笔记") : tr("草稿（可仅摘录）")
        discardButton.isHidden = !hasText && attachTranslationCheckbox.state != .on
    }

    func close() {
        isHidden = true
        activeSnapshot = nil
        onLayout?()
    }

    func setThought(_ text: String) {
        textView.string = text
        textView.needsDisplay = true
        notifyDraftChanged()
    }

    func submit() {
        guard !isHidden, let snapshot = activeSnapshot else { return }
        if textView.hasMarkedText() { return }
        let thought = textView.string
        let attach = !attachTranslationCheckbox.isHidden && attachTranslationCheckbox.state == .on
        let translation = attach ? availableTranslation : nil
        let source = attach && translation != nil ? ReadingNote.appleTranslation : nil
        activeSnapshot = nil
        suppressChangeCallback = true
        textView.string = ""
        editorUndoManager.removeAllActions()
        attachTranslationCheckbox.state = .off
        suppressChangeCallback = false
        isHidden = true
        onSave?(snapshot, thought, translation, source)
        onLayout?()
    }

    func collapse() {
        guard !isHidden else { return }
        isHidden = true
        onCollapse?()
        onLayout?()
    }

    private func notifyDraftChanged() {
        updateDraftStatus()
        guard !suppressChangeCallback, let snapshot = activeSnapshot else { return }
        let attach = !attachTranslationCheckbox.isHidden && attachTranslationCheckbox.state == .on
        onDraftChange?(snapshot, textView.string, attach, attach ? availableTranslation : nil)
    }

    func textDidChange(_ notification: Notification) {
        textView.needsDisplay = true
        notifyDraftChanged()
    }

    @objc private func translationOptionToggled() {
        notifyDraftChanged()
    }

    @objc private func saveClicked() {
        submit()
    }

    @objc private func collapseClicked() {
        collapse()
    }

    @objc private func discardClicked() {
        guard let snapshot = activeSnapshot else { return }
        suppressChangeCallback = true
        textView.string = ""
        editorUndoManager.removeAllActions()
        attachTranslationCheckbox.state = .off
        suppressChangeCallback = false
        updateDraftStatus()
        onDiscardDraft?(snapshot)
    }
}
