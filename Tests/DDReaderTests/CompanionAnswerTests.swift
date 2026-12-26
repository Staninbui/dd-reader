import AppKit
import PDFKit
import Testing
@testable import DDReader

/// Her answers wait for the reader; what she says on her own goes by itself.
@MainActor
@Suite(.exclusive)
struct CompanionAnswerTests {
    // MARK: The balloon

    @MainActor
    private final class Balloon {
        let bubble = CompanionBubble()
        let parent: NSWindow
        var time = Date(timeIntervalSinceReferenceDate: 0)
        var read = 0

        init() {
            _ = NSApplication.shared
            let screen = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1200, height: 800)
            parent = NSWindow(contentRect: CGRect(x: screen.midX, y: screen.midY, width: 208, height: 312),
                              styleMask: [.borderless], backing: .buffered, defer: false)
            parent.isReleasedWhenClosed = false
            bubble.now = { [unowned self] in time }
            bubble.onRead = { [unowned self] in read += 1 }
        }

        func pass(_ seconds: TimeInterval) {
            bubble.tick()
            time += seconds
            bubble.tick()
        }

        func close() {
            bubble.hide()
            parent.close()
        }
    }

    private static let long = String(repeating: "这一段讲的是注意力怎么分配。", count: 12)

    @Test func anAnswerStaysUntilItIsClicked() {
        let up = Balloon()
        defer { up.close() }
        // Longer than her voice needs, and than the longest line ever stayed.
        up.bubble.say(Self.long, parent: up.parent, typing: false, duration: 40, stays: true)
        up.pass(3600)
        #expect(up.bubble.stays && up.bubble.currentLine == Self.long)
        #expect(!up.bubble.isTicking, "nothing is left to count while it waits")
        up.bubble.clicked()
        #expect(!up.bubble.isBusy && !up.bubble.stays && up.read == 1)
    }

    @Test func whatSheSaysOnHerOwnGoesByItself() {
        let up = Balloon()
        defer { up.close() }
        up.bubble.say("看了这么久，歇一会儿吧。", parent: up.parent, typing: false)
        up.pass(CompanionBubble.readingTime(for: Self.long) + 1)
        #expect(!up.bubble.isBusy && up.read == 0)
    }

    /// The first click only shows the rest of a line that is still being typed.
    @Test func aClickWhileItIsTypedShowsItWhole() {
        let up = Balloon()
        defer { up.close() }
        up.bubble.say(Self.long, parent: up.parent, stays: true)
        up.bubble.clicked()
        #expect(up.bubble.stays && up.read == 0)
        up.pass(3600)
        up.bubble.clicked()
        #expect(!up.bubble.isBusy && up.read == 1)
    }

    @Test func understoodLetsItGo() {
        let up = Balloon()
        defer { up.close() }
        up.bubble.say(Self.long, parent: up.parent, typing: false, extras: .init(verdict: true), stays: true)
        up.pass(3600)
        // Taking back a note is no reason to close it.
        up.bubble.show(.init(notes: [.init(text: "已撤销，没有记", canUndo: false)], verdict: true))
        up.pass(3600)
        #expect(up.bubble.stays)
        up.bubble.show(.init(notes: [.init(text: "记下了：懂了")]), leaving: true)
        #expect(up.bubble.isBusy && !up.bubble.stays && up.bubble.isTicking)
        up.pass(CompanionBubble.extrasTime - 1)
        #expect(up.bubble.isBusy, "time to take the note back")
        up.pass(2)
        #expect(!up.bubble.isBusy)
    }

    @Test func theNextQuestionTakesItsPlace() {
        let up = Balloon()
        defer { up.close() }
        up.bubble.say(Self.long, parent: up.parent, typing: false, stays: true)
        up.bubble.think(parent: up.parent)
        #expect(!up.bubble.stays)
        up.bubble.stream("新的回答", parent: up.parent)
        up.bubble.say("新的回答。", parent: up.parent, typing: false, stays: true)
        up.pass(3600)
        #expect(up.bubble.currentLine == "新的回答。" && up.read == 0)
        up.bubble.ask(parent: up.parent)
        #expect(!up.bubble.stays)
        up.bubble.hide()
        #expect(up.read == 0, "the box was closed, not an answer")
    }

    // MARK: The page and the keyboard

    @MainActor
    private final class Rig {
        let host: NSWindow
        let view = PDFView()
        let panel: Live2DPanelController
        private let defaults: UserDefaults
        private let suite = "DD-answer-\(UUID().uuidString)"

        init() throws {
            _ = NSApplication.shared
            host = NSWindow(contentRect: CGRect(x: 40, y: 40, width: 900, height: 600),
                            styleMask: [.borderless], backing: .buffered, defer: false)
            host.isReleasedWhenClosed = false
            defaults = try #require(UserDefaults(suiteName: suite))
            defaults.set(CompanionVoiceMode.off.rawValue, forKey: "live2d.voice")
            defaults.set(CompanionInitiative.Frequency.off.rawValue, forKey: "live2d.initiative")
            let nowhere = FileManager.default.temporaryDirectory.appendingPathComponent("DD-none-\(UUID().uuidString)")
            // No model is set, so she says at once, and without the network, how to set one.
            panel = Live2DPanelController(library: Live2DLibrary(root: nowhere), pixels: PixelLibrary(root: nowhere), host: host,
                                          pdfView: view, defaults: defaults,
                                          aiSettings: AISettingsStore(storageURL: nowhere.appendingPathComponent("ai.json")),
                                          memory: UserMemoryStore(storageURL: nowhere.appendingPathComponent("memory.json")))
            panel.glides = false
            host.orderFront(nil)
            panel.showWindow(nil)
        }

        func close() {
            panel.hide()
            host.close()
            defaults.removePersistentDomain(forName: suite)
        }
    }

    @Test func turningThePageKeepsTheAnswerAndAnotherBookTakesItAway() throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.panel.send("这一页在讲什么？")
        #expect(rig.panel.bubble.stays)
        NotificationCenter.default.post(name: .PDFViewPageChanged, object: rig.view)
        #expect(rig.panel.bubble.stays)
        NotificationCenter.default.post(name: .PDFViewDocumentChanged, object: rig.view)
        #expect(!rig.panel.bubble.isBusy)
    }

    @Test func aConfirmationNeedsNoClick() throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.panel.send("记住我喜欢短一点的回答")
        #expect(rig.panel.bubble.isBusy && !rig.panel.bubble.stays)
        #expect(!rig.panel.closeAnswer())
    }

    @Test func escapeOnThePagePutsTheAnswerAway() throws {
        let rig = try Rig()
        defer { rig.close() }
        let window = ReadingWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled],
                                   backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.closeAnswer = { rig.panel.closeAnswer() }
        func escape() throws {
            window.sendEvent(try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                isARepeat: false, keyCode: 53)))
        }
        rig.panel.send("这一页在讲什么？")
        // While something is being typed, Esc belongs to that.
        let text = NSTextView(frame: CGRect(x: 0, y: 0, width: 100, height: 40))
        window.contentView?.addSubview(text)
        window.makeFirstResponder(text)
        try escape()
        #expect(rig.panel.bubble.stays)
        window.makeFirstResponder(nil)
        try escape()
        #expect(!rig.panel.bubble.isBusy)
    }
}
