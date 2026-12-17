import AppKit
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

/// Prototype only: a floating, see-through panel with one Live2D character, to try
/// lip sync, eye follow, expressions and motions with the official sample models,
/// and to read frame rate, memory and model size on a real Mac.
@MainActor
final class Live2DPanelController: NSWindowController, NSWindowDelegate {
    private let library: Live2DLibrary
    private let speaker = CompanionSpeaker()
    private var webView: WKWebView?
    private var models: [Live2DLibrary.Model] = []
    private var ready = false
    private var followTimer: Timer?
    private var statsTimer: Timer?
    private var lastLook = CGPoint(x: 2, y: 2)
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
    let statsLabel = NSTextField(wrappingLabelWithString: "")
    let notice = NSTextField(wrappingLabelWithString: "")
    private let stage = NSView()
    private let setupBox = NSVisualEffectView()
    private let controls = NSVisualEffectView()

    init(library: Live2DLibrary = Live2DLibrary()) {
        self.library = library
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 380, height: 640),
                            styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .utilityWindow],
                            backing: .buffered, defer: false)
        panel.title = "读书精灵 · Live2D 原型"
        panel.titlebarAppearsTransparent = true
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.minSize = NSSize(width: 300, height: 420)
        super.init(window: panel)
        panel.delegate = self
        buildUI()
        speaker.onLevel = { [weak self] level in
            self?.call("ddr.mouth(\(String(format: "%.3f", level)))")
        }
    }

    required init?(coder: NSCoder) { fatalError("Programmatic window controller") }

    override func showWindow(_ sender: Any?) {
        if window?.isVisible != true { window?.center() }
        super.showWindow(sender)
        refresh()
        startTimers()
    }

    func windowWillClose(_ notification: Notification) {
        speaker.stop()
        followTimer?.invalidate()
        followTimer = nil
        statsTimer?.invalidate()
        statsTimer = nil
    }

    // MARK: Layout

    private func buildUI() {
        guard let content = window?.contentView else { return }
        for view in [stage, setupBox, controls] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        setupBox.material = .hudWindow
        setupBox.state = .active
        setupBox.wantsLayer = true
        setupBox.layer?.cornerRadius = 12
        controls.material = .hudWindow
        controls.state = .active
        controls.wantsLayer = true
        controls.layer?.cornerRadius = 12

        notice.font = .systemFont(ofSize: 13)
        let openButton = NSButton(title: "打开 Live2D 文件夹", target: self, action: #selector(openFolder))
        let recheckButton = NSButton(title: "重新检查", target: self, action: #selector(recheck))
        let setupButtons = NSStackView(views: [openButton, recheckButton])
        let setupStack = NSStackView(views: [notice, setupButtons])
        setupStack.orientation = .vertical
        setupStack.alignment = .leading
        setupStack.spacing = 12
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
        followBox.state = .on
        followBox.target = self
        followBox.action = #selector(toggleFollow)
        statsLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        statsLabel.textColor = .secondaryLabelColor

        func row(_ label: String, _ control: NSView) -> NSStackView {
            let title = NSTextField(labelWithString: label)
            title.textColor = .secondaryLabelColor
            title.setContentHuggingPriority(.required, for: .horizontal)
            return NSStackView(views: [title, control])
        }
        let speakRow = NSStackView(views: [lineField, speakButton])
        speakButton.setContentHuggingPriority(.required, for: .horizontal)
        let stack = NSStackView(views: [row("角色", modelPopup), row("表情", expressionPopup), row("动作", motionPopup),
                                        speakRow, followBox, statsLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        controls.addSubview(stack)
        for view in stack.arrangedSubviews where view !== followBox {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        NSLayoutConstraint.activate([
            stage.topAnchor.constraint(equalTo: content.topAnchor),
            stage.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stage.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stage.bottomAnchor.constraint(equalTo: controls.topAnchor, constant: -6),

            setupBox.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 10),
            setupBox.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -10),
            setupBox.centerYAnchor.constraint(equalTo: stage.centerYAnchor),
            setupStack.topAnchor.constraint(equalTo: setupBox.topAnchor, constant: 14),
            setupStack.bottomAnchor.constraint(equalTo: setupBox.bottomAnchor, constant: -14),
            setupStack.leadingAnchor.constraint(equalTo: setupBox.leadingAnchor, constant: 14),
            setupStack.trailingAnchor.constraint(equalTo: setupBox.trailingAnchor, constant: -14),

            controls.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 10),
            controls.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -10),
            controls.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -10),
            stack.topAnchor.constraint(equalTo: controls.topAnchor, constant: 10),
            stack.bottomAnchor.constraint(equalTo: controls.bottomAnchor, constant: -10),
            stack.leadingAnchor.constraint(equalTo: controls.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: controls.trailingAnchor, constant: -12)
        ])
    }

    // MARK: Install state

    /// Shows the character when the runtime and at least one model are on disk,
    /// and the setup steps otherwise.
    func refresh() {
        models = library.models()
        let missing = library.missingRuntime
        let installed = missing.isEmpty && !models.isEmpty
        setupBox.isHidden = installed
        controls.isHidden = !installed
        if !installed {
            var lines = ["还没装好 Live2D。",
                         "1. 到 Live2D 官网下载「Cubism SDK for Web」，在那里阅读并接受它的许可。",
                         "2. 解压后在终端运行：",
                         "    Scripts/setup-live2d.sh <SDK 文件夹>",
                         "3. 回到这里按「重新检查」。"]
            if !missing.isEmpty { lines.append("缺少：" + missing.joined(separator: "、")) }
            else if models.isEmpty { lines.append("没有找到模型（models 文件夹里应有 *.model3.json）。") }
            notice.stringValue = lines.joined(separator: "\n")
            return
        }
        let selected = modelPopup.titleOfSelectedItem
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
            fill(expressions: message["expressions"] as? [String] ?? [],
                 motions: message["motions"] as? [String: Int] ?? [:])
        case "fps":
            fps = message["value"] as? Int ?? 0
        case "error":
            lastError = message["message"] as? String ?? "未知错误"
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

    private func loadSelectedModel() {
        guard ready, let name = modelPopup.titleOfSelectedItem, let model = models.first(where: { $0.name == name }) else { return }
        speaker.stop()
        fps = 0
        loadMs = 0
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

    @objc private func speakLine() {
        let text = lineField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        speaker.speak(text)
    }

    @objc private func toggleFollow() {
        if followBox.state == .off { look(at: .zero, force: true) }
    }

    @objc private func openFolder() {
        try? FileManager.default.createDirectory(at: library.root, withIntermediateDirectories: true)
        NSWorkspace.shared.open(library.root)
    }

    @objc private func recheck() { refresh() }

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
        guard followBox.state == .on, ready, let window, let webView, window.isVisible else { return }
        let frame = window.convertToScreen(webView.convert(webView.bounds, to: nil))
        let target = Self.lookDirection(mouse: NSEvent.mouseLocation, stage: frame)
        look(at: target, force: false)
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
        statsLabel.stringValue = "帧率 \(fps) · 加载 \(loadMs) ms · 贴图 \(textures) 张 · 模型 \(size)\n内存：本程序 \(own) · 网页进程 \(web)（显卡进程另算，见活动监视器）"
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
