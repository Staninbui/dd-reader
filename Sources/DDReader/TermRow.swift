import AppKit

/// 本书译法 in the details of the lookup card: one box that fixes how the word is translated in the
/// open book. Return keeps what was typed, Esc puts back what was there, an emptied box takes the
/// term out of the glossary.
@MainActor
final class TermRow: NSStackView, NSTextFieldDelegate {
    static let height: CGFloat = 24

    private let label = NSTextField(labelWithString: tr("本书译法"))
    let field = NSTextField()
    private let list = IconButton(symbol: "list.bullet.rectangle", label: tr("打开本书术语表"))
    /// The term on show, and what is kept for it.
    private(set) var term = ""
    private var saved = ""
    var onSave: ((String, String) -> Void)?
    /// The page gets the keyboard back.
    var onLeave: (() -> Void)?
    var onOpen: (() -> Void)? { didSet { list.isHidden = onOpen == nil } }

    init() {
        super.init(frame: .zero)
        orientation = .horizontal
        spacing = 6
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = Theme.textSecondary
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        field.usesSingleLineMode = true
        field.font = .systemFont(ofSize: 13)
        field.placeholderString = tr("写下固定的译法，按回车")
        field.setAccessibilityLabel(tr("这个词在本书里的译法"))
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.delegate = self
        list.target = self
        list.action = #selector(open)
        list.isHidden = true
        for view in [label, field, list] as [NSView] { addArrangedSubview(view) }
        heightAnchor.constraint(equalToConstant: Self.height).isActive = true
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    var isEditing: Bool { field.currentEditor() != nil }

    /// What is being typed stays while the row is only refreshed.
    func show(_ new: String, translation: String) {
        if new != term { keep() }
        let isSame = new == term
        term = new
        let before = saved
        saved = translation
        if !isSame || !isEditing || field.stringValue == before { field.stringValue = translation }
    }

    func clear() {
        keep()
        term = ""
        saved = ""
        field.stringValue = ""
    }

    /// Saves what was typed for the term it was typed for.
    private func keep() {
        let text = Glossary.oneLine(field.stringValue)
        guard !term.isEmpty, text != saved else { return }
        saved = text
        onSave?(term, text)
    }

    func controlTextDidEndEditing(_ notification: Notification) { keep() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            keep()
            onLeave?()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            field.stringValue = saved
            onLeave?()
            return true
        default:
            return false
        }
    }

    @objc private func open() {
        keep()
        onOpen?()
    }
}
