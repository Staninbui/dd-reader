import AppKit

/// The DD助手 panel, beside the open book or beside the library: a page to start from, the
/// conversation, and the list of all talks, with one box to type in that serves both.
@MainActor
final class AssistantPanel: NSView {
    let session: AssistantSession
    /// Asks the reader to allow a cloud service for the assistant. True when it is allowed now.
    var onAskConsent: (() -> Bool)?
    var onOpenMemory: (() -> Void)?
    var onReveal: ((UUID) -> Void)?
    var onCaptureRegion: (() -> Void)?
    /// Gives the keyboard back to the page.
    var onLeave: (() -> Void)?
    /// Beside the library the panel has its own way to close; in the sidebar the tabs have it.
    var onClose: (() -> Void)? { didSet { closeButton.isHidden = onClose == nil } }
    /// Something waits for the reader, or no longer does.
    var onWaiting: ((Int) -> Void)?

    enum Page: Equatable { case talk, list, archive }
    private(set) var page = Page.talk

    private let backButton = IconButton(symbol: "chevron.left", label: tr("返回"))
    private let heading = NSTextField(labelWithString: "")
    private let newButton = IconButton(symbol: "square.and.pencil", label: tr("新对话"))
    private let listButton = IconButton(symbol: "magnifyingglass", label: tr("全部对话"))
    private let memoryButton = IconButton(symbol: "person.text.rectangle", label: tr("关于你的记忆"))
    private let settingsButton = IconButton(symbol: "gearshape", label: tr("模型和 key"))
    private let closeButton = IconButton(symbol: "xmark", label: tr("收起"))

    private let scroll = NSScrollView()
    private let list = AssistantFlippedView()
    private let stack = NSStackView()
    private let talks: AssistantTalkList

    private let spaceAbove = NSView()
    private let spaceBelow = NSView()
    private let greeting = NSTextField(wrappingLabelWithString: "")
    private let greetingDetail = AssistantStyle.label("", font: .systemFont(ofSize: 12))
    private let quickRow = CenteredFlow()

    private let notice = NSStackView()
    private let composer = AssistantComposerBox()
    private let chips = NSStackView()
    private let attachmentBox = NSStackView()
    let input = AssistantInputView()
    private let inputScroll = NSScrollView()
    private lazy var plusButton = IconButton(symbol: "plus", label: tr("加内容"), target: self, action: #selector(showContextMenu))
    private lazy var captureButton = IconButton(symbol: "crop", label: tr("框选提问"), target: self, action: #selector(captureRegion))
    private(set) lazy var modelButton = AssistantMenuButton.make(label: tr("模型"), target: self, action: #selector(showModelMenu))
    private lazy var rightsButton = AssistantMenuButton.make(label: tr("DD助手可以做什么"), target: self, action: #selector(showRightsMenu))
    private(set) lazy var sendButton = AssistantSendButton.make(target: self, action: #selector(sendOrStop))
    private let sendLabel = NSTextField(labelWithString: "")
    private let allTalksHolder = NSView()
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
    private var attachmentKey = ""
    private var noticeKey = ""
    private var quickKey = ""
    private var refreshQueued = false
    private var renderQueued = false
    private var measuredWidth: CGFloat = 0
    /// Too low for the greeting; the box and the list stay.
    private var low = false

    /// The card that asks for a key, while it is open.
    private(set) var keyCard: AssistantKeyCard?
    private var connecting: Task<Void, Never>?
    /// What is missing before the models of this Mac can be used is shown above the box.
    private var showsOllamaHelp = false
    private weak var modelMenu: NSMenu?
    private var flashed: (text: String, until: Date)?
    private var lastTyped = ""
    /// Default prompt auto-filled after a region capture; cleared on × if still untouched.
    private var autoFilledRegionPrompt: String?

    static var quickPage: String { tr("这一页讲什么") }
    static var quickSimpler: String { tr("讲简单点") }
    static var quickNote: String { tr("帮我记一笔") }
    static var quickNext: String { tr("接着读哪本") }
    static var quickFind: String { tr("找一本书") }
    static var quickNoted: String { tr("我记过什么") }

    init(session: AssistantSession) {
        self.session = session
        talks = AssistantTalkList(session: session)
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
        heading.font = .systemFont(ofSize: 12, weight: .semibold)
        heading.lineBreakMode = .byTruncatingTail
        heading.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        heading.setContentHuggingPriority(.init(1), for: .horizontal)
        for (button, action) in [(backButton, #selector(goBack)), (newButton, #selector(startNew)), (listButton, #selector(searchTalks)),
                                 (memoryButton, #selector(openMemory)), (settingsButton, #selector(showSettingsMenu)),
                                 (closeButton, #selector(closePanel))] {
            button.target = self
            button.action = action
        }
        closeButton.isHidden = true
        let top = NSStackView(views: [backButton, heading, newButton, listButton, memoryButton, settingsButton, closeButton])
        top.orientation = .horizontal
        top.distribution = .fill
        top.spacing = 5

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
        for view in [scroll, talks, spaceAbove, spaceBelow] as [NSView] {
            view.setContentHuggingPriority(.init(1), for: .vertical)
            view.setContentCompressionResistancePriority(.init(1), for: .vertical)
        }

        greeting.font = .systemFont(ofSize: 20, weight: .semibold)
        greeting.alignment = .center
        greeting.isSelectable = false
        greeting.maximumNumberOfLines = 2
        greeting.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        greetingDetail.alignment = .center

        notice.orientation = .vertical
        notice.alignment = .leading
        notice.spacing = 6
        notice.isHidden = true

        buildInput()
        buildComposer()

        sendLabel.font = .systemFont(ofSize: 10.5)
        sendLabel.textColor = Theme.textSecondary
        // Where it goes stands at the end, and that must not be what is cut.
        sendLabel.lineBreakMode = .byTruncatingMiddle
        sendLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let all = AssistantPill.make(tr("全部对话 ›"), tint: Theme.textSecondary) { [weak self] in self?.show(page: .list) }
        center(all, in: allTalksHolder)

        talks.onOpen = { [weak self] row in self?.open(row) }
        talks.onArchive = { [weak self] in self?.show(page: .archive) }
        talks.onCancel = { [weak self] in self?.goBack() }

        let column = fullWidthStack([top, scroll, talks, spaceAbove, greeting, greetingDetail, quickRow, notice, composer, sendLabel,
                                     allTalksHolder, spaceBelow], spacing: 7)
        column.setCustomSpacing(12, after: greetingDetail)
        column.setCustomSpacing(12, after: quickRow)
        column.setCustomSpacing(5, after: composer)
        column.translatesAutoresizingMaskIntoConstraints = false
        column.distribution = .fill
        addSubview(column)
        // The start page sits a little above the middle, like the screen of a phone.
        let balance = spaceBelow.heightAnchor.constraint(equalTo: spaceAbove.heightAnchor, multiplier: 1.35)
        balance.priority = .defaultHigh
        NSLayoutConstraint.activate([
            balance,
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

    /// Puts a view in the middle of a row of full width.
    private func center(_ view: NSView, in holder: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: holder.topAnchor),
            view.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
            view.centerXAnchor.constraint(equalTo: holder.centerXAnchor),
            view.widthAnchor.constraint(lessThanOrEqualTo: holder.widthAnchor)
        ])
    }

    private func buildInput() {
        input.font = AssistantStyle.body
        input.textColor = .labelColor
        input.drawsBackground = false
        input.isRichText = false
        input.allowsUndo = true
        input.isAutomaticQuoteSubstitutionEnabled = false
        input.isAutomaticDashSubstitutionEnabled = false
        input.textContainerInset = NSSize(width: 1, height: 5)
        input.isVerticallyResizable = true
        input.isHorizontallyResizable = false
        input.autoresizingMask = [.width]
        input.minSize = .zero
        input.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        input.textContainer?.widthTracksTextView = true
        input.placeholders = [tr("问点什么 · @ 加内容 · / 用命令"), tr("问点什么 · @ 加内容"), tr("问点什么")]
        input.setAccessibilityLabel(tr("对DD助手说"))
        input.onSubmit = { [weak self] in self?.submit() }
        input.onCancel = { [weak self] in self?.onLeave?() }
        input.onEdit = { [weak self] in self?.typed() }
        input.onFocus = { [weak self] on in self?.composer.focused = on }
        inputScroll.documentView = input
        inputScroll.drawsBackground = false
        inputScroll.borderType = .noBorder
        inputScroll.hasVerticalScroller = true
        inputScroll.autohidesScrollers = true
        inputScroll.scrollerStyle = .overlay
        inputHeight.isActive = true
    }

    private func buildComposer() {
        chips.orientation = .horizontal
        chips.spacing = 5
        attachmentBox.orientation = .vertical
        attachmentBox.alignment = .leading
        attachmentBox.spacing = 5
        attachmentBox.isHidden = true
        plusButton.setContentHuggingPriority(.required, for: .horizontal)
        captureButton.setContentHuggingPriority(.required, for: .horizontal)
        captureButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        captureButton.toolTip = tr("框选公式或图表提问 ⌥⌘J")
        // The model's name may be long: it gives way before anything else in the row does.
        modelButton.setContentCompressionResistancePriority(.init(200), for: .horizontal)
        rightsButton.setContentCompressionResistancePriority(.init(700), for: .horizontal)
        let filler = NSView()
        filler.setContentHuggingPriority(.init(1), for: .horizontal)
        filler.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        let row = NSStackView(views: [plusButton, captureButton, modelButton, rightsButton, filler, sendButton])
        row.orientation = .horizontal
        row.distribution = .fill
        row.spacing = 3
        composer.embed(fullWidthStack([chips, attachmentBox, inputScroll, row], spacing: 5), insets: NSEdgeInsets(top: 8, left: 8, bottom: 7, right: 7))
        composer.onPress = { [weak self] in self?.focus() }
    }

    /// Nothing is drawn while the panel is put away, so it catches up when it comes back.
    override func viewDidUnhide() {
        super.viewDidUnhide()
        session.models.forgetWhatIsKnownAboutKeys()
        render()
    }

    override func layout() {
        super.layout()
        if low != (bounds.height < 400) {
            low.toggle()
            // Hiding rows while they are being laid out would start the layout over.
            DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.renderPage() } }
        }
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
        renderPage()
        renderMessages()
        renderNotice()
        renderChips()
        renderComposer()
        onWaiting?(session.waiting)
    }

    /// Nothing asked yet: the greeting stands in the middle, and the box under it.
    private var isHome: Bool { page == .talk && session.messages.isEmpty && !session.busy }

    /// Shows the parts that belong to the page: start, talk or list.
    private func renderPage() {
        let home = isHome
        let listing = page != .talk
        let place = session.host?.book?.title ?? AssistantPlace.libraryTitle
        heading.stringValue = switch page {
        case .list: tr("全部对话")
        case .archive: tr("归档")
        case .talk: home ? place : session.current?.title ?? tr("新对话")
        }
        heading.toolTip = home || listing ? heading.stringValue : "\(heading.stringValue)\n\(place)"
        backButton.isHidden = home
        backButton.toolTip = listing ? tr("返回") : tr("回到开始页")
        newButton.isHidden = home || listing
        listButton.isHidden = listing
        memoryButton.isHidden = listing
        settingsButton.isHidden = listing

        talks.isHidden = !listing
        scroll.isHidden = home || listing
        for view in [spaceAbove, spaceBelow, allTalksHolder] { view.isHidden = !home }
        for view in [greeting, greetingDetail, quickRow] as [NSView] { view.isHidden = !home || low }
        for view in [composer, sendLabel] as [NSView] { view.isHidden = listing }

        let library = session.inLibrary
        greeting.stringValue = library ? tr("今天想读点什么？") : tr("想弄懂哪一处？")
        greetingDetail.stringValue = library ? tr("帮你挑书、找书，翻以前记过的笔记") : tr("回答会标出页码。写笔记和导出，动手前都先给你看")
        let key = library ? "library" : "book"
        guard key != quickKey else { return }
        quickKey = key
        let quick = library ? [Self.quickNext, Self.quickFind, Self.quickNoted] : [Self.quickPage, Self.quickSimpler, Self.quickNote]
        quickRow.items = quick.map { title in AssistantPill.make(title) { [weak self] in self?.quick(title) } }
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
        if session.busy {
            let row = liveRow ?? AssistantLiveRow()
            liveRow = row
            row.show(text: session.draft, activity: session.activity, pageCount: pageCount) { [session] in session.noteTitle($0) }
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
        liveRow?.show(text: session.draft, activity: session.activity, pageCount: session.host?.book?.pageCount ?? 0) { [session] in
            session.noteTitle($0)
        }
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

    private func quick(_ title: String) {
        let hasSelection = session.activeSelection != nil
        switch title {
        case Self.quickNote:
            fill(tr("记一笔："))
        case Self.quickSimpler:
            ask(hasSelection ? tr("把选中的这段讲简单点，像讲给第一次接触的人听") : tr("把这一页讲简单点，像讲给第一次接触的人听"))
        case Self.quickNext:
            ask(tr("我最近在读的书里，接着读哪本好？"))
        case Self.quickFind:
            fill(tr("帮我找一本讲"))
        case Self.quickNoted:
            ask(tr("我最近的笔记都记了些什么？"))
        default:
            ask(tr("这一页讲什么？"))
        }
    }

    // MARK: Messages

    private func messageView(_ message: AssistantMessage, last: Bool, pageCount: Int) -> NSView {
        message.role == .user ? questionView(message) : replyView(message, last: last, pageCount: pageCount)
    }

    private func questionView(_ message: AssistantMessage) -> NSView {
        var rows: [NSView] = []
        if let region = message.region {
            rows.append(AssistantStyle.label(tr("第 \(region.page) 页框选区域")))
            if region.fileName != nil {
                if let image = session.regionImage(for: region) {
                    rows.append(regionThumbnailView(image, maxHeight: 120))
                } else {
                    rows.append(AssistantStyle.label(tr("截图已不在")))
                }
            }
        }
        if let quote = message.source?.rawQuote {
            rows.append(AssistantStyle.label(tr("选中：“\(AssistantCardView.short(quote, 60))”")))
        }
        let text = FlowTextView.make(label: tr("你说"))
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

    private func regionThumbnailView(_ image: NSImage, maxHeight: CGFloat) -> NSView {
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        let holder = SurfaceView(fill: .white, stroke: Theme.cardBorder, radius: 6)
        holder.translatesAutoresizingMaskIntoConstraints = false
        let imageView = NSImageView(image: image)
        imageView.imageScaling = .scaleProportionallyDown
        imageView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        imageView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        imageView.setContentHuggingPriority(.defaultLow, for: .horizontal)
        imageView.wantsLayer = true
        imageView.layer?.cornerRadius = 5
        imageView.layer?.masksToBounds = true
        imageView.translatesAutoresizingMaskIntoConstraints = false
        let size = image.size
        let aspect = size.height > 0 ? max(0.1, size.width / size.height) : 1.5
        let height = min(maxHeight, max(36, size.height))
        let width = max(48, min(220, height * aspect))
        holder.embed(imageView, insets: NSEdgeInsets(top: 2, left: 2, bottom: 2, right: 2))
        container.addSubview(holder)
        let preferredWidth = imageView.widthAnchor.constraint(equalToConstant: width)
        preferredWidth.priority = .init(400)
        let preferredHeight = imageView.heightAnchor.constraint(equalToConstant: height)
        preferredHeight.priority = .init(400)
        let ratio = imageView.widthAnchor.constraint(equalTo: imageView.heightAnchor, multiplier: aspect)
        ratio.priority = .init(450)
        NSLayoutConstraint.activate([
            holder.topAnchor.constraint(equalTo: container.topAnchor),
            holder.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            holder.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            holder.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor),
            imageView.heightAnchor.constraint(lessThanOrEqualToConstant: maxHeight),
            imageView.widthAnchor.constraint(lessThanOrEqualToConstant: width),
            preferredWidth,
            preferredHeight,
            ratio
        ])
        return container
    }

    private func replyView(_ message: AssistantMessage, last: Bool, pageCount: Int) -> NSView {
        var rows: [NSView] = []
        let id = message.id
        if !message.steps.isEmpty { rows.append(AssistantStyle.label(message.steps.joined(separator: " · "))) }
        if !message.text.isEmpty {
            let text = FlowTextView.make(label: tr("DD助手说"))
            text.show(AssistantStyle.reply(message.text, pageCount: pageCount) { [session] in session.noteTitle($0) })
            text.onMark = { [weak self] mark in self?.follow(mark, from: id) }
            rows.append(text)
        }
        if message.stopped { rows.append(AssistantStyle.label(tr("已停下"))) }
        if !message.unverified.isEmpty {
            let quotes = message.unverified.prefix(3).map { "“\(AssistantCardView.short($0, 40))”" }
            rows.append(AssistantStyle.label(tr("这句在标出的那页原文里没找到，引用前请核对：\(listed(quotes))"), color: Theme.statusOrange))
        }
        if message.recognized == true {
            rows.append(AssistantStyle.label(tr("用到了从扫描页认出来的文字，可能有错字，引用前请看一眼原页")))
        }
        if let unread = message.unread {
            rows.append(AssistantStyle.label(tr("还有 \(unread) 页扫描页没认出文字，这次没查到那里。横排的页翻到那里，等认出来再问"), color: Theme.statusOrange))
        }
        if let problem = message.problem { rows.append(AssistantStyle.label(problem, color: Theme.statusOrange, font: .systemFont(ofSize: 12))) }
        if let retry = message.fallbackRegionRetry {
            var actions: [NSView] = []
            if let region = retry.region {
                let hasNearby = !region.nearbyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                let textButton = AssistantPill.make(tr("只发附近文字")) { [weak self] in
                    self?.session.retryRegionTextOnly(messageID: id)
                }
                textButton.isEnabled = hasNearby
                actions.append(textButton)
            }
            actions.append(AssistantPill.make(tr("换模型"), tint: Theme.textSecondary) { [weak self] in
                self?.showModelMenu()
            })
            let flow = CenteredFlow()
            flow.items = actions
            flow.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            rows.append(flow)
        }
        if !message.memories.isEmpty {
            rows.append(AssistantStyle.label(tr("带上了你的记忆：\(listed(message.memories.map { AssistantCardView.short($0, 24) }))")))
        }
        for action in message.actions {
            rows.append(AssistantCardView(
                action: action, session: session, editing: editing.contains(action.id),
                onEditing: { [weak self] on in
                    if on { self?.editing.insert(action.id) } else { self?.editing.remove(action.id) }
                },
                onPreview: { [weak self] target in self?.preview(target) },
                onReveal: { [weak self] file in self?.onReveal?(file) },
                onOpenBook: { [weak self] book in
                    guard let self, let words = self.session.openBook(book) else { return }
                    self.flash(words)
                }))
        }
        if !message.text.isEmpty { rows.append(replyButtons(message, last: last)) }
        if rows.isEmpty { rows.append(AssistantStyle.label(tr("没有回答"))) }
        return fullWidthStack(rows, spacing: 7)
    }

    private func replyButtons(_ message: AssistantMessage, last: Bool) -> NSView {
        let id = message.id
        var views: [NSView] = []
        // A note hangs on a page, and the library has none.
        if !session.inLibrary {
            views.append(AssistantPill.make(tr("存为笔记"), tint: Theme.textSecondary) { [weak self] in self?.session.proposeNote(from: id) })
        }
        if last {
            views.append(AssistantPill.make(Self.quickSimpler, tint: Theme.textSecondary) { [weak self] in
                self?.ask(tr("把刚才的回答讲简单点，举个例子"))
            })
        }
        views.append(AssistantPill.make(tr("复制"), tint: Theme.textSecondary) {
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
            if let words = session.openNote(short) { flash(words) }
        }
    }

    private func preview(_ target: AssistantExportTarget) {
        let content = session.host?.exportPreview(target) ?? ""
        let alert = NSAlert()
        alert.messageText = target.title
        alert.informativeText = tr("文件里会是下面的内容。还没有写。")
        let view = NSTextView.scrollableTextView()
        view.frame = NSRect(x: 0, y: 0, width: 520, height: 320)
        view.borderType = .bezelBorder
        if let text = view.documentView as? NSTextView {
            text.isEditable = false
            text.font = .monospacedSystemFont(ofSize: 11.5, weight: .regular)
            text.string = content.isEmpty ? tr("（没有内容）") : content
        }
        alert.accessoryView = view
        alert.addButton(withTitle: tr("好"))
        if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }

    // MARK: Bottom

    private func renderNotice() {
        // Found by now, so there is nothing left to help with, also when it is closed again later.
        if showsOllamaHelp, session.models.local == .ready { showsOllamaHelp = false }
        let key: String
        if keyCard != nil {
            key = "card"
        } else if showsOllamaHelp {
            key = "ollama\(session.models.local)"
        } else {
            switch session.availability {
            case .ready: key = session.toolsUnavailable && page == .talk ? "tools" : ""
            case .needsSetup: key = "setup"
            case .needsKey: key = "key" + session.serviceLabel
            case .needsConsent: key = "consent" + session.serviceLabel
            }
        }
        notice.isHidden = key.isEmpty || page != .talk
        guard key != noticeKey else { return }
        noticeKey = key
        notice.arrangedSubviews.forEach { $0.removeFromSuperview() }
        var rows: [NSView] = []
        if let keyCard {
            rows = [keyCard]
        } else if showsOllamaHelp {
            rows = ollamaHelp()
        } else {
            switch session.availability {
            case .ready:
                if session.toolsUnavailable {
                    rows = [AssistantStyle.label(tr("这个模型不会自己动手，所以搜不了全书，也不会自己写卡片。回答下面的「存为笔记」和「记一笔：…」照样能用。"))]
                }
            case .needsSetup:
                // The same five as in the menu of the model button, where they cannot be missed.
                let pills = (AssistantModels.cloud + [AssistantModels.ollama]).map { service in
                    AssistantPill.make(service.title) { [weak self] in self?.pick(service) }
                }
                rows = [AssistantStyle.label(tr("选一个模型服务就能聊："), color: .labelColor, font: .systemFont(ofSize: 12, weight: .semibold)),
                        buttonRow(Array(pills.prefix(3))), buttonRow(Array(pills.dropFirst(3))),
                        AssistantStyle.label(tr("前四个要你自己的 API key（不是会员账号），key 只存在这台 Mac 的钥匙串里。Ollama 在这台 Mac 上跑，不用 key，不收费，内容也不出去。"))]
            case .needsKey:
                rows = [AssistantStyle.label(tr("\(session.models.service?.title ?? tr("这个服务"))还没有 key，填好就能聊。")),
                        buttonRow([AssistantPill.make(tr("填 API key…"), prominent: true) { [weak self] in
                            self?.openKeyCard(self?.session.models.service)
                        }])]
            case .needsConsent:
                rows = [AssistantStyle.label(tr("你选的是云端服务（\(session.serviceLabel)）。DD助手要把书里的内容发过去才能回答，先看看会发什么，再决定开不开。")),
                        buttonRow([AssistantPill.make(tr("看看会发什么…")) { [weak self] in _ = self?.onAskConsent?() }])]
            }
        }
        for row in rows {
            notice.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: notice.widthAnchor).isActive = true
        }
    }

    private func buttonRow(_ views: [NSView]) -> NSView {
        let row = NSStackView(views: views + [NSView()])
        row.orientation = .horizontal
        row.distribution = .fill
        row.spacing = 6
        return row
    }

    private func renderChips() {
        let book = session.host?.book
        let selected = session.host?.selection
        let key = "\(book?.currentPage ?? 0)|\(selected?.rawQuote ?? "")|\(session.usesPage)\(session.usesBook)\(session.usesNotes)"
            + "\(session.usesSelection)\(session.usesLibrary)"
        guard key != chipsKey else { return }
        chipsKey = key
        chips.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let session = self.session
        var views: [NSView] = []
        if let book {
            views = [
                AssistantChip.make(tr("第 \(book.currentPage) 页"), on: session.usesPage, tip: tr("把眼前这一页的文字一起给模型")) { session.usesPage = $0 },
                AssistantChip.make(tr("整篇"), on: session.usesBook, tip: tr("让DD助手在这本书里搜和读别的页")) { session.usesBook = $0 }
            ]
        }
        if book == nil || session.usesLibrary {
            views.append(AssistantChip.make(tr("书库"), on: session.usesLibrary, tip: tr("让DD助手看书名、作者和进度，也能按这些找书")) { session.usesLibrary = $0 })
        }
        views.append(AssistantChip.make(tr("我的笔记"), on: session.usesNotes, tip: tr("让DD助手翻你的笔记、便签和文本框")) { session.usesNotes = $0 })
        if let quote = selected?.rawQuote {
            let chip = AssistantChip.make(tr("选中：\(AssistantCardView.short(quote, 8))"), on: session.usesSelection,
                                          tip: tr("把选中的文字一起给模型")) { session.usesSelection = $0 }
            chip.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            views.append(chip)
        }
        for view in views { chips.addArrangedSubview(view) }
    }

    private func renderComposer() {
        let model = session.models.model ?? ""
        modelButton.title = model.isEmpty ? tr("选模型") : model
        modelButton.look = model.isEmpty ? .calling : .framed
        modelButton.toolTip = model.isEmpty ? tr("选一个模型") : tr("模型：\(session.serviceLabel)")
        captureButton.isEnabled = !session.inLibrary
        rightsButton.title = session.readOnly ? tr("只读") : tr("先问我")
        rightsButton.toolTip = session.readOnly ? tr("只回答和查找，不写任何东西") : tr("写、改、删和导出之前，都先给你看")
        if let modelMenu { refill(modelMenu) }
        renderAttachment()
        renderSendLine()
    }

    private func renderAttachment() {
        guard let pending = session.pendingRegion else {
            attachmentBox.isHidden = true
            if !attachmentKey.isEmpty {
                attachmentKey = ""
                attachmentBox.arrangedSubviews.forEach { $0.removeFromSuperview() }
            }
            return
        }
        let capability = session.pendingRegionVisionCapability
        let modelName = session.models.model ?? ""
        let hasText = !pending.nearbyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let key = "\(pending.id.uuidString)|\(pending.includeImage)|\(capability)|\(modelName)|\(hasText)"
        attachmentBox.isHidden = false
        guard key != attachmentKey else { return }
        attachmentKey = key
        attachmentBox.arrangedSubviews.forEach { $0.removeFromSuperview() }

        let card = SurfaceView(fill: Theme.cardSurface, stroke: Theme.cardBorder, radius: 8)
        let thumb = NSImageView()
        thumb.image = NSImage(data: pending.imageData)
        thumb.imageScaling = .scaleProportionallyDown
        thumb.wantsLayer = true
        thumb.layer?.cornerRadius = 4
        thumb.layer?.masksToBounds = true
        thumb.layer?.backgroundColor = NSColor.white.cgColor
        thumb.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            thumb.widthAnchor.constraint(equalToConstant: 44),
            thumb.heightAnchor.constraint(equalToConstant: 36)
        ])

        let title = AssistantStyle.label(tr("第 \(pending.page) 页框选区域"), color: .labelColor, font: .systemFont(ofSize: 11.5, weight: .medium))
        title.lineBreakMode = .byTruncatingTail
        let detailText = pending.includeImage
            ? "\(pending.pixelWidth)×\(pending.pixelHeight)"
            : tr("仅文字")
        let detail = AssistantStyle.label(detailText, color: pending.includeImage ? Theme.textSecondary : Theme.statusBlue, font: .systemFont(ofSize: 10.5))
        let meta = NSStackView(views: [title, detail])
        meta.orientation = .vertical
        meta.alignment = .leading
        meta.spacing = 1
        meta.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let remove = IconButton(symbol: "xmark", label: tr("移除截图"), target: self, action: #selector(removePendingRegion))
        remove.setContentHuggingPriority(.required, for: .horizontal)
        remove.setContentCompressionResistancePriority(.required, for: .horizontal)

        let cardRow = NSStackView(views: [thumb, meta, NSView(), remove])
        cardRow.orientation = .horizontal
        cardRow.alignment = .centerY
        cardRow.spacing = 7
        card.embed(cardRow, insets: NSEdgeInsets(top: 5, left: 6, bottom: 5, right: 6))
        attachmentBox.addArrangedSubview(card)
        card.widthAnchor.constraint(equalTo: attachmentBox.widthAnchor).isActive = true

        if pending.includeImage && capability == .unsupported {
            let warn = AssistantStyle.label(
                tr("当前模型（\(modelName)）不支持看图，不能发送截图。"),
                color: Theme.statusOrange,
                font: .systemFont(ofSize: 11.5)
            )
            attachmentBox.addArrangedSubview(warn)
            warn.widthAnchor.constraint(equalTo: attachmentBox.widthAnchor).isActive = true

            if !hasText {
                let emptyHint = AssistantStyle.label(
                    tr("框选区域附近没有可提取的文字，请换用能看图的模型。"),
                    color: Theme.statusOrange,
                    font: .systemFont(ofSize: 11)
                )
                attachmentBox.addArrangedSubview(emptyHint)
                emptyHint.widthAnchor.constraint(equalTo: attachmentBox.widthAnchor).isActive = true
            }

            let textOnlyButton = AssistantPill.make(tr("只发附近文字")) { [weak self] in
                self?.session.useRegionTextOnly()
            }
            textOnlyButton.isEnabled = hasText
            let changeModelButton = AssistantPill.make(tr("换模型"), tint: Theme.textSecondary) { [weak self] in
                self?.showModelMenu()
            }
            let flow = CenteredFlow()
            flow.items = [textOnlyButton, changeModelButton]
            flow.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            attachmentBox.addArrangedSubview(flow)
            flow.widthAnchor.constraint(equalTo: attachmentBox.widthAnchor).isActive = true
        }
    }

    private func renderSendLine() {
        let flash = flashed.flatMap { $0.until > Date() ? $0.text : nil }
        let line = flash ?? (session.busy ? "" : session.sendLine(for: input.string))
        // An empty line keeps its height, so the box does not move while an answer comes in.
        sendLabel.stringValue = line.isEmpty ? " " : line
        sendLabel.textColor = flash == nil ? Theme.textSecondary : .labelColor
        sendLabel.toolTip = line
        sendButton.show(busy: session.busy,
                        enabled: session.busy || !input.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    /// A short word under the box, for a few seconds.
    func flash(_ text: String) {
        flashed = (text, Date().addingTimeInterval(5))
        renderSendLine()
        DispatchQueue.main.asyncAfter(deadline: .now() + 5.1) { [weak self] in
            MainActor.assumeIsolated { self?.renderSendLine() }
        }
    }

    private func typed() {
        if input.string != autoFilledRegionPrompt { autoFilledRegionPrompt = nil }
        fitInput()
        renderSendLine()
        let text = input.string
        let grew = text.count == lastTyped.count + 1 && !input.hasMarkedText() && window?.firstResponder === input
        lastTyped = text
        guard grew, input.selectedRange().location == (text as NSString).length else { return }
        if text == "/" {
            DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.showCommandMenu() } }
        } else if text.hasSuffix("@"), text.dropLast().last.map({ !$0.isLetter && !$0.isNumber || !$0.isASCII }) ?? true {
            DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.showContextMenu() } }
        }
    }

    private func fitInput() {
        guard let height = inputScroll.wrappedTextHeight() else { return }
        inputHeight.constant = min(max(28, height), 130)
    }

    // MARK: Menus of the box

    private func pop(_ menu: NSMenu, from view: NSView) {
        menu.autoenablesItems = false
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.isFlipped ? view.bounds.maxY + 4 : -4), in: view)
    }

    private func words(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    /// The @ or / that opened a menu goes once something was picked from it.
    private func dropTrigger(_ mark: Character) {
        guard input.string.last == mark else { return }
        input.string.removeLast()
        input.didChangeText()
    }

    /// ＋ and @: what goes along with a question.
    func contextMenu() -> NSMenu {
        let session = self.session
        let menu = NSMenu()
        func add(_ title: String, _ on: Bool, enabled: Bool = true, _ set: @escaping (Bool) -> Void) {
            let item = LibraryMenuItem(title, on: on) { [weak self] in
                self?.dropTrigger("@")
                set(!on)
            }
            item.isEnabled = enabled
            menu.addItem(item)
        }
        menu.addItem(.sectionHeader(title: tr("一起给模型看的")))
        if let book = session.host?.book {
            add(tr("眼前这一页（第 \(book.currentPage) 页）"), session.usesPage) { session.usesPage = $0 }
            add(tr("整篇：需要时搜和读别的页"), session.usesBook) { session.usesBook = $0 }
            let selected = session.host?.selection != nil
            add(selected ? tr("选中的文字") : tr("选中的文字（现在没有选）"), session.usesSelection && selected, enabled: selected) { session.usesSelection = $0 }
        }
        add(tr("书库：书名、作者和进度"), session.usesLibrary) { session.usesLibrary = $0 }
        add(tr("我的笔记"), session.usesNotes) { session.usesNotes = $0 }
        menu.addItem(.separator())
        let capture = LibraryMenuItem(tr("框选页面区域…")) { [weak self] in
            self?.dropTrigger("@")
            self?.onCaptureRegion?()
        }
        capture.isEnabled = !session.inLibrary
        menu.addItem(capture)
        return menu
    }

    @objc private func showContextMenu() { pop(contextMenu(), from: plusButton) }

    @objc private func captureRegion() {
        onCaptureRegion?()
    }

    @objc private func removePendingRegion() {
        let shouldClearDefault = autoFilledRegionPrompt != nil && input.string == autoFilledRegionPrompt
        autoFilledRegionPrompt = nil
        if shouldClearDefault {
            input.string = ""
            input.didChangeText()
        }
        session.clearPendingRegion()
    }

    func prepareForCapturedRegion() {
        show(page: .talk)
        if input.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let prompt = tr("请解释框选的公式或图表")
            autoFilledRegionPrompt = prompt
            input.string = prompt
            input.didChangeText()
            fitInput()
            renderSendLine()
        } else if input.string != autoFilledRegionPrompt {
            autoFilledRegionPrompt = nil
        }
        focus()
    }

    /// `/`: things to ask for without typing them out.
    func commandMenu() -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ run: @escaping (AssistantPanel) -> Void) {
            menu.addItem(LibraryMenuItem(title) { [weak self] in
                guard let self else { return }
                self.dropTrigger("/")
                run(self)
            })
        }
        if session.inLibrary {
            for title in [Self.quickNext, Self.quickFind, Self.quickNoted] { add(title) { $0.quick(title) } }
        } else {
            for title in [Self.quickPage, Self.quickSimpler] { add(title) { $0.quick(title) } }
            menu.addItem(.separator())
            add(tr("记一笔：存下你的原话")) { $0.fill(tr("记一笔：")) }
            for target in AssistantExportTarget.allCases { add(target.title) { $0.session.proposeExport(target) } }
        }
        menu.addItem(.separator())
        add(tr("记住：关于你的一件事")) { $0.fill(tr("记住：")) }
        add(tr("新对话")) { $0.startNew() }
        return menu
    }

    private func showCommandMenu() { pop(commandMenu(), from: plusButton) }

    @objc private func showRightsMenu() {
        let session = self.session
        let menu = NSMenu()
        menu.addItem(LibraryMenuItem(tr("先问我：写、改、删和导出之前都给你看"), on: !session.readOnly) { session.readOnly = false })
        menu.addItem(LibraryMenuItem(tr("只读：只回答和查找，什么都不写"), on: session.readOnly) { session.readOnly = true })
        pop(menu, from: rightsButton)
    }

    // MARK: The model

    @objc private func showModelMenu() {
        let menu = NSMenu()
        menu.autoenablesItems = false
        refill(menu)
        modelMenu = menu
        session.models.refresh()
        pop(menu, from: modelButton)
        modelMenu = nil
    }

    /// Lists arrive while the menu is open. It is changed only when it would say something else.
    private func refill(_ menu: NSMenu) {
        func titles(_ menu: NSMenu) -> [String] { menu.items.flatMap { [$0.title] + ($0.submenu.map(titles) ?? []) } }
        let fresh = makeModelMenu()
        guard titles(fresh) != titles(menu) else { return }
        let items = fresh.items
        fresh.removeAllItems()
        menu.removeAllItems()
        for item in items { menu.addItem(item) }
    }

    func makeModelMenu() -> NSMenu {
        let models = session.models
        let menu = NSMenu()
        menu.autoenablesItems = false
        let current = models.service
        if let current, let model = models.model {
            menu.addItem(.sectionHeader(title: current.title))
            if models.servesAll { menu.addItem(words(tr("问 AI、DD助手和精灵都用它"))) }
            let listing = models.listing(current)
            var names = [model]
            if case let .ready(all) = listing { names = all.contains(model) ? all : [model] + all }
            if names.count <= 12 {
                add(names, of: current, to: menu)
            } else {
                add([model], of: current, to: menu)
                let more = menu.addItem(withTitle: tr("全部 \(names.count) 个模型"), action: nil, keyEquivalent: "")
                let list = NSMenu()
                add(names, of: current, to: list)
                more.submenu = list
            }
            switch listing {
            case .loading: menu.addItem(words(tr("正在读取模型列表…")))
            case let .failed(problem): menu.addItem(words(problem))
            case nil where !current.isLocal && !session.cloudAllowed: menu.addItem(words(tr("打开联网后能看到全部模型")))
            default: break
            }
            if AssistantModels.same(current.baseURL, AssistantModels.ollama.baseURL), let missing = Self.ollamaNote(models.local) {
                menu.addItem(LibraryMenuItem("\(current.title) · \(missing)") { [weak self] in self?.pick(current) })
            }
            menu.addItem(.separator())
        }
        menu.addItem(.sectionHeader(title: current == nil ? tr("选一个服务") : tr("换服务")))
        for service in models.services where !(current.map { AssistantModels.same($0.baseURL, service.baseURL) } ?? false) {
            let isOllama = AssistantModels.same(service.baseURL, AssistantModels.ollama.baseURL)
            if isOllama, let missing = Self.ollamaNote(models.local) {
                menu.addItem(LibraryMenuItem("\(service.title) · \(missing)") { [weak self] in self?.pick(service) })
            } else if !models.hasKey(service.baseURL) {
                menu.addItem(LibraryMenuItem(tr("\(service.title) · 填 key…")) { [weak self] in self?.openKeyCard(service) })
            } else if case let .ready(names) = models.listing(service), !names.isEmpty {
                let item = menu.addItem(withTitle: service.title, action: nil, keyEquivalent: "")
                let list = NSMenu()
                add(names, of: service, to: list)
                item.submenu = list
            } else {
                menu.addItem(LibraryMenuItem(service.title) { [weak self] in self?.use(service) })
            }
        }
        menu.addItem(.separator())
        if let current, !current.isLocal {
            menu.addItem(LibraryMenuItem(tr("换 \(current.title) 的 key…")) { [weak self] in self?.openKeyCard(current) })
        }
        if let base = models.baseURL, let model = models.model, !models.servesAll {
            menu.addItem(LibraryMenuItem(tr("问 AI 和精灵也用 \(model)")) { models.choose(base, model) })
        }
        menu.addItem(LibraryMenuItem(tr("AI 设置…")) { Self.openAISettings() })
        return menu
    }

    private func add(_ names: [String], of service: AssistantModels.Service, to menu: NSMenu) {
        let models = session.models
        let here = models.baseURL.map { AssistantModels.same($0, service.baseURL) } ?? false
        menu.autoenablesItems = false
        for group in AssistantModels.groups(names) {
            var into = menu
            if !group.vendor.isEmpty {
                let item = menu.addItem(withTitle: group.vendor, action: nil, keyEquivalent: "")
                into = NSMenu()
                into.autoenablesItems = false
                item.submenu = into
            }
            for name in group.models {
                into.addItem(LibraryMenuItem(name, on: here && name == models.model) { models.choose(service.baseURL, name) })
            }
        }
    }

    /// What stands behind Ollama's name while it cannot be used.
    private static func ollamaNote(_ state: AssistantModels.LocalState) -> String? {
        switch state {
        case .ready: nil
        case .searching: tr("正在找…")
        case .noModels: tr("还没有模型…")
        case .closed: tr("没有打开…")
        case .missing: tr("还没装…")
        }
    }

    /// Takes a service: its models when it is set up, otherwise the way to set it up.
    private func pick(_ service: AssistantModels.Service) {
        if AssistantModels.same(service.baseURL, AssistantModels.ollama.baseURL) {
            useOllama()
        } else if session.models.hasKey(service.baseURL) {
            use(service)
        } else {
            openKeyCard(service)
        }
    }

    private static func openAISettings() {
        NSApp.sendAction(Selector(("openAISettings:")), to: nil, from: nil)
    }

    /// A service whose models are not known yet: asks for them, then takes the sensible one or lets
    /// the reader pick.
    private func use(_ service: AssistantModels.Service) {
        if !service.isLocal, !session.cloudAllowed, onAskConsent?() != true { return }
        flash(tr("正在读取 \(service.title) 的模型…"))
        Task { [weak self] in
            guard let models = self?.session.models else { return }
            await models.list(service)
            guard let self else { return }
            switch models.listing(service) {
            case let .ready(names):
                if let name = AssistantModels.firstChoice(service, among: names) {
                    models.choose(service.baseURL, name)
                    self.flash(tr("换成了 \(name)"))
                } else {
                    self.pickModel(of: service, names)
                }
            case let .failed(problem):
                self.flash(problem)
            default:
                break
            }
        }
    }

    private func pickModel(of service: AssistantModels.Service, _ names: [String]) {
        guard window != nil, !names.isEmpty else { return }
        let menu = NSMenu()
        menu.addItem(.sectionHeader(title: tr("\(service.title)：选一个模型")))
        add(names, of: service, to: menu)
        pop(menu, from: modelButton)
    }

    /// Looks for Ollama and takes a model from it, or shows what is missing.
    private func useOllama(quietly: Bool = false) {
        if keyCard != nil { closeKeyCard() }
        show(page: .talk)
        if !quietly { flash(tr("正在找这台 Mac 上的 Ollama…")) }
        Task { [weak self] in
            guard let models = self?.session.models else { return }
            await models.findLocal()
            guard let self else { return }
            if models.local == .ready {
                self.showsOllamaHelp = false
                self.renderNotice()
                self.use(AssistantModels.ollama)
            } else {
                self.showsOllamaHelp = true
                self.flashed = nil
                self.renderSendLine()
                self.renderNotice()
            }
        }
    }

    private func ollamaHelp() -> [NSView] {
        let words: String
        var buttons: [NSView] = []
        let app = session.models.findOllamaApp()
        switch session.models.local {
        case .ready, .searching:
            words = tr("正在找这台 Mac 上的 Ollama…")
        case .missing:
            words = tr("这台 Mac 上还没装 Ollama。它是免费的，模型在你自己的 Mac 上跑，内容不出去。装好、打开、下载一个模型，再回来点「再找一次」。")
            buttons.append(AssistantPill.make(tr("去 ollama.com 下载"), prominent: true) { Self.visit("https://ollama.com/download") })
        case .closed:
            if let app, app.pathExtension == "app" {
                words = tr("Ollama 装好了，但没有打开。")
                buttons.append(AssistantPill.make(tr("打开 Ollama"), prominent: true) { [weak self] in self?.launchOllama(app) })
            } else {
                words = tr("Ollama 装好了，但没有运行。在「终端」里运行 ollama serve，再点「再找一次」。")
            }
        case .noModels:
            words = tr("Ollama 开着，但还没有模型。在 Ollama 里下载一个，标着「tools」的才会自己查书、写笔记卡片。下载好再点「再找一次」。")
            buttons.append(AssistantPill.make(tr("看看有哪些模型"), prominent: true) { Self.visit("https://ollama.com/search?c=tools") })
        }
        buttons.append(AssistantPill.make(tr("再找一次")) { [weak self] in self?.useOllama() })
        buttons.append(AssistantPill.make(tr("取消"), tint: Theme.textSecondary) { [weak self] in
            self?.showsOllamaHelp = false
            self?.renderNotice()
        })
        return [AssistantStyle.label(words), buttonRow(buttons)]
    }

    private static func visit(_ address: String) {
        if let url = URL(string: address) { NSWorkspace.shared.open(url) }
    }

    /// Opens the app the reader installed and waits a little for it to answer.
    private func launchOllama(_ app: URL) {
        flash(tr("正在打开 Ollama…"))
        let settings = NSWorkspace.OpenConfiguration()
        settings.activates = false
        NSWorkspace.shared.openApplication(at: app, configuration: settings)
        Task { [weak self] in
            for _ in 0..<10 {
                try? await Task.sleep(for: .seconds(1))
                guard let self, self.showsOllamaHelp else { return }
                await self.session.models.findLocal()
                if self.session.models.local != .closed { break }
            }
            self?.useOllama(quietly: true)
        }
    }

    /// Opens the card for a key, at a service when one is given.
    func openKeyCard(_ service: AssistantModels.Service?) {
        show(page: .talk)
        connecting?.cancel()
        showsOllamaHelp = false
        let card = AssistantKeyCard(service: service, onConnect: { [weak self] in self?.connect($0, key: $1) }, onOther: { [weak self] in
            self?.closeKeyCard()
            Self.openAISettings()
        }, onClose: { [weak self] in self?.closeKeyCard() })
        keyCard = card
        noticeKey = ""
        renderNotice()
        window?.makeFirstResponder(card.keyField)
    }

    private func closeKeyCard() {
        connecting?.cancel()
        connecting = nil
        keyCard = nil
        renderNotice()
        focus()
    }

    private func connect(_ service: AssistantModels.Service, key: String) {
        guard let card = keyCard else { return }
        if !session.cloudAllowed, onAskConsent?() != true {
            card.show(problem: tr("没有打开联网，key 没有保存。"))
            return
        }
        connecting = Task { [weak self] in
            guard let models = self?.session.models else { return }
            let outcome = await models.connect(service, key: key)
            guard let self, !Task.isCancelled, self.keyCard === card else { return }
            switch outcome {
            case .ready:
                self.closeKeyCard()
                self.flash(tr("接好了，现在用的是 \(models.model ?? "")，点它可以换。"))
            case .pickModel:
                self.closeKeyCard()
                if case let .ready(names) = models.listing(service) { self.pickModel(of: service, names) }
            case let .failed(problem):
                card.show(problem: problem)
            }
        }
    }

    // MARK: Actions

    func focus() {
        guard page == .talk else { return }
        window?.makeFirstResponder(input)
        input.setSelectedRange(NSRange(location: (input.string as NSString).length, length: 0))
    }

    @objc private func sendOrStop() {
        if session.busy { session.stop() } else { submit() }
    }

    private func submit() {
        guard !session.busy, session.send(input.string) else { return }
        autoFilledRegionPrompt = nil
        input.string = ""
        input.didChangeText()
    }

    /// Puts the beginning of a sentence in the box for the reader to go on with.
    private func fill(_ text: String) {
        autoFilledRegionPrompt = nil
        input.string = text
        input.didChangeText()
        focus()
    }

    /// Sends a ready-made question without touching what is typed in the box. With no model
    /// ready the words go into the box instead, next to the notice that says what is missing.
    func ask(_ text: String) {
        guard !session.busy else { return }
        if !session.send(text) { fill(text) }
    }

    func show(page next: Page) {
        guard page != next || next != .talk else { return }
        page = next
        if next != .talk { talks.show(archived: next == .archive) }
        render()
    }

    @objc private func goBack() {
        switch page {
        case .archive:
            show(page: .list)
        case .list:
            show(page: .talk)
            focus()
        case .talk:
            startNew()
        }
    }

    @objc private func startNew() {
        session.startNew()
        show(page: .talk)
        focus()
    }

    @objc private func searchTalks() {
        show(page: .list)
        window?.makeFirstResponder(talks.search)
    }

    private func open(_ row: AssistantTalkRow) {
        if let problem = session.open(row) {
            let alert = NSAlert()
            alert.messageText = tr("打不开这段对话")
            alert.informativeText = problem
            if let window { alert.beginSheetModal(for: window) }
            return
        }
        show(page: .talk)
        scrollToBottom()
        focus()
    }

    @objc private func openMemory() { onOpenMemory?() }

    @objc private func closePanel() { onClose?() }

    @objc private func showSettingsMenu() {
        let menu = NSMenu()
        menu.addItem(LibraryMenuItem(tr("填 API key…")) { [weak self] in self?.openKeyCard(self?.session.models.service) })
        menu.addItem(LibraryMenuItem(tr("用本机的 Ollama")) { [weak self] in self?.useOllama() })
        menu.addItem(LibraryMenuItem(tr("AI 设置…")) { Self.openAISettings() })
        menu.addItem(.separator())
        menu.addItem(LibraryMenuItem(tr("关于你的记忆…")) { [weak self] in self?.onOpenMemory?() })
        pop(menu, from: settingsButton)
    }
}

/// A document view that grows downwards.
final class AssistantFlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// The reply being written. Kept apart so that only its text is redrawn as words arrive.
private final class AssistantLiveRow: NSStackView {
    private let text = FlowTextView.make(label: tr("DD助手正在说"))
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

    func show(text words: String, activity: String, pageCount: Int, noteTitle: (String) -> String?) {
        text.isHidden = words.isEmpty
        text.show(AssistantStyle.reply(words, pageCount: pageCount, noteTitle: noteTitle))
        status.stringValue = words.isEmpty ? activity : ""
        status.isHidden = !words.isEmpty
    }
}
