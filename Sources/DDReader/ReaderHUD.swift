import AppKit

/// Floating page / zoom capsule at the bottom of the reading canvas.
/// It is a sibling of the PDF view, so its clicks never start a lookup.
@MainActor
final class ReaderHUD: FloatingSurface {
    static let height: CGFloat = 32
    static let bottomMargin: CGFloat = 14

    let pageField = NSTextField()
    let totalLabel = NSTextField(labelWithString: "")
    let printedLabel = NSTextField(labelWithString: "")
    let scaleLabel = NSTextField(labelWithString: "")
    let smallerButton = IconButton(symbol: "minus", label: tr("缩小"))
    let largerButton = IconButton(symbol: "plus", label: tr("放大"))
    let fitButton = PillButton(title: tr("适合宽度"), target: nil, action: nil)
    let nightButton = IconButton(symbol: "moon", label: tr("把页面变暗"))

    private let fileLabel = NSTextField(labelWithString: tr("文件页"))
    private let divider = SurfaceView(fill: Theme.divider)
    private let stack = NSStackView()

    init() {
        super.init(material: .hudWindow, radius: Self.height / 2)
        for label in [fileLabel, totalLabel, printedLabel, scaleLabel] {
            label.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
            label.textColor = Theme.textSecondary
        }
        scaleLabel.textColor = .labelColor
        scaleLabel.alignment = .center
        printedLabel.lineBreakMode = .byTruncatingTail
        printedLabel.toolTip = tr("PDF 提供的印刷页标签，可能与文件页序号不同")
        printedLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        pageField.isBordered = false
        pageField.isBezeled = false
        pageField.drawsBackground = false
        pageField.usesSingleLineMode = true
        pageField.alignment = .center
        pageField.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        pageField.toolTip = tr("输入文件页序号并按回车跳转 ⌘G")
        pageField.setAccessibilityLabel(tr("页码"))
        let pageWell = SurfaceView(fill: Theme.insetSurface, radius: 6)
        pageWell.embed(pageField, insets: NSEdgeInsets(top: 2, left: 2, bottom: 2, right: 2))

        fitButton.tint = Theme.textSecondary
        fitButton.controlSize = .small
        fitButton.restyle()
        fitButton.contentTintColor = .labelColor
        fitButton.toolTip = tr("适合宽度")
        fitButton.setAccessibilityLabel(tr("适合宽度"))

        stack.setViews([fileLabel, pageWell, totalLabel, printedLabel, divider,
                        smallerButton, scaleLabel, largerButton, fitButton, nightButton], in: .leading)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            pageWell.widthAnchor.constraint(equalToConstant: 40),
            scaleLabel.widthAnchor.constraint(equalToConstant: 40),
            printedLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 106),
            divider.widthAnchor.constraint(equalToConstant: 1),
            divider.heightAnchor.constraint(equalToConstant: 14)
        ])
        showDimmed(false)
        isHidden = true
    }

    /// The button shows and says what a press will do.
    func showDimmed(_ dimmed: Bool) {
        let label = dimmed ? tr("换回白纸") : tr("把页面变暗")
        nightButton.image = Theme.symbol(dimmed ? "sun.max" : "moon", label)
        nightButton.toolTip = label + " ⇧⌘M"
        nightButton.setAccessibilityLabel(label)
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    /// Drops secondary text until the capsule fits, and returns its width.
    func width(fitting available: CGFloat) -> CGFloat {
        var width: CGFloat = 0
        for level in 0...3 {
            fileLabel.isHidden = level >= 1
            printedLabel.isHidden = level >= 1 || printedLabel.stringValue.isEmpty
            scaleLabel.isHidden = level >= 3
            fitButton.imagePosition = level >= 2 ? .imageOnly : .noImage
            if level >= 2 { fitButton.image = Theme.symbol("arrow.left.and.right", tr("适合宽度"), size: 11) }
            stack.layoutSubtreeIfNeeded()
            width = ceil(stack.fittingSize.width) + 24
            if width <= available { break }
        }
        return min(width, max(0, available))
    }
}
