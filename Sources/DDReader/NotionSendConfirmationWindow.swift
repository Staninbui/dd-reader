import AppKit

/// Non-modal confirmation panel for sending a single note to a Notion data source (F15 Option B).
/// Preview is rendered directly from the constructed POST /v1/pages request body.
@MainActor
final class NotionSendConfirmationWindowController: NSWindowController {
    let noteID: UUID
    let initialNote: ReadingNote
    let coordinator: NotionSendCoordinator
    let connection: NotionConnectionController

    let targetLabel = NSTextField(wrappingLabelWithString: "")
    let statusBannerLabel = NSTextField(wrappingLabelWithString: "")
    private(set) lazy var statusBanner = StatusBanner(content: statusBannerLabel)
    private var mappingHeader: NSView?
    private var mappingCard: NSView?
    let includeTranslationCheckbox = NSButton(checkboxWithTitle: tr("包含译文（默认不发送）"), target: nil, action: nil)
    let refreshSchemaButton = NSButton(title: tr("刷新字段"), target: nil, action: nil)
    let openInNotionButton = NSButton(title: tr("在 Notion 中查看"), target: nil, action: nil)
    let reconcileRemoteButton = NSButton(title: tr("核对远端"), target: nil, action: nil)
    let confirmSentManualButton = NSButton(title: tr("确认已发送"), target: nil, action: nil)
    let confirmUnsentRetryButton = NSButton(title: tr("确认未发送并重试"), target: nil, action: nil)
    let cancelTaskButton = NSButton(title: tr("取消任务"), target: nil, action: nil)
    let manualRetryButton = NSButton(title: tr("手动重试"), target: nil, action: nil)
    let cancelButton = NSButton(title: tr("关闭"), target: nil, action: nil)
    let confirmSendButton = NSButton(title: tr("确认发送"), target: nil, action: nil)
    let previewTextView = NSTextView()

    private struct PreviewedSnapshot {
        let targetID: String
        let noteHash: String
        let request: NotionDatabasePageCreateRequest
        let localIDPropertyID: String?
    }

    private let mappingStack = NSStackView()
    private var mappingPopups: [NotionLogicalField: NSPopUpButton] = [:]
    private var loadedSchema: NotionDataSourceSchema?
    private var currentPlan: NotionDatabaseSendPlan?
    private var previewedSnapshot: PreviewedSnapshot?
    private var previewNeedsRefresh = false
    private var isUsingCachedSchema = false
    private var overrideBannerMessage: String?
    private var isSending = false
    private var isLoadingSchema = false

    var includeTranslation: Bool {
        !includeTranslationCheckbox.isHidden && includeTranslationCheckbox.state == .on
    }

    init(note: ReadingNote, coordinator: NotionSendCoordinator, connection: NotionConnectionController) {
        self.noteID = note.id
        self.initialNote = note
        self.coordinator = coordinator
        self.connection = connection

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 700, height: 660),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = tr("发送到 Notion…")
        win.backgroundColor = Theme.chrome
        win.isReleasedWhenClosed = false
        win.minSize = NSSize(width: 580, height: 480)
        super.init(window: win)
        buildUI()
        connection.addObserver { [weak self] in
            self?.handleExternalChange()
        }
        coordinator.noteStore.addObserver { [weak self] in
            self?.handleExternalChange()
        }
        coordinator.addObserver { [weak self] in
            self?.handleExternalChange()
        }
        refreshState()
    }

    required init?(coder: NSCoder) { fatalError("Programmatic window controller") }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        window?.makeKeyAndOrderFront(sender)
        refreshState()
        if case .ready = coordinator.sendEligibility(for: currentNote),
           let target = connection.selectedTarget,
           target.kind == .dataSource {
            Task { @MainActor [weak self] in
                await self?.reloadSchema()
            }
        }
    }

    private var currentNote: ReadingNote {
        coordinator.noteStore.notes.first(where: { $0.id == noteID }) ?? initialNote
    }

    private func buildUI() {
        guard let content = window?.contentView else { return }

        let titleField = NSTextField(labelWithString: tr("发送到 Notion（单条记录）"))
        titleField.font = .systemFont(ofSize: 15, weight: .semibold)

        targetLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
        targetLabel.textColor = Theme.textSecondary

        // Mapping rows
        let mappingTitle = NSTextField(labelWithString: tr("字段映射（按属性 ID 保存）"))
        mappingTitle.font = .systemFont(ofSize: 12.5, weight: .semibold)

        refreshSchemaButton.controlSize = .small
        refreshSchemaButton.bezelStyle = .rounded
        refreshSchemaButton.target = self
        refreshSchemaButton.action = #selector(refreshSchemaClicked)

        let mappingHeader = NSStackView(views: [mappingTitle, NSView(), refreshSchemaButton])
        mappingHeader.orientation = .horizontal
        mappingHeader.alignment = .centerY

        mappingStack.orientation = .vertical
        mappingStack.alignment = .leading
        mappingStack.spacing = 4
        for field in NotionLogicalField.allCases {
            let label = NSTextField(labelWithString: "\(field.displayName)\(field.isRequired ? " *" : "")")
            label.font = .systemFont(ofSize: 11.5)
            label.widthAnchor.constraint(equalToConstant: 185).isActive = true

            let popup = NSPopUpButton()
            popup.controlSize = .small
            popup.target = self
            popup.action = #selector(mappingChanged(_:))
            popup.setAccessibilityLabel(tr("\(field.displayName) 映射目标列"))
            mappingPopups[field] = popup

            let row = NSStackView(views: [label, popup])
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 8
            mappingStack.addArrangedSubview(row)
            popup.widthAnchor.constraint(greaterThanOrEqualToConstant: 240).isActive = true
        }

        // Translation checkbox — UNCHECKED by default for F15!
        let hasTranslation = !(currentNote.translation?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        includeTranslationCheckbox.controlSize = .small
        includeTranslationCheckbox.state = .off
        includeTranslationCheckbox.isHidden = !hasTranslation
        includeTranslationCheckbox.target = self
        includeTranslationCheckbox.action = #selector(translationToggled)
        includeTranslationCheckbox.setAccessibilityLabel(tr("发送包含译文"))

        let previewHeader = NSTextField(wrappingLabelWithString: tr("发送预览（由实际请求体直接渲染，不包含本地路径、指纹、前后文、坐标或令牌）"))
        previewHeader.font = .systemFont(ofSize: 12, weight: .semibold)

        previewTextView.isEditable = false
        previewTextView.isSelectable = true
        previewTextView.font = .monospacedSystemFont(ofSize: 11.5, weight: .regular)
        previewTextView.textColor = .labelColor
        previewTextView.drawsBackground = false
        previewTextView.textContainerInset = NSSize(width: 8, height: 8)
        previewTextView.isVerticallyResizable = true
        previewTextView.isHorizontallyResizable = false
        previewTextView.autoresizingMask = [.width]
        previewTextView.textContainer?.widthTracksTextView = true
        previewTextView.setAccessibilityLabel(tr("发送请求预览"))

        let previewScroll = NSScrollView()
        previewScroll.documentView = previewTextView
        previewScroll.hasVerticalScroller = true
        previewScroll.autohidesScrollers = true
        previewScroll.setContentHuggingPriority(.defaultLow, for: .vertical)

        openInNotionButton.bezelStyle = .rounded
        openInNotionButton.target = self
        openInNotionButton.action = #selector(openInNotionClicked)
        openInNotionButton.isHidden = true

        for (btn, sel, a11y) in [
            (reconcileRemoteButton, #selector(reconcileRemoteClicked), tr("核对远端状态")),
            (confirmSentManualButton, #selector(confirmSentManualClicked), tr("手动确认已发送")),
            (confirmUnsentRetryButton, #selector(confirmUnsentRetryClicked), tr("确认未发送并重试")),
            (cancelTaskButton, #selector(cancelTaskClicked), tr("取消发送任务")),
            (manualRetryButton, #selector(manualRetryClicked), tr("手动重试任务"))
        ] {
            btn.bezelStyle = .rounded
            btn.target = self
            btn.action = sel
            btn.isHidden = true
            btn.setAccessibilityLabel(a11y)
        }

        cancelButton.bezelStyle = .rounded
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.target = self
        cancelButton.action = #selector(cancelClicked)
        cancelButton.setAccessibilityLabel(tr("取消发送"))

        confirmSendButton.bezelStyle = .rounded
        confirmSendButton.keyEquivalent = "\r"
        confirmSendButton.target = self
        confirmSendButton.action = #selector(confirmSendClicked)
        confirmSendButton.setAccessibilityLabel(tr("确认发送"))

        let footer = NSStackView(views: [
            openInNotionButton, reconcileRemoteButton, confirmSentManualButton,
            confirmUnsentRetryButton, cancelTaskButton, manualRetryButton,
            NSView(), cancelButton, confirmSendButton
        ])
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = 8

        let mappingCard = CardView(fullWidthStack(
            [mappingHeader, mappingStack, includeTranslationCheckbox], spacing: 6), inset: 10)
        let previewCard = CardView(fullWidthStack([previewHeader, scrollWell(previewScroll)], spacing: 6), inset: 10)
        self.mappingHeader = mappingHeader
        self.mappingCard = mappingCard
        let root = fullWidthStack(
            [titleField, targetLabel, statusBanner, mappingCard, previewCard, footer], spacing: 9)
        root.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(root)
        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            root.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
            root.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            root.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            previewScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 110)
        ])
    }

    func reloadSchema(reconfirmBanner: String? = nil) async {
        guard let target = connection.selectedTarget, target.kind == .dataSource else {
            previewNeedsRefresh = false
            previewedSnapshot = nil
            isUsingCachedSchema = false
            overrideBannerMessage = reconfirmBanner
            refreshState()
            return
        }
        if !coordinator.networkMonitor.isReachable {
            if let cached = coordinator.cachedDataSourceSchema(forDataSourceID: target.id) {
                loadedSchema = cached.schema
                isUsingCachedSchema = true
                previewNeedsRefresh = false
                overrideBannerMessage = reconfirmBanner
                isLoadingSchema = false
                refreshState()
                return
            }
            isLoadingSchema = false
            isUsingCachedSchema = false
            setBanner(text: tr("当前离线且尚无数据源「\(target.title)」的缓存字段，无法生成发送快照；请先在联网后刷新字段。"), kind: .error)
            confirmSendButton.isEnabled = false
            return
        }

        if let rl = coordinator.activeRateLimitUntil {
            let df = DateFormatter()
            df.dateFormat = "HH:mm:ss"
            let timeStr = df.string(from: rl)
            if let cached = coordinator.cachedDataSourceSchema(forDataSourceID: target.id) {
                loadedSchema = cached.schema
                isUsingCachedSchema = true
                previewNeedsRefresh = false
                overrideBannerMessage = reconfirmBanner ?? tr("Notion 限流冷却中（至 \(timeStr)），已使用缓存字段生成预览；点击「加入发送队列」后将等待窗口结束再发送。")
                isLoadingSchema = false
                refreshState()
                return
            }
            isLoadingSchema = false
            isUsingCachedSchema = false
            setBanner(text: tr("Notion 限流冷却中（至 \(timeStr)）且尚无数据源「\(target.title)」的缓存字段，窗口结束前不会发出请求。"), kind: .error)
            confirmSendButton.isEnabled = false
            return
        }

        isLoadingSchema = true
        refreshState()
        do {
            let schema = try await coordinator.loadFreshDataSourceSchema(dataSourceID: target.id)
            loadedSchema = schema
            isUsingCachedSchema = false
            previewNeedsRefresh = false
            overrideBannerMessage = reconfirmBanner
            isLoadingSchema = false
            refreshState()
        } catch let err as NotionClientError {
            isLoadingSchema = false
            if case .networkUnavailableOrTimeout = err,
               let cached = coordinator.cachedDataSourceSchema(forDataSourceID: target.id) {
                loadedSchema = cached.schema
                isUsingCachedSchema = true
                previewNeedsRefresh = false
                overrideBannerMessage = reconfirmBanner
                refreshState()
                return
            }
            let fb = err.toUserFeedback()
            setBanner(text: tr("\(fb.title)：\(fb.message)"), kind: .error)
            confirmSendButton.isEnabled = false
        } catch {
            isLoadingSchema = false
            setBanner(text: tr("获取目标数据源字段失败，无法确认映射。"), kind: .error)
            confirmSendButton.isEnabled = false
        }
    }

    private func handleExternalChange() {
        guard !isSending else { return }
        if let snap = previewedSnapshot {
            let currentTargetID = connection.selectedTarget?.id
            let currentHash = NoteStore.contentHash(for: currentNote)
            if currentTargetID != snap.targetID || currentHash != snap.noteHash {
                previewNeedsRefresh = true
                overrideBannerMessage = tr("目标或笔记内容已变化，请重新刷新预览后再确认发送。")
            }
        }
        refreshState()
    }

    func refreshState() {
        // The grouped card disappears together with the controls it holds.
        defer {
            mappingHeader?.isHidden = mappingStack.isHidden
            mappingCard?.isHidden = mappingStack.isHidden && includeTranslationCheckbox.isHidden
        }
        let note = currentNote
        let task = coordinator.queueStore.activeOrSentTask(forNoteID: note.id)

        for btn in [reconcileRemoteButton, confirmSentManualButton, confirmUnsentRetryButton, cancelTaskButton, manualRetryButton] {
            btn.isHidden = true
            btn.isEnabled = false
        }

        if let task, task.status != .cancelled {
            targetLabel.stringValue = tr("任务绑定目标：\(task.targetTitle)（数据源，ID: \(task.targetDataSourceID)）")
        } else if let target = connection.selectedTarget {
            targetLabel.stringValue = tr("当前目标：\(target.title)（\(target.kind.displayName)，ID: \(target.id)）")
        } else {
            targetLabel.stringValue = tr("当前目标：未选择")
        }

        let eligibility = coordinator.sendEligibility(for: note)
        switch eligibility {
        case let .alreadySent(record, isModified):
            mappingStack.isHidden = true
            includeTranslationCheckbox.isHidden = true
            refreshSchemaButton.isHidden = true
            confirmSendButton.isEnabled = false
            confirmSendButton.isHidden = true

            var msg = tr("该笔记已发送至 Notion（目标：\(record.targetTitle ?? tr("数据源"))，页面 ID：\(record.remotePageID ?? tr("未知"))）。不会重复发送。")
            if let url = record.pageURL {
                msg += tr("\n链接：\(url)")
            }
            if isModified {
                msg += tr("\n提示：发送后已修改，远端未更新（不自动覆盖远端）。")
            }
            setBanner(text: msg, kind: isModified ? .warning : .success)
            let canOpen = NotionURLValidator.validatedNotionHTTPSURL(record.pageURL) != nil
            openInNotionButton.isHidden = !canOpen
            openInNotionButton.isEnabled = canOpen
            previewTextView.string = msg
            return

        case let .disabled(reason):
            confirmSendButton.isHidden = false
            confirmSendButton.isEnabled = false
            openInNotionButton.isHidden = true

            if let task, task.status == .unconfirmed {
                mappingStack.isHidden = true
                includeTranslationCheckbox.isHidden = true
                refreshSchemaButton.isHidden = true
                confirmSendButton.isHidden = true

                let hasLocalID = (task.localIDPropertyID?.isEmpty == false)
                reconcileRemoteButton.isHidden = !hasLocalID
                reconcileRemoteButton.isEnabled = hasLocalID && !coordinator.inFlightTaskIDs.contains(task.id)

                confirmSentManualButton.isHidden = false
                confirmSentManualButton.isEnabled = true
                confirmUnsentRetryButton.isHidden = false
                confirmUnsentRetryButton.isEnabled = true
                cancelTaskButton.isHidden = false
                cancelTaskButton.isEnabled = true

                let detail = task.reconcileBlockedReason ?? task.lastError ?? reason
                let guidance = hasLocalID
                    ? tr("\n可点击「核对远端」按 Local ID 查询；若长期无法查询，也可在 Notion 中核对后手动选择「确认已发送」或「确认未发送并重试」。")
                    : tr("\n由于未映射 Local ID 列，无法自动核对；请前往 Notion 查看该数据源后手动选择「确认已发送」或「确认未发送并重试」。")
                setBanner(text: tr("待确认（结果未知）：\(detail)"), kind: .error)
                previewTextView.string = tr("目标数据源：\(task.targetTitle) (ID: \(task.targetDataSourceID))\n状态：\(task.status.displayText)\n原因：\(detail)\(guidance)")
                return
            }

            if let task, task.status == .pending || task.status == .sending {
                mappingStack.isHidden = true
                includeTranslationCheckbox.isHidden = true
                refreshSchemaButton.isHidden = true
                confirmSendButton.isHidden = true
                cancelTaskButton.isHidden = false
                cancelTaskButton.isEnabled = true

                var msg = tr("当前任务状态：\(task.status.displayText)\n绑定目标：\(task.targetTitle) (ID: \(task.targetDataSourceID))")
                if let nextAt = task.nextAttemptAt {
                    let df = DateFormatter()
                    df.dateFormat = "HH:mm:ss"
                    msg += tr("\n下次重试时间：\(df.string(from: nextAt))")
                }
                if let err = task.lastError, !err.isEmpty {
                    msg += tr("\n说明：\(err)")
                }
                setBanner(text: task.status == .sending ? tr("正在发送中，取消将先核对远端结果。") : tr("已加入发送队列，待发送。"), kind: .info)
                previewTextView.string = msg
                return
            }

            mappingStack.isHidden = (connection.selectedTarget?.kind != .dataSource)
            refreshSchemaButton.isHidden = (connection.selectedTarget?.kind != .dataSource)
            setBanner(text: reason, kind: .warning)
            previewTextView.string = reason
            return

        case .ready:
            confirmSendButton.isHidden = false
            openInNotionButton.isHidden = true
            mappingStack.isHidden = false
            refreshSchemaButton.isHidden = false
            if let task, task.status == .needsAction {
                manualRetryButton.isHidden = false
                manualRetryButton.isEnabled = true
                cancelTaskButton.isHidden = false
                cancelTaskButton.isEnabled = true
            }
        }

        guard let target = connection.selectedTarget, target.kind == .dataSource else {
            confirmSendButton.isEnabled = false
            return
        }

        if isLoadingSchema {
            setBanner(text: tr("正在读取数据源最新字段（GET /v1/data_sources/\(target.id)）…"), kind: .info)
            confirmSendButton.isEnabled = false
            return
        }

        guard let schema = loadedSchema, schema.id == target.id else {
            previewedSnapshot = nil
            setBanner(text: overrideBannerMessage ?? tr("请先刷新字段并预览后再确认发送。"), kind: previewNeedsRefresh ? .warning : .info)
            confirmSendButton.isEnabled = false
            return
        }

        if previewNeedsRefresh {
            setBanner(text: overrideBannerMessage ?? tr("内容已变化，请重新预览并确认。"), kind: .warning)
            confirmSendButton.isEnabled = false
            return
        }

        let plan = coordinator.buildPlan(
            note: note,
            target: target,
            schema: schema,
            includeTranslation: includeTranslation
        )
        currentPlan = plan
        populateMappingPopups(schema: schema, resolved: plan.resolvedMapping)

        var previewOutput = plan.previewText
        if !plan.hasMappedLocalID {
            previewOutput += tr("\n\n【重要提示】未映射 Local ID 列：若遇到超时或网络中断（结果未知），系统将无法自动向 Notion 核对，需由您在 Notion 查看后手动确认。")
        }
        previewTextView.string = previewOutput

        if let req = plan.request, plan.isReadyToSend {
            previewedSnapshot = PreviewedSnapshot(
                targetID: target.id,
                noteHash: NoteStore.contentHash(for: note),
                request: req,
                localIDPropertyID: plan.localIDPropertyID
            )
        } else {
            previewedSnapshot = nil
        }

        confirmSendButton.title = (!coordinator.networkMonitor.isReachable || isUsingCachedSchema || coordinator.activeRateLimitUntil != nil) ? tr("加入发送队列") : tr("确认发送")

        if isSending {
            setBanner(text: tr("正在处理发送任务…"), kind: .info)
            confirmSendButton.isEnabled = false
        } else if !plan.isReadyToSend {
            setBanner(text: plan.validationIssues.joined(separator: "\n"), kind: .error)
            confirmSendButton.isEnabled = false
        } else if let overrideMsg = overrideBannerMessage {
            setBanner(text: overrideMsg, kind: .warning)
            confirmSendButton.isEnabled = true
        } else if isUsingCachedSchema || !coordinator.networkMonitor.isReachable {
            let lidNote = plan.hasMappedLocalID ? "" : tr("；另注意：未映射 Local ID，若遇超时需手动核对。")
            setBanner(text: tr("当前离线，正使用最近一次缓存字段生成预览；点击「加入发送队列」后将在联网恢复投递前复核最新字段\(lidNote)"), kind: .warning)
            confirmSendButton.isEnabled = true
        } else if !plan.hasMappedLocalID {
            setBanner(text: tr("提示：未映射 Local ID 列。若发送时遇到超时、5xx 或断网，将无法自动核对远端是否已写入，需由您手动确认以防重复写入。"), kind: .warning)
            confirmSendButton.isEnabled = true
        } else if let task, task.status == .needsAction, let lastErr = task.lastError {
            setBanner(text: tr("上次发送需要处理：\(lastErr)（可修正映射后点击「确认发送」，或点击「手动重试」）"), kind: .warning)
            confirmSendButton.isEnabled = true
        } else {
            setBanner(text: tr("字段核对通过。点击「确认发送」后将保存发送快照并核对字段后写入 1 条记录。"), kind: .success)
            confirmSendButton.isEnabled = true
        }
    }

    private func populateMappingPopups(schema: NotionDataSourceSchema, resolved: NotionDataSourceFieldMapping) {
        for field in NotionLogicalField.allCases {
            guard let popup = mappingPopups[field] else { continue }
            popup.removeAllItems()
            let noneTitle = field.isRequired ? tr("请选择（必填）") : tr("不映射（省略）")
            popup.addItem(withTitle: noneTitle)
            popup.lastItem?.representedObject = ""

            var selectedIndex = 0
            let currentID = resolved.propertyID(for: field)
            for (idx, prop) in schema.properties.enumerated() {
                popup.addItem(withTitle: "\(prop.name) [\(prop.type)]")
                popup.lastItem?.representedObject = prop.id
                if prop.id == currentID {
                    selectedIndex = idx + 1
                }
            }
            popup.selectItem(at: selectedIndex)
        }
    }

    @objc private func mappingChanged(_ sender: NSPopUpButton) {
        guard let target = connection.selectedTarget,
              target.kind == .dataSource,
              let schema = loadedSchema else { return }
        var updated = currentPlan?.resolvedMapping ?? NotionDataSourceFieldMapping()
        for (field, popup) in mappingPopups where popup === sender {
            let propID = popup.selectedItem?.representedObject as? String
            updated.setPropertyID((propID?.isEmpty == true) ? nil : propID, for: field)
        }
        coordinator.saveMapping(updated, forDataSourceID: target.id)
        _ = schema
        previewNeedsRefresh = false
        overrideBannerMessage = nil
        coordinator.addObserver { [weak self] in
            self?.handleExternalChange()
        }
        refreshState()
    }

    @objc private func translationToggled() {
        previewNeedsRefresh = false
        overrideBannerMessage = nil
        coordinator.addObserver { [weak self] in
            self?.handleExternalChange()
        }
        refreshState()
    }

    @objc private func refreshSchemaClicked() {
        Task { @MainActor [weak self] in
            await self?.reloadSchema()
        }
    }

    @objc private func openInNotionClicked() {
        _ = coordinator.openInNotion(note: currentNote)
    }

    @objc private func reconcileRemoteClicked() {
        guard let task = coordinator.queueStore.activeOrSentTask(forNoteID: noteID) else { return }
        Task { @MainActor [weak self] in
            await self?.coordinator.reconcileTask(taskID: task.id)
            self?.refreshState()
        }
    }

    @objc private func confirmSentManualClicked() {
        guard let task = coordinator.queueStore.activeOrSentTask(forNoteID: noteID) else { return }
        coordinator.confirmUnconfirmedAsSent(taskID: task.id)
        refreshState()
    }

    @objc private func confirmUnsentRetryClicked() {
        guard let task = coordinator.queueStore.activeOrSentTask(forNoteID: noteID) else { return }
        Task { @MainActor [weak self] in
            await self?.coordinator.confirmUnconfirmedAsUnsentAndRetry(taskID: task.id)
            self?.refreshState()
        }
    }

    @objc private func cancelTaskClicked() {
        guard let task = coordinator.queueStore.activeOrSentTask(forNoteID: noteID) else { return }
        Task { @MainActor [weak self] in
            await self?.coordinator.cancelTask(taskID: task.id)
            self?.refreshState()
        }
    }

    @objc private func manualRetryClicked() {
        guard let task = coordinator.queueStore.activeOrSentTask(forNoteID: noteID) else { return }
        Task { @MainActor [weak self] in
            await self?.coordinator.retryTask(taskID: task.id)
            self?.refreshState()
        }
    }

    @objc func cancelSend() {
        close()
    }

    @objc private func cancelClicked() {
        cancelSend()
    }

    @objc func confirmSendClicked() {
        guard !isSending else { return }
        if previewNeedsRefresh || previewedSnapshot == nil {
            Task { @MainActor [weak self] in
                await self?.reloadSchema(reconfirmBanner: tr("内容已变化，请重新确认"))
            }
            return
        }
        guard confirmSendButton.isEnabled, let snapshot = previewedSnapshot else { return }
        isSending = true
        confirmSendButton.isEnabled = false
        overrideBannerMessage = nil
        refreshState()

        let includeTr = includeTranslation
        Task { @MainActor [weak self] in
            guard let self else { return }
            let outcome = await self.coordinator.confirmAndSend(
                noteID: self.noteID,
                includeTranslation: includeTr,
                expectedTargetID: snapshot.targetID,
                expectedRequest: snapshot.request,
                expectedLocalIDPropertyID: snapshot.localIDPropertyID
            )
            self.isSending = false
            if outcome.succeeded || outcome.queuedOffline {
                self.refreshState()
                self.close()
            } else if outcome.contentChangedRequiresReconfirm {
                if let refreshedSchema = outcome.refreshedSchema {
                    self.loadedSchema = refreshedSchema
                    self.previewNeedsRefresh = false
                    self.overrideBannerMessage = outcome.errorMessage ?? tr("内容已变化，请重新确认")
                    self.refreshState()
                } else {
                    await self.reloadSchema(reconfirmBanner: outcome.errorMessage ?? tr("内容已变化，请重新确认"))
                }
            } else {
                self.refreshState()
                if let msg = outcome.errorMessage {
                    self.setBanner(text: msg, kind: .error)
                }
            }
        }
    }

    private enum BannerKind { case info, success, warning, error }

    private func setBanner(text: String, kind: BannerKind) {
        statusBannerLabel.stringValue = text
        switch kind {
        case .info: statusBanner.show(symbol: "info.circle.fill", color: Theme.statusBlue)
        case .success: statusBanner.show(symbol: "checkmark.circle.fill", color: Theme.statusGreen)
        case .warning: statusBanner.show(symbol: "exclamationmark.triangle.fill", color: Theme.statusOrange)
        case .error: statusBanner.show(symbol: "xmark.octagon.fill", color: Theme.statusRed)
        }
    }
}
