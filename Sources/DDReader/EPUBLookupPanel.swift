import AppKit
import Foundation

struct EPUBLookupTarget: Equatable, Sendable {
    struct Original: Equatable, Sendable {
        let text: String
        let selectionRangeInBlock: NSRange?
        let rangeInChapter: NSRange
        let anchorRectInView: CGRect
    }

    let text: String
    let sentence: String?
    let chapterIndex: Int
    let chapterCount: Int
    let chapterTitle: String
    let blockIndex: Int?
    let blockText: String?
    let blockStartInChapter: Int
    let selectionRangeInBlock: NSRange?
    let sentenceRangeInBlock: NSRange?
    let chapterPlainText: String
    let rangeInChapter: NSRange
    let anchorRectInView: CGRect
    let isSentenceExpanded: Bool
    let original: Original?
    let isHover: Bool

    var canExpandToSentence: Bool {
        if isSentenceExpanded { return original != nil }
        guard let sentence, !sentence.isEmpty,
              let sentenceRangeInBlock, sentenceRangeInBlock.length > 0 else { return false }
        return sentence != text
    }
}

/// The EPUB lookup card & pinned right sidebar for Step 2:
/// offline/system dictionary (with etymology tab & speech), on-device Apple Translation,
/// and Ask AI with chapter-only context. Leaves Step 3/4 controls (highlights, notes,
/// vocabulary persistence, glossary, DD助手, companion) out of scope.
@MainActor
final class EPUBLookupPanel: NSStackView, NSTextFieldDelegate {
    let dictionary: DictionarySession
    let lead = LookupLead()
    let askButton = PillButton(title: tr("问 AI", "按钮"), target: nil, action: nil)
    let dictionaryBar: DictionaryBar
    let translationBar: TranslationBar
    let aiBar: AIExplainBar

    private let heading = NSTextField(labelWithString: "")
    private let sound = NSTextField(labelWithString: "")
    private let say = IconButton(symbol: "speaker.wave.2.fill", label: tr("发音"))
    private let expand = NSButton(title: tr("整句"), target: nil, action: nil)
    private let more = NSButton(title: tr("详情"), target: nil, action: nil)
    private let pin = IconButton(symbol: "sidebar.right", label: tr("固定到右侧栏"))
    private let close = IconButton(symbol: "xmark", label: tr("关闭查询"))
    private let headRow = NSStackView()
    private let hint = NSTextField(wrappingLabelWithString: "")
    private let query = NSTextField()
    private let location = NSTextField(labelWithString: "")
    private var locationPill: NSView?
    private let queryRow = NSStackView()
    private let actionRow = NSStackView()

    private let returnFocus: (() -> NSView?)?
    private var contentWidth: CGFloat = 336
    private var mayTranslate = false
    private var updating = false
    private var lastAITip = ""

    private(set) var target: EPUBLookupTarget?
    private(set) var pinned = false
    private(set) var hasContent = false
    private(set) var detailed = false
    private(set) var queryText = ""

    var showsDetails: Bool { pinned || detailed }
    var isSentenceExpanded: Bool { target?.isSentenceExpanded == true }
    var stretches: Bool { dictionaryBar.fills }
    var preparingTranslation: Bool { translationBar.model.state == .preparing }
    var editingQuery: Bool { query.currentEditor() != nil }

    var onLayout: (() -> Void)?
    var onPinChange: ((Bool) -> Void)?
    var onToggleSentence: (() -> Void)?
    var onClose: (() -> Void)?
    var onAskConsent: (() -> Bool)? { didSet { aiBar.onAskConsent = onAskConsent } }
    var onSetUpAI: (() -> Void)? { didSet { aiBar.onSetUp = onSetUpAI } }
    var languageHint: (@MainActor () -> String?)? {
        didSet {
            dictionary.languageHint = languageHint
            translationBar.languageHint = languageHint
        }
    }
    weak var translationHost: NSView? {
        didSet { translationBar.host = translationHost ?? self }
    }

    static let headHeight: CGFloat = 24

    var preferredHeight: CGFloat {
        var rows: [CGFloat] = [Self.headHeight]
        if !lead.isHidden { rows.append(lead.height) }
        if !hint.isHidden { rows.append(ceil(hint.intrinsicContentSize.height)) }
        if !queryRow.isHidden { rows.append(24) }
        if !actionRow.isHidden { rows.append(24) }
        if !dictionaryBar.isHidden { rows.append(dictionaryBar.cardHeight) }
        return 20 + rows.reduce(0, +) + spacing * CGFloat(rows.count - 1)
            + translationBar.extraHeight + aiBar.extraHeight
    }

    init(
        dictionary: DictionarySession = DictionarySession(offline: OfflineDictionary.shared),
        translation: TranslationModel? = nil,
        ai: AIExplainModel? = nil,
        languages: TranslationLanguages = .shared,
        returnFocus: (() -> NSView?)? = nil
    ) {
        self.dictionary = dictionary
        self.returnFocus = returnFocus
        self.dictionaryBar = DictionaryBar(session: dictionary, returnFocus: returnFocus, selectionIsPDF: false)
        self.translationBar = TranslationBar(model: translation, languages: languages)
        self.aiBar = AIExplainBar(model: ai)
        super.init(frame: .zero)

        orientation = .vertical
        alignment = .leading
        spacing = 5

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

        query.usesSingleLineMode = true
        query.heightAnchor.constraint(equalToConstant: 22).isActive = true
        query.font = .systemFont(ofSize: 14, weight: .medium)
        query.setAccessibilityLabel(tr("查询文本"))
        query.placeholderString = tr("修正后按回车查词")
        query.delegate = self
        query.target = self
        query.action = #selector(finishEditing)
        query.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        location.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        location.textColor = Theme.textSecondary
        let pill = SurfaceView(fill: Theme.insetSurface, radius: 8)
        pill.embed(location, insets: NSEdgeInsets(top: 1, left: 6, bottom: 1, right: 6))
        locationPill = pill

        say.target = self
        say.action = #selector(speakClicked)

        expand.controlSize = .small
        expand.target = self
        expand.action = #selector(expandClicked)
        expand.toolTip = tr("扩展到当前整句，或恢复最初的选区")

        more.controlSize = .small
        more.isBordered = false
        more.font = .systemFont(ofSize: 12, weight: .medium)
        more.contentTintColor = .controlAccentColor
        more.imagePosition = .imageTrailing
        more.target = self
        more.action = #selector(toggleDetailsClicked)

        pin.target = self
        pin.action = #selector(togglePin)
        updatePinButton()

        close.target = self
        close.action = #selector(closeClicked)

        askButton.controlSize = .small
        askButton.target = self
        askButton.action = #selector(askClicked)
        askButton.setAccessibilityLabel(tr("问 AI"))
        askButton.tint = Theme.statusGreen
        askButton.restyle(symbol: "sparkles")

        for item in [heading, sound, say, NSView(), expand, more, pin, close] as [NSView] {
            headRow.addArrangedSubview(item)
        }
        headRow.spacing = 5
        headRow.heightAnchor.constraint(equalToConstant: Self.headHeight).isActive = true

        for item in [query, pill] as [NSView] { queryRow.addArrangedSubview(item) }
        queryRow.spacing = 6

        for item in [askButton, NSView()] as [NSView] { actionRow.addArrangedSubview(item) }
        actionRow.spacing = 6
        actionRow.isHidden = true

        aiBar.usesChapterContext = true
        aiBar.leadTip = tr("让 AI 结合上下文解释选中的文字。")
        aiBar.onContinue = nil
        aiBar.onTip = { [weak self] tip in
            guard let self else { return }
            self.lastAITip = tip
            self.syncAskButtonState()
        }

        for row in [headRow, lead, hint, queryRow, actionRow, dictionaryBar, translationBar, aiBar] as [NSView] {
            addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        }

        translationBar.host = self
        translationBar.onLayout = { [weak self] in self?.relayout() }
        translationBar.onStateChange = { [weak self] in self?.refreshLead() }
        aiBar.onLayout = { [weak self] in self?.relayout() }
        dictionaryBar.onLayout = { [weak self] in self?.relayout() }
        dictionaryBar.onRender = { [weak self] in
            self?.refreshLead()
            self?.translateIfUnexplained()
        }
        lead.onAction = { [weak self] in
            guard let self else { return }
            if let focus = self.returnFocus?() { self.window?.makeFirstResponder(focus) }
            self.translationBar.lead()
        }

        show(nil)
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    override func layout() {
        super.layout()
        if bounds.width > 60, abs(bounds.width - contentWidth) > 0.5 {
            fit(width: bounds.width)
            DispatchQueue.main.async { [weak self] in self?.onLayout?() }
        }
    }

    func fit(width: CGFloat) {
        guard width > 60, abs(width - contentWidth) > 0.5 else { return }
        contentWidth = width
        lead.fit(width: width)
        hint.preferredMaxLayoutWidth = width
        fitHead()
    }

    // MARK: - Public API

    func show(_ newTarget: EPUBLookupTarget?) {
        target = newTarget
        hasContent = newTarget != nil
        isHidden = !hasContent && !pinned
        if newTarget == nil { detailed = false }
        queryText = newTarget?.text ?? ""
        mayTranslate = false
        updating = true
        defer {
            updateRows()
            updating = false
            refreshLead()
            translateIfUnexplained()
            relayout()
        }

        actionRow.isHidden = newTarget == nil
        locationPill?.isHidden = newTarget == nil

        guard let newTarget else {
            dictionary.clear()
            translationBar.show(nil)
            aiBar.show(nil)
            query.isEnabled = false
            query.stringValue = ""
            location.stringValue = ""
            hint.stringValue = tr("双击或拖选正文查词与翻译，Esc 取消。按住 ⌥ 悬停取词")
            hint.isHidden = false
            syncAskButtonState()
            return
        }

        hint.stringValue = ""
        hint.isHidden = true
        expand.title = newTarget.isSentenceExpanded ? tr("恢复选区") : tr("整句")
        expand.isEnabled = newTarget.canExpandToSentence

        // Step 2 never writes to VocabularyStore (context is always nil).
        dictionary.search(queryText, context: nil)

        let sentenceLike = newTarget.isSentenceExpanded || ReadingLanguage.isSentenceLike(queryText)
        mayTranslate = true
        translationBar.show(queryText, automatic: sentenceLike)

        // Prepared only; nothing is sent until the reader clicks 问 AI.
        aiBar.show(aiRequest(queryText))
        syncAskButtonState()

        query.isEnabled = true
        query.stringValue = queryText.replacingOccurrences(of: "\n", with: " ")
        location.stringValue = tr("第 \(newTarget.chapterIndex + 1) / \(max(1, newTarget.chapterCount)) 章")
        location.toolTip = newTarget.chapterTitle
    }

    func clear() {
        show(nil)
    }

    func showDetails(_ open: Bool) {
        detailed = open
        updateRows()
        refreshLead()
        relayout()
    }

    @objc func togglePin() {
        if let focus = returnFocus?() { window?.makeFirstResponder(focus) }
        pinned.toggle()
        updatePinButton()
        isHidden = !pinned && !hasContent
        updateRows()
        refreshLead()
        onPinChange?(pinned)
        relayout()
    }

    func speakCurrentWord() {
        dictionaryBar.speak()
    }

    func submitEditedQuery(_ text: String) {
        query.stringValue = text
        finishEditing()
    }

    // MARK: - Actions

    @objc private func speakClicked() {
        if let focus = returnFocus?() { window?.makeFirstResponder(focus) }
        dictionaryBar.speak()
    }

    @objc private func expandClicked() {
        if let focus = returnFocus?() { window?.makeFirstResponder(focus) }
        onToggleSentence?()
    }

    @objc private func toggleDetailsClicked() {
        if let focus = returnFocus?() { window?.makeFirstResponder(focus) }
        showDetails(!detailed)
    }

    @objc private func closeClicked() {
        if pinned { togglePin() }
        onClose?()
    }

    @objc private func askClicked() {
        if editingQuery { finishEditing() }
        guard aiBar.model.request != nil else { return }
        aiBar.ask()
    }

    func controlTextDidChange(_ notification: Notification) {
        mayTranslate = false
        queryText = query.stringValue
        updating = true
        dictionary.clear()
        translationBar.show(nil)
        aiBar.show(nil)
        updating = false
        syncAskButtonState()
        refreshLead()
        relayout()
    }

    @objc private func finishEditing() {
        if target != nil {
            queryText = query.stringValue
            updating = true
            mayTranslate = true
            dictionary.search(queryText, context: nil)
            let sentenceLike = target?.isSentenceExpanded == true || ReadingLanguage.isSentenceLike(queryText)
            translationBar.show(queryText, automatic: sentenceLike)
            aiBar.show(aiRequest(queryText))
            updating = false
            syncAskButtonState()
            refreshLead()
            translateIfUnexplained()
            relayout()
        }
        if let focus = returnFocus?() { window?.makeFirstResponder(focus) }
    }

    // MARK: - Layout & Rendering

    private func aiRequest(_ selection: String) -> ExplainRequest? {
        guard let target else { return nil }
        return ExplainRequest.make(
            selection: selection,
            beforeIn: target.chapterPlainText,
            at: target.rangeInChapter.location,
            afterIn: target.chapterPlainText,
            at: NSMaxRange(target.rangeInChapter)
        )
    }

    private func syncAskButtonState() {
        let collapsedCount = ExplainRequest.collapse(queryText).count
        if target != nil, collapsedCount > ExplainRequest.selectionLimit {
            askButton.isEnabled = false
            askButton.toolTip = tr("选中文字过长，请缩小选区后再问 AI。")
        } else if target != nil, collapsedCount > 0 {
            askButton.isEnabled = editingQuery || aiBar.model.request != nil
            askButton.toolTip = lastAITip
        } else {
            askButton.isEnabled = false
            askButton.toolTip = lastAITip
        }
    }

    private func updatePinButton() {
        let label = pinned ? tr("切换为浮窗") : tr("固定到右侧栏")
        pin.toolTip = label
        pin.setAccessibilityLabel(label)
        pin.image = Theme.symbol(pinned ? "rectangle.on.rectangle" : "sidebar.right", label)
    }

    private func updateRows() {
        let shown = target != nil
        queryRow.isHidden = !shown || !showsDetails
        dictionaryBar.isHidden = !shown || !showsDetails
        translationBar.folded = !showsDetails
        lead.expanded = showsDetails
    }

    private func leadContent() -> LookupLead.Content {
        var content = LookupLead.Content()
        guard target != nil, !queryText.isEmpty else { return content }
        let asked = translationBar.automatic
        var unchanged = false
        if asked, let text = translationBar.currentTranslatedText {
            unchanged = Self.sameText(text, queryText)
            if !unchanged { content.translation = text }
        }
        let entry = dictionary.found && !dictionary.isSentence
        if entry, !showsDetails {
            content.gloss = Gloss.short(dictionary.leading).lines.joined(separator: "\n")
        }
        guard content.translation.isEmpty, !entry else { return content }
        if unchanged {
            content.note = ReadingLanguage.isSentenceLike(queryText)
                ? tr("译文和原文一样，可能认错了原文语言。可以在「查询 › 原文语言」里固定。") : dictionary.definition
        } else if asked {
            let status = translationBar.status
            content.note = status.message
            if translationBar.isStuck { content.action = status.title }
        } else if !showsDetails {
            content.note = dictionary.definition
            if translationBar.hasSource, !translationBar.pair.isIdentity, !dictionary.searching {
                content.action = translationBar.status.title
            }
        }
        return content
    }

    private static func sameText(_ one: String, _ other: String) -> Bool {
        func plain(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }
        return plain(one) == plain(other)
    }

    private func refreshLead() {
        guard !updating else { return }
        let before = lead.isHidden ? 0 : lead.height
        lead.show(leadContent())
        lead.isHidden = lead.content.isEmpty
        refreshHead()
        if before != (lead.isHidden ? 0 : lead.height) { relayout() }
    }

    private func refreshHead() {
        let shown = target != nil
        let whole = shown && ReadingLanguage.isWholeSentence(queryText)
        if !shown {
            heading.stringValue = tr("查询")
        } else if whole, translationBar.hasSource {
            heading.stringValue = translationBar.names
        } else {
            heading.stringValue = queryText.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        let named = shown && !whole
        heading.font = named ? .systemFont(ofSize: 15, weight: .semibold) : .systemFont(ofSize: 12, weight: .medium)
        heading.textColor = named ? .labelColor : Theme.textSecondary
        heading.toolTip = shown ? target?.text : nil
        say.isHidden = !shown || !dictionaryBar.canSpeak
        expand.isHidden = !shown
        more.isHidden = !shown || pinned
        let title = detailed ? tr("收起") : lead.isCut ? tr("展开全文") : tr("详情")
        if more.title != title { more.title = title }
        more.image = Theme.symbol(detailed ? "chevron.up" : "chevron.down", title, size: 10)
        more.toolTip = detailed ? tr("只留译文或释义") : tr("完整词条、改选区和重新翻译")
        fitHead()
    }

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
        let room = contentWidth - taken - ceil(heading.intrinsicContentSize.width) - headRow.spacing * 2
        let font = sound.font ?? .systemFont(ofSize: 12)
        let fitting = said.first { ceil(($0 as NSString).size(withAttributes: [.font: font]).width) + 4 <= room }
        sound.stringValue = fitting ?? ""
        sound.isHidden = fitting == nil
    }

    private func translateIfUnexplained() {
        guard !updating, mayTranslate, !dictionary.searching, !dictionary.term.isEmpty else { return }
        mayTranslate = false
        guard !dictionary.isSentence, !translationBar.automatic, translationBar.hasSource else { return }
        if dictionary.found && Gloss.explains(dictionary.leading, in: translationBar.pair.target) { return }
        translationBar.lead()
    }

    private func relayout() {
        needsLayout = true
        dictionaryBar.fillsSpace = pinned
        onLayout?()
    }
}
