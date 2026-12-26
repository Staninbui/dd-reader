import AppKit
import PDFKit

/// The text view the reader types into. Keeps Tab, Return and Esc for moving through the form.
final class FormTextView: NSTextView {
    var onMove: ((_ backwards: Bool) -> Void)?
    var onSubmit: (() -> Void)?
    var onCancel: (() -> Void)?
    var onResign: (() -> Void)?
    /// Return starts a new line only where the field has room for one.
    var takesNewlines = false

    override func insertTab(_ sender: Any?) { onMove?(false) }
    override func insertBacktab(_ sender: Any?) { onMove?(true) }
    override func insertNewline(_ sender: Any?) {
        if takesNewlines { super.insertNewline(sender) } else { onSubmit?() }
    }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
    /// NSTextView offers word completion on Esc; in a form Esc means "leave it as it was".
    override func complete(_ sender: Any?) { onCancel?() }

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { onResign?() }
        return accepted
    }
}

/// The box over a form field while it is being typed into.
///
/// PDFKit's own field editor has the same fault as its drawing: 12 pt text in a 10 pt furigana box
/// showed only its upper edge, on top of what was already there. This one covers the field, and
/// grows past it when the field is too small on screen to read what one is typing.
@MainActor
final class FormTextEditor: NSObject, NSTextViewDelegate {
    let key: FormFieldKey
    let textView = FormTextView()
    let container = NSView()
    private let field: FormFieldAnnotation
    private let undo = UndoManager()
    private weak var reader: Reader?
    private var finished = false

    static let smallestScreenFont: CGFloat = 13
    private static let border: CGFloat = 1.5

    init(key: FormFieldKey, field: FormFieldAnnotation, reader: Reader) {
        self.key = key
        self.field = field
        self.reader = reader
        super.init()
        container.wantsLayer = true
        container.layer?.borderColor = NSColor.controlAccentColor.cgColor
        container.layer?.borderWidth = Self.border
        container.layer?.cornerRadius = 2

        textView.string = field.widgetStringValue ?? ""
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.insertionPointColor = .controlAccentColor
        matchPage()
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isVerticallyResizable = false
        textView.isHorizontallyResizable = false
        textView.textContainer?.lineFragmentPadding = 2
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.heightTracksTextView = false
        textView.alignment = field.alignment
        textView.takesNewlines = field.isMultiline && field.bounds.height >= 20
        textView.setAccessibilityLabel(tr("表单填写格"))
        textView.delegate = self
        textView.onMove = { [weak self] backwards in self?.move(backwards) }
        textView.onSubmit = { [weak self] in self?.finish() }
        textView.onCancel = { [weak self] in self?.cancel() }
        textView.onResign = { [weak self] in self?.finish() }
        container.addSubview(textView)
    }

    /// The page is white in dark mode too, unless the reader dimmed it.
    func matchPage() {
        let dim = reader?.view.isDimmed == true
        container.layer?.backgroundColor = (dim ? PageLight.color(PageLight.surround) : .white).cgColor
        textView.textColor = dim ? PageLight.color(PageLight.ink) : .black
        textView.appearance = NSAppearance(named: dim ? .darkAqua : .aqua)
    }

    func show(in view: PDFView) {
        view.addSubview(container)
        place()
        view.window?.makeFirstResponder(textView)
        textView.selectAll(nil)
        for name in [Notification.Name.PDFViewScaleChanged, .PDFViewVisiblePagesChanged] {
            NotificationCenter.default.addObserver(self, selector: #selector(viewMoved), name: name, object: view)
        }
        if let clip = view.documentView?.enclosingScrollView?.contentView {
            clip.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(viewMoved),
                                                   name: NSView.boundsDidChangeNotification, object: clip)
        }
    }

    @objc private func viewMoved() { place() }

    /// Puts the box over the field at the current zoom and scroll position.
    func place() {
        guard let view = reader?.view, let page = field.page, field.bounds.width > 0, field.bounds.height > 0 else { return }
        let onScreen = view.convert(field.bounds, from: page)
        let scale = sqrt(onScreen.width * onScreen.height / (field.bounds.width * field.bounds.height))
        let text = textView.string
        let sample = text.isEmpty ? (field.textStyle.japanese ? "あ" : "0") : text // kept: measured
        let onPage = FormFieldText.fontSize(for: sample, style: field.textStyle, in: field.bounds)
        // Marked text belongs to the input method; changing its font would end the composition.
        if !textView.hasMarkedText() {
            textView.font = FormFieldText.font(for: sample, style: field.textStyle,
                                               size: max(Self.smallestScreenFont, onPage * scale))
        }
        let width = max(onScreen.width, 48) + 2 * Self.border
        textView.setFrameSize(NSSize(width: width, height: max(textView.frame.height, 10)))
        var used: CGFloat = 0
        if let manager = textView.layoutManager, let area = textView.textContainer {
            manager.ensureLayout(for: area)
            used = max(manager.usedRect(for: area).height, manager.defaultLineHeight(for: textView.font ?? .systemFont(ofSize: 13)))
        }
        let height = max(onScreen.height + 2 * Self.border, ceil(used) + 2 * Self.border + 2)
        var frame = NSRect(x: onScreen.minX - Self.border, y: onScreen.midY - height / 2, width: width, height: height)
        // Stay reachable at the edge of the window, but do scroll away with the page.
        if view.bounds.intersects(onScreen) {
            frame.origin.x = max(view.bounds.minX, min(frame.minX, view.bounds.maxX - frame.width))
        }
        container.frame = frame
        let top = textView.takesNewlines ? 1 : max(0, (height - used) / 2)
        textView.textContainerInset = NSSize(width: 0, height: top)
        textView.frame = container.bounds
    }

    func textDidChange(_ notification: Notification) {
        if !textView.hasMarkedText() {
            let limit = field.maximumLength
            let text = textView.string
            if limit > 0, text.count > limit {
                NSSound.beep()
                textView.string = String(text.prefix(limit))
            }
        }
        place()
    }

    func undoManager(for view: NSTextView) -> UndoManager? { undo }

    private func move(_ backwards: Bool) {
        let reader = reader, key = key
        finish()
        reader?.editFormField(after: key, backwards: backwards)
    }

    private func cancel() {
        textView.string = field.widgetStringValue ?? ""
        finish()
    }

    /// Hands the text to the reader once, then goes away.
    func finish() {
        guard !finished else { return }
        finished = true
        NotificationCenter.default.removeObserver(self)
        let text = textView.string
        container.isHidden = true
        if let window = textView.window, window.firstResponder === textView, let view = reader?.view {
            window.makeFirstResponder(view)
        }
        reader?.formEditorDidFinish(self, field: field, text: text)
        // This may run while the window is still moving the focus away from the text view.
        let container = container
        DispatchQueue.main.async { MainActor.assumeIsolated { container.removeFromSuperview() } }
    }
}

extension FormFilling {
    /// Numbers typed with a Japanese or Chinese input method come out full width. An entry that is
    /// nothing but a number goes into the form in ordinary digits; "１−２−３号" keeps its shape.
    static func tidied(_ text: String, divided: Bool) -> String {
        let number = CharacterSet(charactersIn: "0123456789０１２３４５６７８９,，.．-－ 　")
        let digits = CharacterSet(charactersIn: "0123456789０１２３４５６７８９")
        guard text.rangeOfCharacter(from: digits) != nil,
              divided || text.unicodeScalars.allSatisfy(number.contains) else { return text }
        // Digits and number signs only: a transform would also squeeze katakana to half width.
        return String(String.UnicodeScalarView(text.unicodeScalars.map { scalar in
            switch scalar.value {
            case 0xFF0C, 0xFF0D, 0xFF0E, 0xFF10...0xFF19: Unicode.Scalar(scalar.value - 0xFEE0) ?? scalar
            default: scalar
            }
        }))
    }

    static func textFields(of document: PDFDocument) -> [(key: FormFieldKey, field: FormFieldAnnotation)] {
        fields(of: document).compactMap { entry -> (key: FormFieldKey, field: FormFieldAnnotation)? in
            guard let field = entry.field as? FormFieldAnnotation, field.isTypedInto else { return nil }
            return (entry.key, field)
        }
    }
}

extension Reader {
    /// The text field under a point of the view.
    func formTextField(at point: CGPoint) -> FormFieldKey? {
        guard formSession != nil, let document = view.document,
              let page = view.page(for: point, nearest: false) else { return nil }
        let index = document.index(for: page)
        guard index != NSNotFound else { return nil }
        let local = view.convert(point, to: page)
        let widgets = page.annotations.filter(FormFilling.isField)
        for (offset, widget) in widgets.enumerated().reversed() where widget.bounds.contains(local) {
            guard let field = widget as? FormFieldAnnotation, field.isTypedInto else { return nil }
            return FormFieldKey(page: index, index: offset)
        }
        return nil
    }

    func editFormField(_ key: FormFieldKey) {
        finishFormEditing()
        guard let document = view.document, let page = document.page(at: key.page),
              let field = FormFilling.textFields(of: document).first(where: { $0.key == key })?.field else { return }
        lastFormField = key
        let visible = view.bounds.insetBy(dx: 8, dy: 8)
        if !visible.contains(view.convert(field.bounds, from: page)) {
            view.go(to: field.bounds.insetBy(dx: -40, dy: -60), on: page)
        }
        let editor = FormTextEditor(key: key, field: field, reader: self)
        formEditor = editor
        editor.show(in: view)
    }

    /// Tab order is the order the form lists its fields in, which on real forms is the reading order.
    func editFormField(after key: FormFieldKey?, backwards: Bool) {
        guard let document = view.document else { return }
        let keys = FormFilling.textFields(of: document).map { $0.key }
        guard !keys.isEmpty else { return }
        guard let key, let position = keys.firstIndex(of: key) else {
            editFormField(backwards ? keys[keys.count - 1] : keys[0])
            return
        }
        editFormField(keys[(position + (backwards ? keys.count - 1 : 1)) % keys.count])
    }

    func formEditorDidFinish(_ editor: FormTextEditor, field: FormFieldAnnotation, text: String) {
        if formEditor === editor { formEditor = nil }
        guard field.page?.document === view.document else { return }
        setFormText(FormFilling.tidied(text, divided: field.hasComb), key: editor.key, undoManager: view.window?.undoManager)
    }

    func setFormText(_ text: String, key: FormFieldKey, undoManager: UndoManager?) {
        guard let document = view.document, let fingerprint = currentFingerprint,
              let field = FormFilling.textFields(of: document).first(where: { $0.key == key })?.field else { return }
        let old = field.widgetStringValue ?? ""
        guard old != text else { return }
        // Fields with one name are one field shown in several places.
        for (_, twin) in FormFilling.textFields(of: document)
        where twin === field || (twin.fieldName != nil && twin.fieldName == field.fieldName) {
            twin.widgetStringValue = text
            if let page = twin.page { view.annotationsChanged(on: page) }
        }
        undoManager?.registerUndo(withTarget: self) { target in
            guard target.currentFingerprint == fingerprint else { return }
            target.setFormText(old, key: key, undoManager: undoManager)
        }
        if undoManager?.isUndoing != true && undoManager?.isRedoing != true {
            undoManager?.setActionName(tr("填写表单"))
        }
    }
}
