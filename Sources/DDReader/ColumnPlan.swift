import Foundation

/// PDF coordinates, top to bottom. Each full-width band interrupts both columns.
struct ColumnPlan {
    let regions: [CGRect]
    let uncertain: Bool

    init(page: CGRect, lines: [CGRect], graphics: [CGRect] = [], captions: [CGRect] = []) {
        let rows = lines.map { $0.intersection(page) }.filter { !$0.isEmpty }
        let body = rows.filter { $0.width >= page.width * 0.21 && $0.width < page.width * 0.52 }
        // A centered title or copyright line can reach just inside the opposite column.
        // Keep it for full-width display, but don't let it narrow the body gutter.
        let candidates = body.filter { $0.maxX <= page.midX || $0.minX >= page.midX }
        let layout = NoteOrdering.detectPageColumns(lineBoxes: candidates, pageBox: page)
        let split = layout.splitX
        let left = body.filter { $0.maxX < split }
        let right = body.filter { $0.minX > split }
        func extent(_ boxes: [CGRect]) -> CGRect { boxes.reduce(.null) { $0.union($1) } }
        let a = extent(left), b = extent(right)
        guard layout.isTwoColumn, left.count >= 3, right.count >= 3,
              min(a.maxY, b.maxY) - max(a.minY, b.minY) > max(left[0].height, right[0].height),
              b.minX - a.maxX < page.width * 0.22 else {
            regions = [page]
            uncertain = rows.filter { $0.width > page.width * 0.56 }.count < 3 || !body.isEmpty && layout.isTwoColumn
            return
        }

        let height = body.map(\.height).sorted()[body.count / 2]
        // A heading number or a detached word can give a prose row three boxes.
        // Look for well-separated cells or repeated column gaps in neighbouring rows.
        let cellWidth = min(a.width, b.width) * 0.75
        var cells: [CGRect] = []
        var tables: [CGRect] = []
        var previous: (row: CGRect, gaps: [ClosedRange<CGFloat>])?
        func finishRow() {
            defer { cells.removeAll(keepingCapacity: true) }
            guard cells.count >= 3, cells.filter({ $0.width < cellWidth }).count >= 3 else { return }
            let row = extent(cells)
            guard row.minX < split, row.maxX > split else { return }
            cells.sort { $0.minX < $1.minX }
            // A table beside a paragraph has cells on only one side. Two independent
            // tables leave a wider break than the gaps between neighbouring cells.
            let leftCells = cells.filter { $0.maxX <= split }
            let rightCells = cells.filter { $0.minX >= split }
            guard leftCells.count >= 2, rightCells.count >= 2 else { return }
            let innerLeft = leftCells[leftCells.count - 1]
            let innerRight = rightCells[0]
            let spacing = min(innerLeft.minX - leftCells[leftCells.count - 2].maxX,
                              rightCells[1].minX - innerRight.maxX)
            guard innerRight.minX - innerLeft.maxX <= 1.5 * max(spacing, b.minX - a.maxX) else { return }
            let gaps = zip(cells, cells.dropFirst()).compactMap { left, right in
                left.maxX < right.minX ? left.maxX...right.minX : nil
            }
            if gaps.filter({ $0.upperBound - $0.lowerBound > height * 1.4 }).count >= 2 {
                tables.append(row)
            } else if let previous, previous.row.minY - row.maxY < height * 1.8,
                      gaps.filter({ gap in previous.gaps.contains { $0.overlaps(gap) } }).count >= 2 {
                tables.append(previous.row.union(row))
            }
            previous = (row, gaps)
        }
        for row in rows.sorted(by: { $0.midY > $1.midY }) {
            if let first = cells.first, first.midY - row.midY > height * 0.45 { finishRow() }
            cells.append(row)
        }
        finishRow()
        let spans = (rows + tables + graphics).filter { $0.minX <= split && $0.maxX >= split }
            .sorted { $0.maxY > $1.maxY }
        var bands: [CGRect] = []
        for span in spans {
            if let last = bands.last, last.minY - span.maxY < height * 1.8 {
                bands[bands.count - 1] = last.union(span)
            } else {
                bands.append(span)
            }
        }
        // The last line of a multi-line caption may end before the gutter.
        // Keep it with the figure only if it continues the preceding wide line.
        if let band = bands.last, graphics.contains(where: { band.intersects($0) }),
           captions.contains(where: { band.contains(CGPoint(x: $0.midX, y: $0.midY)) }) {
            let remaining = rows.filter { $0.midY < band.minY }
            if remaining.count == 1, let tail = remaining.first,
               band.minY - tail.maxY < tail.height * 0.6,
               rows.contains(where: { $0.minY == band.minY && $0.width > page.width * 0.56
                   && abs($0.minX - tail.minX) < tail.height }) {
                bands[bands.count - 1] = band.union(tail)
            }
        }
        var result: [CGRect] = []
        func full(_ rect: CGRect) -> CGRect {
            CGRect(x: page.minX, y: rect.minY, width: page.width, height: rect.height)
        }
        func columns(above bottom: CGFloat, below top: CGFloat) {
            let group = rows.filter { $0.midY > bottom && $0.midY < top }
            guard !group.isEmpty else { return }
            if !group.contains(where: { $0.width >= page.width * 0.21 }) {
                result.append(full(extent(group)))
                return
            }
            for side in [a, b] {
                let part = extent(group.filter { ($0.midX < split) == (side.midX < split) })
                guard !part.isNull else { continue }
                let margin = min(8, (b.minX - a.maxX) / 2)
                let x = min(side.minX, part.minX), end = max(side.maxX, part.maxX)
                result.append(CGRect(x: x - margin, y: part.minY, width: end - x + 2 * margin,
                                     height: part.height).intersection(page))
            }
        }
        var top = page.maxY
        for band in bands {
            columns(above: band.maxY, below: top)
            result.append(full(band))
            top = band.minY
        }
        columns(above: page.minY, below: top)
        regions = result.isEmpty ? [page] : result
        uncertain = result.isEmpty
    }

    func nearest(_ point: CGPoint) -> Int {
        func distance(_ rect: CGRect) -> CGFloat {
            hypot(max(rect.minX - point.x, point.x - rect.maxX, 0),
                  max(rect.minY - point.y, point.y - rect.maxY, 0))
        }
        return regions.indices.min { distance(regions[$0]) < distance(regions[$1]) } ?? 0
    }
}
