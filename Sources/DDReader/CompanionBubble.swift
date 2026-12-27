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
    /// Room kept free under the text, for the stop button while she is still talking.
    var footer: CGFloat = 0 { didSet { needsDisplay = true } }
    var onClick: (() -> Void)?
    /// The right-click menu: copy what she said, or keep it as a note.
    var contextMenu: (() -> NSMenu?)?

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
        let inner = CGRect(x: body.minX + Self.padding.left, y: body.minY + Self.padding.bottom + footer,
                           width: body.width - Self.padding.left - Self.padding.right,
                           height: body.height - Self.padding.top - Self.padding.bottom - footer)
        (text as NSString).draw(with: inner, options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: Self.attributes())
    }

    override func mouseDown(with event: NSEvent) { onClick?() }
    override func menu(for event: NSEvent) -> NSMenu? { contextMenu?().map(Self.balloonStyled) }

    /// The balloon is white in light and dark mode alike. A menu in dark appearance is a
    /// see-through dark material, so over the white balloon it turned mid-gray under white
    /// text and was hard to read. The menu goes light to match the balloon: black on light.
    static func balloonStyled(_ menu: NSMenu) -> NSMenu {
        menu.appearance = NSAppearance(named: .aqua)
        return menu
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Her speech balloon, and the box where the reader types to her. It is a child of
/// the character's window, so it travels with her.
@MainActor
final class CompanionBubble: NSObject, NSTextFieldDelegate {
    enum Mode: Equatable { case hidden, input, listening, thinking, streaming, line }

    static let maxWidth: CGFloat = 260
    /// Height of the strip under the text that holds the stop button or the send preview.
    static let footerHeight: CGFloat = 18

    private let panel: CompanionPanel
    private let balloon = ComicBubbleView()
    private let field = NSTextField()
    private let preview = NSTextField(wrappingLabelWithString: "")
    private let stopButton = NSButton()
    /// What stands under a finished line.
    struct Extras: Equatable {
        /// Something she just wrote down about the reader.
        struct Note: Equatable {
            var text: String
            /// False once it has been taken back.
            var canUndo = true
        }

        /// One row each, at most `CompanionBubble.noteRows`.
        var notes: [Note] = []
        /// 懂了 and 没懂, after she explained something.
        var verdict = false

        var rows: Int { notes.count + (verdict ? 1 : 0) }
        static let none = Extras()
    }

    private var extras = Extras.none
    /// 懂了 after a second explanation writes down two things at most.
    static let noteRows = 2
    private let noteLabels = (0..<CompanionBubble.noteRows).map { _ in NSTextField(labelWithString: "") }
    private let undoButtons = (0..<CompanionBubble.noteRows).map { _ in NSButton() }
    private let clearButton = NSButton()
    private let unclearButton = NSButton()
    /// What an empty Enter asks, when the box was opened for a selection.
    private var emptyQuestion: String?
    /// Recomputes the send preview while the reader types.
    var previewForText: ((String) -> String?)?
    private var streamPhase = 0.0
    private(set) var mode = Mode.hidden { didSet { if mode != .line { stays = false } } }
    /// The answer to the reader's own question: it stays up until they put it away. What she says
    /// on her own goes by itself.
    private(set) var stays = false {
        didSet { balloon.toolTip = stays ? tr("点一下收起，也可以按 Esc") : nil }
    }
    private var full = ""
    private var shown = 0
    private var progress = 0.0
    private var perTick = 1.0
    private var ticker: Timer?
    private var hideAt: Date?
    private var dots = 0
    /// Where the tail points, in screen coordinates (her head).
    var anchor: () -> CGPoint? = { nil }
    /// What the balloon should not cover, on the screen.
    var avoiding: () -> [CGRect] = { [] }
    /// The balloon came up, changed or went away.
    var onPlaced: (() -> Void)?
    var onSubmit: ((String) -> Void)?
    var onMouth: ((Double) -> Void)?
    var onDismiss: (() -> Void)?
    /// An answer that stayed up was put away.
    var onRead: (() -> Void)?
    /// The reader pressed stop, or clicked the balloon, while she was still talking.
    var onStop: (() -> Void)?
    /// The reader takes back what she wrote down in this row.
    var onUndoNote: ((Int) -> Void)?
    /// 懂了 (true) or 没懂 (false).
    var onVerdict: ((Bool) -> Void)?
    /// The right-click menu on what she said.
    var contextMenu: (() -> NSMenu?)? {
        get { balloon.contextMenu }
        set { balloon.contextMenu = newValue }
    }

    override init() {
        panel = CompanionPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 80),
                               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        // Everything on the balloon is drawn for a white background, so the panel stays
        // in light appearance too: caret, text selection and menus match the balloon.
        panel.appearance = NSAppearance(named: .aqua)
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
            string: tr("想说点什么？回车发送，Esc 收起"),
            attributes: [.font: ComicBubbleView.font, .foregroundColor: NSColor(white: 0.45, alpha: 1)])
        field.delegate = self
        field.isHidden = true
        balloon.addSubview(field)
        // The balloon is white in light and dark mode, so the gray is fixed too: 6.9:1 on it.
        preview.font = .systemFont(ofSize: 10.5)
        preview.textColor = NSColor(white: 0.38, alpha: 1)
        // Everything that goes out is named, so a long line takes more rows instead of dots,
        // and a number or an address is not cut in two.
        preview.lineBreakMode = .byWordWrapping
        preview.maximumNumberOfLines = 5
        preview.isSelectable = false
        preview.isHidden = true
        balloon.addSubview(preview)
        stopButton.isBordered = false
        stopButton.image = NSImage(systemSymbolName: "stop.circle.fill", accessibilityDescription: tr("停下"))
        stopButton.contentTintColor = .black
        stopButton.toolTip = tr("停下")
        stopButton.setAccessibilityLabel(tr("停下"))
        stopButton.target = self
        stopButton.action = #selector(stopPressed)
        stopButton.isHidden = true
        balloon.addSubview(stopButton)
        for label in noteLabels {
            label.font = .systemFont(ofSize: 10.5)
            label.textColor = NSColor(white: 0.38, alpha: 1)
            label.lineBreakMode = .byTruncatingTail
            balloon.addSubview(label)
        }
        var links: [(NSButton, String, Selector)] = undoButtons.map { ($0, tr("撤销"), #selector(CompanionBubble.undoPressed(_:))) }
        links.append((clearButton, tr("懂了"), #selector(clearPressed)))
        links.append((unclearButton, tr("没懂"), #selector(unclearPressed)))
        for (button, title, action) in links {
            button.isBordered = false
            // A fixed blue: the balloon is white in dark mode too, 6.6:1 on it.
            button.attributedTitle = NSAttributedString(string: title, attributes: [
                .font: NSFont.systemFont(ofSize: 11.5, weight: .semibold),
                .foregroundColor: NSColor(srgbRed: 0.1, green: 0.36, blue: 0.75, alpha: 1)])
            button.setAccessibilityLabel(title)
            button.target = self
            button.action = action
            balloon.addSubview(button)
        }
        for (row, button) in undoButtons.enumerated() {
            button.tag = row
            button.toolTip = tr("不记这一条")
        }
        clearButton.toolTip = tr("听懂了")
        unclearButton.toolTip = tr("换个更简单的说法再讲一次")
        hideExtras()
    }

    var isBusy: Bool { mode != .hidden }
    /// Where the balloon is on the screen, while it is up.
    var shownFrame: CGRect? { mode != .hidden && panel.isVisible ? panel.frame : nil }

    /// The line up in the balloon now, once she has started saying it.
    var currentLine: String { mode == .line ? full : "" }

    // MARK: Showing

    /// The typing box. `sending` is the line saying what will go out and where;
    /// `emptyQuestion` is what Enter asks when the box is left empty.
    func ask(parent: NSWindow, sending: String? = nil, emptyQuestion: String? = nil,
             previewForText: ((String) -> String?)? = nil) {
        mode = .input
        hideExtras()
        stopTicker()
        stopButton.isHidden = true
        balloon.footer = 0
        balloon.text = ""
        balloon.fill = NSColor(white: 0.95, alpha: 1)
        field.stringValue = ""
        field.isHidden = false
        self.emptyQuestion = emptyQuestion
        self.previewForText = previewForText
        // The return sign stands before what Enter would ask, so the whole question fits the box.
        let hint = emptyQuestion.map { "↩ \($0)" } ?? tr("想说点什么？回车发送，Esc 收起")
        field.placeholderAttributedString = NSAttributedString(
            string: hint, attributes: [.font: ComicBubbleView.font, .foregroundColor: NSColor(white: 0.45, alpha: 1)])
        let previewHeight = sending.map { Self.previewHeight($0) } ?? 0
        let extra = sending == nil ? 0 : Self.footerHeight - 14 + previewHeight
        let size = CGSize(width: Self.maxWidth,
                          height: ComicBubbleView.size(for: "字" /* kept: measured */, maxWidth: Self.maxWidth).height + 4 + extra)
        place(size: size, parent: parent)
        let body = balloon.body
        let inset = ComicBubbleView.padding
        field.frame = CGRect(x: body.minX + inset.left, y: body.minY + 8 + extra,
                             width: body.width - inset.left - inset.right,
                             height: body.height - 16 - extra)
        preview.stringValue = sending ?? ""
        preview.toolTip = sending
        preview.isHidden = sending == nil
        preview.frame = CGRect(x: body.minX + inset.left, y: body.minY + 6,
                               width: body.width - inset.left - inset.right, height: previewHeight)
        panel.makeKey()
        panel.makeFirstResponder(field)
    }

    /// As many rows as the send preview takes, up to five.
    static func previewHeight(_ line: String) -> CGFloat {
        let width = maxWidth - 3 - ComicBubbleView.padding.left - ComicBubbleView.padding.right
        // A label keeps two points free on each side.
        let rect = (line as NSString).boundingRect(with: CGSize(width: width - 4, height: 1000), options: [.usesLineFragmentOrigin],
                                                    attributes: [.font: NSFont.systemFont(ofSize: 10.5)])
        return rect.height > 18 ? min(ceil(rect.height) + 2, 74) : 14
    }

    func think(parent: NSWindow) {
        mode = .thinking
        hideExtras()
        field.isHidden = true
        preview.isHidden = true
        stopButton.isHidden = true
        balloon.footer = 0
        balloon.fill = .white
        dots = 0
        balloon.text = "·"
        place(size: ComicBubbleView.size(for: "···", maxWidth: Self.maxWidth), parent: parent)
        startTicker()
    }

    /// While the reader holds to talk: a gray balloon with what has been heard so far.
    func listen(parent: NSWindow) {
        mode = .listening
        hideExtras()
        stopTicker()
        field.isHidden = true
        preview.isHidden = true
        stopButton.isHidden = true
        balloon.footer = 0
        balloon.fill = NSColor(white: 0.95, alpha: 1)
        balloon.text = tr("在听…松开就发送")
        place(size: ComicBubbleView.size(for: balloon.text, maxWidth: Self.maxWidth), parent: parent)
    }

    func heard(_ text: String, parent: NSWindow) {
        guard mode == .listening else { return }
        balloon.text = text
        place(size: ComicBubbleView.size(for: text, maxWidth: Self.maxWidth), parent: parent)
    }

    /// Types `text` out a few characters at a time, then leaves it up long enough to read.
    /// With `duration` (how long her voice takes), the typing keeps pace with the voice.
    /// `extras` stand under the text for as long as it is up. With `stays`, it is up until the reader
    /// puts it away.
    func say(_ text: String, parent: NSWindow, typing: Bool = true, duration: TimeInterval? = nil, extras: Extras = .none,
             stays: Bool = false) {
        mode = .line
        self.stays = stays
        field.isHidden = true
        preview.isHidden = true
        stopButton.isHidden = true
        // Typing already keeps pace with the voice; a line shown whole waits for it instead.
        voiceLength = typing ? 0 : (duration ?? 0)
        balloon.fill = .white
        full = text
        shown = typing ? 0 : text.count
        progress = Double(shown)
        perTick = Self.typingRate(characters: text.count, duration: duration) / Self.ticksPerSecond
        balloon.text = typing ? "" : text
        hideAt = nil
        layOut(extras, parent: parent)
        startTicker()
    }

    /// Changes what stands under the line that is up now. `leaving` lets go of one that stays: the
    /// reader is done with it.
    func show(_ extras: Extras, leaving: Bool = false) {
        guard mode == .line, let parent = panel.parent else { return }
        layOut(extras, parent: parent)
        // Time to read the new row, and to press what is still there.
        let left = extras.verdict || extras.notes.contains(where: \.canUndo)
        let time = left ? Self.extrasTime : 4
        if hideAt != nil { hideAt = now().addingTimeInterval(time) }
        guard leaving, stays else { return }
        stays = false
        // Its clock was stopped. A line still being typed gets its time at the end, as usual.
        guard shown >= full.count else { return }
        hideAt = now().addingTimeInterval(max(time, voiceLength))
        startTicker()
    }

    static let extraRow: CGFloat = 20
    /// How long a line stays up at least when there is something to press under it.
    static let extrasTime: TimeInterval = 12

    private func layOut(_ extras: Extras, parent: NSWindow) {
        self.extras = extras
        balloon.footer = CGFloat(extras.rows) * Self.extraRow
        var size = ComicBubbleView.size(for: full, maxWidth: Self.maxWidth)
        size.height += balloon.footer
        if !extras.notes.isEmpty { size.width = Self.maxWidth } else if extras.verdict {
            size.width = max(size.width, linkWidth(clearButton) + linkWidth(unclearButton) + 50)
        }
        place(size: size, parent: parent)
        let body = balloon.body
        let left = body.minX + ComicBubbleView.padding.left
        let right = body.maxX - ComicBubbleView.padding.right
        clearButton.isHidden = !extras.verdict
        unclearButton.isHidden = !extras.verdict
        var y = body.minY + 7
        if extras.verdict {
            clearButton.frame = CGRect(x: left - 4, y: y, width: linkWidth(clearButton), height: 16)
            unclearButton.frame = CGRect(x: clearButton.frame.maxX + 8, y: y, width: linkWidth(unclearButton), height: 16)
            y += Self.extraRow
        }
        // Rows go up from the bottom, so the last note is laid out first.
        for row in (0..<Self.noteRows).reversed() {
            let note = row < extras.notes.count ? extras.notes[row] : nil
            noteLabels[row].isHidden = note == nil
            undoButtons[row].isHidden = note?.canUndo != true
            guard let note else { continue }
            noteLabels[row].stringValue = note.text
            noteLabels[row].toolTip = note.text
            let undo = linkWidth(undoButtons[row])
            noteLabels[row].frame = CGRect(x: left, y: y + 1, width: right - left - (note.canUndo ? undo + 2 : 0), height: 14)
            undoButtons[row].frame = CGRect(x: right + 4 - undo, y: y, width: undo, height: 16)
            y += Self.extraRow
        }
    }

    /// As wide as its word, which is longer in English than in Chinese.
    private func linkWidth(_ button: NSButton) -> CGFloat { max(36, ceil(button.attributedTitle.size().width) + 8) }

    private func hideExtras() {
        extras = .none
        for label in noteLabels { label.isHidden = true }
        for button in undoButtons + [clearButton, unclearButton] { button.isHidden = true }
    }

    @objc private func undoPressed(_ sender: NSButton) { onUndoNote?(sender.tag) }
    @objc private func clearPressed() { onVerdict?(true) }
    @objc private func unclearPressed() { onVerdict?(false) }

    /// Her reply while it is still being written: shown as it arrives, with a stop button.
    func stream(_ text: String, parent: NSWindow) {
        let grew = mode == .streaming ? text.count > balloon.text.count : true
        if mode != .streaming {
            mode = .streaming
            hideExtras()
            stopTicker()
            field.isHidden = true
            preview.isHidden = true
            balloon.fill = .white
            balloon.footer = Self.footerHeight
            stopButton.isHidden = false
            hideAt = nil
        }
        balloon.text = text
        var size = ComicBubbleView.size(for: text, maxWidth: Self.maxWidth)
        size.height += Self.footerHeight
        size.width = max(size.width, 90)
        place(size: size, parent: parent)
        let body = balloon.body
        stopButton.frame = CGRect(x: body.maxX - ComicBubbleView.padding.right - 16, y: body.minY + 6, width: 18, height: 18)
        if grew, let last = text.last {
            streamPhase += 0.9
            onMouth?(Self.mouthLevel(for: last, phase: streamPhase))
        }
    }

    @objc private func stopPressed() {
        guard mode == .streaming else { return }
        onMouth?(0)
        onStop?()
    }

    func hide() {
        stopTicker()
        onMouth?(0)
        let was = mode, stayed = stays
        mode = .hidden
        previewForText = nil
        hideExtras()
        field.isHidden = true
        preview.isHidden = true
        stopButton.isHidden = true
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        if was != .hidden {
            onDismiss?()
            if stayed { onRead?() }
            onPlaced?()
        }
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

    /// How long a line stays up once it is all shown: long enough to read, and never
    /// shorter than her voice still has to go.
    nonisolated static func holdTime(for text: String, voice: TimeInterval) -> TimeInterval {
        max(readingTime(for: text), voice + 1)
    }

    private var voiceLength: TimeInterval = 0

    /// Mouth opening while a character is being typed: closed on punctuation.
    nonisolated static func mouthLevel(for character: Character, phase: Double) -> Double {
        if character.isPunctuation || character.isWhitespace || "…～~".contains(character) { return 0 }
        return 0.35 + 0.65 * abs(sin(phase))
    }

    /// Where the balloon is on screen.
    var frame: CGRect { panel.frame }

    /// Puts the balloon back at her head after she moved or changed size. `afresh` forgets the
    /// side it is on now.
    func follow(afresh: Bool = false) {
        guard mode != .hidden, let parent = panel.parent else { return }
        place(size: panel.frame.size, parent: parent, afresh: afresh)
    }

    private func place(size: CGSize, parent: NSWindow, afresh: Bool = false) {
        let screen = (parent.screen ?? NSScreen.main)?.visibleFrame ?? .infinite
        let tip = anchor() ?? CGPoint(x: parent.frame.minX, y: parent.frame.maxY)
        let place = Self.placed(size, tip: tip, screen: screen, avoiding: avoiding(),
                                keeping: afresh || panel.parent == nil ? nil : balloon.tail)
        balloon.tail = place.tail
        // She looks around after each move of the balloon, and the balloon after each of hers. They
        // stop once nothing moves.
        let settled = panel.parent != nil && panel.isVisible && Self.isSame(panel.frame, place.frame)
        if panel.parent == nil { parent.addChildWindow(panel, ordered: .above) }
        panel.setFrame(place.frame, display: true)
        panel.orderFront(nil)
        if !settled { onPlaced?() }
    }

    /// A window may round what it is given, so less than a point is no move.
    nonisolated static func isSame(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 1 && abs(a.minY - b.minY) < 1 && abs(a.width - b.width) < 1 && abs(a.height - b.height) < 1
    }

    /// The balloon stands to the left of her head, or to the right when only that side is free.
    /// `keeping` is the side it is on now: it does not swap sides without need. When something is in
    /// the way on both sides it goes higher, lower or further off, until it covers nothing.
    nonisolated static func placed(_ size: CGSize, tip: CGPoint, screen: CGRect, avoiding: [CGRect],
                                   keeping: ComicBubbleView.Tail?) -> (frame: CGRect, tail: ComicBubbleView.Tail) {
        func frame(_ tail: ComicBubbleView.Tail) -> CGRect {
            CGRect(x: tail == .right ? tip.x - size.width + 4 : tip.x - 4, y: min(tip.y - 2, screen.maxY - size.height - 4),
                   width: size.width, height: size.height)
        }
        var sides: [ComicBubbleView.Tail] = []
        if frame(.right).minX >= screen.minX + 4 { sides.append(.right) }
        if frame(.left).maxX <= screen.maxX - 4 { sides.append(.left) }
        if let keeping, sides.contains(keeping) { sides = [keeping] + sides.filter { $0 != keeping } }
        func isFree(_ frame: CGRect) -> Bool { !avoiding.contains { $0.intersects(frame) } }
        if let side = sides.first(where: { isFree(frame($0)) }) { return (frame(side), side) }
        let gap = CompanionPlacement.gap
        let heights: [CGFloat] = avoiding.flatMap { block -> [CGFloat] in [block.maxY + gap, block.minY - gap - size.height] }
        let beside: [CGFloat] = avoiding.flatMap { block -> [CGFloat] in [block.minX - gap - size.width, block.maxX + gap] }
        var best: (frame: CGRect, tail: ComicBubbleView.Tail, cost: CGFloat)?
        for side in sides {
            let usual = frame(side)
            let room = screen == .infinite ? screen : screen.insetBy(dx: 4, dy: 4).union(usual)
            // Away from her head to one side only when no height is free.
            for (xs, ys) in [([usual.minX], heights), (beside, [usual.minY] + heights)] where best == nil {
                for x in xs {
                    for y in ys {
                        let moved = CGRect(x: x, y: y, width: size.width, height: size.height)
                        guard room == .infinite || room.contains(moved), isFree(moved) else { continue }
                        // Lower down it hides some of her, so higher is better even when it is a longer way.
                        let cost: CGFloat = abs(x - usual.minX) + (y > usual.minY ? y - usual.minY : 3 * (usual.minY - y))
                        if cost < (best?.cost ?? .infinity) { best = (moved, side, cost) }
                    }
                }
            }
        }
        if let best { return (best.frame, best.tail) }
        let tail = sides.first ?? .left
        return (frame(tail), tail)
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
    /// Tests turn the clock forward and call `tick` themselves.
    var now: () -> Date = { Date() }
    var isTicking: Bool { ticker != nil }

    func tick() {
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
                guard !stays else {
                    stopTicker()
                    return
                }
                hideAt = now().addingTimeInterval(max(Self.holdTime(for: full, voice: voiceLength),
                                                       extras.rows > 0 ? Self.extrasTime : 0))
            } else if let hideAt, now() >= hideAt {
                hide()
            }
        case .input, .listening, .streaming, .hidden:
            stopTicker()
        }
    }

    func clicked() {
        if mode == .streaming {
            stopPressed()
        } else if mode == .line, shown < full.count {
            shown = full.count
            balloon.text = full
            onMouth?(0)
        } else if mode != .input, mode != .listening {
            hide()
        }
    }

    // MARK: Input

    func controlTextDidChange(_ notification: Notification) {
        guard mode == .input, let parent = panel.parent, let next = previewForText?(field.stringValue) else { return }
        let previewHeight = Self.previewHeight(next)
        let extra = Self.footerHeight - 14 + previewHeight
        let size = CGSize(width: Self.maxWidth,
                          height: ComicBubbleView.size(for: "字" /* kept: measured */, maxWidth: Self.maxWidth).height + 4 + extra)
        place(size: size, parent: parent)
        let body = balloon.body
        let inset = ComicBubbleView.padding
        field.frame = CGRect(x: body.minX + inset.left, y: body.minY + 8 + extra,
                             width: body.width - inset.left - inset.right,
                             height: body.height - 16 - extra)
        preview.stringValue = next
        preview.toolTip = next
        preview.isHidden = false
        preview.frame = CGRect(x: body.minX + inset.left, y: body.minY + 6,
                               width: body.width - inset.left - inset.right, height: previewHeight)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                onSubmit?(text)
            } else if let emptyQuestion {
                onSubmit?(emptyQuestion)
            } else {
                hide()
            }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            hide()
            return true
        default:
            return false
        }
    }
}
