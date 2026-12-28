import PDFKit

/// Faint wavy underline under passages marked "稍后弄懂" (`.pending`), drawn on a passive overlay
/// above the pages so it never modifies the PDF or interferes with selection, lookup, highlights, or WordMarks.
@MainActor
final class LaterMarks: NSObject {
    private struct Sheet {
        let base = CALayer()
        let wave = CAShapeLayer()
        var rects: [CGRect] = []
        var size = CGSize.zero
    }

    private weak var reader: Reader?
    private var view: ReadingView? { reader?.view }
    private weak var notes: NoteStore?
    private var pageRects: [Int: [CGRect]] = [:]
    private var sheets: [Int: Sheet] = [:]
    private weak var clip: NSClipView?
    private weak var overlay: LaterMarkOverlay?

    init(_ reader: Reader) {
        self.reader = reader
        super.init()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    func start(with notes: NoteStore) {
        guard self.notes == nil, let view else { return }
        self.notes = notes
        notes.addObserver { [weak self] in self?.notesChanged() }
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(documentChanged), name: .PDFViewDocumentChanged, object: view)
        for name in [Notification.Name.PDFViewPageChanged, .PDFViewScaleChanged, .PDFViewVisiblePagesChanged] {
            center.addObserver(self, selector: #selector(pagesMoved), name: name, object: view)
        }
        observeScroll()
        notesChanged()
    }

    private func observeScroll() {
        guard let current = view?.documentView?.enclosingScrollView?.contentView, current !== clip else { return }
        let center = NotificationCenter.default
        if let clip { center.removeObserver(self, name: NSView.boundsDidChangeNotification, object: clip) }
        clip = current
        current.postsBoundsChangedNotifications = true
        center.addObserver(self, selector: #selector(pagesMoved), name: NSView.boundsDidChangeNotification, object: current)
    }

    func reset() {
        observeScroll()
        notesChanged()
    }

    func notesChanged() {
        pageRects.removeAll()
        if let notes, let fp = reader?.currentFingerprint, view?.document != nil {
            for note in notes.directNotes(for: fp) where note.laterStatus == .pending {
                for region in note.source.allPageRegions {
                    let valid = region.lineRects.map(\.cgRect).filter { !$0.isNull && !$0.isInfinite && !$0.isEmpty }
                    if !valid.isEmpty {
                        pageRects[region.pageIndex, default: []].append(contentsOf: valid)
                    }
                }
            }
        }
        place()
    }

    func pageLightChanged() {
        for sheet in sheets.values { tint(sheet) }
    }

    @objc private func documentChanged() {
        observeScroll()
        notesChanged()
    }

    @objc private func pagesMoved() {
        observeScroll()
        place()
    }

    private func visiblePages() -> [Int] {
        guard let view, let document = view.document else { return [] }
        let shown = view.visiblePages.isEmpty ? [view.currentPage].compactMap { $0 } : view.visiblePages
        return shown.map { document.index(for: $0) }.filter { $0 != NSNotFound }.sorted()
    }

    private func place() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        var shown: [Int] = []
        if let view, let document = view.document {
            for index in visiblePages() {
                guard let rects = pageRects[index], !rects.isEmpty, let page = document.page(at: index) else { continue }
                shown.append(index)
                let layer = self.layer(on: view)
                var sheet = sheets[index] ?? newSheet(in: layer)
                let box = view.convert(page.bounds(for: view.displayBox), from: page)
                if sheet.rects != rects || abs(sheet.size.width - box.width) > 0.25 || abs(sheet.size.height - box.height) > 0.25 {
                    let viewRects = rects.map { view.convert($0, from: page).offsetBy(dx: -box.minX, dy: -box.minY) }
                    sheet.wave.path = Self.wavyPath(under: viewRects)
                    sheet.rects = rects
                    sheet.size = box.size
                }
                sheet.base.position = box.origin
                sheets[index] = sheet
            }
        }
        for index in Array(sheets.keys) where !shown.contains(index) {
            sheets[index]?.base.removeFromSuperlayer()
            sheets[index] = nil
        }
        overlay?.isHidden = shown.isEmpty
    }

    /// Faint wavy underline along the bottom of each line box (period 6pt, amplitude 1.2pt).
    static func wavyPath(under rects: [CGRect]) -> CGPath {
        let path = CGMutablePath()
        let halfPeriod: CGFloat = 3.0
        let amplitude: CGFloat = 1.2
        for rect in rects where rect.width > 2 {
            let startX = rect.minX + 0.7
            let endX = rect.maxX - 0.7
            guard endX > startX else { continue }
            let baseY = rect.minY + 0.6
            path.move(to: CGPoint(x: startX, y: baseY))
            var x = startX
            var up = true
            while x < endX {
                let nextX = min(endX, x + halfPeriod)
                let span = nextX - x
                let controlX = x + span * 0.5
                let controlY = baseY + (up ? amplitude : -amplitude) * (span / halfPeriod)
                path.addQuadCurve(to: CGPoint(x: nextX, y: baseY), control: CGPoint(x: controlX, y: controlY))
                x = nextX
                up.toggle()
            }
        }
        return path
    }

    private func newSheet(in layer: CALayer?) -> Sheet {
        let sheet = Sheet()
        let scale = view?.window?.backingScaleFactor ?? 2
        sheet.wave.fillColor = nil
        sheet.wave.lineWidth = 1.25
        sheet.wave.lineCap = .round
        sheet.wave.lineJoin = .round
        sheet.wave.contentsScale = scale
        sheet.base.addSublayer(sheet.wave)
        tint(sheet)
        layer?.addSublayer(sheet.base)
        return sheet
    }

    private func tint(_ sheet: Sheet) {
        let isDimmed = view?.isDimmed == true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        sheet.wave.strokeColor = Self.color(dimmed: isDimmed).cgColor
        CATransaction.commit()
    }

    static func color(dimmed: Bool) -> NSColor {
        dimmed ? Theme.hex(0x5EEAD4, 0.45) : Theme.hex(0x0F766E, 0.50)
    }

    private func layer(on view: ReadingView) -> CALayer? {
        let overlay = self.overlay ?? LaterMarkOverlay(frame: view.bounds)
        let scroller = view.subviews.first { $0 is NSScrollView }
        let at = view.subviews.firstIndex { $0 === overlay } ?? -1
        let page = view.subviews.firstIndex { $0 === scroller } ?? -1
        if at < 0 || at < page {
            overlay.frame = view.bounds
            overlay.autoresizingMask = [.width, .height]
            view.addSubview(overlay, positioned: .above, relativeTo: scroller)
            self.overlay = overlay
            overlay.onLayout = { [weak self] in self?.place() }
            overlay.onNewScreen = { [weak self] in self?.redraw() }
        }
        return overlay.layer
    }

    private func redraw() {
        for sheet in sheets.values { sheet.base.removeFromSuperlayer() }
        sheets.removeAll()
        place()
    }
}

/// Holds the "later to understand" wavy underlines. Clicks pass through to the page, and VoiceOver skips it.
final class LaterMarkOverlay: NSView {
    var onLayout: (() -> Void)?
    var onNewScreen: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        clipsToBounds = true
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        onLayout?()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        onNewScreen?()
    }
}
