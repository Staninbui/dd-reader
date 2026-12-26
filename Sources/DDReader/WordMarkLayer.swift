import PDFKit

/// Whether looked-up words are marked on the pages. On until the reader puts it away.
@MainActor
final class WordMarkChoice {
    static let shared = WordMarkChoice(defaults: .standard)
    private static let key = "DDReader.wordMarks.off"

    private let defaults: UserDefaults
    private var observers: [@MainActor () -> Void] = []

    init(defaults: UserDefaults) { self.defaults = defaults }

    var isOn: Bool { !defaults.bool(forKey: Self.key) }

    func setOn(_ on: Bool) {
        guard on != isOn else { return }
        defaults.set(!on, forKey: Self.key)
        observers.forEach { $0() }
    }

    func addObserver(_ observer: @escaping @MainActor () -> Void) { observers.append(observer) }
}

/// Dots under the words the reader looked up before, dashes under the terms of the book's glossary.
///
/// They are drawn on a view of their own above the pages and never become part of the document, so
/// no file that is saved, exported or printed can hold them. A page is read once, a moment after it
/// comes into view; from then on scrolling only moves what is drawn.
@MainActor
final class WordMarks: NSObject {
    /// Line boxes on one page, in the page's own space.
    struct Lines: Equatable {
        var seen: [CGRect] = []
        var terms: [CGRect] = []
        var isEmpty: Bool { seen.isEmpty && terms.isEmpty }
    }

    private struct Page {
        let version: Int
        let lines: Lines
    }

    /// What is drawn for one page.
    private struct Sheet {
        let base = CALayer()
        let dots = CAShapeLayer()
        let dashes = CAShapeLayer()
        var lines = Lines()
        var size = CGSize.zero
    }

    private weak var reader: Reader?
    private var view: ReadingView? { reader?.view }
    private weak var vocabulary: VocabularyStore?
    private var choice: WordMarkChoice?
    private var forms = WordForms(dictionary: nil)
    private var items: [WordMatcher.Item] = []
    private var matcher: WordMatcher?
    /// Goes up with every change of the words. A page read before that keeps its marks until it is read again.
    private var version = 0
    private var pages: [Int: Page] = [:]
    private var sheets: [Int: Sheet] = [:]
    private var building: Task<Void, Never>?
    private var reading: Task<Void, Never>?
    private var pending: DispatchWorkItem?
    private weak var clip: NSClipView?
    private weak var overlay: WordMarkOverlay?
    /// How long the page has to rest before it is read.
    var delay: TimeInterval = 0.12

    init(_ reader: Reader) {
        self.reader = reader
        super.init()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    /// Without this nothing is ever marked: tests and tools use readers that keep no words.
    func start(with vocabulary: VocabularyStore, dictionary: OfflineDictionary? = OfflineDictionary.shared,
               choice: WordMarkChoice = .shared) {
        guard self.vocabulary == nil, let view else { return }
        self.vocabulary = vocabulary
        self.choice = choice
        forms = WordForms(dictionary: dictionary)
        vocabulary.addObserver { [weak self] in self?.wordsChanged() }
        choice.addObserver { [weak self] in self?.wordsChanged() }
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(documentChanged), name: .PDFViewDocumentChanged, object: view)
        for name in [Notification.Name.PDFViewPageChanged, .PDFViewScaleChanged, .PDFViewVisiblePagesChanged] {
            center.addObserver(self, selector: #selector(pagesMoved), name: name, object: view)
        }
        observeScroll()
        wordsChanged()
    }

    private func observeScroll() {
        guard let current = view?.documentView?.enclosingScrollView?.contentView, current !== clip else { return }
        let center = NotificationCenter.default
        if let clip { center.removeObserver(self, name: NSView.boundsDidChangeNotification, object: clip) }
        clip = current
        current.postsBoundsChangedNotifications = true
        center.addObserver(self, selector: #selector(pagesMoved), name: NSView.boundsDidChangeNotification, object: current)
    }

    // MARK: What to look for

    /// A term of the book comes before the same word looked up: it is marked once, as a term.
    static func items(words: [VocabularyEntry], terms: [GlossaryTerm]) -> [WordMatcher.Item] {
        let fixed = Set(terms.map(\.key))
        return terms.map { WordMatcher.Item(words: $0.term, kind: .term) }
            + words.filter { !fixed.contains($0.key) }.map { WordMatcher.Item(words: $0.key, kind: .seen) }
    }

    /// The words, the glossary, the open book or the switch changed.
    func wordsChanged() {
        guard let vocabulary, let choice, let reader else { return }
        guard choice.isOn, reader.view.document != nil else {
            building?.cancel()
            items = []
            matcher = nil
            forgetPages()
            return
        }
        let wanted = Self.items(words: vocabulary.entries, terms: vocabulary.terms(in: reader.glossaryBooks))
        // Looking up a word again changes its entry, but not what is marked.
        guard wanted != items || matcher == nil else { return }
        items = wanted
        building?.cancel()
        let forms = self.forms
        building = Task { [weak self] in
            let made = await Task.detached(priority: .userInitiated) { () -> (matcher: WordMatcher, forms: WordForms) in
                var forms = forms
                let matcher = WordMatcher(items: wanted, forms: &forms)
                return (matcher, forms)
            }.value
            guard !Task.isCancelled, let self else { return }
            self.forms = made.forms
            self.matcher = made.matcher
            self.version += 1
            self.readPages()
        }
    }

    /// Another file was opened. Its fingerprint, and with it its glossary, is known by now.
    func reset() {
        forgetPages()
        wordsChanged()
        readSoon()
    }

    /// A page that had no text when it was read has some now.
    func textArrived(onPage index: Int) {
        pages[index] = nil
        readSoon()
    }

    func pageLightChanged() {
        for sheet in sheets.values { tint(sheet) }
    }

    @objc private func documentChanged() {
        forgetPages()
        observeScroll()
        readSoon()
    }

    private func forgetPages() {
        pending?.cancel()
        reading?.cancel()
        pages.removeAll()
        place()
    }

    // MARK: Reading the pages

    @objc private func pagesMoved() {
        observeScroll()
        guard matcher != nil else { return }
        place()
        if visiblePages().contains(where: { pages[$0]?.version != version }) { readSoon() }
    }

    private func visiblePages() -> [Int] {
        guard let view, let document = view.document else { return [] }
        let shown = view.visiblePages.isEmpty ? [view.currentPage].compactMap { $0 } : view.visiblePages
        return shown.map { document.index(for: $0) }.filter { $0 != NSNotFound }.sorted()
    }

    private func readSoon() {
        guard matcher != nil else { return }
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.readPages() }
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Reads the pages in view and then the ones beside them, so that turning a page finds them ready.
    private func readPages() {
        pending?.cancel()
        reading?.cancel()
        guard let matcher, let document = view?.document else { return }
        let version = self.version
        let visible = visiblePages()
        let beside = [visible.last.map { $0 + 1 }, visible.first.map { $0 - 1 }].compactMap { $0 }
        let wanted = (visible + beside).filter { (0..<document.pageCount).contains($0) && pages[$0]?.version != version }
        guard !wanted.isEmpty else {
            place()
            return
        }
        reading = Task { [weak self] in
            for index in wanted {
                guard let page = document.page(at: index) else { continue }
                // Marked only where words can be looked up. A scan comes again once its text is there.
                let isKnown = self?.reader?.scans.hasKnownText(page) == true
                let recognized = isKnown ? PageReading.of(page) : nil
                let text = isKnown ? recognized?.text ?? page.string ?? "" : ""
                let matches = await Task.detached(priority: .userInitiated) { matcher.matches(in: text) }.value
                var lines = Lines()
                for (count, match) in matches.enumerated() {
                    // Where the words stand is asked of PDFKit, on the main thread, a few at a time.
                    if count % 24 == 23 { await Task.yield() }
                    guard !Task.isCancelled else { return }
                    let boxes = Self.boxes(of: match, on: page, recognized)
                    if matcher.items[match.item].kind == .term { lines.terms += boxes } else { lines.seen += boxes }
                }
                guard !Task.isCancelled, let self, self.version == version, self.view?.document === document else { return }
                self.pages[index] = Page(version: version, lines: lines)
                self.place()
            }
        }
    }

    private static func boxes(of match: WordMatcher.Match, on page: PDFPage, _ recognized: PageReading?) -> [CGRect] {
        if let recognized {
            return (recognized.selection(match.range, on: page)?.selectionsByLine() ?? []).map { $0.bounds(for: page) }
                .filter { !$0.isNull && !$0.isInfinite && !$0.isEmpty }
        }
        guard let selection = page.selection(for: match.range) else { return [] }
        let boxes = match.isBroken ? selection.selectionsByLine().map { $0.bounds(for: page) }
            : [WordPreview.bounds(of: match.range, on: page, selection: selection)]
        return boxes.filter { !$0.isNull && !$0.isInfinite && !$0.isEmpty }
    }

    /// The marks of a page once it was read. For tests.
    func lines(onPage index: Int) -> Lines? {
        guard let page = pages[index], page.version == version else { return nil }
        return page.lines
    }

    // MARK: Drawing

    /// Puts the marks where their pages are now. Runs with every step of a scroll, so lines are only
    /// made again when the page has another size.
    private func place() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        var shown: [Int] = []
        if let view, let document = view.document {
            for index in visiblePages() {
                guard let lines = pages[index]?.lines, !lines.isEmpty, let page = document.page(at: index) else { continue }
                shown.append(index)
                let layer = self.layer(on: view)
                var sheet = sheets[index] ?? newSheet(in: layer)
                let box = view.convert(page.bounds(for: view.displayBox), from: page)
                if sheet.lines != lines || abs(sheet.size.width - box.width) > 0.25 || abs(sheet.size.height - box.height) > 0.25 {
                    func path(_ rects: [CGRect]) -> CGPath {
                        Self.path(under: rects.map { view.convert($0, from: page).offsetBy(dx: -box.minX, dy: -box.minY) })
                    }
                    sheet.dots.path = path(lines.seen)
                    sheet.dashes.path = path(lines.terms)
                    sheet.lines = lines
                    sheet.size = box.size
                }
                sheet.base.position = box.origin
                sheets[index] = sheet
            }
        }
        for index in Array(sheets.keys) where !shown.contains(index) {
            sheets[index]?.base.removeFromSuperlayer()
            sheets[index] = nil
        }
        overlay?.isHidden = shown.isEmpty
    }

    /// A line at the foot of every box.
    static func path(under rects: [CGRect]) -> CGPath {
        let path = CGMutablePath()
        for rect in rects where rect.width > 2 {
            path.move(to: CGPoint(x: rect.minX + 0.7, y: rect.minY + 0.3))
            path.addLine(to: CGPoint(x: rect.maxX - 0.7, y: rect.minY + 0.3))
        }
        return path
    }

    private func newSheet(in layer: CALayer?) -> Sheet {
        let sheet = Sheet()
        let scale = view?.window?.backingScaleFactor ?? 2
        for line in [sheet.dots, sheet.dashes] {
            line.fillColor = nil
            line.contentsScale = scale
            sheet.base.addSublayer(line)
        }
        // No line of the markers is dotted or gray: those are whole lines in five colors.
        sheet.dots.lineWidth = 1.5
        sheet.dots.lineCap = .round
        sheet.dots.lineDashPattern = [0.01, 3.4]
        sheet.dashes.lineWidth = 1.2
        sheet.dashes.lineDashPattern = [5, 2.6]
        tint(sheet)
        layer?.addSublayer(sheet.base)
        return sheet
    }

    private func tint(_ sheet: Sheet) {
        let isDimmed = view?.isDimmed == true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        sheet.dots.strokeColor = Self.color(.seen, dimmed: isDimmed).cgColor
        sheet.dashes.strokeColor = Self.color(.term, dimmed: isDimmed).cgColor
        CATransaction.commit()
    }

    /// A page is white in the light and in the dark look, unless it is dimmed. This view lies above
    /// the filter that dims it, so these are the colors as they are seen.
    static func color(_ kind: WordMatcher.Kind, dimmed: Bool) -> NSColor {
        switch kind {
        case .seen: Theme.hex(dimmed ? 0xB4BCC8 : 0x52606F, dimmed ? 0.45 : 0.62)
        case .term: Theme.hex(dimmed ? 0xB4BCC8 : 0x52606F, dimmed ? 0.62 : 0.80)
        }
    }

    private func layer(on view: ReadingView) -> CALayer? {
        let overlay = self.overlay ?? WordMarkOverlay(frame: view.bounds)
        let scroller = view.subviews.first { $0 is NSScrollView }
        // Right above the pages, below notices, the search marks and the box typed into on a form.
        // PDFKit can put its scroll view in anew.
        let at = view.subviews.firstIndex { $0 === overlay } ?? -1
        let page = view.subviews.firstIndex { $0 === scroller } ?? -1
        if at < 0 || at < page {
            overlay.frame = view.bounds
            overlay.autoresizingMask = [.width, .height]
            view.addSubview(overlay, positioned: .above, relativeTo: scroller)
            self.overlay = overlay
            overlay.onLayout = { [weak self] in self?.place() }
            overlay.onNewScreen = { [weak self] in self?.redraw() }
        }
        return overlay.layer
    }

    /// Moved to a screen with other pixels.
    private func redraw() {
        for sheet in sheets.values { sheet.base.removeFromSuperlayer() }
        sheets.removeAll()
        place()
    }
}

/// Holds the marks. Clicks go through it to the page, and VoiceOver passes it over.
final class WordMarkOverlay: NSView {
    var onLayout: (() -> Void)?
    var onNewScreen: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        clipsToBounds = true
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        onLayout?()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        onNewScreen?()
    }
}
