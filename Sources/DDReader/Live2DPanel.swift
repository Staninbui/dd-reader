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

/// Covers the character. Dragging moves the whole window, the scroll wheel resizes
/// it, a double-click plays a motion and a right-click opens the companion menu.
@MainActor
final class CompanionDragSurface: NSView {
    var onDoubleClick: (() -> Void)?
    var onScroll: ((CGFloat) -> Void)?
    var makeMenu: (() -> NSMenu?)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onDoubleClick?()
            return
        }
        window?.performDrag(with: event)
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

    let modelPopup = NSPopUpButton()
    let expressionPopup = NSPopUpButton()
    let motionPopup = NSPopUpButton()
    let lineField = NSTextField()
    let speakButton = NSButton(title: "说一句", target: nil, action: nil)
    let followBox = NSButton(checkboxWithTitle: "视线跟随鼠标", target: nil, action: nil)
    let readingBox = NSButton(checkboxWithTitle: "跟着阅读反应", target: nil, action: nil)
    let statsLabel = NSTextField(wrappingLabelWithString: "")
    let notice = NSTextField(wrappingLabelWithString: "")
    let dragSurface = CompanionDragSurface()
    private let stage = NSView()
    private let setupBox = NSVisualEffectView()
    private let controls = NSVisualEffectView()

    static let defaultSize = NSSize(width: 300, height: 450)
    static let heightRange: ClosedRange<CGFloat> = 240...900
    private static let dockKey = "live2d.dock"
    private static let heightKey = "live2d.height"
    private static let modelKey = "live2d.model"

    init(library: Live2DLibrary = Live2DLibrary(), host: NSWindow? = nil, pdfView: PDFView? = nil,
         defaults: UserDefaults = .standard) {
        self.library = library
        self.host = host
        self.pdfView = pdfView
        self.defaults = defaults
        let panel = CompanionPanel(contentRect: NSRect(origin: .zero, size: Self.defaultSize),
                                   styleMask: [.borderless, .nonactivatingPanel],
                                   backing: .buffered, defer: false)
        panel.title = "读书精灵"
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
            self?.call("ddr.mouth(\(String(format: "%.3f", level)))")
        }
        if let pdfView {
            NotificationCenter.default.addObserver(self, selector: #selector(pageTurned),
                                                   name: .PDFViewPageChanged, object: pdfView)
            NotificationCenter.default.addObserver(self, selector: #selector(selectionChanged),
                                                   name: .PDFViewSelectionChanged, object: pdfView)
        }
        if let host {
            NotificationCenter.default.addObserver(self, selector: #selector(hostResized),
                                                   name: NSWindow.didResizeNotification, object: host)
        }
    }

    required init?(coder: NSCoder) { fatalError("Programmatic window controller") }

    var isShown: Bool { window?.isVisible == true }

    /// Shows the character on the reading window without taking focus from the page.
    override func showWindow(_ sender: Any?) {
        guard let panel = window else { return }
        if let host, panel.parent == nil {
            host.addChildWindow(panel, ordered: .above)
        }
        place()
        panel.orderFront(nil)
        refresh()
        startTimers()
    }

    func hide() {
        speaker.stop()
        followTimer?.invalidate()
        followTimer = nil
        statsTimer?.invalidate()
        statsTimer = nil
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
        let value = defaults.double(forKey: Self.heightKey)
        return value > 0 ? min(Self.heightRange.upperBound, max(Self.heightRange.lowerBound, value)) : Self.defaultSize.height
    }

    /// The panel's frame for a reader at `host`, given where it is docked.
    nonisolated static func frame(host: CGRect, dock: CGPoint, height: CGFloat) -> CGRect {
        let size = CGSize(width: (height * 2 / 3).rounded(), height: height.rounded())
        return CGRect(x: host.maxX - dock.x - size.width, y: host.minY + dock.y, width: size.width, height: size.height)
    }

    nonisolated static func dock(host: CGRect, panel: CGRect) -> CGPoint {
        CGPoint(x: host.maxX - panel.maxX, y: panel.minY - host.minY)
    }

    private func place() {
        guard let panel = window else { return }
        placing = true
        defer { placing = false }
        let height = max(savedHeight, controls.isHidden ? 0 : 460)
        if let host {
            panel.setFrame(Self.frame(host: host.frame, dock: dock, height: height), display: true)
        } else {
            panel.setContentSize(NSSize(width: (height * 2 / 3).rounded(), height: height))
            panel.center()
        }
    }

    @objc private func hostResized() {
        if isShown { place() }
    }

    func windowDidMove(_ notification: Notification) {
        guard !placing, let host, let panel = window else { return }
        dock = Self.dock(host: host.frame, panel: panel.frame)
    }

    private func resize(by delta: CGFloat) {
        guard let panel = window else { return }
        let height = min(Self.heightRange.upperBound, max(Self.heightRange.lowerBound, panel.frame.height * exp(delta * 0.01)))
        defaults.set(Double(height), forKey: Self.heightKey)
        let size = CGSize(width: (height * 2 / 3).rounded(), height: height.rounded())
        placing = true
        panel.setFrame(CGRect(x: panel.frame.maxX - size.width, y: panel.frame.minY, width: size.width, height: size.height), display: true)
        placing = false
    }

    @objc private func resetPlacement() {
        defaults.removeObject(forKey: Self.dockKey)
        defaults.removeObject(forKey: Self.heightKey)
        place()
    }

    // MARK: Layout

    private func buildUI() {
        guard let content = window?.contentView else { return }
        for view in [stage, dragSurface, setupBox, controls] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        dragSurface.onDoubleClick = { [weak self] in self?.playTapMotion() }
        dragSurface.onScroll = { [weak self] delta in self?.resize(by: delta) }
        dragSurface.makeMenu = { [weak self] in self?.companionMenu() }
        for box in [setupBox, controls] {
            box.material = .hudWindow
            box.state = .active
            box.wantsLayer = true
            box.layer?.cornerRadius = 12
        }
        controls.isHidden = true

        notice.font = .systemFont(ofSize: 12)
        let openButton = NSButton(title: "打开 Live2D 文件夹", target: self, action: #selector(openFolder))
        let recheckButton = NSButton(title: "重新检查", target: self, action: #selector(recheck))
        let setupStack = NSStackView(views: [notice, NSStackView(views: [openButton, recheckButton])])
        setupStack.orientation = .vertical
        setupStack.alignment = .leading
        setupStack.spacing = 10
        setupStack.translatesAutoresizingMaskIntoConstraints = false
        setupBox.addSubview(setupStack)

        modelPopup.target = self
        modelPopup.action = #selector(pickModel)
        expressionPopup.target = self
        expressionPopup.action = #selector(pickExpression)
        motionPopup.target = self
        motionPopup.action = #selector(pickMotion)
        lineField.placeholderString = "让她说一句话，看口型"
        lineField.stringValue = "今天读到第几页啦？我陪你一起看。"
        lineField.target = self
        lineField.action = #selector(speakLine)
        speakButton.target = self
        speakButton.action = #selector(speakLine)
        speakButton.setContentHuggingPriority(.required, for: .horizontal)
        followBox.state = .on
        followBox.target = self
        followBox.action = #selector(toggleFollow)
        let collapse = NSButton(title: "收起", target: self, action: #selector(toggleControls))
        collapse.bezelStyle = .inline
        statsLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        statsLabel.textColor = .secondaryLabelColor

        func row(_ label: String, _ control: NSView) -> NSStackView {
            let title = NSTextField(labelWithString: label)
            title.textColor = .secondaryLabelColor
            title.setContentHuggingPriority(.required, for: .horizontal)
            return NSStackView(views: [title, control])
        }
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let toggles = NSStackView(views: [followBox, readingBox, spacer, collapse])
        let stack = NSStackView(views: [row("角色", modelPopup), row("表情", expressionPopup), row("动作", motionPopup),
                                        NSStackView(views: [lineField, speakButton]), toggles, statsLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        controls.addSubview(stack)
        for view in stack.arrangedSubviews {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        NSLayoutConstraint.activate([
            stage.topAnchor.constraint(equalTo: content.topAnchor),
            stage.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stage.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stage.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            dragSurface.topAnchor.constraint(equalTo: stage.topAnchor),
            dragSurface.leadingAnchor.constraint(equalTo: stage.leadingAnchor),
            dragSurface.trailingAnchor.constraint(equalTo: stage.trailingAnchor),
            dragSurface.bottomAnchor.constraint(equalTo: stage.bottomAnchor),

            setupBox.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 8),
            setupBox.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -8),
            setupBox.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -8),
            setupStack.topAnchor.constraint(equalTo: setupBox.topAnchor, constant: 12),
            setupStack.bottomAnchor.constraint(equalTo: setupBox.bottomAnchor, constant: -12),
            setupStack.leadingAnchor.constraint(equalTo: setupBox.leadingAnchor, constant: 12),
            setupStack.trailingAnchor.constraint(equalTo: setupBox.trailingAnchor, constant: -12),

            controls.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 8),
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
        let menu = NSMenu(title: "读书精灵")
        func add(_ title: String, _ action: Selector, on: Bool? = nil) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            if let on { item.state = on ? .on : .off }
        }
        add(controls.isHidden ? "显示控制栏" : "收起控制栏", #selector(toggleControls))
        add("视线跟随鼠标", #selector(toggleFollowFromMenu), on: followBox.state == .on)
        add("跟着阅读反应", #selector(toggleReadingFromMenu), on: readingBox.state == .on)
        if models.count > 1 {
            let item = menu.addItem(withTitle: "换角色", action: nil, keyEquivalent: "")
            let sub = NSMenu(title: "换角色")
            for model in models {
                let choice = sub.addItem(withTitle: model.name, action: #selector(pickModelFromMenu(_:)), keyEquivalent: "")
                choice.target = self
                choice.state = model.name == modelPopup.titleOfSelectedItem ? .on : .off
            }
            item.submenu = sub
        }
        menu.addItem(.separator())
        add("放回阅读窗口右下角", #selector(resetPlacement))
        add("隐藏精灵", #selector(hideFromMenu))
        return menu
    }

    // MARK: Install state

    /// Shows the character when the runtime and at least one model are on disk,
    /// and the setup steps otherwise.
    func refresh() {
        models = library.models()
        let missing = library.missingRuntime
        let installed = missing.isEmpty && !models.isEmpty
        setupBox.isHidden = installed
        if !installed {
            controls.isHidden = true
            var lines = ["还没装好 Live2D。",
                         "1. 到 Live2D 官网下载「Cubism SDK for Web」，在那里阅读并接受它的许可。",
                         "2. 解压后在终端运行：Scripts/setup-live2d.sh <SDK 文件夹>",
                         "3. 回到这里按「重新检查」。"]
            if !missing.isEmpty { lines.append("缺少：" + missing.joined(separator: "、")) }
            else if models.isEmpty { lines.append("没有找到模型（models 文件夹里应有 *.model3.json）。") }
            notice.stringValue = lines.joined(separator: "\n")
            return
        }
        let selected = modelPopup.titleOfSelectedItem ?? defaults.string(forKey: Self.modelKey)
        modelPopup.removeAllItems()
        modelPopup.addItems(withTitles: models.map(\.name))
        if let selected, models.contains(where: { $0.name == selected }) { modelPopup.selectItem(withTitle: selected) }
        if webView == nil { makeWebView() } else if ready { loadSelectedModel() }
    }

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
            lastError = message["message"] as? String ?? "未知错误"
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
        expressionPopup.addItem(withTitle: "默认")
        expressionPopup.addItems(withTitles: expressions)
        expressionPopup.isEnabled = !expressions.isEmpty
        motionPopup.removeAllItems()
        motionPopup.addItem(withTitle: "随机待机")
        for group in motions.keys.sorted() {
            for index in 0..<(motions[group] ?? 0) {
                let item = NSMenuItem(title: "\(group.isEmpty ? "动作" : group) \(index + 1)", action: nil, keyEquivalent: "")
                item.representedObject = [group, String(index)]
                motionPopup.menu?.addItem(item)
            }
        }
        motionPopup.isEnabled = !motions.isEmpty
    }

    // MARK: Actions

    @objc private func pickModel() { loadSelectedModel() }

    @objc private func pickModelFromMenu(_ sender: NSMenuItem) {
        modelPopup.selectItem(withTitle: sender.title)
        loadSelectedModel()
    }

    private func loadSelectedModel() {
        guard ready, let name = modelPopup.titleOfSelectedItem, let model = models.first(where: { $0.name == name }) else { return }
        defaults.set(name, forKey: Self.modelKey)
        speaker.stop()
        fps = 0
        loadMs = 0
        motionGroups = [:]
        call("ddr.load(\(Self.jsString(library.url(for: model))))")
        updateStats()
    }

    @objc private func pickExpression() {
        guard expressionPopup.indexOfSelectedItem > 0, let name = expressionPopup.titleOfSelectedItem else {
            loadSelectedModel()
            return
        }
        call("ddr.expression(\(Self.jsString(name)))")
    }

    @objc private func pickMotion() {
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

    private func playTapMotion() {
        guard let group = Self.reactionGroup(in: motionGroups), let count = motionGroups[group] else { return }
        lastReaction = Date()
        call("ddr.motion(\(Self.jsString(group)), \(Int.random(in: 0..<count)))")
    }

    @objc private func speakLine() {
        let text = lineField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        speaker.speak(text)
    }

    @objc private func toggleControls() {
        controls.isHidden.toggle()
        if !controls.isHidden {
            place()
            window?.makeKey()
            updateStats()
        } else {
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

    // MARK: Reacting to the reader

    @objc private func pageTurned() {
        guard isShown, readingBox.state == .on, let pdfView, let host else { return }
        let page = host.convertToScreen(pdfView.convert(pdfView.bounds, to: nil))
        attention = (CGPoint(x: page.midX, y: page.midY), Date().addingTimeInterval(1.5))
        if Date().timeIntervalSince(lastReaction) > 30 { playTapMotion() }
    }

    @objc private func selectionChanged() {
        guard isShown, readingBox.state == .on, let pdfView, let host,
              let selection = pdfView.currentSelection, let page = selection.pages.first else { return }
        let bounds = selection.bounds(for: page)
        guard !bounds.isEmpty else { return }
        let inView = pdfView.convert(bounds, from: page)
        let onScreen = host.convertToScreen(pdfView.convert(inView, to: nil))
        attention = (CGPoint(x: onScreen.midX, y: onScreen.midY), Date().addingTimeInterval(3))
    }

    // MARK: Eye follow and stats

    private func startTimers() {
        followTimer?.invalidate()
        followTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.followMouse() }
        }
        statsTimer?.invalidate()
        statsTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateStats() }
        }
    }

    private func followMouse() {
        guard ready, let window, let webView, window.isVisible else { return }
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
        let frame = window.convertToScreen(webView.convert(webView.bounds, to: nil))
        look(at: Self.lookDirection(mouse: target, stage: frame), force: false)
    }

    private func look(at point: CGPoint, force: Bool) {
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
            statsLabel.stringValue = "出错：\(lastError)"
            return
        }
        statsLabel.textColor = .secondaryLabelColor
        let model = models.first { $0.name == modelPopup.titleOfSelectedItem }
        let size = ByteCountFormatter.string(fromByteCount: model?.bytes ?? 0, countStyle: .file)
        let own = Self.footprint(of: getpid()).map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .memory) } ?? "?"
        let web = webContentPID().flatMap(Self.footprint(of:)).map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .memory) } ?? "?"
        statsLabel.stringValue = "帧率 \(fps) · 加载 \(loadMs) ms · 贴图 \(textures) 张 · 模型 \(size)\n内存：本程序 \(own) · 网页进程 \(web)（显卡进程另算）"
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
