import AppKit

/// The DD助手 tab: the conversation about the open book, with a box at the bottom that stays put.
@MainActor
final class AssistantPanel: NSView {
    let session: AssistantSession
    /// Asks the reader to allow a cloud service for the assistant.
    var onAskConsent: (() -> Void)?
    var onOpenMemory: (() -> Void)?
    var onReveal: ((UUID) -> Void)?
    /// Gives the keyboard back to the page.
    var onLeave: (() -> Void)?
    var onNotice: ((String) -> Void)?
    /// Something waits for the reader, or no longer does.
    var onWaiting: ((Int) -> Void)?

    private let heading = NSTextField(labelWithString: "")
    private let historyButton = IconButton(symbol: "clock.arrow.circlepath", label: "以前的对话")
    private let newButton = IconButton(symbol: "square.and.pencil", label: "新对话")
    private let memoryButton = IconButton(symbol: "person.text.rectangle", label: "关于你的记忆")
    private let scroll = NSScrollView()
    private let list = AssistantFlippedView()
    private let stack = NSStackView()
    private let notice = NSStackView()
    private let chips = NSStackView()
    let input = AssistantInputView()
    private let inputScroll = NSScrollView()
    private let sendLabel = NSTextField(labelWithString: "")
    private let sendButton = PillButton(title: "发送", target: nil, action: nil)
    private lazy var inputHeight = inputScroll.heightAnchor.constraint(equalToConstant: 34)

    /// What a message view was built from, to rebuild only what changed.
    private struct Shown: Equatable {
        let message: AssistantMessage
        let undoable: Set<UUID>
        let last: Bool
        let pageCount: Int
    }
    private var rows: [UUID: (shown: Shown, view: NSView)] = [:]
    private var order: [UUID] = []
    private var editing: Set<UUID> = []
    private var liveRow: AssistantLiveRow?
    private var chipsKey = ""
    private var noticeKey = ""
    private var refreshQueued = false
    private var renderQueued = false
    private var measuredWidth: CGFloat = 0

    static let quickPage = "这一页讲什么"
    static let quickSimpler = "讲简单点"
    static let quickNote = "帮我记一笔"

    init(session: AssistantSession) {
        self.session = session
        super.init(frame: NSRect(x: 0, y: 0, width: 320, height: 500))
        build()
        session.onChange = { [weak self] change in
            switch change {
            case .all: self?.render()
            case .streaming: self?.showStreaming()
            }
        }
        render()
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    // MARK: Layout

    private func build() {
        heading.font = .systemFont(ofSize: 11.5, weight: .medium)
        heading.textColor = Theme.textSecondary
        heading.lineBreakMode = .byTruncatingTail
        heading.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for (button, action) in [(historyButton, #selector(showHistory)), (newButton, #selector(startNew)),
                                 (memoryButton, #selector(openMemory))] {
            button.target = self
            button.action = action
        }
        let top = NSStackView(views: [heading, memoryButton, historyButton, newButton])
        top.orientation = .horizontal
        top.distribution = .fill
        top.spacing = 6
        heading.setContentHuggingPriority(.defaultLow, for: .horizontal)

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        list.translatesAutoresizingMaskIntoConstraints = false
        list.addSubview(stack)
        scroll.documentView = list
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        scroll.setContentCompressionResistancePriority(.defaultLow, for: .vertical)

        notice.orientation = .vertical
        notice.alignment = .leading
        notice.spacing = 6
        notice.isHidden = true
        chips.orientation = .horizontal
        chips.spacing = 5

        input.font = AssistantStyle.body
        input.textColor = .labelColor
        input.drawsBackground = false
        input.isRichText = false
        input.allowsUndo = true
        input.isAutomaticQuoteSubstitutionEnabled = false
        input.isAutomaticDashSubstitutionEnabled = false
        input.textContainerInset = NSSize(width: 5, height: 7)
        input.isVerticallyResizable = true
        input.isHorizontallyResizable = false
        input.autoresizingMask = [.width]
        input.minSize = .zero
        input.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        input.textContainer?.widthTracksTextView = true
        input.setAccessibilityLabel("对DD助手说")
        input.onSubmit = { [weak self] in self?.submit() }
        input.onCancel = { [weak self] in self?.onLeave?() }
        input.onEdit = { [weak self] in self?.typed() }
        inputScroll.documentView = input
        inputScroll.hasVerticalScroller = true
        inputScroll.autohidesScrollers = true
        inputScroll.scrollerStyle = .overlay
        let well = scrollWell(inputScroll)
        inputHeight.isActive = true

        sendLabel.font = .systemFont(ofSize: 10.5)
        sendLabel.textColor = Theme.textSecondary
        sendLabel.lineBreakMode = .byTruncatingTail
        sendLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // The words take the spare width; the button keeps its size however wide the sidebar is.
        sendLabel.setContentHuggingPriority(.init(1), for: .horizontal)
        sendButton.setContentHuggingPriority(.required, for: .horizontal)
        sendButton.controlSize = .small
        sendButton.prominent = true
        sendButton.restyle()
        sendButton.target = self
        sendButton.action = #selector(sendOrStop)
        let bottom = NSStackView(views: [sendLabel, sendButton])
        bottom.orientation = .horizontal
        bottom.distribution = .fill
        bottom.spacing = 8

        let column = fullWidthStack([top, scroll, notice, chips, well, bottom], spacing: 7)
        column.translatesAutoresizingMaskIntoConstraints = false
        column.distribution = .fill
        addSubview(column)
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            column.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
            column.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            column.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            list.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            list.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            list.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            stack.topAnchor.constraint(equalTo: list.topAnchor, constant: 2),
            stack.leadingAnchor.constraint(equalTo: list.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: list.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: list.bottomAnchor, constant: -8)
        ])
    }

    /// Nothing is drawn while the panel is put away, so it catches up when it comes back.
    override func viewDidUnhide() {
        super.viewDidUnhide()
        render()
    }

    override func layout() {
        super.layout()
        guard abs(bounds.width - measuredWidth) > 0.5 else { return }
        measuredWidth = bounds.width
        fitInput()
    }

    // MARK: Rendering

    /// The page or the selection changed. Several of these come at once, so they are drawn together.
    func pageOrSelectionChanged() {
        guard !refreshQueued else { return }
        refreshQueued = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.refreshQueued = false
                guard !self.isHiddenOrHasHiddenAncestor else { return }
                self.renderChips()
                self.renderSendLine()
            }
        }
    }

    /// Notes changed somewhere else, which can end what 撤销 on a card is able to do.
    func notesChanged() {
        guard !renderQueued else { return }
        renderQueued = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.renderQueued = false
                self?.render()
            }
        }
    }

    func render() {
        renderHeading()
        renderMessages()
        renderNotice()
        renderChips()
        renderSendLine()
        onWaiting?(session.waiting)
    }

    private func renderHeading() {
        let title = session.current?.title ?? "新对话"
        let service = session.serviceLabel
        heading.stringValue = service.isEmpty ? title : "\(title) · \(service)"
        heading.toolTip = heading.stringValue
        historyButton.isEnabled = !session.conversations.isEmpty
        newButton.isEnabled = !session.messages.isEmpty
    }

    private func renderMessages() {
        let follow = isAtBottom
        let messages = session.messages
        let pageCount = session.host?.book?.pageCount ?? 0
        let ids = messages.map(\.id)
        let grew = ids.count > order.count
        for id in order where !ids.contains(id) { rows.removeValue(forKey: id)?.view.removeFromSuperview() }
        order = ids
        liveRow?.removeFromSuperview()
        for view in stack.arrangedSubviews where view is AssistantEmptyView { view.removeFromSuperview() }
        for (index, message) in messages.enumerated() {
            let shown = Shown(message: message,
                              undoable: Set(message.actions.filter { session.canUndo($0) }.map(\.id)),
                              last: index == messages.count - 1, pageCount: pageCount)
            if let row = rows[message.id] {
                if row.shown == shown { continue }
                row.view.removeFromSuperview()
            }
            let view = messageView(message, last: shown.last, pageCount: pageCount)
            rows[message.id] = (shown, view)
            insert(view, at: min(index, stack.arrangedSubviews.count))
        }
        if messages.isEmpty, !session.busy { insert(emptyView(), at: 0) }
        if session.busy {
            let row = liveRow ?? AssistantLiveRow()
            liveRow = row
            row.show(text: session.draft, activity: session.activity, pageCount: pageCount)
            insert(row, at: stack.arrangedSubviews.count)
        } else {
            liveRow = nil
        }
        if follow || grew { scrollToBottom() }
    }

    private func insert(_ view: NSView, at index: Int) {
        stack.insertArrangedSubview(view, at: index)
        view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    private func showStreaming() {
        let follow = isAtBottom
        liveRow?.show(text: session.draft, activity: session.activity, pageCount: session.host?.book?.pageCount ?? 0)
        if follow { scrollToBottom() }
    }

    private var isAtBottom: Bool {
        scroll.contentView.bounds.maxY >= list.frame.height - 40
    }

    private func scrollToBottom() {
        // After the new rows have their height.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.window != nil else { return }
                self.layoutSubtreeIfNeeded()
                let clip = self.scroll.contentView
                let bottom = max(0, self.list.frame.height - clip.bounds.height)
                clip.scroll(to: NSPoint(x: 0, y: bottom))
                self.scroll.reflectScrolledClipView(clip)
            }
        }
    }

    private func emptyView() -> NSView {
        let view = AssistantEmptyView()
        let words = AssistantStyle.label("问这本书里的任何一处，回答会标出页码。也可以让我替你记笔记、导出笔记，写之前都会先给你看。",
                                         font: .systemFont(ofSize: 12.5))
        let quick: [NSView] = [Self.quickPage, Self.quickSimpler, Self.quickNote].map { title in
            AssistantPill.make(title) { [weak self] in self?.quick(title) }
        }
        let column = NSStackView(views: [words] + quick)
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 8
        column.setCustomSpacing(14, after: words)
        words.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        view.embed(column, insets: NSEdgeInsets(top: 18, left: 2, bottom: 4, right: 2))
        return view
    }

    private func quick(_ title: String) {
        let hasSelection = session.activeSelection != nil
        switch title {
        case Self.quickNote:
            input.string = "记一笔："
            input.didChangeText()
            focus()
        case Self.quickSimpler:
            ask(hasSelection ? "把选中的这段讲简单点，像讲给第一次接触的人听" : "把这一页讲简单点，像讲给第一次接触的人听")
        default:
            ask("这一页讲什么？")
        }
    }

    // MARK: Messages

    private func messageView(_ message: AssistantMessage, last: Bool, pageCount: Int) -> NSView {
        message.role == .user ? questionView(message) : replyView(message, last: last, pageCount: pageCount)
    }

    private func questionView(_ message: AssistantMessage) -> NSView {
        var rows: [NSView] = []
        if let quote = message.source?.rawQuote {
            rows.append(AssistantStyle.label("选中：“\(AssistantCardView.short(quote, 60))”"))
        }
        let text = FlowTextView.make(label: "你说")
        text.show(AssistantStyle.plain(message.text))
        rows.append(text)
        let bubble = SurfaceView(fill: Theme.statusBlue.withAlphaComponent(0.10), radius: 10)
        bubble.embed(fullWidthStack(rows, spacing: 3), insets: NSEdgeInsets(top: 7, left: 10, bottom: 7, right: 10))
        // Room on the left tells the reader's words from the replies.
        let row = NSView()
        bubble.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(bubble)
        NSLayoutConstraint.activate([
            bubble.topAnchor.constraint(equalTo: row.topAnchor),
            bubble.bottomAnchor.constraint(equalTo: row.bottomAnchor),
            bubble.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            bubble.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 28)
        ])
        return row
    }

    private func replyView(_ message: AssistantMessage, last: Bool, pageCount: Int) -> NSView {
        var rows: [NSView] = []
        let id = message.id
        if !message.steps.isEmpty { rows.append(AssistantStyle.label(message.steps.joined(separator: " · "))) }
        if !message.text.isEmpty {
            let text = FlowTextView.make(label: "DD助手说")
            text.show(AssistantStyle.reply(message.text, pageCount: pageCount))
            text.onMark = { [weak self] mark in self?.follow(mark, from: id) }
            rows.append(text)
        }
        if message.stopped { rows.append(AssistantStyle.label("已停下")) }
        if !message.unverified.isEmpty {
            let quotes = message.unverified.prefix(3).map { "“\(AssistantCardView.short($0, 40))”" }.joined(separator: "、")
            rows.append(AssistantStyle.label("这句在标出的那页原文里没找到，引用前请核对：\(quotes)", color: Theme.statusOrange))
        }
        if let problem = message.problem { rows.append(AssistantStyle.label(problem, color: Theme.statusOrange, font: .systemFont(ofSize: 12))) }
        if !message.memories.isEmpty {
            rows.append(AssistantStyle.label("带上了你的记忆：" + message.memories.map { AssistantCardView.short($0, 24) }.joined(separator: "、")))
        }
        for action in message.actions {
            rows.append(AssistantCardView(
                action: action, session: session, editing: editing.contains(action.id),
                onEditing: { [weak self] on in
                    if on { self?.editing.insert(action.id) } else { self?.editing.remove(action.id) }
                },
                onPreview: { [weak self] target in self?.preview(target) },
                onReveal: { [weak self] file in self?.onReveal?(file) }))
        }
        if !message.text.isEmpty { rows.append(replyButtons(message, last: last)) }
        if rows.isEmpty { rows.append(AssistantStyle.label("没有回答")) }
        return fullWidthStack(rows, spacing: 7)
    }

    private func replyButtons(_ message: AssistantMessage, last: Bool) -> NSView {
        let id = message.id
        var views: [NSView] = [
            AssistantPill.make("存为笔记", tint: Theme.textSecondary) { [weak self] in self?.session.proposeNote(from: id) }
        ]
        if last {
            views.append(AssistantPill.make(Self.quickSimpler, tint: Theme.textSecondary) { [weak self] in
                self?.ask("把刚才的回答讲简单点，举个例子")
            })
        }
        views.append(AssistantPill.make("复制", tint: Theme.textSecondary) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(AssistantMarkup.plain(message.text), forType: .string)
        })
        let row = NSStackView(views: views + [NSView()])
        row.orientation = .horizontal
        row.distribution = .fill
        row.spacing = 5
        return row
    }

    private func follow(_ mark: AssistantMark, from message: UUID) {
        switch mark {
        case let .page(page): session.open(page: page, from: message)
        case let .note(short):
            if let words = session.openNote(short) { onNotice?(words) }
        }
    }

    private func preview(_ target: AssistantExportTarget) {
        let content = session.host?.exportPreview(target) ?? ""
        let alert = NSAlert()
        alert.messageText = target.title
        alert.informativeText = "文件里会是下面的内容。还没有写。"
        let view = NSTextView.scrollableTextView()
        view.frame = NSRect(x: 0, y: 0, width: 520, height: 320)
        view.borderType = .bezelBorder
        if let text = view.documentView as? NSTextView {
            text.isEditable = false
            text.font = .monospacedSystemFont(ofSize: 11.5, weight: .regular)
            text.string = content.isEmpty ? "（没有内容）" : content
        }
        alert.accessoryView = view
        alert.addButton(withTitle: "好")
        if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }

    // MARK: Bottom

    private func renderNotice() {
        let key: String
        switch session.availability {
        case .ready: key = session.toolsUnavailable ? "tools" : ""
        case .noBook: key = "book"
        case .needsSetup: key = "setup"
        case .needsConsent: key = "consent" + session.serviceLabel
        }
        guard key != noticeKey || notice.arrangedSubviews.isEmpty != key.isEmpty else { return }
        noticeKey = key
        notice.arrangedSubviews.forEach { $0.removeFromSuperview() }
        notice.isHidden = key.isEmpty
        var rows: [NSView] = []
        switch session.availability {
        case .ready:
            if session.toolsUnavailable {
                rows = [AssistantStyle.label("这个模型不会自己动手，所以搜不了全书，也不会自己写卡片。回答下面的「存为笔记」和「记一笔：…」照样能用。")]
            }
        case .noBook:
            rows = [AssistantStyle.label("打开一本书就能聊。")]
        case .needsSetup:
            rows = [AssistantStyle.label("还没有设置模型。选本机模型不收费，书也不出这台 Mac；也可以填云端服务。没有模型时，「记一笔：…」照样能用。"),
                    AssistantPill.make("设置模型…") { NSApp.sendAction(Selector(("openAISettings:")), to: nil, from: nil) }]
        case .needsConsent:
            rows = [AssistantStyle.label("你设置的是云端服务（\(session.serviceLabel)）。DD助手要把书里的内容发过去才能回答，先看看会发什么，再决定开不开。"),
                    AssistantPill.make("看看会发什么…") { [weak self] in self?.onAskConsent?() }]
        }
        for row in rows {
            notice.addArrangedSubview(row)
            if row is NSTextField { row.widthAnchor.constraint(equalTo: notice.widthAnchor).isActive = true }
        }
    }

    private func renderChips() {
        let book = session.host?.book
        let selected = session.host?.selection
        let key = "\(book?.currentPage ?? 0)|\(selected?.rawQuote ?? "")|\(session.usesPage)\(session.usesBook)\(session.usesNotes)\(session.usesSelection)"
        guard key != chipsKey else { return }
        chipsKey = key
        chips.arrangedSubviews.forEach { $0.removeFromSuperview() }
        chips.isHidden = book == nil
        guard let book else { return }
        let session = self.session
        var views: [NSView] = [
            AssistantChip.make("第 \(book.currentPage) 页", on: session.usesPage, tip: "把眼前这一页的文字一起给模型") { session.usesPage = $0 },
            AssistantChip.make("整篇", on: session.usesBook, tip: "让DD助手在这本书里搜和读别的页") { session.usesBook = $0 },
            AssistantChip.make("我的笔记", on: session.usesNotes, tip: "让DD助手翻你的笔记") { session.usesNotes = $0 }
        ]
        if let quote = selected?.rawQuote {
            let chip = AssistantChip.make("选中：\(AssistantCardView.short(quote, 8))", on: session.usesSelection,
                                          tip: "把选中的文字一起给模型") { session.usesSelection = $0 }
            chip.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            views.append(chip)
        }
        for view in views { chips.addArrangedSubview(view) }
    }

    private func renderSendLine() {
        let line = session.busy ? "" : session.sendLine(for: input.string)
        sendLabel.stringValue = line
        sendLabel.toolTip = line
        sendButton.title = session.busy ? "停下" : "发送"
        sendButton.isEnabled = session.busy || !input.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func typed() {
        fitInput()
        renderSendLine()
    }

    private func fitInput() {
        guard let height = inputScroll.wrappedTextHeight() else { return }
        inputHeight.constant = min(max(34, height), 130)
    }

    // MARK: Actions

    func focus() {
        window?.makeFirstResponder(input)
        input.setSelectedRange(NSRange(location: (input.string as NSString).length, length: 0))
    }

    @objc private func sendOrStop() {
        if session.busy { session.stop() } else { submit() }
    }

    private func submit() {
        guard !session.busy, session.send(input.string) else { return }
        input.string = ""
        input.didChangeText()
    }

    /// Sends a ready-made question without touching what is typed in the box. With no model
    /// ready the words go into the box instead, next to the notice that says what is missing.
    func ask(_ text: String) {
        guard !session.busy else { return }
        if !session.send(text) {
            input.string = text
            input.didChangeText()
            focus()
        }
    }

    @objc private func startNew() {
        session.startNew()
        focus()
    }

    @objc private func openMemory() { onOpenMemory?() }

    @objc private func showHistory() {
        let menu = NSMenu(title: "以前的对话")
        let day = DateFormatter()
        day.locale = Locale(identifier: "zh_CN")
        day.setLocalizedDateFormatFromTemplate("MMMdHHmm")
        for talk in session.conversations where !talk.messages.isEmpty {
            let item = menu.addItem(withTitle: "\(talk.title)　\(day.string(from: talk.messages.last?.createdAt ?? talk.createdAt))",
                                    action: #selector(pickConversation(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = talk.id
            item.state = talk.id == session.current?.id ? .on : .off
        }
        if session.current != nil {
            menu.addItem(.separator())
            menu.addItem(withTitle: "删除当前这段对话…", action: #selector(deleteConversation), keyEquivalent: "").target = self
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: historyButton)
    }

    @objc private func pickConversation(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        session.select(id)
        scrollToBottom()
    }

    @objc private func deleteConversation() {
        guard let talk = session.current else { return }
        let alert = NSAlert()
        alert.messageText = "删除「\(talk.title)」？"
        alert.informativeText = "这段对话会从这台 Mac 上删掉，不能恢复。用它存下的笔记和导出的文件不受影响。"
        alert.addButton(withTitle: "删除")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        session.delete(talk.id)
    }
}

/// A document view that grows downwards.
private final class AssistantFlippedView: NSView {
    override var isFlipped: Bool { true }
}

private final class AssistantEmptyView: SurfaceView {}

/// The reply being written. Kept apart so that only its text is redrawn as words arrive.
private final class AssistantLiveRow: NSStackView {
    private let text = FlowTextView.make(label: "DD助手正在说")
    private let status = AssistantStyle.label("")

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 6
        for view in [text, status] as [NSView] {
            addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        }
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    func show(text words: String, activity: String, pageCount: Int) {
        text.isHidden = words.isEmpty
        text.show(AssistantStyle.reply(words, pageCount: pageCount))
        status.stringValue = words.isEmpty ? activity : ""
        status.isHidden = !words.isEmpty
    }
}
