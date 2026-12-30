import AppKit

/// The answer of 问 AI in the lookup card. It comes up when the reader presses that button, says
/// what is missing when nothing can be asked yet, and labels the answer with the model and host
/// so it is never confused with the dictionary.
@MainActor
final class AIExplainBar: NSStackView {
    let model: AIExplainModel
    private let action = NSButton(title: tr("问 AI", "按钮"), target: nil, action: nil)
    private let more = NSButton(title: tr("接着问"), target: nil, action: nil)
    private let label = NSTextField(labelWithString: tr("AI 解释"))
    private let scroll = NSTextView.scrollableTextView()
    private lazy var scrollHeight = scroll.heightAnchor.constraint(equalToConstant: Self.noteHeight)
    var onLayout: (() -> Void)?
    /// 问 AI was pressed for this selection.
    private(set) var asked = false
    /// Asks the reader to allow a cloud service. True when it is allowed now. Set by the app.
    var onAskConsent: (() -> Bool)?
    /// Opens the place where a model is picked or a key is entered. Set by the app.
    var onSetUp: (() -> Void)?
    /// What the button would send, or what it needs first, may have changed.
    var onTip: ((String) -> Void)?
    /// Takes the selection and its explanation to DD助手. Set by the app; without it there is no button.
    var onContinue: ((ExplainRequest, String) -> Void)? { didSet { render() } }
    var extraHeight: CGFloat { isHidden ? 0 : (scroll.isHidden ? 44 : scrollHeight.constant + 50) }

    /// Notes and errors are short; an answer gets room to read without scrolling at once.
    static let noteHeight: CGFloat = 64
    /// A longer answer scrolls.
    static let answerHeight: CGFloat = 240

    init(model: AIExplainModel?) {
        self.model = model ?? AIExplainModel()
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 4
        edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        action.controlSize = .small
        action.target = self
        action.action = #selector(performAction)
        more.controlSize = .small
        more.target = self
        more.action = #selector(continueAsking)
        more.toolTip = tr("在DD助手里接着问这段")
        more.isHidden = true
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = Theme.textSecondary
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let heading = NSStackView(views: [label, NSView(), more, action])
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        // Keep the scroller visible so a long answer reads as scrollable, not cut off.
        scroll.autohidesScrollers = false
        scroll.scrollerStyle = .legacy
        scrollHeight.isActive = true
        if let text = scroll.documentView as? NSTextView {
            text.font = .systemFont(ofSize: 13)
            text.isEditable = false
            // Selectable so the reader can copy a useful explanation.
            text.isSelectable = true
            text.drawsBackground = false
            text.textContainer?.lineFragmentPadding = 0
            text.setAccessibilityLabel(tr("AI 解释"))
        }
        for view in [heading, scroll] {
            addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: widthAnchor, constant: -16).isActive = true
        }
        self.model.onChange = { [weak self] in self?.render() }
        render()
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    override func draw(_ dirtyRect: NSRect) { Theme.drawInsetCard(in: bounds) }

    func show(_ request: ExplainRequest?) {
        if !samePassage(request, model.request) { asked = false }
        model.prepare(request)
        render()
    }

    private func samePassage(_ a: ExplainRequest?, _ b: ExplainRequest?) -> Bool {
        switch (a, b) {
        case (nil, nil): true
        case let (lhs?, rhs?): lhs.samePassage(as: rhs)
        default: false
        }
    }

    /// 问 AI: explains the selection at once. An answer that is already there stays, so pressing
    /// the button twice does not pay twice.
    func ask() {
        guard model.request != nil else { return }
        asked = true
        switch model.state {
        case .explaining, .result: render()
        case .needsSetup, .needsConsent, .ready, .failed: explain()
        }
    }

    private func explain() {
        let request = model.request
        model.explain()
        if model.state == .needsConsent {
            if onAskConsent?() == true, samePassage(model.request, request) {
                model.explain()
            } else {
                asked = false
            }
        }
        render()
    }

    @objc private func performAction() {
        switch model.state {
        case .needsSetup:
            if let onSetUp { onSetUp() } else { NSApp.sendAction(Selector(("openAISettings:")), to: nil, from: self) }
        case .explaining: model.cancel()
        case .needsConsent, .ready, .result, .failed: explain()
        }
    }

    @objc private func continueAsking() {
        guard case let .result(text) = model.state, let request = model.request else { return }
        onContinue?(request, text)
    }

    private func render() {
        let oldHeight = extraHeight
        let service = model.serviceLabel
        var title = tr("问 AI", "按钮")
        var message = ""
        var heading = service.isEmpty ? tr("AI 解释") : tr("AI 解释 · \(service)")
        switch model.state {
        case let .needsSetup(reason):
            title = tr("去设置…")
            message = reason
        case .needsConsent, .ready:
            message = whatIsSent
        case .explaining:
            title = tr("取消")
            message = model.isLocal ? tr("本机模型正在生成…第一次使用时要先把模型载入内存，可能要等几十秒。")
                : tr("正在等待 \(model.host) 回复…")
        case let .result(text):
            title = tr("重新解释")
            heading += tr(" · 可能出错，请对照原文")
            message = text
        case let .failed(reason):
            title = tr("重试")
            message = reason
        }
        // Withdrawing the yes puts the row away; the button stays and asks again.
        isHidden = !asked || model.state == .needsConsent || model.request == nil
        label.stringValue = heading
        label.toolTip = heading
        action.title = title
        if case .result = model.state { more.isHidden = onContinue == nil } else { more.isHidden = true }
        action.toolTip = model.request.map(Self.preview)
        scroll.isHidden = message.isEmpty
        if let text = scroll.documentView as? NSTextView, text.string != message {
            text.string = message
            text.scrollToBeginningOfDocument(nil)
        }
        fitNote()
        onTip?(tip)
        if oldHeight != extraHeight { onLayout?() }
    }

    /// How much goes where, for the note and for the tooltip of 问 AI.
    private var whatIsSent: String {
        guard let request = model.request else { return "" }
        if request.glossary.isEmpty {
            return model.isLocal
                ? tr("会把选中文字和前后少量原文（约 \(request.characterCount) 字）交给本机模型，不出本机，不收费。")
                : tr("会把选中文字和同页前后少量原文（共约 \(request.characterCount) 字）发送到 \(model.host)，按服务商价格计费。不会发送文件名、路径、笔记或其他页面。")
        }
        return model.isLocal
            ? tr("会把选中文字、前后少量原文和 \(request.glossary.count) 条术语（约 \(request.characterCount) 字）交给本机模型，不出本机，不收费。")
            : tr("会把选中文字、同页前后少量原文和 \(request.glossary.count) 条术语（共约 \(request.characterCount) 字）发送到 \(model.host)，按服务商价格计费。不会发送文件名、路径、笔记或其他页面。")
    }

    /// Everything that would be sent can be read here before the button is pressed.
    private var tip: String {
        let lead = tr("让 AI 结合上下文解释选中的文字。右键可以带去问DD助手或读书精灵。")
        guard let request = model.request else { return lead }
        if case let .needsSetup(reason) = model.state { return lead + "\n\n" + reason }
        return [lead, whatIsSent, Self.preview(request)].joined(separator: "\n\n")
    }

    /// An answer gets room to read, notes and errors a few lines, and neither more than it needs.
    private func fitNote() {
        measuredWidth = scroll.contentSize.width
        let most: CGFloat = if case .result = model.state { Self.answerHeight } else { Self.noteHeight }
        scrollHeight.constant = min(max(scroll.wrappedTextHeight() ?? most, 18), most)
    }

    private var measuredWidth: CGFloat = 0

    override func layout() {
        super.layout()
        guard abs(scroll.contentSize.width - measuredWidth) > 0.5 else { return }
        let oldHeight = extraHeight
        fitNote()
        if oldHeight != extraHeight {
            DispatchQueue.main.async { [weak self] in self?.onLayout?() }
        }
    }

    /// Exactly the material that would be sent, for the button's tooltip.
    nonisolated static func preview(_ request: ExplainRequest) -> String {
        var lines: [String] = []
        if !request.before.isEmpty { lines.append(tr("上文：…\(request.before)")) }
        lines.append(tr("选中：\(request.selection)"))
        if !request.after.isEmpty { lines.append(tr("下文：\(request.after)…")) }
        if !request.glossary.isEmpty { lines.append(tr("术语：\(Glossary.previewList(request.glossary))")) }
        return lines.joined(separator: "\n\n")
    }
}
