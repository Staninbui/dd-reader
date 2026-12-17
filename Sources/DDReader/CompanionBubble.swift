import AppKit

/// A comic speech balloon: white, black outline, rounded, with a tail. Light and dark
/// mode alike, the way a manga page looks.
@MainActor
final class ComicBubbleView: NSView {
    enum Tail { case right, left }

    static let tailHeight: CGFloat = 16
    static let padding = NSEdgeInsets(top: 10, left: 14, bottom: 10, right: 14)
    static let font: NSFont = {
        let base = NSFont.systemFont(ofSize: 14, weight: .medium)
        return NSFont(descriptor: base.fontDescriptor.withDesign(.rounded) ?? base.fontDescriptor, size: 14) ?? base
    }()

    var tail = Tail.right { didSet { needsDisplay = true } }
    var fill = NSColor.white { didSet { needsDisplay = true } }
    var text = "" { didSet { needsDisplay = true } }
    var onClick: (() -> Void)?

    var body: CGRect {
        CGRect(x: 1.5, y: Self.tailHeight, width: bounds.width - 3, height: bounds.height - Self.tailHeight - 1.5)
    }

    static func attributes() -> [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 2
        return [.font: font, .foregroundColor: NSColor.black, .paragraphStyle: style]
    }

    /// The view size that fits `text` at most `maxWidth` wide.
    static func size(for text: String, maxWidth: CGFloat, minWidth: CGFloat = 60) -> CGSize {
        let inner = maxWidth - padding.left - padding.right - 4
        let rect = (text as NSString).boundingRect(with: CGSize(width: inner, height: 1000),
                                                    options: [.usesLineFragmentOrigin, .usesFontLeading],
                                                    attributes: attributes())
        let width = max(minWidth, ceil(rect.width) + padding.left + padding.right + 4)
        let height = ceil(rect.height) + padding.top + padding.bottom + tailHeight + 3
        return CGSize(width: width, height: height)
    }

    override func draw(_ dirtyRect: NSRect) {
        let balloon = NSBezierPath(roundedRect: body, xRadius: 14, yRadius: 14)
        let point = NSBezierPath()
        switch tail {
        case .right:
            point.move(to: CGPoint(x: body.maxX - 46, y: body.minY))
            point.line(to: CGPoint(x: bounds.maxX - 4, y: 2))
            point.line(to: CGPoint(x: body.maxX - 24, y: body.minY))
        case .left:
            point.move(to: CGPoint(x: body.minX + 24, y: body.minY))
            point.line(to: CGPoint(x: bounds.minX + 4, y: 2))
            point.line(to: CGPoint(x: body.minX + 46, y: body.minY))
        }
        point.close()
        NSColor.black.setStroke()
        for path in [balloon, point] {
            path.lineWidth = 2.5
            path.lineJoinStyle = .round
            path.stroke()
        }
        // Filling after stroking hides the seam where the tail meets the balloon.
        fill.setFill()
        balloon.fill()
        point.fill()
        let inner = CGRect(x: body.minX + Self.padding.left, y: body.minY + Self.padding.bottom,
                           width: body.width - Self.padding.left - Self.padding.right,
                           height: body.height - Self.padding.top - Self.padding.bottom)
        (text as NSString).draw(with: inner, options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: Self.attributes())
    }

    override func mouseDown(with event: NSEvent) { onClick?() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Her speech balloon, and the box where the reader types to her. It is a child of
/// the character's window, so it travels with her.
@MainActor
final class CompanionBubble: NSObject, NSTextFieldDelegate {
    enum Mode: Equatable { case hidden, input, listening, thinking, line }

    static let maxWidth: CGFloat = 260

    private let panel: CompanionPanel
    private let balloon = ComicBubbleView()
    private let field = NSTextField()
    private(set) var mode = Mode.hidden
    private var full = ""
    private var shown = 0
    private var progress = 0.0
    private var perTick = 1.0
    private var ticker: Timer?
    private var hideAt: Date?
    private var dots = 0
    /// Where the tail points, in screen coordinates (her head).
    var anchor: () -> CGPoint? = { nil }
    var onSubmit: ((String) -> Void)?
    var onMouth: ((Double) -> Void)?
    var onDismiss: (() -> Void)?

    override init() {
        panel = CompanionPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 80),
                               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        balloon.frame = panel.contentView!.bounds
        balloon.autoresizingMask = [.width, .height]
        balloon.onClick = { [weak self] in self?.clicked() }
        panel.contentView?.addSubview(balloon)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = ComicBubbleView.font
        field.textColor = .black
        field.placeholderAttributedString = NSAttributedString(
            string: "想和她说什么？回车发送，Esc 收起",
            attributes: [.font: ComicBubbleView.font, .foregroundColor: NSColor(white: 0.45, alpha: 1)])
        field.delegate = self
        field.isHidden = true
        balloon.addSubview(field)
    }

    var isBusy: Bool { mode != .hidden }

    // MARK: Showing

    func ask(parent: NSWindow) {
        mode = .input
        stopTicker()
        balloon.text = ""
        balloon.fill = NSColor(white: 0.95, alpha: 1)
        field.stringValue = ""
        field.isHidden = false
        let size = CGSize(width: Self.maxWidth, height: ComicBubbleView.size(for: "字", maxWidth: Self.maxWidth).height + 4)
        place(size: size, parent: parent)
        let body = balloon.body
        field.frame = CGRect(x: body.minX + ComicBubbleView.padding.left, y: body.minY + 8,
                             width: body.width - ComicBubbleView.padding.left - ComicBubbleView.padding.right,
                             height: body.height - 16)
        panel.makeKey()
        panel.makeFirstResponder(field)
    }

    func think(parent: NSWindow) {
        mode = .thinking
        field.isHidden = true
        balloon.fill = .white
        dots = 0
        balloon.text = "·"
        place(size: ComicBubbleView.size(for: "···", maxWidth: Self.maxWidth), parent: parent)
        startTicker()
    }

    /// While the reader holds to talk: a gray balloon with what has been heard so far.
    func listen(parent: NSWindow) {
        mode = .listening
        stopTicker()
        field.isHidden = true
        balloon.fill = NSColor(white: 0.95, alpha: 1)
        balloon.text = "在听…松开就发给她"
        place(size: ComicBubbleView.size(for: balloon.text, maxWidth: Self.maxWidth), parent: parent)
    }

    func heard(_ text: String, parent: NSWindow) {
        guard mode == .listening else { return }
        balloon.text = text
        place(size: ComicBubbleView.size(for: text, maxWidth: Self.maxWidth), parent: parent)
    }

    /// Types `text` out a few characters at a time, then leaves it up long enough to read.
    /// With `duration` (how long her voice takes), the typing keeps pace with the voice.
    func say(_ text: String, parent: NSWindow, typing: Bool = true, duration: TimeInterval? = nil) {
        mode = .line
        field.isHidden = true
        balloon.fill = .white
        full = text
        shown = typing ? 0 : text.count
        progress = Double(shown)
        perTick = Self.typingRate(characters: text.count, duration: duration) / Self.ticksPerSecond
        balloon.text = typing ? "" : text
        hideAt = nil
        place(size: ComicBubbleView.size(for: text, maxWidth: Self.maxWidth), parent: parent)
        startTicker()
    }

    func hide() {
        stopTicker()
        onMouth?(0)
        let was = mode
        mode = .hidden
        field.isHidden = true
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        if was != .hidden { onDismiss?() }
    }

    static let ticksPerSecond = 30.0

    /// Characters per second: 30 on its own, or the voice's pace, kept between 4 and 30.
    nonisolated static func typingRate(characters: Int, duration: TimeInterval?) -> Double {
        guard let duration, duration > 0, characters > 0 else { return 30 }
        return min(30, max(4, Double(characters) / duration))
    }

    /// How long a finished line stays up.
    nonisolated static func readingTime(for text: String) -> TimeInterval {
        min(14, 3 + Double(text.count) * 0.12)
    }

    /// Mouth opening while a character is being typed: closed on punctuation.
    nonisolated static func mouthLevel(for character: Character, phase: Double) -> Double {
        if character.isPunctuation || character.isWhitespace || "…～~".contains(character) { return 0 }
        return 0.35 + 0.65 * abs(sin(phase))
    }

    private func place(size: CGSize, parent: NSWindow) {
        let screen = (parent.screen ?? NSScreen.main)?.visibleFrame ?? .infinite
        let tip = anchor() ?? CGPoint(x: parent.frame.minX, y: parent.frame.maxY)
        var frame = CGRect(x: tip.x - size.width + 4, y: tip.y - 2, width: size.width, height: size.height)
        balloon.tail = .right
        if frame.minX < screen.minX + 4 {
            frame.origin.x = tip.x - 4
            balloon.tail = .left
        }
        frame.origin.y = min(frame.origin.y, screen.maxY - size.height - 4)
        if panel.parent == nil { parent.addChildWindow(panel, ordered: .above) }
        panel.setFrame(frame, display: true)
        panel.orderFront(nil)
    }

    // MARK: Typing and timing

    private func startTicker() {
        stopTicker()
        ticker = Timer.scheduledTimer(withTimeInterval: 1.0 / Self.ticksPerSecond, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
    }

    private var phase = 0.0

    private func tick() {
        switch mode {
        case .thinking:
            dots += 1
            balloon.text = String(repeating: "·", count: (dots / 8) % 3 + 1)
        case .line:
            if shown < full.count {
                progress += perTick
                let next = min(full.count, Int(progress))
                guard next > shown else { return }
                shown = next
                balloon.text = String(full.prefix(shown))
                phase += 0.9
                onMouth?(Self.mouthLevel(for: full[full.index(full.startIndex, offsetBy: shown - 1)], phase: phase))
            } else if hideAt == nil {
                onMouth?(0)
                hideAt = Date().addingTimeInterval(Self.readingTime(for: full))
            } else if let hideAt, Date() >= hideAt {
                hide()
            }
        case .input, .listening, .hidden:
            stopTicker()
        }
    }

    private func clicked() {
        if mode == .line, shown < full.count {
            shown = full.count
            balloon.text = full
            onMouth?(0)
        } else if mode != .input, mode != .listening {
            hide()
        }
    }

    // MARK: Input

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { onSubmit?(text) } else { hide() }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            hide()
            return true
        default:
            return false
        }
    }
}
