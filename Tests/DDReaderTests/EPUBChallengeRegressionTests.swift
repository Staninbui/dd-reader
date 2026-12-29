import AppKit
import Foundation
import Testing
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
}
