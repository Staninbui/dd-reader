import AppKit
import PDFKit

/// Whether resting the pointer on a link opens its preview. The keyboard does so either way.
@MainActor
final class ReferenceHoverChoice {
    static let shared = ReferenceHoverChoice(defaults: .standard)
    private static let key = "DDReader.referencePreviewOff"
    private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    var isOn: Bool {
        get { !defaults.bool(forKey: Self.key) }
        set { defaults.set(!newValue, forKey: Self.key) }
    }
}

/// Rest on “Fig. 4”, “[12]” or “(3)” and see it beside the text, without turning the page.
/// One preview comes and goes with the pointer or the keyboard; pinned ones stay.
@MainActor
final class ReferencePreview: NSObject {
    private unowned let workspace: ReadingWorkspace
    private weak var boundReader: Reader?
    private var reader: Reader { boundReader ?? workspace.reader }
    let finder: ReferenceFinder
    var choice = ReferenceHoverChoice.shared

    private(set) var current: ReferenceCard?
    private(set) var pinned: [ReferenceCard] = []
    /// Opened with the keyboard: it does not depend on where the pointer is.
    private var byKeyboard = false
    private var outline: ReferenceOutline?
    /// The link the keyboard was on last.
    private weak var stepped: PDFAnnotation?
    /// The link the pointer rests on, whether or not its preview is open yet.
    private weak var resting: PDFAnnotation?
    private var waiting: DispatchWorkItem?
    private(set) var opening: Task<Void, Never>?
    private var watch: Timer?
    private var strayed = 0

    /// Long enough to cross a paragraph full of links without anything opening.
    static let restMS = 300
    private static let watchMS = 100
    /// Looks at the pointer that found it elsewhere before the preview closes.
    private static let grace = 3
    var schedule: (Int, DispatchWorkItem) -> Void = { delay, work in
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delay), execute: work)
    }

    init(workspace: ReadingWorkspace, reader: Reader? = nil) {
        self.workspace = workspace
        let initialReader = reader ?? workspace.reader
        self.boundReader = initialReader
        finder = ReferenceFinder(initialReader)
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(documentChanged),
                                               name: .PDFViewDocumentChanged, object: initialReader.view)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    func contains(_ view: NSView?) -> Bool {
        guard let view else { return false }
        if let current, view.isDescendant(of: current) { return true }
        return pinned.contains { view.isDescendant(of: $0) }
    }

    func tearDown() {
        NotificationCenter.default.removeObserver(self)
        opening?.cancel()
        opening = nil
        waiting?.cancel()
        waiting = nil
        resting = nil
        stepped = nil
        closeCurrent(quietly: true)
        for card in pinned { card.removeFromSuperview() }
        pinned.removeAll()
        finder.reset()
        workspace.onFloating?()
    }

    // MARK: Pointer

    /// `location` is in the window; `hit` is the view there.
    func pointerMoved(to location: CGPoint, over hit: NSView?, flags: NSEvent.ModifierFlags) {
        let view = reader.view
        // With a key held, resting looks up words.
        guard choice.isOn, flags.intersection([.command, .option, .control, .shift]).isEmpty,
              NSEvent.pressedMouseButtons == 0, hit?.isDescendant(of: view) == true, !(hit is NSScroller) else {
            rest(on: nil)
            return
        }
        rest(on: finder.link(at: view.convert(location, from: nil)))
    }

    private func rest(on link: PDFAnnotation?) {
        guard link !== resting else { return }
        resting = link
        waiting?.cancel()
        waiting = nil
        guard let link, link !== current?.reading.target.link else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.resting === link else { return }
                self.open(link, byKeyboard: false)
            }
        }
        waiting = work
        schedule(Self.restMS, work)
    }

    /// Any press outside the preview puts it away; the press itself goes on to where it was meant.
    func pressed(at location: CGPoint) {
        waiting?.cancel()
        opening?.cancel()
        guard let current, !current.frame.contains(workspace.convert(location, from: nil)) else { return }
        closeCurrent()
    }

    /// True when a preview was closed: the one that is open, and only then with `last` the newest pinned one.
    @discardableResult
    func closeOne(pinnedToo last: Bool = false) -> Bool {
        opening?.cancel()
        if current != nil {
            closeCurrent()
            return true
        }
        guard last, let card = pinned.last else { return false }
        remove(card)
        return true
    }

    /// The page moved under the preview, so it no longer stands beside its link.
    func pageMoved() {
        guard let current, let frame = frame(of: current.reading.target.link) else { return }
        if abs(frame.minX - current.link.minX) > 1 || abs(frame.minY - current.link.minY) > 1 { closeCurrent() }
    }

    private func look() {
        guard let current else {
            stopWatching()
            return
        }
        guard let window = workspace.window, !workspace.isHiddenOrHasHiddenAncestor,
              (window as? ReadingWindow)?.showsLibrary != true else {
            closeCurrent()
            return
        }
        pageMoved()
        guard !byKeyboard, self.current === current else { return }
        look(from: workspace.convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    /// Where the pointer is now, in the workspace. Closes the preview once it has gone elsewhere.
    func look(from pointer: CGPoint) {
        guard let current, !byKeyboard else { return }
        if ReferencePlacement.holds(pointer, link: current.link, card: current.frame) {
            strayed = 0
        } else {
            strayed += 1
            if strayed >= Self.grace { closeCurrent() }
        }
    }

    private func startWatching() {
        strayed = 0
        guard watch == nil else { return }
        watch = .scheduledTimer(withTimeInterval: Double(Self.watchMS) / 1000, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.look() }
        }
    }

    private func stopWatching() {
        watch?.invalidate()
        watch = nil
    }

    // MARK: Keyboard

    /// The next or previous link on screen that has something to show.
    func step(_ by: Int) {
        guard reader.view.document != nil else { return }
        let area = reader.view.bounds.insetBy(dx: 4, dy: 4)
        let targets = finder.visibleTargets(in: CGRect(x: area.minX, y: area.minY, width: area.width,
                                                       height: area.height - workspace.referenceInset(for: reader)))
        guard !targets.isEmpty else {
            reader.view.showNotice(tr("这一屏没有可以预览的引用"))
            return
        }
        let index: Int
        if let stepped, let at = targets.firstIndex(where: { $0.target.link === stepped }) {
            index = (at + by + targets.count) % targets.count
        } else if let start = selected() {
            // The reader is at the selection: begin with the link closest to it.
            index = targets.indices.min {
                hypot(targets[$0].frame.midX - start.x, targets[$0].frame.midY - start.y)
                    < hypot(targets[$1].frame.midX - start.x, targets[$1].frame.midY - start.y)
            } ?? 0
        } else {
            index = by > 0 ? 0 : targets.count - 1
        }
        stepped = targets[index].target.link
        open(targets[index].target.link, byKeyboard: true)
    }

    private func selected() -> CGPoint? {
        let view = reader.view
        guard let selection = view.currentSelection, let page = selection.pages.first else { return nil }
        let box = view.convert(selection.bounds(for: page), from: page)
        return view.bounds.intersects(box) ? CGPoint(x: box.midX, y: box.midY) : nil
    }

    /// Pins the open preview; with none open, takes the newest pinned one down.
    func togglePin() {
        if let current { pin(current) } else if let card = pinned.last { remove(card) }
    }

    // MARK: Opening

    /// The link's place in the workspace.
    private func frame(of link: PDFAnnotation) -> CGRect? {
        guard let page = link.page, page.document === reader.view.document else { return nil }
        return workspace.convert(reader.view.convert(link.bounds, from: page), from: reader.view)
    }

    func open(_ link: PDFAnnotation, byKeyboard: Bool) {
        opening?.cancel()
        waiting?.cancel()
        guard let target = finder.target(of: link) else { return }
        // It is on screen already.
        if !byKeyboard, pinned.contains(where: { $0.reading.target.leadsWhere(target) }) { return }
        opening = Task { [weak self] in
            guard let self else { return }
            let shown = await self.show(target, byKeyboard: byKeyboard)
            if !shown, byKeyboard, !Task.isCancelled {
                self.closeCurrent()
                self.reader.view.showNotice(tr("没认出这处引用指的内容，可以点它翻过去看"))
            }
        }
    }

    private func show(_ target: ReferenceTarget, byKeyboard: Bool) async -> Bool {
        guard let reading = await finder.reading(of: target), !Task.isCancelled,
              let link = frame(of: target.link), let window = workspace.window else { return false }
        let own = current?.frame
        let canvas = reader.view.frame
        let area = CGRect(x: canvas.minX, y: canvas.minY, width: canvas.width, height: canvas.height - workspace.referenceInset(for: reader))
        let taken = workspace.floating(for: reader).map { workspace.convert($0, from: nil) }.filter { $0 != own }
            + (workspace.obstacles?() ?? []).map { workspace.convert($0, from: reader.view) }
        let choice = ReferencePlacement.place(content: reading.size, pageScale: reader.view.scaleFactor, shrinks: reading.shrinks,
                                              link: link, line: link.height, in: area, avoiding: taken)
        let pictures = await finder.pictures(of: reading, scale: choice.scale * window.backingScaleFactor)
        guard let pictures, !pictures.isEmpty, !Task.isCancelled,
              byKeyboard || resting === target.link, let now = frame(of: target.link),
              abs(now.minX - link.minX) < 1, abs(now.minY - link.minY) < 1 else { return false }

        closeCurrent(quietly: true)
        let card = ReferenceCard(reading: reading, pictures: pictures, scale: choice.scale, link: link, dimmed: reader.view.isDimmed)
        card.frame = choice.frame
        card.onPin = { [weak self] in self?.pin($0) }
        card.onClose = { [weak self] in self?.remove($0) }
        card.onVisit = { [weak self] in self?.visit($0) }
        card.onOpenInOtherPane = { [weak self] in self?.openInOtherPane($0) }
        card.onMove = { [weak self] card, origin in self?.move(card, to: origin) }
        card.onRaise = { [weak self] in self?.raise($0) }
        workspace.addReference(card)
        card.fadeIn(duration: 0.12)
        current = card
        self.byKeyboard = byKeyboard
        if byKeyboard {
            let outline = ReferenceOutline()
            outline.frame = link.insetBy(dx: -2, dy: -2)
            workspace.addReference(outline)
            self.outline = outline
            NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [
                .announcement: "\(reading.title). \(reading.text)", .priority: NSAccessibilityPriorityLevel.high.rawValue
            ])
        }
        startWatching()
        workspace.onFloating?()
        return true
    }

    // MARK: Cards

    /// What stands over the page, the one just opened first. In the workspace's coordinates.
    var frames: [CGRect] { (current.map { [$0] } ?? []).map(\.frame) + pinned.reversed().map(\.frame) }

    private func closeCurrent(quietly: Bool = false) {
        outline?.removeFromSuperview()
        outline = nil
        stopWatching()
        guard let card = current else { return }
        current = nil
        byKeyboard = false
        card.removeFromSuperview()
        if !quietly { workspace.onFloating?() }
    }

    private func pin(_ card: ReferenceCard) {
        guard card === current else { return }
        outline?.removeFromSuperview()
        outline = nil
        stopWatching()
        current = nil
        byKeyboard = false
        card.markPinned()
        pinned.append(card)
        workspace.onFloating?()
    }

    private func remove(_ card: ReferenceCard) {
        if card === current {
            closeCurrent()
            return
        }
        pinned.removeAll { $0 === card }
        card.removeFromSuperview()
        workspace.onFloating?()
    }

    /// The newest stands on top; one the reader turned to counts as that.
    func raise(_ card: ReferenceCard) {
        guard let index = pinned.firstIndex(where: { $0 === card }), index < pinned.count - 1 else { return }
        pinned.append(pinned.remove(at: index))
        workspace.addReference(card)
        workspace.onFloating?()
    }

    private func move(_ card: ReferenceCard, to origin: CGPoint) {
        guard pinned.contains(where: { $0 === card }) else { return }
        card.frame = ReferencePlacement.kept(CGRect(origin: origin, size: card.frame.size), in: reader.view.frame)
        card.settle()
        workspace.onFloating?()
    }

    private func openInOtherPane(_ card: ReferenceCard) {
        if card === current { closeCurrent() }
        workspace.openInOtherPane(from: card, from: reader)
    }

    /// Turns to what the card shows. ⌘[ leads back, as after a click on the link.
    private func visit(_ card: ReferenceCard) {
        let target = card.reading.target
        if card === current { closeCurrent() }
        guard target.page.document === reader.view.document else { return }
        if card.reading.isTurned {
            reader.navigation.visit(target.link.destination ?? (target.link.action as? PDFActionGoTo)?.destination)
        } else if let piece = card.reading.pieces.first, let page = reader.view.document?.page(at: piece.pageIndex) {
            reader.navigation.visitRegion(page: page, rect: piece.rect, emphasisRegions: [])
        }
        workspace.window?.makeFirstResponder(reader.view)
    }

    /// The window or a side panel changed the room for the page.
    func arrange() {
        for (card, place) in zip(pinned, ReferencePlacement.arranged(pinned.map(\.home), in: reader.view.frame)) {
            card.stand(at: place.frame, factor: place.scale)
        }
        pageMoved()
    }

    func pageLightChanged() {
        for card in pinned + (current.map { [$0] } ?? []) { card.dim(reader.view.isDimmed) }
    }

    @objc private func documentChanged() {
        opening?.cancel()
        waiting?.cancel()
        resting = nil
        stepped = nil
        closeCurrent()
        for card in pinned { card.removeFromSuperview() }
        pinned = []
        finder.reset()
    }
}

/// The 导航 menu items for previews.
@MainActor
final class ReferenceMenu: NSObject, NSMenuItemValidation {
    private let preview: @MainActor () -> ReferencePreview?
    private let isOnPage: @MainActor () -> Bool
    private let choice: ReferenceHoverChoice

    init(preview: @escaping @MainActor () -> ReferencePreview?, isOnPage: @escaping @MainActor () -> Bool,
         choice: ReferenceHoverChoice = .shared) {
        self.preview = preview
        self.isOnPage = isOnPage
        self.choice = choice
    }

    func install(in menu: NSMenu) {
        menu.addItem(.separator())
        let commands: [(String, Selector, NSEvent.ModifierFlags)] = [
            (tr("预览下一处引用"), #selector(next), .command),
            (tr("预览上一处引用"), #selector(previous), [.command, .shift]),
            (tr("钉住预览"), #selector(pin(_:)), [.command, .option])
        ]
        for (title, action, keys) in commands {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "r")
            item.keyEquivalentModifierMask = keys
            item.target = self
        }
        let hover = menu.addItem(withTitle: tr("停在引用上就预览"), action: #selector(toggleHover(_:)), keyEquivalent: "")
        hover.toolTip = tr("鼠标停在「图 4」「[12]」这样的链接上，旁边就显示那张图、那条文献")
        hover.target = self
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(toggleHover(_:)) {
            menuItem.state = choice.isOn ? .on : .off
            return true
        }
        guard isOnPage(), let preview = preview() else { return false }
        if menuItem.action == #selector(pin(_:)) {
            let takesDown = preview.current == nil && !preview.pinned.isEmpty
            menuItem.title = takesDown ? tr("取下预览") : tr("钉住预览")
            return takesDown || preview.current != nil
        }
        return true
    }

    @objc private func next() { preview()?.step(1) }
    @objc private func previous() { preview()?.step(-1) }
    @objc private func pin(_ sender: Any?) { preview()?.togglePin() }
    @objc private func toggleHover(_ sender: Any?) { choice.isOn.toggle() }
}
