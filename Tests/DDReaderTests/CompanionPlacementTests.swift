import AppKit
import PDFKit
import Testing
@testable import ColumnSamples
@testable import DDReader

/// She keeps off the page bar and the lookup card, and goes back to where the reader put her.
struct CompanionPlacementTests {
    private let area = CGRect(x: 0, y: 0, width: 740, height: 800)
    /// DD助手 is open: the page is 740 wide, and she covers the right end of the bar.
    private let home = CGRect(x: 508, y: 30, width: 192, height: 208)
    private let bar = CGRect(x: 180, y: 14, width: 380, height: 32)

    private func moved(_ rect: CGRect, _ by: CGVector) -> CGRect { rect.offsetBy(dx: by.dx, dy: by.dy) }

    @Test func withNothingInTheWaySheStaysWhereSheWasPut() {
        #expect(CompanionPlacement.offset(parts: [home], obstacles: [], area: area) == .zero)
        let far = CGRect(x: 20, y: 500, width: 360, height: 200)
        #expect(CompanionPlacement.offset(parts: [home], obstacles: [far], area: area) == .zero)
        // Even when the reader put her half outside the window.
        let outside = CGRect(x: 700, y: -60, width: 192, height: 208)
        #expect(CompanionPlacement.offset(parts: [outside], obstacles: [far], area: area) == .zero)
    }

    @Test func sheStepsOffTheBarByTheShortestWay() {
        let step = CompanionPlacement.offset(parts: [home], obstacles: [bar], area: area)
        #expect(step == CGVector(dx: 0, dy: bar.maxY + CompanionPlacement.gap - home.minY))
        #expect(!moved(home, step).intersects(bar))
    }

    @Test func sheClearsTheCardAndTheBarTogether() {
        let card = CGRect(x: 300, y: 150, width: 360, height: 190)
        let step = CompanionPlacement.offset(parts: [home], obstacles: [card, bar], area: area)
        let now = moved(home, step)
        #expect(step != .zero)
        #expect(!now.intersects(card) && !now.intersects(bar))
        #expect(area.contains(now))
    }

    @Test func herBalloonCountsToo() {
        let balloon = CGRect(x: 300, y: 230, width: 260, height: 70)
        let card = CGRect(x: 200, y: 260, width: 360, height: 180)
        #expect(!home.intersects(card))
        let step = CompanionPlacement.offset(parts: [home, balloon], obstacles: [card, bar], area: area)
        #expect(!moved(balloon, step).intersects(card))
        #expect(!moved(home, step).intersects(card) && !moved(home, step).intersects(bar))
    }

    @Test func onceAsideSheDoesNotKeepMoving() {
        let card = CGRect(x: 300, y: 150, width: 360, height: 190)
        let step = CompanionPlacement.offset(parts: [home], obstacles: [card, bar], area: area)
        // The page scrolls a little and the card with it: where she stands is still free.
        let scrolled = card.offsetBy(dx: 0, dy: -6)
        if !moved(home, step).intersects(scrolled) {
            #expect(CompanionPlacement.offset(parts: [home], obstacles: [scrolled, bar], area: area, current: step) == step)
        }
        // Her own place is free again.
        let gone = card.offsetBy(dx: 0, dy: 400)
        #expect(CompanionPlacement.offset(parts: [home], obstacles: [gone], area: area, current: step) == .zero)
    }

    @Test func withoutRoomTheCardComesFirst() {
        // A window so small that nothing is free of both: the card counts more than the bar.
        let small = CGRect(x: 0, y: 0, width: 400, height: 460)
        let her = CGRect(x: 190, y: 30, width: 192, height: 208)
        let card = CGRect(x: 8, y: 240, width: 384, height: 212)
        let wide = CGRect(x: 8, y: 14, width: 384, height: 32)
        let step = CompanionPlacement.offset(parts: [her], obstacles: [card.offsetBy(dx: 0, dy: -20), wide], area: small)
        #expect(!moved(her, step).intersects(card.offsetBy(dx: 0, dy: -20)))
        // Nothing helps at all: she stays.
        #expect(CompanionPlacement.offset(parts: [her], obstacles: [small], area: small, screen: small) == .zero)
    }

    /// 700 wide, with a long line in her balloon: both together fit nowhere beside the card.
    @Test func whenHerBalloonIsTooTallSheClearsTheCardAlone() {
        let window = CGRect(x: 100, y: 60, width: 700, height: 820), screen = CGRect(x: 0, y: 0, width: 1470, height: 920)
        let her = CGRect(x: 568, y: 84, width: 208, height: 312)
        let balloon = CGRect(x: 400, y: 350, width: 240, height: 420)
        let card = CGRect(x: 300, y: 220, width: 360, height: 200), wide = CGRect(x: 260, y: 74, width: 380, height: 32)
        let step = CompanionPlacement.offset(parts: [her, balloon], obstacles: [card, wide], area: window, screen: screen)
        let now = moved(her, step)
        #expect(!now.intersects(card) && !now.intersects(wide) && window.contains(now))
        // The balloon then finds a place of its own.
        let tip = CGPoint(x: now.minX + 60, y: now.maxY - 40)
        let placed = CompanionBubble.placed(balloon.size, tip: tip, screen: screen, avoiding: [card, wide], keeping: nil)
        #expect(!placed.frame.intersects(card) && screen.contains(placed.frame))
    }

    /// 520 wide, with a long answer in the card: no room for her beside, above or below it.
    @Test func withNoRoomInTheWindowSheStepsOutOfIt() {
        let window = CGRect(x: 100, y: 60, width: 520, height: 820), screen = CGRect(x: 0, y: 0, width: 1470, height: 920)
        let her = CGRect(x: 300, y: 300, width: 208, height: 312)
        let card = CGRect(x: 180, y: 200, width: 360, height: 470), wide = CGRect(x: 170, y: 74, width: 380, height: 32)
        let step = CompanionPlacement.offset(parts: [her], obstacles: [card, wide], area: window, screen: screen)
        let now = moved(her, step)
        #expect(!now.intersects(card) && screen.contains(now))
        // The answer closes: there is room again, and she is back at her own place.
        let small = CGRect(x: 180, y: 650, width: 360, height: 90)
        #expect(CompanionPlacement.offset(parts: [her], obstacles: [small, wide], area: window, screen: screen, current: step) == .zero)
    }

    /// 700 wide, at the place she has from the start: the page bar reaches under her feet, so her own
    /// place is never free. She stayed where the card had sent her.
    @Test func sheGoesBackAsFarAsTheBarLetsHer() {
        let window = CGRect(x: 100, y: 60, width: 700, height: 820), screen = CGRect(x: 0, y: 0, width: 1470, height: 920)
        let her = CGRect(x: 568, y: 84, width: 208, height: 312)
        let wide = CGRect(x: 260, y: 74, width: 380, height: 32), card = CGRect(x: 420, y: 160, width: 360, height: 200)
        func move(_ now: CGVector, _ blocks: [CGRect], freer: Bool) -> CompanionPlacement.Move {
            CompanionPlacement.move(parts: [her], obstacles: blocks, area: window, screen: screen, now: now, freer: freer)
        }
        let home = CompanionPlacement.offset(parts: [her], obstacles: [wide], area: window, screen: screen)
        #expect(home != .zero && move(.zero, [wide], freer: false) == .now(home))
        #expect(move(home, [wide], freer: false) == .stay)
        guard case .now(let aside) = move(home, [card, wide], freer: false) else { Issue.record("the card is on her"); return }
        #expect(!moved(her, aside).intersects(card) && !moved(her, aside).intersects(wide))
        #expect(move(aside, [card, wide], freer: false) == .stay)
        // The card closes, or goes and the bar with it.
        #expect(move(aside, [wide], freer: true) == .later(home))
        #expect(move(aside, [], freer: true) == .later(.zero))
        // Scrolled by a line, the card leaves a place that is a little nearer: not worth the walk.
        let bit = CGVector(dx: home.dx, dy: home.dy + 12)
        #expect(move(bit, [wide], freer: false) == .stay)
        #expect(move(bit, [wide], freer: true) == .later(home))
        #expect(move(CGVector(dx: 0, dy: 12), [], freer: false) == .later(.zero))
    }

    /// Outside the window she comes in again as soon as there is room, also when that is further.
    @Test func sheComesBackIntoTheWindow() {
        let window = CGRect(x: 100, y: 60, width: 520, height: 820), screen = CGRect(x: 0, y: 0, width: 1470, height: 920)
        let her = CGRect(x: 404, y: 84, width: 192, height: 288)
        let wide = CGRect(x: 170, y: 74, width: 380, height: 32)
        let out = CGVector(dx: window.maxX + 8 - her.minX, dy: 0)
        let home = CompanionPlacement.offset(parts: [her], obstacles: [wide], area: window, screen: screen)
        #expect(CompanionPlacement.move(parts: [her], obstacles: [wide], area: window, screen: screen, now: out, freer: false) == .later(home))
        #expect(window.contains(moved(her, home)))
    }

    /// Any window, place, card and balloon: she and the balloon come to rest, off the card and on
    /// the screen, while it opens, is scrolled and closes. Then she is as near to her place as before.
    @Test func sheAlwaysComesToRest() {
        var seed: UInt64 = 7
        func pick(_ range: ClosedRange<Int>) -> CGFloat {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return CGFloat(range.lowerBound + Int((seed >> 33) % UInt64(range.count)))
        }
        let screen = CGRect(x: 0, y: 0, width: 1470, height: 920)
        var notBack = 0
        for round in 0..<1500 {
            let width: CGFloat = [520, 600, 700, 1000, 1300][round % 5], height: CGFloat = [372, 600, 820][round % 3]
            let window = CGRect(x: pick(0...Int(1470 - width)), y: pick(0...Int(920 - height)), width: width, height: height)
            let tall: CGFloat = [110, 208, 312][(round / 15) % 3], broad = (tall * 2 / 3).rounded()
            let her = round % 2 == 0
                ? CGRect(x: window.maxX - 24 - broad, y: window.minY + 24, width: broad, height: tall)
                : CGRect(x: window.minX + pick(0...Int(width - broad)), y: window.minY + pick(0...Int(height - tall)), width: broad, height: tall)
            let size = CGSize(width: pick(120...260), height: pick(60...420))
            let wide = CGRect(x: window.midX - 190, y: window.minY + 14, width: 380, height: 32)
            var card = CGRect(x: window.minX + pick(8...Int(width - 368)), y: 0, width: 360, height: pick(90...min(480, Int(height) - 20)))
            card.origin.y = window.minY + pick(8...Int(height - card.height - 8))

            var aside = CGVector.zero, asideFor = 0, blocks = [wide]
            func place(_ keeping: ComicBubbleView.Tail?) -> (frame: CGRect, tail: ComicBubbleView.Tail) {
                let now = moved(her, aside)
                return CompanionBubble.placed(size, tip: CGPoint(x: now.minX + now.width * 0.36, y: now.minY + now.height * 0.86),
                                              screen: screen, avoiding: blocks, keeping: keeping)
            }
            var balloon = place(nil)
            // What the panel does, until nothing moves any more.
            func rest(settling start: Bool = false) -> Bool {
                var settling = start
                for _ in 0..<40 {
                    let parts = [her, balloon.frame.offsetBy(dx: -aside.dx, dy: -aside.dy)]
                    let freer = blocks.count < asideFor, before = aside
                    if settling {
                        aside = CompanionPlacement.offset(parts: parts, obstacles: blocks, area: window, screen: screen)
                    } else {
                        switch CompanionPlacement.move(parts: parts, obstacles: blocks, area: window, screen: screen, now: aside, freer: freer) {
                        case .stay: break
                        case .now(let next): aside = next
                        case .later: settling = true; continue
                        }
                    }
                    asideFor = blocks.count
                    let old = balloon.frame.offsetBy(dx: aside.dx - before.dx, dy: aside.dy - before.dy)
                    balloon = place(freer || (settling && aside == .zero) ? nil : balloon.tail)
                    if aside == before, CompanionBubble.isSame(old, balloon.frame) { return true }
                    settling = false
                }
                return false
            }
            #expect(rest(settling: true))
            let home = aside
            for step in 0..<4 {
                if step > 0 { card.origin.y += round % 4 < 2 ? 14 : -14 }
                blocks = [card, wide]
                #expect(rest(), "round \(round) does not come to rest")
                #expect(!moved(her, aside).intersects(card) && !balloon.frame.intersects(card), "round \(round) covers the card")
                #expect(screen.union(her).contains(moved(her, aside)), "round \(round) leaves the screen")
            }
            blocks = [wide]
            #expect(rest())
            if hypot(aside.dx, aside.dy) > hypot(home.dx, home.dy) + 0.5 { notBack += 1 }
        }
        // A balloon as tall as the window can find her own place too narrow the second time.
        #expect(notBack < 15)
    }

    /// She walked up to two points short of her place in both directions and stood there for good.
    @Test func herWalkAlwaysArrives() {
        let rounding: [FloatingPointRoundingRule] = [.down, .up, .toNearestOrAwayFromZero]
        for rule in rounding {
            for x in stride(from: -40, through: 40, by: 1) {
                for y in stride(from: -40, through: 40, by: 1) {
                    let to = CGPoint(x: CGFloat(x), y: CGFloat(y))
                    var at = CGPoint.zero, steps = 0
                    while let next = CompanionPlacement.step(from: at, to: to), steps < 100 {
                        // What the window makes of it.
                        at = CGPoint(x: next.x.rounded(rule), y: next.y.rounded(rule))
                        steps += 1
                    }
                    #expect(steps < 20 && abs(at.x - to.x) < 3 && abs(at.y - to.y) < 3)
                }
            }
        }
        #expect(CompanionPlacement.step(from: .zero, to: CGPoint(x: 2, y: 2)) == nil)
        #expect(CompanionPlacement.step(from: .zero, to: CGPoint(x: -300, y: 3)) == CGPoint(x: -105, y: 2))
    }

    @Test func theBalloonTakesTheFreeSide() {
        let screen = CGRect(x: 0, y: 0, width: 1400, height: 900)
        let tip = CGPoint(x: 700, y: 300)
        let size = CGSize(width: 260, height: 80)
        let left = CompanionBubble.placed(size, tip: tip, screen: screen, avoiding: [], keeping: nil)
        #expect(left.tail == .right && left.frame.maxX == tip.x + 4 && left.frame.minY == tip.y - 2)
        let card = CGRect(x: 380, y: 280, width: 360, height: 200)
        let right = CompanionBubble.placed(size, tip: tip, screen: screen, avoiding: [card.offsetBy(dx: -60, dy: 0)], keeping: nil)
        #expect(right.tail == .left && right.frame.minX == tip.x - 4)
        // Both sides taken: the usual one, higher up.
        let long = CGRect(x: 380, y: 280, width: 700, height: 200)
        let both = CompanionBubble.placed(size, tip: tip, screen: screen, avoiding: [long], keeping: nil)
        #expect(both.tail == .right && both.frame.minY == long.maxY + CompanionPlacement.gap)
        // No room above: lower down. Nowhere at all: where it always is.
        let tall = CGRect(x: 380, y: 280, width: 700, height: 600)
        #expect(CompanionBubble.placed(size, tip: tip, screen: screen, avoiding: [tall], keeping: nil).frame.maxY == tall.minY - CompanionPlacement.gap)
        #expect(CompanionBubble.placed(size, tip: tip, screen: screen, avoiding: [screen], keeping: nil).frame == left.frame)
        // While it is up it does not change sides as long as its own is free.
        #expect(CompanionBubble.placed(size, tip: tip, screen: screen, avoiding: [], keeping: .left).tail == .left)
        // At the screen's edges there is only one side.
        #expect(CompanionBubble.placed(size, tip: CGPoint(x: 90, y: 300), screen: screen, avoiding: [], keeping: nil).tail == .left)
        #expect(CompanionBubble.placed(size, tip: CGPoint(x: 1300, y: 300), screen: screen, avoiding: [], keeping: .left).tail == .right)
        #expect(CompanionBubble.placed(size, tip: CGPoint(x: 700, y: 890), screen: screen, avoiding: [], keeping: nil).frame.maxY <= screen.maxY - 4)
    }
}

@MainActor
@Suite(.exclusive)
struct CompanionStandingAsideTests {
    @MainActor
    private final class Rig {
        let host: NSWindow
        let panel: Live2DPanelController
        let defaults: UserDefaults
        private let suite = "DD-companion-\(UUID().uuidString)"
        var obstacles: [CGRect] = []

        init() throws {
            _ = NSApplication.shared
            let screen = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1400, height: 900)
            host = NSWindow(contentRect: CGRect(x: screen.minX + 20, y: screen.minY + 20, width: 1000, height: 700),
                            styleMask: [.borderless], backing: .buffered, defer: false)
            host.isReleasedWhenClosed = false
            defaults = try #require(UserDefaults(suiteName: suite))
            let nowhere = FileManager.default.temporaryDirectory.appendingPathComponent("DD-none-\(UUID().uuidString)")
            panel = Live2DPanelController(library: Live2DLibrary(root: nowhere), pixels: PixelLibrary(root: nowhere), host: host,
                                          defaults: defaults)
            panel.obstacles = { [weak self] in self?.obstacles ?? [] }
            panel.glides = false
            host.orderFront(nil)
            panel.showWindow(nil)
        }

        var frame: CGRect { panel.window?.frame ?? .zero }

        func close() {
            panel.hide()
            host.close()
            defaults.removePersistentDomain(forName: suite)
        }
    }

    @Test func sheStandsAsideAndComesBack() throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.panel.keepClear(settling: true)
        let own = rig.frame
        #expect(own.maxX == rig.host.frame.maxX - 24 && own.minY == rig.host.frame.minY + 24)

        // The bar reaches under her feet.
        let bar = CGRect(x: own.minX - 200, y: own.minY - 10, width: 260, height: 32)
        rig.obstacles = [bar]
        rig.panel.keepClear(settling: true)
        #expect(!rig.panel.body.intersects(bar))
        #expect(rig.frame != own)

        rig.obstacles = []
        rig.panel.keepClear()
        #expect(rig.frame != own, "she waits a moment before she goes back")
        rig.panel.keepClear(settling: true)
        #expect(rig.frame == own)
    }

    /// Her own place stays taken by the page bar, as in a narrow window.
    @Test func withTheBarAtHerFeetSheStillComesBack() async throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.panel.keepClear(settling: true)
        let own = rig.frame
        let bar = CGRect(x: own.minX - 200, y: own.minY - 10, width: 260, height: 32)
        rig.obstacles = [bar]
        rig.panel.keepClear(settling: true)
        let home = rig.frame
        #expect(home != own && !home.intersects(bar))

        let card = home.insetBy(dx: 20, dy: 40)
        rig.obstacles = [card, bar]
        rig.panel.keepClear()
        let away = rig.frame
        #expect(!away.intersects(card) && !away.intersects(bar))

        rig.obstacles = [bar]
        rig.panel.keepClear()
        #expect(rig.frame == away, "she waits a moment before she goes back")
        // By herself.
        for _ in 0..<60 where rig.frame != home { try await Task.sleep(for: .milliseconds(50)) }
        #expect(rig.frame == home)
        rig.panel.keepClear()
        #expect(rig.frame == home)
    }

    @Test func aNarrowerWindowTakesHerAlong() throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.panel.keepClear(settling: true)
        rig.host.setFrame(CGRect(x: rig.host.frame.minX, y: rig.host.frame.minY, width: 520, height: 700), display: true)
        let window = rig.host.frame
        let bar = CGRect(x: window.midX - 190, y: window.minY + 14, width: 380, height: 32)
        rig.obstacles = [bar]
        rig.panel.keepClear(settling: true)
        let home = rig.frame
        #expect(window.contains(home) && !home.intersects(bar))
        let card = CGRect(x: window.minX + 80, y: window.minY + 100, width: 360, height: 180)
        rig.obstacles = [card, bar]
        rig.panel.keepClear()
        #expect(!rig.frame.intersects(card) && !rig.frame.intersects(bar))
        rig.obstacles = [bar]
        rig.panel.keepClear(settling: true)
        #expect(rig.frame == home)
        // Wide again: her own place is free.
        rig.host.setFrame(CGRect(x: window.minX, y: window.minY, width: 1000, height: 700), display: true)
        rig.obstacles = [CGRect(x: rig.host.frame.midX - 150, y: window.minY + 14, width: 300, height: 32)]
        rig.panel.keepClear(settling: true)
        #expect(rig.frame.maxX == rig.host.frame.maxX - 24 && rig.frame.minY == rig.host.frame.minY + 24)
    }

    @Test func standingAsideDoesNotBecomeHerPlace() throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.panel.keepClear(settling: true)
        let own = rig.frame
        rig.obstacles = [own]
        rig.panel.keepClear(settling: true)
        #expect(rig.frame != own)
        // The reader moves the whole window while she stands aside.
        rig.host.setFrameOrigin(CGPoint(x: rig.host.frame.minX + 15, y: rig.host.frame.minY + 10))
        rig.obstacles = []
        rig.panel.keepClear(settling: true)
        #expect(rig.frame == own.offsetBy(dx: 15, dy: 10))
        #expect(rig.defaults.object(forKey: "live2d.dock") == nil, "only the reader's hand sets her place")
    }

    @Test func aPlaceSheIsCarriedToIsKept() throws {
        let rig = try Rig()
        defer { rig.close() }
        rig.panel.keepClear(settling: true)
        let own = rig.frame
        rig.panel.carry(to: CGPoint(x: own.minX - 300, y: own.minY + 120))
        #expect(rig.frame == own.offsetBy(dx: -300, dy: 120))
        rig.obstacles = [rig.frame.insetBy(dx: 40, dy: 40)]
        rig.panel.keepClear(settling: true)
        rig.obstacles = []
        rig.panel.keepClear(settling: true)
        #expect(rig.frame == own.offsetBy(dx: -300, dy: 120))
    }

    @Test func thePageSaysWhatMustStayFree() throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("DD-floating-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let reader = Reader()
        let workspace = ReadingWorkspace(reader: reader, dictionary: DictionarySession(service: TestDictionary([:]), speaker: Speaker()))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1100, height: 800), styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = workspace
        let hud = ReaderHUD()
        workspace.installHUD(hud)
        let file = dir.appendingPathComponent("rows.pdf")
        try ColumnSample.rows.pdf().write(to: file)
        try reader.open(file)
        #expect(workspace.floating.isEmpty)

        hud.isHidden = false
        workspace.layoutHUD()
        #expect(workspace.floating == [workspace.convert(hud.frame, to: nil)])

        var told = 0
        workspace.onFloating = { told += 1 }
        let page = try #require(reader.view.currentPage)
        reader.view.currentSelection = page.selection(for: ((page.string ?? "") as NSString).range(of: "throughput"))
        reader.previewSelection()
        try #require(!workspace.card.isHidden)
        #expect(told > 0)
        #expect(workspace.floating == [workspace.convert(workspace.card.frame, to: nil), workspace.convert(hud.frame, to: nil)],
                "the card first: it counts more")

        // In the sidebar it covers nothing, and under the library nothing shows.
        workspace.togglePin()
        #expect(workspace.floating == [workspace.convert(hud.frame, to: nil)])
        workspace.isHidden = true
        #expect(workspace.floating.isEmpty)
    }
}
