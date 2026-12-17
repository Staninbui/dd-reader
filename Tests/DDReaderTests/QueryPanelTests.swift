import PDFKit
import Testing
@testable import DDReader
@testable import ColumnSamples

@MainActor private var scrollerStyleSettled = false

/// Waits for AppKit's initial scroller style (which starts as `.overlay` before async preference/HID
/// sync on the run loop) and `PDFView`'s scroll/clip layout to stabilize before reading coordinates.
@MainActor
func stabilizePDFLayout(of view: PDFView, in container: NSView? = nil) async throws {
    if !scrollerStyleSettled {
        // When the system actually uses `.overlay`, AppKit emits no completion notification,
        // so a short bounded wait (150 ms once per process) is needed unless `.legacy` arrives earlier.
        try await waitUntil(timeout: .milliseconds(150)) {
            NSScroller.preferredScrollerStyle == .legacy
        }
        scrollerStyleSettled = true
    }
    var previous: (CGRect, CGRect, NSScroller.Style, NSScroller.Style)?
    try await waitUntil {
        view.layoutDocumentView()
        (container ?? view).layoutSubtreeIfNeeded()
        guard let scrollView = view.documentView?.enclosingScrollView else { return false }
        let preferred = NSScroller.preferredScrollerStyle
        guard scrollView.scrollerStyle == preferred,
              !view.needsLayout,
              !scrollView.needsLayout,
              !scrollView.contentView.needsLayout else {
            previous = nil
            return false
        }
        let clip = scrollView.contentView
        if preferred == .legacy {
            let vShown = scrollView.verticalScroller?.isHidden == false
            let hShown = scrollView.horizontalScroller?.isHidden == false
            let expectedWidth = vShown ? clip.frame.width < scrollView.bounds.width : clip.frame.width == scrollView.bounds.width
            let expectedHeight = hShown ? clip.frame.height < scrollView.bounds.height : clip.frame.height == scrollView.bounds.height
            guard expectedWidth && expectedHeight else {
                previous = nil
                return false
            }
        }
        let current = (clip.frame, clip.bounds, scrollView.scrollerStyle, preferred)
        defer { previous = current }
        guard let last = previous else { return false }
        return last == current
    }
}

@MainActor
@Suite(.exclusive)
struct QueryPanelTests {
    private func button(_ title: String, in root: NSView) -> NSButton? {
        if let b = root as? NSButton, b.title == title || b.toolTip == title { return b }
        return root.subviews.lazy.compactMap { button(title, in: $0) }.first
    }

    @Test func transientCardAndClose() throws {
        _ = NSApplication.shared
        let r = Reader()
        let session = DictionarySession(service: TestDictionary([:]), speaker: Speaker())
        let panel = PreviewBar(reader: r, dictionary: session)
        #expect(panel.isHidden)
        r.view.document = PDFDocument(data: ColumnSample.rows.pdf())
        let page = try #require(r.view.currentPage)
        r.preview(at: r.view.convert(CGPoint(x: 230, y: 714), from: page))
        #expect(!panel.isHidden && session.term == "throughput")
        _ = try #require(button("固定到右侧栏", in: panel))
        try #require(button("关闭查询", in: panel)).performClick(nil)
        #expect(panel.isHidden && session.term.isEmpty)
        #expect(r.view.currentSelection == nil)
    }
}

extension QueryPanelTests {
    @Test func cornersAndGutter() {
        for width: CGFloat in [520, 1100] {
            let bounds = CGRect(x: 0, y: 0, width: width, height: 680)
            for x in [12, width/2 - 32, width/2 + 6, width - 48] {
                for y: CGFloat in [8, 330, 654] {
                    let line = CGRect(x: x, y: y, width: 36, height: 15)
                    let frame = ReadingWorkspace.placement(in: bounds, anchor: line, height: 190)
                    #expect(bounds.contains(frame))
                    #expect(frame.width >= 280 && frame.height >= 180)
                    #expect(frame.maxY < line.minY || frame.minY > line.maxY)
                }
            }
        }
    }

    @Test func pinAndKeyboardReturn() throws {
        _ = NSApplication.shared
        let r = Reader()
        let window = ReadingWindow(contentRect: CGRect(x: 0, y: 0, width: 850, height: 540),
                                   styleMask: .titled, backing: .buffered, defer: false)
        window.reader = r
        let workspace = ReadingWorkspace(reader: r)
        window.contentView = workspace
        workspace.layoutSubtreeIfNeeded()
        r.view.document = PDFDocument(data: ColumnSample.rows.pdf())
        let page = try #require(r.view.currentPage)
        let selection = try #require(page.selection(for: (page.string! as NSString).range(of: "throughput")))
        r.view.currentSelection = selection
        window.querySelection()
        workspace.layoutSubtreeIfNeeded()
        let frame = workspace.card.frame
        let rect = r.view.convert(selection.bounds(for: page), from: page)
        #expect(!frame.intersects(rect) && !workspace.card.isHidden)
        window.toggleSentence()
        #expect(r.previewResult?.lines.count == 2)
        window.toggleSentence()
        #expect(r.view.currentSelection === selection)
        for pinned in [true, false] {
            workspace.togglePin()
            workspace.layoutSubtreeIfNeeded()
            #expect((r.view.frame.width < workspace.bounds.width) == pinned)
            let current = r.view.convert(selection.bounds(for: page), from: page)
            #expect(r.view.bounds.contains(current))
            #expect(abs(current.midY - rect.midY) < 3)
            #expect(r.view.currentSelection === selection)
        }
        window.returnToText()
        #expect(workspace.card.isHidden)
        #expect(r.view.currentSelection === selection)
        #expect(window.firstResponder === r.view)
    }
}

private actor DeferredService: DictionaryService {
    let started = AsyncStream<Void>.makeStream()
    private var reply: CheckedContinuation<Void, Never>?
    func finish() { reply?.resume() }
    func lookup(_ term: String) async -> DictionaryReply {
        if term == "throughput" {
            await withCheckedContinuation { reply = $0; started.continuation.yield(()) }
        }
        return .found(text: term + " meaning", source: "fixture")
    }
}

extension QueryPanelTests {
    @Test func lateReplyAfterChangeCloseOrOpen() async throws {
        for action in ["change", "close", "open"] {
            _ = NSApplication.shared
            let r = Reader()
            let service = DeferredService()
            let session = DictionarySession(service: service, speaker: Speaker())
            let workspace = ReadingWorkspace(reader: r, dictionary: session)
            r.view.document = PDFDocument(data: ColumnSample.rows.pdf())
            let page = try #require(r.view.currentPage)
            r.preview(at: r.view.convert(CGPoint(x: 230, y: 714), from: page))
            let task = session.search("throughput")
            for await _ in service.started.stream { break }
            switch action {
            case "change":
                r.preview(at: r.view.convert(CGPoint(x: 55, y: 692), from: page))
                await session.search("levels").value
            case "close": try #require(button("关闭查询", in: workspace.panel)).performClick(nil)
            default: try r.open(SelectionRegressionTests.fixtures.get().appendingPathComponent("Words.pdf"))
            }
            await service.finish()
            await task.value
            #expect(workspace.card.isHidden == (action != "change"))
            #expect(session.term == (action == "change" ? "levels" : ""))
            #expect(!session.definition.contains("throughput"))
        }
    }

    @Test func escapeFromSentencePreservesNativeCopy() throws {
        _ = NSApplication.shared
        let r = Reader()
        let window = ReadingWindow(contentRect: r.view.bounds, styleMask: .titled, backing: .buffered, defer: false)
        window.reader = r
        let workspace = ReadingWorkspace(reader: r)
        window.contentView = workspace
        r.view.document = PDFDocument(data: ColumnSample.rows.pdf())
        let page = try #require(r.view.currentPage)
        let native = try #require(page.selection(for: (page.string! as NSString).range(of: "throughput")))
        r.view.currentSelection = native
        window.querySelection()
        window.toggleSentence()
        window.returnToText()
        #expect(r.view.currentSelection === native)
        #expect(workspace.card.isHidden)
    }
}

extension QueryPanelTests {
    @Test func fitWidthPinRoundTrip() throws {
        _ = NSApplication.shared
        let r = Reader()
        let workspace = ReadingWorkspace(reader: r)
        workspace.frame.size = CGSize(width: 940, height: 700)
        workspace.layoutSubtreeIfNeeded()
        r.view.document = PDFDocument(data: ColumnSample.rows.pdf())
        r.fitWidth()
        let page = try #require(r.view.currentPage)
        let point = CGPoint(x: 230, y: 714)
        let start = r.view.convert(point, from: page)
        r.preview(at: start)
        workspace.togglePin()
        #expect(r.view.bounds.contains(r.view.convert(point, from: page)))
        workspace.togglePin()
        #expect(abs(r.view.convert(point, from: page).y - start.y) < 3)
        #expect(workspace.card.drawsBackground)
    }
}

extension QueryPanelTests {
    @Test func narrowPinKeepsRightColumnReadable() throws {
        _ = NSApplication.shared
        let r = Reader()
        let workspace = ReadingWorkspace(reader: r)
        workspace.frame.size = CGSize(width: 520, height: 390)
        workspace.layoutSubtreeIfNeeded()
        r.view.document = PDFDocument(data: ColumnSample.rows.pdf())
        r.fitWidth()
        let page = try #require(r.view.currentPage)
        let box = try #require(page.selection(for: (page.string! as NSString).range(of: "passage"))?.bounds(for: page))
        let point = CGPoint(x: box.midX, y: box.midY)
        let scale = r.view.scaleFactor
        r.preview(at: r.view.convert(point, from: page))
        let word = try #require(r.previewResult?.lines.first)
        workspace.togglePin()
        #expect(abs(r.view.scaleFactor - scale) < 0.01)
        #expect(r.view.bounds.contains(r.view.convert(word.bounds, from: page)))
        workspace.togglePin()
        #expect(r.view.bounds.contains(r.view.convert(word.bounds, from: page)))
    }
}

extension QueryPanelTests {
    private func edgeSample() throws -> Data {
        var box = CGRect(x: 0, y: 0, width: 720, height: 520)
        let data = NSMutableData()
        let consumer = try #require(CGDataConsumer(data: data))
        let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        for (word, x, y) in [("Northwest", 14, 490), ("Northeast", 625, 490),
                             ("Southwest", 14, 18), ("Southeast", 625, 18)] {
            context.textPosition = CGPoint(x: x, y: y)
            let label = NSAttributedString(string: word, attributes: [.font: NSFont.systemFont(ofSize: 16)])
            CTLineDraw(CTLineCreateWithAttributedString(label), context)
        }
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    @Test(arguments: [520, 560, 600, 940])
    func pinKeepsEveryLineVisible(width: Int) async throws {
        _ = NSApplication.shared
        let r = Reader()
        let session = DictionarySession(service: TestDictionary([:]), speaker: Speaker())
        let space = ReadingWorkspace(reader: r, dictionary: session)
        let window = ReadingWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: width * 3 / 4),
                                   styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.reader = r
        window.contentView = space
        space.layoutSubtreeIfNeeded()
        for edges in [false, true] {
            r.view.document = PDFDocument(data: edges ? try edgeSample() : ColumnSample.rows.pdf())
            r.fitWidth()
            try await stabilizePDFLayout(of: r.view, in: space)
            let page = try #require(r.view.currentPage)
            let text = try #require(page.string as NSString?)
            let words = edges ? ["Northwest", "Northeast", "Southwest", "Southeast"] :
                ["batch", "passage", "throughput", "marks"]
            for word in words {
                let box = try #require(page.selection(for: text.range(of: word))?.bounds(for: page))
                r.preview(at: r.view.convert(CGPoint(x: box.midX, y: box.midY), from: page))
                try #require(r.previewResult?.query == word)
                if word == "throughput" || word == "marks" { window.toggleSentence() }
                let result = try #require(r.previewResult)
                if word == "throughput" {
                    try #require(result.lines.count == 2 && result.raw == ColumnSample.left.joined(separator: "\n"))
                }
                let original = try #require(r.view.currentSelection)
                let term = session.term
                let before = result.lines.map { r.view.convert($0.bounds, from: page) }
                window.toggleSidebar()
                r.view.layoutDocumentView()
                space.layoutSubtreeIfNeeded()
                let viewport = r.view.bounds
                let pinned = result.lines.map { r.view.convert($0.bounds, from: page) }
                for line in pinned {
                    #expect(viewport.contains(line), "width=\(width) word=\(word) line=\(line) viewport=\(viewport)")
                }
                #expect(r.view.currentSelection === original && r.previewResult?.raw == result.raw)
                #expect(session.term == term && space.panel.pinned)
                if edges {
                    try #require(button("关闭查询", in: space.panel)).performClick(nil)
                    #expect(space.card.isHidden && r.previewResult == nil)
                } else {
                    window.toggleSidebar()
                    #expect(r.view.currentSelection === original && session.term == term)
                }
                r.view.layoutDocumentView()
                space.layoutSubtreeIfNeeded()
                for (line, start) in zip(result.lines, before) {
                    let returned = r.view.convert(line.bounds, from: page)
                    #expect(r.view.bounds.contains(returned))
                    #expect(abs(returned.minX - start.minX) < 2 && abs(returned.minY - start.minY) < 2)
                }
                window.returnToText()
            }
        }
    }
}

extension QueryPanelTests {
    @Test func pinOversizedSentenceKeepsAnchorAndAllowsScrolling() throws {
        _ = NSApplication.shared
        let r = Reader()
        let space = ReadingWorkspace(reader: r)
        space.frame.size = CGSize(width: 520, height: 390)
        space.layoutSubtreeIfNeeded()
        r.view.document = PDFDocument(data: ColumnSample.rows.pdf())
        r.fitWidth()
        r.zoom(by: 1.65)
        let page = try #require(r.view.currentPage)
        let text = try #require(page.string as NSString?)
        let word = try #require(page.selection(for: text.range(of: "throughput")))
        r.view.go(to: word)
        let box = word.bounds(for: page)
        r.preview(at: r.view.convert(CGPoint(x: box.midX, y: box.midY), from: page))
        r.expandSentence()
        let result = try #require(r.previewResult)
        try #require(result.lines.count == 2)
        let scale = r.view.scaleFactor
        space.togglePin()
        let last = result.lines[1].bounds
        try #require(r.view.convert(last, from: page).width > r.view.bounds.width)
        #expect(r.view.scaleFactor == scale)
        #expect(r.view.bounds.intersects(r.view.convert(box, from: page)))
        let clip = try #require(r.view.documentView?.enclosingScrollView?.contentView)
        let before = clip.bounds
        clip.scroll(to: CGPoint(x: before.minX + 110, y: before.minY))
        #expect(clip.bounds.minX > before.minX)
        #expect(r.previewResult?.raw == result.raw)
        #expect(r.view.convert(last, from: page).maxX <= r.view.bounds.maxX)
    }
}
