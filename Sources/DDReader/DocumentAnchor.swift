import PDFKit

struct AnchorCandidate: Equatable, Sendable {
    let pageIndex: Int
    let bounds: CGRect
    let lineRects: [CGRect]
    let prefix: String
    let suffix: String
    let columnLabel: String?
}

struct NoteEmphasisRegion: Equatable, Sendable {
    let pageIndex: Int
    let lineRects: [CGRect]
}

enum AnchorLookup: Equatable, Sendable {
    case unique(pageIndex: Int, bounds: CGRect)
    case ambiguous(count: Int, candidates: [AnchorCandidate])
    case notFound
}

enum DocumentAnchor {
    static func normalizeWhitespace(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    static func contextAround(range: NSRange, in raw: String) -> (prefix: String, suffix: String) {
        let ns = raw as NSString
        guard range.location != NSNotFound, range.location <= ns.length else { return ("", "") }
        let start = max(0, range.location)
        let end = min(ns.length, NSMaxRange(range))

        let prefixStart = max(0, start - 96)
        let prefixRaw = ns.substring(with: NSRange(location: prefixStart, length: start - prefixStart))
        let prefix = String(normalizeWhitespace(prefixRaw).suffix(48))

        let suffixEnd = min(ns.length, end + 96)
        let suffixRaw = ns.substring(with: NSRange(location: end, length: suffixEnd - end))
        let suffix = String(normalizeWhitespace(suffixRaw).prefix(48))

        return (prefix, suffix)
    }

    @MainActor
    static func captureAnchor(on page: PDFPage, around point: CGPoint,
                              visibleInView: CGRect, reader: Reader) -> ReadingAnchor? {
        // Recognized text is not there yet when the book is opened again, so it can't lead back.
        guard reader.hasTextLayer(page), !reader.scans.isRecognized(page),
              let raw = page.string, !raw.isEmpty else { return nil }
        let view = reader.view
        let box = page.bounds(for: view.displayBox)

        func candidateLine(at probe: CGPoint) -> PDFSelection? {
            guard box.contains(probe), let line = page.selectionForLine(at: probe) else { return nil }
            let bounds = line.bounds(for: page)
            guard !bounds.isEmpty, bounds.insetBy(dx: -12, dy: -6).contains(probe) else { return nil }
            let text = normalizeWhitespace(line.string ?? "")
            guard text.count >= 6 else { return nil }
            return line
        }

        var chosen: PDFSelection?
        for dy: CGFloat in [0, -8, 8, -16, 16, -28, 28, -42, 42, -60, 60, -85, 85] {
            if let line = candidateLine(at: CGPoint(x: point.x, y: point.y + dy)) {
                chosen = line
                break
            }
        }
        if chosen == nil {
            let pageVisible = view.convert(visibleInView, to: page)
            if let whole = page.selection(for: pageVisible) {
                let lines = whole.selectionsByLine().filter { normalizeWhitespace($0.string ?? "").count >= 6 }
                chosen = lines.min { a, b in
                    let ba = a.bounds(for: page), bb = b.bounds(for: page)
                    return hypot(ba.midX - point.x, ba.midY - point.y) < hypot(bb.midX - point.x, bb.midY - point.y)
                }
            }
        }
        guard let line = chosen, line.numberOfTextRanges(on: page) > 0 else { return nil }

        let firstRange = line.range(at: 0, on: page)
        let lastRange = line.range(at: line.numberOfTextRanges(on: page) - 1, on: page)
        let start = firstRange.location
        let end = NSMaxRange(lastRange)
        let ns = raw as NSString
        guard start != NSNotFound, end > start, end <= ns.length else { return nil }

        let span = NSRange(location: start, length: end - start)
        let quote = normalizeWhitespace(ns.substring(with: span))
        guard quote.count >= 6 else { return nil }

        let (prefix, suffix) = contextAround(range: span, in: raw)
        let bounds = WordPreview.bounds(of: span, on: page, selection: line)
        let colFrac = Double((bounds.midX - box.minX) / max(1, box.width))
        return ReadingAnchor(quote: quote, prefix: prefix, suffix: suffix, columnFractionX: colFrac)
    }

    /// O(1) verification on ONLY the target page(s) saved in `snapshot`.
    /// Never scans the whole document.
    @MainActor
    static func verifyOriginalPosition(of snapshot: SelectionSnapshot,
                                       in doc: PDFDocument,
                                       reader: Reader) -> [NoteEmphasisRegion]? {
        let regions = snapshot.allPageRegions
        guard !regions.isEmpty else { return nil }
        let expected = normalizeWhitespace(snapshot.rawQuote)
        guard !expected.isEmpty else { return nil }
        if snapshot.isRecognized {
            // The page may not have its text now, or may be read a little differently: the place is what counts.
            let places = regions.filter { $0.pageIndex >= 0 && $0.pageIndex < doc.pageCount }.map { region in
                NoteEmphasisRegion(pageIndex: region.pageIndex,
                                   lineRects: region.lineRects.map(\.cgRect).filter { !$0.isNull && !$0.isEmpty })
            }.filter { !$0.lineRects.isEmpty }
            return places.isEmpty ? nil : places
        }

        var extractedParts: [String] = []
        var emphasisRegions: [NoteEmphasisRegion] = []

        for region in regions {
            guard region.pageIndex >= 0, region.pageIndex < doc.pageCount,
                  let page = doc.page(at: region.pageIndex),
                  reader.hasTextLayer(page),
                  let raw = page.string, !raw.isEmpty else { return nil }
            let ns = raw as NSString
            var pageExtracted: [String] = []
            var resolvedRects: [CGRect] = []

            if !region.lineRanges.isEmpty {
                for r in region.lineRanges {
                    let nsRange = r.nsRange
                    guard nsRange.location != NSNotFound,
                          nsRange.length > 0,
                          NSMaxRange(nsRange) <= ns.length else { return nil }
                    pageExtracted.append(ns.substring(with: nsRange))
                }
                resolvedRects = region.lineRects.map(\.cgRect).filter { !$0.isNull && !$0.isEmpty }
                if resolvedRects.isEmpty {
                    for r in region.lineRanges {
                        let b = WordPreview.bounds(of: r.nsRange, on: page)
                        if !b.isNull && !b.isEmpty { resolvedRects.append(b) }
                    }
                }
            } else if !region.lineRects.isEmpty {
                for cr in region.lineRects {
                    let rect = cr.cgRect
                    if let sel = page.selection(for: rect), let text = sel.string, !text.isEmpty {
                        pageExtracted.append(text)
                    }
                    if !rect.isNull && !rect.isEmpty { resolvedRects.append(rect) }
                }
            } else {
                return nil
            }

            let joined = pageExtracted.joined(separator: " ")
            extractedParts.append(joined)
            if !resolvedRects.isEmpty {
                emphasisRegions.append(NoteEmphasisRegion(pageIndex: region.pageIndex, lineRects: resolvedRects))
            }
        }

        let actual = normalizeWhitespace(extractedParts.joined(separator: " "))
        guard actual.caseInsensitiveCompare(expected) == .orderedSame, !emphasisRegions.isEmpty else {
            return nil
        }
        return emphasisRegions
    }

    @MainActor
    private static func scanPage(index pageIndex: Int, needle: String, in doc: PDFDocument, reader: Reader) -> [AnchorCandidate] {
        guard let page = doc.page(at: pageIndex), reader.hasTextLayer(page),
              let raw = page.string, !raw.isEmpty else { return [] }
        let units = Array(raw.utf16)
        var normUnits: [UInt16] = []
        var origMap: [Int] = []
        normUnits.reserveCapacity(units.count)
        origMap.reserveCapacity(units.count)
        var inSpace = false
        for (idx, u) in units.enumerated() {
            let isWS = u == 32 || u == 10 || u == 13 || u == 9 || u == 0xA0
            if isWS {
                if !inSpace && !normUnits.isEmpty {
                    normUnits.append(32)
                    origMap.append(idx)
                    inSpace = true
                }
            } else {
                normUnits.append(u)
                origMap.append(idx)
                inSpace = false
            }
        }
        guard !normUnits.isEmpty else { return [] }
        let normStr = String(utf16CodeUnits: normUnits, count: normUnits.count) as NSString
        var pageHits: [AnchorCandidate] = []
        var cachedLayout: PageColumnLayout?
        var cursor = 0
        while cursor < normStr.length {
            let found = normStr.range(
                of: needle, options: .caseInsensitive,
                range: NSRange(location: cursor, length: normStr.length - cursor)
            )
            if found.location == NSNotFound || found.length == 0 { break }
            let endIdx = min(origMap.count - 1, found.location + found.length - 1)
            if found.location < origMap.count {
                let origStart = origMap[found.location]
                let origEnd = min(units.count, origMap[endIdx] + 1)
                if origEnd > origStart,
                   let sel = page.selection(for: NSRange(location: origStart, length: origEnd - origStart)) {
                    let pStart = max(0, found.location - 48)
                    let pText = normStr.substring(with: NSRange(location: pStart, length: found.location - pStart))
                        .trimmingCharacters(in: .whitespaces)
                    let sStart = found.location + found.length
                    let sLen = min(48, normStr.length - sStart)
                    let sText = normStr.substring(with: NSRange(location: sStart, length: max(0, sLen)))
                        .trimmingCharacters(in: .whitespaces)
                    let range = NSRange(location: origStart, length: origEnd - origStart)
                    let lines = sel.selectionsByLine()
                    let lineRects = lines.map { $0.bounds(for: page) }.filter { !$0.isNull && !$0.isEmpty }
                    let fallbackRect = WordPreview.bounds(of: range, on: page, selection: sel)
                    let rects = lineRects.isEmpty ? (fallbackRect.isNull ? [] : [fallbackRect]) : lineRects
                    let union = rects.reduce(CGRect.null) { $0.union($1) }
                    let rect = union.isNull ? fallbackRect : union
                    if cachedLayout == nil {
                        cachedLayout = NoteOrdering.detectPageColumns(on: page, displayBox: reader.view.displayBox)
                    }
                    let colLabel = cachedLayout.flatMap { NoteOrdering.columnLabel(for: rect, layout: $0) }
                    pageHits.append(AnchorCandidate(
                        pageIndex: pageIndex,
                        bounds: rect,
                        lineRects: rects,
                        prefix: pText,
                        suffix: sText,
                        columnLabel: colLabel
                    ))
                }
            }
            cursor = found.location + max(1, found.length)
        }
        return pageHits
    }

    private static func disambiguate(_ hits: [AnchorCandidate], anchor: ReadingAnchor) -> AnchorLookup {
        if hits.isEmpty { return .notFound }
        if hits.count == 1 { return .unique(pageIndex: hits[0].pageIndex, bounds: hits[0].bounds) }

        let targetPrefix = anchor.prefix.lowercased()
        let targetSuffix = anchor.suffix.lowercased()
        guard targetPrefix.count >= 6 || targetSuffix.count >= 6 else {
            return .ambiguous(count: hits.count, candidates: hits)
        }
        let filtered = hits.filter { hit in
            let prefixOK: Bool
            if targetPrefix.count >= 6 {
                let check = String(targetPrefix.suffix(min(20, targetPrefix.count)))
                prefixOK = hit.prefix.lowercased().hasSuffix(check)
            } else {
                prefixOK = true
            }
            let suffixOK: Bool
            if targetSuffix.count >= 6 {
                let check = String(targetSuffix.prefix(min(20, targetSuffix.count)))
                suffixOK = hit.suffix.lowercased().hasPrefix(check)
            } else {
                suffixOK = true
            }
            return prefixOK && suffixOK
        }
        if filtered.count == 1 {
            return .unique(pageIndex: filtered[0].pageIndex, bounds: filtered[0].bounds)
        }
        let chosen = filtered.isEmpty ? hits : filtered
        return .ambiguous(count: chosen.count, candidates: chosen)
    }

    @MainActor
    static func locateAnchor(_ anchor: ReadingAnchor, in doc: PDFDocument, reader: Reader) -> AnchorLookup {
        let needle = normalizeWhitespace(anchor.quote)
        guard !needle.isEmpty else { return .notFound }
        var hits: [AnchorCandidate] = []
        for pageIndex in 0..<doc.pageCount {
            hits.append(contentsOf: scanPage(index: pageIndex, needle: needle, in: doc, reader: reader))
        }
        return disambiguate(hits, anchor: anchor)
    }

    /// Non-blocking batched fallback scan for large documents (e.g., 244-page textbooks).
    @MainActor
    static func locateAnchorAsync(_ anchor: ReadingAnchor, in doc: PDFDocument,
                                  reader: Reader, batchSize: Int = 12) async -> AnchorLookup {
        let needle = normalizeWhitespace(anchor.quote)
        guard !needle.isEmpty else { return .notFound }
        var hits: [AnchorCandidate] = []
        let total = doc.pageCount
        var index = 0
        let step = max(1, batchSize)
        while index < total {
            if Task.isCancelled { return .notFound }
            let end = min(total, index + step)
            for pageIndex in index..<end {
                hits.append(contentsOf: scanPage(index: pageIndex, needle: needle, in: doc, reader: reader))
            }
            index = end
            if index < total {
                await Task.yield()
            }
        }
        if Task.isCancelled { return .notFound }
        return disambiguate(hits, anchor: anchor)
    }
}

struct OutlineChapterEntry: Equatable, Sendable {
    let title: String
    let pageIndex: Int
    let y: CGFloat
}

enum ChapterMatcher {
    static func currentChapterIndex(in entries: [OutlineChapterEntry], pageIndex: Int, y: CGFloat) -> Int? {
        guard !entries.isEmpty else { return nil }
        return entries.lastIndex { $0.pageIndex < pageIndex || ($0.pageIndex == pageIndex && $0.y >= y) }
            ?? entries.firstIndex { $0.pageIndex == pageIndex }
    }

    static func entries(in doc: PDFDocument) -> [OutlineChapterEntry] {
        guard let root = doc.outlineRoot, root.numberOfChildren > 0 else { return [] }
        var result: [OutlineChapterEntry] = []
        func walk(_ node: PDFOutline) {
            for idx in 0..<node.numberOfChildren {
                guard let child = node.child(at: idx) else { continue }
                if let dest = child.destination, let page = dest.page, page.document === doc {
                    let title = child.label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    result.append(OutlineChapterEntry(title: title, pageIndex: doc.index(for: page), y: dest.point.y))
                }
                walk(child)
            }
        }
        walk(root)
        return result
    }

    /// Chapter-level outline entries for grouping and chapter-end reminders.
    /// Keeps flat outlines intact and unwraps a single root wrapper (such as a book title)
    /// when it wraps multiple chapters, without splitting chapters into leaf subsections.
    static func chapterEntries(in doc: PDFDocument) -> [OutlineChapterEntry] {
        guard let root = doc.outlineRoot, root.numberOfChildren > 0 else { return [] }
        let container = chapterContainer(from: root)
        let resolved = directChapterEntries(of: container, in: doc)
        if !resolved.isEmpty || container === root {
            return resolved
        }
        return directChapterEntries(of: root, in: doc)
    }

    private static func chapterContainer(from root: PDFOutline) -> PDFOutline {
        var container = root
        var depth = 0
        while depth < 16, container.numberOfChildren == 1, let only = container.child(at: 0) {
            if only.numberOfChildren >= 2 || (only.numberOfChildren == 1 && destination(of: only) == nil) {
                container = only
                depth += 1
            } else {
                break
            }
        }
        return container
    }

    // kept: begin
    private static let partLabelRegex = try! NSRegularExpression(
        pattern: #"^(?:(?:part|book|volume|vol\.?|unit)\s+(?:[IVXLCDM]+|\d+|one|two|three|four|five|six|seven|eight|nine|ten)\b|第\s*[一二三四五六七八九十百零〇两兩\d]+\s*[部篇卷编編册冊]|[上下中][篇卷编編册冊部]|[部篇卷编編]\s*(?:[IVXLCDM]+|\d+|[一二三四五六七八九十]+))"#,
        options: [.caseInsensitive]
    )

    private static let chapterLabelRegex = try! NSRegularExpression(
        pattern: #"^(?:(?:chapter|ch\.?)\s+(?:[IVXLCDM]+|\d+)\b|第\s*[一二三四五六七八九十百零〇两兩\d]+\s*章)"#,
        options: [.caseInsensitive]
    )
    // kept: end

    private static func matchesRegex(_ regex: NSRegularExpression, label: String?) -> Bool {
        guard let trimmed = label?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return false
        }
        let ns = trimmed as NSString
        return regex.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)) != nil
    }

    private static func isPartContainer(_ node: PDFOutline) -> Bool {
        guard node.numberOfChildren > 0 else { return false }
        if matchesRegex(chapterLabelRegex, label: node.label) {
            return false
        }
        if matchesRegex(partLabelRegex, label: node.label) {
            return true
        }
        for idx in 0..<node.numberOfChildren {
            if let child = node.child(at: idx), matchesRegex(chapterLabelRegex, label: child.label) {
                return true
            }
        }
        return false
    }

    private static func directChapterEntries(of container: PDFOutline, in doc: PDFDocument) -> [OutlineChapterEntry] {
        var result: [OutlineChapterEntry] = []
        result.reserveCapacity(container.numberOfChildren)
        for idx in 0..<container.numberOfChildren {
            guard let child = container.child(at: idx) else { continue }
            if isPartContainer(child) {
                var expanded: [OutlineChapterEntry] = []
                expanded.reserveCapacity(child.numberOfChildren)
                for subIdx in 0..<child.numberOfChildren {
                    guard let grandChild = child.child(at: subIdx),
                          let entry = resolveChapterEntry(for: grandChild, in: doc) else { continue }
                    expanded.append(entry)
                }
                if !expanded.isEmpty {
                    result.append(contentsOf: expanded)
                    continue
                }
            }
            if let entry = resolveChapterEntry(for: child, in: doc) {
                result.append(entry)
            }
        }
        return result
    }

    private static func destination(of node: PDFOutline) -> PDFDestination? {
        node.destination ?? (node.action as? PDFActionGoTo)?.destination
    }

    private static func resolveChapterEntry(for node: PDFOutline, in doc: PDFDocument) -> OutlineChapterEntry? {
        let ownTitle = node.label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if let dest = destination(of: node), let page = dest.page, page.document === doc {
            let pageIndex = doc.index(for: page)
            if pageIndex != NSNotFound {
                let y = dest.point.y.isFinite ? dest.point.y : .greatestFiniteMagnitude
                return OutlineChapterEntry(title: ownTitle, pageIndex: pageIndex, y: y)
            }
        }
        guard let fallback = firstDescendantDestination(in: node, doc: doc, depth: 0) else { return nil }
        let title = ownTitle.isEmpty ? fallback.title : ownTitle
        return OutlineChapterEntry(title: title, pageIndex: fallback.pageIndex, y: fallback.y)
    }

    private static func firstDescendantDestination(
        in node: PDFOutline,
        doc: PDFDocument,
        depth: Int
    ) -> OutlineChapterEntry? {
        guard depth < 16 else { return nil }
        for idx in 0..<node.numberOfChildren {
            guard let child = node.child(at: idx) else { continue }
            if let dest = destination(of: child), let page = dest.page, page.document === doc {
                let pageIndex = doc.index(for: page)
                if pageIndex != NSNotFound {
                    let title = child.label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let y = dest.point.y.isFinite ? dest.point.y : .greatestFiniteMagnitude
                    return OutlineChapterEntry(title: title, pageIndex: pageIndex, y: y)
                }
            }
            if let deeper = firstDescendantDestination(in: child, doc: doc, depth: depth + 1) {
                return deeper
            }
        }
        return nil
    }

    static func chapterTitle(in doc: PDFDocument, pageIndex: Int, y: CGFloat) -> String? {
        let items = entries(in: doc)
        guard let idx = currentChapterIndex(in: items, pageIndex: pageIndex, y: y) else { return nil }
        let title = items[idx].title.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? nil : title
    }
}
