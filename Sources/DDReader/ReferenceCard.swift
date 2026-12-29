import AppKit

/// What a link leads to, in a small card over the page: a figure, a formula, an entry in the references.
final class ReferenceCard: FloatingSurface {
    let reading: ReferenceReading
    /// Where the link stood when this opened, in the workspace.
    let link: CGRect
    private(set) var isPinned = false
    var onPin: ((ReferenceCard) -> Void)?
    var onClose: ((ReferenceCard) -> Void)?
    var onVisit: ((ReferenceCard) -> Void)?
    var onOpenInOtherPane: ((ReferenceCard) -> Void)?
    /// Dragged by its header to this origin.
    var onMove: ((ReferenceCard, CGPoint) -> Void)?
    /// Pressed or dropped anywhere on it: it comes to the front, with its buttons.
    var onRaise: ((ReferenceCard) -> Void)?

    private let title = NSTextField(labelWithString: "")
    private let place = NSTextField(labelWithString: "")
    let visitButton = IconButton(symbol: "arrow.turn.down.right", label: tr("翻到那里"))
    let openOtherButton = IconButton(symbol: "square.split.2x1", label: tr("在另一边打开"))
    let pinButton = IconButton(symbol: "pin", label: tr("钉住预览 ⌥⌘R"))
    let closeButton = IconButton(symbol: "xmark", label: tr("关闭预览"))
    let well = NSScrollView()
    private let paper: ReferencePaper
    private var held: (pointer: CGPoint, origin: CGPoint)?
    /// Where the reader left a pinned card, at its full size. A narrower window makes it smaller for as long as it is narrow.
    private(set) var home = CGRect.zero

    init(reading: ReferenceReading, pictures: [ReferencePicture], scale: CGFloat, link: CGRect, dimmed: Bool) {
        self.reading = reading
        self.link = link
        paper = ReferencePaper(pictures: pictures, scale: scale)
        super.init(material: .popover, radius: 10)
        title.stringValue = reading.title
        title.font = .systemFont(ofSize: 12, weight: .semibold)
        title.lineBreakMode = .byTruncatingTail
        title.toolTip = reading.title
        place.stringValue = tr("第 \(reading.pageIndex + 1) 页")
        place.font = .systemFont(ofSize: 11)
        place.textColor = Theme.textSecondary
        place.lineBreakMode = .byTruncatingTail
        for (button, action) in [(visitButton, #selector(visit)), (openOtherButton, #selector(openInOtherPane)),
                                 (pinButton, #selector(pin)), (closeButton, #selector(close))] {
            button.target = self
            button.action = action
            addSubview(button)
        }
        addSubview(title)
        addSubview(place)

        well.drawsBackground = true
        well.backgroundColor = .white
        well.borderType = .noBorder
        well.scrollerStyle = .overlay
        well.autohidesScrollers = true
        well.hasVerticalScroller = true
        well.wantsLayer = true
        well.layer?.cornerRadius = 6
        well.layer?.masksToBounds = true
        well.documentView = paper
        addSubview(well)
        dim(dimmed)

        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(tr("预览：\(reading.title)"))
        paper.setAccessibilityElement(true)
        paper.setAccessibilityRole(.image)
        paper.setAccessibilityLabel(reading.text.isEmpty ? reading.title : reading.text)
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    /// The paper turns dark together with the pages, in the same way.
    func dim(_ on: Bool) {
        well.contentFilters = on ? PageLight.filters() : []
        well.appearance = NSAppearance(named: .aqua)
    }

    var isDimmed: Bool { !well.contentFilters.isEmpty }

    override func layout() {
        super.layout()
        let header = ReferencePlacement.header, inset = ReferencePlacement.inset
        let middle = bounds.maxY - header / 2
        var right = bounds.maxX - 6
        for button in [closeButton, pinButton, openOtherButton, visitButton] {
            button.frame = CGRect(x: right - 22, y: middle - 11, width: 22, height: 22)
            right -= 24
        }
        let room = max(0, right - 6 - 12)
        // A label asks for the width of its letters; drawn at just that width it cuts them off, because its
        // cell keeps two points free on each side.
        let wanted = ceil(title.intrinsicContentSize.width) + 4, page = ceil(place.intrinsicContentSize.width) + 4
        // The name matters more than the page.
        let named = min(wanted, room)
        let height = ceil(title.intrinsicContentSize.height), low = ceil(place.intrinsicContentSize.height)
        title.frame = CGRect(x: 12, y: middle - height / 2, width: named, height: height)
        place.isHidden = named + 8 + page > room
        place.frame = CGRect(x: 12 + named + 8, y: middle - low / 2, width: page, height: low)
        well.frame = CGRect(x: inset, y: inset, width: max(0, bounds.width - 2 * inset),
                              height: max(0, bounds.height - header - inset))
        paper.fit(in: well.contentSize)
    }

    /// `factor` is for the paper: 1 is the size it opened with.
    func stand(at frame: CGRect, factor: CGFloat) {
        if paper.zoom(factor) { needsLayout = true }
        if self.frame != frame { self.frame = frame }
    }

    /// Dragged to where it is now. It gets its full size back when there is room again.
    func settle() {
        home = CGRect(x: frame.minX, y: frame.maxY - home.height, width: home.width, height: home.height)
    }

    func markPinned() {
        isPinned = true
        home = frame
        pinButton.image = Theme.symbol("pin.fill", tr("取下预览"))
        pinButton.toolTip = tr("取下预览")
        pinButton.setAccessibilityLabel(tr("取下预览"))
        pinButton.contentTintColor = .controlAccentColor
    }

    @objc private func visit() { onVisit?(self) }
    @objc private func openInOtherPane() { onOpenInOtherPane?(self) }
    @objc private func close() { onClose?(self) }
    @objc private func pin() { isPinned ? onClose?(self) : onPin?(self) }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        let item = NSMenuItem(title: tr("在另一边打开"), action: #selector(openInOtherPane), keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return menu
    }

    // MARK: Dragging

    override var mouseDownCanMoveWindow: Bool { false }

    override func resetCursorRects() {
        addCursorRect(CGRect(x: 0, y: bounds.maxY - ReferencePlacement.header, width: max(0, visitButton.frame.minX),
                             height: ReferencePlacement.header), cursor: .openHand)
    }

    override func mouseDown(with event: NSEvent) {
        guard convert(event.locationInWindow, from: nil).y > bounds.maxY - ReferencePlacement.header else { return }
        held = (event.locationInWindow, frame.origin)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let held else { return }
        let by = CGVector(dx: event.locationInWindow.x - held.pointer.x, dy: event.locationInWindow.y - held.pointer.y)
        guard hypot(by.dx, by.dy) > 2 || isPinned else { return }
        // Whoever puts it somewhere wants it to stay.
        if !isPinned { onPin?(self) }
        onMove?(self, CGPoint(x: held.origin.x + by.dx, y: held.origin.y + by.dy))
    }

    /// Only now, because a view that is put elsewhere in the middle of a drag gets no more of it.
    override func mouseUp(with event: NSEvent) {
        held = nil
        if isPinned { onRaise?(self) }
    }
}

/// The pieces of the page, one above the other on white paper.
private final class ReferencePaper: NSView {
    private let images: [NSImage]
    private let full: [CGSize]
    private let scale: CGFloat
    private var factor: CGFloat = 0
    private var sizes: [CGSize] = []

    init(pictures: [ReferencePicture], scale: CGFloat) {
        self.scale = scale
        full = pictures.map { CGSize(width: $0.size.width * scale, height: $0.size.height * scale) }
        images = zip(pictures, full).map { NSImage(cgImage: $0.image, size: $1) }
        super.init(frame: .zero)
        zoom(1)
    }

    /// True when that changed its size.
    @discardableResult
    func zoom(_ factor: CGFloat) -> Bool {
        guard factor != self.factor else { return false }
        self.factor = factor
        sizes = full.map { CGSize(width: $0.width * factor, height: $0.height * factor) }
        gap = ReferenceReading.gap * scale * factor
        content = CGSize(width: sizes.map(\.width).max() ?? 0,
                         height: sizes.reduce(0) { $0 + $1.height } + CGFloat(max(0, sizes.count - 1)) * gap)
        needsDisplay = true
        return true
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    private var content = CGSize.zero
    private var gap: CGFloat = 0

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    func fit(in room: CGSize) {
        let size = CGSize(width: max(room.width, content.width), height: max(room.height, content.height))
        if frame.size != size { setFrameSize(size) }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.setFill()
        dirtyRect.fill()
        // All pieces come from one text and keep one left edge.
        let x = max(0, floor((bounds.width - content.width) / 2))
        var y = max(0, floor((bounds.height - content.height) / 2))
        for (image, size) in zip(images, sizes) {
            image.draw(in: CGRect(x: x, y: y, width: size.width, height: size.height), from: .zero, operation: .sourceOver,
                       fraction: 1, respectFlipped: true, hints: [.interpolation: NSNumber(value: NSImageInterpolation.high.rawValue)])
            y += size.height + gap
        }
    }
}

/// Shows which link was chosen with the keyboard. Clicks go through to the page.
final class ReferenceOutline: SurfaceView {
    init() {
        super.init(fill: NSColor.controlAccentColor.withAlphaComponent(0.12), stroke: .controlAccentColor, radius: 3)
        strokeWidth = 1.5
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
