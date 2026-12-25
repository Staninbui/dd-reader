import AppKit

/// The AI explanation row in the lookup panel. Hidden while the feature is off.
/// It shows what would be sent before anything is sent, and labels the answer
/// with the model and host so it is never confused with the dictionary.
@MainActor
final class AIExplainBar: NSStackView {
    let model: AIExplainModel
    private let action = NSButton(title: tr("AI 解释"), target: nil, action: nil)
    private let more = NSButton(title: tr("接着问"), target: nil, action: nil)
    private let label = NSTextField(labelWithString: tr("AI 解释"))
    private let scroll = NSTextView.scrollableTextView()
    private lazy var scrollHeight = scroll.heightAnchor.constraint(equalToConstant: Self.noteHeight)
    var onLayout: (() -> Void)?
    /// Put away with the rest of the details.
    var folded = false { didSet { if folded != oldValue { render() } } }
    /// Takes the selection and its explanation to DD助手. Set by the app; without it there is no button.
    var onContinue: ((ExplainRequest, String) -> Void)? { didSet { render() } }
    var extraHeight: CGFloat { isHidden ? 0 : (scroll.isHidden ? 44 : scrollHeight.constant + 50) }

    /// Notes and errors are short; an answer gets room to read without scrolling at once.
    static let noteHeight: CGFloat = 64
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
        model.prepare(request)
        render()
    }

    @objc private func performAction() {
        switch model.state {
        case .off: break
        case .needsSetup: NSApp.sendAction(Selector(("openAISettings:")), to: nil, from: self)
        case .explaining: model.cancel()
        case .ready, .result, .failed: model.explain()
        }
    }

    @objc private func continueAsking() {
        guard case let .result(text) = model.state, let request = model.request else { return }
        onContinue?(request, text)
    }

    private func render() {
        let oldHeight = extraHeight
        let service = model.serviceLabel
        var title = tr("AI 解释")
        var message = ""
        var heading = service.isEmpty ? tr("AI 解释") : tr("AI 解释 · \(service)")
        switch model.state {
        case .off:
            break
        case let .needsSetup(reason):
            title = tr("设置…")
            message = reason
        case .ready:
            if let request = model.request {
                message = model.isLocal
                    ? tr("会把选中文字和前后少量原文（约 \(request.characterCount) 字）交给本机模型，不出本机，不收费。")
                    : tr("点「AI 解释」后，会把选中文字和同页前后少量原文（共约 \(request.characterCount) 字）发送到 \(model.host)，按服务商价格计费。"
                        + "不会发送文件名、路径、笔记或其他页面。")
            }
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
        isHidden = folded || model.state == .off || model.request == nil
        label.stringValue = heading
        label.toolTip = heading
        action.title = title
        if case .result = model.state { more.isHidden = onContinue == nil } else { more.isHidden = true }
        action.toolTip = model.request.map(Self.preview)
        scroll.isHidden = message.isEmpty
        if let text = scroll.documentView as? NSTextView {
            text.string = message
            text.scrollToBeginningOfDocument(nil)
        }
        fitNote()
        if oldHeight != extraHeight { onLayout?() }
    }

    /// Answers get room to read; notes and errors take only the lines they need.
    private func fitNote() {
        measuredWidth = scroll.contentSize.width
        if case .result = model.state {
            scrollHeight.constant = Self.answerHeight
        } else if let height = scroll.wrappedTextHeight() {
            scrollHeight.constant = min(max(height, 18), Self.noteHeight)
        } else {
            scrollHeight.constant = Self.noteHeight
        }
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
        return lines.joined(separator: "\n\n")
    }
}
