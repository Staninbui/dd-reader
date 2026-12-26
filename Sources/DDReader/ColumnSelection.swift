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
        let words: [Word]
        let box: CGRect
        let isCaption: Bool

        func nearest(_ x: CGFloat) -> Word {
            words.min { a, b in
                max(a.box.minX - x, x - a.box.maxX) < max(b.box.minX - x, x - b.box.maxX)
            }!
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
    private var slideBody: [Line]?
    private var splitAfter = Set<Int>()
    private static let tokens = try! NSRegularExpression(pattern: #"\S+"#)

    init(page: PDFPage, start: CGPoint, free: Bool, manual: PDFSelection?) {
        self.page = page
        self.start = start
        self.free = free
        self.manual = manual
        lines = free ? [] : Self.readLines(page, splitCJK: true)
    }

    // Resolve the block and its split-word boundaries once per long press.
    mutating func prepareSlide() {
        guard let origin = lines.first(where: { $0.box.contains(start) }),
              let text = page.string as NSString? else { return }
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
        let height = box.height
        // A peer on the same baseline sets a local limit for spanning lines.
        var rightEdge = CGFloat.infinity
        for peer in lines where abs(peer.box.midY - box.midY) < height * 0.5 {
            if peer.box.minX > box.maxX + height { rightEdge = min(rightEdge, peer.box.minX) }
        }
        let candidates = lines.filter { line in
            let b = line.box
            let overlap = min(box.maxX, b.maxX) - max(box.minX, b.minX)
            return b.maxX < rightEdge && abs(b.height - height) <= height * 0.16 &&
                overlap > min(b.width, box.width) * 0.35 &&
                abs(b.minX - box.minX) < max(3 * height, box.width * 0.15)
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
        guard let origin = lines.first(where: { $0.box.contains(start) }) else { return [] }
        return block(around: origin, sliding: true).map { line in
            NSUnionRange(line.words.first!.range, line.words.last!.range)
        }
    }

    // PDFKit may put a space or a different column after a visual line end.
    func splitWord(in text: NSString, nativeWord: NSRange) -> PDFSelection? {
        guard let origin = lines.first(where: { $0.box.contains(start) }),
              let document = page.document else { return nil }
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
            guard let native = page.selection(from: start, to: end) else { return .blank }
            return .selected(native, limited: false)
        }
        guard let origin = lines.first(where: { $0.box.insetBy(dx: -3, dy: -2).contains(start) }) else {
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
        let b: Word
        if end.y < target.box.minY - origin.box.height * 0.6 {
            b = target.words[target.words.count - 1]
        } else if end.y > target.box.maxY + origin.box.height * 0.6 {
            b = target.words[0]
        } else {
            b = target.nearest(end.x)
        }
        let reverse = first > last || (first == last && a.range.location > b.range.location)
        var lower = min(first, last), upper = max(first, last)
        var from = reverse ? b : a
        var to = reverse ? a : b
        while splitAfter.contains(lower - 1), from.range == block[lower].words.first?.range {
            lower -= 1
            from = block[lower].words.last!
        }
        while splitAfter.contains(upper), to.range == block[upper].words.last?.range {
            upper += 1
            to = block[upper].words[0]
        }
        var pieces: [PDFSelection] = []
        for index in lower...upper {
            let line = block[index]
            let left = index == lower ? from : line.words[0]
            let right = index == upper ? to : line.words[line.words.count - 1]
            guard left.range.location <= right.range.location,
                  let piece = page.selection(for: NSUnionRange(left.range, right.range)) else { return .uncertain }
            pieces.append(piece)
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
