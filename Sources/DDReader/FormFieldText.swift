import AppKit
import CoreText

/// Lays out what the reader typed into a PDF text field so that all of it stays inside the field.
///
/// PDFKit keeps the field's font size whatever the box. The furigana box on the 基礎控除申告書 is
/// 10 pt tall and its text 12 pt, laid out from the top with a margin, so only the upper edge of the
/// katakana showed. Here the size gives way: down to the box's height, then to its width.
struct FormFieldText {
    struct Style {
        /// The font the form asks for. A size below 1 means "fit the box".
        var font: NSFont?
        var multiline = false
        /// Character boxes ("comb"), one per character. 0 when the field is not divided.
        var combCells = 0
        var alignment: NSTextAlignment = .left
        /// Han characters take their Japanese shapes.
        var japanese = false
    }

    struct Line {
        let line: CTLine
        /// Baseline start, in the same space as the box.
        let origin: CGPoint
    }

    static let automaticSize: CGFloat = 12
    static let smallestSize: CGFloat = 3

    static func lines(for text: String, style: Style, in box: CGRect) -> [Line] {
        guard !text.isEmpty, box.width > 1, box.height > 1 else { return [] }
        if style.combCells > 0 { return combLines(for: text, style: style, in: box) }
        let area = box.insetBy(dx: min(2, box.width * 0.05), dy: min(0.5, box.height * 0.04))
        return style.multiline
            ? wrappedLines(for: text, style: style, in: area)
            : [singleLine(for: text, style: style, in: area)]
    }

    /// Fills the glyphs' outlines. See `TextBoxAnnotation` for why no real text is drawn.
    static func draw(_ text: String, style: Style, in box: CGRect, color: NSColor, context: CGContext) {
        let path = outlines(for: text, style: style, in: box)
        guard !path.isEmpty else { return }
        context.saveGState()
        context.setFillColor(color.cgColor)
        context.addPath(path)
        context.fillPath()
        context.restoreGState()
    }

    /// The size `text` ends up with in `box`.
    static func fontSize(for text: String, style: Style, in box: CGRect) -> CGFloat {
        guard let line = lines(for: text, style: style, in: box).first?.line,
              let run = (CTLineGetGlyphRuns(line) as? [CTRun])?.first,
              let font = (CTRunGetAttributes(run) as NSDictionary)[NSAttributedString.Key.font] as? NSFont else {
            return wantedSize(style)
        }
        return font.pointSize
    }

    static func outlines(for text: String, style: Style, in box: CGRect) -> CGPath {
        let path = CGMutablePath()
        for placed in lines(for: text, style: style, in: box) {
            GlyphOutlines.add(placed.line, at: placed.origin, to: path)
        }
        return path
    }

    // MARK: Fonts

    /// The font to draw with. On Japanese forms the usual fonts (MS 明朝, 小塚, 平成…) are neither
    /// embedded nor on a Mac, so the matching Hiragino stands in; its line is exactly one em tall.
    static func font(for text: String, style: Style, size: CGFloat) -> NSFont {
        let name = (style.font?.fontName ?? "").lowercased()
        let isMincho = ["mincho", "hiramin", "kozmin", "heiseimin", "ryumin", "song", "ming"].contains { name.contains($0) }
        let isGothic = ["gothic", "hiragino", "hirakaku", "kozgo", "heiseikaku", "meiryo"].contains { name.contains($0) }
            && !name.contains("century")
        // Amounts in Arial stay in Arial.
        if isMincho || isGothic || style.japanese && !text.allSatisfy(\.isASCII) {
            if let font = NSFont(name: isMincho ? "HiraMinProN-W3" : "HiraginoSans-W3", size: size) { return font }
        }
        if let declared = style.font, let font = NSFont(name: declared.fontName, size: size) { return font }
        return NSFont.systemFont(ofSize: size)
    }

    private static func attributed(_ text: String, style: Style, size: CGFloat) -> NSAttributedString {
        var attributes: [NSAttributedString.Key: Any] = [.font: font(for: text, style: style, size: size)]
        if style.japanese {
            attributes[NSAttributedString.Key(kCTLanguageAttributeName as String)] = "ja"
        }
        return NSAttributedString(string: text, attributes: attributes)
    }

    private struct Measure {
        var width: CGFloat = 0
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var height: CGFloat { ascent + descent }
    }

    private static func measure(_ line: CTLine) -> Measure {
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let width = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
        return Measure(width: CGFloat(width), ascent: ascent, descent: descent)
    }

    private static func wantedSize(_ style: Style) -> CGFloat {
        guard let size = style.font?.pointSize, size >= 1 else { return automaticSize }
        return size
    }

    // MARK: Layouts

    private static func line(_ text: String, style: Style, size: CGFloat) -> CTLine {
        CTLineCreateWithAttributedString(attributed(text, style: style, size: size))
    }

    private static func singleLine(for text: String, style: Style, in area: CGRect) -> Line {
        let flat = text.components(separatedBy: .newlines).joined(separator: " ")
        // Line metrics scale with the font size, so one measurement at 100 pt gives them all.
        let probe = measure(line(flat, style: style, size: 100))
        var size = wantedSize(style)
        if probe.height > 0 { size = min(size, area.height / probe.height * 100) }
        if probe.width > 0 { size = min(size, area.width / probe.width * 100) }
        let result = line(flat, style: style, size: max(size, smallestSize))
        let m = measure(result)
        let x: CGFloat = switch style.alignment {
        case .right: area.maxX - m.width
        case .center: area.midX - m.width / 2
        default: area.minX
        }
        return Line(line: result, origin: CGPoint(x: x, y: area.midY - (m.ascent - m.descent) / 2))
    }

    private static func combLines(for text: String, style: Style, in box: CGRect) -> [Line] {
        let cells = style.combCells
        let characters = text.filter { !$0.isNewline }.prefix(cells).map(String.init)
        guard !characters.isEmpty else { return [] }
        let cellWidth = box.width / CGFloat(cells)
        let probes = characters.map { measure(line($0, style: style, size: 100)) }
        let tallest = probes.map(\.height).max() ?? 0, widest = probes.map(\.width).max() ?? 0
        var size = wantedSize(style)
        if tallest > 0 { size = min(size, box.height * 0.96 / tallest * 100) }
        if widest > 0 { size = min(size, cellWidth * 0.96 / widest * 100) }
        size = max(size, smallestSize)
        let first = switch style.alignment {
        case .right: cells - characters.count
        case .center: (cells - characters.count) / 2
        default: 0
        }
        return characters.enumerated().map { index, character in
            let result = line(character, style: style, size: size)
            let m = measure(result)
            let middle = box.minX + (CGFloat(first + index) + 0.5) * cellWidth
            return Line(line: result, origin: CGPoint(x: middle - m.width / 2,
                                                      y: box.midY - (m.ascent - m.descent) / 2))
        }
    }

    private static func wrappedLines(for text: String, style: Style, in area: CGRect) -> [Line] {
        var size = wantedSize(style)
        while true {
            let lines = wrap(text, style: style, size: size, width: area.width)
            let height = lines.reduce(0) { $0 + $1.height }
            if height <= area.height || size <= smallestSize {
                var top = area.maxY
                return lines.map { item in
                    let baseline = top - item.ascent
                    top -= item.height
                    let x: CGFloat = switch style.alignment {
                    case .right: area.maxX - item.width
                    case .center: area.midX - item.width / 2
                    default: area.minX
                    }
                    return Line(line: item.line, origin: CGPoint(x: x, y: baseline))
                }
            }
            size = max(smallestSize, size - 0.5)
        }
    }

    private struct Wrapped {
        let line: CTLine
        let width: CGFloat
        let ascent: CGFloat
        let height: CGFloat
    }

    private static func wrap(_ text: String, style: Style, size: CGFloat, width: CGFloat) -> [Wrapped] {
        let string = attributed(text, style: style, size: size)
        let typesetter = CTTypesetterCreateWithAttributedString(string)
        var result: [Wrapped] = []
        var start = 0
        while start < string.length {
            let count = max(1, CTTypesetterSuggestLineBreak(typesetter, start, Double(width)))
            let line = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: count))
            let m = measure(line)
            result.append(Wrapped(line: line, width: m.width, ascent: m.ascent, height: m.height))
            start += count
        }
        return result
    }
}

/// Glyphs as filled shapes, for appearances that must look the same in every viewer.
enum GlyphOutlines {
    static func add(_ line: CTLine, at origin: CGPoint, to path: CGMutablePath) {
        guard let runs = CTLineGetGlyphRuns(line) as? [CTRun] else { return }
        for run in runs {
            let attributes = CTRunGetAttributes(run) as NSDictionary
            guard let font = attributes[NSAttributedString.Key.font] as? NSFont else { continue }
            let count = CTRunGetGlyphCount(run)
            guard count > 0 else { continue }
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: 0), &positions)
            for index in 0..<count {
                guard let glyph = CTFontCreatePathForGlyph(font as CTFont, glyphs[index], nil) else { continue }
                path.addPath(glyph, transform: CGAffineTransform(translationX: origin.x + positions[index].x,
                                                                 y: origin.y + positions[index].y))
            }
        }
    }
}
