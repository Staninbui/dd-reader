import PDFKit

final class PreviewBar: NSStackView, NSTextFieldDelegate {
    private let dictionary: DictionarySession
    private let original = NSTextField(labelWithString: "")
    private let query = NSTextField()
    private let location = NSTextField(labelWithString: "")
    private let preview = NSButton(title: tr("预览选区"), target: nil, action: nil)
    private let expand = NSButton(title: tr("整句"), target: nil, action: nil)
    let highlightButton = PillButton(title: tr("高亮"), target: nil, action: nil)
    let noteButton = PillButton(title: tr("记一笔", "按钮"), target: nil, action: nil)
    let askButton = PillButton(title: tr("问精灵", "按钮"), target: nil, action: nil)
    let assistantButton = PillButton(title: tr("问DD助手", "按钮"), target: nil, action: nil)
    /// Opens DD助手 with the selection. Set by the app.
    var onAskAssistant: (() -> Void)?
    /// Opens the companion's box about the selected text. Set by the app.
    var onAskCompanion: (() -> Void)?
    private let queryRow = NSStackView()
    let noteActionRow = NSStackView()
    private let rangeRow = NSStackView()
    private let pin = IconButton(symbol: "sidebar.right", label: tr("固定到右侧栏"))
    private let close = IconButton(symbol: "xmark", label: tr("关闭查询"))
    private let hint = NSTextField(wrappingLabelWithString: "")
    private let translationRow: TranslationBar
    private let dictionaryRow: DictionaryBar
    private let aiRow: AIExplainBar
    let noteComposer = NoteComposerView()
    /// True when a row should take the panel's spare height: the note being written, or an
    /// expanded dictionary entry in the pinned sidebar. Otherwise the rows keep their own heights.
    var stretches: Bool { !noteComposer.isHidden || dictionaryRow.fills }
    var dictionaryFolded: Bool { dictionaryRow.isFolded }
    var preparingTranslation: Bool { translationRow.model.state == .preparing }
    var editingQuery: Bool { query.currentEditor() != nil }
    var editingNote: Bool { !noteComposer.isHidden && window?.firstResponder === noteComposer.textView }
    var onLayout: (() -> Void)?
    var onUserPreview: (() -> Void)?
    private(set) var pinned = false
    private(set) var hasContent = false
    var preferredHeight: CGFloat {
        if reader?.previewResult == nil { return 94 + noteComposer.extraHeight }
        return 204
            + (noteActionRow.isHidden ? 0 : 28)
            + translationRow.extraHeight
            + aiRow.extraHeight
            + dictionaryRow.extraHeight
            + (edges.isHidden ? 0 : 28)
            + (hint.isHidden ? 0 : 34)
            + noteComposer.extraHeight
    }
    private let edges = NSSegmentedControl(labels: [tr("起点 ←"), tr("起点 →"), tr("终点 ←"), tr("终点 →")],
                                          trackingMode: .momentary, target: nil, action: nil)
    private weak var reader: Reader?
    private var locationPill: NSView?
    /// The book, page and sentence of what is on show, for the vocabulary kept for Anki.
    private var lookupContext: WordContext?

    private func syncLocationPill() { locationPill?.isHidden = location.stringValue.isEmpty }

    init(reader: Reader, dictionary: DictionarySession = DictionarySession(),
         translation: TranslationModel? = nil, ai: AIExplainModel? = nil) {
        translationRow = TranslationBar(model: translation)
        aiRow = AIExplainBar(model: ai)
        dictionaryRow = DictionaryBar(reader: reader, session: dictionary)
        self.dictionary = dictionary
        self.reader = reader
        super.init(frame: .zero)
        // Short selections take the book's language: a lone kanji word in a Japanese book
        // is Japanese, and a short Latin word in a German book is German. A line of Chinese
        // inside a Japanese book still counts as Chinese.
        translationRow.languageHint = { [weak reader] in reader?.selectionLanguageHint }
        dictionary.languageHint = { [weak reader] in reader?.selectionLanguageHint }
        orientation = .vertical
        alignment = .leading
        spacing = 5
        query.usesSingleLineMode = true
        query.font = .systemFont(ofSize: 14, weight: .medium)
        original.font = .systemFont(ofSize: 12)
        original.textColor = Theme.textSecondary
        hint.font = .systemFont(ofSize: 12)
        hint.textColor = Theme.textSecondary
        for button in [pin, close] { button.target = self }
        close.action = #selector(closePanel)
        pin.action = #selector(togglePin)
        updatePin()
        preview.target = self
        preview.action = #selector(showSelection)
        original.lineBreakMode = .byTruncatingTail
        original.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        location.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        location.textColor = Theme.textSecondary
        query.setAccessibilityLabel(tr("查询文本"))
        query.placeholderString = tr("修正后按回车查词")
        query.delegate = self
        query.target = self
        query.action = #selector(finishEditing)
        query.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        expand.target = self
        expand.action = #selector(toggleSentence)
        expand.toolTip = tr("扩展到同栏整句，或恢复最初的选区")
        highlightButton.target = self
        highlightButton.action = #selector(highlightClicked)
        highlightButton.toolTip = tr("按上次的样式标记选区 ⇧⌘H，右键可换颜色、下划线或删除线")
        highlightButton.menu = Self.markKindMenu()
        highlightButton.setAccessibilityLabel(tr("高亮"))
        noteButton.target = self
        noteButton.action = #selector(noteClicked)
        noteButton.toolTip = tr("摘录或写下想法 ⇧⌘N")
        noteButton.setAccessibilityLabel(tr("记一笔"))
        askButton.target = self
        askButton.action = #selector(askClicked)
        askButton.toolTip = tr("把选中的文字带去问读书精灵")
        askButton.setAccessibilityLabel(tr("问精灵"))
        assistantButton.target = self
        assistantButton.action = #selector(askAssistantClicked)
        assistantButton.toolTip = tr("带着选中的文字打开DD助手")
        assistantButton.setAccessibilityLabel(tr("问DD助手"))
        edges.target = self
        edges.action = #selector(moveBoundary)
        edges.setAccessibilityLabel(tr("逐词调整范围"))
        edges.isHidden = true
        let locationPill = SurfaceView(fill: Theme.insetSurface, radius: 8)
        locationPill.embed(location, insets: NSEdgeInsets(top: 1, left: 6, bottom: 1, right: 6))
        self.locationPill = locationPill
        let sourceRow = NSStackView(views: [original, NSView(), locationPill, pin, close])
        sourceRow.spacing = 5
        for item in [query, expand] { queryRow.addArrangedSubview(item) }
        for item in [highlightButton, noteButton, askButton, assistantButton, NSView()] { noteActionRow.addArrangedSubview(item) }
        noteActionRow.spacing = 6
        noteActionRow.isHidden = true
        // In a very narrow sidebar the last button gives way instead of being cut in half.
        noteActionRow.setVisibilityPriority(.detachOnlyIfNecessary, for: assistantButton)
        noteActionRow.setClippingResistancePriority(.defaultLow, for: .horizontal)
        for item in [edges, preview] { rangeRow.addArrangedSubview(item) }
        rangeRow.spacing = 4
        for item in [edges, preview, expand, highlightButton, noteButton, askButton, assistantButton] { item.controlSize = .small }
        highlightButton.tint = Theme.statusOrange
        highlightButton.restyle(symbol: "highlighter")
        noteButton.tint = Theme.statusBlue
        noteButton.restyle(symbol: "square.and.pencil")
        askButton.tint = Theme.statusGreen
        askButton.restyle(symbol: "bubble.left.and.text.bubble.right")
        assistantButton.tint = Theme.statusBlue
        assistantButton.restyle(symbol: "text.bubble")
        assistantButton.imagePosition = .noImage
        // The note editor opens right under 记一笔, above the reference rows, and takes the
        // spare height while it is open; the dictionary, translation and AI rows stay below.
        for row in [sourceRow, hint, queryRow, noteActionRow, noteComposer, rangeRow, dictionaryRow, translationRow, aiRow] {
            addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        }
        translationRow.onLayout = { [weak self] in self?.relayout() }
        aiRow.onLayout = { [weak self] in self?.relayout() }
        dictionaryRow.onLayout = { [weak self] in self?.relayout() }
        translationRow.onTranslationChange = { [weak self] text in
            self?.noteComposer.updateAvailableTranslation(text)
        }
        noteComposer.onLayout = { [weak self] in self?.relayout() }
        noteComposer.onDraftChange = { [weak self] snapshot, thought, includeTranslation, translation in
            self?.reader?.updateDraft(for: snapshot, thought: thought,
                                      includeTranslation: includeTranslation, translation: translation)
            self?.refreshNoteButtonTitle(for: snapshot)
        }
        noteComposer.onSave = { [weak self] snapshot, thought, translation, source in
            guard let self, let reader = self.reader else { return }
            if reader.saveNote(from: snapshot, thought: thought,
                               translation: translation, translationSource: source) != nil {
                reader.view.showNotice(tr("已保存笔记"), success: true)
            }
            self.refreshNoteButtonTitle(for: snapshot)
            self.window?.makeFirstResponder(reader.view)
        }
        noteComposer.onCollapse = { [weak self] in
            guard let self else { return }
            self.reader?.notes?.flushDrafts()
            self.window?.makeFirstResponder(self.reader?.view)
        }
        noteComposer.onDiscardDraft = { [weak self] snapshot in
            self?.reader?.discardDraft(for: snapshot)
            self?.refreshNoteButtonTitle(for: snapshot)
        }
        reader.onPreview = { [weak self] result, message in self?.show(result, message) }
        show(nil, "")
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    override func layout() {
        shortenActions()
        super.layout()
    }

    /// Where the row is too narrow for its words, buttons go down to their pictures one after another,
    /// the two 问 buttons first. The real widths are measured, so a longer word in any language counts.
    private func shortenActions() {
        let buttons = [highlightButton, noteButton, askButton, assistantButton].filter { !$0.isHidden }
        guard bounds.width > 0, !buttons.isEmpty else { return }
        let state = ActionRowState(width: bounds.width, titles: buttons.map(\.title))
        guard state != fittedActions else { return }
        fittedActions = state
        let order = [askButton, assistantButton, highlightButton, noteButton].filter { !$0.isHidden }
        for count in 0...order.count {
            for (index, button) in order.enumerated() {
                button.imagePosition = index < count ? .imageOnly : button === assistantButton ? .noImage : .imageLeading
                button.invalidateIntrinsicContentSize()
            }
            // The row ends with an empty view, so there is a gap after every button.
            let wanted: CGFloat = buttons.reduce(0) { $0 + ceil($1.intrinsicContentSize.width) + noteActionRow.spacing }
            if wanted <= bounds.width { break }
        }
    }

    private struct ActionRowState: Equatable {
        var width: CGFloat
        var titles: [String]
    }

    private var fittedActions: ActionRowState?

    /// The dictionary may fill the sidebar only while no note is being written.
    private func relayout() {
        needsLayout = true
        dictionaryRow.fillsSpace = pinned && noteComposer.isHidden
        onLayout?()
    }

    private func updatePin() {
        let label = pinned ? tr("切换为浮窗") : tr("固定到右侧栏")
        // No title: giving a button one puts its words over the picture.
        pin.toolTip = label
        pin.setAccessibilityLabel(label)
        pin.image = Theme.symbol(pinned ? "rectangle.on.rectangle" : "sidebar.right", label)
    }

    /// Right-click menu of the 高亮 button; items go up the responder chain to ReadingWindow.
    static func markKindMenu() -> NSMenu {
        let menu = NSMenu(title: tr("标记选区为"))
        for kind in MarkKind.menuChoices {
            let item = menu.addItem(withTitle: kind.title, action: #selector(ReadingWindow.markSelectionAs(_:)), keyEquivalent: "")
            item.representedObject = kind.token
            item.image = MarkSwatch.image(for: kind)
        }
        return menu
    }

    @objc private func highlightClicked() {
        window?.makeFirstResponder(reader?.view)
        if let window = window as? ReadingWindow {
            window.highlightSelection()
        } else if let reader {
            _ = reader.highlightCurrentSelection(undoManager: window?.undoManager)
        }
    }

    @objc private func noteClicked() {
        openNoteComposer()
    }

    @objc private func askAssistantClicked() {
        onAskAssistant?()
    }

    /// 接着问 under an AI explanation.
    var onContinueInAssistant: ((ExplainRequest, String) -> Void)? {
        didSet { aiRow.onContinue = onContinueInAssistant }
    }

    @objc private func askClicked() {
        onAskCompanion?()
    }

    func openNoteComposer() {
        guard let reader, reader.notes != nil,
              let snapshot = reader.currentSelectionSnapshot() else { return }
        onUserPreview?()
        hasContent = true
        isHidden = false
        let existingDraft = reader.draft(for: snapshot)
        noteComposer.open(
            snapshot: snapshot,
            documentTitle: reader.currentDisplayName,
            draft: existingDraft,
            availableTranslation: translationRow.currentTranslatedText
        )
        refreshNoteButtonTitle(for: snapshot)
        relayout()
        window?.makeFirstResponder(noteComposer.textView)
    }

    private func refreshNoteButtonTitle(for snapshot: SelectionSnapshot?) {
        guard let snapshot, let reader, reader.draft(for: snapshot) != nil else {
            nameNoteButton(tr("记一笔", "按钮"))
            return
        }
        nameNoteButton(tr("继续草稿", "按钮"))
    }

    /// Only a new name is set: setting one again would put the words back over a lone picture.
    private func nameNoteButton(_ title: String) {
        guard noteButton.title != title else { return }
        noteButton.title = title
        needsLayout = true
    }

    @objc func togglePin() {
        if !editingNote {
            window?.makeFirstResponder(reader?.view)
        }
        pinned.toggle()
        updatePin()
        isHidden = !pinned && !hasContent
        relayout()
    }

    @objc private func closePanel() {
        if !noteComposer.isHidden {
            reader?.notes?.flushDrafts()
            noteComposer.close()
        }
        if pinned { togglePin() }
        if let window = window as? ReadingWindow { window.returnToText() }
        else { reader?.clearQuery() }
    }

    @objc private func toggleSentence() {
        window?.makeFirstResponder(reader?.view)
        if reader?.sentence == nil { reader?.expandSentence() }
        else { reader?.restoreSelection() }
    }

    @objc private func moveBoundary() {
        let index = edges.selectedSegment
        guard index >= 0 else { return }
        window?.makeFirstResponder(reader?.view)
        reader?.adjustSentence(startEdge: index < 2, by: index.isMultiple(of: 2) ? -1 : 1)
    }

    @objc private func showSelection() {
        window?.makeFirstResponder(reader?.view)
        if reader?.sentence != nil { reader?.confirmSentence() }
        else { reader?.previewSelection() }
    }

    func controlTextDidChange(_ notification: Notification) {
        dictionary.clear()
        translationRow.show(nil)
        aiRow.show(nil)
        relayout()
    }

    @objc private func finishEditing() {
        if reader?.previewResult != nil && reader?.needsConfirmation != true {
            dictionary.search(query.stringValue, context: lookupContext)
            translationRow.show(query.stringValue, automatic: reader?.sentence != nil)
            aiRow.show(aiRequest(query.stringValue))
            relayout()
        }
        window?.makeFirstResponder(reader?.view)
    }

    /// The book, page and sentence for a looked-up word, or nil when it is no word or short
    /// phrase or no book is open. The sentence comes from the same column-aware finder as
    /// 整句, or from the page text around the word when that cannot place it.
    private func wordContext(for result: WordPreview) -> WordContext? {
        guard let reader, let fingerprint = reader.currentFingerprint, let document = reader.view.document,
              VocabularyKey.normalize(result.query) != nil,
              let first = result.lines.first, let page = document.page(at: first.pageIndex) else { return nil }
        var sentence = ""
        if let selection = reader.view.currentSelection,
           let scope = SentenceScope(selection, wasQuery: false, document: document),
           let whole = scope.selection(), let text = WordPreview(whole, document: document)?.query {
            sentence = VocabularyContext.clean(text, focus: result.query)
        }
        if sentence.isEmpty || sentence.count < result.query.count {
            sentence = VocabularyContext.sentence(in: page.string ?? "", around: first.range)
        }
        let name = reader.notes?.documents[fingerprint]?.displayName
            ?? reader.currentURL?.lastPathComponent ?? tr("未命名文档")
        return WordContext(documentFingerprint: fingerprint,
                           bookTitle: NotionNoteSendPayload.strippedBookName(from: name),
                           pageIndex: first.pageIndex, pageLabel: page.label, sentence: sentence,
                           surface: result.query, lookedUpAt: Date())
    }

    /// The selection plus a little of the same page around it, from the current preview's lines.
    private func aiRequest(_ selection: String) -> ExplainRequest? {
        guard let reader, let lines = reader.previewResult?.lines,
              let first = lines.first, let last = lines.last,
              let document = reader.view.document else { return nil }
        return ExplainRequest.make(selection: selection,
                                   beforeIn: document.page(at: first.pageIndex)?.string,
                                   at: first.range.location,
                                   afterIn: document.page(at: last.pageIndex)?.string,
                                   at: NSMaxRange(last.range))
    }

    private func show(_ result: WordPreview?, _ message: String) {
        if reader?.navigatingSearch != true && (result != nil || !message.isEmpty) {
            onUserPreview?()
        }
        let scope = reader?.sentence
        let pending = reader?.needsConfirmation == true
        hasContent = result != nil || !message.isEmpty
        isHidden = !hasContent && !pinned
        defer {
            syncLocationPill()
            relayout()
        }
        hint.isHidden = result != nil && message.isEmpty && result?.needsReview != true
        hint.stringValue = message + (result?.needsReview == true ? tr(" 请核对断词") : "")
        queryRow.isHidden = result == nil
        // 问精灵 needs no notes store, so the row shows whenever something is selected.
        noteActionRow.isHidden = result == nil || (reader?.notes == nil && onAskCompanion == nil && onAskAssistant == nil)
        highlightButton.isHidden = reader?.notes == nil
        noteButton.isHidden = reader?.notes == nil
        askButton.isHidden = onAskCompanion == nil
        assistantButton.isHidden = onAskAssistant == nil
        dictionaryRow.isHidden = result == nil
        rangeRow.isHidden = scope == nil
        edges.isHidden = scope == nil
        if result == nil {
            if !noteComposer.isHidden {
                reader?.notes?.flushDrafts()
                noteComposer.close()
            }
            refreshNoteButtonTitle(for: nil)
        } else {
            let snap = reader?.currentSelectionSnapshot()
            if !noteComposer.isHidden, noteComposer.activeSnapshot?.anchorKey != snap?.anchorKey {
                reader?.notes?.flushDrafts()
                noteComposer.close()
            }
            refreshNoteButtonTitle(for: snap)
        }
        expand.title = scope == nil ? tr("整句") : tr("恢复选区")
        preview.title = scope == nil ? tr("预览选区") : tr("确认范围")
        preview.isHidden = scope == nil || !pending
        if let scope {
            for index in 0..<4 {
                edges.setEnabled(scope.canMove(startEdge: index < 2, by: index.isMultiple(of: 2) ? -1 : 1),
                                 forSegment: index)
            }
        }
        let tracking = (reader?.view.window as? ReadingWindow)?.trackingLookup == true
        if let result, !pending {
            // Kept: double-click, long-press or drag once released, and typed queries. Not kept:
            // words passed while the button is still held, words under the pointer with the
            // hover key, and whole sentences.
            let keep = !tracking && scope == nil && reader?.previewingHover != true
            lookupContext = keep ? wordContext(for: result) : nil
            dictionary.search(result.query, context: lookupContext)
        } else {
            lookupContext = nil
            dictionary.clear()
        }
        if let result, !pending, !tracking {
            let automatic = !result.needsReview && (scope != nil ||
                (message.isEmpty && ReadingLanguage.isSentenceLike(result.query)))
            translationRow.show(result.query, automatic: automatic)
        } else {
            translationRow.show(nil)
        }
        // Prepared only; nothing is sent until the reader presses the AI button.
        aiRow.show(result != nil && !pending ? aiRequest(result?.query ?? "") : nil)
        query.isEnabled = result != nil && !pending
        query.stringValue = result?.query ?? ""
        original.toolTip = result?.raw
        location.toolTip = result?.lines.map { line in
            let r = line.bounds
            return tr("第 \(line.pageIndex + 1) 页  \(NSStringFromRange(line.range))  ") +
                String(format: "x %.1f  y %.1f  w %.1f  h %.1f", r.minX, r.minY, r.width, r.height)
        }.joined(separator: "\n")
        guard let result, let first = result.lines.first else {
            let help: String = switch reader?.mode {
            case .column: tr("拖选同栏正文，松开预览。跨栏请切换到「自由选区」")
            case .free: tr("允许跨栏拖选，切回「同栏查询」恢复锁栏")
            default: tr("双击或长按左键查词，拖选松手即查询，Esc 取消。按住 ⌥ 悬停取词，⌥ 拖选锁定同栏")
            }
            original.stringValue = tr("查询")
            hint.stringValue = message.isEmpty ? help : message
            location.stringValue = ""
            return
        }
        original.stringValue = tr("原文  ") + result.lines.map(\.source).joined(separator: " ↵ ")
        if let last = result.lines.last, last.pageIndex != first.pageIndex {
            let low = min(first.pageIndex, last.pageIndex) + 1
            let high = max(first.pageIndex, last.pageIndex) + 1
            location.stringValue = tr("第 \(low)–\(high) 页  ·  \(result.lines.count) 行")
        } else {
            location.stringValue = tr("第 \(first.pageIndex + 1) 页  ·  \(result.lines.count) 行")
        }
    }
}
