import AppKit

/// The strip along the right sidebar's left edge that is dragged to make it wider or narrower.
final class SidebarResizer: NSView {
    static let width: CGFloat = 7
    /// How far the pointer moved to the left since the press.
    var onDrag: ((CGFloat) -> Void)?
    var onStart: (() -> Void)?
    var onEnd: (() -> Void)?
    private var start: CGFloat?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        toolTip = tr("拖动改变宽度")
        setAccessibilityElement(true)
        setAccessibilityRole(.splitter)
        setAccessibilityLabel(tr("右侧栏宽度"))
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }

    override func mouseDown(with event: NSEvent) {
        start = event.locationInWindow.x
        onStart?()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        onDrag?(start - event.locationInWindow.x)
    }

    override func mouseUp(with event: NSEvent) {
        guard start != nil else { return }
        start = nil
        onEnd?()
    }
}

/// A small tab on the window's right edge that brings the closed DD助手 back.
final class SidebarHandle: NSButton {
    static let size = NSSize(width: 14, height: 54)
    private var hovering = false { didSet { needsDisplay = true } }

    convenience init(label: String) {
        self.init(frame: NSRect(origin: .zero, size: SidebarHandle.size))
        title = label
        image = Theme.symbol("chevron.left", label, size: 9, weight: .semibold)
        imagePosition = .imageOnly
        isBordered = false
        bezelStyle = .regularSquare
        contentTintColor = Theme.textSecondary
        toolTip = label
        setAccessibilityLabel(label)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func draw(_ dirtyRect: NSRect) {
        // Rounded on the left; the right side runs off the edge.
        let shape = NSBezierPath(roundedRect: NSRect(x: 0.5, y: 0.5, width: bounds.width + 8, height: bounds.height - 1),
                                 xRadius: 6, yRadius: 6)
        Theme.chrome.setFill()
        shape.fill()
        if hovering {
            Theme.hoverSurface.setFill()
            shape.fill()
        }
        Theme.cardBorder.setStroke()
        shape.stroke()
        super.draw(dirtyRect)
    }
}
