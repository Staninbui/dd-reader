import Foundation

/// The order a person reads a recognized page in, told from where its pieces stand. PDFKit writes down what
/// it recognized in stretches, cut at punctuation, and not always line by line: “…下山去了港口｡ 芯”, then the
/// rest of the second line, then the rest of the first. The boxes are right, so they say what follows what.
enum ReadingOrder {
    /// One line on the page: its stretches of text from left to right, and its box.
    struct Row: Equatable {
        let ranges: [NSRange]
        let box: CGRect
    }

    /// The text of a page as it reads, and where each UTF-16 unit of it stands in the page's own.
    struct Reading: Equatable {
        let raw: String
        let text: String
        let offsets: [Int]

        /// Whether the page's own text comes in another order than it reads.
        var isScrambled: Bool { zip(offsets, offsets.dropFirst()).contains { $0 > $1 } }

        /// Where a unit of the page's own text comes in the reading.
        func place(of offset: Int) -> Int? { offsets.firstIndex(of: offset) }

        /// The stretches of the page's own text that a part of the reading is made of.
        func ranges(of part: NSRange) -> [NSRange] {
            guard part.location >= 0, part.length > 0, NSMaxRange(part) <= offsets.count else { return [] }
            let units = Array(raw.utf16)
            var result: [NSRange] = []
            for offset in offsets[part.location..<NSMaxRange(part)] {
                if let last = result.last, offset < NSMaxRange(last), offset >= last.location { continue }
                if let last = result.last, offset >= NSMaxRange(last),
                   units[NSMaxRange(last)..<offset].allSatisfy({ ReadingOrder.isBlank($0) }) {
                    result[result.count - 1] = NSRange(location: last.location, length: offset + 1 - last.location)
                } else if !ReadingOrder.isBlank(units[offset]) {
                    result.append(NSRange(location: offset, length: 1))
                }
            }
            return result
        }

        /// The same with a line for each block, for whoever reads it as plain text.
        var plain: String { text.replacingOccurrences(of: String(ReadingOrder.blockBreak), with: "\n") }
    }

    static let blockBreak: Character = "\u{2029}"

    static func isBlank(_ unit: UInt16) -> Bool { [0x20, 0x3000, 0x0A, 0x0D, 0x09, 0xA0].contains(unit) }

    // MARK: Lines

    /// How far apart two neighbours in a line may stand, in heights of the line. A box holds the ink alone, and
    /// after 。 or before 「 half of the character's square is empty. Columns stand further apart.
    static func reach(from last: UInt16?, to next: UInt16?) -> CGFloat {
        guard let last, let next, ScanText.isLetter(last) || ScanText.isWideMark(last) || ScanText.isLetter(next) || ScanText.isWideMark(next)
        else { return 0.6 }
        switch (closing.contains(last), opening.contains(next)) {
        case (true, true): return 1.6
        case (true, false), (false, true): return 1.15
        default: return 0.6
        }
    }

    // 、。，．：；！？」』）】》〉］ and their narrow forms.
    private static let closing: Set<UInt16> = [
        0x3001, 0x3002, 0xFF0C, 0xFF0E, 0xFF1A, 0xFF1B, 0xFF01, 0xFF1F, 0x300D, 0x300F, 0xFF09, 0x3011, 0x300B, 0x3009, 0xFF3D,
        0xFF61, 0xFF63, 0xFF64, 0x2C, 0x2E, 0x3A, 0x3B, 0x21, 0x3F, 0x29, 0x5D, 0x201C, 0x201D, 0x2019
    ]
    // 「『（【《〈［ and their narrow forms.
    private static let opening: Set<UInt16> = [
        0x300C, 0x300E, 0xFF08, 0x3010, 0x300A, 0x3008, 0xFF3B, 0xFF62, 0x28, 0x5B, 0x201C, 0x201D, 0x2018
    ]

    /// Pieces that stand side by side as the lines they make up, each from left to right.
    /// - Parameter reach: how far the second may stand from the first, in heights (`reach(from:to:)`).
    static func lines(_ boxes: [CGRect], reach: (Int, Int) -> CGFloat) -> [[Int]] {
        var rows: [[Int]] = []
        for next in boxes.indices.sorted(by: { (boxes[$0].minX, $0) < (boxes[$1].minX, $1) }) {
            let box = boxes[next]
            let row = rows.firstIndex { row -> Bool in
                let last = boxes[row[row.count - 1]]
                guard box.maxX > last.maxX else { return false }
                let gap = box.minX - last.maxX, far = reach(row[row.count - 1], next)
                // Beside a full stop a kana or a mark alone may have a low box, so the taller one counts.
                let height = far > 0.6 ? max(last.height, box.height) : min(last.height, box.height)
                return abs(last.midY - box.midY) < height * 0.35 && gap < height * far && gap > height * -0.8
            }
            if let row { rows[row].append(next) } else { rows.append([next]) }
        }
        return rows
    }

    /// The pieces of a selection as one text: a line break only where the next piece stands on another line.
    static func text(of pieces: [(text: String, box: CGRect)]) -> String {
        var result = ""
        for (index, piece) in pieces.enumerated() {
            let words = piece.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if index > 0 {
                let last = pieces[index - 1].box
                result += abs(last.midY - piece.box.midY) < max(last.height, piece.box.height) * 0.5 ? " " : "\n"
            }
            result += words
        }
        return ScanText.joined(result, spaced: true).text
    }

    // MARK: Blocks

    /// Whether `next` is the line right below `row` in the same block of text.
    static func follows(_ next: CGRect, _ row: CGRect) -> Bool {
        let tall = max(next.height, row.height)
        guard tall > 0, min(next.height, row.height) >= tall * 0.6 else { return false }
        let down = row.midY - next.midY
        return down >= tall * 0.5 && down <= tall * 2.1 && abs(next.minX - row.minX) < tall * 3 && overlap(next, row) > 0
    }

    private static func overlap(_ a: CGRect, _ b: CGRect) -> CGFloat { min(a.maxX, b.maxX) - max(a.minX, b.minX) }

    /// The lines in blocks, one column after the other. Below a block comes the next one in its column, unless
    /// another line above that one, such as the column beside it, has not had its turn.
    static func blocks(_ boxes: [CGRect]) -> [[Int]] {
        var left = Set(boxes.indices)
        var result: [[Int]] = []
        func first(of places: some Sequence<Int>) -> Int? {
            places.min { a, b in
                let x = boxes[a], y = boxes[b]
                // On the same height the left one comes first.
                if abs(x.midY - y.midY) < min(x.height, y.height) * 0.5 { return (x.minX, a) < (y.minX, b) }
                return x.midY > y.midY
            }
        }
        func below(_ row: Int) -> Int? {
            first(of: left.filter { next in
                let box = boxes[next]
                guard box.midY < boxes[row].midY, overlap(box, boxes[row]) >= min(box.width, boxes[row].width) * 0.5 else { return false }
                return !left.contains { $0 != next && boxes[$0].midY > box.midY + box.height * 0.5 && overlap(boxes[$0], box) > 0 }
            })
        }
        var next = first(of: left)
        while let start = next {
            var block = [start]
            left.remove(start)
            // A wider step than the one before it begins a new paragraph.
            var step = CGFloat.infinity
            while let row = block.last,
                  let following = left.filter({ follows(boxes[$0], boxes[row]) }).max(by: { boxes[$0].midY < boxes[$1].midY }),
                  boxes[row].midY - boxes[following].midY <= step * 1.4 {
                step = boxes[row].midY - boxes[following].midY
                block.append(following)
                left.remove(following)
            }
            result.append(block)
            next = below(block[block.count - 1]) ?? first(of: left)
        }
        return result
    }

    // MARK: Text

    /// The page's text put together line by line and without the blanks between characters.
    static func read(_ raw: String, rows: [Row]) -> Reading {
        let units = Array(raw.utf16)
        var taken = [Bool](repeating: false, count: units.count)
        var text: [UInt16] = [], places: [Int] = []
        func add(_ range: Range<Int>) {
            for place in range where !taken[place] {
                taken[place] = true
                text.append(units[place] == 0x0A || units[place] == 0x0D ? 0x20 : units[place])
                places.append(place)
            }
        }
        /// Ends a stretch, a line or a block; what parts them stands where the text before it ends.
        func end(with mark: UInt16) {
            while let last = text.last, isBlank(last) || last == 0x2029 {
                if last == 0x2029 { return }
                text.removeLast()
                places.removeLast()
            }
            guard let place = places.last else { return }
            text.append(mark)
            places.append(place)
        }
        for block in blocks(rows.map(\.box)) {
            for row in block {
                for range in rows[row].ranges where range.location >= 0 && NSMaxRange(range) <= units.count {
                    add(range.location..<NSMaxRange(range))
                    end(with: 0x20)
                }
                end(with: 0x0A)
            }
            end(with: 0x2029)
        }
        // What has no box is kept, after the rest.
        var place = 0
        while place < units.count {
            guard !taken[place], !isBlank(units[place]) else { place += 1; continue }
            let start = place
            while place < units.count, !taken[place], units[place] != 0x0A, units[place] != 0x0D { place += 1 }
            add(start..<place)
            end(with: 0x0A)
        }
        while let last = text.last, isBlank(last) || last == 0x2029 {
            text.removeLast()
            places.removeLast()
        }
        let clean = ScanText.joined(String(utf16CodeUnits: text, count: text.count), acrossLines: true, spaced: true)
        return Reading(raw: raw, text: clean.text, offsets: clean.offsets.map { places[$0] })
    }
}
