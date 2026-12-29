import AppKit
import PDFKit

enum PaneSide: Equatable, Sendable {
    case left
    case right

    var opposite: PaneSide {
        self == .left ? .right : .left
    }
}

/// Compact 26pt bar shown above each ReadingView only while side-by-side split is active.
@MainActor
final class PaneHeaderBar: NSView {
    static let height: CGFloat = 26

    var isActive = false { didSet { if isActive != oldValue { refreshAppearance() } } }
    var onToggleColumn: (() -> Void)?
    var onClose: (() -> Void)?
    var onActivate: (() -> Void)?

    private let accentStrip = SurfaceView(fill: Theme.divider)
    private let bottomDivider = SurfaceView(fill: Theme.divider)
    private let titleLabel = NSTextField(labelWithString: tr("未打开文档"))
    let columnButton = IconButton(symbol: "rectangle.split.2x1", label: tr("按栏阅读"))
    let closeButton = IconButton(symbol: "xmark", label: tr("关闭这一边"))
    private var columnActive = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        titleLabel.lineBreakMode = .byTruncatingMiddle
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        columnButton.target = self
        columnButton.action = #selector(columnClicked)
        columnButton.toolTip = tr("按栏阅读")
        columnButton.setAccessibilityLabel(tr("按栏阅读"))

        closeButton.target = self
        closeButton.action = #selector(closeClicked)
        closeButton.toolTip = tr("关闭这一边")
        closeButton.setAccessibilityLabel(tr("关闭这一边"))

        for view in [accentStrip, bottomDivider, titleLabel, columnButton, closeButton] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            accentStrip.topAnchor.constraint(equalTo: topAnchor),
            accentStrip.leadingAnchor.constraint(equalTo: leadingAnchor),
            accentStrip.trailingAnchor.constraint(equalTo: trailingAnchor),
            accentStrip.heightAnchor.constraint(equalToConstant: 2),

            bottomDivider.bottomAnchor.constraint(equalTo: bottomAnchor),
            bottomDivider.leadingAnchor.constraint(equalTo: leadingAnchor),
            bottomDivider.trailingAnchor.constraint(equalTo: trailingAnchor),
            bottomDivider.heightAnchor.constraint(equalToConstant: 1),

            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: columnButton.leadingAnchor, constant: -6),

            columnButton.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor, constant: -4),
            columnButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            columnButton.widthAnchor.constraint(equalToConstant: 22),
            columnButton.heightAnchor.constraint(equalToConstant: 22),

            closeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            closeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 22),
            closeButton.heightAnchor.constraint(equalToConstant: 22)
        ])
        refreshAppearance()
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = (isActive ? Theme.chrome : Theme.canvas).cgColor
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearance()
    }

    override func mouseDown(with event: NSEvent) {
        onActivate?()
    }

    func update(title: String, columnActive: Bool) {
        if titleLabel.stringValue != title {
            titleLabel.stringValue = title
            titleLabel.toolTip = title
        }
        self.columnActive = columnActive
        refreshAppearance()
    }

    private func refreshAppearance() {
        accentStrip.fill = isActive ? .controlAccentColor : Theme.divider
        titleLabel.font = .systemFont(ofSize: 11.5, weight: isActive ? .semibold : .regular)
        titleLabel.textColor = isActive ? .labelColor : .secondaryLabelColor
        columnButton.contentTintColor = columnActive ? .controlAccentColor : Theme.textSecondary
        needsDisplay = true
    }

    @objc private func columnClicked() {
        onActivate?()
        onToggleColumn?()
    }

    @objc private func closeClicked() {
        onClose?()
    }
}

/// One side of the reading canvas. In single-pane mode only `primaryPane` exists (`undoManager == nil`,
/// `headerBar == nil`, `container == nil`).
@MainActor
final class ReadingPane {
    var side: PaneSide
    let reader: Reader
    let searchBar: SearchBar
    var hud: ReaderHUD?
    var references: ReferencePreview!
    let opening: BookOpening
    var undoManager: UndoManager?
    weak var clip: NSClipView?
    var headerBar: PaneHeaderBar?
    var container: NSView?
    var returnPosition: (original: CGPoint, pinned: CGRect, size: CGSize, scale: CGFloat)?
    weak var pinnedDocument: PDFDocument?
    var suppressFloatingCardForSearch = false

    init(side: PaneSide, reader: Reader, searchBar: SearchBar, references: ReferencePreview? = nil,
         undoManager: UndoManager? = nil) {
        self.side = side
        self.reader = reader
        self.searchBar = searchBar
        self.references = references
        self.opening = BookOpening(fingerprints: reader.fingerprints)
        self.undoManager = undoManager
        reader.view.paneUndoManager = undoManager
    }

    func headerTitle() -> String {
        if reader.currentURL != nil || reader.view.document != nil {
            return reader.currentDisplayName
        }
        return tr("未打开文档")
    }

    func refreshHeader() {
        headerBar?.update(title: headerTitle(), columnActive: reader.columns.position != nil)
    }
}

/// 7pt-wide hit target centered over the 1pt split divider so dragging works smoothly above both PDFViews.
@MainActor
final class SplitDividerResizer: NSView {
    static let width: CGFloat = 7
    var onStart: (() -> Void)?
    /// Horizontal delta in window points (positive = right).
    var onDrag: ((CGFloat) -> Void)?
    var onEnd: (() -> Void)?
    private var startX: CGFloat?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        toolTip = tr("拖动改变宽度")
        setAccessibilityElement(true)
        setAccessibilityRole(.splitter)
        setAccessibilityLabel(tr("左右并排阅读"))
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }

    override func mouseDown(with event: NSEvent) {
        startX = event.locationInWindow.x
        onStart?()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let startX else { return }
        onDrag?(event.locationInWindow.x - startX)
    }

    override func mouseUp(with event: NSEvent) {
        guard startX != nil else { return }
        startX = nil
        onEnd?()
    }
}
