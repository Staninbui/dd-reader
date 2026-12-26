import AppKit
import CoreText
import PDFKit

// MARK: - Model

/// What sits on the page: a small note icon, or a box of text drawn on the page itself.
enum PageItemKind: String, Codable, CaseIterable, Sendable {
    case sticky
    case textBox

    var title: String {
        switch self {
        case .sticky: tr("便签")
        case .textBox: tr("文本框")
        }
    }
}

/// A sticky note or text box placed at a spot on a page, in page coordinates.
/// Unlike marks it is not tied to text, so it belongs to this exact file only.
struct PageItem: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let documentFingerprint: String
    var pageIndex: Int
    let kind: PageItemKind
    var frame: CodableRect
    var text: String
    var colorName: String
    let createdAt: Date
    var updatedAt: Date

    init(id: UUID = UUID(), documentFingerprint: String, pageIndex: Int, kind: PageItemKind,
         frame: CGRect, text: String = "", colorName: String = MarkColor.yellow.rawValue,
         createdAt: Date = Date(), updatedAt: Date? = nil) {
        self.id = id
        self.documentFingerprint = documentFingerprint
        self.pageIndex = pageIndex
        self.kind = kind
        self.frame = CodableRect(frame)
        self.text = text
        self.colorName = colorName
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
    }

    var color: MarkColor { MarkColor(name: colorName) }
}

// MARK: - Layout

enum PageItemLayout {
    static let stickySize: CGFloat = 22
    static let textBoxWidth: CGFloat = 200
    static let fontSize: CGFloat = 12
    /// Space between a text box's edge and its text.
    static let textInset: CGFloat = 5
    /// Items keep this far inside the page edge.
    static let margin: CGFloat = 2

    /// Helvetica for Latin text; PingFang when the text has Chinese or Japanese, so other viewers
    /// that only read the font name still have one that covers the characters.
    static func fontName(for text: String) -> String {
        let wide = text.unicodeScalars.contains { $0.value >= 0x2E80 }
        return wide ? "PingFangSC-Regular" : "Helvetica"
    }

    static func font(for text: String) -> NSFont {
        NSFont(name: fontName(for: text), size: fontSize) ?? NSFont.systemFont(ofSize: fontSize)
    }

    /// Moves `rect` back inside the page, shrinking it only if it is larger than the page.
    static func clamp(_ rect: CGRect, to page: CGRect) -> CGRect {
        let area = page.insetBy(dx: margin, dy: margin)
        guard area.width > 0, area.height > 0 else { return rect }
        var r = rect
        r.size.width = min(r.width, area.width)
        r.size.height = min(r.height, area.height)
        r.origin.x = min(max(r.minX, area.minX), area.maxX - r.width)
        r.origin.y = min(max(r.minY, area.minY), area.maxY - r.height)
        return r
    }

    static func stickyFrame(centeredAt point: CGPoint, page: CGRect) -> CGRect {
        let half = stickySize / 2
        return clamp(CGRect(x: point.x - half, y: point.y - half, width: stickySize, height: stickySize), to: page)
    }

    /// Height that shows all of `text` at `width`; one line when empty.
    static func textBoxHeight(for text: String, width: CGFloat) -> CGFloat {
        let sample = text.isEmpty ? "Ag" : text
        let inner = max(10, width - 2 * textInset)
        let bounds = (sample as NSString).boundingRect(
            with: CGSize(width: inner, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font(for: sample)])
        // A trailing line break still takes a line on the page.
        let extra = sample.hasSuffix("\n") ? ceil(font(for: sample).boundingRectForFont.height) : 0
        return ceil(bounds.height) + extra + 2 * textInset + 2
    }

    /// A text box whose top-left corner stays at `topLeft` and whose height fits the text.
    static func textBoxFrame(topLeft: CGPoint, width: CGFloat = textBoxWidth, text: String, page: CGRect) -> CGRect {
        let height = textBoxHeight(for: text, width: width)
        return clamp(CGRect(x: topLeft.x, y: topLeft.y - height, width: width, height: height), to: page)
    }

    /// The item's frame after its text changed: a text box grows or shrinks downward.
    static func refit(_ item: PageItem, page: CGRect) -> CGRect {
        let frame = item.frame.cgRect
        guard item.kind == .textBox else { return clamp(frame, to: page) }
        return textBoxFrame(topLeft: CGPoint(x: frame.minX, y: frame.maxY), width: frame.width,
                            text: item.text, page: page)
    }
}

// MARK: - Drawing

/// A FreeText annotation that draws its own paper, border and text. PDFKit garbles embedded
/// fonts such as PingFang when it writes an annotation's appearance into a saved file (in 预览
/// "Hello box" came out as "J gmq"dqz", Chinese as other characters), whether the FreeText is
/// drawn by PDFKit or by a draw override with real text. So the text is drawn as glyph outlines:
/// the saved appearance holds no font at all and looks the same in every viewer. The words
/// themselves stay in the annotation's contents, where viewers read and search them.
final class TextBoxAnnotation: PDFAnnotation {
    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        let rect = bounds
        context.saveGState()
        context.setFillColor((color.alphaComponent > 0 ? color : NSColor.white).cgColor)
        context.fill(rect)
        context.setStrokeColor((fontColor ?? .black).withAlphaComponent(0.55).cgColor)
        context.setLineWidth(0.75)
        context.stroke(rect.insetBy(dx: 0.375, dy: 0.375))
        PageItemLayout.drawOutlinedText(contents ?? "", in: rect.insetBy(dx: PageItemLayout.textInset,
                                                                         dy: PageItemLayout.textInset),
                                        color: fontColor ?? .black, context: context)
        context.restoreGState()
    }
}

extension PageItemLayout {
    /// Lays `text` out from the top of `rect` like the box's height measurement does, and fills
    /// each glyph's outline. Lines that do not fit continue below the box rather than vanish.
    static func drawOutlinedText(_ text: String, in rect: CGRect, color: NSColor, context: CGContext) {
        guard !text.isEmpty, rect.width > 0 else { return }
        let font = font(for: text)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byWordWrapping
        let string = NSAttributedString(string: text, attributes: [.font: font, .paragraphStyle: style])
        let framesetter = CTFramesetterCreateWithAttributedString(string)
        let overflow: CGFloat = 400
        let area = CGRect(x: rect.minX, y: rect.minY - overflow, width: rect.width, height: rect.height + overflow)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0),
                                             CGPath(rect: area, transform: nil), nil)
        guard let lines = CTFrameGetLines(frame) as? [CTLine], !lines.isEmpty else { return }
        var origins = [CGPoint](repeating: .zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins)
        let outlines = CGMutablePath()
        for (line, origin) in zip(lines, origins) {
            GlyphOutlines.add(line, at: CGPoint(x: area.minX + origin.x, y: area.minY + origin.y), to: outlines)
        }
        context.saveGState()
        context.setFillColor(color.cgColor)
        context.addPath(outlines)
        context.fillPath()
        context.restoreGState()
    }
}

enum PageItemRenderer {
    static let annotationTag = "DDReader.PageItem"
    private static let idKey = PDFAnnotationKey(rawValue: "DDReaderPageItemID")

    static func isPageItemAnnotation(_ annotation: PDFAnnotation) -> Bool {
        annotation.userName == annotationTag
    }

    static func itemID(for annotation: PDFAnnotation) -> String? {
        annotation.value(forAnnotationKey: idKey) as? String
    }

    /// The PDF annotation for an item: a Text (note icon) annotation for a sticky note,
    /// a FreeText annotation for a text box. Screen copies are tagged and never printed.
    @MainActor
    static func annotation(for item: PageItem, export date: Date? = nil) -> PDFAnnotation {
        let bounds = item.frame.cgRect
        let annotation: PDFAnnotation
        switch item.kind {
        case .sticky:
            annotation = PDFAnnotation(bounds: bounds, forType: .text, withProperties: nil)
            annotation.iconType = .note
            annotation.color = Theme.stickyInk(item.color, dimmed: date == nil && PageLight.marksAreDimmed)
        case .textBox:
            annotation = TextBoxAnnotation(bounds: bounds, forType: .freeText, withProperties: nil)
            // Viewers that rebuild the box from its font setting get a standard font; the drawn
            // appearance below carries the real glyphs.
            annotation.font = NSFont(name: "Helvetica", size: PageItemLayout.fontSize)
                ?? NSFont.systemFont(ofSize: PageItemLayout.fontSize)
            annotation.fontColor = Theme.stickyText
            annotation.color = Theme.stickyPaper(item.color)
            annotation.alignment = .left
            let border = PDFBorder()
            border.lineWidth = 0.75
            annotation.border = border
        }
        annotation.contents = item.text
        if let date {
            annotation.userName = AnnotatedPDFExport.author
            annotation.modificationDate = date
            annotation.shouldPrint = true
        } else {
            annotation.userName = annotationTag
            annotation.setValue(item.id.uuidString, forAnnotationKey: idKey)
            annotation.isReadOnly = true
            annotation.shouldPrint = false
        }
        return annotation
    }

    @MainActor
    static func apply(_ item: PageItem, to document: PDFDocument) {
        guard let page = document.page(at: item.pageIndex) else { return }
        page.addAnnotation(annotation(for: item))
    }

    static func annotations(for id: UUID, in document: PDFDocument) -> [(PDFPage, PDFAnnotation)] {
        let tag = id.uuidString
        var found: [(PDFPage, PDFAnnotation)] = []
        for pageIndex in 0..<document.pageCount {
            guard let page = document.page(at: pageIndex) else { continue }
            for annot in page.annotations where isPageItemAnnotation(annot) && itemID(for: annot) == tag {
                found.append((page, annot))
            }
        }
        return found
    }

    static func remove(id: UUID, from document: PDFDocument) {
        for (page, annot) in annotations(for: id, in: document) {
            page.removeAnnotation(annot)
        }
    }

    static func clearAll(from document: PDFDocument) {
        for pageIndex in 0..<document.pageCount {
            guard let page = document.page(at: pageIndex) else { continue }
            for annot in page.annotations where isPageItemAnnotation(annot) {
                page.removeAnnotation(annot)
            }
        }
    }
}

// MARK: - Reader

extension Reader {
    /// Sticky notes and text boxes of the open file, plus one being written for the first time.
    var visiblePageItems: [PageItem] {
        guard let notes, let fp = currentFingerprint else { return [] }
        var items = notes.pageItems(for: fp)
        if let pendingPageItem, pendingPageItem.documentFingerprint == fp { items.append(pendingPageItem) }
        return items
    }

    func pageItem(id: UUID) -> PageItem? {
        visiblePageItems.first { $0.id == id }
    }

    /// Goes to an item and points at it. False when its file is not the open one.
    @discardableResult
    func jumpToPageItem(id: UUID) -> Bool {
        guard let item = pageItem(id: id), let page = view.document?.page(at: item.pageIndex) else { return false }
        let rect = item.frame.cgRect
        navigation.visitRegion(page: page, rect: rect,
                               emphasisRegions: [NoteEmphasisRegion(pageIndex: item.pageIndex, lineRects: [rect])])
        return true
    }

    /// The topmost item under a point on a page.
    func pageItemHit(pageIndex: Int, pagePoint: CGPoint, tolerance: CGFloat = 2) -> PageItem? {
        visiblePageItems.reversed().first {
            $0.pageIndex == pageIndex && $0.frame.cgRect.insetBy(dx: -tolerance, dy: -tolerance).contains(pagePoint)
        }
    }

    func pageBounds(_ pageIndex: Int) -> CGRect? {
        view.document?.page(at: pageIndex)?.bounds(for: view.displayBox)
    }

    func drawPageItems() {
        guard let doc = view.document else { return }
        PageItemRenderer.clearAll(from: doc)
        for item in visiblePageItems { PageItemRenderer.apply(item, to: doc) }
    }

    func redrawPageItem(id: UUID) {
        guard let doc = view.document else { return }
        var touched = PageItemRenderer.annotations(for: id, in: doc).map { $0.0 }
        PageItemRenderer.remove(id: id, from: doc)
        if let item = pageItem(id: id), let page = doc.page(at: item.pageIndex) {
            PageItemRenderer.apply(item, to: doc)
            touched.append(page)
        }
        for page in touched { view.annotationsChanged(on: page) }
    }

    /// Starts a new item at a point (a sticky note's center, a text box's top-left corner) and opens
    /// its editor. It is saved only once it has text, so an empty one simply goes away.
    @discardableResult
    func beginNewPageItem(_ kind: PageItemKind, pageIndex: Int, at point: CGPoint) -> PageItem? {
        guard notes != nil, let fp = currentFingerprint, let page = pageBounds(pageIndex) else { return nil }
        finishPageItemEditing()
        let frame = switch kind {
        case .sticky: PageItemLayout.stickyFrame(centeredAt: point, page: page)
        case .textBox: PageItemLayout.textBoxFrame(topLeft: point, text: "", page: page)
        }
        let item = PageItem(documentFingerprint: fp, pageIndex: pageIndex, kind: kind, frame: frame)
        pendingPageItem = item
        redrawPageItem(id: item.id)
        editPageItem(id: item.id)
        return item
    }

    /// Where 查询 › 加便签 / 加文本框 puts a new item: beside the selection's first line,
    /// or in the middle of the part of the current page that is on screen.
    func defaultPageItemPlacement(_ kind: PageItemKind) -> (pageIndex: Int, point: CGPoint)? {
        guard let doc = view.document else { return nil }
        if let snap = currentSelectionSnapshot(),
           let region = snap.allPageRegions.first(where: { (0..<doc.pageCount).contains($0.pageIndex) }),
           let anchor = region.lineRects.map(\.cgRect).first(where: { !$0.isNull && !$0.isEmpty }),
           let bounds = pageBounds(region.pageIndex) {
            switch kind {
            case .sticky:
                // In the margin right of the text block, level with the line, so it covers no words.
                let column = Self.textExtent(of: doc.page(at: region.pageIndex)) ?? anchor
                let half = PageItemLayout.stickySize / 2
                let x = min(max(anchor.maxX, column.maxX) + 6 + half, bounds.maxX - PageItemLayout.margin - half)
                return (region.pageIndex, CGPoint(x: x, y: anchor.midY))
            case .textBox:
                return (region.pageIndex, CGPoint(x: anchor.minX, y: anchor.minY - 6))
            }
        }
        guard let page = view.currentPage else { return nil }
        let index = doc.index(for: page)
        guard index != NSNotFound, let bounds = pageBounds(index) else { return nil }
        var visible = view.convert(view.bounds, to: page).intersection(bounds)
        if visible.isNull || visible.isEmpty { visible = bounds }
        let center = CGPoint(x: visible.midX, y: visible.midY)
        switch kind {
        case .sticky: return (index, center)
        case .textBox:
            return (index, CGPoint(x: center.x - PageItemLayout.textBoxWidth / 2, y: center.y + 20))
        }
    }

    /// The box around all text on a page, if it has a text layer.
    static func textExtent(of page: PDFPage?) -> CGRect? {
        guard let page, let text = page.string, !text.isEmpty,
              let all = page.selection(for: NSRange(location: 0, length: (text as NSString).length)) else { return nil }
        let rect = all.bounds(for: page)
        return rect.isNull || rect.isEmpty ? nil : rect
    }

    @discardableResult
    func addPageItemAtDefaultPlace(_ kind: PageItemKind) -> PageItem? {
        guard let place = defaultPageItemPlacement(kind) else { return nil }
        return beginNewPageItem(kind, pageIndex: place.pageIndex, at: place.point)
    }

    /// Opens the editor next to an item. Clicking the item it already edits does nothing.
    func editPageItem(id: UUID) {
        guard let item = pageItem(id: id) else { return }
        if let editor = pageItemEditor, editor.itemID == id { return }
        finishPageItemEditing()
        let editor = PageItemEditor(item: item, reader: self)
        pageItemEditor = editor
        if let page = view.document?.page(at: item.pageIndex), let window = view.window, window.isVisible {
            editor.show(relativeTo: view.convert(item.frame.cgRect, from: page), of: view)
        }
    }

    /// Saves what the open editor holds and closes it.
    func finishPageItemEditing() {
        pageItemEditor?.finish()
    }

    /// Called once by the editor when it closes.
    func pageItemEditorDidFinish(_ editor: PageItemEditor) {
        guard pageItemEditor === editor else { return }
        pageItemEditor = nil
        commitPageItemText(id: editor.itemID, text: editor.text, undoManager: view.window?.undoManager)
    }

    /// New item with text: saved. New item left empty: dropped. Existing item emptied: deleted.
    func commitPageItemText(id: UUID, text: String, undoManager: UndoManager?) {
        guard let notes else { return }
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if var item = pendingPageItem, item.id == id {
            pendingPageItem = nil
            guard !cleaned.isEmpty, let page = pageBounds(item.pageIndex) else {
                redrawPageItem(id: id)
                return
            }
            item.text = cleaned
            item.frame = CodableRect(PageItemLayout.refit(item, page: page))
            setPageItem(id: id, to: item, at: nil, actionName: tr("添加\(item.kind.title)"), undoManager: undoManager)
            return
        }
        guard let old = notes.pageItem(id: id)?.item else { return }
        if cleaned.isEmpty {
            deletePageItem(id: id, undoManager: undoManager)
            return
        }
        guard cleaned != old.text, let page = pageBounds(old.pageIndex) else { return }
        var item = old
        item.text = cleaned
        item.updatedAt = Date()
        item.frame = CodableRect(PageItemLayout.refit(item, page: page))
        setPageItem(id: id, to: item, at: nil, actionName: tr("编辑\(old.kind.title)"), undoManager: undoManager)
    }

    /// Shows an item at `frame` while it is being dragged, without saving.
    func previewPageItemFrame(id: UUID, frame: CGRect) {
        guard let doc = view.document else { return }
        for (page, annot) in PageItemRenderer.annotations(for: id, in: doc) {
            annot.bounds = frame
            view.annotationsChanged(on: page)
        }
    }

    @discardableResult
    func movePageItem(id: UUID, to frame: CGRect, undoManager: UndoManager?) -> Bool {
        guard var item = pageItem(id: id), let page = pageBounds(item.pageIndex) else { return false }
        let target = PageItemLayout.clamp(frame, to: page)
        guard target != item.frame.cgRect else {
            redrawPageItem(id: id)
            return false
        }
        item.frame = CodableRect(target)
        if pendingPageItem?.id == id {
            pendingPageItem = item
            redrawPageItem(id: id)
            return true
        }
        setPageItem(id: id, to: item, at: nil, actionName: tr("移动\(item.kind.title)"), undoManager: undoManager)
        return true
    }

    @discardableResult
    func recolorPageItem(id: UUID, to color: MarkColor, undoManager: UndoManager?) -> Bool {
        guard var item = pageItem(id: id), item.color != color else { return false }
        item.colorName = color.rawValue
        if pendingPageItem?.id == id {
            pendingPageItem = item
            redrawPageItem(id: id)
            return true
        }
        item.updatedAt = Date()
        setPageItem(id: id, to: item, at: nil, actionName: tr("更改\(item.kind.title)颜色"), undoManager: undoManager)
        return true
    }

    func deletePageItem(id: UUID, undoManager: UndoManager?) {
        if let editor = pageItemEditor, editor.itemID == id {
            pageItemEditor = nil
            editor.close()
        }
        if pendingPageItem?.id == id {
            pendingPageItem = nil
            redrawPageItem(id: id)
            return
        }
        guard let item = notes?.pageItem(id: id)?.item else { return }
        setPageItem(id: id, to: nil, at: nil, actionName: tr("删除\(item.kind.title)"), undoManager: undoManager)
        if undoManager?.isUndoing != true && undoManager?.isRedoing != true {
            view.showUndoNotice(tr("已删除\(item.kind.title)")) { [weak undoManager] in undoManager?.undo() }
        }
    }

    /// Replaces the stored item (nil removes it) and registers the way back.
    private func setPageItem(id: UUID, to value: PageItem?, at index: Int?, actionName: String,
                             undoManager: UndoManager?) {
        guard let notes else { return }
        let before = notes.pageItem(id: id)
        if let value, value.documentFingerprint != currentFingerprint {
            // Read from the sidebar without its file: what is known about that file stays as it is.
            notes.upsertPageItem(value, at: index)
        } else if let value {
            notes.upsertPageItem(value, at: index, displayName: currentDisplayName,
                                 pageCount: view.document?.pageCount ?? 0,
                                 lastPath: currentURL?.standardizedFileURL.path ?? "")
        } else {
            if let editor = pageItemEditor, editor.itemID == id {
                pageItemEditor = nil
                editor.close()
            }
            notes.removePageItem(id: id)
        }
        redrawPageItem(id: id)
        let previous = before?.item, previousIndex = before?.index
        undoManager?.registerUndo(withTarget: self) { target in
            target.setPageItem(id: id, to: previous, at: previousIndex, actionName: actionName,
                               undoManager: undoManager)
        }
        if undoManager?.isUndoing != true && undoManager?.isRedoing != true {
            undoManager?.setActionName(actionName)
        }
    }
}

// MARK: - Editor

/// A small popover beside the item with a plain text field. ⌘↩, Esc or a click elsewhere saves.
@MainActor
final class PageItemEditor: NSObject, NSPopoverDelegate, NSTextViewDelegate {
    let itemID: UUID
    let kind: PageItemKind
    let textView = NoteTextView()
    private let popover = NSPopover()
    private weak var reader: Reader?
    private var finished = false
    /// Typing is taken back in here alone. The window's own list would keep the steps after the text
    /// view is gone, and undoing one of them then crashes. What was written is one step there.
    private let typing = UndoManager()

    init(item: PageItem, reader: Reader) {
        itemID = item.id
        kind = item.kind
        self.reader = reader
        super.init()
        textView.string = item.text
        textView.isRichText = false
        textView.allowsUndo = true
        textView.delegate = self
        textView.font = NSFont.systemFont(ofSize: 13)
        textView.textContainerInset = NSSize(width: 2, height: 4)
        textView.frame = NSRect(x: 0, y: 0, width: 260, height: 110)
        textView.minSize = NSSize(width: 0, height: 110)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.containerSize = NSSize(width: 260, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.placeholderText = tr("写点什么… ⌘↩ 完成，清空即删除")
        textView.setAccessibilityLabel(item.kind.title)
        textView.onSubmit = { [weak self] in self?.finish() }
        textView.onCancel = { [weak self] in self?.finish() }

        let title = NSTextField(labelWithString: item.text.isEmpty ? tr("新\(item.kind.title)") : item.kind.title)
        title.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        title.textColor = .secondaryLabelColor
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.documentView = textView
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let stack = NSStackView(views: [title, scroll])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
        NSLayoutConstraint.activate([
            scroll.widthAnchor.constraint(equalToConstant: 260),
            scroll.heightAnchor.constraint(equalToConstant: 110),
        ])
        let controller = NSViewController()
        controller.view = stack
        popover.contentViewController = controller
        popover.behavior = .transient
        popover.animates = false
        popover.delegate = self
    }

    var text: String { textView.string }
    var isShown: Bool { popover.isShown }

    func show(relativeTo rect: NSRect, of view: NSView) {
        popover.show(relativeTo: rect, of: view, preferredEdge: .maxX)
        textView.window?.makeFirstResponder(textView)
        textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0))
    }

    /// Hands the text to the reader once, then closes.
    func finish() {
        guard !finished else { return }
        finished = true
        reader?.pageItemEditorDidFinish(self)
        if popover.isShown { popover.close() }
    }

    /// Closes without saving (the item went away).
    func close() {
        finished = true
        if popover.isShown { popover.close() }
    }

    func popoverDidClose(_ notification: Notification) {
        finish()
    }

    func undoManager(for view: NSTextView) -> UndoManager? { typing }
}

// MARK: - Menus

/// Payloads for the page context menus.
final class PageItemMenuTarget: NSObject {
    let id: UUID
    let color: MarkColor?
    init(id: UUID, color: MarkColor? = nil) {
        self.id = id
        self.color = color
    }
}

final class PageSpotMenuTarget: NSObject {
    let kind: PageItemKind
    let pageIndex: Int
    let point: CGPoint
    init(kind: PageItemKind, pageIndex: Int, point: CGPoint) {
        self.kind = kind
        self.pageIndex = pageIndex
        self.point = point
    }
}

extension ReadingView {
    /// Page and page point under a mouse event, if it is on a page of the open document.
    func pageSpot(for event: NSEvent) -> (pageIndex: Int, pagePoint: CGPoint)? {
        guard let doc = document else { return nil }
        let viewPoint = convert(event.locationInWindow, from: nil)
        guard let page = page(for: viewPoint, nearest: false), page.document === doc else { return nil }
        let index = doc.index(for: page)
        guard index != NSNotFound else { return nil }
        return (index, convert(viewPoint, to: page))
    }

    func pageItemContextHit(for event: NSEvent) -> PageItem? {
        guard let reader, let spot = pageSpot(for: event) else { return nil }
        return reader.pageItemHit(pageIndex: spot.pageIndex, pagePoint: spot.pagePoint)
    }

    /// 编辑 / 颜色 / 删除 for one sticky note or text box.
    func pageItemMenu(for item: PageItem) -> NSMenu {
        let menu = NSMenu(title: item.kind.title)
        let edit = menu.addItem(withTitle: tr("编辑\(item.kind.title)"), action: #selector(editPageItemFromMenu(_:)),
                                keyEquivalent: "")
        edit.target = self
        edit.representedObject = PageItemMenuTarget(id: item.id)
        let colorItem = menu.addItem(withTitle: tr("颜色"), action: nil, keyEquivalent: "")
        let colors = NSMenu(title: tr("颜色"))
        for color in MarkColor.allCases {
            let choice = colors.addItem(withTitle: color.title, action: #selector(recolorPageItemFromMenu(_:)),
                                        keyEquivalent: "")
            choice.target = self
            choice.image = MarkSwatch.image(for: MarkKind(style: .highlight, color: color))
            choice.state = color == item.color ? .on : .off
            choice.representedObject = PageItemMenuTarget(id: item.id, color: color)
        }
        colorItem.submenu = colors
        menu.addItem(.separator())
        let delete = menu.addItem(withTitle: tr("删除\(item.kind.title)"), action: #selector(deletePageItemFromMenu(_:)),
                                  keyEquivalent: "")
        delete.target = self
        delete.representedObject = PageItemMenuTarget(id: item.id)
        return menu
    }

    /// "在这里加便签" and "在这里加文本框" for a right-click on the page.
    func addPageItemMenuItems(pageIndex: Int, pagePoint: CGPoint) -> [NSMenuItem] {
        PageItemKind.allCases.map { kind in
            let item = NSMenuItem(title: tr("在这里加\(kind.title)"), action: #selector(addPageItemFromMenu(_:)),
                                  keyEquivalent: "")
            item.target = self
            item.representedObject = PageSpotMenuTarget(kind: kind, pageIndex: pageIndex, point: pagePoint)
            return item
        }
    }

    @objc func editPageItemFromMenu(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? PageItemMenuTarget else { return }
        reader?.editPageItem(id: target.id)
    }

    @objc func recolorPageItemFromMenu(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? PageItemMenuTarget, let color = target.color else { return }
        reader?.recolorPageItem(id: target.id, to: color, undoManager: window?.undoManager)
    }

    @objc func deletePageItemFromMenu(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? PageItemMenuTarget else { return }
        reader?.deletePageItem(id: target.id, undoManager: window?.undoManager)
    }

    @objc func addPageItemFromMenu(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? PageSpotMenuTarget else { return }
        reader?.beginNewPageItem(target.kind, pageIndex: target.pageIndex, at: target.point)
    }
}
