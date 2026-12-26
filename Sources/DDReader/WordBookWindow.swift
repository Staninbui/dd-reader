import AppKit

/// 生词本 (⇧⌘B): every word that was looked up, with its meaning and the sentence it stood in, to
/// search, hear, go back to and clear out.
@MainActor
final class WordBookWindowController: NSWindowController, NSSearchFieldDelegate {
    /// How many words are laid out at a time.
    static let part = 50

    private let store: VocabularyStore
    private let dictionary: OfflineDictionary?
    private let languages: TranslationLanguages
    private let speaker: any Pronouncing
    private let marks: WordMarkChoice
    /// Turns to the page the word was read on. False when the book is gone.
    var onShow: ((WordContext) -> Bool)?
    /// Exports the words of a book, or all of them, as Anki cards.
    var onExport: ((WordBook.Book?) -> Void)?
    /// The book that is open, marked in the menu of books.
    var openBook: (() -> String?)?

    let searchField = NSSearchField()
    let bookMenu = NSPopUpButton()
    let orderMenu = NSPopUpButton()
    let marksBox = NSButton(checkboxWithTitle: tr("在书里用淡淡的点线标出这些词"), target: nil, action: nil)
    let list = NSStackView()
    private let scroll = NSScrollView()
    private let status = NSTextField(labelWithString: "")
    private let exportButton = NSButton(title: tr("导出到 Anki…"), target: nil, action: nil)
    private lazy var undoButton = AssistantPill.make(tr("撤销")) { [weak self] in self?.bringBack() }

    private var book: String?
    private var order = WordBook.Order.recent
    private var limit = WordBookWindowController.part
    private var opened: Set<String> = []
    private var removed: VocabularyEntry?

    init(store: VocabularyStore, dictionary: OfflineDictionary? = OfflineDictionary.shared, languages: TranslationLanguages = .shared,
         speaker: any Pronouncing = Pronunciation(), marks: WordMarkChoice = .shared) {
        self.store = store
        self.dictionary = dictionary
        self.languages = languages
        self.speaker = speaker
        self.marks = marks
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 640),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = tr("生词本")
        window.backgroundColor = Theme.chrome
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 420, height: 360)
        super.init(window: window)
        build()
        store.addObserver { [weak self] in
            // Closed, it is made again when it opens.
            guard let self, self.window?.isVisible == true else { return }
            self.reload()
        }
        marks.addObserver { [weak self] in self?.showMarks() }
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("Programmatic window controller") }

    override func showWindow(_ sender: Any?) {
        if window?.isVisible != true {
            limit = Self.part
            forgetRemoved()
        }
        super.showWindow(sender)
        reload()
        window?.makeKeyAndOrderFront(sender)
    }

    private func build() {
        guard let content = window?.contentView else { return }
        let caption = AssistantStyle.label(tr("查到释义的单词和短语自动记在这里，连同所在的句子，只存在这台 Mac 上。想背下来，可以导出到 Anki。"),
                                           font: .systemFont(ofSize: 11.5))
        marksBox.font = .systemFont(ofSize: 12)
        marksBox.target = self
        marksBox.action = #selector(switchMarks)
        showMarks()
        searchField.placeholderString = tr("搜索单词、释义或例句")
        searchField.setAccessibilityLabel(tr("搜索单词、释义或例句"))
        searchField.delegate = self
        for menu in [bookMenu, orderMenu] {
            menu.target = self
            menu.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        bookMenu.action = #selector(chooseBook)
        bookMenu.setAccessibilityLabel(tr("哪本书的词"))
        orderMenu.action = #selector(chooseOrder)
        orderMenu.setAccessibilityLabel(tr("排列顺序"))
        for order in WordBook.Order.allCases {
            orderMenu.addItem(withTitle: order.title)
            orderMenu.lastItem?.representedObject = order.rawValue
        }
        let choices = NSStackView(views: [bookMenu, orderMenu])
        choices.orientation = .horizontal
        choices.distribution = .fillEqually

        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 8
        list.translatesAutoresizingMaskIntoConstraints = false
        let holder = WordBookListView()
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
        exportButton.target = self
        exportButton.action = #selector(exportCards)
        exportButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        let bottom = NSStackView(views: [status, undoButton, NSView(), exportButton])
        bottom.orientation = .horizontal
        bottom.distribution = .fill

        let column = fullWidthStack([caption, marksBox, searchField, choices, well, bottom], spacing: 10)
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

    func reload() {
        let entries = store.entries
        listBooks(entries)
        let found = WordBook.shown(entries, book: book, matching: searchField.stringValue, order: order)
        list.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for entry in found.prefix(limit) { add(row(entry)) }
        if found.count > limit {
            let next = min(Self.part * 4, found.count - limit)
            // Left-aligned in the list, so that it keeps its own width.
            list.addArrangedSubview(AssistantPill.make(tr("再显示 \(next) 个")) { [weak self] in
                self?.limit += Self.part * 4
                self?.reload()
            })
        }
        if entries.isEmpty {
            add(AssistantStyle.label(tr("还没有生词。在书里双击一个单词，查到释义后就会出现在这里。"), font: .systemFont(ofSize: 13)))
        } else if found.isEmpty {
            add(AssistantStyle.label(tr("没有找到"), font: .systemFont(ofSize: 13)))
        }
        exportButton.isEnabled = !entries.isEmpty
        if removed == nil { status.stringValue = entries.isEmpty ? "" : tr("\(found.count) 个词") }
    }

    private func add(_ view: NSView) {
        list.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
    }

    private func listBooks(_ entries: [VocabularyEntry]) {
        let books = WordBook.books(in: entries)
        if let book, !books.contains(where: { $0.fingerprint == book }) { self.book = nil }
        let open = openBook?()
        let menu = NSMenu()
        menu.addItem(withTitle: tr("全部书"), action: nil, keyEquivalent: "")
        for book in books {
            // Titles are not unique, and a pop-up button drops the second of two equal ones.
            let title = book.fingerprint == open ? tr("\(book.title)（正在读）") : book.title
            let item = NSMenuItem(title: title + "  " + String(book.count), action: nil, keyEquivalent: "")
            item.representedObject = book.fingerprint
            menu.addItem(item)
        }
        bookMenu.menu = menu
        bookMenu.selectItem(at: menu.items.firstIndex { $0.representedObject as? String == book } ?? 0)
    }

    private func row(_ entry: VocabularyEntry) -> NSView {
        let key = entry.key
        let meaning = WordBook.meaning(of: entry, dictionary: dictionary, target: languages.target)
        let term = NSTextField(labelWithString: entry.term)
        term.font = .systemFont(ofSize: 15, weight: .semibold)
        term.isSelectable = true
        let sound = NSTextField(labelWithString: meaning.sound)
        sound.font = .systemFont(ofSize: 12)
        sound.textColor = Theme.textSecondary
        for label in [term, sound] { label.lineBreakMode = .byTruncatingTail }
        term.setContentCompressionResistancePriority(.init(300), for: .horizontal)
        sound.setContentCompressionResistancePriority(.init(240), for: .horizontal)
        var head: [NSView] = [term, sound, NSView()]
        if let voice = speaker.voices(for: LanguageDetector.detect(entry.term)).first {
            let say = WordSpeaker(symbol: "speaker.wave.2.fill", label: tr("发音"))
            say.onPress = { [weak self] in self?.speaker.speak(entry.term, language: voice) }
            head.append(say)
        }
        let top = NSStackView(views: head)
        top.orientation = .horizontal
        top.distribution = .fill
        top.spacing = 6

        var views: [NSView] = [top]
        if !meaning.lines.isEmpty {
            views.append(AssistantStyle.label(meaning.lines.joined(separator: "\n"), color: .labelColor, font: .systemFont(ofSize: 13)))
        }
        var facts: [String] = []
        if meaning.commonness > 0 { facts.append(tr("常用度 \(OfflineAnswer.stars(meaning.commonness))")) }
        if entry.lookupCount > 1 { facts.append(tr("查过 \(entry.lookupCount) 次")) }
        if !facts.isEmpty { views.append(AssistantStyle.label(facts.joined(separator: " · "))) }

        let isOpen = opened.contains(key)
        let contexts = WordBook.contexts(of: entry, in: book)
        for context in isOpen ? contexts : Array(contexts.prefix(1)) { views += sentence(context, term: entry.term) }
        if isOpen {
            let whole = AssistantStyle.label("")
            whole.attributedStringValue = DefinitionLayout.attributed(entry.definition, size: 12)
            // Without this a click on selectable text drops its fonts.
            whole.allowsEditingTextAttributes = true
            whole.isSelectable = true
            views += [whole, AssistantStyle.label(entry.definitionSource)]
        }

        var buttons: [NSView] = []
        if let context = contexts.first {
            buttons.append(AssistantPill.make(tr("回到原文")) { [weak self] in self?.show(context) })
        }
        buttons.append(AssistantPill.make(isOpen ? tr("收起") : tr("全部释义"), tint: Theme.textSecondary) { [weak self] in
            guard let self else { return }
            if self.opened.remove(key) == nil { self.opened.insert(key) }
            self.reload()
        })
        buttons.append(AssistantPill.make(tr("去掉"), tint: Theme.statusRed) { [weak self] in self?.remove(entry) })
        let bottom = NSStackView(views: buttons + [NSView()])
        bottom.orientation = .horizontal
        bottom.spacing = 6
        views.append(bottom)
        return CardView(fullWidthStack(views, spacing: 5), inset: 9)
    }

    /// The sentence with the word in bold, and the book and page under it.
    private func sentence(_ context: WordContext, term: String) -> [NSView] {
        let place = AssistantStyle.label(context.bookTitle + " · " + context.pageDisplay)
        guard !context.sentence.isEmpty else { return [place] }
        let text = NSMutableAttributedString(attributedString: AssistantStyle.plain(context.sentence, font: .systemFont(ofSize: 12.5),
                                                                                   color: Theme.textSecondary))
        for word in [context.surface, term] where !word.isEmpty {
            let range = (context.sentence as NSString).range(of: word, options: .caseInsensitive)
            guard range.location != NSNotFound else { continue }
            text.addAttributes([.font: NSFont.systemFont(ofSize: 12.5, weight: .semibold), .foregroundColor: NSColor.labelColor], range: range)
            break
        }
        let label = AssistantStyle.label("")
        label.attributedStringValue = text
        return [label, place]
    }

    // MARK: Doing things

    private func showMarks() { marksBox.state = marks.isOn ? .on : .off }

    @objc private func switchMarks() { marks.setOn(marksBox.state == .on) }

    func controlTextDidChange(_ notification: Notification) {
        guard notification.object as? NSSearchField === searchField else { return }
        startOver()
    }

    /// Another search, book or order starts at the top again.
    private func startOver() {
        limit = Self.part
        forgetRemoved()
        reload()
        scroll.documentView?.scroll(.zero)
    }

    @objc private func chooseBook() {
        book = bookMenu.selectedItem?.representedObject as? String
        startOver()
    }

    @objc private func chooseOrder() {
        order = (orderMenu.selectedItem?.representedObject as? String).flatMap(WordBook.Order.init(rawValue:)) ?? .recent
        startOver()
    }

    @objc private func exportCards() {
        onExport?(WordBook.books(in: store.entries).first { $0.fingerprint == book })
    }

    private func show(_ context: WordContext) {
        guard onShow?(context) == false else { return }
        forgetRemoved()
        status.stringValue = tr("书库里找不到《\(context.bookTitle)》")
    }

    private func remove(_ entry: VocabularyEntry) {
        store.remove(key: entry.key)
        removed = entry
        status.stringValue = tr("已去掉「\(entry.term)」")
        undoButton.isHidden = false
        reload()
    }

    private func bringBack() {
        guard let entry = removed else { return }
        forgetRemoved()
        store.restore(entry)
        reload()
    }

    private func forgetRemoved() {
        removed = nil
        undoButton.isHidden = true
    }
}

private final class WordBookListView: NSView {
    override var isFlipped: Bool { true }
}

/// The loudspeaker beside a word.
@MainActor
private final class WordSpeaker: NSView {
    var onPress: (() -> Void)?

    init(symbol: String, label: String) {
        super.init(frame: .zero)
        let button = IconButton(symbol: symbol, label: label, target: self, action: #selector(press))
        button.translatesAutoresizingMaskIntoConstraints = false
        addSubview(button)
        NSLayoutConstraint.activate([
            button.topAnchor.constraint(equalTo: topAnchor), button.bottomAnchor.constraint(equalTo: bottomAnchor),
            button.leadingAnchor.constraint(equalTo: leadingAnchor), button.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    @objc private func press() { onPress?() }
}
