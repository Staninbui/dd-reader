import AppKit

/// The Anki export as the reader meets it: choosing where the card file goes and the deck,
/// exporting every looked-up word or just this book's, and saying how to import the file.
@MainActor
final class AnkiExportController: NSObject {
    /// Anki's bundle id: newer releases use the first, older ones the second.
    static let ankiBundleIdentifiers = ["net.ankiweb.anki", "net.ankiweb.dtop"]

    static func installedAnki(workspace: NSWorkspace = .shared) -> URL? {
        ankiBundleIdentifiers.lazy.compactMap { workspace.urlForApplication(withBundleIdentifier: $0) }.first
    }

    private let window: NSWindow
    private let activeReader: @MainActor () -> Reader
    private var reader: Reader { activeReader() }
    private let vocabulary: VocabularyStore
    private let settingsStore: AnkiExportSettingsStore
    private let etymology: any EtymologyService
    private let online: OnlineAccess
    private var deckField: NSTextField?
    private var running = false

    convenience init(window: NSWindow, reader: Reader, vocabulary: VocabularyStore,
                     settingsStore: AnkiExportSettingsStore = .shared,
                     etymology: any EtymologyService = WiktionaryEtymology(), online: OnlineAccess = .shared) {
        self.init(window: window, reader: { reader }, vocabulary: vocabulary,
                  settingsStore: settingsStore, etymology: etymology, online: online)
    }

    init(window: NSWindow, reader: @escaping @MainActor () -> Reader, vocabulary: VocabularyStore,
         settingsStore: AnkiExportSettingsStore = .shared,
         etymology: any EtymologyService = WiktionaryEtymology(), online: OnlineAccess = .shared) {
        self.window = window
        self.activeReader = reader
        self.vocabulary = vocabulary
        self.settingsStore = settingsStore
        self.etymology = etymology
        self.online = online
    }

    // MARK: Settings

    /// Picks the folder for the card file and the deck name. `then` runs after both were saved.
    func chooseFolder(then: (@MainActor @Sendable () -> Void)? = nil) {
        let current = settingsStore.settings
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = tr("存到这里")
        panel.message = tr("选一个文件夹存放生词卡文件。每次导出会更新同一个「\(AnkiExportSettings.fileName)」，再在 Anki 里导入它。")
        panel.directoryURL = current.folderURL
            ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        panel.accessoryView = accessoryView(for: current)
        panel.isAccessoryViewDisclosed = true
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            var settings = current
            settings.folderPath = url.path
            let deck = self.deckField?.stringValue.trimmingCharacters(in: .whitespaces) ?? ""
            settings.deckName = deck.isEmpty ? AnkiExportSettings.defaultDeckName : deck
            if !self.settingsStore.save(settings) {
                self.reader.view.showNotice(tr("设置没能保存，这次导出仍然有效"))
            }
            then?()
        }
    }

    private func accessoryView(for settings: AnkiExportSettings) -> NSView {
        let label = NSTextField(labelWithString: tr("Anki 牌组："))
        let field = NSTextField(string: settings.deckName)
        field.placeholderString = AnkiExportSettings.defaultDeckName
        field.widthAnchor.constraint(equalToConstant: 220).isActive = true
        field.setAccessibilityLabel(tr("Anki 牌组名称"))
        field.toolTip = tr("没有这个牌组时，Anki 导入时会新建。用「::」可以放进子牌组，例如「英语::DD Reader」。")
        let row = NSStackView(views: [label, field])
        row.orientation = .horizontal
        row.spacing = 8
        row.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        deckField = field
        return row
    }

    // MARK: Exporting

    /// Every word looked up in any book, newest first.
    func exportAll() {
        export(scope: nil, title: nil)
    }

    /// The words looked up in one book.
    func exportBook(fingerprint: String?, title: String?) {
        guard let fingerprint else {
            reader.view.showNotice(tr("先打开一本书，再导出它的生词"))
            return
        }
        export(scope: fingerprint, title: title)
    }

    private func export(scope: String?, title: String?) {
        guard !running else {
            reader.view.showNotice(tr("生词卡正在导出，请稍等"))
            return
        }
        guard settingsStore.settings.folderURL != nil else {
            chooseFolder { [weak self] in self?.export(scope: scope, title: title) }
            return
        }
        vocabulary.flush()
        let entries = vocabulary.sortedEntries(in: scope)
        guard !entries.isEmpty else {
            let alert = NSAlert()
            alert.messageText = scope == nil ? tr("还没有查过的词") : tr("这本书里还没有查过的词")
            alert.informativeText = tr("在书里双击、长按或拖选查词，查到释义的单词和短语会自动记下来，连同所在的句子和页码。")
            alert.beginSheetModal(for: window)
            return
        }
        running = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.running = false }
            var filled = VocabularyEtymologyFiller.Outcome()
            let wiktionaryOn = self.online.isEnabled(.wiktionaryEtymology)
            if wiktionaryOn, !VocabularyEtymologyFiller.candidates(entries).isEmpty {
                let filler = VocabularyEtymologyFiller(service: self.etymology)
                filled = await filler.fill(entries, in: self.vocabulary) { [weak self] done, total in
                    self?.reader.view.showNotice(tr("正在从维基词典补词源 \(done)/\(total)"))
                }
            }
            // Read again: the filler may have added etymologies.
            let keys = Set(entries.map(\.key))
            let fresh = self.vocabulary.sortedEntries(in: scope).filter { keys.contains($0.key) }
            let settings = self.settingsStore.settings
            let fileName = AnkiExportSettings.fileName(
                forBook: scope == nil ? nil : title ?? fresh.first?.contexts.first?.bookTitle ?? tr("未命名文档"),
                in: settings.folderURL)
            do {
                let result = try AnkiExporter(settings: settings).export(fresh, fileName: fileName)
                self.vocabulary.flush()
                self.showDone(result, entries: fresh, settings: settings, wiktionaryOn: wiktionaryOn, filled: filled)
            } catch {
                self.show(error, retry: { [weak self] in self?.export(scope: scope, title: title) })
            }
        }
    }

    private func showDone(_ result: NoteExportResult, entries: [VocabularyEntry], settings: AnkiExportSettings,
                          wiktionaryOn: Bool, filled: VocabularyEtymologyFiller.Outcome) {
        let withoutEtymology = entries.filter { $0.etymologies.isEmpty }.count
        let alert = NSAlert()
        alert.messageText = tr("已导出 \(result.noteCount) 张生词卡")
        var info = tr("文件：\(result.fileURL.lastPathComponent)\n"
            + "在 Anki 里选「文件 › 导入…」，选这个文件，卡片会进入牌组「\(settings.cleanDeckName)」。"
            + "同一个词再导入会更新原来的卡片，不会多出一张。")
        if withoutEtymology > 0 {
            info += tr("\n\n\(withoutEtymology) 个词没有词源。")
            if !wiktionaryOn {
                info += tr("在「DD Reader › 联网功能」中打开「从维基词典查词源」后再导出，会联网补上。")
            } else if filled.failed > 0 {
                info += tr("有 \(filled.failed) 个词这次没连上维基词典，下次导出会再试。")
            } else if filled.skipped > 0 {
                info += tr("这次最多补 60 个，还有 \(filled.skipped) 个下次导出时继续补。")
            }
        }
        alert.informativeText = info
        let anki = Self.installedAnki()
        if anki != nil { alert.addButton(withTitle: tr("用 Anki 导入")) }
        alert.addButton(withTitle: tr("在访达中显示"))
        alert.addButton(withTitle: tr("好"))
        let file = result.fileURL
        alert.beginSheetModal(for: window) { response in
            let first = response == .alertFirstButtonReturn
            let second = response == .alertSecondButtonReturn
            if let anki, first {
                NSWorkspace.shared.open([file], withApplicationAt: anki, configuration: NSWorkspace.OpenConfiguration())
            } else if (anki == nil && first) || (anki != nil && second) {
                NSWorkspace.shared.activateFileViewerSelecting([file])
            }
        }
    }

    private func show(_ error: Error, retry: @escaping @MainActor @Sendable () -> Void) {
        let alert = NSAlert()
        alert.messageText = tr("没能导出生词卡")
        alert.informativeText = error.localizedDescription
        let canPick: Bool
        switch error as? AnkiExportError {
        case .folderMissing, .noFolderChosen: canPick = true
        default: canPick = false
        }
        if canPick {
            alert.addButton(withTitle: tr("重新选择…"))
            alert.addButton(withTitle: tr("取消"))
        }
        alert.beginSheetModal(for: window) { [weak self] response in
            if canPick, response == .alertFirstButtonReturn { self?.chooseFolder(then: retry) }
        }
    }
}
