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
            let raw = reading.text(intersecting: searchArea)
            let cleaned = normalize(raw)
            return (cleaned, true)
        }

        let source = (page.string ?? "") as NSString
        let captionPrefixes = ["fig.", "figure", "table", "algorithm", "eq.", "equation", "图", "圖", "表", "図", "式"] // kept
        let rows = ColumnSelection.rows(of: page)
        var picked: [(line: ColumnSelection.Line, text: String)] = []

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

            if inside || (verticalDistance <= 90 && (horizontalOverlap || isCaptionLine)) {
                picked.append((line, lineText))
            }
        }

        var combined = ""
        if !picked.isEmpty {
            let sorted = picked.sorted {
                if abs($0.line.box.midY - $1.line.box.midY) > 4 {
                    return $0.line.box.midY > $1.line.box.midY
                }
                return $0.line.box.minX < $1.line.box.minX
            }
            var seen: Set<String> = []
            var uniqueLines: [String] = []
            for item in sorted where seen.insert(item.text).inserted {
                uniqueLines.append(item.text)
            }
            combined = uniqueLines.joined(separator: "\n")
        } else if page.rotation % 360 != 0 || source.length > 0 {
            let expanded = target.insetBy(dx: -12, dy: -60).intersection(crop)
            let area = (!expanded.isNull && !expanded.isEmpty) ? expanded : target
            combined = page.selection(for: area)?.string ?? ""
        }

        return (normalize(combined), false)
    }

    private static func normalize(_ raw: String) -> String {
        let collapsed = ExplainRequest.collapse(AssistantIndex.clean(raw))
        let safe = AssistantPrompt.neutralize(collapsed)
        if safe.count > AssistantPrompt.regionTextLimit {
            return String(safe.prefix(AssistantPrompt.regionTextLimit))
        }
        return safe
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
