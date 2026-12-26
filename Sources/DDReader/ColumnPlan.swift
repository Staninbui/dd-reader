import Foundation

/// PDF coordinates, top to bottom. Each full-width band interrupts both columns.
struct ColumnPlan {
    let regions: [CGRect]
    let uncertain: Bool

    init(page: CGRect, lines: [CGRect], graphics: [CGRect] = []) {
        let rows = lines.map { $0.intersection(page) }.filter { !$0.isEmpty }
        let body = rows.filter { $0.width >= page.width * 0.21 && $0.width < page.width * 0.52 }
        let layout = NoteOrdering.detectPageColumns(lineBoxes: body, pageBox: page)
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
        // Tables often have no glyph in the gutter. Several cells sharing a baseline
        // across both columns belong to a single full-width row.
        var cells: [CGRect] = []
        var tables: [CGRect] = []
        func finishRow() {
            if cells.count >= 3 { tables.append(extent(cells)) }
            cells.removeAll(keepingCapacity: true)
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
