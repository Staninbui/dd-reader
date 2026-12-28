import PDFKit

struct PageColumnLayout: Equatable, Sendable {
    let isTwoColumn: Bool
    let splitX: CGFloat
    let pageWidth: CGFloat

    static func single(pageWidth: CGFloat = 612) -> PageColumnLayout {
        PageColumnLayout(isTwoColumn: false, splitX: pageWidth / 2, pageWidth: pageWidth)
    }
}

struct LaterNoteSection: Equatable, Sendable {
    let title: String
    let entries: [NotebookEntry]
}

enum NoteOrdering {
    /// Pure function that detects whether a page actually uses a two-column layout
    /// using line geometry from F03's ColumnSelection, avoiding false positives on
    /// single-column pages that happen to have short lines near the left margin.
    static func detectPageColumns(lineBoxes: [CGRect], pageBox: CGRect) -> PageColumnLayout {
        guard pageBox.width > 100, lineBoxes.count >= 2 else {
            return .single(pageWidth: max(1, pageBox.width))
        }
        let midX = pageBox.midX
        let narrowBoxes = lineBoxes.filter { box in
            !box.isNull && !box.isEmpty && box.width < pageBox.width * 0.56
        }
        let leftBoxes = narrowBoxes.filter { $0.maxX <= midX + 14 }
        let rightBoxes = narrowBoxes.filter { $0.minX >= midX - 14 }
        guard !leftBoxes.isEmpty && !rightBoxes.isEmpty else {
            return .single(pageWidth: pageBox.width)
        }
        let leftMaxX = leftBoxes.map(\.maxX).max() ?? midX
        let rightMinX = rightBoxes.map(\.minX).min() ?? midX
        let gutter = rightMinX - leftMaxX
        // Require a real horizontal gutter AND vertical overlap between left and right blocks
        // (or at least 2 lines in each column) so a single-column page with one right-aligned
        // equation number or page header isn't misclassified as dual-column.
        let leftTop = leftBoxes.map(\.maxY).max() ?? 0
        let leftBottom = leftBoxes.map(\.minY).min() ?? 0
        let rightTop = rightBoxes.map(\.maxY).max() ?? 0
        let rightBottom = rightBoxes.map(\.minY).min() ?? 0
        let verticalOverlap = min(leftTop, rightTop) - max(leftBottom, rightBottom)
        let isTwoCol = gutter >= 8 && (verticalOverlap > 0 || (leftBoxes.count >= 2 && rightBoxes.count >= 2))
        if isTwoCol {
            return PageColumnLayout(isTwoColumn: true, splitX: (leftMaxX + rightMinX) / 2, pageWidth: pageBox.width)
        }
        return .single(pageWidth: pageBox.width)
    }

    @MainActor
    static func detectPageColumns(on page: PDFPage, displayBox: PDFDisplayBox = .cropBox) -> PageColumnLayout {
        let lines = ColumnSelection.readLines(page).filter { !$0.isCaption }
        return detectPageColumns(lineBoxes: lines.map(\.box), pageBox: page.bounds(for: displayBox))
    }

    static func columnLabel(for rect: CGRect, layout: PageColumnLayout) -> String? {
        guard layout.isTwoColumn, rect.width < layout.pageWidth * 0.58 else { return nil }
        return rect.midX < layout.splitX ? tr("左栏") : tr("右栏")
    }

    static func sortNotes(_ notes: [ReadingNote], pageLayouts: [Int: PageColumnLayout]) -> [ReadingNote] {
        sortEntries(notes.map(NotebookEntry.note), pageLayouts: pageLayouts).compactMap(\.readingNote)
    }

    /// Notes, sticky notes and text boxes in the order they are met while reading.
    static func sortEntries(_ entries: [NotebookEntry], pageLayouts: [Int: PageColumnLayout]) -> [NotebookEntry] {
        entries.sorted { a, b in
            if a.pageIndex != b.pageIndex {
                return a.pageIndex < b.pageIndex
            }
            let layout = pageLayouts[a.pageIndex] ?? .single()
            let rectA = a.firstLine
            let rectB = b.firstLine

            if layout.isTwoColumn {
                let colA = readingColumn(for: rectA, layout: layout)
                let colB = readingColumn(for: rectB, layout: layout)
                if colA != colB {
                    return colA < colB
                }
            }
            // Top-to-bottom in PDF page coordinates (higher maxY comes first).
            if abs(rectA.maxY - rectB.maxY) > 2.0 {
                return rectA.maxY > rectB.maxY
            }
            if abs(rectA.minX - rectB.minX) > 2.0 {
                return rectA.minX < rectB.minX
            }
            if a.createdAt != b.createdAt {
                return a.createdAt < b.createdAt
            }
            return a.id.uuidString < b.id.uuidString
        }
    }

    private static func readingColumn(for rect: CGRect, layout: PageColumnLayout) -> Int {
        if rect.width >= layout.pageWidth * 0.58 {
            return 0
        }
        return rect.midX < layout.splitX ? 0 : 1
    }

    static func matchesQuery(_ note: ReadingNote, query: String) -> Bool {
        let pageNumberText = tr("第 \(note.source.pageIndex + 1) 页")
        let fields: [String?] = [
            note.thought,
            note.laterAnswer,
            note.source.rawQuote,
            note.source.normalizedQuote,
            note.translation,
            note.source.chapterTitle,
            note.source.printedPageLabel,
            pageNumberText,
            String(note.source.pageIndex + 1)
        ]
        return matches(fields, query: query)
    }

    static func groupLaterNotes(
        _ notes: [ReadingNote],
        hasOutline: Bool,
        chapterKey: (ReadingNote) -> (key: String, title: String)? = { _ in nil }
    ) -> [LaterNoteSection] {
        guard !notes.isEmpty else { return [] }
        if hasOutline {
            var sections: [LaterNoteSection] = []
            var currentKey: String?
            var currentTitle = ""
            var currentEntries: [NotebookEntry] = []

            for note in notes {
                let resolved: (key: String, title: String)
                if let custom = chapterKey(note) {
                    let cleanTitle = custom.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    resolved = (custom.key, cleanTitle.isEmpty ? tr("未分章") : cleanTitle)
                } else if let stored = note.source.chapterTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !stored.isEmpty {
                    resolved = (stored, stored)
                } else {
                    resolved = ("__unsectioned__", tr("未分章"))
                }
                if let currentKey, currentKey == resolved.key {
                    currentEntries.append(.note(note))
                } else {
                    if !currentEntries.isEmpty {
                        sections.append(LaterNoteSection(title: currentTitle, entries: currentEntries))
                    }
                    currentKey = resolved.key
                    currentTitle = resolved.title
                    currentEntries = [.note(note)]
                }
            }
            if !currentEntries.isEmpty {
                sections.append(LaterNoteSection(title: currentTitle, entries: currentEntries))
            }
            return sections
        }

        let grouped = Dictionary(grouping: notes, by: \.source.pageIndex)
        return grouped.keys.sorted().map { pageIndex in
            let pageNotes = grouped[pageIndex] ?? []
            let printed = pageNotes.lazy
                .compactMap { $0.source.printedPageLabel?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty }
            let title = printed.map { tr("第 \(pageIndex + 1) 页 · 印刷页 \($0)") } ?? tr("第 \(pageIndex + 1) 页")
            return LaterNoteSection(title: title, entries: pageNotes.map(NotebookEntry.note))
        }
    }

    static func matches(_ fields: [String?], query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return true }
        return fields.contains { value in
            guard let value, !value.isEmpty else { return false }
            return value.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }
}
