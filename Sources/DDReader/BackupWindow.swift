import AppKit

/// 自动备份与恢复: shows last backup status, folder path, available daily/weekly/pre-restore
/// snapshots, and triggers crash-safe restore with confirmation.
@MainActor
final class BackupWindowController: NSWindowController {
    private let manager: BackupManager

    var onOpenFolder: (() -> Void)?
    var onRestore: ((BackupSnapshot) throws -> Void)?

    private let statusLabel = NSTextField(labelWithString: "")
    private let pathLabel = NSTextField(labelWithString: "")
    private let errorLabel = AssistantStyle.label("", color: Theme.statusRed, font: .systemFont(ofSize: 12))
    private lazy var errorBanner = StatusBanner(content: errorLabel)
    private let list = NSStackView()
    private let scroll = NSScrollView()
    private let openFolderButton = NSButton(title: tr("打开备份文件夹"), target: nil, action: nil)
    private let restoreButton = NSButton(title: tr("恢复选中备份…"), target: nil, action: nil)

    private var snapshots: [BackupSnapshot] = []
    private var selectedURL: URL?
    private var localErrorMessage: String?

    init(manager: BackupManager) {
        self.manager = manager
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 560),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = tr("自动备份与恢复")
        window.backgroundColor = Theme.chrome
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 440, height: 380)
        super.init(window: window)
        build()
        reload()
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("Programmatic window controller") }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        reload()
        window?.makeKeyAndOrderFront(sender)
    }

    func showError(_ message: String?) {
        localErrorMessage = message
        reload()
    }

    func reload() {
        manager.refreshStateFromDisk()

        if let date = manager.lastBackupDate {
            statusLabel.stringValue = tr("最近备份：\(formatDateTime(date))")
        } else {
            statusLabel.stringValue = tr("最近备份：尚未备份")
        }

        pathLabel.stringValue = manager.backupDirectory.path
        pathLabel.toolTip = manager.backupDirectory.path

        let activeError = localErrorMessage ?? manager.lastErrorMessage
        if let activeError, !activeError.isEmpty {
            errorLabel.stringValue = activeError
            errorBanner.show(symbol: "exclamationmark.triangle.fill", color: Theme.statusRed)
            errorBanner.isHidden = false
        } else {
            errorBanner.isHidden = true
        }

        snapshots = manager.listSnapshots()
        if let selectedURL, !snapshots.contains(where: { $0.url == selectedURL }) {
            self.selectedURL = nil
        }

        list.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if snapshots.isEmpty {
            let empty = AssistantStyle.label(
                tr("还没有备份。修改笔记或生词后会自动创建今天的备份。"),
                font: .systemFont(ofSize: 13)
            )
            list.addArrangedSubview(empty)
            empty.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
        } else {
            for snapshot in snapshots {
                let row = makeRow(for: snapshot)
                list.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
            }
        }

        restoreButton.isEnabled = (selectedSnapshot != nil)
    }

    // MARK: - Layout

    private func build() {
        guard let content = window?.contentView else { return }

        let caption = AssistantStyle.label(
            tr("每天第一次改动数据前自动备份笔记、生词本、术语表、阅读进度和书库，不含 API key、Notion 令牌和 PDF 原文件。"),
            font: .systemFont(ofSize: 11.5)
        )

        statusLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        statusLabel.textColor = .labelColor
        statusLabel.lineBreakMode = .byTruncatingTail

        pathLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        pathLabel.textColor = Theme.textSecondary
        pathLabel.lineBreakMode = .byTruncatingMiddle
        pathLabel.isSelectable = true
        pathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let infoBox = CardView(fullWidthStack([statusLabel, pathLabel], spacing: 4), inset: 10)
        errorBanner.isHidden = true

        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 8
        list.translatesAutoresizingMaskIntoConstraints = false
        let holder = BackupListView()
        holder.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(list)
        scroll.documentView = holder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let well = scrollWell(scroll)

        openFolderButton.target = self
        openFolderButton.action = #selector(openFolderClicked)
        openFolderButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        restoreButton.target = self
        restoreButton.action = #selector(restoreClicked)
        restoreButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        let bottom = NSStackView(views: [openFolderButton, NSView(), restoreButton])
        bottom.orientation = .horizontal
        bottom.distribution = .fill

        let column = fullWidthStack([caption, infoBox, errorBanner, well, bottom], spacing: 10)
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

    private func makeRow(for snapshot: BackupSnapshot) -> NSView {
        let isSelected = (snapshot.url == selectedURL)
        let label = displayLabel(for: snapshot)
        let kindTitle: String = switch manager.displayKind(for: snapshot, among: snapshots) {
        case .daily: tr("每日备份")
        case .weekly: tr("每周保留")
        case .preRestore: tr("恢复前备份")
        }

        let titleField = NSTextField(labelWithString: label)
        titleField.font = .systemFont(ofSize: 13.5, weight: .semibold)
        titleField.textColor = .labelColor
        titleField.lineBreakMode = .byTruncatingTail

        let kindField = NSTextField(labelWithString: kindTitle)
        kindField.font = .systemFont(ofSize: 11.5, weight: .medium)
        kindField.textColor = isSelected ? Theme.accentFill : Theme.textSecondary
        kindField.setContentHuggingPriority(.required, for: .horizontal)
        kindField.setContentCompressionResistancePriority(.required, for: .horizontal)

        let topRow = NSStackView(views: [titleField, NSView(), kindField])
        topRow.orientation = .horizontal
        topRow.alignment = .centerY
        topRow.distribution = .fill

        let m = snapshot.manifest
        let totalNotes = (m.noteCount ?? 0) + (m.pageItemCount ?? 0)
        let countsText = tr("\(totalNotes) 条笔记 · \(m.wordCount ?? 0) 个生词 · \(m.termCount ?? 0) 条术语 · \(m.libraryCount ?? 0) 本书")
        let countsField = AssistantStyle.label(countsText, font: .systemFont(ofSize: 12))

        let content = fullWidthStack([topRow, countsField], spacing: 4)
        let row = BackupSnapshotRowView(
            content: content,
            isSelected: isSelected,
            onSelect: { [weak self] in
                self?.selectedURL = snapshot.url
                self?.localErrorMessage = nil
                self?.reload()
            }
        )
        row.setAccessibilityLabel("\(label) \(kindTitle)")
        return row
    }

    private var selectedSnapshot: BackupSnapshot? {
        guard let selectedURL else { return nil }
        return snapshots.first { $0.url == selectedURL }
    }

    private func displayLabel(for snapshot: BackupSnapshot) -> String {
        switch snapshot.manifest.kind {
        case .daily:
            return snapshot.manifest.day
        case .preRestore:
            return formatDateTime(snapshot.manifest.createdAt)
        }
    }

    private func formatDateTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = manager.calendar
        formatter.timeZone = manager.calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }

    // MARK: - Actions

    @objc private func openFolderClicked() {
        if let onOpenFolder {
            onOpenFolder()
            return
        }
        do {
            try manager.ensureBackupDirectoryExists()
            guard NSWorkspace.shared.open(manager.backupDirectory) else {
                throw BackupManager.BackupError.folderOpenFailed
            }
            localErrorMessage = nil
            reload()
        } catch {
            localErrorMessage = tr("无法打开备份文件夹，请检查文件夹权限。")
            reload()
        }
    }

    @objc private func restoreClicked() {
        guard let snapshot = selectedSnapshot, let window else { return }
        let label = displayLabel(for: snapshot)
        let alert = NSAlert()
        alert.messageText = tr("要恢复到「\(label)」吗？")
        alert.informativeText = tr("恢复前会先把当前数据另存一份备份，再把笔记、生词本、术语表、阅读进度和书库恢复到所选日期。")
        alert.addButton(withTitle: tr("恢复"))
        alert.addButton(withTitle: tr("取消"))
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            self.executeRestore(snapshot)
        }
    }

    func executeRestore(_ snapshot: BackupSnapshot) {
        localErrorMessage = nil
        do {
            if let onRestore {
                try onRestore(snapshot)
            } else {
                try manager.restore(snapshot: snapshot)
            }
            reload()
        } catch let backupError as BackupManager.BackupError {
            localErrorMessage = backupError.localizedDescription
            reload()
        } catch {
            localErrorMessage = BackupManager.BackupError.restoreFailed.localizedDescription
            reload()
        }
    }
}

private final class BackupListView: NSView {
    override var isFlipped: Bool { true }
}

private final class BackupSnapshotRowView: SurfaceView {
    private let onSelect: () -> Void

    init(content: NSView, isSelected: Bool, onSelect: @escaping () -> Void) {
        self.onSelect = onSelect
        super.init(
            fill: isSelected ? Theme.accentFill.withAlphaComponent(0.10) : Theme.cardSurface,
            stroke: isSelected ? Theme.accentFill : Theme.cardBorder,
            radius: 10
        )
        embed(content, insets: NSEdgeInsets(top: 9, left: 11, bottom: 9, right: 11))
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    override func mouseDown(with event: NSEvent) {
        onSelect()
    }
}
