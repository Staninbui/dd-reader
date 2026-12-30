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
}
