import PDFKit

final class OutlineSidebar: NSView, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
    let tree = NSOutlineView()
    private let scroll = NSScrollView()
    private let title = NSTextField(labelWithString: tr("目录"))
    private let empty = NSTextField(labelWithString: tr("此 PDF 没有目录"))
    private let emptyIcon = NSImageView(image: Theme.symbol("list.bullet.indent", tr("无目录"), size: 22, weight: .regular))
    private(set) var reader: Reader
    var onOpenInOtherPane: ((PDFDestination) -> Void)?
    private weak var document: PDFDocument?
    private var root: PDFOutline?
    private var chapters: [(item: PDFOutline, entry: OutlineChapterEntry)] = []
    private var current: PDFOutline?

    init(reader: Reader) {
        self.reader = reader
        super.init(frame: .zero)
        isHidden = true
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        empty.textColor = Theme.textSecondary
        empty.font = .systemFont(ofSize: 12)
        empty.alignment = .center
        emptyIcon.contentTintColor = .tertiaryLabelColor
        emptyIcon.setAccessibilityElement(false)
        let column = NSTableColumn(identifier: .init("chapter"))
        column.minWidth = 50
        tree.addTableColumn(column)
        tree.outlineTableColumn = column
        tree.headerView = nil
        tree.rowHeight = 28
        tree.indentationPerLevel = 13
        tree.style = .inset
        tree.dataSource = self
        tree.delegate = self
        tree.target = self
        tree.action = #selector(choose)
        tree.backgroundColor = .clear
        let contextMenu = NSMenu()
        contextMenu.delegate = self
        tree.menu = contextMenu
        tree.setAccessibilityLabel(tr("PDF 目录"))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = tree
        for child in [title, scroll, emptyIcon, empty] { addSubview(child) }
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    override func layout() {
        super.layout()
        title.frame = CGRect(x: 13, y: bounds.height - 29, width: bounds.width - 20, height: 20)
        scroll.frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - 34))
        tree.sizeLastColumnToFit()
        emptyIcon.frame = CGRect(x: 0, y: bounds.height - 76, width: bounds.width, height: 28)
        empty.frame = CGRect(x: 8, y: bounds.height - 100, width: max(0, bounds.width - 16), height: 18)
    }

    private func reload(_ doc: PDFDocument?) {
        document = doc
        root = doc?.outlineRoot
        current = nil
        chapters.removeAll()
        tree.reloadData()
        tree.expandItem(nil, expandChildren: true)
        empty.isHidden = tree.numberOfRows > 0
        emptyIcon.isHidden = empty.isHidden
        scroll.isHidden = !empty.isHidden
        guard let doc else { return }
        for row in 0..<tree.numberOfRows {
            guard let item = tree.item(atRow: row) as? PDFOutline,
                  let dest = item.destination, let page = dest.page, page.document === doc else { continue }
            let entry = OutlineChapterEntry(
                title: item.label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                pageIndex: doc.index(for: page),
                y: dest.point.y
            )
            chapters.append((item, entry))
        }
    }

    func bind(to newReader: Reader) {
        guard newReader !== reader else {
            update()
            return
        }
        reader = newReader
        if !isHidden {
            reload(newReader.view.document)
            update()
        } else {
            document = nil
        }
    }

    func update() {
        guard !isHidden else { return }
        let view = reader.view
        if document !== view.document { reload(view.document) }
        guard let page = view.currentPage, let doc = view.document else { return }
        let index = doc.index(for: page)
        let top = reader.navigation.chapterY ?? view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.maxY - 12), to: page).y
        let matchIndex = ChapterMatcher.currentChapterIndex(in: chapters.map(\.entry), pageIndex: index, y: top)
        guard let item = matchIndex.map({ chapters[$0].item }) else { current = nil; tree.deselectAll(nil); return }
        if current !== item {
            current = item
            var parent = item.parent
            while let ancestor = parent, ancestor !== root {
                tree.expandItem(ancestor)
                parent = ancestor.parent
            }
        }
        let row = tree.row(forItem: item)
        if row >= 0 && tree.selectedRow != row {
            tree.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            tree.scrollRowToVisible(row)
        }
    }

    @objc private func choose() {
        guard tree.clickedRow >= 0, let item = tree.item(atRow: tree.clickedRow) as? PDFOutline else { return }
        if item.destination == nil && item.numberOfChildren > 0 {
            if tree.isItemExpanded(item) { tree.collapseItem(item) } else { tree.expandItem(item) }
        } else {
            reader.navigation.visit(item.destination)
        }
        update()
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        ((item as? PDFOutline) ?? root)?.numberOfChildren ?? 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        ((item as? PDFOutline) ?? root)!.child(at: index)!
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? PDFOutline)?.numberOfChildren ?? 0 > 0
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        let text = (item as? PDFOutline)?.label ?? tr("未命名章节")
        let label = NSTextField(labelWithString: text)
        label.lineBreakMode = .byTruncatingTail
        label.font = .systemFont(ofSize: 12.5)
        label.toolTip = text
        label.translatesAutoresizingMaskIntoConstraints = false
        let cell = NSTableCellView()
        cell.textField = label
        cell.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = tree.clickedRow >= 0 ? tree.clickedRow : tree.selectedRow
        guard row >= 0, let item = tree.item(atRow: row) as? PDFOutline,
              let destination = item.destination else { return }
        let menuItem = NSMenuItem(title: tr("在另一边打开"), action: #selector(openRowInOtherPane(_:)), keyEquivalent: "")
        menuItem.target = self
        menuItem.representedObject = destination
        menu.addItem(menuItem)
    }

    @objc private func openRowInOtherPane(_ sender: NSMenuItem) {
        guard let destination = sender.representedObject as? PDFDestination else { return }
        onOpenInOtherPane?(destination)
    }
}
