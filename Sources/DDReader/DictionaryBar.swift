import AppKit

@MainActor
final class DictionaryBar: NSStackView {
    private let session: DictionarySession
    private let terms = NSPopUpButton()
    private let source = NSTextField(labelWithString: "")
    private let languages = NSPopUpButton()
    private let play = IconButton(symbol: "speaker.wave.2.fill", label: tr("发音"))
    private let stop = IconButton(symbol: "stop.fill", label: tr("停止"))
    private let copyTerm = IconButton(symbol: "doc.on.doc", label: tr("复制查询词"))
    private let tabs = NSSegmentedControl(labels: [tr("释义"), tr("词源")], trackingMode: .selectOne, target: nil, action: nil)
    private let openEntry = IconButton(symbol: "safari", label: tr("在浏览器中打开词条"))
    private let scroll = NSTextView.scrollableTextView()
    /// 展开 shows the whole entry; folded, it keeps the first few lines so it never crowds out
    /// the note being written or the translation below it.
    private let fold = NSButton(title: tr("展开"), target: nil, action: nil)
    private(set) var expanded = false
    /// Set by the panel: true while it is pinned to the sidebar and no note is being written,
    /// so an expanded entry may take the sidebar's spare height.
    var fillsSpace = false { didSet { if fillsSpace != oldValue { updateHeight() } } }
    var onLayout: (() -> Void)?
    /// Told after every change of the entry, for the short answer on top of the card.
    var onRender: (() -> Void)?
    private let attribution = NSStackView()
    /// The text's height: fixed while folded or in the floating card, a minimum while it fills.
    private lazy var fixedHeight = scroll.heightAnchor.constraint(equalToConstant: Self.baseHeight)
    private lazy var minimumHeight = scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: Self.baseHeight)
    /// While filling, the text starts at its folded height and grows into the spare height, but
    /// never past its own text: it may only grow, because the stack resists being squeezed.
    private lazy var fillHeight = scroll.heightAnchor.constraint(equalToConstant: Self.baseHeight)
    private lazy var fillLimit = scroll.heightAnchor.constraint(lessThanOrEqualToConstant: Self.baseHeight)
    private var contentHeight: CGFloat = 0
    private var measuredWidth: CGFloat = 0
    private var shownTerm = ""
    /// What the panel was last told: `expanded` flips before the height is recomputed, so
    /// whether the row fills is compared with this, not with a value read at the same moment.
    private var reportedExtra: CGFloat = 0
    private var reportedFills = false
    /// The text height the panel's preferred height already counts.
    static let baseHeight: CGFloat = 64
    static let foldedLines: CGFloat = 5
    /// Expanded in the floating card, the entry scrolls inside this height.
    static let expandedCardHeight: CGFloat = 300
    private let returnFocus: (() -> NSView?)?
    /// Voice locales and language the 发音 menu currently lists.
    private var listedVoices: [String]?
    private var listedLanguage = ""

    convenience init(reader: Reader, session: DictionarySession) {
        self.init(session: session, returnFocus: { [weak reader] in reader?.view }, selectionIsPDF: true)
    }

    init(session: DictionarySession, returnFocus: (() -> NSView?)? = nil, selectionIsPDF: Bool = true) {
        self.returnFocus = returnFocus
        self.session = session
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 3
        edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        terms.setAccessibilityLabel(tr("词组与单词"))
        terms.toolTip = selectionIsPDF ? tr("切换短语、单词或原形，不改变 PDF 选区") : tr("切换短语、单词或原形，不改变正文选区")
        terms.target = self
        terms.action = #selector(chooseTerm)
        terms.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        terms.widthAnchor.constraint(greaterThanOrEqualToConstant: 80).isActive = true
        terms.widthAnchor.constraint(lessThanOrEqualToConstant: 260).isActive = true
        // In a narrow sidebar the voice's name gives way, not the buttons after it.
        languages.setContentCompressionResistancePriority(.init(600), for: .horizontal)
        for button in [play, stop] { button.setContentCompressionResistancePriority(.required, for: .horizontal) }
        languages.target = self
        languages.action = #selector(stopSpeech)
        play.target = self
        play.action = #selector(speak)
        stop.target = self
        stop.action = #selector(stopSpeech)
        copyTerm.target = self
        copyTerm.action = #selector(copyQuery)
        tabs.selectedSegment = 0
        tabs.segmentStyle = .rounded
        tabs.setAccessibilityLabel(tr("释义或词源"))
        tabs.toolTip = tr("在本地释义和词源之间切换")
        tabs.target = self
        tabs.action = #selector(switchTab)
        openEntry.target = self
        openEntry.action = #selector(openSourcePage)
        source.textColor = Theme.textSecondary
        source.font = .systemFont(ofSize: 12)
        source.lineBreakMode = .byTruncatingTail
        source.setContentCompressionResistancePriority(.init(240), for: .horizontal)
        for control in [terms, languages, tabs] as [NSControl] { control.controlSize = .small }
        let row = NSStackView(views: [terms, languages, play, stop])
        // The tab switch sits on the footer row so the top row keeps its width in narrow panels.
        for item in [tabs, source, NSView(), fold, openEntry, copyTerm] { attribution.addArrangedSubview(item) }

        row.spacing = 6
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 38).isActive = true
        fixedHeight.priority = .init(999)
        fixedHeight.isActive = true
        fillHeight.priority = .init(100)
        fillLimit.priority = .init(999)
        fold.controlSize = .small
        fold.isBordered = false
        fold.font = .systemFont(ofSize: 12, weight: .medium)
        fold.contentTintColor = .controlAccentColor
        fold.imagePosition = .imageTrailing
        fold.target = self
        fold.action = #selector(toggleFold)
        fold.isHidden = true
        if let text = scroll.documentView as? NSTextView {
            text.isEditable = false
            text.isSelectable = false
            text.drawsBackground = false
            text.textContainer?.lineFragmentPadding = 0
            text.font = .systemFont(ofSize: 13)
            text.setAccessibilityLabel(tr("本地释义"))
        }
        for item in [row, scroll, attribution] {
            addArrangedSubview(item)
            item.widthAnchor.constraint(equalTo: widthAnchor, constant: -16).isActive = true
        }
        session.onChange = { [weak self] in self?.render() }
        render()
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    override func draw(_ dirtyRect: NSRect) { Theme.drawInsetCard(in: bounds) }

    /// Height the panel adds for this row beyond `baseHeight`, at the smallest the text takes.
    var extraHeight: CGFloat {
        guard !isHidden else { return 0 }
        // Only the row of menus is left while no word of a sentence is picked.
        if session.isIdleSentence { return -Self.baseHeight - 26 }
        return (fixedHeight.isActive ? fixedHeight.constant : minimumHeight.constant) - Self.baseHeight
    }

    /// The whole row, with its insets, menus and footer.
    var cardHeight: CGFloat { isHidden ? 0 : 62 + Self.baseHeight + extraHeight }

    /// True when the expanded entry should take the pinned sidebar's spare height.
    var fills: Bool { !isHidden && expanded && fillsSpace && !session.isIdleSentence }

    /// True when the entry is longer than the folded height and shows only its first lines.
    var isFolded: Bool { !expanded && !fold.isHidden }

    override func layout() {
        super.layout()
        // The wrapped height depends on the width, known only now. Report a change after this
        // pass so the panel is not resized in the middle of its own layout.
        if abs(scroll.contentSize.width - measuredWidth) > 0.5 {
            updateHeight(deferNotice: true)
        }
    }

    private static let lineHeight = ceil(NSLayoutManager().defaultLineHeight(for: .systemFont(ofSize: 13))) + 2
    /// Ends at the bottom of the fifth wrapped line, so the folded text never shows half a line.
    private var foldedHeight: CGFloat {
        scroll.heightOfFirstLines(Int(Self.foldedLines)) ?? Self.lineHeight * Self.foldedLines + 4
    }

    private func setPlain(_ text: NSTextView, _ value: String) {
        text.textStorage?.setAttributedString(NSAttributedString(string: value, attributes: [
            .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor
        ]))
    }

    private func measure() -> CGFloat {
        measuredWidth = scroll.contentSize.width
        return scroll.wrappedTextHeight() ?? Self.baseHeight
    }

    func updateHeight(deferNotice: Bool = false) {
        contentHeight = measure()
        let fold5 = foldedHeight
        let folded = min(max(contentHeight, 38), fold5)
        let long = contentHeight > fold5 + 1
        fold.isHidden = !long
        fold.title = expanded ? tr("收起") : tr("展开")
        fold.image = Theme.symbol(expanded ? "chevron.up" : "chevron.down", fold.title, size: 10)
        fold.toolTip = expanded ? tr("只显示前几行释义") : tr("显示完整释义")
        fold.setAccessibilityLabel(expanded ? tr("收起释义") : tr("展开释义"))
        if expanded && long && fillsSpace {
            fixedHeight.isActive = false
            minimumHeight.constant = folded
            minimumHeight.isActive = true
            fillHeight.constant = folded
            fillHeight.isActive = true
            fillLimit.constant = contentHeight
            fillLimit.isActive = true
        } else {
            fillHeight.isActive = false
            fillLimit.isActive = false
            minimumHeight.isActive = false
            fixedHeight.constant = expanded && long ? min(contentHeight, Self.expandedCardHeight) : folded
            fixedHeight.isActive = true
        }
        guard reportedExtra != extraHeight || reportedFills != fills else { return }
        reportedExtra = extraHeight
        reportedFills = fills
        if deferNotice {
            DispatchQueue.main.async { [weak self] in self?.onLayout?() }
        } else {
            onLayout?()
        }
    }

    @objc private func toggleFold() {
        if let target = returnFocus?() { window?.makeFirstResponder(target) }
        expanded.toggle()
        updateHeight()
        if !expanded, let text = scroll.documentView as? NSTextView { text.scrollToBeginningOfDocument(nil) }
    }

    /// The 发音 menu follows the term's language: 美式 and 英式 for English, 日语 for Japanese.
    private func listVoices() {
        let voices = session.voices
        guard voices != listedVoices || session.language != listedLanguage else { return }
        let kept = languages.selectedItem?.representedObject as? String
        listedVoices = voices
        listedLanguage = session.language
        languages.removeAllItems()
        let name = ReadingLanguage.named(session.language).name
        languages.setAccessibilityLabel(tr("\(name)语音"))
        for code in voices {
            languages.addItem(withTitle: ReadingLanguage.voiceTitle(code))
            languages.lastItem?.representedObject = code
        }
        if voices.isEmpty {
            languages.addItem(withTitle: tr("无语音"))
            languages.toolTip = tr("这台 Mac 没有\(name)语音，可以在系统设置「辅助功能 › 朗读内容」里下载")
        } else {
            languages.toolTip = tr("\(name)发音")
        }
        if let kept, let index = voices.firstIndex(of: kept) { languages.selectItem(at: index) }
    }

    private func render() {
        let enabled = !session.term.isEmpty
        listVoices()
        var titles = enabled ? session.choices : [tr("本地词典")]
        // The sentence is in the box above; the menu offers its words.
        if session.isSentence, !titles.isEmpty { titles[0] = tr("选一个词查释义") }
        if terms.itemTitles != titles {
            terms.removeAllItems()
            terms.addItems(withTitles: titles)
        }
        if enabled { terms.selectItem(at: session.choices.firstIndex(of: session.term) ?? -1) }
        let idle = session.isIdleSentence
        scroll.isHidden = idle
        attribution.isHidden = idle
        terms.isEnabled = enabled && titles.count > 1
        source.stringValue = session.source
        copyTerm.isEnabled = enabled
        languages.isEnabled = enabled && !session.voices.isEmpty
        play.isEnabled = languages.isEnabled
        stop.isEnabled = languages.isEnabled
        tabs.isEnabled = enabled
        let etymology = enabled && tabs.selectedSegment == 1
        openEntry.isHidden = !etymology
        openEntry.isEnabled = etymology && session.etymologyEntries.contains { $0.link != nil }
        // A new word starts folded: expanding is about the entry on show, not a setting.
        if session.term != shownTerm {
            shownTerm = session.term
            expanded = false
        }
        if let text = scroll.documentView as? NSTextView {
            if etymology {
                setPlain(text, etymologyText())
                source.stringValue = session.etymologyEntries.map(\.source).joined(separator: " ＋ ")
            } else if session.source.isEmpty {
                setPlain(text, session.definition)
            } else {
                text.textStorage?.setAttributedString(DefinitionLayout.attributed(session.definition))
            }
            text.scrollToBeginningOfDocument(nil)
        }
        updateHeight()
        onRender?()
    }

    private func etymologyText() -> String {
        if session.definition == tr("正在查词…") { return session.definition }
        var parts: [String] = []
        let labelled = session.etymologyEntries.count > 1
        for entry in session.etymologyEntries {
            parts.append(labelled ? tr("【\(entry.source)】\n\(entry.text)") : entry.text)
        }
        if session.etymologyLoading { parts.append(tr("正在从维基词典查词源…")) }
        if !session.etymologyNote.isEmpty { parts.append(session.etymologyNote) }
        return parts.joined(separator: "\n\n")
    }

    @objc private func switchTab() {
        if let target = returnFocus?() { window?.makeFirstResponder(target) }
        session.showEtymology(tabs.selectedSegment == 1)
        render()
    }

    @objc private func openSourcePage() {
        guard let link = session.etymologyEntries.compactMap(\.link).first,
              link.scheme == "https", link.host == "en.wiktionary.org" else { return }
        NSWorkspace.shared.open(link)
    }

    @objc private func chooseTerm() {
        let index = terms.indexOfSelectedItem
        guard session.choices.indices.contains(index) else { return }
        if let target = returnFocus?() { window?.makeFirstResponder(target) }
        session.select(session.choices[index])
    }

    var canSpeak: Bool { !session.term.isEmpty && !session.voices.isEmpty }

    @objc func speak() {
        guard let language = languages.selectedItem?.representedObject as? String else { return }
        session.play(language)
    }

    @objc private func stopSpeech() { session.stop() }

    @objc private func copyQuery() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(session.term, forType: .string)
    }
}
