import AppKit

final class TranslationBar: NSStackView {
    let model: TranslationModel
    private var source = ""
    private let action = NSButton(title: "翻译选区", target: nil, action: nil)
    private let label = NSTextField(labelWithString: "Apple 翻译 · 设备端")
    private let scroll = NSTextView.scrollableTextView()
    var onLayout: (() -> Void)?
    var onTranslationChange: ((String?) -> Void)?
    var currentTranslatedText: String? {
        if case let .result(value) = model.state { return value }
        return nil
    }
    var extraHeight: CGFloat { isHidden ? 0 : (scroll.isHidden ? 44 : 122) }

    init(model: TranslationModel?) {
        let service = AppleTranslator()
        self.model = model ?? TranslationModel(service: service)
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
        label.textColor = .secondaryLabelColor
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
            text.setAccessibilityLabel("简体中文译文")
        }
        for view in [heading, scroll] {
            addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: widthAnchor, constant: -16).isActive = true
        }
        self.model.onChange = { [weak self] in self?.render() }
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    override func draw(_ dirtyRect: NSRect) { Theme.drawInsetCard(in: bounds) }

    func show(_ text: String?, automatic: Bool = false) {
        source = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        isHidden = source.isEmpty
        if automatic && !isHidden { model.request(source) }
        else { model.clear() }
    }

    @objc private func performAction() {
        switch model.state {
        case .checking, .preparing, .translating: model.clear()
        case .missing, .declined: model.request(source, download: true)
        default: model.request(source)
        }
    }

    private func render() {
        let oldHeight = extraHeight
        let title: String
        let message: String
        switch model.state {
        case .idle: (title, message) = ("翻译选区", "")
        case .checking: (title, message) = ("取消", "正在检查英译简中语言包…")
        case .preparing: (title, message) = ("取消", "正在准备语言包，请按系统提示操作。")
        case .translating: (title, message) = ("取消", "正在设备上翻译…")
        case .unsupported: (title, message) = ("重新检查", "当前设备不支持英语到简体中文翻译。")
        case .missing: (title, message) = ("下载语言包", "尚未安装英译简中语言包。下载后可离线翻译。")
        case .declined: (title, message) = ("下载语言包", "语言包下载已取消或未完成，仍可继续查词。")
        case .failed: (title, message) = ("重试", "设备端翻译未完成，请检查语言包或调整选区。")
        case .result(let value): (title, message) = ("重新翻译", value)
        }
        action.title = title
        scroll.isHidden = message.isEmpty
        if let text = scroll.documentView as? NSTextView {
            text.string = message
            text.scrollToBeginningOfDocument(nil)
        }
        if oldHeight != extraHeight { onLayout?() }
        onTranslationChange?(currentTranslatedText)
    }
}
