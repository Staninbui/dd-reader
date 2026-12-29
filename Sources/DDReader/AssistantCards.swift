import AppKit

/// One action of the assistant as a card. What it shows is built from the real note, file
/// and page, never from words the model wrote about them.
@MainActor
final class AssistantCardView: SurfaceView {
    private let session: AssistantSession
    private let action: AssistantAction
    /// Opens the text an export would write.
    private let onPreview: (AssistantExportTarget) -> Void
    private let onReveal: (UUID) -> Void
    private let onOpenBook: (UUID) -> Void
    private let onOpenBookBrief: ((AssistantBookBrief) -> Void)?
    private var editing: Bool
    private let onEditing: (Bool) -> Void
    private var editors: [UUID: FlowTextView] = [:]
    private var acceptButton: AssistantPill?

    init(action: AssistantAction, session: AssistantSession, editing: Bool,
         onEditing: @escaping (Bool) -> Void,
         onPreview: @escaping (AssistantExportTarget) -> Void,
         onReveal: @escaping (UUID) -> Void,
         onOpenBook: @escaping (UUID) -> Void = { _ in },
         onOpenBookBrief: ((AssistantBookBrief) -> Void)? = nil) {
        self.action = action
        self.session = session
        self.editing = editing
        self.onEditing = onEditing
        self.onPreview = onPreview
        self.onReveal = onReveal
        self.onOpenBook = onOpenBook
        self.onOpenBookBrief = onOpenBookBrief
        super.init(fill: Theme.cardSurface, stroke: Theme.cardBorder, radius: 10)
        translatesAutoresizingMaskIntoConstraints = false
        build()
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    private var id: UUID { action.id }

    private func build() {
        subviews.forEach { $0.removeFromSuperview() }
        editors = [:]
        acceptButton = nil
        let rows: [NSView]
        switch action.state {
        case .proposed: rows = proposal()
        case .done: rows = outcome(doneText, symbol: "checkmark.circle", color: Theme.statusGreen)
        case .declined: rows = outcome(declinedText, symbol: "minus.circle", color: Theme.textSecondary)
        case .undone: rows = outcome(tr("已撤销：\(doneText)"), symbol: "arrow.uturn.backward.circle", color: Theme.textSecondary)
        case let .failed(reason): rows = outcome(reason, symbol: "exclamationmark.triangle", color: Theme.statusOrange)
        }
        embed(fullWidthStack(rows, spacing: 7), insets: NSEdgeInsets(top: 9, left: 10, bottom: 9, right: 10))
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(title)
    }

    // MARK: Words

    private var title: String {
        switch action.content {
        case let .notes(drafts): drafts.count == 1 ? tr("要存的笔记") : tr("要存的 \(drafts.count) 条笔记")
        case .change: tr("改这条笔记")
        case let .delete(briefs): tr("删掉 \(briefs.count) 条笔记")
        case let .export(plan): plan.target.title
        case .highlight: tr("高亮")
        case .remember: tr("记住")
        case .visit: tr("翻页")
        case let .books(list): list.count == 1 ? tr("打开这本") : tr("打开其中一本")
        case .sendBookSnippets: tr("发送跨书片段")
        }
    }

    private var doneText: String {
        switch action.content {
        case let .notes(drafts):
            let kept = drafts.filter(\.included)
            if kept.count == 1, let one = kept.first {
                return tr("已存笔记，第 \(one.page) 页：\(Self.short(one.text.isEmpty ? one.quote : one.text))")
            }
            return tr("已存 \(action.noteIDs.isEmpty ? kept.count : action.noteIDs.count) 条笔记")
        case let .change(change): return tr("已改第 \(change.page) 页的笔记：\(Self.short(change.new))")
        case let .delete(briefs): return tr("已删 \(briefs.count) 条笔记")
        case let .export(plan):
            switch plan.target {
            case .obsidian: return tr("已导出 \(plan.count) 条笔记到 Obsidian")
            case .anki: return tr("已导出 \(plan.count) 张生词卡。在 Anki 里选「文件 › 导入…」就能用")
            case .pdf: return tr("已导出带批注的 PDF，原文件没有改动")
            }
        case let .highlight(page, text): return tr("已高亮第 \(page) 页：\(Self.short(text))")
        case let .remember(text): return tr("已记住：\(text)")
        case let .visit(page): return tr("已翻到第 \(page) 页")
        case .books: return title
        case let .sendBookSnippets(disclosure): return tr("已向 \(disclosure.service) 发送 \(disclosure.books.count) 本书的片段")
        }
    }

    private var declinedText: String {
        switch action.content {
        case .notes: tr("没有存")
        case .change: tr("没有改")
        case .delete: tr("没有删")
        case .export: tr("没有导出")
        case .highlight, .remember, .visit, .books: tr("没有做")
        case .sendBookSnippets: tr("已取消发送跨书片段")
        }
    }

    static func short(_ text: String, _ limit: Int = 40) -> String {
        let line = ExplainRequest.collapse(text)
        return line.count > limit ? String(line.prefix(limit)) + "…" : line
    }

    // MARK: Rows

    private func heading(_ text: String, _ symbol: String) -> NSView {
        let icon = NSImageView(image: Theme.symbol(symbol, "", size: 12, weight: .medium))
        icon.contentTintColor = Theme.textSecondary
        icon.setAccessibilityElement(false)
        icon.setContentHuggingPriority(.required, for: .horizontal)
        let label = AssistantStyle.label(text, color: .labelColor, font: .systemFont(ofSize: 12, weight: .semibold))
        let row = NSStackView(views: [icon, label])
        row.orientation = .horizontal
        row.distribution = .fill
        row.alignment = .firstBaseline
        row.spacing = 5
        return row
    }

    private func buttons(_ views: [NSView]) -> NSView {
        let row = NSStackView(views: views + [NSView()])
        row.orientation = .horizontal
        row.distribution = .fill
        row.spacing = 6
        return row
    }

    private func outcome(_ text: String, symbol: String, color: NSColor) -> [NSView] {
        let icon = NSImageView(image: Theme.symbol(symbol, "", size: 12, weight: .medium))
        icon.contentTintColor = color
        icon.setAccessibilityElement(false)
        icon.setContentHuggingPriority(.required, for: .horizontal)
        let label = AssistantStyle.label(text, color: .labelColor, font: .systemFont(ofSize: 12))
        let row = NSStackView(views: [icon, label])
        row.orientation = .horizontal
        row.distribution = .fill
        row.alignment = .firstBaseline
        row.spacing = 6
        var rows: [NSView] = [row]
        if let remark = action.remark { rows.append(AssistantStyle.label(remark, color: Theme.statusOrange)) }
        var actions: [NSView] = []
        let id = self.id
        let session = self.session
        if session.canUndo(action) {
            if case .visit = action.content {
                actions.append(AssistantPill.make(tr("回到原处"), symbol: "arrow.uturn.backward") { session.undo(id) })
            } else {
                actions.append(AssistantPill.make(tr("撤销"), symbol: "arrow.uturn.backward") { session.undo(id) })
            }
            if case .export = action.content {
                actions.append(AssistantPill.make(tr("在访达中显示"), tint: Theme.textSecondary) { [onReveal] in onReveal(id) })
            }
        } else if session.canRetry(action) {
            actions.append(AssistantPill.make(tr("再试一次")) { session.accept(id) })
        }
        if !actions.isEmpty { rows.append(buttons(actions)) }
        return rows
    }

    private func proposal() -> [NSView] {
        let id = self.id
        let session = self.session
        let decline = { (title: String) in
            AssistantPill.make(title, tint: Theme.textSecondary) { session.decline(id) }
        }
        switch action.content {
        case let .notes(drafts):
            var rows = [heading(title, "square.and.pencil")]
            rows += drafts.map { draftRow($0, listed: drafts.count > 1) }
            let accept = AssistantPill.make(tr("存下"), prominent: true) { [weak self] in self?.commitThen { session.accept(id) } }
            acceptButton = accept
            var actions: [NSView] = [accept]
            if !editing { actions.append(editButton()) }
            rows.append(buttons(actions + [decline(tr("不要"))]))
            countIncluded(drafts)
            return rows

        case let .change(change):
            let old = AssistantStyle.label(change.old.isEmpty ? tr("（只有摘录，没有想法）") : change.old, font: .systemFont(ofSize: 12))
            var rows = [heading(tr("\(title) · 第 \(change.page) 页"), "pencil.line"),
                        AssistantStyle.label(tr("改前"), color: Theme.statusRed), old,
                        AssistantStyle.label(tr("改后"), color: Theme.statusGreen)]
            rows.append(editing ? editor(change.noteID, change.new) : text(change.new))
            var actions: [NSView] = [AssistantPill.make(tr("改掉"), prominent: true) { [weak self] in
                self?.commitThen { session.accept(id) }
            }]
            if !editing { actions.append(editButton()) }
            rows.append(buttons(actions + [decline(tr("不要"))]))
            return rows

        case let .delete(briefs):
            var rows = [heading(title, "trash")]
            for brief in briefs {
                rows.append(AssistantStyle.label(tr("第 \(brief.page) 页 · \(Self.short(brief.text, 90))"), font: .systemFont(ofSize: 12)))
            }
            rows.append(buttons([AssistantPill.make(tr("删掉"), tint: Theme.statusRed) { session.accept(id) }, decline(tr("留着"))]))
            return rows

        case let .export(plan):
            var rows = [heading(title, "square.and.arrow.up")]
            for line in exportLines(plan) { rows.append(AssistantStyle.label(line, font: .systemFont(ofSize: 12))) }
            var actions: [NSView] = [AssistantPill.make(plan.target == .pdf ? tr("选位置…") : tr("导出"), prominent: true) { session.accept(id) }]
            if plan.target != .pdf {
                actions.append(AssistantPill.make(tr("先看内容")) { [onPreview] in onPreview(plan.target) })
            }
            rows.append(buttons(actions + [decline(tr("取消"))]))
            return rows

        case let .books(list):
            return [heading(title, "books.vertical")] + list.map(bookRow)

        case let .sendBookSnippets(disclosure):
            var rows = [heading(tr("将向 \(disclosure.service) 发送以下书的片段"), "doc.text.magnifyingglass")]
            for book in disclosure.books {
                let pageText = UnsearchableBookSummary.formatPageRanges(book.pages)
                let label = pageText.isEmpty ? book.title : tr("《\(book.title)》· 第 \(pageText) 页")
                rows.append(AssistantStyle.label(label, color: .labelColor, font: .systemFont(ofSize: 12, weight: .medium)))
                if !book.preview.isEmpty {
                    rows.append(AssistantStyle.label(Self.short(book.preview, 140), font: .systemFont(ofSize: 11.5)))
                }
            }
            rows.append(AssistantStyle.label(CompanionSendPreview.amount(disclosure.characterCount)))
            rows.append(buttons([
                AssistantPill.make(tr("发送这些片段"), prominent: true) { session.accept(id) },
                decline(tr("不发送"))
            ]))
            return rows

        case .highlight, .remember, .visit:
            return []
        }
    }

    private func bookRow(_ book: AssistantBookBrief) -> NSView {
        let name = AssistantStyle.label(book.title, color: .labelColor, font: .systemFont(ofSize: 12.5, weight: .medium))
        name.maximumNumberOfLines = 2
        var detail = book.detail
        if let page = book.page, detail.isEmpty {
            detail = tr("第 \(page) 页")
        }
        let words = fullWidthStack(detail.isEmpty ? [name] : [name, AssistantStyle.label(detail)], spacing: 2)
        let open = AssistantPill.make(tr("打开")) { [onOpenBook, onOpenBookBrief] in
            if let onOpenBookBrief { onOpenBookBrief(book) } else { onOpenBook(book.id) }
        }
        open.setAccessibilityLabel(tr("打开《\(book.title)》"))
        open.setContentHuggingPriority(.required, for: .horizontal)
        open.setContentCompressionResistancePriority(.required, for: .horizontal)
        words.setHuggingPriority(.init(1), for: .horizontal)
        let row = NSStackView(views: [words, open])
        row.orientation = .horizontal
        row.distribution = .fill
        row.alignment = .centerY
        row.spacing = 8
        return row
    }

    private func exportLines(_ plan: AssistantExportPlan) -> [String] {
        var lines: [String] = []
        switch plan.target {
        case .obsidian:
            let notes: String = switch plan.newCount {
            case nil: tr("共 \(plan.count) 条笔记")
            case 0: tr("共 \(plan.count) 条笔记，都已经在文件里")
            case let new?: tr("共 \(plan.count) 条笔记，其中 \(new) 条是新的")
            }
            lines.append(notes)
        case .anki:
            lines.append(tr("这本书查过的 \(plan.count) 个词"))
        case .pdf:
            lines.append(tr("\(plan.count) 处高亮、划线、笔记、便签和文本框。原文件不会改动"))
        }
        if plan.needsFolder {
            lines.append(tr("还没有选过文件夹，点「导出」后先选一个"))
        } else if !plan.file.isEmpty {
            lines.append(plan.updates ? tr("更新文件：\(plan.file)") : tr("新文件：\(plan.file)"))
        }
        return lines
    }

    private func draftRow(_ draft: AssistantNoteDraft, listed: Bool) -> NSView {
        let place = AssistantStyle.label(tr("第 \(draft.page) 页 · “\(Self.short(draft.quote, 60))”"))
        var column: [NSView] = [place]
        if !draft.quoteFound {
            column.append(AssistantStyle.label(tr("原文里没找到它引的那句，会挂在这一页的开头"), color: Theme.statusOrange))
        }
        if draft.source?.isRecognized == true {
            column.append(AssistantStyle.label(tr("识别自扫描页，可能有错字")))
        }
        column.append(editing ? editor(draft.id, draft.text) : text(draft.text.isEmpty ? tr("（只存摘录）") : draft.text))
        let words = fullWidthStack(column, spacing: 3)
        guard listed else { return words }
        let box = AssistantCheckbox.make(on: draft.included, label: tr("存第 \(draft.page) 页这一条")) { [weak self] on in
            guard let self else { return }
            // Typed words are kept: the card is rebuilt when a tick changes the action.
            self.commit()
            self.session.includeDraft(self.id, draft.id, on)
        }
        words.alphaValue = draft.included ? 1 : 0.5
        let row = NSStackView(views: [box, words])
        row.orientation = .horizontal
        row.distribution = .fill
        row.alignment = .top
        row.spacing = 5
        return row
    }

    private func text(_ value: String) -> NSView {
        let view = FlowTextView.make(label: tr("笔记内容"))
        view.show(AssistantStyle.plain(value))
        return view
    }

    private func editor(_ key: UUID, _ value: String) -> NSView {
        let view = FlowTextView.make(editable: true, label: tr("修改笔记内容"))
        view.string = value
        editors[key] = view
        let well = SurfaceView(fill: Theme.inputSurface, stroke: Theme.cardBorder, radius: 6)
        return well.embed(view, insets: NSEdgeInsets(top: 1, left: 1, bottom: 1, right: 1))
    }

    private func editButton() -> NSView {
        AssistantPill.make(tr("改一改"), tint: Theme.textSecondary) { [weak self] in
            guard let self else { return }
            self.editing = true
            self.onEditing(true)
            self.build()
            if let first = self.editors.values.first { self.window?.makeFirstResponder(first) }
        }
    }

    private func countIncluded(_ drafts: [AssistantNoteDraft]) {
        let count = drafts.filter(\.included).count
        acceptButton?.isEnabled = count > 0
        if drafts.count > 1 { acceptButton?.title = count > 0 ? tr("存下 \(count) 条") : tr("存下") }
    }

    // MARK: Editing

    /// Hands what was typed on the card to the action.
    private func commit() {
        let typed = editors.mapValues { $0.string.trimmingCharacters(in: .whitespacesAndNewlines) }
        editors = [:]
        guard !typed.isEmpty else { return }
        switch action.content {
        case let .notes(drafts):
            for draft in drafts {
                if let words = typed[draft.id], words != draft.text { session.editDraft(id, draft.id, text: words) }
            }
        case let .change(change):
            if let words = typed[change.noteID], words != change.new { session.editChange(id, text: words) }
        default:
            break
        }
    }

    private func commitThen(_ body: () -> Void) {
        commit()
        onEditing(false)
        body()
    }
}

/// A checkbox that runs a closure.
final class AssistantCheckbox: NSButton {
    private var handler: ((Bool) -> Void)?

    static func make(on: Bool, label: String, _ handler: @escaping (Bool) -> Void) -> AssistantCheckbox {
        let box = AssistantCheckbox(checkboxWithTitle: "", target: nil, action: nil)
        box.state = on ? .on : .off
        box.handler = handler
        box.target = box
        box.action = #selector(flip)
        box.setAccessibilityLabel(label)
        box.setContentHuggingPriority(.required, for: .horizontal)
        return box
    }

    @objc private func flip() { handler?(state == .on) }
}
