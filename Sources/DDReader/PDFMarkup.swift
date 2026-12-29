import AppKit
import PDFKit
import UniformTypeIdentifiers

// MARK: - Swatches for the mark menus

/// Small menu images: a filled chip for a highlight color, an "A" with a line for underline / strikethrough.
enum MarkSwatch {
    @MainActor
    static func image(for kind: MarkKind, size: CGFloat = 14) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            let ink = Theme.exportMarkColor(kind)
            switch kind.style {
            case .highlight:
                let chip = NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 2), xRadius: 3, yRadius: 3)
                ink.setFill()
                chip.fill()
                NSColor.black.withAlphaComponent(0.18).setStroke()
                chip.lineWidth = 0.5
                chip.stroke()
            case .underline, .strikeout:
                let font = NSFont.systemFont(ofSize: size * 0.8, weight: .semibold)
                let glyph = NSAttributedString(string: "A", attributes: [.font: font, .foregroundColor: NSColor.labelColor])
                let glyphSize = glyph.size()
                let origin = CGPoint(x: rect.midX - glyphSize.width / 2, y: rect.midY - glyphSize.height / 2 + 1)
                glyph.draw(at: origin)
                let y = kind.style == .underline ? rect.minY + 1.5 : rect.midY
                let line = NSBezierPath()
                line.move(to: CGPoint(x: rect.minX + 1, y: y))
                line.line(to: CGPoint(x: rect.maxX - 1, y: y))
                line.lineWidth = 1.6
                ink.setStroke()
                line.stroke()
            }
            return true
        }
        image.accessibilityDescription = kind.title
        return image
    }
}

// MARK: - Exporting an annotated copy

/// One annotation to write into the exported copy.
struct ExportMark: Equatable, Sendable {
    enum Content: Equatable, Sendable {
        /// A highlight, underline or strikethrough over these line boxes.
        case markup(MarkKind)
        /// A sticky note beside the first line of a reading note.
        case note(String)
        /// A sticky note or text box the reader placed on the page; `rects` holds its frame.
        case pageItem(PageItem)
    }

    let pageIndex: Int
    let content: Content
    /// Line boxes for a markup; the anchor line for a note. Page space.
    let rects: [CGRect]
}

enum AnnotatedPDFExportError: LocalizedError, Equatable {
    case nothingToExport
    case wouldOverwriteOriginal
    case cannotOpen(String)
    case passwordLost
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .nothingToExport: tr("这本书还没有标记、笔记、便签或文本框。")
        case .wouldOverwriteOriginal: tr("不能存到原文件上，原 PDF 保持不变。请换一个文件名。")
        case let .cannotOpen(name): tr("没能打开「\(name)」，文件可能已被移动或删除。")
        case .passwordLost: tr("没能给这份副本加上原来的密码，所以没有留下它。原文件没有改动。")
        case let .writeFailed(name): tr("没能写入「\(name)」，请确认文件夹可写、磁盘有空间。")
        }
    }
}

struct AnnotatedPDFExportSummary: Equatable, Sendable {
    let markCount: Int
    let noteCount: Int
    var stickyCount: Int = 0
    var textBoxCount: Int = 0
    /// Notes that belong to an older version of the file and have no position in this one.
    let skippedNoteCount: Int
    let fileURL: URL
    /// The copy opens with the password of the original.
    var needsPassword = false

    /// "已导出 3 处标记、1 条笔记、2 个便签"; sticky notes and text boxes only when there are some.
    var title: String {
        var parts = [tr("\(markCount) 处标记"), tr("\(noteCount) 条笔记")]
        if stickyCount > 0 { parts.append(tr("\(stickyCount) 个便签")) }
        if textBoxCount > 0 { parts.append(tr("\(textBoxCount) 个文本框")) }
        return tr("已导出 \(listed(parts))")
    }
}

enum AnnotatedPDFExport {
    /// Author written into every annotation, so other apps show where the marks came from.
    static let author = "DD Reader"

    /// Builds the annotations: one markup per mark per page (all its lines as quad points),
    /// then one sticky note per reading note. Regions outside the document are dropped.
    static func plan(marks: [(Highlight, [PageRegion])], notes: [ReadingNote], pageItems: [PageItem] = [],
                     pageCount: Int) -> [ExportMark] {
        var result: [ExportMark] = []
        for (highlight, regions) in marks {
            for region in regions where (0..<pageCount).contains(region.pageIndex) {
                let rects = region.lineRects.map(\.cgRect).filter { !$0.isNull && !$0.isEmpty }
                guard !rects.isEmpty else { continue }
                result.append(ExportMark(pageIndex: region.pageIndex, content: .markup(highlight.kind), rects: rects))
            }
        }
        for note in notes {
            guard let region = note.source.allPageRegions.first(where: { (0..<pageCount).contains($0.pageIndex) }),
                  let anchor = region.lineRects.map(\.cgRect).first(where: { !$0.isNull && !$0.isEmpty }) else { continue }
            result.append(ExportMark(pageIndex: region.pageIndex, content: .note(noteText(note)), rects: [anchor]))
        }
        for item in pageItems where (0..<pageCount).contains(item.pageIndex) {
            let frame = item.frame.cgRect
            guard !frame.isNull, !frame.isEmpty,
                  !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            result.append(ExportMark(pageIndex: item.pageIndex, content: .pageItem(item), rects: [frame]))
        }
        return result.sorted { lhs, rhs in
            if lhs.pageIndex != rhs.pageIndex { return lhs.pageIndex < rhs.pageIndex }
            return (lhs.rects.first?.maxY ?? 0) > (rhs.rects.first?.maxY ?? 0)
        }
    }

    /// The sticky note's text: the reader's thought, the translation if saved, and the quote it is about.
    static func noteText(_ note: ReadingNote) -> String {
        var parts: [String] = []
        let thought = note.thought.trimmingCharacters(in: .whitespacesAndNewlines)
        if !thought.isEmpty { parts.append(thought) }
        if let translation = note.translation?.trimmingCharacters(in: .whitespacesAndNewlines), !translation.isEmpty {
            parts.append(tr("译文：\(translation)"))
        }
        let quote = note.source.normalizedQuote.trimmingCharacters(in: .whitespacesAndNewlines)
        if !quote.isEmpty {
            let short = quote.count > 160 ? String(quote.prefix(160)) + "…" : quote
            parts.append(tr("原文：「\(short)」"))
        }
        return parts.joined(separator: "\n\n")
    }

    /// Where the note icon goes: just right of its line, or against the page edge when the line runs to the margin.
    static func noteIconRect(anchor: CGRect, pageBounds: CGRect, size: CGFloat = 20) -> CGRect {
        var x = anchor.maxX + 4
        if x + size > pageBounds.maxX - 2 { x = pageBounds.maxX - size - 2 }
        x = max(pageBounds.minX + 2, x)
        var y = anchor.maxY - size
        y = min(max(pageBounds.minY + 2, y), pageBounds.maxY - size - 2)
        return CGRect(x: x, y: y, width: size, height: size)
    }

    /// "Book（批注）.pdf" next to the original.
    static func suggestedFileName(for url: URL) -> String {
        tr("\(url.deletingPathExtension().lastPathComponent)（批注）.pdf")
    }

    /// Opens a fresh copy of `source`, adds the annotations and writes it to `destination`.
    /// The original file is never written.
    @MainActor
    @discardableResult
    static func write(source: URL, marks: [ExportMark], formValues: FormValues = [:], to destination: URL,
                      skippedNoteCount: Int = 0, protection: PDFProtection? = nil) throws -> AnnotatedPDFExportSummary {
        guard !marks.isEmpty else { throw AnnotatedPDFExportError.nothingToExport }
        let src = source.standardizedFileURL.resolvingSymlinksInPath()
        let dst = destination.standardizedFileURL.resolvingSymlinksInPath()
        guard src.path != dst.path else { throw AnnotatedPDFExportError.wouldOverwriteOriginal }
        guard let document = PDFProtection.document(at: source, protection) else {
            throw AnnotatedPDFExportError.cannotOpen(source.lastPathComponent)
        }
        // What was typed into the form's fields belongs in the copy too.
        let formDelegate = FormDocumentDelegate.attach(to: document)
        defer { withExtendedLifetime(formDelegate) {} }
        if formDelegate != nil {
            FormFilling.apply(formValues, to: document)
            FormFilling.keepValues(in: document)
        }

        let now = Date()
        var markCount = 0, noteCount = 0, stickyCount = 0, textBoxCount = 0
        for mark in marks {
            guard let page = document.page(at: mark.pageIndex) else { continue }
            switch mark.content {
            case let .markup(kind):
                guard !mark.rects.isEmpty else { continue }
                page.addAnnotation(markupAnnotation(kind: kind, rects: mark.rects, date: now))
                markCount += 1
            case let .note(text):
                guard let anchor = mark.rects.first else { continue }
                let bounds = noteIconRect(anchor: anchor, pageBounds: page.bounds(for: .cropBox))
                page.addAnnotation(noteAnnotation(text: text, bounds: bounds, date: now))
                noteCount += 1
            case let .pageItem(item):
                var placed = item
                if let frame = mark.rects.first {
                    placed.frame = CodableRect(PageItemLayout.clamp(frame, to: page.bounds(for: .cropBox)))
                }
                page.addAnnotation(PageItemRenderer.annotation(for: placed, export: now))
                switch item.kind {
                case .sticky: stickyCount += 1
                case .textBox: textBoxCount += 1
                }
            }
        }

        do {
            let buttons = formDelegate == nil ? [] : FormFilling.buttons(of: document)
            try PDFFileWriter.write(document, to: dst, protection: protection,
                                    finish: { try FormButtonRepair.repair($0, buttons: buttons) })
        } catch PDFFileWriter.Failure.passwordLost {
            throw AnnotatedPDFExportError.passwordLost
        } catch {
            throw AnnotatedPDFExportError.writeFailed(dst.lastPathComponent)
        }
        return AnnotatedPDFExportSummary(markCount: markCount, noteCount: noteCount,
                                         stickyCount: stickyCount, textBoxCount: textBoxCount,
                                         skippedNoteCount: skippedNoteCount, fileURL: dst,
                                         needsPassword: protection != nil)
    }

    @MainActor
    static func markupAnnotation(kind: MarkKind, rects: [CGRect], date: Date) -> PDFAnnotation {
        let bounds = rects.dropFirst().reduce(rects[0]) { $0.union($1) }
        let annotation = PDFAnnotation(bounds: bounds, forType: HighlightRenderer.subtype(for: kind.style),
                                       withProperties: nil)
        annotation.quadrilateralPoints = rects.flatMap {
            HighlightRenderer.quadPoints(for: $0, relativeTo: bounds.origin)
        }
        annotation.color = Theme.exportMarkColor(kind)
        annotation.userName = author
        annotation.modificationDate = date
        annotation.shouldPrint = true
        return annotation
    }

    @MainActor
    static func noteAnnotation(text: String, bounds: CGRect, date: Date) -> PDFAnnotation {
        let annotation = PDFAnnotation(bounds: bounds, forType: .text, withProperties: nil)
        annotation.contents = text
        annotation.iconType = .comment
        annotation.color = Theme.exportMarkColor(.defaultKind)
        annotation.userName = author
        annotation.modificationDate = date
        annotation.shouldPrint = true
        return annotation
    }
}

extension Reader {
    /// The annotations for the open book, and how many notes had to be left out.
    /// Notes carried over from an older version of the file stay in the sidebar but have no
    /// trustworthy position here, so they are counted instead of placed.
    func annotatedExportPlan() -> (marks: [ExportMark], skippedNotes: Int) {
        guard let notes, let fp = currentFingerprint, let doc = view.document else { return ([], 0) }
        let marks = notes.highlights(for: fp).map { ($0, notes.effectiveRegions(for: $0, inDocument: fp)) }
        let direct = notes.directNotes(for: fp)
        let skipped = notes.notes(for: fp).count - direct.count
        return (AnnotatedPDFExport.plan(marks: marks, notes: direct, pageItems: notes.pageItems(for: fp),
                                        pageCount: doc.pageCount), skipped)
    }

    @discardableResult
    func exportAnnotatedCopy(to destination: URL) throws -> AnnotatedPDFExportSummary {
        guard let url = currentURL else { throw AnnotatedPDFExportError.nothingToExport }
        // Text still in an open sticky note editor belongs in the copy.
        finishPageItemEditing()
        finishFormEditing()
        let plan = annotatedExportPlan()
        return try AnnotatedPDFExport.write(source: url, marks: plan.marks, formValues: filledFormValues, to: destination,
                                            skippedNoteCount: plan.skippedNotes, protection: protection)
    }
}

/// File › 导出带批注的 PDF…: asks where to save, writes the copy, offers to show it.
@MainActor
final class AnnotatedPDFExportController: NSObject {
    private let window: NSWindow
    private let activeReader: @MainActor () -> Reader
    private var reader: Reader { activeReader() }

    convenience init(window: NSWindow, reader: Reader) {
        self.init(window: window, reader: { reader })
    }

    init(window: NSWindow, reader: @escaping @MainActor () -> Reader) {
        self.window = window
        self.activeReader = reader
    }

    /// `then` runs after the copy was written.
    func export(then: (@MainActor @Sendable () -> Void)? = nil) {
        let targetReader = reader
        guard let url = targetReader.currentURL, targetReader.view.document != nil else { return }
        targetReader.finishPageItemEditing()
        guard !targetReader.annotatedExportPlan().marks.isEmpty else {
            let alert = NSAlert()
            alert.messageText = tr("这本书还没有标记或笔记")
            alert.informativeText = tr("先高亮、划线、记一笔或加个便签，再导出带批注的 PDF。")
            alert.beginSheetModal(for: window)
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.canCreateDirectories = true
        panel.directoryURL = url.deletingLastPathComponent()
        panel.nameFieldStringValue = AnnotatedPDFExport.suggestedFileName(for: url)
        panel.prompt = tr("导出")
        panel.message = targetReader.protection == nil
            ? tr("另存一份带高亮、划线、笔记、便签和文本框的 PDF，预览、Acrobat 等都能看到。原文件不会改动。")
            : tr("另存一份带高亮、划线、笔记、便签和文本框的 PDF。打开它要输入和原文件一样的密码，原文件不会改动。")
        panel.beginSheetModal(for: window) { [weak self, weak targetReader] response in
            guard let self, let targetReader, response == .OK, let destination = panel.url else { return }
            // The save panel's sheet must be gone before the next sheet can show.
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.write(to: destination, reader: targetReader, then: then) }
            }
        }
    }

    private func write(to destination: URL, reader: Reader, then: (@MainActor @Sendable () -> Void)?) {
        do {
            let summary = try reader.exportAnnotatedCopy(to: destination)
            then?()
            let alert = NSAlert()
            alert.messageText = summary.title
            var info = tr("存成了「\(summary.fileURL.lastPathComponent)」，原文件没有改动。")
            if summary.skippedNoteCount > 0 {
                info += tr("\n\n另有 \(summary.skippedNoteCount) 条笔记来自这本书的旧版本，在新版里找不到准确位置，没有放进去。")
            }
            if summary.needsPassword { info += tr("\n\n打开它要输入和原文件一样的密码。") }
            alert.informativeText = info
            alert.addButton(withTitle: tr("好"))
            alert.addButton(withTitle: tr("在访达中显示"))
            alert.beginSheetModal(for: window) { response in
                guard response == .alertSecondButtonReturn else { return }
                NSWorkspace.shared.activateFileViewerSelecting([summary.fileURL])
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = tr("没能导出带批注的 PDF")
            alert.informativeText = error.localizedDescription
            alert.beginSheetModal(for: window)
        }
    }
}
