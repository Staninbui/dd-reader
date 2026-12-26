import PDFKit

// PDFSelection.add preserves glyph ranges but can concatenate disjoint lines.
// Only geometry-corrected queries supply their own plain and rich text for Copy.
final class ColumnQuote: PDFSelection {
    private let pieces: [PDFSelection]

    init(document: PDFDocument, pieces: [PDFSelection]) {
        self.pieces = pieces
        super.init(document: document)
        for piece in pieces { add(piece) }
    }

    /// PDFKit copies a selection it is to show as a search result, through an initializer this class does not have.
    override func copy(with zone: NSZone? = nil) -> Any {
        guard let document = pages.first?.document else { return super.copy(with: zone) }
        let copy = ColumnQuote(document: document, pieces: pieces)
        copy.color = color
        return copy
    }

    /// In reading order, as they were put together. PDFKit goes by their place in the file, and joins neighbours.
    override func selectionsByLine() -> [PDFSelection] { pieces.flatMap { $0.selectionsByLine() } }

    override var string: String? { pieces.compactMap(\.string).joined(separator: "\n") }

    override var attributedString: NSAttributedString? {
        let text = NSMutableAttributedString()
        for piece in pieces {
            if text.length > 0 { text.append(NSAttributedString(string: "\n")) }
            text.append(piece.attributedString ?? NSAttributedString(string: piece.string ?? ""))
        }
        return text
    }
}

// Geometry stays in PDF page coordinates for the lifetime of a drag.
@MainActor
struct ColumnSelection {
    struct Word {
        let range: NSRange
        let box: CGRect
    }

    struct Line {
        /// From left to right. Beside a subscript or a symbol PDFKit breaks one line into several runs of text,
        /// which need not follow each other in the file.
        let runs: [[Word]]
        let words: [Word]
        let box: CGRect
        let isCaption: Bool

        init(words: [Word], box: CGRect, isCaption: Bool) {
            runs = [words]
            self.words = words
            self.box = box
            self.isCaption = isCaption
        }

        fileprivate init(_ pieces: [Line]) {
            runs = pieces.flatMap(\.runs)
            words = runs.flatMap { $0 }
            box = pieces.reduce(CGRect.null) { $0.union($1.box) }
            isCaption = pieces[0].isCaption
        }

        /// The place in `words` of the one nearest to `x`.
        func nearest(_ x: CGFloat) -> Int {
            func distance(_ index: Int) -> CGFloat { max(words[index].box.minX - x, x - words[index].box.maxX) }
            return words.indices.min { distance($0) < distance($1) }!
        }

        /// The text from one word to another, one range for each run.
        func ranges(from first: Int, through last: Int) -> [NSRange] {
            var found: [NSRange] = []
            var start = 0
            for run in runs {
                let low = max(first, start), high = min(last, start + run.count - 1)
                if low <= high { found.append(NSUnionRange(words[low].range, words[high].range)) }
                start += run.count
            }
            return found
        }
    }

    enum Result {
        case selected(PDFSelection, limited: Bool)
        case uncertain
        case blank
    }

    let page: PDFPage
    let start: CGPoint
    let free: Bool
    let manual: PDFSelection?
    private let lines: [Line]
    /// Recognized Chinese or Japanese: boxes hold the ink alone, and the text may come in any order.
    private let spaced: Bool
    private var slideBody: [Line]?
    private var splitAfter = Set<Int>()
    private static let tokens = try! NSRegularExpression(pattern: #"\S+"#)

    init(page: PDFPage, start: CGPoint, free: Bool, manual: PDFSelection?) {
        self.page = page
        self.start = start
        self.free = free
        self.manual = manual
        spaced = !free && ScanText.isSpaced(page.string ?? "")
        lines = free ? [] : Self.rows(of: page, splitCJK: true)
    }

    /// The lines of a page, each put together from its pieces.
    static func rows(of page: PDFPage, splitCJK: Bool = false) -> [Line] {
        let source = (page.string ?? "") as NSString
        return joined(readLines(page, splitCJK: splitCJK), in: ScanText.isSpaced(source as String) ? source : nil)
    }

    /// The line at a point. Symbols make a line's box reach into its neighbours: the nearest middle wins.
    private func line(at point: CGPoint, slack: CGSize = .zero) -> Line? {
        lines.filter { $0.box.insetBy(dx: -slack.width, dy: -slack.height).contains(point) }
            .min { abs($0.box.midY - point.y) < abs($1.box.midY - point.y) }
    }

    /// Puts the pieces of one line together again: “lar covloss ≤ ∑ a” and “i = 1. Equation (12) differs from”.
    /// They touch and stand on nearly the same height. Columns and table cells lie further apart.
    /// - Parameter recognized: the page's text if it was recognized, where punctuation leaves wider gaps.
    private static func joined(_ lines: [Line], in recognized: NSString?) -> [Line] {
        func reach(_ last: Line, _ next: Line) -> CGFloat {
            guard let recognized, let end = last.words.last?.range, let start = next.words.first?.range else { return 0.6 }
            return ReadingOrder.reach(from: recognized.character(at: NSMaxRange(end) - 1), to: recognized.character(at: start.location))
        }
        let rows = ReadingOrder.lines(lines.map(\.box)) { reach(lines[$0], lines[$1]) }.map { $0.map { lines[$0] } }
        return rows.map { $0.count == 1 ? $0[0] : Line($0) }.sorted { $0.box.midY > $1.box.midY }
    }

    /// The size most of a text is set in, nil when the page does not say.
    private static func typeSize(of line: Line, on page: PDFPage) -> CGFloat? {
        let run = line.runs.max { $0.count < $1.count } ?? line.words
        let range = NSUnionRange(run[0].range, run[run.count - 1].range)
        guard let text = page.selection(for: range)?.attributedString else { return nil }
        var sizes: [CGFloat: Int] = [:]
        text.enumerateAttribute(.font, in: NSRange(location: 0, length: text.length)) { font, range, _ in
            if let size = (font as? NSFont)?.pointSize { sizes[size, default: 0] += range.length }
        }
        return sizes.max { $0.value < $1.value }?.key
    }

    /// Whether two lines are set in the same type. Equal heights say so. A subscript or a symbol such as ≃
    /// makes a line's box up to twice as tall, and then the type's own size and the width of its letters tell.
    private func sameType(_ line: Line, as origin: Line, size: () -> CGFloat?) -> Bool {
        let height = origin.box.height
        if abs(line.box.height - height) <= height * 0.16 { return true }
        if spaced {
            // A line of small kana has a lower box than one with characters of many strokes. Every character
            // takes a square of its own, so how far apart they stand tells the size; two or three cannot tell.
            let near = min(line.box.height, height) >= max(line.box.height, height) * 0.6
            guard let own = Self.pitch(line), let other = Self.pitch(origin) else { return near }
            return near && abs(own - other) <= max(own, other) * 0.15
        }
        func letters(_ line: Line) -> Int { line.words.reduce(0) { $0 + $1.range.length } }
        func width(_ line: Line) -> CGFloat {
            let whole: CGFloat = line.words.reduce(0) { $0 + $1.box.width }
            return whole / CGFloat(letters(line))
        }
        let spread = abs(log(width(line) / width(origin)))
        if let own = size(), let other = Self.typeSize(of: line, on: page) {
            // A few letters say little about their usual width.
            return abs(own - other) <= max(own, other) * 0.06 && (spread < 0.4 || min(letters(line), letters(origin)) < 12)
        }
        // Another type is wider as well as taller. The same type is only taller.
        return min(letters(line), letters(origin)) >= 20 && spread < abs(log(line.box.height / height)) / 2
    }

    /// How far apart the characters of a recognized line stand, nil for a short one or one with other words in it.
    private static func pitch(_ line: Line) -> CGFloat? {
        let run = line.runs.max { $0.count < $1.count } ?? line.words
        guard run.count >= 4, run.filter({ $0.range.length > 1 }).count * 8 <= run.count else { return nil }
        return (run[run.count - 1].box.midX - run[0].box.midX) / CGFloat(run.count - 1)
    }

    // Resolve the block and its split-word boundaries once per long press.
    mutating func prepareSlide() {
        guard let origin = line(at: start), let text = page.string as NSString? else { return }
        let body = block(around: origin, sliding: true)
        slideBody = body
        for (index, pair) in zip(body, body.dropFirst()).enumerated() {
            guard let left = pair.0.words.last, let right = pair.1.words.first else { continue }
            let fragments = text.substring(with: left.range) + "\n" + text.substring(with: right.range)
            if WordPreview.splitRange(in: fragments, at: left.range.length) != nil {
                splitAfter.insert(index)
            }
        }
    }

    /// - Parameter splitCJK: split Chinese and Japanese text, which has no spaces, into its words
    ///   so a slide snaps word by word.
    static func readLines(_ page: PDFPage, splitCJK: Bool = false) -> [Line] {
        guard let text = page.string, !text.isEmpty,
              let all = page.selection(for: NSRange(location: 0, length: text.utf16.count)) else { return [] }
        let source = text as NSString
        let hint = splitCJK ? DocumentLanguageCache.shared.language(for: page.document) : nil
        let spaced = ScanText.isSpaced(text)
        var result: [Line] = []
        for line in all.selectionsByLine() {
            for i in 0..<line.numberOfTextRanges(on: page) {
                let range = line.range(at: i, on: page)
                guard NSMaxRange(range) <= text.utf16.count else { continue }
                var words: [Word] = []
                func finish() {
                    guard let first = words.first else { return }
                    let box = words.reduce(CGRect.null) { $0.union($1.box) }
                    let caption = isCaption(words.prefix(2).map { source.substring(with: $0.range) })
                    result.append(Line(words: words, box: box, isCaption: caption))
                    words = []
                }
                for token in tokens.matches(in: text, range: range) {
                    guard let box = page.selection(for: token.range)?.bounds(for: page),
                          !box.isEmpty else { continue }
                    // Some PDFs expose both columns as one text line.
                    if let last = words.last, box.minX - last.box.maxX > 1.4 * box.height { finish() }
                    // One line of recognized text may hold pieces of several lines on the page.
                    if spaced, let last = words.last, abs(box.midY - last.box.midY) > 0.6 * max(box.height, last.box.height)
                        || box.midX < last.box.minX { finish() }
                    if splitCJK {
                        for piece in CJKWords.pieces(of: token.range, in: source, box: box, hint: hint) {
                            words.append(Word(range: piece.range, box: piece.box))
                        }
                    } else {
                        words.append(Word(range: token.range, box: box))
                    }
                }
                finish()
            }
        }
        return result.sorted { $0.box.midY > $1.box.midY }
    }

    /// Whether a line that begins with these words opens a caption: “Figure 2: …”, “FIG. 3. …”, “Table I. …”.
    /// Body text says “Fig. 4 shows …” at the start of a line too, and stays body text.
    static func isCaption(_ start: [String]) -> Bool {
        guard let label = start.first?.lowercased() else { return false }
        if label == "footnote:" { return true }
        guard ["figure", "fig.", "table"].contains(label), start.count > 1 else { return false }
        return start[1].range(of: #"^(?:(?:[A-Za-z]\.?)?\d+(?:[.\-]\d+)*[a-z]?|[IVXLC]+)[.:|]$"#, options: .regularExpression) != nil
    }

    // Follow aligned neighbours, stopping at changes of text block or typography.
    private func block(around origin: Line, nativeWord: NSRange? = nil, sliding: Bool = false) -> [Line] {
        let box = origin.box
        // What stands above or below this line, set in the same type.
        var asked = false
        var size: CGFloat?
        func ownSize() -> CGFloat? {
            if !asked { size = Self.typeSize(of: origin, on: page) }
            asked = true
            return size
        }
        let kin = lines.filter { line -> Bool in
            let b = line.box
            if b == box { return true }
            let overlap = min(box.maxX, b.maxX) - max(box.minX, b.minX)
            return overlap > min(b.width, box.width) * 0.35 && sameType(line, as: origin, size: ownSize)
        }
        // The usual height of these lines: this one may be taller for a symbol in it.
        let heights = kin.map(\.box.height).sorted()
        // A recognized one may be lower for its small kana.
        let usual = heights[(heights.count - 1) / 2]
        let height = spaced ? max(box.height, usual) : min(box.height, usual)
        // A peer on the same baseline sets a local limit for spanning lines.
        var rightEdge = CGFloat.infinity
        for peer in lines where abs(peer.box.midY - box.midY) < height * 0.5 {
            if peer.box.minX > box.maxX + height { rightEdge = min(rightEdge, peer.box.minX) }
        }
        let candidates = kin.filter { line -> Bool in
            let b = line.box
            if b == box { return true }
            // A bar or an accent drawn over a line is not a line of its own.
            let drawnOver = kin.contains { other -> Bool in
                let o = other.box
                guard abs(o.midY - b.midY) < height * 0.5, o.width > b.width else { return false }
                return o.minX <= b.minX && o.maxX >= b.maxX
            }
            return !drawnOver && b.maxX < rightEdge && abs(b.minX - box.minX) < max(3 * height, box.width * 0.15)
        }
        guard let index = candidates.firstIndex(where: { $0.box == box }) else { return [] }
        func adjacent(at i: Int) -> Bool {
            let upper = candidates[i], lower = candidates[i + 1]
            let gap = upper.box.midY - lower.box.midY
            // A caption begins a block of its own, unless it follows at once: that is a sentence ending
            // in “… are shown in Table I.” It goes on only below a full first line.
            if lower.isCaption && gap > height * 1.7 || upper.isCaption && upper.box.maxX < lower.box.maxX - 2 * height { return false }
            if gap <= height * 2.25 { return gap >= height * 0.6 }
            // Require consistent local pitch for wider leading. Ordinary F03
            // drags keep their stricter limit, F02 also requires a native split.
            guard gap <= height * 3.25 else { return false }
            if !sliding {
                guard let nativeWord, let left = upper.words.last, let right = lower.words.first,
                      NSIntersectionRange(nativeWord, left.range).length > 0,
                      NSIntersectionRange(nativeWord, right.range).length > 0 else { return false }
            }
            let previous = i > 0 && abs(candidates[i - 1].box.midY - upper.box.midY - gap) < height * 0.25
            let next = i + 2 < candidates.count && abs(lower.box.midY - candidates[i + 2].box.midY - gap) < height * 0.25
            return previous || next
        }
        var lo = index, hi = index
        while lo > 0 && adjacent(at: lo - 1) { lo -= 1 }
        while hi + 1 < candidates.count && adjacent(at: hi) { hi += 1 }
        return Array(candidates[lo...hi])
    }

    // Keep sentence context in visual order, even for interleaved PDF streams.
    func sentenceLines() -> [NSRange] {
        guard let origin = line(at: start) else { return [] }
        return block(around: origin, sliding: true).flatMap { $0.ranges(from: 0, through: $0.words.count - 1) }
    }

    // PDFKit may put a space or a different column after a visual line end.
    func splitWord(in text: NSString, nativeWord: NSRange) -> PDFSelection? {
        guard let origin = line(at: start), let document = page.document else { return nil }
        let body = block(around: origin, nativeWord: nativeWord)
        for (upper, lower) in zip(body, body.dropFirst()) {
            guard let left = upper.words.last, let right = lower.words.first,
                  left.box.contains(start) || right.box.contains(start) else { continue }
            let pair = text.substring(with: left.range) + "\n" + text.substring(with: right.range)
            guard let match = WordPreview.splitRange(in: pair, at: left.range.length) else { continue }
            let a = NSRange(location: left.range.location + match.location,
                            length: left.range.length - match.location)
            let b = NSRange(location: right.range.location, length: NSMaxRange(match) - left.range.length - 1)
            let range = NSUnionRange(a, b)
            if text.substring(with: range) == (pair as NSString).substring(with: match) {
                return page.selection(for: range)
            }
            guard let first = page.selection(for: a), let second = page.selection(for: b) else { return nil }
            return ColumnQuote(document: document, pieces: [first, second])
        }
        return nil
    }

    func select(to end: CGPoint) -> Result {
        if free {
            // PDFKit goes by the order in the file, which on a recognized page may not be how it reads.
            let recognized = PageReading.of(page).flatMap { $0.isScrambled ? $0.selection(from: start, to: end, on: page) : nil }
            guard let native = recognized ?? page.selection(from: start, to: end) else { return .blank }
            return .selected(native, limited: false)
        }
        guard let origin = line(at: start, slack: CGSize(width: 3, height: 2)) else {
            return .blank
        }
        let block = slideBody ?? block(around: origin)
        guard let first = block.firstIndex(where: { $0.box == origin.box }),
              let last = block.indices.min(by: { abs(block[$0].box.midY - end.y) < abs(block[$1].box.midY - end.y) })
        else { return .uncertain }
        let target = block[last]
        if block.count == 1 && !origin.box.insetBy(dx: -4, dy: -3).contains(end) { return .uncertain }
        let limited = !target.box.insetBy(dx: -4, dy: -origin.box.height * 0.6).contains(end)
        let a = origin.nearest(start.x)
        let b: Int
        if end.y < target.box.minY - origin.box.height * 0.6 {
            b = target.words.count - 1
        } else if end.y > target.box.maxY + origin.box.height * 0.6 {
            b = 0
        } else {
            b = target.nearest(end.x)
        }
        let reverse = first > last || (first == last && a > b)
        var lower = min(first, last), upper = max(first, last)
        var from = reverse ? b : a
        var to = reverse ? a : b
        while splitAfter.contains(lower - 1), from == 0 {
            lower -= 1
            from = block[lower].words.count - 1
        }
        while splitAfter.contains(upper), to == block[upper].words.count - 1 {
            upper += 1
            to = 0
        }
        var pieces: [PDFSelection] = []
        for index in lower...upper {
            let line = block[index]
            for range in line.ranges(from: index == lower ? from : 0, through: index == upper ? to : line.words.count - 1) {
                guard let piece = page.selection(for: range) else { return .uncertain }
                pieces.append(piece)
            }
        }
        guard let document = page.document else { return .uncertain }
        // Prefer a single PDFKit selection when its text ranges follow the visual order.
        let startRange = pieces[0].range(at: 0, on: page)
        let endRange = pieces[pieces.count - 1].range(at: 0, on: page)
        if let native = page.selection(for: NSUnionRange(startRange, endRange)) {
            let nativeLines = native.selectionsByLine()
            if native.string == pieces.compactMap(\.string).joined(separator: "\n"),
               nativeLines.count == pieces.count, zip(nativeLines, pieces).allSatisfy({
                $0.bounds(for: page) == $1.bounds(for: page) &&
                $0.string?.trimmingCharacters(in: .whitespacesAndNewlines) == $1.string
            }) {
                return .selected(native, limited: limited)
            }
        }
        let corrected = ColumnQuote(document: document, pieces: pieces)
        return .selected(corrected, limited: limited)
    }
}

extension Reader {
    func beginSelection(at start: CGPoint, free: Bool) -> ColumnSelection? {
        guard let page = view.page(for: start, nearest: false), hasTextLayer(page) else {
            return nil
        }
        return ColumnSelection(page: page, start: view.convert(start, to: page), free: free,
                               manual: view.currentSelection === querySelection ? nil : view.currentSelection)
    }

    func preview(from start: CGPoint, to end: CGPoint, free: Bool = false) {
        guard let drag = beginSelection(at: start, free: free) else {
            preview(at: start)
            return
        }
        update(drag, to: end)
    }

    func update(_ drag: ColumnSelection, to end: CGPoint, finished: Bool = true) {
        guard drag.page.document === view.document else { return }
        let point = view.convert(end, to: drag.page)
        switch drag.select(to: point) {
        case let .selected(selection, limited):
            view.currentSelection = selection
            querySelection = view.currentSelection
            if finished {
                previewSelection(message: limited ? tr("已限制在起始栏正文") : (drag.free ? tr("自由选区") : ""))
            }
        case .blank:
            dismissPreview()
            view.clearSelection()
            onPreview?(nil, tr("请从正文开始拖选"))
        case .uncertain:
            guard finished else { return }
            view.currentSelection = drag.manual ?? drag.page.selection(from: drag.start, to: point)
            querySelection = drag.manual == nil ? view.currentSelection : nil
            let message = tr("栏位不明确，请确认手动选区")
            if view.currentSelection != nil { previewSelection(message: message) }
            else { onPreview?(nil, message) }
        }
    }
}
