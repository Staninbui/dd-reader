import PDFKit

/// The lookup card. It opens with the answer alone: a sentence's translation, or the first line
/// or two of a word's entry, over the buttons that keep it. 详情 opens the rest: the box to
/// correct the text in, the edges of a sentence and the whole entry. In the pinned sidebar
/// there is room, so the rest is always there. 问 AI answers under all of it when it is pressed.
final class PreviewBar: NSStackView, NSTextFieldDelegate {
    private let dictionary: DictionarySession
    /// The looked-up word, or for a sentence only which language goes into which: the sentence
    /// itself is marked on the page.
    private let heading = NSTextField(labelWithString: "")
    private let sound = NSTextField(labelWithString: "")
    private let say = IconButton(symbol: "speaker.wave.2.fill", label: tr("发音"))
    private let more = NSButton(title: tr("详情"), target: nil, action: nil)
    private let headRow = NSStackView()
    let lead = LookupLead()
    private let query = NSTextField()
    private let location = NSTextField(labelWithString: "")
    private let preview = NSButton(title: tr("预览选区"), target: nil, action: nil)
    private let expand = NSButton(title: tr("整句"), target: nil, action: nil)
    let highlightButton = PillButton(title: tr("高亮"), target: nil, action: nil)
    let noteButton = PillButton(title: tr("记一笔", "按钮"), target: nil, action: nil)
    /// The one way to the AI from a selection. It explains right here; its right-click menu takes
    /// the selection to DD助手 or to the companion instead.
    let askButton = PillButton(title: tr("问 AI", "按钮"), target: nil, action: nil)
    let copyButton = IconButton(symbol: "quote.closing", label: tr("复制引文和出处（右键可复制 BibTeX）"))
    /// Copies the selected quote with citation metadata. Set by the app.
    var onCopyCitation: (() -> Void)? { didSet { fillCopyMenu() } }
    /// Copies a BibTeX entry for the current document. Set by the app.
    var onCopyBibTeX: (() -> Void)? { didSet { fillCopyMenu() } }
    /// Opens DD助手 with the selection. Set by the app.
    var onAskAssistant: (() -> Void)? { didSet { fillAskMenu() } }
    /// Opens the companion's box about the selected text. Set by the app.
    var onAskCompanion: (() -> Void)? { didSet { fillAskMenu() } }
    /// Asks the reader to allow a cloud service. True when it is allowed now. Set by the app.
    var onAskConsent: (() -> Bool)? { didSet { aiRow.onAskConsent = onAskConsent } }
    /// Opens the place where a model is picked or a key is entered. Set by the app.
    var onSetUpAI: (() -> Void)? { didSet { aiRow.onSetUp = onSetUpAI } }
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
    /// Where the reader fixes how a word is translated in this book. Part of the details.
    let termRow = TermRow()
    /// What is fixed for the word on show.
    private var fixedTerm: GlossaryTerm?
    /// Opens the book's glossary. Set by the app.
    var onOpenGlossary: (() -> Void)? { didSet { termRow.onOpen = onOpenGlossary } }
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
    /// Opened with 详情. A new selection starts closed again.
    private(set) var detailed = false
    var showsDetails: Bool { pinned || detailed }
    /// What is looked up now, as last selected or corrected.
    private(set) var queryText = ""
    /// What the page says about the selection, such as 已限制在起始栏正文.
    private var notice = ""
    private var contentWidth: CGFloat = 336
    /// The dictionary may still turn out to have nothing in the reader's language, and then the
    /// translation is asked for. Off for words only passed over with the button held.
    private var mayTranslate = false
    /// Several parts change together: the top of the card is written once, at the end.
    private var updating = false
    static let headHeight: CGFloat = 24

    /// The card's height at the width it was fitted to, with 10 above and below the rows.
    var preferredHeight: CGFloat {
        var rows: [CGFloat] = [Self.headHeight]
        if !lead.isHidden { rows.append(lead.height) }
        if !hint.isHidden { rows.append(ceil(hint.intrinsicContentSize.height)) }
        if !rangeRow.isHidden { rows.append(22) }
        if !queryRow.isHidden { rows.append(24) }
        if !noteActionRow.isHidden { rows.append(24) }
        if !termRow.isHidden { rows.append(TermRow.height) }
        if !dictionaryRow.isHidden { rows.append(dictionaryRow.cardHeight) }
        return 20 + rows.reduce(0, +) + spacing * CGFloat(rows.count - 1)
            + noteComposer.extraHeight + translationRow.extraHeight + aiRow.extraHeight
    }

    /// Wraps the text for a card of this width, so that its height is right before it is laid out.
    func fit(width: CGFloat) {
        guard width > 60, abs(width - contentWidth) > 0.5 else { return }
        contentWidth = width
        lead.fit(width: width)
        hint.preferredMaxLayoutWidth = width
        fitHead()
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
        // One line whatever is in it: the card's height counts on it.
        query.heightAnchor.constraint(equalToConstant: 22).isActive = true
        query.font = .systemFont(ofSize: 14, weight: .medium)
        heading.lineBreakMode = .byTruncatingTail
        heading.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        sound.font = .systemFont(ofSize: 12)
        sound.textColor = Theme.textSecondary
        sound.lineBreakMode = .byTruncatingTail
        sound.setContentCompressionResistancePriority(.init(240), for: .horizontal)
        hint.font = .systemFont(ofSize: 12)
        hint.textColor = Theme.textSecondary
        hint.isSelectable = false
        hint.preferredMaxLayoutWidth = contentWidth
        for button in [pin, close, say] { button.target = self }
        say.action = #selector(speak)
        more.controlSize = .small
        more.isBordered = false
        more.font = .systemFont(ofSize: 12, weight: .medium)
        more.contentTintColor = .controlAccentColor
        more.imagePosition = .imageTrailing
        more.target = self
        more.action = #selector(toggleDetails)
        close.action = #selector(closePanel)
        pin.action = #selector(togglePin)
        updatePin()
        preview.target = self
        preview.action = #selector(showSelection)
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
        askButton.setAccessibilityLabel(tr("问 AI"))
        aiRow.onTip = { [weak self] in self?.askButton.toolTip = $0 }
        copyButton.target = self
        copyButton.action = #selector(copyClicked)
        copyButton.isHidden = true
        edges.target = self
        edges.action = #selector(moveBoundary)
        edges.setAccessibilityLabel(tr("逐词调整范围"))
        edges.isHidden = true
        let locationPill = SurfaceView(fill: Theme.insetSurface, radius: 8)
        locationPill.embed(location, insets: NSEdgeInsets(top: 1, left: 6, bottom: 1, right: 6))
        self.locationPill = locationPill
        for item in [heading, sound, say, NSView(), expand, more, pin, close] { headRow.addArrangedSubview(item) }
        headRow.spacing = 5
        headRow.heightAnchor.constraint(equalToConstant: Self.headHeight).isActive = true
        for item in [query, locationPill] { queryRow.addArrangedSubview(item) }
        for item in [highlightButton, noteButton, askButton, NSView()] { noteActionRow.addArrangedSubview(item) }
        noteActionRow.spacing = 6
        noteActionRow.isHidden = true
        // No button ever leaves the row: where words don't fit, shortenActions leaves the pictures.
        noteActionRow.setClippingResistancePriority(.defaultLow, for: .horizontal)
        for item in [edges, preview] { rangeRow.addArrangedSubview(item) }
        rangeRow.spacing = 4
        for item in [edges, preview, expand, highlightButton, noteButton, askButton, copyButton] { item.controlSize = .small }
        highlightButton.tint = Theme.statusOrange
        highlightButton.restyle(symbol: "highlighter")
        noteButton.tint = Theme.statusBlue
        noteButton.restyle(symbol: "square.and.pencil")
        askButton.tint = Theme.statusGreen
        askButton.restyle(symbol: "sparkles")
        fillAskMenu()
        // The note editor opens right under 记一笔, above the reference rows, and takes the
        // spare height while it is open; the dictionary, translation and AI rows stay below.
        for row in [headRow, lead, hint, rangeRow, queryRow, noteActionRow, noteComposer, termRow, dictionaryRow, translationRow, aiRow] {
            addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        }
        translationRow.glossary = { [weak self] in self?.bookTerms ?? [] }
        termRow.onSave = { [weak self] term, translation in self?.fix(term, as: translation) }
        termRow.onLeave = { [weak self] in self?.window?.makeFirstResponder(self?.reader?.view) }
        // Changed in the window of the glossary, or taken away there.
        dictionary.vocabulary?.addObserver { [weak self] in self?.refreshLead() }
        translationRow.onLayout = { [weak self] in self?.relayout() }
        aiRow.onLayout = { [weak self] in self?.relayout() }
        dictionaryRow.onLayout = { [weak self] in self?.relayout() }
        translationRow.host = self
        translationRow.onStateChange = { [weak self] in self?.refreshLead() }
        dictionaryRow.onRender = { [weak self] in
            self?.refreshLead()
            self?.translateIfUnexplained()
        }
        lead.onAction = { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self.reader?.view)
            self.translationRow.lead()
        }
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
        // Outside the workspace nobody fits the card to its width first.
        if bounds.width > 60, abs(bounds.width - contentWidth) > 0.5 {
            fit(width: bounds.width)
            DispatchQueue.main.async { [weak self] in self?.onLayout?() }
        }
    }

    // MARK: The top of the card

    @objc private func speak() {
        window?.makeFirstResponder(reader?.view)
        dictionaryRow.speak()
    }

    @objc private func toggleDetails() {
        window?.makeFirstResponder(reader?.view)
        showDetails(!detailed)
    }

    func showDetails(_ open: Bool) {
        detailed = open
        updateRows()
        refreshLead()
        relayout()
    }

    /// Which rows are there, from the selection and from 详情.
    private func updateRows() {
        let result = reader?.previewResult
        let pending = reader?.needsConfirmation == true
        let scope = reader?.sentence
        rangeRow.isHidden = scope == nil || !(showsDetails || pending)
        edges.isHidden = scope == nil
        // An uncertain break in a word is corrected in the box, so it is there right away.
        // A sentence reads the same with it, and its translation comes first.
        let doubtful = result.map { $0.needsReview && (showsDetails || !ReadingLanguage.isSentenceLike($0.flowing)) } == true
        queryRow.isHidden = result == nil || !(showsDetails || doubtful)
        if result != nil {
            hint.stringValue = (notice + (doubtful ? tr(" 请核对断词") : "")).trimmingCharacters(in: .whitespaces)
            if reader?.previewIsRecognized == true {
                hint.stringValue += (hint.stringValue.isEmpty ? "" : "\n") + tr("识别自扫描页，可能有错字")
            }
            hint.isHidden = hint.stringValue.isEmpty
        }
        dictionaryRow.isHidden = result == nil || pending || !showsDetails
        translationRow.folded = !showsDetails
        lead.expanded = showsDetails
    }

    /// The terms of the open book, into every language.
    private var bookTerms: [GlossaryTerm] {
        guard let store = dictionary.vocabulary, let books = reader?.glossaryBooks, !books.isEmpty else { return [] }
        return store.terms(in: books)
    }

    /// Looks up what is fixed for the word on show, and offers to fix it where there is a book to do it for.
    private func refreshTerm() {
        let wasHidden = termRow.isHidden
        // A form is fixed under its word, as it is kept in 生词本.
        let headword = dictionary.found && !dictionary.isSentence ? dictionary.term : ""
        let name = headword.isEmpty ? queryText : headword
        let target = translationRow.target
        let isShown = reader?.previewResult != nil && reader?.needsConfirmation != true
        let hasBook = dictionary.vocabulary != nil && reader?.currentFingerprint != nil
        let isTerm = !ReadingLanguage.isWholeSentence(queryText) && Glossary.key(name) != nil
        let possible = isShown && hasBook && isTerm
        fixedTerm = possible ? Glossary.term(for: [headword, queryText], among: bookTerms.filter { $0.target == target }) : nil
        // The headword is only known once the dictionary has answered.
        termRow.isHidden = !possible || !showsDetails || dictionary.searching
        if termRow.isHidden { termRow.clear() } else { termRow.show(fixedTerm?.term ?? Glossary.clean(name), translation: fixedTerm?.translation ?? "") }
        if wasHidden != termRow.isHidden { relayout() }
    }

    private func fix(_ term: String, as translation: String) {
        guard let store = dictionary.vocabulary, let reader, let book = reader.currentFingerprint else { return }
        let target = translationRow.target
        if translation.isEmpty {
            guard let old = store.terms(in: reader.glossaryBooks).first(where: { $0.key == Glossary.key(term) && $0.target == target }) else { return }
            store.removeTerm(id: old.id)
            reader.view.showUndoNotice(tr("已从术语表去掉「\(old.term)」")) { [weak store] in store?.restoreTerm(old) }
        } else if store.fixTerm(term, as: translation, target: target, book: book, title: reader.bookTitle) != nil {
            reader.view.showNotice(tr("已记进本书术语表"), success: true)
        }
    }

    private func leadContent() -> LookupLead.Content {
        var content = LookupLead.Content()
        guard reader?.previewResult != nil, reader?.needsConfirmation != true, !queryText.isEmpty else { return content }
        let asked = translationRow.automatic
        // A name, or a language taken for another one, can come back as it was: that says nothing.
        var unchanged = false
        if asked, let text = translationRow.currentTranslatedText {
            unchanged = Self.sameText(text, queryText)
            if !unchanged { content.translation = text }
        }
        let entry = dictionary.found && !dictionary.isSentence
        // The whole entry is right below while the details are open.
        if entry, !showsDetails { content.gloss = Gloss.short(dictionary.leading).lines.joined(separator: "\n") }
        if let fixedTerm {
            // The reader's own word is the answer; the engine's would only stand beside it.
            content.fixed = tr("本书译法：\(fixedTerm.translation)")
            content.translation = ""
            return content
        }
        if !content.translation.isEmpty, !translationRow.model.missedTerms.isEmpty {
            let missed = translationRow.model.missedTerms.map { $0.term + " → " + $0.translation }.joined(separator: tr("、"))
            content.note = tr("译文没用上术语表里的：\(missed)")
        }
        guard content.translation.isEmpty, !entry else { return content }
        if unchanged {
            content.note = ReadingLanguage.isSentenceLike(queryText)
                ? tr("译文和原文一样，可能认错了原文语言。可以在「查询 › 原文语言」里固定。") : dictionary.definition
        } else if asked {
            let status = translationRow.status
            content.note = status.message
            if translationRow.isStuck { content.action = status.title }
        } else if !showsDetails {
            content.note = dictionary.definition
            // Nothing by itself for a doubtful selection, but one press away.
            if translationRow.hasSource, !translationRow.pair.isIdentity, !dictionary.searching {
                content.action = translationRow.status.title
            }
        }
        return content
    }

    private static func sameText(_ one: String, _ other: String) -> Bool {
        // A full stop can come back as “。”.
        func plain(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }
        return plain(one) == plain(other)
    }

    private func refreshLead() {
        guard !updating else { return }
        refreshTerm()
        let before = lead.isHidden ? 0 : lead.height
        lead.show(leadContent())
        lead.isHidden = lead.content.isEmpty
        refreshHead()
        if before != (lead.isHidden ? 0 : lead.height) { relayout() }
    }

    private func refreshHead() {
        let shown = reader?.previewResult != nil
        let whole = shown && ReadingLanguage.isWholeSentence(queryText)
        if !shown {
            heading.stringValue = tr("查询")
        } else if whole, translationRow.hasSource {
            heading.stringValue = translationRow.names
        } else {
            heading.stringValue = queryText.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        let named = shown && !whole
        heading.font = named ? .systemFont(ofSize: 15, weight: .semibold) : .systemFont(ofSize: 12, weight: .medium)
        heading.textColor = named ? .labelColor : Theme.textSecondary
        heading.toolTip = shown ? reader?.previewResult?.raw : nil
        say.isHidden = !shown || !dictionaryRow.canSpeak
        expand.isHidden = !shown
        more.isHidden = !shown || pinned
        let title = detailed ? tr("收起") : lead.isCut ? tr("展开全文") : tr("详情")
        if more.title != title { more.title = title }
        more.image = Theme.symbol(detailed ? "chevron.up" : "chevron.down", title, size: 10)
        more.toolTip = detailed ? tr("只留译文或释义") : tr("完整词条、改选区和重新翻译")
        fitHead()
    }

    /// How the word is said, and the form the entry is under when that is another one.
    /// It gives way when the word and the buttons need the room.
    private func fitHead() {
        var said: [String] = []
        if dictionary.found, !dictionary.isSentence {
            let mark = Gloss.short(dictionary.leading).sound
            let base = dictionary.term.caseInsensitiveCompare(PhraseCandidates.cleaned(queryText)) == .orderedSame ? "" : dictionary.term
            let both = [base, mark].filter { !$0.isEmpty }
            said = both.isEmpty ? [] : [both.joined(separator: "  ")] + both
        }
        let buttons = ([say, expand, more, pin, close] as [NSView]).filter { !$0.isHidden }
        let taken: CGFloat = buttons.reduce(0) { $0 + ceil($1.intrinsicContentSize.width) + headRow.spacing }
        // The two gaps are beside the word and before the empty view that pushes the buttons right.
        let room = contentWidth - taken - ceil(heading.intrinsicContentSize.width) - headRow.spacing * 2
        let font = sound.font ?? .systemFont(ofSize: 12)
        // A label is a few points wider than its text.
        let fitting = said.first { ceil(($0 as NSString).size(withAttributes: [.font: font]).width) + 4 <= room }
        sound.stringValue = fitting ?? ""
        sound.isHidden = fitting == nil
    }

    /// A word with no entry, or with one in another language, gets a translation on top.
    private func translateIfUnexplained() {
        guard !updating, mayTranslate, !dictionary.searching, !dictionary.term.isEmpty else { return }
        mayTranslate = false
        guard !dictionary.isSentence, !translationRow.automatic, translationRow.hasSource, fixedTerm == nil else { return }
        if dictionary.found && Gloss.explains(dictionary.leading, in: translationRow.pair.target) { return }
        translationRow.lead()
    }

    /// Where the row is too narrow for its words, buttons go down to their pictures one after another,
    /// 问 AI last. The real widths are measured, so a longer word in any language counts.
    private func syncCopyButtonAttachment() {
        if copyButton.isHidden {
            if copyButton.superview === noteActionRow {
                noteActionRow.removeArrangedSubview(copyButton)
                copyButton.removeFromSuperview()
            }
        } else if copyButton.superview !== noteActionRow {
            noteActionRow.addArrangedSubview(copyButton)
        }
    }

    private func shortenActions() {
        syncCopyButtonAttachment()
        let buttons = [highlightButton, noteButton, askButton].filter { !$0.isHidden }
        guard bounds.width > 0, !buttons.isEmpty || !copyButton.isHidden else { return }
        let state = ActionRowState(width: bounds.width, titles: buttons.map(\.title), copyHidden: copyButton.isHidden)
        guard state != fittedActions else { return }
        fittedActions = state
        let order = [highlightButton, noteButton, askButton].filter { !$0.isHidden }
        for count in 0...order.count {
            for (index, button) in order.enumerated() {
                button.imagePosition = index < count ? .imageOnly : .imageLeading
                button.invalidateIntrinsicContentSize()
            }
            // The row ends with an empty view (and optional copyButton), so there is a gap after every button.
            let copyWidth: CGFloat = copyButton.isHidden ? 0 : ceil(copyButton.intrinsicContentSize.width) + noteActionRow.spacing
            let wanted: CGFloat = buttons.reduce(0) { $0 + ceil($1.intrinsicContentSize.width) + noteActionRow.spacing } + copyWidth
            if wanted <= bounds.width { break }
        }
    }

    private struct ActionRowState: Equatable {
        var width: CGFloat
        var titles: [String]
        var copyHidden: Bool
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

    /// 接着问 under an AI explanation.
    var onContinueInAssistant: ((ExplainRequest, String) -> Void)? {
        didSet { aiRow.onContinue = onContinueInAssistant }
    }

    @objc private func askClicked() {
        // What was corrected in the box counts, also without Return.
        if editingQuery { finishEditing() }
        // More than one explanation can take in: DD助手 reads the whole selection.
        if ExplainRequest.collapse(queryText).count > ExplainRequest.selectionLimit {
            onAskAssistant?()
        } else {
            aiRow.ask()
        }
    }

    private func fillAskMenu() {
        let menu = NSMenu(title: tr("问 AI"))
        menu.addItem(LibraryMenuItem(tr("解释这段")) { [weak self] in self?.askClicked() })
        if onAskAssistant != nil { menu.addItem(LibraryMenuItem(tr("带去问DD助手")) { [weak self] in self?.onAskAssistant?() }) }
        if onAskCompanion != nil { menu.addItem(LibraryMenuItem(tr("带去问读书精灵")) { [weak self] in self?.onAskCompanion?() }) }
        askButton.menu = menu
    }

    @objc private func copyClicked() {
        window?.makeFirstResponder(reader?.view)
        onCopyCitation?()
    }

    private func fillCopyMenu() {
        let menu = NSMenu(title: tr("复制引文和出处"))
        if let onCopyCitation {
            menu.addItem(LibraryMenuItem(tr("复制引文和出处")) { onCopyCitation() })
        }
        if let onCopyBibTeX {
            menu.addItem(LibraryMenuItem(tr("复制 BibTeX")) { onCopyBibTeX() })
        }
        copyButton.menu = menu.items.isEmpty ? nil : menu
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
        updateRows()
        refreshLead()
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
        mayTranslate = false
        queryText = query.stringValue
        updating = true
        dictionary.clear()
        translationRow.show(nil)
        aiRow.show(nil)
        updating = false
        refreshLead()
        relayout()
    }

    @objc private func finishEditing() {
        if reader?.previewResult != nil && reader?.needsConfirmation != true {
            queryText = query.stringValue
            updating = true
            mayTranslate = true
            dictionary.search(queryText, context: lookupContext)
            translationRow.show(queryText, automatic: reader?.sentence != nil || ReadingLanguage.isSentenceLike(queryText))
            aiRow.show(aiRequest(queryText))
            updating = false
            refreshLead()
            translateIfUnexplained()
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
            if let recognized = PageReading.of(page), let place = recognized.reading.place(of: first.range.location) {
                sentence = VocabularyContext.sentence(in: recognized.text, around: NSRange(location: place, length: 1))
            } else {
                sentence = VocabularyContext.sentence(in: page.string ?? "", around: first.range)
            }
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
        /// The page's text, in order if it was recognized, and a place in it.
        func text(_ index: Int, _ offset: Int) -> (text: String?, place: Int) {
            guard let page = document.page(at: index) else { return (nil, offset) }
            guard let recognized = PageReading.of(page), let place = recognized.reading.place(of: offset) else { return (page.string, offset) }
            return (recognized.plain, place)
        }
        let before = text(first.pageIndex, first.range.location)
        let after = text(last.pageIndex, max(0, NSMaxRange(last.range) - 1))
        return ExplainRequest.make(selection: selection, beforeIn: before.text, at: before.place,
                                   afterIn: after.text, at: after.place + 1)
    }

    private func show(_ result: WordPreview?, _ message: String) {
        if reader?.navigatingSearch != true && (result != nil || !message.isEmpty) {
            onUserPreview?()
        }
        let scope = reader?.sentence
        let pending = reader?.needsConfirmation == true
        hasContent = result != nil || !message.isEmpty
        isHidden = !hasContent && !pinned
        if result == nil { detailed = false }
        let sentence = result.map { ReadingLanguage.isSentenceLike($0.flowing) } == true
        queryText = (sentence ? result?.flowing : result?.query) ?? ""
        notice = message
        mayTranslate = false
        updating = true
        defer {
            syncLocationPill()
            updateRows()
            updating = false
            refreshLead()
            translateIfUnexplained()
            relayout()
        }
        // With a selection, updateRows writes the hint.
        hint.isHidden = result != nil
        // 问 AI needs no notes store, so the row shows whenever something is selected.
        let canCopy = reader?.view.document?.allowsCopying == true && !pending
        noteActionRow.isHidden = result == nil || (reader?.notes == nil && onAskCompanion == nil && onAskAssistant == nil && onCopyCitation == nil)
        highlightButton.isHidden = reader?.notes == nil
        noteButton.isHidden = reader?.notes == nil
        askButton.isHidden = onAskCompanion == nil && onAskAssistant == nil
        copyButton.isHidden = onCopyCitation == nil || !canCopy
        copyButton.isEnabled = canCopy
        syncCopyButtonAttachment()
        // A range that still has to be confirmed is not a question yet.
        askButton.isEnabled = !pending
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
            dictionary.search(queryText, context: lookupContext)
        } else {
            lookupContext = nil
            dictionary.clear()
        }
        if let result, !pending, !tracking {
            let clear = sentence || !result.needsReview
            let automatic = clear && (scope != nil || (message.isEmpty && sentence))
            mayTranslate = clear && message.isEmpty
            translationRow.show(queryText, automatic: automatic)
        } else {
            translationRow.show(nil)
        }
        // Prepared only; nothing is sent until the reader presses 问 AI.
        aiRow.show(result != nil && !pending ? aiRequest(queryText) : nil)
        query.isEnabled = result != nil && !pending
        // A line break would hide what follows it in a box of one line.
        query.stringValue = queryText.replacingOccurrences(of: "\n", with: " ")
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
            hint.stringValue = message.isEmpty ? help : message
            location.stringValue = ""
            return
        }
        if let last = result.lines.last, last.pageIndex != first.pageIndex {
            let low = min(first.pageIndex, last.pageIndex) + 1
            let high = max(first.pageIndex, last.pageIndex) + 1
            location.stringValue = tr("第 \(low)–\(high) 页  ·  \(result.lines.count) 行")
        } else {
            location.stringValue = tr("第 \(first.pageIndex + 1) 页  ·  \(result.lines.count) 行")
        }
    }
}
