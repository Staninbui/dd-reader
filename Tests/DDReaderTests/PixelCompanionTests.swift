import Testing
import Foundation
import CoreGraphics
import ImageIO
import AppKit
@testable import DDReader

struct PixelCompanionTests {
    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DD-Pixel-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    /// An RGBA image whose pixels are `colors[y][x]`, top row first.
    private func image(_ colors: [[UInt32]]) throws -> CGImage {
        let height = colors.count
        let width = colors[0].count
        var bytes: [UInt8] = []
        for row in colors {
            for color in row {
                bytes += [UInt8(color >> 24 & 0xff), UInt8(color >> 16 & 0xff), UInt8(color >> 8 & 0xff), UInt8(color & 0xff)]
            }
        }
        let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        return try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                    space: space,
                                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                    provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }

    private func png(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data as CFMutableData, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    /// The image's pixels as RGBA words, top row first.
    private func pixels(_ image: CGImage) throws -> [[UInt32]] {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                                          bytesPerRow: image.width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        #expect(drawn)
        return (0..<image.height).map { y in
            (0..<image.width).map { x in
                let i = (y * image.width + x) * 4
                return UInt32(bytes[i]) << 24 | UInt32(bytes[i + 1]) << 16 | UInt32(bytes[i + 2]) << 8 | UInt32(bytes[i + 3])
            }
        }
    }

    private let red: UInt32 = 0xff0000ff
    private let blue: UInt32 = 0x0000ffff
    private let green: UInt32 = 0x00ff00ff
    private let clear: UInt32 = 0

    @Test func sheetLayouts() {
        // side2 as the skill exports it: 4 frames of 64, right row then left row.
        #expect(PixelSheet.layout(width: 256, height: 128) == .init(cell: 64, count: 4, rows: 2))
        // One row facing right; left is mirrored.
        #expect(PixelSheet.layout(width: 256, height: 64) == .init(cell: 64, count: 4, rows: 1))
        // Four-in-a-row wins when the width divides by 4; other sizes are read as two rows.
        #expect(PixelSheet.layout(width: 512, height: 128) == .init(cell: 128, count: 4, rows: 1))
        #expect(PixelSheet.layout(width: 96, height: 32) == .init(cell: 16, count: 6, rows: 2))
        #expect(PixelSheet.layout(width: 100, height: 33) == nil)
        #expect(PixelSheet.layout(width: 0, height: 64) == nil)
    }

    @Test func twoRowSheetKeepsItsOwnLeftRow() throws {
        // 4 frames of 1×1: right row red, left row blue.
        let sheet = try #require(PixelSheet(data: try png(try image([[red, red, red, red], [blue, blue, blue, blue]]))))
        #expect(sheet.cell == 1)
        #expect(sheet.right.count == 4)
        #expect(sheet.left.count == 4)
        #expect(try pixels(sheet.right[0]) == [[red]])
        #expect(try pixels(sheet.left[3]) == [[blue]])
    }

    @Test func oneRowSheetIsMirroredForLeft() throws {
        // 4 frames of 2×2; the first frame has red on the left and blue on the right.
        let row0: [UInt32] = [red, blue, green, green, green, green, green, green]
        let row1: [UInt32] = [red, clear, green, green, green, green, green, green]
        let sheet = try #require(PixelSheet(image: try image([row0, row1])))
        #expect(sheet.cell == 2)
        #expect(try pixels(sheet.right[0]) == [[red, blue], [red, clear]])
        #expect(try pixels(sheet.left[0]) == [[blue, red], [clear, red]])
    }

    @Test func unreadableDataIsNoSheet() {
        #expect(PixelSheet(data: Data("not a png".utf8)) == nil)
    }

    @Test func animatorPlaysAndReturnsToIdle() {
        var animator = PixelAnimator()
        animator.advance(frameCount: 4)
        animator.advance(frameCount: 4)
        animator.advance(frameCount: 4)
        animator.advance(frameCount: 4)
        #expect(animator == PixelAnimator())
        animator.play(.jump)
        for _ in 0..<3 { animator.advance(frameCount: 4) }
        #expect(animator.cycle == .jump)
        #expect(animator.frame == 3)
        animator.advance(frameCount: 4)
        #expect(animator.cycle == .idle)
        #expect(animator.frame == 0)
        animator.play(.walk, loops: 2)
        for _ in 0..<4 { animator.advance(frameCount: 4) }
        #expect(animator.cycle == .walk)
        for _ in 0..<4 { animator.advance(frameCount: 4) }
        #expect(animator.cycle == .idle)
    }

    private let everyone = ["cat", "dog", "ella", "ellie", "turing", "yuanbao", "doctor"]

    @Test func theAppComesWithSevenPets() throws {
        let characters = PixelLibrary(root: try makeRoot()).characters()
        #expect(characters.map(\.id) == everyone)
        #expect(characters.map(\.title) == ["味增", "旺财", "艾拉", "艾莉", "图灵", "元宝", "大象博士"])
        for character in characters {
            #expect(character.isBuiltIn)
            #expect(character.atlas != nil, "\(character.id)")
            // The picker and she herself use the same name.
            #expect(CompanionPersona.forModel(character.id).name == character.title)
        }
        #expect(Set(PixelPets.sheets.keys) == Set(everyone))
    }

    /// True when any pixel of the frame is solid.
    private func hasPicture(_ image: CGImage) throws -> Bool {
        try pixels(image).contains { $0.contains { $0 & 0xff != 0 } }
    }

    @Test func petsHaveAPictureForEveryState() throws {
        let shared: Set<PixelCycle> = [.idle, .gazeLeft, .gazeRight, .run, .wave, .jump, .sad, .listen, .think, .read, .talk, .sleep]
        let own: [String: Set<PixelCycle>] = [
            "cat": [], "dog": [],
            "ella": [.cheer, .write, .stretch, .curtsy, .tea],
            "ellie": [.cheer, .write, .stretch, .salute, .sway],
            "turing": [.cheer, .write, .stretch, .solved],
            "yuanbao": [.cheer, .write, .stretch, .bamboo],
            "doctor": [.cheer, .write, .stretch, .glasses, .trumpet],
        ]
        for id in everyone {
            let atlas = try #require(PetAtlas.builtIn(id))
            let sheets = atlas.sheets()
            let extra = try #require(own[id])
            #expect(Set(sheets.keys) == shared.union(extra), "\(id)")
            #expect(sheets[.talk]?.right.count == 8)
            for (cycle, sheet) in sheets {
                #expect(sheet.cell == 96)
                #expect(sheet.cellHeight == 104)
                #expect(sheet.durations.count == sheet.right.count)
                #expect(sheet.durations.allSatisfy { $0 > 0 })
                #expect(sheet.left.count == sheet.right.count)
                for frame in sheet.right { #expect(try hasPicture(frame), "\(id) \(cycle)") }
            }
            // Eyes to a side keep step with standing, so she does not jump when they move.
            #expect(sheets[.gazeLeft]?.durations == sheets[.idle]?.durations)
            #expect(sheets[.gazeRight]?.durations == sheets[.idle]?.durations)
            // Running has a direction; standing looks the same either way.
            let run = try #require(sheets[.run])
            #expect(try pixels(run.left[0]) == pixels(run.right[0]).map { Array($0.reversed()) })
            let idle = try #require(sheets[.idle])
            #expect(try pixels(idle.left[0]) == pixels(idle.right[0]))
        }
        #expect(PetAtlas.builtIn("Rabbit") == nil)
    }

    @Test func anAtlasThatDoesNotFitIsEmpty() throws {
        let picture = try png(try image([[red, blue], [green, green]]))
        let good = PetAtlas(png: picture, cellWidth: 1, cellHeight: 1,
                            rows: [.init(cycle: .idle, durations: [1, 2]), .init(cycle: .run, durations: [1])])
        #expect(Set(good.sheets().keys) == [.idle, .run])
        #expect(good.sheets()[.idle]?.duration(of: 1, in: .idle) == 2)
        let tooWide = PetAtlas(png: picture, cellWidth: 1, cellHeight: 1, rows: [.init(cycle: .idle, durations: [1, 1, 1])])
        #expect(tooWide.sheets().isEmpty)
        let tooTall = PetAtlas(png: picture, cellWidth: 1, cellHeight: 3, rows: [.init(cycle: .idle, durations: [1])])
        #expect(tooTall.sheets().isEmpty)
        #expect(PetAtlas(png: Data("no".utf8), cellWidth: 1, cellHeight: 1, rows: []).sheets().isEmpty)
    }

    @Test func animatorReturnsToTheBaseCycle() {
        var animator = PixelAnimator()
        animator.settle(on: .think)
        #expect(animator.cycle == .think)
        animator.advance(frameCount: 1)
        #expect(animator.cycle == .think)
        // A jump is finished before a new state shows.
        animator.play(.jump)
        animator.settle(on: .talk)
        #expect(animator.cycle == .jump)
        animator.advance(frameCount: 1)
        #expect(animator.cycle == .talk)
        // Leafing through the book makes way at once.
        animator.play(.read)
        animator.settle(on: .listen)
        #expect(animator.cycle == .listen)
        #expect(!animator.isPlaying)
    }

    @Test func moodPicksWhatMattersMost() {
        let now = Date()
        var mood = PetMood()
        #expect(mood.cycle(at: now, hour: 14) == .idle)
        mood.quiet = PetMood.readAfter
        #expect(mood.cycle(at: now, hour: 14) == .read)
        mood.readsAlong = false
        #expect(mood.cycle(at: now, hour: 14) == .idle)
        mood.readsAlong = true
        mood.quiet = PetMood.nightSleepAfter
        #expect(mood.cycle(at: now, hour: 14) == .read)
        #expect(mood.cycle(at: now, hour: 23) == .sleep)
        #expect(mood.cycle(at: now, hour: 4) == .sleep)
        #expect(mood.cycle(at: now, hour: 5) == .read)
        mood.quiet = PetMood.sleepAfter
        #expect(mood.cycle(at: now, hour: 14) == .sleep)
        mood.curiousUntil = now.addingTimeInterval(1)
        #expect(mood.cycle(at: now, hour: 14) == .listen)
        #expect(mood.cycle(at: now.addingTimeInterval(2), hour: 14) == .sleep)
        mood.speaking = true
        #expect(mood.cycle(at: now, hour: 14) == .talk)
        mood.troubledUntil = now.addingTimeInterval(1)
        #expect(mood.cycle(at: now, hour: 14) == .sad)
        mood.thinking = true
        #expect(mood.cycle(at: now, hour: 14) == .think)
        mood.listening = true
        #expect(mood.cycle(at: now, hour: 14) == .listen)
    }

    @Test func eyesHoldStillNearTheEdge() {
        #expect(PixelStageView.gaze(from: 0, towards: 0.2) == 0)
        #expect(PixelStageView.gaze(from: 0, towards: 0.3) == 1)
        #expect(PixelStageView.gaze(from: 1, towards: 0.2) == 1)
        #expect(PixelStageView.gaze(from: 1, towards: 0.1) == 0)
        #expect(PixelStageView.gaze(from: 1, towards: -0.2) == 0)
        #expect(PixelStageView.gaze(from: 1, towards: -0.3) == -1)
    }

    @Test func mouthFollowsTheSound() {
        #expect([0, 0.2, 0.5, 0.9].map { PixelStageView.mouth(level: $0) } == [0, 1, 2, 3])
        #expect(PixelStageView.talkFrame(at: 0, level: 0.9) == 3)
        #expect(PixelStageView.talkFrame(at: 0.5, level: 0.9) == 7)
        let improvised = Set((0..<200).map { PixelStageView.talkFrame(at: Double($0) * 0.05, level: nil) })
        #expect(improvised.isSubset(of: Set(0..<8)))
        #expect(improvised.count > 4)
    }

    @MainActor
    @Test func aPetOnStageChangesWithItsMood() throws {
        let root = try makeRoot()
        let folder = root.appendingPathComponent("Rabbit", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try png(try image([[red, red, red, red], [blue, blue, blue, blue]])).write(to: folder.appendingPathComponent("idle.png"))
        let characters = PixelLibrary(root: root).characters()
        let stage = PixelStageView(frame: CGRect(x: 0, y: 0, width: 208, height: 312))
        defer { stage.stop() }
        #expect(stage.load(characters[0]))
        #expect(stage.isPet)
        // She says hello, then settles.
        #expect(stage.animator.cycle == .wave)
        #expect(stage.cycles == [.idle, .run, .jump, .wave, .read, .listen, .think, .talk, .sad, .sleep])
        stage.settle(on: .think)
        #expect(stage.animator.cycle == .wave)
        #expect(stage.animator.base == .think)
        stage.play(.read)
        stage.settle(on: .sleep)
        #expect(stage.animator.cycle == .sleep)
        // Woken up, she waves.
        stage.settle(on: .idle)
        #expect(stage.animator.cycle == .wave)
        stage.face(towards: 0.8)
        #expect(stage.gaze == 1)
        #expect(!stage.facingLeft)
        stage.carried(by: -5)
        #expect(stage.animator.cycle == .run)
        #expect(stage.facingLeft)

        // A side-view character has no such states and turns around instead.
        let rabbit = try #require(characters.last)
        #expect(stage.load(rabbit))
        #expect(!stage.isPet)
        #expect(stage.animator == PixelAnimator())
        stage.settle(on: .think)
        stage.carried(by: -5)
        #expect(stage.animator == PixelAnimator())
        stage.face(towards: -0.5)
        #expect(stage.facingLeft)
        stage.flourish()
        #expect(stage.animator == PixelAnimator())
    }

    @MainActor
    @Test func nowAndThenSheDoesSomethingOfHerOwn() throws {
        let characters = PixelLibrary(root: try makeRoot()).characters()
        let stage = PixelStageView(frame: CGRect(x: 0, y: 0, width: 208, height: 312))
        stage.reducesMotion = { false }
        defer { stage.stop() }
        let ella = try #require(characters.first { $0.id == "ella" })
        #expect(stage.load(ella))
        // Not while she is saying hello.
        stage.flourish()
        #expect(stage.animator.cycle == .wave)
        stage.settle(on: .read)
        stage.play(.idle)
        stage.flourish()
        #expect([.stretch, .curtsy, .tea].contains(stage.animator.cycle))
        #expect(stage.animator.base == .read)
        // Listening comes first, and she stays with it.
        stage.settle(on: .listen)
        #expect(stage.animator.cycle == .listen)
        stage.flourish()
        #expect(stage.animator.cycle == .listen)
        // The cat has nothing of the kind.
        #expect(stage.load(characters[0]))
        stage.play(.idle)
        stage.flourish()
        #expect(stage.animator.cycle == .idle)
    }

    @Test func ownSheetsReplaceThePlaceholderAndAddCharacters() throws {
        let root = try makeRoot()
        let sheet = try png(try image([[red, red, red, red], [blue, blue, blue, blue]]))
        for path in ["cat/idle.png", "cat/walk.png", "dog/walk.png", "Rabbit/idle.png", "NoIdle/walk.png", ".hidden/idle.png"] {
            let file = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try sheet.write(to: file)
        }
        let characters = PixelLibrary(root: root).characters()
        #expect(characters.map(\.id) == everyone + ["Rabbit"])
        let cat = characters[0]
        #expect(!cat.isBuiltIn)
        #expect(cat.atlas == nil)
        #expect(Set(cat.sheets.keys) == [.idle, .walk])
        // A folder without an idle sheet does not count, so the dog stays the app's own.
        #expect(characters[1].isBuiltIn)
        #expect(characters[1].atlas != nil)
        #expect(characters.last?.title == "Rabbit")
    }

    @Test func pixelRootFollowsTheEnvironment() {
        let custom = PixelLibrary.defaultRoot(environment: ["DDREADER_PIXEL_DIR": "/tmp/dd-pixel"])
        #expect(custom.path == "/tmp/dd-pixel")
        #expect(PixelLibrary.defaultRoot(environment: [:]).path.hasSuffix("DDReader/Pixel"))
    }

    @Test func characterKeys() {
        #expect(CompanionCharacter(key: "pixel:cat") == .pixel("cat"))
        #expect(CompanionCharacter(key: "live2d:Mao") == .live2D("Mao"))
        // Earlier versions saved the bare model name.
        #expect(CompanionCharacter(key: "Hiyori") == .live2D("Hiyori"))
        #expect(CompanionCharacter(key: "") == nil)
        #expect(CompanionCharacter(key: "pixel:") == nil)
        for character in [CompanionCharacter.pixel("dog"), .live2D("Haru")] {
            #expect(CompanionCharacter(key: character.key) == character)
        }
        #expect(CompanionCharacter.pixel("dog").personaKey == "dog")
        #expect(CompanionCharacter.pixel("dog").isPixel)
        #expect(!CompanionCharacter.live2D("Haru").isPixel)
    }

    @Test func replacedCharactersGiveWayUnlessTheReaderKeepsThem() {
        #expect(CompanionCharacter.pixel("catgirl").current(among: everyone) == .pixel("ella"))
        #expect(CompanionCharacter.pixel("doggirl").current(among: everyone) == .pixel("ellie"))
        #expect(CompanionCharacter.pixel("catgirl").current(among: everyone + ["catgirl"]) == .pixel("catgirl"))
        #expect(CompanionCharacter.pixel("cat").current(among: everyone) == .pixel("cat"))
        #expect(CompanionCharacter.live2D("Haru").current(among: everyone) == .live2D("Haru"))
    }

    @Test func everyPetHasItsOwnVoice() {
        #expect(CompanionVoiceProfile.forModel("cat").voicevoxSpeaker == "猫使ビィ")
        #expect(CompanionVoiceProfile.forModel("dog").voicevoxSpeaker == "雨晴はう")
        #expect(Set(everyone.map { CompanionVoiceProfile.forModel($0).voicevoxSpeaker }).count == everyone.count)
        let template = CompanionVoiceSettings.template()
        for id in everyone { #expect(template.character(id)?.voicevoxSpeaker == CompanionVoiceProfile.forModel(id).voicevoxSpeaker) }
    }

    @Test func spriteScalesByWholePixels() {
        #expect(PixelStageView.scale(cell: 64, in: CGSize(width: 300, height: 450)) == 4)
        #expect(PixelStageView.scale(cell: 64, in: CGSize(width: 160, height: 240)) == 2)
        #expect(PixelStageView.scale(cell: 64, in: CGSize(width: 40, height: 40)) == 1)
        let frame = PixelStageView.spriteFrame(cell: 64, in: CGRect(x: 0, y: 0, width: 300, height: 450))
        #expect(frame == CGRect(x: 22, y: 6, width: 256, height: 256))
        // A pet's panel at its own size draws it twice as large; half steps only on Retina.
        #expect(PixelStageView.scale(width: 96, height: 104, in: CGSize(width: 208, height: 312), backing: 2) == 2)
        #expect(PixelStageView.scale(width: 96, height: 104, in: CGSize(width: 160, height: 240), backing: 2) == 1.5)
        #expect(PixelStageView.scale(width: 96, height: 104, in: CGSize(width: 160, height: 240), backing: 1) == 1)
    }

    @MainActor @Test func aPetStillHasRoomOnTopOfTheControls() {
        // The controls take about 180 of the panel's 460 points.
        let height = Live2DPanelController.controlsHeight - 180
        #expect(PixelStageView.scale(width: 96, height: 104, in: CGSize(width: 307, height: height), backing: 1) == 2)
        #expect(PixelStageView.scale(width: 96, height: 104, in: CGSize(width: 307, height: height), backing: 2) == 2.5)
    }

    /// Round 3 on a Mac: hidden controls kept the panel 311 wide, so each notch of the
    /// wheel pushed the cat further to the right.
    @MainActor @Test func aHiddenBoxDoesNotKeepThePanelWide() {
        let panel = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 208, height: 312),
                             styleMask: [.borderless], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        guard let content = panel.contentView else { return }
        let box = CompanionBox()
        box.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(box)
        box.isHidden = true
        box.side = box.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 8)
        NSLayoutConstraint.activate([
            box.widthAnchor.constraint(greaterThanOrEqualToConstant: 295),
            box.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -8),
            box.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -8)
        ])
        panel.layoutIfNeeded()
        #expect(box.side?.isActive == false)
        #expect(panel.frame.width == 208)
        box.isHidden = false
        #expect(box.side?.isActive == true)
        box.isHidden = true
        #expect(box.side?.isActive == false)
        panel.close()
    }

    @Test func aPanelThatComesOutWiderKeepsItsRightSide() {
        let asked = CGRect(x: 994, y: 40, width: 208, height: 312)
        #expect(Live2DPanelController.origin(for: asked.size, asked: asked) == asked.origin)
        #expect(Live2DPanelController.origin(for: CGSize(width: 311, height: 312), asked: asked) == CGPoint(x: 891, y: 40))
    }

    /// Round 4 on a Mac: at the top of the screen the panel was pushed down and stayed there.
    @Test func theWheelStopsAtTheTopOfTheScreen() {
        #expect(Live2DPanelController.height(from: 312, scrolled: 0, least: 240, room: 829) == 312)
        #expect(Live2DPanelController.height(from: 800, scrolled: 50, least: 240, room: 829) == 829)
        #expect(Live2DPanelController.height(from: 800, scrolled: 50, least: 240, room: 2000) == 900)
        #expect(Live2DPanelController.height(from: 312, scrolled: -500, least: 240, room: 829) == 240)
        #expect(Live2DPanelController.height(from: 633, scrolled: -500, least: 460, room: 829) == 460)
        // With no room at all, the least height still holds.
        #expect(Live2DPanelController.height(from: 300, scrolled: 0, least: 240, room: 100) == 240)
    }

    /// Round 2 on a Mac: scrolling to resize left an open balloon where the head used to be.
    @MainActor @Test func anOpenBalloonFollowsTheHead() {
        let screen = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1200, height: 800)
        let parent = NSWindow(contentRect: CGRect(x: screen.midX, y: screen.midY, width: 208, height: 312),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        let bubble = CompanionBubble()
        var head = CGPoint(x: screen.midX, y: screen.midY)
        bubble.anchor = { head }
        bubble.follow()
        #expect(!bubble.isBusy)
        bubble.say("你好", parent: parent, typing: false)
        let before = bubble.frame
        head.x -= 40
        head.y += 60
        bubble.follow()
        #expect(bubble.frame.size == before.size)
        #expect(bubble.frame.minX == before.minX - 40)
        #expect(bubble.frame.minY == before.minY + 60)
        #expect(bubble.currentLine == "你好")
        bubble.hide()
        parent.close()
    }
}
