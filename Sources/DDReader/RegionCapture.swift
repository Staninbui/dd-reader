import AppKit
import ImageIO
import PDFKit
import UniformTypeIdentifiers

enum RegionCapture {
    static let maxLongEdge = 1600
    static let maxPNGBytes = 2 * 1024 * 1024

    static func encode(_ image: CGImage) -> (data: Data, mediaType: String)? {
        if let png = encodeImage(image, type: UTType.png.identifier as CFString, quality: nil),
           png.count <= maxPNGBytes {
            return (png, "image/png")
        }
        if let jpeg = encodeImage(image, type: UTType.jpeg.identifier as CFString, quality: 0.85) {
            return (jpeg, "image/jpeg")
        }
        return nil
    }

    private static func encodeImage(_ image: CGImage, type: CFString, quality: Double?) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, type, 1, nil) else { return nil }
        var options: [CFString: Any] = [:]
        if let quality {
            options[kCGImageDestinationLossyCompressionQuality] = quality
        }
        CGImageDestinationAddImage(dest, image, options.isEmpty ? nil : (options as CFDictionary))
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    @MainActor
    static func nearbyText(on page: PDFPage, rect: CGRect) -> (text: String, recognized: Bool) {
        let crop = page.bounds(for: .cropBox)
        let clamped = rect.intersection(crop)
        let target = (!clamped.isNull && !clamped.isEmpty) ? clamped : rect

        if let reading = PageReading.of(page) {
            let expanded = target.insetBy(dx: -24, dy: -90).intersection(crop)
            let searchArea = (!expanded.isNull && !expanded.isEmpty) ? expanded : target
            let expandedCleaned = cleanUnclipped(reading.text(intersecting: searchArea))
            if expandedCleaned.count <= AssistantPrompt.regionTextLimit {
                return (expandedCleaned, true)
            }
            let insideCleaned = cleanUnclipped(reading.text(intersecting: target))
            if !insideCleaned.isEmpty {
                return (clip(insideCleaned), true)
            }
            return (clip(expandedCleaned), true)
        }

        let source = (page.string ?? "") as NSString
        let captionPrefixes = ["fig.", "figure", "table", "algorithm", "eq.", "equation", "图", "圖", "表", "図", "式"] // kept
        let rows = ColumnSelection.rows(of: page)

        struct Entry {
            let box: CGRect
            let text: String
            let inside: Bool
            let isCaption: Bool
            let verticalDistance: CGFloat
        }

        var insideEntries: [Entry] = []
        var outsideEntries: [Entry] = []

        for line in rows {
            let lineText = line.words.map { word -> String in
                guard word.range.location >= 0, NSMaxRange(word.range) <= source.length else { return "" }
                return source.substring(with: word.range)
            }.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !lineText.isEmpty else { continue }

            let inside = line.box.intersects(target)
            let verticalDistance = max(target.minY - line.box.maxY, line.box.minY - target.maxY, 0)
            let horizontalOverlap = min(line.box.maxX, target.maxX) - max(line.box.minX, target.minX) > 0
            let lower = lineText.lowercased()
            let isCaptionLine = line.isCaption || captionPrefixes.contains(where: { lower.hasPrefix($0) })

            if inside {
                insideEntries.append(Entry(box: line.box, text: lineText, inside: true, isCaption: isCaptionLine, verticalDistance: 0))
            } else if verticalDistance <= 90 && (horizontalOverlap || isCaptionLine) {
                outsideEntries.append(Entry(box: line.box, text: lineText, inside: false, isCaption: isCaptionLine, verticalDistance: verticalDistance))
            }
        }

        // Group into visual rows with a strictly transitive comparator so multi-column table cells stay left-to-right.
        func visualOrder(_ entries: [Entry]) -> [Entry] {
            let byY = entries.sorted {
                if $0.box.midY != $1.box.midY { return $0.box.midY > $1.box.midY }
                return $0.box.minX < $1.box.minX
            }
            var grouped: [[Entry]] = []
            var anchorY: CGFloat = 0
            for entry in byY {
                if !grouped.isEmpty && abs(anchorY - entry.box.midY) <= 4 {
                    grouped[grouped.count - 1].append(entry)
                } else {
                    grouped.append([entry])
                    anchorY = entry.box.midY
                }
            }
            return grouped.flatMap { row in row.sorted { $0.box.minX < $1.box.minX } }
        }

        // Also inspect PDFKit's direct selection for `target` so rotated pages or boxed tables/equations
        // whose tokens were skipped by `ColumnSelection` still preserve readable interior text.
        let directInside = cleanUnclipped(page.selection(for: target)?.string ?? "")
        var orderedInside = visualOrder(insideEntries)
        let insideFromRows = cleanUnclipped(orderedInside.map(\.text).joined(separator: "\n"))
        if !directInside.isEmpty {
            if orderedInside.isEmpty || page.rotation % 360 != 0 {
                orderedInside = [Entry(box: target, text: directInside, inside: true, isCaption: false, verticalDistance: 0)]
            } else {
                let missing = directInside.split(whereSeparator: \.isWhitespace).filter { !insideFromRows.contains($0) }
                if !missing.isEmpty {
                    orderedInside.append(Entry(box: target, text: missing.joined(separator: " "), inside: true, isCaption: false, verticalDistance: 0))
                }
            }
        }

        // Deduplicate only outside lines so repeated table cells inside the boxed region stay intact.
        var seenOutside: Set<String> = []
        let uniqueOutside = visualOrder(outsideEntries).filter { seenOutside.insert($0.text).inserted }
        let prioritizedOutside = uniqueOutside.sorted { a, b in
            if a.isCaption != b.isCaption { return a.isCaption }
            if a.verticalDistance != b.verticalDistance { return a.verticalDistance < b.verticalDistance }
            if a.box.midY != b.box.midY { return a.box.midY > b.box.midY }
            return a.box.minX < b.box.minX
        }

        // Admit boxed interior text first, then captions, then closest surrounding lines within the budget.
        let limit = AssistantPrompt.regionTextLimit
        var admitted: [Entry] = []
        var usedChars = 0

        for entry in orderedInside {
            let cleaned = cleanUnclipped(entry.text)
            guard !cleaned.isEmpty else { continue }
            let added = admitted.isEmpty ? cleaned.count : cleaned.count + 1
            if usedChars + added <= limit {
                admitted.append(Entry(box: entry.box, text: cleaned, inside: true, isCaption: entry.isCaption, verticalDistance: 0))
                usedChars += added
            } else if usedChars < limit {
                let remaining = limit - usedChars - (admitted.isEmpty ? 0 : 1)
                if remaining > 0 {
                    admitted.append(Entry(box: entry.box, text: String(cleaned.prefix(remaining)), inside: true, isCaption: entry.isCaption, verticalDistance: 0))
                    usedChars = limit
                }
                break
            } else {
                break
            }
        }

        for entry in prioritizedOutside where usedChars < limit {
            let cleaned = cleanUnclipped(entry.text)
            guard !cleaned.isEmpty else { continue }
            let added = admitted.isEmpty ? cleaned.count : cleaned.count + 1
            if usedChars + added <= limit {
                admitted.append(Entry(box: entry.box, text: cleaned, inside: false, isCaption: entry.isCaption, verticalDistance: entry.verticalDistance))
                usedChars += added
            }
        }

        var combined = ""
        if !admitted.isEmpty {
            combined = visualOrder(admitted).map(\.text).joined(separator: "\n")
        } else if page.rotation % 360 != 0 || source.length > 0 {
            let expanded = target.insetBy(dx: -12, dy: -60).intersection(crop)
            let area = (!expanded.isNull && !expanded.isEmpty) ? expanded : target
            combined = page.selection(for: area)?.string ?? ""
        }

        return (normalize(combined), false)
    }

    private static func cleanUnclipped(_ raw: String) -> String {
        AssistantPrompt.neutralize(ExplainRequest.collapse(AssistantIndex.clean(raw)))
    }

    private static func clip(_ safe: String) -> String {
        if safe.count > AssistantPrompt.regionTextLimit {
            return String(safe.prefix(AssistantPrompt.regionTextLimit))
        }
        return safe
    }

    private static func normalize(_ raw: String) -> String {
        clip(cleanUnclipped(raw))
    }

    @MainActor
    static func capture(reader: Reader, page: PDFPage, pageIndex: Int, pdfRect: CGRect) async -> AssistantPendingRegion? {
        let crop = page.bounds(for: .cropBox)
        let target = pdfRect.intersection(crop)
        guard !target.isNull, target.width >= 8, target.height >= 8 else { return nil }

        let nearby = nearbyText(on: page, rect: target)
        let url = reader.currentURL
        let protection = reader.protection
        let docRef = reader.view.document?.documentRef

        let picture: ReferencePicture?
        if let url {
            let offThreadRef: ReferenceDrawing? = await Task.detached(priority: .userInitiated) {
                guard let copy = PDFProtection.document(at: url, protection),
                      let cgDoc = copy.documentRef, cgDoc.isUnlocked else { return nil }
                return ReferenceDrawing(cgDoc)
            }.value
            if let drawing = offThreadRef {
                picture = await drawing.regionPicture(ofPage: pageIndex, rect: target, maxLongEdge: maxLongEdge)
            } else if let docRef {
                picture = await ReferenceDrawing(docRef).regionPicture(ofPage: pageIndex, rect: target, maxLongEdge: maxLongEdge)
            } else {
                picture = renderFallback(page: page, rect: target, maxLongEdge: maxLongEdge)
            }
        } else if let docRef {
            picture = await ReferenceDrawing(docRef).regionPicture(ofPage: pageIndex, rect: target, maxLongEdge: maxLongEdge)
        } else {
            picture = renderFallback(page: page, rect: target, maxLongEdge: maxLongEdge)
        }

        guard let picture, let encoded = encode(picture.image) else { return nil }
        return AssistantPendingRegion(
            id: UUID(),
            page: pageIndex + 1,
            rect: CodableRect(target),
            imageData: encoded.data,
            mediaType: encoded.mediaType,
            pixelWidth: picture.image.width,
            pixelHeight: picture.image.height,
            nearbyText: nearby.text,
            recognized: nearby.recognized,
            includeImage: true
        )
    }

    @MainActor
    private static func renderFallback(page: PDFPage, rect: CGRect, maxLongEdge: Int) -> ReferencePicture? {
        let crop = page.bounds(for: .cropBox)
        let target = rect.intersection(crop)
        guard !target.isNull, target.width > 0, target.height > 0 else { return nil }
        let pixelScale = min(3.0, CGFloat(maxLongEdge) / max(1, max(target.width, target.height)))
        let width = min(maxLongEdge, max(1, Int((target.width * pixelScale).rounded())))
        let height = min(maxLongEdge, max(1, Int((target.height * pixelScale).rounded())))
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: CGFloat(width) / target.width, y: CGFloat(height) / target.height)
        context.translateBy(x: -target.minX, y: -target.minY)
        page.draw(with: .cropBox, to: context)
        return context.makeImage().map { ReferencePicture(image: $0, size: target.size) }
    }
}

/// Non-blocking crosshair + marquee overlay placed over `reader.view` during region-select mode.
@MainActor
final class RegionSelectOverlay: NSView {
    var marqueeRect: CGRect? {
        didSet { needsDisplay = true }
    }

    var isActive = false {
        didSet {
            isHidden = !isActive
            if !isActive { marqueeRect = nil }
            window?.invalidateCursorRects(for: self)
            needsDisplay = true
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func resetCursorRects() {
        guard isActive else { return }
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isActive else { return }
        if let marqueeRect, !marqueeRect.isEmpty {
            let fill = NSColor.controlAccentColor.withAlphaComponent(0.14)
            let stroke = NSColor.controlAccentColor
            fill.setFill()
            NSBezierPath(rect: marqueeRect).fill()
            stroke.setStroke()
            let path = NSBezierPath(rect: marqueeRect.insetBy(dx: 0.5, dy: 0.5))
            path.lineWidth = 1.5
            path.stroke()
        }
    }
}
