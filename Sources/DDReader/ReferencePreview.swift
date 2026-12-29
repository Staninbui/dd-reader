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
    private var reader: Reader { workspace.reader }
    let finder: ReferenceFinder
    var choice = ReferenceHoverChoice.shared

    private(set) var current: ReferenceCard?
    private(set) var pinned: [ReferenceCard] = []
    /// Opened with the keyboard: it does not depend on where the pointer is.
    private var byKeyboard = false
    private var outline: ReferenceOutline?
    /// The reference the keyboard was on last.
    private var stepped: ReferenceSpot?
    /// The reference the pointer rests on, whether or not its preview is open yet.
    private var resting: ReferenceSpot?
    /// The source spot associated with `current` (keeps hover cluster stable during in-card `<` / `>` stepping).
    private var currentSourceSpot: ReferenceSpot?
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

    init(workspace: ReadingWorkspace) {
        self.workspace = workspace
        finder = ReferenceFinder(workspace.reader)
        super.init()
        finder.onIndexUpdated = { [weak self] in
            guard let self, self.opening == nil, self.current == nil else { return }
            self.resting = nil
        }
        NotificationCenter.default.addObserver(self, selector: #selector(documentChanged),
                                               name: .PDFViewDocumentChanged, object: workspace.reader.view)
    }

    func scheduleIndexingIfNeeded() {
        finder.scheduleIndexingIfNeeded()
    }

    // MARK: Pointer

    /// `location` is in the window; `hit` is the view there.
    func pointerMoved(to location: CGPoint, over hit: NSView?, flags: NSEvent.ModifierFlags) {
        let view = reader.view
        // With a key held, resting looks up words.
        guard choice.isOn, flags.intersection([.command, .option, .control, .shift]).isEmpty,
              NSEvent.pressedMouseButtons == 0, hit?.isDescendant(of: view) == true, !(hit is NSScroller) else {
            rest(on: nil, link: nil, mention: nil)
            return
        }
        let viewPoint = view.convert(location, from: nil)
        if let link = finder.link(at: viewPoint) {
            rest(on: .link(WeakAnnotation(link)), link: link, mention: nil)
            return
        }
        if let mention = finder.linklessMention(at: viewPoint) {
            let spot = ReferenceSpot.number(
                pageIndex: mention.pageIndex,
                bounds: mention.bounds,
                kind: mention.kind,
                number: mention.clusterKey,
                subIndex: 0
            )
            rest(on: spot, link: nil, mention: mention)
            return
        }
        rest(on: nil, link: nil, mention: nil)
    }

    private func rest(on spot: ReferenceSpot?, link: PDFAnnotation?, mention: ReferenceMention?) {
        guard spot != resting else { return }
        resting = spot
        waiting?.cancel()
        waiting = nil
        guard let spot else { return }
        if let currentSourceSpot, spot == currentSourceSpot, current != nil { return }
        if let link, finder.target(of: link) == nil { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.resting == spot else { return }
                if let link {
                    self.open(link, byKeyboard: false)
                } else if let mention {
                    self.open(mention: mention, byKeyboard: false, sourceSpot: spot)
                }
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
        guard let current, let frame = frame(of: current.reading.target) else { return }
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

    private func chooseStepIndex(in entries: [ReferenceSteppedEntry], by: Int, selectionCenter: CGPoint?) -> Int {
        if let stepped, let at = entries.firstIndex(where: { $0.target.spot == stepped }) {
            return (at + by + entries.count) % entries.count
        }
        if let selectionCenter {
            // The reader is at the selection: begin with the link closest to it.
            return entries.indices.min {
                hypot(entries[$0].frame.midX - selectionCenter.x, entries[$0].frame.midY - selectionCenter.y)
                    < hypot(entries[$1].frame.midX - selectionCenter.x, entries[$1].frame.midY - selectionCenter.y)
            } ?? 0
        }
        return by > 0 ? 0 : entries.count - 1
    }

    /// The next or previous reference on screen that has something to show.
    func step(_ by: Int) {
        guard reader.view.document != nil else { return }
        opening?.cancel()
        let area = reader.view.bounds.insetBy(dx: 4, dy: 4)
        let clipped = CGRect(x: area.minX, y: area.minY, width: area.width,
                             height: area.height - workspace.referenceInset)
        let selectionCenter = selected()

        if finder.isIndexReady {
            let entries = finder.visibleSteppedTargets(in: clipped)
            guard !entries.isEmpty else {
                reader.view.showNotice(tr("这一屏没有可以预览的引用"))
                return
            }
            let index = chooseStepIndex(in: entries, by: by, selectionCenter: selectionCenter)
            let entry = entries[index]
            stepped = entry.target.spot
            open(entry.cluster, byKeyboard: true, initialIndex: entry.clusterIndex, sourceSpot: entry.target.spot)
            return
        }

        // Synchronous empty check before async indexing so pages with no candidates show notice immediately.
        let hasLinked = !finder.visibleLinkedTargets(in: clipped).isEmpty
        let hasMentions = !finder.visibleMentions(in: clipped).isEmpty
        guard hasLinked || hasMentions else {
            reader.view.showNotice(tr("这一屏没有可以预览的引用"))
            return
        }

        opening = Task { [weak self] in
            guard let self else { return }
            await self.finder.ensureIndexed()
            guard !Task.isCancelled, self.reader.view.document != nil else { return }
            let entries = self.finder.visibleSteppedTargets(in: clipped)
            guard !entries.isEmpty else {
                self.reader.view.showNotice(tr("这一屏没有可以预览的引用"))
                return
            }
            let index = self.chooseStepIndex(in: entries, by: by, selectionCenter: selectionCenter)
            let entry = entries[index]
            self.stepped = entry.target.spot
            let shown = await self.show(entry.cluster, byKeyboard: true, initialIndex: entry.clusterIndex, sourceSpot: entry.target.spot)
            if !shown, !Task.isCancelled {
                self.closeCurrent()
                self.reader.view.showNotice(tr("没认出这处引用指的内容，可以点它翻过去看"))
            }
        }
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

    /// The reference's place in the workspace.
    private func frame(of target: ReferenceTarget) -> CGRect? {
        guard target.sourcePage.document === reader.view.document else { return nil }
        return workspace.convert(reader.view.convert(target.sourceBounds, from: target.sourcePage), from: reader.view)
    }

    /// Compatibility wrapper retaining the 1.8.0 `PDFAnnotation` entry point.
    func open(_ link: PDFAnnotation, byKeyboard: Bool) {
        let targets = finder.target(of: link).map { [$0] } ?? []
        open(targets, byKeyboard: byKeyboard)
    }

    func open(_ targets: [ReferenceTarget], byKeyboard: Bool, initialIndex: Int = 0, sourceSpot: ReferenceSpot? = nil) {
        opening?.cancel()
        waiting?.cancel()
        guard targets.indices.contains(initialIndex) else { return }
        let target = targets[initialIndex]
        // It is on screen already.
        if !byKeyboard, pinned.contains(where: { $0.reading.target.leadsWhere(target) }) { return }
        opening = Task { [weak self] in
            guard let self else { return }
            let shown = await self.show(targets, byKeyboard: byKeyboard, initialIndex: initialIndex, sourceSpot: sourceSpot)
            if !shown, byKeyboard, !Task.isCancelled {
                self.closeCurrent()
                self.reader.view.showNotice(tr("没认出这处引用指的内容，可以点它翻过去看"))
            }
        }
    }

    private func open(mention: ReferenceMention, byKeyboard: Bool, sourceSpot: ReferenceSpot) {
        opening?.cancel()
        waiting?.cancel()
        opening = Task { [weak self] in
            guard let self else { return }
            await self.finder.ensureIndexed()
            guard !Task.isCancelled, self.byKeyboard || self.resting == sourceSpot else { return }
            let targets = self.finder.resolveTargets(for: mention)
            guard !targets.isEmpty else {
                if self.resting == sourceSpot { self.resting = nil }
                return
            }
            if !byKeyboard, self.pinned.contains(where: { $0.reading.target.leadsWhere(targets[0]) }) { return }
            _ = await self.show(targets, byKeyboard: byKeyboard, initialIndex: 0, sourceSpot: sourceSpot)
        }
    }

    private func show(_ targets: [ReferenceTarget], byKeyboard: Bool, initialIndex: Int = 0,
                      sourceSpot: ReferenceSpot? = nil) async -> Bool {
        guard targets.indices.contains(initialIndex) else { return false }
        let target = targets[initialIndex]
        let expectedSpot = sourceSpot ?? target.spot
        guard let reading = await finder.reading(of: target), !Task.isCancelled,
              let link = frame(of: target), let window = workspace.window else { return false }
        let own = current?.frame
        let canvas = reader.view.frame
        let area = CGRect(x: canvas.minX, y: canvas.minY, width: canvas.width, height: canvas.height - workspace.referenceInset)
        let taken = workspace.floating.map { workspace.convert($0, from: nil) }.filter { $0 != own }
            + (workspace.obstacles?() ?? []).map { workspace.convert($0, from: reader.view) }
        let header = reading.isByNumber ? ReferenceCard.byNumberHeader : ReferencePlacement.header
        let choice = ReferencePlacement.place(content: reading.size, pageScale: reader.view.scaleFactor, shrinks: reading.shrinks,
                                              link: link, line: link.height, in: area, avoiding: taken, header: header)
        let pictures = await finder.pictures(of: reading, scale: choice.scale * window.backingScaleFactor)
        guard let pictures, !pictures.isEmpty, !Task.isCancelled,
              byKeyboard || resting == expectedSpot, let now = frame(of: target),
              abs(now.minX - link.minX) < 1, abs(now.minY - link.minY) < 1 else { return false }

        closeCurrent(quietly: true)
        let card = ReferenceCard(reading: reading, pictures: pictures, scale: choice.scale, link: link,
                                 dimmed: reader.view.isDimmed, alternatives: targets, currentIndex: initialIndex)
        card.frame = choice.frame
        card.onPin = { [weak self] in self?.pin($0) }
        card.onClose = { [weak self] in self?.remove($0) }
        card.onVisit = { [weak self] in self?.visit($0) }
        card.onStep = { [weak self] card, newIndex in self?.stepAlternative(on: card, to: newIndex) }
        card.onMove = { [weak self] card, origin in self?.move(card, to: origin) }
        card.onRaise = { [weak self] in self?.raise($0) }
        workspace.addReference(card)
        card.needsLayout = true
        card.fadeIn(duration: 0.12)
        current = card
        currentSourceSpot = expectedSpot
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

    private func stepAlternative(on card: ReferenceCard, to newIndex: Int) {
        guard card.alternatives.indices.contains(newIndex) else { return }
        let newTarget = card.alternatives[newIndex]
        opening?.cancel()
        opening = Task { [weak self, weak card] in
            guard let self, let card, card.superview != nil, let window = self.workspace.window else { return }
            guard let reading = await self.finder.reading(of: newTarget), !Task.isCancelled,
                  card.superview != nil else { return }

            let canvas = self.reader.view.frame
            let area = CGRect(x: canvas.minX, y: canvas.minY, width: canvas.width, height: canvas.height - self.workspace.referenceInset)
            let safe = area.insetBy(dx: 8, dy: 8)
            let header = card.headerHeight
            let oldFrame = card.frame

            let newFrame: CGRect?
            let newScale: CGFloat
            if !card.isPinned {
                // Resize in place anchored at current top-right so right-aligned header/stepper buttons stay under the pointer.
                let content = CGSize(width: max(1, reading.size.width), height: max(1, reading.size.height))
                let room = max(1, min(safe.width, ReferencePlacement.widest) - 2 * ReferencePlacement.inset)
                var scale = min(min(max(self.reader.view.scaleFactor, 1), 2), room / content.width)
                let maxSpace = max(min(safe.height, 120), min(safe.height, oldFrame.maxY - safe.minY))
                let full = content.height * scale + header + ReferencePlacement.inset
                if reading.shrinks, full > maxSpace {
                    scale = max(min(scale, 0.6), (maxSpace - header - ReferencePlacement.inset) / content.height)
                }
                let wanted = content.height * scale + header + ReferencePlacement.inset
                let height = min(wanted, maxSpace).rounded(.down)
                let scrolls = wanted > maxSpace + 1
                let width = min(safe.width, max(ReferencePlacement.narrowest,
                                                content.width * scale + 2 * ReferencePlacement.inset + (scrolls ? ReferencePlacement.scroller : 0))).rounded(.up)
                let candidate = CGRect(x: oldFrame.maxX - width, y: oldFrame.maxY - height, width: width, height: height)
                newFrame = ReferencePlacement.kept(candidate, in: area)
                newScale = scale
            } else {
                let innerWidth = max(1, oldFrame.width - 2 * ReferencePlacement.inset - ReferencePlacement.scroller)
                newScale = min(min(max(self.reader.view.scaleFactor, 1), 2), innerWidth / max(1, reading.size.width))
                newFrame = ReferencePlacement.kept(oldFrame, in: area)
            }

            guard let pictures = await self.finder.pictures(of: reading, scale: newScale * window.backingScaleFactor),
                  !pictures.isEmpty, !Task.isCancelled, card.superview != nil else { return }

            card.update(reading: reading, pictures: pictures, scale: newScale, frame: newFrame, index: newIndex)
            if card === self.current && self.byKeyboard {
                self.stepped = newTarget.spot
                self.currentSourceSpot = newTarget.spot
                NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [
                    .announcement: "\(reading.title). \(reading.text)", .priority: NSAccessibilityPriorityLevel.high.rawValue
                ])
            }
            self.workspace.onFloating?()
        }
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
        currentSourceSpot = nil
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
        currentSourceSpot = nil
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

    /// Turns to what the card shows. ⌘[ leads back, as after a click on the link.
    private func visit(_ card: ReferenceCard) {
        let target = card.reading.target
        if card === current { closeCurrent() }
        guard target.page.document === reader.view.document else { return }
        if card.reading.isTurned {
            if let link = target.link {
                reader.navigation.visit(link.destination ?? (link.action as? PDFActionGoTo)?.destination)
            } else {
                let fallback = card.reading.pieces.first?.rect
                let dest = PDFDestination(page: target.page, at: CGPoint(
                    x: target.x ?? fallback?.minX ?? 0,
                    y: target.y ?? fallback?.maxY ?? 0
                ))
                reader.navigation.visit(dest)
            }
        } else if let piece = card.reading.pieces.first, let page = reader.view.document?.page(at: piece.pageIndex) {
            reader.navigation.visitRegion(page: page, rect: piece.rect, emphasisRegions: [])
        }
        workspace.window?.makeFirstResponder(reader.view)
    }

    /// The window or a side panel changed the room for the page.
    func arrange() {
        let places = ReferencePlacement.arranged(
            pinned.map(\.home),
            headers: pinned.map(\.headerHeight),
            in: reader.view.frame
        )
        for (card, place) in zip(pinned, places) {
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
        currentSourceSpot = nil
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
