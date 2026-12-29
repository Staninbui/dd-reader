import AppKit
import PDFKit
import UniformTypeIdentifiers

// MARK: - Drawing

/// Has PDFKit create this app's own annotation for form fields. One per document; the reader keeps
/// it, because `PDFDocument.delegate` is weak.
final class FormDocumentDelegate: NSObject, PDFDocumentDelegate {
    /// Set before any page is drawn; pages may be drawn off the main thread.
    fileprivate(set) var isJapanese = false
    /// Drawing now goes into a file, not onto the page the reader looks at.
    fileprivate(set) var isWriting = false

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
        FormFilling.restoreValues(in: document)
        return delegate
    }
}

/// A form field that draws itself, so everything typed stays visible inside the box, and so a saved
/// copy shows the same in every reader: PDFKit garbles fonts it embeds in an appearance, check marks
/// included, so text and marks are plain shapes. Passwords, signatures, push buttons and rotated
/// fields are still PDFKit's.
///
/// PDFKit creates these itself, so the class must not have stored properties.
final class FormFieldAnnotation: PDFAnnotation {
    /// Marks what a written copy keeps beside a field. See `FormFilling.keepValues`.
    static let keptPrefix = "DD Reader：" // kept: written into files

    private var characteristics: PDFAppearanceCharacteristics? {
        value(forAnnotationKey: .widgetAppearanceDictionary) as? PDFAppearanceCharacteristics
    }

    private var isRotated: Bool { (characteristics?.rotation ?? 0) != 0 }

    var drawsOwnText: Bool {
        (widgetFieldType == .text || widgetFieldType == .choice) && !isPasswordField && !isRotated
    }

    private var drawsOwnMark: Bool {
        widgetFieldType == .button && !isRotated
            && (widgetControlType == .checkBoxControl || widgetControlType == .radioButtonControl)
    }

    /// Filled in with this app's own editor.
    var isTypedInto: Bool { widgetFieldType == .text && !isReadOnly && !isPasswordField }

    var textStyle: FormFieldText.Style {
        let divided = hasComb && !isMultiline && maximumLength > 0
        return FormFieldText.Style(font: font, multiline: widgetFieldType == .text && isMultiline,
                                   combCells: divided ? maximumLength : 0, alignment: alignment,
                                   japanese: (page?.document?.delegate as? FormDocumentDelegate)?.isJapanese ?? false)
    }

    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        guard drawsOwnText || drawsOwnMark else {
            super.draw(with: box, in: context)
            return
        }
        let rect = bounds
        context.saveGState()
        defer { context.restoreGState() }
        // On screen PDFKit hands fields a mirrored context, unlike other annotations, and turns
        // the text over itself. A page turned upside down is not mirrored.
        let ctm = context.ctm
        let isOnScreen = ctm.a * ctm.d - ctm.b * ctm.c < 0
        let value = FormFilling.text(of: self)
        let isBlank = value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if widgetFieldType == .choice, isBlank,
           (page?.document?.delegate as? FormDocumentDelegate)?.isWriting != true {
            // The arrow that says "there is a menu here" is PDFKit's. A file leaves it to its reader.
            super.draw(with: box, in: context)
            return
        }
        if isOnScreen {
            context.translateBy(x: 0, y: rect.minY + rect.maxY)
            context.scaleBy(x: 1, y: -1)
        }
        context.clip(to: rect)
        if drawsOwnMark {
            drawButton(in: rect, context: context)
            return
        }
        if let fill = characteristics?.backgroundColor, fill.alphaComponent > 0 {
            if widgetFieldType == .choice {
                // An empty menu lets the form underneath show.
                if !isBlank {
                    context.setFillColor(fill.cgColor)
                    context.fill(rect)
                }
            } else {
                // Tinted, not painted: fields can overlap, and what was typed next door must show.
                context.saveGState()
                context.setBlendMode(.multiply)
                context.setFillColor(fill.cgColor)
                context.fill(rect)
                context.restoreGState()
            }
        }
        if let width = borderWidth, let stroke = characteristics?.borderColor {
            context.setStrokeColor(stroke.cgColor)
            context.setLineWidth(width)
            context.stroke(rect.insetBy(dx: width / 2, dy: width / 2))
        }
        if !isBlank {
            FormFieldText.draw(value, style: textStyle, in: rect, color: fontColor ?? .black, context: context)
        }
    }

    private var borderWidth: CGFloat? {
        guard let stroke = characteristics?.borderColor, stroke.alphaComponent > 0 else { return nil }
        let width = border?.lineWidth ?? 1
        return width > 0 ? width : nil
    }

    private func drawButton(in rect: CGRect, context: CGContext) {
        // The ZapfDingbats letter the form picked for its mark.
        let caption = characteristics?.caption ?? (widgetControlType == .radioButtonControl ? "l" : "4")
        let isRound = widgetControlType == .radioButtonControl && caption == "l"
        if let fill = characteristics?.backgroundColor, fill.alphaComponent > 0 {
            context.setFillColor(fill.cgColor)
            if isRound { context.fillEllipse(in: rect) } else { context.fill(rect) }
        }
        var inside = rect
        if let width = borderWidth, let stroke = characteristics?.borderColor {
            context.setStrokeColor(stroke.cgColor)
            context.setLineWidth(width)
            let line = rect.insetBy(dx: width / 2, dy: width / 2)
            if isRound { context.strokeEllipse(in: line) } else { context.stroke(line) }
            inside = rect.insetBy(dx: width, dy: width)
        }
        guard buttonWidgetState == .onState else { return }
        let side = min(inside.width, inside.height)
        let square = CGRect(x: inside.midX - side / 2, y: inside.midY - side / 2, width: side, height: side)
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: square.minX + x * side, y: square.minY + y * side) }
        let ink = (fontColor ?? .black).cgColor
        context.setFillColor(ink)
        context.setStrokeColor(ink)
        context.setLineWidth(side * 0.14)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        switch caption {
        case "l": context.fillEllipse(in: square.insetBy(dx: side * 0.25, dy: side * 0.25))
        case "n": context.fill(square.insetBy(dx: side * 0.22, dy: side * 0.22))
        case "u":
            context.addLines(between: [at(0.5, 0.85), at(0.85, 0.5), at(0.5, 0.15), at(0.15, 0.5)])
            context.fillPath()
        case "8":
            context.strokeLineSegments(between: [at(0.22, 0.22), at(0.78, 0.78), at(0.22, 0.78), at(0.78, 0.22)])
        default:
            context.addLines(between: [at(0.18, 0.5), at(0.42, 0.24), at(0.82, 0.78)])
            context.strokePath()
        }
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

    /// What the reader sees in a text field: its value, or in a written copy the text kept beside it.
    static func text(of field: PDFAnnotation) -> String {
        if let value = field.widgetStringValue, !value.isEmpty { return value }
        return field.widgetFieldType == .text ? keptNote(beside: field) ?? "" : ""
    }

    private static func keptNote(beside field: PDFAnnotation) -> String? {
        guard let contents = field.contents, contents.hasPrefix(FormFieldAnnotation.keptPrefix) else { return nil }
        return String(contents.dropFirst(FormFieldAnnotation.keptPrefix.count))
    }

    private static func isSwitch(_ field: PDFAnnotation) -> Bool {
        field.widgetFieldType == .button && field.widgetControlType != .pushButtonControl
    }

    static func values(of document: PDFDocument) -> FormValues {
        var result: FormValues = [:]
        for (key, field) in fields(of: document) {
            switch field.widgetFieldType {
            case .text, .choice: result[key] = .text(text(of: field))
            case .button where isSwitch(field):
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
        for field in buttonsOn { switchOn(field, name: field.buttonWidgetStateString) }
    }

    /// Changing the state can also rename the button, and then it reads as off once saved.
    private static func switchOn(_ field: PDFAnnotation, name: String) {
        if !name.isEmpty, field.buttonWidgetStateString != name { field.buttonWidgetStateString = name }
        field.buttonWidgetState = .onState
        if !name.isEmpty { field.buttonWidgetStateString = name }
    }

    /// Call before writing a document. Two things don't survive PDFKit's writing by themselves, so
    /// they are kept in the field's description, from where `restoreValues` takes them.
    ///
    /// Text: PDFKit, and so 预览, draws a text field's saved appearance and then its value once more
    /// in its own layout: every entry shows twice, and short boxes cut the second one off. No font
    /// setting keeps it from doing so. So a written copy shows each entry through the appearance
    /// alone, which every reader draws alike.
    ///
    /// The name of a button that is on: PDFKit writes its new appearance without that name.
    /// `FormButtonRepair` puts it back, but once the button is switched off and saved again, only
    /// this note still has it.
    static func keepValues(in document: PDFDocument) {
        (document.delegate as? FormDocumentDelegate)?.isWriting = true
        let all = fields(of: document).map { $0.field }
        for field in all where isSwitch(field) && field.buttonWidgetState == .onState {
            let name = field.buttonWidgetStateString
            if !name.isEmpty { field.contents = FormFieldAnnotation.keptPrefix + name }
        }
        let filled = all.compactMap { $0 as? FormFieldAnnotation }.filter {
            $0.widgetFieldType == .text && $0.drawsOwnText && $0.widgetStringValue?.isEmpty == false
        }
        // Emptying one field empties every field of that name, so the words are put away first.
        for field in filled { field.contents = FormFieldAnnotation.keptPrefix + (field.widgetStringValue ?? "") }
        for field in filled { field.widgetStringValue = "" }
    }

    /// What `FormButtonRepair` needs to know: every page's fields in order, nil for those that are
    /// no check box or radio button.
    static func buttons(of document: PDFDocument) -> [[FormButtonRepair.Button?]] {
        var result = [[FormButtonRepair.Button?]](repeating: [], count: document.pageCount)
        for (key, field) in fields(of: document) {
            result[key.page].append(isSwitch(field)
                ? FormButtonRepair.Button(isOn: field.buttonWidgetState == .onState, name: field.buttonWidgetStateString) : nil)
        }
        return result
    }

    static func restoreValues(in document: PDFDocument) {
        var buttonsOn: [(field: PDFAnnotation, name: String)] = []
        for (_, field) in fields(of: document) {
            guard let kept = keptNote(beside: field) else { continue }
            if field.widgetFieldType == .text {
                field.widgetStringValue = text(of: field)
                field.contents = nil
            } else if isSwitch(field), field.buttonWidgetState != .onState {
                // The description stays, for when the button is switched off and on again later.
                // Another program may have switched it since, so the value decides.
                if field.widgetStringValue == kept {
                    buttonsOn.append((field, kept))
                } else {
                    field.buttonWidgetStateString = kept
                }
            }
        }
        for (field, name) in buttonsOn { switchOn(field, name: name) }
    }

    /// "Form（已填写）.pdf" next to the original, numbered when that is the open file itself.
    static func suggestedFileName(for url: URL) -> String {
        let base = url.deletingPathExtension().lastPathComponent
        let first = tr("\(base)（已填写）.pdf")
        // Any of the languages may have named the file.
        for language in AppLanguage.allCases {
            let mark = AppLanguage.$forNow.withValue(language) { tr("（已填写）") }
            guard let last = mark.last, base.last == last,
                  let range = base.range(of: String(mark.dropLast()), options: .backwards) else { continue }
            let number = base[range.upperBound...].dropLast().trimmingCharacters(in: .whitespaces)
            guard number.isEmpty || Int(number) != nil else { continue }
            return tr("\(String(base[..<range.lowerBound]))（已填写 \((Int(number) ?? 1) + 1)）.pdf")
        }
        return first
    }

    /// Writes a copy of `source` with `values` filled in. The original is never written, and the
    /// copy only takes its place once it was read back and holds every value.
    @MainActor
    static func write(source: URL, values: FormValues, to destination: URL, protection: PDFProtection? = nil) throws {
        let src = source.standardizedFileURL.resolvingSymlinksInPath()
        let dst = destination.standardizedFileURL.resolvingSymlinksInPath()
        guard src.path != dst.path else { throw FormSaveError.wouldOverwriteOriginal }
        guard let document = PDFProtection.document(at: source, protection) else {
            throw FormSaveError.cannotOpen(source.lastPathComponent)
        }
        let delegate = FormDocumentDelegate.attach(to: document)
        try withExtendedLifetime(delegate) {
            apply(values, to: document)
            keepValues(in: document)
            let pageButtons = buttons(of: document)
            do {
                try PDFFileWriter.write(document, to: dst, protection: protection,
                                        finish: { try FormButtonRepair.repair($0, buttons: pageButtons) }) { written in
                    guard let copy = PDFProtection.document(at: written, protection) else { return false }
                    restoreValues(in: copy)
                    let saved = Self.values(of: copy)
                    return values.allSatisfy { same(saved[$0.key], $0.value) }
                }
            } catch PDFFileWriter.Failure.checkFailed {
                throw FormSaveError.valuesLost
            } catch PDFFileWriter.Failure.passwordLost {
                throw FormSaveError.passwordLost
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
    case passwordLost
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .nothingToSave: tr("表单还没有填写或改动。")
        case .wouldOverwriteOriginal: tr("不能存到打开的这个文件上，它会保持不变。请换一个文件名。")
        case let .cannotOpen(name): tr("没能重新打开「\(name)」，文件可能已被移动或删除。填写的内容还在窗口里。")
        case .valuesLost: tr("存下来的文件里有内容和你填的不一样，所以没有保留那个文件。填写的内容还在窗口里。")
        case .passwordLost: tr("没能给这份副本加上原来的密码，所以没有留下它。填写的内容还在窗口里。")
        case let .writeFailed(name): tr("没能写入「\(name)」，请确认文件夹可写、磁盘有空间。填写的内容还在窗口里。")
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
        formEditor?.finish()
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
        try FormFilling.write(source: url, values: filledFormValues, to: destination, protection: protection)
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
    private let activeReader: @MainActor () -> Reader

    convenience init(window: NSWindow, reader: Reader) {
        self.init(window: window, reader: { reader })
    }

    init(window: NSWindow, reader: @escaping @MainActor () -> Reader) {
        self.window = window
        self.activeReader = reader
    }

    var canSave: Bool { activeReader().formSession != nil }

    /// Saves over this session's own copy, or asks where to put a new one. `then` runs once saved.
    func save(then: (@MainActor () -> Void)? = nil) {
        save(for: activeReader(), then: then)
    }

    func save(for targetReader: Reader, then: (@MainActor () -> Void)? = nil) {
        guard let session = targetReader.formSession, let url = targetReader.currentURL else { return }
        targetReader.finishFormEditing()
        if let copy = session.copyURL {
            write(to: copy, reader: targetReader, then: then)
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.canCreateDirectories = true
        panel.directoryURL = url.deletingLastPathComponent()
        panel.nameFieldStringValue = FormFilling.suggestedFileName(for: url)
        panel.prompt = tr("存储")
        panel.message = tr("把填好的表单存成一份新的 PDF，空白的原文件不会改动。之后再按 ⌘S 会直接更新这一份。")
        panel.beginSheetModal(for: window) { [weak self, weak targetReader] response in
            guard let self, let targetReader, response == .OK, let destination = panel.url else { return }
            // The save panel's sheet must be gone before the next sheet can show.
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.write(to: destination, reader: targetReader, then: then) }
            }
        }
    }

    private func write(to destination: URL, reader: Reader, then: (@MainActor () -> Void)?) {
        do {
            try reader.saveForm(to: destination)
            let name = destination.lastPathComponent
            reader.view.showNotice(reader.protection == nil ? tr("已存到「\(name)」") : tr("已存到「\(name)」，密码和原文件一样"),
                                   success: true)
            then?()
        } catch {
            let alert = NSAlert()
            alert.messageText = tr("没能存储填好的表单")
            alert.informativeText = error.localizedDescription
            alert.beginSheetModal(for: window)
        }
    }

    /// Runs `proceed` right away when nothing typed would be lost, and otherwise asks first.
    /// Returns false when it had to ask.
    @discardableResult
    func beforeLosingForm(_ proceed: @escaping @MainActor () -> Void) -> Bool {
        beforeLosingForm(in: activeReader(), proceed)
    }

    @discardableResult
    func beforeLosingForm(in targetReader: Reader, _ proceed: @escaping @MainActor () -> Void) -> Bool {
        guard targetReader.hasUnsavedForm() else {
            proceed()
            return true
        }
        // Another sheet, such as the open panel, may still be closing.
        DispatchQueue.main.async {
            MainActor.assumeIsolated { self.ask(for: targetReader, proceed) }
        }
        return false
    }

    private func ask(for targetReader: Reader, _ proceed: @escaping @MainActor () -> Void) {
        let alert = NSAlert()
        alert.messageText = tr("要存储填好的表单吗？")
        alert.informativeText = tr("「\(targetReader.currentDisplayName)」里填写的内容还没有存储，不存就会丢掉。")
        alert.addButton(withTitle: tr("存储…"))
        alert.addButton(withTitle: tr("取消"))
        alert.addButton(withTitle: tr("不存储"))
        alert.beginSheetModal(for: window) { [weak self, weak targetReader] response in
            let saves = response == .alertFirstButtonReturn, discards = response == .alertThirdButtonReturn
            guard saves || discards, let targetReader else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if saves {
                        self.save(for: targetReader, then: proceed)
                    } else {
                        targetReader.forgetFormChanges()
                        proceed()
                    }
                }
            }
        }
    }
}
