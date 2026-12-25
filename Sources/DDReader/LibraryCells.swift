import AppKit

/// Covers in memory for what is on screen. The files on disk come from `LibraryFiles.makeCover`.
@MainActor
final class LibraryCovers {
    private final class Box {
        let image: CGImage
        init(_ image: CGImage) { self.image = image }
    }

    private let cache = NSCache<NSString, Box>()
    private var waiting: [String: [(CGImage) -> Void]] = [:]
    let directory: URL
    /// Called when no cover is on disk yet.
    var onMissing: ((UUID) -> Void)?

    init(directory: URL) {
        self.directory = directory
        cache.totalCostLimit = 96 << 20
    }

    /// The cover if it is in memory; otherwise nil now, and `then` once it was read.
    func cover(for item: LibraryItem, then: @escaping (CGImage) -> Void) -> CGImage? {
        let key = item.fingerprint
        if let box = cache.object(forKey: key as NSString) { return box.image }
        let isLoading = waiting[key] != nil
        waiting[key, default: []].append(then)
        guard !isLoading else { return nil }
        let url = LibraryFiles.coverURL(for: key, in: directory), id = item.id
        Task { [weak self] in
            let cover = await LibraryFiles.loadCover(at: url)
            guard let self else { return }
            let handlers = self.waiting.removeValue(forKey: key) ?? []
            guard let image = cover?.image else {
                self.onMissing?(id)
                return
            }
            self.cache.setObject(Box(image), forKey: key as NSString, cost: image.bytesPerRow * image.height)
            for handler in handlers { handler(image) }
        }
        return nil
    }
}

/// Drawing shared by the tiles, the rows and the 继续阅读 cards.
@MainActor
enum LibraryDrawing {
    static let paper = Theme.dynamic(Theme.hex(0xFFFEFB), Theme.hex(0xF3F0E8))
    static let ink = Theme.hex(0x2A2723)
    static let paperSecondary = Theme.hex(0x6B655B)
    static let paperRule = Theme.hex(0xD9D3C6)
    static let mark = Theme.dynamic(Theme.hex(0xFBBF24, 0.45), Theme.hex(0xF59E0B, 0.38))
    /// Bands of the title covers. Each one also carries small text on the paper color.
    static let bands: [UInt32] = [0x1D5FA8, 0x2F7D5B, 0xB45309, 0x8A3F7A]

    static func band(for item: LibraryItem) -> NSColor {
        let number = item.fingerprint.unicodeScalars.prefix(8).reduce(0) { $0 + Int($1.value) }
        return Theme.hex(bands[number % bands.count])
    }

    static func text(_ string: String, _ font: NSFont, _ color: NSColor, lines: Int = 1, alignment: NSTextAlignment = .left,
                     marking terms: [String] = []) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = lines == 1 ? .byTruncatingTail : .byWordWrapping
        style.alignment = alignment
        let result = NSMutableAttributedString(string: string, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
        for range in LibraryQuery.highlights(of: terms, in: string) { result.addAttribute(.backgroundColor, value: mark, range: range) }
        return result
    }

    static func draw(_ text: NSAttributedString, in rect: CGRect) {
        text.draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    static func serif(_ size: CGFloat) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: .bold)
        return base.fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: size) } ?? base
    }

    static func symbol(_ name: String, _ size: CGFloat, _ color: NSColor, weight: NSFont.Weight = .regular) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size, weight: weight).applying(.init(paletteColors: [color])))
    }

    static func progressBar(_ fraction: Double, in rect: CGRect) {
        let radius = rect.height / 2
        Theme.divider.setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        guard fraction > 0 else { return }
        Theme.accentAmber.setFill()
        let filled = CGRect(x: rect.minX, y: rect.minY, width: max(rect.height, rect.width * fraction), height: rect.height)
        NSBezierPath(roundedRect: filled, xRadius: radius, yRadius: radius).fill()
    }

    /// "32%", "✓ 读完" or "未读", with its color.
    static func state(of entry: LibraryEntry) -> (text: String, color: NSColor) {
        if entry.missing { return (tr("找不到文件"), Theme.statusOrange) }
        switch entry.item.progress {
        case .unread: return (tr("未读"), Theme.statusBlue)
        case .finished: return (tr("✓ 读完"), Theme.statusGreen)
        case .reading: return ("\(percent(entry.item))%", Theme.textSecondary)
        }
    }

    static func percent(_ item: LibraryItem) -> Int { min(99, max(1, Int((item.fraction * 100).rounded()))) }

    private static func withShadow(_ body: () -> Void) {
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.24)
        shadow.shadowBlurRadius = 5
        shadow.shadowOffset = NSSize(width: 0, height: -2)
        shadow.set()
        body()
        NSGraphicsContext.restoreGraphicsState()
    }

    /// A picture of the first page for books and documents; the title set as a cover for papers and
    /// for anything whose picture is not there. Returns where the cover ended up.
    @discardableResult
    static func cover(of item: LibraryItem, image: CGImage?, in rect: CGRect, flipped: Bool) -> CGRect {
        guard item.shownKind != .paper, let image, image.width > 0, image.height > 0 else {
            titleCover(of: item, in: rect)
            return rect
        }
        let size = CGSize(width: image.width, height: image.height)
        let scale = min(rect.width / size.width, rect.height / size.height)
        let fitted = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        let wide = size.width > size.height
        // Upright covers stand on one line, like books on a shelf; slides lie in the middle.
        let top = wide ? rect.midY - fitted.height / 2 : rect.maxY - fitted.height
        let place = CGRect(x: (rect.midX - fitted.width / 2).rounded(), y: top.rounded(), width: fitted.width, height: fitted.height)
        if wide {
            Theme.insetSurface.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).fill()
        }
        let outline = NSBezierPath(roundedRect: place, xRadius: 3, yRadius: 3)
        withShadow {
            NSColor.white.setFill()
            outline.fill()
        }
        NSGraphicsContext.saveGraphicsState()
        outline.addClip()
        NSGraphicsContext.current?.imageInterpolation = .high
        NSImage(cgImage: image, size: fitted).draw(in: place, from: .zero, operation: .sourceOver, fraction: 1,
                                                   respectFlipped: flipped, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
        Theme.cardBorder.setStroke()
        outline.lineWidth = 0.5
        outline.stroke()
        return wide ? rect : place
    }

    private static func titleCover(of item: LibraryItem, in rect: CGRect) {
        let unit = rect.width / 132
        let outline = NSBezierPath(roundedRect: rect, xRadius: 4 * min(1, unit), yRadius: 4 * min(1, unit))
        withShadow {
            paper.setFill()
            outline.fill()
        }
        NSGraphicsContext.saveGraphicsState()
        outline.addClip()
        let color = band(for: item)
        color.setFill()
        CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: 5 * unit).fill()
        NSGraphicsContext.restoreGraphicsState()

        let inside = rect.insetBy(dx: 11 * unit, dy: 0)
        var top = rect.minY + 13 * unit
        if unit > 0.7 {
            let label = [item.shownKind.title, item.shownYear.map(String.init)].compactMap { $0 }.joined(separator: " · ")
            draw(text(label, .systemFont(ofSize: 9.5 * unit, weight: .semibold), color),
                 in: CGRect(x: inside.minX, y: top, width: inside.width, height: 13 * unit))
            top += 19 * unit
        }
        let authors = item.authorLine
        let bottom = rect.maxY - (authors.isEmpty ? 8 : 28) * unit
        draw(text(item.shownTitle, serif((unit > 0.7 ? 13 : 15) * unit), ink, lines: 0),
             in: CGRect(x: inside.minX, y: top, width: inside.width, height: max(0, bottom - top)))
        guard !authors.isEmpty else { return }
        paperRule.setFill()
        CGRect(x: inside.minX, y: rect.maxY - 25 * unit, width: inside.width, height: 0.5).fill()
        draw(text(authors, .systemFont(ofSize: 10 * unit), paperSecondary),
             in: CGRect(x: inside.minX, y: rect.maxY - 20 * unit, width: inside.width, height: 14 * unit))
    }

    private static let relative: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = AppLanguage.current.locale
        return formatter
    }()

    static func date(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return tr("没打开过") }
        let age = now.timeIntervalSince(date)
        if abs(age) < 60 { return tr("刚刚") }
        if age > 0, age < 48 * 3600 { return relative.localizedString(for: date, relativeTo: now) }
        let calendar = Calendar.current
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        let thisYear = parts.year == calendar.component(.year, from: now)
        if AppLanguage.current == .english { return AppDate.english(date, year: !thisYear, calendar: calendar) }
        let day = tr("\(parts.month ?? 1)月\(parts.day ?? 1)日")
        return thisYear ? day : tr("\(parts.year ?? 0)年\(day)")
    }
}

/// One file on screen. A click opens it, ⌘ and ⇧ click select, a right click or ⋯ opens its menu.
@MainActor
class LibraryCellView: NSView {
    private(set) var match: LibraryMatch?
    private(set) var terms: [String] = []
    private(set) var chosen = false
    var cover: CGImage? { didSet { needsDisplay = true } }
    var onClick: ((UUID, NSEvent.ModifierFlags) -> Void)?
    var menuProvider: ((UUID) -> NSMenu?)?
    private(set) var hovering = false
    /// Where the ⋯ button is drawn while the pointer is over the cell.
    var moreRect: CGRect { .zero }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    override var isFlipped: Bool { true }

    func show(_ match: LibraryMatch, terms: [String], chosen: Bool) {
        if self.match?.id != match.id { hovering = false }
        self.match = match
        self.terms = terms
        self.chosen = chosen
        let item = match.entry.item
        let state = LibraryDrawing.state(of: match.entry).text
        setAccessibilityLabel([item.shownKind.title, item.shownTitle, item.authorLine, item.shownYear.map(String.init) ?? "", state]
            .filter { !$0.isEmpty }.joined(separator: tr("，")))
        setAccessibilitySelected(chosen)
        toolTip = item.shownTitle + "\n" + (item.path.isEmpty ? item.fileName : item.path)
        needsDisplay = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { setHovering(true) }
    override func mouseExited(with event: NSEvent) { setHovering(false) }

    private func setHovering(_ value: Bool) {
        guard hovering != value else { return }
        hovering = value
        needsDisplay = true
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.contains(point), let id = match?.id else { return }
        if hovering, moreRect.insetBy(dx: -3, dy: -3).contains(point) {
            menuProvider?(id)?.popUp(positioning: nil, at: CGPoint(x: moreRect.minX, y: moreRect.maxY + 4), in: self)
        } else {
            onClick?(id, event.modifierFlags)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? { match.flatMap { menuProvider?($0.id) } }

    override func accessibilityPerformPress() -> Bool {
        guard let id = match?.id else { return false }
        onClick?(id, [])
        return true
    }

    override func accessibilityPerformShowMenu() -> Bool {
        guard let id = match?.id, let menu = menuProvider?(id) else { return false }
        menu.popUp(positioning: nil, at: CGPoint(x: bounds.midX, y: bounds.midY), in: self)
        return true
    }

    func drawMore() {
        guard hovering, !moreRect.isEmpty else { return }
        NSColor.black.withAlphaComponent(0.58).setFill()
        NSBezierPath(ovalIn: moreRect).fill()
        NSColor.white.setFill()
        for step in -1...1 {
            NSBezierPath(ovalIn: CGRect(x: moreRect.midX + CGFloat(step) * 5 - 1.4, y: moreRect.midY - 1.4, width: 2.8, height: 2.8)).fill()
        }
    }

    func drawRing(around rect: CGRect, radius: CGFloat) {
        guard chosen else { return }
        NSColor.controlAccentColor.setStroke()
        let ring = NSBezierPath(roundedRect: rect.insetBy(dx: -3, dy: -3), xRadius: radius + 3, yRadius: radius + 3)
        ring.lineWidth = 3
        ring.stroke()
    }
}

/// Cover, two lines and a progress bar.
final class LibraryTileView: LibraryCellView {
    /// Room around the cover for its shadow and the selection ring.
    static let margin: CGFloat = 6
    static func height(forWidth width: CGFloat) -> CGFloat { ((width - margin * 2) * 4 / 3).rounded() + margin + 54 }

    private var coverRect: CGRect {
        let width = bounds.width - Self.margin * 2
        return CGRect(x: Self.margin, y: Self.margin, width: width, height: (width * 4 / 3).rounded())
    }

    override var moreRect: CGRect { CGRect(x: coverRect.maxX - 30, y: coverRect.minY + 8, width: 23, height: 23) }

    override func draw(_ dirtyRect: NSRect) {
        guard let match else { return }
        let item = match.entry.item, frame = coverRect
        if match.entry.missing { NSGraphicsContext.current?.cgContext.setAlpha(0.45) }
        let place = LibraryDrawing.cover(of: item, image: cover, in: frame, flipped: isFlipped)
        NSGraphicsContext.current?.cgContext.setAlpha(1)
        drawRing(around: place, radius: 4)

        // A paper's cover already is its title, so the line below names the people.
        let isPaper = item.shownKind == .paper
        let name = isPaper ? (item.authorLine.isEmpty ? item.fileName : item.authorLine) : item.shownTitle
        let detail = isPaper ? (item.shownYear.map(String.init) ?? tr("论文", "封面")) : (item.authorLine.isEmpty ? item.shownKind.title : item.authorLine)
        let state = LibraryDrawing.state(of: match.entry)
        var top = frame.maxY + 8
        LibraryDrawing.draw(LibraryDrawing.text(name, .systemFont(ofSize: 12.5, weight: .semibold), .labelColor),
                            in: CGRect(x: frame.minX, y: top, width: frame.width, height: 17))
        top += 18
        let right = LibraryDrawing.text(state.text, .monospacedDigitSystemFont(ofSize: 11.5, weight: item.progress == .unread ? .semibold : .regular), state.color)
        let rightWidth = ceil(right.size().width) + 1
        LibraryDrawing.draw(right, in: CGRect(x: frame.maxX - rightWidth, y: top, width: rightWidth, height: 16))
        LibraryDrawing.draw(LibraryDrawing.text(detail, .systemFont(ofSize: 11.5), Theme.textSecondary),
                            in: CGRect(x: frame.minX, y: top, width: max(0, frame.width - rightWidth - 6), height: 16))
        if item.progress == .reading, !match.entry.missing {
            LibraryDrawing.progressBar(item.fraction, in: CGRect(x: frame.minX, y: top + 20, width: frame.width, height: 4))
        }
        drawMore()
    }
}

/// Title first, for papers and for search results.
final class LibraryRowView: LibraryCellView {
    static let height: CGFloat = 52

    struct Columns {
        let progress: CGRect
        let date: CGRect
        let notes: CGRect
        let text: CGRect

        init(width: CGFloat, height: CGFloat) {
            var right = width - 40
            func take(_ size: CGFloat, if fits: Bool) -> CGRect {
                guard fits else { return .zero }
                right -= size
                defer { right -= 14 }
                return CGRect(x: right, y: 0, width: size, height: height)
            }
            notes = take(66, if: width >= 640)
            date = take(96, if: width >= 540)
            progress = take(width >= 640 ? 112 : 72, if: true)
            text = CGRect(x: 44, y: 0, width: max(40, right - 44), height: height)
        }
    }

    var striped = false { didSet { needsDisplay = true } }
    override var moreRect: CGRect { CGRect(x: bounds.maxX - 33, y: bounds.midY - 11.5, width: 23, height: 23) }

    override func draw(_ dirtyRect: NSRect) {
        guard let match else { return }
        let item = match.entry.item
        let columns = Columns(width: bounds.width, height: bounds.height)
        let background = chosen ? NSColor.controlAccentColor.withAlphaComponent(0.18)
            : hovering ? Theme.hoverSurface : striped ? Theme.insetSurface : NSColor.clear
        background.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()

        let icon = LibraryDrawing.symbol(item.shownKind.symbol, 14, match.entry.missing ? Theme.statusOrange : Theme.textSecondary)
        if let icon {
            icon.draw(in: CGRect(x: 22 - icon.size.width / 2, y: bounds.midY - icon.size.height / 2, width: icon.size.width, height: icon.size.height),
                      from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }

        LibraryDrawing.draw(LibraryDrawing.text(item.shownTitle, .systemFont(ofSize: 13, weight: .semibold), .labelColor, marking: terms),
                            in: CGRect(x: columns.text.minX, y: 8, width: columns.text.width, height: 18))
        let people = [item.authorLine, item.shownYear.map(String.init) ?? ""].filter { !$0.isEmpty }
        let detail: String
        if let hit = match.hit {
            // Quoting comes first: it is why the file is in the list.
            detail = tr("\(hit.source.title)：\(hit.snippet)") + (people.isEmpty ? "" : " · " + people.joined(separator: " · "))
        } else {
            detail = (people + [item.fileName]).joined(separator: " · ")
        }
        LibraryDrawing.draw(LibraryDrawing.text(detail, .systemFont(ofSize: 11.5), Theme.textSecondary, marking: terms),
                            in: CGRect(x: columns.text.minX, y: 28, width: columns.text.width, height: 16))

        let small = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        let state = LibraryDrawing.state(of: match.entry)
        let reading = item.progress == .reading && !match.entry.missing
        LibraryDrawing.draw(LibraryDrawing.text(state.text, small, state.color),
                            in: CGRect(x: columns.progress.minX, y: reading ? 12 : 18, width: columns.progress.width, height: 16))
        if reading {
            LibraryDrawing.progressBar(item.fraction, in: CGRect(x: columns.progress.minX, y: 32, width: columns.progress.width, height: 4))
        }
        if !columns.date.isEmpty {
            LibraryDrawing.draw(LibraryDrawing.text(LibraryDrawing.date(item.openedAt), small, Theme.textSecondary),
                                in: CGRect(x: columns.date.minX, y: 18, width: columns.date.width, height: 16))
        }
        if !columns.notes.isEmpty, match.entry.noteCount > 0 {
            LibraryDrawing.draw(LibraryDrawing.text(tr("\(match.entry.noteCount) 条笔记"), small, Theme.textSecondary),
                                in: CGRect(x: columns.notes.minX, y: 18, width: columns.notes.width, height: 16))
        }
        drawMore()
    }
}

/// 继续阅读: a small cover beside the title and the page reached.
final class LibraryCardView: LibraryCellView {
    static let height: CGFloat = 100
    override var moreRect: CGRect { CGRect(x: bounds.maxX - 31, y: 8, width: 23, height: 23) }

    override func draw(_ dirtyRect: NSRect) {
        guard let match else { return }
        let item = match.entry.item
        let card = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 11, yRadius: 11)
        Theme.cardSurface.setFill()
        card.fill()
        if hovering {
            Theme.hoverSurface.setFill()
            card.fill()
        }
        (chosen ? NSColor.controlAccentColor : Theme.cardBorder).setStroke()
        card.lineWidth = chosen ? 2 : 0.5
        card.stroke()
        LibraryDrawing.cover(of: item, image: cover, in: CGRect(x: 11, y: 11, width: 58, height: 78), flipped: isFlipped)

        let left: CGFloat = 82, width = max(0, bounds.width - left - 12)
        LibraryDrawing.draw(LibraryDrawing.text(item.shownTitle, .systemFont(ofSize: 13, weight: .semibold), .labelColor, lines: 2),
                            in: CGRect(x: left, y: 11, width: hovering ? width - 24 : width, height: 35))
        let place = tr("第 \((item.page ?? 0) + 1) / \(item.pageCount) 页 · \(LibraryDrawing.date(item.openedAt))")
        LibraryDrawing.draw(LibraryDrawing.text(place, .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular), Theme.textSecondary),
                            in: CGRect(x: left, y: 60, width: width, height: 16))
        LibraryDrawing.progressBar(item.fraction, in: CGRect(x: left, y: 81, width: width, height: 4))
        drawMore()
    }
}

/// The empty place at the end of a small shelf.
final class LibraryAddTileView: NSView {
    var onClick: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(tr("添加 PDF 或文件夹"))
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let width = bounds.width - LibraryTileView.margin * 2
        let rect = CGRect(x: LibraryTileView.margin, y: LibraryTileView.margin, width: width, height: (width * 4 / 3).rounded())
        let path = NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8)
        Theme.dropZoneFill.setFill()
        path.fill()
        Theme.dropZoneBorder.setStroke()
        path.lineWidth = 1.5
        path.setLineDash([6, 4], count: 2, phase: 0)
        path.stroke()
        LibraryDrawing.draw(LibraryDrawing.text("＋", .systemFont(ofSize: 22, weight: .light), Theme.textSecondary, alignment: .center),
                            in: CGRect(x: rect.minX + 8, y: rect.midY - 40, width: rect.width - 16, height: 30))
        LibraryDrawing.draw(LibraryDrawing.text(tr("把 PDF 或\n整个文件夹拖进来"), .systemFont(ofSize: 12), Theme.textSecondary, lines: 2, alignment: .center),
                            in: CGRect(x: rect.minX + 8, y: rect.midY - 4, width: rect.width - 16, height: 36))
    }

    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }

    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }
}

/// Section title, and in list view the names of the columns.
final class LibraryHeaderView: NSView, NSCollectionViewElement {
    static let titleHeight: CGFloat = 30
    static let columnsHeight: CGFloat = 26

    private var title = ""
    private var detail = ""
    private var showsColumns = false

    override var isFlipped: Bool { true }

    func show(title: String, detail: String, columns: Bool) {
        self.title = title
        self.detail = detail
        showsColumns = columns
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel([title, detail].filter { !$0.isEmpty }.joined(separator: tr("，")))
        needsDisplay = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let inset = LibraryView.contentInset
        let name = LibraryDrawing.text(title, .systemFont(ofSize: 14, weight: .semibold), .labelColor)
        let nameWidth = min(ceil(name.size().width) + 1, bounds.width - inset * 2)
        LibraryDrawing.draw(name, in: CGRect(x: inset, y: 2, width: nameWidth, height: 20))
        LibraryDrawing.draw(LibraryDrawing.text(detail, .systemFont(ofSize: 12), Theme.textSecondary),
                            in: CGRect(x: inset + nameWidth + 9, y: 4, width: max(0, bounds.width - inset * 2 - nameWidth - 9), height: 17))
        guard showsColumns else { return }
        let columns = LibraryRowView.Columns(width: bounds.width - inset * 2, height: 16)
        let small = NSFont.systemFont(ofSize: 11)
        for (label, column) in [(tr("标题 / 作者 · 年份 · 文件名"), columns.text), (tr("进度"), columns.progress), (tr("最近打开", "列"), columns.date), (tr("笔记"), columns.notes)]
        where !column.isEmpty {
            LibraryDrawing.draw(LibraryDrawing.text(label, small, Theme.textSecondary),
                                in: CGRect(x: inset + column.minX, y: Self.titleHeight + 2, width: column.width, height: 15))
        }
        Theme.divider.setFill()
        CGRect(x: inset, y: Self.titleHeight + Self.columnsHeight - 4, width: bounds.width - inset * 2, height: 1).fill()
    }
}
