import AppKit
import CoreImage
import PDFKit
import Testing
@testable import DDReader

/// 夜间把页面变暗: the colors, the switch, and that nothing written to a file is touched by it.
@MainActor
@Suite(.exclusive)
struct NightPagesTests {
    private static let white = SIMD3<Double>(1, 1, 1)
    private static let black = SIMD3<Double>(0, 0, 0)

    private func settings() throws -> NightPages {
        NightPages(defaults: try #require(UserDefaults(suiteName: "DDReader-night-\(UUID().uuidString)")))
    }

    private func rgb(_ color: NSColor) throws -> (color: SIMD3<Double>, alpha: Double) {
        let c = try #require(color.usingColorSpace(.sRGB))
        return (SIMD3(Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent)), Double(c.alphaComponent))
    }

    /// `color` laid over the white page, then dimmed with it.
    private func shown(_ color: NSColor) throws -> SIMD3<Double> {
        let top = try rgb(color)
        let mark: SIMD3<Double> = top.color * top.alpha, page: SIMD3<Double> = Self.white * (1 - top.alpha)
        return PageLight.dimmed(mark + page)
    }

    private func luminance(_ c: SIMD3<Double>) -> Double {
        func channel(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * channel(c.x) + 0.7152 * channel(c.y) + 0.0722 * channel(c.z)
    }

    private func contrast(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double {
        let (x, y) = (luminance(a), luminance(b))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    private func isClose(_ a: SIMD3<Double>, _ b: SIMD3<Double>, within limit: Double = 0.012) -> Bool {
        abs(a.x - b.x) < limit && abs(a.y - b.y) < limit && abs(a.z - b.z) < limit
    }

    private func pages(_ count: Int = 2) throws -> URL {
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("DD-night-\(UUID().uuidString).pdf")
        let context = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
        for index in 1...count {
            context.beginPDFPage(nil)
            context.textPosition = CGPoint(x: 50, y: 700)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "Page \(index) is read at night.")), context)
            context.endPDFPage()
        }
        context.closePDF()
        return url
    }

    // MARK: Colors

    @Test func paperTurnsDarkAndInkTurnsLight() {
        let paper = PageLight.dimmed(Self.white), ink = PageLight.dimmed(Self.black)
        #expect(isClose(paper, PageLight.paper))
        #expect(isClose(ink, PageLight.ink))
        #expect(luminance(paper) < 0.02)
        #expect(contrast(paper, ink) > 10)
        // Not the hard black and white that makes letters swim.
        #expect(luminance(ink) < 0.8)
    }

    /// A red curve stays red and a blue link stays blue, or a figure's legend would lie.
    @Test func colorsKeepTheirHue() {
        let red = PageLight.dimmed(SIMD3(0.84, 0.15, 0.16))
        #expect(red.x > red.y + 0.2 && red.x > red.z + 0.2)
        let green = PageLight.dimmed(SIMD3(0.17, 0.63, 0.17))
        #expect(green.y > green.x + 0.2 && green.y > green.z + 0.2)
        let blue = PageLight.dimmed(SIMD3(0.02, 0.27, 0.68))
        #expect(blue.z > blue.x + 0.2 && blue.z > blue.y + 0.1)
        for color in [red, green, blue] { #expect(contrast(color, PageLight.paper) > 3) }
    }

    /// The canvas around the page goes through the same filter, so it is set to what comes out right.
    @Test func theCanvasComesOutAsWanted() throws {
        let before = try rgb(PageLight.canvas).color
        #expect(isClose(PageLight.dimmed(before), PageLight.surround))
        #expect(luminance(PageLight.surround) > luminance(PageLight.paper), "the page still stands out from the canvas")
        #expect(luminance(PageLight.surround) < 0.05)
    }

    /// Core Animation runs the filters on linear values; there they have to do what `dimmed` says.
    @Test func theFiltersDoTheSameAsTheFormula() throws {
        let space = try #require(CGColorSpace(name: CGColorSpace.extendedLinearSRGB))
        let context = CIContext(options: [.workingColorSpace: space])
        let sRGB = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        for color in [Self.white, Self.black, SIMD3(0.5, 0.5, 0.5), SIMD3(0.84, 0.15, 0.16), SIMD3(0.02, 0.27, 0.68), SIMD3(1, 0.9, 0.55)] {
            var image = CIImage(color: try #require(CIColor(red: color.x, green: color.y, blue: color.z, colorSpace: sRGB)))
                .cropped(to: CGRect(x: 0, y: 0, width: 4, height: 4))
            let filters = PageLight.filters()
            #expect(!filters.isEmpty)
            for filter in filters {
                filter.setValue(image, forKey: kCIInputImageKey)
                image = try #require(filter.outputImage)
            }
            var pixel = [UInt8](repeating: 0, count: 4)
            context.render(image, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 1, y: 1, width: 1, height: 1),
                           format: .RGBA8, colorSpace: sRGB)
            let result = SIMD3<Double>(Double(pixel[0]) / 255, Double(pixel[1]) / 255, Double(pixel[2]) / 255)
            #expect(isClose(result, PageLight.dimmed(color), within: 0.02), "\(color): \(result), \(PageLight.dimmed(color))")
        }
    }

    // MARK: What lies on the page

    @Test func highlightsShowAndTheirTextStaysReadable() throws {
        let aqua = try #require(NSAppearance(named: .aqua))
        var seen: [SIMD3<Double>] = []
        for color in MarkColor.allCases {
            let mark = Theme.markColor(MarkKind(style: .highlight, color: color), for: aqua, dimmed: true)
            let fill = try shown(mark)
            #expect(contrast(fill, PageLight.ink) >= 4.5, "text on \(color)")
            #expect(contrast(fill, PageLight.paper) >= 1.4, "\(color) against the page")
            for other in seen { #expect(!isClose(fill, other, within: 0.08), "\(color) looks like another color") }
            seen.append(fill)
        }
    }

    @Test func linesAndNoteIconsShow() throws {
        let aqua = try #require(NSAppearance(named: .aqua))
        for color in MarkColor.allCases {
            for style in [MarkStyle.underline, .strikeout] {
                let line = Theme.markColor(MarkKind(style: style, color: color), for: aqua, dimmed: true)
                #expect(contrast(try shown(line), PageLight.paper) >= 4.5, "\(style) in \(color)")
            }
            #expect(contrast(try shown(Theme.stickyInk(color, dimmed: true)), PageLight.paper) >= 4, "note icon in \(color)")
            // A text box is a light paper with dark words; both turn over together.
            let paper = try shown(Theme.stickyPaper(color)), words = try shown(Theme.stickyText)
            #expect(contrast(paper, words) >= 4.5, "text box in \(color)")
        }
    }

    @Test func aWhitePageKeepsTheColorsItHad() throws {
        let dark = try #require(NSAppearance(named: .darkAqua))
        for color in MarkColor.allCases {
            let kind = MarkKind(style: .highlight, color: color)
            #expect(try rgb(Theme.markColor(kind, for: dark)) == rgb(Theme.markColor(kind, for: dark, dimmed: false)))
            #expect(try rgb(Theme.stickyInk(color)) == rgb(Theme.hex(Theme.markHue(color))))
        }
    }

    // MARK: The switch

    @Test func theLightAndTheDarkLookRememberTheirOwnChoice() throws {
        let night = try settings()
        let light = try #require(NSAppearance(named: .aqua)), dark = try #require(NSAppearance(named: .darkAqua))
        #expect(!night.isOn(in: light) && !night.isOn(in: dark), "an update changes nobody's pages")
        night.setOn(true, in: dark)
        #expect(night.isOn(in: dark) && !night.isOn(in: light))
        night.setOn(true, in: light)
        night.setOn(false, in: dark)
        #expect(!night.isOn(in: dark) && night.isOn(in: light))
    }

    @Test func switchingDimsTheScrollingPagesAndBack() throws {
        let url = try pages()
        defer { try? FileManager.default.removeItem(at: url) }
        let reader = Reader()
        let view = reader.view
        view.nightPages = try settings()
        try reader.open(url)
        reader.jump("2")
        let scale = view.scaleFactor
        let scroll = try #require(view.documentView?.enclosingScrollView)
        let look = scroll.appearance?.name
        defer { PageLight.marksAreDimmed = false }

        view.toggleNightPages()
        #expect(view.isDimmed && PageLight.marksAreDimmed)
        #expect(scroll.contentFilters.count == PageLight.filters().count)
        #expect(view.contentFilters.isEmpty, "notices and the search bar lie on the view itself and stay as they are")
        #expect(scroll.appearance?.name == .aqua)
        #expect(reader.pageNumber == 2 && view.scaleFactor == scale)

        view.toggleNightPages()
        #expect(!view.isDimmed && !PageLight.marksAreDimmed)
        #expect(scroll.contentFilters.isEmpty)
        #expect(scroll.appearance?.name == look)
        #expect(reader.pageNumber == 2 && view.scaleFactor == scale)
    }

    @Test func theNextBookAndANewWindowOpenDimmed() throws {
        let first = try pages(), second = try pages(1)
        defer { for url in [first, second] { try? FileManager.default.removeItem(at: url) } }
        let night = try settings()
        let reader = Reader()
        reader.view.nightPages = night
        try reader.open(first)
        reader.view.toggleNightPages()
        defer { PageLight.marksAreDimmed = false }
        try reader.open(second)
        #expect(reader.view.isDimmed)
        #expect(reader.view.documentView?.enclosingScrollView?.contentFilters.isEmpty == false)

        let later = Reader()
        later.view.nightPages = night
        try later.open(first)
        #expect(later.view.isDimmed)
    }

    @Test func marksOnThePageFollowTheSwitch() throws {
        let url = try pages(1)
        let store = FileManager.default.temporaryDirectory.appendingPathComponent("DD-night-notes-\(UUID().uuidString).json")
        defer { for file in [url, store] { try? FileManager.default.removeItem(at: file) } }
        let reader = Reader(notes: NoteStore(storageURL: store))
        reader.view.nightPages = try settings()
        reader.markPreferences = MarkPreferences(defaults: try #require(UserDefaults(suiteName: "DDReader-night-\(UUID().uuidString)")))
        try reader.open(url)
        let page = try #require(reader.view.document?.page(at: 0))
        reader.view.currentSelection = try #require(page.selection(for: NSRange(location: 0, length: 6)))
        let kind = MarkKind(style: .underline, color: .blue)
        try #require(reader.highlightCurrentSelection(undoManager: nil, kind: kind) != nil)
        func mark() throws -> PDFAnnotation { try #require(page.annotations.first(where: HighlightRenderer.isHighlightAnnotation)) }
        let day = try rgb(try mark().color)

        defer { PageLight.marksAreDimmed = false }
        reader.view.toggleNightPages()
        let night = try rgb(try mark().color)
        #expect(!isClose(day.color, night.color, within: 0.05))
        // The copy to take along is made for a white page.
        #expect(try rgb(AnnotatedPDFExport.markupAnnotation(kind: kind, rects: [CGRect(x: 0, y: 0, width: 9, height: 9)], date: Date()).color)
            == rgb(Theme.exportMarkColor(kind)))
        let note = PageItem(documentFingerprint: "fp", pageIndex: 0, kind: .sticky, frame: CGRect(x: 5, y: 5, width: 22, height: 22), text: "note")
        #expect(try rgb(PageItemRenderer.annotation(for: note, export: Date()).color) == rgb(Theme.stickyInk(.yellow)))
        #expect(try rgb(PageItemRenderer.annotation(for: note).color) == rgb(Theme.stickyInk(.yellow, dimmed: true)))
        reader.view.toggleNightPages()
        #expect(isClose(try rgb(try mark().color).color, day.color))
    }

    /// The exported file, drawn as another app would, is the same with the page dimmed or not.
    @Test func anExportedCopyIsNotDimmed() throws {
        let url = try pages(1)
        let store = FileManager.default.temporaryDirectory.appendingPathComponent("DD-night-notes-\(UUID().uuidString).json")
        let copies = (0..<2).map { FileManager.default.temporaryDirectory.appendingPathComponent("DD-night-copy\($0)-\(UUID().uuidString).pdf") }
        defer { for file in [url, store] + copies { try? FileManager.default.removeItem(at: file) } }
        let reader = Reader(notes: NoteStore(storageURL: store))
        reader.view.nightPages = try settings()
        try reader.open(url)
        let page = try #require(reader.view.document?.page(at: 0))
        reader.view.currentSelection = try #require(page.selection(for: NSRange(location: 0, length: 6)))
        try #require(reader.highlightCurrentSelection(undoManager: nil, kind: .defaultKind) != nil)
        defer { PageLight.marksAreDimmed = false }

        var drawn: [Data] = []
        for copy in copies {
            try reader.exportAnnotatedCopy(to: copy)
            let page = try #require(PDFDocument(url: copy)?.page(at: 0))
            let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
            let context = try #require(CGContext(data: nil, width: 612, height: 792, bitsPerComponent: 8, bytesPerRow: 612 * 4,
                                                 space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(.white)
            context.fill(CGRect(x: 0, y: 0, width: 612, height: 792))
            page.draw(with: .mediaBox, to: context)
            drawn.append(Data(bytes: try #require(context.data), count: 612 * 4 * 792))
            reader.view.toggleNightPages()
        }
        #expect(drawn[0] == drawn[1])
        #expect(drawn[0].filter { $0 == 255 }.count > drawn[0].count * 9 / 10, "a white page")
    }

    @Test func theBoxTypedIntoOnAFormMatchesThePage() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("DD-night-form-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        try SampleForm.data().write(to: url)
        let reader = Reader()
        reader.view.nightPages = try settings()
        try reader.open(url)
        defer { PageLight.marksAreDimmed = false }
        reader.editFormField(FormFieldKey(page: 0, index: 1))
        let editor = try #require(reader.formEditor)
        #expect(editor.textView.textColor == .black)
        reader.view.toggleNightPages()
        let words = try rgb(try #require(editor.textView.textColor)).color
        let box = try rgb(try #require(editor.container.layer?.backgroundColor.flatMap(NSColor.init(cgColor:)))).color
        #expect(contrast(words, box) > 7)
        #expect(luminance(box) < 0.05)
        reader.finishFormEditing()
    }

    // MARK: The button

    @Test func theButtonSaysWhatAPressWillDo() {
        let hud = ReaderHUD()
        #expect(hud.nightButton.toolTip?.contains("变暗") == true)
        #expect(hud.nightButton.toolTip?.contains("⇧⌘M") == true)
        #expect(hud.nightButton.image != nil)
        hud.showDimmed(true)
        #expect(hud.nightButton.toolTip?.contains("白纸") == true)
        #expect(hud.nightButton.accessibilityLabel()?.contains("白纸") == true)
        hud.showDimmed(false)
        #expect(hud.nightButton.toolTip?.contains("变暗") == true)
    }

    @Test func theCapsuleHoldsTheButtonOnANarrowPage() {
        for language in AppLanguage.allCases {
            AppLanguage.$forNow.withValue(language) {
                for room: CGFloat in [900, 344, 260] {
                    let hud = ReaderHUD()
                    hud.totalLabel.stringValue = "/ 1234"
                    hud.scaleLabel.stringValue = "100%"
                    hud.frame = CGRect(x: 0, y: 0, width: hud.width(fitting: room), height: ReaderHUD.height)
                    hud.layoutSubtreeIfNeeded()
                    for control in [hud.nightButton, hud.pageField] as [NSView] {
                        let place = hud.convert(control.bounds, from: control)
                        #expect(place.width >= 20 && hud.bounds.contains(place), "\(language), \(room): \(place)")
                    }
                }
            }
        }
    }
}
