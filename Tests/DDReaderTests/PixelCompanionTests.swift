import Testing
import Foundation
import CoreGraphics
import ImageIO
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

    @Test func builtInCatAndDogUsePlaceholders() throws {
        let library = PixelLibrary(root: try makeRoot())
        let characters = library.characters()
        #expect(characters.map(\.id) == ["cat", "dog"])
        #expect(characters.map(\.title) == ["猫咪", "狗狗"])
        for character in characters {
            #expect(character.isPlaceholder)
            #expect(Set(character.sheets.keys) == Set(PixelCycle.allCases))
            for data in character.sheets.values {
                let sheet = try #require(PixelSheet(data: data))
                #expect(sheet.cell == 64)
                #expect(sheet.right.count == 4)
                #expect(sheet.left.count == 4)
            }
        }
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
        #expect(characters.map(\.id) == ["cat", "dog", "Rabbit"])
        let cat = characters[0]
        #expect(!cat.isPlaceholder)
        #expect(Set(cat.sheets.keys) == [.idle, .walk])
        // A folder without an idle sheet does not count, so the dog keeps its placeholder.
        #expect(characters[1].isPlaceholder)
        #expect(characters[2].title == "Rabbit")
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

    @Test func catAndDogHaveTheirOwnPersonaAndVoice() {
        #expect(CompanionPersona.forModel("cat").name == "猫咪")
        #expect(CompanionPersona.forModel("dog").name == "狗狗")
        #expect(CompanionVoiceProfile.forModel("cat").voicevoxSpeaker == "猫使ビィ")
        #expect(CompanionVoiceProfile.forModel("dog").voicevoxSpeaker == "雨晴はう")
        #expect(CompanionVoiceProfile.forModel("cat") != CompanionVoiceProfile.forModel("dog"))
    }

    @Test func spriteScalesByWholePixels() {
        #expect(PixelStageView.scale(cell: 64, in: CGSize(width: 300, height: 450)) == 4)
        #expect(PixelStageView.scale(cell: 64, in: CGSize(width: 160, height: 240)) == 2)
        #expect(PixelStageView.scale(cell: 64, in: CGSize(width: 40, height: 40)) == 1)
        let frame = PixelStageView.spriteFrame(cell: 64, in: CGRect(x: 0, y: 0, width: 300, height: 450))
        #expect(frame == CGRect(x: 22, y: 6, width: 256, height: 256))
    }
}
