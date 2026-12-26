import AppKit

/// The answer at the top of the lookup card: a sentence's translation, or the first line or two
/// of a word's entry. It is enough to go on reading; everything else opens with 详情.
@MainActor
final class LookupLead: NSStackView {
    struct Content: Equatable {
        /// How the reader fixed the word for this book. It comes first.
        var fixed = ""
        var translation = ""
        var gloss = ""
        /// What is going on, or why there is no answer.
        var note = ""
        /// The button under the note; empty without one.
        var action = ""
        var isEmpty: Bool { self == Content() }
    }

    /// A translation longer than this ends in “…” until the details are open.
    static let foldedLines = 8
    static let glossLines = 2

    private let fixed = LookupLead.label(size: 14, color: .labelColor)
    private let translation = LookupLead.label(size: 14, color: .labelColor)
    private let gloss = LookupLead.label(size: 13, color: .labelColor)
    private let note = LookupLead.label(size: 12, color: Theme.textSecondary)
    private let action = NSButton(title: "", target: nil, action: nil)
    private(set) var content = Content()
    private var width: CGFloat = 336
    var onAction: (() -> Void)?
    /// Shows the whole translation. Set while the details are open.
    var expanded = false { didSet { if expanded != oldValue { measure() } } }
    /// Part of the translation is left out.
    private(set) var isCut = false

    var translatedText: String { content.translation }

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 4
        gloss.maximumNumberOfLines = Self.glossLines
        gloss.cell?.truncatesLastVisibleLine = true
        translation.cell?.truncatesLastVisibleLine = true
        action.controlSize = .small
        action.target = self
        action.action = #selector(act)
        for view in [fixed, translation, gloss, note, action] as [NSView] {
            view.isHidden = true
            addArrangedSubview(view)
        }
        for label in [fixed, translation, gloss, note] {
            label.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        }
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    private static func label(size: CGFloat, color: NSColor) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: "")
        label.font = .systemFont(ofSize: size)
        label.textColor = color
        // Clicks and Esc belong to the page.
        label.isSelectable = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    func show(_ new: Content) {
        guard new != content else { return }
        content = new
        fixed.stringValue = new.fixed
        translation.stringValue = new.translation
        gloss.stringValue = new.gloss
        note.stringValue = new.note
        action.title = new.action
        fixed.isHidden = new.fixed.isEmpty
        translation.isHidden = new.translation.isEmpty
        gloss.isHidden = new.gloss.isEmpty
        note.isHidden = new.note.isEmpty
        action.isHidden = new.action.isEmpty
        measure()
    }

    func fit(width new: CGFloat) {
        guard abs(new - width) > 0.5 else { return }
        width = new
        measure()
    }

    private func measure() {
        for label in [fixed, translation, gloss, note] { label.preferredMaxLayoutWidth = width }
        translation.maximumNumberOfLines = 0
        translation.invalidateIntrinsicContentSize()
        let whole = translation.intrinsicContentSize.height
        translation.maximumNumberOfLines = expanded ? 0 : Self.foldedLines
        translation.invalidateIntrinsicContentSize()
        isCut = !translation.isHidden && whole > translation.intrinsicContentSize.height + 1
    }

    /// What it takes at the width it was fitted to.
    var height: CGFloat {
        let shown = ([fixed, translation, gloss, note, action] as [NSView]).filter { !$0.isHidden }
        guard !shown.isEmpty else { return 0 }
        return shown.reduce(0) { $0 + ceil($1.intrinsicContentSize.height) } + spacing * CGFloat(shown.count - 1)
    }

    @objc private func act() { onAction?() }
}
