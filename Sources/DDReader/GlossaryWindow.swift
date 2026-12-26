import AppKit

/// 本书术语表 (⌥⌘B): the terms fixed for the open book, to add to, correct and clear out.
@MainActor
final class GlossaryWindowController: NSWindowController, NSWindowDelegate, NSTextFieldDelegate {
    struct Book: Equatable {
        /// The open file, then the earlier versions of it whose notes were taken over.
        let fingerprints: [String]
        let title: String
    }

    private let store: VocabularyStore
    private let languages: TranslationLanguages
    /// The book that is open. Set by the app.
    var openBook: (() -> Book?)?

    let termField = NSTextField()
    let translationField = NSTextField()
    let addButton = NSButton(title: tr("加入"), target: nil, action: nil)
    let list = NSStackView()
    private let heading = NSTextField(labelWithString: "")
    private let scroll = NSScrollView()
    private let status = NSTextField(labelWithString: "")
    private lazy var undoButton = AssistantPill.make(tr("撤销")) { [weak self] in self?.bringBack() }

    private var book: Book?
    private var shown: [GlossaryTerm] = []
    private var removed: GlossaryTerm?
    /// A box of the list is being saved: the list stays as it is, so that the keyboard keeps its place.
    private var isSaving = false

    init(store: VocabularyStore, languages: TranslationLanguages = .shared) {
        self.store = store
        self.languages = languages
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 520),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = tr("本书术语表")
        window.backgroundColor = Theme.chrome
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 400, height: 320)
        super.init(window: window)
        window.delegate = self
        build()
        store.addObserver { [weak self] in self?.reloadIfChanged() }
        languages.addObserver { [weak self] in self?.reloadIfChanged() }
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("Programmatic window controller") }

    override func showWindow(_ sender: Any?) {
        if window?.isVisible != true { forgetRemoved() }
        super.showWindow(sender)
        reload()
        window?.makeKeyAndOrderFront(sender)
        if book != nil { window?.makeFirstResponder(termField) }
    }

    /// Another book may have been opened meanwhile.
    func windowDidBecomeKey(_ notification: Notification) { reloadIfChanged() }

    /// Closing is no reason to lose what was just typed.
    func windowWillClose(_ notification: Notification) { window?.makeFirstResponder(nil) }

    private func build() {
        guard let content = window?.contentView else { return }
        heading.font = .systemFont(ofSize: 14, weight: .semibold)
        heading.lineBreakMode = .byTruncatingMiddle
        heading.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let caption = AssistantStyle.label(tr("给这本书的术语固定一个译法。查到这个词时先给你的译法，翻译整句时也会尽量用上，页面上用短横线标出。只存在这台 Mac 上。"),
                                           font: .systemFont(ofSize: 11.5))
        termField.placeholderString = tr("原文里的术语")
        termField.setAccessibilityLabel(tr("原文里的术语"))
        translationField.placeholderString = tr("固定的译法")
        translationField.setAccessibilityLabel(tr("固定的译法"))
        for field in [termField, translationField] {
            field.delegate = self
            field.usesSingleLineMode = true
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        let fields = NSStackView(views: [termField, translationField])
        fields.orientation = .horizontal
        fields.distribution = .fillEqually
        addButton.target = self
        addButton.action = #selector(addTerm)
        addButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        addButton.setContentHuggingPriority(.required, for: .horizontal)
        let entry = NSStackView(views: [fields, addButton])
        entry.orientation = .horizontal
        entry.distribution = .fill

        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 8
        list.translatesAutoresizingMaskIntoConstraints = false
        let holder = GlossaryListView()
        holder.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(list)
        scroll.documentView = holder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let well = scrollWell(scroll)

        status.font = .systemFont(ofSize: 12)
        status.textColor = Theme.textSecondary
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        undoButton.isHidden = true
        let bottom = NSStackView(views: [status, undoButton, NSView()])
        bottom.orientation = .horizontal
        bottom.distribution = .fill

        let column = fullWidthStack([heading, caption, entry, well, bottom], spacing: 10)
        column.distribution = .fill
        column.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(column)
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            column.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
            column.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            column.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            holder.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            holder.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            holder.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            list.topAnchor.constraint(equalTo: holder.topAnchor, constant: 8),
            list.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: 8),
            list.trailingAnchor.constraint(equalTo: holder.trailingAnchor, constant: -8),
            list.bottomAnchor.constraint(equalTo: holder.bottomAnchor, constant: -8)
        ])
    }

    // MARK: The list

    private func current() -> (book: Book?, terms: [GlossaryTerm]) {
        let book = openBook?()
        return (book, book.map { store.terms(in: $0.fingerprints) } ?? [])
    }

    /// Closed, it is made again when it opens.
    private func reloadIfChanged() {
        guard window?.isVisible == true, !isSaving else { return }
        let now = current()
        if now.book != book || now.terms != shown { reload() }
    }

    func reload() {
        let now = current()
        if now.book != book {
            // What is still in a box belongs to the book that was open.
            window?.makeFirstResponder(nil)
            forgetRemoved()
            termField.stringValue = ""
            translationField.stringValue = ""
        }
        book = now.book
        shown = now.terms
        heading.stringValue = book?.title ?? tr("还没有打开书")
        for control in [termField, translationField] as [NSControl] { control.isEnabled = book != nil }
        fitAddButton()
        list.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for term in shown { add(row(term)) }
        if book == nil {
            add(AssistantStyle.label(tr("术语表是跟着书走的。先打开一本书，再回到这里。"), font: .systemFont(ofSize: 13)))
        } else if shown.isEmpty {
            add(AssistantStyle.label(tr("这本书还没有术语。在上面写一条，或者查一个词，点「详情」，填「本书译法」。"), font: .systemFont(ofSize: 13)))
        }
        if removed == nil { status.stringValue = shown.isEmpty ? "" : tr("\(shown.count) 条术语") }
    }

    private func add(_ view: NSView) {
        list.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
    }

    private func row(_ term: GlossaryTerm) -> NSView {
        let name = NSTextField(labelWithString: term.term)
        name.font = .systemFont(ofSize: 14, weight: .semibold)
        name.isSelectable = true
        name.lineBreakMode = .byTruncatingTail
        name.toolTip = term.term
        name.setContentCompressionResistancePriority(.init(300), for: .horizontal)
        var head: [NSView] = [name]
        if term.target != languages.target {
            // Kept for when translations go into that language again.
            let into = NSTextField(labelWithString: tr("译成\(ReadingLanguage.named(term.target).name)时用"))
            into.font = .systemFont(ofSize: 11)
            into.textColor = Theme.textSecondary
            into.lineBreakMode = .byTruncatingTail
            into.setContentCompressionResistancePriority(.init(240), for: .horizontal)
            head.append(into)
        }
        head += [NSView(), AssistantPill.make(tr("去掉"), tint: Theme.statusRed) { [weak self] in self?.remove(term) }]
        let top = NSStackView(views: head)
        top.orientation = .horizontal
        top.distribution = .fill
        top.spacing = 6
        let field = GlossaryTranslationField(term)
        field.delegate = self
        return CardView(fullWidthStack([top, field], spacing: 6), inset: 9)
    }

    // MARK: Doing things

    private func fitAddButton() {
        addButton.isEnabled = book != nil && Glossary.key(termField.stringValue) != nil
            && !Glossary.oneLine(translationField.stringValue).isEmpty
    }

    func controlTextDidChange(_ notification: Notification) { fitAddButton() }

    func controlTextDidEndEditing(_ notification: Notification) {
        if let field = notification.object as? GlossaryTranslationField { save(field) }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
        if control === termField {
            window?.makeFirstResponder(translationField)
            return true
        }
        if control === translationField {
            addTerm()
            return true
        }
        return false
    }

    @objc private func addTerm() {
        guard let book, let own = book.fingerprints.first, addButton.isEnabled else { return }
        let term = termField.stringValue, translation = translationField.stringValue
        termField.stringValue = ""
        translationField.stringValue = ""
        forgetRemoved()
        store.fixTerm(term, as: translation, target: languages.target, book: own, title: book.title)
        reload()
        window?.makeFirstResponder(termField)
    }

    /// An emptied box gets its words back: a term goes with 去掉, where there is a way back.
    private func save(_ field: GlossaryTranslationField) {
        let text = Glossary.oneLine(field.stringValue)
        guard let book, let own = book.fingerprints.first, !text.isEmpty else {
            field.stringValue = field.saved
            return
        }
        guard text != field.saved else { return }
        field.saved = text
        isSaving = true
        defer { isSaving = false }
        store.fixTerm(field.term.term, as: text, target: field.term.target, book: own, title: book.title)
        shown = store.terms(in: book.fingerprints)
    }

    private func remove(_ term: GlossaryTerm) {
        // What was typed into a box a moment ago is saved first.
        window?.makeFirstResponder(nil)
        // It may have been corrected since the row was made.
        let books = book?.fingerprints ?? [term.documentFingerprint]
        let latest = store.terms(in: books).first { $0.key == term.key && $0.target == term.target } ?? term
        removed = latest
        status.stringValue = tr("已从术语表去掉「\(latest.term)」")
        undoButton.isHidden = false
        store.removeTerm(id: latest.id)
        reload()
    }

    private func bringBack() {
        guard let term = removed else { return }
        forgetRemoved()
        store.restoreTerm(term)
        reload()
    }

    private func forgetRemoved() {
        removed = nil
        undoButton.isHidden = true
    }
}

/// The translation of one term, ready to be typed over.
private final class GlossaryTranslationField: NSTextField {
    let term: GlossaryTerm
    var saved: String

    init(_ term: GlossaryTerm) {
        self.term = term
        saved = term.translation
        super.init(frame: .zero)
        stringValue = term.translation
        font = .systemFont(ofSize: 13)
        usesSingleLineMode = true
        setAccessibilityLabel(tr("\(term.term) 的译法"))
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }
}

private final class GlossaryListView: NSView {
    override var isFlipped: Bool { true }
}
