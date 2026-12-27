import PDFKit

/// A recognized page the way it reads (`ReadingOrder`). Kept while the page is, since finding out where every
/// character stands takes PDFKit a moment. A page with ordinary text has none and is read as it is.
@MainActor
final class PageReading {
    private struct Letter {
        let range: NSRange
        let box: CGRect
    }

    private static let known = NSMapTable<PDFPage, PageReading>.weakToStrongObjects()

    let reading: ReadingOrder.Reading
    private let letters: [Letter]

    var text: String { reading.text }
    var plain: String { reading.plain }

    static func of(_ page: PDFPage) -> PageReading? {
        guard let raw = page.string, ScanText.isSpaced(raw) else { return nil }
        if let found = known.object(forKey: page), found.reading.raw == raw { return found }
        let made = PageReading(page, raw)
        known.setObject(made, forKey: page)
        return made
    }

    private init(_ page: PDFPage, _ raw: String) {
        let lines = ColumnSelection.rows(of: page)
        letters = lines.flatMap { line in line.words.map { Letter(range: $0.range, box: $0.box) } }
        // On an upright page the lines say nothing about the order.
        reading = ReadingOrder.read(raw, rows: Self.isUpright(page) ? [] : lines.map {
            ReadingOrder.Row(ranges: $0.ranges(from: 0, through: $0.words.count - 1), box: $0.box)
        })
    }

    static func isUpright(_ page: PDFPage) -> Bool {
        guard let text = page.string, let all = page.selection(for: NSRange(location: 0, length: page.numberOfCharacters)) else { return false }
        return ScanText.isUpright(lines: all.selectionsByLine().map { $0.bounds(for: page) }, text: text)
    }

    /// A part of the reading, marked on the page. It may be made of stretches from several places in the file.
    func selection(_ part: NSRange, on page: PDFPage) -> PDFSelection? {
        let pieces = reading.ranges(of: part).compactMap { page.selection(for: $0) }
        guard pieces.count > 1, let document = page.document else { return pieces.first }
        return ColumnQuote(document: document, pieces: pieces)
    }

    var isScrambled: Bool { reading.isScrambled }

    /// What a selection on a recognized page says, nil on others. It may be made of several pieces of one line.
    static func text(of selection: PDFSelection) -> String? {
        guard let first = selection.pages.first, of(first) != nil else { return nil }
        let pieces = selection.selectionsByLine().compactMap { piece -> (text: String, box: CGRect)? in
            guard let page = piece.pages.first, let text = piece.string else { return nil }
            return (text, piece.bounds(for: page))
        }
        return ReadingOrder.text(of: pieces)
    }

    /// Everything between two points as the page reads, as far as the characters nearest to them.
    func selection(from start: CGPoint, to end: CGPoint, on page: PDFPage) -> PDFSelection? {
        guard let first = nearest(to: start), let last = nearest(to: end) else { return nil }
        let low = min(first, last)
        return selection(NSRange(location: low, length: max(first, last) - low + 1), on: page)
    }

    private func nearest(to point: CGPoint) -> Int? {
        func away(_ letter: Letter) -> (CGFloat, CGFloat) {
            let box = letter.box
            // The line comes first, then the place in it.
            return (max(box.minY - point.y, point.y - box.maxY, 0).rounded(), max(box.minX - point.x, point.x - box.maxX, 0))
        }
        return letters.min { away($0) < away($1) }.flatMap { reading.place(of: $0.range.location) }
    }

    /// Where the character under a point comes in the reading.
    func place(at point: CGPoint) -> Int? {
        func distance(_ box: CGRect) -> CGFloat { max(box.minX - point.x, point.x - box.maxX, 0) }
        let near = letters.filter { letter in
            letter.box.insetBy(dx: 0, dy: -2).contains(CGPoint(x: letter.box.midX, y: point.y))
                && distance(letter.box) <= letter.box.height * 0.35
        }
        guard let letter = near.min(by: {
            (distance($0.box), abs($0.box.midY - point.y)) < (distance($1.box), abs($1.box.midY - point.y))
        }) else { return nil }
        let share = letter.box.width > 0 ? (point.x - letter.box.minX) / letter.box.width : 0
        let index = min(letter.range.length - 1, max(0, Int(share * CGFloat(letter.range.length))))
        return reading.place(of: letter.range.location + index)
    }

    /// OCR text whose boxes intersect `rect`, ordered as it reads and cleaned of artificial spaces.
    func text(intersecting rect: CGRect) -> String {
        let raw = reading.raw as NSString
        let pieces: [(text: String, box: CGRect)] = letters.compactMap { letter in
            guard letter.box.intersects(rect),
                  letter.range.location >= 0, NSMaxRange(letter.range) <= raw.length else { return nil }
            let word = raw.substring(with: letter.range)
            guard !word.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return (word, letter.box)
        }
        guard !pieces.isEmpty else { return "" }
        let boxes = pieces.map(\.box)
        let rows = ReadingOrder.lines(boxes) { a, b in
            ReadingOrder.reach(from: pieces[a].text.utf16.last, to: pieces[b].text.utf16.first)
        }
        let rowBoxes = rows.map { row in row.reduce(CGRect.null) { $0.union(boxes[$1]) } }
        let blocks = ReadingOrder.blocks(rowBoxes)
        var ordered: [(text: String, box: CGRect)] = []
        for block in blocks {
            for rowIndex in block {
                for pieceIndex in rows[rowIndex] {
                    ordered.append(pieces[pieceIndex])
                }
            }
        }
        return ordered.isEmpty ? "" : ReadingOrder.text(of: ordered)
    }
}
