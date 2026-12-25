import AppKit
import Foundation
import ImageIO
import QuartzCore

/// The animations a pixel character can have. A side-view character has the four `sideView`
/// ones, as nb3-pixel-character-craft's `side2` perspective exports them: four frames each,
/// facing right, mirrored for left. A pet has one for every state it can be in.
enum PixelCycle: String, CaseIterable, Sendable {
    case idle, walk, run, jump
    case wave, read, listen, think, talk, sad, sleep
    case cheer, write, stretch
    /// Each of these belongs to one character.
    case curtsy, tea, salute, sway, solved, bamboo, glasses, trumpet
    /// Standing by with the eyes to one side.
    case gazeLeft, gazeRight

    static let sideView: [PixelCycle] = [.idle, .walk, .run, .jump]

    /// Shown in place of `idle`, never chosen by hand.
    var isGaze: Bool { self == .gazeLeft || self == .gazeRight }

    /// Done now and then of her own accord, while nothing else is going on.
    var isFlourish: Bool {
        switch self {
        case .stretch, .curtsy, .tea, .salute, .sway, .solved, .bamboo, .glasses, .trumpet: true
        default: false
        }
    }

    /// How often it is repeated when played once.
    var loops: Int {
        switch self {
        case .jump, .read, .sleep, .write, .stretch, .curtsy, .tea, .salute, .solved, .glasses: 1
        case .trumpet: 2
        default: 3
        }
    }

    var title: String {
        switch self {
        case .idle: tr("待机")
        case .walk: tr("走路")
        case .run: tr("跑步")
        case .jump: tr("跳一下")
        case .wave: tr("打招呼")
        case .read: tr("看书")
        case .listen: tr("听你说")
        case .think: tr("想一想")
        case .talk: tr("说话")
        case .sad: tr("难过")
        case .sleep: tr("睡觉")
        case .cheer: tr("给你加油")
        case .write: tr("记笔记")
        case .stretch: tr("伸懒腰")
        case .curtsy: tr("提裙行礼")
        case .tea: tr("喝红茶")
        case .salute: tr("敬礼")
        case .sway: tr("晃双马尾")
        case .solved: tr("想通了")
        case .bamboo: tr("啃竹子")
        case .glasses: tr("推眼镜")
        case .trumpet: tr("扬鼻子")
        case .gazeLeft: tr("看左边")
        case .gazeRight: tr("看右边")
        }
    }

    /// Seconds per frame, from the skill's import guide (walk 180 ms is its sweet spot).
    /// A pet's sheet carries its own times.
    var frameInterval: TimeInterval {
        switch self {
        case .idle, .gazeLeft, .gazeRight, .think: 0.22
        case .walk: 0.18
        case .run: 0.12
        case .jump, .wave, .talk, .cheer, .sway: 0.15
        case .listen, .sad, .write, .stretch, .curtsy, .tea, .salute, .solved, .bamboo, .glasses, .trumpet: 0.25
        case .read, .sleep: 0.4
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

    /// The one to show for a saved choice: a character that has been replaced gives way to
    /// its successor, unless the reader keeps their own art under the old name.
    func current(among ids: [String]) -> CompanionCharacter {
        guard case let .pixel(id) = self, !ids.contains(id), let next = PixelLibrary.successors[id] else { return self }
        return .pixel(next)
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

/// A pet's picture: every state in one image, a row for each, frames from the left.
struct PetAtlas: Equatable, Sendable {
    struct Row: Equatable, Sendable {
        let cycle: PixelCycle
        /// Seconds each frame stays up; as many as there are frames.
        let durations: [TimeInterval]
    }

    let png: Data
    let cellWidth: Int
    let cellHeight: Int
    let rows: [Row]

    /// The pets the app comes with, by id.
    static func builtIn(_ id: String) -> PetAtlas? {
        guard let text = PixelPets.sheets[id], let png = Data(base64Encoded: text) else { return nil }
        return PetAtlas(png: png, cellWidth: PixelPets.cellWidth, cellHeight: PixelPets.cellHeight, rows: PixelPets.rows(id))
    }

    /// Cuts the picture into its animations. Empty when it cannot be read or is too small.
    func sheets() -> [PixelCycle: PixelSheet] {
        guard let image = PixelSheet.image(from: png) else { return [:] }
        var result: [PixelCycle: PixelSheet] = [:]
        for (index, row) in rows.enumerated() {
            guard !row.durations.isEmpty, row.durations.count * cellWidth <= image.width,
                  (index + 1) * cellHeight <= image.height else { return [:] }
            let frames = row.durations.indices.compactMap { column in
                image.cropping(to: CGRect(x: column * cellWidth, y: index * cellHeight, width: cellWidth, height: cellHeight))
            }
            // A pet faces the reader, so only running has a direction.
            guard frames.count == row.durations.count,
                  let sheet = PixelSheet(frames: frames, durations: row.durations, mirrored: row.cycle == .run) else { return [:] }
            result[row.cycle] = sheet
        }
        return result
    }
}

/// One pixel character: a pet with its atlas, or a side-view character with its sheets by
/// cycle. A sheet holds 64×64 frames in a row facing right, and optionally a second row
/// facing left.
struct PixelCharacter: Equatable, Sendable {
    let id: String
    let title: String
    let sheets: [PixelCycle: Data]
    /// True for art that comes with the app.
    let isBuiltIn: Bool
    var atlas: PetAtlas?
}

/// Pixel characters on this Mac. The app's own seven are always there, drawn by the app
/// until their own sheets are put in their folders:
///
///     <root>/cat/idle.png, walk.png, run.png, jump.png
///     <root>/dog/…
///     <root>/<any other name>/idle.png …   (an extra character)
struct PixelLibrary: Sendable {
    static var builtIn: [(id: String, title: String)] { [
        ("cat", tr("味增")), ("dog", tr("旺财")), ("ella", tr("艾拉")), ("ellie", tr("艾莉")),
        ("turing", tr("图灵")), ("yuanbao", tr("元宝")), ("doctor", tr("大象博士")),
    ] }
    /// The girls the app came with before, and who took their places.
    static let successors = ["catgirl": "ella", "doggirl": "ellie"]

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
                result.append(PixelCharacter(id: id, title: title, sheets: own, isBuiltIn: false))
            } else {
                result.append(PixelCharacter(id: id, title: title, sheets: [:], isBuiltIn: true, atlas: PetAtlas.builtIn(id)))
            }
        }
        let builtInIDs = Set(Self.builtIn.map(\.id))
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        for name in names.sorted() where !name.hasPrefix(".") && !builtInIDs.contains(name) {
            if let own = ownSheets(name) {
                result.append(PixelCharacter(id: name, title: name, sheets: own, isBuiltIn: false))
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
}

/// A sheet cut into frames, right-facing and left-facing.
struct PixelSheet {
    struct Layout: Equatable, Sendable {
        let cell: Int
        let count: Int
        let rows: Int
    }

    /// Width of a frame. Side-view frames are square; a pet's are a little taller.
    let cell: Int
    let cellHeight: Int
    let right: [CGImage]
    let left: [CGImage]
    /// Seconds each frame stays up, or empty to go by the cycle's own pace.
    let durations: [TimeInterval]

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

    static func image(from data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    init?(data: Data) {
        guard let image = Self.image(from: data) else { return nil }
        self.init(image: image)
    }

    /// Frames already cut. Unless `mirrored`, they look the same whichever way she faces.
    init?(frames: [CGImage], durations: [TimeInterval], mirrored: Bool) {
        guard let first = frames.first else { return nil }
        let left = mirrored ? frames.compactMap(Self.mirrored) : frames
        guard left.count == frames.count else { return nil }
        cell = first.width
        cellHeight = first.height
        right = frames
        self.left = left
        self.durations = durations
    }

    func duration(of frame: Int, in cycle: PixelCycle) -> TimeInterval {
        durations.indices.contains(frame) ? durations[frame] : cycle.frameInterval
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
        self.cellHeight = layout.cell
        self.right = right
        self.left = left
        self.durations = []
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

/// Which frame of which cycle is showing. One cycle goes on and on underneath; anything
/// played on top runs its loops and then gives way to it again.
struct PixelAnimator: Equatable, Sendable {
    var base: PixelCycle = .idle
    var cycle: PixelCycle = .idle
    var frame = 0
    var loopsLeft = 0

    /// True while something is played on top of the base cycle.
    var isPlaying: Bool { loopsLeft > 0 }

    mutating func play(_ cycle: PixelCycle, loops: Int = 1) {
        self.cycle = cycle
        frame = 0
        loopsLeft = cycle == .idle ? 0 : max(1, loops)
    }

    /// Changes the cycle underneath. A hello or a jump is finished first; other things
    /// being played make way at once.
    mutating func settle(on cycle: PixelCycle) {
        base = cycle
        if isPlaying, self.cycle == .wave || self.cycle == .jump { return }
        rest()
    }

    /// Back to the base cycle now.
    mutating func rest() {
        cycle = base
        frame = 0
        loopsLeft = 0
    }

    /// Moves on one frame in a cycle of `count` frames.
    mutating func advance(frameCount count: Int) {
        frame += 1
        guard frame >= max(1, count) else { return }
        frame = 0
        guard isPlaying else { return }
        loopsLeft -= 1
        if loopsLeft <= 0 { rest() }
    }
}

/// What a pet is doing, worked out from what the reader and she are doing right now.
struct PetMood: Equatable, Sendable {
    /// The reader is talking to her.
    var listening = false
    /// She was asked something and has not started to answer.
    var thinking = false
    var speaking = false
    /// Something went wrong: the model did not answer.
    var troubledUntil = Date.distantPast
    /// The reader just selected some text.
    var curiousUntil = Date.distantPast
    /// Seconds since the mouse or keyboard was last used.
    var quiet: TimeInterval = 0
    /// She takes out her own book while the reader is reading.
    var readsAlong = true

    static let readAfter: TimeInterval = 8
    static let sleepAfter: TimeInterval = 10 * 60
    static let nightSleepAfter: TimeInterval = 4 * 60

    static func isNight(hour: Int) -> Bool { hour >= 23 || hour < 5 }

    func cycle(at now: Date, hour: Int) -> PixelCycle {
        if listening { return .listen }
        if thinking { return .think }
        if troubledUntil > now { return .sad }
        if speaking { return .talk }
        if curiousUntil > now { return .listen }
        if quiet >= (Self.isNight(hour: hour) ? Self.nightSleepAfter : Self.sleepAfter) { return .sleep }
        if readsAlong, quiet >= Self.readAfter { return .read }
        return .idle
    }
}

/// Draws a pixel character standing at the bottom of the panel, with no smoothing. A pet
/// moves its mouth, follows the mouse with its eyes and changes with its mood; a side-view
/// character turns around and bobs while she talks.
@MainActor
final class PixelStageView: NSView {
    private let sprite = CALayer()
    private var sheets: [PixelCycle: PixelSheet] = [:]
    private(set) var animator = PixelAnimator()
    private(set) var facingLeft = false
    /// True for a character with a picture for every state.
    private(set) var isPet = false
    /// Where a pet's eyes are: -1 left, 0 ahead, 1 right.
    private(set) var gaze = 0
    private var level = 0.0
    private var talkingUntil = Date.distantPast
    private var runningUntil = Date.distantPast
    private var lastAdvance = Date.distantPast
    private var timer: Timer?
    /// The system's "reduce motion" setting: states still change, but nothing keeps moving.
    var reducesMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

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

    var isTalking: Bool { Date() < talkingUntil }

    /// The largest whole-pixel scale that fits the view.
    nonisolated static func scale(cell: Int, in size: CGSize) -> CGFloat {
        guard cell > 0 else { return 1 }
        return max(1, floor(min(size.width, size.height) / CGFloat(cell)))
    }

    /// The same for a pet, in steps of one pixel of the screen, so on a Retina display
    /// half sizes stay sharp too.
    nonisolated static func scale(width: Int, height: Int, in size: CGSize, backing: CGFloat) -> CGFloat {
        guard width > 0, height > 0 else { return 1 }
        let steps = max(1, backing)
        return max(1, floor(min(size.width / CGFloat(width), size.height / CGFloat(height)) * steps) / steps)
    }

    /// Where the sprite stands: centred, near the bottom.
    nonisolated static func spriteFrame(cell: Int, in bounds: CGRect) -> CGRect {
        let side = CGFloat(cell) * scale(cell: cell, in: bounds.size)
        return CGRect(x: (bounds.midX - side / 2).rounded(), y: bounds.minY + 6, width: side, height: side)
    }

    private func spriteScale(for sheet: PixelSheet) -> CGFloat {
        isPet ? Self.scale(width: sheet.cell, height: sheet.cellHeight, in: bounds.size, backing: window?.backingScaleFactor ?? 2)
            : Self.scale(cell: sheet.cell, in: bounds.size)
    }

    private func spriteRect(for sheet: PixelSheet) -> CGRect {
        guard isPet else { return Self.spriteFrame(cell: sheet.cell, in: bounds) }
        let scale = spriteScale(for: sheet)
        let width = CGFloat(sheet.cell) * scale
        return CGRect(x: (bounds.midX - width / 2).rounded(), y: bounds.minY + 6, width: width, height: CGFloat(sheet.cellHeight) * scale)
    }

    /// The part of the view she is drawn in; the rest of it is empty.
    var drawnRect: CGRect {
        guard let sheet = sheets[.idle] else { return bounds }
        return spriteRect(for: sheet)
    }

    /// Just above her head on the left, where the balloon's tail points, in view coordinates.
    var headPoint: CGPoint {
        guard let sheet = sheets[.idle] else { return CGPoint(x: bounds.midX, y: bounds.midY) }
        let rect = spriteRect(for: sheet)
        return CGPoint(x: rect.minX + rect.width * 0.3, y: rect.minY + rect.height * 0.9)
    }

    /// Shows `character`, standing. A pet says hello first. False when its picture cannot be read.
    @discardableResult
    func load(_ character: PixelCharacter) -> Bool {
        var loaded: [PixelCycle: PixelSheet] = [:]
        if let atlas = character.atlas {
            loaded = atlas.sheets()
        } else {
            for (cycle, data) in character.sheets {
                if let sheet = PixelSheet(data: data) { loaded[cycle] = sheet }
            }
        }
        sheets = loaded
        isPet = character.atlas != nil
        animator = PixelAnimator()
        facingLeft = false
        gaze = 0
        runningUntil = .distantPast
        guard isLoaded else {
            stop()
            sprite.contents = nil
            return false
        }
        if isPet { play(.wave, loops: 2) }
        show()
        start()
        return true
    }

    func start() {
        guard timer == nil, isLoaded else { return }
        let timer = Timer(timeInterval: 0.04, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        // Common modes: she keeps moving while a menu is open or the window is being resized.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func has(_ cycle: PixelCycle) -> Bool { sheets[cycle] != nil }

    /// Does one of the things only this character does, if she has any and nothing is going on.
    func flourish() {
        guard isPet, !animator.isPlaying, animator.base == .idle || animator.base == .read, !reducesMotion(),
              let cycle = cycles.filter(\.isFlourish).randomElement() else { return }
        play(cycle, loops: cycle.loops)
    }

    /// The cycles this character has, for the motion picker.
    var cycles: [PixelCycle] { PixelCycle.allCases.filter { sheets[$0] != nil && !$0.isGaze } }

    /// Plays `cycle` `loops` times, then goes back to what she was doing.
    func play(_ cycle: PixelCycle, loops: Int = 1) {
        guard sheets[cycle] != nil else { return }
        animator.play(cycle, loops: loops)
        lastAdvance = Date()
        show()
    }

    /// What she does from now on. Something she has no picture for is shown as standing.
    func settle(on wanted: PixelCycle) {
        let next = sheets[wanted] == nil ? .idle : wanted
        guard next != animator.base else { return }
        let woke = animator.base == .sleep && next == .idle
        animator.settle(on: next)
        lastAdvance = Date()
        if woke {
            play(.wave)
        } else {
            show()
        }
    }

    /// The window is being moved by `dx`: a pet runs along.
    func carried(by dx: CGFloat) {
        guard isPet, sheets[.run] != nil else { return }
        if abs(dx) >= 1 { facingLeft = dx < 0 }
        runningUntil = Date().addingTimeInterval(0.25)
        if animator.cycle != .run { play(.run) }
    }

    /// The voice's or the typing's loudness, 0…1.
    func talk(_ level: Double) {
        guard level > 0.08 else { return }
        self.level = level
        talkingUntil = Date().addingTimeInterval(0.25)
    }

    /// Turns toward a look direction in -1…1, with a dead zone so she does not flicker.
    /// A pet only moves its eyes.
    func face(towards x: CGFloat) {
        if isPet {
            let next = Self.gaze(from: gaze, towards: x)
            guard next != gaze else { return }
            gaze = next
            show()
            return
        }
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

    /// Eyes go to a side past 0.25 and come back within 0.15.
    nonisolated static func gaze(from current: Int, towards x: CGFloat) -> Int {
        if x < -0.25 { return -1 }
        if x > 0.25 { return 1 }
        if abs(x) < 0.15 { return 0 }
        return CGFloat(current) * x > 0 ? current : 0
    }

    /// The mouth for a loudness: 0 shut, 1 small, 2 open, 3 wide.
    nonisolated static func mouth(level: Double) -> Int {
        level < 0.12 ? 0 : level < 0.3 ? 1 : level < 0.6 ? 2 : 3
    }

    /// Frame of the talk row at `time`: a pose of four frames, swapped every 0.4 s, and a
    /// mouth in it. Without a loudness to go by, the mouth moves on its own.
    nonisolated static func talkFrame(at time: TimeInterval, level: Double?) -> Int {
        let pose = Int((time / 0.4).rounded(.down)) % 2
        let improvised = [2, 1, 3, 0, 2, 3, 1, 0]
        let shape = level.map { Self.mouth(level: $0) } ?? improvised[Int((time / 0.12).rounded(.down)) % improvised.count]
        return pose * 4 + shape
    }

    /// True while a pet's mouth is driven by the sound instead of by the row's own order.
    private var speaksLive: Bool {
        isPet && animator.cycle == .talk && !animator.isPlaying && sheets[.talk]?.right.count == 8
    }

    private var shownCycle: PixelCycle {
        guard animator.cycle == .idle, gaze != 0 else { return animator.cycle }
        let side: PixelCycle = gaze < 0 ? .gazeLeft : .gazeRight
        return sheets[side] == nil ? .idle : side
    }

    private func tick() {
        let now = Date()
        let elapsed = now.timeIntervalSince(lastAdvance)
        if runningUntil != .distantPast {
            if now <= runningUntil {
                if animator.cycle == .run { animator.loopsLeft = 2 }
            } else {
                // Set down.
                runningUntil = .distantPast
                facingLeft = false
                if animator.cycle == .run {
                    animator.rest()
                    lastAdvance = now
                    show()
                    return
                }
            }
        }
        if reducesMotion() {
            // One still picture per state; what is played on top stays up for a moment.
            guard animator.isPlaying, elapsed >= 1.2 else { return }
            animator.rest()
            lastAdvance = now
            show()
            return
        }
        if speaksLive {
            guard elapsed >= 0.08 else { return }
            lastAdvance = now
            show()
            return
        }
        guard let sheet = sheets[animator.cycle] else {
            animator.rest()
            return
        }
        let bobbing = !isPet && animator.cycle == .idle && isTalking
        guard elapsed >= (bobbing ? 0.12 : sheet.duration(of: animator.frame, in: animator.cycle)) else { return }
        lastAdvance = now
        animator.advance(frameCount: sheet.right.count)
        show()
    }

    private func show() {
        guard let sheet = sheets[shownCycle] ?? sheets[.idle] else { return }
        let frames = facingLeft ? sheet.left : sheet.right
        guard !frames.isEmpty else { return }
        var index = animator.frame
        if speaksLive {
            index = reducesMotion() ? 2 : Self.talkFrame(at: Date().timeIntervalSinceReferenceDate, level: isTalking ? level : nil)
        }
        var rect = spriteRect(for: sheet)
        if !isPet, animator.cycle == .idle, isTalking, animator.frame % 2 == 0 {
            rect.origin.y += spriteScale(for: sheet)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        sprite.contents = frames[min(index, frames.count - 1)]
        sprite.frame = rect
        CATransaction.commit()
    }
}
