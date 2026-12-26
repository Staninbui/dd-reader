import Foundation

struct NotionSendTargetSnapshot: Codable, Equatable, Sendable {
    let id: String
    let title: String
    let kind: NotionTargetKind
}

/// Pure value type representing the exact single-note payload to be sent to Notion.
/// F15 will serialize this same value directly; F14 only previews it without constructing write requests.
/// Structurally excludes full-book content, file paths, document fingerprints, surrounding prefix/suffix,
/// page coordinates, other notes, and any credentials.
struct NotionNoteSendPayload: Codable, Equatable, Sendable {
    let localNoteID: UUID
    let target: NotionSendTargetSnapshot?
    let bookTitle: String
    let chapter: String
    let pageDisplay: String
    let normalizedQuote: String
    let rawQuote: String
    let hasDistinctRawQuote: Bool
    let thought: String
    let translation: String?
    let translationSource: String?

    static func strippedBookName(from documentTitle: String) -> String {
        let safeBookTitle = URL(fileURLWithPath: documentTitle).lastPathComponent
        let stripped = (safeBookTitle as NSString).deletingPathExtension
        if !stripped.isEmpty { return stripped }
        if !safeBookTitle.isEmpty { return safeBookTitle }
        return tr("未命名文档")
    }

    var recordTitle: String {
        "\(bookTitle) · \(pageDisplay)"
    }

    var formattedTranslation: String? {
        guard let translation, !translation.isEmpty else { return nil }
        let src = translationSource.map { tr("（\(tr(stored: $0))）") } ?? ""
        return "\(translation)\(src)"
    }

    static func build(from note: ReadingNote, target: NotionTarget?, includeTranslation: Bool) -> NotionNoteSendPayload {
        let targetSnap = target.map {
            NotionSendTargetSnapshot(id: $0.id, title: $0.title, kind: $0.kind)
        }
        // Use basename without extension, preventing any path leakage.
        let bookTitle = strippedBookName(from: note.documentTitle)

        let chapter = note.source.chapterTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        let pageDisplay = formatPageDisplay(for: note.source)
        let normalized = note.source.normalizedQuote
        let raw = note.source.rawQuote
        let distinct = raw != normalized

        let trimmedTranslation = note.translation?.trimmingCharacters(in: .whitespacesAndNewlines)
        let includedTranslation: String? = (includeTranslation && trimmedTranslation?.isEmpty == false)
            ? trimmedTranslation
            : nil
        let includedSource: String? = includedTranslation != nil ? note.translationSource : nil

        return NotionNoteSendPayload(
            localNoteID: note.id,
            target: targetSnap,
            bookTitle: bookTitle,
            chapter: chapter,
            pageDisplay: pageDisplay,
            normalizedQuote: normalized,
            rawQuote: raw,
            hasDistinctRawQuote: distinct,
            thought: note.thought.trimmingCharacters(in: .whitespacesAndNewlines),
            translation: includedTranslation,
            translationSource: includedSource
        )
    }

    /// The page as every export names it, and whether the quote was recognized on a scan.
    static func formatPageDisplay(for source: SelectionSnapshot) -> String {
        let page = pageName(for: source)
        return source.isRecognized ? tr("\(page)（识别自扫描页，可能有错字）") : page
    }

    private static func pageName(for source: SelectionSnapshot) -> String {
        let regions = source.allPageRegions
        let startIdx = regions.first?.pageIndex ?? source.pageIndex
        let endIdx = regions.last?.pageIndex ?? source.pageIndex
        let firstLabel = regions.first?.printedPageLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? source.printedPageLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
        let lastLabel = regions.last?.printedPageLabel?.trimmingCharacters(in: .whitespacesAndNewlines)

        if let firstLabel, !firstLabel.isEmpty {
            if regions.count > 1 && endIdx != startIdx {
                if let lastLabel, !lastLabel.isEmpty, lastLabel != firstLabel {
                    return tr("印刷页 \(firstLabel)–\(lastLabel)")
                }
                return tr("印刷页 \(firstLabel)（跨 PDF 第 \(startIdx + 1)–\(endIdx + 1) 页）")
            }
            return tr("印刷页 \(firstLabel)")
        }

        if regions.count > 1 && endIdx != startIdx {
            return tr("PDF 第 \(startIdx + 1)–\(endIdx + 1) 页")
        }
        return tr("PDF 第 \(startIdx + 1) 页")
    }
}

enum NotionPreviewFormatter {
    static func targetDisplayText(_ target: NotionSendTargetSnapshot?) -> String {
        guard let target else { return tr("未选择") }
        return tr("\(target.title)（\(target.kind.displayName)）")
    }

    /// Form A: Per-book page (append blocks).
    static func renderPerBookPagePreview(_ payload: NotionNoteSendPayload) -> String {
        var lines: [String] = []
        lines.append(tr("【预览 · 每书一页（追加）】"))
        lines.append(tr("目标：\(targetDisplayText(payload.target))"))
        lines.append(tr("书名：\(payload.bookTitle)"))
        if !payload.chapter.isEmpty {
            lines.append(tr("出处：\(payload.chapter) · \(payload.pageDisplay)"))
        } else {
            lines.append(tr("出处：\(payload.pageDisplay)"))
        }
        lines.append("")
        if payload.hasDistinctRawQuote {
            lines.append(tr("整理后引文："))
            lines.append("> \(payload.normalizedQuote)")
            lines.append(tr("原始引文："))
            lines.append("> \(payload.rawQuote)")
        } else {
            lines.append(tr("原文："))
            lines.append("> \(payload.normalizedQuote)")
        }
        if !payload.thought.isEmpty {
            lines.append("")
            lines.append(tr("想法：\(payload.thought)"))
        }
        if let translation = payload.translation {
            let src = payload.translationSource.map { tr("（\(tr(stored: $0))）") } ?? ""
            lines.append("")
            lines.append(tr("译文\(src)：\(translation)"))
        }
        lines.append("")
        lines.append(tr("本地笔记 ID：\(payload.localNoteID.uuidString)"))
        return lines.joined(separator: "\n")
    }

    /// Form B: One database item per note (derived from the exact same NotionNoteSendPayload source as F15).
    static func renderDatabaseItemPreview(_ payload: NotionNoteSendPayload) -> [(field: String, value: String)] {
        var rows: [(String, String)] = [
            (tr("形态说明"), tr("预览（使用默认字段名，不读取也不校验目标字段）")),
            (tr("目标"), targetDisplayText(payload.target)),
            (tr("标题 (Name)"), payload.recordTitle),
            (tr("书名 (Book)"), payload.bookTitle)
        ]
        if !payload.chapter.isEmpty {
            rows.append((tr("章节 (Chapter)"), payload.chapter))
        }
        rows.append((tr("页码 (Page)"), payload.pageDisplay))
        if payload.hasDistinctRawQuote {
            rows.append((tr("整理后引文 (Quote)"), payload.normalizedQuote))
            rows.append((tr("原始引文 (Raw Quote)"), payload.rawQuote))
        } else {
            rows.append((tr("原文 (Quote)"), payload.normalizedQuote))
        }
        if !payload.thought.isEmpty {
            rows.append((tr("想法 (Thought)"), payload.thought))
        }
        if let formattedTr = payload.formattedTranslation {
            rows.append((tr("译文 (Translation)"), formattedTr))
        }
        rows.append((tr("本地笔记 ID (Local ID)"), payload.localNoteID.uuidString))
        return rows
    }

    static func renderDatabaseItemText(_ payload: NotionNoteSendPayload) -> String {
        renderDatabaseItemPreview(payload)
            .map { tr("\($0.field)：\($0.value)") }
            .joined(separator: "\n")
    }
}
