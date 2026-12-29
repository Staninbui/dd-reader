import AppKit

/// The library's left column: shelves, reading progress and collections, each with a count.
/// A shelf and a progress choice work together, so 论文 + 未读 are the papers still to read.
@MainActor
final class LibrarySidebar: NSView {
    static let width: CGFloat = 190
    private static let rowHeight: CGFloat = 28

    var onShelf: ((LibraryShelf) -> Void)?
    var onFilter: ((LibraryFilter?) -> Void)?
    var onNewCollection: (() -> Void)?
    var onWordBook: (() -> Void)?
    var onToggleIndexPause: (() -> Void)?
    var onIndexLockedBooks: (() -> Void)?
    var collectionMenu: ((String) -> NSMenu?)?

    private let backdrop = TintedBackdrop(material: .sidebar)
    private let line = SurfaceView(fill: Theme.divider)
    private let scroll = NSScrollView()
    private let content = Content()
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let indexFooter = FlippedView()
    private let indexDivider = SurfaceView(fill: Theme.divider)
    private let indexLabel = NSTextField(wrappingLabelWithString: "")
    private let pauseResumeButton = PillButton(title: "", target: nil, action: nil)
    private let lockedLabel = NSTextField(wrappingLabelWithString: "")
    private let lockedIndexButton = PillButton(title: "", target: nil, action: nil)
    private(set) var rows: [Row] = []

    private final class FlippedView: NSView {
        override var isFlipped: Bool { true }
    }

    private final class Content: NSView {
        override var isFlipped: Bool { true }
    }

    init() {
        super.init(frame: .zero)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = content
        statusLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        statusLabel.textColor = Theme.textSecondary
        statusLabel.maximumNumberOfLines = 3

        indexLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        indexLabel.textColor = Theme.textSecondary
        indexLabel.maximumNumberOfLines = 3
        pauseResumeButton.controlSize = .small
        pauseResumeButton.target = self
        pauseResumeButton.action = #selector(toggleIndexPauseClicked)
        pauseResumeButton.restyle()

        lockedLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        lockedLabel.textColor = Theme.statusOrange
        lockedLabel.maximumNumberOfLines = 2
        lockedIndexButton.controlSize = .small
        lockedIndexButton.title = tr("为加密 PDF 建立索引…")
        lockedIndexButton.target = self
        lockedIndexButton.action = #selector(indexLockedBooksClicked)
        lockedIndexButton.restyle()

        for child in [indexDivider, indexLabel, pauseResumeButton, lockedLabel, lockedIndexButton] as [NSView] {
            indexFooter.addSubview(child)
        }
        indexFooter.isHidden = true

        for view in [backdrop, scroll, statusLabel, indexFooter, line] { addSubview(view) }
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    override var isFlipped: Bool { true }

    /// Work going on in the background, at the bottom of the column.
    var status = "" {
        didSet {
            guard status != oldValue else { return }
            statusLabel.stringValue = status
            needsLayout = true
        }
    }

    var indexProgress = IndexProgress() {
        didSet {
            guard indexProgress != oldValue else { return }
            refreshIndexFooter()
        }
    }

    private func refreshIndexFooter() {
        let hasProgress = indexProgress.state != .idle
        let hasLocked = indexProgress.skippedLockedCount > 0
        indexFooter.isHidden = !hasProgress && !hasLocked

        indexLabel.isHidden = !hasProgress
        pauseResumeButton.isHidden = !hasProgress
        if indexProgress.state == .indexing {
            indexLabel.stringValue = tr("正在建立全文索引 \(indexProgress.completedBooks) / \(indexProgress.totalBooks)…")
            pauseResumeButton.title = tr("暂停")
            pauseResumeButton.restyle()
        } else if indexProgress.state == .paused {
            indexLabel.stringValue = tr("全文索引已暂停（\(indexProgress.completedBooks) / \(indexProgress.totalBooks)）")
            pauseResumeButton.title = tr("继续")
            pauseResumeButton.restyle()
        } else {
            indexLabel.stringValue = ""
        }

        lockedLabel.isHidden = !hasLocked
        lockedIndexButton.isHidden = !hasLocked
        if hasLocked {
            lockedLabel.stringValue = tr("\(indexProgress.skippedLockedCount) 本加密 PDF 未建索引")
            lockedIndexButton.title = tr("为加密 PDF 建立索引…")
            lockedIndexButton.restyle()
        } else {
            lockedLabel.stringValue = ""
        }
        needsLayout = true
    }

    @objc private func toggleIndexPauseClicked() { onToggleIndexPause?() }
    @objc private func indexLockedBooksClicked() { onIndexLockedBooks?() }

    func show(_ result: LibraryResult, query: LibraryQuery, collections: [String], words: Int = 0) {
        var rows: [Row] = []
        func shelf(_ shelf: LibraryShelf, _ symbol: String) -> Row {
            let row = Row(title: shelf.title, symbol: symbol, count: result.shelfCounts[shelf] ?? 0, chosen: query.shelf == shelf)
            row.onClick = { [weak self] in self?.onShelf?(shelf) }
            return row
        }
        rows.append(Row(header: tr("书库")))
        rows.append(shelf(.all, "square.grid.2x2"))
        for kind in LibraryKind.allCases { rows.append(shelf(.kind(kind), kind.symbol)) }
        rows.append(Row(header: tr("进度")))
        for filter in LibraryFilter.allCases {
            let chosen = query.filter == filter
            let row = Row(title: filter.title, symbol: filter.symbol, count: result.filterCounts[filter] ?? 0, chosen: chosen)
            row.toolTip = chosen ? tr("再点一次取消") : nil
            row.onClick = { [weak self] in self?.onFilter?(chosen ? nil : filter) }
            rows.append(row)
        }
        rows.append(Row(header: tr("合集")))
        for name in collections {
            let row = shelf(.collection(name), "folder")
            row.menuProvider = { [weak self] in self?.collectionMenu?(name) }
            row.toolTip = name
            rows.append(row)
        }
        let add = Row(title: tr("新建合集…"), symbol: "plus", count: nil, chosen: false)
        add.onClick = { [weak self] in self?.onNewCollection?() }
        rows.append(add)
        rows.append(Row(header: tr("查词")))
        let wordBook = Row(title: tr("生词本"), symbol: "character.book.closed", count: words, chosen: false)
        wordBook.toolTip = tr("查过的词都在这里（⇧⌘B）")
        wordBook.onClick = { [weak self] in self?.onWordBook?() }
        rows.append(wordBook)

        self.rows.forEach { $0.removeFromSuperview() }
        self.rows = rows
        rows.forEach(content.addSubview)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        backdrop.frame = bounds
        line.frame = CGRect(x: bounds.maxX - 1, y: 0, width: 1, height: bounds.height)
        let inner = bounds.width - 20
        let textWidth = max(40, inner - 12)
        let statusHeight = status.isEmpty ? 0 : ceil(statusLabel.sizeThatFits(NSSize(width: textWidth, height: 60)).height) + 12

        var indexHeight: CGFloat = 0
        if !indexFooter.isHidden {
            var y: CGFloat = 8
            indexDivider.frame = CGRect(x: 12, y: 0, width: max(0, bounds.width - 24), height: 1)
            if !indexLabel.isHidden {
                let lh = ceil(indexLabel.sizeThatFits(NSSize(width: textWidth, height: 60)).height)
                indexLabel.frame = CGRect(x: 16, y: y, width: textWidth, height: lh)
                y += lh + 6
                let btnSize = pauseResumeButton.intrinsicContentSize
                pauseResumeButton.frame = CGRect(x: 16, y: y, width: min(textWidth, ceil(btnSize.width)), height: btnSize.height)
                y += btnSize.height + (lockedLabel.isHidden ? 8 : 10)
            }
            if !lockedLabel.isHidden {
                let lh = ceil(lockedLabel.sizeThatFits(NSSize(width: textWidth, height: 48)).height)
                lockedLabel.frame = CGRect(x: 16, y: y, width: textWidth, height: lh)
                y += lh + 6
                let btnSize = lockedIndexButton.intrinsicContentSize
                lockedIndexButton.frame = CGRect(x: 16, y: y, width: min(textWidth, ceil(btnSize.width)), height: btnSize.height)
                y += btnSize.height + 8
            }
            indexHeight = y
        }

        let footerHeight = statusHeight + indexHeight
        indexFooter.frame = CGRect(x: 0, y: bounds.height - indexHeight, width: bounds.width - 1, height: indexHeight)
        statusLabel.frame = CGRect(x: 16, y: bounds.height - footerHeight + 4, width: textWidth, height: max(0, statusHeight - 10))
        scroll.frame = CGRect(x: 0, y: 0, width: bounds.width - 1, height: max(0, bounds.height - footerHeight))
        var top: CGFloat = 10
        for row in rows {
            if row.isHeader, top > 10 { top += 10 }
            let height = row.isHeader ? 22 : Self.rowHeight
            row.frame = CGRect(x: 10, y: top, width: max(0, inner), height: height)
            top += height
        }
        content.frame = CGRect(x: 0, y: 0, width: scroll.contentSize.width, height: max(top + 10, scroll.contentSize.height))
    }

    final class Row: NSView {
        let title: String
        let count: Int?
        let chosen: Bool
        let isHeader: Bool
        private let symbol: String
        private var hovering = false
        var onClick: (() -> Void)?
        var menuProvider: (() -> NSMenu?)?

        convenience init(header: String) {
            self.init(title: header, symbol: "", count: nil, chosen: false, isHeader: true)
        }

        init(title: String, symbol: String, count: Int?, chosen: Bool, isHeader: Bool = false) {
            self.title = title
            self.symbol = symbol
            self.count = count
            self.chosen = chosen
            self.isHeader = isHeader
            super.init(frame: .zero)
            setAccessibilityElement(true)
            setAccessibilityRole(isHeader ? .staticText : .button)
            setAccessibilityLabel(count.map { tr("\(title)，\($0) 个") } ?? title)
            setAccessibilitySelected(chosen)
        }

        required init?(coder: NSCoder) { fatalError("Programmatic view") }

        override var isFlipped: Bool { true }

        override func draw(_ dirtyRect: NSRect) {
            if isHeader {
                LibraryDrawing.draw(LibraryDrawing.text(title, .systemFont(ofSize: 11, weight: .semibold), Theme.textSecondary),
                                    in: CGRect(x: 8, y: 3, width: bounds.width - 16, height: 15))
                return
            }
            if chosen || hovering {
                (chosen ? NSColor.controlAccentColor.withAlphaComponent(0.16) : Theme.hoverSurface).setFill()
                NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
            }
            let color = chosen ? Theme.statusBlue : NSColor.labelColor
            let quiet = chosen ? Theme.statusBlue : Theme.textSecondary
            if let icon = LibraryDrawing.symbol(symbol, 12.5, quiet) {
                icon.draw(in: CGRect(x: 16 - icon.size.width / 2, y: bounds.midY - icon.size.height / 2, width: icon.size.width, height: icon.size.height),
                          from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
            var right = bounds.width - 8
            if let count {
                let number = LibraryDrawing.text("\(count)", .monospacedDigitSystemFont(ofSize: 11.5, weight: chosen ? .semibold : .regular), quiet)
                let width = ceil(number.size().width) + 1
                LibraryDrawing.draw(number, in: CGRect(x: right - width, y: 6.5, width: width, height: 16))
                right -= width + 6
            }
            LibraryDrawing.draw(LibraryDrawing.text(title, .systemFont(ofSize: 13, weight: chosen ? .semibold : .regular), color),
                                in: CGRect(x: 32, y: 5.5, width: max(0, right - 32), height: 18))
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            guard !isHeader else { return }
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        }

        override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
        override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }
        override func mouseDown(with event: NSEvent) {}
        override func mouseUp(with event: NSEvent) {
            if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
        }
        override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }

        override func accessibilityPerformPress() -> Bool {
            guard let onClick else { return false }
            onClick()
            return true
        }
    }
}
