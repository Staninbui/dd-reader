import AppKit
import PDFKit
import Testing
@testable import DDReader

/// A small form shaped like the 年末調整 ones: a furigana box one character tall, a name box that
/// overlaps it and is painted white, a number split into cells, an address of several lines, a
/// check box, a pair of radio buttons and a menu. Fonts are the ones such forms name without embedding.
enum SampleForm {
    static let objects: [String] = [
        """
        << /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [5 0 R 6 0 R 7 0 R 8 0 R 9 0 R 10 0 R 17 0 R] /DR << /Font << /Mincho 13 0 R /Helv 4 0 R >> >> /DA (/Helv 0 Tf 0 g) >> >>
        """,
        """
        << /Type /Pages /Kids [3 0 R] /Count 1 >>
        """,
        """
        << /Type /Page /Parent 2 0 R /MediaBox [0 0 400 300] /Resources << /Font << /Mincho 13 0 R /Helv 4 0 R >> >> /Contents 16 0 R /Annots [5 0 R 6 0 R 7 0 R 8 0 R 9 0 R 11 0 R 12 0 R 17 0 R] >>
        """,
        """
        << /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>
        """,
        """
        << /Type /Annot /Subtype /Widget /FT /Tx /T (kana) /P 3 0 R /F 4 /Rect [100 240 260 250] /DA (/Mincho 11 Tf 0 g) >>
        """,
        """
        << /Type /Annot /Subtype /Widget /FT /Tx /T (name) /P 3 0 R /F 4 /Rect [100 214 260 245] /DA (/Mincho 12 Tf 0 g) /MK << /BG [1] >> >>
        """,
        """
        << /Type /Annot /Subtype /Widget /FT /Tx /T (number) /P 3 0 R /F 4 /Ff 16777216 /MaxLen 12 /Rect [100 180 280 196] /DA (/Helv 0 Tf 0 g) >>
        """,
        """
        << /Type /Annot /Subtype /Widget /FT /Tx /T (address) /P 3 0 R /F 4 /Ff 4096 /Rect [100 130 220 160] /DA (/Mincho 10 Tf 0 g) >>
        """,
        """
        << /Type /Annot /Subtype /Widget /FT /Btn /T (agree) /P 3 0 R /F 4 /Rect [100 100 114 114] /V /Off /AS /Off /MK << /CA (4) >> /AP << /N << /On 14 0 R /Off 15 0 R >> >> >>
        """,
        """
        << /FT /Btn /Ff 49152 /T (kind) /V /Off /Kids [11 0 R 12 0 R] >>
        """,
        """
        << /Type /Annot /Subtype /Widget /Parent 10 0 R /P 3 0 R /F 4 /Rect [100 70 114 84] /AS /Off /MK << /CA (l) >> /AP << /N << /A 14 0 R /Off 15 0 R >> >> >>
        """,
        """
        << /Type /Annot /Subtype /Widget /Parent 10 0 R /P 3 0 R /F 4 /Rect [130 70 144 84] /AS /Off /MK << /CA (l) >> /AP << /N << /B 14 0 R /Off 15 0 R >> >> >>
        """,
        """
        << /Type /Font /Subtype /Type0 /BaseFont /MS-Mincho /Encoding /90ms-RKSJ-H /DescendantFonts [<< /Type /Font /Subtype /CIDFontType2 /BaseFont /MS-Mincho /CIDSystemInfo << /Registry (Adobe) /Ordering (Japan1) /Supplement 2 >> /DW 1000 /FontDescriptor << /Type /FontDescriptor /FontName /MS-Mincho /Flags 7 /FontBBox [0 -137 1000 859] /ItalicAngle 0 /Ascent 859 /Descent -137 /CapHeight 769 /StemV 78 >> >>] >>
        """,
        """
        << /Type /XObject /Subtype /Form /BBox [0 0 14 14] /Length 20 >>
        stream
        0 g 3 3 8 8 re f    
        endstream
        """,
        """
        << /Type /XObject /Subtype /Form /BBox [0 0 14 14] /Length 0 >>
        stream

        endstream
        """,
        """
        << /Length 67 >>
        stream
        BT /Mincho 9 Tf 20 241 Td <8374838A834B8369> Tj ET                 
        endstream
        """,
        """
        << /Type /Annot /Subtype /Widget /FT /Ch /T (menu) /P 3 0 R /F 4 /Ff 131072 /Opt [(A) (B)] /Rect [300 180 340 196] /DA (/Helv 0 Tf 0 g) >>
        """
    ]

    /// Without `overlapping` the name box ends below the furigana box. PDFKit paints a field's
    /// background by itself, so in other readers the white box covers whatever lies under it.
    static func data(overlapping: Bool = true) -> Data {
        data(objects.map {
            overlapping ? $0 : $0.replacingOccurrences(of: "/Rect [100 214 260 245]", with: "/Rect [100 214 260 239]")
        })
    }

    static func data(_ objects: [String]) -> Data {
        var out = "%PDF-1.7\n"
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(out.utf8.count)
            out += "\(index + 1) 0 obj\n\(object)\nendobj\n"
        }
        let start = out.utf8.count
        out += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for offset in offsets { out += String(format: "%010d 00000 n \n", offset) }
        out += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(start)\n%%EOF\n"
        return Data(out.utf8)
    }
}

@MainActor
@Suite(.exclusive)
struct FormFillingTests {
    private static let kana = "サイトウ ヒロシ"
    private static let scale: CGFloat = 6

    private func inTempDir(_ body: (URL) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DD-form-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try body(dir)
    }

    private func form(in dir: URL, overlapping: Bool = true) throws -> URL {
        let url = dir.appendingPathComponent("申告書.pdf")
        try SampleForm.data(overlapping: overlapping).write(to: url)
        return url
    }

    private func field(_ name: String, in document: PDFDocument?) throws -> PDFAnnotation {
        try #require(document?.page(at: 0)?.annotations.first { $0.fieldName == name })
    }

    private func radios(in document: PDFDocument?) throws -> [PDFAnnotation] {
        try #require(document?.page(at: 0)).annotations
            .filter { FormFilling.isField($0) && $0.bounds.minY == 70 }.sorted { $0.bounds.minX < $1.bounds.minX }
    }

    /// Dark pixels of a page's `area` as PDFKit draws the page, fields included.
    private func ink(_ page: PDFPage, in area: CGRect, darkerThan limit: Int = 300) throws -> Int {
        let context = try #require(Self.bitmap(area.size, scale: Self.scale))
        context.translateBy(x: -area.minX, y: -area.minY)
        page.draw(with: .mediaBox, to: context)
        return Self.darkPixels(context, darkerThan: limit)
    }

    static func bitmap(_ size: CGSize, scale: CGFloat) -> CGContext? {
        let width = Int((size.width * scale).rounded(.up)), height = Int((size.height * scale).rounded(.up))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        return context
    }

    static func darkPixels(_ context: CGContext, darkerThan limit: Int = 300) -> Int {
        guard let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return 0 }
        return stride(from: 0, to: context.width * context.height * 4, by: 4)
            .count { Int(data[$0]) + Int(data[$0 + 1]) + Int(data[$0 + 2]) < limit }
    }

    /// What `text` looks like when nothing hides any of it.
    private func wholeInk(_ text: String, style: FormFieldText.Style, box: CGRect) throws -> Int {
        let context = try #require(Self.bitmap(CGSize(width: box.width + 40, height: box.height + 40), scale: Self.scale))
        context.translateBy(x: 20 - box.minX, y: 20 - box.minY)
        FormFieldText.draw(text, style: style, in: box, color: .black, context: context)
        return Self.darkPixels(context)
    }

    // MARK: Layout

    @Test func everythingTypedStaysInsideTheBox() {
        let mincho = NSFont(name: "HiraMinProN-W3", size: 11), helvetica = NSFont(name: "Helvetica", size: 12)
        let short = CGRect(x: 100, y: 240, width: 160, height: 10)
        let cases: [(String, FormFieldText.Style, CGRect)] = [
            (Self.kana, .init(font: mincho, japanese: true), short),
            (Self.kana, .init(font: helvetica), short),
            (Self.kana, .init(font: nil), short),
            ("ガギグゲゴ パピプペポ ジャッキー", .init(font: mincho, japanese: true), short),
            ("とても長い名前がここに入るので一行には収まりきらない氏名", .init(font: mincho, japanese: true), short),
            ("斎藤 博", .init(font: mincho, alignment: .center, japanese: true), CGRect(x: 100, y: 214, width: 160, height: 31)),
            ("123456789012", .init(font: helvetica, combCells: 12), CGRect(x: 100, y: 180, width: 180, height: 16)),
            ("埼玉県川口市どこか一丁目二番三号 なんとかマンション四〇五号室", .init(font: mincho, multiline: true, japanese: true),
             CGRect(x: 100, y: 130, width: 120, height: 30))
        ]
        for (text, style, box) in cases {
            let drawn = FormFieldText.outlines(for: text, style: style, in: box).boundingBoxOfPath
            #expect(!drawn.isNull && drawn.width > 5, "\(text) is drawn")
            #expect(box.insetBy(dx: -0.3, dy: -0.3).contains(drawn), "\(text): \(drawn) leaves \(box)")
        }
    }

    @Test func fontsFollowTheForm() {
        let mincho = NSFont(name: "HiraMinProN-W3", size: 12), arial = NSFont(name: "ArialMT", size: 11)
        #expect(FormFieldText.font(for: "サイトウ", style: .init(font: mincho, japanese: true), size: 9).fontName == "HiraMinProN-W3")
        #expect(FormFieldText.font(for: "1234567", style: .init(font: arial, japanese: true), size: 11).fontName == "ArialMT")
        #expect(FormFieldText.font(for: "百万円", style: .init(font: arial, japanese: true), size: 11).fontName == "HiraginoSans-W3")
    }

    @Test func aRoomyFieldKeepsTheFormsOwnSizeAndACellHoldsOneCharacter() {
        let font = NSFont(name: "HiraMinProN-W3", size: 11)
        let roomy = CGRect(x: 0, y: 0, width: 300, height: 40)
        let line = FormFieldText.lines(for: "斎藤", style: .init(font: font, japanese: true), in: roomy)
        #expect(line.count == 1)
        #expect(abs(CTLineGetTypographicBounds(line[0].line, nil, nil, nil) - 22) < 0.5, "two characters at 11 pt")

        let box = CGRect(x: 100, y: 180, width: 180, height: 16)
        let cells = FormFieldText.lines(for: "12345678901299", style: .init(font: font, combCells: 12), in: box)
        #expect(cells.count == 12, "extra digits have no cell")
        for (index, cell) in cells.enumerated() {
            #expect(cell.origin.x >= 100 + CGFloat(index) * 15 && cell.origin.x < 115 + CGFloat(index) * 15)
        }
    }

    // MARK: On the page

    @Test func katakanaInAShortBoxIsNotCoveredByTheFieldBelow() throws {
        try inTempDir { dir in
            let reader = Reader()
            try reader.open(form(in: dir))
            let document = reader.view.document
            let kana = try #require(field("kana", in: document) as? FormFieldAnnotation, "the app draws the field itself")
            let page = try #require(document?.page(at: 0))
            #expect(kana.textStyle.japanese, "the page is Japanese")
            #expect(try ink(page, in: kana.bounds) == 0)

            kana.widgetStringValue = Self.kana
            let whole = try wholeInk(Self.kana, style: kana.textStyle, box: kana.bounds)
            let shown = try ink(page, in: kana.bounds)
            #expect(whole > 500)
            #expect(Double(shown) > Double(whole) * 0.93, "only \(shown) of \(whole) ink pixels show")

            // Filling the box below must not take any of it away again.
            try field("name", in: document).widgetStringValue = "斎藤 博"
            let upper = CGRect(x: 100, y: 245.5, width: 160, height: 4.5)
            #expect(try ink(page, in: upper) > whole / 4)
            #expect(try ink(page, in: kana.bounds) >= shown)
        }
    }

    @Test func textStandsUprightWhenPDFKitHandsOverAMirroredContext() throws {
        try inTempDir { dir in
            let reader = Reader()
            try reader.open(form(in: dir))
            let kana = try #require(field("kana", in: reader.view.document) as? FormFieldAnnotation)
            kana.widgetStringValue = Self.kana
            let area = kana.bounds
            @MainActor func pixels(mirrored: Bool) throws -> [Bool] {
                let context = try #require(Self.bitmap(area.size, scale: Self.scale))
                if mirrored {
                    context.translateBy(x: 0, y: area.height)
                    context.scaleBy(x: 1, y: -1)
                }
                context.translateBy(x: -area.minX, y: -area.minY)
                kana.draw(with: .mediaBox, in: context)
                let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
                return stride(from: 0, to: context.width * context.height * 4, by: 4).map { data[$0] < 128 }
            }
            let upright = try pixels(mirrored: false), onScreen = try pixels(mirrored: true)
            let ink = upright.count { $0 }
            #expect(ink > 500)
            #expect(zip(upright, onScreen).count { $0 != $1 } < ink / 10)
        }
    }

    @Test func anEmptyMenuShowsItsArrowAndACopyLeavesTheArrowToItsReader() throws {
        try inTempDir { dir in
            let reader = Reader()
            try reader.open(form(in: dir))
            let document = try #require(reader.view.document), page = try #require(document.page(at: 0))
            let menu = try field("menu", in: document)
            #expect(try ink(page, in: menu.bounds, darkerThan: 700) > 100, "the grey arrow")
            FormFilling.keepValues(in: document)
            #expect(try ink(page, in: menu.bounds, darkerThan: 700) == 0)
        }
    }

    // MARK: Typing

    private func host(_ reader: Reader) -> ReadingWindow {
        _ = NSApplication.shared
        let window = ReadingWindow(contentRect: CGRect(x: 0, y: 0, width: 940, height: 700),
                                   styleMask: .titled, backing: .buffered, defer: false)
        window.reader = reader
        NotificationCenter.default.removeObserver(window, name: NSApplication.didResignActiveNotification, object: nil)
        window.contentView = ReadingWorkspace(reader: reader, dictionary: DictionarySession(service: TestDictionary([:]), speaker: Speaker()))
        window.contentView?.layoutSubtreeIfNeeded()
        return window
    }

    @Test func typingHappensInABoxThatShowsAllOfItAndTabGoesOn() throws {
        try inTempDir { dir in
            let reader = Reader()
            let window = host(reader)
            try reader.open(form(in: dir))
            window.contentView?.layoutSubtreeIfNeeded()
            let document = try #require(reader.view.document), page = try #require(document.page(at: 0))
            let kana = try field("kana", in: document)

            let middle = reader.view.convert(CGPoint(x: kana.bounds.midX, y: kana.bounds.maxY - 2), from: page)
            #expect(reader.formTextField(at: middle) == FormFieldKey(page: 0, index: 0))
            reader.editFormField(FormFieldKey(page: 0, index: 0))
            let first = try #require(reader.formEditor)
            #expect(window.firstResponder === first.textView)
            first.textView.insertText(Self.kana, replacementRange: NSRange(location: NSNotFound, length: 0))
            let covered = reader.view.convert(kana.bounds, from: page)
            #expect(first.container.frame.insetBy(dx: -1, dy: -1).contains(covered), "nothing of the field shows around the editor")
            let layout = try #require(first.textView.layoutManager), area = try #require(first.textView.textContainer)
            #expect(layout.usedRect(for: area).height <= first.container.bounds.height, "the typed line is not cut")

            first.textView.insertTab(nil)
            #expect(kana.widgetStringValue == Self.kana)
            let second = try #require(reader.formEditor)
            #expect(second.key == FormFieldKey(page: 0, index: 1), "Tab goes to the next field of the form")
            second.textView.insertText("斎藤 博", replacementRange: NSRange(location: NSNotFound, length: 0))
            second.textView.cancelOperation(nil)
            #expect(reader.formEditor == nil)
            #expect((try field("name", in: document).widgetStringValue ?? "").isEmpty, "Esc leaves the field as it was")

            reader.editFormField(FormFieldKey(page: 0, index: 2))
            reader.formEditor?.textView.insertText("１２３４５６７８９０１２３", replacementRange: NSRange(location: NSNotFound, length: 0))
            #expect(reader.hasUnsavedForm(), "asking about unsaved entries takes in the one being typed")
            #expect(try field("number", in: document).widgetStringValue == "123456789012")
        }
    }

    @Test func onlyWholeNumbersTurnHalfWidth() {
        #expect(FormFilling.tidied("１，２３４", divided: false) == "1,234")
        #expect(FormFilling.tidied("サイトウ １", divided: false) == "サイトウ １")
        #expect(FormFilling.tidied("川口市１−２", divided: false) == "川口市１−２")
        #expect(FormFilling.tidied("サイトウ", divided: true) == "サイトウ")
        #expect(FormFilling.tidied("カ１２", divided: true) == "カ12")
    }

    @Test func anEntryCanBeUndone() throws {
        try inTempDir { dir in
            let reader = Reader(), undo = UndoManager()
            try reader.open(form(in: dir))
            let key = FormFieldKey(page: 0, index: 0)
            reader.setFormText(Self.kana, key: key, undoManager: undo)
            #expect(undo.undoActionName == "填写表单")
            undo.undo()
            #expect((try field("kana", in: reader.view.document).widgetStringValue ?? "").isEmpty)
            undo.redo()
            #expect(try field("kana", in: reader.view.document).widgetStringValue == Self.kana)
        }
    }

    // MARK: Saving

    @Test func savingWritesACopyThatHoldsEveryValueAndLeavesTheFormAlone() throws {
        try inTempDir { dir in
            let url = try form(in: dir)
            let before = try Data(contentsOf: url)
            let reader = Reader()
            try reader.open(url)
            let document = reader.view.document
            #expect(!reader.hasUnsavedForm())
            #expect(reader.filledFormValues.isEmpty)

            try field("kana", in: document).widgetStringValue = Self.kana
            try field("name", in: document).widgetStringValue = "斎藤 博"
            try field("number", in: document).widgetStringValue = "123456789012"
            try field("address", in: document).widgetStringValue = "埼玉県川口市\n一丁目二番三号"
            try field("agree", in: document).buttonWidgetState = .onState
            try radios(in: document)[1].buttonWidgetState = .onState
            try field("menu", in: document).widgetStringValue = "B"
            #expect(reader.hasUnsavedForm())

            #expect(throws: FormSaveError.wouldOverwriteOriginal) { try reader.saveForm(to: url) }
            let copyURL = dir.appendingPathComponent(FormFilling.suggestedFileName(for: url))
            #expect(copyURL.lastPathComponent == "申告書（已填写）.pdf")
            try reader.saveForm(to: copyURL)
            #expect(!reader.hasUnsavedForm())
            #expect(reader.formSession?.copyURL == copyURL)
            #expect(try Data(contentsOf: url) == before, "the blank form is untouched")

            // A plain PDFKit reader, as 预览 is, without this app's drawing.
            let copy = try #require(PDFDocument(url: copyURL))
            #expect(FormFilling.text(of: try field("kana", in: copy)) == Self.kana)
            #expect(FormFilling.text(of: try field("name", in: copy)) == "斎藤 博")
            #expect(FormFilling.text(of: try field("number", in: copy)) == "123456789012")
            #expect(FormFilling.same(.text(FormFilling.text(of: try field("address", in: copy))),
                                     .text("埼玉県川口市\n一丁目二番三号")))
            #expect(try field("menu", in: copy).widgetStringValue == "B")
            #expect(try field("agree", in: copy).buttonWidgetState == .onState)
            #expect(try radios(in: copy).map(\.buttonWidgetState) == [.offState, .onState])
            #expect(try radios(in: copy)[1].widgetStringValue == "B")
            let page = try #require(copy.page(at: 0)), pair = try radios(in: copy).map(\.bounds)
            let marked = try ink(page, in: pair[1]), unmarked = try ink(page, in: pair[0])
            #expect(marked > unmarked + 100, "the mark shows")
            #expect(try ink(page, in: field("agree", in: copy).bounds) > 100)

            // Opened here again, the buttons are on, and can be switched and saved once more.
            let again = Reader()
            try again.open(copyURL)
            #expect(!again.hasUnsavedForm())
            let reopened = again.view.document
            #expect(try field("agree", in: reopened).buttonWidgetState == .onState)
            #expect(try radios(in: reopened).map(\.buttonWidgetState) == [.offState, .onState])
            try radios(in: reopened)[0].buttonWidgetState = .onState
            try radios(in: reopened)[1].buttonWidgetState = .offState
            try radios(in: reopened)[0].buttonWidgetState = .onState
            let secondURL = dir.appendingPathComponent("second.pdf")
            try again.saveForm(to: secondURL)
            let second = try #require(PDFDocument(url: secondURL))
            #expect(try radios(in: second).map(\.buttonWidgetState) == [.onState, .offState])
            let secondPage = try #require(second.page(at: 0))
            #expect(try ink(secondPage, in: pair[1]) < 100, "no mark is left behind")
            try again.open(secondURL)
            #expect(try radios(in: again.view.document).map(\.buttonWidgetState) == [.onState, .offState])

            // Changing it again and saving again updates the same copy.
            try field("kana", in: document).widgetStringValue = "タナカ"
            #expect(reader.hasUnsavedForm())
            try reader.saveForm(to: copyURL)
            #expect(FormFilling.text(of: try field("kana", in: PDFDocument(url: copyURL))) == "タナカ")
        }
    }

    /// A button PDFKit switched gets both its pictures and its state back, and nothing else changes.
    @Test func switchedButtonsGetTheirNamedState() throws {
        let written = SampleForm.data(SampleForm.objects.map {
            $0.replacingOccurrences(of: "/N << /On 14 0 R /Off 15 0 R >>", with: "/N 14 0 R /D << /Off 15 0 R /O#6e 14 0 R >>")
                .replacingOccurrences(of: "/N << /B 14 0 R /Off 15 0 R >>", with: "/N 14 0 R")
                .replacingOccurrences(of: "/T (kind) /V /Off", with: "/T (kind) /V (B)")
        })
        var buttons = [FormButtonRepair.Button?](repeating: nil, count: 8)
        buttons[4] = FormButtonRepair.Button(isOn: true, name: "Yes")
        buttons[5] = FormButtonRepair.Button(isOn: false, name: "A")
        buttons[6] = FormButtonRepair.Button(isOn: true, name: "B")
        let update = try #require(FormButtonRepair.addition(to: written, buttons: [buttons]))
        let text = String(decoding: update, as: UTF8.self)
        #expect(text.contains("/N << /O#6e 14 0 R /Off 15 0 R >>") && text.contains("/AS /O#6e"), "the form's own spelling")
        #expect(text.contains("/N << /B 14 0 R /Off 15 0 R >>") && text.contains("/AS /B"))
        #expect(!text.contains("11 0 obj"), "a button PDFKit left alone stays as it is")
        #expect(FormButtonRepair.addition(to: written, buttons: [[buttons[4]]]) == nil, "fields that don't line up are not touched")
        #expect(FormButtonRepair.addition(to: written + update, buttons: [buttons]) == nil)

        let copy = try #require(PDFDocument(data: written + update))
        #expect(try radios(in: copy).map(\.buttonWidgetState) == [.offState, .onState])

        // Switched off: "on" comes from the pressed look, from the rest of the group, or is drawn anew.
        buttons[4] = FormButtonRepair.Button(isOn: false, name: "Yes")
        buttons[6] = FormButtonRepair.Button(isOn: false, name: "B")
        let off = String(decoding: try #require(FormButtonRepair.addition(to: written, buttons: [buttons])), as: UTF8.self)
        #expect(off.contains("/N << /O#6e 14 0 R /Off 14 0 R >>") && off.contains("/N << /B 14 0 R /Off 14 0 R >>"))
        #expect(!off.contains("18 0 obj"))

        let lone = SampleForm.data(SampleForm.objects.map {
            $0.replacingOccurrences(of: "/N << /On 14 0 R /Off 15 0 R >>", with: "/N 15 0 R")
        })
        buttons[4] = FormButtonRepair.Button(isOn: false, name: "On")
        let drawn = try #require(FormButtonRepair.addition(to: lone, buttons: [buttons]))
        let drawnText = String(decoding: drawn, as: UTF8.self)
        #expect(drawnText.contains("/N << /On 18 0 R /Off 15 0 R >>") && drawnText.contains("18 0 obj") && drawnText.contains("/Size 19"))
        let blank = try #require(PDFDocument(data: lone + drawn)), page = try #require(blank.page(at: 0))
        let agree = try field("agree", in: blank)
        #expect(agree.buttonWidgetState == .offState)
        #expect(try ink(page, in: agree.bounds) < 100)
        // As if another program had switched it on: same length, so the file stays valid.
        let switched = drawnText.replacingOccurrences(of: "/V /Off /AS /Off", with: "/V /On  /AS /On ")
        #expect(switched != drawnText)
        let marked = try #require(PDFDocument(data: lone + Data(switched.utf8))?.page(at: 0))
        #expect(try ink(marked, in: agree.bounds) > 100)
    }

    @Test func theSavedCopyShowsTheKatakanaInOtherReadersToo() throws {
        try inTempDir { dir in
            let url = try form(in: dir, overlapping: false)
            let reader = Reader()
            try reader.open(url)
            let kana = try #require(field("kana", in: reader.view.document) as? FormFieldAnnotation)
            kana.widgetStringValue = Self.kana
            let whole = try wholeInk(Self.kana, style: kana.textStyle, box: kana.bounds)
            let copyURL = dir.appendingPathComponent("copy.pdf")
            try reader.saveForm(to: copyURL)
            let page = try #require(PDFDocument(url: copyURL)?.page(at: 0))
            let shown = try ink(page, in: kana.bounds)
            #expect(Double(shown) > Double(whole) * 0.9, "only \(shown) of \(whole) ink pixels show")
            #expect(Double(shown) < Double(whole) * 1.08, "\(shown) ink pixels for \(whole): the text is drawn twice")

            // Opened here again it looks and edits as before, and a second save is as clean.
            let again = Reader()
            try again.open(copyURL)
            let reopened = try #require(field("kana", in: again.view.document) as? FormFieldAnnotation)
            #expect(reopened.widgetStringValue == Self.kana, "an ordinary value again")
            #expect(reopened.contents?.isEmpty != false)
            #expect(!again.hasUnsavedForm())
            try field("name", in: again.view.document).widgetStringValue = "斎藤 博"
            let secondURL = dir.appendingPathComponent("second.pdf")
            try again.saveForm(to: secondURL)
            let second = try #require(PDFDocument(url: secondURL)?.page(at: 0))
            let shownAgain = try ink(second, in: kana.bounds)
            #expect(Double(shownAgain) > Double(whole) * 0.9 && Double(shownAgain) < Double(whole) * 1.08,
                    "\(shownAgain) ink pixels for \(whole)")
        }
    }

    @Test func anAnnotatedCopyKeepsWhatWasTyped() throws {
        try inTempDir { dir in
            let url = try form(in: dir)
            let reader = Reader(notes: NoteStore(storageURL: dir.appendingPathComponent("notes.json")))
            try reader.open(url)
            try field("kana", in: reader.view.document).widgetStringValue = Self.kana
            reader.beginNewPageItem(.sticky, pageIndex: 0, at: CGPoint(x: 330, y: 60))
            reader.pageItemEditor?.textView.string = "记得盖章"
            let copyURL = dir.appendingPathComponent("annotated.pdf")
            try reader.exportAnnotatedCopy(to: copyURL)
            #expect(FormFilling.text(of: try field("kana", in: PDFDocument(url: copyURL))) == Self.kana)
        }
    }

    @Test func aBookWithoutAFormIsLeftToPDFKitAndCopyNamesCountUp() throws {
        try inTempDir { dir in
            let page = PDFPage(image: NSImage(size: NSSize(width: 100, height: 100), flipped: false) { _ in true })
            let document = PDFDocument()
            document.insert(try #require(page), at: 0)
            let url = dir.appendingPathComponent("book.pdf")
            try #require(document.write(to: url))
            let reader = Reader()
            try reader.open(url)
            #expect(reader.formSession == nil)
            #expect(!reader.hasUnsavedForm())
            #expect(throws: FormSaveError.nothingToSave) {
                try reader.saveForm(to: dir.appendingPathComponent("x.pdf"))
            }
        }
        func name(_ file: String) -> String { FormFilling.suggestedFileName(for: URL(fileURLWithPath: "/tmp/\(file)")) }
        #expect(name("a.pdf") == "a（已填写）.pdf")
        #expect(name("a（已填写）.pdf") == "a（已填写 2）.pdf")
        #expect(name("a（已填写 2）.pdf") == "a（已填写 3）.pdf")
    }
}

/// Not a check but a measurement on a real form, for finding out why something typed is hidden.
/// Runs only when `DDREADER_FORM_SAMPLE` names a blank PDF form; writes a report and pictures of
/// the shortest fields to `DDREADER_FORM_OUT`, drawn by PDFKit alone and by this app.
///
///     DDREADER_FORM_SAMPLE=~/form.pdf DDREADER_FORM_OUT=/tmp/form swift test --filter FormReportTests
@MainActor
@Suite(.exclusive)
struct FormReportTests {
    nonisolated static let sample = ProcessInfo.processInfo.environment["DDREADER_FORM_SAMPLE"]
    nonisolated static let output = ProcessInfo.processInfo.environment["DDREADER_FORM_OUT"]

    @Test(.enabled(if: FormReportTests.sample != nil && FormReportTests.output != nil)) func report() throws {
        let source = URL(fileURLWithPath: (try #require(Self.sample) as NSString).expandingTildeInPath)
        let folder = URL(fileURLWithPath: (try #require(Self.output) as NSString).expandingTildeInPath, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let stock = try #require(PDFDocument(url: source)), ours = try #require(PDFDocument(url: source))
        let delegate = FormDocumentDelegate.attach(to: ours)
        defer { withExtendedLifetime(delegate) {} }
        var lines = [
            "file \(source.lastPathComponent), pages \(stock.pageCount)",
            "encrypted \(stock.isEncrypted), filling allowed \(stock.allowsFormFieldEntry)",
            "has fields \(FormFilling.hasFields(stock)), XFA \(Self.hasXFA(stock))",
            "japanese \(delegate?.isJapanese ?? false)"
        ]

        let fields = FormFilling.fields(of: stock)
        for (key, field) in fields {
            let look = field.value(forAnnotationKey: .widgetAppearanceDictionary) as? PDFAppearanceCharacteristics
            let place = field.bounds.insetBy(dx: 0.2, dy: 0.2)
            // Drawn after this one and over part of it.
            var covering: [Int] = []
            for (otherKey, other) in fields where otherKey.page == key.page && otherKey.index > key.index {
                if other.bounds.insetBy(dx: 0.2, dy: 0.2).intersects(place) { covering.append(otherKey.index) }
            }
            var parts: [String] = ["p\(key.page + 1)#\(key.index)", field.fieldName ?? "-"]
            parts.append("type=\(field.widgetFieldType.rawValue) rect=\(field.bounds)")
            parts.append("font=\(field.font?.fontName ?? "nil") size=\(field.font?.pointSize ?? -1)")
            parts.append("align=\(field.alignment.rawValue) multiline=\(field.isMultiline)")
            parts.append("comb=\(field.hasComb) max=\(field.maximumLength) readonly=\(field.isReadOnly)")
            parts.append("bg=\(look?.backgroundColor?.description ?? "none") border=\(look?.borderColor?.description ?? "none")")
            parts.append("pdfkitBG=\(field.backgroundColor?.description ?? "none") rotation=\(look?.rotation ?? 0)")
            if field.widgetFieldType == .button {
                parts.append("control=\(field.widgetControlType.rawValue) on=\(field.buttonWidgetStateString) state=\(field.buttonWidgetState.rawValue)")
            }
            if let choices = field.choices { parts.append("choices=\(choices)") }
            parts.append("value=[\(field.widgetStringValue ?? "")] coveredBy=\(covering)")
            lines.append(parts.joined(separator: " "))
        }

        let texts = fields.filter { $0.field.widgetFieldType == .text && !$0.field.isReadOnly }
        for document in [stock, ours] {
            for (_, field) in FormFilling.fields(of: document) where field.widgetFieldType == .text && !field.isReadOnly {
                if field.isMultiline && field.bounds.height < 12 {
                    field.widgetStringValue = "サイトウ ヒロシ"
                } else if field.isMultiline {
                    field.widgetStringValue = "埼玉県川口市どこか一丁目二番三号"
                } else if field.maximumLength > 0 {
                    field.widgetStringValue = String("1234567890123456".prefix(field.maximumLength))
                } else {
                    field.widgetStringValue = "サイトウ ヒロシ"
                }
            }
        }
        // One button of every group, and the second entry of every menu.
        for document in [stock, ours] {
            var groups: Set<String> = []
            for (_, field) in FormFilling.fields(of: document) where !field.isReadOnly {
                if field.widgetFieldType == .button, field.widgetControlType != .pushButtonControl,
                   groups.insert(field.fieldName ?? "").inserted {
                    field.buttonWidgetState = .onState
                } else if field.widgetFieldType == .choice, let choices = field.choices, choices.count > 1 {
                    field.widgetStringValue = choices[1]
                }
            }
        }
        let short = texts.filter { $0.field.bounds.width > 40 }
            .sorted { $0.field.bounds.height < $1.field.bounds.height }.prefix(8)
        for (name, document) in [("pdfkit", stock), ("app", ours)] {
            for index in 0..<document.pageCount {
                guard let page = document.page(at: index) else { continue }
                try Self.picture(page, area: page.bounds(for: .mediaBox), scale: 3,
                                 to: folder.appendingPathComponent("\(name)-page\(index + 1).png"))
            }
            for (key, field) in short {
                guard let page = document.page(at: key.page) else { continue }
                let area = field.bounds.insetBy(dx: -12, dy: -12)
                try Self.picture(page, area: area, scale: 8,
                                 to: folder.appendingPathComponent("\(name)-p\(key.page + 1)-field\(key.index).png"))
                // The field by itself: if it is whole here but not on the page, something is drawn over it.
                let own = page.annotations.filter(FormFilling.isField)[key.index]
                let alone = try #require(FormFillingTests.bitmap(area.size, scale: 8))
                alone.translateBy(x: -area.minX, y: -area.minY)
                own.draw(with: .mediaBox, in: alone)
                try Self.save(alone, to: folder.appendingPathComponent("\(name)-p\(key.page + 1)-field\(key.index)-alone.png"))
                lines.append("\(name) field p\(key.page + 1)#\(key.index): dark pixels alone \(FormFillingTests.darkPixels(alone))")
            }
        }
        try lines.joined(separator: "\n").write(to: folder.appendingPathComponent("report.txt"), atomically: true, encoding: .utf8)

        // Written without the check that would throw the file away, so a loss can be looked at.
        let saved = folder.appendingPathComponent("saved.pdf")
        let wanted = FormFilling.values(of: ours)
        FormFilling.keepValues(in: ours)
        let pageButtons = FormFilling.buttons(of: ours)
        try PDFFileWriter.write(ours, to: saved, finish: { try FormButtonRepair.repair($0, buttons: pageButtons) })
        let reread = try #require(PDFDocument(url: saved))
        let reopened = try #require(PDFDocument(url: saved))
        FormFilling.restoreValues(in: reopened)
        let kept = FormFilling.values(of: reopened)
        let lost = wanted.filter { !FormFilling.same(kept[$0.key], $0.value) }
        let losses = lost.map { "\($0.key.page + 1)#\($0.key.index) wanted \($0.value) kept \(String(describing: kept[$0.key]))" }
        try (["lost \(lost.count)"] + losses.sorted()).joined(separator: "\n")
            .write(to: folder.appendingPathComponent("lost.txt"), atomically: true, encoding: .utf8)
        for (key, field) in short {
            guard let page = reread.page(at: key.page) else { continue }
            try Self.picture(page, area: field.bounds.insetBy(dx: -12, dy: -12), scale: 8,
                             to: folder.appendingPathComponent("saved-p\(key.page + 1)-field\(key.index).png"))
        }
        for index in 0..<reread.pageCount {
            guard let page = reread.page(at: index) else { continue }
            try Self.picture(page, area: page.bounds(for: .mediaBox), scale: 3,
                             to: folder.appendingPathComponent("saved-page\(index + 1).png"))
        }
    }

    /// Which way of setting a radio button survives being written, and which ways of keeping PDFKit
    /// from drawing a value a second time work. Prints one line for each.
    @Test(.enabled(if: FormReportTests.output != nil)) func waysOfWriting() throws {
        let folder = URL(fileURLWithPath: (try #require(Self.output) as NSString).expandingTildeInPath, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let blank = folder.appendingPathComponent("made-up-form.pdf")
        try SampleForm.data(overlapping: false).write(to: blank)
        var lines: [String] = []

        @MainActor func buttons(_ document: PDFDocument) -> [PDFAnnotation] {
            (document.page(at: 0)?.annotations ?? []).filter { $0.bounds.minY == 70 }.sorted { $0.bounds.minX < $1.bounds.minX }
        }
        let radioWays: [(String, ([PDFAnnotation]) -> Void)] = [
            ("state", { $0[1].buttonWidgetState = .onState }),
            ("state, others off", { $0[1].buttonWidgetState = .onState; $0[0].buttonWidgetState = .offState }),
            ("string", { $0[1].widgetStringValue = $0[1].buttonWidgetStateString }),
            ("string on all", { all in all.forEach { $0.widgetStringValue = all[1].buttonWidgetStateString } }),
            ("state and string", { $0[1].buttonWidgetState = .onState; $0[1].widgetStringValue = $0[1].buttonWidgetStateString }),
            ("state and string on all", { all in
                all[1].buttonWidgetState = .onState
                all.forEach { $0.widgetStringValue = all[1].buttonWidgetStateString }
            }),
            ("state, then its name again", { all in
                let name = all[1].buttonWidgetStateString
                all[1].buttonWidgetState = .onState
                all[1].buttonWidgetStateString = name
            }),
            ("state, name and string", { all in
                let name = all[1].buttonWidgetStateString
                all[1].buttonWidgetState = .onState
                all[1].buttonWidgetStateString = name
                all[1].widgetStringValue = name
            })
        ]
        for (index, way) in radioWays.enumerated() {
            let document = try #require(PDFDocument(url: blank))
            way.1(buttons(document))
            let before = buttons(document).map(\.buttonWidgetState.rawValue)
            let url = folder.appendingPathComponent("radio-\(index).pdf")
            try #require(document.write(to: url))
            let copy = try #require(PDFDocument(url: url))
            let after = buttons(copy).map { "\($0.buttonWidgetState.rawValue) \($0.buttonWidgetStateString) [\($0.widgetStringValue ?? "nil")]" }
            lines.append("radio \(way.0): before \(before) after \(after)")
        }

        for keeping in [false, true] {
            let document = try #require(PDFDocument(url: blank))
            let delegate = FormDocumentDelegate.attach(to: document)
            defer { withExtendedLifetime(delegate) {} }
            @MainActor func both(_ document: PDFDocument) -> [PDFAnnotation] {
                [buttons(document)[1]] + (document.page(at: 0)?.annotations ?? []).filter { $0.fieldName == "agree" }
            }
            both(document).forEach { $0.buttonWidgetState = .onState }
            if keeping { FormFilling.keepValues(in: document) }
            let pageButtons = FormFilling.buttons(of: document)
            let url = folder.appendingPathComponent("buttons-\(keeping ? "repaired" : "plain").pdf")
            try #require(document.write(to: url))
            if keeping { try FormButtonRepair.repair(url, buttons: pageButtons) }
            let copy = try #require(PDFDocument(url: url))
            for step in ["read", "restored"] {
                if step == "restored" { FormFilling.restoreValues(in: copy) }
                let states = both(copy).map { "\($0.buttonWidgetState.rawValue) \($0.buttonWidgetStateString) [\($0.widgetStringValue ?? "nil")]" }
                lines.append("buttons, repaired \(keeping), \(step): radio and check box \(states)")
            }
        }

        let textWays: [(String, (PDFDocument, PDFAnnotation) -> Void)] = [
            ("value left as it is", { _, _ in }),
            ("text kept in the description", { document, _ in FormFilling.keepValues(in: document) }),
            ("font 1 pt", { _, field in field.font = field.font.flatMap { NSFont(name: $0.fontName, size: 1) } }),
            ("font 0.5 pt", { _, field in field.font = field.font.flatMap { NSFont(name: $0.fontName, size: 0.5) } })
        ]
        @MainActor func note(_ label: String, _ url: URL, area: CGRect) throws {
            let page = try #require(PDFDocument(url: url)?.page(at: 0))
            try Self.picture(page, area: area.insetBy(dx: -12, dy: -12), scale: 8,
                             to: url.deletingPathExtension().appendingPathExtension("png"))
            let context = try #require(FormFillingTests.bitmap(area.size, scale: 8))
            context.translateBy(x: -area.minX, y: -area.minY)
            page.draw(with: .mediaBox, to: context)
            let field = page.annotations.first { $0.fieldName == "kana" }
            lines.append("\(url.lastPathComponent) \(label): ink \(FormFillingTests.darkPixels(context)) value [\(field?.widgetStringValue ?? "nil")] "
                + "description [\(field?.contents ?? "nil")] font \(field?.font?.pointSize ?? -1)")
        }
        for (index, way) in textWays.enumerated() {
            let document = try #require(PDFDocument(url: blank))
            let delegate = FormDocumentDelegate.attach(to: document)
            defer { withExtendedLifetime(delegate) {} }
            let page = try #require(document.page(at: 0))
            let kana = try #require(page.annotations.first { $0.fieldName == "kana" } as? FormFieldAnnotation)
            kana.widgetStringValue = "サイトウ ヒロシ"
            if index == 0 {
                let whole = try #require(FormFillingTests.bitmap(kana.bounds.size, scale: 8))
                whole.translateBy(x: -kana.bounds.minX, y: -kana.bounds.minY)
                kana.draw(with: .mediaBox, in: whole)
                lines.append("one layer of text: ink \(FormFillingTests.darkPixels(whole))")

                // Nothing left to fill in: every page drawn into a new file.
                let flat = folder.appendingPathComponent("text-flat.pdf")
                var box = page.bounds(for: .mediaBox)
                let context = try #require(CGContext(flat as CFURL, mediaBox: &box, nil))
                context.beginPDFPage(nil)
                page.draw(with: .mediaBox, to: context)
                context.endPDFPage()
                context.closePDF()
                try note("flattened", flat, area: kana.bounds)
            }
            way.1(document, kana)
            let url = folder.appendingPathComponent("text-\(index).pdf")
            try #require(document.write(to: url))
            try note(way.0, url, area: kana.bounds)
        }
        try lines.joined(separator: "\n").write(to: folder.appendingPathComponent("ways.txt"), atomically: true, encoding: .utf8)
    }

    private static func hasXFA(_ document: PDFDocument) -> Bool {
        var form: CGPDFDictionaryRef?
        var xfa: CGPDFObjectRef?
        guard let catalog = document.documentRef?.catalog,
              CGPDFDictionaryGetDictionary(catalog, "AcroForm", &form), let form else { return false }
        return CGPDFDictionaryGetObject(form, "XFA", &xfa)
    }

    private static func picture(_ page: PDFPage, area: CGRect, scale: CGFloat, to url: URL) throws {
        let context = try #require(FormFillingTests.bitmap(area.size, scale: scale))
        context.translateBy(x: -area.minX, y: -area.minY)
        page.draw(with: .mediaBox, to: context)
        try save(context, to: url)
    }

    private static func save(_ context: CGContext, to url: URL) throws {
        let image = try #require(context.makeImage())
        try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])).write(to: url)
    }
}
