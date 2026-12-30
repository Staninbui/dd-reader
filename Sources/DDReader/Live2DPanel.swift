import AppKit
import PDFKit
import WebKit

/// Serves the Live2D folder to the companion page under `ddlive2d://local/…`, so the
/// page, Cubism Core, shaders and models share one origin and never touch the network.
@MainActor
final class Live2DSchemeHandler: NSObject, WKURLSchemeHandler {
    let library: Live2DLibrary

    init(library: Live2DLibrary) {
        self.library = library
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url else {
            task.didFailWithError(URLError(.badURL))
            return
        }
        guard url.host() == Live2DLibrary.host,
              let file = library.file(forRequestPath: url.path(percentEncoded: true)),
              let data = try? Data(contentsOf: file) else {
            let missing = HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: [:])!
            task.didReceive(missing)
            task.didReceive(Data())
            task.didFinish()
            return
        }
        let headers = ["Content-Type": Live2DLibrary.mimeType(for: file),
                       "Content-Length": String(data.count),
                       "Cache-Control": "no-store"]
        task.didReceive(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!)
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}

/// Holds the panel weakly: WKUserContentController keeps its handlers alive.
@MainActor
private final class Live2DMessageProxy: NSObject, WKScriptMessageHandler {
    weak var target: Live2DPanelController?

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.handle(message.body)
    }
}

/// Borderless, so it needs to say it can take typing when its controls are showing.
final class CompanionPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// A box over the lower part of the character. It reaches both sides of the panel only
/// while it shows: a hidden view's constraints still count, and the controls' would keep
/// the panel wider than a small character asks for.
final class CompanionBox: NSVisualEffectView {
    /// Ties the box to the panel's left side.
    var side: NSLayoutConstraint? {
        didSet { side?.isActive = !isHidden }
    }

    override var isHidden: Bool {
        didSet { side?.isActive = !isHidden }
    }
}

/// Covers the character. Dragging moves the whole window, a click opens the chat box,
/// pressing and holding talks to her by voice, a double-click plays a motion, the scroll
/// wheel resizes and a right-click opens the companion menu.
@MainActor
final class CompanionDragSurface: NSView {
    var onClick: (() -> Void)?
    var onDoubleClick: (() -> Void)?
    var onHoldBegan: (() -> Void)?
    var onHoldEnded: (() -> Void)?
    var onScroll: ((CGFloat) -> Void)?
    /// The reader carries her to this origin, on the screen.
    var onCarry: ((CGPoint) -> Void)?
    var onSetDown: (() -> Void)?
    var makeMenu: (() -> NSMenu?)?
    private var downAt: CGPoint?
    private var origin = CGPoint.zero
    private(set) var dragging = false
    /// The mouse button is down on her.
    var pressed: Bool { downAt != nil }
    private var pendingClick: DispatchWorkItem?
    private var pendingHold: DispatchWorkItem?
    private var holding = false
    static let holdDelay: TimeInterval = 0.45

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount >= 2 {
            pendingClick?.cancel()
            pendingClick = nil
            pendingHold?.cancel()
            pendingHold = nil
            downAt = nil
            onDoubleClick?()
            return
        }
        downAt = NSEvent.mouseLocation
        origin = window?.frame.origin ?? .zero
        dragging = false
        holding = false
        let hold = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.downAt != nil, !self.dragging else { return }
                self.pendingHold = nil
                self.holding = true
                self.onHoldBegan?()
            }
        }
        pendingHold = hold
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.holdDelay, execute: hold)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let downAt, !holding else { return }
        let now = NSEvent.mouseLocation
        let dx = now.x - downAt.x
        let dy = now.y - downAt.y
        if !dragging, hypot(dx, dy) < 3 { return }
        pendingHold?.cancel()
        pendingHold = nil
        dragging = true
        NSCursor.closedHand.set()
        onCarry?(CGPoint(x: origin.x + dx, y: origin.y + dy))
    }

    override func mouseUp(with event: NSEvent) {
        pendingHold?.cancel()
        pendingHold = nil
        let carried = dragging
        defer {
            downAt = nil
            dragging = false
            holding = false
            if carried { onSetDown?() }
        }
        if holding {
            onHoldEnded?()
            return
        }
        guard downAt != nil, !dragging, event.clickCount == 1 else { return }
        // Wait out a possible second click, so a double-click does not also open the chat box.
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.pendingClick = nil
                self?.onClick?()
            }
        }
        pendingClick = work
        DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval, execute: work)
    }

    override func scrollWheel(with event: NSEvent) {
        let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 8
        if delta != 0 { onScroll?(delta) }
    }

    override func menu(for event: NSEvent) -> NSMenu? { makeMenu?() }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }
}

/// Prototype only: one Live2D character standing on the reading window. It is a
/// child window of the reader, so it moves, hides and stacks with it, and keeps its
/// place from the reader's lower-right corner when the reader is resized. It looks
/// at the mouse, glances at a page when it turns and at text when it is selected.
@MainActor
final class Live2DPanelController: NSWindowController, NSWindowDelegate {
    private let library: Live2DLibrary
    private let pixels: PixelLibrary
    private var pixelCharacters: [PixelCharacter] = []
    /// The Live2D setup steps, opened from the menu while pixel characters stand in.
    private var showingSetup = false
    private weak var host: NSWindow?
    private weak var pdfView: PDFView?
    private let defaults: UserDefaults
    private let speaker = CompanionSpeaker()
    private var webView: WKWebView?
    private var models: [Live2DLibrary.Model] = []
    private var motionGroups: [String: Int] = [:]
    private var ready = false
    private var followTimer: Timer?
    private var statsTimer: Timer?
    private var lastLook = CGPoint(x: 2, y: 2)
    private var attention: (point: CGPoint, until: Date)?
    private var lastReaction = Date.distantPast
    private var placing = false
    private var fps = 0
    private var loadMs = 0
    private var textures = 0
    private var lastError: String?
    let bubble = CompanionBubble()
    private let chat = CompanionChatClient()
    private let aiSettings: AISettingsStore
    private let keys: any AIKeyStore
    private let online: OnlineAccess
    private var history: [ChatTurn] = []
    private var pending: Task<Void, Never>?
    /// The reader pressed stop: keep what she has said so far.
    private var stopRequested = false
    /// What she said last, kept so it can be copied or saved as a note.
    private var lastExchange: CompanionExchange?
    /// Takes the reader's question and her answer to DD助手. Set by the app.
    var onAskAssistant: ((CompanionExchange) -> Void)?
    /// Asks the reader to allow a cloud service. True when it is allowed now. Set by the app.
    var onAskConsent: (() -> Bool)?
    /// The book and its notes, for saving what she said. Set by the app.
    weak var reader: Reader? {
        didSet {
            reader?.noteSaved = { [weak self] in self?.noteSaved() }
            reader?.onDocumentOpened = { [weak self] in
                self?.observeScroll()
                self?.seedLaterReminder()
            }
            observeScroll()
            seedLaterReminder()
        }
    }
    /// Recent books and how far the reader is in them. Set by the app.
    var progressLines: () -> [String] = { [] }
    /// Where the reader was in the open book before this time. Set by the app.
    var earlierVisit: () -> EarlierVisit? = { nil }
    /// Opens 关于你的记忆. Set by the app.
    var onOpenMemory: (() -> Void)?
    private let memory: UserMemoryStore
    /// Written down since her last line, to be shown under the next one.
    private var noted: [UserMemoryStore.Learned] = []
    /// What the row under the line on screen can take back.
    private var shownNotes: [UserMemoryStore.Learned] = []
    private var extras = CompanionBubble.Extras.none
    /// What 懂了 and 没懂 under her answer are about, and whether she has explained it again.
    private var topic: String?
    private var explainedAgain = false
    private var initiative = CompanionInitiative()
    private var initiativeTimer: Timer?
    private let voice = CompanionVoice()
    private let listener = CompanionListener()
    private var voiceTask: Task<Void, Never>?
    /// What she says now answers the reader, and waits for them to put it away.
    private var answering = false
    private var listenTask: Task<Void, Never>?
    private var wantsListening = false
    private var listeningByKey = false
    private var keyMonitor: Any?
    private var mood = PetMood()
    private var quietCheckedAt = Date.distantPast
    /// Where the panel was, to tell which way a pet is being carried.
    private var lastX: CGFloat?
    /// When a pet next does something of its own while it stands by.
    private var nextFlourish = Date.distantFuture
    private var openedAt = Date()
    /// The last page was reached and cheered for, in this book.
    private var cheered = false
    /// Chapter-end reminder state for "稍后弄懂" items.
    private var laterReminder = LaterChapterReminder()
    private weak var scrollClip: NSClipView?
    /// Languages she has already said she has no system voice for, this run.
    private var missingVoiceNoted: Set<String> = []

    let modelPopup = NSPopUpButton()
    let expressionPopup = NSPopUpButton()
    let motionPopup = NSPopUpButton()
    let lineField = NSTextField()
    let speakButton = NSButton(title: tr("说一句"), target: nil, action: nil)
    let followBox = NSButton(checkboxWithTitle: tr("视线跟随鼠标"), target: nil, action: nil)
    let readingBox = NSButton(checkboxWithTitle: tr("跟着阅读反应"), target: nil, action: nil)
    let statsLabel = NSTextField(wrappingLabelWithString: "")
    let notice = NSTextField(wrappingLabelWithString: "")
    let dragSurface = CompanionDragSurface()
    let pixelStage = PixelStageView()
    private let stage = NSView()
    private let setupBox = CompanionBox()
    private let controls = CompanionBox()
    /// The pixel character stands on the bottom of the panel, or on top of the controls.
    private lazy var standsOnPanel = pixelStage.bottomAnchor.constraint(equalTo: stage.bottomAnchor)
    private lazy var standsOnControls = pixelStage.bottomAnchor.constraint(equalTo: controls.topAnchor)

    static let defaultSize = NSSize(width: 300, height: 450)
    /// A pet is a small companion: at this height it stands at twice its drawn size.
    static let petHeight: CGFloat = 312
    nonisolated static let heightRange: ClosedRange<CGFloat> = 240...900
    /// The least height with the controls open.
    static let controlsHeight: CGFloat = 460
    private static let dockKey = "live2d.dock"
    private static let heightKey = "live2d.height"
    private static let petHeightKey = "live2d.petHeight"
    private static let modelKey = "live2d.model"
    private static let frequencyKey = "live2d.initiative"
    private static let voiceKey = "live2d.voice"
    static let languageKey = "live2d.language"
    static let hearingKey = "live2d.hearing"

    init(library: Live2DLibrary = Live2DLibrary(), pixels: PixelLibrary = PixelLibrary(), host: NSWindow? = nil, pdfView: PDFView? = nil,
         defaults: UserDefaults = .standard, aiSettings: AISettingsStore = .shared,
         keys: any AIKeyStore = KeychainAIKeyStore(), online: OnlineAccess = .shared, memory: UserMemoryStore = .shared) {
        self.memory = memory
        self.library = library
        self.pixels = pixels
        self.host = host
        self.pdfView = pdfView
        self.defaults = defaults
        self.aiSettings = aiSettings
        self.keys = keys
        self.online = online
        let panel = CompanionPanel(contentRect: NSRect(origin: .zero, size: Self.defaultSize),
                                   styleMask: [.borderless, .nonactivatingPanel],
                                   backing: .buffered, defer: false)
        panel.title = tr("读书精灵")
        panel.isFloatingPanel = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = false
        super.init(window: panel)
        panel.delegate = self
        buildUI()
        readingBox.state = .on
        speaker.onLevel = { [weak self] level in
            self?.mouth(level)
        }
        initiative.frequency = CompanionInitiative.Frequency(rawValue: defaults.string(forKey: Self.frequencyKey) ?? "") ?? .sometimes
        bubble.anchor = { [weak self] in self?.headTip() }
        bubble.avoiding = { [weak self] in self?.balloonStaysOff ?? [] }
        bubble.onPlaced = { [weak self] in self?.clearSoon() }
        bubble.onSubmit = { [weak self] text in self?.send(text) }
        bubble.onStop = { [weak self] in self?.stopReply() }
        bubble.onUndoNote = { [weak self] row in self?.undoNote(row) }
        bubble.onVerdict = { [weak self] understood in self?.verdict(understood) }
        bubble.contextMenu = { [weak self] in self?.lineMenu() }
        bubble.onDismiss = { [weak self] in
            if NSApp.keyWindow is CompanionPanel { self?.host?.makeKey() }
        }
        bubble.onRead = { [weak self] in self?.answerPutAway() }
        bubble.onMouth = { [weak self] level in
            // With a voice, the sound moves her mouth; the typing only does when she is silent.
            guard let self, self.voiceMode == .off else { return }
            self.mouth(level)
        }
        listener.onPartial = { [weak self] text in
            guard let self, let panel = self.window else { return }
            self.bubble.heard(text, parent: panel)
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            let consumed = MainActor.assumeIsolated { self?.handleTalkKey(event) ?? false }
            return consumed ? nil : event
        }
        if let pdfView {
            NotificationCenter.default.addObserver(self, selector: #selector(documentChanged),
                                                   name: .PDFViewDocumentChanged, object: pdfView)
            NotificationCenter.default.addObserver(self, selector: #selector(pageTurned),
                                                   name: .PDFViewPageChanged, object: pdfView)
            NotificationCenter.default.addObserver(self, selector: #selector(selectionChanged),
                                                   name: .PDFViewSelectionChanged, object: pdfView)
            observeScroll()
        }
        if let host {
            NotificationCenter.default.addObserver(self, selector: #selector(hostResized),
                                                   name: NSWindow.didResizeNotification, object: host)
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    required init?(coder: NSCoder) { fatalError("Programmatic window controller") }

    var isShown: Bool { window?.isVisible == true }

    /// The screen the character and her balloon take, for the lookup card to keep out of.
    var occupied: [CGRect] {
        guard isShown, let window else { return [] }
        return [window.frame] + (bubble.shownFrame.map { [$0] } ?? [])
    }

    /// Shows the character on the reading window without taking focus from the page.
    override func showWindow(_ sender: Any?) {
        guard let panel = window else { return }
        if let host, panel.parent == nil {
            host.addChildWindow(panel, ordered: .above)
        }
        place()
        panel.orderFront(nil)
        if initiative.pageSince == .distantPast { initiative.pageSince = Date() }
        refresh()
        if laterReminder.currentChapter == nil { seedLaterReminder() }
        startTimers()
    }

    func hide() {
        pending?.cancel()
        pending = nil
        voiceTask?.cancel()
        voiceTask = nil
        stopListening()
        bubble.hide()
        comingBack?.cancel()
        comingBack = nil
        glideTarget = nil
        aside = .zero
        asideFor = 0
        balloonAfresh = false
        initiativeTimer?.invalidate()
        initiativeTimer = nil
        speaker.stop()
        followTimer?.invalidate()
        followTimer = nil
        statsTimer?.invalidate()
        statsTimer = nil
        pixelStage.stop()
        guard let panel = window else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    func windowWillClose(_ notification: Notification) { hide() }

    // MARK: Placement

    /// Distance of the panel's lower-right corner from the reader's lower-right corner.
    private var dock: CGPoint {
        get {
            guard let values = defaults.array(forKey: Self.dockKey) as? [Double], values.count == 2 else { return CGPoint(x: 24, y: 24) }
            return CGPoint(x: values[0], y: values[1])
        }
        set { defaults.set([Double(newValue.x), Double(newValue.y)], forKey: Self.dockKey) }
    }

    private var savedHeight: CGFloat {
        let value = defaults.double(forKey: heightDefault)
        guard value > 0 else { return petActive ? Self.petHeight : Self.defaultSize.height }
        return min(Self.heightRange.upperBound, max(Self.heightRange.lowerBound, value))
    }

    private var petActive: Bool { pixelActive && pixelStage.isPet }

    /// Pets are small, so their size is remembered apart from the other characters'.
    private var heightDefault: String { petActive ? Self.petHeightKey : Self.heightKey }

    /// The panel's frame for a reader at `host`, given where it is docked.
    nonisolated static func frame(host: CGRect, dock: CGPoint, height: CGFloat) -> CGRect {
        let size = CGSize(width: (height * 2 / 3).rounded(), height: height.rounded())
        return CGRect(x: host.maxX - dock.x - size.width, y: host.minY + dock.y, width: size.width, height: size.height)
    }

    nonisolated static func dock(host: CGRect, panel: CGRect) -> CGPoint {
        CGPoint(x: host.maxX - panel.maxX, y: panel.minY - host.minY)
    }

    /// Width DD助手 takes on the right. The character stands beside it, not on its input box.
    var hostInset: CGFloat = 0 { didSet { if hostInset != oldValue, isShown { place() } } }

    private func standing(in host: CGRect) -> CGRect {
        CGRect(x: host.minX, y: host.minY, width: max(200, host.width - hostInset), height: host.height)
    }

    private func place() {
        guard let panel = window else { return }
        placing = true
        defer { placing = false }
        arrangeStage()
        let height = max(savedHeight, controls.isHidden ? 0 : Self.controlsHeight)
        if let host {
            glideTarget = nil
            let own = Self.frame(host: standing(in: host.frame), dock: dock, height: height)
            fit(panel, to: own.offsetBy(dx: aside.dx, dy: aside.dy))
            clearSoon(settling: true)
        } else {
            panel.setContentSize(NSSize(width: (height * 2 / 3).rounded(), height: height))
            panel.center()
        }
        bubbleFollows()
    }

    /// Gives the panel `frame`. When its contents need more width, it keeps its right side
    /// where it was asked to be and grows to the left, so it never walks out of the reader.
    private func fit(_ panel: NSWindow, to frame: CGRect) {
        panel.setFrame(frame, display: true)
        panel.layoutIfNeeded()
        let origin = Self.origin(for: panel.frame.size, asked: frame)
        if panel.frame.origin != origin { panel.setFrameOrigin(origin) }
    }

    nonisolated static func origin(for size: CGSize, asked frame: CGRect) -> CGPoint {
        CGPoint(x: frame.maxX - size.width, y: frame.minY)
    }

    /// A pet is too short to look over the controls, so it stands on them while they are open.
    private func arrangeStage() {
        let raised = petActive && !controls.isHidden
        guard standsOnControls.isActive != raised else { return }
        (raised ? standsOnPanel : standsOnControls).isActive = false
        (raised ? standsOnControls : standsOnPanel).isActive = true
    }

    /// The balloon only finds her head when its text changes, so it is told when she changes size.
    private func bubbleFollows() {
        window?.contentView?.layoutSubtreeIfNeeded()
        bubble.follow()
    }

    @objc private func hostResized() {
        if isShown { place() }
    }

    func windowDidMove(_ notification: Notification) {
        let x = window?.frame.minX
        defer { lastX = x }
        guard !placing else { return }
        if pixelActive, let x, let lastX { pixelStage.carried(by: x - lastX) }
    }

    // MARK: Stepping aside

    /// What must stay free, on the screen, the most important first. Set by the app.
    var obstacles: () -> [CGRect] = { [] }
    /// Visible reading text bounds on screen, lower priority than `obstacles` / `floating`.
    var readingObstacles: () -> [CGRect] = { [] }
    /// She walks to where she stands instead of being there at once.
    var glides = true
    /// How far she stands from her own place. Only the reader's hand changes that place itself.
    private var aside = CGVector.zero
    /// How many things were in the way when she took the place where she stands.
    private var asideFor = 0
    /// Going back, once a better place has been free for a moment.
    private var comingBack: DispatchWorkItem?
    private var glideTarget: CGPoint?
    /// Set while a look at what is in the way is on its way; true when it decides afresh.
    private var clearing: Bool?
    static let backAfter: TimeInterval = 0.6

    /// The part of the panel she fills, on the screen. The rest of it is clear, so it covers nothing.
    var body: CGRect {
        guard let window else { return .zero }
        guard pixelActive, controls.isHidden, !setupBoxVisible else { return window.frame }
        return window.convertToScreen(pixelStage.convert(pixelStage.drawnRect, to: nil))
    }

    /// Her balloon keeps off DD助手 and visible reading text as well.
    private var balloonStaysOff: [CGRect] {
        var list = obstacles()
        if let host, hostInset > 0 {
            list.append(CGRect(x: host.frame.maxX - hostInset, y: host.frame.minY, width: hostInset, height: host.frame.height))
        }
        list.append(contentsOf: readingObstacles())
        return list
    }

    /// Looks at what is in the way once the current work is done: a sidebar that opens moves the
    /// bar, the card and her in one go.
    func clearSoon(settling: Bool = false) {
        let waiting = clearing != nil
        clearing = (clearing ?? false) || settling
        guard !waiting else { return }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let settling = self.clearing else { return }
                self.clearing = nil
                self.keepClear(settling: settling)
            }
        }
    }

    /// Steps aside from what must stay free, and back, to her own place or as near to it as is free.
    ///
    /// While the page scrolls, the card moves with every line. So she stays where she stands as
    /// long as that is free, and waits a moment before she goes back. `settling` skips both.
    func keepClear(settling: Bool = false) {
        guard isShown, let host, let window, !dragSurface.dragging else { return }
        let area = standing(in: host.frame)
        let asked = Self.frame(host: area, dock: dock, height: window.frame.height)
        let own = Self.origin(for: window.frame.size, asked: asked)
        let away = CGVector(dx: own.x - window.frame.minX, dy: own.y - window.frame.minY)
        let parts = ([body] + (bubble.shownFrame.map { [$0] } ?? [])).map { $0.offsetBy(dx: away.dx, dy: away.dy) }
        let blocks = obstacles()
        // The system pushes a panel down that reaches over the top of the screen, and her panel is
        // taller than she is. So the room for her ends that much lower.
        var room = area, screen = CGRect.infinite
        if let visible = (host.screen ?? NSScreen.main)?.visibleFrame {
            let top = visible.maxY - max(0, window.frame.maxY - body.maxY)
            screen = CGRect(x: visible.minX, y: visible.minY, width: visible.width, height: max(1, top - visible.minY))
            room.size.height = max(1, min(area.maxY, top) - area.minY)
        }
        let freer = blocks.count < asideFor
        comingBack?.cancel()
        comingBack = nil
        if settling {
            aside = CompanionPlacement.offset(parts: parts, obstacles: blocks, area: room, screen: screen)
        } else {
            switch CompanionPlacement.move(parts: parts, obstacles: blocks, area: room, screen: screen, now: aside, freer: freer) {
            case .stay: break
            case .now(let next): aside = next
            case .later:
                let work = DispatchWorkItem { [weak self] in
                    MainActor.assumeIsolated { self?.keepClear(settling: true) }
                }
                comingBack = work
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.backAfter, execute: work)
                return
            }
        }
        asideFor = blocks.count
        // The balloon can go back to its usual side as well, also when it had to change sides alone.
        if freer || (settling && aside == .zero) { balloonAfresh = true }
        stand(at: CGPoint(x: own.x + aside.dx, y: own.y + aside.dy))
    }

    /// Set until she has arrived: her balloon then forgets the side it is on.
    private var balloonAfresh = false

    private func stand(at origin: CGPoint) {
        guard let window else { return }
        if window.frame.origin == origin {
            glideTarget = nil
            placeBalloon()
        } else if glides, followTimer != nil, !pixelStage.reducesMotion() {
            glideTarget = origin
        } else {
            glideTarget = nil
            arrive(window, at: origin)
        }
    }

    /// Moves the panel without taking that for the reader's hand.
    private func shift(_ panel: NSWindow, to origin: CGPoint) {
        placing = true
        panel.setFrameOrigin(origin)
        placing = false
    }

    /// One step of the way, thirty times a second: about a third of a second in all.
    private func glide() {
        guard let target = glideTarget, let window, !dragSurface.pressed else { return }
        let from = window.frame.origin
        if let next = CompanionPlacement.step(from: from, to: target) {
            shift(window, to: next)
            if window.frame.origin != from { return }
        }
        glideTarget = nil
        arrive(window, at: target)
    }

    /// The end of the way: from here her balloon can have another place.
    private func arrive(_ panel: NSWindow, at origin: CGPoint) {
        shift(panel, to: origin)
        placeBalloon()
    }

    private func placeBalloon() {
        let afresh = balloonAfresh
        balloonAfresh = false
        bubble.follow(afresh: afresh)
    }

    /// The reader's hand puts her somewhere: that is her own place from now on.
    func carry(to origin: CGPoint) {
        guard let window else { return }
        glideTarget = nil
        comingBack?.cancel()
        comingBack = nil
        aside = .zero
        asideFor = 0
        balloonAfresh = false
        window.setFrameOrigin(origin)
        if let host { dock = Self.dock(host: standing(in: host.frame), panel: window.frame) }
    }

    private func resize(by delta: CGFloat) {
        guard let panel = window else { return }
        // A pet standing on the open controls needs the room they made. Closing them brings
        // back the size it had before, so what the wheel does meanwhile is not remembered.
        let roomy = petActive && !controls.isHidden
        let top = (panel.screen ?? NSScreen.main)?.visibleFrame.maxY ?? .infinity
        let height = Self.height(from: panel.frame.height, scrolled: delta,
                                 least: roomy ? Self.controlsHeight : Self.heightRange.lowerBound,
                                 room: top - panel.frame.minY)
        if !roomy { defaults.set(Double(height), forKey: heightDefault) }
        let size = CGSize(width: (height * 2 / 3).rounded(), height: height.rounded())
        placing = true
        fit(panel, to: CGRect(x: panel.frame.maxX - size.width, y: panel.frame.minY, width: size.width, height: size.height))
        placing = false
        bubbleFollows()
        clearSoon()
    }

    /// The height after the wheel moved by `delta`. It stops at the top of the screen: the
    /// system would push a taller panel down, and it would stay down when made small again.
    nonisolated static func height(from current: CGFloat, scrolled delta: CGFloat, least: CGFloat, room: CGFloat) -> CGFloat {
        let most = max(least, min(heightRange.upperBound, room))
        return min(most, max(least, current * exp(delta * 0.01)))
    }

    @objc private func resetPlacement() {
        defaults.removeObject(forKey: Self.dockKey)
        defaults.removeObject(forKey: Self.heightKey)
        defaults.removeObject(forKey: Self.petHeightKey)
        place()
    }

    // MARK: Layout

    private func buildUI() {
        guard let content = window?.contentView else { return }
        for view in [stage, dragSurface, setupBox, controls] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        dragSurface.onClick = { [weak self] in self?.talk() }
        dragSurface.onHoldBegan = { [weak self] in self?.beginListening() }
        dragSurface.onHoldEnded = { [weak self] in self?.endListening() }
        dragSurface.onDoubleClick = { [weak self] in self?.playTapMotion() }
        dragSurface.onScroll = { [weak self] delta in self?.resize(by: delta) }
        dragSurface.onCarry = { [weak self] origin in self?.carry(to: origin) }
        dragSurface.onSetDown = { [weak self] in self?.clearSoon(settling: true) }
        dragSurface.makeMenu = { [weak self] in self?.companionMenu() }
        for box in [setupBox, controls] {
            box.material = .hudWindow
            box.state = .active
            box.wantsLayer = true
            box.layer?.cornerRadius = 12
        }
        controls.isHidden = true

        notice.font = .systemFont(ofSize: 12)
        let openButton = NSButton(title: tr("打开 Live2D 文件夹"), target: self, action: #selector(openFolder))
        let recheckButton = NSButton(title: tr("重新检查"), target: self, action: #selector(recheck))
        let laterButton = NSButton(title: tr("先不装"), target: self, action: #selector(closeSetup))
        let setupStack = NSStackView(views: [notice, NSStackView(views: [openButton, recheckButton, laterButton])])
        setupStack.orientation = .vertical
        setupStack.alignment = .leading
        setupStack.spacing = 10
        setupStack.translatesAutoresizingMaskIntoConstraints = false
        setupBox.addSubview(setupStack)

        pixelStage.translatesAutoresizingMaskIntoConstraints = false
        pixelStage.isHidden = true
        stage.addSubview(pixelStage)

        modelPopup.target = self
        modelPopup.action = #selector(pickModel)
        expressionPopup.target = self
        expressionPopup.action = #selector(pickExpression)
        motionPopup.target = self
        motionPopup.action = #selector(pickMotion)
        lineField.placeholderString = tr("写一句话念出来，看口型")
        lineField.stringValue = tr("今天读到第几页啦？我陪你一起看。")
        lineField.target = self
        lineField.action = #selector(speakLine)
        speakButton.target = self
        speakButton.action = #selector(speakLine)
        speakButton.setContentHuggingPriority(.required, for: .horizontal)
        followBox.state = .on
        followBox.target = self
        followBox.action = #selector(toggleFollow)
        let collapse = NSButton(title: tr("收起"), target: self, action: #selector(toggleControls))
        collapse.bezelStyle = .inline
        statsLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        statsLabel.textColor = Theme.textSecondary

        func row(_ label: String, _ control: NSView) -> NSStackView {
            let title = NSTextField(labelWithString: label)
            title.textColor = Theme.textSecondary
            title.setContentHuggingPriority(.required, for: .horizontal)
            return NSStackView(views: [title, control])
        }
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let toggles = NSStackView(views: [followBox, readingBox, spacer, collapse])
        let stack = NSStackView(views: [row(tr("角色"), modelPopup), row(tr("表情"), expressionPopup), row(tr("动作"), motionPopup),
                                        NSStackView(views: [lineField, speakButton]), toggles, statsLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        controls.addSubview(stack)
        for view in stack.arrangedSubviews {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        for box in [setupBox, controls] {
            box.side = box.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 8)
        }
        NSLayoutConstraint.activate([
            stage.topAnchor.constraint(equalTo: content.topAnchor),
            stage.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stage.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stage.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            pixelStage.topAnchor.constraint(equalTo: stage.topAnchor),
            pixelStage.leadingAnchor.constraint(equalTo: stage.leadingAnchor),
            pixelStage.trailingAnchor.constraint(equalTo: stage.trailingAnchor),
            standsOnPanel,
            dragSurface.topAnchor.constraint(equalTo: stage.topAnchor),
            dragSurface.leadingAnchor.constraint(equalTo: stage.leadingAnchor),
            dragSurface.trailingAnchor.constraint(equalTo: stage.trailingAnchor),
            dragSurface.bottomAnchor.constraint(equalTo: stage.bottomAnchor),

            setupBox.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -8),
            setupBox.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -8),
            setupStack.topAnchor.constraint(equalTo: setupBox.topAnchor, constant: 12),
            setupStack.bottomAnchor.constraint(equalTo: setupBox.bottomAnchor, constant: -12),
            setupStack.leadingAnchor.constraint(equalTo: setupBox.leadingAnchor, constant: 12),
            setupStack.trailingAnchor.constraint(equalTo: setupBox.trailingAnchor, constant: -12),

            controls.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -8),
            controls.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -8),
            stack.topAnchor.constraint(equalTo: controls.topAnchor, constant: 10),
            stack.bottomAnchor.constraint(equalTo: controls.bottomAnchor, constant: -10),
            stack.leadingAnchor.constraint(equalTo: controls.leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: controls.trailingAnchor, constant: -10)
        ])
    }

    /// Right-click menu on the character.
    private func companionMenu() -> NSMenu {
        let menu = NSMenu(title: tr("读书精灵"))
        func add(_ title: String, _ action: Selector, on: Bool? = nil) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            if let on { item.state = on ? .on : .off }
        }
        add(tr("和精灵说话…"), #selector(talkFromMenu))
        let talkItem = menu.addItem(withTitle: tr("主动搭话"), action: nil, keyEquivalent: "")
        let talkMenu = NSMenu(title: tr("主动搭话"))
        for frequency in CompanionInitiative.Frequency.allCases {
            let item = talkMenu.addItem(withTitle: frequency.title, action: #selector(pickFrequency(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = frequency.rawValue
            item.state = initiative.frequency == frequency ? .on : .off
        }
        talkItem.submenu = talkMenu
        let hint = menu.addItem(withTitle: tr("按住精灵或按住 ⌥空格 说话"), action: nil, keyEquivalent: "")
        hint.isEnabled = false
        let voiceItem = menu.addItem(withTitle: tr("声音和语言"), action: nil, keyEquivalent: "")
        voiceItem.submenu = voiceMenu()
        if lastExchange != nil {
            add(tr("复制精灵刚才的话"), #selector(copyLastLine))
            add(tr("把精灵刚才的话存为笔记"), #selector(saveLastLineAsNote))
            if onAskAssistant != nil { add(tr("让DD助手细说"), #selector(askAssistantAboutLastLine)) }
        }
        if !history.isEmpty { add(tr("忘掉刚才的对话"), #selector(forgetChat)) }
        if onOpenMemory != nil { add(tr("关于你的记忆…"), #selector(openMemory)) }
        menu.addItem(.separator())
        add(controls.isHidden ? tr("显示控制栏") : tr("收起控制栏"), #selector(toggleControls))
        add(tr("视线跟随鼠标"), #selector(toggleFollowFromMenu), on: followBox.state == .on)
        add(tr("跟着阅读反应"), #selector(toggleReadingFromMenu), on: readingBox.state == .on)
        if modelPopup.numberOfItems > 1 {
            let item = menu.addItem(withTitle: tr("换角色"), action: nil, keyEquivalent: "")
            let sub = NSMenu(title: tr("换角色"))
            for entry in modelPopup.itemArray {
                let choice = sub.addItem(withTitle: entry.title, action: #selector(pickModelFromMenu(_:)), keyEquivalent: "")
                choice.target = self
                choice.representedObject = entry.representedObject
                choice.state = entry == modelPopup.selectedItem ? .on : .off
            }
            item.submenu = sub
        }
        add(tr("打开像素角色文件夹"), #selector(openPixelFolder))
        if !library.isInstalled { add(tr("怎么装 Live2D 角色…"), #selector(openSetup)) }
        menu.addItem(.separator())
        add(tr("放回阅读窗口右下角"), #selector(resetPlacement))
        add(tr("隐藏精灵"), #selector(hideFromMenu))
        return menu
    }

    // MARK: Install state

    /// Lists the installed Live2D models and the pixel characters, and shows the selected one.
    /// The Live2D setup steps show when asked for from the menu, or when there is nothing to show.
    func refresh() {
        models = library.models()
        pixelCharacters = pixels.characters()
        let missing = library.missingRuntime
        let live2DReady = missing.isEmpty && !models.isEmpty
        if live2DReady { showingSetup = false }
        var lines = [tr("还没装好 Live2D。"),
                     tr("1. 到 Live2D 官网下载「Cubism SDK for Web」，在那里阅读并接受它的许可。"),
                     tr("2. 解压后在终端运行：Scripts/setup-live2d.sh <SDK 文件夹>"),
                     tr("3. 回到这里按「重新检查」。")]
        if !missing.isEmpty { lines.append(tr("缺少：\(listed(missing))")) }
        else if models.isEmpty { lines.append(tr("没有找到模型（models 文件夹里应有 *.model3.json）。")) }
        notice.stringValue = lines.joined(separator: "\n")
        var choices: [(title: String, character: CompanionCharacter)] = []
        if live2DReady { choices += models.map { (title: $0.name, character: CompanionCharacter.live2D($0.name)) } }
        choices += pixelCharacters.map { (title: $0.title, character: CompanionCharacter.pixel($0.id)) }
        setupBox.isHidden = live2DReady || (!choices.isEmpty && !showingSetup)
        if choices.isEmpty {
            controls.isHidden = true
            return
        }
        let selected = selectedCharacter
            ?? CompanionCharacter(key: defaults.string(forKey: Self.modelKey) ?? "")?.current(among: pixelCharacters.map(\.id))
        modelPopup.removeAllItems()
        for choice in choices {
            let item = NSMenuItem(title: choice.title, action: nil, keyEquivalent: "")
            item.representedObject = choice.character.key
            modelPopup.menu?.addItem(item)
        }
        if let selected, let index = choices.firstIndex(where: { $0.character == selected }) {
            modelPopup.selectItem(at: index)
        } else {
            modelPopup.selectItem(at: 0)
        }
        loadSelectedModel()
    }

    /// The character the picker shows.
    private var selectedCharacter: CompanionCharacter? {
        (modelPopup.selectedItem?.representedObject as? String).flatMap(CompanionCharacter.init(key:))
    }

    /// True while a pixel character, not the Live2D page, is on screen.
    private var pixelActive: Bool { !pixelStage.isHidden && pixelStage.isLoaded }

    /// Something is on screen that can react and talk.
    private var characterReady: Bool { pixelActive || ready }

    private func makeWebView() {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(Live2DSchemeHandler(library: library), forURLScheme: Live2DLibrary.scheme)
        let proxy = Live2DMessageProxy()
        proxy.target = self
        config.userContentController.add(proxy, name: "ddr")
        config.suppressesIncrementalRendering = true
        let view = WKWebView(frame: stage.bounds, configuration: config)
        view.setValue(false, forKey: "drawsBackground")
        view.isInspectable = true
        view.autoresizingMask = [.width, .height]
        stage.addSubview(view)
        webView = view
        ready = false
        view.load(URLRequest(url: Live2DLibrary.pageURL))
    }

    // MARK: Page messages

    func handle(_ body: Any) {
        guard let message = body as? [String: Any], let type = message["type"] as? String else { return }
        switch type {
        case "ready":
            ready = true
            lastError = nil
            loadSelectedModel()
        case "loaded":
            loadMs = message["loadMs"] as? Int ?? 0
            textures = message["textures"] as? Int ?? 0
            lastError = nil
            motionGroups = message["motions"] as? [String: Int] ?? [:]
            fill(expressions: message["expressions"] as? [String] ?? [], motions: motionGroups)
        case "fps":
            fps = message["value"] as? Int ?? 0
        case "error":
            lastError = message["message"] as? String ?? tr("未知错误")
            if controls.isHidden { toggleControls() }
        case "log":
            NSLog("Live2D: %@", message["message"] as? String ?? "")
        default:
            break
        }
        updateStats()
    }

    private func fill(expressions: [String], motions: [String: Int]) {
        expressionPopup.removeAllItems()
        expressionPopup.addItem(withTitle: tr("默认"))
        expressionPopup.addItems(withTitles: expressions)
        expressionPopup.isEnabled = !expressions.isEmpty
        motionPopup.removeAllItems()
        motionPopup.addItem(withTitle: tr("随机待机"))
        for group in motions.keys.sorted() {
            for index in 0..<(motions[group] ?? 0) {
                let item = NSMenuItem(title: "\(group.isEmpty ? tr("动作") : group) \(index + 1)", action: nil, keyEquivalent: "")
                item.representedObject = [group, String(index)]
                motionPopup.menu?.addItem(item)
            }
        }
        motionPopup.isEnabled = !motions.isEmpty
    }

    // MARK: Actions

    @objc private func pickModel() { loadSelectedModel() }

    @objc private func pickModelFromMenu(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String,
              let index = modelPopup.itemArray.firstIndex(where: { $0.representedObject as? String == key }) else { return }
        modelPopup.selectItem(at: index)
        loadSelectedModel()
    }

    private func loadSelectedModel() {
        guard let choice = selectedCharacter else { return }
        switch choice {
        case let .pixel(id):
            guard let character = pixelCharacters.first(where: { $0.id == id }) else { return }
            defaults.set(choice.key, forKey: Self.modelKey)
            resetConversation()
            webView?.isHidden = true
            pixelStage.isHidden = false
            mood = PetMood()
            nextFlourish = Self.flourishTime(after: Date())
            lastError = pixelStage.load(character) ? nil : tr("读不出「\(character.title)」的像素图（idle.png）")
            arrangeStage()
            // Pets and the other characters start at different sizes.
            if isShown, host != nil { place() }
            fill(expressions: [], motions: [:])
            fillPixelMotions()
            updateStats()
        case let .live2D(name):
            pixelStage.stop()
            pixelStage.isHidden = true
            guard let model = models.first(where: { $0.name == name }) else { return }
            guard let webView else {
                // The page loads the model once it says it is ready.
                makeWebView()
                return
            }
            webView.isHidden = false
            if isShown, host != nil { place() }
            guard ready else { return }
            defaults.set(choice.key, forKey: Self.modelKey)
            resetConversation()
            fps = 0
            loadMs = 0
            motionGroups = [:]
            call("ddr.load(\(Self.jsString(library.url(for: model))))")
            updateStats()
        }
    }

    /// A new character starts with a quiet balloon and no conversation.
    private func resetConversation() {
        speaker.stop()
        bubble.hide()
        pending?.cancel()
        pending = nil
        voiceTask?.cancel()
        voiceTask = nil
        history = []
    }

    /// The pixel character's cycles, in the motion picker.
    private func fillPixelMotions() {
        motionPopup.removeAllItems()
        motionPopup.addItem(withTitle: tr("站着"))
        for cycle in pixelStage.cycles where cycle != .idle {
            let item = NSMenuItem(title: cycle.title, action: nil, keyEquivalent: "")
            item.representedObject = cycle.rawValue
            motionPopup.menu?.addItem(item)
        }
        motionPopup.isEnabled = pixelStage.cycles.count > 1
    }

    @objc private func pickExpression() {
        guard expressionPopup.indexOfSelectedItem > 0, let name = expressionPopup.titleOfSelectedItem else {
            loadSelectedModel()
            return
        }
        call("ddr.expression(\(Self.jsString(name)))")
    }

    @objc private func pickMotion() {
        if pixelActive {
            let cycle = (motionPopup.selectedItem?.representedObject as? String).flatMap(PixelCycle.init(rawValue:)) ?? .idle
            pixelStage.play(cycle, loops: cycle.loops)
            return
        }
        guard let pair = motionPopup.selectedItem?.representedObject as? [String], pair.count == 2 else { return }
        call("ddr.motion(\(Self.jsString(pair[0])), \(Int(pair[1]) ?? 0))")
    }

    /// The group a double-click or a page turn plays: TapBody in the samples, else any
    /// group that is not idle.
    nonisolated static func reactionGroup(in groups: [String: Int]) -> String? {
        let usable = groups.filter { $0.value > 0 }
        if let tap = usable.keys.first(where: { $0.lowercased().hasPrefix("tap") }) { return tap }
        return usable.keys.filter { $0.lowercased() != "idle" }.sorted().first
    }

    /// A pet plays `petCycle`; the others have one motion for every occasion.
    private func playTapMotion(petCycle: PixelCycle = .jump) {
        if pixelActive {
            lastReaction = Date()
            pixelStage.play(pixelStage.isPet ? petCycle : .jump)
            return
        }
        guard let group = Self.reactionGroup(in: motionGroups), let count = motionGroups[group] else { return }
        lastReaction = Date()
        call("ddr.motion(\(Self.jsString(group)), \(Int.random(in: 0..<count)))")
    }

    @objc private func speakLine() {
        let text = lineField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        say(text)
    }

    @objc private func toggleControls() {
        controls.isHidden.toggle()
        if !controls.isHidden {
            place()
            window?.makeKey()
            updateStats()
        } else {
            arrangeStage()
            // Back to her own size: the controls had made room for themselves.
            if host != nil { place() }
            host?.makeKey()
        }
    }

    @objc private func toggleFollow() {
        if followBox.state == .off { look(at: .zero, force: true) }
    }

    @objc private func toggleFollowFromMenu() {
        followBox.state = followBox.state == .on ? .off : .on
        toggleFollow()
    }

    @objc private func toggleReadingFromMenu() {
        readingBox.state = readingBox.state == .on ? .off : .on
    }

    @objc private func hideFromMenu() { hide() }

    @objc private func openFolder() {
        try? FileManager.default.createDirectory(at: library.root, withIntermediateDirectories: true)
        NSWorkspace.shared.open(library.root)
    }

    @objc private func recheck() { refresh() }

    @objc private func openSetup() {
        showingSetup = true
        refresh()
    }

    @objc private func closeSetup() {
        showingSetup = false
        refresh()
    }

    @objc private func openPixelFolder() {
        for (id, _) in PixelLibrary.builtIn {
            try? FileManager.default.createDirectory(at: pixels.root.appendingPathComponent(id, isDirectory: true),
                                                     withIntermediateDirectories: true)
        }
        NSWorkspace.shared.open(pixels.root)
    }

    // MARK: Reacting to the reader

    private func observeScroll() {
        guard let current = pdfView?.documentView?.enclosingScrollView?.contentView, current !== scrollClip else { return }
        let center = NotificationCenter.default
        if let scrollClip { center.removeObserver(self, name: NSView.boundsDidChangeNotification, object: scrollClip) }
        scrollClip = current
        current.postsBoundsChangedNotifications = true
        center.addObserver(self, selector: #selector(scrollChanged), name: NSView.boundsDidChangeNotification, object: current)
    }

    private func resolvedChapterIndex(
        in entries: [OutlineChapterEntry],
        pdfView: PDFView,
        page: PDFPage,
        pageIndex: Int,
        allowBottomClampedScroll: Bool = false
    ) -> Int? {
        let topY = reader?.navigation.chapterY ?? pdfView.convert(CGPoint(x: pdfView.bounds.midX, y: pdfView.bounds.maxY - 12), to: page).y
        let matched = ChapterMatcher.currentChapterIndex(in: entries, pageIndex: pageIndex, y: topY)
        let pageTop = page.bounds(for: pdfView.displayBox).maxY
        if topY <= pageTop,
           let firstOnPage = entries.firstIndex(where: { $0.pageIndex == pageIndex }),
           pageTop - entries[firstOnPage].y <= 88,
           matched.map({ entries[$0].pageIndex < pageIndex }) ?? true {
            return firstOnPage
        }
        if allowBottomClampedScroll,
           reader?.navigation.chapterY == nil,
           let docView = pdfView.documentView,
           let clip = docView.enclosingScrollView?.contentView,
           clip.bounds.minY > docView.frame.minY + 1,
           clip.bounds.maxY >= docView.frame.maxY - 2 {
            let midY = pdfView.convert(CGPoint(x: pdfView.bounds.midX, y: pdfView.bounds.midY), to: page).y
            return ChapterMatcher.currentChapterIndex(in: entries, pageIndex: pageIndex, y: midY)
        }
        return matched
    }

    func seedLaterReminder() {
        guard let pdfView, let doc = pdfView.document, let page = pdfView.currentPage,
              reader?.isOpeningDocument != true else {
            laterReminder.reset()
            return
        }
        let entries = ChapterMatcher.chapterEntries(in: doc)
        guard !entries.isEmpty else {
            laterReminder.reset()
            return
        }
        let pageIndex = doc.index(for: page)
        guard pageIndex != NSNotFound else { return }
        let currentIndex = resolvedChapterIndex(in: entries, pdfView: pdfView, page: page, pageIndex: pageIndex)
        laterReminder.seed(chapter: currentIndex, title: currentIndex.map { entries[$0].title }, pageIndex: pageIndex)
    }

    private func evaluateChapterReminder(allowBottomClampedScroll: Bool = false) {
        guard isShown, characterReady, !setupBoxVisible, readingBox.state == .on,
              !bubble.isBusy, pending == nil, voiceTask == nil, !wantsListening,
              reader?.isOpeningDocument != true else { return }
        guard let pdfView, let doc = pdfView.document, let page = pdfView.currentPage,
              let notes = reader?.notes, let fp = reader?.currentFingerprint else { return }
        let entries = ChapterMatcher.chapterEntries(in: doc)
        guard !entries.isEmpty else { return }
        let pageIndex = doc.index(for: page)
        guard pageIndex != NSNotFound else { return }
        let currentIndex = resolvedChapterIndex(
            in: entries,
            pdfView: pdfView,
            page: page,
            pageIndex: pageIndex,
            allowBottomClampedScroll: allowBottomClampedScroll
        )
        let currentTitle = currentIndex.map { entries[$0].title }
        if laterReminder.currentChapter == nil {
            laterReminder.seed(chapter: currentIndex, title: currentTitle, pageIndex: pageIndex)
            return
        }
        let directNotes = notes.directNotes(for: fp)
        func unresolvedCount(inChapter targetIdx: Int) -> Int {
            directNotes.filter { note in
                guard note.laterStatus == .pending else { return false }
                let y = note.source.allPageRegions.first?.lineRects.first?.cgRect.maxY ?? .greatestFiniteMagnitude
                return ChapterMatcher.currentChapterIndex(in: entries, pageIndex: note.source.pageIndex, y: y) == targetIdx
            }.count
        }
        let reminder = laterReminder.checkPageOrScroll(
            toChapter: currentIndex,
            title: currentTitle,
            pageIndex: pageIndex,
            pageCount: doc.pageCount
        ) { targetIdx, _ in
            unresolvedCount(inChapter: targetIdx)
        }
        if let reminder {
            let line = CompanionLine.laterReminderText(count: reminder.unresolvedCount, language: language)
            say(line, typed: true, stays: false)
        }
    }

    @objc private func scrollChanged() {
        evaluateChapterReminder(allowBottomClampedScroll: true)
        clearSoon()
        if bubble.isBusy { bubble.follow() }
    }

    @objc private func pageTurned() {
        observeScroll()
        initiative.pageTurned(at: Date())
        evaluateChapterReminder()
        guard isShown, readingBox.state == .on, let pdfView, let host else { return }
        if reachedTheEnd(of: pdfView) { return }
        let page = host.convertToScreen(pdfView.convert(pdfView.bounds, to: nil))
        attention = (CGPoint(x: page.midX, y: page.midY), Date().addingTimeInterval(1.5))
        if Date().timeIntervalSince(lastReaction) > 30 { playTapMotion(petCycle: .read) }
    }

    /// Cheers once per book when the reader turns to its last page. A book that opens there
    /// was finished before.
    private func reachedTheEnd(of pdfView: PDFView) -> Bool {
        guard petActive, !cheered, Date().timeIntervalSince(openedAt) > 5,
              let document = pdfView.document, document.pageCount > 1,
              let page = pdfView.currentPage, document.index(for: page) == document.pageCount - 1 else { return false }
        cheered = true
        lastReaction = Date()
        pixelStage.play(pixelStage.has(.cheer) ? .cheer : .jump, loops: 2)
        return true
    }

    /// The reader saved a note: a pet that can write takes one too.
    private func noteSaved() {
        guard petActive, isShown, readingBox.state == .on, pixelStage.has(.write) else { return }
        pixelStage.play(.write)
    }

    @objc private func selectionChanged() {
        let selected = !(pdfView?.currentSelection?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if selected { initiative.selected(at: Date()) } else { initiative.selectionAt = nil }
        clearSoon()
        if bubble.isBusy { bubble.follow() }
        guard isShown, readingBox.state == .on, let pdfView, let host,
              let selection = pdfView.currentSelection, let page = selection.pages.first else { return }
        let bounds = selection.bounds(for: page)
        guard !bounds.isEmpty else { return }
        let inView = pdfView.convert(bounds, from: page)
        let onScreen = host.convertToScreen(pdfView.convert(inView, to: nil))
        attention = (CGPoint(x: onScreen.midX, y: onScreen.midY), Date().addingTimeInterval(3))
        mood.curiousUntil = Date().addingTimeInterval(3)
    }

    // MARK: Chat

    private var voiceMode: CompanionVoiceMode {
        CompanionVoiceMode(rawValue: defaults.string(forKey: Self.voiceKey) ?? "") ?? .character
    }

    private var language: CompanionLanguage {
        CompanionLanguage(rawValue: defaults.string(forKey: Self.languageKey) ?? "") ?? .firstChoice
    }

    private var hearing: CompanionHearing {
        CompanionHearing(rawValue: defaults.string(forKey: Self.hearingKey) ?? "") ?? .firstChoice
    }

    private var persona: CompanionPersona {
        CompanionPersona.forModel(selectedCharacter?.personaKey ?? "")
    }

    private func mouth(_ level: Double) {
        if pixelActive {
            pixelStage.talk(level)
            return
        }
        call("ddr.mouth(\(String(format: "%.3f", level)))")
    }

    /// Just above her head on the left, where the balloon's tail points.
    private func headTip() -> CGPoint? {
        if pixelActive, let window {
            return window.convertPoint(toScreen: pixelStage.convert(pixelStage.headPoint, to: nil))
        }
        guard let frame = window?.frame else { return nil }
        return CGPoint(x: frame.minX + frame.width * 0.36, y: frame.minY + frame.height * 0.86)
    }

    /// Opens the box where the reader types to her. Under it, a line says what will be
    /// sent and to whom. With `aboutSelection`, an empty Enter asks about the selection.
    func talk(aboutSelection: Bool = false) {
        if !isShown { showWindow(nil) }
        guard let panel = window, !setupBoxVisible else { return }
        pending?.cancel()
        pending = nil
        voiceTask?.cancel()
        voiceTask = nil
        stopListening()
        speaker.stop()
        let context = readingContext()
        var sending: String?
        if case let .ready(endpoint, _, _) = brain() {
            voice.warm(mode: voiceMode, language: language, model: selectedCharacter?.personaKey ?? "")
            sending = CompanionSendPreview.line(context: context, history: history, endpoint: endpoint,
                                                memories: memories(for: nil, context: context))
        }
        let hasSelection = !context.selection.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        bubble.ask(parent: panel, sending: sending,
                   emptyQuestion: aboutSelection && hasSelection ? Self.selectionQuestion : nil)
    }

    /// What 带去问读书精灵 asks when the reader just presses Enter.
    static var selectionQuestion: String { tr("选中的这段在讲什么？") }

    /// From the menu of 问 AI in the lookup card: talk about the selected text.
    func askAboutSelection() {
        talk(aboutSelection: true)
    }

    private var setupBoxVisible: Bool { !setupBox.isHidden }

    @objc private func talkFromMenu() { talk() }

    @objc private func pickFrequency(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let frequency = CompanionInitiative.Frequency(rawValue: raw) else { return }
        initiative.frequency = frequency
        defaults.set(raw, forKey: Self.frequencyKey)
    }

    // MARK: Voice

    private func voiceMenu() -> NSMenu {
        let menu = NSMenu(title: tr("声音和语言"))
        func section(_ title: String) {
            let item = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
            item.isEnabled = false
        }
        func choice(_ title: String, _ action: Selector, _ value: String, on: Bool) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = value
            item.state = on ? .on : .off
            item.indentationLevel = 1
        }
        section(tr("精灵的声音"))
        for mode in CompanionVoiceMode.allCases {
            choice(mode.title, #selector(pickVoiceMode(_:)), mode.rawValue, on: mode == voiceMode)
        }
        section(tr("精灵说的语言"))
        for option in CompanionLanguage.allCases {
            choice(option.title, #selector(pickLanguage(_:)), option.rawValue, on: option == language)
        }
        section(tr("你说的语言（按住说话时）"))
        for option in CompanionHearing.allCases {
            choice(option.title, #selector(pickHearing(_:)), option.rawValue, on: option == hearing)
        }
        menu.addItem(.separator())
        let edit = menu.addItem(withTitle: tr("编辑声线设置…"), action: #selector(editVoices), keyEquivalent: "")
        edit.target = self
        if !voice.lastCredit.isEmpty {
            let last = menu.addItem(withTitle: tr("上一句的声音：\(voice.lastCredit)"), action: nil, keyEquivalent: "")
            last.isEnabled = false
        }
        return menu
    }

    @objc private func pickVoiceMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = CompanionVoiceMode(rawValue: raw) else { return }
        defaults.set(raw, forKey: Self.voiceKey)
        if mode == .off { speaker.stop() }
        if mode != .character { voice.rest() }
    }

    @objc private func pickLanguage(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, CompanionLanguage(rawValue: raw) != nil else { return }
        defaults.set(raw, forKey: Self.languageKey)
        // Earlier lines were in the other language; starting fresh keeps her consistent.
        history = []
    }

    @objc private func pickHearing(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, CompanionHearing(rawValue: raw) != nil else { return }
        defaults.set(raw, forKey: Self.hearingKey)
    }

    /// Opens companion-voices.json in TextEdit, creating it from the template first.
    @objc private func editVoices() {
        do {
            let file = try voice.prepareSettingsFile()
            let textEdit = URL(fileURLWithPath: "/System/Applications/TextEdit.app")
            NSWorkspace.shared.open([file], withApplicationAt: textEdit, configuration: NSWorkspace.OpenConfiguration())
        } catch {
            if let panel = window { bubble.say(tr("声线设置文件建不出来：\(error.localizedDescription)"), parent: panel, typing: false) }
        }
    }

    // MARK: Push to talk

    /// ⌥Space held down while DD Reader is in front.
    private func handleTalkKey(_ event: NSEvent) -> Bool {
        guard event.keyCode == 49 else { return false }
        if event.type == .keyDown {
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard flags.contains(.option), !flags.contains(.command), !flags.contains(.control) else { return false }
            if !event.isARepeat, !listeningByKey {
                listeningByKey = true
                beginListening()
            }
            return true
        }
        guard listeningByKey else { return false }
        listeningByKey = false
        endListening()
        return true
    }

    private func beginListening() {
        if !isShown { showWindow(nil) }
        guard let panel = window, !setupBoxVisible else { return }
        pending?.cancel()
        pending = nil
        voiceTask?.cancel()
        voiceTask = nil
        speaker.stop()
        wantsListening = true
        bubble.listen(parent: panel)
        let hearing = self.hearing
        listenTask?.cancel()
        listenTask = Task { [weak self] in
            guard let self else { return }
            let failure = await self.listener.start(locale: hearing)
            self.listenTask = nil
            if let failure {
                self.wantsListening = false
                self.bubble.say(CompanionListener.message(for: failure), parent: panel, typing: false)
            } else if !self.wantsListening {
                // Let go before listening started.
                self.listener.cancel()
                self.bubble.hide()
            }
        }
    }

    private func endListening() {
        guard wantsListening else { return }
        wantsListening = false
        // Still asking for permission: the task above tidies up once it returns.
        guard listener.isListening else { return }
        listener.stop { [weak self] text in
            guard let self, let panel = self.window else { return }
            if text.isEmpty {
                self.bubble.say(tr("没听清，再说一次？"), parent: panel, typing: false)
            } else {
                self.bubble.hide()
                self.send(text)
            }
        }
    }

    private func stopListening() {
        wantsListening = false
        listeningByKey = false
        listenTask?.cancel()
        listenTask = nil
        listener.cancel()
    }

    @objc private func forgetChat() {
        history = []
    }

    // MARK: Memory

    @objc private func openMemory() { onOpenMemory?() }

    /// The few things she remembers that go along: what touches the question, the selection
    /// or the page first.
    private func memories(for question: String?, context: CompanionContext) -> [String] {
        let about = [question ?? "", context.selection, String(context.pageText.prefix(400))].joined(separator: "\n")
        return memory.pick(for: about, budget: .companion).map(\.text)
    }

    /// 记住…: the reader's own words, kept as they are.
    private func remember(_ words: String) {
        switch memory.add(words, author: .reader) {
        case let .saved(item):
            noted = [UserMemoryStore.Learned(item: item)]
            say((memory.lastSaveFailed ? CompanionLine.notWritten : .remembered).words(in: language))
        case .known:
            say(CompanionLine.known.words(in: language))
        case let .refused(reason):
            say(tr("\(reason)，所以我没有记。"))
        }
    }

    private func recall(_ what: CompanionRecall) {
        switch what {
        case .progress:
            say(CompanionRecall.progressLine(Array(progressLines().prefix(3)), language: language), stays: true)
        case .memory:
            say(CompanionRecall.memoryLine(count: memory.items.count, paused: memory.paused, language: language), stays: true)
            onOpenMemory?()
        }
    }

    /// What goes under the next line. What she wrote down is shown once, with a way back.
    private func takeExtras(verdict: Bool) {
        shownNotes = noted
        noted = []
        extras = CompanionBubble.Extras(notes: Self.rows(shownNotes), verdict: verdict)
    }

    private static func rows(_ notes: [UserMemoryStore.Learned]) -> [CompanionBubble.Extras.Note] {
        notes.prefix(CompanionBubble.noteRows).map { .init(text: tr("记下了：\(CompanionLearning.shown($0.item))")) }
    }

    private func undoNote(_ row: Int) {
        guard shownNotes.indices.contains(row), extras.notes.indices.contains(row), extras.notes[row].canUndo else { return }
        memory.undo(shownNotes[row])
        extras.notes[row] = .init(text: tr("已撤销，没有记"), canUndo: false)
        bubble.show(extras)
    }

    /// 懂了 or 没懂 under her answer.
    private func verdict(_ understood: Bool) {
        extras.verdict = false
        guard understood else {
            noted = topic.flatMap { memory.markUnclear($0) }.map { [$0] } ?? []
            explainedAgain = true
            respond(userLine: CompanionLearning.again(language), nudge: nil)
            return
        }
        var new = topic.flatMap { memory.markClear($0) }.map { [$0] } ?? []
        if explainedAgain, let habit = memory.learn(.init(text: CompanionLearning.simplerHelps, kind: .habit)) { new.append(habit) }
        topic = nil
        explainedAgain = false
        if !new.isEmpty {
            shownNotes = new
            extras.notes = Self.rows(new)
        }
        // Understood is as good as a click: it goes by itself now, after time to take the note back.
        answering = false
        bubble.show(extras, leaving: true)
        if petActive { pixelStage.play(.jump) }
    }

    /// Right-click on her balloon, once she has finished a line.
    private func lineMenu() -> NSMenu? {
        // Only on her reply itself, not on an error or a line she said without the model.
        guard let exchange = lastExchange, bubble.currentLine.hasPrefix(exchange.answer) else { return nil }
        let menu = NSMenu(title: tr("精灵的话"))
        for (title, action) in [(tr("复制"), #selector(copyLastLine)), (tr("存为笔记"), #selector(saveLastLineAsNote))] {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        return menu
    }

    @objc private func copyLastLine() {
        guard let exchange = lastExchange else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(exchange.copyText, forType: .string)
    }

    @objc private func askAssistantAboutLastLine() {
        if let lastExchange { onAskAssistant?(lastExchange) }
    }

    /// Keeps what she said in the book's notes: the selection it was about as the quote,
    /// or the start of the page when nothing was selected.
    @objc private func saveLastLineAsNote() {
        guard let exchange = lastExchange else { return }
        guard let reader, reader.notes != nil, let fingerprint = reader.currentFingerprint else {
            say(tr("现在存不了笔记呢，先打开一本书吧。"))
            return
        }
        guard exchange.documentFingerprint == fingerprint else {
            reader.view.showNotice(tr("换了一本书，这句存不回原来那本了"))
            return
        }
        guard let source = exchange.source ?? reader.pageOpeningSnapshot(pageIndex: exchange.pageIndex) else {
            reader.view.showNotice(tr("这一页没有文字，没法存成笔记"))
            return
        }
        if reader.saveNote(from: source, thought: exchange.noteThought, translation: nil, translationSource: nil) != nil {
            reader.view.showNotice(tr("已存为笔记"), success: true)
        }
    }

    /// Esc on the page puts her answer away. False when none is up.
    @discardableResult
    func closeAnswer() -> Bool {
        guard bubble.stays else { return false }
        bubble.hide()
        return true
    }

    /// The reader is done with the answer: she stops reading it out, or the voice still being made
    /// would bring it up again, and she does not speak up right away.
    private func answerPutAway() {
        answering = false
        voiceTask?.cancel()
        voiceTask = nil
        speaker.stop()
        initiative.spoke(at: Date())
    }

    /// Her answer is about the book that was open. One whose voice is still being made goes too.
    private func dropAnswer() {
        guard answering, pending == nil else { return }
        answerPutAway()
        if [.line, .thinking].contains(bubble.mode) { bubble.hide() }
    }

    @objc private func documentChanged() {
        dropAnswer()
        history = []
        lastExchange = nil
        topic = nil
        openedAt = Date()
        cheered = false
        laterReminder.reset()
        observeScroll()
        initiative.greeted = false
        initiative.pageTurned(at: Date())
    }

    func send(_ text: String) {
        host?.makeKey()
        initiative.spoke(at: Date())
        explainedAgain = false
        topic = nil
        // These need no model, and nothing is sent.
        if case let .remember(words)? = AssistantCommand.parse(text) {
            quietDown()
            return remember(words)
        }
        if let question = CompanionRecall.parse(text) {
            quietDown()
            return recall(question)
        }
        noted = CompanionLearning.fact(in: text).flatMap { memory.learn($0) }.map { [$0] } ?? []
        if CompanionLearning.isQuestion(text) { topic = CompanionLearning.topic(of: text) }
        // Asked once for all of the AI, and never when she speaks up by herself.
        if waitsForConsent { _ = onAskConsent?() }
        respond(userLine: text, nudge: nil)
    }

    private func quietDown() {
        pending?.cancel()
        pending = nil
    }

    private enum Brain {
        case ready(endpoint: URL, model: String, key: String?)
        case unavailable(String)
    }

    /// A cloud service and its key are there, and only the reader's yes is missing.
    private var waitsForConsent: Bool {
        guard let endpoint = aiSettings.endpoint, !AIEndpoint.isLocal(endpoint), !online.allows(.companion) else { return false }
        return keys.hasKey(account: AIEndpoint.keyAccount(for: endpoint))
    }

    /// The same AI service as 问 AI. A cloud service also needs the reader's yes, because
    /// chatting sends the page.
    private func brain() -> Brain {
        guard let endpoint = aiSettings.endpoint, let model = aiSettings.settings?.model else {
            return .unavailable(tr("我还不能聊天哦。在「DD Reader › AI 设置」里配一个模型就好，本机的 Ollama 也可以。"))
        }
        if AIEndpoint.isLocal(endpoint) { return .ready(endpoint: endpoint, model: model, key: nil) }
        guard online.allows(.companion) else {
            return .unavailable(tr("要用云端模型和我聊天，先在「DD Reader › 联网功能」里打开「\(OnlineFeature.ai.title)」。"))
        }
        guard let key = try? keys.loadKey(account: AIEndpoint.keyAccount(for: endpoint)), !key.isEmpty else {
            return .unavailable(tr("云端服务还没有 API key，在「AI 设置」里填一下吧。"))
        }
        return .ready(endpoint: endpoint, model: model, key: key)
    }

    private func readingContext() -> CompanionContext {
        guard let pdfView, let document = pdfView.document, let page = pdfView.currentPage else {
            return CompanionContext(pageNumber: 0, pageCount: 0, pageText: "", selection: "")
        }
        let readable = reader?.hasTextLayer(page) != false
        return CompanionContext(pageNumber: document.index(for: page) + 1, pageCount: document.pageCount,
                                pageText: readable ? PageReading.of(page)?.plain ?? ScanText.cleaned(page.string ?? "") : "",
                                selection: ScanText.cleaned(pdfView.currentSelection?.string ?? ""),
                                recognized: reader?.scans.isRecognized(page) == true)
    }

    /// Answers the reader, or says something on her own when `nudge` is set.
    private func respond(userLine: String?, nudge: CompanionNudge?) {
        guard let panel = window else { return }
        pending?.cancel()
        pending = nil
        let persona = self.persona
        let context = readingContext()
        switch brain() {
        case let .unavailable(reason):
            if let nudge {
                say(nudge.offlineLine(persona: persona, page: context.pageNumber, language: language))
            } else {
                mood.troubledUntil = Date().addingTimeInterval(Self.troubleTime)
                say(reason, stays: userLine != nil)
            }
        case let .ready(endpoint, model, key):
            let messages = CompanionPrompt.messages(persona: persona, context: context, history: history,
                                                    userLine: userLine, nudge: nudge, local: AIEndpoint.isLocal(endpoint),
                                                    language: language, memories: memories(for: userLine, context: context))
            voice.warm(mode: voiceMode, language: language, model: selectedCharacter?.personaKey ?? "")
            // She only shows she is thinking when the reader asked her something.
            if userLine != nil { bubble.think(parent: panel) }
            let asked = Asked(userLine: userLine, nudge: nudge, persona: persona, pageIndex: context.pageNumber - 1,
                              fingerprint: reader?.currentFingerprint,
                              source: context.selection.isEmpty ? nil : reader?.currentSelectionSnapshot())
            let replies = chat.stream(messages, endpoint: endpoint, model: model, key: key)
            stopRequested = false
            pending = Task { [weak self] in
                var raw = ""
                var failure: (any Error)?
                do {
                    // Her words go into the balloon as they arrive.
                    for try await text in replies {
                        raw = text
                        guard let self, !Task.isCancelled else { break }
                        let shown = CompanionStreamText.visible(raw, persona: persona)
                        if !shown.isEmpty, let panel = self.window { self.bubble.stream(shown, parent: panel) }
                        // The balloon is full: no need to pay for the rest.
                        if CompanionStreamText.isFull(raw, persona: persona) { break }
                    }
                } catch {
                    failure = error
                }
                guard let self else { return }
                let stopped = self.stopRequested
                self.stopRequested = false
                // Cancelled because the reader opened the box or she said something else.
                if Task.isCancelled && !stopped { return }
                self.pending = nil
                let shown = CompanionStreamText.visible(raw, persona: persona)
                if stopped || (failure != nil && !shown.isEmpty) {
                    // Stopped, or the connection broke halfway: keep what she managed to say.
                    self.finish(.success(raw), asked: asked, streamed: true, stopped: true)
                } else if let failure {
                    self.finish(.failure(failure), asked: asked, streamed: false, stopped: false)
                } else {
                    self.finish(.success(raw), asked: asked, streamed: !shown.isEmpty, stopped: false)
                }
            }
        }
    }

    /// What a reply was an answer to, kept from the moment it was asked.
    private struct Asked {
        let userLine: String?
        let nudge: CompanionNudge?
        let persona: CompanionPersona
        let pageIndex: Int
        let fingerprint: String?
        let source: SelectionSnapshot?
    }

    /// The stop button: she ends where she is, and what she said stays up.
    private func stopReply() {
        guard pending != nil else { return }
        stopRequested = true
        pending?.cancel()
    }

    private func finish(_ result: Result<String, any Error>, asked: Asked, streamed: Bool, stopped: Bool) {
        let userLine = asked.userLine
        // An answer about another book does not wait on this one.
        let stays = userLine != nil && asked.fingerprint == reader?.currentFingerprint
        switch result {
        case let .success(raw):
            let line = CompanionStreamText.visible(raw, persona: asked.persona)
            guard !line.isEmpty else { return bubble.hide() }
            if let userLine { history.append(ChatTurn(role: .user, text: userLine)) }
            history.append(ChatTurn(role: .assistant, text: line))
            history = Array(history.suffix(CompanionPrompt.historyLimit * 2))
            initiative.spoke(at: Date())
            lastExchange = CompanionExchange(question: userLine, answer: line, speaker: asked.persona.shownName,
                                             documentFingerprint: asked.fingerprint, pageIndex: asked.pageIndex,
                                             source: asked.source, stopped: stopped, plainAnswer: asked.persona.plain(line))
            if asked.nudge?.isGreeting == true { playTapMotion(petCycle: .wave) }
            if stopped {
                // Stopped means quiet: no voice for the half line.
                takeExtras(verdict: false)
                answering = stays
                if let panel = window { bubble.say(line, parent: panel, typing: false, extras: extras, stays: stays) }
            } else {
                say(line, typed: !streamed, verdict: userLine.map { explainedAgain || CompanionLearning.isQuestion($0) } ?? false,
                    stays: stays)
            }
        case let .failure(error):
            if error is CancellationError { return }
            if userLine == nil {
                NSLog("Live2D companion: %@", String(describing: error))
                return
            }
            let message = (error as? AIError)?.message ?? AIError.malformed.message
            mood.troubledUntil = Date().addingTimeInterval(Self.troubleTime)
            say(tr("呜，我这边出错了：\(message)"), stays: stays)
        }
    }

    /// Shows the line in her balloon and, unless she is set to be silent, says it with the
    /// best voice that is running. The balloon waits for the voice so the two stay together.
    /// With `typed` false the line is already on screen (it streamed in), so it is not
    /// typed out again and the balloon does not go back to thinking while the voice renders.
    /// `verdict` puts 懂了 and 没懂 under it. `stays` is for answers to the reader: they are up until
    /// the reader puts them away.
    private func say(_ line: String, typed: Bool = true, verdict: Bool = false, stays: Bool = false) {
        guard let panel = window else { return }
        takeExtras(verdict: verdict)
        answering = stays
        voiceTask?.cancel()
        voiceTask = nil
        speaker.stop()
        let mode = voiceMode
        guard mode != .off else {
            bubble.say(line, parent: panel, typing: typed, extras: extras, stays: stays)
            return
        }
        let model = selectedCharacter?.personaKey ?? ""
        if typed, self.voice.waits(mode: mode, line: line, model: model, latin: language.latin), bubble.mode != .thinking {
            bubble.think(parent: panel)
        } else if !typed {
            bubble.say(line, parent: panel, typing: false, extras: extras, stays: stays)
        }
        let voice = self.voice
        let latin = language.latin
        voiceTask = Task { [weak self] in
            let rendition = await voice.render(line, model: model, mode: mode, latin: latin)
            guard !Task.isCancelled, let self, let panel = self.window else {
                if case let .parts(parts, _) = rendition { voice.stop(parts) }
                return
            }
            if case let .parts(parts, _) = rendition {
                // The rest is still being made: play each piece as it comes.
                let started = self.speaker.begin(parts.first)
                self.bubble.say(line, parent: panel, typing: typed, duration: parts.expected, extras: self.extras, stays: self.answering)
                do {
                    for try await part in parts.rest {
                        guard self.speaker.append(part, to: started) else { break }
                    }
                } catch {
                    NSLog("Companion voice ended early: %@", String(describing: error))
                }
                voice.stop(parts)
                self.speaker.end(started)
                // When cancelled, the task that took over is the one kept here.
                if !Task.isCancelled { self.voiceTask = nil }
                return
            }
            self.voiceTask = nil
            switch rendition {
            case let .audio(audio, _):
                self.speaker.play(audio)
                self.bubble.say(line, parent: panel, typing: typed, duration: audio.duration, extras: self.extras, stays: self.answering)
            case let .system(language, pitch, rate):
                if self.speaker.speak(line, language: language, pitch: pitch, rate: rate) {
                    self.bubble.say(line, parent: panel, typing: typed,
                                    duration: CompanionSpeaker.estimatedDuration(of: line, rate: rate), extras: self.extras, stays: self.answering)
                } else if self.missingVoiceNoted.insert(language).inserted {
                    // No macOS voice for this language: say why once, then stay quiet.
                    self.bubble.say(line + "\n\n" + CompanionSpeaker.missingVoiceMessage(language: language), parent: panel,
                                    typing: typed, extras: self.extras, stays: self.answering)
                } else {
                    self.bubble.say(line, parent: panel, typing: typed, extras: self.extras, stays: self.answering)
                }
            case .silent, .parts:
                self.bubble.say(line, parent: panel, typing: typed, extras: self.extras, stays: self.answering)
            }
        }
    }

    /// Every few seconds: is there something she would bring up now?
    private func checkInitiative() {
        guard isShown, characterReady, pending == nil, voiceTask == nil, !wantsListening, NSApp.isActive, let host, host.isVisible, !host.isMiniaturized else { return }
        let now = Date()
        if let anyInput = CGEventType(rawValue: ~0) {
            let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
            initiative.lastActivity = max(initiative.lastActivity, now.addingTimeInterval(-idle))
        }
        guard var nudge = initiative.nudge(at: now, busy: bubble.isBusy || speaker.isSpeaking) else { return }
        if nudge.isGreeting, !memory.paused, let back = earlierVisit()?.nudge(for: reader?.currentFingerprint, now: now) { nudge = back }
        initiative.said(nudge, at: now)
        respond(userLine: nil, nudge: nudge)
    }

    // MARK: Eye follow and stats

    private func startTimers() {
        followTimer?.invalidate()
        followTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updateMood()
                self?.followMouse()
                self?.glide()
            }
        }
        statsTimer?.invalidate()
        statsTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateStats() }
        }
        initiativeTimer?.invalidate()
        initiativeTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkInitiative() }
        }
    }

    /// How long a pet looks sorry after something went wrong.
    static let troubleTime: TimeInterval = 5

    /// Seldom enough not to pull the reader's eye off the page.
    private static func flourishTime(after now: Date) -> Date { now.addingTimeInterval(.random(in: 60...150)) }

    /// Keeps a pet's state in step with the chat, the voice and the reader.
    private func updateMood() {
        guard petActive, isShown else { return }
        let now = Date()
        if now.timeIntervalSince(quietCheckedAt) >= 1, let anyInput = CGEventType(rawValue: ~0) {
            quietCheckedAt = now
            mood.quiet = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
        }
        mood.listening = wantsListening
        mood.thinking = bubble.mode == .thinking
        mood.speaking = speaker.isSpeaking || pixelStage.isTalking || bubble.mode == .streaming
        mood.readsAlong = readingBox.state == .on
        pixelStage.settle(on: mood.cycle(at: now, hour: Calendar.current.component(.hour, from: now)))
        if now >= nextFlourish {
            nextFlourish = Self.flourishTime(after: now)
            pixelStage.flourish()
        }
    }

    private func followMouse() {
        guard characterReady, let window, window.isVisible else { return }
        let surface: NSView = pixelActive ? pixelStage : (webView ?? stage)
        let now = Date()
        let target: CGPoint
        if let attention, attention.until > now {
            target = attention.point
        } else if followBox.state == .on {
            attention = nil
            target = NSEvent.mouseLocation
        } else {
            look(at: .zero, force: false)
            return
        }
        let frame = window.convertToScreen(surface.convert(surface.bounds, to: nil))
        look(at: Self.lookDirection(mouse: target, stage: frame), force: false)
    }

    private func look(at point: CGPoint, force: Bool) {
        if pixelActive {
            pixelStage.face(towards: point.x)
            return
        }
        guard force || abs(point.x - lastLook.x) > 0.01 || abs(point.y - lastLook.y) > 0.01 else { return }
        lastLook = point
        call("ddr.look(\(String(format: "%.3f", point.x)), \(String(format: "%.3f", point.y)))")
    }

    /// Where the character should look, in -1…1 with y up, for a mouse at `mouse`
    /// when the stage covers `stage` on screen. The head sits about 72% up the stage.
    nonisolated static func lookDirection(mouse: CGPoint, stage: CGRect) -> CGPoint {
        guard stage.width > 0, stage.height > 0 else { return .zero }
        let head = CGPoint(x: stage.midX, y: stage.minY + stage.height * 0.72)
        let x = (mouse.x - head.x) / (stage.width * 1.5)
        let y = (mouse.y - head.y) / (stage.height * 0.8)
        return CGPoint(x: min(1, max(-1, x)), y: min(1, max(-1, y)))
    }

    private func updateStats() {
        guard !controls.isHidden else { return }
        if let lastError {
            statsLabel.textColor = Theme.statusRed
            statsLabel.stringValue = tr("出错：\(lastError)")
            return
        }
        statsLabel.textColor = Theme.textSecondary
        if pixelActive, case let .pixel(id)? = selectedCharacter {
            let own = Self.footprint(of: getpid()).map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .memory) } ?? "?"
            let builtIn = pixelCharacters.first { $0.id == id }?.isBuiltIn == true
            statsLabel.stringValue = tr("像素角色 · \(pixelStage.isPet ? tr("宠物") : tr("侧面角色")) · \(builtIn ? tr("自带的图") : tr("自己的图"))\n内存：本程序 \(own)")
            return
        }
        let model = models.first { $0.name == selectedCharacter?.personaKey }
        let size = ByteCountFormatter.string(fromByteCount: model?.bytes ?? 0, countStyle: .file)
        let own = Self.footprint(of: getpid()).map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .memory) } ?? "?"
        let web = webContentPID().flatMap(Self.footprint(of:)).map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .memory) } ?? "?"
        statsLabel.stringValue = tr("帧率 \(fps) · 加载 \(loadMs) ms · 贴图 \(textures) 张 · 模型 \(size)\n内存：本程序 \(own) · 网页进程 \(web)（显卡进程另算）")
    }

    /// Prototype measurement only: WebKit does not publish the page's process id.
    private func webContentPID() -> pid_t? {
        guard let webView, webView.responds(to: NSSelectorFromString("_webProcessIdentifier")) else { return nil }
        guard let pid = webView.value(forKey: "_webProcessIdentifier") as? Int, pid > 0 else { return nil }
        return pid_t(pid)
    }

    /// The same "Memory" figure Activity Monitor shows for a process of this user.
    nonisolated static func footprint(of pid: pid_t) -> UInt64? {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return result == 0 ? info.ri_phys_footprint : nil
    }

    // MARK: JavaScript

    private func call(_ script: String) {
        guard ready, let webView else { return }
        webView.evaluateJavaScript(script, completionHandler: nil)
    }

    /// A Swift string as a JavaScript string literal.
    nonisolated static func jsString(_ value: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [value]),
              let array = String(data: data, encoding: .utf8) else { return "\"\"" }
        return String(array.dropFirst().dropLast())
    }
}
