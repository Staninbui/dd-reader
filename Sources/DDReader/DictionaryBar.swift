import AppKit

@MainActor
final class DictionaryBar: NSStackView {
    private let session: DictionarySession
    private let terms = NSPopUpButton()
    private let source = NSTextField(labelWithString: "")
    private let languages = NSPopUpButton()
    private let play = IconButton(symbol: "speaker.wave.2.fill", label: "发音")
    private let stop = IconButton(symbol: "stop.fill", label: "停止")
    private let copyTerm = IconButton(symbol: "doc.on.doc", label: "复制查询词")
    private let tabs = NSSegmentedControl(labels: ["释义", "词源"], trackingMode: .selectOne, target: nil, action: nil)
    private let openEntry = IconButton(symbol: "safari", label: "在浏览器中打开词条")
    private let scroll = NSTextView.scrollableTextView()
    private weak var reader: Reader?
    /// Voice locales and language the 发音 menu currently lists.
    private var listedVoices: [String]?
    private var listedLanguage = ""

    init(reader: Reader, session: DictionarySession) {
        self.reader = reader
        self.session = session
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 3
        edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        terms.setAccessibilityLabel("词组与单词")
        terms.toolTip = "切换短语、单词或原形，不改变 PDF 选区"
        terms.target = self
        terms.action = #selector(chooseTerm)
        terms.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        terms.widthAnchor.constraint(greaterThanOrEqualToConstant: 80).isActive = true
        terms.widthAnchor.constraint(lessThanOrEqualToConstant: 260).isActive = true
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
        tabs.setAccessibilityLabel("释义或词源")
        tabs.toolTip = "在本地释义和词源之间切换"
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
        let attribution = NSStackView(views: [tabs, source, NSView(), openEntry, copyTerm])

        row.spacing = 6
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 38).isActive = true
        let preferred = scroll.heightAnchor.constraint(equalToConstant: 64)
        preferred.priority = .init(100)
        preferred.isActive = true
        if let text = scroll.documentView as? NSTextView {
            text.isEditable = false
            text.isSelectable = false
            text.drawsBackground = false
            text.textContainer?.lineFragmentPadding = 0
            text.font = .systemFont(ofSize: 13)
            text.setAccessibilityLabel("本地释义")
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

    /// The 发音 menu follows the term's language: 美式 and 英式 for English, 日语 for Japanese.
    private func listVoices() {
        let voices = session.voices
        guard voices != listedVoices || session.language != listedLanguage else { return }
        let kept = languages.selectedItem?.representedObject as? String
        listedVoices = voices
        listedLanguage = session.language
        languages.removeAllItems()
        let name = ReadingLanguage.named(session.language).name
        languages.setAccessibilityLabel(name + "语音")
        for code in voices {
            languages.addItem(withTitle: ReadingLanguage.voiceTitle(code))
            languages.lastItem?.representedObject = code
        }
        if voices.isEmpty {
            languages.addItem(withTitle: "无语音")
            languages.toolTip = "这台 Mac 没有\(name)语音，可以在系统设置「辅助功能 › 朗读内容」里下载"
        } else {
            languages.toolTip = name + "发音"
        }
        if let kept, let index = voices.firstIndex(of: kept) { languages.selectItem(at: index) }
    }

    private func render() {
        let enabled = !session.term.isEmpty
        listVoices()
        let titles = enabled ? session.choices : ["本地词典"]
        if terms.itemTitles != titles {
            terms.removeAllItems()
            terms.addItems(withTitles: titles)
        }
        if enabled { terms.selectItem(withTitle: session.term) }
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
        if let text = scroll.documentView as? NSTextView {
            if etymology {
                text.string = etymologyText()
                source.stringValue = session.etymologyEntries.map(\.source).joined(separator: " ＋ ")
            } else if let reader, reader.sentence != nil, let sentence = reader.previewResult?.query,
               sentence.contains(" "), session.source.isEmpty,
               reader.needsConfirmation || session.term == sentence {
                text.string = sentence
                source.stringValue = reader.needsConfirmation ? "候选范围" : "范围预览"
            } else {
                text.string = session.definition
            }
            text.scrollToBeginningOfDocument(nil)
        }
    }

    private func etymologyText() -> String {
        if session.definition == "正在查词…" { return session.definition }
        var parts: [String] = []
        let labelled = session.etymologyEntries.count > 1
        for entry in session.etymologyEntries {
            parts.append(labelled ? "【\(entry.source)】\n\(entry.text)" : entry.text)
        }
        if session.etymologyLoading { parts.append("正在从维基词典查词源…") }
        if !session.etymologyNote.isEmpty { parts.append(session.etymologyNote) }
        return parts.joined(separator: "\n\n")
    }

    @objc private func switchTab() {
        window?.makeFirstResponder(reader?.view)
        session.showEtymology(tabs.selectedSegment == 1)
        render()
    }

    @objc private func openSourcePage() {
        guard let link = session.etymologyEntries.compactMap(\.link).first,
              link.scheme == "https", link.host == "en.wiktionary.org" else { return }
        NSWorkspace.shared.open(link)
    }

    @objc private func chooseTerm() {
        guard let term = terms.titleOfSelectedItem else { return }
        window?.makeFirstResponder(reader?.view)
        session.select(term)
    }

    @objc private func speak() {
        guard let language = languages.selectedItem?.representedObject as? String else { return }
        session.play(language)
    }

    @objc private func stopSpeech() { session.stop() }

    @objc private func copyQuery() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(session.term, forType: .string)
    }
}
