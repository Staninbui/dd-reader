import PDFKit

@MainActor
final class DocumentSearch: NSObject {
    enum State: Equatable {
        case idle
        case searching
        case ready
        case noMatches
        case noTextLayer
    }

    struct Match {
        let pageIndex: Int
        let selection: PDFSelection
        let lineRects: [CGRect]
        let bounds: CGRect
    }

    private struct SavedState {
        weak var document: PDFDocument?
        let pageIndex: Int
        let point: CGPoint
        let fraction: CGPoint
        let scale: CGFloat
        let column: ColumnPosition?
        let fitsWidth: Bool
        let clipOrigin: CGPoint?
        let viewSize: CGSize
        let chapterY: CGFloat?
        let selection: PDFSelection?
        let wasQuery: Bool
        let sentence: SentenceScope?
        let hadPreview: Bool
        let navigationAnchor: Navigation.SavedAnchor?
    }

    static let currentColor = NSColor.systemOrange.withAlphaComponent(0.65)
    static let otherColor = NSColor.systemYellow.withAlphaComponent(0.35)

    private weak var reader: Reader?
    private var view: ReadingView? { reader?.view }
    private weak var activeDocument: PDFDocument?
    private weak var clip: NSClipView?
    private weak var overlay: SearchHighlightOverlay?
    private var savedState: SavedState?
    private var token: UInt64 = 0
    private var task: Task<Void, Never>?

    private(set) var isActive = false
    private(set) var query = ""
    private(set) var state: State = .idle
    private(set) var matches: [Match] = []
    private(set) var currentIndex: Int?
    /// Scanned pages the last search passed over, because their text is not recognized yet.
    private(set) var unreadScans = 0
    var isSearching: Bool { state == .searching }
    var onChange: (() -> Void)?
    var onNavigateMatch: (() -> Void)?
    var onClose: (() -> Void)?
    var safeTopInset: CGFloat = 56
    var pageBatchSize: Int = 4
    var onBatchYield: (@MainActor () async -> Void)?

    var statusText: String {
        switch state {
        case .idle:
            return ""
        case .searching:
            guard !matches.isEmpty, let index = currentIndex else { return tr("搜索中…") }
            return "\(index + 1) / \(matches.count)…"
        case .ready:
            guard !matches.isEmpty, let index = currentIndex else { return "" }
            return "\(index + 1) / \(matches.count)"
        case .noMatches:
            return tr("无匹配")
        case .noTextLayer:
            return tr("无文字层")
        }
    }

    init(_ reader: Reader) {
        self.reader = reader
        super.init()
        let center = NotificationCenter.default
        center.addObserver(
            self, selector: #selector(documentChanged),
            name: .PDFViewDocumentChanged, object: reader.view
        )
        for name in [Notification.Name.PDFViewPageChanged, .PDFViewScaleChanged] {
            center.addObserver(self, selector: #selector(redrawOverlay), name: name, object: reader.view)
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
        center.addObserver(self, selector: #selector(redrawOverlay), name: NSView.boundsDidChangeNotification, object: current)
    }

    @objc private func redrawOverlay() {
        observeScroll()
        overlay?.needsDisplay = true
    }

    func pageLightChanged() { overlay?.needsDisplay = true }

    @objc private func documentChanged() {
        observeScroll()
        guard let view else { return }
        if view.document !== activeDocument {
            reset()
        } else {
            overlay?.needsDisplay = true
        }
    }

    func open() {
        guard let reader, let view, let doc = view.document else { return }
        if !isActive || activeDocument !== doc {
            reader.history?.flushCurrent()
            activeDocument = doc
            savedState = captureState(reader: reader, view: view, doc: doc)
            isActive = true
            onChange?()
        }
    }

    func search(_ text: String) {
        cancelTask()
        query = text
        matches.removeAll()
        currentIndex = nil
        unreadScans = 0
        clearHighlights()

        guard let view, let doc = view.document else {
            state = .idle
            onChange?()
            return
        }
        if !isActive { open() }
        activeDocument = doc

        let normalized = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard !normalized.isEmpty else {
            state = .idle
            onChange?()
            return
        }

        let runToken = token
        let totalPages = doc.pageCount
        state = .searching
        onChange?()

        task = Task { @MainActor [weak self, weak doc] in
            guard let self else { return }
            var anyText = false
            var pageIndex = 0
            var jumped = false

            while pageIndex < totalPages {
                guard !Task.isCancelled, self.token == runToken,
                      let doc, let currentView = self.view, currentView.document === doc else { return }

                let batchEnd = min(totalPages, pageIndex + max(1, self.pageBatchSize))
                var batch: [Match] = []
                for i in pageIndex..<batchEnd {
                    guard let page = doc.page(at: i) else { continue }
                    let hasText = self.reader?.hasTextLayer(page) ?? (page.numberOfCharacters > 0)
                    guard hasText else {
                        if self.reader?.scans.isUnread(page) == true { self.unreadScans += 1 }
                        continue
                    }
                    anyText = true
                    batch.append(contentsOf: Self.findMatches(of: normalized, on: page, pageIndex: i))
                }
                pageIndex = batchEnd

                guard !Task.isCancelled, self.token == runToken,
                      self.view?.document === doc else { return }

                if !batch.isEmpty {
                    self.matches.append(contentsOf: batch)
                    if self.currentIndex == nil {
                        self.currentIndex = 0
                    }
                    self.applyHighlights()
                    if !jumped, let idx = self.currentIndex {
                        jumped = true
                        self.scrollToMatch(at: idx)
                    }
                    self.onChange?()
                }

                if pageIndex < totalPages {
                    if let hook = self.onBatchYield {
                        await hook()
                    } else {
                        await Task.yield()
                    }
                }
            }

            guard !Task.isCancelled, self.token == runToken,
                  let doc, self.view?.document === doc else { return }

            if !anyText {
                self.state = .noTextLayer
            } else if self.matches.isEmpty {
                self.state = .noMatches
            } else {
                self.state = .ready
            }
            self.onChange?()
        }
    }

    func next() {
        guard !matches.isEmpty else { return }
        currentIndex = ((currentIndex ?? -1) + 1) % matches.count
        applyHighlights()
        if let idx = currentIndex { scrollToMatch(at: idx) }
        onChange?()
    }

    func previous() {
        guard !matches.isEmpty else { return }
        let count = matches.count
        currentIndex = ((currentIndex ?? 0) - 1 + count) % count
        applyHighlights()
        if let idx = currentIndex { scrollToMatch(at: idx) }
        onChange?()
    }

    func revealCurrentMatch() {
        guard let idx = currentIndex, matches.indices.contains(idx) else { return }
        scrollToMatch(at: idx)
    }

    func close(restore: Bool = true) {
        cancelTask()
        let saved = savedState
        savedState = nil
        isActive = false
        query = ""
        state = .idle
        matches.removeAll()
        currentIndex = nil
        clearHighlights()
        if restore, let saved {
            restoreState(saved)
        }
        onChange?()
        onClose?()
    }

    func reset() {
        cancelTask()
        savedState = nil
        activeDocument = view?.document
        isActive = false
        query = ""
        state = .idle
        matches.removeAll()
        currentIndex = nil
        clearHighlights()
        onChange?()
    }

    func waitUntilFinished() async {
        await task?.value
    }

    private func cancelTask() {
        token &+= 1
        task?.cancel()
        task = nil
    }

    private func clearHighlights() {
        view?.highlightedSelections = nil
        overlay?.removeFromSuperview()
        overlay = nil
    }

    private func ensureOverlay(in view: ReadingView) -> SearchHighlightOverlay {
        if let overlay, overlay.superview === view {
            overlay.frame = view.bounds
            return overlay
        }
        let layerView = SearchHighlightOverlay(search: self, view: view)
        layerView.frame = view.bounds
        layerView.autoresizingMask = [.width, .height]
        view.addSubview(layerView)
        overlay = layerView
        return layerView
    }

    private func applyHighlights() {
        guard let view else { return }
        guard !matches.isEmpty else {
            clearHighlights()
            return
        }
        observeScroll()
        var ordered: [PDFSelection] = []
        ordered.reserveCapacity(matches.count)
        var activeSelection: PDFSelection?
        for (index, match) in matches.enumerated() {
            if index == currentIndex {
                match.selection.color = Self.currentColor
                activeSelection = match.selection
            } else {
                match.selection.color = Self.otherColor
                ordered.append(match.selection)
            }
        }
        if let activeSelection { ordered.append(activeSelection) }
        view.highlightedSelections = ordered
        let layerView = ensureOverlay(in: view)
        layerView.needsDisplay = true
    }

    private func scrollToMatch(at index: Int) {
        guard let reader, let view, let doc = view.document,
              matches.indices.contains(index) else { return }
        let match = matches[index]
        guard let page = doc.page(at: match.pageIndex) else { return }

        reader.navigatingSearch = true
        defer { reader.navigatingSearch = false }

        if reader.columns.position != nil {
            reader.focusColumn(on: page, at: CGPoint(x: match.bounds.midX, y: match.bounds.midY))
        }
        let safe = CGRect(
            x: view.bounds.minX,
            y: view.bounds.minY,
            width: view.bounds.width,
            height: max(40, view.bounds.height - safeTopInset)
        ).insetBy(dx: 14, dy: 14)

        let currentRect = view.convert(match.bounds, from: page)
        if !safe.contains(currentRect) {
            view.go(to: page)
            view.layoutSubtreeIfNeeded()
            if let clip = view.documentView?.enclosingScrollView?.contentView {
                let rect = view.convert(match.bounds, from: page)
                let desiredY = safe.minY + safe.height * 0.56
                let desiredX = safe.midX
                let actual = clip.convert(CGPoint(x: rect.midX, y: rect.midY), from: view)
                let desired = clip.convert(CGPoint(x: desiredX, y: desiredY), from: view)
                let target = clip.bounds.offsetBy(dx: actual.x - desired.x, dy: actual.y - desired.y)
                clip.scroll(to: clip.constrainBoundsRect(target).origin)
                clip.enclosingScrollView?.reflectScrolledClipView(clip)
            }
        }
        reader.navigation.syncLocation(page: page, chapterY: match.bounds.maxY)
        onNavigateMatch?()
    }

    private func captureState(reader: Reader, view: ReadingView, doc: PDFDocument) -> SavedState? {
        guard let page = view.currentPage, page.document === doc,
              view.bounds.width > 0, view.bounds.height > 0 else { return nil }
        let visible = view.convert(page.bounds(for: view.displayBox), from: page).intersection(view.bounds)
        let selection = view.currentSelection?.copy() as? PDFSelection
        let selectedLine = selection?.selectionsByLine().first {
            $0.pages.first === page && !visible.isNull && visible.intersects(view.convert($0.bounds(for: page), from: page))
        }
        let point: CGPoint
        if let selectedLine {
            let b = selectedLine.bounds(for: page)
            point = CGPoint(x: b.midX, y: b.midY)
        } else if !visible.isNull {
            point = view.convert(CGPoint(x: visible.midX, y: visible.midY), to: page)
        } else {
            let box = page.bounds(for: view.displayBox)
            point = CGPoint(x: box.midX, y: box.midY)
        }
        let local = view.convert(point, from: page)
        let fraction = CGPoint(x: local.x / view.bounds.width, y: local.y / view.bounds.height)
        return SavedState(
            document: doc,
            pageIndex: doc.index(for: page),
            point: point,
            fraction: fraction,
            scale: view.scaleFactor,
            column: reader.currentColumn(),
            fitsWidth: reader.fitsWidth,
            clipOrigin: view.documentView?.enclosingScrollView?.contentView.bounds.origin,
            viewSize: view.bounds.size,
            chapterY: reader.navigation.chapterY,
            selection: selection,
            wasQuery: view.currentSelection != nil && view.currentSelection === reader.querySelection,
            sentence: reader.sentence,
            hadPreview: reader.previewResult != nil,
            navigationAnchor: reader.navigation.currentAnchor()
        )
    }

    private func restoreState(_ saved: SavedState) {
        guard let reader, let view, let doc = view.document, doc === saved.document,
              let page = doc.page(at: saved.pageIndex) else { return }

        reader.navigatingSearch = true
        defer { reader.navigatingSearch = false }

        if reader.columns.position != nil, let column = saved.column {
            reader.showColumn(column)
        } else {
            reader.fitsWidth = saved.fitsWidth
            view.scaleFactor = saved.scale
            view.go(to: page)
            view.layoutSubtreeIfNeeded()
            if let clip = view.documentView?.enclosingScrollView?.contentView {
                if let origin = saved.clipOrigin,
                   abs(view.bounds.width - saved.viewSize.width) < 1,
                   abs(view.bounds.height - saved.viewSize.height) < 1,
                   abs(view.scaleFactor - saved.scale) < 0.0005 {
                    let rect = CGRect(origin: origin, size: clip.bounds.size)
                    clip.scroll(to: clip.constrainBoundsRect(rect).origin)
                } else {
                    let target = CGPoint(x: saved.fraction.x * view.bounds.width, y: saved.fraction.y * view.bounds.height)
                    let actual = clip.convert(view.convert(saved.point, from: page), from: view)
                    let desired = clip.convert(target, from: view)
                    let rect = clip.bounds.offsetBy(dx: actual.x - desired.x, dy: actual.y - desired.y)
                    clip.scroll(to: clip.constrainBoundsRect(rect).origin)
                }
                clip.enclosingScrollView?.reflectScrolledClipView(clip)
            }
        }
        reader.restoreAfterSearch(
            selection: saved.selection,
            wasQuery: saved.wasQuery,
            sentence: saved.sentence,
            hadPreview: saved.hadPreview
        )
        reader.navigation.syncLocation(page: page, chapterY: saved.chapterY)
        if let savedAnchor = saved.navigationAnchor {
            reader.navigation.restoreAnchor(savedAnchor)
        }
    }

    private static func findMatches(of normalizedQuery: String, on page: PDFPage, pageIndex: Int) -> [Match] {
        guard let raw = page.string, !raw.isEmpty else { return [] }
        // Recognized Chinese and Japanese text has a blank after every character, which nobody types,
        // and its lines may be in any order.
        let recognized = PageReading.of(page)
        let text = recognized?.text ?? ScanText.unified(raw)
        func selection(_ part: NSRange) -> PDFSelection? {
            if let recognized { return recognized.selection(part, on: page) }
            return page.selection(for: part)
        }
        let normalizedQuery = ScanText.joined(normalizedQuery, spaced: recognized != nil).text
        let units = Array(text.utf16)
        let end = units.count
        var normUnits: [UInt16] = []
        var origMap: [Int] = []
        normUnits.reserveCapacity(units.count)
        origMap.reserveCapacity(units.count)

        var inSpace = false
        for (idx, u) in units.enumerated() {
            let isWhitespace = u == 32 || u == 10 || u == 13 || u == 9 || u == 0xA0 || u == 0x2029
            if isWhitespace {
                if !inSpace && !normUnits.isEmpty {
                    normUnits.append(32)
                    origMap.append(idx)
                    inSpace = true
                }
            } else {
                normUnits.append(u)
                origMap.append(idx)
                inSpace = false
            }
        }
        guard !normUnits.isEmpty else { return [] }

        let normString = String(utf16CodeUnits: normUnits, count: normUnits.count) as NSString
        var results: [Match] = []
        var searchStart = 0
        while searchStart < normString.length {
            let found = normString.range(
                of: normalizedQuery,
                // Recognized punctuation is narrow, and the reader types the wide kind.
                options: recognized == nil ? .caseInsensitive : [.caseInsensitive, .widthInsensitive],
                range: NSRange(location: searchStart, length: normString.length - searchStart)
            )
            if found.location == NSNotFound || found.length == 0 { break }
            let endIdx = min(origMap.count - 1, found.location + found.length - 1)
            if found.location < origMap.count {
                let origStart = origMap[found.location]
                let origEnd = min(end, origMap[endIdx] + 1)
                if origEnd > origStart,
                   let selection = selection(NSRange(location: origStart, length: origEnd - origStart)) {
                    selection.color = Self.otherColor
                    let part = NSRange(location: origStart, length: origEnd - origStart)
                    let range = recognized?.reading.ranges(of: part).first ?? part
                    let lines = selection.selectionsByLine()
                    let rects = lines.map { $0.bounds(for: page) }.filter { !$0.isNull && !$0.isEmpty }
                    let fallback = WordPreview.bounds(of: range, on: page, selection: selection)
                    let lineRects = rects.isEmpty ? (fallback.isNull ? [] : [fallback]) : rects
                    let bounds = lineRects.reduce(CGRect.null) { $0.union($1) }
                    let resolved = bounds.isNull ? fallback : bounds
                    results.append(Match(pageIndex: pageIndex, selection: selection, lineRects: lineRects, bounds: resolved))
                }
            }
            searchStart = found.location + max(1, found.length)
        }
        return results
    }
}

private final class SearchHighlightOverlay: NSView {
    private weak var search: DocumentSearch?
    private weak var pdfView: ReadingView?

    init(search: DocumentSearch, view: ReadingView) {
        self.search = search
        self.pdfView = view
        super.init(frame: view.bounds)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let search, let pdfView, let doc = pdfView.document, !search.matches.isEmpty else { return }
        let visiblePages = Set(pdfView.visiblePages.map { doc.index(for: $0) })
        guard !visiblePages.isEmpty else { return }

        // On a dimmed page the matches' own color, under the text, is enough; more would wash it out.
        let dimmed = pdfView.isDimmed
        let otherFill = NSColor.systemYellow.withAlphaComponent(dimmed ? 0.08 : 0.36)
        let currentFill = NSColor.systemOrange.withAlphaComponent(dimmed ? 0 : 0.46)
        let currentStroke = NSColor.systemOrange.withAlphaComponent(0.92)

        func drawMatch(_ match: DocumentSearch.Match, isCurrent: Bool) {
            guard visiblePages.contains(match.pageIndex),
                  let page = doc.page(at: match.pageIndex) else { return }
            let dx: CGFloat = isCurrent ? -2.5 : -1.5
            let dy: CGFloat = isCurrent ? -2.0 : -1.0
            let radius: CGFloat = isCurrent ? 3.5 : 2.5
            for pageRect in match.lineRects {
                let viewRect = pdfView.convert(pageRect, from: page).insetBy(dx: dx, dy: dy)
                guard viewRect.intersects(bounds) else { continue }
                let path = NSBezierPath(roundedRect: viewRect, xRadius: radius, yRadius: radius)
                (isCurrent ? currentFill : otherFill).setFill()
                path.fill()
                if isCurrent {
                    currentStroke.setStroke()
                    path.lineWidth = 1.5
                    path.stroke()
                }
            }
        }

        for (index, match) in search.matches.enumerated() where index != search.currentIndex {
            drawMatch(match, isCurrent: false)
        }
        if let active = search.currentIndex, search.matches.indices.contains(active) {
            drawMatch(search.matches[active], isCurrent: true)
        }
    }
}
