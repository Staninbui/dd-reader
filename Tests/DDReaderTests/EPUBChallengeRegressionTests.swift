import AppKit
import Foundation
import Testing
import WebKit
@testable import DDReader

@MainActor
@Suite(.serialized, .exclusive)
struct EPUBChallengeRegressionTests {
    @Test func duplicateChapterTitlesKeepDistinctPopupItemsAndSelection() async throws {
        let dir = try TestEPUBBuilder.makeTempDir(prefix: "DD-Reg-DupTitles")
        defer { try? FileManager.default.removeItem(at: dir) }

        let url = try TestEPUBBuilder.makeEPUB(
            in: dir,
            filename: "dup-titles.epub",
            chapters: [
                TestEPUBChapter(
                    id: "c1",
                    href: "ch1.xhtml",
                    title: "Interlude",
                    xhtml: "<html xmlns=\"http://www.w3.org/1999/xhtml\"><body><p>First interlude.</p></body></html>"
                ),
                TestEPUBChapter(
                    id: "c2",
                    href: "ch2.xhtml",
                    title: "Interlude",
                    xhtml: "<html xmlns=\"http://www.w3.org/1999/xhtml\"><body><p>Second interlude.</p></body></html>"
                ),
                TestEPUBChapter(
                    id: "c3",
                    href: "ch3.xhtml",
                    title: "Finale",
                    xhtml: "<html xmlns=\"http://www.w3.org/1999/xhtml\"><body><p>Final chapter.</p></body></html>"
                )
            ]
        )

        let session = EPUBSession()
        try session.open(url)
        let readerView = EPUBReaderView(session: session)

        let popup = readerView.subviews
            .flatMap { [$0] + $0.subviews }
            .flatMap { [$0] + $0.subviews }
            .compactMap { $0 as? NSPopUpButton }
            .first
        let foundPopup = try #require(popup)

        #expect(foundPopup.numberOfItems == 3)
        session.goToChapter(1)
        #expect(foundPopup.indexOfSelectedItem == 1)
        session.goToChapter(2)
        #expect(foundPopup.indexOfSelectedItem == 2)
    }

    @Test func sanitizerStripsObfuscatedInlineStyleAndCSSImportVectors() {
        let entityStyle = EPUBSanitizer.sanitizeHTML(
            "<div style=\"background: &#x75;rl(http://127.0.0.1:8080/ent.png)\">Text</div>"
        )
        #expect(!entityStyle.html.contains("127.0.0.1"))
        #expect(entityStyle.blockedExternalURLs > 0)

        let commentImport = EPUBSanitizer.sanitizeCSS(
            "@import/*comment*/\"http://127.0.0.1:8080/comment.css\";"
        )
        #expect(!commentImport.css.contains("127.0.0.1"))
        #expect(commentImport.blockedExternalURLs > 0)

        let multilineImport = EPUBSanitizer.sanitizeCSS(
            "@import\n  \"http://127.0.0.1:8080/multiline.css\";"
        )
        #expect(!multilineImport.css.contains("127.0.0.1"))
        #expect(multilineImport.blockedExternalURLs > 0)

        let hexEscapedURL = EPUBSanitizer.sanitizeCSS(
            "body { background: \\75rl(http://127.0.0.1:8080/esc.png); }"
        )
        #expect(!hexEscapedURL.css.contains("127.0.0.1"))
        #expect(hexEscapedURL.blockedExternalURLs > 0)
    }

    @Test func toolbarCustomizationInEPUBModeKeepsPDFControlsDisabled() {
        _ = NSApplication.shared
        let dummy = NSObject()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }

        let toolbar = MainToolbar(actions: .init(
            target: dummy,
            library: #selector(NSObject.copy),
            outline: #selector(NSObject.copy),
            history: #selector(NSObject.copy),
            recent: #selector(NSObject.copy),
            open: #selector(NSObject.copy),
            mode: #selector(NSObject.copy),
            window: window,
            find: #selector(NSObject.copy),
            notes: #selector(NSObject.copy),
            assistant: #selector(NSObject.copy)
        ))
        window.toolbar = toolbar.toolbar
        toolbar.update(
            documentName: "Book Title",
            canGoBack: false,
            canGoForward: false,
            inLibrary: false,
            pdfControlsEnabled: false
        )

        // Simulate AppKit inserting/re-requesting toolbar items during customization while viewing an EPUB.
        let outline = toolbar.toolbar(toolbar.toolbar, itemForItemIdentifier: MainToolbar.ID.outline, willBeInsertedIntoToolbar: true)
        let find = toolbar.toolbar(toolbar.toolbar, itemForItemIdentifier: MainToolbar.ID.find, willBeInsertedIntoToolbar: true)
        let mode = toolbar.toolbar(toolbar.toolbar, itemForItemIdentifier: MainToolbar.ID.mode, willBeInsertedIntoToolbar: true) as? NSToolbarItemGroup

        #expect(outline?.isEnabled == false)
        #expect(find?.isEnabled == false)
        #expect(mode?.isEnabled == false)
    }

    // MARK: - P10 Acceptance Fixes (Failing-First Reproductions)

    private func hostInOffscreenWindow(
        _ view: EPUBReaderView,
        size: CGSize = CGSize(width: 820, height: 640),
        appearance: NSAppearance? = nil
    ) -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        if let appearance { window.appearance = appearance }
        view.frame = NSRect(origin: .zero, size: size)
        view.autoresizingMask = [.width, .height]
        window.contentView = view
        window.layoutIfNeeded()
        return window
    }

    private func waitForLoadedText(in view: EPUBReaderView, timeout: Duration = .seconds(5)) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while clock.now < deadline {
            if let ready = try? await view.webView.evaluateJavaScript(
                "document.readyState",
                in: nil,
                contentWorld: EPUBReaderView.hostWorld
            ) as? String, ready == "complete",
               let href = try? await view.webView.evaluateJavaScript(
                "location.href",
                in: nil,
                contentWorld: EPUBReaderView.hostWorld
               ) as? String, href.hasPrefix("ddepub://") {
                return
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        Issue.record("Timed out waiting for EPUB document load completion")
    }

    private func parseRGBAComponents(_ cssColor: String) -> (r: Int, g: Int, b: Int, a: Double)? {
        let trimmed = cssColor.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let open = trimmed.firstIndex(of: "("), let close = trimmed.lastIndex(of: ")") else { return nil }
        let parts = trimmed[trimmed.index(after: open)..<close]
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count >= 3,
              let r = Int(parts[0]), let g = Int(parts[1]), let b = Int(parts[2]) else { return nil }
        let a = parts.count >= 4 ? (Double(parts[3]) ?? 1.0) : 1.0
        return (r, g, b, a)
    }

    @Test func selfClosingTitleAndNonVoidXHTMLTagsRenderChapterBody() async throws {
        let dir = try TestEPUBBuilder.makeTempDir(prefix: "DD-Reg-SelfClosingTitle")
        defer { try? FileManager.default.removeItem(at: dir) }

        let xhtml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml">
        <head>
          <title/>
          <style/>
        </head>
        <body>
          <a id="chap-anchor"/>
          <div class="spacer"/>
          <p>Visible paragraph after self-closing title.<br/>Second line.</p>
          <svg viewBox="0 0 10 10"><path d="M0 0 L10 10"/></svg>
        </body>
        </html>
        """

        // Pure sanitizer check
        let sanitized = EPUBSanitizer.sanitizeHTML(xhtml)
        #expect(sanitized.html.contains("<title></title>"))
        #expect(sanitized.html.contains("<style></style>"))
        #expect(sanitized.html.contains("<a id=\"chap-anchor\"></a>"))
        #expect(sanitized.html.contains("<div class=\"spacer\"></div>"))
        #expect(sanitized.html.contains("<br/>"))
        #expect(sanitized.html.contains("<path d=\"M0 0 L10 10\"/>"))

        let selfClosingHead = EPUBSanitizer.sanitizeHTML(
            "<html xmlns=\"http://www.w3.org/1999/xhtml\"><head/><body><p>Hi</p></body></html>"
        )
        #expect(selfClosingHead.html.contains("<head><meta http-equiv=\"Content-Security-Policy\""))
        #expect(selfClosingHead.html.contains("</head><body><p>Hi</p></body>"))

        let url = try TestEPUBBuilder.makeEPUB(
            in: dir,
            filename: "self-closing-title.epub",
            title: "Self Closing Title Book",
            chapters: [TestEPUBChapter(id: "c1", href: "c1.xhtml", title: "Chapter 1", xhtml: xhtml)]
        )

        let session = EPUBSession()
        try session.open(url)
        let readerView = EPUBReaderView(session: session)
        let window = hostInOffscreenWindow(readerView)
        defer { window.close() }

        try await waitForLoadedText(in: readerView)

        let bodyText = try #require(await readerView.renderedChapterText())
        #expect(bodyText.contains("Visible paragraph after self-closing title."))
        #expect(bodyText.contains("Second line."))
        let docTitle = try await readerView.webView.evaluateJavaScript(
            "document.title",
            in: nil,
            contentWorld: EPUBReaderView.hostWorld
        ) as? String
        #expect(docTitle?.isEmpty == true, "document.title swallowed chapter markup: \(docTitle ?? "<nil>")")
    }

    @Test func darkAppearanceRendersReadableUncoloredEPUBTextWithColorScheme() async throws {
        let dir = try TestEPUBBuilder.makeTempDir(prefix: "DD-Reg-DarkMode")
        defer { try? FileManager.default.removeItem(at: dir) }

        let xhtml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml">
        <head><title>Plain Uncolored Chapter</title></head>
        <body><p>Dark mode readable prose.</p></body>
        </html>
        """
        let url = try TestEPUBBuilder.makeEPUB(
            in: dir,
            filename: "uncolored.epub",
            title: "Plain Book",
            chapters: [TestEPUBChapter(id: "c1", href: "c1.xhtml", title: "One", xhtml: xhtml)]
        )

        let session = EPUBSession()
        try session.open(url)
        let readerView = EPUBReaderView(session: session)
        let dark = try #require(NSAppearance(named: .darkAqua))
        let window = hostInOffscreenWindow(readerView, appearance: dark)
        defer { window.close() }

        try await waitForLoadedText(in: readerView)

        let darkStyles = try #require(await readerView.webView.evaluateJavaScript(
            """
            (() => {
              const rootStyle = getComputedStyle(document.documentElement);
              const bodyStyle = getComputedStyle(document.body);
              return {
                colorScheme: rootStyle.colorScheme,
                rootBg: rootStyle.backgroundColor,
                bodyColor: bodyStyle.color
              };
            })()
            """,
            in: nil,
            contentWorld: EPUBReaderView.hostWorld
        ) as? [String: String])

        let colorScheme = darkStyles["colorScheme"] ?? ""
        #expect(colorScheme.contains("dark"), "Expected color-scheme supporting dark, got: \(colorScheme)")

        let bodyColor = try #require(parseRGBAComponents(darkStyles["bodyColor"] ?? ""))
        #expect(bodyColor.r > 180 && bodyColor.g > 180 && bodyColor.b > 180,
                "Expected light text in dark appearance, got \(darkStyles["bodyColor"] ?? "<nil>")")

        let rootBg = try #require(parseRGBAComponents(darkStyles["rootBg"] ?? ""))
        #expect(rootBg.a >= 0.99 && rootBg.r < 80 && rootBg.g < 80 && rootBg.b < 80,
                "Expected opaque dark background in dark appearance, got \(darkStyles["rootBg"] ?? "<nil>")")

        // Switch to light appearance and confirm dark text on opaque light background
        window.appearance = NSAppearance(named: .aqua)
        window.displayIfNeeded()
        try await Task.sleep(for: .milliseconds(100))

        let lightStyles = try #require(await readerView.webView.evaluateJavaScript(
            """
            (() => {
              const rootStyle = getComputedStyle(document.documentElement);
              const bodyStyle = getComputedStyle(document.body);
              return {
                rootBg: rootStyle.backgroundColor,
                bodyColor: bodyStyle.color
              };
            })()
            """,
            in: nil,
            contentWorld: EPUBReaderView.hostWorld
        ) as? [String: String])

        let lightBodyColor = try #require(parseRGBAComponents(lightStyles["bodyColor"] ?? ""))
        #expect(lightBodyColor.r < 80 && lightBodyColor.g < 80 && lightBodyColor.b < 80,
                "Expected dark text in light appearance, got \(lightStyles["bodyColor"] ?? "<nil>")")
        let lightRootBg = try #require(parseRGBAComponents(lightStyles["rootBg"] ?? ""))
        #expect(lightRootBg.a >= 0.99 && lightRootBg.r > 200 && lightRootBg.g > 200 && lightRootBg.b > 200,
                "Expected opaque light background in light appearance, got \(lightStyles["rootBg"] ?? "<nil>")")
    }

    @Test func epubModeDisablesAssistantAndCompanionMenusAndToolbarButton() {
        _ = NSApplication.shared
        let dummy = NSObject()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }

        let toolbar = MainToolbar(actions: .init(
            target: dummy,
            library: #selector(NSObject.copy),
            outline: #selector(NSObject.copy),
            history: #selector(NSObject.copy),
            recent: #selector(NSObject.copy),
            open: #selector(NSObject.copy),
            mode: #selector(NSObject.copy),
            window: window,
            find: #selector(NSObject.copy),
            notes: #selector(NSObject.copy),
            assistant: #selector(NSObject.copy)
        ))
        window.toolbar = toolbar.toolbar

        // In EPUB mode, DD助手 toolbar button is disabled (even across toolbar customization)
        toolbar.update(
            documentName: "Book Title",
            canGoBack: false,
            canGoForward: false,
            inLibrary: false,
            pdfControlsEnabled: false
        )
        _ = toolbar.toolbar(toolbar.toolbar, itemForItemIdentifier: MainToolbar.ID.assistant, willBeInsertedIntoToolbar: true)
        #expect(toolbar.assistantButton.isEnabled == false)

        // In Library or PDF mode, DD助手 toolbar button is enabled again
        toolbar.update(
            documentName: nil,
            canGoBack: false,
            canGoForward: false,
            inLibrary: true,
            pdfControlsEnabled: true
        )
        #expect(toolbar.assistantButton.isEnabled == true)

        toolbar.update(
            documentName: "Paper.pdf",
            canGoBack: false,
            canGoForward: false,
            inLibrary: false,
            pdfControlsEnabled: true
        )
        #expect(toolbar.assistantButton.isEnabled == true)

        // Verify ReaderDocumentState EPUB disabled app actions cover DD助手 & 精灵
        let epubDisabled = ReaderDocumentState.pdfOnlyApplicationActionsInEPUB
        #expect(epubDisabled.contains("toggleAssistant"))
        #expect(epubDisabled.contains("newAssistantChat"))
        #expect(epubDisabled.contains("toggleLive2DPrototype"))
        #expect(epubDisabled.contains("talkToCompanion"))
    }

    @Test func containerBlockHoverReadoutExcludesSiblingHeadingText() async throws {
        let dir = try TestEPUBBuilder.makeTempDir(prefix: "DD-Reg-AozoraHeading")
        defer { try? FileManager.default.removeItem(at: dir) }

        let xhtml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml" xml:lang="ja">
        <head>
          <title>坊っちゃん</title>
          <style>body { writing-mode: vertical-rl; font-family: serif; margin: 32px; }</style>
        </head>
        <body>
          <div class="main_text">
            <h3 class="naka-midashi">一</h3>
            親譲りの<ruby>無鉄砲<rt>むてっぽう</rt></ruby>で小供の時から損ばかりしている。
          </div>
        </body>
        </html>
        """
        let url = try TestEPUBBuilder.makeEPUB(
            in: dir,
            filename: "botchan.epub",
            title: "坊っちゃん",
            language: "ja",
            chapters: [TestEPUBChapter(id: "c1", href: "c1.xhtml", title: "一", xhtml: xhtml)]
        )

        let session = EPUBSession()
        try session.open(url)
        let readerView = EPUBReaderView(session: session)
        let window = hostInOffscreenWindow(readerView)
        defer { window.close() }

        try await waitForLoadedText(in: readerView)

        let point = try #require(await readerView.pointInView(forFirstOccurrenceOf: "無鉄砲"))
        let hit = try #require(await readerView.inspectWordAndSentence(at: point))
        #expect(hit.word.contains("無鉄砲") || hit.word.contains("無"))
        #expect(!hit.word.contains("むてっぽう"))
        #expect(hit.sentence == "親譲りの無鉄砲で小供の時から損ばかりしている。",
                "Heading text leaked into bottom bar sentence: \(hit.sentence)")
    }

    // MARK: - P10 Round-2 Acceptance Fixes (Failing-First Reproductions)

    private func wcagContrastRatio(
        fg: (r: Int, g: Int, b: Int),
        bg: (r: Int, g: Int, b: Int)
    ) -> Double {
        func linearize(_ channel: Int) -> Double {
            let s = Double(channel) / 255.0
            return s <= 0.03928 ? (s / 12.92) : pow((s + 0.055) / 1.055, 2.4)
        }
        func luminance(_ c: (r: Int, g: Int, b: Int)) -> Double {
            0.2126 * linearize(c.r) + 0.7152 * linearize(c.g) + 0.0722 * linearize(c.b)
        }
        let l1 = luminance(fg)
        let l2 = luminance(bg)
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    @Test func switchingPDFToEPUBAndBackToPDFWithAssistantOpenDoesNotConflict() throws {
        _ = NSApplication.shared

        @MainActor
        final class StateHost {
            var documentState = ReaderDocumentState()
        }

        let host = StateHost()
        let window = ReadingWindow(
            contentRect: NSRect(x: 0, y: 0, width: 940, height: 700),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }

        let dir = try TestEPUBBuilder.makeTempDir(prefix: "DD-Reg-PDFEPUBCrash")
        defer { try? FileManager.default.removeItem(at: dir) }

        let history = ReadingHistory(storageURL: dir.appendingPathComponent("history.json"))
        let notes = NoteStore(storageURL: dir.appendingPathComponent("notes.json"))
        let reader = Reader(history: history, notes: notes)
        let workspace = ReadingWorkspace(reader: reader)
        let assistantSession = AssistantSession()
        let assistantPanel = AssistantPanel(session: assistantSession)

        var observedOnWaiting: [ActiveDocumentKind] = []
        assistantPanel.onWaiting = { _ in
            // Mirrors Application.updateNotesButton() reading `activeDocument` synchronously during viewDidUnhide -> render().
            observedOnWaiting.append(host.documentState.activeDocument)
        }
        workspace.installAssistant(assistantPanel)
        workspace.showAssistant()

        let epubSession = EPUBSession()
        let epubView = EPUBReaderView(session: epubSession)
        let libraryView = NSView(frame: NSRect(x: 0, y: 0, width: 940, height: 700))

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 940, height: 700))
        workspace.frame = container.bounds
        epubView.frame = container.bounds
        libraryView.frame = container.bounds
        container.addSubview(workspace)
        container.addSubview(epubView)
        container.addSubview(libraryView)
        window.contentView = container

        // 1. PDF open with DD助手 visible
        host.documentState.activatePDF(window: window, workspace: workspace, epubReaderView: epubView, libraryView: libraryView)
        #expect(host.documentState.activeDocument == .pdf)
        #expect(!workspace.isHidden)
        #expect(workspace.assistantOpen)

        // 2. Switch to EPUB (hides workspace + assistantPanel)
        host.documentState.activateEPUB(window: window, workspace: workspace, epubReaderView: epubView, libraryView: libraryView)
        #expect(host.documentState.activeDocument == .epub)
        #expect(workspace.isHidden)
        #expect(!epubView.isHidden)

        // 3. Switch back to PDF (unhides workspace -> AssistantPanel.viewDidUnhide -> render -> onWaiting reads activeDocument)
        observedOnWaiting.removeAll()
        host.documentState.activatePDF(window: window, workspace: workspace, epubReaderView: epubView, libraryView: libraryView)
        #expect(host.documentState.activeDocument == .pdf)
        #expect(!workspace.isHidden)
        #expect(epubView.isHidden)
        #expect(observedOnWaiting.contains(.pdf))

        // 4. EPUB -> Library -> EPUB -> PDF round trip also stays safe
        host.documentState.activateEPUB(window: window, workspace: workspace, epubReaderView: epubView, libraryView: libraryView)
        host.documentState.showLibrary(window: window, workspace: workspace, epubReaderView: epubView, libraryView: libraryView)
        host.documentState.hideLibrary(window: window, workspace: workspace, epubReaderView: epubView, libraryView: libraryView)
        host.documentState.activatePDF(window: window, workspace: workspace, epubReaderView: epubView, libraryView: libraryView)
        #expect(host.documentState.activeDocument == .pdf)
        #expect(!workspace.isHidden)
    }

    @Test func hoverAndLookupAgreeAcrossNestedWrappersAndSublistItems() async throws {
        let dir = try TestEPUBBuilder.makeTempDir(prefix: "DD-Reg-NestedHover")
        defer { try? FileManager.default.removeItem(at: dir) }

        let xhtml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml" xml:lang="en">
        <head><title>Nested</title><style>body{font-size:20px}</style></head>
        <body>
          <ul><li><p>Alpha the quick fox jumps.</p></li><li>Bravo a lazy dog sleeps.</li></ul>
          <blockquote><p>Charlie quoted words appear.</p></blockquote>
          <blockquote><div>Delta boxed quote speaks.</div></blockquote>
          <ul><li><div>Echo wrapped item works.</div></li></ul>
          <table><tr><td><div>Foxtrot cell content here.</div></td></tr></table>
          <dl><dt>Golf term</dt><dd><div>Hotel definition body text.</div></dd></dl>
          <ul><li><section><span>India section item text.</span></section></li></ul>
          <blockquote><header>Juliett quote header line.</header></blockquote>
          <ul><li>Kilo outer item<ul><li>Lima inner item.</li></ul>Mike trailing words.</li></ul>
          <div><h3>November heading</h3>Oscar loose text after heading.<p>Papa paragraph follows.</p></div>
          <figure><figcaption><div>Sierra caption text.</div></figcaption></figure>
          <blockquote>Uniform direct quote.<p>Victor nested paragraph.</p></blockquote>
          <p>Whiskey has <span>a nested <em>inline</em></span> part.</p>
        </body>
        </html>
        """

        let url = try TestEPUBBuilder.makeEPUB(
            in: dir,
            filename: "nested-hover.epub",
            title: "Nested Structures",
            chapters: [TestEPUBChapter(id: "c0", href: "c0.xhtml", title: "Chapter 1", xhtml: xhtml)]
        )

        let session = EPUBSession()
        try session.open(url)
        let readerView = EPUBReaderView(session: session)
        let window = hostInOffscreenWindow(readerView, size: CGSize(width: 900, height: 1100))
        defer { window.close() }

        try await waitForLoadedText(in: readerView)

        let cases: [(word: String, sentence: String)] = [
            ("boxed", "Delta boxed quote speaks."),
            ("wrapped", "Echo wrapped item works."),
            ("cell", "Foxtrot cell content here."),
            ("definition", "Hotel definition body text."),
            ("section", "India section item text."),
            ("header", "Juliett quote header line."),
            ("caption", "Sierra caption text."),
            ("outer", "Kilo outer item"),
            ("inner", "Lima inner item."),
            ("trailing", "Mike trailing words."),
            ("loose", "Oscar loose text after heading."),
            ("direct", "Uniform direct quote."),
            ("nested", "Victor nested paragraph."),
            ("inline", "Whiskey has a nested inline part.")
        ]

        for entry in cases {
            let point = try #require(
                await readerView.pointInView(forFirstOccurrenceOf: entry.word),
                "Could not locate '\(entry.word)'"
            )
            let hoverHit = try #require(
                await readerView.inspectWordAndSentence(at: point),
                "Hover returned nil for '\(entry.word)'"
            )
            #expect(hoverHit.word == entry.word, "Hover word mismatch for '\(entry.word)': got '\(hoverHit.word)'")
            #expect(hoverHit.sentence == entry.sentence,
                    "Hover sentence mismatch for '\(entry.word)': got '\(hoverHit.sentence)' expected '\(entry.sentence)'")

            let lookupTarget = try #require(
                await readerView.inspectLookupTarget(at: point, isHover: false),
                "Lookup returned nil for '\(entry.word)'"
            )
            #expect(lookupTarget.text == entry.word)
            #expect(lookupTarget.sentence == entry.sentence,
                    "Lookup sentence mismatch for '\(entry.word)': got '\(lookupTarget.sentence ?? "<nil>")' expected '\(entry.sentence)'")
        }
    }

    @Test func darkAppearanceMaintainsReadableContrastForPartialAuthorColors() async throws {
        let dir = try TestEPUBBuilder.makeTempDir(prefix: "DD-Reg-DarkColors")
        defer { try? FileManager.default.removeItem(at: dir) }

        let styles: [(name: String, css: String)] = [
            ("none", ""),
            ("bodyblack", "body{color:#000}"),
            ("p222", "p{color:#222}"),
            ("bgwhite", "body{background:#fff}"),
            ("bgsepia", "body{background-color:#f4ecd8}"),
            ("htmlwhite", "html{background-color:#ffffff}"),
            ("linkblue", "a{color:#0000ee}"),
            ("divbg", "div{background:#eee}"),
            ("gutenberg", "body{margin:5%} h1,h2{text-align:center;color:#000000}")
        ]

        let chapters: [TestEPUBChapter] = styles.enumerated().map { idx, item in
            let xhtml = """
            <?xml version="1.0" encoding="UTF-8"?>
            <html xmlns="http://www.w3.org/1999/xhtml" xml:lang="en">
            <head><title>\(item.name)</title><style>\(item.css)</style></head>
            <body>
              <h2>\(item.name)</h2>
              <p>Plain paragraph text should be readable.</p>
              <p><a href="#a">A link to read</a></p>
              <div><blockquote>Quoted line here.</blockquote></div>
              <svg width="20" height="20" viewBox="0 0 20 20"><rect id="svg-rect" width="20" height="20" fill="#ffffff"/></svg>
            </body>
            </html>
            """
            return TestEPUBChapter(id: "c\(idx)", href: "c\(idx).xhtml", title: item.name, xhtml: xhtml)
        }

        let url = try TestEPUBBuilder.makeEPUB(
            in: dir,
            filename: "colors-contrast.epub",
            title: "Colors Contrast",
            chapters: chapters
        )

        let session = EPUBSession()
        try session.open(url)
        let readerView = EPUBReaderView(session: session)
        let dark = try #require(NSAppearance(named: .darkAqua))
        let window = hostInOffscreenWindow(readerView, appearance: dark)
        defer { window.close() }

        let inspectContrastJS = """
        (() => {
          function parseRGBA(str) {
            const m = /rgba?\\(\\s*(\\d+(?:\\.\\d+)?)\\s*,\\s*(\\d+(?:\\.\\d+)?)\\s*,\\s*(\\d+(?:\\.\\d+)?)(?:\\s*,\\s*(\\d+(?:\\.\\d+)?))?\\s*\\)/i.exec(str || '');
            if (!m) return { r: 0, g: 0, b: 0, a: 0 };
            return { r: parseFloat(m[1]), g: parseFloat(m[2]), b: parseFloat(m[3]), a: m[4] !== undefined ? parseFloat(m[4]) : 1 };
          }
          function composite(top, bottom) {
            const a = top.a + bottom.a * (1 - top.a);
            if (a <= 0) return { r: 0, g: 0, b: 0, a: 0 };
            return {
              r: Math.round((top.r * top.a + bottom.r * bottom.a * (1 - top.a)) / a),
              g: Math.round((top.g * top.a + bottom.g * bottom.a * (1 - top.a)) / a),
              b: Math.round((top.b * top.a + bottom.b * bottom.a * (1 - top.a)) / a),
              a: a
            };
          }
          function effectiveBg(el, canvasFallback) {
            const chain = [];
            let cur = el;
            while (cur && cur.nodeType === 1) {
              chain.push(parseRGBA(getComputedStyle(cur).backgroundColor));
              cur = cur.parentElement;
            }
            let bg = canvasFallback;
            for (let i = chain.length - 1; i >= 0; i--) {
              if (chain[i].a > 0) bg = composite(chain[i], bg);
            }
            return bg;
          }
          const isDark = window.matchMedia('(prefers-color-scheme: dark)').matches;
          const fallback = isDark ? { r: 30, g: 30, b: 30, a: 1 } : { r: 255, g: 255, b: 255, a: 1 };
          const result = {};
          for (const sel of ['h2', 'p', 'a', 'blockquote']) {
            const el = document.querySelector(sel);
            if (!el) continue;
            const fg = parseRGBA(getComputedStyle(el).color);
            const bg = effectiveBg(el, fallback);
            result[sel] = {
              fg: `rgb(${Math.round(fg.r)}, ${Math.round(fg.g)}, ${Math.round(fg.b)})`,
              bg: `rgb(${Math.round(bg.r)}, ${Math.round(bg.g)}, ${Math.round(bg.b)})`
            };
          }
          const rect = document.getElementById('svg-rect');
          result.svgFill = rect ? getComputedStyle(rect).fill : '';
          return result;
        })()
        """

        for (idx, item) in styles.enumerated() {
            if idx > 0 {
                session.goToChapter(idx)
            }
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(5)
            while clock.now < deadline {
                if let h2 = try? await readerView.webView.evaluateJavaScript(
                    "document.querySelector('h2')?.textContent || ''",
                    in: nil,
                    contentWorld: EPUBReaderView.hostWorld
                ) as? String, h2 == item.name {
                    break
                }
                try await Task.sleep(for: .milliseconds(25))
            }
            try await Task.sleep(for: .milliseconds(80))

            let stylesMap = try #require(
                await readerView.webView.evaluateJavaScript(
                    inspectContrastJS,
                    in: nil,
                    contentWorld: EPUBReaderView.hostWorld
                ) as? [String: Any]
            )
            for tag in ["h2", "p", "a", "blockquote"] {
                let pair = try #require(stylesMap[tag] as? [String: String], "Missing \(tag) in \(item.name)")
                let fg = try #require(parseRGBAComponents(pair["fg"] ?? ""))
                let bg = try #require(parseRGBAComponents(pair["bg"] ?? ""))
                let ratio = wcagContrastRatio(fg: (fg.r, fg.g, fg.b), bg: (bg.r, bg.g, bg.b))
                #expect(
                    ratio >= 4.5,
                    "Dark mode contrast too low for \(item.name) <\(tag)>: fg=\(pair["fg"] ?? "") on bg=\(pair["bg"] ?? "") (ratio=\(String(format: "%.2f", ratio)))"
                )
            }
            let svgFill = (stylesMap["svgFill"] as? String) ?? ""
            #expect(svgFill.contains("255"), "SVG rect fill should remain untouched in \(item.name), got '\(svgFill)'")
        }

        // Switch dynamically to Light appearance on bgsepia (c4) and confirm author sepia bg + readable dark text restore
        session.goToChapter(4)
        let deadline = ContinuousClock().now + .seconds(5)
        while ContinuousClock().now < deadline {
            if let h2 = try? await readerView.webView.evaluateJavaScript(
                "document.querySelector('h2')?.textContent || ''",
                in: nil,
                contentWorld: EPUBReaderView.hostWorld
            ) as? String, h2 == "bgsepia" {
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        window.appearance = NSAppearance(named: .aqua)
        window.displayIfNeeded()
        try await Task.sleep(for: .milliseconds(150))

        let lightMap = try #require(
            await readerView.webView.evaluateJavaScript(
                inspectContrastJS,
                in: nil,
                contentWorld: EPUBReaderView.hostWorld
            ) as? [String: Any]
        )
        let lightP = try #require(lightMap["p"] as? [String: String])
        let lightFg = try #require(parseRGBAComponents(lightP["fg"] ?? ""))
        let lightBg = try #require(parseRGBAComponents(lightP["bg"] ?? ""))
        #expect(lightBg.r == 244 && lightBg.g == 236 && lightBg.b == 216,
                "Expected author sepia bg restored in Light mode, got \(lightP["bg"] ?? "")")
        #expect(wcagContrastRatio(fg: (lightFg.r, lightFg.g, lightFg.b), bg: (lightBg.r, lightBg.g, lightBg.b)) >= 4.5)
    }

    // MARK: - P10 Round-3 Acceptance Fixes (Failing-First Reproductions)

    @Test func darkAppearanceAdaptsModernCSSColorSpacesOklchColorFunctionAndLab() async throws {
        let dir = try TestEPUBBuilder.makeTempDir(prefix: "DD-Reg-ModernColors")
        defer { try? FileManager.default.removeItem(at: dir) }

        let chapters: [(name: String, css: String)] = [
            ("oklch-text", "body{font-size:20px} p,h2{color:oklch(0.2 0 0)} a{color:oklch(0.35 0.2 265)}"),
            ("color-fn", "body{font-size:20px} p,h2{color:color(srgb 0.05 0.05 0.05)}"),
            ("lab-text", "body{font-size:20px} p,h2{color:lab(8% 0 0)}"),
            ("oklch-bg", "body{font-size:20px} body{background:oklch(0.98 0.01 90)}")
        ]

        let epubChapters = chapters.enumerated().map { idx, item in
            let xhtml = """
            <?xml version="1.0" encoding="UTF-8"?>
            <html xmlns="http://www.w3.org/1999/xhtml" xml:lang="en">
            <head><title>\(item.name)</title><style>\(item.css)</style></head>
            <body>
              <h2>\(item.name)</h2>
              <p>Body paragraph with a <a href="#x">link here</a> and <em>emphasis</em>.</p>
            </body>
            </html>
            """
            return TestEPUBChapter(id: "m\(idx)", href: "m\(idx).xhtml", title: item.name, xhtml: xhtml)
        }

        let url = try TestEPUBBuilder.makeEPUB(
            in: dir,
            filename: "modern-colors.epub",
            title: "Modern Colors",
            chapters: epubChapters
        )

        let session = EPUBSession()
        try session.open(url)
        let readerView = EPUBReaderView(session: session)
        let dark = try #require(NSAppearance(named: .darkAqua))
        let window = hostInOffscreenWindow(readerView, appearance: dark)
        defer { window.close() }

        let inspectViaCanvasJS = """
        (() => {
          const cv = document.createElement('canvas');
          cv.width = 1; cv.height = 1;
          const ctx = cv.getContext('2d');
          function toRGBA(str) {
            if (!str || str === 'transparent' || str === 'rgba(0, 0, 0, 0)') return { r: 0, g: 0, b: 0, a: 0 };
            ctx.clearRect(0, 0, 1, 1);
            ctx.fillStyle = 'rgba(0, 0, 0, 0)';
            ctx.fillStyle = str;
            ctx.fillRect(0, 0, 1, 1);
            const d = ctx.getImageData(0, 0, 1, 1).data;
            return { r: d[0], g: d[1], b: d[2], a: d[3] / 255 };
          }
          function composite(top, bottom) {
            const a = top.a + bottom.a * (1 - top.a);
            if (a <= 0) return { r: 0, g: 0, b: 0, a: 0 };
            return {
              r: Math.round((top.r * top.a + bottom.r * bottom.a * (1 - top.a)) / a),
              g: Math.round((top.g * top.a + bottom.g * bottom.a * (1 - top.a)) / a),
              b: Math.round((top.b * top.a + bottom.b * bottom.a * (1 - top.a)) / a),
              a: a
            };
          }
          function effectiveBg(el) {
            const chain = [];
            let cur = el;
            while (cur && cur.nodeType === 1) {
              chain.push(toRGBA(getComputedStyle(cur).backgroundColor));
              cur = cur.parentElement;
            }
            let bg = { r: 30, g: 30, b: 30, a: 1 };
            for (let i = chain.length - 1; i >= 0; i--) {
              if (chain[i].a > 0) bg = composite(chain[i], bg);
            }
            return bg;
          }
          const out = {};
          for (const sel of ['h2', 'p', 'a']) {
            const el = document.querySelector(sel);
            if (!el) continue;
            const fg = toRGBA(getComputedStyle(el).color);
            const bg = effectiveBg(el);
            out[sel] = {
              fg: `rgb(${fg.r}, ${fg.g}, ${fg.b})`,
              bg: `rgb(${bg.r}, ${bg.g}, ${bg.b})`
            };
          }
          return out;
        })()
        """

        for (idx, item) in chapters.enumerated() {
            if idx > 0 { session.goToChapter(idx) }
            let deadline = ContinuousClock().now + .seconds(5)
            while ContinuousClock().now < deadline {
                if let h2 = try? await readerView.webView.evaluateJavaScript(
                    "document.querySelector('h2')?.textContent || ''",
                    in: nil,
                    contentWorld: EPUBReaderView.hostWorld
                ) as? String, h2 == item.name {
                    break
                }
                try await Task.sleep(for: .milliseconds(25))
            }
            try await Task.sleep(for: .milliseconds(80))

            let map = try #require(await readerView.webView.evaluateJavaScript(
                inspectViaCanvasJS,
                in: nil,
                contentWorld: EPUBReaderView.hostWorld
            ) as? [String: Any])
            for tag in ["h2", "p", "a"] {
                let pair = try #require(map[tag] as? [String: String])
                let fg = try #require(parseRGBAComponents(pair["fg"] ?? ""))
                let bg = try #require(parseRGBAComponents(pair["bg"] ?? ""))
                let ratio = wcagContrastRatio(fg: (fg.r, fg.g, fg.b), bg: (bg.r, bg.g, bg.b))
                #expect(
                    ratio >= 4.5,
                    "Dark mode contrast too low for \(item.name) <\(tag)>: fg=\(pair["fg"] ?? "") on bg=\(pair["bg"] ?? "") (ratio=\(String(format: "%.2f", ratio)))"
                )
            }
        }
    }

    @Test func darkAppearancePreservesBackgroundImagesAndGradientsWithReadableLightMode() async throws {
        let dir = try TestEPUBBuilder.makeTempDir(prefix: "DD-Reg-DarkBgImages")
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1x1 white PNG and 1x1 dark navy PNG as valid data URIs (allowed by EPUBSanitizer)
        let lightPNG = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8/5+hHgAHggJ/PchI7wAAAABJRU5ErkJggg=="
        let darkPNG = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYGD4DwABBAEAgPjicAAAAABJRU5ErkJggg=="

        let chapters: [(name: String, css: String, body: String, expectDarkText: Bool)] = [
            (
                "light-image-body",
                "body{font-size:20px;background:url(\(lightPNG))}",
                "<h2>light-image-body</h2><p>Body paragraph on light image with <a href=\"#x\">link</a>.</p>",
                true
            ),
            (
                "dark-image-body",
                "body{font-size:20px;background:url(\(darkPNG));color:#fff}",
                "<h2>dark-image-body</h2><p>Body paragraph on dark image.</p>",
                false
            ),
            (
                "light-image-div",
                "body{font-size:20px} .o{background:url(\(lightPNG));padding:20px}",
                "<h2>light-image-div</h2><div class=\"o\"><p>Words placed over a light picture.</p></div><p class=\"after\">Plain after.</p>",
                true
            ),
            (
                "light-gradient-body",
                "body{font-size:20px;background:linear-gradient(#fff,#eee);color:#111}",
                "<h2>light-gradient-body</h2><p>Body paragraph on gradient with <a href=\"#x\">link</a>.</p>",
                true
            )
        ]

        let epubChapters = chapters.enumerated().map { idx, item in
            let xhtml = """
            <?xml version="1.0" encoding="UTF-8"?>
            <html xmlns="http://www.w3.org/1999/xhtml" xml:lang="en">
            <head><title>\(item.name)</title><style>\(item.css)</style></head>
            <body>\(item.body)</body>
            </html>
            """
            return TestEPUBChapter(id: "b\(idx)", href: "b\(idx).xhtml", title: item.name, xhtml: xhtml)
        }

        let url = try TestEPUBBuilder.makeEPUB(
            in: dir,
            filename: "bg-images-gradients.epub",
            title: "Background Images and Gradients",
            chapters: epubChapters
        )

        let session = EPUBSession()
        try session.open(url)
        let readerView = EPUBReaderView(session: session)
        let dark = try #require(NSAppearance(named: .darkAqua))
        let window = hostInOffscreenWindow(readerView, appearance: dark)
        defer { window.close() }

        let inspectBgChapterJS = """
        (() => {
          const p = document.querySelector('p');
          const after = document.querySelector('.after');
          const divO = document.querySelector('.o');
          const bodyStyle = getComputedStyle(document.body);
          const rootStyle = getComputedStyle(document.documentElement);
          return {
            colorScheme: rootStyle.colorScheme,
            rootBg: rootStyle.backgroundColor,
            bodyBgImg: bodyStyle.backgroundImage,
            divBgImg: divO ? getComputedStyle(divO).backgroundImage : '',
            pColor: p ? getComputedStyle(p).color : '',
            afterColor: after ? getComputedStyle(after).color : ''
          };
        })()
        """

        for (idx, item) in chapters.enumerated() {
            if idx > 0 { session.goToChapter(idx) }
            let deadline = ContinuousClock().now + .seconds(5)
            while ContinuousClock().now < deadline {
                if let h2 = try? await readerView.webView.evaluateJavaScript(
                    "document.querySelector('h2')?.textContent || ''",
                    in: nil,
                    contentWorld: EPUBReaderView.hostWorld
                ) as? String, h2 == item.name {
                    break
                }
                try await Task.sleep(for: .milliseconds(25))
            }
            try await Task.sleep(for: .milliseconds(80))

            let info = try #require(await readerView.webView.evaluateJavaScript(
                inspectBgChapterJS,
                in: nil,
                contentWorld: EPUBReaderView.hostWorld
            ) as? [String: String])

            let pColor = try #require(parseRGBAComponents(info["pColor"] ?? ""))
            if item.expectDarkText {
                #expect(pColor.r < 80 && pColor.g < 80 && pColor.b < 80,
                        "Expected dark readable text over light bg image/gradient in \(item.name), got \(info["pColor"] ?? "")")
                if let afterStr = info["afterColor"], !afterStr.isEmpty {
                    let afterColor = try #require(parseRGBAComponents(afterStr))
                    #expect(afterColor.r < 80 && afterColor.g < 80 && afterColor.b < 80,
                            "Expected dark readable trailing text in \(item.name), got \(afterStr)")
                }
            } else {
                #expect(pColor.r > 200 && pColor.g > 200 && pColor.b > 200,
                        "Expected author white text preserved over dark bg image in \(item.name), got \(info["pColor"] ?? "")")
            }

            if item.name == "light-image-div" {
                #expect((info["divBgImg"] ?? "").contains("url("), "Background image on .o must stay unchanged")
            } else if item.name == "light-gradient-body" {
                #expect((info["bodyBgImg"] ?? "").contains("gradient"), "Gradient background must stay unchanged")
            } else {
                #expect((info["bodyBgImg"] ?? "").contains("url("), "Background image on body must stay unchanged")
            }
        }
    }
}
