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
    private let scroll = NSTextView.scrollableTextView()
    private weak var reader: Reader?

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
        languages.setAccessibilityLabel("英语语音")
        for code in session.voices {
            languages.addItem(withTitle: ["en-US":"美式", "en-GB":"英式"][code] ?? code)
            languages.lastItem?.representedObject = code
        }
        if session.voices.isEmpty { languages.addItem(withTitle: "无语音") }
        languages.target = self
        languages.action = #selector(stopSpeech)
        play.target = self
        play.action = #selector(speak)
        stop.target = self
        stop.action = #selector(stopSpeech)
        copyTerm.target = self
        copyTerm.action = #selector(copyQuery)
        source.textColor = .secondaryLabelColor
        source.font = .systemFont(ofSize: 12)
        source.lineBreakMode = .byTruncatingTail
        source.setContentCompressionResistancePriority(.init(240), for: .horizontal)
        for control in [terms, languages] { control.controlSize = .small }
        let row = NSStackView(views: [terms, languages, play, stop])
        let attribution = NSStackView(views: [source, NSView(), copyTerm])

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

    private func render() {
        let enabled = !session.term.isEmpty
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
        if let text = scroll.documentView as? NSTextView {
            if let reader, reader.sentence != nil, let sentence = reader.previewResult?.query,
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
