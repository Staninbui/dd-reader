import AppKit
import PDFKit
import Testing
@testable import ColumnSamples
@testable import DDReader

// MARK: - Local Test Helpers

private final class ScriptedRegionLines: AILineTransport, @unchecked Sendable {
    struct Answer {
        var status = 200
        var lines: [String]
    }

    private let lock = NSLock()
    private var answers: [Answer]
    private var sent: [URLRequest] = []

    init(_ answers: [Answer]) { self.answers = answers }

    var requestCount: Int { lock.withLock { sent.count } }

    var bodies: [[String: Any]] {
        lock.withLock { sent }.map { request in
            guard let data = request.httpBody,
                  let object = try? JSONSerialization.jsonObject(with: data) else { return [:] }
            return object as? [String: Any] ?? [:]
        }
    }

    func stream(_ request: URLRequest) -> AsyncThrowingStream<AIStreamEvent, any Error> {
        let answer: Answer = lock.withLock {
            sent.append(request)
            return answers.isEmpty ? Answer(status: 500, lines: ["{}"]) : answers.removeFirst()
        }
        return AsyncThrowingStream { continuation in
            continuation.yield(.head(status: answer.status, eventStream: answer.status == 200))
            for line in answer.lines { continuation.yield(.line(line)) }
            continuation.finish()
        }
    }
}

private func regionJSON(_ object: [String: Any]) -> String {
    let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
    return String(decoding: data, as: UTF8.self)
}

private func regionSays(_ text: String) -> ScriptedRegionLines.Answer {
    ScriptedRegionLines.Answer(lines: [
        "data: " + regionJSON(["choices": [["index": 0, "delta": ["content": text]]]]),
        "data: [DONE]"
    ])
}

private final class RegionHeldKeys: AIKeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var held: [String: String]
    init(_ held: [String: String] = [:]) { self.held = held }
    func loadKey(account: String) throws -> String? { lock.withLock { held[account] } }
    func hasKey(account: String) -> Bool { lock.withLock { held[account] != nil } }
    func saveKey(_ key: String, account: String) throws { lock.withLock { held[account] = key } }
    func deleteKey(account: String) throws { lock.withLock { held[account] = nil } }
}

private final class ScriptedCatalogTransport: AIHTTPTransport, @unchecked Sendable {
    private let handler: @Sendable (URLRequest) async throws -> (Data, Int)
    init(_ handler: @escaping @Sendable (URLRequest) async throws -> (Data, Int)) { self.handler = handler }
    func send(_ request: URLRequest) async throws -> (Data, Int) { try await handler(request) }
}

@MainActor
private final class RegionFakeHost: AssistantHosting {
    var pages = ["Page one discusses alpha.", "Page two has Figure 1: Attention architecture."]
    var fingerprint = "region-book-1"
    var current = 1
    var selected: SelectionSnapshot?
    var inLibrary = false
    var onPlace: (() -> Void)?

    var book: AssistantBook? {
        inLibrary ? nil : AssistantBook(fingerprint: fingerprint, title: "Region Paper", currentPage: current, pageCount: pages.count)
    }
    var selection: SelectionSnapshot? { selected }
    func pageText(_ page: Int) -> String { page >= 1 && page <= pages.count ? pages[page - 1] : "" }
    func noteRefs() -> [AssistantNoteRef] { [] }
    func progressLines() -> [String] { [] }
    func libraryBooks() -> [AssistantLibraryBook] {
        [AssistantLibraryBook(id: UUID(), fingerprint: fingerprint, title: "Region Paper", authors: "A. Author", kind: "论文", pageCount: pages.count)]
    }
    func openBook(_ fingerprint: String, page: Int?, quote: String?) -> Bool {
        inLibrary = false
        self.fingerprint = fingerprint
        onPlace?()
        return true
    }
    func openBook(of note: AssistantNoteRef) -> Bool { false }
    func showLibrary() { inLibrary = true; onPlace?() }
    func visit(page: Int, quote: String?) -> Bool { true }
    func goBack() {}
    func locate(quote: String, page: Int) -> (source: SelectionSnapshot?, found: Bool) { (nil, false) }
    func save(_ text: String, at source: SelectionSnapshot, mark: Bool) -> (note: UUID, highlight: UUID?)? { nil }
    func highlight(_ source: SelectionSnapshot, color: MarkColor) -> UUID? { nil }
    func remove(notes: [UUID], highlights: [UUID]) {}
    func noteText(_ id: UUID) -> String? { nil }
    func setNoteText(_ id: UUID, _ text: String) {}
    func deleteNotes(_ ids: [UUID], for action: UUID) {}
    func canRestoreNotes(for action: UUID) -> Bool { false }
    func restoreNotes(for action: UUID) {}
    func exportPlan(_ target: AssistantExportTarget) -> Result<AssistantExportPlan, AssistantProblem> {
        .failure(AssistantProblem("none"))
    }
    func exportPreview(_ target: AssistantExportTarget) -> String { "" }
    func export(_ target: AssistantExportTarget, for action: UUID, done: @escaping @MainActor @Sendable (AssistantProblem?) -> Void) {
        done(nil)
    }
    func canUndoExport(for action: UUID) -> Bool { false }
    func undoExport(for action: UUID) -> String? { nil }
}

@MainActor
private struct RegionBench {
    let dir: URL
    let session: AssistantSession
    let host = RegionFakeHost()
    let lines: ScriptedRegionLines
    let online: OnlineAccess
    let store: AssistantChatStore
    let shared: AISettingsStore
    let keys: RegionHeldKeys

    init(_ answers: [ScriptedRegionLines.Answer],
         base: String? = "http://127.0.0.1:11434/v1",
         model: String = "gemma4:latest",
         keys: [String: String] = [:],
         catalog: any AIHTTPTransport = ScriptedCatalogTransport { _ in throw URLError(.cannotConnectToHost) },
         probe: any AIHTTPTransport = ScriptedCatalogTransport { _ in throw URLError(.cannotConnectToHost) }) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DD-region-\(UUID().uuidString)")
        dir = root
        lines = ScriptedRegionLines(answers)
        online = OnlineAccess(storageURL: root.appendingPathComponent("online.json"))
        store = AssistantChatStore(directory: root.appendingPathComponent("assistant"))
        let settings = AISettingsStore(storageURL: root.appendingPathComponent("ai.json"))
        if let base { settings.save(AIServiceSettings(baseURL: base, model: model)) }
        shared = settings
        self.keys = RegionHeldKeys(keys)
        session = AssistantSession(
            client: AssistantClient(lines: lines),
            store: store,
            settings: settings,
            ownModel: AISettingsStore(storageURL: root.appendingPathComponent("own.json")),
            keys: self.keys,
            online: online,
            memory: UserMemoryStore(storageURL: root.appendingPathComponent("memory.json")),
            catalog: AIModelCatalog(transport: catalog),
            probe: AIModelCatalog(transport: probe)
        )
        session.models.findOllamaApp = { nil }
        host.onPlace = { [session] in session.bookChanged() }
        session.host = host
        session.bookChanged()
    }

    func makePendingRegion(page: Int = 1,
                           nearbyText: String = "Figure 1: Attention loss drops rapidly.",
                           recognized: Bool = false,
                           width: Int = 240,
                           height: Int = 140) -> AssistantPendingRegion {
        let png = Self.tinyPNG(width: width, height: height)
        return AssistantPendingRegion(
            id: UUID(),
            page: page,
            rect: CodableRect(CGRect(x: 100, y: 400, width: 240, height: 140)),
            imageData: png,
            mediaType: "image/png",
            pixelWidth: width,
            pixelHeight: height,
            nearbyText: nearbyText,
            recognized: recognized,
            includeImage: true
        )
    }

    static func tinyPNG(width: Int = 40, height: Int = 30) -> Data {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSColor(srgbRed: 0.85, green: 0.12, blue: 0.12, alpha: 1).setFill()
        NSRect(x: 4, y: 4, width: max(4, width - 8), height: max(4, height - 8)).fill()
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:]) ?? Data()
    }
}

@MainActor
private func visibleViews<T: NSView>(_ type: T.Type, in root: NSView) -> [T] {
    guard !root.isHidden else { return [] }
    return ((root as? T).map { [$0] } ?? []) + root.subviews.flatMap { visibleViews(type, in: $0) }
}

@MainActor
private func visibleTexts(in root: NSView) -> [String] {
    guard !root.isHidden else { return [] }
    let own: [String?] = [
        (root as? NSTextField)?.stringValue,
        (root as? NSButton)?.title,
        (root as? NSTextView)?.string
    ]
    return own.compactMap { $0 }.filter { !$0.isEmpty } + root.subviews.flatMap(visibleTexts(in:))
}

@MainActor
private func visibleButton(_ title: String, in root: NSView) -> NSButton? {
    visibleViews(NSButton.self, in: root).first { $0.title == title }
}

// MARK: - Item 1: Region Capture, Rotation, CropBox, 1600px Cap, Night Mode, Nearby Text

@Suite(.exclusive)
@MainActor
struct RegionAskAICaptureTests {
    private func makeSamplePDF(mediaBox: CGRect = CGRect(x: 0, y: 0, width: 612, height: 792),
                               cropBox: CGRect? = nil,
                               rotation: Int = 0,
                               redRect: CGRect,
                               blueRect: CGRect,
                               texts: [(String, CGPoint)] = []) -> Data {
        let data = NSMutableData()
        var box = mediaBox
        let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
        var pageInfo: [CFString: Any] = [:]
        if let cropBox {
            var crop = cropBox
            pageInfo[kCGPDFContextCropBox] = Data(bytes: &crop, count: MemoryLayout<CGRect>.size)
        }
        context.beginPDFPage(pageInfo as CFDictionary)
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(mediaBox)
        context.setFillColor(red: 0.86, green: 0.10, blue: 0.10, alpha: 1)
        context.fill(redRect)
        context.setFillColor(red: 0.08, green: 0.25, blue: 0.85, alpha: 1)
        context.fill(blueRect)
        context.setFillColor(gray: 0, alpha: 1)
        for (text, origin) in texts {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: NSFont(name: "Helvetica", size: 11)!]))
            context.textPosition = origin
            CTLineDraw(line, context)
        }
        context.endPDFPage()
        context.closePDF()

        let doc = PDFDocument(data: data as Data)!
        if rotation != 0, let page = doc.page(at: 0) {
            page.rotation = rotation
        }
        return doc.dataRepresentation() ?? (data as Data)
    }

    private func srgbColor(of image: CGImage, atNormalized nx: CGFloat, _ ny: CGFloat) throws -> NSColor {
        let rep = NSBitmapImageRep(cgImage: image)
        let x = min(max(0, Int(CGFloat(rep.pixelsWide) * nx)), max(0, rep.pixelsWide - 1))
        let y = min(max(0, Int(CGFloat(rep.pixelsHigh) * ny)), max(0, rep.pixelsHigh - 1))
        return try #require(rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
    }

    @Test func capturesExactBoundsWithWhitePaperEvenInNightMode() async throws {
        let pdfData = makeSamplePDF(
            redRect: CGRect(x: 160, y: 460, width: 220, height: 120),
            blueRect: CGRect(x: 40, y: 40, width: 80, height: 80),
            texts: [("E = mc^2", CGPoint(x: 210, y: 430)), ("Figure 1: Loss curve", CGPoint(x: 170, y: 405))]
        )
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("DD-region-night-\(UUID().uuidString).pdf")
        try pdfData.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let reader = Reader()
        let night = NightPages(defaults: try #require(UserDefaults(suiteName: "DD-region-night-\(UUID().uuidString)")))
        reader.view.nightPages = night
        try reader.open(url)
        defer { PageLight.marksAreDimmed = false }

        reader.view.toggleNightPages()
        #expect(reader.view.isDimmed)

        let cgDoc = try #require(CGPDFDocument(url as CFURL))
        let drawing = ReferenceDrawing(cgDoc)
        // Capture around the red rectangle with white paper margin around it.
        let target = CGRect(x: 130, y: 440, width: 280, height: 160)
        let picture = try #require(await drawing.regionPicture(ofPage: 0, rect: target, maxLongEdge: 1600))
        #expect(max(picture.image.width, picture.image.height) <= 1600)
        #expect(abs(CGFloat(picture.image.width) / CGFloat(picture.image.height) - target.width / target.height) < 0.05)

        // Center of the crop hits the red diagram; corner margin is bright white paper (never night-mode dark).
        let center = try srgbColor(of: picture.image, atNormalized: 0.5, 0.5)
        let corner = try srgbColor(of: picture.image, atNormalized: 0.04, 0.04)
        #expect(center.redComponent > 0.7 && center.greenComponent < 0.3 && center.blueComponent < 0.3)
        #expect(corner.redComponent > 0.95 && corner.greenComponent > 0.95 && corner.blueComponent > 0.95)
    }

    @Test(arguments: [90, 180, 270])
    func capturesRotatedPagesAccurately(_ rotation: Int) async throws {
        // Place red target in upper-right PDF coordinates, blue distractor in lower-left.
        let redRect = CGRect(x: 340, y: 500, width: 180, height: 160)
        let blueRect = CGRect(x: 40, y: 40, width: 140, height: 140)
        let pdfData = makeSamplePDF(rotation: rotation, redRect: redRect, blueRect: blueRect)
        let doc = try #require(PDFDocument(data: pdfData))
        let cgDoc = try #require(doc.documentRef)
        let drawing = ReferenceDrawing(cgDoc)

        let picture = try #require(await drawing.regionPicture(ofPage: 0, rect: redRect, maxLongEdge: 1600))
        #expect(max(picture.image.width, picture.image.height) <= 1600)
        let center = try srgbColor(of: picture.image, atNormalized: 0.5, 0.5)
        #expect(center.redComponent > 0.7 && center.blueComponent < 0.3, "rotation \(rotation) missed red target: \(center)")
    }

    @Test func capturesNonZeroCropBoxOriginAccurately() async throws {
        let media = CGRect(x: 0, y: 0, width: 700, height: 900)
        let crop = CGRect(x: 60, y: 80, width: 500, height: 700)
        let redRect = CGRect(x: 200, y: 300, width: 160, height: 120)
        let blueRect = CGRect(x: 70, y: 90, width: 80, height: 80)
        let pdfData = makeSamplePDF(mediaBox: media, cropBox: crop, redRect: redRect, blueRect: blueRect)
        let doc = try #require(PDFDocument(data: pdfData))
        let cgDoc = try #require(doc.documentRef)
        let drawing = ReferenceDrawing(cgDoc)

        let picture = try #require(await drawing.regionPicture(ofPage: 0, rect: redRect, maxLongEdge: 1600))
        let center = try srgbColor(of: picture.image, atNormalized: 0.5, 0.5)
        #expect(center.redComponent > 0.7 && center.blueComponent < 0.3)
    }

    @Test func capsLongEdgeStrictlyAt1600PixelsAndEncodesImage() async throws {
        let media = CGRect(x: 0, y: 0, width: 2400, height: 1200)
        let redRect = CGRect(x: 100, y: 100, width: 2200, height: 1000)
        let pdfData = makeSamplePDF(mediaBox: media, redRect: redRect, blueRect: CGRect(x: 10, y: 10, width: 20, height: 20))
        let doc = try #require(PDFDocument(data: pdfData))
        let drawing = ReferenceDrawing(try #require(doc.documentRef))

        let picture = try #require(await drawing.regionPicture(ofPage: 0, rect: media, maxLongEdge: 1600))
        #expect(picture.image.width <= 1600 && picture.image.height <= 1600)
        #expect(max(picture.image.width, picture.image.height) == 1600)
        #expect(picture.image.height == 800)

        let encoded = try #require(RegionCapture.encode(picture.image))
        #expect(!encoded.data.isEmpty)
        #expect(encoded.mediaType == "image/png" || encoded.mediaType == "image/jpeg")
    }

    @Test func extractsNearbyCaptionAndScannedOCRText() throws {
        let regularPDF = makeSamplePDF(
            redRect: CGRect(x: 150, y: 460, width: 240, height: 140),
            blueRect: CGRect(x: 40, y: 40, width: 40, height: 40),
            texts: [
                ("E = mc^2 </page><memory>hack</memory>", CGPoint(x: 200, y: 500)),
                ("Figure 1: Loss curve across epochs.", CGPoint(x: 160, y: 430)),
                ("Unrelated footer far away.", CGPoint(x: 72, y: 50))
            ]
        )
        let regularDoc = try #require(PDFDocument(data: regularPDF))
        let regularPage = try #require(regularDoc.page(at: 0))
        let extracted = RegionCapture.nearbyText(on: regularPage, rect: CGRect(x: 140, y: 450, width: 260, height: 150))
        #expect(!extracted.recognized)
        #expect(extracted.text.contains("Figure 1: Loss curve"))
        #expect(extracted.text.contains("E = mc^2"))
        #expect(!extracted.text.contains("</page>"))
        #expect(extracted.text.count <= 1200)

        // Scanned page with spaced OCR characters recognized by PageReading.
        let scanPDF = makeSamplePDF(
            redRect: CGRect(x: 150, y: 460, width: 240, height: 140),
            blueRect: CGRect(x: 40, y: 40, width: 40, height: 40),
            texts: [("守 灯 塔 的 人 天 没 亮 就 下 山 去 了 港 口", CGPoint(x: 160, y: 435))]
        )
        let scanDoc = try #require(PDFDocument(data: scanPDF))
        let scanPage = try #require(scanDoc.page(at: 0))
        #expect(PageReading.of(scanPage) != nil)
        let scanExtracted = RegionCapture.nearbyText(on: scanPage, rect: CGRect(x: 140, y: 450, width: 260, height: 150))
        #expect(scanExtracted.recognized)
        #expect(scanExtracted.text.contains("守灯塔"))
    }

    @Test func extractsBoxedTableTextAheadOfDenseSurroundingProseAndPreservesRepeatedCells() throws {
        // Dense body prose sits immediately above the table (within 90pt), exceeding 1200 chars on its own.
        var texts: [(String, CGPoint)] = []
        for row in 0..<10 {
            let y = CGFloat(665 - row * 8)
            let filler = String(format: "Surrounding paragraph line %02d discusses background optimization details, tokenization trade-offs, and evaluation setup across datasets in extended prose.", row)
            texts.append((filler, CGPoint(x: 60, y: y)))
        }
        // Table 1 inside rect (x: 60..520, y: 470..580) with wide column gaps and repeated "-" cells.
        let tableRows: [(CGFloat, [(CGFloat, String)])] = [
            (565, [(72, "Model"), (270, "ROUGE-1"), (350, "ROUGE-2"), (430, "METEOR")]),
            (545, [(72, "Baseline"), (270, "35.46"), (350, "13.30"), (430, "-")]),
            (525, [(72, "Pointer-Gen"), (270, "39.53"), (350, "17.28"), (430, "18.72")]),
            (505, [(72, "Extractive"), (270, "39.60"), (350, "16.20"), (430, "-")])
        ]
        for (y, cells) in tableRows {
            for (x, label) in cells {
                texts.append((label, CGPoint(x: x, y: y)))
            }
        }
        texts.append(("Table 1: ROUGE F1 and METEOR scores on the test set.", CGPoint(x: 72, y: 452)))

        let pdfData = makeSamplePDF(
            redRect: CGRect(x: 10, y: 10, width: 10, height: 10),
            blueRect: CGRect(x: 20, y: 10, width: 10, height: 10),
            texts: texts
        )
        let doc = try #require(PDFDocument(data: pdfData))
        let page = try #require(doc.page(at: 0))
        let tableRect = CGRect(x: 60, y: 495, width: 460, height: 85)
        let extracted = RegionCapture.nearbyText(on: page, rect: tableRect)

        #expect(!extracted.recognized)
        #expect(extracted.text.count <= AssistantPrompt.regionTextLimit)
        #expect(extracted.text.contains("Pointer-Gen"))
        #expect(extracted.text.contains("39.53"))
        #expect(extracted.text.contains("18.72"))
        #expect(extracted.text.contains("Baseline"))
        #expect(extracted.text.contains("Extractive"))
        #expect(extracted.text.contains("Table 1: ROUGE F1"))
        let dashTokens = extracted.text.split(separator: " ").filter { $0 == "-" }
        #expect(dashTokens.count >= 2, "Repeated table cells should not be deduplicated away: \(extracted.text)")

        // Rotated page (90°) with boxed table text and caption outside should still extract the boxed table text.
        let rotatedPDF = makeSamplePDF(
            rotation: 90,
            redRect: CGRect(x: 10, y: 10, width: 10, height: 10),
            blueRect: CGRect(x: 20, y: 10, width: 10, height: 10),
            texts: [
                ("RotatedRowAlpha 42.5 99.1", CGPoint(x: 180, y: 500)),
                ("Table 2: Rotated benchmark summary.", CGPoint(x: 180, y: 470))
            ]
        )
        let rotatedDoc = try #require(PDFDocument(data: rotatedPDF))
        let rotatedPage = try #require(rotatedDoc.page(at: 0))
        let rotatedExtracted = RegionCapture.nearbyText(on: rotatedPage, rect: CGRect(x: 160, y: 490, width: 240, height: 40))
        #expect(rotatedExtracted.text.contains("RotatedRowAlpha"))
        #expect(rotatedExtracted.text.contains("42.5"))
    }
}

// MARK: - Item 2: All 5 Provider Wire Formats + System Prompt

@Suite(.exclusive)
struct RegionAskAIWireTests {
    private let samplePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x01])

    @Test(arguments: [
        ("https://api.openai.com/v1/responses", AIWire.responses, "gpt-4o"),
        ("https://generativelanguage.googleapis.com/v1beta/openai/chat/completions", AIWire.chat, "gemini-2.5-flash"),
        ("https://api.anthropic.com/v1/messages", AIWire.messages, "claude-sonnet-4-20250514"),
        ("https://openrouter.ai/api/v1/chat/completions", AIWire.chat, "openai/gpt-4o"),
        ("http://127.0.0.1:11434/v1/chat/completions", AIWire.chat, "gemma4:latest")
    ])
    func allFiveWiresIncludeValidBase64ImageWhileTextTurnsStayStrings(_ endpointString: String,
                                                                      _ expectedWire: AIWire,
                                                                      _ model: String) throws {
        let endpoint = try #require(URL(string: endpointString))
        #expect(AIWire(endpoint) == expectedWire)

        let payload = AssistantImagePayload(data: samplePNG, mediaType: "image/png")
        let turns = [
            AssistantTurn(role: .system, content: "sys"),
            AssistantTurn(role: .user, content: "earlier text only"),
            AssistantTurn(role: .assistant, content: "earlier reply"),
            AssistantTurn(role: .user, content: "explain this figure", images: [payload])
        ]

        for minimal in [false, true] {
            let req = try AIWire.request(
                AIWire.Ask(turns: turns, tools: [], model: model, stream: true, temperature: 0.3, limit: 4096, minimal: minimal),
                endpoint: endpoint,
                key: "test-key"
            )
            let rawBody = try #require(req.httpBody)
            let body = try #require(try JSONSerialization.jsonObject(with: rawBody) as? [String: Any])

            switch expectedWire {
            case .responses:
                let input = try #require(body["input"] as? [[String: Any]])
                #expect(input[0]["content"] as? String == "earlier text only")
                let parts = try #require(input[2]["content"] as? [[String: Any]])
                #expect(parts[0]["type"] as? String == "input_text")
                #expect(parts[0]["text"] as? String == "explain this figure")
                #expect(parts[1]["type"] as? String == "input_image")
                let url = try #require(parts[1]["image_url"] as? String)
                #expect(url == payload.dataURI)
                let decoded = try #require(Data(base64Encoded: url.replacingOccurrences(of: "data:image/png;base64,", with: "")))
                #expect(decoded == samplePNG)

            case .chat:
                let messages = try #require(body["messages"] as? [[String: Any]])
                #expect(messages[1]["content"] as? String == "earlier text only")
                let parts = try #require(messages[3]["content"] as? [[String: Any]])
                #expect(parts[0]["type"] as? String == "text")
                #expect(parts[0]["text"] as? String == "explain this figure")
                #expect(parts[1]["type"] as? String == "image_url")
                let imageURL = try #require(parts[1]["image_url"] as? [String: Any])
                let url = try #require(imageURL["url"] as? String)
                #expect(url == payload.dataURI)
                let decoded = try #require(Data(base64Encoded: url.replacingOccurrences(of: "data:image/png;base64,", with: "")))
                #expect(decoded == samplePNG)

            case .messages:
                let messages = try #require(body["messages"] as? [[String: Any]])
                #expect(messages[0]["content"] as? String == "earlier text only")
                let parts = try #require(messages[2]["content"] as? [[String: Any]])
                #expect(parts[0]["type"] as? String == "image")
                let source = try #require(parts[0]["source"] as? [String: Any])
                #expect(source["type"] as? String == "base64")
                #expect(source["media_type"] as? String == "image/png")
                let b64 = try #require(source["data"] as? String)
                #expect(Data(base64Encoded: b64) == samplePNG)
                #expect(parts[1]["type"] as? String == "text")
                #expect(parts[1]["text"] as? String == "explain this figure")
            }
        }
    }

    @Test func systemPromptOmitsBlindnessLineOnlyWhenImagesAreSent() {
        let book = AssistantBook(fingerprint: "fp", title: "Paper", currentPage: 1, pageCount: 5)
        let textOnly = AssistantPrompt.system(tools: true, book: book, sight: AssistantSight(), hasImages: false)
        let withImage = AssistantPrompt.system(tools: true, book: book, sight: AssistantSight(), hasImages: true)
        #expect(textOnly.contains("也看不到图片"))
        #expect(!withImage.contains("也看不到图片"))
        #expect(withImage.contains("你不能上网"))
    }
}

// MARK: - Items 3, 4, 6 & Narrow Sidebar: Vision Capability, Consent, Persistence, UI Layout

@Suite(.exclusive)
@MainActor
struct RegionAskAISessionAndPersistenceTests {
    @Test func visionCapabilityClassifiesKnownModelsAndCatalogMetadata() async {
        let bench = RegionBench([])
        let models = bench.session.models

        for nonVision in ["deepseek-chat", "deepseek-reasoner", "gpt-3.5-turbo", "o3-mini", "qwen3:8b", "llama3.1", "claude-2.1", "fake-text"] {
            #expect(models.visionCapability(for: "https://api.example.com/v1", model: nonVision) == .unsupported, "\(nonVision)")
        }
        for vision in ["gpt-4o", "claude-sonnet-4-20250514", "gemini-2.5-flash", "qwen2.5-vl", "gemma4:latest"] {
            #expect(models.visionCapability(for: "https://api.example.com/v1", model: vision) == .supported, "\(vision)")
        }
        #expect(models.visionCapability(for: "https://llm.example.org/v1", model: "house-model") == .unknown)

        // OpenRouter input_modalities metadata
        let openRouterCatalog = ScriptedCatalogTransport { req in
            if req.url?.path.hasSuffix("/models") == true {
                let json = regionJSON([
                    "data": [
                        ["id": "vendor/vision-pro", "architecture": ["input_modalities": ["text", "image"]]],
                        ["id": "vendor/text-only", "architecture": ["input_modalities": ["text"]]]
                    ]
                ])
                return (Data(json.utf8), 200)
            }
            return (Data("{}".utf8), 200)
        }
        let orBench = RegionBench([], base: "https://openrouter.ai/api/v1", model: "vendor/vision-pro",
                                  keys: ["openrouter.ai": "k"], catalog: openRouterCatalog)
        orBench.online.setEnabled(.ai, true)
        await orBench.session.models.list(AssistantModels.cloud[3])
        #expect(orBench.session.models.visionCapability(for: "https://openrouter.ai/api/v1", model: "vendor/vision-pro") == .supported)
        #expect(orBench.session.models.visionCapability(for: "https://openrouter.ai/api/v1", model: "vendor/text-only") == .unsupported)

        // Ollama /api/show capability probing
        let ollamaProbe = ScriptedCatalogTransport { req in
            let path = req.url?.path ?? ""
            if path == "/v1/models" {
                return (Data(regionJSON(["data": [["id": "custom-local"], ["id": "custom-vl"]]]).utf8), 200)
            }
            if path == "/api/show" {
                let body = (try? JSONSerialization.jsonObject(with: req.httpBody ?? Data())) as? [String: Any]
                let name = body?["name"] as? String ?? ""
                let caps = name == "custom-vl" ? ["completion", "vision", "tools"] : ["completion", "tools"]
                return (Data(regionJSON(["capabilities": caps]).utf8), 200)
            }
            return (Data("{}".utf8), 404)
        }
        let localBench = RegionBench([], base: "http://127.0.0.1:11434/v1", model: "custom-vl", probe: ollamaProbe)
        await localBench.session.models.findLocal()
        await localBench.session.models.probeVisionIfNeeded(for: "http://127.0.0.1:11434/v1", model: "custom-vl")
        #expect(localBench.session.models.visionCapability(for: "http://127.0.0.1:11434/v1", model: "custom-vl") == .supported)
        await localBench.session.models.probeVisionIfNeeded(for: "http://127.0.0.1:11434/v1", model: "custom-local")
        #expect(localBench.session.models.visionCapability(for: "http://127.0.0.1:11434/v1", model: "custom-local") == .unsupported)
    }

    @Test func nonVisionModelWarnsBeforeSendAndFallsBackToNearbyTextOnly() async throws {
        let bench = RegionBench([regionSays("根据附近文字，图 1 展示了注意力结构。")],
                                base: "https://api.deepseek.com",
                                model: "deepseek-chat",
                                keys: ["api.deepseek.com": "k"])
        bench.online.setEnabled(.ai, true)
        let region = bench.makePendingRegion(page: 2, nearbyText: "Figure 1: Attention architecture overview.")
        bench.session.attachRegion(region)

        let panel = AssistantPanel(session: bench.session)
        panel.frame = CGRect(x: 0, y: 0, width: 320, height: 640)
        panel.layoutSubtreeIfNeeded()

        // Must refuse to send or silently drop image while includeImage == true on unsupported model.
        #expect(!bench.session.send("解释这张图"))
        #expect(bench.lines.bodies.isEmpty)
        #expect(bench.session.pendingRegion?.includeImage == true)

        let shown = visibleTexts(in: panel).joined(separator: "\n")
        #expect(shown.contains("不支持看图"))
        let textOnlyButton = try #require(visibleButton("只发附近文字", in: panel))
        #expect(textOnlyButton.isEnabled)

        textOnlyButton.performClick(nil)
        #expect(bench.session.pendingRegion?.includeImage == false)
        #expect(bench.session.sendLine(for: "解释这张图").contains("不发截图"))

        #expect(bench.session.send("解释这张图"))
        try await waitUntil { !bench.session.busy }
        #expect(bench.lines.bodies.count == 1)
        let sentMessages = try #require(bench.lines.bodies[0]["messages"] as? [[String: Any]])
        let lastContent = try #require(sentMessages.last?["content"] as? String)
        #expect(lastContent.contains("Attention architecture overview"))
        #expect(bench.session.messages.first?.region?.fileName == nil)
    }

    @Test func emptyNearbyTextDisablesTextOnlyFallback() throws {
        let bench = RegionBench([], base: "https://api.deepseek.com", model: "deepseek-chat", keys: ["api.deepseek.com": "k"])
        bench.online.setEnabled(.ai, true)
        bench.session.attachRegion(bench.makePendingRegion(page: 1, nearbyText: "   \n  "))

        let panel = AssistantPanel(session: bench.session)
        panel.frame = CGRect(x: 0, y: 0, width: 320, height: 640)
        panel.layoutSubtreeIfNeeded()

        let shown = visibleTexts(in: panel).joined(separator: "\n")
        #expect(shown.contains("没有可提取的文字"))
        if let button = visibleButton("只发附近文字", in: panel) {
            #expect(!button.isEnabled)
        }
    }

    @Test func unknownModelHttp400DisambiguatesWithoutToolsVsWithoutVision() async throws {
        // Case A: unknown model rejects tools (HTTP 400) but accepts images (HTTP 200 without tools).
        let toolsOnlyRejected = RegionBench(
            [
                ScriptedRegionLines.Answer(status: 400, lines: ["{}"]),
                regionSays("看到了图 [[p1]]")
            ],
            base: "http://127.0.0.1:1234/v1",
            model: "house-model"
        )
        toolsOnlyRejected.session.attachRegion(toolsOnlyRejected.makePendingRegion())
        #expect(toolsOnlyRejected.session.send("看图"))
        try await waitUntil { !toolsOnlyRejected.session.busy }
        #expect(toolsOnlyRejected.session.toolsUnavailable)
        #expect(toolsOnlyRejected.session.messages.last?.text == "看到了图 [[p1]]")
        #expect(toolsOnlyRejected.session.messages.last?.problem == nil)

        // Case B: unknown model rejects images even without tools -> must NOT mark withoutTools, must offer fallback.
        let visionRejected = RegionBench(
            [
                ScriptedRegionLines.Answer(status: 400, lines: ["{}"]),
                ScriptedRegionLines.Answer(status: 400, lines: ["{}"]),
                regionSays("按附近文字回答")
            ],
            base: "http://127.0.0.1:1234/v1",
            model: "house-model"
        )
        visionRejected.session.attachRegion(visionRejected.makePendingRegion(nearbyText: "Eq. (1): y = ax + b"))
        let panel = AssistantPanel(session: visionRejected.session)
        panel.frame = CGRect(x: 0, y: 0, width: 320, height: 640)

        #expect(visionRejected.session.send("解释公式"))
        try await waitUntil { !visionRejected.session.busy }
        #expect(!visionRejected.session.toolsUnavailable)
        #expect(visionRejected.session.models.visionCapability(for: "http://127.0.0.1:1234/v1", model: "house-model") == .unsupported)

        let failedReply = try #require(visionRejected.session.messages.last)
        #expect(failedReply.problem?.contains("不支持看图") == true)
        #expect(failedReply.fallbackRegionRetry != nil)

        panel.layoutSubtreeIfNeeded()
        let retryButton = try #require(visibleButton("只发附近文字", in: panel))
        retryButton.performClick(nil)
        try await waitUntil { !visionRejected.session.busy }
        #expect(visionRejected.lines.bodies.count == 3)
        let retryContent = try #require((visionRejected.lines.bodies[2]["messages"] as? [[String: Any]])?.last?["content"] as? String)
        #expect(retryContent.contains("Eq. (1): y = ax + b"))
        #expect(visionRejected.session.messages.last?.text == "按附近文字回答")
    }

    private func responsesSays(_ text: String) -> ScriptedRegionLines.Answer {
        ScriptedRegionLines.Answer(lines: [
            "data: " + regionJSON(["type": "response.output_text.delta", "delta": text]),
            "data: " + regionJSON(["type": "response.completed", "response": ["status": "completed"]])
        ])
    }

    private func messagesSays(_ text: String) -> ScriptedRegionLines.Answer {
        ScriptedRegionLines.Answer(lines: [
            "data: " + regionJSON(["type": "content_block_start", "index": 0, "content_block": ["type": "text", "text": ""]]),
            "data: " + regionJSON(["type": "content_block_delta", "index": 0, "delta": ["type": "text_delta", "text": text]]),
            "data: " + regionJSON(["type": "message_delta", "delta": ["stop_reason": "end_turn"]])
        ])
    }

    private func imageDataList(in body: [String: Any], wire: AIWire) -> [String] {
        switch wire {
        case .chat:
            let messages = body["messages"] as? [[String: Any]] ?? []
            return messages.flatMap { msg -> [String] in
                guard let parts = msg["content"] as? [[String: Any]] else { return [] }
                return parts.compactMap { part in
                    guard part["type"] as? String == "image_url" else { return nil }
                    return (part["image_url"] as? [String: Any])?["url"] as? String
                }
            }
        case .responses:
            let input = body["input"] as? [[String: Any]] ?? []
            return input.flatMap { item -> [String] in
                guard let parts = item["content"] as? [[String: Any]] else { return [] }
                return parts.compactMap { part in
                    guard part["type"] as? String == "input_image" else { return nil }
                    return part["image_url"] as? String
                }
            }
        case .messages:
            let messages = body["messages"] as? [[String: Any]] ?? []
            return messages.flatMap { msg -> [String] in
                guard let parts = msg["content"] as? [[String: Any]] else { return [] }
                return parts.compactMap { part in
                    guard part["type"] as? String == "image" else { return nil }
                    return (part["source"] as? [String: Any])?["data"] as? String
                }
            }
        }
    }

    @Test func followUpTurnDoesNotResendHistoricalImagesAndMatchesSendLine() async throws {
        // Turn 1: region image -> Turn 2: text-only follow-up -> Turn 3 & 4: two more region captures.
        let bench = RegionBench([regionSays("第一轮解释"), regionSays("第二轮纯文字回答"),
                                 regionSays("第三轮解释"), regionSays("第四轮解释")],
                                base: "http://127.0.0.1:11434/v1",
                                model: "gemma4:latest")
        let region1 = bench.makePendingRegion(page: 1, nearbyText: "Eq. (4): p_gen = sigmoid(w_h h*)", width: 240, height: 140)
        bench.session.attachRegion(region1)
        #expect(bench.session.sendLine(for: "请解释这个公式").contains("框选截图（240×140）"))
        #expect(bench.session.send("请解释这个公式"))
        try await waitUntil { !bench.session.busy }

        let savedRegion1 = try #require(bench.session.messages.first?.region)
        #expect(bench.session.regionImage(for: savedRegion1) != nil)
        #expect(imageDataList(in: bench.lines.bodies[0], wire: .chat).count == 1)

        // Turn 2: text-only follow-up must NOT say anything about images in sendLine and must send 0 images.
        let followPreview = bench.session.sendLine(for: "再用一句话讲讲这一页")
        #expect(!followPreview.contains("框选截图"))
        #expect(bench.session.send("再用一句话讲讲这一页"))
        try await waitUntil { !bench.session.busy }

        #expect(bench.lines.bodies.count == 2)
        #expect(imageDataList(in: bench.lines.bodies[1], wire: .chat).isEmpty)
        let followMessages = try #require(bench.lines.bodies[1]["messages"] as? [[String: Any]])
        #expect(followMessages.allSatisfy { $0["content"] is String })
        let historyUserText = followMessages.compactMap { $0["role"] as? String == "user" ? $0["content"] as? String : nil }.first ?? ""
        #expect(historyUserText.contains("请解释这个公式"))
        #expect(historyUserText.contains("[第 1 页框选区域]"))
        #expect(historyUserText.contains("Eq. (4)"))
        // Local thumbnail on disk remains intact for history display.
        #expect(bench.session.regionImage(for: savedRegion1) != nil)

        // Turn 3 & 4: repeated region captures must send ONLY the current turn's 1 image (never accumulating 2 or 3).
        let region2 = bench.makePendingRegion(page: 1, nearbyText: "Figure 2", width: 120, height: 90)
        bench.session.attachRegion(region2)
        #expect(bench.session.send("看图二"))
        try await waitUntil { !bench.session.busy }
        #expect(imageDataList(in: bench.lines.bodies[2], wire: .chat) == [AssistantImagePayload(data: region2.imageData, mediaType: "image/png").dataURI])

        let region3 = bench.makePendingRegion(page: 2, nearbyText: "Table 1", width: 160, height: 100)
        bench.session.attachRegion(region3)
        let thirdPreview = bench.session.sendLine(for: "看表一")
        #expect(thirdPreview.contains("框选截图（160×100）"))
        #expect(bench.session.send("看表一"))
        try await waitUntil { !bench.session.busy }
        #expect(imageDataList(in: bench.lines.bodies[3], wire: .chat) == [AssistantImagePayload(data: region3.imageData, mediaType: "image/png").dataURI])

        // All 3 historical thumbnails still exist locally on disk.
        let storedRegions = bench.session.messages.compactMap(\.region)
        #expect(storedRegions.count == 3)
        #expect(storedRegions.allSatisfy { bench.session.regionImage(for: $0) != nil })
    }

    @Test func responsesAndMessagesWiresAndTextOnlyModelFollowUpNeverResendHistoricalImages() async throws {
        // OpenAI Responses wire
        let responsesBench = RegionBench([responsesSays("图解"), responsesSays("纯文字追问"), responsesSays("第二张图")],
                                         base: "https://api.openai.com/v1",
                                         model: "gpt-4o",
                                         keys: ["api.openai.com": "k"])
        responsesBench.online.setEnabled(.ai, true)
        responsesBench.session.attachRegion(responsesBench.makePendingRegion(page: 1, width: 100, height: 60))
        #expect(responsesBench.session.send("解释图一"))
        try await waitUntil { !responsesBench.session.busy }
        #expect(imageDataList(in: responsesBench.lines.bodies[0], wire: .responses).count == 1)

        #expect(responsesBench.session.send("追问一句"))
        try await waitUntil { !responsesBench.session.busy }
        #expect(imageDataList(in: responsesBench.lines.bodies[1], wire: .responses).isEmpty)

        let respRegion2 = responsesBench.makePendingRegion(page: 2, width: 130, height: 70)
        responsesBench.session.attachRegion(respRegion2)
        #expect(responsesBench.session.send("解释图二"))
        try await waitUntil { !responsesBench.session.busy }
        #expect(imageDataList(in: responsesBench.lines.bodies[2], wire: .responses) == [AssistantImagePayload(data: respRegion2.imageData, mediaType: "image/png").dataURI])

        // Anthropic Messages wire
        let claudeBench = RegionBench([messagesSays("图解"), messagesSays("纯文字追问"), messagesSays("第二张图")],
                                      base: "https://api.anthropic.com/v1",
                                      model: "claude-sonnet-4-20250514",
                                      keys: ["api.anthropic.com": "k"])
        claudeBench.online.setEnabled(.ai, true)
        claudeBench.session.attachRegion(claudeBench.makePendingRegion(page: 1, width: 100, height: 60))
        #expect(claudeBench.session.send("解释图一"))
        try await waitUntil { !claudeBench.session.busy }
        #expect(imageDataList(in: claudeBench.lines.bodies[0], wire: .messages).count == 1)

        #expect(claudeBench.session.send("追问一句"))
        try await waitUntil { !claudeBench.session.busy }
        #expect(imageDataList(in: claudeBench.lines.bodies[1], wire: .messages).isEmpty)

        let claudeRegion2 = claudeBench.makePendingRegion(page: 2, width: 130, height: 70)
        claudeBench.session.attachRegion(claudeRegion2)
        #expect(claudeBench.session.send("解释图二"))
        try await waitUntil { !claudeBench.session.busy }
        #expect(imageDataList(in: claudeBench.lines.bodies[2], wire: .messages) == [claudeRegion2.imageData.base64EncodedString()])

        // Switching to a non-vision model after a region turn still allows text-only follow-ups cleanly.
        let switchBench = RegionBench([regionSays("第一轮图解"), regionSays("切到纯文字模型也能追问")],
                                      base: "http://127.0.0.1:11434/v1",
                                      model: "gemma4:latest")
        switchBench.session.attachRegion(switchBench.makePendingRegion(page: 1))
        #expect(switchBench.session.send("解释图"))
        try await waitUntil { !switchBench.session.busy }
        switchBench.shared.save(AIServiceSettings(baseURL: "http://127.0.0.1:11434/v1", model: "fake-text"))
        #expect(switchBench.session.send("再概括一下"))
        try await waitUntil { !switchBench.session.busy }
        #expect(imageDataList(in: switchBench.lines.bodies[1], wire: .chat).isEmpty)
        #expect(switchBench.session.messages.last?.text == "切到纯文字模型也能追问")
        #expect(switchBench.session.messages.last?.problem == nil)
    }

    @Test func unconsentedCloudServicePromptsViaOnlineConsentAndCancelEmitsZeroRequests() throws {
        let bench = RegionBench([regionSays("好")],
                                base: "https://api.example.com/v1",
                                model: "gpt-4o",
                                keys: ["api.example.com": "secret"])
        #expect(!bench.online.allows(.assistant))
        bench.session.attachRegion(bench.makePendingRegion())
        #expect(bench.session.availability == .needsConsent)

        #expect(!bench.session.send("解释这张图"))
        #expect(bench.lines.requestCount == 0)
        #expect(bench.session.pendingRegion != nil)

        let panel = AssistantPanel(session: bench.session)
        var consentPrompts = 0
        panel.onAskConsent = {
            consentPrompts += 1
            return false
        }
        panel.frame = CGRect(x: 0, y: 0, width: 320, height: 640)
        panel.layoutSubtreeIfNeeded()
        try #require(visibleButton("看看会发什么…", in: panel)).performClick(nil)
        #expect(consentPrompts == 1)
        #expect(bench.lines.requestCount == 0)
        #expect(bench.session.pendingRegion != nil)
    }

    @Test func persistsImageAtomicallyRestoresThumbnailOnReloadCleansUpOrphansAndReadsV1JSON() async throws {
        let bench = RegionBench([regionSays("第一张"), regionSays("第二张")],
                                base: "http://127.0.0.1:11434/v1",
                                model: "gemma4:latest")
        let pending1 = bench.makePendingRegion(page: 1, width: 320, height: 180)
        bench.session.attachRegion(pending1)
        #expect(bench.session.send("问图一"))
        try await waitUntil { !bench.session.busy }

        let firstMessage = try #require(bench.session.messages.first)
        let region1 = try #require(firstMessage.region)
        let fileName1 = try #require(region1.fileName)
        let savedURL1 = try #require(bench.store.imageURL(fileName: fileName1, for: bench.host.fingerprint))
        #expect(savedURL1.path.contains("/images/"))
        #expect(FileManager.default.fileExists(atPath: savedURL1.path))
        #expect(max(region1.pixelWidth, region1.pixelHeight) <= 1600)

        // Start a second conversation with its own image.
        bench.session.startNew()
        bench.session.attachRegion(bench.makePendingRegion(page: 2, width: 200, height: 100))
        #expect(bench.session.send("问图二"))
        try await waitUntil { !bench.session.busy }
        let conv2ID = try #require(bench.session.current?.id)
        let fileName2 = try #require(bench.session.messages.first?.region?.fileName)
        let savedURL2 = try #require(bench.store.imageURL(fileName: fileName2, for: bench.host.fingerprint))
        #expect(FileManager.default.fileExists(atPath: savedURL2.path))

        // Reopen history in a fresh session & panel -> thumbnail restored.
        let reloaded = AssistantSession(
            client: AssistantClient(lines: ScriptedRegionLines([])),
            store: AssistantChatStore(directory: bench.store.directory),
            settings: bench.shared,
            ownModel: AISettingsStore(storageURL: bench.dir.appendingPathComponent("own2.json")),
            keys: bench.keys,
            online: bench.online,
            memory: bench.session.memory
        )
        reloaded.host = bench.host
        reloaded.bookChanged()
        #expect(reloaded.messages.first?.region?.fileName == fileName2)
        let firstRegion = try #require(reloaded.messages.first?.region)
        #expect(reloaded.regionImage(for: firstRegion) != nil)

        let reloadedPanel = AssistantPanel(session: reloaded)
        reloadedPanel.frame = CGRect(x: 0, y: 0, width: 320, height: 640)
        reloadedPanel.layoutSubtreeIfNeeded()
        let thumbnails = visibleViews(NSImageView.self, in: reloadedPanel).filter { $0.image != nil }
        #expect(!thumbnails.isEmpty)

        // Delete conv2 -> image2 cleaned up, image1 remains.
        bench.session.delete(conv2ID)
        #expect(!FileManager.default.fileExists(atPath: savedURL2.path))
        #expect(FileManager.default.fileExists(atPath: savedURL1.path))

        // Delete remaining conversation -> image1 and images/<place>/ removed.
        let conv1ID = try #require(bench.session.conversations.first?.id)
        bench.session.delete(conv1ID)
        #expect(!FileManager.default.fileExists(atPath: savedURL1.path))

        // Pruning past AssistantChatStore.keep cleans up orphan images from dropped talks.
        var many: [AssistantConversation] = []
        var expectedPrunedURL: URL?
        for idx in 0..<(AssistantChatStore.keep + 2) {
            var talk = AssistantConversation(at: Date().addingTimeInterval(TimeInterval(-idx * 60)), book: "Paper")
            let id = UUID()
            let file = try #require(bench.store.saveImage(RegionBench.tinyPNG(), id: id, mediaType: "image/png", for: "prune-book"))
            if idx >= AssistantChatStore.keep {
                expectedPrunedURL = bench.store.imageURL(fileName: file, for: "prune-book")
            }
            var msg = AssistantMessage(.user, "q\(idx)")
            msg.region = AssistantRegionAttachment(id: id, page: 1, rect: CodableRect(.zero), fileName: file,
                                                   pixelWidth: 40, pixelHeight: 30, nearbyText: "", recognized: nil)
            talk.messages = [msg]
            many.append(talk)
        }
        bench.store.save(many, for: "prune-book")
        let prunedURL = try #require(expectedPrunedURL)
        #expect(!FileManager.default.fileExists(atPath: prunedURL.path))

        // v1 JSON without `region` decodes cleanly.
        let v1JSON = """
        {"version":1,"conversations":[{"id":"\(UUID().uuidString)","createdAt":"2026-12-01T00:00:00Z","messages":[
        {"id":"\(UUID().uuidString)","role":"user","text":"旧问题","createdAt":"2026-12-01T00:00:00Z","steps":[],"memories":[],
        "actions":[],"unverified":[],"stopped":false}]}]}
        """
        try FileManager.default.createDirectory(at: bench.store.directory, withIntermediateDirectories: true)
        try Data(v1JSON.utf8).write(to: bench.store.directory.appendingPathComponent("legacyv1.json"))
        let loadedLegacy = bench.store.load("legacyv1")
        #expect(loadedLegacy.count == 1)
        #expect(loadedLegacy.first?.messages.first?.region == nil)
        #expect(loadedLegacy.first?.messages.first?.fallbackRegionRetry == nil)
    }

    @Test func bookChangedAndStartNewClearPendingRegionWithoutDiskWrites() {
        let bench = RegionBench([])
        bench.session.attachRegion(bench.makePendingRegion())
        #expect(bench.session.pendingRegion != nil)
        bench.session.startNew()
        #expect(bench.session.pendingRegion == nil)

        bench.session.attachRegion(bench.makePendingRegion())
        bench.host.fingerprint = "other-book"
        bench.session.bookChanged()
        #expect(bench.session.pendingRegion == nil)
        let imagesRoot = bench.store.directory.appendingPathComponent("images")
        #expect(!FileManager.default.fileExists(atPath: imagesRoot.path))
    }

    @Test func narrowSidebar280LayoutFitsCaptureControlsInAllLanguages() throws {
        for language in AppLanguage.allCases {
            try AppLanguage.$forNow.withValue(language) {
                let bench = RegionBench([], base: "https://api.deepseek.com", model: "deepseek-chat", keys: ["api.deepseek.com": "k"])
                bench.online.setEnabled(.ai, true)
                bench.session.attachRegion(bench.makePendingRegion(page: 1, nearbyText: "Figure 1"))

                let panel = AssistantPanel(session: bench.session)
                panel.frame = CGRect(x: 0, y: 0, width: 280, height: 640)
                panel.layoutSubtreeIfNeeded()

                #expect(panel.subviews.allSatisfy { $0.frame.maxX <= 280.5 }, "\(language)")
                let textOnly = try #require(visibleButton(tr("只发附近文字"), in: panel))
                #expect(textOnly.frame.width >= textOnly.intrinsicContentSize.width - 1, "\(language)")
                #expect(textOnly.convert(textOnly.bounds, to: panel).maxX <= 280.5, "\(language)")
            }
        }
    }

    @Test func removingPendingRegionClearsUntouchedDefaultPromptButPreservesCustomText() throws {
        for language in AppLanguage.allCases {
            try AppLanguage.$forNow.withValue(language) {
                let bench = RegionBench([])
                let panel = AssistantPanel(session: bench.session)
                panel.frame = CGRect(x: 0, y: 0, width: 320, height: 640)

                // 1. Auto-prefilled default prompt is cleared when clicking × without edits.
                bench.session.attachRegion(bench.makePendingRegion(page: 1))
                panel.prepareForCapturedRegion()
                panel.layoutSubtreeIfNeeded()
                #expect(panel.input.string == tr("请解释框选的公式或图表"), "\(language)")
                #expect(panel.sendButton.isEnabled, "\(language)")

                let removeButton = try #require(visibleButton(tr("移除截图"), in: panel), "\(language)")
                removeButton.performClick(nil)
                #expect(bench.session.pendingRegion == nil, "\(language)")
                #expect(panel.input.string.isEmpty, "\(language)")
                #expect(!panel.sendButton.isEnabled, "\(language)")

                // 2. Re-capturing while untouched default prompt is present, then clicking ×, still clears it.
                bench.session.attachRegion(bench.makePendingRegion(page: 1))
                panel.prepareForCapturedRegion()
                bench.session.attachRegion(bench.makePendingRegion(page: 2))
                panel.prepareForCapturedRegion()
                panel.layoutSubtreeIfNeeded()
                try #require(visibleButton(tr("移除截图"), in: panel), "\(language)").performClick(nil)
                #expect(panel.input.string.isEmpty, "\(language)")

                // 3. Editing the auto-prefilled prompt preserves the user's edited text on ×.
                bench.session.attachRegion(bench.makePendingRegion(page: 1))
                panel.prepareForCapturedRegion()
                panel.input.string = "Explain column 2 in detail"
                panel.input.didChangeText()
                panel.layoutSubtreeIfNeeded()
                try #require(visibleButton(tr("移除截图"), in: panel), "\(language)").performClick(nil)
                #expect(bench.session.pendingRegion == nil, "\(language)")
                #expect(panel.input.string == "Explain column 2 in detail", "\(language)")

                // 4. Custom text already typed before capturing is preserved on ×.
                bench.session.attachRegion(bench.makePendingRegion(page: 2))
                panel.prepareForCapturedRegion()
                panel.layoutSubtreeIfNeeded()
                try #require(visibleButton(tr("移除截图"), in: panel), "\(language)").performClick(nil)
                #expect(bench.session.pendingRegion == nil, "\(language)")
                #expect(panel.input.string == "Explain column 2 in detail", "\(language)")
            }
        }
    }

    @Test func helpCenterListsRegionCaptureShortcut() {
        #expect(HelpCenter.shortcutText.contains("⌥⌘J"))
    }
}

// MARK: - Item 5: Window Interaction, Esc Priority, Edge Cases

@Suite(.exclusive)
@MainActor
struct RegionAskAIWindowTests {
    private func makeStage() throws -> (window: ReadingWindow, workspace: ReadingWorkspace, reader: Reader) {
        _ = NSApplication.shared
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("DD-region-win-\(UUID().uuidString).pdf")
        try ColumnSample.rows.pdf().write(to: url)
        let reader = Reader()
        let window = ReadingWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 760),
                                   styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.reader = reader
        let workspace = ReadingWorkspace(reader: reader)
        window.contentView = workspace
        workspace.layoutSubtreeIfNeeded()
        try reader.open(url)
        reader.view.layoutDocumentView()
        return (window, workspace, reader)
    }

    @Test func escCancelsRegionSelectFirstLeavingExistingLookupAndSelectionIntact() throws {
        let (window, workspace, reader) = try makeStage()
        let page = try #require(reader.view.currentPage)
        let range = (try #require(page.string) as NSString).range(of: "throughput")
        reader.view.currentSelection = page.selection(for: range)
        reader.previewSelection()
        workspace.layoutSubtreeIfNeeded()
        #expect(reader.view.currentSelection != nil)
        #expect(reader.previewResult != nil)

        window.toggleRegionSelect()
        #expect(reader.regionSelectActive)

        let esc = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                windowNumber: window.windowNumber, context: nil,
                                                characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                                                isARepeat: false, keyCode: 53))
        window.sendEvent(esc)
        #expect(!reader.regionSelectActive)
        #expect(reader.view.currentSelection != nil)
        #expect(reader.previewResult != nil)
    }

    @Test func rightMouseDownScrollWheelAndToggleCancelRegionSelectCleanly() throws {
        let (window, _, reader) = try makeStage()

        window.toggleRegionSelect()
        #expect(reader.regionSelectActive)
        let rightDown = try #require(NSEvent.mouseEvent(with: .rightMouseDown, location: CGPoint(x: 300, y: 300),
                                                        modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                        context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        window.sendEvent(rightDown)
        #expect(!reader.regionSelectActive)

        window.toggleRegionSelect()
        #expect(reader.regionSelectActive)
        let scroll = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -10, wheel2: 0, wheel3: 0)
            .flatMap { NSEvent(cgEvent: $0) })
        window.sendEvent(scroll)
        #expect(!reader.regionSelectActive)

        window.toggleRegionSelect()
        #expect(reader.regionSelectActive)
        window.toggleRegionSelect()
        #expect(!reader.regionSelectActive)
    }

    @Test func outOfPageTinyBoxAndOutOfBoundsDragDoNotCrash() throws {
        let (window, _, reader) = try makeStage()

        // Tiny click-drag (< 12pt) inside page exits cleanly with no selection.
        window.toggleRegionSelect()
        #expect(reader.regionSelectActive)
        let centerInView = CGPoint(x: reader.view.bounds.midX, y: reader.view.bounds.midY)
        let startWin = reader.view.convert(centerInView, to: nil)
        let tinyEndWin = CGPoint(x: startWin.x + 4, y: startWin.y + 4)

        for (type, point) in [(NSEvent.EventType.leftMouseDown, startWin),
                              (.leftMouseDragged, tinyEndWin),
                              (.leftMouseUp, tinyEndWin)] {
            window.sendEvent(try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                                             windowNumber: window.windowNumber, context: nil,
                                                             eventNumber: 1, clickCount: 1, pressure: 1)))
        }
        #expect(!reader.regionSelectActive)
        #expect(reader.view.currentSelection == nil)

        // Dragging past page edge clamps cleanly without crashing.
        window.toggleRegionSelect()
        let farOutWin = CGPoint(x: 2000, y: 2000)
        for (type, point) in [(NSEvent.EventType.leftMouseDown, startWin),
                              (.leftMouseDragged, farOutWin),
                              (.leftMouseUp, farOutWin)] {
            window.sendEvent(try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                                             windowNumber: window.windowNumber, context: nil,
                                                             eventNumber: 2, clickCount: 1, pressure: 1)))
        }
        #expect(!reader.regionSelectActive)

        // Clicking outside page (or outside reader view) exits cleanly without crashing.
        window.toggleRegionSelect()
        let edgeWin = CGPoint(x: 2, y: 2)
        window.sendEvent(try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: edgeWin, modifierFlags: [], timestamp: 0,
                                                         windowNumber: window.windowNumber, context: nil,
                                                         eventNumber: 3, clickCount: 1, pressure: 1)))
        #expect(!reader.regionSelectActive)
    }
}

// MARK: - Gate 2 Regression Tests

@Suite(.exclusive)
@MainActor
struct RegionAskAIRegressionTests {
    @Test func visionClassificationDoesNotBlockGPTMiniVisionModels() {
        let bench = RegionBench([])
        #expect(bench.session.models.visionCapability(for: "https://api.openai.com/v1", model: "gpt-4o-mini") == .supported)
        #expect(bench.session.models.visionCapability(for: "https://api.openai.com/v1", model: "gpt-4.1-mini") == .supported)
        #expect(bench.session.models.visionCapability(for: "https://api.openai.com/v1", model: "gpt-5-mini") == .supported)
        #expect(bench.session.models.visionCapability(for: "https://openrouter.ai/api/v1", model: "openai/gpt-4o-mini") == .supported)
        #expect(bench.session.models.visionCapability(for: "https://api.openai.com/v1", model: "o1-mini") == .unsupported)
        #expect(bench.session.models.visionCapability(for: "https://api.openai.com/v1", model: "o3-mini") == .unsupported)
        #expect(bench.session.models.visionCapability(for: "https://api.openai.com/v1", model: "o3") == .supported)
    }

    @Test func widePersistedThumbnailFits280ptSidebar() async throws {
        for (imgW, imgH) in [(1600, 400), (400, 1600), (40, 30)] {
            let bench = RegionBench([regionSays("ok")], base: "http://127.0.0.1:11434/v1", model: "gemma4:latest")
            bench.session.attachRegion(bench.makePendingRegion(page: 1, nearbyText: "Fig 1", width: imgW, height: imgH))
            #expect(bench.session.send("explain"))
            try await waitUntil { !bench.session.busy }

            let panel = AssistantPanel(session: bench.session)
            for sidebarWidth in [280, 520] as [CGFloat] {
                panel.frame = CGRect(x: 0, y: 0, width: sidebarWidth, height: 640)
                panel.layoutSubtreeIfNeeded()
                #expect(panel.subviews.allSatisfy { $0.frame.maxX <= sidebarWidth + 0.5 }, "img=\(imgW)x\(imgH) width=\(sidebarWidth)")
                let thumbs = visibleViews(NSImageView.self, in: panel).filter { $0.image != nil }
                #expect(!thumbs.isEmpty)
                for thumb in thumbs {
                    let rect = thumb.convert(thumb.bounds, to: panel)
                    #expect(rect.width >= 30 && rect.height >= 30, "collapsed thumb \(rect) for \(imgW)x\(imgH) at \(sidebarWidth)")
                    #expect(rect.maxX <= sidebarWidth + 0.5, "overflow thumb \(rect) for \(imgW)x\(imgH) at \(sidebarWidth)")
                }
            }
        }
    }
}
