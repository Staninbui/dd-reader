import AppKit
import Foundation
import ImageIO
import QuartzCore

/// The animations a side-view pixel character has, as nb3-pixel-character-craft's `side2`
/// perspective exports them: four frames each, facing right, mirrored for left.
enum PixelCycle: String, CaseIterable, Sendable {
    case idle, walk, run, jump

    var title: String {
        switch self {
        case .idle: "待机"
        case .walk: "走路"
        case .run: "跑步"
        case .jump: "跳一下"
        }
    }

    /// Seconds per frame, from the skill's import guide (walk 180 ms is its sweet spot).
    var frameInterval: TimeInterval {
        switch self {
        case .idle: 0.22
        case .walk: 0.18
        case .run: 0.12
        case .jump: 0.15
        }
    }
}

/// Which character the picker holds: a Live2D sample model or a pixel character.
enum CompanionCharacter: Equatable, Sendable {
    case live2D(String)
    case pixel(String)

    /// What is saved in the defaults and kept on the picker's menu items.
    var key: String {
        switch self {
        case let .live2D(name): "live2d:" + name
        case let .pixel(id): "pixel:" + id
        }
    }

    /// The name personas and voices are looked up by: the model's name or the pixel folder's.
    var personaKey: String {
        switch self {
        case let .live2D(name): name
        case let .pixel(id): id
        }
    }

    var isPixel: Bool {
        if case .pixel = self { return true }
        return false
    }

    /// Reads a saved key. A bare name, as earlier versions saved it, is a Live2D model.
    init?(key: String) {
        if key.hasPrefix("pixel:") {
            let id = String(key.dropFirst("pixel:".count))
            guard !id.isEmpty else { return nil }
            self = .pixel(id)
        } else if key.hasPrefix("live2d:") {
            let name = String(key.dropFirst("live2d:".count))
            guard !name.isEmpty else { return nil }
            self = .live2D(name)
        } else if !key.isEmpty {
            self = .live2D(key)
        } else {
            return nil
        }
    }
}

/// One pixel character: its sheets by cycle. A sheet holds 64×64 frames in a row facing
/// right, and optionally a second row facing left.
struct PixelCharacter: Equatable, Sendable {
    let id: String
    let title: String
    let sheets: [PixelCycle: Data]
    /// True while it still shows the recoloured mannequin, not art of its own.
    let isPlaceholder: Bool
}

/// Pixel characters on this Mac. The cat and the dog are always there, drawn from the
/// CC0 mannequins until their own sheets are put in their folders:
///
///     <root>/cat/idle.png, walk.png, run.png, jump.png
///     <root>/dog/…
///     <root>/<any other name>/idle.png …   (an extra character)
struct PixelLibrary: Sendable {
    static let builtIn: [(id: String, title: String)] = [("cat", "猫咪"), ("dog", "狗狗")]

    let root: URL

    static func defaultRoot(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let custom = environment["DDREADER_PIXEL_DIR"], !custom.isEmpty {
            return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath, isDirectory: true)
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("DDReader/Pixel", isDirectory: true)
    }

    init(root: URL = PixelLibrary.defaultRoot()) {
        self.root = root.standardizedFileURL
    }

    /// The built-in characters first, then any other folder that has an idle sheet.
    func characters() -> [PixelCharacter] {
        var result: [PixelCharacter] = []
        for (id, title) in Self.builtIn {
            if let own = ownSheets(id) {
                result.append(PixelCharacter(id: id, title: title, sheets: own, isPlaceholder: false))
            } else {
                result.append(PixelCharacter(id: id, title: title, sheets: Self.placeholder(id), isPlaceholder: true))
            }
        }
        let builtInIDs = Set(Self.builtIn.map(\.id))
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        for name in names.sorted() where !name.hasPrefix(".") && !builtInIDs.contains(name) {
            if let own = ownSheets(name) {
                result.append(PixelCharacter(id: name, title: name, sheets: own, isPlaceholder: false))
            }
        }
        return result
    }

    /// The sheets in `<root>/<id>/`, or nil when there is no idle sheet there.
    func ownSheets(_ id: String) -> [PixelCycle: Data]? {
        let folder = root.appendingPathComponent(id, isDirectory: true)
        var sheets: [PixelCycle: Data] = [:]
        for cycle in PixelCycle.allCases {
            if let data = try? Data(contentsOf: folder.appendingPathComponent("\(cycle.rawValue).png")) {
                sheets[cycle] = data
            }
        }
        return sheets[.idle] == nil ? nil : sheets
    }

    static func placeholder(_ id: String) -> [PixelCycle: Data] {
        var sheets: [PixelCycle: Data] = [:]
        for cycle in PixelCycle.allCases {
            if let text = PixelPlaceholders.sheets[id]?[cycle.rawValue], let data = Data(base64Encoded: text) {
                sheets[cycle] = data
            }
        }
        return sheets
    }
}

/// A sheet cut into frames, right-facing and left-facing.
struct PixelSheet {
    struct Layout: Equatable, Sendable {
        let cell: Int
        let count: Int
        let rows: Int
    }

    let cell: Int
    let right: [CGImage]
    let left: [CGImage]

    /// How a sheet of this size is cut. Four frames in a row is the usual case: two rows
    /// (right, then left) or one row facing right. Other square grids are read the same way.
    static func layout(width: Int, height: Int) -> Layout? {
        guard width > 0, height > 0 else { return nil }
        if width % 4 == 0 {
            let cell = width / 4
            if height == cell * 2 { return Layout(cell: cell, count: 4, rows: 2) }
            if height == cell { return Layout(cell: cell, count: 4, rows: 1) }
        }
        if height % 2 == 0, width % (height / 2) == 0, width >= height / 2 {
            return Layout(cell: height / 2, count: width / (height / 2), rows: 2)
        }
        if width % height == 0 { return Layout(cell: height, count: width / height, rows: 1) }
        return nil
    }

    init?(data: Data) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        self.init(image: image)
    }

    init?(image: CGImage) {
        guard let layout = Self.layout(width: image.width, height: image.height) else { return nil }
        var right: [CGImage] = []
        var left: [CGImage] = []
        for index in 0..<layout.count {
            let x = index * layout.cell
            guard let facingRight = image.cropping(to: CGRect(x: x, y: 0, width: layout.cell, height: layout.cell)) else { return nil }
            right.append(facingRight)
            if layout.rows == 2, let facingLeft = image.cropping(to: CGRect(x: x, y: layout.cell, width: layout.cell, height: layout.cell)) {
                left.append(facingLeft)
            } else if let facingLeft = Self.mirrored(facingRight) {
                left.append(facingLeft)
            } else {
                return nil
            }
        }
        self.cell = layout.cell
        self.right = right
        self.left = left
    }

    /// The frame flipped left to right, pixel for pixel.
    static func mirrored(_ image: CGImage) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .none
        context.translateBy(x: CGFloat(image.width), y: 0)
        context.scaleBy(x: -1, y: 1)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage()
    }
}

/// Which frame of which cycle is showing. Anything but idle plays its loops and then
/// goes back to standing.
struct PixelAnimator: Equatable, Sendable {
    var cycle: PixelCycle = .idle
    var frame = 0
    var loopsLeft = 0

    mutating func play(_ cycle: PixelCycle, loops: Int = 1) {
        self.cycle = cycle
        frame = 0
        loopsLeft = cycle == .idle ? 0 : max(1, loops)
    }

    /// Moves on one frame in a cycle of `count` frames.
    mutating func advance(frameCount count: Int) {
        frame += 1
        guard frame >= max(1, count) else { return }
        frame = 0
        guard cycle != .idle else { return }
        loopsLeft -= 1
        if loopsLeft <= 0 { play(.idle) }
    }
}

/// Draws a pixel character standing at the bottom of the panel, scaled by whole pixels
/// with no smoothing. She bobs while she talks instead of moving her mouth.
@MainActor
final class PixelStageView: NSView {
    private let sprite = CALayer()
    private var sheets: [PixelCycle: PixelSheet] = [:]
    private(set) var animator = PixelAnimator()
    private(set) var facingLeft = false
    private var talkingUntil = Date.distantPast
    private var lastAdvance = Date.distantPast
    private var timer: Timer?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        sprite.magnificationFilter = .nearest
        sprite.minificationFilter = .nearest
        sprite.contentsGravity = .resize
        layer?.addSublayer(sprite)
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    /// Clicks go to the drag surface above.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        show()
    }

    var isLoaded: Bool { sheets[.idle] != nil }

    var cellSize: Int { sheets[.idle]?.cell ?? 64 }

    var isTalking: Bool { Date() < talkingUntil }

    /// The largest whole-pixel scale that fits the view.
    nonisolated static func scale(cell: Int, in size: CGSize) -> CGFloat {
        guard cell > 0 else { return 1 }
        return max(1, floor(min(size.width, size.height) / CGFloat(cell)))
    }

    /// Where the sprite stands: centred, near the bottom.
    nonisolated static func spriteFrame(cell: Int, in bounds: CGRect) -> CGRect {
        let side = CGFloat(cell) * scale(cell: cell, in: bounds.size)
        return CGRect(x: (bounds.midX - side / 2).rounded(), y: bounds.minY + 6, width: side, height: side)
    }

    /// Just above her head on the left, where the balloon's tail points, in view coordinates.
    var headPoint: CGPoint {
        let frame = Self.spriteFrame(cell: cellSize, in: bounds)
        return CGPoint(x: frame.minX + frame.width * 0.3, y: frame.minY + frame.height * 0.9)
    }

    /// Shows `character`, standing. False when its idle sheet cannot be read.
    @discardableResult
    func load(_ character: PixelCharacter) -> Bool {
        var loaded: [PixelCycle: PixelSheet] = [:]
        for (cycle, data) in character.sheets {
            if let sheet = PixelSheet(data: data) { loaded[cycle] = sheet }
        }
        sheets = loaded
        animator = PixelAnimator()
        guard isLoaded else {
            stop()
            sprite.contents = nil
            return false
        }
        show()
        start()
        return true
    }

    func start() {
        guard timer == nil, isLoaded else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.04, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    var cycles: [PixelCycle] { PixelCycle.allCases.filter { sheets[$0] != nil } }

    /// Plays `cycle` `loops` times, then stands again.
    func play(_ cycle: PixelCycle, loops: Int = 1) {
        guard sheets[cycle] != nil else { return }
        animator.play(cycle, loops: loops)
        lastAdvance = Date()
        show()
    }

    /// The voice's or the typing's loudness: she bobs while it is above a whisper.
    func talk(_ level: Double) {
        guard level > 0.08 else { return }
        talkingUntil = Date().addingTimeInterval(0.25)
    }

    /// Turns toward a look direction in -1…1, with a dead zone so she does not flicker.
    func face(towards x: CGFloat) {
        let left: Bool
        if x < -0.12 {
            left = true
        } else if x > 0.12 {
            left = false
        } else {
            return
        }
        guard left != facingLeft else { return }
        facingLeft = left
        show()
    }

    private func tick() {
        guard let sheet = sheets[animator.cycle] else {
            animator.play(.idle)
            return
        }
        let interval = animator.cycle == .idle && isTalking ? 0.12 : animator.cycle.frameInterval
        let now = Date()
        guard now.timeIntervalSince(lastAdvance) >= interval else { return }
        lastAdvance = now
        animator.advance(frameCount: sheet.right.count)
        show()
    }

    private func show() {
        guard let sheet = sheets[animator.cycle] ?? sheets[.idle] else { return }
        let frames = facingLeft ? sheet.left : sheet.right
        guard !frames.isEmpty else { return }
        var frame = Self.spriteFrame(cell: sheet.cell, in: bounds)
        if animator.cycle == .idle, isTalking, animator.frame % 2 == 0 {
            frame.origin.y += Self.scale(cell: sheet.cell, in: bounds.size)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        sprite.contents = frames[min(animator.frame, frames.count - 1)]
        sprite.frame = frame
        CATransaction.commit()
    }
}
