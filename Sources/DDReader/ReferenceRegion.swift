import Foundation

/// A page drawn small in gray, one dot to a point. Pictures and rules have no place in the text of a
/// page, so this is how their edges are found.
struct InkMap: Sendable {
    let box: CGRect
    let width: Int
    let height: Int
    /// Row by row from the top of the page.
    private let dark: [Bool]

    /// Lighter than this is paper: a hairline drawn this small is only a light gray.
    static let paper: UInt8 = 232

    init(box: CGRect, width: Int, height: Int, gray: [UInt8]) {
        self.box = box
        self.width = width
        self.height = height
        dark = gray.count == width * height ? gray.map { $0 < Self.paper } : Array(repeating: false, count: max(0, width * height))
    }

    private func columns(_ rect: CGRect) -> Range<Int> {
        let scale = CGFloat(width) / max(1, box.width)
        let low = Int(((rect.minX - box.minX) * scale).rounded(.down)), high = Int(((rect.maxX - box.minX) * scale).rounded(.up))
        let start = min(width, max(0, low))
        return start..<max(start, min(width, high))
    }

    private func rows(_ rect: CGRect) -> Range<Int> {
        let scale = CGFloat(height) / max(1, box.height)
        let low = Int(((box.maxY - rect.maxY) * scale).rounded(.down)), high = Int(((box.maxY - rect.minY) * scale).rounded(.up))
        let start = min(height, max(0, low))
        return start..<max(start, min(height, high))
    }

    private func y(_ row: Int) -> CGFloat { box.maxY - CGFloat(row) * box.height / CGFloat(max(1, height)) }
    private func x(_ column: Int) -> CGFloat { box.minX + CGFloat(column) * box.width / CGFloat(max(1, width)) }

    func hasInk(in rect: CGRect) -> Bool {
        let across = columns(rect)
        return rows(rect).contains { row in across.contains { dark[row * width + $0] } }
    }

    /// The part of `rect` that has something on it.
    func ink(in rect: CGRect) -> CGRect? {
        let across = columns(rect), down = rows(rect)
        var left = Int.max, right = -1, top = -1, bottom = -1
        for row in down {
            guard let first = across.first(where: { dark[row * width + $0] }),
                  let last = across.last(where: { dark[row * width + $0] }) else { continue }
            left = min(left, first)
            right = max(right, last)
            if top < 0 { top = row }
            bottom = row
        }
        guard top >= 0 else { return nil }
        return CGRect(x: x(left), y: y(bottom + 1), width: x(right + 1) - x(left), height: y(top) - y(bottom + 1))
    }

    /// Stretches with ink from the top down, parted by at least `gap` points of blank paper.
    func bands(in rect: CGRect, gap: CGFloat) -> [CGRect] {
        let across = columns(rect)
        var found: [(Int, Int)] = []
        for row in rows(rect) where across.contains(where: { dark[row * width + $0] }) {
            if let last = found.last, CGFloat(row - last.1 - 1) * box.height / CGFloat(max(1, height)) < gap {
                found[found.count - 1].1 = row
            } else {
                found.append((row, row))
            }
        }
        return found.map { CGRect(x: rect.minX, y: y($0.1 + 1), width: rect.width, height: y($0.0) - y($0.1 + 1)) }
    }

    /// Horizontal rules inside `rect`, at least `share` of its width, from the top down.
    func rules(in rect: CGRect, share: CGFloat) -> [CGRect] {
        let across = columns(rect)
        let least = Int(CGFloat(across.count) * share)
        guard least > 8 else { return [] }
        var found: [CGRect] = []
        for row in rows(rect) {
            var start = across.lowerBound, best = 0..<0
            for column in across.lowerBound...across.upperBound where column == across.upperBound || !dark[row * width + column] {
                if column - start > best.count { best = start..<column }
                start = column + 1
            }
            guard best.count >= least else { continue }
            let rule = CGRect(x: x(best.lowerBound), y: y(row + 1), width: x(best.upperBound) - x(best.lowerBound), height: y(row) - y(row + 1))
            if let last = found.last, last.minY - rule.maxY < 0.5 { found[found.count - 1] = last.union(rule) }
            else { found.append(rule) }
        }
        return found
    }
}

/// Finds what a link points at. A destination is only a point: the top of a figure, or its caption
/// under the picture, or the first line of an entry in the references. What belongs to it is worked
/// out from the lines of text around that point and from where the page is blank.
///
/// Everything is in page coordinates, with the origin at the lower left.
struct ReferenceRegion {
    struct Line: Equatable, Sendable {
        var box: CGRect
        var text: String
    }

    struct Page {
        var box: CGRect
        var lines: [Line]
    }

    struct Piece: Equatable, Sendable {
        var pageIndex: Int
        var rect: CGRect
    }

    struct Found: Equatable, Sendable {
        /// From the first to the last in reading order: an entry can go on in the next column or page.
        var pieces: [Piece]
        /// The number as it stands there, when it was read from the page.
        var label: String?
    }

    let pageIndex: Int
    /// Where the link goes. Either part can be missing.
    let x: CGFloat?
    let y: CGFloat?
    let kind: ReferenceKind
    /// The number the link shows, such as `4` or `2.1`.
    let number: String?
    /// The point is a part of a figure, such as (b), and says nothing about where the figure starts.
    var isPart = false
    /// The file names the point as the top of the figure or table, over the caption.
    var isTop = false
    let page: (Int) -> Page?
    let ink: (Int) -> InkMap?

    // MARK: Lines and columns

    /// Pieces of text on one height inside a column.
    struct Row {
        var box: CGRect
        var pieces: [Line]
        var text: String { pieces.map(\.text).joined(separator: " ") }
    }

    /// Whether this is a line of running text rather than a label in a picture or a cell of a table.
    private static func isRunning(_ line: Line, in width: CGFloat) -> Bool {
        line.text.count >= 28 && line.box.width >= width * 0.55 && line.text.contains(where: \.isLetter)
            || line.box.width >= width * 0.55 && line.text.filter { $0.isLetter && !$0.isASCII }.count >= 14
    }

    private static func wordCount(_ text: String) -> Int {
        text.split(separator: " ").filter { word in
            let word = word.trimmingCharacters(in: .punctuationCharacters)
            return word.count > 1 && word.allSatisfy { $0.isLetter || $0 == "-" }
        }.count
    }

    /// The columns of running text, from the left. One that covers the page when it has none.
    static func columns(of page: Page) -> [ClosedRange<CGFloat>] {
        let box = page.box, middle = box.midX
        let running = page.lines.filter { isRunning($0, in: box.width * 0.36) }
        let left = running.filter { $0.box.maxX <= middle + 12 && $0.box.width > box.width * 0.25 }
        let right = running.filter { $0.box.minX >= middle - 12 && $0.box.width > box.width * 0.25 }
        let wide = running.filter { $0.box.minX < middle - 24 && $0.box.maxX > middle + 24 }
        func extent(_ lines: [Line]) -> ClosedRange<CGFloat>? {
            // A line that reaches out, such as one with a number in the margin, does not count.
            let lows = lines.map(\.box.minX).sorted(), highs = lines.map(\.box.maxX).sorted()
            guard !lows.isEmpty else { return nil }
            let low = lows[lows.count / 12], high = highs[highs.count - 1 - highs.count / 12]
            return low...max(low, high)
        }
        if left.count >= 3 || right.count >= 3, left.count + right.count > wide.count {
            let mirror = { (range: ClosedRange<CGFloat>) in
                (box.minX + box.maxX - range.upperBound)...(box.minX + box.maxX - range.lowerBound)
            }
            if let a = left.count >= 3 ? extent(left) : nil {
                return [a, (right.count >= 3 ? extent(right) : nil) ?? mirror(a)]
            }
            if let b = extent(right) { return [mirror(b), b] }
        }
        if let all = extent(wide.count >= 2 ? wide : running) { return [all] }
        guard let every = extent(page.lines) else { return [box.minX...box.maxX] }
        return [every]
    }

    static func rows(_ page: Page, in column: ClosedRange<CGFloat>) -> [Row] {
        let inside = page.lines.filter { $0.box.midX >= column.lowerBound - 6 && $0.box.midX <= column.upperBound + 6 && !$0.box.isEmpty }
        var rows: [Row] = []
        for line in inside.sorted(by: { $0.box.midY > $1.box.midY }) {
            if let last = rows.indices.last {
                let row = rows[last].box
                let shared = min(row.maxY, line.box.maxY) - max(row.minY, line.box.minY)
                if shared > min(row.height, line.box.height) * 0.6 {
                    rows[last].box = row.union(line.box)
                    rows[last].pieces.append(line)
                    continue
                }
            }
            rows.append(Row(box: line.box, pieces: [line]))
        }
        return rows.map { row in
            var row = row
            row.pieces.sort { $0.box.minX < $1.box.minX }
            return row
        }
    }

    /// The page number and the running title are no part of anything.
    private static func isMargin(_ box: CGRect, on page: CGRect) -> Bool {
        box.minY > page.maxY - page.height * 0.085 || box.maxY < page.minY + page.height * 0.075
    }

    // MARK: Finding

    func find() -> Found? {
        guard let page = page(pageIndex), page.box.width > 40, page.box.height > 40 else { return nil }
        switch kind {
        case .figure, .table, .algorithm: return float(on: page)
        case .equation: return equation(on: page) ?? passage(on: page)
        case .citation: return entry(on: page)
        case .footnote: return note(on: page)
        case .passage: return passage(on: page)
        }
    }

    private func column(on page: Page) -> ClosedRange<CGFloat> {
        let columns = Self.columns(of: page)
        guard let x, columns.count > 1, x > page.box.minX + 1 else { return columns[0] }
        // LaTeX puts the point a little to the left of the column.
        return columns.last { x >= $0.lowerBound - 24 } ?? columns[0]
    }

    /// `rect` with a little air, but never into the lines of text above and below, which start at `limits`.
    private func found(_ rect: CGRect, within limits: ClosedRange<CGFloat>? = nil, label: String?) -> Found? {
        guard let box = page(pageIndex)?.box else { return nil }
        var area = rect.insetBy(dx: -4, dy: -4)
        if let limits {
            let low = max(area.minY, limits.lowerBound), high = min(area.maxY, limits.upperBound)
            area = CGRect(x: area.minX, y: low, width: area.width, height: max(0, high - low))
        }
        area = area.intersection(box)
        guard !area.isNull, area.width > 4, area.height > 4 else { return nil }
        return Found(pieces: [Piece(pageIndex: pageIndex, rect: area)], label: label)
    }

    // MARK: Figures, tables and algorithms

    private struct Caption {
        var kind: ReferenceKind
        var number: String
        var box: CGRect
    }

    // kept: begin, what captions start with
    private static let captionPattern = try! NSRegularExpression(
        pattern: #"^[(\[•■▶*\s]{0,2}(?:(F(?:igure|IGURE|ig|IG|igura|IGURA)|S(?:cheme|CHEME|upplementary Fig(?:ure)?)|Chart|CHART|Plate|PLATE|Abb(?:ildung)?|图|圖|図)"#
            + #"|(T(?:able|ABLE|abelle|ableau|ab|AB|abla|abela|abella)|Quadro|表)|(A(?:lgorithm|LGORITHM|lgoritmo|lgorithmus)|Listing|LISTING|Code|Código|Procedure|算法|演算法|アルゴリズム))"#
            + #"\.?\s*((?:[A-Z]{1,2}\.?)?\d+(?:[.\-–]\d+)*|[IVXL]+\b)(?=$|[\s.:：|,，、。a-z—–-]|\p{Lo}|\p{Lu}\p{Ll})"#)
    // kept: end

    private static func caption(_ text: String) -> (kind: ReferenceKind, number: String)? {
        let source = text as NSString
        guard let match = captionPattern.firstMatch(in: text, range: NSRange(location: 0, length: source.length)) else { return nil }
        let kind: ReferenceKind = match.range(at: 1).location != NSNotFound ? .figure : match.range(at: 2).location != NSNotFound ? .table : .algorithm
        return (kind, source.substring(with: match.range(at: 4)).replacingOccurrences(of: "–", with: "-"))
    }

    private static func same(_ one: String, _ other: String) -> Bool {
        func plain(_ text: String) -> String { text.uppercased().replacingOccurrences(of: "-", with: ".") }
        return plain(one) == plain(other)
    }

    private func captions(on page: Page) -> [Caption] {
        page.lines.compactMap { line in
            Self.caption(line.text).map { Caption(kind: $0.kind, number: $0.number, box: line.box) }
        }
    }

    /// The caption the link means: the one with its number, and of those the one nearest to the point.
    private func caption(on page: Page) -> Caption? {
        let columns = Self.columns(of: page)
        func cost(_ caption: Caption) -> CGFloat {
            var cost: CGFloat = 0
            if caption.kind != kind { cost += 400 }
            if let number, !Self.same(number, caption.number) { cost += 900 }
            // The end of a sentence in the text, such as “Figure 3.”
            let height = caption.box.height, middle = caption.box.midY
            if page.lines.contains(where: { line in
                line.box.midY > middle + height * 0.6 && line.box.midY < middle + height * 1.6 && abs(line.box.minX - caption.box.minX) < 3
                    && Self.isRunning(line, in: page.box.width * 0.36) && Self.caption(line.text) == nil
            }) { cost += 200 }
            if let y { cost += caption.box.maxY <= y + 8 ? y - caption.box.maxY : 3 * (caption.box.maxY - y) }
            if let x, x > page.box.minX + 1, columns.count > 1,
               columns[1].contains(caption.box.minX) != (x >= columns[1].lowerBound - 24), caption.box.minX > columns[0].lowerBound + 40 || x > columns[0].upperBound {
                cost += 300
            }
            return cost
        }
        let all = captions(on: page)
        guard let best = all.map({ ($0, cost($0)) }).min(by: { $0.1 < $1.1 }) else { return nil }
        // A link in a list of figures shows a page number. With one caption there is nothing to mix up.
        return best.1 < 900 || best.0.kind == kind && Set(all.filter { $0.kind == kind }.map(\.number)).count == 1 ? best.0 : nil
    }

    private func float(on page: Page) -> Found? {
        guard let caption = caption(on: page) else { return surroundings(on: page) }
        guard let ink = ink(pageIndex) else { return found(caption.box, label: caption.number) }
        let columns = Self.columns(of: page)
        var column = columns.first { $0.lowerBound - 12 <= caption.box.midX && caption.box.midX <= $0.upperBound + 12 } ?? columns[0]
        let full = (columns.first?.lowerBound ?? page.box.minX)...(columns.last?.upperBound ?? page.box.maxX)
        if columns.count > 1 {
            let gutter = CGRect(x: columns[0].upperBound + 1, y: 0, width: max(1, columns[1].lowerBound - columns[0].upperBound - 2), height: 1)
            // Text or a picture across the gutter right at the caption: the float is as wide as the page.
            let near = CGRect(x: gutter.minX, y: caption.box.minY - 2, width: gutter.width, height: caption.box.height + 4)
            if caption.box.minX < gutter.minX && caption.box.maxX > gutter.maxX || ink.hasInk(in: near) && caption.box.width > gutter.width {
                column = full
            }
        }
        if columns.count == 1 {
            // A figure with the text running round it: its caption is as wide as it is.
            let words = block(of: caption.box, rows: Self.rows(page, in: caption.box.minX...caption.box.maxX))
            let beside = page.lines.filter { line in
                line.box.midY > words.minY && line.box.midY < words.maxY + 60 && line.box.width > (full.upperBound - full.lowerBound) * 0.3
                    && (line.box.maxX < words.minX || line.box.minX > words.maxX)
            }
            if beside.count >= 3 {
                let result = float(caption, in: words.minX...words.maxX, on: page, ink: ink)
                return found(result.rect, within: result.limits, label: caption.number)
            }
            // Pictures can reach out of the text on both sides.
            column = min(full.lowerBound, caption.box.minX)...max(full.upperBound, caption.box.maxX)
        }
        let result = float(caption, in: column, on: page, ink: ink)
        if columns.count > 1, column != full {
            // The caption is short, but the picture above it is as wide as the page.
            let gutter = columns[0].upperBound + 2...max(columns[0].upperBound + 2, columns[1].lowerBound - 2)
            let strip = CGRect(x: gutter.lowerBound, y: result.rect.minY, width: gutter.upperBound - gutter.lowerBound, height: result.rect.height)
            let crossing = ink.bands(in: strip, gap: 1).reduce(0) { $0 + $1.height }
            let across = CGRect(x: full.lowerBound, y: result.rect.minY, width: full.upperBound - full.lowerBound, height: result.rect.height)
            // Beside a picture in one column there is running text in the other.
            let beside = page.lines.filter { Self.isRunning($0, in: column.upperBound - column.lowerBound) && !column.contains($0.box.midX) && across.contains($0.box) }
            if crossing > result.rect.height * 0.25, beside.count < 3 {
                let wide = float(caption, in: full, on: page, ink: ink)
                return found(wide.rect, within: wide.limits, label: caption.number)
            }
        }
        return found(result.rect, within: result.limits, label: caption.number)
    }

    private func float(_ caption: Caption, in column: ClosedRange<CGFloat>, on page: Page, ink: InkMap)
        -> (rect: CGRect, limits: ClosedRange<CGFloat>) {
        let width = column.upperBound - column.lowerBound
        let columns = Self.columns(of: page)
        let reach: CGFloat = columns.count > 1 || width < (columns[0].upperBound - columns[0].lowerBound) * 0.8 ? 6 : 40
        let left = max(page.box.minX, column.lowerBound - reach), right = min(page.box.maxX, column.upperBound + reach)
        let rows = Self.rows(page, in: column)
        let words = block(of: caption.box, rows: rows)
        // Lines in the margin of the page, such as line numbers, are left out of the picture.
        func strip(_ low: CGFloat, _ high: CGFloat) -> CGRect { CGRect(x: left, y: low, width: right - left, height: max(0, high - low)) }

        /// What ends a float: running text, or the caption of another.
        func isBarrier(_ row: Row) -> Bool {
            if let other = Self.caption(row.text) { return !(other.kind == caption.kind && other.number == caption.number) }
            // A heading: “5.5. Algorithms” alone at the edge of the column.
            return row.pieces.count == 1 && abs(row.box.minX - column.lowerBound) < 3 && row.box.width < width * 0.8
                && row.text.range(of: #"^\d+(\.\d+)*\.?\s+\p{Lu}\p{L}+"#, options: .regularExpression) != nil
                && !rows.contains { $0.box != row.box && abs($0.box.midY - row.box.midY) < row.box.height * 1.5 }
        }
        func isText(_ index: Int) -> Bool {
            // Over a caption, words at the edge of the column are the text the float was put into,
            // also with formulas between them.
            let row = rows[index], isOver = row.box.minY >= words.maxY - 2
            if isOver, caption.kind == .figure || caption.kind == .table && row.pieces.count == 1 {
                let start = row.box.minX - column.lowerBound
                let ideographs = row.text.filter(\.isIdeographic).count
                if start > -3, start < 3 && ideographs >= 5 || start < 28 && ideographs >= 12 { return true }
                if start > -3, start < 3 || start > 8 && start < 24, Self.wordCount(row.text) >= 5, row.box.width > width * 0.4,
                   Self.wordCount(row.pieces[0].text) > 0,
                   zip(row.pieces, row.pieces.dropFirst()).allSatisfy({ $1.box.minX - $0.box.maxX < row.box.height * 1.5 }) { return true }
            }
            guard rows[index].pieces.count == 1, Self.isRunning(rows[index].pieces[0], in: width) else { return false }
            // Running text comes in lines one under the other that start at the same place.
            return [index - 1, index + 1].contains { other in
                guard rows.indices.contains(other), !rows[other].box.intersects(words) else { return false }
                // A long line of a program is no paragraph.
                if caption.kind == .algorithm, !Self.isRunning(rows[other].pieces[0], in: width) { return false }
                let gap = abs(rows[other].box.midY - rows[index].box.midY)
                return gap < rows[index].box.height * 2.15 && abs(rows[other].box.minX - rows[index].box.minX) < 40 && rows[other].text.count >= 8
            }
        }
        // Up: from the caption to the text above. The last line of a paragraph is short, but it hangs on it.
        var ceiling = page.box.maxY - 1
        for index in rows.indices.reversed() where rows[index].box.minY >= words.maxY - 2 {
            if isBarrier(rows[index]) || isText(index) || hangs(rows, index, above: true, isText) { ceiling = rows[index].box.minY; break }
        }
        var floor = page.box.minY + 1
        for index in rows.indices where rows[index].box.maxY <= words.minY + 2 {
            if isBarrier(rows[index]) || isText(index) { floor = rows[index].box.maxY; break }
        }
        let rulesBelow = tableBelow(words, left: left, right: right, rows: rows, page: page, ink: ink, number: caption.number)
        // What is on either side of the caption, without the running title and the page number.
        func side(_ low: CGFloat, _ high: CGFloat) -> CGRect? {
            let seen = ink.ink(in: trimmed(strip(low, high), keeping: words, page: page, ink: ink))
            return seen.flatMap { $0.height < 8 ? nil : $0 }
        }
        let above = side(words.maxY + 1, ceiling - 1), below = side(floor + 1, words.minY - 1)

        var low = words.minY, high = words.maxY
        // Where the point is well above the caption, it is the top of the float.
        let top = min(ceiling - 1, (y ?? 0) + 3)
        let pointIsHigh = !isPart && top - words.maxY > 20 && (y ?? 0) <= page.box.maxY
            && side(words.maxY + 1, top) != nil
        let linesBelowPoint = rows.indices.filter { rows[$0].box.minY >= words.maxY - 2 && rows[$0].box.maxY < (y ?? 0) + 4 && isText($0) }.count
        if isTop, let y, y - words.maxY > 20, y <= page.box.maxY, linesBelowPoint <= 3,
           side(words.maxY + 1, y + 3) != nil {
            high = y + 3
        } else if pointIsHigh {
            high = top
            if kind != .figure, let rulesBelow { low = min(low, rulesBelow) }
        } else if caption.kind != .figure, let rulesBelow {
            low = rulesBelow
        } else if let below, let above {
            // Pictures stand over their captions, tables under them, unless the other side is much nearer.
            let gapBelow = words.minY - below.maxY, gapAbove = above.minY - words.maxY
            let goesDown = caption.kind == .figure ? above.height < 20 && below.height > 20 : gapBelow <= gapAbove + 3
            if goesDown { low = floor + 1 } else { high = ceiling - 1 }
        } else if above != nil {
            high = ceiling - 1
        } else if below != nil {
            low = floor + 1
        } else if !isPart, let y, y - words.maxY > 24, y - words.maxY < page.box.height * 0.6 {
            // A figure made of words, such as a piece of a program: only the point tells where it starts.
            high = y + 3
        }
        var area = strip(low, high)
        area = trimmed(area, keeping: words, page: page, ink: ink)
        let seen = (ink.ink(in: area) ?? words).union(words)
        // The nearest lines outside, which no air reaches into.
        let over = rows.filter { $0.box.midY > max(words.maxY, high - 4) }.map(\.box.minY).min() ?? page.box.maxY
        let under = rows.filter { $0.box.midY < min(words.minY, low + 4) }.map(\.box.maxY).max() ?? page.box.minY
        return (seen, min(under, words.minY)...max(over, words.maxY))
    }

    /// The short last line of a paragraph: right under a line of running text.
    private func hangs(_ rows: [Row], _ index: Int, above: Bool, _ isText: (Int) -> Bool) -> Bool {
        guard index > 0, rows[index].pieces.count == 1, isText(index - 1) else { return false }
        let gap = rows[index - 1].box.midY - rows[index].box.midY
        return gap < rows[index].box.height * 1.6 && abs(rows[index].box.minX - rows[index - 1].box.minX) < 3
    }

    /// The caption with the lines that go on under it.
    private func block(of first: CGRect, rows: [Row]) -> CGRect {
        guard let start = rows.firstIndex(where: { $0.box.contains(CGPoint(x: first.midX, y: first.midY)) }) else { return first }
        var box = rows[start].box, last = rows[start].box, step: CGFloat?
        // Manuscripts are set with wide spaces between the lines.
        let steps = zip(rows, rows.dropFirst()).map { $0.box.midY - $1.box.midY }.filter { $0 > 5 }.sorted()
        let usual = steps.isEmpty ? 0 : steps[steps.count / 3]
        for row in rows[(start + 1)...] {
            let gap = last.midY - row.box.midY
            guard gap < max(last.height * 1.7, usual * 1.12), abs(row.box.height - last.height) < last.height * 0.6,
                  step.map({ gap < $0 * 1.22 }) ?? true, Self.caption(row.text) == nil else { break }
            step = step ?? gap
            box = box.union(row.box)
            last = row.box
        }
        return box
    }

    /// Where a table or an algorithm under its caption ends: at the last of the rules that start and
    /// stop at the same place. Nil when it has none.
    private func tableBelow(_ words: CGRect, left: CGFloat, right: CGFloat, rows: [Row], page: Page, ink: InkMap,
                            number: String) -> CGFloat? {
        var limit = page.box.minY + page.box.height * 0.04
        for row in rows where row.box.maxY < words.minY {
            // The same caption can stand there again in a second language.
            if let other = Self.caption(row.text), other.number != number { limit = row.box.maxY; break }
        }
        let rules = ink.rules(in: CGRect(x: left, y: limit, width: right - left, height: max(0, words.minY - limit)), share: 0.2)
        guard let first = rules.first, words.minY - first.maxY < 60 else { return nil }
        let alike = rules.filter { abs($0.minX - first.minX) < 4 && abs($0.maxX - first.maxX) < 4 }
        guard alike.count > 1, let last = alike.last else { return nil }
        // Notes under a table are set small, right under its last rule.
        return last.minY - 1
    }

    /// Takes off the running title or the page number at either end.
    private func trimmed(_ area: CGRect, keeping words: CGRect, page: Page, ink: InkMap) -> CGRect {
        var area = area
        for _ in 0..<3 {
            let before = area, bands = ink.bands(in: area, gap: 6)
            func isLoose(_ band: CGRect) -> Bool {
                bands.count > 1 && band.height < 22 && Self.isMargin(band, on: page.box) && page.lines.contains { $0.box.intersects(band) }
            }
            if let top = bands.first, isLoose(top), top.minY > words.maxY {
                area.size.height = top.minY - 2 - area.minY
            }
            if let bottom = bands.last, isLoose(bottom), bottom.maxY < words.minY {
                area = CGRect(x: area.minX, y: bottom.maxY + 2, width: area.width, height: area.maxY - bottom.maxY - 2)
            }
            if area == before { break }
        }
        return area
    }

    /// No caption was read there, as in a figure that is one picture with its words: what is around the point.
    private func surroundings(on page: Page) -> Found? {
        guard let y else { return found(page.box, label: nil) }
        let column = column(on: page)
        let high = min(page.box.maxY, y + 6), low = max(page.box.minY, high - 260)
        let area = CGRect(x: column.lowerBound - 6, y: low, width: column.upperBound - column.lowerBound + 12, height: high - low)
        guard let seen = ink(pageIndex)?.ink(in: area) else { return nil }
        return found(seen, label: nil)
    }

    // MARK: Equations

    private func equation(on page: Page) -> Found? {
        let column = column(on: page), width = column.upperBound - column.lowerBound
        let rows = Self.rows(page, in: column)
        func hasNumber(_ row: Row) -> Bool {
            guard let number else { return false }
            return row.pieces.contains { piece in
                let text = piece.text.replacingOccurrences(of: " ", with: "")
                let ends = [text.hasSuffix("(\(number))"), text.hasPrefix("(\(number))") && text.count < number.count + 40]
                return ends.contains(true) && (piece.box.maxX > column.upperBound - 24 || piece.box.minX < column.lowerBound + 24)
            }
        }
        func isText(_ row: Row) -> Bool {
            guard let first = row.pieces.first else { return false }
            if startsText(row, column), !hasNumber(row) { return true }
            return Self.isRunning(first, in: width) && first.box.minX < column.lowerBound + 26 && !hasNumber(row)
                && first.text.split(separator: " ").filter { $0.count > 2 && $0.allSatisfy(\.isLetter) }.count >= 4
                || first.box.width >= width * 0.55 && first.text.filter { $0.isLetter && !$0.isASCII && $0.isIdeographic }.count >= 14
        }
        let numbered = rows.indices.filter { hasNumber(rows[$0]) }
        let start: Int
        if let nearest = numbered.min(by: { distance(rows[$0].box) < distance(rows[$1].box) }), distance(rows[nearest].box) < 160 {
            start = nearest
        } else if let y, let under = rows.firstIndex(where: { $0.box.midY < y + 2 && !isText($0) }), y - rows[under].box.maxY < 40 {
            start = under
        } else {
            return nil
        }
        // Everything set apart from the text around it, also when several lines share the number.
        var high = rows[start].box.maxY, low = rows[start].box.minY
        var ceiling = page.box.maxY, floor = page.box.minY
        for row in rows[..<start].reversed() {
            if isText(row) || row.box.minY - high > 26 || Self.isMargin(row.box, on: page.box) || isTail(row, rows, column, isText) { ceiling = row.box.minY; break }
            high = row.box.maxY
        }
        for row in rows[(start + 1)...] {
            if isText(row) || low - row.box.maxY > 26 || Self.isMargin(row.box, on: page.box) { floor = row.box.maxY; break }
            low = row.box.minY
        }
        var area = CGRect(x: column.lowerBound - 4, y: max(low - 6, floor), width: width + 8, height: 0)
        area.size.height = max(8, min(high + 6, ceiling) - area.minY)
        if area.height > 220 {
            let middle = rows[start].box.midY
            area = area.intersection(CGRect(x: area.minX, y: middle - 110, width: area.width, height: 220))
        }
        let seen = ink(pageIndex)?.ink(in: area) ?? area
        // The number at the edge and the formula in the middle stay as far apart as they are.
        return found(seen.union(rows[start].box.intersection(area)), within: min(floor, area.minY)...max(ceiling, area.maxY), label: numbered.contains(start) ? number : nil)
    }

    private func distance(_ box: CGRect) -> CGFloat {
        guard let y else { return 0 }
        return box.maxY <= y + 10 ? y - box.maxY : 2 * (box.maxY - y)
    }

    /// A short last line of a paragraph above a formula.
    private func isTail(_ row: Row, _ rows: [Row], _ column: ClosedRange<CGFloat>, _ isText: (Row) -> Bool) -> Bool {
        guard abs(row.box.minX - column.lowerBound) < 4, let index = rows.firstIndex(where: { $0.box == row.box }), index > 0 else { return false }
        return isText(rows[index - 1]) && rows[index - 1].box.midY - row.box.midY < row.box.height * 1.7
    }

    /// “where …” at the edge of the column, right under a formula.
    private func startsText(_ row: Row, _ column: ClosedRange<CGFloat>) -> Bool {
        guard let first = row.pieces.first, first.box.minX < column.lowerBound + 40 else { return false }
        if first.text.filter(\.isIdeographic).count >= 6 { return true }
        let words = first.text.split(separator: " ").prefix(4).map { $0.trimmingCharacters(in: .punctuationCharacters) }
        if first.box.minX < column.lowerBound + 4, let one = words.first, one.count >= 4, one.allSatisfy(\.isLetter) { return true }
        return words.filter { $0.count > 2 && $0.allSatisfy(\.isLetter) }.count >= 2
    }

    // MARK: The references and notes

    /// How the first line of an entry is told from the ones that go on.
    private enum EntryStyle: Equatable {
        case bracket, number
        /// The first line stands out to the left.
        case hanging
        /// The first line is set in.
        case indented
        case plain
    }

    private static func label(_ text: String) -> (style: EntryStyle, label: String)? {
        if let found = text.range(of: #"^\[[^\]\s]{1,14}\]"#, options: .regularExpression) {
            return (.bracket, String(text[found].dropFirst().dropLast()))
        }
        if let found = text.range(of: #"^\(?\d{1,3}[.)](?=\s|$|[A-Z])|^\d{1,3}(?=\s+\p{Lu}|$)"#, options: .regularExpression) {
            return (.number, text[found].filter(\.isNumber))
        }
        return nil
    }

    private func entry(on page: Page) -> Found? {
        let columns = Self.columns(of: page)
        var column = column(on: page)
        var rows = Self.rows(page, in: column).filter { !Self.isMargin($0.box, on: page.box) || abs(($0.box.midY - (y ?? -99))) < 14 }
        /// The number itself decides where the point says little.
        func start(in rows: [Row]) -> Int? {
            let named = number.map { number in rows.indices.filter { Self.label(rows[$0].text)?.label == number } } ?? []
            guard let y else { return named.first }
            if let exact = named.min(by: { abs(rows[$0].box.maxY - y) < abs(rows[$1].box.maxY - y) }), abs(rows[exact].box.maxY - y) < 60 {
                return exact
            }
            let under = rows.indices.filter { rows[$0].box.midY < y + 3 }
            guard let first = under.first, y - rows[first].box.maxY < 60 else { return named.first }
            return first
        }
        var first = start(in: rows)
        if first == nil, columns.count > 1 {
            for other in columns where other != column {
                let there = Self.rows(page, in: other)
                if let named = number.flatMap({ number in there.firstIndex { Self.label($0.text)?.label == number } }) {
                    (column, rows, first) = (other, there, named)
                }
            }
        }
        guard let first else { return nil }
        let style = style(of: rows, from: first, column: column)
        let read = Self.label(rows[first].text)
        let length = entryLength(rows, from: first, style: style, column: column)
        var pieces = [Piece(pageIndex: pageIndex, rect: union(rows, first..<(first + length)))]
        // Nothing ended it, so it may go on at the top of the next column or page.
        if first + length == rows.count, length < 12, !ends(rows[first + length - 1], in: column), let more = continuation(after: column, columns: columns, style: style, page: page) {
            pieces.append(more)
        }
        return framed(pieces, label: read?.label ?? nil)
    }

    private func framed(_ pieces: [Piece], label: String?) -> Found? {
        let framed = pieces.compactMap { piece -> Piece? in
            guard let box = page(piece.pageIndex)?.box else { return nil }
            let rect = piece.rect.insetBy(dx: -4, dy: 0).intersection(box)
            return rect.isNull || rect.width < 4 || rect.height < 4 ? nil : Piece(pageIndex: piece.pageIndex, rect: rect)
        }
        return framed.isEmpty ? nil : Found(pieces: framed, label: label)
    }

    /// The lines with a little air. The boxes of lines overlap where they are set close, so the
    /// middle between two lines is as far as it goes.
    private func union(_ rows: [Row], _ range: Range<Int>) -> CGRect {
        let own = rows[range].reduce(CGRect.null) { $0.union($1.box) }
        guard let first = range.first, let last = range.last else { return own }
        var high = own.maxY + 2, low = own.minY - 2
        if first > 0 { high = min(high, (rows[first - 1].box.midY + rows[first].box.midY) / 2) }
        if last + 1 < rows.count { low = max(low, (rows[last + 1].box.midY + rows[last].box.midY) / 2) }
        return CGRect(x: own.minX, y: low, width: own.width, height: max(1, high - low))
    }

    /// A last line that stops short of the column with a full stop is the end of an entry.
    private func ends(_ row: Row, in column: ClosedRange<CGFloat>) -> Bool {
        let last = row.text.trimmingCharacters(in: .whitespaces).last
        return last == "." && row.box.maxX < column.upperBound - 12 || last == "]" || last == "。"
    }

    private func style(of rows: [Row], from first: Int, column: ClosedRange<CGFloat>) -> EntryStyle {
        if let own = Self.label(rows[first].text)?.style { return own }
        let edge = rows.map(\.box.minX).sorted().dropFirst(rows.count / 10).first ?? column.lowerBound
        let own = rows[first].box.minX
        if own > edge + 5 { return .indented }
        let indented = rows.filter { $0.box.minX > edge + 5 && $0.box.minX < edge + 60 }.count
        return CGFloat(indented) > CGFloat(rows.count) * 0.22 ? .hanging : .plain
    }

    private func starts(_ row: Row, style: EntryStyle, like first: Row) -> Bool {
        switch style {
        case .bracket: return Self.label(row.text)?.style == .bracket && row.box.minX < first.box.minX + 10
        case .number:
            guard let label = Self.label(row.text), label.style == .number, row.box.minX < first.box.minX + 10 else { return false }
            guard let one = Self.label(first.text).flatMap({ Int($0.label) }), let next = Int(label.label) else { return true }
            return next == one + 1
        case .hanging: return row.box.minX < first.box.minX + 3
        case .indented: return row.box.minX > first.box.minX - 3
        case .plain: return false
        }
    }

    private func entryLength(_ rows: [Row], from first: Int, style: EntryStyle, column: ClosedRange<CGFloat>) -> Int {
        let steps = zip(rows, rows.dropFirst()).map { $0.box.midY - $1.box.midY }.filter { $0 > 3 }.sorted()
        // Entries are often parted by a little more room than the lines of one.
        let usual = steps.isEmpty ? rows[first].box.height * 1.2 : steps[steps.count / 4]
        var length = 1
        for index in (first + 1)..<max(first + 1, min(rows.count, first + 14)) {
            let row = rows[index]
            if starts(row, style: style, like: rows[first]) { break }
            // The number of the page.
            if !row.text.isEmpty, row.text.allSatisfy(\.isNumber), row.box.minX > rows[first].box.minX + 20, index == rows.count - 1 { break }
            // Without a sign for a new entry, a line that stops well short is the last one.
            if style == .plain, rows[index - 1].box.maxX < column.upperBound - (column.upperBound - column.lowerBound) * 0.2 { break }
            let step = rows[index - 1].box.midY - row.box.midY
            if step > usual * (style == .plain ? 1.18 : 1.75) { break }
            length += 1
        }
        return length
    }

    private func continuation(after column: ClosedRange<CGFloat>, columns: [ClosedRange<CGFloat>], style: EntryStyle, page: Page) -> Piece? {
        let index: Int, next: ClosedRange<CGFloat>, there: Page
        if columns.count > 1, column == columns[0] {
            (index, next, there) = (pageIndex, columns[1], page)
        } else {
            guard let following = self.page(pageIndex + 1) else { return nil }
            (index, next, there) = (pageIndex + 1, Self.columns(of: following)[0], following)
        }
        let rows = Self.rows(there, in: next).filter { !Self.isMargin($0.box, on: there.box) }
        guard let top = rows.first else { return nil }
        let edge = rows.map(\.box.minX).min() ?? next.lowerBound
        switch style {
        case .bracket, .number: guard Self.label(top.text) == nil, rows.contains(where: { Self.label($0.text)?.style == style }) else { return nil }
        case .hanging: guard top.box.minX > edge + 5 else { return nil }
        case .indented: guard top.box.minX < edge + 5 else { return nil }
        case .plain: return nil
        }
        let own: (Row) -> Bool = { row in
            switch style {
            case .bracket, .number: Self.label(row.text)?.style == style
            case .hanging: row.box.minX < edge + 3
            case .indented: row.box.minX > edge + 5
            case .plain: true
            }
        }
        let end = rows.firstIndex(where: own) ?? 0
        guard end > 0, end <= 8 else { return nil }
        return Piece(pageIndex: index, rect: union(rows, 0..<end))
    }

    private func note(on page: Page) -> Found? {
        guard let y else { return nil }
        let column = column(on: page)
        let rows = Self.rows(page, in: column)
        guard let first = rows.firstIndex(where: { $0.box.midY < y + 1 }), y - rows[first].box.maxY < 40 else { return nil }
        func mark(_ text: String) -> String? {
            text.range(of: #"^(\d{1,3}|[*∗†‡§¶]+)(?!\d)"#, options: .regularExpression).map { String(text[$0]) }
        }
        let own = mark(rows[first].text)
        var length = 1
        for index in (first + 1)..<max(first + 1, min(rows.count, first + 12)) {
            let row = rows[index], step = rows[index - 1].box.midY - row.box.midY
            // The next note starts with its own mark.
            if let own = own.flatMap({ Int($0) }), let next = mark(row.text).flatMap({ Int($0) }), next == own + 1 { break }
            if row.text.range(of: #"^(\d{1,3}|[*∗†‡§¶]+|[a-z]\))(?=\s|\p{Lu}|\p{Lo}|h?ttp)"#, options: .regularExpression) != nil { break }
            if step > rows[index - 1].box.height * 1.6 { break }
            length += 1
        }
        return framed([Piece(pageIndex: pageIndex, rect: union(rows, first..<(first + length)))], label: own)
    }

    /// A numbered passage: to the next blank stretch, and not much of a long one.
    private func passage(on page: Page) -> Found? {
        guard let y else { return nil }
        let column = column(on: page)
        let rows = Self.rows(page, in: column)
        guard let first = rows.firstIndex(where: { $0.box.midY < y + 3 }), y - rows[first].box.maxY < 60 else { return nil }
        var last = first
        for index in (first + 1)..<max(first + 1, rows.count) {
            let row = rows[index]
            if Self.isMargin(row.box, on: page.box) || rows[first].box.maxY - row.box.minY > 170 { break }
            if row.text.range(of: #"^(Proof|Remark|Theorem|Lemma|Corollary|Proposition|Definition|Example)\b"#, options: .regularExpression) != nil { break }
            if rows[last].box.midY - row.box.midY > rows[last].box.height * 2.6 { break }
            last = index
        }
        return framed([Piece(pageIndex: pageIndex, rect: union(rows, first..<(last + 1)))], label: nil)
    }
}

private extension Character {
    var isIdeographic: Bool { unicodeScalars.first?.properties.isIdeographic == true }
}
