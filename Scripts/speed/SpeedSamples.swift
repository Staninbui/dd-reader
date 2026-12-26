import AppKit
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// Draws the PDFs that `SpeedTrial` opens: made-up text, made-up pictures, the same on every Mac.
/// Copied into the throwaway app together with it.
@MainActor
enum SpeedSamples {
    private static let paper = CGRect(x: 0, y: 0, width: 595, height: 842)

    static func make(in folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // 12 pages, two columns, three figures: an ordinary paper.
        try book(folder.appendingPathComponent("paper-12.pdf"), pages: 12, columns: 2, figureEvery: 4)
        // A textbook, and one five times as long with a table of contents of about 1,850 lines.
        try book(folder.appendingPathComponent("book-300.pdf"), pages: 300, columns: 1, figureEvery: 6)
        try book(folder.appendingPathComponent("book-1500.pdf"), pages: 1500, columns: 1, figureEvery: 3)
        // Pages from a scanner at 300 dpi, with no text to select.
        try scan(folder.appendingPathComponent("scan-250.pdf"), pages: 250)
        // 40 pages with 20 boxes to fill in on each.
        try form(folder.appendingPathComponent("form-40.pdf"), pages: 40, fields: 20)
    }

    struct Failed: Error { let what: String }

    // MARK: Kinds

    private static func book(_ url: URL, pages: Int, columns: Int, figureEvery: Int) throws {
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        var random = SpeedRandom(seed: UInt64(pages))
        let draft = url.appendingPathExtension("draft")
        try draw(to: draft, pages: pages) { index, context in
            let hasFigure = index % figureEvery == figureEvery - 1
            if hasFigure {
                guard let figure = picture(width: 1400, height: 900, color: true, quality: 0.8, random: &random, draw: nil) else { return }
                context.draw(figure, in: CGRect(x: 72, y: 500, width: 451, height: 290))
            }
            text(on: context, index: index, columns: columns, top: hasFigure ? 480 : 790, random: &random)
        }
        defer { try? FileManager.default.removeItem(at: draft) }
        guard let document = PDFDocument(url: draft) else { throw Failed(what: "\(url.lastPathComponent): draft") }
        let root = PDFOutline()
        var chapter = root, section = root
        for index in 0..<pages {
            guard let page = document.page(at: index) else { continue }
            func entry(_ name: String) -> PDFOutline {
                let entry = PDFOutline()
                entry.label = name
                entry.destination = PDFDestination(page: page, at: CGPoint(x: 72, y: 800))
                return entry
            }
            if index % 30 == 0 {
                chapter = entry("Chapter \(index / 30 + 1)")
                root.insertChild(chapter, at: root.numberOfChildren)
            }
            if index % 5 == 0 {
                section = entry("Section \(index / 30 + 1).\(index % 30 / 5 + 1)")
                chapter.insertChild(section, at: chapter.numberOfChildren)
            }
            section.insertChild(entry("What page \(index + 1) is about"), at: section.numberOfChildren)
        }
        document.outlineRoot = root
        guard document.write(to: url) else { throw Failed(what: url.lastPathComponent) }
    }

    private static func scan(_ url: URL, pages: Int) throws {
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        var random = SpeedRandom(seed: 99)
        let draft = url.appendingPathExtension("draft")
        try draw(to: draft, pages: pages) { index, context in
            var words = SpeedRandom(seed: UInt64(index) + 1000)
            let image = picture(width: 2480, height: 3508, color: false, quality: 0.5, random: &random) { inner in
                inner.scaleBy(x: 2480 / paper.width, y: 3508 / paper.height)
                text(on: inner, index: index, columns: 1, top: 790, random: &words)
            }
            if let image { context.draw(image, in: paper) }
        }
        try FileManager.default.moveItem(at: draft, to: url)
    }

    private static func form(_ url: URL, pages: Int, fields: Int) throws {
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        var random = SpeedRandom(seed: 5)
        let draft = url.appendingPathExtension("draft")
        try draw(to: draft, pages: pages) { index, context in
            text(on: context, index: index, columns: 1, top: 300, random: &random)
            // A name above each box, as forms have. Without it the first screenful holds only
            // empty boxes, which SpeedScreen takes for a page that has not arrived.
            let font = NSFont(name: "Helvetica", size: 11) ?? .systemFont(ofSize: 11)
            for number in 0..<fields {
                let label = NSAttributedString(string: "\(number + 1). \(words[(index + number * 11) % words.count].capitalized) of the applicant",
                                               attributes: [.font: font])
                context.textPosition = CGPoint(x: 72 + CGFloat(number % 2) * 230, y: 788 - CGFloat(number / 2) * 44)
                CTLineDraw(CTLineCreateWithAttributedString(label), context)
            }
        }
        defer { try? FileManager.default.removeItem(at: draft) }
        guard let document = PDFDocument(url: draft) else { throw Failed(what: "\(url.lastPathComponent): draft") }
        for index in 0..<pages {
            guard let page = document.page(at: index) else { continue }
            for number in 0..<fields {
                let box = CGRect(x: 72 + CGFloat(number % 2) * 230, y: 760 - CGFloat(number / 2) * 44, width: 210, height: 24)
                let field = PDFAnnotation(bounds: box, forType: .widget, withProperties: nil)
                field.widgetFieldType = .text
                field.fieldName = "field-\(index)-\(number)"
                field.font = .systemFont(ofSize: 12)
                page.addAnnotation(field)
            }
        }
        guard document.write(to: url) else { throw Failed(what: url.lastPathComponent) }
    }

    // MARK: Drawing

    private static func draw(to url: URL, pages: Int, _ page: (Int, CGContext) -> Void) throws {
        var box = paper
        guard let context = CGContext(url as CFURL, mediaBox: &box, nil) else { throw Failed(what: "no PDF context") }
        for index in 0..<pages {
            autoreleasepool {
                context.beginPDFPage(nil)
                page(index, context)
                context.endPDFPage()
            }
        }
        context.closePDF()
    }

    private static func text(on context: CGContext, index: Int, columns: Int, top: CGFloat, random: inout SpeedRandom) {
        let serif = NSFont(name: "Times New Roman", size: 10.5) ?? .systemFont(ofSize: 10.5)
        let title = NSFont(name: "Helvetica Bold", size: 15) ?? .boldSystemFont(ofSize: 15)
        let body = NSMutableAttributedString(string: "\(index + 1). \(words[index % words.count].capitalized) and \(words[(index * 7 + 3) % words.count])\n",
                                             attributes: [.font: title])
        // More than a page can hold; what is left over is not drawn.
        body.append(NSAttributedString(string: prose(count: 900, random: &random), attributes: [.font: serif]))
        context.textMatrix = .identity
        let setter = CTFramesetterCreateWithAttributedString(body)
        let gap: CGFloat = 22
        let width = (paper.width - 144 - gap * CGFloat(columns - 1)) / CGFloat(columns)
        var start = 0
        for column in 0..<columns {
            let area = CGRect(x: 72 + CGFloat(column) * (width + gap), y: 60, width: width, height: top - 60)
            let frame = CTFramesetterCreateFrame(setter, CFRange(location: start, length: 0), CGPath(rect: area, transform: nil), nil)
            CTFrameDraw(frame, context)
            start += CTFrameGetVisibleStringRange(frame).length
        }
    }

    private static func prose(count: Int, random: inout SpeedRandom) -> String {
        var result = "", inSentence = 0, sentences = 0
        for _ in 0..<count {
            let word = words[Int(random.next() % UInt64(words.count))]
            result += inSentence == 0 ? word.capitalized : " " + word
            inSentence += 1
            if inSentence >= 8 + Int(random.next() % 14) {
                sentences += 1
                result += sentences % 6 == 0 ? ".\n" : ". "
                inSentence = 0
            }
        }
        return result + "."
    }

    /// Soft shades with a little grain, kept as a JPEG inside the PDF, as photographs and scans are.
    private static func picture(width: Int, height: Int, color: Bool, quality: Double, random: inout SpeedRandom,
                                draw: ((CGContext) -> Void)?) -> CGImage? {
        let space = color ? CGColorSpaceCreateDeviceRGB() : CGColorSpaceCreateDeviceGray()
        let info = color ? CGImageAlphaInfo.noneSkipLast.rawValue : CGImageAlphaInfo.none.rawValue
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: info) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        draw?(context)
        guard let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let row = context.bytesPerRow, parts = color ? 4 : 1
        let phase = Double(random.next() % 628) / 100
        for y in 0..<height {
            var bits = random.next()
            for x in 0..<width {
                if x % 16 == 0 { bits = random.next() }
                let grain = Int(bits & 0xF) - 8
                bits >>= 4
                let point = bytes + y * row + x * parts
                if draw == nil {
                    let wave = sin(Double(x) / 90 + phase) * cos(Double(y) / 70 + phase) * 80
                    for part in 0..<3 { point[part] = UInt8(clamping: 130 + Int(wave) * (part + 1) / 2 + grain) }
                } else {
                    point[0] = UInt8(clamping: Int(point[0]) - 8 + grain / 2)
                }
            }
        }
        let data = NSMutableData()
        guard let image = context.makeImage(),
              let writer = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(writer, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(writer), let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    private static let words = """
        the of and to in that is was for it with as his on be at by this had not are but from or have an they which one you were \
        all her she there would their we him been has when who will no more if out so up said what its about than into them can \
        only other time new some could these two may first then do any like my now over such our man me even most made after also \
        analysis approach argument assumption average balance baseline boundary channel circuit cluster compare complex component \
        computer condition consider constant contrast control correct culture database decision definition density describe design \
        detail develop device different dimension direction discover distance distribution economy effect element energy engine \
        environment equation estimate evidence example expect experiment explain feature figure filter forest function general \
        gradient history identify improve include increase industry influence instance interval journal knowledge language layer \
        library machine material matrix measure mechanism memory method mixture model mountain network notion observe ocean opinion \
        organism pattern period physical planet policy practice predict pressure principle problem process produce program project \
        property purpose quality quantity question random reader reason recent record region relation research resource result \
        sample science season section sequence signal similar simple society source special species standard station structure \
        subject surface symbol system technique temperature theory throughput traffic training transfer uniform variable vector \
        version village voltage volume weather
        """.split(separator: " ").map(String.init)
}
