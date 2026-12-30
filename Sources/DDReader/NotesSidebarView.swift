import AppKit
import PDFKit

/// NSTextField subclass whose field editor uses a private UndoManager so typing in
/// sidebar search never pollutes or clears the window's shared undo stack.
final class IsolatedUndoSearchField: NSTextField {
    private let privateCell = IsolatedUndoTextFieldCell(textCell: "")
    var onFocusChange: ((Bool) -> Void)? { didSet { privateCell.onFocusChange = onFocusChange } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        cell = privateCell
        stringValue = ""
        isBordered = false
        isBezeled = false
        drawsBackground = false
        focusRingType = .none
        isEditable = true
        isSelectable = true
        usesSingleLineMode = true
        font = .systemFont(ofSize: 12.5)
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }
}

private final class IsolatedUndoFieldEditor: NSTextView {
    private let localUndo = UndoManager()
    override var undoManager: UndoManager? { localUndo }
    var onFocusChange: ((Bool) -> Void)?

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onFocusChange?(true) }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { onFocusChange?(false) }
        return accepted
    }
}

private final class IsolatedUndoTextFieldCell: NSTextFieldCell {
    private lazy var editor: IsolatedUndoFieldEditor = {
        let tv = IsolatedUndoFieldEditor()
        tv.isFieldEditor = true
        tv.allowsUndo = true
        return tv
    }()
    var onFocusChange: ((Bool) -> Void)?

    override func fieldEditor(for controlView: NSView) -> NSTextView? {
        editor.onFocusChange = onFocusChange
        return editor
    }
}

final class NotesSidebarView: NSView, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate, NSTextViewDelegate {
    enum SidebarFilter: Int, CaseIterable {
        case all = 0
        case pendingLater = 1
        case resolvedLater = 2
    }

    enum InlineEditMode {
        case thought
        case answer
    }

    private enum SidebarRow: Equatable {
        case sectionHeader(title: String, count: Int)
        case entry(NotebookEntry)
    }

    private static let rowID = NSUserInterfaceItemIdentifier("DDReaderNoteRow")
    private static let itemRowID = NSUserInterfaceItemIdentifier("DDReaderPageItemRow")
    private static let sectionRowID = NSUserInterfaceItemIdentifier("DDReaderLaterSectionRow")

    let reader: Reader
    let searchField = IsolatedUndoSearchField(frame: .zero)
    let clearSearchButton = IconButton(symbol: "xmark.circle.fill", label: tr("清除"))
    let exportButton = IconButton(symbol: "square.and.arrow.up", label: tr("导出到 Obsidian"))
    let filterControl = NSSegmentedControl(labels: [tr("全部"), tr("稍后弄懂"), tr("已弄懂")],
                                           trackingMode: .selectOne, target: nil, action: nil)
    let tableView = NSTableView()
    let scrollView = NSScrollView()
    let emptyLabel = NSTextField(wrappingLabelWithString: tr("暂无笔记"))

    // Banners (shown conditionally, zero layout clutter when hidden)
    let loadIssueBanner = SurfaceView(fill: Theme.statusRed.withAlphaComponent(0.10), radius: 8)
    private let loadIssueLabel = NSTextField(wrappingLabelWithString: "")

    let oldVersionBanner = SurfaceView(fill: Theme.statusOrange.withAlphaComponent(0.11), radius: 8)
    private let oldVersionLabel = NSTextField(wrappingLabelWithString: "")
    let associateButton = NSButton(title: tr("关联到当前文件"), target: nil, action: nil)

    let offlineBanner = SurfaceView(fill: Theme.insetSurface, radius: 8)
    private let offlineLabel = NSTextField(wrappingLabelWithString: "")
    let relinkFileButton = NSButton(title: tr("重新选择文件…"), target: nil, action: nil)

    let notionTargetBanner = SurfaceView(fill: Theme.statusOrange.withAlphaComponent(0.09), radius: 8)
    let notionTargetLabel = NSTextField(wrappingLabelWithString: "")
    let openQueueButton = NSButton(title: tr("发送队列…"), target: nil, action: nil)
    let resumeQueueButton = NSButton(title: tr("恢复队列"), target: nil, action: nil)
    private let notionBannerButtons = NSStackView()

    let candidatePanel: NSStackView = CandidateStackView()
    private let candidateTitle = NSTextField(wrappingLabelWithString: "")
    private let candidateList = NSStackView()
    private let candidateDismiss = NSButton(title: tr("取消"), target: nil, action: nil)

    // Inline editor (embedded above table or active when editing a note)
    let inlineEditorContainer = SurfaceView(fill: Theme.cardSurface, stroke: Theme.cardBorder, radius: 10)
    private let inlineEditorTitle = NSTextField(labelWithString: tr("编辑想法（⌘↩ 或失焦保存，Esc 取消）"))
    private let inlineScroll = NSScrollView()
    let inlineTextView = NoteTextView()
    private let inlineSaveButton = NSButton(title: tr("保存"), target: nil, action: nil)
    private let inlineCancelButton = NSButton(title: tr("取消"), target: nil, action: nil)
    private let editorUndoManager = UndoManager()

    private let mainStack = NSStackView()
    private(set) var offlineFingerprint: String?
    private(set) var activeFilter: SidebarFilter = .all
    private var sidebarRows: [SidebarRow] = []
    /// Notes, sticky notes and text boxes, in reading order.
    private(set) var displayedEntries: [NotebookEntry] = []
    var displayedNotes: [ReadingNote] { displayedEntries.compactMap(\.readingNote) }
    private(set) var editingNoteID: UUID?
    private var editingMode: InlineEditMode = .thought
    private var editingOriginalText: String = ""
    private var currentCandidates: [AnchorCandidate] = []
    private var activeJumpTask: Task<Void, Never>?
    private var savedScrollOrigin: CGPoint?
    private var activeQuery: String = ""
    private var heightCache: [String: CGFloat] = [:]
    private var measuredWidth: CGFloat = 0

    var activeEditTextView: NoteTextView? {
        editingNoteID != nil && !inlineEditorContainer.isHidden ? inlineTextView : nil
    }

    var onRequestRelinkFile: ((String) -> Void)?
    var onNotesCountChange: ((Int) -> Void)?
    var onPreviewNote: ((ReadingNote) -> Void)?
    var onSendNote: ((ReadingNote) -> Void)?
    var onOpenSendQueue: (() -> Void)?
    var onExportToObsidian: (() -> Void)?
    var confirmLocalOnlyDelete: ((ReadingNote, @escaping () -> Void) -> Void)?

    weak var notionSendCoordinator: NotionSendCoordinator? {
        didSet {
            notionSendCoordinator?.addObserver { [weak self] in
                self?.reload()
            }
            notionSendCoordinator?.connection.addObserver { [weak self] in
                self?.reload()
            }
            reload()
        }
    }

    init(reader: Reader) {
        self.reader = reader
        super.init(frame: .zero)

        // 1. Load issue banner (Constraint #9)
        loadIssueLabel.font = .systemFont(ofSize: 11.5)
        loadIssueLabel.textColor = .labelColor
        loadIssueLabel.isSelectable = true
        fillBanner(loadIssueBanner, symbol: "exclamationmark.triangle.fill", tint: Theme.statusRed,
                   content: loadIssueLabel)
        loadIssueBanner.isHidden = true

        // 2. Old-version migration banner (Constraint #2)
        oldVersionLabel.font = .systemFont(ofSize: 11.5)
        associateButton.controlSize = .small
        associateButton.bezelStyle = .rounded
        associateButton.target = self
        associateButton.action = #selector(associateClicked)
        associateButton.setAccessibilityLabel(tr("关联到当前文件"))
        let oldStack = NSStackView(views: [oldVersionLabel, associateButton])
        oldStack.orientation = .vertical
        oldStack.alignment = .leading
        oldStack.spacing = 4
        fillBanner(oldVersionBanner, symbol: "clock.arrow.circlepath", tint: Theme.statusOrange, content: oldStack)
        oldVersionBanner.isHidden = true

        // 3. Offline / missing-file banner (Constraint #3)
        offlineLabel.font = .systemFont(ofSize: 11.5)
        offlineLabel.textColor = Theme.textSecondary
        relinkFileButton.controlSize = .small
        relinkFileButton.bezelStyle = .rounded
        relinkFileButton.target = self
        relinkFileButton.action = #selector(relinkClicked)
        relinkFileButton.setAccessibilityLabel(tr("重新选择文件"))
        let offStack = NSStackView(views: [offlineLabel, relinkFileButton])
        offStack.orientation = .vertical
        offStack.alignment = .leading
        offStack.spacing = 4
        fillBanner(offlineBanner, symbol: "externaldrive.badge.xmark", tint: Theme.textSecondary, content: offStack)
        offlineBanner.isHidden = true

        // 3b. Notion target/sync/queue banner (F15/F16)
        notionTargetLabel.font = .systemFont(ofSize: 11.5)
        notionTargetLabel.textColor = .labelColor

        openQueueButton.controlSize = .small
        openQueueButton.bezelStyle = .rounded
        openQueueButton.target = self
        openQueueButton.action = #selector(openQueueClicked)
        openQueueButton.setAccessibilityLabel(tr("打开 Notion 发送队列"))

        resumeQueueButton.controlSize = .small
        resumeQueueButton.bezelStyle = .rounded
        resumeQueueButton.target = self
        resumeQueueButton.action = #selector(resumeQueueClicked)
        resumeQueueButton.setAccessibilityLabel(tr("恢复 Notion 发送队列"))
        resumeQueueButton.isHidden = true

        notionBannerButtons.setViews([openQueueButton, resumeQueueButton], in: .leading)
        notionBannerButtons.orientation = .horizontal
        notionBannerButtons.alignment = .centerY
        notionBannerButtons.spacing = 6

        let notionBannerStack = NSStackView(views: [notionTargetLabel, notionBannerButtons])
        notionBannerStack.orientation = .vertical
        notionBannerStack.alignment = .leading
        notionBannerStack.spacing = 4
        fillBanner(notionTargetBanner, symbol: "paperplane.circle.fill", tint: Theme.statusOrange,
                   content: notionBannerStack)
        notionTargetBanner.isHidden = true

        // 4. Search row (Constraint #7)
        searchField.placeholderString = tr("查找笔记、原文、译文、页码")
        searchField.delegate = self
        searchField.setAccessibilityLabel(tr("查找笔记"))
        searchField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        clearSearchButton.target = self
        clearSearchButton.action = #selector(clearSearchClicked)
        clearSearchButton.isHidden = true
        clearSearchButton.setAccessibilityLabel(tr("清除笔记查找"))
        let magnifier = NSImageView(image: Theme.symbol("magnifyingglass", tr("查找"), size: 12))
        magnifier.contentTintColor = Theme.textSecondary
        magnifier.setAccessibilityElement(false)
        let searchContent = NSStackView(views: [magnifier, searchField, clearSearchButton])
        searchContent.orientation = .horizontal
        searchContent.alignment = .centerY
        searchContent.spacing = 5
        let searchRow = SurfaceView(fill: Theme.inputSurface, stroke: Theme.cardBorder, radius: 13)
        searchRow.embed(searchContent, insets: NSEdgeInsets(top: 2, left: 9, bottom: 2, right: 3))
        searchRow.heightAnchor.constraint(equalToConstant: 26).isActive = true
        searchField.onFocusChange = { [weak searchRow] focused in
            searchRow?.stroke = focused ? .controlAccentColor : Theme.cardBorder
            searchRow?.strokeWidth = focused ? 1.5 : 0.5
        }
        exportButton.target = self
        exportButton.action = #selector(exportClicked)
        exportButton.toolTip = tr("把这本书的笔记存成 Markdown，放进 Obsidian 库（⇧⌘E）")
        exportButton.setAccessibilityLabel(tr("把这本书的笔记导出到 Obsidian"))
        exportButton.setContentHuggingPriority(.required, for: .horizontal)
        let searchLine = NSStackView(views: [searchRow, exportButton])
        searchLine.orientation = .horizontal
        searchLine.alignment = .centerY
        searchLine.spacing = 4

        filterControl.controlSize = .small
        filterControl.segmentDistribution = .fillProportionally
        filterControl.selectedSegment = SidebarFilter.all.rawValue
        filterControl.target = self
        filterControl.action = #selector(filterChanged)
        filterControl.setAccessibilityLabel(tr("筛选笔记"))
        filterControl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        // 5. Ambiguous candidate picker (Constraint #1)
        candidatePanel.orientation = .vertical
        candidatePanel.alignment = .leading
        candidatePanel.spacing = 4
        candidatePanel.edgeInsets = NSEdgeInsets(top: 6, left: 8, bottom: 6, right: 8)
        candidateTitle.font = .systemFont(ofSize: 11.5, weight: .semibold)
        candidateList.orientation = .vertical
        candidateList.alignment = .leading
        candidateList.spacing = 4
        candidateDismiss.controlSize = .small
        candidateDismiss.bezelStyle = .rounded
        candidateDismiss.target = self
        candidateDismiss.action = #selector(dismissCandidates)
        candidatePanel.addArrangedSubview(candidateTitle)
        candidatePanel.addArrangedSubview(candidateList)
        candidatePanel.addArrangedSubview(candidateDismiss)
        candidatePanel.isHidden = true

        // 6. Inline note thought editor (Constraint #6, isolated UndoManager)
        inlineEditorTitle.font = .systemFont(ofSize: 11, weight: .medium)
        inlineEditorTitle.textColor = Theme.textSecondary
        inlineTextView.isRichText = false
        inlineTextView.isEditable = true
        inlineTextView.isSelectable = true
        inlineTextView.allowsUndo = true
        inlineTextView.font = .systemFont(ofSize: 13)
        inlineTextView.textColor = .labelColor
        inlineTextView.drawsBackground = false
        inlineTextView.isVerticallyResizable = true
        inlineTextView.isHorizontallyResizable = false
        inlineTextView.autoresizingMask = [.width]
        inlineTextView.textContainer?.widthTracksTextView = true
        inlineTextView.textContainerInset = NSSize(width: 4, height: 4)
        inlineTextView.placeholderText = tr("输入想法（留空可仅摘录）… ⌘↩ 保存")
        inlineTextView.delegate = self
        inlineTextView.setAccessibilityLabel(tr("编辑笔记想法"))
        inlineTextView.onSubmit = { [weak self] in self?.commitActiveEdit() }
        inlineTextView.onCancel = { [weak self] in self?.cancelActiveEdit() }

        inlineScroll.documentView = inlineTextView
        inlineScroll.hasVerticalScroller = true
        inlineScroll.autohidesScrollers = true
        inlineScroll.borderType = .noBorder
        inlineScroll.drawsBackground = false
        inlineScroll.translatesAutoresizingMaskIntoConstraints = false
        inlineScroll.heightAnchor.constraint(equalToConstant: 72).isActive = true
        let inlineWell = SurfaceView(fill: Theme.inputSurface, stroke: Theme.cardBorder, radius: 8)
        inlineWell.embed(inlineScroll, insets: NSEdgeInsets(top: 2, left: 2, bottom: 2, right: 2))
        inlineTextView.onFocusChange = { [weak inlineWell] focused in
            inlineWell?.stroke = focused ? .controlAccentColor : Theme.cardBorder
            inlineWell?.strokeWidth = focused ? 1.5 : 0.5
        }

        inlineSaveButton.controlSize = .small
        inlineSaveButton.bezelStyle = .rounded
        inlineSaveButton.target = self
        inlineSaveButton.action = #selector(saveEditClicked)
        inlineSaveButton.setAccessibilityLabel(tr("保存编辑"))

        inlineCancelButton.controlSize = .small
        inlineCancelButton.bezelStyle = .rounded
        inlineCancelButton.target = self
        inlineCancelButton.action = #selector(cancelEditClicked)
        inlineCancelButton.setAccessibilityLabel(tr("取消编辑"))

        let editButtons = NSStackView(views: [NSView(), inlineCancelButton, inlineSaveButton])
        editButtons.orientation = .horizontal
        editButtons.spacing = 6

        let editStack = NSStackView(views: [inlineEditorTitle, inlineWell, editButtons])
        editStack.orientation = .vertical
        editStack.alignment = .leading
        editStack.spacing = 4
        editStack.translatesAutoresizingMaskIntoConstraints = false
        inlineEditorContainer.addSubview(editStack)
        for v in [inlineWell, editButtons] {
            v.widthAnchor.constraint(equalTo: editStack.widthAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            editStack.topAnchor.constraint(equalTo: inlineEditorContainer.topAnchor, constant: 6),
            editStack.bottomAnchor.constraint(equalTo: inlineEditorContainer.bottomAnchor, constant: -6),
            editStack.leadingAnchor.constraint(equalTo: inlineEditorContainer.leadingAnchor, constant: 8),
            editStack.trailingAnchor.constraint(equalTo: inlineEditorContainer.trailingAnchor, constant: -8)
        ])
        inlineEditorContainer.isHidden = true

        // 7. Reusable-row NSTableView (Constraint #8 — smooth for 500+ notes)
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("note"))
        col.resizingMask = .autoresizingMask
        tableView.addTableColumn(col)
        tableView.headerView = nil
        tableView.style = .plain
        tableView.backgroundColor = .clear
        tableView.selectionHighlightStyle = .none
        tableView.intercellSpacing = NSSize(width: 0, height: 6)
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.action = #selector(rowClicked)
        tableView.setAccessibilityLabel(tr("笔记列表"))

        scrollView.documentView = tableView
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.setContentHuggingPriority(.defaultLow, for: .vertical)

        emptyLabel.font = .systemFont(ofSize: 12)
        emptyLabel.textColor = Theme.textSecondary
        emptyLabel.alignment = .center
        emptyLabel.maximumNumberOfLines = 0
        emptyLabel.lineBreakMode = .byWordWrapping
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false

        mainStack.orientation = .vertical
        mainStack.alignment = .leading
        mainStack.spacing = 6
        mainStack.translatesAutoresizingMaskIntoConstraints = false
        for view in [loadIssueBanner, oldVersionBanner, offlineBanner, notionTargetBanner, searchLine,
                     filterControl, candidatePanel, inlineEditorContainer, scrollView] {
            mainStack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true
        }
        addSubview(mainStack)
        addSubview(emptyLabel)
        NSLayoutConstraint.activate([
            mainStack.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            mainStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            mainStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            mainStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            emptyLabel.topAnchor.constraint(equalTo: scrollView.topAnchor, constant: 24),
            emptyLabel.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor, constant: 10),
            emptyLabel.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor, constant: -10)
        ])
        reload()
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    private func fillBanner(_ banner: SurfaceView, symbol: String, tint: NSColor, content: NSView) {
        let icon = NSImageView(image: Theme.symbol(symbol, tr("提示"), size: 13, weight: .medium))
        icon.contentTintColor = tint
        icon.setAccessibilityElement(false)
        icon.translatesAutoresizingMaskIntoConstraints = false
        content.translatesAutoresizingMaskIntoConstraints = false
        banner.addSubview(icon)
        banner.addSubview(content)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: banner.leadingAnchor, constant: 8),
            icon.topAnchor.constraint(equalTo: banner.topAnchor, constant: 7),
            icon.widthAnchor.constraint(equalToConstant: 16),
            content.topAnchor.constraint(equalTo: banner.topAnchor, constant: 7),
            content.bottomAnchor.constraint(equalTo: banner.bottomAnchor, constant: -7),
            content.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            content.trailingAnchor.constraint(equalTo: banner.trailingAnchor, constant: -8)
        ])
    }

    var activeFingerprint: String? {
        offlineFingerprint ?? reader.currentFingerprint
    }

    func showOffline(fingerprint: String) {
        flushPendingEdits()
        offlineFingerprint = fingerprint
        dismissCandidates()
        reload()
    }

    func exitOfflineMode() {
        offlineFingerprint = nil
        reload()
    }

    func setSearchQuery(_ query: String) {
        let wasEmpty = activeQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let nowEmpty = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if wasEmpty && !nowEmpty {
            savedScrollOrigin = scrollView.contentView.bounds.origin
        }
        searchField.stringValue = query
        activeQuery = query
        clearSearchButton.isHidden = nowEmpty
        reload()
        if !wasEmpty && nowEmpty, let saved = savedScrollOrigin {
            savedScrollOrigin = nil
            scrollView.contentView.scroll(to: scrollView.contentView.constrainBoundsRect(
                CGRect(origin: saved, size: scrollView.contentView.bounds.size)
            ).origin)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
    }

    func reload() {
        guard let store = reader.notes else {
            exportButton.isEnabled = false
            filterControl.setLabel(tr("稍后弄懂"), forSegment: SidebarFilter.pendingLater.rawValue)
            sidebarRows = []
            displayedEntries = []
            tableView.reloadData()
            onNotesCountChange?(0)
            return
        }

        // Data visibility banner (Constraint #9)
        if let issue = store.lastLoadIssue {
            loadIssueLabel.stringValue = issue.message
            loadIssueBanner.isHidden = false
        } else {
            loadIssueBanner.isHidden = true
        }

        // Old-version banner (Constraint #2)
        if offlineFingerprint == nil, let pending = reader.pendingOldVersion {
            var msg = tr("有 \(pending.noteCount) 条笔记来自此文件的旧版本")
            if pending.standaloneHighlightCount > 0 {
                msg += tr("（另有 \(pending.standaloneHighlightCount) 条独立高亮不自动搬迁，将留在旧版本）")
            }
            oldVersionLabel.stringValue = msg
            associateButton.isHidden = false
            oldVersionBanner.isHidden = false
        } else if offlineFingerprint == nil, let summary = reader.lastAssociationSummary {
            var msg = tr("已关联旧版本笔记：已定位 \(summary.locatedCount) · 不唯一 \(summary.ambiguousCount) · 未找到 \(summary.notFoundCount)")
            if summary.unmigratedHighlightCount > 0 {
                msg += tr("；另有 \(summary.unmigratedHighlightCount) 条独立高亮留在旧版本")
            }
            oldVersionLabel.stringValue = msg
            associateButton.isHidden = true
            oldVersionBanner.isHidden = false
        } else {
            oldVersionBanner.isHidden = true
        }

        // Offline / missing-file banner (Constraint #3)
        if let offFP = offlineFingerprint, reader.currentFingerprint != offFP {
            let meta = store.documents[offFP]
            let title = meta?.displayName ?? store.notes(for: offFP).first?.documentTitle ?? tr("文档")
            offlineLabel.stringValue = tr("离线阅读「\(title)」的笔记（原 PDF 未打开或不可访问）")
            offlineBanner.isHidden = false
        } else {
            offlineBanner.isHidden = true
        }

        // Notion target / queue status banner (F15/F16)
        if let coord = notionSendCoordinator {
            let totalTasks = coord.queueStore.tasks.count
            let activeTasks = coord.queueStore.unfinishedCount
            openQueueButton.title = totalTasks > 0 ? tr("发送队列 (\(totalTasks))…") : tr("发送队列…")
            openQueueButton.isHidden = (totalTasks == 0 && coord.queueStore.pauseReason == nil)

            if let saveErr = coord.queueStore.lastSaveError {
                notionTargetLabel.stringValue = coord.queueStore.hasUnpersistedPostSendState
                    ? tr("队列写入磁盘失败（已阻止自动重发）：\(saveErr)")
                    : tr("队列保存失败：\(saveErr)")
                resumeQueueButton.isHidden = true
                notionTargetBanner.isHidden = false
            } else if let pause = coord.queueStore.pauseReason {
                notionTargetLabel.stringValue = tr("发送队列已暂停：\(pause.message)")
                resumeQueueButton.isHidden = false
                resumeQueueButton.isEnabled = (coord.connection.state == .connected)
                notionTargetBanner.isHidden = false
            } else if coord.connection.selectedTarget?.kind == .page {
                notionTargetLabel.stringValue = tr("当前目标是页面，发送入口已禁用。请在「设置…」中改选一个数据源。")
                resumeQueueButton.isHidden = true
                notionTargetBanner.isHidden = false
            } else if let rl = coord.activeRateLimitUntil {
                let df = DateFormatter()
                df.dateFormat = "HH:mm:ss"
                notionTargetLabel.stringValue = tr("Notion 限流冷却中（\(df.string(from: rl)) 前全队列暂停发送与核对）。")
                resumeQueueButton.isHidden = true
                notionTargetBanner.isHidden = false
            } else if !coord.networkMonitor.isReachable && activeTasks > 0 {
                notionTargetLabel.stringValue = tr("当前离线，队列中有 \(activeTasks) 条未完成发送任务，联网恢复后将按顺序继续。")
                resumeQueueButton.isHidden = true
                notionTargetBanner.isHidden = false
            } else if let feedback = coord.lastStatusFeedback, !feedback.isEmpty {
                notionTargetLabel.stringValue = feedback
                resumeQueueButton.isHidden = true
                notionTargetBanner.isHidden = false
            } else if activeTasks > 0 {
                notionTargetLabel.stringValue = tr("Notion 队列中有 \(activeTasks) 条待处理任务。")
                resumeQueueButton.isHidden = true
                notionTargetBanner.isHidden = false
            } else {
                resumeQueueButton.isHidden = true
                notionTargetBanner.isHidden = true
            }
            // An empty button row would still take spacing and can stretch the banner over the note list.
            notionBannerButtons.isHidden = openQueueButton.isHidden && resumeQueueButton.isHidden
        } else {
            notionTargetBanner.isHidden = true
        }

        guard let fp = activeFingerprint else {
            exportButton.isEnabled = false
            filterControl.setLabel(tr("稍后弄懂"), forSegment: SidebarFilter.pendingLater.rawValue)
            sidebarRows = []
            displayedEntries = []
            emptyLabel.stringValue = tr("打开 PDF 后即可浏览和管理本书笔记")
            emptyLabel.isHidden = false
            tableView.reloadData()
            onNotesCountChange?(0)
            return
        }

        let bookNotes = store.notes(for: fp)
        let pendingLaterCount = bookNotes.filter { $0.laterStatus == .pending }.count
        filterControl.setLabel(
            pendingLaterCount > 0 ? tr("稍后弄懂 (\(pendingLaterCount))") : tr("稍后弄懂"),
            forSegment: SidebarFilter.pendingLater.rawValue
        )

        let everything = bookNotes.map(NotebookEntry.note)
            + store.pageItems(for: fp).filter(\.isWritten).map(NotebookEntry.item)
        onNotesCountChange?(everything.count)
        exportButton.isEnabled = !everything.isEmpty
        let pageIndices = Set(everything.map(\.pageIndex))
        let layouts = (offlineFingerprint == nil && reader.currentFingerprint == fp)
            ? reader.columnLayouts(forPageIndices: pageIndices)
            : [:]
        let sorted = NoteOrdering.sortEntries(everything, pageLayouts: layouts)

        let query = activeQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        switch activeFilter {
        case .all:
            let filtered = query.isEmpty ? sorted : sorted.filter { $0.matches(query) }
            sidebarRows = filtered.map(SidebarRow.entry)
        case .pendingLater, .resolvedLater:
            let targetStatus: LaterUnderstandingStatus = activeFilter == .pendingLater ? .pending : .resolved
            let filteredNotes = sorted.compactMap(\.readingNote).filter {
                $0.laterStatus == targetStatus && (query.isEmpty || NoteOrdering.matchesQuery($0, query: query))
            }
            let hasOutline: Bool
            let chapterResolver: (ReadingNote) -> (key: String, title: String)?
            if offlineFingerprint == nil, reader.currentFingerprint == fp, let doc = reader.view.document {
                let outlineEntries = ChapterMatcher.chapterEntries(in: doc)
                hasOutline = !outlineEntries.isEmpty
                chapterResolver = { note in
                    guard note.documentFingerprint == fp else { return nil }
                    let y = note.source.allPageRegions.first?.lineRects.first?.cgRect.maxY ?? .greatestFiniteMagnitude
                    guard let idx = ChapterMatcher.currentChapterIndex(in: outlineEntries,
                                                                       pageIndex: note.source.pageIndex,
                                                                       y: y) else {
                        return nil
                    }
                    return ("\(idx)|\(outlineEntries[idx].title)", outlineEntries[idx].title)
                }
            } else {
                hasOutline = filteredNotes.contains {
                    !($0.source.chapterTitle?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                }
                chapterResolver = { _ in nil }
            }
            let sections = NoteOrdering.groupLaterNotes(filteredNotes, hasOutline: hasOutline, chapterKey: chapterResolver)
            sidebarRows = sections.flatMap { section in
                [.sectionHeader(title: section.title, count: section.entries.count)] + section.entries.map(SidebarRow.entry)
            }
        }

        displayedEntries = sidebarRows.compactMap {
            if case let .entry(entry) = $0 { return entry }
            return nil
        }

        if sidebarRows.isEmpty {
            if !query.isEmpty {
                emptyLabel.stringValue = tr("未找到匹配「\(query)」的笔记")
            } else {
                switch activeFilter {
                case .all:
                    emptyLabel.stringValue = tr("本书暂无笔记。选中正文后点「记一笔」即可保存摘录与想法。")
                case .pendingLater:
                    emptyLabel.stringValue = tr("暂无待弄懂的内容。选中文字按 ⌥⌘L 即可先留个记号。")
                case .resolvedLater:
                    emptyLabel.stringValue = tr("还没有标为已弄懂的内容。")
                }
            }
            emptyLabel.isHidden = false
        } else {
            emptyLabel.isHidden = true
        }
        tableView.reloadData()
    }

    @objc private func filterChanged() {
        let next = SidebarFilter(rawValue: filterControl.selectedSegment) ?? .all
        guard next != activeFilter else { return }
        flushPendingEdits()
        activeFilter = next
        reload()
    }

    // MARK: - Inline Editing (Constraint #6)

    func beginEditing(noteID: UUID, mode: InlineEditMode = .thought) {
        flushPendingEdits()
        guard let store = reader.notes,
              let note = store.notes.first(where: { $0.id == noteID }) else { return }
        editingNoteID = noteID
        editingMode = mode
        let initialText = mode == .thought ? note.thought : (note.laterAnswer ?? "")
        editingOriginalText = initialText
        inlineEditorTitle.stringValue = mode == .thought
            ? tr("编辑想法（⌘↩ 或失焦保存，Esc 取消）")
            : tr("写下答案（⌘↩ 或失焦保存，Esc 取消）")
        inlineTextView.placeholderText = mode == .thought
            ? tr("输入想法（留空可仅摘录）… ⌘↩ 保存")
            : tr("写下弄懂后的答案… ⌘↩ 保存")
        inlineTextView.setAccessibilityLabel(mode == .thought ? tr("编辑笔记想法") : tr("写下答案"))
        inlineTextView.string = initialText
        editorUndoManager.removeAllActions()
        inlineEditorContainer.isHidden = false
        window?.makeFirstResponder(inlineTextView)
    }

    func commitActiveEdit() {
        guard let id = editingNoteID else { return }
        if inlineTextView.hasMarkedText() { return }
        let mode = editingMode
        let original = editingOriginalText
        let newText = inlineTextView.string
        editingNoteID = nil
        editingMode = .thought
        inlineEditorContainer.isHidden = true
        editorUndoManager.removeAllActions()
        applyInlineEdit(id: id, mode: mode, original: original, newText: newText)
        if reader.view.document != nil {
            window?.makeFirstResponder(reader.view)
        }
    }

    func cancelActiveEdit() {
        guard editingNoteID != nil else { return }
        if inlineTextView.hasMarkedText() { return }
        editingNoteID = nil
        editingMode = .thought
        inlineEditorContainer.isHidden = true
        inlineTextView.string = ""
        editorUndoManager.removeAllActions()
        if reader.view.document != nil {
            window?.makeFirstResponder(reader.view)
        }
    }

    func flushPendingEdits() {
        guard let id = editingNoteID else { return }
        let mode = editingMode
        let original = editingOriginalText
        let newText = inlineTextView.string
        editingNoteID = nil
        editingMode = .thought
        inlineEditorContainer.isHidden = true
        editorUndoManager.removeAllActions()
        applyInlineEdit(id: id, mode: mode, original: original, newText: newText)
    }

    private func applyInlineEdit(id: UUID, mode: InlineEditMode, original: String, newText: String) {
        switch mode {
        case .thought:
            if newText != original {
                reader.updateNoteThought(id: id, thought: newText, undoManager: window?.undoManager)
            }
        case .answer:
            let normNew = newText.trimmingCharacters(in: .whitespacesAndNewlines)
            let normOrig = original.trimmingCharacters(in: .whitespacesAndNewlines)
            if normNew != normOrig {
                reader.updateLaterAnswer(id: id, answer: newText, undoManager: window?.undoManager)
            }
        }
    }

    func undoManager(for view: NSTextView) -> UndoManager? {
        editorUndoManager
    }

    func textDidEndEditing(_ notification: Notification) {
        if editingNoteID != nil && !inlineTextView.hasMarkedText() {
            commitActiveEdit()
        }
    }

    // MARK: - Search Field Delegate (Constraint #7)

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSTextField, field === searchField else { return }
        // Wait for IME composition to settle before filtering so pinyin intermediates don't flicker.
        if let editor = field.currentEditor() as? NSTextView, editor.hasMarkedText() {
            return
        }
        setSearchQuery(field.stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard control === searchField else { return false }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            if textView.hasMarkedText() { return false }
            if !searchField.stringValue.isEmpty {
                setSearchQuery("")
            } else if reader.view.document != nil {
                window?.makeFirstResponder(reader.view)
            }
            return true
        }
        return false
    }

    // MARK: - Jump & Candidates (Constraints #1, #3, #5)

    /// The book whose notes are listed is the one on screen.
    private var canJump: Bool { offlineFingerprint == nil && reader.view.document != nil }

    @objc private func rowClicked() {
        // The second half of a double-click would only leave the same place in the history again.
        guard (NSApp.currentEvent?.clickCount ?? 1) < 2 else { return }
        open(row: tableView.clickedRow)
    }

    /// A click anywhere on a card goes to its place. Without the file there is nowhere to go; only
    /// the button says so, a click for reading does not.
    func open(row: Int) {
        guard canJump, sidebarRows.indices.contains(row) else { return }
        switch sidebarRows[row] {
        case .sectionHeader: return
        case let .entry(.note(note)): jumpTo(noteID: note.id)
        case let .entry(.item(item)): jumpTo(itemID: item.id)
        }
    }

    func jumpTo(itemID: UUID) {
        dismissCandidates()
        guard canJump else {
            offerToFindTheFile()
            return
        }
        reader.jumpToPageItem(id: itemID)
    }

    /// Written where it stands: on the page, in its own editor.
    func edit(itemID: UUID) {
        flushPendingEdits()
        guard canJump, reader.jumpToPageItem(id: itemID) else { return }
        reader.editPageItem(id: itemID)
    }

    func delete(itemID: UUID) {
        reader.deletePageItem(id: itemID, undoManager: window?.undoManager)
    }

    private func offerToFindTheFile() {
        guard let fp = activeFingerprint else { return }
        let alert = NSAlert()
        alert.messageText = tr("无法跳转回原文")
        alert.informativeText = tr("原 PDF 文件当前未打开或不可访问。您可以继续在此阅读笔记，或重新选择原 PDF 文件。")
        alert.addButton(withTitle: tr("重新选择文件…"))
        alert.addButton(withTitle: tr("取消"))
        if let window {
            alert.beginSheetModal(for: window) { [weak self] resp in
                if resp == .alertFirstButtonReturn {
                    self?.onRequestRelinkFile?(fp)
                }
            }
        } else {
            onRequestRelinkFile?(fp)
        }
    }

    func jumpTo(noteID: UUID) {
        guard let note = displayedNotes.first(where: { $0.id == noteID })
                ?? reader.notes?.notes.first(where: { $0.id == noteID }) else { return }
        dismissCandidates()
        guard canJump else {
            offerToFindTheFile()
            return
        }
        activeJumpTask?.cancel()
        activeJumpTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let outcome = await self.reader.jumpToNote(note)
            if case let .ambiguous(candidates) = outcome {
                self.presentCandidates(candidates, quote: note.source.normalizedQuote)
            }
        }
    }

    private func presentCandidates(_ candidates: [AnchorCandidate], quote: String) {
        currentCandidates = candidates
        for v in candidateList.arrangedSubviews {
            candidateList.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        candidateTitle.stringValue = tr("找到 \(candidates.count) 处匹配，请选择要跳转的位置：")
        for (idx, cand) in candidates.enumerated() {
            var meta = tr("第 \(cand.pageIndex + 1) 页")
            if let col = cand.columnLabel { meta += " · \(col)" }
            let snippet = tr("\(cand.prefix.suffix(18))【\(quote.prefix(24))】\(cand.suffix.prefix(18))")
            let btn = NSButton(title: "\(meta)  \(snippet)", target: self, action: #selector(candidateChosen(_:)))
            btn.tag = idx
            btn.controlSize = .small
            btn.bezelStyle = .rounded
            btn.alignment = .left
            btn.lineBreakMode = .byTruncatingTail
            btn.setAccessibilityLabel(tr("候选位置 \(idx + 1)"))
            candidateList.addArrangedSubview(btn)
            btn.widthAnchor.constraint(equalTo: candidateList.widthAnchor).isActive = true
        }
        candidatePanel.isHidden = false
    }

    @objc private func candidateChosen(_ sender: NSButton) {
        let idx = sender.tag
        guard currentCandidates.indices.contains(idx) else { return }
        let cand = currentCandidates[idx]
        dismissCandidates()
        reader.jumpToCandidate(cand)
    }

    @objc private func dismissCandidates() {
        currentCandidates.removeAll()
        candidatePanel.isHidden = true
    }

    @objc private func clearSearchClicked() {
        setSearchQuery("")
    }

    @objc private func associateClicked() {
        associateButton.isEnabled = false
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.reader.associatePendingOldVersion(undoManager: self.window?.undoManager)
            self.associateButton.isEnabled = true
            self.reload()
        }
    }

    @objc private func relinkClicked() {
        guard let fp = activeFingerprint else { return }
        onRequestRelinkFile?(fp)
    }

    @objc private func saveEditClicked() { commitActiveEdit() }
    @objc private func cancelEditClicked() { cancelActiveEdit() }
    @objc private func openQueueClicked() { onOpenSendQueue?() }
    @objc private func exportClicked() { onExportToObsidian?() }
    @objc private func resumeQueueClicked() {
        guard let coord = notionSendCoordinator else { return }
        Task { @MainActor [weak self] in
            await coord.resumeQueueAfterReconnect()
            self?.reload()
        }
    }

    // MARK: - NSTableViewDataSource & Delegate (Reusable Rows)

    func numberOfRows(in tableView: NSTableView) -> Int {
        sidebarRows.count
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard sidebarRows.indices.contains(row) else { return 86 }
        let note: ReadingNote
        switch sidebarRows[row] {
        case .sectionHeader: return 26
        case let .entry(.item(item)): return itemHeight(item)
        case let .entry(.note(found)): note = found
        }
        let showNotion = notionSendCoordinator != nil || note.notionRecord != nil
        let width = columnWidth
        let key = "\(note.id.uuidString)|\(Int(width))|\(AppLanguage.current.rawValue)|\(showNotion)|\(note.thought.hashValue)|" +
            "\(note.source.normalizedQuote.hashValue)|\(note.translation?.isEmpty == false)|" +
            "\(note.laterStatus?.rawValue ?? "")|\(note.laterAnswer?.hashValue ?? 0)"
        if let cached = heightCache[key] { return cached }
        let height = NoteRowCellView.height(for: note, width: width, showNotionControls: showNotion)
        heightCache[key] = height
        return height
    }

    private func itemHeight(_ item: PageItem) -> CGFloat {
        let width = columnWidth
        let key = "\(item.id.uuidString)|\(Int(width))|\(item.text.hashValue)"
        if let cached = heightCache[key] { return cached }
        let height = PageItemRowView.height(for: item, width: width)
        heightCache[key] = height
        return height
    }

    private var columnWidth: CGFloat {
        let width = tableView.tableColumns.first?.width ?? 0
        return width > 80 ? width : 260
    }

    override func layout() {
        super.layout()
        scrollView.layoutSubtreeIfNeeded()
        let width = columnWidth
        guard width != measuredWidth else { return }
        measuredWidth = width
        heightCache.removeAll()
        if !sidebarRows.isEmpty { tableView.reloadData() }
    }

    static func localDeleteConfirmationText(for note: ReadingNote, activeTask: NotionSendTask? = nil) -> (title: String, message: String) {
        if let task = activeTask {
            switch task.status {
            case .pending, .needsAction:
                return (
                    tr("删除本地笔记"),
                    tr("该笔记有尚未发送的 Notion 队列任务（目标：\(task.targetTitle)）。删除本地笔记将取消该待发送任务（未写入远端）；删除后仍可通过「撤销」恢复本地笔记。")
                )
            case .sending, .unconfirmed:
                return (
                    tr("删除本地笔记（将保留队列核对任务）"),
                    tr("该笔记正在发送或处于待确认状态（目标：\(task.targetTitle)）。删除本地笔记不会取消远端核对，队列将保留该任务记录直至核对完毕，以避免留下无人认领的远端页面。可在「发送队列」中查看结果。")
                )
            case .sent, .cancelled:
                break
            }
        }
        if let record = note.notionRecord {
            switch record.status {
            case .pending:
                return (
                    tr("删除本地笔记"),
                    tr("删除本地笔记将取消其待发送 Notion 任务（未写入远端）；删除后仍可通过「撤销」恢复本地笔记。")
                )
            case .sending, .unconfirmed:
                return (
                    tr("删除本地笔记（将保留队列核对任务）"),
                    tr("该笔记正在发送或待确认，队列将保留任务记录直至核对完毕，避免留下无人认领的远端页面。")
                )
            default:
                break
            }
            if let pageID = record.remotePageID, !pageID.isEmpty {
                return (
                    tr("删除本地笔记"),
                    tr("仅删除本地笔记，不会删除 Notion 远端记录（远端页面 ID：\(pageID)）。删除后仍可通过「撤销」恢复本地笔记。")
                )
            }
        }
        return (
            tr("删除本地笔记"),
            tr("删除本地笔记不会删除 Notion 远端已有记录；删除后可通过「撤销」恢复本地笔记。")
        )
    }

    private func handleDeleteButton(for note: ReadingNote) {
        let activeTask = notionSendCoordinator?.queueStore.activeOrSentTask(forNoteID: note.id)
        let hasActiveOrRecord = (note.notionRecord != nil) || (activeTask != nil)
        if !hasActiveOrRecord {
            if editingNoteID == note.id { cancelActiveEdit() }
            reader.deleteNote(id: note.id, undoManager: window?.undoManager)
            return
        }
        let performDelete = { [weak self] in
            guard let self else { return }
            if self.editingNoteID == note.id { self.cancelActiveEdit() }
            self.reader.deleteNote(id: note.id, undoManager: self.window?.undoManager)
        }
        if let customConfirm = confirmLocalOnlyDelete {
            customConfirm(note, performDelete)
            return
        }
        let text = Self.localDeleteConfirmationText(for: note, activeTask: activeTask)
        let alert = NSAlert()
        alert.messageText = text.title
        alert.informativeText = text.message
        alert.addButton(withTitle: tr("删除本地笔记"))
        alert.addButton(withTitle: tr("取消"))
        if let window {
            alert.beginSheetModal(for: window) { resp in
                if resp == .alertFirstButtonReturn {
                    performDelete()
                }
            }
        } else {
            performDelete()
        }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard sidebarRows.indices.contains(row) else { return nil }
        let note: ReadingNote
        switch sidebarRows[row] {
        case let .sectionHeader(title, count): return sectionHeaderRow(title: title, count: count)
        case let .entry(.item(item)): return itemRow(item)
        case let .entry(.note(found)): note = found
        }
        let cell: NoteRowCellView
        // Text wraps to this width, matching what heightOfRow measured.
        let width = columnWidth
        if let reused = tableView.makeView(withIdentifier: Self.rowID, owner: self) as? NoteRowCellView {
            cell = reused
        } else {
            cell = NoteRowCellView()
            cell.identifier = Self.rowID
        }
        let eligibility = notionSendCoordinator?.sendEligibility(for: note)
        let task = notionSendCoordinator?.queueStore.activeOrSentTask(forNoteID: note.id)
        cell.configure(
            note: note,
            task: task,
            showNotionControls: notionSendCoordinator != nil || note.notionRecord != nil,
            width: width,
            sendEligibility: eligibility,
            onJump: { [weak self] id in self?.jumpTo(noteID: id) },
            onPreview: { [weak self] n in self?.onPreviewNote?(n) },
            onSend: { [weak self] n in self?.onSendNote?(n) },
            onOpenInNotion: { [weak self] n in _ = self?.notionSendCoordinator?.openInNotion(note: n) },
            onCheckRemote: { [weak self] id in
                guard let self, let coord = self.notionSendCoordinator else { return }
                Task { @MainActor [weak self] in
                    _ = await coord.checkRemotePage(noteID: id)
                    self?.reload()
                }
            },
            onCancelTask: { [weak self] id in
                guard let self, let coord = self.notionSendCoordinator else { return }
                Task { @MainActor [weak self] in
                    await coord.cancelNoteTask(noteID: id)
                    self?.reload()
                }
            },
            onRetryTask: { [weak self] id in
                guard let self, let coord = self.notionSendCoordinator else { return }
                Task { @MainActor [weak self] in
                    await coord.retryNoteTask(noteID: id)
                    self?.reload()
                }
            },
            onReconcileTask: { [weak self] id in
                guard let self, let coord = self.notionSendCoordinator else { return }
                Task { @MainActor [weak self] in
                    await coord.reconcileNote(noteID: id)
                    self?.reload()
                }
            },
            onEdit: { [weak self] id in self?.beginEditing(noteID: id, mode: .thought) },
            onWriteAnswer: { [weak self] id in self?.beginEditing(noteID: id, mode: .answer) },
            onResolveLater: { [weak self] id in
                guard let self else { return }
                self.reader.setLaterStatus(id: id, status: .resolved, undoManager: self.window?.undoManager)
            },
            onReopenLater: { [weak self] id in
                guard let self else { return }
                self.reader.setLaterStatus(id: id, status: .pending, undoManager: self.window?.undoManager)
            },
            onDelete: { [weak self] noteToDelete in
                self?.handleDeleteButton(for: noteToDelete)
            }
        )
        return cell
    }

    private func sectionHeaderRow(title: String, count: Int) -> LaterSectionHeaderCellView {
        let cell = tableView.makeView(withIdentifier: Self.sectionRowID, owner: self) as? LaterSectionHeaderCellView
            ?? LaterSectionHeaderCellView()
        cell.identifier = Self.sectionRowID
        cell.configure(title: title, count: count)
        return cell
    }

    private func itemRow(_ item: PageItem) -> PageItemRowView {
        let row = tableView.makeView(withIdentifier: Self.itemRowID, owner: self) as? PageItemRowView ?? PageItemRowView()
        row.identifier = Self.itemRowID
        row.onJump = { [weak self] id in self?.jumpTo(itemID: id) }
        row.onEdit = { [weak self] id in self?.edit(itemID: id) }
        row.onDelete = { [weak self] id in self?.delete(itemID: id) }
        row.configure(item, width: columnWidth, canEdit: canJump)
        return row
    }
}

private final class NoteRowCellView: NSTableCellView {
    private static let quoteFont = NSFont.systemFont(ofSize: 12, weight: .medium)
    private static let thoughtFont = NSFont.systemFont(ofSize: 12)
    /// Status bar (3) + leading gap (9) + trailing padding (8).
    private static let horizontalChrome: CGFloat = 20
    private static let measure: NSTextField = {
        let field = NSTextField(wrappingLabelWithString: "")
        field.isSelectable = false
        return field
    }()

    private static func textHeight(_ text: String, font: NSFont, width: CGFloat) -> CGFloat {
        measure.font = font
        let area = NSRect(x: 0, y: 0, width: max(40, width), height: 10_000)
        measure.stringValue = "测" /* kept: measured */
        let line = ceil(measure.cell?.cellSize(forBounds: area).height ?? 16)
        measure.stringValue = text
        let full = ceil(measure.cell?.cellSize(forBounds: area).height ?? line)
        return min(full, line * 2)
    }

    private static func quoteText(_ note: ReadingNote) -> String { tr("「\(note.source.normalizedQuote)」") }

    private static let measureBadge: NSTextField = {
        let field = NSTextField(labelWithString: "")
        field.font = .systemFont(ofSize: 10.5, weight: .semibold)
        field.lineBreakMode = .byTruncatingTail
        field.usesSingleLineMode = true
        return field
    }()
    private static let measurePill: PillButton = {
        let btn = PillButton(title: "", target: nil, action: nil)
        btn.controlSize = .small
        btn.restyle()
        return btn
    }()

    private static func laterBadgeTitle(for status: LaterUnderstandingStatus) -> String {
        status == .pending ? tr("稍后弄懂") : tr("已弄懂")
    }

    private static func laterItemSizes(for status: LaterUnderstandingStatus, hasAnswer: Bool) -> [CGSize] {
        measureBadge.stringValue = laterBadgeTitle(for: status)
        measureBadge.invalidateIntrinsicContentSize()
        let badgeSize = LeadingFlowView.measuredFrameSize(of: measureBadge)

        measurePill.title = hasAnswer ? tr("改答案") : tr("写答案")
        measurePill.invalidateIntrinsicContentSize()
        let answerSize = LeadingFlowView.measuredFrameSize(of: measurePill)

        measurePill.title = status == .pending ? tr("已弄懂") : tr("重新打开")
        measurePill.invalidateIntrinsicContentSize()
        let toggleSize = LeadingFlowView.measuredFrameSize(of: measurePill)

        return [badgeSize, answerSize, toggleSize]
    }

    /// Mirrors the constraints below: 1pt card inset + 8pt padding top and bottom, 4pt between blocks.
    static func height(for note: ReadingNote, width: CGFloat, showNotionControls: Bool) -> CGFloat {
        let textWidth = width - horizontalChrome
        var height: CGFloat = 18 + 22 + 4 + textHeight(quoteText(note), font: quoteFont, width: textWidth)
        let thought = note.thought.trimmingCharacters(in: .whitespacesAndNewlines)
        if !thought.isEmpty { height += 4 + textHeight(thought, font: thoughtFont, width: textWidth) }
        if note.translation?.isEmpty == false { height += 4 + 15 }
        let trimmedAnswer = note.laterAnswer?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedAnswer.isEmpty {
            height += 4 + textHeight(tr("答：\(trimmedAnswer)"), font: thoughtFont, width: textWidth)
        }
        if let status = note.laterStatus {
            let sizes = laterItemSizes(for: status, hasAnswer: !trimmedAnswer.isEmpty)
            let rowHeight = LeadingFlowView.layout(sizes: sizes, in: textWidth).height
            height += 4 + rowHeight
        }
        if showNotionControls { height += 4 + 24 }
        return height
    }

    private let card = SurfaceView(fill: Theme.cardSurface, stroke: Theme.cardBorder, radius: 10)
    private let statusBar = SurfaceView(fill: Theme.accentAmber, radius: 1.5)
    private let statusDot = SurfaceView(fill: Theme.accentAmber, radius: 3)
    private let moreButton = IconButton(symbol: "ellipsis.circle", label: tr("更多操作"))
    private lazy var quoteHeight = quoteLabel.heightAnchor.constraint(equalToConstant: 16)
    private lazy var thoughtHeight = thoughtLabel.heightAnchor.constraint(equalToConstant: 16)
    private lazy var laterAnswerHeight = laterAnswerLabel.heightAnchor.constraint(equalToConstant: 16)
    private lazy var laterRowHeight = laterActionRow.heightAnchor.constraint(equalToConstant: 24)
    private var hoverControls: [NSView] = []
    private let metaLabel = NSTextField(labelWithString: "")
    private let quoteLabel = NSTextField(wrappingLabelWithString: "")
    private let thoughtLabel = NSTextField(wrappingLabelWithString: "")
    private let laterAnswerLabel = NSTextField(wrappingLabelWithString: "")
    private let translationLabel = NSTextField(labelWithString: "")
    private let laterActionRow = LeadingFlowView()
    private let laterStatusBadge = NSTextField(labelWithString: "")
    private let answerButton = PillButton(title: tr("写答案"), target: nil, action: nil)
    private let resolveButton = PillButton(title: tr("已弄懂"), target: nil, action: nil)
    private let reopenButton = PillButton(title: tr("重新打开"), target: nil, action: nil)
    private let notionStatusLabel = NSTextField(labelWithString: "")
    private let sendButton = PillButton(title: tr("发送到 Notion…"), target: nil, action: nil)
    private let cancelSendButton = PillButton(title: tr("取消"), target: nil, action: nil)
    private let retrySendButton = PillButton(title: tr("重试"), target: nil, action: nil)
    private let reconcileRemoteButton = PillButton(title: tr("核对远端"), target: nil, action: nil)
    private let resolveUnconfirmedButton = PillButton(title: tr("确认状态…"), target: nil, action: nil)
    private let openNotionButton = PillButton(title: tr("在 Notion 中查看"), target: nil, action: nil)
    private let checkRemoteButton = PillButton(title: tr("检查远端"), target: nil, action: nil)
    private let notionRow = NSStackView()
    private let jumpButton = IconButton(symbol: "arrow.uturn.backward", label: tr("回原文"))
    private let previewButton = IconButton(symbol: "eye", label: tr("预览"))
    private let editButton = IconButton(symbol: "pencil", label: tr("编辑"))
    private let deleteButton = IconButton(symbol: "trash", label: tr("删除"))

    private var note: ReadingNote?
    private var overflow: [NSButton] = []
    private var noteID: UUID?
    private var onJump: ((UUID) -> Void)?
    private var onPreview: ((ReadingNote) -> Void)?
    private var onSend: ((ReadingNote) -> Void)?
    private var onOpenInNotion: ((ReadingNote) -> Void)?
    private var onCheckRemote: ((UUID) -> Void)?
    private var onCancelTask: ((UUID) -> Void)?
    private var onRetryTask: ((UUID) -> Void)?
    private var onReconcileTask: ((UUID) -> Void)?
    private var onEdit: ((UUID) -> Void)?
    private var onWriteAnswer: ((UUID) -> Void)?
    private var onResolveLater: ((UUID) -> Void)?
    private var onReopenLater: ((UUID) -> Void)?
    private var onDelete: ((ReadingNote) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        card.translatesAutoresizingMaskIntoConstraints = false

        metaLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
        metaLabel.textColor = Theme.textSecondary
        metaLabel.lineBreakMode = .byTruncatingTail
        metaLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        quoteLabel.font = Self.quoteFont
        thoughtLabel.font = Self.thoughtFont
        thoughtLabel.textColor = .labelColor
        laterAnswerLabel.font = Self.thoughtFont
        laterAnswerLabel.textColor = Theme.textSecondary
        for label in [quoteLabel, thoughtLabel, laterAnswerLabel] {
            label.isSelectable = false
            label.maximumNumberOfLines = 2
            label.cell?.truncatesLastVisibleLine = true
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            label.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        }

        laterStatusBadge.font = .systemFont(ofSize: 10.5, weight: .semibold)
        laterStatusBadge.lineBreakMode = .byTruncatingTail
        laterStatusBadge.usesSingleLineMode = true
        laterStatusBadge.setContentHuggingPriority(.required, for: .horizontal)
        laterStatusBadge.setContentCompressionResistancePriority(.required, for: .horizontal)

        translationLabel.font = .systemFont(ofSize: 11)
        translationLabel.textColor = Theme.textSecondary
        translationLabel.lineBreakMode = .byTruncatingTail
        translationLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        notionStatusLabel.font = .systemFont(ofSize: 10.5, weight: .medium)
        notionStatusLabel.textColor = Theme.textSecondary
        notionStatusLabel.lineBreakMode = .byTruncatingTail
        notionStatusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        for (btn, sel, label) in [(jumpButton, #selector(jumpClicked), tr("回到原文")),
                                  (previewButton, #selector(previewClicked), tr("Notion 发送预览")),
                                  (editButton, #selector(editClicked), tr("编辑笔记")),
                                  (deleteButton, #selector(deleteClicked), tr("删除笔记")),
                                  (answerButton, #selector(answerClicked), tr("写答案")),
                                  (resolveButton, #selector(resolveClicked), tr("已弄懂")),
                                  (reopenButton, #selector(reopenClicked), tr("重新打开")),
                                  (sendButton, #selector(sendClicked), tr("发送到 Notion")),
                                  (cancelSendButton, #selector(cancelSendClicked), tr("取消发送任务")),
                                  (retrySendButton, #selector(retrySendClicked), tr("手动重试发送")),
                                  (reconcileRemoteButton, #selector(reconcileRemoteClicked), tr("核对远端状态")),
                                  (resolveUnconfirmedButton, #selector(sendClicked), tr("确认待确认状态")),
                                  (openNotionButton, #selector(openNotionClicked), tr("在 Notion 中查看")),
                                  (checkRemoteButton, #selector(checkRemoteClicked), tr("检查远端"))] {
            btn.target = self
            btn.action = sel
            btn.setAccessibilityLabel(label)
        }
        for pill in [answerButton, resolveButton, reopenButton,
                     sendButton, cancelSendButton, retrySendButton, reconcileRemoteButton,
                     resolveUnconfirmedButton, openNotionButton, checkRemoteButton] {
            pill.controlSize = .small
            pill.restyle()
        }
        let teal = Theme.dynamic(Theme.hex(0x0F766E), Theme.hex(0x5EEAD4))
        answerButton.tint = teal
        resolveButton.tint = Theme.statusGreen
        reopenButton.tint = teal
        cancelSendButton.tint = Theme.textSecondary
        resolveUnconfirmedButton.tint = Theme.statusOrange
        moreButton.target = self
        moreButton.action = #selector(showMoreMenu)

        let header = NSStackView(views: [metaLabel, NSView(), jumpButton, previewButton, editButton, deleteButton])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 2
        header.setHuggingPriority(.defaultLow, for: .horizontal)
        hoverControls = [jumpButton, previewButton, editButton, deleteButton]

        statusDot.translatesAutoresizingMaskIntoConstraints = false
        notionRow.setViews([
            statusDot, notionStatusLabel, NSView(),
            sendButton, retrySendButton, reconcileRemoteButton, resolveUnconfirmedButton,
            cancelSendButton, openNotionButton, checkRemoteButton, moreButton
        ], in: .leading)
        notionRow.orientation = .horizontal
        notionRow.alignment = .centerY
        notionRow.spacing = 5

        let stack = NSStackView(views: [header, quoteLabel, thoughtLabel, translationLabel,
                                        laterAnswerLabel, laterActionRow, notionRow])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        for v in [header, quoteLabel, thoughtLabel, translationLabel, laterAnswerLabel, laterActionRow, notionRow] {
            v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        statusBar.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(statusBar)
        card.addSubview(stack)
        addSubview(card)
        let bottom = stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -8)
        bottom.priority = .defaultHigh
        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: topAnchor, constant: 1),
            card.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1),
            card.leadingAnchor.constraint(equalTo: leadingAnchor),
            card.trailingAnchor.constraint(equalTo: trailingAnchor),
            statusBar.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 4),
            statusBar.topAnchor.constraint(equalTo: card.topAnchor, constant: 8),
            statusBar.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -8),
            statusBar.widthAnchor.constraint(equalToConstant: 3),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 8),
            bottom,
            stack.leadingAnchor.constraint(equalTo: statusBar.trailingAnchor, constant: 5),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -8),
            header.heightAnchor.constraint(equalToConstant: 22),
            notionRow.heightAnchor.constraint(equalToConstant: 24),
            translationLabel.heightAnchor.constraint(equalToConstant: 15),
            statusDot.widthAnchor.constraint(equalToConstant: 6),
            statusDot.heightAnchor.constraint(equalToConstant: 6),
            quoteHeight,
            thoughtHeight,
            laterAnswerHeight,
            laterRowHeight
        ])
        setHovering(false)
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    func configure(note: ReadingNote,
                   task: NotionSendTask?,
                   showNotionControls: Bool,
                   width: CGFloat,
                   sendEligibility: NotionSendCoordinator.SendEligibility?,
                   onJump: @escaping (UUID) -> Void,
                   onPreview: @escaping (ReadingNote) -> Void,
                   onSend: @escaping (ReadingNote) -> Void,
                   onOpenInNotion: @escaping (ReadingNote) -> Void,
                   onCheckRemote: @escaping (UUID) -> Void,
                   onCancelTask: @escaping (UUID) -> Void,
                   onRetryTask: @escaping (UUID) -> Void,
                   onReconcileTask: @escaping (UUID) -> Void,
                   onEdit: @escaping (UUID) -> Void,
                   onWriteAnswer: @escaping (UUID) -> Void,
                   onResolveLater: @escaping (UUID) -> Void,
                   onReopenLater: @escaping (UUID) -> Void,
                   onDelete: @escaping (ReadingNote) -> Void) {
        self.note = note
        self.noteID = note.id
        self.onJump = onJump
        self.onPreview = onPreview
        self.onSend = onSend
        self.onOpenInNotion = onOpenInNotion
        self.onCheckRemote = onCheckRemote
        self.onCancelTask = onCancelTask
        self.onRetryTask = onRetryTask
        self.onReconcileTask = onReconcileTask
        self.onEdit = onEdit
        self.onWriteAnswer = onWriteAnswer
        self.onResolveLater = onResolveLater
        self.onReopenLater = onReopenLater
        self.onDelete = onDelete

        var metaParts: [String] = []
        if note.source.spansMultiplePages {
            metaParts.append(tr("第 \(note.source.pageIndex + 1)–\(note.source.endPageIndex + 1) 页"))
        } else {
            metaParts.append(tr("第 \(note.source.pageIndex + 1) 页"))
        }
        if let printed = note.source.printedPageLabel, !printed.isEmpty {
            metaParts.append(tr("印刷页 \(printed)"))
        }
        if note.source.isRecognized { metaParts.append(tr("识别自扫描页")) }
        if let chapter = note.source.chapterTitle, !chapter.isEmpty {
            metaParts.append(chapter)
        }
        metaLabel.stringValue = metaParts.joined(separator: " · ")

        let textWidth = width - Self.horizontalChrome
        quoteLabel.stringValue = Self.quoteText(note)
        quoteLabel.toolTip = note.source.rawQuote
        quoteLabel.preferredMaxLayoutWidth = textWidth
        quoteHeight.constant = Self.textHeight(quoteLabel.stringValue, font: Self.quoteFont, width: textWidth)

        let trimmedThought = note.thought.trimmingCharacters(in: .whitespacesAndNewlines)
        thoughtLabel.isHidden = trimmedThought.isEmpty
        thoughtLabel.stringValue = trimmedThought
        thoughtLabel.preferredMaxLayoutWidth = textWidth
        thoughtHeight.constant = Self.textHeight(trimmedThought, font: Self.thoughtFont, width: textWidth)

        if let translation = note.translation, !translation.isEmpty {
            let src = note.translationSource.map { tr("（\(tr(stored: $0))）") } ?? ""
            translationLabel.stringValue = tr("译：\(translation)\(src)")
            translationLabel.isHidden = false
        } else {
            translationLabel.isHidden = true
        }

        let trimmedAnswer = note.laterAnswer?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let hasAnswer = !trimmedAnswer.isEmpty
        laterAnswerLabel.isHidden = !hasAnswer
        laterAnswerHeight.isActive = hasAnswer
        if hasAnswer {
            let answerText = tr("答：\(trimmedAnswer)")
            laterAnswerLabel.stringValue = answerText
            laterAnswerLabel.preferredMaxLayoutWidth = textWidth
            laterAnswerHeight.constant = Self.textHeight(answerText, font: Self.thoughtFont, width: textWidth)
        } else {
            laterAnswerLabel.stringValue = ""
        }

        let teal = Theme.dynamic(Theme.hex(0x0F766E), Theme.hex(0x5EEAD4))
        if let status = note.laterStatus {
            laterActionRow.isHidden = false
            laterRowHeight.isActive = true
            laterStatusBadge.stringValue = Self.laterBadgeTitle(for: status)
            laterStatusBadge.textColor = status == .pending ? teal : Theme.statusGreen
            laterStatusBadge.invalidateIntrinsicContentSize()
            let answerTitle = hasAnswer ? tr("改答案") : tr("写答案")
            answerButton.title = answerTitle
            answerButton.setAccessibilityLabel(answerTitle)
            answerButton.restyle()

            let resolveTitle = tr("已弄懂")
            resolveButton.title = resolveTitle
            resolveButton.setAccessibilityLabel(resolveTitle)
            resolveButton.restyle()

            let reopenTitle = tr("重新打开")
            reopenButton.title = reopenTitle
            reopenButton.setAccessibilityLabel(reopenTitle)
            reopenButton.restyle()

            resolveButton.isHidden = status != .pending
            reopenButton.isHidden = status != .resolved
            let activeToggle: NSView = status == .pending ? resolveButton : reopenButton
            laterActionRow.preferredWidth = textWidth
            laterActionRow.items = [laterStatusBadge, answerButton, activeToggle]
            laterActionRow.invalidateIntrinsicContentSize()
            laterRowHeight.constant = LeadingFlowView.layout(
                sizes: Self.laterItemSizes(for: status, hasAnswer: hasAnswer),
                in: textWidth
            ).height
        } else {
            laterActionRow.isHidden = true
            laterRowHeight.isActive = false
            laterActionRow.items = []
        }

        notionRow.isHidden = !showNotionControls
        for view in [statusDot, notionStatusLabel, sendButton, cancelSendButton, retrySendButton,
                     reconcileRemoteButton, resolveUnconfirmedButton, openNotionButton,
                     checkRemoteButton, moreButton] as [NSView] {
            view.isHidden = !showNotionControls
        }
        previewButton.isHidden = showNotionControls  // lives in the ⋯ menu when the Notion row exists
        if let status = note.laterStatus {
            applyStatusColor(status == .pending ? teal : Theme.statusGreen)
        } else {
            applyStatusColor(Theme.accentAmber)
        }
        setHovering(isPointerInside)
        if showNotionControls {
            let status: NotionNoteSyncStatus
            if let task {
                switch task.status {
                case .pending: status = .pending
                case .sending: status = .sending
                case .sent: status = .sent
                case .needsAction: status = .needsAction
                case .unconfirmed: status = .unconfirmed
                case .cancelled: status = .cancelled
                }
            } else {
                status = note.notionRecord?.status ?? .unsent
            }

            let boundTarget = task?.targetTitle ?? note.notionRecord?.targetTitle
            let targetSuffix = (status != .unsent && boundTarget?.isEmpty == false) ? " → \(boundTarget!)" : ""
            let isModifiedAfterSend = NoteStore.isModifiedAfterSend(note)
            let isModifiedSinceSnap = NoteStore.isModifiedSinceSnapshot(note)

            if status == .sent && isModifiedAfterSend {
                notionStatusLabel.stringValue = tr("已发送\(targetSuffix) · 笔记已修改")
                applyStatusColor(Theme.statusOrange)
            } else if (status == .pending || status == .needsAction) && isModifiedSinceSnap {
                notionStatusLabel.stringValue = tr("\(status.displayText)\(targetSuffix) · 笔记已修改")
                applyStatusColor(Theme.statusOrange)
            } else {
                notionStatusLabel.stringValue = status.displayText + targetSuffix
                switch status {
                case .unsent:
                    // Blue bar with a grey dot, so "not sent yet" does not read like the orange "needs action".
                    applyStatusColor(Theme.statusBlue)
                    statusDot.fill = .systemGray
                    notionStatusLabel.textColor = Theme.textSecondary
                case .pending, .sending: applyStatusColor(Theme.statusBlue)
                case .sent: applyStatusColor(Theme.statusGreen)
                case .needsAction: applyStatusColor(Theme.statusOrange)
                case .unconfirmed: applyStatusColor(Theme.statusRed)
                case .cancelled: applyStatusColor(Theme.textSecondary)
                }
            }
            notionStatusLabel.toolTip = task?.reconcileBlockedReason ?? task?.lastError ?? note.notionRecord?.lastErrorMessage

            switch sendEligibility {
            case .ready:
                sendButton.isHidden = (status == .needsAction)
                sendButton.isEnabled = true
                sendButton.title = tr("发送到 Notion…")
                sendButton.toolTip = tr("打开单条发送确认面板")
            case .alreadySent:
                sendButton.isHidden = false
                sendButton.isEnabled = true
                sendButton.title = tr("发送到 Notion…")
                sendButton.toolTip = tr("查看已发送位置（不会重复发送）")
            case let .disabled(reason):
                sendButton.isHidden = (status == .unconfirmed || status == .pending || status == .sending)
                sendButton.isEnabled = false
                sendButton.title = tr("发送到 Notion…")
                sendButton.toolTip = reason
            case nil:
                sendButton.isHidden = true
            }

            cancelSendButton.isHidden = !(status == .pending || status == .sending || status == .needsAction)
            retrySendButton.isHidden = (status != .needsAction)
            let canAutoReconcile = (status == .unconfirmed && (task?.localIDPropertyID?.isEmpty == false))
            reconcileRemoteButton.isHidden = !canAutoReconcile
            resolveUnconfirmedButton.isHidden = (status != .unconfirmed)

            let validURL = NotionURLValidator.validatedNotionHTTPSURL(task?.remotePageURL ?? note.notionRecord?.pageURL) != nil
            openNotionButton.isHidden = !validURL
            openNotionButton.isEnabled = validURL

            let hasRemoteID = !((task?.remotePageID ?? note.notionRecord?.remotePageID)?.isEmpty ?? true)
            checkRemoteButton.isHidden = !(status == .sent && hasRemoteID)
            checkRemoteButton.isEnabled = (status == .sent && hasRemoteID)
            collapseActions()
        }
    }

    /// The visibility rules above decide which actions exist; the row shows only the most
    /// relevant one and the rest move into the ⋯ menu.
    private func collapseActions() {
        let ranked = [reconcileRemoteButton, resolveUnconfirmedButton, retrySendButton, openNotionButton,
                      cancelSendButton, sendButton, checkRemoteButton]
        let available = ranked.filter { !$0.isHidden }
        overflow = Array(available.dropFirst())
        for button in overflow { button.isHidden = true }
        available.first?.invalidateIntrinsicContentSize()
    }

    @objc private func showMoreMenu() {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for button in overflow + [previewButton as NSButton] {
            let title = button === previewButton ? tr("Notion 发送预览") : button.title
            let item = NSMenuItem(title: title, action: button.action, keyEquivalent: "")
            item.target = self
            item.isEnabled = button.isEnabled
            item.toolTip = button.toolTip
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: moreButton.bounds.maxY + 4), in: moreButton)
    }

    private func applyStatusColor(_ color: NSColor) {
        statusBar.fill = color
        statusDot.fill = color
        notionStatusLabel.textColor = color
    }

    // MARK: Hover

    private var isPointerInside: Bool {
        guard let window else { return false }
        return visibleRect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    /// Icon actions stay in the view tree (keyboard / VoiceOver reach them); only opacity changes.
    private func setHovering(_ hovering: Bool) {
        hoverControls.forEach { $0.alphaValue = hovering ? 1 : 0 }
        card.stroke = hovering ? Theme.divider : Theme.cardBorder
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                       owner: self))
        setHovering(isPointerInside)
    }

    override func mouseEntered(with event: NSEvent) { setHovering(true) }
    override func mouseExited(with event: NSEvent) { setHovering(false) }

    @objc private func jumpClicked() { if let id = noteID { onJump?(id) } }
    @objc private func previewClicked() { if let note { onPreview?(note) } }
    @objc private func sendClicked() { if let note { onSend?(note) } }
    @objc private func cancelSendClicked() { if let id = noteID { onCancelTask?(id) } }
    @objc private func retrySendClicked() { if let id = noteID { onRetryTask?(id) } }
    @objc private func reconcileRemoteClicked() { if let id = noteID { onReconcileTask?(id) } }
    @objc private func openNotionClicked() { if let note { onOpenInNotion?(note) } }
    @objc private func checkRemoteClicked() { if let id = noteID { onCheckRemote?(id) } }
    @objc private func editClicked() { if let id = noteID { onEdit?(id) } }
    @objc private func answerClicked() { if let id = noteID { onWriteAnswer?(id) } }
    @objc private func resolveClicked() { if let id = noteID { onResolveLater?(id) } }
    @objc private func reopenClicked() { if let id = noteID { onReopenLater?(id) } }
    @objc private func deleteClicked() { if let note { onDelete?(note) } }
}

private final class LaterSectionHeaderCellView: NSTableCellView {
    private let titleLabel = NSTextField(labelWithString: "")
    private let countLabel = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        titleLabel.font = .systemFont(ofSize: 11.5, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        countLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        countLabel.textColor = Theme.textSecondary
        countLabel.setContentHuggingPriority(.required, for: .horizontal)
        countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let row = NSStackView(views: [titleLabel, NSView(), countLabel])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2)
        ])
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    func configure(title: String, count: Int) {
        titleLabel.stringValue = title
        titleLabel.toolTip = title
        countLabel.stringValue = "\(count)"
    }
}

private final class LeadingFlowView: NSView {
    var preferredWidth: CGFloat = 240
    var items: [NSView] = [] {
        didSet {
            guard oldValue.count != items.count || !zip(oldValue, items).allSatisfy({ $0 === $1 }) else {
                needsLayout = true
                return
            }
            oldValue.forEach { $0.removeFromSuperview() }
            items.forEach { addSubview($0) }
            needsLayout = true
        }
    }

    override var isFlipped: Bool { true }

    override var intrinsicContentSize: NSSize {
        let width = bounds.width > 0 ? bounds.width : preferredWidth
        let height = Self.layout(sizes: items.map(Self.measuredFrameSize(of:)), in: width).height
        return NSSize(width: NSView.noIntrinsicMetric, height: height)
    }

    /// Converts a view's intrinsic alignment size into the full frame size needed for manual frame
    /// layout (including `NSTextField` alignment rect / cell padding insets so labels don't truncate).
    static func measuredFrameSize(of view: NSView) -> CGSize {
        let intr = view.intrinsicContentSize
        let base = CGSize(
            width: intr.width == NSView.noIntrinsicMetric ? view.fittingSize.width : intr.width,
            height: intr.height == NSView.noIntrinsicMetric ? view.fittingSize.height : intr.height
        )
        var size = view.frame(forAlignmentRect: NSRect(origin: .zero, size: base)).size
        if let textField = view as? NSTextField, let cellSize = textField.cell?.cellSize {
            size.width = max(size.width, cellSize.width)
            size.height = max(size.height, cellSize.height)
        }
        return CGSize(width: ceil(size.width), height: ceil(size.height))
    }

    static func layout(sizes: [CGSize], in width: CGFloat, spacing: CGFloat = 5, lineSpacing: CGFloat = 4) -> (frames: [CGRect], height: CGFloat) {
        let maxWidth = max(1, width)
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var rowStart = 0

        func alignRow(end: Int, height: CGFloat) {
            for idx in rowStart..<end {
                let f = frames[idx]
                frames[idx].origin.y = y + floor((height - f.height) / 2)
            }
        }

        for own in sizes {
            let size = CGSize(width: min(ceil(own.width), maxWidth), height: ceil(own.height))
            if x > 0, x + spacing + size.width > maxWidth {
                alignRow(end: frames.count, height: rowHeight)
                y += rowHeight + lineSpacing
                x = 0
                rowHeight = 0
                rowStart = frames.count
            }
            let originX = x > 0 ? x + spacing : 0
            frames.append(CGRect(x: originX, y: y, width: size.width, height: size.height))
            x = originX + size.width
            rowHeight = max(rowHeight, size.height)
        }
        alignRow(end: frames.count, height: rowHeight)
        return (frames, max(22, y + rowHeight))
    }

    override func layout() {
        super.layout()
        let width = bounds.width > 0 ? bounds.width : preferredWidth
        guard width > 0 else { return }
        let result = Self.layout(sizes: items.map(Self.measuredFrameSize(of:)), in: width)
        for (item, frame) in zip(items, result.frames) {
            item.frame = frame
        }
    }
}

private final class CandidateStackView: NSStackView {
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
        Theme.statusBlue.withAlphaComponent(0.09).setFill()
        path.fill()
        Theme.statusBlue.withAlphaComponent(0.45).setStroke()
        path.stroke()
    }
}
