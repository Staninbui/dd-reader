import PDFKit

struct ColumnPosition: Codable, Equatable, Sendable {
    let page: Int
    let region: Int
    let y: CGFloat
}

@MainActor
struct ColumnReading {
    struct StepOrigin {
        let position: ColumnPosition
        let x: CGFloat
        let scale: CGFloat

        func matches(page: Int, region: Int) -> Bool {
            position.page == page && position.region == region
        }
    }

    var position: ColumnPosition?
    var viewport: CGRect?
    var stepOrigin: StepOrigin?
    var showedUncertainNotice = false
    var appliedScale: CGFloat?
    var manualScale: CGFloat?
    private var cached: (page: PDFPage, plan: ColumnPlan)?

    mutating func plan(for page: PDFPage, reader: Reader) -> ColumnPlan {
        if let cached, cached.page === page { return cached.plan }
        let box = page.bounds(for: reader.view.displayBox)
        let source = reader.scans.originalPage(for: page) ?? page
        var lines: [CGRect] = []
        var captions: [CGRect] = []
        var bottom = box.minY
        if page.rotation == 0, reader.scans.status(of: page) == .ownText,
           source.numberOfCharacters < 18000, !PageReading.isUpright(source) {
            let rows = ColumnSelection.rows(of: source)
            lines = rows.map(\.box)
            captions = rows.filter(\.isCaption).map(\.box)
            // Exclude the isolated page number from both text and ink detection.
            // Otherwise the number can join two short last lines into a false figure.
            if let last = rows.min(by: { $0.box.midY < $1.box.midY }),
               last.box.midY < box.minY + box.height * 0.1, last.words.count == 1,
               let word = last.words.first, let text = source.string as NSString?,
               text.substring(with: word.range).range(of: #"^\d+(-\d+)?$"#, options: .regularExpression) != nil,
               !lines.contains(where: { $0 != last.box && $0.midY <= last.box.maxY }) {
                lines.removeAll { $0 == last.box }
                bottom = last.box.maxY
            }
        }
        var plan = ColumnPlan(page: box, lines: lines)
        if plan.regions.count > 1 {
            let graphics = Self.figureBands(source, box: box, lines: lines, bottom: bottom)
            if !graphics.isEmpty {
                plan = ColumnPlan(page: box, lines: lines, graphics: graphics, captions: captions)
            }
        }
        cached = (page, plan)
        return plan
    }

    /// Look for ink on both sides in gaps between text rows. Render the original page only,
    /// without highlights, OCR or display filters. Bitmap rows run down from the top.
    private static func figureBands(_ page: PDFPage, box: CGRect, lines: [CGRect], bottom: CGFloat) -> [CGRect] {
        let size = 512
        guard let source = page.pageRef,
              let c = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0),
              let pixels = c.data?.assumingMemoryBound(to: UInt8.self) else { return [] }
        c.setFillColor(gray: 1, alpha: 1)
        c.fill(CGRect(x: 0, y: 0, width: size, height: size))
        c.scaleBy(x: CGFloat(size) / box.width, y: CGFloat(size) / box.height)
        c.translateBy(x: -box.minX, y: -box.minY)
        c.drawPDFPage(source)
        let unit = box.height / CGFloat(size)
        let rows = lines.filter { $0.width > box.width * 0.21 }.sorted { $0.maxY > $1.maxY }
        var top = box.maxY
        var bands: [CGRect] = []
        for row in rows + [CGRect(x: box.minX, y: bottom, width: 0, height: 0)] {
            let bottom = max(box.minY, row.maxY)
            defer { top = min(top, row.minY) }
            guard top - bottom > 32 else { continue }
            let start = Int((box.maxY - top) / unit) + 2
            let end = Int((box.maxY - bottom) / unit) - 2
            guard end > start else { continue }
            // A gap between long lines can contain two independent sets of table
            // cells. Look for ink across the gutter or a shared caption below them.
            let labels = lines.filter { $0.midY > bottom && $0.midY < top }
            let separate = labels.contains { $0.maxX < box.midX } && labels.contains { $0.minX > box.midX }
            var joined = !separate || (row.minX < box.midX && row.maxX > box.midX)
            var left = false, right = false
            for y in start..<end {
                let line = UnsafeBufferPointer(start: pixels + y * size, count: size)
                left = left || line[32..<240].contains { $0 < 235 }
                right = right || line[272..<480].contains { $0 < 235 }
                joined = joined || line[(size / 2 - 3)..<(size / 2 + 3)].contains { $0 < 235 }
                if left && right && joined {
                    bands.append(CGRect(x: box.minX, y: bottom, width: box.width, height: top - bottom))
                    break
                }
            }
        }
        return bands
    }
}

extension Reader {
    private var columnClip: NSClipView? { view.documentView?.enclosingScrollView?.contentView }

    /// A manual scroll supersedes the last keyboard stop.
    func currentColumn() -> ColumnPosition? {
        guard let position = columns.position else { return nil }
        guard columns.viewport != columnClip?.bounds, let page = view.currentPage,
              let index = view.document?.index(for: page) else { return position }
        let point = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: page)
        let plan = columns.plan(for: page, reader: self)
        return ColumnPosition(page: index, region: plan.nearest(point), y: point.y)
    }

    func toggleColumnReading(pointer: CGPoint? = nil) {
        guard let doc = view.document, let current = view.currentPage else { return }
        let selection = view.currentSelection?.selectionsByLine().first { line in
            guard let page = line.pages.first else { return false }
            return view.convert(line.bounds(for: page), from: page).intersects(view.bounds)
        }
        let page = selection?.pages.first ?? current
        let box = page.bounds(for: view.displayBox)
        let visible = view.convert(view.bounds, to: page)
        let target = selection?.bounds(for: page) ?? visible
        let point = CGPoint(x: target.midX, y: target.midY)
        if let saved = currentColumn(), let active = doc.page(at: saved.page) {
            let focus = selection == nil ? active : page
            columns = ColumnReading()
            fitWidth()
            pan(to: CGPoint(x: focus.bounds(for: view.displayBox).midX,
                            y: selection == nil ? saved.y : point.y), on: focus)
        } else if selection == nil, let pointer, view.bounds.contains(pointer),
                  let pointed = view.page(for: pointer, nearest: false) {
            focusColumn(on: pointed, at: view.convert(pointer, to: pointed))
        } else if selection == nil && visible.maxY >= box.maxY - 1 && visible.contains(CGPoint(x: box.midX, y: visible.midY)) {
            showColumn(ColumnPosition(page: doc.index(for: page), region: 0, y: box.maxY))
        } else {
            focusColumn(on: page, at: point)
        }
        history?.flushCurrent()
    }

    func focusColumn(on page: PDFPage, at point: CGPoint) {
        guard let index = view.document?.index(for: page) else { return }
        let plan = columns.plan(for: page, reader: self)
        showColumn(ColumnPosition(page: index, region: plan.nearest(point), y: point.y))
    }

    private func pan(to point: CGPoint, on page: PDFPage) {
        view.layoutSubtreeIfNeeded()
        guard let clip = columnClip else { return }
        let actual = clip.convert(view.convert(point, from: page), from: view)
        let rect = clip.bounds.offsetBy(dx: actual.x - clip.bounds.midX, dy: actual.y - clip.bounds.midY)
        clip.scroll(to: clip.constrainBoundsRect(rect).origin)
        clip.enclosingScrollView?.reflectScrolledClipView(clip)
    }

    // Keep the last line clear of the floating page controls.
    private var columnHeight: CGFloat {
        max(1, view.bounds.height - 2 * max(20, view.noticeBottom + 4))
    }

    /// A pinch can change PDFKit's scale before the next key press or layout pass.
    func rememberColumnZoom(at position: ColumnPosition) -> Bool {
        guard let applied = columns.appliedScale, abs(applied - view.scaleFactor) > 0.000001,
              let page = view.document?.page(at: position.page) else { return false }
        let plan = columns.plan(for: page, reader: self)
        guard plan.regions[position.region].width < page.bounds(for: view.displayBox).width else { return false }
        columns.manualScale = view.scaleFactor
        columns.stepOrigin = nil
        return true
    }

    func resizeColumnViewport(to frame: CGRect, at position: ColumnPosition) {
        var origin: ColumnReading.StepOrigin?
        if !rememberColumnZoom(at: position), let zoom = columns.manualScale,
           let page = view.document?.page(at: position.page) {
            let rect = columns.plan(for: page, reader: self).regions[position.region]
            let visible = view.convert(view.bounds, to: page)
            if rect.width < page.bounds(for: view.displayBox).width, visible.width < rect.width {
                // Keep the same left edge when the sidebar changes the available width.
                let x = visible.minX + frame.width / (2 * zoom)
                origin = ColumnReading.StepOrigin(position: position, x: x, scale: zoom)
            }
        }
        view.frame = frame
        showColumn(position, stepOrigin: origin)
    }

    private func scale(for rect: CGRect, in plan: ColumnPlan, page: PDFPage) -> CGFloat {
        if rect.width < page.bounds(for: view.displayBox).width, let manual = columns.manualScale { return manual }
        let size = page.rotation % 180 == 0 ? rect.size : CGSize(width: rect.height, height: rect.width)
        let width = max(1, view.bounds.width - 32) / max(1, size.width)
        let whole = plan.uncertain || (plan.regions.count > 1 && rect.width == page.bounds(for: view.displayBox).width)
        let height = columnHeight / max(1, size.height)
        return min(view.maxScaleFactor, max(view.minScaleFactor, whole ? min(width, height) : width))
    }

    private func limits(_ rect: CGRect, scale: CGFloat) -> (top: CGFloat, bottom: CGFloat, stride: CGFloat) {
        let screen = columnHeight / scale
        let distance = max(0, rect.height - screen)
        // Spread the overlap evenly so that the last key press never moves just a few pixels.
        let steps = ceil(distance / (screen * 0.92))
        return (rect.midY + distance / 2, rect.midY - distance / 2, steps > 0 ? distance / steps : screen)
    }

    func showColumn(_ position: ColumnPosition, stepOrigin: ColumnReading.StepOrigin? = nil) {
        guard let page = view.document?.page(at: position.page) else { return }
        let plan = columns.plan(for: page, reader: self)
        let index = min(max(0, position.region), plan.regions.count - 1)
        let rect = plan.regions[index]
        let zoom = scale(for: rect, in: plan, page: page)
        let range = limits(rect, scale: zoom)
        // A manually scrolled center can be closer to an edge than the first or
        // last fitted screen. Include it only in the region where the walk began.
        let anchor = stepOrigin.flatMap { $0.matches(page: position.page, region: index) ? $0.position.y : nil }
        let top = max(range.top, anchor ?? range.top)
        let bottom = min(range.bottom, anchor ?? range.bottom)
        let stop = min(top, max(bottom, position.y))
        // Stops within the stepping tolerance are one stop. Prefer the saved viewport.
        let y = anchor.flatMap { abs($0 - stop) <= 0.01 ? $0 : nil } ?? stop
        fitsWidth = false
        if view.currentPage !== page { view.go(to: page) }
        // Scrolling from a column into a wide figure keeps the column's pan and zoom.
        // Restore that viewport only at the original stop, fitting the figure elsewhere.
        if let stepOrigin, anchor == y, plan.regions.count > 1,
           rect.width == page.bounds(for: view.displayBox).width,
           abs(stepOrigin.x - rect.midX) > 1 || y != rect.midY {
            view.scaleFactor = min(view.maxScaleFactor, max(view.minScaleFactor, stepOrigin.scale))
            pan(to: CGPoint(x: stepOrigin.x, y: y), on: page)
        } else {
            view.scaleFactor = zoom
            let visibleWidth = view.bounds.width / zoom
            var x = rect.midX
            if columns.manualScale != nil, rect.width < page.bounds(for: view.displayBox).width,
               visibleWidth < rect.width {
                // Each new column starts at its leading margin. Within a column, keep
                // the horizontal position the reader chose before stepping.
                x = rect.minX + visibleWidth / 2
                if let stepOrigin, anchor != nil { x = stepOrigin.x }
            }
            pan(to: CGPoint(x: x, y: y), on: page)
        }
        columns.position = ColumnPosition(page: position.page, region: index, y: y)
        columns.viewport = columnClip?.bounds
        columns.stepOrigin = stepOrigin
        columns.appliedScale = view.scaleFactor
        if plan.uncertain && !columns.showedUncertainNotice {
            columns.showedUncertainNotice = true
            view.showNotice(tr("无法确认分栏，显示整页"))
        }
    }

    // At the top of the document, centering the title and authors can produce
    // the same viewport. Keep one stop without renumbering saved regions.
    private func openingBandCount(_ plan: ColumnPlan, page: PDFPage) -> Int {
        let box = page.bounds(for: view.displayBox)
        let zoom = scale(for: plan.regions[0], in: plan, page: page)
        let center = box.maxY - (view.bounds.height / 2 - view.pageBreakMargins.top) / zoom
        return plan.regions.prefix {
            $0.width == box.width && $0.midY >= center &&
                scale(for: $0, in: plan, page: page) == zoom
        }.count
    }

    func stepColumn(forward: Bool) {
        guard let current = currentColumn(), let doc = view.document,
              let page = doc.page(at: current.page) else { return }
        let plan = columns.plan(for: page, reader: self)
        let rect = plan.regions[current.region]
        let zoomChanged = rememberColumnZoom(at: current)
        let range = limits(rect, scale: scale(for: rect, in: plan, page: page))
        // A jump or manual scroll may start between standard stops. Use that exact
        // point as the origin even when stepping back into its column from another page.
        let origin: ColumnReading.StepOrigin
        if columns.viewport == columnClip?.bounds, let saved = columns.stepOrigin {
            origin = saved
        } else {
            let center = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: page)
            let x = zoomChanged ? rect.minX + view.bounds.width / (2 * view.scaleFactor) : center.x
            origin = ColumnReading.StepOrigin(position: current, x: x, scale: view.scaleFactor)
        }
        let start = origin.matches(page: current.page, region: current.region) ? origin.position.y : range.top
        let offset = (start - current.y) / range.stride
        let next = forward ? floor(offset + 0.001) + 1 : ceil(offset - 0.001) - 1
        var index = current.region, number = current.page
        var y = start - next * range.stride
        // A fitted figure has just one standard stop. Its manual origin is also
        // reachable from that stop before we leave the region in either direction.
        if forward ? current.y <= min(range.bottom, start) + 0.01 : current.y >= max(range.top, start) - 0.01 {
            index += forward ? 1 : -1
            if number == 0 && index > 0 {
                let opening = openingBandCount(plan, page: page)
                if index < opening { index = forward ? opening : 0 }
            }
            if !plan.regions.indices.contains(index) {
                number += forward ? 1 : -1
                guard (0..<doc.pageCount).contains(number), let other = doc.page(at: number) else { return }
                index = forward ? 0 : columns.plan(for: other, reader: self).regions.count - 1
            }
            y = forward ? .greatestFiniteMagnitude : -.greatestFiniteMagnitude
        }
        showColumn(ColumnPosition(page: number, region: index, y: y), stepOrigin: origin)
    }
}
