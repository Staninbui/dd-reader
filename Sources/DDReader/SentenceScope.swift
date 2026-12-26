import PDFKit

// All offsets are UTF-16, like PDFSelection. Segment the restored paragraph,
// then project the chosen interval back onto the original visual lines.
@MainActor
struct SentenceScope {
    let original: PDFSelection
    let wasQuery: Bool
    let page: PDFPage
    private let paragraph: WordPreview
    private let units: [NSRange]
    private(set) var start: Int
    private(set) var end: Int
    var warning: String?

    init?(_ selection: PDFSelection, wasQuery: Bool, document: PDFDocument) {
        guard let seed = WordPreview(selection, document: document),
              let first = seed.lines.first, let page = document.page(at: first.pageIndex),
              seed.lines.allSatisfy({ $0.pageIndex == first.pageIndex }) else { return nil }
        let point = CGPoint(x: first.bounds.midX, y: first.bounds.midY)
        let column = ColumnSelection(page: page, start: point, free: false, manual: nil)
        guard let paragraph = WordPreview(column.sentenceLines(), on: page, document: document) else { return nil }

        // Every selected fragment must belong to the same block. Never replace
        // a free selection spanning columns with just its first column.
        var anchor = NSRange(location: NSNotFound, length: 0)
        for part in seed.lines {
            // PDFKit may count a trailing newline in the range even when the
            // returned string excludes it. Compare only visible characters.
            let visible = NSRange(location: part.range.location, length: min(part.range.length, part.source.utf16.count))
            guard let line = paragraph.lines.first(where: {
                NSIntersectionRange(visible, $0.range) == visible
            }) else { return nil }
            let offset = part.range.location - line.range.location
            let position = NSRange(location: line.queryRange.location + offset, length: part.source.utf16.count)
            anchor = anchor.location == NSNotFound ? position : NSUnionRange(anchor, position)
        }

        let text = paragraph.spacedQuery as NSString
        let units = SentenceUnits.split(paragraph.spacedQuery)
        let overlaps = units.indices.filter { NSIntersectionRange(units[$0], anchor).length > 0 }
        guard let left = overlaps.first, let right = overlaps.last else { return nil }
        self.original = selection
        self.wasQuery = wasQuery
        self.page = page
        self.paragraph = paragraph
        self.units = units

        let words = units.map { text.substring(with: $0) }
        let boundaries = words.indices.map { SentenceUnits.boundary(after: $0, in: words) }
        let stops = boundaries.indices.filter { boundaries[$0] != .inside }
        if stops.contains(where: { left <= $0 && $0 < right }) {
            start = left
            end = right
            warning = tr("选区跨句，请确认范围")
        } else {
            start = stops.last(where: { $0 < left }).map { $0 + 1 } ?? 0
            end = stops.first(where: { $0 >= right }) ?? units.count - 1
            let beginsMidSentence = start == 0 && paragraph.spacedQuery.first?.isLowercase == true
            let interval = NSUnionRange(units[start], units[end])
            if beginsMidSentence || !stops.contains(end) {
                warning = tr("句界不明，可能跨栏或跨页，请确认")
            } else if boundaries[end] == .uncertain || (start > 0 && boundaries[start - 1] == .uncertain) {
                // A tentative split affects the candidate on either side.
                warning = tr("缩写或变量处句界不明，请确认范围")
            } else if paragraph.needsReview && text.substring(with: interval).contains("\n") {
                warning = tr("断词不确定，请确认范围")
            }
        }
    }

    func canMove(startEdge: Bool, by delta: Int) -> Bool {
        let target = (startEdge ? start : end) + delta
        return units.indices.contains(target) && (startEdge ? target <= end : target >= start)
    }

    mutating func move(startEdge: Bool, by delta: Int) {
        guard canMove(startEdge: startEdge, by: delta) else { return }
        if startEdge { start += delta } else { end += delta }
    }

    func selection() -> PDFSelection? {
        guard let document = page.document else { return nil }
        let range = NSUnionRange(units[start], units[end])
        var pieces: [PDFSelection] = []
        for line in paragraph.lines {
            let overlap = NSIntersectionRange(range, line.queryRange)
            guard overlap.length > 0 else { continue }
            let start = line.range.location + overlap.location - line.queryRange.location
            // Include a removed layout hyphen in the quotation, never the query.
            let end = NSMaxRange(overlap) == NSMaxRange(line.queryRange)
                ? line.range.location + line.source.utf16.count : start + overlap.length
            guard let piece = page.selection(for: NSRange(location: start, length: end - start)) else { return nil }
            pieces.append(piece)
        }
        if pieces.count <= 1 { return pieces.first }
        return ColumnQuote(document: document, pieces: pieces)
    }
}
