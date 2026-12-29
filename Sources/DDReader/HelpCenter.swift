import AppKit

/// Help for people new to DD Reader: the quick start shown on first launch, the shortcut
/// list, the sample document and the project page.
@MainActor
enum HelpCenter {
    nonisolated static let seenQuickStartKey = "DDReader.seenQuickStart"
    static let homepage = URL(string: "https://github.com/Staninbui/dd-reader")!

    static var quickStartSteps: [(title: String, text: String)] { [
        (tr("双击一个单词"), tr("旁边先给出一两行释义，可以发音，点「详情」看完整词条。查过的词记在「生词本」（⇧⌘B）里，可以导出成 Anki 生词卡。")),
        (tr("拖选一句话再松开"), tr("显示整句翻译（用 Mac 自带的设备端翻译，不联网）。选一个词后按 ⇧⌘D 扩到整句。")),
        (tr("高亮、记一笔"), tr("选中后点「高亮」或「记一笔」写想法。点页面上的标记可以换颜色、删除，都能撤销。")),
        (tr("笔记带走"), tr("⇧⌘L 打开笔记侧栏；⇧⌘E 导出到 Obsidian；⌥⌘E 导出生词卡到 Anki；「文件 › 导出带批注的 PDF」另存一份。"))
    ] }

    static var quickStartText: String {
        quickStartSteps.enumerated().map { index, step in
            "\(index + 1). \(step.title)\n\(step.text)"
        }.joined(separator: "\n\n")
            + tr("\n\n随时可以在「帮助 › 快速上手」再看这页。读到哪里会自动记住，打开过的文件都在「书库」（⌘B）里。")
            + tr("\n在书库里按 ⌘F 可以搜索全部已建索引书目的正文和笔记。")
    }

    static var shortcuts: [(String, String)] { [
        (tr("我的书库"), "⌘B"), (tr("打开 PDF"), "⌘O"), (tr("添加到书库"), "⇧⌘O"), (tr("查找 / 下一处"), "⌘F / ⌥⌘G"), (tr("后退 / 前进"), "⌘[ / ⌘]"), (tr("目录"), "⌘T"), (tr("前往页"), "⌘G"),
        (tr("预览下一处 / 上一处引用"), "⌘R / ⇧⌘R"), (tr("钉住预览"), "⌥⌘R"),
        (tr("按栏阅读"), "⇧⌘C"), (tr("按栏阅读下一屏 / 上一屏"), "␣ / ⇧␣"),
        (tr("查询选区 / 整句"), "⌘D / ⇧⌘D"), (tr("生词本"), "⇧⌘B"), (tr("本书术语表"), "⌥⌘B"), (tr("标出 / 不标查过的词"), "⇧⌘U"), (tr("页面变暗 / 换回白纸"), "⇧⌘M"), (tr("高亮选区"), "⇧⌘H"), (tr("记一笔"), "⇧⌘N"), (tr("加便签 / 文本框"), "⌥⌘N / ⌥⌘T"),
        (tr("笔记侧栏"), "⇧⌘L"), (tr("DD助手"), "⌘J"), (tr("导出本书笔记到 Obsidian"), "⇧⌘E"), (tr("导出全部生词卡到 Anki"), "⌥⌘E"),
        (tr("保存笔记"), "⌘↩"), (tr("存储填好的表单"), "⌘S"), (tr("设置"), "⌘,")
    ] }

    static var shortcutText: String {
        shortcuts.map { tr("\($0.0)：\($0.1)") }.joined(separator: "\n")
    }

    /// Only debug builds know where their source is: #filePath would write this folder's path
    /// into a released app, also as a default argument.
    static var sourceTreeFile: String? {
        #if DEBUG
        return #filePath
        #else
        return nil
        #endif
    }

    /// The sample PDF: inside the app bundle, or in the source tree when run with `swift run`.
    static func sampleURL(bundle: Bundle = .main, sourceFile: String? = HelpCenter.sourceTreeFile) -> URL? {
        if let url = bundle.url(forResource: "welcome", withExtension: "pdf", subdirectory: "Sample") { return url }
        guard let sourceFile else { return nil }
        let repo = URL(fileURLWithPath: sourceFile)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let url = repo.appendingPathComponent("Resources/Sample/welcome.pdf")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    static func shouldShowQuickStart(defaults: UserDefaults = .standard,
                                     environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        environment["DDREADER_SKIP_QUICK_START"] == nil && !defaults.bool(forKey: seenQuickStartKey)
    }

    static func markQuickStartSeen(defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: seenQuickStartKey)
    }

    static func showQuickStart(in window: NSWindow?) {
        let alert = NSAlert()
        alert.messageText = tr("快速上手")
        alert.informativeText = quickStartText
        alert.addButton(withTitle: tr("开始阅读"))
        if let window, window.isVisible { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }

    static func showShortcuts(in window: NSWindow?) {
        let alert = NSAlert()
        alert.messageText = tr("快捷键")
        alert.informativeText = shortcutText
        alert.addButton(withTitle: tr("好"))
        if let window, window.isVisible { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }
}
