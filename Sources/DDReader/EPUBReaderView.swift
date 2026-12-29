import AppKit
import WebKit

@MainActor
private final class EPUBSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "ddepub"
    weak var session: EPUBSession?

    init(session: EPUBSession) {
        self.session = session
    }

    static func chapterURL(for book: EPUBBook, chapter: EPUBChapter) -> URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = book.id.uuidString.lowercased()
        components.path = "/" + chapter.archivePath
        return components.url
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url else {
            task.didFailWithError(URLError(.badURL))
            return
        }
        guard let session,
              session.hasOpenBook,
              url.scheme?.lowercased() == Self.scheme,
              url.host?.lowercased() == session.book.id.uuidString.lowercased(),
              let archive = session.book.archive else {
            respond404(to: task, url: url)
            return
        }

        let rawPath = url.path(percentEncoded: false)
        let stripped = rawPath.hasPrefix("/") ? String(rawPath.dropFirst()) : rawPath
        guard let normalized = EPUBArchive.normalizePath(stripped),
              let entry = archive.entry(for: normalized),
              let rawData = try? archive.readData(for: entry) else {
            respond404(to: task, url: url)
            return
        }

        let ext = (entry.name as NSString).pathExtension.lowercased()
        let outData: Data
        let mimeType: String

        switch ext {
        case "xhtml", "html", "htm":
            let text = String(data: rawData, encoding: .utf8) ?? String(decoding: rawData, as: UTF8.self)
            let sanitized = EPUBSanitizer.sanitizeHTML(text)
            outData = Data(sanitized.html.utf8)
            mimeType = "text/html; charset=utf-8"
        case "css":
            let text = String(data: rawData, encoding: .utf8) ?? String(decoding: rawData, as: UTF8.self)
            let sanitized = EPUBSanitizer.sanitizeCSS(text)
            outData = Data(sanitized.css.utf8)
            mimeType = "text/css; charset=utf-8"
        case "svg":
            outData = rawData
            mimeType = "image/svg+xml"
        case "png":
            outData = rawData
            mimeType = "image/png"
        case "jpg", "jpeg":
            outData = rawData
            mimeType = "image/jpeg"
        case "gif":
            outData = rawData
            mimeType = "image/gif"
        case "webp":
            outData = rawData
            mimeType = "image/webp"
        case "woff2":
            outData = rawData
            mimeType = "font/woff2"
        case "woff":
            outData = rawData
            mimeType = "font/woff"
        case "ttf":
            outData = rawData
            mimeType = "font/ttf"
        case "otf":
            outData = rawData
            mimeType = "font/otf"
        default:
            outData = rawData
            mimeType = "application/octet-stream"
        }

        let headers = [
            "Content-Type": mimeType,
            "Content-Length": String(outData.count),
            "Cache-Control": "no-store"
        ]
        if let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers) {
            task.didReceive(response)
        }
        task.didReceive(outData)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}

    private func respond404(to task: any WKURLSchemeTask, url: URL) {
        if let missing = HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: ["Cache-Control": "no-store"]) {
            task.didReceive(missing)
        }
        task.didReceive(Data())
        task.didFinish()
    }
}

@MainActor
private final class EPUBWebView: WKWebView {
    var onDropURL: ((URL) -> Void)?

    override init(frame: CGRect, configuration: WKWebViewConfiguration) {
        super.init(frame: frame, configuration: configuration)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    private func droppedFiles(_ sender: NSDraggingInfo) -> [URL] {
        sender.draggingPasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] ?? []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let urls = droppedFiles(sender)
        guard urls.count == 1, let first = urls.first else { return [] }
        let ext = first.pathExtension.lowercased()
        return (ext == "pdf" || ext == "epub") ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = droppedFiles(sender)
        guard urls.count == 1, let first = urls.first else { return false }
        let ext = first.pathExtension.lowercased()
        guard ext == "pdf" || ext == "epub" else { return false }
        onDropURL?(first)
        return true
    }
}

@MainActor
final class EPUBReaderView: NSView, WKNavigationDelegate {
    static let hostWorld = WKContentWorld.world(name: "dd-epub-host")
    private static let contentRulesJSON = """
    [
      {"trigger": {"url-filter": "^http://"}, "action": {"type": "block"}},
      {"trigger": {"url-filter": "^https://"}, "action": {"type": "block"}},
      {"trigger": {"url-filter": "^ws://"}, "action": {"type": "block"}},
      {"trigger": {"url-filter": "^wss://"}, "action": {"type": "block"}},
      {"trigger": {"url-filter": "^ftp://"}, "action": {"type": "block"}}
    ]
    """

    let session: EPUBSession
    let webView: WKWebView
    var onDropURL: ((URL) -> Void)? {
        didSet { (webView as? EPUBWebView)?.onDropURL = onDropURL }
    }
    private(set) var blockedExternalRequestCount = 0

    private let schemeHandler: EPUBSchemeHandler
    private var compiledRuleList: WKContentRuleList?
    private var ruleListAdded = false
    private var loadGeneration = 0
    private var loadedChapterKey: String?
    private var trackingArea: NSTrackingArea?
    private var hoverTask: Task<Void, Never>?

    private let topBar = SurfaceView(fill: Theme.chrome)
    private let topDivider = SurfaceView(fill: Theme.divider)
    private let bottomBar = SurfaceView(fill: Theme.chrome)
    private let bottomDivider = SurfaceView(fill: Theme.divider)

    private let prevButton = IconButton(symbol: "chevron.left", label: tr("上一章"))
    private let chapterPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let chapterStatusLabel = NSTextField(labelWithString: "")
    private let nextButton = IconButton(symbol: "chevron.right", label: tr("下一章"))
    private let decreaseFontButton = NSButton(title: "A-", target: nil, action: nil)
    private let fontSizeLabel = NSTextField(labelWithString: "")
    private let increaseFontButton = NSButton(title: "A+", target: nil, action: nil)

    private let wordLabel = NSTextField(labelWithString: tr("把鼠标移到正文上查看取词与整句"))
    private let sentenceLabel = NSTextField(labelWithString: "")

    init(session: EPUBSession) {
        self.session = session
        self.schemeHandler = EPUBSchemeHandler(session: session)

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.setURLSchemeHandler(schemeHandler, forURLScheme: EPUBSchemeHandler.scheme)

        let wv = EPUBWebView(frame: .zero, configuration: config)
        self.webView = wv

        super.init(frame: .zero)
        wantsLayer = true
        registerForDraggedTypes([.fileURL])

        wv.navigationDelegate = self
        wv.setValue(false, forKey: "drawsBackground")

        setupUI()
        bindSession()
        updateControls()

        if session.hasOpenBook {
            loadCurrentChapter()
        }
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    // MARK: - Setup & Layout

    private func setupUI() {
        prevButton.target = self
        prevButton.action = #selector(previousChapterClicked)
        prevButton.toolTip = tr("上一章")

        nextButton.target = self
        nextButton.action = #selector(nextChapterClicked)
        nextButton.toolTip = tr("下一章")

        chapterPopup.controlSize = .small
        chapterPopup.font = .systemFont(ofSize: 12)
        chapterPopup.target = self
        chapterPopup.action = #selector(chapterPicked)
        chapterPopup.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        chapterStatusLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        chapterStatusLabel.textColor = Theme.textSecondary

        decreaseFontButton.bezelStyle = .rounded
        decreaseFontButton.controlSize = .small
        decreaseFontButton.font = .systemFont(ofSize: 11.5, weight: .medium)
        decreaseFontButton.toolTip = tr("减小字号")
        decreaseFontButton.setAccessibilityLabel(tr("减小字号"))
        decreaseFontButton.target = self
        decreaseFontButton.action = #selector(decreaseFontClicked)

        fontSizeLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        fontSizeLabel.textColor = Theme.textSecondary
        fontSizeLabel.alignment = .center

        increaseFontButton.bezelStyle = .rounded
        increaseFontButton.controlSize = .small
        increaseFontButton.font = .systemFont(ofSize: 11.5, weight: .medium)
        increaseFontButton.toolTip = tr("增大字号")
        increaseFontButton.setAccessibilityLabel(tr("增大字号"))
        increaseFontButton.target = self
        increaseFontButton.action = #selector(increaseFontClicked)

        let leftStack = NSStackView(views: [prevButton, chapterPopup, nextButton, chapterStatusLabel])
        leftStack.orientation = .horizontal
        leftStack.alignment = .centerY
        leftStack.spacing = 6

        let rightStack = NSStackView(views: [decreaseFontButton, fontSizeLabel, increaseFontButton])
        rightStack.orientation = .horizontal
        rightStack.alignment = .centerY
        rightStack.spacing = 6

        for view in [leftStack, rightStack, topDivider] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            topBar.addSubview(view)
        }

        wordLabel.font = .systemFont(ofSize: 12, weight: .medium)
        wordLabel.lineBreakMode = .byTruncatingTail
        wordLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        sentenceLabel.font = .systemFont(ofSize: 11.5)
        sentenceLabel.textColor = Theme.textSecondary
        sentenceLabel.lineBreakMode = .byTruncatingTail
        sentenceLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let readoutStack = NSStackView(views: [wordLabel, sentenceLabel])
        readoutStack.orientation = .vertical
        readoutStack.alignment = .leading
        readoutStack.spacing = 2
        readoutStack.translatesAutoresizingMaskIntoConstraints = false
        bottomDivider.translatesAutoresizingMaskIntoConstraints = false
        bottomBar.addSubview(bottomDivider)
        bottomBar.addSubview(readoutStack)

        for view in [topBar, webView, bottomBar] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }

        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: topAnchor),
            topBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: trailingAnchor),
            topBar.heightAnchor.constraint(equalToConstant: 38),

            topDivider.leadingAnchor.constraint(equalTo: topBar.leadingAnchor),
            topDivider.trailingAnchor.constraint(equalTo: topBar.trailingAnchor),
            topDivider.bottomAnchor.constraint(equalTo: topBar.bottomAnchor),
            topDivider.heightAnchor.constraint(equalToConstant: 1),

            leftStack.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 12),
            leftStack.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            leftStack.trailingAnchor.constraint(lessThanOrEqualTo: rightStack.leadingAnchor, constant: -12),
            chapterPopup.widthAnchor.constraint(lessThanOrEqualToConstant: 260),

            rightStack.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -12),
            rightStack.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),

            webView.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: bottomBar.topAnchor),

            bottomBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            bottomBar.trailingAnchor.constraint(equalTo: trailingAnchor),
            bottomBar.bottomAnchor.constraint(equalTo: bottomAnchor),
            bottomBar.heightAnchor.constraint(equalToConstant: 46),

            bottomDivider.leadingAnchor.constraint(equalTo: bottomBar.leadingAnchor),
            bottomDivider.trailingAnchor.constraint(equalTo: bottomBar.trailingAnchor),
            bottomDivider.topAnchor.constraint(equalTo: bottomBar.topAnchor),
            bottomDivider.heightAnchor.constraint(equalToConstant: 1),

            readoutStack.leadingAnchor.constraint(equalTo: bottomBar.leadingAnchor, constant: 14),
            readoutStack.trailingAnchor.constraint(equalTo: bottomBar.trailingAnchor, constant: -14),
            readoutStack.centerYAnchor.constraint(equalTo: bottomBar.centerYAnchor)
        ])
    }

    private func bindSession() {
        session.onChapterChange = { [weak self] in
            guard let self else { return }
            self.updateControls()
            self.loadCurrentChapter()
        }
        session.onFontSizeChange = { [weak self] in
            guard let self else { return }
            self.updateControls()
            self.applyFontSize()
        }
    }

    private func updateControls() {
        prevButton.isEnabled = session.canGoPrevious
        nextButton.isEnabled = session.canGoNext
        decreaseFontButton.isEnabled = session.hasOpenBook && session.fontSize > EPUBSession.minFontSize
        increaseFontButton.isEnabled = session.hasOpenBook && session.fontSize < EPUBSession.maxFontSize
        fontSizeLabel.stringValue = tr("字号 \(Int(session.fontSize)) pt")

        let chapters = session.chapters
        if chapters.isEmpty {
            chapterPopup.removeAllItems()
            chapterPopup.isEnabled = false
            chapterStatusLabel.stringValue = ""
        } else {
            chapterPopup.isEnabled = true
            let titles = chapters.map(\.title)
            if chapterPopup.itemTitles != titles {
                chapterPopup.removeAllItems()
                for (index, title) in titles.enumerated() {
                    let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                    item.tag = index
                    chapterPopup.menu?.addItem(item)
                }
            }
            if chapterPopup.indexOfSelectedItem != session.chapterIndex,
               session.chapterIndex < chapterPopup.numberOfItems {
                chapterPopup.selectItem(at: session.chapterIndex)
            }
            chapterStatusLabel.stringValue = tr("第 \(session.chapterIndex + 1) / \(chapters.count) 章")
        }
    }

    // MARK: - Actions

    @objc private func previousChapterClicked() { session.previousChapter() }
    @objc private func nextChapterClicked() { session.nextChapter() }
    @objc private func decreaseFontClicked() { session.decreaseFontSize() }
    @objc private func increaseFontClicked() { session.increaseFontSize() }
    @objc private func chapterPicked() {
        let index = chapterPopup.indexOfSelectedItem
        if index >= 0 {
            session.goToChapter(index)
        }
    }

    // MARK: - Loading & Security Isolation

    func loadCurrentChapter() {
        guard session.hasOpenBook, let chapter = session.currentChapter else { return }
        let key = "\(session.book.id.uuidString):\(chapter.spineIndex):\(chapter.archivePath)"
        if key == loadedChapterKey, let fragment = session.pendingFragment {
            scrollToFragment(fragment)
            session.clearPendingFragment()
            return
        }
        guard let chapterURL = EPUBSchemeHandler.chapterURL(for: session.book, chapter: chapter) else { return }

        loadGeneration += 1
        let generation = loadGeneration
        loadedChapterKey = key
        updateReadout(nil)

        Task { [weak self] in
            guard let self else { return }
            await self.ensureContentRuleListInstalled()
            guard self.loadGeneration == generation else { return }
            self.webView.load(URLRequest(url: chapterURL))
        }
    }

    private func ensureContentRuleListInstalled() async {
        if let compiledRuleList {
            if !ruleListAdded {
                webView.configuration.userContentController.add(compiledRuleList)
                ruleListAdded = true
            }
            return
        }
        guard let store = WKContentRuleListStore.default() else { return }
        let identifier = "DDReader.EPUB.BlockExternalNetwork"
        let compiled: WKContentRuleList? = await withCheckedContinuation { continuation in
            store.compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: Self.contentRulesJSON) { list, _ in
                continuation.resume(returning: list)
            }
        }
        if let compiled {
            self.compiledRuleList = compiled
            if !ruleListAdded {
                webView.configuration.userContentController.add(compiled)
                ruleListAdded = true
            }
        }
    }

    // MARK: - WKNavigationDelegate

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }

        let scheme = url.scheme?.lowercased() ?? ""
        if url.absoluteString == "about:blank" {
            decisionHandler(.allow)
            return
        }

        let isSameBook = scheme == EPUBSchemeHandler.scheme
            && session.hasOpenBook
            && url.host?.lowercased() == session.book.id.uuidString.lowercased()

        if navigationAction.navigationType == .linkActivated {
            if isSameBook {
                let rawPath = url.path(percentEncoded: false)
                let stripped = rawPath.hasPrefix("/") ? String(rawPath.dropFirst()) : rawPath
                if let normalized = EPUBArchive.normalizePath(stripped),
                   let targetIndex = session.book.chapterIndex(forArchivePath: normalized) {
                    session.goToChapter(targetIndex, fragment: url.fragment)
                }
            } else {
                blockedExternalRequestCount += 1
            }
            decisionHandler(.cancel)
            return
        }

        if isSameBook {
            decisionHandler(.allow)
            return
        }

        if ["http", "https", "ws", "wss", "ftp", "file"].contains(scheme) {
            blockedExternalRequestCount += 1
        }
        decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        applyFontSize()
        if let fragment = session.pendingFragment {
            scrollToFragment(fragment)
            session.clearPendingFragment()
        }
    }

    private func applyFontSize() {
        let px = Int(session.fontSize.rounded())
        Task { [weak self] in
            guard let self else { return }
            _ = try? await self.webView.callAsyncJavaScript(
                """
                let style = document.getElementById('dd-epub-font-size');
                if (!style) {
                  style = document.createElement('style');
                  style.id = 'dd-epub-font-size';
                  (document.head || document.documentElement).appendChild(style);
                }
                style.textContent = `html { font-size: ${px}px !important; } body { font-size: 1rem; line-height: 1.65; }`;
                """,
                arguments: ["px": px],
                in: nil,
                contentWorld: Self.hostWorld
            )
        }
    }

    private func scrollToFragment(_ fragment: String) {
        Task { [weak self] in
            guard let self else { return }
            _ = try? await self.webView.callAsyncJavaScript(
                """
                const el = document.getElementById(frag) || document.getElementsByName(frag)[0];
                if (el) { el.scrollIntoView({ block: 'start' }); }
                """,
                arguments: ["frag": fragment],
                in: nil,
                contentWorld: Self.hostWorld
            )
        }
    }

    // MARK: - Cursor Hit-Testing & Hover Readout

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        hoverTask?.cancel()
        hoverTask = Task { [weak self] in
            guard let self else { return }
            let hit = await self.inspectWordAndSentence(at: point)
            guard !Task.isCancelled else { return }
            self.updateReadout(hit)
        }
    }

    override func mouseExited(with event: NSEvent) {
        hoverTask?.cancel()
        updateReadout(nil)
    }

    private func updateReadout(_ hit: EPUBCursorHit?) {
        if let hit {
            wordLabel.stringValue = tr("鼠标下的词：\(hit.word)")
            sentenceLabel.stringValue = tr("所在句子：\(hit.sentence)")
            sentenceLabel.isHidden = false
        } else {
            wordLabel.stringValue = tr("把鼠标移到正文上查看取词与整句")
            sentenceLabel.stringValue = ""
            sentenceLabel.isHidden = true
        }
    }

    func inspectWordAndSentence(at pointInView: NSPoint) async -> EPUBCursorHit? {
        guard session.hasOpenBook else { return nil }
        let pointInWeb = webView.convert(pointInView, from: self)
        guard webView.bounds.contains(pointInWeb) else { return nil }

        let cssX = Double(pointInWeb.x)
        let cssY = Double(webView.isFlipped ? pointInWeb.y : (webView.bounds.height - pointInWeb.y))

        let js = """
        const range = document.caretRangeFromPoint(x, y);
        if (!range || !range.startContainer || range.startContainer.nodeType !== 3) return null;
        const node = range.startContainer;
        let ancestor = node.parentElement;
        while (ancestor && ancestor !== document.body) {
          const tag = ancestor.tagName ? ancestor.tagName.toUpperCase() : '';
          if (tag === 'RT' || tag === 'RP' || tag === 'SCRIPT' || tag === 'STYLE') return null;
          ancestor = ancestor.parentElement;
        }

        const text = node.data || '';
        if (text.length === 0) return null;
        const offset = range.startOffset;

        function isHighSurrogate(c) { return c >= 0xD800 && c <= 0xDBFF; }
        function isLowSurrogate(c) { return c >= 0xDC00 && c <= 0xDFFF; }
        function rectContains(r, px, py) {
          return px >= r.left - 0.5 && px <= r.right + 0.5 && py >= r.top - 0.5 && py <= r.bottom + 0.5;
        }
        function testCharSpan(start, end) {
          if (start < 0 || end > text.length || start >= end) return null;
          const r = document.createRange();
          r.setStart(node, start);
          r.setEnd(node, end);
          const rects = r.getClientRects();
          for (let i = 0; i < rects.length; i++) {
            const rect = rects[i];
            if (rect.width > 0 && rect.height > 0 && rectContains(rect, x, y)) {
              return { start, rect: { x: rect.left, y: rect.top, width: rect.width, height: rect.height } };
            }
          }
          return null;
        }

        let chosen = null;
        if (offset < text.length) {
          const end = (isHighSurrogate(text.charCodeAt(offset)) && offset + 1 < text.length) ? offset + 2 : offset + 1;
          chosen = testCharSpan(offset, end);
        }
        if (!chosen && offset > 0) {
          const start = (offset >= 2 && isLowSurrogate(text.charCodeAt(offset - 1))) ? offset - 2 : offset - 1;
          chosen = testCharSpan(start, offset);
        }
        if (!chosen) return null;

        const preferredBlocks = new Set(['P', 'H1', 'H2', 'H3', 'H4', 'H5', 'H6', 'LI', 'BLOCKQUOTE', 'PRE', 'TD', 'TH', 'DT', 'DD', 'FIGCAPTION']);
        const containerBlocks = new Set(['DIV', 'SECTION', 'ARTICLE', 'MAIN', 'ASIDE', 'HEADER', 'FOOTER']);
        let block = node.parentElement;
        let fallbackBlock = null;
        while (block && block !== document.body && block !== document.documentElement) {
          const tag = block.tagName ? block.tagName.toUpperCase() : '';
          if (preferredBlocks.has(tag)) break;
          if (!fallbackBlock && containerBlocks.has(tag)) fallbackBlock = block;
          block = block.parentElement;
        }
        if (!block || block === document.body || block === document.documentElement) {
          block = fallbackBlock || document.body;
        }
        if (!block) return null;

        const allBlocks = document.body ? Array.from(document.body.querySelectorAll('p,h1,h2,h3,h4,h5,h6,li,blockquote,pre,td,th,dt,dd,figcaption')) : [];
        const blockIndex = Math.max(0, allBlocks.indexOf(block));

        const walker = document.createTreeWalker(block, NodeFilter.SHOW_TEXT, {
          acceptNode(n) {
            let cur = n.parentElement;
            while (cur && cur !== block) {
              const t = cur.tagName ? cur.tagName.toUpperCase() : '';
              if (t === 'RT' || t === 'RP' || t === 'SCRIPT' || t === 'STYLE') {
                return NodeFilter.FILTER_REJECT;
              }
              cur = cur.parentElement;
            }
            return NodeFilter.FILTER_ACCEPT;
          }
        });

        let out = '';
        let pendingSpace = false;
        let mappedOffset = -1;
        let curNode;
        while ((curNode = walker.nextNode())) {
          const s = curNode.data || '';
          let isPre = false;
          let el = curNode.parentElement;
          while (el && el !== block.parentElement) {
            const tag = el.tagName ? el.tagName.toUpperCase() : '';
            const ws = getComputedStyle(el).whiteSpace;
            if (tag === 'PRE' || ws === 'pre' || ws === 'pre-wrap') { isPre = true; break; }
            el = el.parentElement;
          }
          for (let i = 0; i < s.length; i++) {
            const ch = s[i];
            const isTarget = (curNode === node && i === chosen.start);
            if (!isPre && (ch === ' ' || ch === '\\t' || ch === '\\n' || ch === '\\r' || ch === '\\f')) {
              if (out.length > 0) pendingSpace = true;
              if (isTarget) mappedOffset = out.length;
            } else {
              if (pendingSpace) {
                out += ' ';
                pendingSpace = false;
              }
              if (isTarget) mappedOffset = out.length;
              out += ch;
            }
          }
        }
        if (mappedOffset < 0 || out.length === 0) return null;
        return {
          blockText: out,
          offsetInBlock: mappedOffset,
          blockIndex: blockIndex,
          rect: chosen.rect
        };
        """

        guard let raw = try? await webView.callAsyncJavaScript(
            js,
            arguments: ["x": cssX, "y": cssY],
            in: nil,
            contentWorld: Self.hostWorld
        ) as? [String: Any],
              let blockText = raw["blockText"] as? String,
              let offsetInBlock = (raw["offsetInBlock"] as? NSNumber)?.intValue,
              let blockIndex = (raw["blockIndex"] as? NSNumber)?.intValue,
              let rectDict = raw["rect"] as? [String: Any] else {
            return nil
        }

        guard let extracted = EPUBTextExtractor.extract(
            atUTF16Offset: offsetInBlock,
            in: blockText,
            languageHint: session.languageHint
        ) else {
            return nil
        }

        let rx = CGFloat((rectDict["x"] as? NSNumber)?.doubleValue ?? 0)
        let ryCSS = CGFloat((rectDict["y"] as? NSNumber)?.doubleValue ?? 0)
        let rw = CGFloat((rectDict["width"] as? NSNumber)?.doubleValue ?? 0)
        let rh = CGFloat((rectDict["height"] as? NSNumber)?.doubleValue ?? 0)
        let ryWeb = webView.isFlipped ? ryCSS : (webView.bounds.height - ryCSS - rh)
        let rectInView = convert(CGRect(x: rx, y: ryWeb, width: rw, height: rh), from: webView)

        return EPUBCursorHit(
            word: extracted.word,
            sentence: extracted.sentence,
            chapterIndex: session.chapterIndex,
            blockIndex: blockIndex,
            wordRangeInBlock: extracted.wordRange,
            sentenceRangeInBlock: extracted.sentenceRange,
            boundingRectInView: rectInView
        )
    }

    // MARK: - Test Seams

    func renderedChapterText() async -> String? {
        try? await webView.evaluateJavaScript(
            "document.body ? document.body.innerText : ''",
            in: nil,
            contentWorld: Self.hostWorld
        ) as? String
    }

    func computedRootFontSizePx() async -> Double? {
        try? await webView.evaluateJavaScript(
            "parseFloat(getComputedStyle(document.documentElement).fontSize)",
            in: nil,
            contentWorld: Self.hostWorld
        ) as? Double
    }

    func pointInView(forFirstOccurrenceOf substring: String) async -> NSPoint? {
        guard !substring.isEmpty else { return nil }
        let js = """
        if (!document.body) return null;
        const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT, {
          acceptNode(n) {
            let cur = n.parentElement;
            while (cur) {
              const t = cur.tagName ? cur.tagName.toUpperCase() : '';
              if (t === 'SCRIPT' || t === 'STYLE') return NodeFilter.FILTER_REJECT;
              cur = cur.parentElement;
            }
            return NodeFilter.FILTER_ACCEPT;
          }
        });
        let node;
        while ((node = walker.nextNode())) {
          const text = node.data || '';
          const idx = text.indexOf(needle);
          if (idx >= 0) {
            const r = document.createRange();
            r.setStart(node, idx);
            r.setEnd(node, idx + needle.length);
            let rects = r.getClientRects();
            if (rects.length === 0) continue;
            let rect = rects[0];
            if (rect.top < 0 || rect.bottom > window.innerHeight) {
              if (node.parentElement) node.parentElement.scrollIntoView({ block: 'center' });
              rects = r.getClientRects();
              if (rects.length === 0) continue;
              rect = rects[0];
            }
            if (rect.width <= 0 || rect.height <= 0) continue;
            return { x: rect.left + rect.width / 2, y: rect.top + rect.height / 2 };
          }
        }
        return null;
        """
        guard let result = try? await webView.callAsyncJavaScript(
            js,
            arguments: ["needle": substring],
            in: nil,
            contentWorld: Self.hostWorld
        ) as? [String: Any],
              let x = (result["x"] as? NSNumber)?.doubleValue,
              let y = (result["y"] as? NSNumber)?.doubleValue else {
            return nil
        }
        let pointInWeb = NSPoint(
            x: CGFloat(x),
            y: webView.isFlipped ? CGFloat(y) : (webView.bounds.height - CGFloat(y))
        )
        return convert(pointInWeb, from: webView)
    }

    // MARK: - Drag and Drop

    private func droppedFiles(_ sender: NSDraggingInfo) -> [URL] {
        sender.draggingPasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] ?? []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let urls = droppedFiles(sender)
        guard urls.count == 1, let first = urls.first else { return [] }
        let ext = first.pathExtension.lowercased()
        return (ext == "pdf" || ext == "epub") ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = droppedFiles(sender)
        guard urls.count == 1, let first = urls.first else { return false }
        let ext = first.pathExtension.lowercased()
        guard ext == "pdf" || ext == "epub" else { return false }
        onDropURL?(first)
        return true
    }
}
