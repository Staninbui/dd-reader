import AppKit

/// Non-modal queue inspector & management window (F16).
/// Displays persisted send tasks independently of the current F14 target selection,
/// including retained `.sending`/`.unconfirmed` tasks whose local notes were deleted.
@MainActor
final class NotionSendQueueWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    private static let rowID = NSUserInterfaceItemIdentifier("DDReaderNotionQueueTaskRow")

    let coordinator: NotionSendCoordinator

    private let bannerLabel = NSTextField(wrappingLabelWithString: "")
    private var bannerView: StatusBanner?
    private let resumeQueueButton = NSButton(title: tr("恢复队列"), target: nil, action: nil)
    private let retrySaveButton = NSButton(title: tr("重试保存队列"), target: nil, action: nil)
    private let reconcileAllButton = NSButton(title: tr("核对待确认"), target: nil, action: nil)
    private let tableView = NSTableView()
    var tableViewForTest: NSTableView { tableView }
    private let scrollView = NSScrollView()
    private let emptyLabel = NSTextField(labelWithString: tr("暂无 Notion 发送任务"))

    private var tasks: [NotionSendTask] = []

    init(coordinator: NotionSendCoordinator) {
        self.coordinator = coordinator
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 740, height: 520),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = tr("Notion 发送队列")
        win.backgroundColor = Theme.chrome
        win.isReleasedWhenClosed = false
        win.minSize = NSSize(width: 600, height: 380)
        super.init(window: win)
        buildUI()
        coordinator.addObserver { [weak self] in
            self?.reload()
        }
        reload()
    }

    required init?(coder: NSCoder) { fatalError("Programmatic window controller") }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        window?.makeKeyAndOrderFront(sender)
        reload()
    }

    private func buildUI() {
        guard let content = window?.contentView else { return }

        let heading = NSTextField(labelWithString: tr("Notion 发送队列与核对状态"))
        heading.font = .systemFont(ofSize: 14, weight: .semibold)

        bannerLabel.font = .systemFont(ofSize: 12)
        bannerLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        resumeQueueButton.controlSize = .small
        resumeQueueButton.bezelStyle = .rounded
        resumeQueueButton.target = self
        resumeQueueButton.action = #selector(resumeQueueClicked)
        resumeQueueButton.setAccessibilityLabel(tr("恢复发送队列"))

        reconcileAllButton.controlSize = .small
        reconcileAllButton.bezelStyle = .rounded
        reconcileAllButton.target = self
        reconcileAllButton.action = #selector(reconcileAllClicked)
        reconcileAllButton.setAccessibilityLabel(tr("核对待确认任务"))

        retrySaveButton.controlSize = .small
        retrySaveButton.bezelStyle = .rounded
        retrySaveButton.target = self
        retrySaveButton.action = #selector(retrySaveClicked)
        retrySaveButton.setAccessibilityLabel(tr("重试保存发送队列"))

        let bannerRow = NSStackView(views: [bannerLabel, NSView(), retrySaveButton, reconcileAllButton, resumeQueueButton])
        bannerRow.orientation = .horizontal
        bannerRow.alignment = .centerY
        bannerRow.spacing = 8
        let banner = StatusBanner(content: bannerRow)

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("queueTask"))
        col.resizingMask = .autoresizingMask
        tableView.addTableColumn(col)
        tableView.headerView = nil
        tableView.backgroundColor = .clear
        tableView.selectionHighlightStyle = .none
        tableView.intercellSpacing = NSSize(width: 0, height: 6)
        tableView.dataSource = self
        tableView.delegate = self
        tableView.setAccessibilityLabel(tr("发送队列任务列表"))

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.setContentHuggingPriority(.defaultLow, for: .vertical)

        emptyLabel.font = .systemFont(ofSize: 12.5)
        emptyLabel.textColor = Theme.textSecondary
        emptyLabel.alignment = .center
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false

        tableView.backgroundColor = .clear
        let root = NSStackView(views: [heading, banner, scrollWell(scrollView)])
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 8
        root.translatesAutoresizingMaskIntoConstraints = false
        for v in root.arrangedSubviews {
            v.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
        }
        content.addSubview(root)
        content.addSubview(emptyLabel)
        self.bannerView = banner
        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            root.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
            root.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            root.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            scrollView.heightAnchor.constraint(greaterThanOrEqualToConstant: 240),
            emptyLabel.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor)
        ])
    }

    func reload() {
        tasks = coordinator.queueStore.tasks.sorted { lhs, rhs in
            if lhs.status.isActiveOrUnreconciled != rhs.status.isActiveOrUnreconciled {
                return lhs.status.isActiveOrUnreconciled
            }
            return lhs.updatedAt > rhs.updatedAt
        }

        let onlineText = coordinator.networkMonitor.isReachable ? tr("网络在线") : tr("离线")
        if let saveErr = coordinator.queueStore.lastSaveError {
            if coordinator.queueStore.hasUnpersistedPostSendState {
                bannerLabel.stringValue = tr("队列保存失败（已阻止自动重发，防重复写入）：\(saveErr)")
            } else {
                bannerLabel.stringValue = tr("队列保存失败：\(saveErr)")
            }
            setBannerStyle(symbol: "exclamationmark.triangle.fill", color: Theme.statusRed)
            retrySaveButton.isHidden = false
            resumeQueueButton.isHidden = true
        } else if let issue = coordinator.queueStore.lastLoadIssue {
            bannerLabel.stringValue = issue.message
            setBannerStyle(symbol: "exclamationmark.triangle.fill", color: Theme.statusRed)
            retrySaveButton.isHidden = true
            resumeQueueButton.isHidden = true
        } else if let pause = coordinator.queueStore.pauseReason {
            bannerLabel.stringValue = tr("队列已暂停：\(pause.message)")
            setBannerStyle(symbol: "exclamationmark.triangle.fill", color: Theme.statusRed)
            retrySaveButton.isHidden = true
            resumeQueueButton.isHidden = false
            resumeQueueButton.isEnabled = (coordinator.connection.state == .connected)
        } else if let rl = coordinator.activeRateLimitUntil {
            let df = DateFormatter()
            df.dateFormat = "HH:mm:ss"
            let pendingCount = tasks.filter { $0.status == .pending }.count
            bannerLabel.stringValue = tr("Notion 限流冷却中（\(df.string(from: rl)) 前全队列暂停请求，待发送 \(pendingCount) 条）")
            setBannerStyle(symbol: "clock.fill", color: Theme.statusOrange)
            retrySaveButton.isHidden = true
            resumeQueueButton.isHidden = true
        } else if !coordinator.networkMonitor.isReachable {
            bannerLabel.stringValue = tr("\(onlineText) · 有 \(tasks.filter { $0.status == .pending }.count) 条待发送任务，联网恢复后将按顺序自动发送。")
            setBannerStyle(symbol: "clock.fill", color: Theme.statusOrange)
            retrySaveButton.isHidden = true
            resumeQueueButton.isHidden = true
        } else {
            let pendingCount = tasks.filter { $0.status == .pending }.count
            let unconfCount = tasks.filter { $0.status == .unconfirmed }.count
            bannerLabel.stringValue = tr("\(onlineText) · 待发送 \(pendingCount) 条 · 待确认 \(unconfCount) 条")
            setBannerStyle(symbol: "checkmark.circle.fill", color: Theme.statusGreen)
            retrySaveButton.isHidden = true
            resumeQueueButton.isHidden = true
        }

        let hasUnconfirmed = tasks.contains { $0.status == .unconfirmed && $0.localIDPropertyID != nil }
        reconcileAllButton.isHidden = !hasUnconfirmed
        reconcileAllButton.isEnabled = hasUnconfirmed
            && coordinator.networkMonitor.isReachable
            && coordinator.activeRateLimitUntil == nil
            && !coordinator.queueStore.hasUnpersistedPostSendState

        emptyLabel.isHidden = !tasks.isEmpty
        tableView.reloadData()
    }

    private func setBannerStyle(symbol: String, color: NSColor) {
        bannerView?.show(symbol: symbol, color: color)
    }

    @objc private func retrySaveClicked() {
        _ = coordinator.retryPersistQueue()
        reload()
    }

    @objc private func resumeQueueClicked() {
        Task { @MainActor [weak self] in
            await self?.coordinator.resumeQueueAfterReconnect()
            self?.reload()
        }
    }

    @objc private func reconcileAllClicked() {
        Task { @MainActor [weak self] in
            await self?.coordinator.processQueueIfNeeded()
            self?.reload()
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        tasks.count
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard tasks.indices.contains(row) else { return 84 }
        let t = tasks[row]
        var h: CGFloat = 76
        if t.lastError != nil || t.reconcileBlockedReason != nil { h += 18 }
        return h
    }

    func rowTargetSummaryForTest(at row: Int) -> String? {
        (tableView(tableView, viewFor: nil, row: row) as? QueueTaskRowView)?.targetTextForTest
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard tasks.indices.contains(row) else { return nil }
        let task = tasks[row]
        let cell: QueueTaskRowView
        if let reused = tableView.makeView(withIdentifier: Self.rowID, owner: self) as? QueueTaskRowView {
            cell = reused
        } else {
            cell = QueueTaskRowView()
            cell.identifier = Self.rowID
        }
        let note = coordinator.noteStore.notes.first(where: { $0.id == task.noteID })
        let noteTitle: String
        if let note {
            noteTitle = tr("「\(note.source.normalizedQuote)」")
        } else if task.noteDeletedLocally {
            noteTitle = tr("（本地笔记已删除 · Local ID: \(task.noteID.uuidString.prefix(8))…）")
        } else {
            noteTitle = tr("（笔记 ID: \(task.noteID.uuidString.prefix(8))…）")
        }
        cell.configure(
            task: task,
            noteSummary: noteTitle,
            isInFlight: coordinator.inFlightTaskIDs.contains(task.id),
            onCancel: { [weak self] id in
                Task { @MainActor [weak self] in
                    await self?.coordinator.cancelTask(taskID: id)
                    self?.reload()
                }
            },
            onRetry: { [weak self] id in
                Task { @MainActor [weak self] in
                    await self?.coordinator.retryTask(taskID: id)
                    self?.reload()
                }
            },
            onReconcile: { [weak self] id in
                Task { @MainActor [weak self] in
                    await self?.coordinator.reconcileTask(taskID: id)
                    self?.reload()
                }
            },
            onConfirmSent: { [weak self] id in
                self?.coordinator.confirmUnconfirmedAsSent(taskID: id)
                self?.reload()
            },
            onConfirmUnsentRetry: { [weak self] id in
                Task { @MainActor [weak self] in
                    await self?.coordinator.confirmUnconfirmedAsUnsentAndRetry(taskID: id)
                    self?.reload()
                }
            },
            onOpenInNotion: { [weak self] t in
                _ = self?.coordinator.openTaskInNotion(t)
            }
        )
        return cell
    }
}

private final class QueueTaskRowView: NSTableCellView {
    private let card = SurfaceView(fill: Theme.cardSurface, stroke: Theme.cardBorder, radius: 10)
    private let statusPill = SurfaceView(radius: 9)
    private let titleLabel = NSTextField(labelWithString: "")
    private let targetLabel = NSTextField(labelWithString: "")
    private let statusLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")

    private let cancelButton = NSButton(title: tr("取消"), target: nil, action: nil)
    private let retryButton = NSButton(title: tr("手动重试"), target: nil, action: nil)
    private let reconcileButton = NSButton(title: tr("核对远端"), target: nil, action: nil)
    private let confirmSentButton = NSButton(title: tr("确认已发送"), target: nil, action: nil)
    private let confirmUnsentRetryButton = NSButton(title: tr("确认未发送并重试"), target: nil, action: nil)
    private let openNotionButton = NSButton(title: tr("在 Notion 中查看"), target: nil, action: nil)

    private var task: NotionSendTask?
    var targetTextForTest: String { targetLabel.stringValue }
    private var onCancel: ((UUID) -> Void)?
    private var onRetry: ((UUID) -> Void)?
    private var onReconcile: ((UUID) -> Void)?
    private var onConfirmSent: ((UUID) -> Void)?
    private var onConfirmUnsentRetry: ((UUID) -> Void)?
    private var onOpenInNotion: ((NotionSendTask) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        card.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = .systemFont(ofSize: 12, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingTail
        targetLabel.font = .systemFont(ofSize: 11)
        targetLabel.textColor = Theme.textSecondary
        targetLabel.lineBreakMode = .byTruncatingMiddle
        statusLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        detailLabel.font = .systemFont(ofSize: 11)
        detailLabel.textColor = Theme.textSecondary
        detailLabel.lineBreakMode = .byTruncatingTail

        for (btn, sel) in [
            (cancelButton, #selector(cancelClicked)),
            (retryButton, #selector(retryClicked)),
            (reconcileButton, #selector(reconcileClicked)),
            (confirmSentButton, #selector(confirmSentClicked)),
            (confirmUnsentRetryButton, #selector(confirmUnsentRetryClicked)),
            (openNotionButton, #selector(openNotionClicked))
        ] {
            btn.controlSize = .small
            btn.bezelStyle = .rounded
            btn.target = self
            btn.action = sel
        }

        statusPill.embed(statusLabel, insets: NSEdgeInsets(top: 2, left: 7, bottom: 2, right: 7))
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let topRow = NSStackView(views: [titleLabel, NSView(), statusPill])
        topRow.orientation = .horizontal
        topRow.alignment = .centerY
        topRow.spacing = 8

        let actionsRow = NSStackView(views: [
            cancelButton, retryButton, reconcileButton,
            confirmSentButton, confirmUnsentRetryButton, openNotionButton, NSView()
        ])
        actionsRow.orientation = .horizontal
        actionsRow.alignment = .centerY
        actionsRow.spacing = 6

        let stack = NSStackView(views: [topRow, targetLabel, detailLabel, actionsRow])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 3
        stack.translatesAutoresizingMaskIntoConstraints = false
        for v in [topRow, targetLabel, detailLabel, actionsRow] {
            v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        card.addSubview(stack)
        addSubview(card)
        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: topAnchor, constant: 1),
            card.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1),
            card.leadingAnchor.constraint(equalTo: leadingAnchor),
            card.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 7),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -7),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10)
        ])
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    func configure(task: NotionSendTask,
                   noteSummary: String,
                   isInFlight: Bool,
                   onCancel: @escaping (UUID) -> Void,
                   onRetry: @escaping (UUID) -> Void,
                   onReconcile: @escaping (UUID) -> Void,
                   onConfirmSent: @escaping (UUID) -> Void,
                   onConfirmUnsentRetry: @escaping (UUID) -> Void,
                   onOpenInNotion: @escaping (NotionSendTask) -> Void) {
        self.task = task
        self.onCancel = onCancel
        self.onRetry = onRetry
        self.onReconcile = onReconcile
        self.onConfirmSent = onConfirmSent
        self.onConfirmUnsentRetry = onConfirmUnsentRetry
        self.onOpenInNotion = onOpenInNotion

        titleLabel.stringValue = noteSummary
        let lidInfo = task.localIDPropertyID != nil ? tr("已映射 Local ID") : tr("未映射 Local ID")
        targetLabel.stringValue = tr("绑定目标：\(task.targetTitle) (ID: \(task.targetDataSourceID)) · 尝试 \(task.attemptCount) 次 · \(lidInfo)")

        var statusText = task.status.displayText
        if let nextAt = task.nextAttemptAt, task.status == .pending || task.status == .unconfirmed {
            let df = DateFormatter()
            df.dateFormat = "HH:mm:ss"
            statusText += tr("（下次：\(df.string(from: nextAt))）")
        }
        statusLabel.stringValue = statusText
        let color: NSColor = switch task.status {
        case .pending, .sending: Theme.statusBlue
        case .sent: Theme.statusGreen
        case .needsAction: Theme.statusOrange
        case .unconfirmed: Theme.statusRed
        case .cancelled: Theme.textSecondary
        }
        statusLabel.textColor = color
        statusPill.fill = color.withAlphaComponent(0.12)

        let detail = task.reconcileBlockedReason ?? task.lastError ?? task.remotePageID.map { tr("远端页面 ID：\($0)") } ?? ""
        detailLabel.isHidden = detail.isEmpty
        detailLabel.stringValue = detail

        cancelButton.isHidden = !(task.status == .pending || task.status == .sending || task.status == .needsAction || task.status == .unconfirmed)
        retryButton.isHidden = (task.status != .needsAction)
        reconcileButton.isHidden = !(task.status == .unconfirmed && task.localIDPropertyID != nil)
        reconcileButton.isEnabled = !isInFlight
        confirmSentButton.isHidden = (task.status != .unconfirmed)
        confirmUnsentRetryButton.isHidden = (task.status != .unconfirmed)
        let validURL = NotionURLValidator.validatedNotionHTTPSURL(task.remotePageURL) != nil
        openNotionButton.isHidden = !(task.status == .sent && validURL)
    }

    @objc private func cancelClicked() { if let id = task?.id { onCancel?(id) } }
    @objc private func retryClicked() { if let id = task?.id { onRetry?(id) } }
    @objc private func reconcileClicked() { if let id = task?.id { onReconcile?(id) } }
    @objc private func confirmSentClicked() { if let id = task?.id { onConfirmSent?(id) } }
    @objc private func confirmUnsentRetryClicked() { if let id = task?.id { onConfirmUnsentRetry?(id) } }
    @objc private func openNotionClicked() { if let task { onOpenInNotion?(task) } }
}
