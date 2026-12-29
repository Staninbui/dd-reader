import PDFKit

@MainActor
final class Navigation: NSObject {
    private weak var reader: Reader?
    private var view: ReadingView? { reader?.view }
    private weak var document: PDFDocument?
    private weak var clip: NSClipView?

    // The exact page-space x identifies the column even for asymmetric layouts.
    fileprivate struct Position {
        let pageIndex: Int
        let point: CGPoint
        let fraction: CGPoint
        let scale: CGFloat
        let column: ColumnPosition?
        let fitsWidth: Bool
        let marker: CGRect
        let chapterY: CGFloat?
    }
    private struct Anchor {
        let position: Position
        let viewport: CGRect?
        let viewSize: CGSize
        let scale: CGFloat
        let fitsWidth: Bool
    }
    struct SavedAnchor {
        fileprivate weak var document: PDFDocument?
        fileprivate let position: Position
        fileprivate let version: UInt64
    }

    private var past: [Position] = []
    private var future: [Position] = []
    private var anchor: Anchor?
    private var version: UInt64 = 0
    var canGoBack: Bool { document != nil && document === view?.document && !past.isEmpty }
    var canGoForward: Bool { document != nil && document === view?.document && !future.isEmpty }
    var onChange: (() -> Void)?
    var onLocation: (() -> Void)?
    private var destination: (index: Int, y: CGFloat, viewport: CGRect)?
    var chapterY: CGFloat? {
        guard let reader, let view, let destination, destination.index == reader.pageNumber - 1,
              destination.viewport == view.documentView?.enclosingScrollView?.contentView.bounds else { return nil }
        return destination.y
    }

    // The actual top may be clamped by the end of the document. Remember
    // the requested section until the user scrolls away from that viewport.
    private func arrived(at page: PDFPage, y: CGFloat?) {
        destination = nil
        if let y, let view, let doc = view.document, let clip = view.documentView?.enclosingScrollView?.contentView {
            destination = (doc.index(for: page), y, clip.bounds)
        }
        onLocation?()
        onChange?()
    }

    func syncLocation(page: PDFPage, chapterY: CGFloat?) {
        arrived(at: page, y: chapterY)
    }

    init(_ reader: Reader) {
        self.reader = reader
        super.init()
        let center = NotificationCenter.default
        for name in [Notification.Name.PDFViewDocumentChanged, .PDFViewPageChanged, .PDFViewScaleChanged] {
            center.addObserver(self, selector: #selector(viewportChanged), name: name, object: reader.view)
        }
        observeScroll()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    private func observeScroll() {
        guard let current = view?.documentView?.enclosingScrollView?.contentView, current !== clip else { return }
        let center = NotificationCenter.default
        center.removeObserver(self, name: NSView.boundsDidChangeNotification, object: clip)
        clip = current
        current.postsBoundsChangedNotifications = true
        center.addObserver(self, selector: #selector(viewportChanged), name: NSView.boundsDidChangeNotification, object: current)
    }

    private func matches(_ anchor: Anchor) -> Bool {
        guard let reader, let view, let doc = view.document, doc === document,
              anchor.position.pageIndex < doc.pageCount,
              reader.fitsWidth == anchor.fitsWidth,
              abs(view.scaleFactor - anchor.scale) < 0.0005,
              abs(view.bounds.width - anchor.viewSize.width) < 1,
              abs(view.bounds.height - anchor.viewSize.height) < 1 else { return false }
        let currentViewport = view.documentView?.enclosingScrollView?.contentView.bounds
        switch (currentViewport, anchor.viewport) {
        case let (current?, saved?):
            return abs(current.origin.x - saved.origin.x) < 1 &&
                abs(current.origin.y - saved.origin.y) < 1 &&
                abs(current.width - saved.width) < 1 &&
                abs(current.height - saved.height) < 1
        case (nil, nil):
            return view.currentPage.map { doc.index(for: $0) } == anchor.position.pageIndex
        default:
            return false
        }
    }

    @objc private func viewportChanged() {
        guard reader != nil else { return }
        observeScroll()
        if let anchor, !matches(anchor) {
            self.anchor = nil
        }
    }

    private func hasVisibleSelection(in doc: PDFDocument) -> Bool {
        guard let view else { return false }
        return view.currentSelection?.selectionsByLine().contains { line in
            guard let selectionPage = line.pages.first, selectionPage.document === doc else { return false }
            return view.bounds.intersects(view.convert(line.bounds(for: selectionPage), from: selectionPage))
        } == true
    }

    func currentAnchor() -> SavedAnchor? {
        guard let doc = view?.document, doc === document,
              !hasVisibleSelection(in: doc),
              let anchor, matches(anchor) else { return nil }
        return SavedAnchor(document: doc, position: anchor.position, version: version)
    }

    func restoreAnchor(_ saved: SavedAnchor) {
        guard let reader, let view, let doc = view.document,
              doc === document, doc === saved.document,
              version == saved.version,
              saved.position.pageIndex < doc.pageCount else { return }
        observeScroll()
        anchor = Anchor(
            position: saved.position,
            viewport: view.documentView?.enclosingScrollView?.contentView.bounds,
            viewSize: view.bounds.size,
            scale: view.scaleFactor,
            fitsWidth: reader.fitsWidth
        )
    }

    func reset() {
        document = view?.document
        destination = nil
        anchor = nil
        version &+= 1
        past.removeAll()
        future.removeAll()
        observeScroll()
        view?.clearIndicator()
        onChange?()
    }

    private func position(at link: PDFAnnotation? = nil, click: CGPoint? = nil) -> Position? {
        guard let reader, let view, let doc = view.document, let page = link?.page ?? view.currentPage,
              page.document === doc, view.bounds.width > 0, view.bounds.height > 0 else { return nil }
        let visible = view.convert(page.bounds(for: view.displayBox), from: page).intersection(view.bounds)
        guard !visible.isNull else { return nil }
        if link == nil, click == nil, !hasVisibleSelection(in: doc), let anchor {
            if matches(anchor) { return anchor.position }
            self.anchor = nil
        }
        let center = CGPoint(x: visible.midX, y: visible.midY)
        let selection = view.currentSelection?.selectionsByLine().first {
            $0.pages.first === page && visible.intersects(view.convert($0.bounds(for: page), from: page))
        }
        let bounds = link?.bounds ?? selection?.bounds(for: page)
        let point = click ?? bounds.map { CGPoint(x: $0.midX, y: $0.midY) } ?? view.convert(center, to: page)
        let local = view.convert(point, from: page)
        let fraction = CGPoint(x: local.x / view.bounds.width, y: local.y / view.bounds.height)
        let marker = bounds ?? CGRect(x: point.x - 28, y: point.y - 6, width: 56, height: 12)
        return Position(pageIndex: doc.index(for: page), point: point, fraction: fraction,
                        scale: view.scaleFactor, column: reader.currentColumn(), fitsWidth: reader.fitsWidth,
                        marker: marker, chapterY: chapterY)
    }

    private func begin() {
        anchor = nil
        version &+= 1
        guard let reader, let view else { return }
        (view.window as? ReadingWindow)?.cancelLookup()
        reader.clearQuery()
        view.clearSelection()
        view.clearIndicator()
        view.window?.makeFirstResponder(view)
    }

    func visit(_ destination: PDFDestination?, link: PDFAnnotation? = nil, click: CGPoint? = nil) {
        guard let reader, let view else { return }
        guard let doc = view.document, let destination, let page = destination.page,
              page.document === doc, doc.index(for: page) < doc.pageCount else {
            view.showNotice(tr("无法定位链接目标"))
            return
        }
        if document !== doc { reset() }
        let box = page.bounds(for: view.displayBox)
        var point = destination.point
        if point.x == kPDFDestinationUnspecifiedValue { point.x = box.minX }
        if point.y == kPDFDestinationUnspecifiedValue { point.y = box.maxY }
        guard box.insetBy(dx: -1, dy: -1).contains(point) else {
            view.showNotice(tr("目标超出页面范围"))
            return
        }
        if let origin = position(at: link, click: click) { past.append(origin) }
        future.removeAll()
        begin()
        let zoom = destination.zoom
        if reader.columns.position != nil {
            reader.focusColumn(on: page, at: point)
        } else {
            if zoom > 0, zoom != kPDFDestinationUnspecifiedValue, zoom.isFinite {
                reader.zoom(by: zoom / view.scaleFactor)
            }
            view.go(to: PDFDestination(page: page, at: point))
        }
        view.layoutSubtreeIfNeeded()
        observeScroll()
        arrived(at: page, y: point.y)
    }

    func visitRegion(page: PDFPage, rect: CGRect, emphasisRegions: [NoteEmphasisRegion]) {
        guard let reader, let view, let doc = view.document, page.document === doc else { return }
        if document !== doc { reset() }
        if let origin = position() { past.append(origin) }
        future.removeAll()
        anchor = nil
        version &+= 1
        view.clearEmphasis()
        view.returnMarker?.removeFromSuperview()

        let safeTop = reader.search.safeTopInset
        if reader.columns.position != nil {
            reader.focusColumn(on: page, at: CGPoint(x: rect.midX, y: rect.midY))
        }
        let safe = CGRect(
            x: view.bounds.minX,
            y: view.bounds.minY,
            width: view.bounds.width,
            height: max(40, view.bounds.height - safeTop)
        ).insetBy(dx: 14, dy: 14)

        let currentInView = view.convert(rect, from: page)
        if !safe.contains(currentInView) {
            view.go(to: page)
            view.layoutSubtreeIfNeeded()
            if let clip = view.documentView?.enclosingScrollView?.contentView {
                let actualRect = view.convert(rect, from: page)
                let actualPoint: CGPoint
                let desiredPoint: CGPoint
                if actualRect.width > safe.width {
                    // When zoomed in wider than the visible viewport, align reading start (minX) to safe.minX.
                    actualPoint = CGPoint(x: actualRect.minX, y: actualRect.midY)
                    desiredPoint = CGPoint(x: safe.minX, y: safe.minY + safe.height * 0.56)
                } else {
                    actualPoint = CGPoint(x: actualRect.midX, y: actualRect.midY)
                    desiredPoint = CGPoint(x: safe.midX, y: safe.minY + safe.height * 0.56)
                }
                let actual = clip.convert(actualPoint, from: view)
                let desired = clip.convert(desiredPoint, from: view)
                let target = clip.bounds.offsetBy(dx: actual.x - desired.x, dy: actual.y - desired.y)
                clip.scroll(to: clip.constrainBoundsRect(target).origin)
                clip.enclosingScrollView?.reflectScrolledClipView(clip)
            }
        }
        observeScroll()
        view.showEmphasis(regions: emphasisRegions)
        arrived(at: page, y: rect.maxY)
    }

    func travel(back: Bool) {
        guard let reader, let view, let doc = view.document, doc === document, let current = position(),
              let saved = back ? past.last : future.last,
              let page = doc.page(at: saved.pageIndex) else { return }
        if back { past.removeLast(); future.append(current) }
        else { future.removeLast(); past.append(current) }
        begin()
        if reader.columns.position != nil {
            if let column = saved.column { reader.showColumn(column) }
            else { reader.focusColumn(on: page, at: saved.point) }
        } else {
            reader.fitsWidth = saved.fitsWidth
            view.scaleFactor = saved.scale
            view.go(to: page)
            view.layoutSubtreeIfNeeded()
            if let clip = view.documentView?.enclosingScrollView?.contentView {
                let target = CGPoint(x: saved.fraction.x * view.bounds.width, y: saved.fraction.y * view.bounds.height)
                let actual = clip.convert(view.convert(saved.point, from: page), from: view)
                let desired = clip.convert(target, from: view)
                let rect = clip.bounds.offsetBy(dx: actual.x - desired.x, dy: actual.y - desired.y)
                clip.scroll(to: clip.constrainBoundsRect(rect).origin)
            }
        }
        observeScroll()
        anchor = Anchor(position: saved,
                        viewport: view.documentView?.enclosingScrollView?.contentView.bounds,
                        viewSize: view.bounds.size,
                        scale: view.scaleFactor,
                        fitsWidth: reader.fitsWidth)
        view.showMarker(view.convert(saved.marker, from: page))
        arrived(at: page, y: saved.chapterY)
    }
}

extension Reader {
    // PDFKit synthesizes numeric labels even when the file has no PageLabels.
    var printedLabel: String? {
        guard let page = view.currentPage else { return nil }
        return printedLabel(for: page)
    }

    func printedLabel(for page: PDFPage) -> String? {
        guard let catalog = view.document?.documentRef?.catalog,
              CGPDFDictionaryGetDictionary(catalog, "PageLabels", nil) else { return nil }
        return page.label
    }
}

private final class Indicator: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class NoteEmphasisOverlay: NSView {
    private weak var pdfView: ReadingView?
    let regions: [NoteEmphasisRegion]

    init(regions: [NoteEmphasisRegion], view: ReadingView) {
        self.regions = regions
        self.pdfView = view
        super.init(frame: view.bounds)
        wantsLayer = true
        autoresizingMask = [.width, .height]
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let pdfView, let doc = pdfView.document else { return }
        let fill = NSColor.systemBlue.withAlphaComponent(0.20)
        let stroke = NSColor.systemBlue.withAlphaComponent(0.88)
        for region in regions {
            guard let page = doc.page(at: region.pageIndex) else { continue }
            for pageRect in region.lineRects {
                let viewRect = pdfView.convert(pageRect, from: page).insetBy(dx: -3, dy: -2)
                guard viewRect.intersects(bounds) else { continue }
                let path = NSBezierPath(roundedRect: viewRect, xRadius: 4, yRadius: 4)
                fill.setFill()
                path.fill()
                stroke.setStroke()
                path.lineWidth = 2.0
                path.stroke()
            }
        }
    }
}

/// Frosted capsule shared by transient notices and the undo toast.
private class NoticePill: FloatingSurface {
    let stack = NSStackView()

    /// `success`: something was done, rather than something to know.
    init(message: String, success: Bool) {
        super.init(material: .hudWindow, radius: 16)
        let icon = NSImageView(image: Theme.symbol(success ? "checkmark.circle.fill" : "info.circle.fill",
                                                   success ? tr("完成") : tr("提示"), size: 13, weight: .medium))
        icon.contentTintColor = success ? Theme.statusGreen : Theme.textSecondary
        icon.setContentHuggingPriority(.required, for: .horizontal)
        icon.setContentCompressionResistancePriority(.required, for: .horizontal)
        let label = NSTextField(labelWithString: message)
        label.font = .systemFont(ofSize: 12.5, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        stack.setViews([icon, label], in: .leading)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12)
        ])
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    /// Centers the capsule above the bottom edge of `view`, never wider than the view.
    func place(in view: NSView, bottom: CGFloat) {
        let width = min(ceil(stack.fittingSize.width) + 24, max(80, view.bounds.width - 24))
        frame = CGRect(x: floor(view.bounds.midX - width / 2), y: bottom, width: width, height: 32)
        autoresizingMask = [.minXMargin, .maxXMargin]
    }
}

private final class PassiveNoticePill: NoticePill {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

extension NSView {
    /// A notice that stays until the caller takes it away.
    func addNotice(_ text: String, bottom: CGFloat) -> NSView {
        let notice = PassiveNoticePill(message: text, success: false)
        notice.setAccessibilityLabel(text)
        notice.place(in: self, bottom: bottom)
        addSubview(notice)
        notice.fadeIn()
        return notice
    }
}

private final class ActionToastView: NoticePill {
    private let onAction: () -> Void

    init(message: String, actionTitle: String, onAction: @escaping () -> Void) {
        self.onAction = onAction
        super.init(message: message, success: true)
        let button = PillButton(title: actionTitle, target: self, action: #selector(trigger))
        button.controlSize = .small
        button.restyle()
        button.setAccessibilityLabel(actionTitle)
        stack.addArrangedSubview(button)
        stack.spacing = 8
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    @objc private func trigger() {
        removeFromSuperview()
        onAction()
    }
}

extension ReadingView {
    func clearIndicator() {
        returnMarker?.removeFromSuperview()
        navigationNotice?.removeFromSuperview()
        clearEmphasis()
    }

    func clearEmphasis() {
        emphasisOverlay?.removeFromSuperview()
        emphasisOverlay = nil
        emphasisShownAt = nil
        emphasisClipOrigin = nil
        emphasisScale = nil
    }

    func handleViewportReposition() {
        guard let overlay = emphasisOverlay else { return }
        // Keep the highlight alive during initial PDFKit/AppKit layout and scroll settle,
        // redrawing it so it stays aligned to page coordinates.
        let elapsed = emphasisShownAt.map { Date().timeIntervalSince($0) } ?? .greatestFiniteMagnitude
        if elapsed < 0.35 || reader?.isResizingViewport == true || reader?.navigatingSearch == true {
            overlay.needsDisplay = true
            emphasisClipOrigin = documentView?.enclosingScrollView?.contentView.bounds.origin
            emphasisScale = scaleFactor
            return
        }
        let currentOrigin = documentView?.enclosingScrollView?.contentView.bounds.origin
        let moved = switch (emphasisClipOrigin, currentOrigin) {
        case let (saved?, now?): hypot(now.x - saved.x, now.y - saved.y) > 24
        default: false
        }
        let zoomed = emphasisScale.map { abs(scaleFactor - $0) > 0.005 } ?? false
        if moved || zoomed {
            clearEmphasis()
        } else {
            overlay.needsDisplay = true
        }
    }

    func showEmphasis(regions: [NoteEmphasisRegion]) {
        clearEmphasis()
        guard !regions.isEmpty else { return }
        let overlay = NoteEmphasisOverlay(regions: regions, view: self)
        overlay.frame = bounds
        addSubview(overlay)
        emphasisOverlay = overlay
        emphasisShownAt = Date()
        emphasisClipOrigin = documentView?.enclosingScrollView?.contentView.bounds.origin
        emphasisScale = scaleFactor
        overlay.needsDisplay = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak overlay, weak self] in
            guard let overlay else { return }
            overlay.fadeOutAndRemove {
                if self?.emphasisOverlay === overlay {
                    self?.emphasisOverlay = nil
                    self?.emphasisShownAt = nil
                    self?.emphasisClipOrigin = nil
                    self?.emphasisScale = nil
                }
            }
        }
    }

    func showMarker(_ rect: CGRect) {
        let marker = Indicator(labelWithString: "")
        let frame = rect.insetBy(dx: -3, dy: -3).intersection(bounds)
        guard !frame.isNull else { return }
        marker.frame = frame
        marker.wantsLayer = true
        marker.layer?.backgroundColor = NSColor.systemYellow.withAlphaComponent(0.4).cgColor
        marker.layer?.cornerRadius = 4
        marker.autoresizingMask = [.minXMargin, .maxXMargin]
        returnMarker = marker
        addSubview(marker)
        // Fully gone before the 1.6 s mark that the navigation tests rely on.
        dismiss(marker, after: 1.25)
    }

    func showNotice(_ text: String, success: Bool = false) {
        returnMarker?.removeFromSuperview()
        navigationNotice?.removeFromSuperview()
        undoNotice?.removeFromSuperview()
        let notice = PassiveNoticePill(message: text, success: success)
        notice.setAccessibilityLabel(text)
        notice.place(in: self, bottom: noticeBottom)
        navigationNotice = notice
        addSubview(notice)
        notice.fadeIn()
        dismiss(notice, after: 1.35)
    }

    func showUndoNotice(_ text: String, actionTitle: String = tr("撤销"), onAction: @escaping () -> Void) {
        navigationNotice?.removeFromSuperview()
        undoNotice?.removeFromSuperview()
        let toast = ActionToastView(message: text, actionTitle: actionTitle, onAction: onAction)
        toast.place(in: self, bottom: noticeBottom)
        addSubview(toast)
        toast.fadeIn()
        undoNotice = toast
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) { [weak toast, weak self] in
            toast?.fadeOutAndRemove {
                if self?.undoNotice === toast { self?.undoNotice = nil }
            }
        }
    }

    private func dismiss(_ indicator: NSView, after delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak indicator] in
            indicator?.fadeOutAndRemove()
        }
    }
}
