import AppKit
import PDFKit
import Testing
@testable import DDReader

/// Scanned pages. PDFKit's own recognition needs a window on screen and time, so here the text
/// "arrives" because the view is given a file that has the words, and the scan stands for the file on disk.
@MainActor
@Suite(.exclusive)
struct ScannedPagesTests {
    private static let box = CGRect(x: 0, y: 0, width: 612, height: 792)
    private static let line = "The lantern keeps a small light through the long winter night."

    private enum Sheet { case text(String), pieces([(words: String, x: CGFloat, y: CGFloat)]), scan, blank, logo, strips, scanInForm, stampedScan }

    private func picture(_ width: Int, _ height: Int) throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: width / 8, y: height / 2, width: width / 2, height: 12))
        return try #require(context.makeImage())
    }

    private func make(_ sheets: [Sheet], keys: [CFString: Any]? = nil) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("DD-scan-\(UUID().uuidString).pdf")
        var box = Self.box
        let context = try #require(CGContext(url as CFURL, mediaBox: &box, keys as CFDictionary?))
        for sheet in sheets {
            context.beginPDFPage(nil)
            switch sheet {
            case let .text(words):
                for (row, line) in words.components(separatedBy: "\n").enumerated() {
                    context.textPosition = CGPoint(x: 60, y: 700 - CGFloat(row) * 24)
                    let text = NSAttributedString(string: line, attributes: [.font: NSFont.systemFont(ofSize: 14)])
                    CTLineDraw(CTLineCreateWithAttributedString(text), context)
                }
            case let .pieces(pieces):
                for piece in pieces {
                    context.textPosition = CGPoint(x: piece.x, y: piece.y)
                    let text = NSAttributedString(string: piece.words, attributes: [.font: NSFont.systemFont(ofSize: 14)])
                    CTLineDraw(CTLineCreateWithAttributedString(text), context)
                }
            case .scan:
                context.draw(try picture(1240, 1605), in: Self.box)
            case .stampedScan:
                context.draw(try picture(1240, 1605), in: Self.box)
                context.textPosition = CGPoint(x: 300, y: 30)
                CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "Page 12")), context)
            case .logo:
                context.draw(try picture(200, 120), in: CGRect(x: 60, y: 600, width: 100, height: 60))
            case .strips:
                for row in 0..<8 {
                    // Each strip differs, as in a real scan: equal pictures are written only once.
                    context.draw(try picture(1240, 200 + row), in: CGRect(x: 0, y: CGFloat(row) * 99, width: 612, height: 99))
                }
            case .scanInForm:
                let layer = try #require(CGLayer(context, size: Self.box.size, auxiliaryInfo: nil))
                try #require(layer.context).draw(try picture(1240, 1605), in: Self.box)
                context.draw(layer, at: .zero)
            case .blank: break
            }
            context.endPDFPage()
        }
        context.closePDF()
        return url
    }

    /// An open file whose recognition, clock and waiting are in the test's hands. `shown` is what the
    /// view has once PDFKit has read the pages of `file`; until `arrive` nobody sees that text.
    @MainActor
    private final class Bench {
        let reader = Reader()
        var scans: ScannedPages { reader.scans }
        var recognizes = false
        var now = Date(timeIntervalSinceReferenceDate: 0)
        var planned: [(delay: TimeInterval, work: DispatchWorkItem)] = []
        /// What the comparison with the picture says.
        var isPartial: Bool? = false
        private let defaultsName = "DDReader-scan-\(UUID().uuidString)"

        init(_ file: URL, shown: URL? = nil, isFirstTime: Bool = false) throws {
            _ = NSApplication.shared
            scans.textCount = { [unowned self] page in recognizes ? page.numberOfCharacters : 0 }
            scans.clock = { [unowned self] in now }
            scans.schedule = { [unowned self] delay, work in planned.append((delay, work)) }
            scans.compare = { [unowned self] _, _, done in done(isPartial) }
            scans.readiness = ScanReadiness(defaults: try #require(UserDefaults(suiteName: defaultsName)), build: "1")
            if !isFirstTime { scans.readiness.markReady() }
            try reader.open(shown ?? file)
            if shown != nil { scans.reset(to: try #require(PDFDocument(url: file))) }
        }

        deinit { UserDefaults.standard.removePersistentDomain(forName: defaultsName) }

        func page(_ index: Int) throws -> PDFPage { try #require(reader.view.document?.page(at: index)) }

        func arrive() { recognizes = true }

        func pass(_ seconds: TimeInterval) {
            now += seconds
            scans.look()
        }
    }

    /// A one-page scan, and the same page with its words in reach.
    private func withScan(_ body: (Bench) throws -> Void) throws {
        let file = try make([.scan]), shown = try make([.text(Self.line)])
        defer { for url in [file, shown] { try? FileManager.default.removeItem(at: url) } }
        try body(try Bench(file, shown: shown))
    }

    /// On the word "lantern".
    private static let word = CGPoint(x: 108, y: 704)

    // MARK: Which pages are pictures

    @Test func onlyLargePicturesCountAsScans() throws {
        let url = try make([.text(Self.line), .scan, .blank, .logo, .strips, .scanInForm])
        defer { try? FileManager.default.removeItem(at: url) }
        let document = try #require(PDFDocument(url: url))
        func isScan(_ index: Int) throws -> Bool {
            PagePicture.dots(on: try #require(document.page(at: index)?.pageRef)) >= PagePicture.scanSize
        }
        #expect(try !isScan(0))
        #expect(try isScan(1))
        #expect(try !isScan(2))
        #expect(try !isScan(3))
        #expect(try isScan(4), "a scan cut into strips")
        #expect(try isScan(5), "a scan inside a form")
    }

    @Test func everyKindOfPageHasItsState() throws {
        let url = try make([.text(Self.line), .scan, .blank])
        defer { try? FileManager.default.removeItem(at: url) }
        let bench = try Bench(url)
        #expect(bench.scans.status(of: try bench.page(0)) == .ownText)
        #expect(bench.scans.status(of: try bench.page(1)) == .waiting)
        #expect(bench.scans.status(of: try bench.page(2)) == .empty)
        #expect(bench.reader.hasTextLayer(try bench.page(0)))
        #expect(!bench.reader.hasTextLayer(try bench.page(1)))
        #expect(!bench.scans.isRecognized(try bench.page(0)))
        #expect(bench.scans.isUnread(try bench.page(1)))
        #expect(!bench.scans.isUnread(try bench.page(2)))
        #expect(bench.scans.message(for: try bench.page(2)) == "本页无文字层，无法取词")
    }

    // MARK: Waiting

    @Test func aWordAskedForTooEarlyIsLookedUpOnceThePageIsRead() throws {
        try withScan { bench in
            let reader = bench.reader
            var said: [String] = []
            reader.onPreview = { _, message in said.append(message) }
            let revision = bench.scans.revision

            reader.preview(at: reader.view.convert(Self.word, from: try bench.page(0)))
            #expect(said.last == "正在识别这页的文字，好了就查你点的这个词")
            #expect(bench.planned.last?.delay == ScannedPages.settle)
            bench.pass(1)
            #expect(bench.scans.notice == "正在识别这页的文字…")
            #expect(bench.planned.last?.delay == ScannedPages.pause)
            #expect(reader.previewResult == nil)
            // PDFKit repeats this for the page that is already on screen.
            NotificationCenter.default.post(name: .PDFViewPageChanged, object: reader.view)

            bench.arrive()
            bench.pass(1)
            let first = try bench.page(0)
            #expect(bench.scans.status(of: first) == .recognized)
            #expect(bench.scans.revision > revision)
            #expect(reader.previewResult?.query == "lantern")
            #expect(reader.previewIsRecognized)
            #expect(reader.currentSelectionSnapshot()?.isRecognized == true)
            #expect(bench.scans.notice == "文字认出来了，可以查词，可能有错字")
        }
    }

    /// The marks go by on every page; they must neither set the recognizing off nor miss what it finds.
    @Test func wordsAreMarkedOnceThePageHasItsText() async throws {
        let file = try make([.scan]), shown = try make([.text(Self.line)])
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("DD-scan-marks-\(UUID().uuidString)")
        defer { for url in [file, shown, folder] { try? FileManager.default.removeItem(at: url) } }
        let bench = try Bench(file, shown: shown)
        let store = VocabularyStore(storageURL: folder.appendingPathComponent("vocabulary.json"), debounceInterval: 0)
        store.record(term: "lantern", definition: "n. 灯笼", source: "s",
                     context: WordContext(documentFingerprint: "elsewhere", bookTitle: "B", pageIndex: 0, pageLabel: nil,
                                          sentence: "A lantern", surface: "lantern", lookedUpAt: Date()))
        let name = "DDReader-scan-marks-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let marks = bench.reader.wordMarks
        marks.delay = 0
        var asked = 0
        bench.scans.textCount = { page in
            asked += 1
            return bench.recognizes ? page.numberOfCharacters : 0
        }
        marks.start(with: store, dictionary: nil, choice: WordMarkChoice(defaults: defaults))
        bench.reader.view.layoutDocumentView()
        try await waitUntil { marks.lines(onPage: 0) != nil }
        #expect(marks.lines(onPage: 0)?.isEmpty == true && asked == 0)
        bench.arrive()
        bench.pass(1)
        try await waitUntil { marks.lines(onPage: 0)?.isEmpty == false }
        #expect(marks.lines(onPage: 0)?.seen.count == 1)
    }

    @Test func anotherPressForgetsTheWordAskedFor() throws {
        try withScan { bench in
            bench.reader.preview(at: bench.reader.view.convert(Self.word, from: try bench.page(0)))
            bench.reader.dismissPreview()
            bench.arrive()
            bench.pass(1)
            let first = try bench.page(0)
            #expect(bench.scans.status(of: first) == .recognized)
            #expect(bench.reader.previewResult == nil)
        }
    }

    @Test func theLookupCardSaysWhereTheWordsCameFrom() throws {
        try withScan { bench in
            bench.arrive()
            let bar = PreviewBar(reader: bench.reader, dictionary: DictionarySession(service: TestDictionary([:]), speaker: Speaker()))
            bench.reader.preview(at: bench.reader.view.convert(Self.word, from: try bench.page(0)))
            var labels: [NSTextField] = []
            func collect(_ view: NSView) {
                if let label = view as? NSTextField { labels.append(label) }
                for child in view.subviews { collect(child) }
            }
            collect(bar)
            #expect(labels.contains { $0.stringValue == "识别自扫描页，可能有错字" && !$0.isHidden })
        }
    }

    @Test func aPageWithoutWordsIsGivenUpAndCanBeAskedAgain() throws {
        let url = try make([.scan])
        defer { try? FileManager.default.removeItem(at: url) }
        let bench = try Bench(url)
        let page = try bench.page(0)
        bench.pass(0)
        #expect(bench.scans.notice == "正在识别这页的文字…")
        bench.planned.removeAll()
        bench.pass(ScannedPages.patience + 1)
        #expect(bench.scans.status(of: page) == .nothingFound)
        #expect(bench.scans.notice == "这页没认出文字")
        #expect(bench.planned.map(\.delay) == [ScannedPages.latePause], "the text may only be late")
        bench.planned.removeAll()
        bench.pass(ScannedPages.lateFor + 1)
        #expect(bench.planned.isEmpty, "nobody keeps looking")
        #expect(bench.scans.message(for: page) == "这页没认出文字")

        _ = bench.scans.ask(for: Self.word, on: page)
        #expect(bench.scans.status(of: page) == .waiting)
        #expect(bench.planned.count == 1)
    }

    /// The first time macOS prepares for half a minute, and a page must not be given up meanwhile.
    @Test func theFirstTimeIsWaitedForLonger() throws {
        let file = try make([.scan]), shown = try make([.text(Self.line)])
        defer { for url in [file, shown] { try? FileManager.default.removeItem(at: url) } }
        let bench = try Bench(file, shown: shown, isFirstTime: true)
        bench.pass(0)
        #expect(bench.scans.notice == "第一次识别要准备一会儿，通常不到一分钟…")
        bench.pass(ScannedPages.patience + 20)
        #expect(bench.scans.status(of: try bench.page(0)) == .waiting)
        bench.arrive()
        bench.pass(1)
        #expect(bench.scans.notice == "文字认出来了，可以查词，可能有错字")
        #expect(bench.scans.readiness.isReady)
    }

    @Test func textThatComesLateTakesBackThatThereIsNone() throws {
        try withScan { bench in
            bench.pass(0)
            bench.pass(ScannedPages.patience + 1)
            #expect(bench.scans.notice == "这页没认出文字")
            bench.arrive()
            bench.pass(3)
            #expect(bench.scans.notice == "文字认出来了，可以查词，可能有错字")
            let first = try bench.page(0)
            #expect(bench.scans.status(of: first) == .recognized)
        }
    }

    @Test func aPageReadInPartSaysSo() throws {
        try withScan { bench in
            var said: [String] = []
            bench.reader.onPreview = { _, message in said.append(message) }
            bench.isPartial = true
            bench.arrive()
            bench.pass(1)
            #expect(bench.scans.notice == "这页有几行没认出来，下次打开 DD Reader 时会重新准备再认")
            #expect(bench.scans.isPartial(try bench.page(0)))
            // A line that was not read.
            bench.reader.preview(at: bench.reader.view.convert(CGPoint(x: 108, y: 500), from: try bench.page(0)))
            #expect(said.last == "这里没有认出文字")
        }
    }

    /// Its characters are right and their order is not: a wrong word is worse than none.
    @Test func anUprightPageIsNotLookedUp() throws {
        let file = try make([.scan]), shown = try make([.text(Self.line)])
        defer { for url in [file, shown] { try? FileManager.default.removeItem(at: url) } }
        let bench = try Bench(file, shown: shown)
        bench.scans.isUprightText = { _ in true }
        var said: [String] = []
        bench.reader.onPreview = { _, message in said.append(message) }
        let page = try bench.page(0), message = "竖排的扫描页，系统认不准字的顺序，还不能查词"
        bench.reader.preview(at: bench.reader.view.convert(Self.word, from: page))
        bench.arrive()
        bench.pass(1)
        #expect(said.last == message && bench.scans.notice == message)
        #expect(bench.scans.status(of: page) == .upright && bench.scans.isUnread(page))
        #expect(!bench.reader.hasTextLayer(page) && bench.reader.previewResult == nil)
        bench.reader.preview(at: bench.reader.view.convert(Self.word, from: page))
        #expect(said.last == message)
    }

    /// The way macOS writes recognized Chinese: a blank after each character, some as signs for radicals.
    @Test func chineseReadFromAScanIsFoundAndLookedUpAsWords() async throws {
        let written = "守 灯 塔 的 ⼈ 天 没 亮 就 下 ⼭ 去 了 港 ⼝ ｡\n再 把 天 ⽓ 写 进 账 簿 ｡"
        let file = try make([.scan]), shown = try make([.text(written)])
        defer { for url in [file, shown] { try? FileManager.default.removeItem(at: url) } }
        let bench = try Bench(file, shown: shown)
        bench.arrive()
        bench.pass(1)
        let page = try bench.page(0), reader = bench.reader
        try #require(ScanText.isSpaced(page.string ?? ""), "\(page.string ?? "")")
        for word in ["灯塔", "天气", "港口", "灯 塔"] {
            reader.search.search(word)
            try await waitUntil { !reader.search.isSearching }
            #expect(reader.search.matches.count == 1, "\(word)")
        }
        #expect(reader.search.matches.first?.selection.string?.contains("塔") == true)
        reader.search.close()
        let place = try #require(page.string as NSString?).range(of: "港")
        let box = try #require(page.selection(for: place)).bounds(for: page)
        reader.preview(at: reader.view.convert(CGPoint(x: box.midX, y: box.midY), from: page))
        #expect(reader.previewResult?.query == "港口")
        #expect(reader.currentSelectionSnapshot()?.rawQuote == "港口")
    }

    /// The way macOS writes a recognized page down: the second half of a line can come after the line below it.
    @Test func aPageWrittenDownOutOfOrderReadsLineByLine() async throws {
        let first = "守 灯 塔 的 ⼈ 下 ⼭ ｡", second = "他 量 ⼀ 遍 灯 油 , 剪 ⻬ 灯", third = "芯 , 再 看 ⻛ 向 ｡", fourth = "今 晚 比 平 时 ⻓ ｡"
        let font = [NSAttributedString.Key.font: NSFont.systemFont(ofSize: 14)]
        func width(_ words: String) -> CGFloat { NSAttributedString(string: words, attributes: font).size().width }
        let file = try make([.scan])
        let shown = try make([.pieces([(first, 60, 700), (third, 60, 676), (second, 66 + width(first), 700), (fourth, 66 + width(third), 676)])])
        defer { for url in [file, shown] { try? FileManager.default.removeItem(at: url) } }
        let bench = try Bench(file, shown: shown)
        bench.arrive()
        bench.pass(1)
        let page = try bench.page(0), reader = bench.reader
        let recognized = try #require(PageReading.of(page))
        #expect(recognized.plain == "守灯塔的人下山。他量一遍灯油,剪齐灯芯,再看风向。今晚比平时长。", "\(page.string ?? "")")
        #expect(PageReading.of(page) === recognized)
        for word in ["灯芯", "剪齐灯芯，再看风向", "长", "风向", "向。今晚"] {
            reader.search.search(word)
            try await waitUntil { !reader.search.isSearching }
            #expect(reader.search.matches.count == 1, "\(word)")
        }
        reader.search.close()
        func press(_ character: String) throws {
            let place = try #require(page.string as NSString?).range(of: character)
            let box = try #require(page.selection(for: place)).bounds(for: page)
            reader.preview(at: reader.view.convert(CGPoint(x: box.midX, y: box.midY), from: page))
            try #require(reader.previewResult != nil, "\(character)")
        }
        try press("芯")
        #expect(reader.previewResult?.query == "灯芯")
        reader.expandSentence()
        #expect(reader.previewResult?.query == "他量一遍灯油,剪齐灯芯,再看风向。")
        #expect(!reader.needsConfirmation)
        // Copied with a line break only where the line ends.
        let sentence = try #require(reader.view.currentSelection)
        #expect(PageReading.text(of: sentence) == "他量一遍灯油,剪齐灯\n芯,再看风向。")
        #expect((sentence.copy() as? PDFSelection)?.string == sentence.string)
        // A plain drag along the first line takes that line and nothing below it.
        #expect(recognized.isScrambled)
        let line = try #require(recognized.selection(from: CGPoint(x: 62, y: 704), to: CGPoint(x: 560, y: 704), on: page))
        #expect(PageReading.text(of: line) == "守灯塔的人下山。他量一遍灯油,剪齐灯")
        try press("平")
        reader.expandSentence()
        #expect(reader.previewResult?.query == "今晚比平时长。")
    }

    /// What the page looks like, held against boxes of the lines that were read.
    @Test func thePictureTellsWhichLinesAreMissing() async throws {
        let rows = (0..<9).map { "Line number \($0) of this page has quite a few words in it" }
        let url = try make([.text(rows.joined(separator: "\n"))])
        defer { try? FileManager.default.removeItem(at: url) }
        let document = try #require(PDFDocument(url: url)), page = try #require(document.page(at: 0))
        let lines = try #require(page.selection(for: NSRange(location: 0, length: page.numberOfCharacters))).selectionsByLine()
            .map { $0.bounds(for: page) }
        try #require(lines.count == 9)
        let drawing = ReferenceDrawing(try #require(document.documentRef))
        #expect(await drawing.unreadLines(ofPage: 0, read: lines) == 0)
        #expect(await drawing.unreadLines(ofPage: 0, read: Array(lines.dropFirst(4))) == 4)
        #expect(ScanCoverage.isPartial(missed: 4, read: 5) && !ScanCoverage.isPartial(missed: 1, read: 5))
    }

    @Test func pagesWithTextAreNeverWaitedFor() throws {
        let url = try make([.text(Self.line), .blank])
        defer { try? FileManager.default.removeItem(at: url) }
        let bench = try Bench(url)
        bench.planned.removeAll()
        bench.pass(1)
        #expect(bench.planned.isEmpty)
        #expect(bench.scans.notice == nil)
    }

    @Test func anotherFileStartsAfresh() throws {
        let second = try make([.scan])
        defer { try? FileManager.default.removeItem(at: second) }
        try withScan { bench in
            bench.arrive()
            bench.pass(1)
            #expect(bench.scans.isRecognized(try bench.page(0)))
            bench.recognizes = false
            try bench.reader.open(second)
            #expect(bench.scans.status(of: try bench.page(0)) == .waiting)
            #expect(bench.scans.notice == nil)
        }
    }

    @Test func aStampInTypeDoesNotHideThatTheRestWasRecognized() throws {
        let file = try make([.stampedScan]), shown = try make([.text(String(repeating: Self.line + "\n", count: 3))])
        defer { for url in [file, shown] { try? FileManager.default.removeItem(at: url) } }
        let bench = try Bench(file, shown: shown)
        let page = try bench.page(0)
        #expect(bench.reader.hasTextLayer(page))
        #expect(!bench.scans.isRecognized(page))
        bench.arrive()
        #expect(bench.scans.isRecognized(page))
    }

    // MARK: Limits of the file

    @Test func aFileThatForbidsCopyingIsNotRead() throws {
        let url = try make([.scan, .text(Self.line)],
                           keys: [kCGPDFContextOwnerPassword: "sample-owner-77", kCGPDFContextAllowsCopying: false])
        defer { try? FileManager.default.removeItem(at: url) }
        let bench = try Bench(url)
        try #require(bench.reader.view.document?.allowsCopying == false)
        bench.recognizes = true
        let scan = try bench.page(0)
        bench.scans.textCount = { _ in 500 }
        #expect(!bench.reader.hasTextLayer(scan))
        #expect(!bench.scans.isRecognized(scan))
        #expect(bench.scans.status(of: scan) == .notAllowed)
        #expect(bench.scans.message(for: scan) == "这个文件不允许复制文字，所以扫描页不识别")
        #expect(bench.reader.hasTextLayer(try bench.page(1)), "its own text is as before")
        bench.planned.removeAll()
        bench.pass(1)
        #expect(bench.planned.isEmpty)
    }

    @Test func theFileItselfIsNeverChanged() throws {
        let url = try make([.scan, .text(Self.line)])
        defer { try? FileManager.default.removeItem(at: url) }
        let bytes = try Data(contentsOf: url)
        let bench = try Bench(url)
        bench.reader.preview(at: bench.reader.view.convert(Self.word, from: try bench.page(0)))
        bench.pass(1)
        #expect(try Data(contentsOf: url) == bytes)
    }

    // MARK: Notes

    private func recognizedNote(on page: Int) -> SelectionSnapshot {
        SelectionSnapshot(pageIndex: page, printedPageLabel: nil, chapterTitle: nil, rawQuote: "The lantem",
                          normalizedQuote: "The lantem", prefix: "", suffix: "",
                          lineRects: [CodableRect(CGRect(x: 60, y: 698, width: 80, height: 14))],
                          lineRanges: [CodableRange(NSRange(location: 0, length: 10))],
                          columnFractionX: 0.2, columnSide: nil, recognized: true)
    }

    @Test func aNoteOnAScanIsFoundByItsPlace() throws {
        let url = try make([.text(Self.line), .scan])
        defer { try? FileManager.default.removeItem(at: url) }
        let bench = try Bench(url)
        let document = try #require(bench.reader.view.document)
        // The page has no text now, and the quote was misread anyway.
        let found = DocumentAnchor.verifyOriginalPosition(of: recognizedNote(on: 1), in: document, reader: bench.reader)
        #expect(found == [NoteEmphasisRegion(pageIndex: 1, lineRects: [CGRect(x: 60, y: 698, width: 80, height: 14)])])
        #expect(DocumentAnchor.verifyOriginalPosition(of: recognizedNote(on: 7), in: document, reader: bench.reader) == nil)
    }

    @Test func exportsSayTheQuoteWasRecognized() throws {
        #expect(NotionNoteSendPayload.formatPageDisplay(for: recognizedNote(on: 2)) == "PDF 第 3 页（识别自扫描页，可能有错字）")
    }

    @Test func notesFromEarlierVersionsStillOpen() throws {
        let old = SelectionSnapshot(pageIndex: 2, printedPageLabel: nil, chapterTitle: nil, rawQuote: "q", normalizedQuote: "q",
                                    prefix: "", suffix: "", lineRects: [], lineRanges: [], columnFractionX: 0.5, columnSide: nil)
        let data = try JSONEncoder().encode(old)
        #expect(!String(decoding: data, as: UTF8.self).contains("recognized"))
        #expect(try JSONDecoder().decode(SelectionSnapshot.self, from: data) == old)
        let scanned = recognizedNote(on: 1)
        #expect(try JSONDecoder().decode(SelectionSnapshot.self, from: JSONEncoder().encode(scanned)).isRecognized)
        #expect(!old.isRecognized)
    }

    @Test func recognizedTextIsNoAnchorForReopening() throws {
        try withScan { bench in
            bench.arrive()
            let page = try bench.page(0)
            #expect(bench.reader.hasTextLayer(page))
            #expect(DocumentAnchor.captureAnchor(on: page, around: Self.word,
                                                 visibleInView: bench.reader.view.bounds, reader: bench.reader) == nil)
        }
    }

    // MARK: What the models are told

    @Test func theModelIsToldThatThePageWasRecognized() {
        let plain = AssistantPrompt.page(4, "words")
        let scanned = AssistantPrompt.page(4, "words", recognized: true)
        #expect(plain == "<page n=\"4\">words</page>")
        #expect(scanned.contains("可能有错字") && scanned.hasSuffix(">words</page>"))
        // The mark must not survive in material that copies it.
        #expect(!AssistantPrompt.page(5, scanned).contains("可能有错字"))

        let note = AssistantNoteRef(id: UUID(), book: "Notes", sameBook: true, page: 2, quote: "lantem", thought: "", recognized: true)
        #expect(AssistantPrompt.note(note).contains("可能有错字"))
        #expect(!AssistantPrompt.note(note).contains("原文："))

        let hers = CompanionContext(pageNumber: 1, pageCount: 2, pageText: "words", selection: "words", recognized: true)
        #expect(CompanionPrompt.material(hers, local: true).components(separatedBy: "可能有错字").count == 3)
    }
}
