import AppKit
import PDFKit
import Testing
@testable import DDReader

/// Three pages, with links the way LaTeX writes them: each leads to a named place in the file.
private enum ReferenceSample {
    static let figure = CGRect(x: 180, y: 480, width: 250, height: 150)

    /// The links on the first page, in the order they were drawn.
    static let links: [(text: String, name: String, x: CGFloat, y: CGFloat)] = [
        ("Figure 1", "figure.caption.1", 250, 690), ("[2]", "cite.second", 300, 600),
        ("3", "section.3", 280, 560), ("(4)", "equation.2.4", 300, 420), ("[3]", "cite.third", 300, 60)
    ]

    static func pdf() -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
        func draw(_ text: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat = 10) {
            let value = NSAttributedString(string: text, attributes: [.font: NSFont(name: "Helvetica", size: size)!])
            context.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(value), context)
        }
        let sentence = "This is an ordinary line of the running text that goes across the whole column of the page, for once."
        context.beginPDFPage(nil)
        for y in stride(from: CGFloat(740), through: 40, by: -20) where !links.contains(where: { abs($0.y - y) < 12 }) { draw(sentence, 72, y) }
        for link in links {
            draw("What it says is shown in", 72, link.y)
            draw(link.text, link.x, link.y)
            context.setDestination(link.name as CFString, for: CGRect(x: link.x - 1, y: link.y - 3, width: 44, height: 13))
        }
        context.endPDFPage()

        context.beginPDFPage(nil)
        for y: CGFloat in [740, 726, 712, 698] { draw(sentence, 72, y) }
        context.setFillColor(red: 0.8, green: 0.1, blue: 0.1, alpha: 1)
        context.fill(figure)
        context.setFillColor(gray: 0, alpha: 1)
        draw("Figure 1: A red box that stands for a picture.", 200, 460)
        context.addDestination("figure.caption.1" as CFString, at: CGPoint(x: 72, y: 634))
        for y: CGFloat in [420, 406, 392, 378, 364, 350] { draw(sentence, 72, y) }
        draw("E = m c c + a + b", 260, 320)
        draw("(4)", 494, 320)
        context.addDestination("equation.2.4" as CFString, at: CGPoint(x: 72, y: 332))
        for y: CGFloat in [290, 276, 262, 248] { draw(sentence, 72, y) }
        draw("3 Another section", 72, 200, 14)
        context.addDestination("section.3" as CFString, at: CGPoint(x: 72, y: 216))
        context.endPDFPage()

        context.beginPDFPage(nil)
        draw("References", 72, 740, 14)
        for (index, name) in ["first", "second", "third", "fourth"].enumerated() {
            let y = 710 - CGFloat(index) * 34
            draw("[\(index + 1)] A. Author, B. Author. The \(name) paper, whose title is long enough to go across the whole of it.", 72, y)
            draw("In Proceedings of a Conference, pages 1 to 10. Printed there in \(2001 + index).", 90, y - 12)
            context.addDestination("cite.\(name)" as CFString, at: CGPoint(x: 72, y: y + 9))
        }
        context.endPDFPage()
        context.closePDF()
        return named(data as Data)
    }

    /// Core Graphics on macOS 27 writes where a link leads and drops its name. This puts the names back
    /// the way LaTeX writes them, as an update at the end of the file.
    private static func named(_ data: Data) -> Data {
        var file = String(data: data, encoding: .isoLatin1)!
        func groups(_ pattern: String) -> [[String]] {
            let regex = try! NSRegularExpression(pattern: pattern, options: .dotMatchesLineSeparators)
            return regex.matches(in: file, range: NSRange(location: 0, length: (file as NSString).length)).map { match in
                (1..<match.numberOfRanges).map { (file as NSString).substring(with: match.range(at: $0)) }
            }
        }
        let catalog = groups(#"(\d+) 0 obj\s*<<( /Type /Catalog.*?)>>\s*endobj"#)[0]
        let previous = groups(#"startxref\s+(\d+)"#).last![0], size = groups(#"/Size (\d+)"#).last![0]
        var places: [String: String] = [:]
        var objects: [(number: Int, body: String)] = []
        for found in groups(#"(\d+) 0 obj\s*<< /Dest (\d+) 0 R ((?:(?!endobj).)*?)>>\s*endobj"#) {
            let corner = found[2].components(separatedBy: "/Rect [")[1].split(separator: " ").prefix(2).compactMap { Double($0) }
            guard let link = links.first(where: { abs($0.x - 1 - corner[0]) < 0.5 && abs($0.y - 3 - corner[1]) < 0.5 }) else { continue }
            places[link.name] = "\(found[1]) 0 R"
            objects.append((Int(found[0])!, "<< /Dest (\(link.name)) \(found[2])>>"))
        }
        let list = places.keys.sorted().map { "(\($0)) \(places[$0]!)" }.joined(separator: " ")
        objects.append((Int(catalog[0])!, "<<\(catalog[1]) /Names << /Dests << /Names [\(list)] >> >> >>"))
        var table = ""
        file += "\n"
        for object in objects {
            table += "\(object.number) 1\n" + String(format: "%010d 00000 n \n", file.data(using: .isoLatin1)!.count)
            file += "\(object.number) 0 obj\n\(object.body)\nendobj\n"
        }
        let start = file.data(using: .isoLatin1)!.count
        file += "xref\n\(table)trailer\n<< /Size \(size) /Root \(catalog[0]) 0 R /Prev \(previous) >>\nstartxref\n\(start)\n%%EOF\n"
        return file.data(using: .isoLatin1)!
    }
}

@MainActor
@Suite(.exclusive)
struct ReferencePreviewTests {
    @MainActor
    private struct Stage {
        let window: ReadingWindow
        let workspace: ReadingWorkspace
        let reader: Reader
        var previews: ReferencePreview { workspace.references }

        func link(_ index: Int) throws -> PDFAnnotation {
            let page = try #require(reader.view.document?.page(at: 0))
            let place = ReferenceSample.links[index]
            return try #require(page.annotations.first { $0.bounds.insetBy(dx: -2, dy: -2).contains(CGPoint(x: place.x + 4, y: place.y + 2)) })
        }

        func reading(_ index: Int) async throws -> ReferenceReading {
            let target = try #require(previews.finder.target(of: link(index)))
            return try #require(await previews.finder.reading(of: target))
        }

        /// The middle of a link in the window.
        func point(_ index: Int) throws -> CGPoint {
            let link = try link(index)
            let page = try #require(link.page)
            let box = reader.view.convert(link.bounds, from: page)
            return reader.view.convert(CGPoint(x: box.midX, y: box.midY), to: nil)
        }

        func move(to point: CGPoint, flags: NSEvent.ModifierFlags = []) throws {
            window.sendEvent(try #require(NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: flags, timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)))
        }

        func escape() throws {
            window.sendEvent(try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                isARepeat: false, keyCode: 53)))
        }
    }

    private func stage() throws -> Stage {
        _ = NSApplication.shared
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("references-\(UUID().uuidString).pdf")
        try ReferenceSample.pdf().write(to: url)
        let reader = Reader()
        let window = ReadingWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 800), styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.reader = reader
        let workspace = ReadingWorkspace(reader: reader)
        window.contentView = workspace
        window.contentView?.layoutSubtreeIfNeeded()
        try reader.open(url)
        reader.view.layoutSubtreeIfNeeded()
        let defaults = try #require(UserDefaults(suiteName: "references-\(UUID().uuidString)"))
        workspace.references.choice = ReferenceHoverChoice(defaults: defaults)
        // The wait is up at once.
        workspace.references.schedule = { _, work in work.perform() }
        return Stage(window: window, workspace: workspace, reader: reader)
    }

    // MARK: Reading the file

    @Test func theFileSaysWhatEachLinkIs() throws {
        let stage = try stage()
        let finder = stage.previews.finder
        let names = try (0..<5).map { finder.target(of: try stage.link($0)) }
        #expect(names.map { $0?.name } == ["figure.caption.1", "cite.second", nil, "equation.2.4", "cite.third"])
        #expect(names.map { $0?.kind } == [.figure, .citation, nil, .equation, .citation])
        #expect(names.map { $0?.number } == ["1", "2", nil, "4", "3"])
        #expect(names.compactMap { $0 }.map { stage.reader.view.document?.index(for: $0.page) } == [1, 2, 1, 2])
    }

    @Test func eachIsReadWhereItStands() async throws {
        let stage = try stage()
        var readings: [ReferenceReading] = []
        for index in [0, 1, 3] { readings.append(try await stage.reading(index)) }
        #expect(readings.map(\.title) == ["图 1", "参考文献 [2]", "公式 (4)"])
        #expect(readings.map(\.pageIndex) == [1, 2, 1])
        let figure = try #require(readings[0].pieces.first).rect
        #expect(figure.contains(ReferenceSample.figure) && figure.minY < 462 && figure.maxY < 695 && figure.minY > 430, "\(figure)")
        #expect(readings[1].text.contains("second paper") && readings[1].text.contains("2002"))
        #expect(!readings[1].text.contains("first") && !readings[1].text.contains("third"))
        let formula = try #require(readings[2].pieces.first).rect
        #expect(formula.minX < 262 && formula.maxX > 500 && formula.height < 40, "\(formula)")
    }

    @Test func thePictureShowsTheFigure() async throws {
        let stage = try stage()
        let reading = try await stage.reading(0)
        let pictures = try #require(await stage.previews.finder.pictures(of: reading, scale: 2))
        let picture = try #require(pictures.first)
        #expect(abs(CGFloat(picture.image.width) - reading.size.width * 2) <= 2)
        let colors = NSBitmapImageRep(cgImage: picture.image)
        let middle = try #require(colors.colorAt(x: colors.pixelsWide / 2, y: colors.pixelsHigh / 3)?.usingColorSpace(.sRGB))
        #expect(middle.redComponent > 0.6 && middle.greenComponent < 0.3)
    }

    // MARK: Pointer

    @Test func restingOnALinkShowsItAndLeavingPutsItAway() async throws {
        let stage = try stage(), previews = stage.previews
        try stage.move(to: stage.point(0))
        await previews.opening?.value
        let card = try #require(previews.current)
        #expect(card.reading.title == "图 1" && card.superview === stage.workspace)
        #expect(!card.frame.intersects(card.link))
        // The way to the card, and the card itself, count as staying.
        let between = CGPoint(x: card.link.midX, y: card.link.midY)
        for _ in 0..<5 { previews.look(from: between) }
        for _ in 0..<5 { previews.look(from: CGPoint(x: card.frame.midX, y: card.frame.midY)) }
        #expect(previews.current === card)
        let away = CGPoint(x: 4, y: 4)
        previews.look(from: away)
        #expect(previews.current === card)
        for _ in 0..<3 { previews.look(from: away) }
        #expect(previews.current == nil && card.superview == nil)
    }

    @Test func passingOverOrLookingUpWordsOpensNothing() async throws {
        let stage = try stage(), previews = stage.previews
        var waiting: [DispatchWorkItem] = []
        previews.schedule = { delay, work in
            #expect(delay == ReferencePreview.restMS)
            waiting.append(work)
        }
        try stage.move(to: stage.point(0))
        try stage.move(to: CGPoint(x: 10, y: 10))
        #expect(waiting.count == 1 && waiting.allSatisfy(\.isCancelled))
        // With the lookup key held it is about words; a link to a section has nothing to show.
        try stage.move(to: stage.point(1), flags: .option)
        #expect(waiting.count == 1)
        previews.schedule = { _, work in work.perform() }
        try stage.move(to: stage.point(2))
        await previews.opening?.value
        #expect(previews.current == nil)
        previews.choice.isOn = false
        try stage.move(to: stage.point(1))
        await previews.opening?.value
        #expect(previews.current == nil)
    }

    @Test func aClickStillFollowsTheLink() async throws {
        let stage = try stage(), previews = stage.previews
        let point = try stage.point(1)
        try stage.move(to: point)
        await previews.opening?.value
        #expect(previews.current != nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            stage.window.sendEvent(try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: stage.window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)))
        }
        #expect(previews.current == nil && stage.reader.pageNumber == 3 && stage.reader.view.canGoBack)
    }

    // MARK: Pinned

    @Test func aPinnedPreviewStaysWhilePagesTurn() async throws {
        let stage = try stage(), previews = stage.previews
        try stage.move(to: stage.point(1))
        await previews.opening?.value
        let card = try #require(previews.current)
        card.pinButton.performClick(nil)
        #expect(previews.current == nil && previews.pinned == [card] && card.isPinned)
        for _ in 0..<5 { previews.look(from: .zero) }
        stage.reader.jump("3")
        #expect(card.superview === stage.workspace)
        #expect(stage.workspace.floating.contains(stage.workspace.convert(card.frame, to: nil)))
        // Another file has other references.
        try stage.reader.open(SelectionRegressionTests.fixtures.get().appendingPathComponent("D.pdf"))
        #expect(previews.pinned.isEmpty && card.superview == nil)
    }

    /// In every language: the name of the card and its page are there in full.
    @Test func theHeaderIsNotCutOff() async throws {
        for language in AppLanguage.allCases {
            try await AppLanguage.$forNow.withValue(language) {
                let stage = try stage(), previews = stage.previews
                try stage.move(to: stage.point(0))
                await previews.opening?.value
                let card = try #require(previews.current)
                card.layoutSubtreeIfNeeded()
                let labels = card.subviews.compactMap { $0 as? NSTextField }.filter { !$0.isHidden }
                #expect(labels.count == 2)
                for label in labels {
                    let needed = try #require(label.cell).cellSize.width
                    #expect(label.frame.width >= needed, "\(language) \(label.stringValue): \(label.frame.width) < \(needed)")
                }
            }
        }
    }

    @Test func aPinnedPreviewFitsANarrowerWindow() async throws {
        let stage = try stage(), previews = stage.previews
        try stage.move(to: stage.point(0))
        await previews.opening?.value
        let card = try #require(previews.current)
        previews.togglePin()
        let home = card.frame
        func resize(_ width: CGFloat) throws {
            stage.window.setContentSize(CGSize(width: width, height: 800))
            stage.workspace.layoutSubtreeIfNeeded()
            card.layoutSubtreeIfNeeded()
        }
        try resize(320)
        #expect(stage.reader.view.frame.contains(card.frame) && card.frame.width < home.width)
        let paper = try #require(card.well.documentView)
        #expect(paper.frame.width <= card.well.contentSize.width + 0.5, "nothing is cut off at the right")
        try resize(900)
        #expect(card.frame == home)
    }

    @Test func aCoveredCardComesToTheFront() async throws {
        let stage = try stage(), previews = stage.previews
        for index in [1, 3] {
            try stage.move(to: stage.point(index))
            await previews.opening?.value
            previews.togglePin()
        }
        try #require(previews.pinned.count == 2)
        let first = previews.pinned[0]
        func order(_ card: ReferenceCard) throws -> Int { try #require(stage.workspace.subviews.firstIndex(of: card)) }
        #expect(try order(first) < order(previews.pinned[1]))
        first.mouseUp(with: try #require(NSEvent.mouseEvent(with: .leftMouseUp, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: stage.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)))
        #expect(previews.pinned.last === first)
        #expect(try order(first) > order(previews.pinned[0]))
    }

    @Test func aSecondPreviewKeepsOffThePinnedOne() async throws {
        let stage = try stage(), previews = stage.previews
        try stage.move(to: stage.point(1))
        await previews.opening?.value
        let first = try #require(previews.current)
        previews.togglePin()
        try stage.move(to: stage.point(3))
        await previews.opening?.value
        let second = try #require(previews.current)
        #expect(!second.frame.intersects(first.frame) && !second.frame.intersects(second.link))
        // What is on screen already does not open again.
        try stage.move(to: CGPoint(x: 10, y: 10))
        previews.closeOne()
        if !first.frame.contains(stage.workspace.convert(try stage.point(1), from: nil)) {
            try stage.move(to: stage.point(1))
            await previews.opening?.value
            #expect(previews.current == nil)
        }
        first.closeButton.performClick(nil)
        #expect(previews.pinned.isEmpty)
    }

    @Test func goingThereCanBeUndone() async throws {
        let stage = try stage(), previews = stage.previews
        try stage.move(to: stage.point(0))
        await previews.opening?.value
        try #require(previews.current).visitButton.performClick(nil)
        #expect(previews.current == nil && stage.reader.pageNumber == 2)
        let page = try #require(stage.reader.view.document?.page(at: 1))
        #expect(stage.reader.view.bounds.contains(stage.reader.view.convert(ReferenceSample.figure, from: page)))
        stage.reader.view.goBack(nil)
        #expect(stage.reader.pageNumber == 1)
    }

    // MARK: Keyboard

    @Test func theKeyboardGoesThroughTheReferencesOnScreen() async throws {
        let stage = try stage(), previews = stage.previews
        stage.reader.zoom(by: 0.6)
        stage.reader.view.layoutSubtreeIfNeeded()
        var seen: [String] = []
        for _ in 0..<5 {
            previews.step(1)
            await previews.opening?.value
            seen.append(try #require(previews.current).reading.title)
        }
        // The section is left out, and after the last comes the first.
        #expect(seen == ["图 1", "参考文献 [2]", "公式 (4)", "参考文献 [3]", "图 1"])
        previews.step(-1)
        await previews.opening?.value
        #expect(previews.current?.reading.title == "参考文献 [3]")
        // It does not depend on the pointer.
        for _ in 0..<9 { previews.look(from: .zero) }
        #expect(previews.current != nil)
        previews.togglePin()
        previews.step(1)
        await previews.opening?.value
        #expect(previews.current != nil && previews.pinned.count == 1)
        try stage.escape()
        #expect(previews.current == nil && previews.pinned.count == 1)
        try stage.escape()
        #expect(previews.pinned.isEmpty)
    }

    @Test func aPageWithoutReferencesSaysSo() throws {
        let stage = try stage()
        stage.reader.jump("3")
        stage.previews.step(1)
        #expect(stage.reader.view.navigationNotice != nil && stage.previews.current == nil)
    }

    @Test func menuItemsFollowWhatIsOpen() async throws {
        let stage = try stage(), previews = stage.previews
        @MainActor final class Place { var isPage = true }
        let place = Place()
        let menu = NSMenu()
        let items = ReferenceMenu(preview: { previews }, isOnPage: { place.isPage }, choice: previews.choice)
        items.install(in: menu)
        let pin = try #require(menu.items.first { $0.keyEquivalentModifierMask == [.command, .option] && $0.keyEquivalent == "r" })
        let hover = try #require(menu.items.last)
        #expect(!items.validateMenuItem(pin) && items.validateMenuItem(menu.items[1]))
        previews.step(1)
        await previews.opening?.value
        #expect(items.validateMenuItem(pin) && pin.title == "钉住预览")
        previews.togglePin()
        #expect(items.validateMenuItem(pin) && pin.title == "取下预览")
        place.isPage = false
        #expect(!items.validateMenuItem(pin) && !items.validateMenuItem(menu.items[1]))
        #expect(items.validateMenuItem(hover) && hover.state == .on)
        NSApp.sendAction(try #require(hover.action), to: hover.target, from: hover)
        #expect(items.validateMenuItem(hover) && hover.state == .off)
    }

    // MARK: Look

    @Test func thePaperIsDimmedWithThePages() async throws {
        let stage = try stage(), previews = stage.previews
        previews.step(1)
        await previews.opening?.value
        let card = try #require(previews.current)
        #expect(!card.isDimmed && card.well.appearance?.name == .aqua)
        card.dim(true)
        #expect(card.isDimmed && card.well.contentFilters.count == PageLight.filters().count)
        card.dim(false)
        #expect(!card.isDimmed)
    }

    @Test func theCardNamesItselfForVoiceOver() async throws {
        let stage = try stage(), previews = stage.previews
        previews.open(try stage.link(1), byKeyboard: true)
        await previews.opening?.value
        let card = try #require(previews.current)
        #expect(card.accessibilityLabel() == "预览：参考文献 [2]")
        #expect(card.well.documentView?.accessibilityLabel()?.contains("second paper") == true)
        for button in [card.pinButton, card.closeButton, card.visitButton] { #expect(button.accessibilityLabel()?.isEmpty == false) }
    }
}
