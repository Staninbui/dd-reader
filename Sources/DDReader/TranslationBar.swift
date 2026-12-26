import AppKit

final class TranslationBar: NSStackView {
    let model: TranslationModel
    private let languages: TranslationLanguages
    private var source = ""
    /// The card asked for this translation by itself, so it stands at the top of the card.
    private(set) var automatic = false
    /// The row's text is already at the top of the card: only the heading and the button are left here.
    var leads: Bool { automatic }
    /// Put away with the rest of the details.
    var folded = false { didSet { if folded != oldValue { syncHidden() } } }
    var hasSource: Bool { !source.isEmpty }
    /// From which language into which the current selection goes.
    private(set) var pair = TranslationPair.englishToChinese
    /// The open book's language, for selections too short to tell on their own.
    var languageHint: (@MainActor () -> String?)?
    /// The terms the reader fixed for the open book, with any language they are translated into.
    var glossary: (@MainActor () -> [GlossaryTerm])?
    /// The language translations go into.
    var target: String { languages.target }
    private var terms: [GlossaryTerm] { (glossary?() ?? []).filter { $0.target == pair.target } }
    private let action = NSButton(title: tr("翻译选区"), target: nil, action: nil)
    private let label = NSTextField(labelWithString: tr("Apple 翻译 · 设备端"))
    private let scroll = NSTextView.scrollableTextView()
    var onLayout: (() -> Void)?
    var onTranslationChange: ((String?) -> Void)?
    var onStateChange: (() -> Void)?
    /// A view that stays in the window while this row is put away: the system's own download
    /// sheet, and translating on macOS 15, need one.
    weak var host: NSView? { didSet { service?.container = host ?? self } }
    private var service: AppleTranslator?
    var currentTranslatedText: String? {
        if case let .result(value) = model.state { return value }
        return nil
    }
    var extraHeight: CGFloat { isHidden ? 0 : (scroll.isHidden ? 44 : 122) }

    init(model: TranslationModel?, languages: TranslationLanguages = .shared) {
        let service = AppleTranslator()
        self.model = model ?? TranslationModel(service: service)
        self.languages = languages
        self.service = service
        super.init(frame: .zero)
        service.container = self
        orientation = .vertical
        alignment = .leading
        spacing = 4
        edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        action.controlSize = .small
        action.target = self
        action.action = #selector(performAction)
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = Theme.textSecondary
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let heading = NSStackView(views: [label, NSView(), action])
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        scroll.heightAnchor.constraint(equalToConstant: 72).isActive = true
        if let text = scroll.documentView as? NSTextView {
            text.font = .systemFont(ofSize: 14)
            text.isEditable = false
            text.isSelectable = false
            text.drawsBackground = false
            text.textContainer?.lineFragmentPadding = 0
            text.setAccessibilityLabel(tr("简体中文译文"))
        }
        for view in [heading, scroll] {
            addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: widthAnchor, constant: -16).isActive = true
        }
        self.model.onChange = { [weak self] in self?.render() }
        // A new target or fixed source applies to the selection on screen straight away.
        languages.addObserver { [weak self] in
            guard let self, self.hasSource else { return }
            self.show(self.source, automatic: self.automatic)
        }
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    override func draw(_ dirtyRect: NSRect) { Theme.drawInsetCard(in: bounds) }

    func show(_ text: String?, automatic: Bool = false) {
        source = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.automatic = automatic
        syncHidden()
        if hasSource { pair = languages.pair(for: source, hint: languageHint?()) }
        // 简中→简中 reads oddly: name only the language when there is nothing to translate.
        let names = self.names
        labels = [tr("Apple 翻译 · 设备端 · \(names)"), tr("Apple 翻译 · \(names)"), names]
        label.toolTip = labels[0]
        fitLabel()
        if let text = scroll.documentView as? NSTextView {
            text.setAccessibilityLabel(tr("\(pair.targetLanguage.name)译文"))
        }
        // Text already in the reader's language needs no translation.
        if automatic && hasSource && !pair.isIdentity { model.request(source, pair: pair, terms: terms) }
        else { model.clear() }
    }

    private func syncHidden() { isHidden = folded || !hasSource }

    /// Translates for the top of the card: what the button of the same name does down here.
    func lead() {
        guard hasSource, !pair.isIdentity else { return }
        automatic = true
        performAction()
    }

    /// 英→简中, or just the language when there is nothing to translate.
    var names: String { pair.isIdentity ? pair.sourceLanguage.name : pair.label }

    /// What the label says, shorter and shorter, for a narrow sidebar.
    private var labels: [String] = []

    override func layout() {
        fitLabel()
        super.layout()
    }

    private func fitLabel() {
        guard !labels.isEmpty, bounds.width > 0 else { return }
        // 16 is the inset of the row, and there is a gap on each side of the space between the two.
        let taken = action.isHidden ? 8 : ceil(action.intrinsicContentSize.width) + 16
        let words = FittingText.pick(labels, font: label.font ?? .systemFont(ofSize: 12), width: bounds.width - 16 - taken - 4)
        if label.stringValue != words { label.stringValue = words }
    }

    @objc private func performAction() {
        guard !pair.isIdentity else { return }
        switch model.state {
        case .checking, .preparing, .translating: model.clear()
        case .missing, .declined: model.request(source, pair: pair, download: true, terms: terms)
        default: model.request(source, pair: pair, terms: terms)
        }
    }

    /// The reader has to do something before there can be a translation.
    var isStuck: Bool {
        switch model.state {
        case .missing, .declined, .failed, .unsupported: true
        default: false
        }
    }

    /// The button's title and the text for the state it is in.
    var status: (title: String, message: String) {
        let title: String
        let message: String
        let from = pair.sourceLanguage.name, to = pair.targetLanguage.name
        switch model.state {
        case .idle where pair.isIdentity:
            (title, message) = ("", tr("原文是\(from)，不用翻译。要译成别的语言，可以在「查询 › 翻译成」里换。"))
        case .idle: (title, message) = (tr("翻译选区"), "")
        case .checking: (title, message) = (tr("取消"), tr("正在检查\(pair.label)语言包…"))
        case .preparing: (title, message) = (tr("取消"), tr("正在准备语言包，请按系统提示操作。"))
        case .translating: (title, message) = (tr("取消"), tr("正在设备上翻译…"))
        case .unsupported:
            (title, message) = (tr("重新检查"), tr("当前设备不支持\(from)到\(to)翻译。认错原文语言时，可以在「查询 › 原文语言」里固定。"))
        case .missing: (title, message) = (tr("下载语言包"), tr("尚未安装\(from)到\(to)的语言包。下载后可离线翻译。"))
        case .declined: (title, message) = (tr("下载语言包"), tr("语言包下载已取消或未完成，仍可继续查词。"))
        case .failed: (title, message) = (tr("重试"), tr("设备端翻译未完成，请检查语言包或调整选区。"))
        case .result(let value): (title, message) = (tr("重新翻译"), value)
        }
        return (title, message)
    }

    private func render() {
        let oldHeight = extraHeight
        let (title, message) = status
        action.title = title
        action.isHidden = title.isEmpty
        needsLayout = true
        scroll.isHidden = message.isEmpty || leads
        if let text = scroll.documentView as? NSTextView {
            text.string = message
            text.scrollToBeginningOfDocument(nil)
        }
        if oldHeight != extraHeight { onLayout?() }
        onTranslationChange?(currentTranslatedText)
        onStateChange?()
    }
}
