import AppKit
import PDFKit

/// A link inside the document and what is known about it before its page is read.
struct ReferenceTarget {
    let link: PDFAnnotation
    let kind: ReferenceKind
    /// The number the link shows, such as `4` of “Fig. 4”.
    let number: String?
    /// What it is called in the text, such as “Theorem 2”.
    let words: String
    let page: PDFPage
    let x: CGFloat?
    let y: CGFloat?
    /// The place's name in the file.
    let name: String?

    @MainActor
    func leadsWhere(_ other: ReferenceTarget) -> Bool {
        page === other.page && kind == other.kind && x == other.x && y == other.y
            && (kind != .citation || number == other.number)
    }
}

/// What a preview shows.
struct ReferenceReading {
    let target: ReferenceTarget
    let title: String
    let pieces: [ReferenceRegion.Piece]
    /// The words in it, for VoiceOver.
    let text: String
    let pageIndex: Int
    /// The whole page, turned the way the file shows it.
    var isTurned = false

    /// Its size on the page. Pieces stand one above the other.
    var size: CGSize {
        let sizes = pieces.map { isTurned && target.page.rotation % 180 != 0 ? CGSize(width: $0.rect.height, height: $0.rect.width) : $0.rect.size }
        return CGSize(width: sizes.map(\.width).max() ?? 0,
                      height: sizes.reduce(0) { $0 + $1.height } + CGFloat(max(0, sizes.count - 1)) * Self.gap)
    }

    /// A picture may be shown smaller to be seen whole; words may not.
    var shrinks: Bool { isTurned || [.figure, .table, .algorithm].contains(target.kind) }

    static let gap: CGFloat = 4
}

/// Finds the links on a page and what they lead to.
@MainActor
final class ReferenceFinder {
    private unowned let reader: Reader
    private weak var document: PDFDocument?
    private var drawing: ReferenceDrawing?
    private var names: [Int: [(rect: CGRect, name: String)]] = [:]
    private var pages: [Int: ReferenceRegion.Page] = [:]
    private var inks: [Int: InkMap] = [:]

    init(_ reader: Reader) {
        self.reader = reader
    }

    func reset() {
        document = nil
        drawing = nil
        names = [:]
        pages = [:]
        inks = [:]
    }

    /// The caches belong to one document.
    private func current() -> PDFDocument? {
        guard let now = reader.view.document else { return nil }
        if now !== document {
            reset()
            document = now
        }
        return now
    }

    // MARK: Links

    /// The same links a click follows inside the file.
    static func isInternal(_ annotation: PDFAnnotation) -> Bool {
        (annotation.type == "Link" || annotation.type == PDFAnnotationSubtype.link.rawValue)
            && (annotation.action is PDFActionGoTo || annotation.action == nil && annotation.url == nil)
    }

    /// `point` is in the page view's coordinates.
    func link(at point: CGPoint) -> PDFAnnotation? {
        let view = reader.view
        guard view.document != nil, view.bounds.contains(point), let page = view.page(for: point, nearest: false) else { return nil }
        let local = view.convert(point, to: page)
        return page.annotations.last { Self.isInternal($0) && $0.bounds.insetBy(dx: -1, dy: -1).contains(local) }
    }

    /// Links on screen that have something to show, in the order the file lists them, which is the
    /// order of the text. `frame` is in the page view's coordinates.
    func visibleTargets(in area: CGRect) -> [(target: ReferenceTarget, frame: CGRect)] {
        let view = reader.view
        guard let document = current() else { return [] }
        return view.visiblePages.sorted { document.index(for: $0) < document.index(for: $1) }.flatMap { page in
            page.annotations.compactMap { link in
                guard Self.isInternal(link) else { return nil }
                let frame = view.convert(link.bounds, from: page)
                guard area.contains(CGPoint(x: frame.midX, y: frame.midY)), let target = target(of: link) else { return nil }
                return (target, frame)
            }
        }
    }

    /// Nil when the link only leads somewhere to go on reading, such as a section, or nowhere.
    func target(of link: PDFAnnotation) -> ReferenceTarget? {
        guard let document = current(), let page = link.page, page.document === document,
              let destination = link.destination ?? (link.action as? PDFActionGoTo)?.destination,
              let there = destination.page, there.document === document else { return nil }
        let name = name(of: link, on: page, at: document.index(for: page))
        if let name, ReferenceKind.isPlace(destination: name) { return nil }

        let box = link.bounds
        func words(in rect: CGRect) -> String {
            guard rect.width > 0, rect.height > 0 else { return "" }
            return (page.selection(for: rect)?.string ?? "").components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }.joined(separator: " ")
        }
        let shown = words(in: box.insetBy(dx: min(1.5, box.width / 4), dy: box.height / 4))
        let start = max(page.bounds(for: .cropBox).minX, box.minX - 110)
        let before = words(in: CGRect(x: start, y: box.midY - box.height * 0.2, width: box.minX + 0.5 - start, height: box.height * 0.4))
        guard let kind = name.flatMap(ReferenceKind.init(destination:)) ?? ReferenceKind(link: shown, before: before) else { return nil }

        // “Theorem” often stands before the link, which covers the number alone.
        var whole = shown
        if shown.first?.isLetter != true, let last = before.split(separator: " ").last, last.first?.isUppercase == true {
            whole = "\(last) \(shown)"
        }
        func known(_ value: CGFloat) -> CGFloat? { value == kPDFDestinationUnspecifiedValue || !value.isFinite ? nil : value }
        var x = known(destination.point.x), y = known(destination.point.y)
        // Some files write 0 0 for “somewhere on this page”.
        if x == 0, y == 0 { (x, y) = (nil, nil) }
        return ReferenceTarget(link: link, kind: kind, number: ReferenceKind.number(in: shown), words: whole,
                               page: there, x: x, y: y, name: name)
    }

    /// PDFKit hands out the place a link leads to, but not its name. The file has it.
    private func name(of link: PDFAnnotation, on page: PDFPage, at index: Int) -> String? {
        if names[index] == nil { names[index] = page.pageRef.map { Self.names(on: $0) } ?? [] }
        let box = link.bounds
        return names[index]?.first {
            abs($0.rect.minX - box.minX) < 0.6 && abs($0.rect.minY - box.minY) < 0.6
                && abs($0.rect.maxX - box.maxX) < 0.6 && abs($0.rect.maxY - box.maxY) < 0.6
        }?.name
    }

    private nonisolated static func names(on page: CGPDFPage) -> [(rect: CGRect, name: String)] {
        var list: CGPDFArrayRef?
        guard let dictionary = page.dictionary, CGPDFDictionaryGetArray(dictionary, "Annots", &list), let list else { return [] }
        func text(_ key: String, in dictionary: CGPDFDictionaryRef) -> String? {
            var string: CGPDFStringRef?
            if CGPDFDictionaryGetString(dictionary, key, &string), let string { return CGPDFStringCopyTextString(string) as String? }
            var name: UnsafePointer<CChar>?
            if CGPDFDictionaryGetName(dictionary, key, &name), let name { return String(cString: name) }
            return nil
        }
        return (0..<CGPDFArrayGetCount(list)).compactMap { index in
            var entry: CGPDFDictionaryRef?, corners: CGPDFArrayRef?, action: CGPDFDictionaryRef?
            guard CGPDFArrayGetDictionary(list, index, &entry), let entry,
                  CGPDFDictionaryGetArray(entry, "Rect", &corners), let corners, CGPDFArrayGetCount(corners) == 4 else { return nil }
            let numbers = (0..<4).map { corner in
                var number: CGPDFReal = 0
                CGPDFArrayGetNumber(corners, corner, &number)
                return number
            }
            var name = text("Dest", in: entry)
            if name == nil, CGPDFDictionaryGetDictionary(entry, "A", &action), let action { name = text("D", in: action) }
            guard let name else { return nil }
            return (CGRect(x: min(numbers[0], numbers[2]), y: min(numbers[1], numbers[3]),
                           width: abs(numbers[2] - numbers[0]), height: abs(numbers[3] - numbers[1])), name)
        }
    }

    // MARK: What is there

    private func page(_ index: Int) -> ReferenceRegion.Page? {
        if let known = pages[index] { return known }
        guard let page = document?.page(at: index), page.rotation % 360 == 0, reader.hasTextLayer(page) else { return nil }
        let text = (page.string ?? "") as NSString
        let lines = ColumnSelection.readLines(page).compactMap { line -> ReferenceRegion.Line? in
            guard let first = line.words.first?.range, let last = line.words.last?.range else { return nil }
            return .init(box: line.box, text: text.substring(with: NSUnionRange(first, last)))
        }
        if pages.count > 12 { pages = [:] }
        let found = ReferenceRegion.Page(box: page.bounds(for: .cropBox), lines: lines)
        pages[index] = found
        return found
    }

    /// The file once more, only for drawing: it is drawn away from the main thread, and without the
    /// marks this app puts on the pages.
    private func openDrawing() -> ReferenceDrawing? {
        if let drawing { return drawing }
        guard let document = current(), let url = reader.currentURL,
              let copy = PDFProtection.document(at: url, reader.protection), copy.pageCount == document.pageCount,
              let file = copy.documentRef, file.isUnlocked else { return nil }
        drawing = ReferenceDrawing(file)
        return drawing
    }

    func reading(of target: ReferenceTarget) async -> ReferenceReading? {
        guard let document = current(), let drawing = openDrawing() else { return nil }
        let index = document.index(for: target.page)
        guard index != NSNotFound, index < document.pageCount else { return nil }
        // Lines on a turned page run up its side: the whole page is shown.
        if target.page.rotation % 360 != 0 {
            let whole = ReferenceRegion.Piece(pageIndex: index, rect: target.page.bounds(for: .cropBox))
            var turned = reading(target, .init(pieces: [whole], label: nil), at: index)
            turned.isTurned = true
            return turned
        }
        var blank: Set<Int> = []
        // Usually one page has to be drawn, and the next one when an entry goes on there.
        for _ in 0..<4 {
            var missing: Int?
            let found = ReferenceRegion(
                pageIndex: index, x: target.x, y: target.y, kind: target.kind, number: target.number,
                isPart: target.name?.lowercased().hasPrefix("sub") == true,
                isTop: target.name?.lowercased().contains(".caption.") == true,
                page: { self.page($0) },
                ink: { page in
                    if let ink = self.inks[page] { return ink }
                    if !blank.contains(page) { missing = missing ?? page }
                    return nil
                }).find()
            guard let page = missing else { return found.map { reading(target, $0, at: index) } }
            let ink = await drawing.ink(ofPage: page)
            guard self.document === document, !Task.isCancelled else { return nil }
            if inks.count > 6 { inks = [:] }
            if let ink { inks[page] = ink } else { blank.insert(page) }
        }
        return nil
    }

    private func reading(_ target: ReferenceTarget, _ found: ReferenceRegion.Found, at index: Int) -> ReferenceReading {
        let text = found.pieces.map { piece in
            (pages[piece.pageIndex]?.lines ?? []).filter { piece.rect.contains(CGPoint(x: $0.box.midX, y: $0.box.midY)) }
                .map(\.text).joined(separator: " ")
        }.joined(separator: " ")
        return ReferenceReading(target: target, title: Self.title(target, label: found.label), pieces: found.pieces,
                                text: text, pageIndex: found.pieces.first?.pageIndex ?? index)
    }

    static func title(_ target: ReferenceTarget, label: String?) -> String {
        let number = (label ?? target.number)?.trimmingCharacters(in: CharacterSet(charactersIn: "[]() ."))
        guard let number, !number.isEmpty else {
            switch target.kind {
            case .figure: return tr("图", "引用")
            case .table: return tr("表", "引用")
            case .algorithm: return tr("算法", "引用")
            case .equation: return tr("公式", "引用")
            case .citation: return tr("参考文献", "引用")
            case .footnote: return tr("脚注", "引用")
            case .passage: return target.words.isEmpty ? tr("引用的段落") : target.words
            }
        }
        switch target.kind {
        case .figure: return tr("图 \(number)", "引用")
        case .table: return tr("表 \(number)", "引用")
        case .algorithm: return tr("算法 \(number)", "引用")
        case .equation: return tr("公式 (\(number))", "引用")
        // “Devlin et al., 2018”: the year is no number in the list.
        case .citation: return number.count > 12 || number.range(of: #"^(1[6-9]|20)\d\d[a-z]?$"#, options: .regularExpression) != nil ? tr("参考文献", "引用") : tr("参考文献 [\(number)]", "引用")
        case .footnote: return tr("脚注 \(number)", "引用")
        case .passage: return target.words.isEmpty ? tr("引用的段落") : target.words
        }
    }

    /// The pieces as pictures, `scale` pixels for a point of the page.
    func pictures(of reading: ReferenceReading, scale: CGFloat) async -> [ReferencePicture]? {
        guard let drawing = openDrawing() else { return nil }
        var pictures: [ReferencePicture] = []
        for piece in reading.pieces {
            guard let picture = await drawing.picture(ofPage: piece.pageIndex, rect: piece.rect, scale: scale) else { return nil }
            pictures.append(picture)
        }
        return pictures
    }
}

struct ReferencePicture: @unchecked Sendable {
    let image: CGImage
    /// On the page, in points.
    let size: CGSize
}

/// Draws parts of a file. Only its own queue touches the file, so a page full of vector graphics
/// never holds up the window.
final class ReferenceDrawing: @unchecked Sendable {
    private let document: CGPDFDocument
    private let queue = DispatchQueue(label: "DDReader.references", qos: .userInitiated)

    init(_ document: CGPDFDocument) {
        self.document = document
    }

    private func work<T: Sendable>(_ body: @escaping @Sendable (CGPDFDocument) -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: body(self.document)) }
        }
    }

    /// The page in shades of gray, one dot for each point.
    private static func gray(_ index: Int, of document: CGPDFDocument) -> (box: CGRect, width: Int, height: Int, dots: [UInt8])? {
        guard let page = document.page(at: index + 1) else { return nil }
        let box = page.getBoxRect(.cropBox)
        let width = Int(box.width.rounded(.up)), height = Int(box.height.rounded(.up))
        guard width > 0, height > 0, width <= 6000, height <= 6000 else { return nil }
        var dots = [UInt8](repeating: 255, count: width * height)
        let drawn = dots.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .low
            context.scaleBy(x: CGFloat(width) / box.width, y: CGFloat(height) / box.height)
            context.translateBy(x: -box.minX, y: -box.minY)
            context.drawPDFPage(page)
            return true
        }
        return drawn ? (box, width, height, dots) : nil
    }

    /// Where the page is dark.
    func ink(ofPage index: Int) async -> InkMap? {
        await work { document in
            Self.gray(index, of: document).map { InkMap(box: $0.box, width: $0.width, height: $0.height, gray: $0.dots) }
        }
    }

    /// Lines of print on a scan that `read`, the boxes of its recognized lines, leaves out.
    func unreadLines(ofPage index: Int, read: [CGRect]) async -> Int? {
        await work { document in
            Self.gray(index, of: document)
                .flatMap { ScanCoverage(box: $0.box, width: $0.width, height: $0.height, gray: $0.dots) }?
                .missed(lines: read)
        }
    }

    func picture(ofPage index: Int, rect: CGRect, scale: CGFloat) async -> ReferencePicture? {
        await work { document in
            guard let page = document.page(at: index + 1), rect.width > 0, rect.height > 0 else { return nil }
            let box = page.getBoxRect(.cropBox)
            let sideways = page.rotationAngle % 180 != 0
            let size = sideways ? CGSize(width: rect.height, height: rect.width) : rect.size
            let scale = min(scale, 4000 / max(size.width, size.height))
            let width = Int((size.width * scale).rounded(.up)), height = Int((size.height * scale).rounded(.up))
            guard width > 0, height > 0,
                  let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.interpolationQuality = .high
            context.scaleBy(x: scale, y: scale)
            if page.rotationAngle % 360 != 0 {
                context.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size),
                                                             rotate: 0, preserveAspectRatio: true))
            } else {
                context.translateBy(x: -rect.minX, y: -rect.minY)
            }
            // What the file hides outside the page stays hidden.
            context.clip(to: box)
            context.drawPDFPage(page)
            return context.makeImage().map { ReferencePicture(image: $0, size: size) }
        }
    }

    func regionPicture(ofPage index: Int, rect: CGRect, maxLongEdge: Int = 1600) async -> ReferencePicture? {
        await work { document in
            guard let page = document.page(at: index + 1), maxLongEdge > 0 else { return nil }
            let crop = page.getBoxRect(.cropBox)
            let target = rect.intersection(crop)
            guard !target.isNull, target.width > 0, target.height > 0 else { return nil }
            let sideways = page.rotationAngle % 180 != 0
            let rotatedSize = sideways ? CGSize(width: crop.height, height: crop.width) : crop.size
            let t = page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: rotatedSize),
                                           rotate: 0, preserveAspectRatio: true)
            let displayRect = target.applying(t)
            guard displayRect.width > 0, displayRect.height > 0 else { return nil }
            let pixelScale = min(3.0, CGFloat(maxLongEdge) / max(1, max(displayRect.width, displayRect.height)))
            let width = min(maxLongEdge, max(1, Int((displayRect.width * pixelScale).rounded())))
            let height = min(maxLongEdge, max(1, Int((displayRect.height * pixelScale).rounded())))
            guard let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ) else { return nil }
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.interpolationQuality = .high
            context.saveGState()
            context.scaleBy(x: CGFloat(width) / displayRect.width, y: CGFloat(height) / displayRect.height)
            context.translateBy(x: -displayRect.minX, y: -displayRect.minY)
            context.concatenate(t)
            context.clip(to: crop)
            context.drawPDFPage(page)
            context.restoreGState()
            return context.makeImage().map { ReferencePicture(image: $0, size: displayRect.size) }
        }
    }
}
