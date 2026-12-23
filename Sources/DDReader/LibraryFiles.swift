import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// Reads PDFs for the library: their first pages, a picture of the cover, the files in a folder.
/// Nothing here touches the reader's own document, so all of it runs away from the main thread.
enum LibraryFiles {
    struct Reading: Sendable {
        let fingerprint: String
        let bookmark: Data?
        let facts: DocumentFacts
    }

    struct Found: Equatable, Sendable {
        let url: URL
        /// The folder the file was found in, when a whole folder was added.
        let folder: String?
    }

    /// A decoded cover, handed from the cover queue to the main thread and never changed.
    struct Cover: @unchecked Sendable { let image: CGImage }

    static let coverSize = CGSize(width: 420, height: 560)

    /// One queue, one file at a time: adding a folder must not slow down reading.
    private static let queue = DispatchQueue(label: "DDReader.library-files", qos: .utility)
    /// Covers already on disk are asked for by what is on screen, so they don't wait for the queue above.
    private static let coverQueue = DispatchQueue(label: "DDReader.library-covers", qos: .userInitiated)

    static func inBackground<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: autoreleasepool { work() }) }
        }
    }

    static func loadCover(at url: URL) async -> Cover? {
        await withCheckedContinuation { continuation in
            coverQueue.async { continuation.resume(returning: autoreleasepool { readCover(at: url).map(Cover.init) }) }
        }
    }

    // MARK: Finding

    static func isPDF(_ url: URL) -> Bool { url.pathExtension.lowercased() == "pdf" }

    /// PDFs among `urls`, looking inside folders. Each one found in a folder carries that folder's name.
    static func expand(_ urls: [URL], limit: Int = 5000) -> [Found] {
        var found: [Found] = []
        for url in urls {
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) else { continue }
            guard isFolder.boolValue else {
                if isPDF(url) { found.append(Found(url: url, folder: nil)) }
                continue
            }
            let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil,
                                                       options: [.skipsHiddenFiles, .skipsPackageDescendants])
            while let file = files?.nextObject() as? URL {
                guard isPDF(file) else { continue }
                found.append(Found(url: file, folder: file.deletingLastPathComponent().lastPathComponent))
                if found.count >= limit { return found }
            }
        }
        return found
    }

    /// false for a file that lives in iCloud or another cloud drive only: reading it would download it.
    static func isOnThisMac(_ url: URL) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return false }
        let dataless: UInt32 = 0x4000_0000 // SF_DATALESS
        return UInt32(info.st_flags) & dataless == 0
    }

    // MARK: Reading

    static func read(_ url: URL) -> Reading? {
        guard isOnThisMac(url), let facts = Self.facts(of: url),
              let fingerprint = try? ReadingHistory.fingerprint(of: url) else { return nil }
        return Reading(fingerprint: fingerprint, bookmark: SystemBookmarkResolver().createBookmark(for: url), facts: facts)
    }

    static func facts(of url: URL) -> DocumentFacts? {
        guard let pdf = PDFDocument(url: url), !pdf.isLocked, pdf.pageCount > 0,
              let first = pdf.page(at: 0) else { return nil }
        let attributes = pdf.documentAttributes ?? [:]
        var facts = DocumentFacts(pageCount: pdf.pageCount)
        facts.metaTitle = attributes[PDFDocumentAttribute.titleAttribute] as? String
        facts.metaAuthor = attributes[PDFDocumentAttribute.authorAttribute] as? String
        if let made = attributes[PDFDocumentAttribute.creationDateAttribute] as? Date {
            facts.metaYear = Calendar(identifier: .gregorian).component(.year, from: made)
        }
        let box = first.bounds(for: .cropBox)
        let size = first.rotation % 180 == 0 ? box.size : CGSize(width: box.height, height: box.width)
        facts.landscape = size.width > size.height * 1.15
        facts.hasForm = first.annotations.contains { $0.type == "Widget" || $0.type == PDFAnnotationSubtype.widget.rawValue }
        facts.lines = first.rotation == 0 ? lines(of: first, box: box) : []
        // A book's ISBN stands on its imprint page, a few pages in.
        for index in 0..<min(pdf.pageCount, pdf.pageCount >= 100 ? 6 : 3) where facts.earlyText.count < 12_000 {
            facts.earlyText += (pdf.page(at: index)?.string ?? "") + "\n"
        }
        return facts
    }

    /// The page's lines with the size of their letters. A line's own box can be stretched by one
    /// raised mark or formula, so the size comes from its characters.
    static func lines(of page: PDFPage, box: CGRect) -> [PageLine] {
        guard let string = page.string, box.height > 1 else { return [] }
        let text = string as NSString
        let letters = CharacterSet.alphanumerics
        var result: [PageLine] = []
        var start = 0
        var boxes: [CGRect] = []

        func finish(at end: Int) {
            defer { start = end; boxes.removeAll(keepingCapacity: true) }
            let line = DocumentIdentity.squeeze(text.substring(with: NSRange(location: start, length: end - start)))
            guard !line.isEmpty, !boxes.isEmpty else { return }
            let area = boxes.reduce(CGRect.null) { $0.union($1) }
            // Set sideways, like the stamp in the margin of a preprint.
            if boxes.count > 4, area.height > area.width * 1.5 { return }
            let heights = boxes.map(\.height).sorted()
            let height = heights[min(heights.count - 1, Int(Double(heights.count) * 0.85))]
            result.append(PageLine(text: line, height: Double(height), top: Double((box.maxY - area.maxY) / box.height)))
        }

        let end = min(text.length, 8000)
        for index in 0..<end {
            let unit = text.character(at: index)
            if unit == 10 || unit == 13 {
                finish(at: index)
                continue
            }
            guard let scalar = Unicode.Scalar(unit), letters.contains(scalar) else { continue }
            let glyph = page.characterBounds(at: index)
            guard glyph.height > 0, glyph.width > 0, glyph.height < box.height else { continue }
            if let last = boxes.last, glyph.midY < last.midY - 0.55 * max(glyph.height, last.height), glyph.minX < last.minX {
                finish(at: index)
            }
            boxes.append(glyph)
        }
        finish(at: end)
        return result
    }

    // MARK: Covers

    static func coverURL(for fingerprint: String, in directory: URL) -> URL {
        directory.appendingPathComponent(fingerprint + ".jpg")
    }

    /// Draws the first page small and keeps it as a JPEG in the caches folder.
    @discardableResult
    static func makeCover(of url: URL, at destination: URL) -> Bool {
        guard isOnThisMac(url), let pdf = CGPDFDocument(url as CFURL), pdf.isUnlocked, let page = pdf.page(at: 1) else { return false }
        let box = page.getBoxRect(.cropBox)
        let size = page.rotationAngle % 180 == 0 ? box.size : CGSize(width: box.height, height: box.width)
        guard size.width > 1, size.height > 1 else { return false }
        let scale = min(coverSize.width / size.width, coverSize.height / size.height)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: max(1, Int(size.width * scale)), height: max(1, Int(size.height * scale)),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        context.interpolationQuality = .high
        context.scaleBy(x: scale, y: scale)
        context.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size),
                                                     rotate: 0, preserveAspectRatio: true))
        context.clip(to: box)
        context.drawPDFPage(page)
        guard let image = context.makeImage() else { return false }

        let folder = destination.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let draft = folder.appendingPathComponent(UUID().uuidString + ".tmp")
        guard let writer = CGImageDestinationCreateWithURL(draft as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(writer, image, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        guard CGImageDestinationFinalize(writer) else {
            try? FileManager.default.removeItem(at: draft)
            return false
        }
        try? FileManager.default.removeItem(at: destination)
        do {
            try FileManager.default.moveItem(at: draft, to: destination)
            return true
        } catch {
            try? FileManager.default.removeItem(at: draft)
            return false
        }
    }

    static func readCover(at url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }
}
