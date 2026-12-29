import AppKit

/// The Obsidian export as the reader meets it: choosing the vault, exporting the open book
/// or every book, and saying where the files went.
@MainActor
final class ObsidianExportController: NSObject {
    private let window: NSWindow
    private let activeReader: @MainActor () -> Reader
    private var reader: Reader { activeReader() }
    private let notes: NoteStore
    private let settingsStore: ObsidianExportSettingsStore
    private var subfolderField: NSTextField?
    private var translationCheckbox: NSButton?

    convenience init(window: NSWindow, reader: Reader, notes: NoteStore,
                     settingsStore: ObsidianExportSettingsStore = .shared) {
        self.init(window: window, reader: { reader }, notes: notes, settingsStore: settingsStore)
    }

    init(window: NSWindow, reader: @escaping @MainActor () -> Reader, notes: NoteStore,
         settingsStore: ObsidianExportSettingsStore = .shared) {
        self.window = window
        self.activeReader = reader
        self.notes = notes
        self.settingsStore = settingsStore
    }

    // MARK: Choosing the vault

    /// Picks the vault folder, the folder inside it and whether translations go along.
    /// `then` runs after a folder was chosen and saved.
    func chooseVault(then: (@MainActor @Sendable () -> Void)? = nil) {
        let current = settingsStore.settings
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = tr("用这个文件夹")
        panel.message = tr("选你的 Obsidian 库（vault）文件夹。每本书存成一个 .md 文件，再次导出会更新同一个文件。")
        if let vault = current.vaultURL { panel.directoryURL = vault }
        panel.accessoryView = accessoryView(for: current)
        panel.isAccessoryViewDisclosed = true
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            guard ObsidianExporter.looksLikeVault(url) || self.confirmNonVault(url) else { return }
            var settings = current
            settings.vaultPath = url.path
            settings.subfolder = self.subfolderField?.stringValue.trimmingCharacters(in: .whitespaces) ?? current.subfolder
            settings.includeTranslation = self.translationCheckbox?.state == .on
            if !self.settingsStore.save(settings) {
                self.reader.view.showNotice(tr("设置没能保存，这次导出仍然有效"))
            }
            then?()
        }
    }

    private func accessoryView(for settings: ObsidianExportSettings) -> NSView {
        let label = NSTextField(labelWithString: tr("存到库里的文件夹："))
        let field = NSTextField(string: settings.subfolder)
        field.placeholderString = tr("留空就放在库的最外层")
        field.widthAnchor.constraint(equalToConstant: 200).isActive = true
        field.setAccessibilityLabel(tr("存到库里的文件夹"))
        let checkbox = NSButton(checkboxWithTitle: tr("带上译文"), target: nil, action: nil)
        checkbox.state = settings.includeTranslation ? .on : .off
        let row = NSStackView(views: [label, field, checkbox])
        row.orientation = .horizontal
        row.spacing = 8
        row.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        subfolderField = field
        translationCheckbox = checkbox
        return row
    }

    private func confirmNonVault(_ url: URL) -> Bool {
        let alert = NSAlert()
        alert.messageText = tr("「\(url.lastPathComponent)」看起来不是 Obsidian 库")
        alert.informativeText = tr("这个文件夹里没有 .obsidian 文件夹，Obsidian 可能还没打开过它。仍然用它吗？")
        alert.addButton(withTitle: tr("仍然使用"))
        alert.addButton(withTitle: tr("取消"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    // MARK: Exporting

    /// The notes of one book, in the order the notes sidebar shows them.
    func exportBook(fingerprint: String?) {
        guard let fingerprint else {
            reader.view.showNotice(tr("先打开一本书，再导出它的笔记"))
            return
        }
        guard settingsStore.settings.vaultURL != nil else {
            chooseVault { [weak self] in self?.exportBook(fingerprint: fingerprint) }
            return
        }
        let pageIndices = Set(notes.notes(for: fingerprint).map(\.source.pageIndex))
        let layouts = reader.currentFingerprint == fingerprint ? reader.columnLayouts(forPageIndices: pageIndices) : [:]
        guard let book = notes.exportBook(for: fingerprint, pageLayouts: layouts) else {
            reader.view.showNotice(tr("这本书还没有笔记"))
            return
        }
        let settings = settingsStore.settings
        do {
            let result = try ObsidianExporter(settings: settings).export(book)
            let verb = result.created ? tr("已导出") : tr("已更新")
            reader.view.showNotice(tr("\(verb) \(result.noteCount) 条笔记到 Obsidian：\(settings.folderDisplayPrefix)\(result.fileURL.lastPathComponent)"))
        } catch {
            show(error, retry: { [weak self] in self?.exportBook(fingerprint: fingerprint) })
        }
    }

    /// Every book that has notes, one file each.
    func exportAll() {
        guard settingsStore.settings.vaultURL != nil else {
            chooseVault { [weak self] in self?.exportAll() }
            return
        }
        let books = notes.exportBooks()
        guard !books.isEmpty else {
            let alert = NSAlert()
            alert.messageText = tr("还没有笔记可以导出")
            alert.beginSheetModal(for: window)
            return
        }
        let settings = settingsStore.settings
        let exporter = ObsidianExporter(settings: settings)
        var written: [NoteExportResult] = []
        var failures: [String] = []
        for book in books {
            do {
                written.append(try exporter.export(book))
            } catch NoteExportError.folderMissing(let path) {
                show(NoteExportError.folderMissing(path), retry: { [weak self] in self?.exportAll() })
                return
            } catch {
                failures.append(tr("「\(book.title)」：\(error.localizedDescription)"))
            }
        }
        let noteCount = written.reduce(0) { $0 + $1.noteCount }
        let alert = NSAlert()
        alert.messageText = tr("已导出 \(written.count) 本书、\(noteCount) 条笔记到 Obsidian")
        var info = tr("文件在库里的「\(settings.folderDisplayPrefix.isEmpty ? tr("最外层") : settings.folderDisplayPrefix)」，每本书一个 .md。")
        if !failures.isEmpty {
            info += tr("\n\n这些没导出：\n\(failures.joined(separator: "\n"))")
        }
        alert.informativeText = info
        alert.addButton(withTitle: tr("好"))
        alert.addButton(withTitle: tr("在访达中显示"))
        let folder = settings.folderURL
        let files = written.map(\.fileURL)
        alert.beginSheetModal(for: window) { response in
            guard response == .alertSecondButtonReturn, let folder else { return }
            NSWorkspace.shared.activateFileViewerSelecting(files.isEmpty ? [folder] : files)
        }
    }

    private func show(_ error: Error, retry: @escaping @MainActor @Sendable () -> Void) {
        let alert = NSAlert()
        alert.messageText = tr("没能导出到 Obsidian")
        alert.informativeText = error.localizedDescription
        let canPick: Bool
        switch error as? NoteExportError {
        case .folderMissing, .noFolderChosen: canPick = true
        default: canPick = false
        }
        if canPick {
            alert.addButton(withTitle: tr("重新选择…"))
            alert.addButton(withTitle: tr("取消"))
        }
        alert.beginSheetModal(for: window) { [weak self] response in
            if canPick, response == .alertFirstButtonReturn { self?.chooseVault(then: retry) }
        }
    }
}
