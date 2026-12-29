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

    // MARK: Linkless Reference Preview (P7)

    private func linklessPDF(pages: [(CGContext, Int, inout [(text: String, name: String, x: CGFloat, y: CGFloat)]) -> Void]) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
        var links: [(text: String, name: String, x: CGFloat, y: CGFloat)] = []
        for (index, draw) in pages.enumerated() {
            context.beginPDFPage(nil)
            context.setFillColor(gray: 0, alpha: 1)
            draw(context, index, &links)
            context.endPDFPage()
        }
        context.closePDF()
        guard !links.isEmpty else { return data as Data }
        var file = String(data: data as Data, encoding: .isoLatin1)!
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

    private func draw(_ text: String, _ x: CGFloat, _ y: CGFloat, size: CGFloat = 10, in context: CGContext) {
        let value = NSAttributedString(string: text, attributes: [.font: NSFont(name: "Helvetica", size: size)!])
        context.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(CTLineCreateWithAttributedString(value), context)
    }

    private func linklessStage(data: Data, immediateIndex: Bool = true) async throws -> (stage: Stage, url: URL) {
        _ = NSApplication.shared
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ref-linkless-\(UUID().uuidString).pdf")
        try data.write(to: url)
        let reader = Reader()
        let window = ReadingWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 800), styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.reader = reader
        let workspace = ReadingWorkspace(reader: reader)
        window.contentView = workspace
        window.contentView?.layoutSubtreeIfNeeded()
        if immediateIndex { workspace.references.finder.indexStartDelay = .zero }
        let defaults = try #require(UserDefaults(suiteName: "references-\(UUID().uuidString)"))
        workspace.references.choice = ReferenceHoverChoice(defaults: defaults)
        workspace.references.schedule = { _, work in work.perform() }
        try reader.open(url)
        reader.view.layoutSubtreeIfNeeded()
        if immediateIndex { await workspace.references.finder.waitUntilIndexed() }
        return (Stage(window: window, workspace: workspace, reader: reader), url)
    }

    private func point(for substring: String, in stage: Stage, pageIndex: Int = 0) throws -> CGPoint {
        let page = try #require(stage.reader.view.document?.page(at: pageIndex))
        let range = (try #require(page.string) as NSString).range(of: substring)
        try #require(range.location != NSNotFound, "Missing '\(substring)'")
        let rect = try #require(page.selection(for: range)).bounds(for: page)
        let viewRect = stage.reader.view.convert(rect, from: page)
        return stage.reader.view.convert(CGPoint(x: viewRect.midX, y: viewRect.midY), to: nil)
    }

    @Test func linklessHoverShowsByNumberBadgeAcrossAllLanguages() async throws {
        let data = linklessPDF(pages: [
            { ctx, _, _ in self.draw("See Fig. 4 for the architecture.", 72, 700, in: ctx) },
            { ctx, _, _ in
                ctx.setFillColor(red: 0.1, green: 0.5, blue: 0.8, alpha: 1)
                ctx.fill(CGRect(x: 160, y: 500, width: 240, height: 120))
                ctx.setFillColor(gray: 0, alpha: 1)
                self.draw("Figure 4: Linkless architecture overview.", 160, 480, in: ctx)
            }
        ])

        for language in AppLanguage.allCases {
            try await AppLanguage.$forNow.withValue(language) {
                let (stage, url) = try await linklessStage(data: data)
                defer { try? FileManager.default.removeItem(at: url) }
                try stage.move(to: try point(for: "Fig. 4", in: stage))
                await stage.previews.opening?.value
                let card = try #require(stage.previews.current)
                #expect(card.reading.isByNumber)
                #expect(card.headerHeight == 54)
                card.layoutSubtreeIfNeeded()
                let labels = card.subviews.compactMap { $0 as? NSTextField }.filter { !$0.isHidden }
                #expect(labels.contains { $0.stringValue.contains(tr("按编号找到")) }, "\(language): missing by-number badge")
                for label in labels {
                    let needed = try #require(label.cell).cellSize.width
                    #expect(label.frame.width >= needed - 0.5, "\(language) \(label.stringValue): \(label.frame.width) < \(needed)")
                }
                #expect(card.accessibilityLabel()?.localizedCaseInsensitiveContains(tr("按编号找到")) == true)

                // Pin and shrink window to 320px: badge remains visible without truncation
                stage.previews.togglePin()
                stage.window.setContentSize(CGSize(width: 320, height: 800))
                stage.workspace.layoutSubtreeIfNeeded()
                card.layoutSubtreeIfNeeded()
                let narrowLabels = card.subviews.compactMap { $0 as? NSTextField }.filter { !$0.isHidden }
                #expect(narrowLabels.contains { $0.stringValue.contains(tr("按编号找到")) })
            }
        }
    }

    @Test func hoverAndCommandRStepThroughBracketRange() async throws {
        let data = linklessPDF(pages: [
            { ctx, _, _ in
                self.draw("Earlier approaches [3] and [7–9] were compared.", 72, 700, in: ctx)
            },
            { ctx, _, _ in
                self.draw("References", 72, 740, size: 13, in: ctx)
                for n in [3, 7, 8, 9] {
                    self.draw("[\(n)] Author \(n). Paper number \(n) title, 202\(n % 5).", 72, 710 - CGFloat(n) * 24, in: ctx)
                }
            }
        ])
        let (stage, url) = try await linklessStage(data: data)
        defer { try? FileManager.default.removeItem(at: url) }
        let previews = stage.previews

        // Hover [7–9] -> opens [7] with 1/3 and < / > stepper buttons
        try stage.move(to: try point(for: "[7–9]", in: stage))
        await previews.opening?.value
        let card = try #require(previews.current)
        #expect(card.reading.target.number == "7")
        #expect(card.subviews.compactMap { $0 as? NSTextField }.contains { !$0.isHidden && $0.stringValue.contains("1/3") })

        let nextButton = try #require(card.subviews.compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == tr("下一条引用") })
        let prevButton = try #require(card.subviews.compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == tr("上一条引用") })

        nextButton.performClick(nil)
        await previews.opening?.value
        #expect(previews.current === card)
        #expect(card.reading.target.number == "8")
        #expect(card.subviews.compactMap { $0 as? NSTextField }.contains { !$0.isHidden && $0.stringValue.contains("2/3") })

        nextButton.performClick(nil)
        await previews.opening?.value
        #expect(card.reading.target.number == "9")
        #expect(card.subviews.compactMap { $0 as? NSTextField }.contains { !$0.isHidden && $0.stringValue.contains("3/3") })

        prevButton.performClick(nil)
        await previews.opening?.value
        #expect(card.reading.target.number == "8")

        // Close and step with ⌘R / ⇧⌘R through [3], [7], [8], [9]
        previews.closeOne()
        var steppedNumbers: [String?] = []
        for _ in 0..<4 {
            previews.step(1)
            await previews.opening?.value
            steppedNumbers.append(previews.current?.reading.target.number)
        }
        #expect(steppedNumbers == ["3", "7", "8", "9"])
        previews.step(-1)
        await previews.opening?.value
        #expect(previews.current?.reading.target.number == "8")
    }

    @Test func mixedLinkedAndLinklessPaperPreservesLinkPriority() async throws {
        let data = linklessPDF(pages: [
            { ctx, _, links in
                self.draw("Linked ", 72, 700, in: ctx)
                self.draw("Figure 1", 110, 700, in: ctx)
                ctx.setDestination("figure.caption.1" as CFString, for: CGRect(x: 109, y: 697, width: 44, height: 13))
                links.append(("Figure 1", "figure.caption.1", 110, 700))

                self.draw("Section ", 72, 670, in: ctx)
                self.draw("3", 115, 670, in: ctx)
                ctx.setDestination("section.3" as CFString, for: CGRect(x: 114, y: 667, width: 16, height: 13))
                links.append(("3", "section.3", 115, 670))

                self.draw("Unlinked Table 2 is shown on the next page.", 72, 640, in: ctx)
            },
            { ctx, _, _ in
                ctx.setFillColor(red: 0.7, green: 0.2, blue: 0.2, alpha: 1)
                ctx.fill(CGRect(x: 160, y: 540, width: 220, height: 100))
                ctx.setFillColor(gray: 0, alpha: 1)
                self.draw("Figure 1: Linked figure one.", 160, 520, in: ctx)
                ctx.addDestination("figure.caption.1" as CFString, at: CGPoint(x: 72, y: 640))

                self.draw("Table 2: Linkless table two.", 140, 420, in: ctx)
                ctx.fill(CGRect(x: 140, y: 404, width: 240, height: 1))
                self.draw("Col A       1.0", 145, 390, in: ctx)
                ctx.fill(CGRect(x: 140, y: 380, width: 240, height: 1))

                self.draw("3 Another section", 72, 260, size: 13, in: ctx)
                ctx.addDestination("section.3" as CFString, at: CGPoint(x: 72, y: 276))
            }
        ])
        let (stage, url) = try await linklessStage(data: data)
        defer { try? FileManager.default.removeItem(at: url) }
        let previews = stage.previews

        // Linked Figure 1 -> linked card (isByNumber == false, headerHeight == 32)
        try stage.move(to: try point(for: "Figure 1", in: stage))
        await previews.opening?.value
        let linked = try #require(previews.current)
        #expect(!linked.reading.isByNumber && linked.headerHeight == 32)

        // Dismiss open card (which sits over y=670/y=640) before moving pointer to subsequent targets
        previews.closeOne()
        try stage.move(to: NSPoint(x: 4, y: 4))

        // Section link -> stays nil
        try stage.move(to: try point(for: "3", in: stage))
        await previews.opening?.value
        #expect(previews.current == nil)

        try stage.move(to: NSPoint(x: 4, y: 4))

        // Unlinked Table 2 -> linkless card (isByNumber == true, headerHeight == 54)
        try stage.move(to: try point(for: "Table 2", in: stage))
        await previews.opening?.value
        let unlinked = try #require(previews.current)
        #expect(unlinked.reading.isByNumber && unlinked.headerHeight == 54)
    }

    @Test func commandRVisitsLinklessReferencesInReadingOrderAndVisitCanGoBack() async throws {
        let leftLine = "Ordinary left column text line long enough to detect."
        let rightLine = "Ordinary right column text line long enough to detect."
        let data = linklessPDF(pages: [
            { ctx, _, _ in
                self.draw(leftLine, 54, 740, in: ctx)
                self.draw("Left column discusses Fig. 1 early.", 54, 710, in: ctx)
                self.draw(leftLine, 54, 680, in: ctx)
                self.draw(leftLine, 54, 650, in: ctx)
                self.draw(rightLine, 324, 740, in: ctx)
                self.draw("Right column discusses Table 2 later.", 324, 710, in: ctx)
                self.draw(rightLine, 324, 680, in: ctx)
                self.draw(rightLine, 324, 650, in: ctx)
            },
            { ctx, _, _ in
                ctx.setFillColor(red: 0.2, green: 0.6, blue: 0.3, alpha: 1)
                ctx.fill(CGRect(x: 160, y: 540, width: 220, height: 100))
                ctx.setFillColor(gray: 0, alpha: 1)
                self.draw("Figure 1: Target figure one.", 160, 520, in: ctx)

                self.draw("Table 2: Target table two.", 140, 380, in: ctx)
                ctx.fill(CGRect(x: 140, y: 364, width: 240, height: 1))
                self.draw("Row 1       42", 145, 350, in: ctx)
                ctx.fill(CGRect(x: 140, y: 340, width: 240, height: 1))
            }
        ])
        let (stage, url) = try await linklessStage(data: data)
        defer { try? FileManager.default.removeItem(at: url) }
        let previews = stage.previews

        previews.step(1)
        await previews.opening?.value
        #expect(previews.current?.reading.target.kind == .figure)

        previews.step(1)
        await previews.opening?.value
        let tableCard = try #require(previews.current)
        #expect(tableCard.reading.target.kind == .table)

        tableCard.visitButton.performClick(nil)
        #expect(previews.current == nil && stage.reader.pageNumber == 2)
        stage.reader.view.goBack(nil)
        #expect(stage.reader.pageNumber == 1)
    }

    @Test func commandRWhileIndexPendingAwaitsIndexing() async throws {
        let data = linklessPDF(pages: [
            { ctx, _, _ in self.draw("Pending index cites [1].", 72, 700, in: ctx) },
            { ctx, _, _ in
                self.draw("References", 72, 740, size: 13, in: ctx)
                self.draw("[1] Pending index reference target, 2024.", 72, 710, in: ctx)
            }
        ])
        let (stage, url) = try await linklessStage(data: data, immediateIndex: false)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(!stage.previews.finder.isIndexReady)

        stage.previews.step(1)
        let task = try #require(stage.previews.opening)
        await task.value
        let card = try #require(stage.previews.current)
        #expect(card.reading.isByNumber && card.reading.target.number == "1")
    }
}
