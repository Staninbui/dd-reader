import Foundation
import PDFKit

/// A parsed body-text reference mention on a single page, before or after index resolution.
struct ReferenceMention: Sendable, Equatable {
    let kind: ReferenceKind
    /// One number for single mentions, or expanded sequential numbers for ranges/lists (`[3, 7–9]`, `Eqs. (3)–(5)`).
    let numbers: [String]
    /// Cluster identifier stable across hover jitter inside a multi-number span.
    let clusterKey: String
    /// Surface string in body text (e.g. `"Fig. 4"`, `"[7–9]"`, `"(4)"`).
    let words: String
    /// Bounding box in PDF page coordinates.
    let bounds: CGRect
    let pageIndex: Int
    let columnIndex: Int
}

/// Parses body-text linkless mentions (`Fig. 4`, `Table 2`, `Eq. (3)`, `[12]`, `[3, 7–9]`, etc.)
/// per column in reading order, applying false-positive suppression guards.
enum ReferenceMentionParser {
    private struct RowWordSlice {
        let rowRange: NSRange
        let pageRange: NSRange
    }

    private struct PreparedRow {
        let columnIndex: Int
        let box: CGRect
        let text: String
        let slices: [RowWordSlice]
        let isCaptionLine: Bool
        let isDisplayEquationLine: Bool
    }

    // MARK: - Regexes (kept raw for CJK characters)

    // kept: begin
    private static let figureRegex = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9])((?i:Supplementary\s+Figures?|Supplementary\s+Figs?\.?|Figures?|Figs?\.?)|图|圖|図)\s*([A-Z]\.?\d+(?:[.\-–—]\d+)*|\d+(?:[.\-–—]\d+)*)(?:\(?([a-z])\)?)?(?!\.\d|\d)"#
    )

    private static let tableRegex = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9])((?i:Tables?|Tabs?\.?)|表)\s*([A-Z]\.?\d+(?:[.\-–—]\d+)*|\d+(?:[.\-–—]\d+)*|[IVXL]+)(?![\dA-Za-z]|\.\d)"#
    )

    private static let equationCueStartRegex = try! NSRegularExpression(
        pattern: #"(?:(?<![A-Za-z0-9])(?i:Equations?|Eqns?\.?|Eqs?\.?|Formulas?)|公式|方程式|方程|式)"#
    )

    private static let equationRangeTailRegex = try! NSRegularExpression(
        pattern: #"^\s*(?:[\(（]\s*(\d+)\s*[\)）]\s*[-–—~]\s*[\(（]\s*(\d+)\s*[\)）]|[\(（]\s*(\d+)\s*[-–—~]\s*(\d+)\s*[\)）]|(\d+)\s*[-–—~]\s*(\d+)(?!\.\d|\d))"#
    )

    private static let equationSingleTailRegex = try! NSRegularExpression(
        pattern: #"^\s*(?:[\(（]\s*([A-Z]\.?\d+(?:[.\-–—]\d+)*|\d+(?:[.\-–—]\d+)*[a-z]?)\s*[\)）]|([A-Z]\.?\d+(?:[.\-–—]\d+)*|\d+(?:[.\-–—]\d+)*[a-z]?)(?!\.\d|\d))"#
    )

    private static let equationContinueRegex = try! NSRegularExpression(
        pattern: #"^\s*(?:,\s*(?i:and|or)\b|[,;]|(?i:and|or)\b|&|、|和|与)\s*(?:([\(（]\s*([A-Z]\.?\d+(?:[.\-–—]\d+)*|\d+(?:[.\-–—]\d+)*[a-z]?)\s*[\)）])|([A-Z]\.?\d+(?:[.\-–—]\d+)*|\d+(?:[.\-–—]\d+)*[a-z]?)(?![\dA-Za-z]|\.\d))"#
    )

    /// Two-character CJK compound nouns ending in a single-character cue (`图`/`表`/`式`) that are
    /// ordinary prose words rather than figure/table/equation references (e.g. "方式(2)", "代表 2", "地图 2").
    /// Natural Chinese connectors ("在", "和", "将", "把", "代入", "利用", "列于", "绘于", "的", "了", "是", "中"...)
    /// are NOT blocked, so normal prose references resolve reliably.
    private static let blockedCJKFigureCompounds: Set<String> = [
        "地图", "地圖", "地図", "试图", "試圖", "意图", "意圖", "意図", "企图", "企圖",
        "截图", "截圖", "草图", "草圖", "蓝图", "藍圖", "拼图", "拼圖", "构图", "構圖",
        "绘图", "繪圖", "制图", "製圖", "修图", "修圖", "抠图", "摳圖", "配图", "配圖",
        "插图", "插圖", "视图", "視圖", "版图", "版圖", "宏图", "宏圖", "鸿图", "鴻圖",
        "贪图", "貪圖", "妄图", "妄圖", "力图", "力圖", "图图", "美图", "原图", "略图",
        "程图", "状图", "线图", "点图", "饼图", "热图", "星图", "星圖", "云图", "雲圖",
        "挂图", "贴图", "底图"
    ]
    private static let blockedCJKTableCompounds: Set<String> = [
        "代表", "发表", "發表", "列表", "报表", "報表", "图表", "圖表", "地表", "外表",
        "仪表", "儀表", "手表", "手錶", "钟表", "鐘錶", "电表", "電表", "水表", "课表",
        "課表", "年表", "词表", "詞表", "字表", "码表", "碼表", "量表", "总表", "總表",
        "简表", "簡表", "细表", "細表", "详表", "詳表", "体表", "體表", "师表", "師表",
        "秒表", "度表", "雨表"
    ]
    private static let blockedCJKEquationCompounds: Set<String> = [
        "方式", "形式", "模式", "格式", "样式", "樣式", "款式", "正式", "中式", "西式",
        "日式", "美式", "欧式", "歐式", "法式", "韩式", "韓式", "港式", "台式", "新式",
        "旧式", "舊式", "老式", "古式", "复式", "複式", "单式", "單式", "制式", "仪式",
        "儀式", "招式", "架式", "把式", "程式", "图式", "圖式", "句式", "范式", "範式",
        "版式", "变式", "變式", "定式"
    ]
    /// Chinese quantity classifiers immediately following a single-character CJK cue + number
    /// indicate a noun phrase ("表 2 个样本", "发表 3 篇", "试图 3 次"), not a reference.
    private static let cjkQuantityClassifiers: Set<Unicode.Scalar> = Set(
        "个個种種次倍名位台件家天年月岁歲元万萬亿億篇%％".unicodeScalars
    )

    private static let citationRegex = try! NSRegularExpression(
        pattern: #"\[(\s*\d{1,4}(?:\s*[-–—~]\s*\d{1,4})?(?:\s*[,;]\s*\d{1,4}(?:\s*[-–—~]\s*\d{1,4})?)*\s*)\]"#
    )

    private static let referencesHeadingRegex = try! NSRegularExpression(
        pattern: #"^(?:\d+(?:\.\d+)*\.?\s+|[IVX]+\.?\s+)?(?:References|Bibliography|Works\s+Cited|Literature\s+Cited|参考文献|引用文献|参考文献一覧)\s*$"#,
        options: [.caseInsensitive]
    )

    private static let appendixHeadingRegex = try! NSRegularExpression(
        pattern: #"^(?:Appendix(?:\s+[A-Z0-9]+)?|Supplementary\s+(?:Material|Information|Data)|附录|附錄|付録)\b"#,
        options: [.caseInsensitive]
    )

    private static let captionLineRegex = try! NSRegularExpression(
        pattern: #"^[(\[•■▶*\s]{0,2}(?:F(?:igure|IGURE|ig|IG)|S(?:upplementary Fig(?:ure)?)|T(?:able|ABLE|ab|AB)|图|圖|図|表)\.?\s*(?:[A-Z]{1,2}\.?)?(?:\d+(?:[.\-–]\d+)*|[IVXL]+)\s*[.:：—–|]"#
    )
    // kept: end

    private static let bracketRefStartRegex = try! NSRegularExpression(pattern: #"^\[(\d{1,4})\]\s+\S"#)
    private static let letteredSectionBreakRegex = try! NSRegularExpression(
        pattern: #"^[A-Z]\s{1,4}\p{Lu}[\p{L}\p{N}\s:,.\-–—]{2,}$"#
    )
    private static let marginTagRegex = try! NSRegularExpression(
        pattern: #"^\(\s*(\d+(?:[.\-–]\d+)*[a-z]?|[A-Z]\.?\d+(?:[.\-–]\d+)*)\s*\)$"#
    )
    private static let mathPrecedingChars = CharacterSet(charactersIn: "=≠∈∉⊂⊆⊃⊇≈∼~<>≤≥+-−*×/→↦")

    // MARK: - Public Entry Point

    @MainActor
    static func parse(
        page: PDFPage,
        pageIndex: Int,
        isInReferences: ((Int, CGFloat, CGFloat) -> Bool)? = nil,
        maxCitationNumber: Int = 999
    ) -> [ReferenceMention] {
        guard page.rotation % 360 == 0, let rawText = page.string, !rawText.isEmpty else { return [] }
        let rawNS = rawText as NSString
        let rawLines = ColumnSelection.readLines(page, splitCJK: false)
        guard !rawLines.isEmpty else { return [] }

        var wordsByLine: [(regionLine: ReferenceRegion.Line, words: [ColumnSelection.Word])] = []
        wordsByLine.reserveCapacity(rawLines.count)
        var regionLines: [ReferenceRegion.Line] = []
        regionLines.reserveCapacity(rawLines.count)

        for line in rawLines {
            guard let first = line.words.first?.range, let last = line.words.last?.range else { continue }
            let unionRange = NSUnionRange(first, last)
            guard NSMaxRange(unionRange) <= rawNS.length else { continue }
            let text = rawNS.substring(with: unionRange)
            let regLine = ReferenceRegion.Line(box: line.box, text: text)
            regionLines.append(regLine)
            wordsByLine.append((regLine, line.words))
        }

        let pageBox = page.bounds(for: .cropBox)
        let regionPage = ReferenceRegion.Page(box: pageBox, lines: regionLines)
        let columns = ReferenceRegion.columns(of: regionPage)

        // Pre-group rows per column in visual reading order (left column top-to-bottom, then right column).
        // Partition lines at gutter midpoints so each line belongs to at most one column slice,
        // avoiding duplicate mentions on full-width lines from `ReferenceRegion.rows`'s ±6pt tolerance
        // while still preserving short lines beside indented captions.
        var linesByColumn = Array(repeating: [ReferenceRegion.Line](), count: columns.count)
        if columns.count <= 1 {
            if !columns.isEmpty {
                linesByColumn[0] = regionLines
            }
        } else {
            let gutterMidpoints = (0..<(columns.count - 1)).map { idx in
                (columns[idx].upperBound + columns[idx + 1].lowerBound) / 2
            }
            for line in regionLines where !line.box.isEmpty {
                let colIdx = gutterMidpoints.firstIndex { line.box.midX <= $0 } ?? (columns.count - 1)
                linesByColumn[colIdx].append(line)
            }
        }

        var columnRows: [[(row: ReferenceRegion.Row, prepared: PreparedRow)]] = []
        columnRows.reserveCapacity(columns.count)

        for (colIdx, col) in columns.enumerated() {
            let colPage = ReferenceRegion.Page(box: pageBox, lines: linesByColumn[colIdx])
            let rows = ReferenceRegion.rows(colPage, in: pageBox.minX...pageBox.maxX)
            var preparedList: [(ReferenceRegion.Row, PreparedRow)] = []
            preparedList.reserveCapacity(rows.count)
            for row in rows {
                let prepared = prepareRow(row, colIdx: colIdx, column: col, wordsByLine: wordsByLine, rawNS: rawNS)
                preparedList.append((row, prepared))
            }
            columnRows.append(preparedList)
        }

        // Same-page fallback bibliography suppression (used when index is not yet ready or as extra guard)
        let fallbackRefRows = detectFallbackReferences(in: columnRows)

        var mentions: [ReferenceMention] = []
        for (colIdx, rows) in columnRows.enumerated() {
            for (rowIdx, item) in rows.enumerated() {
                let row = item.row
                let prepared = item.prepared

                if let isInReferences, isInReferences(pageIndex, row.box.midY, row.box.midX) {
                    continue
                }
                if fallbackRefRows.contains(RowID(col: colIdx, row: rowIdx)) {
                    continue
                }

                let rowMentions = parseRow(
                    prepared,
                    page: page,
                    pageIndex: pageIndex,
                    maxCitationNumber: maxCitationNumber
                )
                mentions.append(contentsOf: rowMentions)
            }
        }
        return mentions
    }

    private struct RowID: Hashable {
        let col: Int
        let row: Int
    }

    private static func detectFallbackReferences(
        in columnRows: [[(row: ReferenceRegion.Row, prepared: PreparedRow)]]
    ) -> Set<RowID> {
        var suppressed: Set<RowID> = []
        var inExplicitRef = false

        for (colIdx, rows) in columnRows.enumerated() {
            // Also detect >= 2 bracketed [N] citation lines at consistent left margin in this column
            var bracketRows: [(idx: Int, minX: CGFloat)] = []
            for (rowIdx, item) in rows.enumerated() {
                let t = item.prepared.text.trimmingCharacters(in: .whitespaces)
                let ns = t as NSString
                if bracketRefStartRegex.firstMatch(in: t, range: NSRange(location: 0, length: ns.length)) != nil {
                    bracketRows.append((rowIdx, item.row.box.minX))
                }
            }
            var clusterStartRow: Int?
            var anchorMinX: CGFloat?
            if bracketRows.count >= 2 {
                let xs = bracketRows.map(\.minX).sorted()
                let anchor = xs[xs.count / 2]
                let aligned = bracketRows.filter { abs($0.minX - anchor) <= 10 }
                if aligned.count >= 2 {
                    clusterStartRow = aligned[0].idx
                    anchorMinX = anchor
                }
            } else if bracketRows.count == 1 {
                anchorMinX = bracketRows[0].minX
            }

            var inCluster = false
            for (rowIdx, item) in rows.enumerated() {
                let t = item.prepared.text.trimmingCharacters(in: .whitespaces)
                let ns = t as NSString
                let range = NSRange(location: 0, length: ns.length)
                if referencesHeadingRegex.firstMatch(in: t, range: range) != nil {
                    inExplicitRef = true
                    if anchorMinX == nil { anchorMinX = item.row.box.minX }
                    suppressed.insert(RowID(col: colIdx, row: rowIdx))
                    continue
                }
                if appendixHeadingRegex.firstMatch(in: t, range: range) != nil {
                    inExplicitRef = false
                    inCluster = false
                    continue
                }
                if (inExplicitRef || inCluster),
                   letteredSectionBreakRegex.firstMatch(in: t, range: range) != nil,
                   ReferenceIndex.isLikelyPostRefSectionHeading(t) {
                    let hasFollowingBracket = bracketRows.contains { $0.idx > rowIdx }
                    let isIndented = anchorMinX.map { item.row.box.minX > $0 + 8 } ?? false
                    if !hasFollowingBracket && !isIndented {
                        inExplicitRef = false
                        inCluster = false
                        continue
                    }
                }
                if let start = clusterStartRow, rowIdx == start {
                    inCluster = true
                }
                if inExplicitRef || inCluster {
                    suppressed.insert(RowID(col: colIdx, row: rowIdx))
                }
            }
        }
        return suppressed
    }

    @MainActor
    private static func prepareRow(
        _ row: ReferenceRegion.Row,
        colIdx: Int,
        column: ClosedRange<CGFloat>,
        wordsByLine: [(regionLine: ReferenceRegion.Line, words: [ColumnSelection.Word])],
        rawNS: NSString
    ) -> PreparedRow {
        var text = ""
        var slices: [RowWordSlice] = []
        var usedLineIndices: Set<Int> = []

        for (pieceIndex, piece) in row.pieces.enumerated() {
            if pieceIndex > 0 { text += " " }
            let matchedIdx = wordsByLine.indices.first { idx in
                !usedLineIndices.contains(idx)
                    && wordsByLine[idx].regionLine.box == piece.box
                    && wordsByLine[idx].regionLine.text == piece.text
            }
            if let matchedIdx {
                usedLineIndices.insert(matchedIdx)
                let words = wordsByLine[matchedIdx].words
                var cursor = words.first?.range.location ?? 0
                for (wIdx, word) in words.enumerated() {
                    if wIdx > 0 {
                        let gapLoc = cursor
                        let gapLen = max(0, word.range.location - gapLoc)
                        if gapLen > 0 && gapLoc + gapLen <= rawNS.length {
                            let gapText = rawNS.substring(with: NSRange(location: gapLoc, length: gapLen))
                            let start = (text as NSString).length
                            text += gapText
                            let len = (text as NSString).length - start
                            if len > 0 {
                                slices.append(RowWordSlice(
                                    rowRange: NSRange(location: start, length: len),
                                    pageRange: NSRange(location: gapLoc, length: gapLen)
                                ))
                            }
                        }
                    }
                    let wordText = rawNS.substring(with: word.range)
                    let start = (text as NSString).length
                    text += wordText
                    let len = (text as NSString).length - start
                    if len > 0 {
                        slices.append(RowWordSlice(
                            rowRange: NSRange(location: start, length: len),
                            pageRange: word.range
                        ))
                    }
                    cursor = NSMaxRange(word.range)
                }
            } else {
                text += piece.text
            }
        }

        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let trimmedNS = trimmed as NSString
        let tokens = trimmed.split(separator: " ").prefix(2).map(String.init)
        let isCaption = ColumnSelection.isCaption(tokens)
            || captionLineRegex.firstMatch(in: trimmed, range: NSRange(location: 0, length: trimmedNS.length)) != nil

        let isEqLine: Bool = {
            guard row.pieces.count >= 2 else { return false }
            if let last = row.pieces.last {
                let lt = last.text.trimmingCharacters(in: .whitespaces)
                if marginTagRegex.firstMatch(in: lt, range: NSRange(location: 0, length: (lt as NSString).length)) != nil {
                    let prev = row.pieces[row.pieces.count - 2]
                    if last.box.maxX > column.upperBound - 24 || last.box.minX - prev.box.maxX >= 24 {
                        return true
                    }
                }
            }
            if let first = row.pieces.first {
                let ft = first.text.trimmingCharacters(in: .whitespaces)
                if marginTagRegex.firstMatch(in: ft, range: NSRange(location: 0, length: (ft as NSString).length)) != nil {
                    let next = row.pieces[1]
                    if first.box.minX < column.lowerBound + 24 || next.box.minX - first.box.maxX >= 24 {
                        return true
                    }
                }
            }
            return false
        }()

        return PreparedRow(
            columnIndex: colIdx,
            box: row.box,
            text: text,
            slices: slices,
            isCaptionLine: isCaption,
            isDisplayEquationLine: isEqLine
        )
    }

    // MARK: - Row Parsing

    @MainActor
    private static func parseRow(
        _ row: PreparedRow,
        page: PDFPage,
        pageIndex: Int,
        maxCitationNumber: Int
    ) -> [ReferenceMention] {
        let text = row.text
        let ns = text as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        guard fullRange.length > 0 else { return [] }

        var results: [(range: NSRange, mention: ReferenceMention)] = []
        var occupied: [NSRange] = []

        func isOccupied(_ range: NSRange) -> Bool {
            occupied.contains { NSIntersectionRange($0, range).length > 0 }
        }

        func emit(range: NSRange, kind: ReferenceKind, numbers: [String], clusterKey: String) {
            guard !isOccupied(range) else { return }
            if row.isCaptionLine && range.location <= 3 { return }
            guard let rect = bounds(for: range, in: row, on: page) else { return }
            occupied.append(range)
            let surface = ns.substring(with: range)
            results.append((range, ReferenceMention(
                kind: kind,
                numbers: numbers,
                clusterKey: clusterKey,
                words: surface,
                bounds: rect,
                pageIndex: pageIndex,
                columnIndex: row.columnIndex
            )))
        }

        // 1. Equations (require explicit cue)
        let cueMatches = equationCueStartRegex.matches(in: text, range: fullRange)
        for cue in cueMatches {
            let cueText = ns.substring(with: cue.range)
            let isBareCJKShi = cueText == "式" // kept
            let afterCue = NSMaxRange(cue.range)
            guard afterCue < ns.length else { continue }
            let tailRange = NSRange(location: afterCue, length: ns.length - afterCue)

            if let rangeMatch = equationRangeTailRegex.firstMatch(in: text, range: tailRange) {
                let isParenthesizedRange = rangeMatch.range(at: 1).location != NSNotFound || rangeMatch.range(at: 3).location != NSNotFound
                if isBareCJKShi && !isParenthesizedRange { continue }
                let g1 = rangeMatch.range(at: 1).location != NSNotFound ? rangeMatch.range(at: 1)
                    : (rangeMatch.range(at: 3).location != NSNotFound ? rangeMatch.range(at: 3) : rangeMatch.range(at: 5))
                let g2 = rangeMatch.range(at: 2).location != NSNotFound ? rangeMatch.range(at: 2)
                    : (rangeMatch.range(at: 4).location != NSNotFound ? rangeMatch.range(at: 4) : rangeMatch.range(at: 6))
                let span = NSRange(location: cue.range.location, length: NSMaxRange(rangeMatch.range) - cue.range.location)
                if isBareCJKShi, !passesSingleCharCJKGuard(cueRange: cue.range, fullMatch: span, in: ns, kind: .equation) {
                    continue
                }
                if let a = Int(ns.substring(with: g1)), let b = Int(ns.substring(with: g2)),
                   a >= 1, b > a, b - a <= 50 {
                    let expanded = (a...b).map(String.init)
                    emit(range: span, kind: .equation, numbers: expanded, clusterKey: "eq:\(a)-\(b)")
                }
                continue
            }

            if let singleMatch = equationSingleTailRegex.firstMatch(in: text, range: tailRange) {
                let hasParens = singleMatch.range(at: 1).location != NSNotFound
                // Bare single-char CJK "式" requires parentheses ("式 (2)" / "式（2）") so "方式 2" / "式 2" never false-triggers.
                if isBareCJKShi && !hasParens { continue }
                let numRange = hasParens ? singleMatch.range(at: 1) : singleMatch.range(at: 2)
                let num = ReferenceIndex.normalizeNumber(ns.substring(with: numRange))
                let firstSpan = NSRange(location: cue.range.location, length: NSMaxRange(singleMatch.range) - cue.range.location)
                if isBareCJKShi, !passesSingleCharCJKGuard(cueRange: cue.range, fullMatch: firstSpan, in: ns, kind: .equation) {
                    continue
                }
                emit(range: firstSpan, kind: .equation, numbers: [num], clusterKey: "eq:\(num)")

                var cursor = NSMaxRange(singleMatch.range)
                while cursor < ns.length {
                    let remRange = NSRange(location: cursor, length: ns.length - cursor)
                    guard let cont = equationContinueRegex.firstMatch(in: text, range: remRange) else { break }
                    let contHasParens = cont.range(at: 1).location != NSNotFound
                    if isBareCJKShi && !contHasParens { break }
                    let targetSpan = contHasParens ? cont.range(at: 1) : cont.range(at: 3)
                    let numSpan = contHasParens ? cont.range(at: 2) : cont.range(at: 3)
                    let contNum = ReferenceIndex.normalizeNumber(ns.substring(with: numSpan))
                    emit(range: targetSpan, kind: .equation, numbers: [contNum], clusterKey: "eq:\(contNum)")
                    cursor = NSMaxRange(cont.range)
                }
            }
        }

        // 2. Figures
        for match in figureRegex.matches(in: text, range: fullRange) {
            let cueRange = match.range(at: 1)
            let cueText = ns.substring(with: cueRange)
            if cueText.count == 1, !passesSingleCharCJKGuard(cueRange: cueRange, fullMatch: match.range, in: ns, kind: .figure) {
                continue
            }
            let base = ReferenceIndex.normalizeNumber(ns.substring(with: match.range(at: 2)))
            let sub = match.range(at: 3).location != NSNotFound ? ns.substring(with: match.range(at: 3)) : ""
            let num = base + sub
            emit(range: match.range, kind: .figure, numbers: [num], clusterKey: "fig:\(num)")
        }

        // 3. Tables
        for match in tableRegex.matches(in: text, range: fullRange) {
            let cueRange = match.range(at: 1)
            let cueText = ns.substring(with: cueRange)
            if cueText.count == 1, !passesSingleCharCJKGuard(cueRange: cueRange, fullMatch: match.range, in: ns, kind: .table) {
                continue
            }
            let num = ReferenceIndex.normalizeNumber(ns.substring(with: match.range(at: 2)))
            emit(range: match.range, kind: .table, numbers: [num], clusterKey: "tab:\(num)")
        }

        // 4. Citations
        if !row.isDisplayEquationLine {
            for match in citationRegex.matches(in: text, range: fullRange) {
                guard !isOccupied(match.range) else { continue }
                guard passesBracketGuards(matchRange: match.range, in: ns) else { continue }
                let inside = ns.substring(with: match.range(at: 1))
                guard let expanded = expandCitationList(inside, maxCitationNumber: maxCitationNumber), !expanded.isEmpty else {
                    continue
                }
                let clusterKey = "cite:" + expanded.joined(separator: ",")
                emit(range: match.range, kind: .citation, numbers: expanded, clusterKey: clusterKey)
            }
        }

        return results.sorted { $0.range.location < $1.range.location }.map(\.mention)
    }

    private static func passesSingleCharCJKGuard(
        cueRange: NSRange,
        fullMatch: NSRange,
        in ns: NSString,
        kind: ReferenceKind
    ) -> Bool {
        if cueRange.location > 0 {
            let prevCode = ns.character(at: cueRange.location - 1)
            if let prevScalar = UnicodeScalar(prevCode), prevScalar.properties.isIdeographic {
                let cueStr = ns.substring(with: cueRange)
                let compound = String(prevScalar) + cueStr
                let blocked: Set<String>
                switch kind {
                case .figure: blocked = blockedCJKFigureCompounds
                case .table: blocked = blockedCJKTableCompounds
                case .equation: blocked = blockedCJKEquationCompounds
                default: blocked = []
                }
                if blocked.contains(compound) { return false }
            }
        }
        // Reject quantity classifiers right after the number ("表 2 个样本", "图 3 种").
        var after = NSMaxRange(fullMatch)
        while after < ns.length {
            let ch = ns.character(at: after)
            if ch == 0x20 || ch == 0x09 || ch == 0xA0 {
                after += 1
                continue
            }
            if let nextScalar = UnicodeScalar(ch), cjkQuantityClassifiers.contains(nextScalar) {
                return false
            }
            break
        }
        return true
    }

    private static func passesBracketGuards(matchRange: NSRange, in ns: NSString) -> Bool {
        // Immediate character before `[` (no whitespace skipped)
        if matchRange.location > 0 {
            let prevCode = ns.character(at: matchRange.location - 1)
            if let scalar = UnicodeScalar(prevCode) {
                if CharacterSet.alphanumerics.contains(scalar) && scalar.isASCII { return false }
                if scalar == ")" || scalar == "]" { return false }
            }
            // Non-whitespace preceding character (skipping spaces/tabs)
            var idx = matchRange.location - 1
            while idx >= 0 {
                let ch = ns.character(at: idx)
                if ch == 0x20 || ch == 0x09 || ch == 0xA0 {
                    idx -= 1
                    continue
                }
                if let scalar = UnicodeScalar(ch), mathPrecedingChars.contains(scalar) {
                    return false
                }
                break
            }
        }

        // Immediate character after `]`
        let after = NSMaxRange(matchRange)
        if after < ns.length {
            let nextCode = ns.character(at: after)
            if let scalar = UnicodeScalar(nextCode), scalar == "^" || scalar == "_" || scalar == "×" {
                return false
            }
        }
        return true
    }

    static func expandCitationList(_ inside: String, maxCitationNumber: Int = 999) -> [String]? {
        let parts = inside.components(separatedBy: CharacterSet(charactersIn: ",;"))
        var result: [String] = []
        var seen: Set<String> = []

        func isValid(_ n: Int) -> Bool {
            guard n >= 1, n <= 9999 else { return false }
            if ((1900...2099).contains(n) || n > 999) && maxCitationNumber < n {
                return false
            }
            return true
        }

        for rawPart in parts {
            let part = rawPart.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !part.isEmpty else { return nil }
            let normalized = part
                .replacingOccurrences(of: "–", with: "-")
                .replacingOccurrences(of: "—", with: "-")
                .replacingOccurrences(of: "~", with: "-")
            let bounds = normalized.split(separator: "-", omittingEmptySubsequences: false)
            if bounds.count == 1 {
                let token = String(bounds[0]).trimmingCharacters(in: .whitespaces)
                guard let n = Int(token), isValid(n) else { return nil }
                let str = String(n)
                if seen.insert(str).inserted { result.append(str) }
            } else if bounds.count == 2 {
                let left = String(bounds[0]).trimmingCharacters(in: .whitespaces)
                let right = String(bounds[1]).trimmingCharacters(in: .whitespaces)
                guard let a = Int(left), let b = Int(right),
                      isValid(a), isValid(b), b > a, b - a <= 50 else {
                    return nil
                }
                for n in a...b {
                    let str = String(n)
                    if seen.insert(str).inserted { result.append(str) }
                }
            } else {
                return nil
            }
        }
        return result.isEmpty ? nil : result
    }

    // MARK: - Bounds Mapping

    @MainActor
    private static func bounds(for rowRange: NSRange, in row: PreparedRow, on page: PDFPage) -> CGRect? {
        var pageRanges: [NSRange] = []
        for slice in row.slices {
            let overlap = NSIntersectionRange(rowRange, slice.rowRange)
            guard overlap.length > 0 else { continue }
            let offsetInSlice = overlap.location - slice.rowRange.location
            let mapped = NSRange(location: slice.pageRange.location + offsetInSlice, length: overlap.length)
            if let last = pageRanges.last, NSMaxRange(last) == mapped.location {
                pageRanges[pageRanges.count - 1] = NSRange(location: last.location, length: last.length + mapped.length)
            } else {
                pageRanges.append(mapped)
            }
        }

        guard !pageRanges.isEmpty else { return nil }
        if pageRanges.count == 1, let sel = page.selection(for: pageRanges[0]) {
            let rect = sel.bounds(for: page)
            return rect.isNull || rect.isEmpty ? nil : rect
        }

        var union = CGRect.null
        for r in pageRanges {
            if let rect = page.selection(for: r)?.bounds(for: page), !rect.isNull, !rect.isEmpty {
                union = union.union(rect)
            }
        }
        return union.isNull || union.isEmpty ? nil : union
    }
}
