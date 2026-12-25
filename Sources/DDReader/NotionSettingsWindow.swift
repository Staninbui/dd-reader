import AppKit

@MainActor
final class NotionSettingsWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    private static let rowID = NSUserInterfaceItemIdentifier("DDReaderNotionTargetRow")

    let controller: NotionConnectionController

    let statusLabel = NSTextField(wrappingLabelWithString: "")
    let detailLabel = NSTextField(wrappingLabelWithString: "")
    let nextStepLabel = NSTextField(wrappingLabelWithString: "")
    private lazy var feedbackBanner = StatusBanner(content: fullWidthStack([statusLabel, detailLabel, nextStepLabel], spacing: 3))

    let tokenField = NSSecureTextField()
    let connectButton = NSButton(title: tr("连接并检查"), target: nil, action: nil)
    let recheckButton = NSButton(title: tr("重新检查"), target: nil, action: nil)
    let disconnectButton = NSButton(title: tr("断开连接"), target: nil, action: nil)

    let selectedTargetLabel = NSTextField(wrappingLabelWithString: tr("当前目标：未选择"))
    let verifyTargetButton = NSButton(title: tr("检查目标"), target: nil, action: nil)
    let searchField = NSTextField()
    let searchButton = NSButton(title: tr("搜索目标"), target: nil, action: nil)
    let loadMoreButton = NSButton(title: tr("加载更多"), target: nil, action: nil)
    let tableView = NSTableView()
    private let scrollView = NSScrollView()
    private let emptyTargetsLabel = NSTextField(labelWithString: tr("连接后可在此搜索并选择已授权的页面或数据源"))

    init(controller: NotionConnectionController) {
        self.controller = controller
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 620),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = tr("Notion 设置")
        win.backgroundColor = Theme.chrome
        win.isReleasedWhenClosed = false
        win.minSize = NSSize(width: 480, height: 440)
        super.init(window: win)
        buildUI()
        controller.addObserver { [weak self] in
            self?.refresh()
        }
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("Programmatic window controller") }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        window?.makeKeyAndOrderFront(sender)
        refresh()
    }

    private func buildUI() {
        guard let content = window?.contentView else { return }

        let heading = NSTextField(labelWithString: tr("Notion 连接与目标"))
        heading.font = .systemFont(ofSize: 15, weight: .semibold)

        let caption = NSTextField(wrappingLabelWithString: tr("个人集成令牌仅保存在本机系统钥匙串（不同步）。连接检查与目标选择只读取信息；只有在你确认发送笔记时才会写入。"))
        caption.font = .systemFont(ofSize: 11.5)
        caption.textColor = Theme.textSecondary

        // Status banner
        statusLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        detailLabel.font = .systemFont(ofSize: 12)
        nextStepLabel.font = .systemFont(ofSize: 11.5)
        nextStepLabel.textColor = Theme.textSecondary

        // Token row (masked NSSecureTextField; cleared on success)
        let tokenCaption = NSTextField(labelWithString: tr("个人集成令牌："))
        tokenCaption.font = .systemFont(ofSize: 12, weight: .medium)
        tokenField.placeholderString = tr("粘贴 Notion 内部集成令牌")
        tokenField.setAccessibilityLabel(tr("Notion 个人集成令牌"))
        tokenField.toolTip = tr("令牌存进本机钥匙串，验证通过后输入框自动清空")
        tokenField.delegate = self

        connectButton.bezelStyle = .rounded
        connectButton.target = self
        connectButton.action = #selector(connectClicked)
        connectButton.setAccessibilityLabel(tr("连接并检查"))

        recheckButton.bezelStyle = .rounded
        recheckButton.target = self
        recheckButton.action = #selector(recheckClicked)
        recheckButton.setAccessibilityLabel(tr("重新检查连接"))

        disconnectButton.bezelStyle = .rounded
        disconnectButton.target = self
        disconnectButton.action = #selector(disconnectClicked)
        disconnectButton.setAccessibilityLabel(tr("断开连接"))

        let tokenActionRow = NSStackView(views: [connectButton, recheckButton, disconnectButton, NSView()])
        tokenActionRow.orientation = .horizontal
        tokenActionRow.spacing = 8

        // Target section
        let targetHeader = NSTextField(labelWithString: tr("目标页面 / 数据源"))
        targetHeader.font = .systemFont(ofSize: 13, weight: .semibold)

        selectedTargetLabel.font = .systemFont(ofSize: 12)
        verifyTargetButton.controlSize = .small
        verifyTargetButton.bezelStyle = .rounded
        verifyTargetButton.target = self
        verifyTargetButton.action = #selector(verifyTargetClicked)
        verifyTargetButton.setAccessibilityLabel(tr("检查已选目标"))

        let selectedRow = NSStackView(views: [selectedTargetLabel, NSView(), verifyTargetButton])
        selectedRow.orientation = .horizontal
        selectedRow.alignment = .centerY
        selectedRow.spacing = 8

        searchField.placeholderString = tr("按关键字过滤可访问的页面或数据源…")
        searchField.setAccessibilityLabel(tr("过滤 Notion 目标"))
        searchField.delegate = self
        searchButton.controlSize = .small
        searchButton.bezelStyle = .rounded
        searchButton.target = self
        searchButton.action = #selector(searchClicked)
        loadMoreButton.controlSize = .small
        loadMoreButton.bezelStyle = .rounded
        loadMoreButton.target = self
        loadMoreButton.action = #selector(loadMoreClicked)

        let searchRow = NSStackView(views: [searchField, searchButton, loadMoreButton])
        searchRow.orientation = .horizontal
        searchRow.alignment = .centerY
        searchRow.spacing = 6

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("target"))
        col.resizingMask = .autoresizingMask
        tableView.addTableColumn(col)
        tableView.headerView = nil
        tableView.rowHeight = 36
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.action = #selector(rowClicked)
        tableView.setAccessibilityLabel(tr("Notion 可访问目标列表"))

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        tableView.backgroundColor = .clear
        scrollView.setContentHuggingPriority(.defaultLow, for: .vertical)

        emptyTargetsLabel.font = .systemFont(ofSize: 11.5)
        emptyTargetsLabel.textColor = Theme.textSecondary

        let credentialsCard = CardView(fullWidthStack([tokenCaption, tokenField, tokenActionRow]))
        let targetCard = CardView(fullWidthStack(
            [targetHeader, selectedRow, searchRow, scrollWell(scrollView), emptyTargetsLabel]))
        let root = fullWidthStack([heading, caption, feedbackBanner, credentialsCard, targetCard], spacing: 10)
        root.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(root)
        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            root.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
            root.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            root.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            scrollView.heightAnchor.constraint(greaterThanOrEqualToConstant: 110)
        ])
    }

    func refresh() {
        let fb = controller.feedback
        statusLabel.stringValue = fb.title
        detailLabel.stringValue = fb.message
        nextStepLabel.stringValue = tr("下一步：\(fb.nextStep)")

        switch fb.category {
        case .connected:
            feedbackBanner.show(symbol: "checkmark.circle.fill", color: Theme.statusGreen)
        case .connecting:
            feedbackBanner.show(symbol: "arrow.triangle.2.circlepath", color: Theme.statusBlue)
        case .disconnected:
            feedbackBanner.show(symbol: "bolt.horizontal.circle", color: Theme.textSecondary)
        case .rateLimited, .targetInaccessible:
            feedbackBanner.show(symbol: "exclamationmark.triangle.fill", color: Theme.statusOrange)
        case .invalidCredentials, .insufficientPermissions, .networkUnavailableOrTimeout:
            feedbackBanner.show(symbol: "xmark.octagon.fill", color: Theme.statusRed)
        }

        let isConnected = controller.state == .connected
        let needsReconnect = controller.state == .needsReconnect
        let canUseSaved = isConnected || needsReconnect
        let isConnecting = controller.state == .connecting

        // Never retain or display the plaintext token after a successful connection (Constraint C.5).
        if isConnected && !tokenField.stringValue.isEmpty {
            tokenField.stringValue = ""
        }
        if needsReconnect {
            tokenField.placeholderString = tr("已保存令牌已失效，请粘贴新令牌重新连接")
        } else if isConnected {
            tokenField.placeholderString = tr("已连接，输入新令牌可替换")
        } else {
            tokenField.placeholderString = tr("粘贴 Notion 内部集成令牌")
        }

        connectButton.isEnabled = !isConnecting
        recheckButton.isEnabled = canUseSaved && !isConnecting
        disconnectButton.isEnabled = canUseSaved || isConnecting

        if let target = controller.selectedTarget {
            selectedTargetLabel.stringValue = tr("当前目标：\(target.title)（\(target.kind.displayName)）")
            verifyTargetButton.isEnabled = canUseSaved
        } else {
            selectedTargetLabel.stringValue = tr("当前目标：未选择")
            verifyTargetButton.isEnabled = false
        }

        searchField.isEnabled = canUseSaved
        searchButton.isEnabled = canUseSaved && !controller.isSearchingTargets
        loadMoreButton.isEnabled = canUseSaved && controller.hasMoreTargets && !controller.isSearchingTargets
        loadMoreButton.isHidden = !controller.hasMoreTargets

        if !canUseSaved {
            emptyTargetsLabel.stringValue = tr("连接后可在此搜索并选择已授权的页面或数据源")
            emptyTargetsLabel.isHidden = false
        } else if controller.isSearchingTargets {
            emptyTargetsLabel.stringValue = tr("正在搜索可访问的目标…")
            emptyTargetsLabel.isHidden = false
        } else if controller.searchResults.isEmpty {
            emptyTargetsLabel.stringValue = tr("未找到可访问的页面或数据源（请先在 Notion 页面右上角「…」→「添加连接」授权此集成）")
            emptyTargetsLabel.isHidden = false
        } else {
            emptyTargetsLabel.isHidden = true
        }
        tableView.reloadData()
    }

    @objc private func connectClicked() {
        let token = tokenField.stringValue
        Task { @MainActor [weak self] in
            await self?.controller.connect(token: token)
        }
    }

    @objc private func recheckClicked() {
        Task { @MainActor [weak self] in
            await self?.controller.recheckSavedConnection()
        }
    }

    @objc private func disconnectClicked() {
        tokenField.stringValue = ""
        controller.disconnect()
    }

    @objc private func searchClicked() {
        let q = searchField.stringValue
        Task { @MainActor [weak self] in
            await self?.controller.searchTargets(query: q)
        }
    }

    @objc private func loadMoreClicked() {
        Task { @MainActor [weak self] in
            await self?.controller.loadMoreTargets()
        }
    }

    @objc private func verifyTargetClicked() {
        Task { @MainActor [weak self] in
            await self?.controller.verifySelectedTarget()
        }
    }

    @objc private func rowClicked() {
        let row = tableView.clickedRow
        guard controller.searchResults.indices.contains(row) else { return }
        let target = controller.searchResults[row]
        Task { @MainActor [weak self] in
            await self?.controller.selectTarget(target)
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            if control === tokenField {
                connectClicked()
                return true
            }
            if control === searchField {
                searchClicked()
                return true
            }
        }
        return false
    }

    // MARK: - NSTableViewDataSource / Delegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        controller.searchResults.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard controller.searchResults.indices.contains(row) else { return nil }
        let target = controller.searchResults[row]
        let isSelected = controller.selectedTarget?.id == target.id

        let cell: NSTableCellView
        if let reused = tableView.makeView(withIdentifier: Self.rowID, owner: self) as? NSTableCellView {
            cell = reused
        } else {
            cell = NSTableCellView()
            cell.identifier = Self.rowID
            let label = NSTextField(labelWithString: "")
            label.lineBreakMode = .byTruncatingMiddle
            label.translatesAutoresizingMaskIntoConstraints = false
            cell.textField = label
            cell.addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
                label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
            ])
        }
        let mark = isSelected ? "✓ " : ""
        cell.textField?.stringValue = "\(mark)\(target.title)  [\(target.kind.displayName)]"
        cell.textField?.font = .systemFont(ofSize: 12.5, weight: isSelected ? .semibold : .regular)
        return cell
    }
}
