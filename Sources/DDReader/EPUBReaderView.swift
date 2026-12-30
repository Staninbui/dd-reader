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
    let lookupPanel: EPUBLookupPanel
    let lookupCard = NSScrollView()
    var onDropURL: ((URL) -> Void)? {
        didSet { (webView as? EPUBWebView)?.onDropURL = onDropURL }
    }
    /// The width the reader dragged the pinned lookup sidebar to. Nil keeps the automatic width.
    var sidebarWidth: CGFloat? {
        didSet {
            if sidebarWidth != oldValue {
                syncWebViewTrailing()
                arrangeLookup()
            }
        }
    }
    var onSidebarWidth: ((CGFloat) -> Void)?
    private(set) var blockedExternalRequestCount = 0

    var preparingTranslation: Bool { lookupPanel.preparingTranslation }
    var hasActiveLookup: Bool { lookupPanel.hasContent || lookupTask != nil }

    private let schemeHandler: EPUBSchemeHandler
    private var compiledRuleList: WKContentRuleList?
    private var ruleListAdded = false
    private var loadGeneration = 0
    private var lookupGeneration = 0
    private var loadedChapterKey: String?
    private var trackingArea: NSTrackingArea?
    private var hoverTask: Task<Void, Never>?
    private var lookupTask: Task<Void, Never>?
    private var scrollRepositionTask: Task<Void, Never>?
    private var currentAnchorInView: CGRect?
    private var layingOutLookup = false
    private var sidebarDragStart: CGFloat = 0
    private var webViewTrailing: NSLayoutConstraint?
    private var lookupBottomConstraint: NSLayoutConstraint?

    private final class FlippedBody: NSView {
        override var isFlipped: Bool { true }
    }
    private let lookupBody = FlippedBody()
    private let cardBackdrop = FloatingSurface(material: .popover, radius: 12)
    private let rightBackdrop = TintedBackdrop(material: .sidebar)
    private let rightDivider = SurfaceView(fill: Theme.divider)
    private let resizer = SidebarResizer()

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

    init(
        session: EPUBSession,
        dictionary: DictionarySession = DictionarySession(offline: OfflineDictionary.shared),
        translation: TranslationModel? = nil,
        ai: AIExplainModel? = nil,
        translationLanguages: TranslationLanguages = .shared
    ) {
        self.session = session
        self.schemeHandler = EPUBSchemeHandler(session: session)

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.setURLSchemeHandler(schemeHandler, forURLScheme: EPUBSchemeHandler.scheme)
        config.userContentController.addUserScript(WKUserScript(
            source: Self.darkModeAdapterScriptSource,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true,
            in: Self.hostWorld
        ))

        let wv = EPUBWebView(frame: .zero, configuration: config)
        self.webView = wv
        self.lookupPanel = EPUBLookupPanel(
            dictionary: dictionary,
            translation: translation,
            ai: ai,
            languages: translationLanguages,
            returnFocus: { [weak wv] in wv }
        )

        super.init(frame: .zero)
        wantsLayer = true
        registerForDraggedTypes([.fileURL])

        wv.navigationDelegate = self
        wv.underPageBackgroundColor = .textBackgroundColor

        setupUI()
        setupLookupUI()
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

        let trailing = webView.trailingAnchor.constraint(equalTo: trailingAnchor)
        self.webViewTrailing = trailing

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
            trailing,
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

    private func setupLookupUI() {
        addSubview(rightBackdrop)
        addSubview(rightDivider)
        addSubview(cardBackdrop)
        addSubview(lookupCard)
        addSubview(resizer)

        rightBackdrop.isHidden = true
        rightDivider.isHidden = true
        cardBackdrop.isHidden = true
        lookupCard.isHidden = true
        resizer.isHidden = true

        lookupBody.frame.size = CGSize(width: 360, height: 190)
        lookupCard.documentView = lookupBody
        lookupCard.borderType = .noBorder
        lookupCard.drawsBackground = true
        lookupCard.backgroundColor = .clear
        lookupCard.autohidesScrollers = true
        lookupCard.scrollerStyle = .overlay
        lookupCard.wantsLayer = true
        lookupCard.layer?.masksToBounds = true

        lookupPanel.translatesAutoresizingMaskIntoConstraints = false
        lookupBody.addSubview(lookupPanel)
        let bottom = lookupPanel.bottomAnchor.constraint(equalTo: lookupBody.bottomAnchor, constant: -10)
        bottom.priority = .init(50)
        lookupBottomConstraint = bottom
        NSLayoutConstraint.activate([
            lookupPanel.leadingAnchor.constraint(equalTo: lookupBody.leadingAnchor, constant: 12),
            lookupPanel.trailingAnchor.constraint(equalTo: lookupBody.trailingAnchor, constant: -12),
            lookupPanel.topAnchor.constraint(equalTo: lookupBody.topAnchor, constant: 10),
            bottom
        ])

        lookupPanel.languageHint = { [weak self] in self?.session.languageHint }
        lookupPanel.translationHost = self
        lookupPanel.onLayout = { [weak self] in
            guard let self else { return }
            self.lookupBottomConstraint?.priority = .init(self.lookupPanel.stretches ? 180 : 50)
            self.lookupCard.contentView.scroll(to: .zero)
            self.arrangeLookup()
        }
        lookupPanel.onPinChange = { [weak self] _ in
            self?.syncWebViewTrailing()
            self?.arrangeLookup()
        }
        lookupPanel.onToggleSentence = { [weak self] in
            self?.toggleSentenceExpansion()
        }
        lookupPanel.onClose = { [weak self] in
            self?.returnToText()
        }

        resizer.onStart = { [weak self] in
            guard let self else { return }
            self.sidebarDragStart = self.dockedWidth
        }
        resizer.onDrag = { [weak self] moved in
            guard let self else { return }
            self.sidebarWidth = ReadingWorkspace.width(asked: self.sidebarDragStart + moved, in: self.bounds.width)
        }
        resizer.onEnd = { [weak self] in
            guard let self, let width = self.sidebarWidth else { return }
            self.onSidebarWidth?(width)
        }
    }

    override func layout() {
        let sidebarW: CGFloat = lookupPanel.pinned ? dockedWidth : 0
        if let webViewTrailing, abs(webViewTrailing.constant + sidebarW) > 0.5 {
            webViewTrailing.constant = -sidebarW
        }
        super.layout()
        arrangeLookup()
    }

    private var dockedWidth: CGFloat {
        sidebarWidth.map { ReadingWorkspace.width(asked: $0, in: bounds.width) }
            ?? min(360, max(280, floor(bounds.width * 0.34)))
    }

    private func syncWebViewTrailing() {
        let sidebarW: CGFloat = lookupPanel.pinned ? dockedWidth : 0
        if let webViewTrailing, abs(webViewTrailing.constant + sidebarW) > 0.5 {
            webViewTrailing.constant = -sidebarW
            needsLayout = true
        }
    }

    func arrangeLookup() {
        guard !layingOutLookup, bounds.width > 0, bounds.height > 0 else { return }
        layingOutLookup = true
        defer { layingOutLookup = false }

        let docked = lookupPanel.pinned
        let sidebarW: CGFloat = docked ? dockedWidth : 0
        if let webViewTrailing, abs(webViewTrailing.constant + sidebarW) > 0.5 {
            webViewTrailing.constant = -sidebarW
        }

        let topY = topBar.frame.minY > 0 ? topBar.frame.minY : max(0, bounds.height - 38)
        let bottomY = bottomBar.frame.maxY > 0 ? bottomBar.frame.maxY : min(46, bounds.height)
        let readingHeight = max(1, topY - bottomY)
        let readingWidth = max(1, bounds.width - sidebarW)
        let readingFrame = CGRect(x: 0, y: bottomY, width: readingWidth, height: readingHeight)

        rightBackdrop.isHidden = !docked
        rightBackdrop.frame = CGRect(x: readingWidth, y: bottomY, width: sidebarW, height: readingHeight)
        rightDivider.isHidden = !docked
        rightDivider.frame = CGRect(x: readingWidth, y: bottomY, width: 1, height: readingHeight)
        resizer.isHidden = !docked
        resizer.frame = CGRect(x: readingWidth - 3, y: bottomY, width: SidebarResizer.width, height: readingHeight)

        lookupCard.isHidden = lookupPanel.isHidden || (!docked && !lookupPanel.hasContent)
        guard !lookupCard.isHidden else {
            cardBackdrop.isHidden = true
            return
        }

        let frame: CGRect
        if docked {
            frame = CGRect(x: readingWidth, y: bottomY, width: sidebarW, height: readingHeight)
        } else {
            let area = CGRect(x: 0, y: 0, width: readingFrame.width, height: readingFrame.height)
            let fallback = CGRect(x: area.midX, y: area.maxY - 10, width: 0, height: 0)
            let anchorInArea: CGRect?
            if let anchor = currentAnchorInView {
                let shifted = anchor.offsetBy(dx: -readingFrame.minX, dy: -readingFrame.minY)
                anchorInArea = area.intersects(shifted) ? shifted.intersection(area) : nil
            } else {
                anchorInArea = nil
            }
            if currentAnchorInView != nil && anchorInArea == nil {
                lookupCard.isHidden = true
                cardBackdrop.isHidden = true
                return
            }
            lookupPanel.fit(width: ReadingWorkspace.cardWidth(in: area) - 24)
            let height = lookupPanel.preferredHeight
            let placed = ReadingWorkspace.placement(
                in: area,
                anchor: anchorInArea ?? fallback,
                height: height,
                least: lookupPanel.detailed ? 280 : 106
            )
            frame = placed.offsetBy(dx: readingFrame.minX, dy: readingFrame.minY)
        }

        lookupPanel.fit(width: frame.width - 24)
        lookupCard.layer?.cornerRadius = docked ? 0 : 12
        lookupCard.frame = frame
        let contentHeight = max(frame.height, lookupPanel.preferredHeight)
        lookupCard.hasVerticalScroller = contentHeight > frame.height
        lookupBody.frame.size = CGSize(width: frame.width, height: contentHeight)
        lookupBody.layoutSubtreeIfNeeded()
        cardBackdrop.isHidden = lookupCard.isHidden || docked
        cardBackdrop.frame = lookupCard.frame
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
        dismissLookup()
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

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearanceAdaptation()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            applyAppearanceAdaptation()
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        applyFontSize()
        applyAppearanceAdaptation()
        if let fragment = session.pendingFragment {
            scrollToFragment(fragment)
            session.clearPendingFragment()
        }
    }

    private var isDarkEffectiveAppearance: Bool {
        effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    private func applyAppearanceAdaptation() {
        let isDark = isDarkEffectiveAppearance
        Task { [weak self] in
            guard let self else { return }
            _ = try? await self.webView.callAsyncJavaScript(
                "if (typeof globalThis.__ddAdaptAppearance === 'function') { globalThis.__ddAdaptAppearance(isDark); }",
                arguments: ["isDark": isDark],
                in: nil,
                contentWorld: Self.hostWorld
            )
        }
    }

    private static let darkModeAdapterScriptSource = """
    (() => {
      if (typeof globalThis.__ddAdaptAppearance === 'function') return;
      const store = new Map();
      const skipSubtreeTags = new Set(['SVG', 'MATH', 'SCRIPT', 'STYLE', 'HEAD', 'META', 'LINK', 'TITLE', 'NOSCRIPT']);
      const skipSelfTags = new Set(['IMG', 'VIDEO', 'CANVAS', 'PICTURE', 'AUDIO', 'OBJECT', 'EMBED', 'IFRAME']);
      const colorCanvas = document.createElement('canvas');
      colorCanvas.width = 1;
      colorCanvas.height = 1;
      const colorCtx = colorCanvas.getContext('2d', { willReadFrequently: true });
      const colorCache = new Map();
      const rgbaRegex = /^rgba?\\(\\s*(\\d+(?:\\.\\d+)?)\\s*,\\s*(\\d+(?:\\.\\d+)?)\\s*,\\s*(\\d+(?:\\.\\d+)?)(?:\\s*,\\s*(\\d+(?:\\.\\d+)?))?\\s*\\)$/i;

      function looksExplicitlyZeroAlpha(str) {
        const s = str.trim().toLowerCase();
        if (s === 'transparent' || s === 'none') return true;
        return /(?:,|\\/)\\s*0(?:\\.0+)?%?\\s*\\)$/.test(s);
      }

      function parseColor(str) {
        if (!str || str === 'transparent' || str === 'rgba(0, 0, 0, 0)') {
          return { r: 0, g: 0, b: 0, a: 0, unrecognized: false };
        }
        const cached = colorCache.get(str);
        if (cached) return cached;
        const m = rgbaRegex.exec(str);
        if (m) {
          const res = {
            r: parseFloat(m[1]),
            g: parseFloat(m[2]),
            b: parseFloat(m[3]),
            a: m[4] !== undefined ? parseFloat(m[4]) : 1,
            unrecognized: false
          };
          colorCache.set(str, res);
          return res;
        }
        let res = { r: 0, g: 0, b: 0, a: 0, unrecognized: true };
        if (colorCtx) {
          colorCtx.clearRect(0, 0, 1, 1);
          colorCtx.fillStyle = 'rgba(0, 0, 0, 0)';
          colorCtx.fillStyle = str;
          colorCtx.fillRect(0, 0, 1, 1);
          const px = colorCtx.getImageData(0, 0, 1, 1).data;
          const a = px[3] / 255;
          const unrec = (a === 0 && !looksExplicitlyZeroAlpha(str));
          res = { r: px[0], g: px[1], b: px[2], a: a, unrecognized: unrec };
        }
        colorCache.set(str, res);
        return res;
      }

      function composite(top, bottom) {
        const a = top.a + bottom.a * (1 - top.a);
        if (a <= 0) return { r: 0, g: 0, b: 0, a: 0 };
        return {
          r: (top.r * top.a + bottom.r * bottom.a * (1 - top.a)) / a,
          g: (top.g * top.a + bottom.g * bottom.a * (1 - top.a)) / a,
          b: (top.b * top.a + bottom.b * bottom.a * (1 - top.a)) / a,
          a: a
        };
      }

      function lin(c) {
        const s = c / 255;
        return s <= 0.03928 ? s / 12.92 : Math.pow((s + 0.055) / 1.055, 2.4);
      }

      function luminance(c) {
        return 0.2126 * lin(c.r) + 0.7152 * lin(c.g) + 0.0722 * lin(c.b);
      }

      function contrast(c1, c2) {
        const l1 = luminance(c1);
        const l2 = luminance(c2);
        return (Math.max(l1, l2) + 0.05) / (Math.min(l1, l2) + 0.05);
      }

      function rgbToHsl(r, g, b) {
        const rn = r / 255, gn = g / 255, bn = b / 255;
        const max = Math.max(rn, gn, bn), min = Math.min(rn, gn, bn);
        const d = max - min;
        let h = 0, s = 0;
        const l = (max + min) / 2;
        if (d > 0) {
          s = l > 0.5 ? d / (2 - max - min) : d / (max + min);
          if (max === rn) h = ((gn - bn) / d + (gn < bn ? 6 : 0)) / 6;
          else if (max === gn) h = ((bn - rn) / d + 2) / 6;
          else h = ((rn - gn) / d + 4) / 6;
        }
        return { h, s, l, chroma: d };
      }

      function hslToRgb(h, s, l) {
        if (s === 0) {
          const v = Math.round(l * 255);
          return { r: v, g: v, b: v, a: 1 };
        }
        const q = l < 0.5 ? l * (1 + s) : l + s - l * s;
        const p = 2 * l - q;
        function hue2rgb(t) {
          if (t < 0) t += 1;
          if (t > 1) t -= 1;
          if (t < 1 / 6) return p + (q - p) * 6 * t;
          if (t < 1 / 2) return q;
          if (t < 2 / 3) return p + (q - p) * (2 / 3 - t) * 6;
          return p;
        }
        return {
          r: Math.round(hue2rgb(h + 1 / 3) * 255),
          g: Math.round(hue2rgb(h) * 255),
          b: Math.round(hue2rgb(h - 1 / 3) * 255),
          a: 1
        };
      }

      function rgbCSS(c) {
        return `rgb(${Math.round(c.r)}, ${Math.round(c.g)}, ${Math.round(c.b)})`;
      }

      function saveAndSet(el, prop, key, value) {
        let rec = store.get(el);
        if (!rec) { rec = {}; store.set(el, rec); }
        if (rec[key] === undefined) {
          rec[key] = [el.style.getPropertyValue(prop), el.style.getPropertyPriority(prop)];
        }
        el.style.setProperty(prop, value, 'important');
      }

      function restoreAll() {
        for (const [el, saved] of store.entries()) {
          if (saved.colorScheme !== undefined) {
            if (saved.colorScheme[0]) el.style.setProperty('color-scheme', saved.colorScheme[0], saved.colorScheme[1]);
            else el.style.removeProperty('color-scheme');
          }
          if (saved.bg !== undefined) {
            if (saved.bg[0]) el.style.setProperty('background-color', saved.bg[0], saved.bg[1]);
            else el.style.removeProperty('background-color');
          }
          if (saved.color !== undefined) {
            if (saved.color[0]) el.style.setProperty('color', saved.color[0], saved.color[1]);
            else el.style.removeProperty('color');
          }
        }
        store.clear();
      }

      function collectEligibleElements() {
        const list = [];
        function walk(el) {
          if (!el || el.nodeType !== 1) return;
          const tag = el.tagName ? el.tagName.toUpperCase() : '';
          if (skipSubtreeTags.has(tag)) return;
          if (el.namespaceURI && el.namespaceURI !== 'http://www.w3.org/1999/xhtml') return;
          if (!skipSelfTags.has(tag)) list.push(el);
          for (let child = el.firstElementChild; child; child = child.nextElementSibling) {
            walk(child);
          }
        }
        if (document.documentElement) list.push(document.documentElement);
        if (document.body) walk(document.body);
        return list;
      }

      function adaptForegroundForDark(fg, bg, isLink) {
        const hsl = rgbToHsl(fg.r, fg.g, fg.b);
        if (isLink) {
          if (hsl.chroma < 0.15) return { r: 158, g: 158, b: 255, a: 1 };
          for (let l = Math.max(hsl.l, 0.62); l <= 0.92; l += 0.02) {
            const cand = hslToRgb(hsl.h, Math.min(hsl.s, 1.0), l);
            if (contrast(cand, bg) >= 6.5) return cand;
          }
          return { r: 158, g: 158, b: 255, a: 1 };
        }
        if (hsl.chroma < 0.12) {
          const softWhite = { r: 232, g: 232, b: 232, a: 1 };
          return contrast(softWhite, bg) >= 5.5 ? softWhite : { r: 255, g: 255, b: 255, a: 1 };
        }
        for (let l = Math.max(hsl.l, 0.58); l <= 0.96; l += 0.02) {
          const cand = hslToRgb(hsl.h, Math.min(hsl.s, 0.85), l);
          if (contrast(cand, bg) >= 6.5) return cand;
        }
        const softWhite = { r: 232, g: 232, b: 232, a: 1 };
        return contrast(softWhite, bg) >= 5.5 ? softWhite : { r: 255, g: 255, b: 255, a: 1 };
      }

      function adaptForegroundForLight(fg, bg, isLink) {
        const hsl = rgbToHsl(fg.r, fg.g, fg.b);
        if (isLink) {
          if (hsl.chroma < 0.15) return { r: 11, g: 87, b: 208, a: 1 };
          for (let l = Math.min(hsl.l, 0.42); l >= 0.14; l -= 0.02) {
            const cand = hslToRgb(hsl.h, Math.min(hsl.s, 1.0), l);
            if (contrast(cand, bg) >= 6.5) return cand;
          }
          return { r: 11, g: 87, b: 208, a: 1 };
        }
        if (hsl.chroma < 0.12) {
          return { r: 29, g: 29, b: 31, a: 1 };
        }
        for (let l = Math.min(hsl.l, 0.42); l >= 0.12; l -= 0.02) {
          const cand = hslToRgb(hsl.h, Math.min(hsl.s, 0.85), l);
          if (contrast(cand, bg) >= 6.5) return cand;
        }
        return { r: 29, g: 29, b: 31, a: 1 };
      }

      function renderChapterAsLight() {
        const root = document.documentElement;
        if (!root) return;
        saveAndSet(root, 'color-scheme', 'colorScheme', 'light');
        saveAndSet(root, 'background-color', 'bg', 'rgb(255, 255, 255)');
        saveAndSet(root, 'color', 'color', 'rgb(0, 0, 0)');
      }

      globalThis.__ddAdaptAppearance = function(isDark) {
        restoreAll();
        if (!isDark) return;
        const darkCanvas = { r: 30, g: 30, b: 30, a: 1 };
        const elements = collectEligibleElements();

        // Pre-scan: if any element uses a CSS background-image/gradient or an unrecognized color,
        // display the whole chapter in light mode so images/gradients stay intact and text stays readable.
        const initialBgs = new Array(elements.length);
        for (let i = 0; i < elements.length; i++) {
          const cs = getComputedStyle(elements[i]);
          if (cs.backgroundImage && cs.backgroundImage !== 'none') {
            renderChapterAsLight();
            return;
          }
          const bg = parseColor(cs.backgroundColor);
          const fg = parseColor(cs.color);
          if (bg.unrecognized || fg.unrecognized) {
            renderChapterAsLight();
            return;
          }
          initialBgs[i] = bg;
        }

        // Pass 1: remap glaring light backgrounds (including oklch/lab/color()) to dark surfaces
        // and cache each element's finalized effective background top-down in O(N).
        const effBgMap = new Map();
        for (let i = 0; i < elements.length; i++) {
          const el = elements[i];
          const parentBg = (el.parentElement && effBgMap.get(el.parentElement)) || darkCanvas;
          let bg = initialBgs[i];
          if (bg.a > 0.1) {
            const painted = bg.a >= 0.99 ? bg : composite(bg, parentBg);
            if (luminance(painted) > 0.18) {
              if (el === document.documentElement || el === document.body) {
                saveAndSet(el, 'background-color', 'bg', 'rgb(30, 30, 30)');
                bg = darkCanvas;
              } else {
                const hsl = rgbToHsl(painted.r, painted.g, painted.b);
                if (hsl.chroma < 0.18) {
                  saveAndSet(el, 'background-color', 'bg', 'rgb(44, 44, 46)');
                  bg = { r: 44, g: 44, b: 46, a: 1 };
                } else {
                  const darkAccent = hslToRgb(hsl.h, Math.min(hsl.s, 0.45), 0.17);
                  saveAndSet(el, 'background-color', 'bg', rgbCSS(darkAccent));
                  bg = darkAccent;
                }
              }
            }
          }
          effBgMap.set(el, bg.a > 0 ? composite(bg, parentBg) : parentBg);
        }

        // Pass 2: guarantee readable WCAG contrast for every text and link element in top-down DOM order.
        for (let i = 0; i < elements.length; i++) {
          const el = elements[i];
          const fg = parseColor(getComputedStyle(el).color);
          if (fg.a < 0.05) continue;
          const bg = effBgMap.get(el) || darkCanvas;
          if (contrast(fg, bg) >= 5.5) continue;
          const isLink = el.tagName && el.tagName.toUpperCase() === 'A';
          const adapted = luminance(bg) < 0.25
            ? adaptForegroundForDark(fg, bg, isLink)
            : adaptForegroundForLight(fg, bg, isLink);
          saveAndSet(el, 'color', 'color', rgbCSS(adapted));
        }
      };

      const mq = window.matchMedia('(prefers-color-scheme: dark)');
      globalThis.__ddAdaptAppearance(mq.matches);
      if (typeof mq.addEventListener === 'function') {
        mq.addEventListener('change', (e) => globalThis.__ddAdaptAppearance(e.matches));
      }
    })();
    """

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
        if !lookupCard.isHidden && lookupCard.frame.contains(point) {
            return
        }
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

        let js = Self.sharedChapterWalkerJS + """
        if (!document.body) return null;
        const hit = hitTestTextChar(x, y);
        if (!hit) return null;
        const targetNode = hit.node;
        const chosen = hit.chosen;

        let lastBlock = null;
        let curBlockIndex = -1;
        let curBlockText = '';
        let pendingSpace = false;

        let foundBlockIndex = -1;
        let foundBlockText = '';
        let offsetInBlock = -1;

        walkChapterNodes(
          () => {
            if (foundBlockIndex === curBlockIndex && foundBlockIndex >= 0) {
              foundBlockText = curBlockText;
            }
            lastBlock = null;
          },
          () => {
            if (curBlockText.length > 0) pendingSpace = true;
          },
          (curNode) => {
            const blk = blockFor(curNode);
            const s = curNode.data || '';
            const isPre = isPreNode(curNode, blk);
            if (blk !== lastBlock) {
              if (curNode !== targetNode && !isPre && /^\\s*$/.test(s)) return;
              if (foundBlockIndex === curBlockIndex && foundBlockIndex >= 0) {
                foundBlockText = curBlockText;
              }
              lastBlock = blk;
              curBlockIndex += 1;
              curBlockText = '';
              pendingSpace = false;
            }
            for (let i = 0; i < s.length; i++) {
              const ch = s[i];
              const isTarget = (curNode === targetNode && i === chosen.start);
              if (!isPre && (ch === ' ' || ch === '\\t' || ch === '\\n' || ch === '\\r' || ch === '\\f')) {
                if (curBlockText.length > 0) pendingSpace = true;
                if (isTarget) {
                  foundBlockIndex = curBlockIndex;
                  offsetInBlock = curBlockText.length;
                }
              } else {
                if (pendingSpace) {
                  curBlockText += ' ';
                  pendingSpace = false;
                }
                if (isTarget) {
                  foundBlockIndex = curBlockIndex;
                  offsetInBlock = curBlockText.length;
                }
                curBlockText += ch;
              }
            }
          }
        );
        if (foundBlockIndex === curBlockIndex && foundBlockIndex >= 0) {
          foundBlockText = curBlockText;
        }
        if (foundBlockIndex < 0 || offsetInBlock < 0 || foundBlockText.length === 0) return null;
        return {
          blockText: foundBlockText,
          offsetInBlock: offsetInBlock,
          blockIndex: foundBlockIndex,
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

    // MARK: - Step 2 Lookup, Translation & Ask AI Coordination

    func cancelPendingHover() {
        hoverTask?.cancel()
        hoverTask = nil
    }

    func dismissFloatingLookup() {
        guard !lookupPanel.pinned else { return }
        dismissLookup()
    }

    func dismissLookup() {
        cancelPendingHover()
        lookupGeneration += 1
        lookupTask?.cancel()
        lookupTask = nil
        scrollRepositionTask?.cancel()
        scrollRepositionTask = nil
        currentAnchorInView = nil
        lookupPanel.clear()
        arrangeLookup()
    }

    func returnToText() {
        cancelPendingHover()
        let wasHover = lookupPanel.target?.isHover == true
        let originalRestore: (blockIndex: Int, range: NSRange)?
        if let current = lookupPanel.target, current.isSentenceExpanded, !current.isHover,
           let blockIndex = current.blockIndex,
           let origRange = current.original?.selectionRangeInBlock {
            originalRestore = (blockIndex, origRange)
        } else {
            originalRestore = nil
        }
        dismissLookup()
        if wasHover {
            Task { [weak self] in await self?.clearDOMSelection() }
        } else if let restore = originalRestore {
            Task { [weak self] in
                _ = await self?.selectTextInBlock(blockIndex: restore.blockIndex, range: restore.range)
            }
        }
        window?.makeFirstResponder(webView)
    }

    func toggleLookupPin() {
        lookupPanel.togglePin()
        syncWebViewTrailing()
        arrangeLookup()
    }

    private func startLookupTask(_ work: @escaping @MainActor (Int) async -> Void) {
        lookupGeneration += 1
        let gen = lookupGeneration
        lookupTask?.cancel()
        lookupTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.lookupGeneration == gen {
                    self.lookupTask = nil
                }
            }
            await work(gen)
        }
    }

    func hoverLookUp(at pointInView: NSPoint) {
        startLookupTask { [weak self] gen in
            await self?.performPointLookup(at: pointInView, isHover: true, generation: gen)
        }
    }

    func lookUpAfterDoubleClick(at pointInView: NSPoint) {
        startLookupTask { [weak self] gen in
            guard let self else { return }
            if let target = await self.inspectLookupTarget(at: pointInView, isHover: false) {
                guard !Task.isCancelled, self.lookupGeneration == gen else { return }
                let updated = await self.highlightWordIfCurrent(target, generation: gen)
                guard !Task.isCancelled, self.lookupGeneration == gen else { return }
                self.presentLookupTarget(updated)
                return
            }
            guard !Task.isCancelled, self.lookupGeneration == gen else { return }
            if let target = await self.inspectCurrentSelection(), LookupGestures.worthLookingUp(target.text) {
                guard !Task.isCancelled, self.lookupGeneration == gen else { return }
                self.presentLookupTarget(target)
            }
        }
    }

    func lookUpCurrentSelectionIfWorthwhile(startedAt startPointInView: NSPoint? = nil) {
        startLookupTask { [weak self] gen in
            guard let self else { return }
            if let startPointInView, await self.isPointInWebScrollbar(startPointInView) {
                return
            }
            guard !Task.isCancelled, self.lookupGeneration == gen else { return }
            await self.performSelectionLookup(requireWorthwhile: true, generation: gen)
        }
    }

    func queryCurrentSelectionOrToggleSentence() {
        if lookupPanel.isSentenceExpanded {
            toggleSentenceExpansion()
            return
        }
        window?.makeFirstResponder(webView)
        startLookupTask { [weak self] gen in
            await self?.performSelectionLookup(requireWorthwhile: false, generation: gen)
        }
    }

    func toggleSentenceExpansion() {
        startLookupTask { [weak self] gen in
            guard let self else { return }
            if let current = self.lookupPanel.target {
                guard current.canExpandToSentence else { return }
                await self.performToggleSentence(from: current, generation: gen)
                return
            }
            guard let selected = await self.inspectCurrentSelection(),
                  !Task.isCancelled, self.lookupGeneration == gen else { return }
            if selected.canExpandToSentence {
                await self.performToggleSentence(from: selected, generation: gen)
            } else {
                self.presentLookupTarget(selected)
            }
        }
    }

    func webViewDidScroll() {
        guard !lookupPanel.pinned, lookupPanel.hasContent else { return }
        scrollRepositionTask?.cancel()
        let gen = lookupGeneration
        scrollRepositionTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(40))
            guard !Task.isCancelled, let self, self.lookupGeneration == gen,
                  !self.lookupPanel.pinned, self.lookupPanel.hasContent else { return }
            let rect = await self.currentSelectionAnchorRectInView()
            guard !Task.isCancelled, self.lookupGeneration == gen else { return }
            self.currentAnchorInView = rect ?? CGRect(x: -10000, y: -10000, width: 1, height: 1)
            self.arrangeLookup()
        }
    }

    private func presentLookupTarget(_ target: EPUBLookupTarget) {
        lookupTask = nil
        currentAnchorInView = target.anchorRectInView
        lookupPanel.show(target)
        arrangeLookup()
    }

    private func performPointLookup(at pointInView: NSPoint, isHover: Bool, generation: Int) async {
        guard let target = await inspectLookupTarget(at: pointInView, isHover: isHover) else { return }
        guard !Task.isCancelled, lookupGeneration == generation else { return }
        if isHover, let current = lookupPanel.target,
           !current.isSentenceExpanded,
           current.chapterIndex == target.chapterIndex,
           current.blockIndex == target.blockIndex,
           current.selectionRangeInBlock == target.selectionRangeInBlock {
            return
        }
        let updated = await highlightWordIfCurrent(target, generation: generation)
        guard !Task.isCancelled, lookupGeneration == generation else { return }
        presentLookupTarget(updated)
    }

    private func highlightWordIfCurrent(_ target: EPUBLookupTarget, generation: Int) async -> EPUBLookupTarget {
        guard let blockIndex = target.blockIndex, let range = target.selectionRangeInBlock,
              lookupGeneration == generation,
              let wordRect = await selectTextInBlock(blockIndex: blockIndex, range: range) else {
            return target
        }
        return EPUBLookupTarget(
            text: target.text,
            sentence: target.sentence,
            chapterIndex: target.chapterIndex,
            chapterCount: target.chapterCount,
            chapterTitle: target.chapterTitle,
            blockIndex: target.blockIndex,
            blockText: target.blockText,
            blockStartInChapter: target.blockStartInChapter,
            selectionRangeInBlock: target.selectionRangeInBlock,
            sentenceRangeInBlock: target.sentenceRangeInBlock,
            chapterPlainText: target.chapterPlainText,
            rangeInChapter: target.rangeInChapter,
            anchorRectInView: wordRect,
            isSentenceExpanded: target.isSentenceExpanded,
            original: target.original,
            isHover: target.isHover
        )
    }

    private func performSelectionLookup(requireWorthwhile: Bool, generation: Int) async {
        guard let target = await inspectCurrentSelection() else { return }
        if requireWorthwhile && !LookupGestures.worthLookingUp(target.text) { return }
        guard !Task.isCancelled, lookupGeneration == generation else { return }
        presentLookupTarget(target)
    }

    private func performToggleSentence(from current: EPUBLookupTarget, generation: Int) async {
        if current.isSentenceExpanded, let orig = current.original {
            var anchor = orig.anchorRectInView
            if let blockIndex = current.blockIndex, let origRange = orig.selectionRangeInBlock,
               let rect = await selectTextInBlock(blockIndex: blockIndex, range: origRange) {
                anchor = rect
            }
            guard !Task.isCancelled, lookupGeneration == generation else { return }
            let restored = EPUBLookupTarget(
                text: orig.text,
                sentence: current.sentence,
                chapterIndex: current.chapterIndex,
                chapterCount: current.chapterCount,
                chapterTitle: current.chapterTitle,
                blockIndex: current.blockIndex,
                blockText: current.blockText,
                blockStartInChapter: current.blockStartInChapter,
                selectionRangeInBlock: orig.selectionRangeInBlock,
                sentenceRangeInBlock: current.sentenceRangeInBlock,
                chapterPlainText: current.chapterPlainText,
                rangeInChapter: orig.rangeInChapter,
                anchorRectInView: anchor,
                isSentenceExpanded: false,
                original: nil,
                isHover: current.isHover
            )
            presentLookupTarget(restored)
        } else if let sentence = current.sentence, let sentenceRange = current.sentenceRangeInBlock {
            var anchor = current.anchorRectInView
            if let blockIndex = current.blockIndex,
               let rect = await selectTextInBlock(blockIndex: blockIndex, range: sentenceRange) {
                anchor = rect
            }
            guard !Task.isCancelled, lookupGeneration == generation else { return }
            let expandedRange = NSRange(
                location: current.blockStartInChapter + sentenceRange.location,
                length: sentenceRange.length
            )
            let original = EPUBLookupTarget.Original(
                text: current.text,
                selectionRangeInBlock: current.selectionRangeInBlock,
                rangeInChapter: current.rangeInChapter,
                anchorRectInView: current.anchorRectInView
            )
            let expanded = EPUBLookupTarget(
                text: sentence,
                sentence: sentence,
                chapterIndex: current.chapterIndex,
                chapterCount: current.chapterCount,
                chapterTitle: current.chapterTitle,
                blockIndex: current.blockIndex,
                blockText: current.blockText,
                blockStartInChapter: current.blockStartInChapter,
                selectionRangeInBlock: sentenceRange,
                sentenceRangeInBlock: sentenceRange,
                chapterPlainText: current.chapterPlainText,
                rangeInChapter: expandedRange,
                anchorRectInView: anchor,
                isSentenceExpanded: true,
                original: original,
                isHover: current.isHover
            )
            presentLookupTarget(expanded)
        }
    }

    // MARK: - Host-World DOM Inspection & Selection

    private static let sharedChapterWalkerJS = """
    const blockTags = new Set([
      'P','H1','H2','H3','H4','H5','H6','LI','BLOCKQUOTE','PRE','TD','TH','DT','DD','FIGCAPTION',
      'DIV','SECTION','ARTICLE','MAIN','ASIDE','HEADER','FOOTER','NAV','FIGURE','UL','OL','DL',
      'TABLE','TR','THEAD','TBODY','TFOOT','ADDRESS','DETAILS','SUMMARY','HR'
    ]);
    function blockFor(textNode) {
      let el = textNode.parentElement;
      while (el && el !== document.body && el !== document.documentElement) {
        const tag = el.tagName ? el.tagName.toUpperCase() : '';
        if (blockTags.has(tag)) return el;
        el = el.parentElement;
      }
      return document.body;
    }
    function isExcludedTag(tag) {
      return tag === 'RT' || tag === 'RP' || tag === 'SCRIPT' || tag === 'STYLE' || tag === 'NOSCRIPT';
    }
    function isExcludedNode(n) {
      let cur = n.parentElement;
      while (cur && cur !== document.body) {
        const t = cur.tagName ? cur.tagName.toUpperCase() : '';
        if (isExcludedTag(t)) return true;
        cur = cur.parentElement;
      }
      return false;
    }
    function walkChapterNodes(onBlockBreak, onLineBreak, onTextNode) {
      if (!document.body) return;
      const walker = document.createTreeWalker(
        document.body,
        NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT,
        {
          acceptNode(n) {
            if (n.nodeType === 1) {
              const t = n.tagName ? n.tagName.toUpperCase() : '';
              return isExcludedTag(t) ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT;
            }
            return isExcludedNode(n) ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT;
          }
        }
      );
      let node;
      while ((node = walker.nextNode())) {
        if (node.nodeType === 1) {
          const t = node.tagName ? node.tagName.toUpperCase() : '';
          if (blockTags.has(t)) {
            onBlockBreak();
          } else if (t === 'BR') {
            onLineBreak();
          }
        } else {
          onTextNode(node);
        }
      }
    }
    function hitTestTextChar(px, py) {
      const range = document.caretRangeFromPoint(px, py);
      if (!range || !range.startContainer || range.startContainer.nodeType !== 3) return null;
      const targetNode = range.startContainer;
      if (isExcludedNode(targetNode)) return null;
      const text = targetNode.data || '';
      if (text.length === 0) return null;
      const offset = range.startOffset;

      function isHighSurrogate(c) { return c >= 0xD800 && c <= 0xDBFF; }
      function isLowSurrogate(c) { return c >= 0xDC00 && c <= 0xDFFF; }
      function rectContains(r, cx, cy) {
        return cx >= r.left - 0.5 && cx <= r.right + 0.5 && cy >= r.top - 0.5 && cy <= r.bottom + 0.5;
      }
      function testCharSpan(start, end) {
        if (start < 0 || end > text.length || start >= end) return null;
        const r = document.createRange();
        r.setStart(targetNode, start);
        r.setEnd(targetNode, end);
        const rects = r.getClientRects();
        for (let i = 0; i < rects.length; i++) {
          const rect = rects[i];
          if (rect.width > 0 && rect.height > 0 && rectContains(rect, px, py)) {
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
      return { node: targetNode, chosen: chosen };
    }
    function isPreNode(n, block) {
      let el = n.parentElement;
      while (el && el !== block.parentElement) {
        const tag = el.tagName ? el.tagName.toUpperCase() : '';
        const ws = getComputedStyle(el).whiteSpace;
        if (tag === 'PRE' || ws === 'pre' || ws === 'pre-wrap') return true;
        el = el.parentElement;
      }
      return false;
    }
    function visibleUnionRect(r, requireVisible) {
      const rects = r.getClientRects();
      let minX = Infinity, minY = Infinity, maxX = -Infinity, maxY = -Infinity;
      const vw = window.innerWidth, vh = window.innerHeight;
      for (let i = 0; i < rects.length; i++) {
        const rc = rects[i];
        if (rc.width <= 0 || rc.height <= 0) continue;
        const left = Math.max(0, rc.left), right = Math.min(vw, rc.right);
        const top = Math.max(0, rc.top), bottom = Math.min(vh, rc.bottom);
        if (right > left && bottom > top) {
          if (left < minX) minX = left;
          if (top < minY) minY = top;
          if (right > maxX) maxX = right;
          if (bottom > maxY) maxY = bottom;
        }
      }
      if (isFinite(minX)) {
        return { x: minX, y: minY, width: maxX - minX, height: maxY - minY };
      }
      if (requireVisible) return null;
      const rc = r.getBoundingClientRect();
      if (rc.width <= 0 && rc.height <= 0) return null;
      const left = Math.max(0, Math.min(vw, rc.left));
      const top = Math.max(0, Math.min(vh, rc.top));
      const right = Math.max(left, Math.min(vw, rc.right));
      const bottom = Math.max(top, Math.min(vh, rc.bottom));
      return { x: left, y: top, width: right - left, height: bottom - top };
    }
    """

    private func convertCSSRectToView(_ rectDict: [String: Any]) -> CGRect {
        let rx = CGFloat((rectDict["x"] as? NSNumber)?.doubleValue ?? 0)
        let ryCSS = CGFloat((rectDict["y"] as? NSNumber)?.doubleValue ?? 0)
        let rw = CGFloat((rectDict["width"] as? NSNumber)?.doubleValue ?? 0)
        let rh = CGFloat((rectDict["height"] as? NSNumber)?.doubleValue ?? 0)
        let ryWeb = webView.isFlipped ? ryCSS : (webView.bounds.height - ryCSS - rh)
        return convert(CGRect(x: rx, y: ryWeb, width: rw, height: rh), from: webView)
    }

    func inspectLookupTarget(at pointInView: NSPoint, isHover: Bool) async -> EPUBLookupTarget? {
        guard session.hasOpenBook, let chapter = session.currentChapter else { return nil }
        let pointInWeb = webView.convert(pointInView, from: self)
        guard webView.bounds.contains(pointInWeb) else { return nil }

        let cssX = Double(pointInWeb.x)
        let cssY = Double(webView.isFlipped ? pointInWeb.y : (webView.bounds.height - pointInWeb.y))

        let js = Self.sharedChapterWalkerJS + """
        if (!document.body) return null;
        const hit = hitTestTextChar(x, y);
        if (!hit) return null;
        const targetNode = hit.node;
        const chosen = hit.chosen;

        let chapterOut = '';
        let lastBlock = null;
        let curBlockIndex = -1;
        let curBlockStart = 0;
        let curBlockText = '';
        let pendingSpace = false;

        let foundBlockIndex = -1;
        let foundBlockStart = 0;
        let foundBlockText = '';
        let offsetInBlock = -1;

        walkChapterNodes(
          () => {
            if (foundBlockIndex === curBlockIndex && foundBlockIndex >= 0) {
              foundBlockText = curBlockText;
            }
            lastBlock = null;
          },
          () => {
            if (curBlockText.length > 0) pendingSpace = true;
          },
          (curNode) => {
            const blk = blockFor(curNode);
            const s = curNode.data || '';
            const isPre = isPreNode(curNode, blk);
            if (blk !== lastBlock) {
              if (curNode !== targetNode && !isPre && /^\\s*$/.test(s)) return;
              if (foundBlockIndex === curBlockIndex && foundBlockIndex >= 0) {
                foundBlockText = curBlockText;
              }
              if (chapterOut.length > 0 && !chapterOut.endsWith(' ')) chapterOut += ' ';
              lastBlock = blk;
              curBlockIndex += 1;
              curBlockStart = chapterOut.length;
              curBlockText = '';
              pendingSpace = false;
            }
            for (let i = 0; i < s.length; i++) {
              const ch = s[i];
              const isTarget = (curNode === targetNode && i === chosen.start);
              if (!isPre && (ch === ' ' || ch === '\\t' || ch === '\\n' || ch === '\\r' || ch === '\\f')) {
                if (curBlockText.length > 0) pendingSpace = true;
                if (isTarget) {
                  foundBlockIndex = curBlockIndex;
                  foundBlockStart = curBlockStart;
                  offsetInBlock = curBlockText.length;
                }
              } else {
                if (pendingSpace) {
                  curBlockText += ' ';
                  chapterOut += ' ';
                  pendingSpace = false;
                }
                if (isTarget) {
                  foundBlockIndex = curBlockIndex;
                  foundBlockStart = curBlockStart;
                  offsetInBlock = curBlockText.length;
                }
                curBlockText += ch;
                chapterOut += ch;
              }
            }
          }
        );
        if (foundBlockIndex === curBlockIndex && foundBlockIndex >= 0) {
          foundBlockText = curBlockText;
        }
        if (foundBlockIndex < 0 || offsetInBlock < 0 || foundBlockText.length === 0) return null;
        return {
          chapterText: chapterOut,
          blockIndex: foundBlockIndex,
          blockStart: foundBlockStart,
          blockText: foundBlockText,
          offsetInBlock: offsetInBlock,
          rect: chosen.rect
        };
        """

        guard let raw = try? await webView.callAsyncJavaScript(
            js,
            arguments: ["x": cssX, "y": cssY],
            in: nil,
            contentWorld: Self.hostWorld
        ) as? [String: Any],
              let chapterText = raw["chapterText"] as? String,
              let blockIndex = (raw["blockIndex"] as? NSNumber)?.intValue,
              let blockStart = (raw["blockStart"] as? NSNumber)?.intValue,
              let blockText = raw["blockText"] as? String,
              let offsetInBlock = (raw["offsetInBlock"] as? NSNumber)?.intValue,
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

        let anchorRect = convertCSSRectToView(rectDict)

        return EPUBLookupTarget(
            text: extracted.word,
            sentence: extracted.sentence,
            chapterIndex: session.chapterIndex,
            chapterCount: session.chapters.count,
            chapterTitle: chapter.title,
            blockIndex: blockIndex,
            blockText: blockText,
            blockStartInChapter: blockStart,
            selectionRangeInBlock: extracted.wordRange,
            sentenceRangeInBlock: extracted.sentenceRange,
            chapterPlainText: chapterText,
            rangeInChapter: NSRange(location: blockStart + extracted.wordRange.location, length: extracted.wordRange.length),
            anchorRectInView: anchorRect,
            isSentenceExpanded: false,
            original: nil,
            isHover: isHover
        )
    }

    func inspectCurrentSelection() async -> EPUBLookupTarget? {
        guard session.hasOpenBook, let chapter = session.currentChapter else { return nil }

        let js = Self.sharedChapterWalkerJS + """
        if (!document.body) return null;
        const sel = window.getSelection();
        if (!sel || sel.rangeCount === 0 || sel.isCollapsed) return null;
        const range = sel.getRangeAt(0);
        const rect = visibleUnionRect(range, false);
        if (!rect) return null;

        let chapterOut = '';
        let lastBlock = null;
        let curBlockIndex = -1;
        let curBlockStart = 0;
        let curBlockText = '';
        let pendingSpace = false;

        let selStartInChapter = -1;
        let selEndInChapter = -1;
        let firstSelBlockIndex = -1;
        let lastSelBlockIndex = -1;
        let firstSelBlockStart = 0;
        let firstSelBlockText = '';
        let selStartInBlock = -1;
        let selEndInBlock = -1;

        walkChapterNodes(
          () => {
            if (firstSelBlockIndex === curBlockIndex && firstSelBlockIndex >= 0) {
              firstSelBlockText = curBlockText;
            }
            lastBlock = null;
          },
          () => {
            if (curBlockText.length > 0) pendingSpace = true;
          },
          (curNode) => {
            const blk = blockFor(curNode);
            const s = curNode.data || '';
            const isPre = isPreNode(curNode, blk);
            if (blk !== lastBlock) {
              if (!isPre && /^\\s*$/.test(s)) return;
              if (firstSelBlockIndex === curBlockIndex && firstSelBlockIndex >= 0) {
                firstSelBlockText = curBlockText;
              }
              if (chapterOut.length > 0 && !chapterOut.endsWith(' ')) chapterOut += ' ';
              lastBlock = blk;
              curBlockIndex += 1;
              curBlockStart = chapterOut.length;
              curBlockText = '';
              pendingSpace = false;
            }

            let selLo = -1, selHi = -1;
            try {
              const cmpStart = range.comparePoint(curNode, 0);
              const cmpEnd = range.comparePoint(curNode, s.length);
              if (!(cmpEnd < 0 || cmpStart > 0)) {
                selLo = (curNode === range.startContainer) ? range.startOffset : 0;
                selHi = (curNode === range.endContainer) ? range.endOffset : s.length;
              }
            } catch (e) {
              selLo = -1; selHi = -1;
            }

            for (let i = 0; i < s.length; i++) {
              const ch = s[i];
              const inSel = (selLo >= 0 && i >= selLo && i < selHi);
              if (!isPre && (ch === ' ' || ch === '\\t' || ch === '\\n' || ch === '\\r' || ch === '\\f')) {
                if (curBlockText.length > 0) pendingSpace = true;
              } else {
                if (pendingSpace) {
                  curBlockText += ' ';
                  chapterOut += ' ';
                  pendingSpace = false;
                }
                const chPosInChapter = chapterOut.length;
                const chPosInBlock = curBlockText.length;
                curBlockText += ch;
                chapterOut += ch;
                if (inSel) {
                  if (selStartInChapter < 0) {
                    selStartInChapter = chPosInChapter;
                    firstSelBlockIndex = curBlockIndex;
                    firstSelBlockStart = curBlockStart;
                    selStartInBlock = chPosInBlock;
                  }
                  selEndInChapter = chapterOut.length;
                  lastSelBlockIndex = curBlockIndex;
                  if (curBlockIndex === firstSelBlockIndex) {
                    selEndInBlock = curBlockText.length;
                  }
                }
              }
            }
          }
        );
        if (firstSelBlockIndex === curBlockIndex && firstSelBlockIndex >= 0) {
          firstSelBlockText = curBlockText;
        }
        if (selStartInChapter < 0 || selEndInChapter <= selStartInChapter) return null;
        const selectedText = chapterOut.slice(selStartInChapter, selEndInChapter).trim();
        if (selectedText.length === 0) return null;
        const sameBlock = (firstSelBlockIndex >= 0 && firstSelBlockIndex === lastSelBlockIndex);
        return {
          selectedText: selectedText,
          chapterText: chapterOut,
          selStartInChapter: selStartInChapter,
          selEndInChapter: selEndInChapter,
          sameBlock: sameBlock,
          blockIndex: firstSelBlockIndex,
          blockStart: firstSelBlockStart,
          blockText: firstSelBlockText,
          selStartInBlock: selStartInBlock,
          selEndInBlock: selEndInBlock,
          rect: rect
        };
        """

        guard let raw = try? await webView.callAsyncJavaScript(
            js,
            arguments: [:],
            in: nil,
            contentWorld: Self.hostWorld
        ) as? [String: Any],
              let selectedText = raw["selectedText"] as? String,
              let chapterText = raw["chapterText"] as? String,
              let selStart = (raw["selStartInChapter"] as? NSNumber)?.intValue,
              let selEnd = (raw["selEndInChapter"] as? NSNumber)?.intValue,
              let rectDict = raw["rect"] as? [String: Any] else {
            return nil
        }

        let sameBlock = (raw["sameBlock"] as? Bool) == true
        let blockIndex = sameBlock ? (raw["blockIndex"] as? NSNumber)?.intValue : nil
        let blockStart = sameBlock ? ((raw["blockStart"] as? NSNumber)?.intValue ?? 0) : 0
        let blockText = sameBlock ? (raw["blockText"] as? String) : nil
        let selStartInBlock = (raw["selStartInBlock"] as? NSNumber)?.intValue ?? 0
        let selEndInBlock = (raw["selEndInBlock"] as? NSNumber)?.intValue ?? 0
        let selectionRangeInBlock: NSRange? = sameBlock && selEndInBlock > selStartInBlock
            ? NSRange(location: selStartInBlock, length: selEndInBlock - selStartInBlock)
            : nil

        let sentenceInfo: (sentence: String, sentenceRange: NSRange)?
        if let blockText, let selectionRangeInBlock {
            sentenceInfo = EPUBTextExtractor.sentence(covering: selectionRangeInBlock, in: blockText)
        } else {
            sentenceInfo = nil
        }

        return EPUBLookupTarget(
            text: selectedText,
            sentence: sentenceInfo?.sentence,
            chapterIndex: session.chapterIndex,
            chapterCount: session.chapters.count,
            chapterTitle: chapter.title,
            blockIndex: blockIndex,
            blockText: blockText,
            blockStartInChapter: blockStart,
            selectionRangeInBlock: selectionRangeInBlock,
            sentenceRangeInBlock: sentenceInfo?.sentenceRange,
            chapterPlainText: chapterText,
            rangeInChapter: NSRange(location: selStart, length: max(0, selEnd - selStart)),
            anchorRectInView: convertCSSRectToView(rectDict),
            isSentenceExpanded: false,
            original: nil,
            isHover: false
        )
    }

    private func selectTextInBlock(blockIndex: Int, range: NSRange) async -> CGRect? {
        guard range.length > 0 else { return nil }
        let js = Self.sharedChapterWalkerJS + """
        if (!document.body) return null;
        let lastBlock = null;
        let curBlockIndex = -1;
        let curBlockLen = 0;
        let pendingSpace = false;

        let startNode = null, startOff = 0;
        let endNode = null, endOff = 0;
        const targetEnd = targetStart + targetLen;
        let done = false;

        walkChapterNodes(
          () => {
            if (curBlockIndex === targetBlock) done = true;
            lastBlock = null;
          },
          () => {
            if (!done && curBlockIndex === targetBlock && curBlockLen > 0) pendingSpace = true;
          },
          (curNode) => {
            if (done) return;
            const blk = blockFor(curNode);
            const s = curNode.data || '';
            const isPre = isPreNode(curNode, blk);
            if (blk !== lastBlock) {
              if (!isPre && /^\\s*$/.test(s)) return;
              if (curBlockIndex === targetBlock) { done = true; return; }
              lastBlock = blk;
              curBlockIndex += 1;
              curBlockLen = 0;
              pendingSpace = false;
            }
            if (curBlockIndex !== targetBlock) return;
            for (let i = 0; i < s.length; i++) {
              const ch = s[i];
              if (!isPre && (ch === ' ' || ch === '\\t' || ch === '\\n' || ch === '\\r' || ch === '\\f')) {
                if (curBlockLen > 0) pendingSpace = true;
              } else {
                if (pendingSpace) {
                  curBlockLen += 1;
                  pendingSpace = false;
                }
                const pos = curBlockLen;
                curBlockLen += 1;
                if (pos >= targetStart && pos < targetEnd) {
                  if (!startNode) { startNode = curNode; startOff = i; }
                  endNode = curNode;
                  endOff = i + 1;
                }
              }
            }
          }
        );
        if (!startNode || !endNode) return null;
        const r = document.createRange();
        r.setStart(startNode, startOff);
        r.setEnd(endNode, endOff);
        const sel = window.getSelection();
        if (sel) {
          sel.removeAllRanges();
          sel.addRange(r);
        }
        return visibleUnionRect(r, false);
        """

        guard let rectDict = try? await webView.callAsyncJavaScript(
            js,
            arguments: [
                "targetBlock": blockIndex,
                "targetStart": range.location,
                "targetLen": range.length
            ],
            in: nil,
            contentWorld: Self.hostWorld
        ) as? [String: Any] else {
            return nil
        }
        return convertCSSRectToView(rectDict)
    }

    private func isPointInWebScrollbar(_ pointInView: NSPoint) async -> Bool {
        let pointInWeb = webView.convert(pointInView, from: self)
        guard webView.bounds.contains(pointInWeb) else { return true }
        let cssX = Double(pointInWeb.x)
        let cssY = Double(webView.isFlipped ? pointInWeb.y : (webView.bounds.height - pointInWeb.y))
        let js = """
        const root = document.documentElement;
        if (!root) return false;
        const cw = root.clientWidth || window.innerWidth;
        const ch = root.clientHeight || window.innerHeight;
        return x >= cw || y >= ch;
        """
        return (try? await webView.callAsyncJavaScript(
            js,
            arguments: ["x": cssX, "y": cssY],
            in: nil,
            contentWorld: Self.hostWorld
        ) as? Bool) ?? false
    }

    private func clearDOMSelection() async {
        _ = try? await webView.evaluateJavaScript(
            "const s = window.getSelection(); if (s) s.removeAllRanges();",
            in: nil,
            contentWorld: Self.hostWorld
        )
    }

    private func currentSelectionAnchorRectInView() async -> CGRect? {
        let js = Self.sharedChapterWalkerJS + """
        const sel = window.getSelection();
        if (!sel || sel.rangeCount === 0 || sel.isCollapsed) return null;
        return visibleUnionRect(sel.getRangeAt(0), true);
        """
        guard let rectDict = try? await webView.callAsyncJavaScript(
            js,
            arguments: [:],
            in: nil,
            contentWorld: Self.hostWorld
        ) as? [String: Any] else {
            return nil
        }
        return convertCSSRectToView(rectDict)
    }

    // MARK: - Test Seams

    func hoverLookUpAndWait(at pointInView: NSPoint) async {
        lookupGeneration += 1
        let gen = lookupGeneration
        lookupTask?.cancel()
        lookupTask = nil
        await performPointLookup(at: pointInView, isHover: true, generation: gen)
    }

    func queryCurrentSelectionAndWait() async {
        lookupGeneration += 1
        let gen = lookupGeneration
        lookupTask?.cancel()
        lookupTask = nil
        await performSelectionLookup(requireWorthwhile: false, generation: gen)
    }

    func lookUpCurrentSelectionIfWorthwhileAndWait() async {
        lookupGeneration += 1
        let gen = lookupGeneration
        lookupTask?.cancel()
        lookupTask = nil
        await performSelectionLookup(requireWorthwhile: true, generation: gen)
    }

    func toggleSentenceExpansionAndWait() async {
        lookupGeneration += 1
        let gen = lookupGeneration
        lookupTask?.cancel()
        lookupTask = nil
        if let current = lookupPanel.target {
            guard current.canExpandToSentence else { return }
            await performToggleSentence(from: current, generation: gen)
            return
        }
        guard let selected = await inspectCurrentSelection(),
              lookupGeneration == gen else { return }
        if selected.canExpandToSentence {
            await performToggleSentence(from: selected, generation: gen)
        } else {
            presentLookupTarget(selected)
        }
    }

    func selectSubstringInDOM(_ substring: String) async -> Bool {
        guard !substring.isEmpty else { return false }
        let js = Self.sharedChapterWalkerJS + """
        if (!document.body) return false;
        let text = '';
        const map = [];
        let lastBlock = null;
        let pendingSpace = false;
        walkChapterNodes(
          () => { lastBlock = null; },
          () => { if (text.length > 0) pendingSpace = true; },
          (curNode) => {
            const blk = blockFor(curNode);
            const s = curNode.data || '';
            const isPre = isPreNode(curNode, blk);
            if (blk !== lastBlock) {
              if (!isPre && /^\\s*$/.test(s)) return;
              if (text.length > 0 && !text.endsWith(' ')) {
                text += ' ';
                map.push(null);
              }
              lastBlock = blk;
              pendingSpace = false;
            }
            for (let i = 0; i < s.length; i++) {
              const ch = s[i];
              if (!isPre && (ch === ' ' || ch === '\\t' || ch === '\\n' || ch === '\\r' || ch === '\\f')) {
                if (text.length > 0) pendingSpace = true;
              } else {
                if (pendingSpace) {
                  text += ' ';
                  map.push(null);
                  pendingSpace = false;
                }
                text += ch;
                map.push({ node: curNode, offset: i });
              }
            }
          }
        );
        const idx = text.indexOf(needle);
        if (idx < 0) return false;
        let startEntry = null, endEntry = null;
        for (let k = idx; k < idx + needle.length; k++) {
          if (map[k]) {
            if (!startEntry) startEntry = map[k];
            endEntry = map[k];
          }
        }
        if (!startEntry || !endEntry) return false;
        const r = document.createRange();
        r.setStart(startEntry.node, startEntry.offset);
        r.setEnd(endEntry.node, endEntry.offset + 1);
        const sel = window.getSelection();
        if (!sel) return false;
        sel.removeAllRanges();
        sel.addRange(r);
        if (startEntry.node.parentElement) {
          startEntry.node.parentElement.scrollIntoView({ block: 'center' });
        }
        return true;
        """
        return (try? await webView.callAsyncJavaScript(
            js,
            arguments: ["needle": substring],
            in: nil,
            contentWorld: Self.hostWorld
        ) as? Bool) ?? false
    }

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
