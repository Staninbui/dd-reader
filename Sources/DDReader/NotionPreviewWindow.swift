import AppKit

/// Non-modal auxiliary preview window displaying side-by-side Notion send formats
/// derived from the single pure value NotionNoteSendPayload (Constraints E.13–E.15).
@MainActor
final class NotionPreviewWindowController: NSWindowController {
    let note: ReadingNote
    private var target: NotionTarget?
    private(set) var includeTranslation: Bool
    private(set) var currentPayload: NotionNoteSendPayload

    let targetLabel = NSTextField(labelWithString: "")
    let includeTranslationCheckbox = NSButton(checkboxWithTitle: tr("包含译文（取消仅影响本次预览，不修改本地笔记）"), target: nil, action: nil)
    let pagePreviewView = NSTextView()
    let databasePreviewView = NSTextView()

    init(note: ReadingNote, target: NotionTarget?) {
        self.note = note
        self.target = target
        let hasTranslation = !(note.translation?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        self.includeTranslation = hasTranslation
        self.currentPayload = NotionNoteSendPayload.build(from: note, target: target, includeTranslation: hasTranslation)

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 500),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = tr("Notion 发送预览")
        win.backgroundColor = Theme.chrome
        win.isReleasedWhenClosed = false
        win.minSize = NSSize(width: 620, height: 380)
        super.init(window: win)
        buildUI(hasTranslation: hasTranslation)
        render()
    }

    required init?(coder: NSCoder) { fatalError("Programmatic window controller") }

    func updateTarget(_ newTarget: NotionTarget?) {
        self.target = newTarget
        render()
    }

    func setIncludeTranslation(_ include: Bool) {
        includeTranslation = include
        includeTranslationCheckbox.state = include ? .on : .off
        render()
    }

    private func buildUI(hasTranslation: Bool) {
        guard let content = window?.contentView else { return }

        targetLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        includeTranslationCheckbox.controlSize = .small
        includeTranslationCheckbox.state = includeTranslation ? .on : .off
        includeTranslationCheckbox.isHidden = !hasTranslation
        includeTranslationCheckbox.target = self
        includeTranslationCheckbox.action = #selector(toggleTranslation)
        includeTranslationCheckbox.setAccessibilityLabel(tr("预览包含译文"))

        let headerRow = NSStackView(views: [targetLabel, NSView(), includeTranslationCheckbox])
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 10

        func makePreviewColumn(title: String, subtitle: String, textView: NSTextView, a11y: String) -> NSView {
            let titleField = NSTextField(labelWithString: title)
            titleField.font = .systemFont(ofSize: 13, weight: .semibold)
            let subField = NSTextField(wrappingLabelWithString: subtitle)
            subField.font = .systemFont(ofSize: 11)
            subField.textColor = Theme.textSecondary

            textView.isEditable = false
            textView.isSelectable = true
            textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            textView.textColor = .labelColor
            textView.drawsBackground = false
            textView.textContainerInset = NSSize(width: 8, height: 8)
            textView.isVerticallyResizable = true
            textView.isHorizontallyResizable = false
            textView.autoresizingMask = [.width]
            textView.textContainer?.widthTracksTextView = true
            textView.setAccessibilityLabel(a11y)

            let scroll = NSScrollView()
            scroll.documentView = textView
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.setContentHuggingPriority(.defaultLow, for: .vertical)

            return CardView(fullWidthStack([titleField, subField, scrollWell(scroll)], spacing: 5), inset: 10)
        }

        let leftCol = makePreviewColumn(
            title: tr("每书一页（追加）"),
            subtitle: tr("按顺序追加到书籍页面（仅预览，不发送写请求）"),
            textView: pagePreviewView,
            a11y: tr("每书一页预览")
        )
        let rightCol = makePreviewColumn(
            title: tr("数据库每条一项"),
            subtitle: tr("默认字段名排版（仅预览，不读取也不校验远端字段）"),
            textView: databasePreviewView,
            a11y: tr("数据库每条一项预览")
        )

        let columns = NSStackView(views: [leftCol, rightCol])
        columns.orientation = .horizontal
        columns.distribution = .fillEqually
        columns.spacing = 12
        columns.setContentHuggingPriority(.defaultLow, for: .vertical)

        let privacyNote = NSTextField(wrappingLabelWithString: tr("仅预览单条待发送载荷，本窗口不发出任何写请求。不包含整书内容、文件路径、文档指纹、前后文与坐标、其他笔记或任何凭证。"))
        privacyNote.font = .systemFont(ofSize: 11)
        privacyNote.textColor = Theme.textSecondary

        let root = NSStackView(views: [headerRow, columns, privacyNote])
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 10
        root.translatesAutoresizingMaskIntoConstraints = false
        for v in [headerRow, columns, privacyNote] {
            v.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
        }
        content.addSubview(root)
        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            root.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
            root.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            root.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            columns.heightAnchor.constraint(greaterThanOrEqualToConstant: 260)
        ])
    }

    @objc private func toggleTranslation() {
        includeTranslation = includeTranslationCheckbox.state == .on
        render()
    }

    private func render() {
        currentPayload = NotionNoteSendPayload.build(
            from: note,
            target: target,
            includeTranslation: includeTranslation
        )
        targetLabel.stringValue = tr("发送目标：\(NotionPreviewFormatter.targetDisplayText(currentPayload.target))")
        pagePreviewView.string = NotionPreviewFormatter.renderPerBookPagePreview(currentPayload)
        databasePreviewView.string = NotionPreviewFormatter.renderDatabaseItemText(currentPayload)
    }
}
