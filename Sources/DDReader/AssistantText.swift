import AppKit

/// Read-only (or, on a card, editable) text that takes the height its words need. It never
/// opens an address: the only links in it are page and note marks, handled by the panel.
final class FlowTextView: NSTextView, NSTextViewDelegate {
    private let localUndo = UndoManager()
    /// Typing on a card must not mix with the window's undo of notes and highlights.
    override var undoManager: UndoManager? { localUndo }
    var onMark: ((AssistantMark) -> Void)?

    static func make(editable: Bool = false, label: String) -> FlowTextView {
        let view = FlowTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 20))
        // Asking for the layout manager keeps the text on TextKit 1, which measures itself.
        view.layoutManager?.allowsNonContiguousLayout = false
        view.drawsBackground = false
        view.isEditable = editable
        view.isSelectable = true
        view.isRichText = !editable
        view.allowsUndo = editable
        view.isAutomaticLinkDetectionEnabled = false
        view.isAutomaticDataDetectionEnabled = false
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.textContainerInset = editable ? NSSize(width: 4, height: 5) : .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.heightTracksTextView = false
        view.textContainer?.size = NSSize(width: 200, height: CGFloat.greatestFiniteMagnitude)
        view.linkTextAttributes = [.foregroundColor: Theme.statusBlue, .cursor: NSCursor.pointingHand]
        view.font = AssistantStyle.body
        view.textColor = .labelColor
        view.translatesAutoresizingMaskIntoConstraints = false
        view.setContentHuggingPriority(.required, for: .vertical)
        view.setContentCompressionResistancePriority(.required, for: .vertical)
        view.setAccessibilityLabel(label)
        view.delegate = view
        return view
    }

    func show(_ text: NSAttributedString) {
        textStorage?.setAttributedString(text)
        invalidateIntrinsicContentSize()
    }

    override var intrinsicContentSize: NSSize {
        guard let layoutManager, let textContainer, bounds.width > 20 else {
            return NSSize(width: NSView.noIntrinsicMetric, height: 18)
        }
        layoutManager.ensureLayout(for: textContainer)
        let height = max(16, ceil(layoutManager.usedRect(for: textContainer).height)) + textContainerInset.height * 2
        return NSSize(width: NSView.noIntrinsicMetric, height: height)
    }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = abs(newSize.width - frame.width) > 0.5
        super.setFrameSize(newSize)
        if widthChanged { invalidateIntrinsicContentSize() }
    }

    override func didChangeText() {
        super.didChangeText()
        invalidateIntrinsicContentSize()
    }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        if let mark = (link as? String).flatMap(AssistantMark.init(link:)) { onMark?(mark) }
        // Always handled: nothing in a reply is ever opened as an address.
        return true
    }
}

/// A mark in a reply that can be clicked.
enum AssistantMark: Equatable, Sendable {
    case page(Int)
    case note(String)

    var link: String {
        switch self {
        case let .page(number): "page:\(number)"
        case let .note(id): "note:\(id)"
        }
    }

    init?(link: String) {
        let parts = link.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        switch parts[0] {
        case "page":
            guard let number = Int(parts[1]) else { return nil }
            self = .page(number)
        case "note":
            self = .note(parts[1])
        default:
            return nil
        }
    }
}

/// Turns a reply into text with a few styles and clickable page marks.
@MainActor
enum AssistantStyle {
    static let body = NSFont.systemFont(ofSize: 13)
    static let small = NSFont.systemFont(ofSize: 11)

    /// `noteTitle` names what a note's number stands for when that is no ordinary note.
    static func reply(_ text: String, pageCount: Int, noteTitle: (String) -> String? = { _ in nil }) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let lines = AssistantMarkup.lines(text)
        for (index, line) in lines.enumerated() {
            let style = NSMutableParagraphStyle()
            style.lineSpacing = 2.5
            style.paragraphSpacing = 6
            var font = body
            var lead = ""
            switch line.kind {
            case .plain: break
            case .heading: font = .systemFont(ofSize: 13, weight: .semibold)
            case .bullet: lead = "•\t"
            case let .number(mark): lead = mark + "\t"
            }
            if !lead.isEmpty {
                let indent: CGFloat = lead.count > 2 ? 20 : 13
                style.headIndent = indent
                style.tabStops = [NSTextTab(textAlignment: .left, location: indent)]
                style.paragraphSpacing = 3
            }
            let base: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: style]
            out.append(NSAttributedString(string: lead, attributes: base))
            for span in line.spans { out.append(piece(span, base: base, pageCount: pageCount, noteTitle: noteTitle)) }
            if index < lines.count - 1 { out.append(NSAttributedString(string: "\n", attributes: base)) }
        }
        return out
    }

    private static func piece(_ span: AssistantMarkup.Span, base: [NSAttributedString.Key: Any],
                              pageCount: Int, noteTitle: (String) -> String?) -> NSAttributedString {
        var style = base
        switch span {
        case let .text(value):
            return NSAttributedString(string: value, attributes: style)
        case let .bold(value):
            style[.font] = NSFont.systemFont(ofSize: 13, weight: .semibold)
            return NSAttributedString(string: value, attributes: style)
        case let .code(value):
            style[.font] = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
            return NSAttributedString(string: value, attributes: style)
        case let .page(number):
            // A page the book does not have is shown, but leads nowhere.
            guard number >= 1, number <= pageCount else {
                // In the library there is no book to turn pages in.
                let words = pageCount == 0 ? tr("（第 \(number) 页）") : tr("（第 \(number) 页，书里没有这一页）")
                return NSAttributedString(string: words, attributes: style)
            }
            return mark(.page(number), tr("第 \(number) 页"), style)
        case let .note(id):
            return mark(.note(id), noteTitle(id) ?? tr("你的笔记"), style)
        }
    }

    private static func mark(_ mark: AssistantMark, _ title: String, _ base: [NSAttributedString.Key: Any]) -> NSAttributedString {
        var style = base
        style[.font] = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        style[.link] = mark.link
        style[.backgroundColor] = Theme.statusBlue.withAlphaComponent(0.12)
        // Narrow spaces keep the tinted ground off the neighbouring words. They do not break either,
        // or a piece of the ground would stay behind on the line above; the line may end before them.
        let out = NSMutableAttributedString(string: "\u{200B}", attributes: base)
        out.append(NSAttributedString(string: "\u{202F}\(unbroken(title))\u{202F}", attributes: style))
        return out
    }

    /// The same words, but a line never ends inside them: a mark split over two lines reads as two.
    static func unbroken(_ title: String) -> String {
        var out = ""
        for letter in title {
            if letter == " " {
                out.append("\u{00A0}")
            } else {
                if let last = out.last, last != "\u{00A0}" { out.append("\u{2060}") }
                out.append(letter)
            }
        }
        return out
    }

    static func plain(_ text: String, font: NSFont = body, color: NSColor = .labelColor) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 2
        return NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
    }

    static func label(_ text: String, color: NSColor = Theme.textSecondary, font: NSFont = small) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = font
        label.textColor = color
        label.isSelectable = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }
}

/// A capsule button that runs a closure.
final class AssistantPill: PillButton {
    private var handler: (() -> Void)?

    static func make(_ title: String, tint: NSColor = Theme.statusBlue, prominent: Bool = false, symbol: String? = nil,
                     _ handler: @escaping () -> Void) -> AssistantPill {
        let button = AssistantPill(title: title, target: nil, action: nil)
        button.controlSize = .small
        button.handler = handler
        button.target = button
        button.action = #selector(run)
        button.tint = tint
        button.prominent = prominent
        button.restyle(symbol: symbol)
        button.setAccessibilityLabel(title)
        return button
    }

    @objc private func run() { handler?() }
}

/// 第 4 页, 整篇, 我的笔记: what the assistant may see, each switched by a click.
final class AssistantChip: NSButton {
    private var handler: ((Bool) -> Void)?

    static func make(_ title: String, on: Bool, tip: String, _ handler: @escaping (Bool) -> Void) -> AssistantChip {
        let chip = AssistantChip(title: title, target: nil, action: nil)
        chip.setButtonType(.pushOnPushOff)
        chip.isBordered = false
        chip.bezelStyle = .regularSquare
        chip.controlSize = .small
        chip.font = .systemFont(ofSize: 11)
        chip.cell?.lineBreakMode = .byTruncatingTail
        chip.handler = handler
        chip.target = chip
        chip.action = #selector(flip)
        chip.toolTip = tip
        chip.state = on ? .on : .off
        chip.contentTintColor = on ? Theme.statusBlue : Theme.textSecondary
        chip.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        return chip
    }

    @objc private func flip() {
        contentTintColor = state == .on ? Theme.statusBlue : Theme.textSecondary
        needsDisplay = true
        handler?(state == .on)
    }

    override var intrinsicContentSize: NSSize {
        let size = super.intrinsicContentSize
        return NSSize(width: size.width + 14, height: max(20, size.height + 4))
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        if state == .on {
            Theme.statusBlue.withAlphaComponent(0.12).setFill()
            path.fill()
        }
        (state == .on ? Theme.statusBlue.withAlphaComponent(0.35) : Theme.cardBorder).setStroke()
        path.stroke()
        super.draw(dirtyRect)
    }
}

/// The box the reader types in. Enter sends, ⇧ Enter starts a new line, Esc returns to the page.
final class AssistantInputView: NSTextView {
    private let localUndo = UndoManager()
    override var undoManager: UndoManager? { localUndo }
    var onSubmit: (() -> Void)?
    var onCancel: (() -> Void)?
    var onEdit: (() -> Void)?
    var onFocus: ((Bool) -> Void)?
    /// The same hint in shorter and shorter words; the first that fits the box is drawn.
    var placeholders: [String] = [] { didSet { needsDisplay = true } }

    override func keyDown(with event: NSEvent) {
        // Enter and Esc belong to the input method while it is composing.
        guard !hasMarkedText() else {
            super.keyDown(with: event)
            return
        }
        switch event.keyCode {
        case 36, 76:
            if event.modifierFlags.contains(.shift) || event.modifierFlags.contains(.option) {
                insertNewlineIgnoringFieldEditor(nil)
            } else {
                onSubmit?()
            }
        case 53:
            onCancel?()
        default:
            super.keyDown(with: event)
        }
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onFocus?(true) }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { onFocus?(false) }
        return accepted
    }

    override func didChangeText() {
        super.didChangeText()
        needsDisplay = true
        onEdit?()
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !hasMarkedText() else { return }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font ?? AssistantStyle.body, .foregroundColor: NSColor.placeholderTextColor
        ]
        let origin = textContainerOrigin
        let padding = textContainer?.lineFragmentPadding ?? 0
        let area = NSRect(x: origin.x + padding, y: origin.y, width: max(0, bounds.width - 2 * (origin.x + padding)),
                          height: bounds.height)
        let hint = FittingText.pick(placeholders, font: font ?? AssistantStyle.body, width: area.width)
        (hint as NSString).draw(with: area, options: [.usesLineFragmentOrigin], attributes: attributes)
    }
}
