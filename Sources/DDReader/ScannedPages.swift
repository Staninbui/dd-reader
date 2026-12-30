import AppKit
import PDFKit

/// Tells a page that is a picture of text from one without any.
enum PagePicture {
    /// About 550 × 550 dots: a scanned page has more, a logo or a small figure less.
    static let scanSize = 300_000

    /// Dots of all pictures on the page. A scan is one large picture, or many strips of one.
    static func dots(on page: CGPDFPage) -> Int {
        var node = page.dictionary
        // Resources can be written on the page or on one of the nodes above it.
        for _ in 0..<8 {
            guard let current = node else { return 0 }
            var resources: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(current, "Resources", &resources), let resources {
                return dots(in: resources, depth: 3)
            }
            var parent: CGPDFDictionaryRef?
            node = CGPDFDictionaryGetDictionary(current, "Parent", &parent) ? parent : nil
        }
        return 0
    }

    /// Forms can hold pictures too; `depth` keeps one that holds itself from going on forever.
    private static func dots(in resources: CGPDFDictionaryRef, depth: Int) -> Int {
        var objects: CGPDFDictionaryRef?
        guard depth > 0, CGPDFDictionaryGetDictionary(resources, "XObject", &objects), let objects else { return 0 }
        var total = 0
        CGPDFDictionaryApplyBlock(objects, { _, object, _ in
            var stream: CGPDFStreamRef?
            guard CGPDFObjectGetValue(object, .stream, &stream), let stream,
                  let facts = CGPDFStreamGetDictionary(stream) else { return true }
            var kind: UnsafePointer<CChar>?
            guard CGPDFDictionaryGetName(facts, "Subtype", &kind), let kind else { return true }
            switch String(cString: kind) {
            case "Image":
                var width: CGPDFInteger = 0, height: CGPDFInteger = 0
                if CGPDFDictionaryGetInteger(facts, "Width", &width), CGPDFDictionaryGetInteger(facts, "Height", &height),
                   (1...100_000).contains(width), (1...100_000).contains(height) {
                    total += Int(width) * Int(height)
                }
            case "Form":
                var inner: CGPDFDictionaryRef?
                if CGPDFDictionaryGetDictionary(facts, "Resources", &inner), let inner {
                    total += dots(in: inner, depth: depth - 1)
                }
            default: break
            }
            return true
        }, nil)
        return total
    }
}

/// Pages that are only a picture of text. PDFKit recognizes their text by itself since macOS 13:
/// on this Mac, one page at a time, on the page as it is shown, without changing the file (Apple's
/// "What's new in PDFKit", WWDC22). There is no call that starts it and none that says it is done,
/// so the pages on screen are looked at now and then until their text is there.
///
/// Recognized text can be wrong, so everything that passes it on asks `isRecognized` and says so.
@MainActor
final class ScannedPages: NSObject {
    enum Status: Equatable {
        /// The file has text here.
        case ownText
        /// A picture whose text is not there yet.
        case waiting
        case recognized
        /// Recognized, but its lines run down the page, and PDFKit gives their characters in the wrong order.
        case upright
        /// Waited long enough: a photo, handwriting or a blank sheet.
        case nothingFound
        /// The file does not let its text be taken, and recognizing it would get around that.
        case notAllowed
        /// Neither text nor a picture that could hold some.
        case empty
    }

    /// The pages have to stay put this long first, so leafing through costs nothing.
    static let settle: TimeInterval = 0.35
    static let pause: TimeInterval = 0.5
    static let patience: TimeInterval = 20
    /// The very first time macOS prepares for about half a minute, and longer on a slower Mac.
    static let firstPatience: TimeInterval = 90
    /// A page that was given up is still looked at now and then: its text may only be late.
    static let latePause: TimeInterval = 3
    static let lateFor: TimeInterval = 300

    private weak var reader: Reader?
    /// The same file opened once more and never drawn, so it only has the text that is in the file.
    private var source: PDFDocument?
    private var ownCounts: [Int: Int] = [:]
    private var pictures: [Int: Bool] = [:]
    private var recognized: Set<Int> = []
    /// Zero-based indices of pages that have already received live OCR text in this session.
    var recognizedPageIndices: Set<Int> { recognized }
    private var upright: Set<Int> = []
    private var toldUpright = false
    private var missed: Set<Int> = []
    /// When a page on screen was given up.
    private var late: [Int: Date] = [:]
    /// Pages whose text was held against the picture, and those where that is being done.
    private var checked: Set<Int> = []
    private var comparing: Set<Int> = []
    /// Pages where lines of print have no recognized text.
    private var partial: Set<Int> = []
    private var drawing: ReferenceDrawing?
    /// Since when a page on screen has been waited for.
    private var since: [Int: Date] = [:]
    /// The place the reader last pressed on a page whose text was not there yet.
    private var asked: (page: Int, point: CGPoint)?
    private var told = false
    private var work: DispatchWorkItem?
    private weak var pill: ScanPill?
    /// Goes up when a page gets its text, for whoever keeps the text of the book.
    private(set) var revision = 0

    /// Tests stand in for PDFKit, the clock and the main queue.
    var textCount: @MainActor (PDFPage) -> Int = { $0.numberOfCharacters }
    var clock: @MainActor () -> Date = { Date() }
    var schedule: @MainActor (TimeInterval, DispatchWorkItem) -> Void = { delay, work in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
    var isUprightText: @MainActor (PDFPage) -> Bool = { PageReading.isUpright($0) }
    var readiness = ScanReadiness()
    /// Calls back with whether lines are missing on a page that was just recognized, or nil when that cannot be told.
    lazy var compare: @MainActor (PDFPage, Int, @escaping @MainActor (Bool?) -> Void) -> Void = { [weak self] page, index, done in
        self?.compareWithPicture(page, index, done)
    }

    /// What the notice at the top of the page says now.
    var notice: String? { pill?.superview == nil ? nil : pill?.text }

    init(_ reader: Reader) {
        self.reader = reader
        super.init()
        for name in [Notification.Name.PDFViewVisiblePagesChanged, .PDFViewPageChanged] {
            NotificationCenter.default.addObserver(self, selector: #selector(pagesChanged), name: name, object: reader.view)
        }
    }

    /// Another file is about to be shown.
    func reset(to source: PDFDocument?) {
        self.source = source
        ownCounts.removeAll()
        pictures.removeAll()
        recognized.removeAll()
        upright.removeAll()
        toldUpright = false
        missed.removeAll()
        late.removeAll()
        checked.removeAll()
        comparing.removeAll()
        partial.removeAll()
        drawing = nil
        since.removeAll()
        asked = nil
        told = false
        work?.cancel()
        work = nil
        pill?.removeFromSuperview()
        revision += 1
    }

    // MARK: What is on a page

    private struct Place {
        let index: Int
        let original: PDFPage
    }

    private func locate(_ page: PDFPage) -> Place? {
        guard let source, let document = reader?.view.document else { return nil }
        let index = document.index(for: page)
        guard index != NSNotFound, let original = source.page(at: index) else { return nil }
        return Place(index: index, original: original)
    }

    /// Never displayed, so PDFKit cannot add recognized lines to the file's text.
    func originalPage(for page: PDFPage) -> PDFPage? { locate(page)?.original }

    /// Characters the file itself has on the page.
    private func ownCount(_ place: Place) -> Int {
        if let known = ownCounts[place.index] { return known }
        let count = place.original.numberOfCharacters
        ownCounts[place.index] = count
        return count
    }

    private func isPicture(_ place: Place) -> Bool {
        if let known = pictures[place.index] { return known }
        let dots = place.original.pageRef.map(PagePicture.dots(on:)) ?? 0
        pictures[place.index] = dots >= PagePicture.scanSize
        return dots >= PagePicture.scanSize
    }

    private var mayRecognize: Bool { reader?.view.document?.allowsCopying == true }

    /// PDFKit's text on a page the file has none for.
    private func hasRecognizedText(_ page: PDFPage, _ place: Place) -> Bool {
        guard mayRecognize, textCount(page) > 0 else { return false }
        if recognized.insert(place.index).inserted {
            missed.remove(place.index)
            if isUprightText(page) { upright.insert(place.index) }
            readiness.markReady()
            revision += 1
            reader?.textArrived(on: page, at: place.index)
        }
        return true
    }

    /// Text can be picked on the page: the file's own, or recognized on a scan.
    func hasText(_ page: PDFPage) -> Bool {
        guard source != nil else { return page.numberOfCharacters > 0 }
        guard let place = locate(page) else { return false }
        return ownCount(place) > 0 || hasRecognizedText(page, place) && !upright.contains(place.index)
    }

    /// The page's text is known to be there. Unlike `hasText` this never asks PDFKit about a scan: who only
    /// goes by, like the marks under the words, waits for `Reader.textArrived` instead.
    func hasKnownText(_ page: PDFPage) -> Bool {
        guard source != nil else { return page.numberOfCharacters > 0 }
        guard let place = locate(page) else { return false }
        return ownCount(place) > 0 || recognized.contains(place.index) && !upright.contains(place.index)
    }

    /// The page's text was recognized, all of it or nearly: some scans have a stamp or a page number in type.
    func isRecognized(_ page: PDFPage) -> Bool {
        guard let place = locate(page) else { return false }
        let own = ownCount(place)
        if own == 0 { return hasRecognizedText(page, place) }
        return own < 200 && mayRecognize && isPicture(place) && textCount(page) > own + 80
    }

    func status(of page: PDFPage) -> Status {
        guard let place = locate(page) else { return page.numberOfCharacters > 0 && source == nil ? .ownText : .empty }
        if ownCount(place) > 0 { return .ownText }
        if hasRecognizedText(page, place) { return upright.contains(place.index) ? .upright : .recognized }
        guard isPicture(place) else { return .empty }
        guard mayRecognize else { return .notAllowed }
        return missed.contains(place.index) ? .nothingFound : .waiting
    }

    /// A scan whose text is not there or no use, so a search passes over it.
    func isUnread(_ page: PDFPage) -> Bool { [.waiting, .nothingFound, .upright].contains(status(of: page)) }

    /// Why no word can be picked on the page.
    func message(for page: PDFPage) -> String {
        switch status(of: page) {
        case .waiting: waitingText
        case .nothingFound: tr("这页没认出文字")
        case .upright: tr("竖排的扫描页，系统认不准字的顺序，还不能查词")
        case .notAllowed: tr("这个文件不允许复制文字，所以扫描页不识别")
        default: tr("本页无文字层，无法取词")
        }
    }

    private var waitingText: String {
        readiness.isReady ? tr("正在识别这页的文字…") : tr("第一次识别要准备一会儿，通常不到一分钟…")
    }

    /// Why a press on a page with text found no word.
    func messageWithoutWord(on page: PDFPage) -> String {
        isRecognized(page) ? tr("这里没有认出文字") : tr("此处没有可提取的词")
    }

    /// The page was recognized only in part.
    func isPartial(_ page: PDFPage) -> Bool {
        guard let index = reader?.view.document?.index(for: page) else { return false }
        return partial.contains(index)
    }

    // MARK: Is it all there

    private func check(_ page: PDFPage, _ index: Int, then: @escaping @MainActor () -> Void) {
        guard !checked.contains(index) else { return then() }
        guard comparing.insert(index).inserted else { return }
        let document = reader?.view.document, count = textCount(page)
        compare(page, index) { [weak self, weak document] isPartial in
            guard let self, let document, self.reader?.view.document === document else { return }
            self.comparing.remove(index)
            guard self.textCount(page) == count else {
                // More text came meanwhile: that is what has to be held against the picture.
                self.look(in: Self.settle)
                return
            }
            self.checked.insert(index)
            if isPartial == true { self.partial.insert(index) }
            then()
        }
    }

    private func compareWithPicture(_ page: PDFPage, _ index: Int, _ done: @escaping @MainActor (Bool?) -> Void) {
        if drawing == nil, let url = reader?.currentURL {
            let copy = PDFProtection.document(at: url, reader?.protection)
            drawing = copy?.documentRef.flatMap { $0.isUnlocked ? ReferenceDrawing($0) : nil }
        }
        guard let drawing, let all = page.selection(for: NSRange(location: 0, length: page.numberOfCharacters)) else { return done(nil) }
        let lines = all.selectionsByLine().map { $0.bounds(for: page) }
        Task { @MainActor in
            let missing = await drawing.unreadLines(ofPage: index, read: lines)
            done(missing.map { ScanCoverage.isPartial(missed: $0, read: lines.count) })
        }
    }

    // MARK: Waiting for it

    /// The reader pressed on `point` of a page without text. If the text is still to come, the word
    /// there is looked up once it is. Returns what to tell them now.
    func ask(for point: CGPoint, on page: PDFPage) -> String {
        guard let place = locate(page), [.waiting, .nothingFound].contains(status(of: page)) else { return message(for: page) }
        missed.remove(place.index)
        late[place.index] = nil
        since[place.index] = clock()
        asked = (place.index, point)
        look(in: Self.settle)
        return tr("正在识别这页的文字，好了就查你点的这个词")
    }

    /// A word on this page is looked up as soon as the page has its text.
    func owesWord(on page: PDFPage) -> Bool { asked != nil && asked?.page == reader?.view.document?.index(for: page) }

    /// The reader went on to something else.
    func forgetAsked() { asked = nil }

    @objc private func pagesChanged() {
        guard source != nil else { return }
        look(in: Self.settle)
    }

    private func look(in delay: TimeInterval) {
        work?.cancel()
        let next = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.look() }
        }
        work = next
        schedule(delay, next)
    }

    /// Looks at the pages on screen, and again a little later while one of them is waited for.
    func look() {
        work?.cancel()
        work = nil
        guard source != nil, let view = reader?.view, let document = view.document else { return }
        let current = view.currentPage
        var pages = view.visiblePages
        if let current, !pages.contains(current) { pages.append(current) }
        var here: Set<Int> = []
        var arrived: [(page: PDFPage, index: Int)] = []
        var gaveUp: [(page: PDFPage, index: Int)] = []
        var turned: [(page: PDFPage, index: Int)] = []
        var goesOn = false, goesOnSlowly = false
        let patience = readiness.isReady ? Self.patience : Self.firstPatience
        for page in pages {
            // Asked first, because it is quick: reading a page's text on every stop would not be.
            guard let place = locate(page), isPicture(place) else { continue }
            here.insert(place.index)
            switch status(of: page) {
            case .waiting:
                let start = since[place.index] ?? clock()
                since[place.index] = start
                if clock().timeIntervalSince(start) < patience {
                    goesOn = true
                } else {
                    since[place.index] = nil
                    missed.insert(place.index)
                    late[place.index] = clock()
                    goesOnSlowly = true
                    gaveUp.append((page, place.index))
                }
            case .nothingFound:
                since[place.index] = nil
                if let start = late[place.index], clock().timeIntervalSince(start) < Self.lateFor { goesOnSlowly = true }
            case .recognized:
                let wasLate = late.removeValue(forKey: place.index) != nil
                if since.removeValue(forKey: place.index) != nil || wasLate || !told || !checked.contains(place.index) {
                    arrived.append((page, place.index))
                    // It was said that nothing was found, so it is also said that something was.
                    if wasLate { told = false }
                }
            case .upright:
                since[place.index] = nil
                late[place.index] = nil
                turned.append((page, place.index))
            default:
                since[place.index] = nil
            }
        }
        // Off screen nobody waits, and PDFKit may not be at it either.
        since = since.filter { here.contains($0.key) }
        if let asked, !here.contains(asked.page) { self.asked = nil }
        if goesOn { look(in: Self.pause) } else if goesOnSlowly { look(in: Self.latePause) }

        let shown = current.map { document.index(for: $0) }
        if let shown, since[shown] != nil {
            if pill?.busy != true { show(waitingText, busy: true, in: view) }
        } else if pill?.busy == true {
            pill?.removeFromSuperview()
        }
        for (page, index) in gaveUp {
            if index == shown { show(tr("这页没认出文字"), busy: false, in: view) }
            if asked?.page == index {
                asked = nil
                reader?.onPreview?(nil, message(for: page))
            }
        }
        for (page, index) in turned {
            if index == shown, !toldUpright {
                toldUpright = true
                show(message(for: page), busy: false, for: 6, in: view)
            }
            if asked?.page == index {
                asked = nil
                reader?.onPreview?(nil, message(for: page))
            }
        }
        for (page, index) in arrived { finish(page, index, in: view) }
    }

    private func finish(_ page: PDFPage, _ index: Int, in view: ReadingView) {
        guard let reader else { return }
        check(page, index) { [weak self, weak view] in
            guard let self, let view, let shown = view.currentPage, view.document?.index(for: shown) == index else { return }
            if self.partial.contains(index) {
                self.told = true
                let again = self.readiness.askForRepair()
                self.show(again ? tr("这页有几行没认出来，下次打开 DD Reader 时会重新准备再认") : tr("这页有几行没认出来"),
                          busy: false, for: 6, in: view)
            } else if !self.told {
                // Once a book: after that the reader knows, and the lookup card says it for every word.
                self.told = true
                self.show(tr("文字认出来了，可以查词，可能有错字"), busy: false, in: view)
            }
        }
        if let asked, asked.page == index {
            self.asked = nil
            let point = view.convert(asked.point, from: page)
            if reader.previewResult == nil, view.bounds.contains(point) { reader.preview(at: point) }
        }
        // A search that found nothing gets the new page too.
        let search = reader.search
        if search.isActive, search.matches.isEmpty, !search.query.isEmpty { search.search(search.query) }
    }

    private func show(_ text: String, busy: Bool, for seconds: TimeInterval = 2.6, in view: ReadingView) {
        pill?.removeFromSuperview()
        let next = ScanPill(text, busy: busy)
        next.place(in: view, below: reader?.search.safeTopInset ?? 0)
        view.addSubview(next)
        next.fadeIn()
        pill = next
        guard !busy else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak next] in next?.fadeOutAndRemove() }
    }
}

/// Says at the top of the page how far its text is. Clicks go through it.
private final class ScanPill: FloatingSurface {
    let text: String
    let busy: Bool
    private let row = NSStackView()

    init(_ text: String, busy: Bool) {
        self.text = text
        self.busy = busy
        super.init(material: .hudWindow, radius: 15)
        let mark: NSView
        if busy {
            let spinner = NSProgressIndicator()
            spinner.style = .spinning
            spinner.controlSize = .small
            spinner.startAnimation(nil)
            mark = spinner
        } else {
            let icon = NSImageView(image: Theme.symbol("text.viewfinder", text, size: 13, weight: .medium))
            icon.contentTintColor = Theme.textSecondary
            mark = icon
        }
        mark.setContentHuggingPriority(.required, for: .horizontal)
        mark.setContentCompressionResistancePriority(.required, for: .horizontal)
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        row.setViews([mark, label], in: .leading)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12)
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(text)
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func place(in view: NSView, below inset: CGFloat) {
        let width = min(ceil(row.fittingSize.width) + 24, max(80, view.bounds.width - 24))
        frame = CGRect(x: floor(view.bounds.midX - width / 2), y: view.bounds.maxY - inset - 12 - 30, width: width, height: 30)
        autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin]
    }
}
