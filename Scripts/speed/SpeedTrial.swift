import AppKit
import PDFKit
import QuartzCore

/// Times the real app: opening, turning pages and looking up words.
///
/// This is not part of the app. `speed.py` copies the file into a throwaway copy of the source, adds
/// one call in main.swift, and builds that. Each start does one task, named by the environment, writes
/// what it measured as lines of JSON, and quits.
///
/// Times are in milliseconds. `held` is how long the app could answer nothing at all; `first` is when
/// the new page began to show; `done` is when the page stopped changing. The last two come from pictures
/// of the app's own window, so they are late by at most one picture (`every`).
@MainActor
enum SpeedTrial {
    private static let environment = ProcessInfo.processInfo.environment

    static func start() {
        guard let task = environment["DDREADER_SPEED_TASK"] else { return }
        // The colors of the page area decide what counts as ink, so every run uses the light look.
        NSApp.appearance = NSAppearance(named: .aqua)
        NotificationCenter.default.addObserver(forName: NSApplication.didFinishLaunchingNotification, object: nil, queue: nil) { _ in
            // The first moment at which a click would get an answer.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let ready = Date().timeIntervalSince1970
                    Task { @MainActor in
                        await run(task, ready: ready)
                        NSApp.terminate(nil)
                    }
                }
            }
        }
    }

    // MARK: What to do

    private static func run(_ task: String, ready: Double) async {
        let spawned = environment["DDREADER_SPEED_SPAWNED"].flatMap(Double.init) ?? ready
        if task == "launch" {
            write(["what": "launch", "done": (ready - spawned) * 1000])
            return
        }
        if task == "samples" {
            do { try SpeedSamples.make(in: URL(fileURLWithPath: environment["DDREADER_SPEED_FILES"] ?? "")) } catch {
                write(["what": "samples", "error": "\(error)"])
            }
            return
        }
        if task == "seed" { return seed() }
        guard let path = environment["DDREADER_SPEED_PDF"] else { return write(["what": task, "error": "no file"]) }
        let url = URL(fileURLWithPath: path)
        if task == "parts" { return await parts(of: url) }

        guard let window = NSApp.windows.compactMap({ $0 as? ReadingWindow }).first, let reader = window.reader else {
            return write(["what": task, "error": "no window"])
        }
        // PDFKit draws nothing in a window that other windows cover.
        window.level = .floating
        window.orderFrontRegardless()
        let stage = Stage(reader: reader, window: window, screen: SpeedScreen(window: UInt32(window.windowNumber)))
        // Let the start itself come to rest, so that it is not counted into the first opening.
        await pause(1500)
        switch task {
        case "open": await opening(url, on: stage)
        case "pages": await turning(url, on: stage)
        case "lookup": await lookingUp(url, on: stage)
        default: write(["what": task, "error": "unknown task"])
        }
    }

    private struct Stage {
        let reader: Reader
        let window: ReadingWindow
        let screen: SpeedScreen
        @MainActor var workspace: ReadingWorkspace? { reader.view.superview as? ReadingWorkspace }
    }

    private static func write(_ values: [String: Any]) {
        guard let path = environment["DDREADER_SPEED_OUT"] else { return }
        var line = values
        if environment["DDREADER_SPEED_KIND"] == "3000 words" { line["book"] = "3000 words" }
        line["refresh"] = NSScreen.main?.maximumFramesPerSecond ?? 0
        for (key, value) in line {
            if let number = value as? Double { line[key] = (number * 100).rounded() / 100 }
        }
        guard var data = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]) else { return }
        data.append(0x0A)
        if let file = FileHandle(forWritingAtPath: path) {
            _ = try? file.seekToEnd()
            try? file.write(contentsOf: data)
            try? file.close()
        } else {
            try? data.write(to: URL(fileURLWithPath: path))
        }
    }

    private static func pause(_ milliseconds: Int) async {
        try? await Task.sleep(for: .milliseconds(milliseconds))
    }

    /// Does `action` and watches the window until the page has stood still for half a second.
    private static func measure(_ what: String, on stage: Stage, _ action: () -> Void) async -> [String: Any] {
        let before = stage.screen.look()
        stage.screen.begin()
        let stalls = SpeedStalls()
        let start = speedClock()
        action()
        let held = speedClock() - start
        stalls.begin()
        var looks: [SpeedScreen.Look] = []
        repeat {
            await pause(25)
            looks = stage.screen.looks()
        } while !settled(looks, since: start, before: before) && speedClock() - start < 20_000
        stage.screen.end()
        // Work put off to a moment later blocks the app just the same, so versions are compared by `wait`.
        let stall = stalls.end()
        var result: [String: Any] = ["what": what, "held": held, "stall": stall, "wait": max(held, stall)]
        result["every"] = looks.count > 1 ? (looks[looks.count - 1].at - looks[0].at) / Double(looks.count - 1) : 0
        let after = looks.filter { $0.at > start }
        if let first = after.first(where: { $0.hash != before?.hash && $0.ink >= SpeedScreen.inked }) {
            result["first"] = first.at - start
        }
        if let last = after.last, last.ink >= SpeedScreen.inked, last.hash != before?.hash {
            let changed = after.last { $0.hash != last.hash }?.at ?? 0
            if let done = after.first(where: { $0.at > changed }) { result["done"] = done.at - start }
        }
        return result
    }

    private static func settled(_ looks: [SpeedScreen.Look], since start: Double, before: SpeedScreen.Look?) -> Bool {
        // No pictures at all: wait a fixed time, the other numbers still hold.
        guard let last = looks.last else { return speedClock() - start > 1500 }
        let changed = looks.last { $0.hash != last.hash }?.at ?? start
        // A page that is empty, or still the old one, may be on its way; give it longer.
        let arrived = last.ink >= SpeedScreen.inked && last.hash != before?.hash
        return last.at - max(changed, start) > (arrived ? 500 : 3000)
    }

    // MARK: Opening

    /// The way a file dropped on the icon goes, so everything the app does around it counts.
    private static func open(_ url: URL) {
        (NSApp.delegate as? Application)?.application(NSApp, open: [url])
    }

    private static func opening(_ url: URL, on stage: Stage) async {
        let kind = environment["DDREADER_SPEED_KIND"] ?? "cold"
        var line = await measure("open", on: stage) { open(url) }
        line["kind"] = kind
        line["ok"] = stage.reader.currentURL?.lastPathComponent == url.lastPathComponent
        write(line)
        guard let other = environment["DDREADER_SPEED_OTHER"] else { return await pause(1500) }
        for _ in 0..<(Int(environment["DDREADER_SPEED_TIMES"] ?? "") ?? 0) {
            await pause(600)
            _ = await measure("other", on: stage) { open(URL(fileURLWithPath: other)) }
            await pause(600)
            var line = await measure("open", on: stage) { open(url) }
            line["kind"] = "warm"
            line["ok"] = stage.reader.currentURL?.lastPathComponent == url.lastPathComponent
            write(line)
        }
        // The library reads a new file and draws its cover after a moment.
        await pause(1500)
    }

    /// The steps of opening one by one, without a window, in the order in which the app takes them.
    private static func parts(of url: URL) async {
        await pause(1500)
        for kind in ["cold", "warm", "warm"] {
            var opened: PDFDocument?
            var again: PDFDocument?
            func timed(_ what: String, _ work: () -> Void) {
                let start = speedClock()
                autoreleasepool { work() }
                write(["what": "part:" + what, "kind": kind, "held": speedClock() - start])
            }
            timed("1 open the PDF") { opened = PDFDocument(url: url) }
            guard let document = opened else { return write(["what": "parts", "error": "unreadable"]) }
            timed("2 form fields") {
                if FormDocumentDelegate.attach(to: document) != nil { _ = FormFilling.values(of: document) }
            }
            timed("3 first page") { _ = document.pageCount; _ = document.page(at: 0) }
            timed("4 fingerprint") { _ = try? ReadingHistory.fingerprint(of: url) }
            timed("5 open it again") { again = PDFDocument(url: url) }
            timed("6 text of page 1, both copies") {
                _ = document.page(at: 0)?.string
                _ = again?.page(at: 0)?.numberOfCharacters
            }
            timed("7 table of contents") { _ = ChapterMatcher.entries(in: document) }
            timed("8 table of contents again") { _ = ChapterMatcher.entries(in: document) }
            timed("9 language of the book") { _ = LanguageDetector.document(document) }
            await pause(300)
        }
    }

    // MARK: Turning pages

    private static func turning(_ url: URL, on stage: Stage) async {
        _ = await measure("open", on: stage) { open(url) }
        await pause(1500)
        guard let count = stage.reader.view.document?.pageCount, count > 3 else { return }
        await jumps(count: count, times: 12, name: "jump", on: stage)
        stage.reader.jump("\(count / 2)")
        await pause(800)
        for _ in 0..<min(10, count / 2 - 1) {
            var line = await measure("next", on: stage) { stage.reader.view.goToNextPage(nil) }
            line["kind"] = "warm"
            write(line)
        }
        await scrolling("scroll", on: stage)
        guard stage.reader.view.document?.outlineRoot?.numberOfChildren ?? 0 > 0, let workspace = stage.workspace else { return }
        // The same with the table of contents beside the page, which follows along.
        var line = await measure("show contents", on: stage) { workspace.toggleOutline() }
        line["kind"] = "warm"
        write(line)
        await pause(500)
        await jumps(count: count, times: 6, name: "jump, contents open", on: stage)
        await scrolling("scroll, contents open", on: stage)
    }

    private static func jumps(count: Int, times: Int, name: String, on stage: Stage) async {
        var random = SpeedRandom(seed: 7)
        var last = 0
        for _ in 0..<times {
            var page = 0
            repeat { page = Int(random.next() % UInt64(count)) + 1 } while abs(page - last) < 2
            last = page
            var line = await measure(name, on: stage) { stage.reader.jump("\(page)") }
            line["kind"] = "warm"
            line["ok"] = stage.reader.pageNumber == page || page > count - 2
            write(line)
            await pause(150)
        }
    }

    /// Four seconds of steady scrolling, about three pages a second. It moves the page from code, so it
    /// shows whether the app keeps up, not how a trackpad feels.
    private static func scrolling(_ name: String, on stage: Stage) async {
        guard let document = stage.reader.view.document, let first = document.page(at: 0),
              let clip = stage.reader.view.documentView?.enclosingScrollView?.contentView else { return }
        stage.reader.jump("\(max(1, document.pageCount / 5))")
        await pause(1000)
        let speed = Double(first.bounds(for: .cropBox).height * stage.reader.view.scaleFactor) * 3
        let frames = SpeedFrames(clip: clip, speed: speed)
        stage.screen.begin()
        frames.begin(on: stage.reader.view)
        await pause(4000)
        frames.end()
        stage.screen.end()
        let looks = stage.screen.looks()
        let gaps = frames.gaps
        guard gaps.count > 10 else { return write(["what": name, "kind": "warm", "error": "no frames"]) }
        let usual = gaps.sorted()[gaps.count / 2]
        let late = gaps.filter { $0 > usual * 1.5 }.count
        var line: [String: Any] = ["what": name, "kind": "warm", "frame": usual, "longest": gaps.max() ?? 0,
                                   "work": frames.work.max() ?? 0, "late": Double(late) * 100 / Double(gaps.count)]
        if !looks.isEmpty {
            line["blank"] = Double(looks.filter { $0.ink < SpeedScreen.inked }.count) * 100 / Double(looks.count)
        }
        write(line)
        await pause(1200)
    }

    // MARK: Looking up

    private static func lookingUp(_ url: URL, on stage: Stage) async {
        _ = await measure("open", on: stage) { open(url) }
        await pause(2000)
        guard let document = stage.reader.view.document, let panel = stage.workspace?.panel else { return }
        var isFirst = true
        for (place, index) in [("front", 3), ("middle", document.pageCount / 2), ("end", document.pageCount * 9 / 10)] {
            // Not every page has enough words, such as one with a figure.
            var words: [(NSRange, PDFPage)] = []
            for step in 0..<8 where words.count < 5 {
                guard let page = document.page(at: min(index + step, document.pageCount - 1)) else { continue }
                words = targets(on: page).map { ($0, page) }
            }
            for (range, page) in words {
                guard let box = page.selection(for: range)?.bounds(for: page), !box.isEmpty else { continue }
                let view = stage.reader.view
                view.go(to: box.insetBy(dx: 0, dy: -200), on: page)
                await pause(350)
                let point = view.convert(CGPoint(x: box.midX, y: box.midY), from: page)
                guard view.bounds.insetBy(dx: 10, dy: 70).contains(point) else { continue }

                let stalls = SpeedStalls()
                let start = speedClock()
                stage.reader.preview(at: point)
                let held = speedClock() - start
                func answered() -> Bool { !panel.lead.content.gloss.isEmpty || !panel.lead.content.translation.isEmpty }
                while !answered(), speedClock() - start < 4000 { await pause(1) }
                let done = speedClock() - start
                var line: [String: Any] = ["what": "lookup", "kind": isFirst ? "first" : "warm", "place": place, "held": held,
                                           "word": stage.reader.previewResult?.query ?? "", "ok": answered()]
                if answered() { line["done"] = done }
                // The word goes into the word book and to the disk within a second.
                stalls.begin()
                await pause(1300)
                let stall = stalls.end()
                line["stall"] = stall
                line["wait"] = max(held, stall)
                write(line)
                isFirst = false
                stage.reader.clearQuery()
                await pause(200)
            }
        }
        guard environment["DDREADER_SPEED_KIND"] == "3000 words" else { return }
        // Since 1.8.0 the whole word book is written 20 seconds after the last word.
        let file = VocabularyStore.defaultStorageURL().path
        func written() -> Date? { (try? FileManager.default.attributesOfItem(atPath: file))?[.modificationDate] as? Date }
        let before = written()
        let stalls = SpeedStalls()
        stalls.begin()
        await pause(23_000)
        write(["what": "word book, later", "kind": "warm", "stall": stalls.end(), "written": written() != before])
    }

    /// Ordinary long words, spread over the page.
    private static func targets(on page: PDFPage) -> [NSRange] {
        guard let text = page.string, let regex = try? NSRegularExpression(pattern: "(?<![A-Za-z-])[a-z]{6,12}(?![A-Za-z-])") else { return [] }
        let found = regex.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length)).map(\.range)
        guard found.count >= 30 else { return [] }
        return (0..<5).map { found[found.count * (2 * $0 + 1) / 10] }
    }

    /// Three thousand looked-up words, as after a year of reading.
    private static func seed() {
        let store = VocabularyStore(storageURL: VocabularyStore.defaultStorageURL(), debounceInterval: 60)
        var random = SpeedRandom(seed: 11)
        let letters = Array("abcdefghijklmnoprstuvwy")
        for index in 0..<3000 {
            let word = String((0..<8).map { _ in letters[Int(random.next() % UInt64(letters.count))] })
            let sentence = "The \(word) was measured again in the second part of the study, and the difference stayed small."
            _ = store.record(term: word, definition: String(repeating: "n. a made-up meaning of the word; ", count: 12), source: "Speed trial",
                             context: WordContext(documentFingerprint: "speed-\(index % 40)", bookTitle: "Book \(index % 40)",
                                                  pageIndex: index % 300, pageLabel: nil, sentence: sentence, surface: word, lookedUpAt: Date()))
        }
        store.flush()
    }
}

/// Milliseconds on a clock that never jumps.
func speedClock() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000 }

/// The same numbers on every Mac and every run.
struct SpeedRandom: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Pictures of the app's own window, taken one after another away from the main thread. Only the
/// middle of the page is looked at, never kept or written anywhere.
///
/// An app may look at its own windows without the screen recording permission. If macOS says no all the
/// same, there are no pictures and the times that need them are left out.
final class SpeedScreen: @unchecked Sendable {
    struct Look: Sendable {
        let at: Double
        let hash: UInt64
        /// The share of dark points: 0 on an empty page.
        let ink: Double
    }

    static let inked = 0.002

    private typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
    private let capture: Capture?
    private let window: UInt32
    private let lock = NSLock()
    private var running = false
    private var taken: [Look] = []

    init(window: UInt32) {
        self.window = window
        // Swift hides this call since macOS 15; ScreenCaptureKit always asks for the permission.
        let everywhere = UnsafeMutableRawPointer(bitPattern: -2)
        capture = dlsym(everywhere, "CGWindowListCreateImage").map { unsafeBitCast($0, to: Capture.self) }
    }

    func look() -> Look? {
        autoreleasepool {
            // This window alone (8), without its shadow (1), one point to a pixel (16).
            guard let image = capture?(.null, 8, window, 1 | 16)?.takeRetainedValue(),
                  let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return nil }
            let at = speedClock()
            let step = image.bitsPerPixel / 8, row = image.bytesPerRow
            guard step >= 4, CFDataGetLength(data) >= row * image.height else { return nil }
            var hash: UInt64 = 0xCBF2_9CE4_8422_2325
            var dark = 0, all = 0
            for y in (image.height / 5)..<(image.height * 17 / 20) {
                for x in stride(from: image.width / 5, to: image.width * 4 / 5, by: 2) {
                    let point = bytes + y * row + x * step
                    let (a, b, c) = (point[0], point[1], point[2])
                    hash = (hash ^ (UInt64(a) | UInt64(b) << 8 | UInt64(c) << 16)) &* 0x100_0000_01B3
                    if max(a, b, c) < 150 { dark += 1 }
                    all += 1
                }
            }
            return Look(at: at, hash: hash, ink: all > 0 ? Double(dark) / Double(all) : 0)
        }
    }

    func begin() {
        lock.withLock {
            taken = []
            running = true
        }
        let thread = Thread { [self] in
            while lock.withLock({ running }) {
                if let look = self.look() { lock.withLock { taken.append(look) } }
                usleep(3000)
            }
        }
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func looks() -> [Look] { lock.withLock { taken } }
    func end() { lock.withLock { running = false } }
}

/// Asks the main thread again and again for a sign of life and keeps the longest wait.
final class SpeedStalls: @unchecked Sendable {
    private let lock = NSLock()
    private var running = false
    private var longest = 0.0

    func begin() {
        lock.withLock { running = true }
        let thread = Thread { [self] in
            let answer = DispatchSemaphore(value: 0)
            while lock.withLock({ running }) {
                let asked = speedClock()
                DispatchQueue.main.async { answer.signal() }
                answer.wait()
                let waited = speedClock() - asked
                lock.withLock { longest = max(longest, waited) }
                usleep(2000)
            }
        }
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func end() -> Double {
        lock.withLock {
            running = false
            return longest
        }
    }
}

/// Moves the page a little with every frame of the screen and notes how far apart the frames came.
@MainActor
final class SpeedFrames: NSObject {
    private let clip: NSClipView
    private let speed: Double
    private var link: CADisplayLink?
    private var last: Double?
    private(set) var gaps: [Double] = []
    private(set) var work: [Double] = []

    init(clip: NSClipView, speed: Double) {
        self.clip = clip
        self.speed = speed
    }

    func begin(on view: NSView) {
        let link = view.displayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func end() {
        link?.invalidate()
        link = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        let now = speedClock()
        defer { last = now }
        guard let last else { return }
        gaps.append(now - last)
        let distance = min(now - last, 100) / 1000 * speed
        var origin = clip.bounds.origin
        origin.y += clip.documentView?.isFlipped == true ? distance : -distance
        clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: origin, size: clip.bounds.size)).origin)
        clip.enclosingScrollView?.reflectScrolledClipView(clip)
        work.append(speedClock() - now)
    }
}
