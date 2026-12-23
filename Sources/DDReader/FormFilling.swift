import AppKit
import PDFKit
import UniformTypeIdentifiers

// MARK: - Drawing

/// Has PDFKit create this app's own annotation for form fields. One per document; the reader keeps
/// it, because `PDFDocument.delegate` is weak.
final class FormDocumentDelegate: NSObject, PDFDocumentDelegate {
    /// Set before any page is drawn; pages may be drawn off the main thread.
    fileprivate(set) var isJapanese = false

    func `class`(forAnnotationType annotationType: String) -> AnyClass {
        annotationType.trimmingCharacters(in: CharacterSet(charactersIn: "/")) == "Widget"
            ? FormFieldAnnotation.self : PDFAnnotation.self
    }

    /// Call right after creating `document`, before it hands out a page. Does nothing for a
    /// document without form fields.
    static func attach(to document: PDFDocument) -> FormDocumentDelegate? {
        guard FormFilling.hasFields(document) else { return nil }
        let delegate = FormDocumentDelegate()
        document.delegate = delegate
        delegate.isJapanese = document.page(at: 0)?.string.map(FormFilling.hasKana) ?? false
        FormFilling.restoreFonts(in: document)
        return delegate
    }
}

/// A form field that draws its own text, so everything typed stays visible inside the box.
/// Buttons, menus, passwords and rotated fields are still PDFKit's.
///
/// PDFKit creates these itself, so the class must not have stored properties.
final class FormFieldAnnotation: PDFAnnotation {
    private var characteristics: PDFAppearanceCharacteristics? {
        value(forAnnotationKey: .widgetAppearanceDictionary) as? PDFAppearanceCharacteristics
    }

    var drawsOwnText: Bool {
        widgetFieldType == .text && !isPasswordField && (characteristics?.rotation ?? 0) == 0
    }

    /// Set in a written copy, whose own font is shrunk away. See `FormFilling.quietFonts`.
    static let sizeKey = PDFAnnotationKey(rawValue: "DDReaderFontSize")

    var realFontSize: CGFloat? {
        // A string here; a number if a writer on the way turned it into one.
        switch value(forAnnotationKey: Self.sizeKey) {
        case let text as String: Double(text).map { CGFloat($0) }
        case let number as NSNumber: CGFloat(number.doubleValue)
        default: nil
        }
    }

    var textStyle: FormFieldText.Style {
        let divided = hasComb && !isMultiline && maximumLength > 0
        let declared = realFontSize.flatMap { size in font.flatMap { NSFont(name: $0.fontName, size: size) } } ?? font
        return FormFieldText.Style(font: declared, multiline: isMultiline,
                                   combCells: divided ? maximumLength : 0, alignment: alignment,
                                   japanese: (page?.document?.delegate as? FormDocumentDelegate)?.isJapanese ?? false)
    }

    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        guard drawsOwnText else {
            super.draw(with: box, in: context)
            return
        }
        let rect = bounds
        context.saveGState()
        context.clip(to: rect)
        if let fill = characteristics?.backgroundColor, fill.alphaComponent > 0 {
            // Fields on real forms overlap their neighbours. Tinting instead of painting keeps this
            // field's background from covering what was typed next door.
            context.saveGState()
            context.setBlendMode(.multiply)
            context.setFillColor(fill.cgColor)
            context.fill(rect)
            context.restoreGState()
        }
        if let stroke = characteristics?.borderColor, stroke.alphaComponent > 0 {
            let width = border?.lineWidth ?? 1
            if width > 0 {
                context.setStrokeColor(stroke.cgColor)
                context.setLineWidth(width)
                context.stroke(rect.insetBy(dx: width / 2, dy: width / 2))
            }
        }
        FormFieldText.draw(widgetStringValue ?? "", style: textStyle, in: rect,
                           color: fontColor ?? .black, context: context)
        context.restoreGState()
    }
}

// MARK: - Values

/// A form field by its place: fields on real forms can share or lack a name.
struct FormFieldKey: Hashable, Sendable {
    let page: Int
    let index: Int
}

enum FormFieldValue: Equatable, Sendable {
    case text(String)
    case button(Int)
}

typealias FormValues = [FormFieldKey: FormFieldValue]

enum FormFilling {
    static func hasKana(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x3041...0x30FF).contains($0.value) }
    }

    /// Reads the file's catalog instead of walking every page's annotations, so opening a long book
    /// without a form costs nothing.
    static func hasFields(_ document: PDFDocument) -> Bool {
        guard let catalog = document.documentRef?.catalog else { return false }
        var form: CGPDFDictionaryRef?
        var fields: CGPDFArrayRef?
        guard CGPDFDictionaryGetDictionary(catalog, "AcroForm", &form), let form,
              CGPDFDictionaryGetArray(form, "Fields", &fields), let fields else { return false }
        return CGPDFArrayGetCount(fields) > 0
    }

    static func isField(_ annotation: PDFAnnotation) -> Bool {
        annotation.type?.trimmingCharacters(in: CharacterSet(charactersIn: "/")) == "Widget"
    }

    /// Fields a click should go to, whatever selection mode the reader is in.
    static func isFillable(_ annotation: PDFAnnotation) -> Bool {
        isField(annotation) && !annotation.isReadOnly && annotation.widgetFieldType != .signature
    }

    static func fields(of document: PDFDocument) -> [(key: FormFieldKey, field: PDFAnnotation)] {
        (0..<document.pageCount).flatMap { pageIndex -> [(key: FormFieldKey, field: PDFAnnotation)] in
            let widgets = document.page(at: pageIndex)?.annotations.filter(isField) ?? []
            return widgets.enumerated().map { (FormFieldKey(page: pageIndex, index: $0.offset), $0.element) }
        }
    }

    static func values(of document: PDFDocument) -> FormValues {
        var result: FormValues = [:]
        for (key, field) in fields(of: document) {
            switch field.widgetFieldType {
            case .text, .choice: result[key] = .text(field.widgetStringValue ?? "")
            case .button where field.widgetControlType != .pushButtonControl:
                result[key] = .button(field.buttonWidgetState.rawValue)
            default: break
            }
        }
        return result
    }

    /// PDF writers differ in how they store a line break; that is not a different value.
    static func same(_ a: FormFieldValue?, _ b: FormFieldValue) -> Bool {
        guard case let .text(x) = a, case let .text(y) = b else { return a == b }
        func lines(_ text: String) -> String {
            text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        }
        return lines(x) == lines(y)
    }

    static func changes(from old: FormValues, to new: FormValues) -> FormValues {
        new.filter { old[$0.key] != $0.value }
    }

    static func apply(_ values: FormValues, to document: PDFDocument) {
        var buttonsOn: [PDFAnnotation] = []
        for (key, field) in fields(of: document) {
            guard let value = values[key] else { continue }
            switch value {
            case let .text(text):
                field.widgetStringValue = text
            case let .button(raw):
                let state = PDFWidgetCellState(rawValue: raw) ?? .offState
                // Switching a radio button on can switch its group off, so those come last.
                if state == .onState { buttonsOn.append(field) } else { field.buttonWidgetState = state }
            }
        }
        for field in buttonsOn { field.buttonWidgetState = .onState }
    }

    /// Call before writing a document. PDFKit, and so 预览, draws a field's saved appearance and then
    /// its value once more in its own layout, which showed every entry twice. Shrinking the font it
    /// uses for that to nothing leaves only the appearance, which every reader shows alike. The
    /// value stays in the field, and the real size beside it for the next time it is opened here.
    static func quietFonts(in document: PDFDocument) {
        for (_, field) in fields(of: document) {
            guard let field = field as? FormFieldAnnotation, field.drawsOwnText,
                  field.widgetStringValue?.isEmpty == false, field.realFontSize == nil, let font = field.font else { continue }
            field.setValue(String(Double(font.pointSize)), forAnnotationKey: FormFieldAnnotation.sizeKey)
            field.font = NSFont(name: font.fontName, size: quietSize)
        }
    }

    static let quietSize: CGFloat = 0.1

    static func restoreFonts(in document: PDFDocument) {
        for (_, field) in fields(of: document) {
            guard let field = field as? FormFieldAnnotation, let font = field.font, font.pointSize < 1 else { continue }
            field.font = NSFont(name: font.fontName, size: field.realFontSize ?? FormFieldText.automaticSize)
            field.removeValue(forAnnotationKey: FormFieldAnnotation.sizeKey)
        }
    }

    /// "Form（已填写）.pdf" next to the original, numbered when that is the open file itself.
    static func suggestedFileName(for url: URL) -> String {
        let base = url.deletingPathExtension().lastPathComponent
        guard let range = base.range(of: "（已填写", options: .backwards), base.hasSuffix("）") else {
            return "\(base)（已填写）.pdf"
        }
        let number = base[range.upperBound...].dropLast().trimmingCharacters(in: .whitespaces)
        guard number.isEmpty || Int(number) != nil else { return "\(base)（已填写）.pdf" }
        return "\(base[..<range.lowerBound])（已填写 \((Int(number) ?? 1) + 1)）.pdf"
    }

    /// Writes a copy of `source` with `values` filled in. The original is never written, and the
    /// copy only takes its place once it was read back and holds every value.
    @MainActor
    static func write(source: URL, values: FormValues, to destination: URL) throws {
        let src = source.standardizedFileURL.resolvingSymlinksInPath()
        let dst = destination.standardizedFileURL.resolvingSymlinksInPath()
        guard src.path != dst.path else { throw FormSaveError.wouldOverwriteOriginal }
        guard let document = PDFDocument(url: source), !document.isLocked else {
            throw FormSaveError.cannotOpen(source.lastPathComponent)
        }
        let delegate = FormDocumentDelegate.attach(to: document)
        try withExtendedLifetime(delegate) {
            apply(values, to: document)
            quietFonts(in: document)
            do {
                try PDFFileWriter.write(document, to: dst) { written in
                    guard let copy = PDFDocument(url: written) else { return false }
                    let saved = Self.values(of: copy)
                    return values.allSatisfy { same(saved[$0.key], $0.value) }
                }
            } catch PDFFileWriter.Failure.checkFailed {
                throw FormSaveError.valuesLost
            } catch {
                throw FormSaveError.writeFailed(dst.lastPathComponent)
            }
        }
    }
}

enum FormSaveError: LocalizedError, Equatable {
    case nothingToSave
    case wouldOverwriteOriginal
    case cannotOpen(String)
    case valuesLost
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .nothingToSave: "表单还没有填写或改动。"
        case .wouldOverwriteOriginal: "不能存到打开的这个文件上，它会保持不变。请换一个文件名。"
        case let .cannotOpen(name): "没能重新打开「\(name)」，文件可能已被移动或删除。填写的内容还在窗口里。"
        case .valuesLost: "存下来的文件里有内容和你填的不一样，所以没有保留那个文件。填写的内容还在窗口里。"
        case let .writeFailed(name): "没能写入「\(name)」，请确认文件夹可写、磁盘有空间。填写的内容还在窗口里。"
        }
    }
}

// MARK: - Reader

/// What the open form held when it was opened, and what was last saved.
struct FormSession {
    let delegate: FormDocumentDelegate
    let original: FormValues
    var saved: FormValues
    /// Where this session's copy went; the next save goes there without asking.
    var copyURL: URL?
}

extension Reader {
    /// Ends typing in a field, so its text is part of the values.
    func finishFormEditing() {
        guard formSession != nil, let window = view.window,
              let editor = window.firstResponder as? NSView, editor !== view, editor.isDescendant(of: view) else { return }
        window.makeFirstResponder(view)
    }

    /// Fields that differ from the file on disk.
    var filledFormValues: FormValues {
        guard let formSession, let document = view.document else { return [:] }
        return FormFilling.changes(from: formSession.original, to: FormFilling.values(of: document))
    }

    /// Ends typing in the field being edited, then compares with what was last saved.
    func hasUnsavedForm() -> Bool {
        guard let formSession, let document = view.document else { return false }
        finishFormEditing()
        return FormFilling.values(of: document) != formSession.saved
    }

    func saveForm(to destination: URL) throws {
        guard let url = currentURL, let document = view.document, formSession != nil else {
            throw FormSaveError.nothingToSave
        }
        finishFormEditing()
        let current = FormFilling.values(of: document)
        try FormFilling.write(source: url, values: filledFormValues, to: destination)
        formSession?.saved = current
        formSession?.copyURL = destination
    }

    /// The reader chose not to keep what was typed.
    func forgetFormChanges() {
        guard let document = view.document else { return }
        formSession?.saved = FormFilling.values(of: document)
    }
}

// MARK: - Saving from the app

/// File › 存储填好的表单 (⌘S), and the question asked before typed values would be lost.
@MainActor
final class FormSaveController: NSObject {
    private let window: NSWindow
    private let reader: Reader

    init(window: NSWindow, reader: Reader) {
        self.window = window
        self.reader = reader
    }

    var canSave: Bool { reader.formSession != nil }

    /// Saves over this session's own copy, or asks where to put a new one. `then` runs once saved.
    func save(then: (@MainActor () -> Void)? = nil) {
        guard let session = reader.formSession, let url = reader.currentURL else { return }
        reader.finishFormEditing()
        if let copy = session.copyURL {
            write(to: copy, then: then)
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.canCreateDirectories = true
        panel.directoryURL = url.deletingLastPathComponent()
        panel.nameFieldStringValue = FormFilling.suggestedFileName(for: url)
        panel.prompt = "存储"
        panel.message = "把填好的表单存成一份新的 PDF，空白的原文件不会改动。之后再按 ⌘S 会直接更新这一份。"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let destination = panel.url else { return }
            // The save panel's sheet must be gone before the next sheet can show.
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.write(to: destination, then: then) }
            }
        }
    }

    private func write(to destination: URL, then: (@MainActor () -> Void)?) {
        do {
            try reader.saveForm(to: destination)
            reader.view.showNotice("已存到「\(destination.lastPathComponent)」")
            then?()
        } catch {
            let alert = NSAlert()
            alert.messageText = "没能存储填好的表单"
            alert.informativeText = error.localizedDescription
            alert.beginSheetModal(for: window)
        }
    }

    /// Runs `proceed` right away when nothing typed would be lost, and otherwise asks first.
    /// Returns false when it had to ask.
    @discardableResult
    func beforeLosingForm(_ proceed: @escaping @MainActor () -> Void) -> Bool {
        guard reader.hasUnsavedForm() else {
            proceed()
            return true
        }
        // Another sheet, such as the open panel, may still be closing.
        DispatchQueue.main.async {
            MainActor.assumeIsolated { self.ask(proceed) }
        }
        return false
    }

    private func ask(_ proceed: @escaping @MainActor () -> Void) {
        let alert = NSAlert()
        alert.messageText = "要存储填好的表单吗？"
        alert.informativeText = "「\(reader.currentDisplayName)」里填写的内容还没有存储，不存就会丢掉。"
        alert.addButton(withTitle: "存储…")
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "不存储")
        alert.beginSheetModal(for: window) { [weak self] response in
            let saves = response == .alertFirstButtonReturn, discards = response == .alertThirdButtonReturn
            guard saves || discards else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if saves {
                        self.save(then: proceed)
                    } else {
                        self.reader.forgetFormChanges()
                        proceed()
                    }
                }
            }
        }
    }
}
