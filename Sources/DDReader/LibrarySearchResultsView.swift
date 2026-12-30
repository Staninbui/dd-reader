import AppKit

/// Displays cross-book full-text search hits grouped by book, plus explicit notices for
/// encrypted PDFs and scanned/non-extractable/empty pages across the current library scope.
@MainActor
final class LibrarySearchResultsView: NSView {
    private(set) var groups: [BookSearchGroup] = []
    private(set) var unsearchable: [UnsearchableBookSummary] = []
    private(set) var result = LibraryTextSearchResult()
    private(set) var queryText = ""

    var onOpenMatch: ((LibraryItem, PageSearchHit) -> Void)?
    var onIndexLockedBook: ((LibraryItem) -> Void)?
    var onShowAllForBook: ((LibraryItem) -> Void)?
    var menuProvider: ((UUID) -> NSMenu?)?

    private let scroll = NSScrollView()
    private let content = FlippedContent()
    private var models: [RowModel] = []
    private var frames: [CGRect] = []
    private var mounted: [Int: NSView] = [:]
    private var lastLayoutWidth: CGFloat = 0
    private var pendingScrollOrigin: NSPoint?

    private enum RowModel {
        case sectionHeader(String)
        case bookHeader(BookSearchGroup)
        case hit(item: LibraryItem, hit: PageSearchHit, striped: Bool)
        case lockedNotice(LibraryItem)
        case unsearchableNotice(item: LibraryItem, message: String)
    }

    private final class FlippedContent: NSView {
        override var isFlipped: Bool { true }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = content
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(clipBoundsDidChange),
            name: NSView.boundsDidChangeNotification,
            object: scroll.contentView
        )
        addSubview(scroll)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    override var isFlipped: Bool { true }

    var hasContent: Bool {
        !groups.isEmpty || !unsearchable.isEmpty
    }

    func update(query: String, result: LibraryTextSearchResult) {
        let sameQuery = !query.isEmpty && query == queryText
        let savedOrigin = sameQuery ? scroll.contentView.bounds.origin : .zero
        queryText = query
        self.result = result
        groups = result.groups
        unsearchable = result.unsearchable
        pendingScrollOrigin = savedOrigin
        rebuildModels()
    }

    func replaceGroup(_ updated: BookSearchGroup) {
        guard let idx = result.groups.firstIndex(where: {
            $0.item.id == updated.item.id || $0.item.fingerprint == updated.item.fingerprint
        }) else {
            return
        }
        let savedOrigin = scroll.contentView.bounds.origin
        result.groups[idx] = updated
        groups = result.groups
        let anyGroupTruncated = result.groups.contains(where: \.isTruncated)
        let missingBooks = result.groups.count < result.totalMatchingBooks
        result.isTruncated = anyGroupTruncated || missingBooks
        if !result.isTruncated {
            result.totalMatchingPages = result.groups.reduce(0) { $0 + $1.totalMatchingPages }
        }
        pendingScrollOrigin = savedOrigin
        rebuildModels()
    }

    private func rebuildModels() {
        for view in mounted.values { view.removeFromSuperview() }
        mounted.removeAll(keepingCapacity: true)
        models.removeAll(keepingCapacity: true)
        frames.removeAll(keepingCapacity: true)
        lastLayoutWidth = 0

        let totalHits = groups.reduce(0) { $0 + $1.hits.count }
        if totalHits > 0 {
            let headerTitle: String
            if result.isTruncated {
                headerTitle = tr("正文中匹配 \(result.totalMatchingBooks) 本书共 \(result.totalMatchingPages) 页（当前展示前 \(totalHits) 处，可点「显示全部」看全本）")
            } else {
                headerTitle = tr("正文中找到 \(totalHits) 处")
            }
            models.append(.sectionHeader(headerTitle))
        }

        for group in groups {
            models.append(.bookHeader(group))
            for (idx, hit) in group.hits.enumerated() {
                models.append(.hit(item: group.item, hit: hit, striped: idx % 2 == 1))
            }
        }

        let locked = unsearchable.filter(\.isLockedSkipped)
        if !locked.isEmpty {
            models.append(.sectionHeader(tr("\(locked.count) 本加密 PDF 未建索引")))
            for summary in locked {
                models.append(.lockedNotice(summary.item))
            }
        }

        for summary in unsearchable where !summary.isLockedSkipped {
            if summary.isUnreadable {
                let message = tr("《\(summary.item.shownTitle)》当前无法读取，未建立全文索引")
                models.append(.unsearchableNotice(item: summary.item, message: message))
                continue
            }
            let primaryPages = summary.scannedPages + summary.notAllowedPages
            let pages: [Int]
            if !primaryPages.isEmpty {
                pages = primaryPages
            } else if summary.item.pageCount > 0, summary.emptyPages.count == summary.item.pageCount {
                pages = summary.emptyPages
            } else {
                pages = []
            }
            guard !pages.isEmpty else { continue }
            let formatted = UnsearchableBookSummary.formatPageRanges(pages)
            let message = tr("《\(summary.item.shownTitle)》有 \(pages.count) 页无法搜索（\(formatted)）")
            models.append(.unsearchableNotice(item: summary.item, message: message))
        }

        if bounds.width > 0 && bounds.height > 0 {
            relayoutFramesAndMount()
        } else {
            needsLayout = true
        }
    }

    override func layout() {
        super.layout()
        relayoutFramesAndMount()
    }

    @objc private func clipBoundsDidChange() {
        syncVisibleRows()
    }

    private func relayoutFramesAndMount() {
        scroll.frame = bounds
        let width = max(200, scroll.contentSize.width)
        let inset = LibraryView.contentInset
        let rowWidth = max(40, width - inset * 2)

        if abs(width - lastLayoutWidth) > 0.5 || frames.count != models.count {
            lastLayoutWidth = width
            frames.removeAll(keepingCapacity: true)
            frames.reserveCapacity(models.count)

            var y: CGFloat = 10
            for model in models {
                let height: CGFloat
                switch model {
                case .sectionHeader:
                    if y > 10 { y += 10 }
                    height = 24
                case .bookHeader:
                    if y > 34 { y += 8 }
                    height = 30
                case let .hit(_, hit, _):
                    height = Self.estimatedHitHeight(snippet: hit.snippet, forWidth: rowWidth)
                case .lockedNotice:
                    height = 32
                case let .unsearchableNotice(_, message):
                    height = Self.estimatedNoticeHeight(message: message, forWidth: rowWidth)
                }
                frames.append(CGRect(x: inset, y: y, width: rowWidth, height: height))
                y += height + 4
            }
            content.frame = CGRect(x: 0, y: 0, width: width, height: max(y + 12, scroll.contentSize.height))
            for (idx, view) in mounted where idx < frames.count {
                view.frame = frames[idx]
            }
        }

        if let desired = pendingScrollOrigin {
            pendingScrollOrigin = nil
            let maxY = max(0, content.frame.height - scroll.contentView.bounds.height)
            let clamped = NSPoint(x: 0, y: min(max(0, desired.y), maxY))
            if scroll.contentView.bounds.origin != clamped {
                scroll.contentView.scroll(to: clamped)
                scroll.reflectScrolledClipView(scroll.contentView)
            }
        }
        syncVisibleRows()
    }

    private func syncVisibleRows() {
        guard !models.isEmpty, frames.count == models.count else { return }
        let visible = scroll.contentView.bounds.insetBy(dx: 0, dy: -260)

        // Binary-search first index whose maxY >= visible.minY.
        var lo = 0
        var hi = frames.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if frames[mid].maxY < visible.minY {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        var keep = IndexSet()
        // Always keep the top summary header mounted for accessibility and instant header inspection.
        if case .sectionHeader = models[0] {
            keep.insert(0)
        }
        var idx = lo
        while idx < frames.count && frames[idx].minY <= visible.maxY {
            keep.insert(idx)
            idx += 1
        }

        for (existingIdx, view) in mounted where !keep.contains(existingIdx) {
            view.removeFromSuperview()
            mounted.removeValue(forKey: existingIdx)
        }
        for i in keep {
            if let existing = mounted[i] {
                if existing.frame != frames[i] { existing.frame = frames[i] }
            } else {
                let view = makeView(for: models[i])
                view.frame = frames[i]
                content.addSubview(view)
                mounted[i] = view
            }
        }
    }

    private func makeView(for model: RowModel) -> NSView {
        switch model {
        case let .sectionHeader(title):
            return SectionHeaderView(title: title)
        case let .bookHeader(group):
            let bookRow = BookHeaderView(group: group)
            bookRow.onShowAll = { [weak self] in self?.onShowAllForBook?(group.item) }
            bookRow.menuProvider = { [weak self] in self?.menuProvider?(group.item.id) }
            return bookRow
        case let .hit(item, hit, striped):
            let hitRow = HitRowView(item: item, hit: hit, striped: striped)
            hitRow.onClick = { [weak self] in self?.onOpenMatch?(item, hit) }
            hitRow.menuProvider = { [weak self] in self?.menuProvider?(item.id) }
            return hitRow
        case let .lockedNotice(item):
            let row = LockedBookRowView(item: item)
            row.onIndex = { [weak self] in self?.onIndexLockedBook?(item) }
            row.menuProvider = { [weak self] in self?.menuProvider?(item.id) }
            return row
        case let .unsearchableNotice(item, message):
            let notice = UnsearchableRowView(message: message)
            notice.menuProvider = { [weak self] in self?.menuProvider?(item.id) }
            return notice
        }
    }

    private static func estimatedTextUnits(_ text: String) -> CGFloat {
        var units: CGFloat = 0
        for scalar in text.unicodeScalars {
            units += scalar.isASCII ? 7.2 : 13.0
        }
        return units
    }

    private static func estimatedHitHeight(snippet: String, forWidth width: CGFloat) -> CGFloat {
        let textWidth = max(80, width - 96 - 26)
        let lines = max(1, Int(ceil(estimatedTextUnits(snippet) / textWidth)))
        return max(34, min(110, CGFloat(lines) * 18 + 16))
    }

    private static func estimatedNoticeHeight(message: String, forWidth width: CGFloat) -> CGFloat {
        let textWidth = max(60, width - 20)
        let lines = min(3, max(1, Int(ceil(estimatedTextUnits(message) / textWidth))))
        return max(28, CGFloat(lines) * 16 + 14)
    }

    // MARK: - Row Views

    private final class SectionHeaderView: NSView {
        private let label: NSTextField

        init(title: String) {
            label = NSTextField(labelWithString: title)
            super.init(frame: .zero)
            label.font = .systemFont(ofSize: 13.5, weight: .semibold)
            label.textColor = .labelColor
            label.lineBreakMode = .byTruncatingTail
            addSubview(label)
            setAccessibilityElement(true)
            setAccessibilityRole(.staticText)
            setAccessibilityLabel(title)
        }

        required init?(coder: NSCoder) { fatalError("Programmatic view") }
        override var isFlipped: Bool { true }

        override func layout() {
            super.layout()
            label.frame = CGRect(x: 0, y: 2, width: bounds.width, height: 20)
        }
    }

    private final class BookHeaderView: NSView {
        private let group: BookSearchGroup
        private var showAllButton: PillButton?
        var onShowAll: (() -> Void)?
        var menuProvider: (() -> NSMenu?)?

        init(group: BookSearchGroup) {
            self.group = group
            super.init(frame: .zero)
            if group.isTruncated {
                let button = PillButton(title: tr("显示全部"), target: self, action: #selector(showAllClicked))
                button.controlSize = .small
                button.restyle()
                addSubview(button)
                showAllButton = button
            } else {
                setAccessibilityElement(true)
                setAccessibilityRole(.staticText)
                setAccessibilityLabel("\(group.item.shownTitle), \(tr("正文中找到 \(group.hits.count) 处"))")
            }
        }

        required init?(coder: NSCoder) { fatalError("Programmatic view") }
        override var isFlipped: Bool { true }

        override func layout() {
            super.layout()
            if let button = showAllButton {
                let size = button.intrinsicContentSize
                let btnWidth = min(bounds.width * 0.35, ceil(size.width))
                let btnHeight = min(bounds.height - 4, ceil(size.height))
                button.frame = CGRect(
                    x: max(24, bounds.width - btnWidth),
                    y: max(1, (bounds.height - btnHeight) / 2),
                    width: btnWidth,
                    height: btnHeight
                )
                needsDisplay = true
            }
        }

        override func draw(_ dirtyRect: NSRect) {
            let item = group.item
            if let icon = LibraryDrawing.symbol(item.shownKind.symbol, 13.5, Theme.textSecondary) {
                icon.draw(in: CGRect(x: 2, y: bounds.midY - icon.size.height / 2, width: icon.size.width, height: icon.size.height),
                          from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
            let rightEdge = showAllButton.map { $0.frame.minX - 8 } ?? bounds.width
            let badgeText = tr("正文中找到 \(group.hits.count) 处")
            let badge = LibraryDrawing.text(badgeText, .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium), Theme.textSecondary)
            let badgeWidth = ceil(badge.size().width) + 2
            let badgeX = max(24, rightEdge - badgeWidth)
            LibraryDrawing.draw(badge, in: CGRect(x: badgeX, y: 7, width: badgeWidth, height: 16))

            let titleWidth = max(40, badgeX - 32)
            let meta = [item.authorLine, item.shownYear.map(String.init) ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
            let titleLine = meta.isEmpty ? item.shownTitle : "\(item.shownTitle)  ·  \(meta)"
            LibraryDrawing.draw(LibraryDrawing.text(titleLine, .systemFont(ofSize: 13, weight: .semibold), .labelColor),
                                in: CGRect(x: 24, y: 6, width: titleWidth, height: 18))

            Theme.divider.setFill()
            CGRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 0.5).fill()
        }

        @objc private func showAllClicked() { onShowAll?() }
        override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }
    }

    private final class HitRowView: NSView {
        private let item: LibraryItem
        private let hit: PageSearchHit
        private let striped: Bool
        private var hovering = false
        private let pageBadgeText: String
        private let attributedSnippet: NSAttributedString
        var onClick: (() -> Void)?
        var menuProvider: (() -> NSMenu?)?

        init(item: LibraryItem, hit: PageSearchHit, striped: Bool) {
            self.item = item
            self.hit = hit
            self.striped = striped
            let basePage = tr("第 \(hit.pageIndex + 1) 页")
            if let printed = hit.printedLabel?.trimmingCharacters(in: .whitespacesAndNewlines),
               !printed.isEmpty, printed != "\(hit.pageIndex + 1)" {
                self.pageBadgeText = "\(basePage) (\(printed))"
            } else {
                self.pageBadgeText = basePage
            }
            self.attributedSnippet = Self.makeSnippet(hit.snippet, highlights: hit.highlightRanges)
            super.init(frame: .zero)
            wantsLayer = true
            layerContentsRedrawPolicy = .onSetNeedsDisplay
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
            setAccessibilityLabel("\(item.shownTitle), \(basePage), \(hit.snippet)")
            toolTip = "\(item.shownTitle) · \(basePage)"
        }

        required init?(coder: NSCoder) { fatalError("Programmatic view") }
        override var isFlipped: Bool { true }

        private static func makeSnippet(_ text: String, highlights: [NSRange]) -> NSAttributedString {
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byWordWrapping
            style.lineSpacing = 2
            let regular = NSFont.systemFont(ofSize: 12.5)
            let semibold = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
            let attr = NSMutableAttributedString(string: text, attributes: [
                .font: regular,
                .foregroundColor: NSColor.labelColor,
                .paragraphStyle: style
            ])
            let nsLength = (text as NSString).length
            for range in highlights where range.location >= 0 && range.length > 0 && NSMaxRange(range) <= nsLength {
                attr.addAttributes([.backgroundColor: LibraryDrawing.mark, .font: semibold], range: range)
            }
            return attr
        }

        func preferredHeight(forWidth width: CGFloat) -> CGFloat {
            let badgeWidth: CGFloat = 96
            let textWidth = max(80, width - badgeWidth - 26)
            let rect = attributedSnippet.boundingRect(
                with: NSSize(width: textWidth, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading]
            )
            return max(34, min(110, ceil(rect.height) + 14))
        }

        override func draw(_ dirtyRect: NSRect) {
            let bg = hovering ? Theme.hoverSurface : striped ? Theme.insetSurface : Theme.cardSurface
            bg.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()

            let badgeRect = CGRect(x: 10, y: 8, width: 88, height: 18)
            let badgeAttr = LibraryDrawing.text(
                pageBadgeText,
                .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium),
                Theme.statusBlue
            )
            LibraryDrawing.draw(badgeAttr, in: badgeRect)

            let textX: CGFloat = 104
            let textRect = CGRect(x: textX, y: 7, width: max(40, bounds.width - textX - 12), height: max(18, bounds.height - 14))
            attributedSnippet.draw(with: textRect, options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine])
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        }

        override func mouseEntered(with event: NSEvent) {
            hovering = true
            needsDisplay = true
        }

        override func mouseExited(with event: NSEvent) {
            hovering = false
            needsDisplay = true
        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {}
        override func mouseUp(with event: NSEvent) {
            let pt = convert(event.locationInWindow, from: nil)
            if bounds.contains(pt) {
                onClick?()
            }
        }

        override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }

        override func accessibilityPerformPress() -> Bool {
            onClick?()
            return true
        }
    }

    private final class LockedBookRowView: NSView {
        private let item: LibraryItem
        private let label = NSTextField(wrappingLabelWithString: "")
        private let button = PillButton(title: "", target: nil, action: nil)
        var onIndex: (() -> Void)?
        var menuProvider: (() -> NSMenu?)?

        init(item: LibraryItem) {
            self.item = item
            super.init(frame: .zero)
            wantsLayer = true
            layerContentsRedrawPolicy = .onSetNeedsDisplay

            label.stringValue = "《\(item.shownTitle)》"
            label.font = .systemFont(ofSize: 12)
            label.textColor = Theme.textSecondary
            label.lineBreakMode = .byTruncatingMiddle

            button.controlSize = .small
            button.title = tr("为加密 PDF 建立索引…")
            button.target = self
            button.action = #selector(clicked)
            button.restyle()

            addSubview(label)
            addSubview(button)
        }

        required init?(coder: NSCoder) { fatalError("Programmatic view") }
        override var isFlipped: Bool { true }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            needsDisplay = true
        }

        override func draw(_ dirtyRect: NSRect) {
            Theme.statusOrange.withAlphaComponent(0.08).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
        }

        func preferredHeight(forWidth width: CGFloat) -> CGFloat { 32 }

        override func layout() {
            super.layout()
            let btnSize = button.intrinsicContentSize
            let btnWidth = min(bounds.width * 0.5, ceil(btnSize.width))
            button.frame = CGRect(x: max(8, bounds.width - btnWidth - 8), y: (bounds.height - btnSize.height) / 2,
                                  width: btnWidth, height: btnSize.height)
            label.frame = CGRect(x: 10, y: 7, width: max(40, button.frame.minX - 18), height: 18)
        }

        @objc private func clicked() { onIndex?() }
        override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }
    }

    private final class UnsearchableRowView: NSView {
        private let label = NSTextField(wrappingLabelWithString: "")
        var menuProvider: (() -> NSMenu?)?

        init(message: String) {
            super.init(frame: .zero)
            wantsLayer = true
            layerContentsRedrawPolicy = .onSetNeedsDisplay

            label.stringValue = message
            label.font = .systemFont(ofSize: 11.5)
            label.textColor = Theme.textSecondary
            label.maximumNumberOfLines = 3
            addSubview(label)
        }

        required init?(coder: NSCoder) { fatalError("Programmatic view") }
        override var isFlipped: Bool { true }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            needsDisplay = true
        }

        override func draw(_ dirtyRect: NSRect) {
            Theme.insetSurface.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
        }

        func preferredHeight(forWidth width: CGFloat) -> CGFloat {
            let textHeight = ceil(label.sizeThatFits(NSSize(width: max(60, width - 20), height: 80)).height)
            return max(28, textHeight + 12)
        }

        override func layout() {
            super.layout()
            let textHeight = ceil(label.sizeThatFits(NSSize(width: max(60, bounds.width - 20), height: 80)).height)
            label.frame = CGRect(x: 10, y: 6, width: max(40, bounds.width - 20), height: textHeight)
        }

        override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }
    }
}
