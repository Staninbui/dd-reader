import AppKit
import Foundation
import Network
import os
import PDFKit
import Testing
import WebKit
@testable import DDReader

@MainActor
@Suite(.serialized, .exclusive)
struct EPUBTests {
    private func hostInOffscreenWindow(_ view: EPUBReaderView, size: CGSize = CGSize(width: 820, height: 640)) -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        view.frame = NSRect(origin: .zero, size: size)
        view.autoresizingMask = [.width, .height]
        window.contentView = view
        window.layoutIfNeeded()
        return window
    }

    private func waitForChapterText(_ substring: String, in view: EPUBReaderView) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(10)
        while clock.now < deadline {
            if let text = await view.renderedChapterText(), text.contains(substring) {
                return
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        let finalText = await view.renderedChapterText() ?? "<nil>"
        Issue.record("Timed out waiting for chapter text containing '\(substring)'; got: \(finalText.prefix(200))")
    }

    private func makePDF(pages: Int, in dir: URL) throws -> URL {
        var box = CGRect(x: 0, y: 0, width: 400, height: 500)
        let url = dir.appendingPathComponent("baseline-\(pages).pdf")
        let context = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
        for page in 1...pages {
            context.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            ("Baseline PDF page \(page)" as NSString).draw(
                at: CGPoint(x: 40, y: 420),
                withAttributes: [.font: NSFont.systemFont(ofSize: 14)]
            )
            NSGraphicsContext.restoreGraphicsState()
            context.endPDFPage()
        }
        context.closePDF()
        return url
    }

    // MARK: - Test 1: Two distinct layouts, navigation, font sizing, and cursor hit-testing

    @Test func twoDistinctLayoutsOpenNavigateResizeAndHitTest() async throws {
        let dir = try TestEPUBBuilder.makeTempDir(prefix: "DD-EPUB-layouts")
        defer { try? FileManager.default.removeItem(at: dir) }

        // Fixture A: Literary novel (EPUB 3 Nav, serif CSS, drop-cap & blockquote, English + accented Latin + Chinese)
        let novelURL = try TestEPUBBuilder.makeEPUB(
            in: dir,
            filename: "novel.epub",
            title: "Literary Novel",
            language: "en",
            chapters: [
                TestEPUBChapter(
                    id: "ch1",
                    href: "ch1.xhtml",
                    title: "Prologue",
                    xhtml: """
                    <?xml version="1.0" encoding="UTF-8"?>
                    <html xmlns="http://www.w3.org/1999/xhtml">
                    <head>
                      <title>Prologue</title>
                      <link rel="stylesheet" type="text/css" href="novel.css"/>
                    </head>
                    <body>
                      <h1>Prologue</h1>
                      <p class="lead">She read a naïve résumé in Paris. Fig. 4 shows 3.14 works well.</p>
                      <blockquote><p>注意力机制让模型在长句里也能找到关键的词。</p></blockquote>
                    </body>
                    </html>
                    """
                ),
                TestEPUBChapter(
                    id: "ch2",
                    href: "ch2.xhtml",
                    title: "Chapter Two",
                    xhtml: """
                    <?xml version="1.0" encoding="UTF-8"?>
                    <html xmlns="http://www.w3.org/1999/xhtml">
                    <head><title>Chapter Two</title><link rel="stylesheet" type="text/css" href="novel.css"/></head>
                    <body><h1>Chapter Two</h1><p>Second chapter content arrives here.</p></body>
                    </html>
                    """
                )
            ],
            extraFiles: [(
                "novel.css",
                Data("body { font-family: Georgia, serif; margin: 40px; line-height: 1.6; } .lead::first-letter { font-size: 1.4em; } blockquote { font-style: italic; }".utf8),
                8
            )],
            tocStyle: .epub3Nav
        )

        // Fixture B: Technical manual (EPUB 2 NCX, dc:language = ja, sans-serif CSS, table, pre/code, <ruby><rt>)
        let manualURL = try TestEPUBBuilder.makeEPUB(
            in: dir,
            filename: "manual.epub",
            title: "Technical Manual",
            language: "ja",
            chapters: [
                TestEPUBChapter(
                    id: "sec1",
                    href: "sec1.xhtml",
                    title: "第1章 基礎",
                    xhtml: """
                    <?xml version="1.0" encoding="UTF-8"?>
                    <html xmlns="http://www.w3.org/1999/xhtml">
                    <head>
                      <title>第1章</title>
                      <link rel="stylesheet" type="text/css" href="manual.css"/>
                    </head>
                    <body>
                      <h1>第1章</h1>
                      <p>注意機構を用いた翻訳モデルは、長い文でも精度が落ちにくい。</p>
                      <p><ruby>漢<rt>かん</rt>字<rt>じ</rt></ruby>の読み方を確認する。</p>
                      <p>Smith et al. proved the lemma cleanly.</p>
                      <table><tr><th>Term</th><th>Value</th></tr><tr><td>Alpha</td><td>42</td></tr></table>
                      <pre><code>let x = 1</code></pre>
                    </body>
                    </html>
                    """
                ),
                TestEPUBChapter(
                    id: "sec2",
                    href: "sec2.xhtml",
                    title: "第2章 応用",
                    xhtml: """
                    <?xml version="1.0" encoding="UTF-8"?>
                    <html xmlns="http://www.w3.org/1999/xhtml">
                    <head><title>第2章</title><link rel="stylesheet" type="text/css" href="manual.css"/></head>
                    <body><h1>第2章</h1><p>応用編のテキスト。</p></body>
                    </html>
                    """
                )
            ],
            extraFiles: [(
                "manual.css",
                Data("body { font-family: -apple-system, sans-serif; margin: 48px; } table { border-collapse: collapse; } pre { background: #f4f4f4; }".utf8),
                8
            )],
            tocStyle: .epub2NCX
        )

        // Open Fixture A in offscreen NSWindow
        let session = EPUBSession()
        try session.open(novelURL)
        #expect(session.chapters.count == 2)
        #expect(session.chapterIndex == 0)
        #expect(!session.canGoPrevious)
        #expect(session.canGoNext)

        let readerView = EPUBReaderView(session: session)
        let window = hostInOffscreenWindow(readerView)
        defer { window.close() }

        try await waitForChapterText("naïve", in: readerView)

        // Navigate next / prev / TOC
        session.nextChapter()
        #expect(session.chapterIndex == 1)
        #expect(session.canGoPrevious)
        #expect(!session.canGoNext)
        try await waitForChapterText("Second chapter content", in: readerView)

        session.previousChapter()
        #expect(session.chapterIndex == 0)
        try await waitForChapterText("naïve", in: readerView)

        session.goToChapter(1)
        #expect(session.chapterIndex == 1)
        try await waitForChapterText("Second chapter content", in: readerView)

        session.goToChapter(0)
        try await waitForChapterText("naïve", in: readerView)

        // Font size changes reflect in computed CSS and persist across chapter switches
        let defaultPx = try #require(await readerView.computedRootFontSizePx())
        session.increaseFontSize()
        let increasedSize = session.fontSize
        #expect(increasedSize > 18)
        let clock = ContinuousClock()
        var largerPx = defaultPx
        let resizeDeadline = clock.now + .seconds(3)
        while clock.now < resizeDeadline {
            if let px = await readerView.computedRootFontSizePx(), px > defaultPx + 0.5 {
                largerPx = px
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(largerPx > defaultPx + 0.5)

        session.setFontSize(14)
        #expect(session.fontSize == 14)
        let shrinkDeadline = clock.now + .seconds(3)
        var smallerPx = largerPx
        while clock.now < shrinkDeadline {
            if let px = await readerView.computedRootFontSizePx(), abs(px - 14) < 1.0 {
                smallerPx = px
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(abs(smallerPx - 14) < 1.0)

        session.nextChapter()
        try await waitForChapterText("Second chapter content", in: readerView)
        #expect(session.fontSize == 14)
        let persistedPx = try #require(await readerView.computedRootFontSizePx())
        #expect(abs(persistedPx - 14) < 1.0)

        session.goToChapter(0)
        session.setFontSize(18)
        try await waitForChapterText("naïve", in: readerView)

        // Hit-testing Fixture A: English, accented Latin, abbreviation/decimal sentence, empty margin
        let parisPoint = try #require(await readerView.pointInView(forFirstOccurrenceOf: "Paris"))
        let parisHit = try #require(await readerView.inspectWordAndSentence(at: parisPoint))
        #expect(parisHit.word == "Paris")
        #expect(parisHit.sentence == "She read a naïve résumé in Paris.")

        let naivePoint = try #require(await readerView.pointInView(forFirstOccurrenceOf: "naïve"))
        let naiveHit = try #require(await readerView.inspectWordAndSentence(at: naivePoint))
        #expect(naiveHit.word == "naïve")
        #expect(naiveHit.sentence == "She read a naïve résumé in Paris.")

        let showsPoint = try #require(await readerView.pointInView(forFirstOccurrenceOf: "shows"))
        let showsHit = try #require(await readerView.inspectWordAndSentence(at: showsPoint))
        #expect(showsHit.word == "shows")
        #expect(showsHit.sentence == "Fig. 4 shows 3.14 works well.")

        // Empty margin whitespace returns nil
        let marginHit = await readerView.inspectWordAndSentence(at: NSPoint(x: 4, y: readerView.bounds.height - 80))
        #expect(marginHit == nil)

        // Switch to Fixture B (Japanese technical manual)
        try session.open(manualURL)
        #expect(session.languageHint == "ja")
        #expect(session.chapters.count == 2)
        try await waitForChapterText("注意機構", in: readerView)

        let transPoint = try #require(await readerView.pointInView(forFirstOccurrenceOf: "翻訳"))
        let transHit = try #require(await readerView.inspectWordAndSentence(at: transPoint))
        #expect(transHit.word.contains("翻"))
        #expect(transHit.sentence == "注意機構を用いた翻訳モデルは、長い文でも精度が落ちにくい。")

        // <ruby><rt> exclusion: hitting base kanji extracts base word/sentence without furigana
        let kanjiPoint = try #require(await readerView.pointInView(forFirstOccurrenceOf: "漢"))
        let kanjiHit = try #require(await readerView.inspectWordAndSentence(at: kanjiPoint))
        #expect(kanjiHit.word.contains("漢"))
        #expect(!kanjiHit.word.contains("かん") && !kanjiHit.word.contains("じ"))
        #expect(!kanjiHit.sentence.contains("かん") && !kanjiHit.sentence.contains("じ"))

        if let rtPoint = await readerView.pointInView(forFirstOccurrenceOf: "かん") {
            let rtHit = await readerView.inspectWordAndSentence(at: rtPoint)
            #expect(rtHit == nil || !rtHit!.word.contains("かん"))
        }

        // Pure Swift EPUBTextExtractor unit checks
        let mixedBlock = "She read a naïve résumé. 注意機構を用いた翻訳モデル。"
        let naiveUTF16 = (mixedBlock as NSString).range(of: "naïve").location
        let extractedLatin = try #require(EPUBTextExtractor.extract(atUTF16Offset: naiveUTF16 + 1, in: mixedBlock, languageHint: "en"))
        #expect(extractedLatin.word == "naïve")
        #expect(extractedLatin.sentence == "She read a naïve résumé.")

        let jaBlock = "Smith et al. proved the lemma. 注意機構を用いた翻訳モデル。"
        let jaUTF16 = (jaBlock as NSString).range(of: "翻").location
        let extractedJA = try #require(EPUBTextExtractor.extract(atUTF16Offset: jaUTF16, in: jaBlock, languageHint: "ja"))
        #expect(extractedJA.word.contains("翻"))
        #expect(extractedJA.sentence == "注意機構を用いた翻訳モデル。")

        let spaceUTF16 = (mixedBlock as NSString).range(of: " ").location
        #expect(EPUBTextExtractor.extract(atUTF16Offset: spaceUTF16, in: mixedBlock, languageHint: "en") == nil)
    }

    // MARK: - Test 2: Rejected open preserves active session state

    @Test func rejectedOpenPreservesCurrentSession() async throws {
        let dir = try TestEPUBBuilder.makeTempDir(prefix: "DD-EPUB-preserve")
        defer { try? FileManager.default.removeItem(at: dir) }

        let validURL = try TestEPUBBuilder.makeEPUB(
            in: dir,
            filename: "good.epub",
            title: "Good Book",
            chapters: [
                TestEPUBChapter(id: "c1", href: "c1.xhtml", title: "One", xhtml: "<html xmlns=\"http://www.w3.org/1999/xhtml\"><body><p>Chapter one.</p></body></html>"),
                TestEPUBChapter(id: "c2", href: "c2.xhtml", title: "Two", xhtml: "<html xmlns=\"http://www.w3.org/1999/xhtml\"><body><p>Chapter two stays open.</p></body></html>")
            ]
        )
        let corruptURL = dir.appendingPathComponent("corrupt.epub")
        try Data("broken".utf8).write(to: corruptURL)
        let encryptedURL = try TestEPUBBuilder.makeEPUB(
            in: dir,
            filename: "drm.epub",
            chapters: [TestEPUBChapter(id: "c1", href: "c1.xhtml", title: "One", xhtml: "<html xmlns=\"http://www.w3.org/1999/xhtml\"><body><p>X</p></body></html>")],
            extraFiles: [("META-INF/rights.xml", Data("<rights/>".utf8), 8)]
        )
        let fxlURL = try TestEPUBBuilder.makeEPUB(
            in: dir,
            filename: "fxl.epub",
            extraMetadataXML: "<meta property=\"rendition:layout\">pre-paginated</meta>",
            chapters: [TestEPUBChapter(id: "c1", href: "c1.xhtml", title: "One", xhtml: "<html xmlns=\"http://www.w3.org/1999/xhtml\"><body><p>X</p></body></html>")]
        )

        let session = EPUBSession()
        try session.open(validURL)
        session.goToChapter(1)
        session.setFontSize(22)
        let originalBookID = session.book.id

        for (badURL, expectedError) in [(corruptURL, EPUBError.corrupt), (encryptedURL, EPUBError.encrypted), (fxlURL, EPUBError.fixedLayout)] {
            do {
                try session.open(badURL)
                Issue.record("Expected \(expectedError)")
            } catch let error as EPUBError {
                #expect(error == expectedError)
            }
            #expect(session.book.id == originalBookID)
            #expect(session.chapterIndex == 1)
            #expect(session.fontSize == 22)
        }
    }

    // MARK: - Test 3: Zero external network requests & script non-execution

    @Test func blocksScriptsAndExternalNetworkRequests() async throws {
        let dir = try TestEPUBBuilder.makeTempDir(prefix: "DD-EPUB-sec")
        defer { try? FileManager.default.removeItem(at: dir) }

        let connectionCount = OSAllocatedUnfairLock(initialState: 0)
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: params)
        let queue = DispatchQueue(label: "ddreader.test.epub.loopback")
        let portReady = OSAllocatedUnfairLock(initialState: Optional<UInt16>.none)

        listener.newConnectionHandler = { conn in
            connectionCount.withLock { $0 += 1 }
            conn.cancel()
        }
        listener.stateUpdateHandler = { state in
            if case .ready = state, let port = listener.port?.rawValue {
                portReady.withLock { $0 = port }
            }
        }
        listener.start(queue: queue)
        defer { listener.cancel() }

        let clock = ContinuousClock()
        let listenDeadline = clock.now + .seconds(5)
        while portReady.withLock({ $0 }) == nil, clock.now < listenDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let port = try #require(portReady.withLock { $0 })

        let hostileXHTML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml">
        <head>
          <title>Safe Title</title>
          <meta http-equiv="Content-Security-Policy" content="default-src * 'unsafe-inline' 'unsafe-eval'"/>
          <link rel="stylesheet" href="http://127.0.0.1:\(port)/remote.css"/>
          <style>@import url("http://127.0.0.1:\(port)/imported.css"); body { background-image: url(http://127.0.0.1:\(port)/cssbg.png); }</style>
          <script>document.title='PWNED'; window.__pwned = 1; fetch('http://127.0.0.1:\(port)/fetch');</script>
        </head>
        <body onload="window.__pwned = 2">
          <p onclick="window.__pwned = 3">Sanitized chapter text.</p>
          <img src="http://127.0.0.1:\(port)/ping.png" alt="remote"/>
          <svg viewBox="0 0 10 10" onload="window.__pwned = 4">
            <image href="http://127.0.0.1:\(port)/svg.png"/>
          </svg>
          <div style="background: url(http://127.0.0.1:\(port)/bg.png)">Styled text.</div>
          <a href="http://127.0.0.1:\(port)/nav">External</a>
        </body>
        </html>
        """

        // Direct EPUBSanitizer check
        let sanitized = EPUBSanitizer.sanitizeHTML(hostileXHTML)
        #expect(sanitized.strippedScripts > 0)
        #expect(sanitized.blockedExternalURLs > 0)
        #expect(!sanitized.html.contains("127.0.0.1"))
        #expect(!sanitized.html.lowercased().contains("<script"))
        #expect(!sanitized.html.lowercased().contains("onload="))
        #expect(!sanitized.html.lowercased().contains("onclick="))
        #expect(sanitized.html.contains("Content-Security-Policy"))

        let hostileEPUB = try TestEPUBBuilder.makeEPUB(
            in: dir,
            filename: "hostile.epub",
            title: "Hostile EPUB",
            chapters: [TestEPUBChapter(id: "c1", href: "c1.xhtml", title: "Hostile", xhtml: hostileXHTML)]
        )

        let session = EPUBSession()
        try session.open(hostileEPUB)
        let readerView = EPUBReaderView(session: session)
        let window = hostInOffscreenWindow(readerView)
        defer { window.close() }

        try await waitForChapterText("Styled text.", in: readerView)
        try await Task.sleep(for: .milliseconds(300))

        #expect(connectionCount.withLock { $0 } == 0)
        #expect(readerView.webView.configuration.defaultWebpagePreferences.allowsContentJavaScript == false)

        // Note: evaluateJavaScript(_:in:contentWorld:) returns Any (unlike evaluateJavaScript(_:in:in:) which returns Void).
        let pageTitle = try await readerView.webView.evaluateJavaScript("document.title", in: nil, contentWorld: .page) as? String
        #expect(pageTitle == "Safe Title")
        let pwnedInPage = try await readerView.webView.evaluateJavaScript("Boolean(window.__pwned)", in: nil, contentWorld: .page) as? Bool
        #expect(pwnedInPage == false)

        // Verify actual DOM state in the isolated host WKContentWorld.
        let hostTitle = try await readerView.webView.evaluateJavaScript("document.title", in: nil, contentWorld: EPUBReaderView.hostWorld) as? String
        #expect(hostTitle == "Safe Title")
        let hostPwned = try await readerView.webView.evaluateJavaScript("Boolean(window.__pwned)", in: nil, contentWorld: EPUBReaderView.hostWorld) as? Bool
        #expect(hostPwned == false)
        let scriptCount = try await readerView.webView.evaluateJavaScript("document.querySelectorAll('script').length", in: nil, contentWorld: EPUBReaderView.hostWorld) as? Int
        #expect(scriptCount == 0)
        let hasOnload = try await readerView.webView.evaluateJavaScript("Boolean(document.body && document.body.hasAttribute('onload'))", in: nil, contentWorld: EPUBReaderView.hostWorld) as? Bool
        #expect(hasOnload == false)
        let hasOnclick = try await readerView.webView.evaluateJavaScript("Boolean(document.querySelector('p') && document.querySelector('p').hasAttribute('onclick'))", in: nil, contentWorld: EPUBReaderView.hostWorld) as? Bool
        #expect(hasOnclick == false)
        let cspContent = try await readerView.webView.evaluateJavaScript("document.querySelector('meta[http-equiv=\"Content-Security-Policy\"]')?.getAttribute('content') || ''", in: nil, contentWorld: EPUBReaderView.hostWorld) as? String
        #expect(cspContent == EPUBSanitizer.strictCSPContent)
    }

    // MARK: - Test 4: PDF open-timing baseline & zero EPUB interference

    @Test func pdfPathRemainsUntouchedAndFast() throws {
        let dir = try TestEPUBBuilder.makeTempDir(prefix: "DD-EPUB-pdf-baseline")
        defer { try? FileManager.default.removeItem(at: dir) }

        let pdfURL = try makePDF(pages: 120, in: dir)
        let reader = Reader()
        let window = ReadingWindow(
            contentRect: NSRect(x: 0, y: 0, width: 700, height: 500),
            styleMask: .titled,
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.reader = reader
        #expect(!window.isViewingEPUB)

        let elapsed = try ContinuousClock().measure {
            try reader.open(pdfURL)
        }
        #expect(reader.view.document?.pageCount == 120)
        #expect(elapsed < .seconds(5), "PDF open took unexpectedly long: \(elapsed)")
    }

    // MARK: - Test 5: Cross-mode PDF <-> EPUB <-> Library state transitions

    @Test func crossModeStateTransitionsPDFEPUBAndLibrary() throws {
        let dir = try TestEPUBBuilder.makeTempDir(prefix: "DD-EPUB-cross-mode")
        defer { try? FileManager.default.removeItem(at: dir) }

        let pdfURL = try makePDF(pages: 3, in: dir)
        let reader = Reader()
        try reader.open(pdfURL)

        let window = ReadingWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: .titled,
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.reader = reader

        let libraryStore = LibraryStore(
            storageURL: dir.appendingPathComponent("library.json"),
            coverDirectory: dir.appendingPathComponent("covers", isDirectory: true)
        )
        let noteStore = NoteStore(storageURL: dir.appendingPathComponent("notes.json"))
        let welcome = WelcomeView(openTarget: window, openAction: #selector(ReadingWindow.openSearch), sampleAction: #selector(ReadingWindow.openSearch))
        let libraryView = LibraryView(store: libraryStore, notes: noteStore, welcome: welcome)
        window.library = libraryView

        let workspace = NSView(frame: .zero)
        let epubView = NSView(frame: .zero)

        let searchMenuItem = NSMenuItem(title: "Find", action: #selector(ReadingWindow.openSearch), keyEquivalent: "f")
        searchMenuItem.target = window
        let queryMenuItem = NSMenuItem(title: "Query", action: #selector(ReadingWindow.querySelection), keyEquivalent: "d")
        queryMenuItem.target = window

        let state = ReaderDocumentState()
        #expect(state.activeDocument == .none)
        #expect(!state.isViewingEPUB)
        #expect(!state.canReturnFromLibrary)

        // 1. Activate PDF mode
        state.activatePDF(window: window, workspace: workspace, epubReaderView: epubView, libraryView: libraryView)
        #expect(state.activeDocument == .pdf)
        #expect(state.canReturnFromLibrary)
        #expect(!window.isViewingEPUB)
        #expect(!workspace.isHidden)
        #expect(epubView.isHidden)
        #expect(libraryView.isHidden)
        #expect(window.validateMenuItem(searchMenuItem))

        // 2. Open EPUB on top of already-loaded PDF
        state.activateEPUB(window: window, workspace: workspace, epubReaderView: epubView, libraryView: libraryView)
        #expect(state.activeDocument == .epub)
        #expect(state.isViewingEPUB)
        #expect(window.isViewingEPUB)
        #expect(workspace.isHidden)
        #expect(!epubView.isHidden)
        #expect(libraryView.isHidden)
        #expect(!window.validateMenuItem(searchMenuItem))
        #expect(!window.validateMenuItem(queryMenuItem))

        // 3. Toggle Library (⌘B) while EPUB is active, then return to EPUB
        state.showLibrary(window: window, workspace: workspace, epubReaderView: epubView, libraryView: libraryView)
        #expect(window.showsLibrary)
        #expect(workspace.isHidden)
        #expect(epubView.isHidden)
        #expect(!libraryView.isHidden)
        #expect(state.canReturnFromLibrary)
        #expect(window.validateMenuItem(searchMenuItem))

        state.hideLibrary(window: window, workspace: workspace, epubReaderView: epubView, libraryView: libraryView)
        #expect(!window.showsLibrary)
        #expect(state.activeDocument == .epub)
        #expect(window.isViewingEPUB)
        #expect(workspace.isHidden)
        #expect(!epubView.isHidden)

        // 4. Resume PDF from Library (open(_ item:) fast path / offline notes)
        state.showLibrary(window: window, workspace: workspace, epubReaderView: epubView, libraryView: libraryView)
        state.activatePDF(window: window, workspace: workspace, epubReaderView: epubView, libraryView: libraryView)
        #expect(state.activeDocument == .pdf)
        #expect(!window.isViewingEPUB)
        #expect(!workspace.isHidden)
        #expect(epubView.isHidden)
        #expect(libraryView.isHidden)
        #expect(window.validateMenuItem(searchMenuItem))

        // 5. Resume PDF directly while EPUB is active without visiting Library (WordContext show(_:))
        state.activateEPUB(window: window, workspace: workspace, epubReaderView: epubView, libraryView: libraryView)
        #expect(window.isViewingEPUB)
        state.activatePDF(window: window, workspace: workspace, epubReaderView: epubView, libraryView: libraryView)
        #expect(state.activeDocument == .pdf)
        #expect(!window.isViewingEPUB)
        #expect(!workspace.isHidden)
        #expect(epubView.isHidden)
        #expect(libraryView.isHidden)
    }
}
