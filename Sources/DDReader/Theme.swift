import AppKit

/// Visual tokens for the "warm paper / graphite" appearance. Colors are dynamic and
/// resolve at draw time, so views follow the system Light / Dark switch.
enum Theme {
    static func hex(_ value: UInt32, _ alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                blue: CGFloat(value & 0xFF) / 255, alpha: alpha)
    }

    static func isDark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    static func dynamic(_ light: NSColor, _ dark: NSColor) -> NSColor {
        NSColor(name: nil) { isDark($0) ? dark : light }
    }

    static let canvas = dynamic(hex(0xEAE8E3), hex(0x1D1E20))
    static let chrome = dynamic(hex(0xF4F2EC), hex(0x28292D))
    static let sidebarTint = dynamic(hex(0xEFECE6, 0.80), hex(0x232428, 0.80))
    static let floatingTint = dynamic(hex(0xFCFBF8, 0.80), hex(0x2A2B30, 0.80))
    static let cardSurface = dynamic(hex(0xFFFFFF, 0.65), hex(0xFFFFFF, 0.06))
    static let insetSurface = dynamic(hex(0x6E6452, 0.08), hex(0xFFFFFF, 0.06))
    static let hoverSurface = dynamic(hex(0x3C372D, 0.09), hex(0xFFFFFF, 0.11))
    static let inputSurface = dynamic(hex(0xFFFFFF, 0.88), hex(0x000000, 0.30))
    static let cardBorder = dynamic(hex(0x3C372D, 0.13), hex(0xFFFFFF, 0.10))
    static let divider = dynamic(hex(0x3C372D, 0.15), hex(0xFFFFFF, 0.12))
    static let dropZoneFill = dynamic(hex(0xFFFFFF, 0.38), hex(0xFFFFFF, 0.02))
    static let dropZoneBorder = dynamic(hex(0x3C372D, 0.15), hex(0xFFFFFF, 0.14))
    static let accentAmber = dynamic(hex(0xD97706), hex(0xF59E0B))

    /// Warm second-level text. The system secondary label is about 3.8:1 on the warm light surfaces;
    /// this stays at or above 4.8:1 on every panel background in both modes.
    static let textSecondary = dynamic(hex(0x67625A), hex(0xB5B4B0))
    /// Deep accent that sits under white text (filled primary buttons). The bright system accent
    /// stays for strokes such as focus rings.
    static let accentFill = dynamic(hex(0x0062CC), hex(0x0060D0))

    /// Text-safe status colors (WCAG AA against the card surfaces in both modes).
    static let statusGreen = dynamic(hex(0x046C4E), hex(0x34D399))
    static let statusBlue = dynamic(hex(0x1D4ED8), hex(0x7DB4FB))
    static let statusOrange = dynamic(hex(0x9A4A06), hex(0xFBBF24))
    static let statusRed = dynamic(hex(0xB91C1C), hex(0xFB8A8A))

    /// PDF pages stay white in both modes, so the marker is picked per appearance
    /// when it is written into the in-memory annotation.
    static func highlightFill(for appearance: NSAppearance) -> NSColor {
        isDark(appearance) ? hex(0xF59E0B, 0.28) : hex(0xFBBF24, 0.30)
    }

    /// Base hue of each marker. Highlights lay it over text at low alpha; lines use it nearly solid.
    static func markHue(_ color: MarkColor) -> UInt32 {
        switch color {
        case .yellow: 0xFBBF24
        case .green: 0x34C759
        case .blue: 0x3B82F6
        case .pink: 0xF0508C
        case .purple: 0x9B5DE5
        }
    }

    /// On-screen color of a mark. Yellow highlights keep the tuned amber of `highlightFill`.
    /// `dimmed` pages (`PageLight`) turn these over: a fill needs more color to show there, a line
    /// a darker one to come out bright.
    static func markColor(_ kind: MarkKind, for appearance: NSAppearance, dimmed: Bool = false) -> NSColor {
        if dimmed {
            return kind.style == .highlight ? hex(markHue(kind.color), 0.45) : darkened(kind.color, 0.55).withAlphaComponent(0.9)
        }
        let dark = isDark(appearance)
        switch kind.style {
        case .highlight:
            if kind.color == .yellow { return highlightFill(for: appearance) }
            return hex(markHue(kind.color), dark ? 0.30 : 0.28)
        case .underline, .strikeout:
            return hex(markHue(kind.color), dark ? 0.85 : 0.90)
        }
    }

    /// Color written into an exported PDF. Viewers multiply highlights over the page,
    /// so these are opaque pastel tones that print and read the same in every viewer.
    static func exportMarkColor(_ kind: MarkKind) -> NSColor {
        guard kind.style == .highlight else { return hex(markHue(kind.color)) }
        switch kind.color {
        case .yellow: return hex(0xFDE68A)
        case .green: return hex(0xBBF7D0)
        case .blue: return hex(0xBFDBFE)
        case .pink: return hex(0xFBCFE8)
        case .purple: return hex(0xDDD6FE)
        }
    }

    /// Sticky note icon color: the full marker hue, so the icon reads on a white page.
    static func stickyInk(_ color: MarkColor, dimmed: Bool = false) -> NSColor {
        dimmed ? darkened(color, 0.55) : hex(markHue(color))
    }

    private static func darkened(_ color: MarkColor, _ share: CGFloat) -> NSColor {
        let hue = markHue(color)
        func part(_ shift: UInt32) -> CGFloat { CGFloat((hue >> shift) & 0xFF) / 255 * share }
        return NSColor(srgbRed: part(16), green: part(8), blue: part(0), alpha: 1)
    }

    /// Text box paper: the same opaque pastels exported highlights use.
    static func stickyPaper(_ color: MarkColor) -> NSColor {
        exportMarkColor(MarkKind(style: .highlight, color: color))
    }

    /// Text box ink. Pages stay white in both modes, so it is not dynamic.
    static let stickyText = hex(0x1F2937)

    static func symbol(_ name: String, _ description: String, size: CGFloat? = nil,
                       weight: NSFont.Weight = .regular) -> NSImage {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: description) ?? NSImage()
        guard let size else { return image }
        return image.withSymbolConfiguration(.init(pointSize: size, weight: weight)) ?? image
    }

    /// Rounded inset card drawn by stack views that must stay direct subviews of their parent.
    static func drawInsetCard(in bounds: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.25, dy: 0.25), xRadius: 8, yRadius: 8)
        insetSurface.setFill()
        path.fill()
        cardBorder.setStroke()
        path.lineWidth = 0.5
        path.stroke()
    }

    static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
}

extension NSView {
    func fadeIn(duration: TimeInterval = 0.18) {
        guard !Theme.reduceMotion, window != nil else { return }
        alphaValue = 0
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            animator().alphaValue = 1
        }
    }

    func fadeOutAndRemove(duration: TimeInterval = 0.25, completion: (@MainActor () -> Void)? = nil) {
        guard !Theme.reduceMotion, window != nil else {
            removeFromSuperview()
            completion?()
            return
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                self?.removeFromSuperview()
                completion?()
            }
        })
    }
}

/// Layer-backed fill + hairline border that re-resolves its colors on appearance change.
class SurfaceView: NSView {
    var fill: NSColor = .clear { didSet { needsDisplay = true } }
    var stroke: NSColor? { didSet { needsDisplay = true } }
    var strokeWidth: CGFloat = 0.5 { didSet { needsDisplay = true } }
    var radius: CGFloat = 0 { didSet { needsDisplay = true } }

    init(fill: NSColor = .clear, stroke: NSColor? = nil, radius: CGFloat = 0) {
        super.init(frame: .zero)
        self.fill = fill
        self.stroke = stroke
        self.radius = radius
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = fill.cgColor
        layer?.borderColor = stroke?.cgColor
        layer?.borderWidth = stroke == nil ? 0 : strokeWidth
        layer?.cornerRadius = radius
        layer?.cornerCurve = .continuous
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    /// Pins `child` inside this surface.
    @discardableResult
    func embed(_ child: NSView, insets: NSEdgeInsets) -> Self {
        child.translatesAutoresizingMaskIntoConstraints = false
        addSubview(child)
        NSLayoutConstraint.activate([
            child.topAnchor.constraint(equalTo: topAnchor, constant: insets.top),
            child.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -insets.bottom),
            child.leadingAnchor.constraint(equalTo: leadingAnchor, constant: insets.left),
            child.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -insets.right)
        ])
        return self
    }
}

private final class PassiveSurface: SurfaceView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Native material with a warm / graphite tint, used behind side panels.
final class TintedBackdrop: NSView {
    private let effect = NSVisualEffectView()
    private let tint = PassiveSurface(fill: Theme.sidebarTint)

    init(material: NSVisualEffectView.Material = .sidebar) {
        super.init(frame: .zero)
        effect.material = material
        effect.blendingMode = .behindWindow
        effect.state = .followsWindowActiveState
        for child in [effect, tint] {
            child.autoresizingMask = [.width, .height]
            addSubview(child)
        }
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    override func layout() {
        super.layout()
        effect.frame = bounds
        tint.frame = bounds
    }
}

/// Rounded frosted surface with a soft shadow: reader HUD, notices, search bar and lookup card.
class FloatingSurface: NSView {
    private let effect = NSVisualEffectView()
    private let tint = PassiveSurface(fill: Theme.floatingTint, stroke: Theme.cardBorder)

    var radius: CGFloat { didSet { applyRadius() } }
    var shadowed = true { didSet { layer?.shadowOpacity = shadowed ? shadowStrength : 0 } }
    private let shadowStrength: Float = 0.20

    init(material: NSVisualEffectView.Material, radius: CGFloat) {
        self.radius = radius
        super.init(frame: .zero)
        wantsLayer = true
        shadow = NSShadow()
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = shadowStrength
        layer?.shadowRadius = 12
        layer?.shadowOffset = CGSize(width: 0, height: -4)
        effect.material = material
        effect.blendingMode = .withinWindow
        effect.state = .active
        for child in [effect, tint] {
            child.autoresizingMask = [.width, .height]
            addSubview(child)
        }
        applyRadius()
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    private func applyRadius() {
        tint.radius = radius
        let r = radius
        if r > 0 {
            let side = r * 2 + 1
            let mask = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
                NSColor.black.setFill()
                NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()
                return true
            }
            mask.capInsets = NSEdgeInsets(top: r, left: r, bottom: r, right: r)
            mask.resizingMode = .stretch
            effect.maskImage = mask
        } else {
            effect.maskImage = nil
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        effect.frame = bounds
        tint.frame = bounds
        let r = min(radius, bounds.height / 2, bounds.width / 2)
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: max(0, r), cornerHeight: max(0, r), transform: nil)
    }
}

/// Borderless icon button with a hover wash. `title` stays available for accessibility and lookup.
final class IconButton: NSButton {
    private var hovering = false { didSet { needsDisplay = true } }

    convenience init(symbol: String, label: String, target: AnyObject? = nil, action: Selector? = nil) {
        self.init(frame: .zero)
        title = label
        image = Theme.symbol(symbol, label)
        imagePosition = .imageOnly
        isBordered = false
        bezelStyle = .regularSquare
        contentTintColor = Theme.textSecondary
        toolTip = label
        self.target = target
        self.action = action
        setAccessibilityLabel(label)
    }

    override var intrinsicContentSize: NSSize { NSSize(width: 22, height: 22) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func draw(_ dirtyRect: NSRect) {
        if hovering && isEnabled {
            Theme.hoverSurface.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        }
        super.draw(dirtyRect)
    }
}

/// Tinted capsule button (高亮 / 记一笔 …) or, when `prominent`, a filled primary action.
class PillButton: NSButton {
    var tint: NSColor = .controlAccentColor { didSet { restyle() } }
    var prominent = false { didSet { restyle() } }

    func restyle(symbol: String? = nil) {
        isBordered = false
        bezelStyle = .regularSquare
        font = .systemFont(ofSize: NSFont.systemFontSize(for: controlSize), weight: .medium)
        if let symbol {
            image = Theme.symbol(symbol, title, size: 11, weight: .medium)
            imagePosition = .imageLeading
            imageHugsTitle = true
        }
        contentTintColor = prominent ? .white : tint
        needsDisplay = true
    }

    override var intrinsicContentSize: NSSize {
        let size = super.intrinsicContentSize
        return NSSize(width: size.width + 18, height: max(22, size.height + 6))
    }

    override func draw(_ dirtyRect: NSRect) {
        let alpha: CGFloat = prominent ? (isHighlighted ? 0.8 : 1) : (isHighlighted ? 0.30 : 0.15)
        (prominent ? Theme.accentFill : tint).withAlphaComponent(isEnabled ? alpha : alpha * 0.45).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        super.draw(dirtyRect)
    }
}

/// Grouped card used by the auxiliary Notion windows and inset panels.
final class CardView: SurfaceView {
    init(_ content: NSView, inset: CGFloat = 12) {
        super.init(fill: Theme.cardSurface, stroke: Theme.cardBorder, radius: 10)
        embed(content, insets: NSEdgeInsets(top: inset, left: inset, bottom: inset, right: inset))
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }
}

/// Semantic status strip: tinted rounded surface with a leading symbol.
final class StatusBanner: SurfaceView {
    private let icon = NSImageView()

    init(content: NSView) {
        super.init(radius: 10)
        icon.setAccessibilityElement(false)
        icon.translatesAutoresizingMaskIntoConstraints = false
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(icon)
        addSubview(content)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            icon.topAnchor.constraint(equalTo: topAnchor, constant: 9),
            icon.widthAnchor.constraint(equalToConstant: 18),
            content.topAnchor.constraint(equalTo: topAnchor, constant: 9),
            content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -9),
            content.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10)
        ])
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    func show(symbol: String, color: NSColor) {
        fill = color.withAlphaComponent(0.10)
        stroke = color.withAlphaComponent(0.40)
        icon.image = Theme.symbol(symbol, tr("状态"), size: 14, weight: .medium)
        icon.contentTintColor = color
    }
}

/// Left-aligned vertical stack whose rows all take the full width.
@MainActor
func fullWidthStack(_ views: [NSView], spacing: CGFloat = 8) -> NSStackView {
    let stack = NSStackView(views: views)
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = spacing
    for view in views { view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
    return stack
}

/// Bezel-less rounded well around a scrolling text view or list.
@MainActor
func scrollWell(_ scroll: NSScrollView) -> SurfaceView {
    scroll.borderType = .noBorder
    scroll.drawsBackground = false
    let well = SurfaceView(fill: Theme.inputSurface, stroke: Theme.cardBorder, radius: 8)
    well.setContentHuggingPriority(.defaultLow, for: .vertical)
    return well.embed(scroll, insets: NSEdgeInsets(top: 3, left: 3, bottom: 3, right: 3))
}

/// Picks the longest wording that still fits on one line.
enum FittingText {
    static func pick(_ choices: [String], font: NSFont, width: CGFloat) -> String {
        choices.first { ceil(($0 as NSString).size(withAttributes: [.font: font]).width) <= width } ?? choices.last ?? ""
    }
}

/// Small buttons in the middle of a row, going on in the next row when one is full.
final class CenteredFlow: NSView {
    private let spacing: CGFloat = 6
    private var height: CGFloat = 0
    var items: [NSView] = [] {
        didSet {
            oldValue.forEach { $0.removeFromSuperview() }
            items.forEach { addSubview($0) }
            needsLayout = true
        }
    }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: height) }

    override func layout() {
        super.layout()
        guard bounds.width > 0 else { return }
        var rows: [[(NSView, CGSize)]] = [[]]
        var used: CGFloat = 0
        for item in items {
            let own = item.intrinsicContentSize
            let size = CGSize(width: min(ceil(own.width), bounds.width), height: own.height)
            if used > 0, used + spacing + size.width > bounds.width {
                rows.append([])
                used = 0
            }
            used += (used > 0 ? spacing : 0) + size.width
            rows[rows.count - 1].append((item, size))
        }
        var y: CGFloat = 0
        for row in rows where !row.isEmpty {
            let width: CGFloat = row.reduce(0) { $0 + $1.1.width } + spacing * CGFloat(row.count - 1)
            var x = floor((bounds.width - width) / 2)
            let tall = row.map { $0.1.height }.max() ?? 0
            for (item, size) in row {
                item.frame = CGRect(x: x, y: y, width: size.width, height: size.height)
                x += size.width + spacing
            }
            y += tall + spacing
        }
        let wanted = max(0, y - spacing)
        if wanted != height {
            height = wanted
            invalidateIntrinsicContentSize()
        }
    }
}
