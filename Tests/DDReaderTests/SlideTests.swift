import PDFKit
import Testing
@testable import ColumnSamples
@testable import DDReader

@MainActor
@Suite(.exclusive)
struct SlideTests {
    // Drive real window events with a virtual clock. Do not sleep or use the system event queue.
    @MainActor
    private final class Rig {
        let reader = Reader()
        let window: ReadingWindow
        let gestures = LookupGestures(storageURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("ddreader-gestures-\(UUID().uuidString).json"))
        var now = 0
        var pending: [(Int, DispatchWorkItem)] = []
        var forwarded: [NSEvent.EventType] = []
        let levels = CGPoint(x: 55, y: 692)
        let off = CGPoint(x: 89, y: 692)
        let end = CGPoint(x: 315, y: 692)
        let throughput = CGPoint(x: 230, y: 714)

        init(_ sample: ColumnSample = .columns) throws {
            _ = NSApplication.shared
            window = ReadingWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 650),
                                   styleMask: .titled, backing: .buffered, defer: false)
            window.reader = reader
            window.contentView?.addSubview(reader.view)
            reader.view.document = PDFDocument(data: sample.pdf())
            reader.view.scaleFactor = 1
            try #require(reader.view.currentPage != nil)
            window.scheduleLookup = { [unowned self] delay, work in pending.append((now + delay, work)) }
            window.resumeNative = { [unowned self] down, event in forwarded += [down.type, event.type] }
            window.continueNative = { [unowned self] event in forwarded.append(event.type) }
            window.gestures = gestures
        }

        func advance(_ ms: Int) {
            now += ms
            let due = pending.filter { $0.0 <= now }
            pending.removeAll { $0.0 <= now }
            for (_, work) in due { work.perform() }
        }

        func send(_ type: NSEvent.EventType, _ point: CGPoint, flags: NSEvent.ModifierFlags = [],
                  clicks: Int = 1) throws {
            let view = reader.view
            let page = try #require(view.currentPage)
            let p = view.convert(view.convert(point, from: page), to: nil)
            let event = try #require(NSEvent.mouseEvent(with: type, location: p, modifierFlags: flags,
                timestamp: Double(now) / 1000, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: type == .mouseMoved ? 0 : clicks, pressure: 1))
            window.sendEvent(event)
        }

        func move(_ point: CGPoint, flags: NSEvent.ModifierFlags = []) throws {
            try send(.mouseMoved, point, flags: flags)
        }

        /// What PDFKit would have selected for a plain drag over this text.
        func nativeSelection(of text: String, on page: PDFPage) throws -> PDFSelection {
            let range = try #require(page.string as NSString?).range(of: text)
            try #require(range.location != NSNotFound)
            return try #require(page.selection(for: range))
        }

        func escape() throws {
            let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\u{1B}",
                    charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53))
            window.sendEvent(key)
        }

        var selected: String? { reader.view.currentSelection?.string }
        var query: String? { reader.previewResult?.query }
    }

    @Test(arguments: [ColumnSample.columns, .rows, .heading])
    func slideAndSettle(_ sample: ColumnSample) throws {
        let r = try Rig(sample)
        try r.send(.leftMouseDown, r.levels)
        r.advance(249)
        try r.send(.leftMouseDragged, CGPoint(x: 58, y: 693))
        #expect(r.selected == nil)
        r.advance(1)
        #expect(r.selected == "levels")
        try r.send(.leftMouseDragged, r.off)
        #expect(r.selected == "levels off")
        r.advance(119)
        #expect(r.query != "levels off")
        r.advance(1)
        #expect(r.query == "levels off")
        try r.send(.leftMouseDragged, r.end)
        #expect(r.selected == ColumnSample.left[1])
        r.advance(70)
        try r.send(.leftMouseDragged, r.off)
        r.advance(50)
        #expect(r.query != ColumnSample.left[1])
        try r.send(.leftMouseUp, r.off)
        #expect(r.query == "levels off")
        r.advance(500)
        #expect(r.query == "levels off")
        #expect(r.forwarded.isEmpty)
    }

    @Test func fastDragAndShortClickReturnToPDFKit() throws {
        let r = try Rig()
        for _ in 0..<10 {
            try r.send(.leftMouseDown, r.levels)
            r.advance(40)
            try r.send(.leftMouseDragged, CGPoint(x: 61, y: 692))
            r.advance(300)
            #expect(r.query == nil)
            #expect(r.selected == nil)
        }
        #expect(r.forwarded == Array(repeating: [NSEvent.EventType.leftMouseDown, .leftMouseDragged], count: 10).flatMap { $0 })
        try r.send(.leftMouseDown, r.levels)
        r.advance(249)
        try r.send(.leftMouseUp, r.levels)
        r.advance(500)
        #expect(r.forwarded.last == .leftMouseUp)
        #expect(r.selected == nil)
        try r.send(.leftMouseDown, r.levels, flags: .option)
        try r.send(.leftMouseUp, r.levels, flags: .option)
        #expect(r.query == "levels")
    }

    @Test func reverseAcrossLinesAndLock() throws {
        let r = try Rig(.heading)
        let page = try #require(r.reader.view.currentPage)
        for scale in [0.95, 1.5] {
            r.reader.view.scaleFactor = scale
            r.reader.view.go(to: PDFDestination(page: page, at: CGPoint(x: 0, y: 780)))
            try r.send(.leftMouseDown, r.off)
            r.advance(250)
            try r.send(.leftMouseDragged, r.throughput)
            #expect(r.selected == "throughput\nlevels off")
            try r.send(.leftMouseUp, r.throughput)
            #expect(r.query == "throughput levels off")
            #expect(r.reader.previewResult?.lines.count == 2)
            try r.send(.leftMouseDown, r.throughput)
            r.advance(250)
            try r.send(.leftMouseUp, CGPoint(x: 420, y: 692))
            #expect(r.query == "throughput " + ColumnSample.left[1])
        }
    }

    @Test func steadyRangeAndEscapeAfterRelease() throws {
        let r = try Rig()
        try r.send(.leftMouseDown, r.levels)
        r.advance(250)
        try r.send(.leftMouseDragged, r.off)
        r.advance(95)
        try r.send(.leftMouseDragged, CGPoint(x: 88, y: 693))
        r.advance(25)
        #expect(r.query == "levels off")
        try r.send(.leftMouseUp, r.off)
        #expect(r.query == "levels off")
        try r.escape()
        r.advance(500)
        #expect(r.selected == nil)
        #expect(r.query == nil)
    }

    @Test func escapeAfterClickOutsidePDF() throws {
        let r = try Rig()
        try r.send(.leftMouseDown, r.throughput)
        r.advance(250)
        try r.send(.leftMouseUp, r.throughput)
        #expect(r.query == "throughput")
        // A click outside the PDF must not lose ownership of the fixed highlight.
        r.reader.view.frame.size.width = 800
        let click = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: CGPoint(x: 850, y: 300),
            modifierFlags: [], timestamp: 1, windowNumber: r.window.windowNumber, context: nil,
            eventNumber: 2, clickCount: 1, pressure: 1))
        r.window.sendEvent(click)
        try r.escape()
        r.advance(500)
        #expect(r.selected == nil)
        #expect(r.query == nil)
    }

    @Test func fixedQueriesCancelOnEscapeAcrossModes() throws {
        for mode in [Reader.Mode.normal, .column, .free] {
            for interruption in ["escape"] {
                let r = try Rig()
                r.reader.mode = mode
                let flags: NSEvent.ModifierFlags = mode == .normal ? .option : []
                try r.send(.leftMouseDown, r.levels, flags: flags)
                try r.send(.leftMouseUp, mode == .normal ? r.levels : r.off, flags: flags)
                try #require(r.query != nil)
                switch interruption {
                case "escape": try r.escape()
                case "resign": r.window.resignKey()
                default: NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
                }
                r.advance(500)
                #expect(r.query == nil, "\(mode) \(interruption)")
                #expect(r.selected == nil, "\(mode) \(interruption)")
            }
        }
    }

    @Test func cancelledDragCannotCommitOnRelease() throws {
        for mode in [Reader.Mode.normal, .column, .free] {
            for interruption in ["escape", "resign"] {
                let r = try Rig()
                r.reader.mode = mode
                let flags: NSEvent.ModifierFlags = mode == .normal ? .option : []
                try r.send(.leftMouseDown, r.levels, flags: flags)
                try r.send(.leftMouseDragged, r.off, flags: flags)
                try #require(r.selected != nil)
                if interruption == "escape" { try r.escape() } else { r.window.resignKey() }
                #expect(r.selected == nil)
                try r.send(.leftMouseDragged, r.end)
                try r.send(.leftMouseUp, r.end)
                r.advance(500)
                #expect(r.selected == nil)
                #expect(r.query == nil)
                r.reader.mode = .normal
                try r.send(.leftMouseDown, r.throughput)
                r.advance(250)
                try r.send(.leftMouseUp, r.throughput)
                #expect(r.query == "throughput")
            }
        }
    }

    @Test func oldMouseUpCannotQueryReplacement() throws {
        let directory = try SelectionRegressionTests.fixtures.get()
        let point = CGPoint(x: 70, y: 670)
        for mode in [Reader.Mode.normal, .column, .free] {
            let r = try Rig()
            r.reader.mode = mode
            try r.reader.open(directory.appendingPathComponent("Words.pdf"))
            let flags: NSEvent.ModifierFlags = mode == .normal ? .option : []
            try r.send(.leftMouseDown, point, flags: flags)
            try r.reader.open(directory.appendingPathComponent("D.pdf"))
            try r.send(.leftMouseUp, point, flags: flags)
            r.advance(500)
            #expect(r.query == nil)
            #expect(r.selected == nil)
        }
    }

    /// Switching apps must not lose the reader's place: finished lookups keep
    /// their selection and preview until Esc, in every mode.
    @Test func fixedQueriesSurviveSwitchingAway() throws {
        for mode in [Reader.Mode.normal, .column, .free] {
            for interruption in ["resign", "inactive"] {
                let r = try Rig()
                r.reader.mode = mode
                let flags: NSEvent.ModifierFlags = mode == .normal ? .option : []
                try r.send(.leftMouseDown, r.levels, flags: flags)
                try r.send(.leftMouseUp, mode == .normal ? r.levels : r.off, flags: flags)
                let query = try #require(r.query)
                let selected = try #require(r.selected)
                if interruption == "resign" { r.window.resignKey() }
                else { NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp) }
                r.advance(500)
                #expect(r.query == query, "\(mode) \(interruption)")
                #expect(r.selected == selected, "\(mode) \(interruption)")
                try r.escape()
                #expect(r.query == nil, "\(mode) \(interruption)")
                #expect(r.selected == nil, "\(mode) \(interruption)")
            }
        }
    }

    @Test func switchingAwayKeepsLongPressDoubleClickAndNativeSelections() throws {
        let r = try Rig()
        try r.send(.leftMouseDown, r.throughput)
        r.advance(250)
        try r.send(.leftMouseUp, r.throughput)
        #expect(r.query == "throughput")
        r.window.resignKey()
        r.advance(500)
        #expect(r.selected == "throughput")
        #expect(r.query == "throughput")

        try r.send(.leftMouseDown, r.levels, clicks: 2)
        try r.send(.leftMouseUp, r.levels, clicks: 2)
        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
        r.advance(500)
        #expect(r.selected == "levels")
        #expect(r.query == "levels")

        let page = try #require(r.reader.view.currentPage)
        let native = try #require(page.selection(for: NSRange(location: 0, length: 11)))
        r.reader.view.currentSelection = native
        r.reader.previewSelection()
        let query = r.query
        r.window.resignKey()
        #expect(r.selected == native.string)
        #expect(r.query == query)
        // A pending hover lookup is dropped, not fired after the app comes back.
        try r.move(r.off, flags: .option)
        r.window.resignKey()
        r.advance(500)
        #expect(r.query == query)
    }

    @Test func cancellationAndReplacement() throws {
        let r = try Rig()
        for reason in ["escape", "outside", "inactive", "replacement"] {
            try r.send(.leftMouseDown, r.levels)
            r.advance(250)
            try r.send(.leftMouseDragged, r.off)
            #expect(r.selected == "levels off")
            switch reason {
            case "escape":
                try r.escape()
            case "outside": try r.send(.leftMouseUp, CGPoint(x: -400, y: 692))
            case "inactive": NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
            default: try r.reader.open(SelectionRegressionTests.fixtures.get().appendingPathComponent("Words.pdf"))
            }
            r.advance(500)
            #expect(r.query == nil)
            #expect(r.selected == nil)
        }
    }

    @Test func preserveWholeSplitWordAndWideLeading() throws {
        let r = try Rig(.heading)
        try r.send(.leftMouseDown, CGPoint(x: 55, y: 592))
        r.advance(250)
        try r.send(.leftMouseUp, CGPoint(x: 95, y: 592))
        #expect(r.query == "self-attention to weight")
        try r.send(.leftMouseDown, CGPoint(x: 70, y: 614))
        r.advance(250)
        try r.send(.leftMouseUp, CGPoint(x: 160, y: 614))
        #expect(r.query == "encoder uses self-attention")
        try r.reader.open(SelectionRegressionTests.fixtures.get().appendingPathComponent("Words.pdf"))
        try r.send(.leftMouseDown, CGPoint(x: 60, y: 620))
        r.advance(250)
        try r.send(.leftMouseUp, CGPoint(x: 280, y: 670))
        #expect(r.query == "throughput levels")
    }

    @Test func singleColumnAndStaleWork() throws {
        let r = try Rig(.textbook)
        try r.send(.leftMouseDown, CGPoint(x: 55, y: 715))
        r.advance(250)
        r.advance(120)
        #expect(r.query == "The")
        try r.send(.leftMouseDragged, CGPoint(x: 570, y: 692))
        r.advance(119)
        try r.send(.leftMouseUp, CGPoint(x: 595, y: 692))
        #expect(r.query == ColumnSample.single.joined(separator: " "))
        r.advance(200)
        #expect(r.query == ColumnSample.single.joined(separator: " "))
        try r.send(.leftMouseDown, CGPoint(x: 55, y: 715))
        r.advance(249)
        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
        r.advance(300)
        #expect(r.query == nil)
        #expect(r.selected != "The")
    }

    @Test func scanHoldMatchesOptionClickAndRecovers() throws {
        let r = try Rig()
        // The page stays a picture: PDFKit may recognize it by itself while the test runs.
        r.reader.scans.textCount = { _ in 0 }
        try r.reader.open(SelectionRegressionTests.fixtures.get().appendingPathComponent("D.pdf"))
        var message = ""
        r.reader.onPreview = { _, hint in message = hint }
        let point = CGPoint(x: 70, y: 670)

        func holdText() throws {
            try r.send(.leftMouseDown, point)
            r.advance(250)
            try r.send(.leftMouseUp, point)
            #expect(r.selected == "Throughput")
            #expect(r.query == "Throughput")
            #expect(message.isEmpty)
        }

        try holdText()
        r.reader.jump("4")
        try #require(r.reader.pageNumber == 4)
        let expected = "正在识别这页的文字，好了就查你点的这个词"
        try r.send(.leftMouseDown, point)
        r.advance(249)
        #expect(message.isEmpty)
        r.advance(1)
        #expect(message == expected)
        try r.send(.leftMouseUp, point)
        r.advance(500)
        #expect(message == expected)
        #expect(r.selected == nil)
        #expect(r.query == nil)

        try r.send(.leftMouseDown, point, flags: .option)
        try r.send(.leftMouseUp, point, flags: .option)
        #expect(message == expected)
        #expect(r.selected == nil)
        #expect(r.query == nil)

        r.reader.jump("1")
        try holdText()
        r.advance(500)
        #expect(r.query == "Throughput")
    }

    @Test func wordBreaksAndEmptyStarts() throws {
        let r = try Rig()
        for (file, point, expected) in [
            ("Words", CGPoint(x: 90, y: 570), "representation"),
            ("Words", CGPoint(x: 62, y: 420), "left-to-right"),
            ("B01", CGPoint(x: 204, y: 670), "self-attention"),
            ("B01", CGPoint(x: 63, y: 520), "cross-plat-\nform")
        ] {
            try r.reader.open(SelectionRegressionTests.fixtures.get().appendingPathComponent(file + ".pdf"))
            try r.send(.leftMouseDown, point)
            r.advance(250)
            #expect(r.reader.view.currentSelection?.selectionsByLine().count == 2)
            try r.send(.leftMouseUp, point)
            #expect(r.query == expected)
            #expect(r.reader.previewResult?.needsReview == expected.contains("\n"))
        }
        try r.reader.open(SelectionRegressionTests.fixtures.get().appendingPathComponent("Words.pdf"))
        for number in ["1", "2"] {
            r.reader.jump(number)
            let point = CGPoint(x: 465, y: 670)
            try r.send(.leftMouseDown, point)
            r.advance(500)
            try r.send(.leftMouseUp, point)
            #expect(r.query == nil)
            #expect(r.selected == nil)
        }
    }
}

extension SlideTests {
    @Test func dictionaryFollowsSettledSelectionOnly() throws {
        let r = try Rig()
        let dictionary = DictionarySession(service: TestDictionary([:]), speaker: Speaker())
        let footer = PreviewBar(reader: r.reader, dictionary: dictionary)
        defer { withExtendedLifetime(footer) {} }
        try r.send(.leftMouseDown, r.levels)
        r.advance(250)
        r.advance(119)
        #expect(dictionary.term.isEmpty)
        r.advance(1)
        #expect(dictionary.term == "levels")
        try r.send(.leftMouseDragged, r.off)
        #expect(dictionary.term.isEmpty)
        r.advance(120)
        #expect(dictionary.term == "levels off")
        try r.send(.leftMouseDragged, r.end)
        r.advance(60)
        try r.send(.leftMouseUp, r.off)
        #expect(dictionary.term == "levels off")
        try r.escape()
        r.advance(500)
        #expect(dictionary.term.isEmpty)
        #expect(dictionary.definition.isEmpty)
    }
}

extension SlideTests {
    @Test func translateOnlyCommittedRange() async throws {
        let rig = try Rig()
        let service = FixtureTranslator()
        // Other tests broadcast synthetic application deactivation while we await a reply.
        NotificationCenter.default.removeObserver(rig.window, name: NSApplication.didResignActiveNotification, object: nil)
        let model = TranslationModel(service: service)
        let panel = PreviewBar(reader: rig.reader, translation: model)
        try rig.send(.leftMouseDown, rig.throughput)
        rig.advance(250)
        try rig.send(.leftMouseDragged, rig.end)
        rig.advance(120)
        #expect(rig.query?.contains("memory") == true && model.state == .idle)
        try rig.send(.leftMouseUp, rig.end)
        await model.pending?.value
        let final = try #require(rig.query)
        #expect(service.inputs == [final])
        panel.togglePin()
        #expect(model.state == .result("译：" + (rig.query ?? "")))
        try rig.escape()
        #expect(model.state == .idle)
    }
}

// Gestures added beside the long press: double-click, hover key and lookup after a plain drag.
extension SlideTests {
    @Test func doubleClickLooksUpAtOnceAndCanSlide() throws {
        let r = try Rig()
        // The first click of a double-click still belongs to PDFKit.
        try r.send(.leftMouseDown, r.levels)
        r.advance(40)
        try r.send(.leftMouseUp, r.levels)
        #expect(r.forwarded == [.leftMouseDown, .leftMouseUp])
        try r.send(.leftMouseDown, r.levels, clicks: 2)
        #expect(r.selected == "levels")
        r.advance(120)
        #expect(r.query == "levels")
        try r.send(.leftMouseUp, r.levels, clicks: 2)
        #expect(r.query == "levels")
        r.advance(500)
        #expect(r.query == "levels")
        #expect(r.forwarded == [.leftMouseDown, .leftMouseUp])

        // Holding the second press slides like a long press.
        try r.send(.leftMouseDown, r.levels, clicks: 2)
        try r.send(.leftMouseDragged, r.off, clicks: 2)
        #expect(r.selected == "levels off")
        try r.send(.leftMouseUp, r.off, clicks: 2)
        #expect(r.query == "levels off")
        try r.escape()
        #expect(r.query == nil)
    }

    @Test func plainDragReleaseOpensPreviewAndTranslates() async throws {
        let r = try Rig()
        let service = FixtureTranslator()
        NotificationCenter.default.removeObserver(r.window, name: NSApplication.didResignActiveNotification, object: nil)
        let model = TranslationModel(service: service)
        let panel = PreviewBar(reader: r.reader, translation: model)
        let page = try #require(r.reader.view.currentPage)
        try r.send(.leftMouseDown, r.levels)
        r.advance(40)
        try r.send(.leftMouseDragged, CGPoint(x: 61, y: 692))
        #expect(r.forwarded == [.leftMouseDown, .leftMouseDragged])
        #expect(r.query == nil)
        // PDFKit makes the selection while it tracks the drag.
        r.reader.view.currentSelection = try r.nativeSelection(of: ColumnSample.left[1], on: page)
        try r.send(.leftMouseDragged, r.end)
        #expect(r.query == nil)
        try r.send(.leftMouseUp, r.end)
        #expect(r.forwarded == [.leftMouseDown, .leftMouseDragged, .leftMouseDragged, .leftMouseUp])
        let query = try #require(r.query)
        #expect(query.contains("memory"))
        // The selection stays native: closing the preview keeps it for copying.
        #expect(r.reader.querySelection == nil)
        await model.pending?.value
        #expect(service.inputs == [query])
        withExtendedLifetime(panel) {}
    }

    @Test func plainDragReleaseCanBeTurnedOff() throws {
        let r = try Rig()
        r.gestures.setLookUpAfterDrag(false)
        let page = try #require(r.reader.view.currentPage)
        try r.send(.leftMouseDown, r.levels)
        r.advance(40)
        try r.send(.leftMouseDragged, CGPoint(x: 61, y: 692))
        r.reader.view.currentSelection = try r.nativeSelection(of: ColumnSample.left[1], on: page)
        try r.send(.leftMouseUp, r.end)
        #expect(r.query == nil)
    }

    @Test func plainDragOverBlankStaysQuiet() throws {
        let r = try Rig()
        var message = ""
        r.reader.onPreview = { _, hint in message = hint }
        try r.send(.leftMouseDown, r.levels)
        r.advance(40)
        try r.send(.leftMouseDragged, CGPoint(x: 61, y: 692))
        r.reader.view.clearSelection()
        try r.send(.leftMouseUp, r.end)
        #expect(r.query == nil)
        #expect(message.isEmpty)
    }

    @Test func hoverKeyLooksUpWordUnderPointer() throws {
        let r = try Rig()
        try r.move(r.levels, flags: .option)
        r.advance(119)
        #expect(r.query == nil)
        r.advance(1)
        #expect(r.query == "levels")
        try r.move(r.off, flags: .option)
        r.advance(120)
        #expect(r.query == "off")
        // Without the key the pointer moves freely and the last word stays.
        try r.move(r.levels)
        r.advance(500)
        #expect(r.query == "off")
        // Releasing the key before the pointer settles cancels the pending lookup.
        try r.move(r.levels, flags: .option)
        try r.move(r.levels)
        r.advance(500)
        #expect(r.query == "off")
        // Shortcuts that add another key are not hovers.
        try r.move(r.levels, flags: [.option, .command])
        r.advance(500)
        #expect(r.query == "off")

        r.gestures.setHoverModifier(.control)
        try r.move(r.levels, flags: .option)
        r.advance(500)
        #expect(r.query == "off")
        try r.move(r.levels, flags: .control)
        r.advance(120)
        #expect(r.query == "levels")

        r.gestures.setHoverModifier(.off)
        try r.move(r.off, flags: .control)
        r.advance(500)
        #expect(r.query == "levels")
    }

    @Test func hoverWaitsForPressedLookups() throws {
        let r = try Rig()
        try r.send(.leftMouseDown, r.levels)
        r.advance(250)
        // A long press in progress owns the pointer.
        try r.move(r.off, flags: .option)
        r.advance(500)
        #expect(r.query == "levels")
        try r.send(.leftMouseUp, r.levels)
        #expect(r.query == "levels")
        try r.move(r.off, flags: .option)
        r.advance(120)
        #expect(r.query == "off")
    }
}
