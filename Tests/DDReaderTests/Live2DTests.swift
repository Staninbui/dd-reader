import Testing
import Foundation
import AVFoundation
@testable import DDReader

struct Live2DTests {
    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DD-Live2D-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func write(_ text: String, _ path: String, in root: URL) throws {
        let file = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    @Test func emptyFolderIsNotInstalled() throws {
        let library = Live2DLibrary(root: try makeRoot())
        #expect(library.missingRuntime == Live2DLibrary.runtimeFiles)
        #expect(library.models().isEmpty)
        #expect(!library.isInstalled)
    }

    @Test func findsModelsAndTheirSize() throws {
        let root = try makeRoot()
        for file in Live2DLibrary.runtimeFiles { try write("x", file, in: root) }
        try write("{}", "models/Mao/Mao.model3.json", in: root)
        try write("12345", "models/Mao/Mao.moc3", in: root)
        try write("{}", "models/Hiyori/other.model3.json", in: root)
        try write("no model here", "models/Empty/readme.txt", in: root)
        let library = Live2DLibrary(root: root)
        let models = library.models()
        #expect(models.map(\.name) == ["Hiyori", "Mao"])
        #expect(models[0].entry == "models/Hiyori/other.model3.json")
        #expect(models[1].entry == "models/Mao/Mao.model3.json")
        #expect(models[1].bytes == 7)
        #expect(library.url(for: models[1]) == "ddlive2d://local/models/Mao/Mao.model3.json")
        #expect(library.isInstalled)
    }

    @Test func requestPathsStayInsideTheFolder() throws {
        let root = try makeRoot()
        let library = Live2DLibrary(root: root)
        #expect(library.file(forRequestPath: "/models/Mao/Mao.moc3")?.path == root.appendingPathComponent("models/Mao/Mao.moc3").standardizedFileURL.path)
        #expect(library.file(forRequestPath: "/models/Mao%20Pro/a.png")?.lastPathComponent == "a.png")
        #expect(library.file(forRequestPath: "/../secret") == nil)
        #expect(library.file(forRequestPath: "/models/%2E%2E/%2E%2E/secret") == nil)
        #expect(library.file(forRequestPath: "/models/..%2F..%2Fsecret") == nil)
        #expect(library.file(forRequestPath: "/models/..%252F..%252Fsecret") == nil)
        #expect(library.file(forRequestPath: "/.ssh/id") == nil)
        #expect(library.file(forRequestPath: "/") == nil)
    }

    @Test func environmentOverridesTheFolder() {
        let custom = Live2DLibrary.defaultRoot(environment: ["DDREADER_LIVE2D_DIR": "/tmp/l2d"])
        #expect(custom.path == "/tmp/l2d")
        #expect(Live2DLibrary.defaultRoot(environment: [:]).path.hasSuffix("Application Support/DDReader/Live2D"))
    }

    @Test func mimeTypes() {
        #expect(Live2DLibrary.mimeType(for: URL(fileURLWithPath: "/a/index.html")).hasPrefix("text/html"))
        #expect(Live2DLibrary.mimeType(for: URL(fileURLWithPath: "/a/companion.js")).hasPrefix("text/javascript"))
        #expect(Live2DLibrary.mimeType(for: URL(fileURLWithPath: "/a/Mao.model3.json")) == "application/json")
        #expect(Live2DLibrary.mimeType(for: URL(fileURLWithPath: "/a/texture_00.PNG")) == "image/png")
        #expect(Live2DLibrary.mimeType(for: URL(fileURLWithPath: "/a/Mao.moc3")) == "application/octet-stream")
    }

    @Test func lookDirection() {
        let stage = CGRect(x: 100, y: 100, width: 400, height: 600)
        let head = CGPoint(x: 300, y: 100 + 600 * 0.72)
        #expect(Live2DPanelController.lookDirection(mouse: head, stage: stage) == .zero)
        let far = Live2DPanelController.lookDirection(mouse: CGPoint(x: 5000, y: -5000), stage: stage)
        #expect(far == CGPoint(x: 1, y: -1))
        let left = Live2DPanelController.lookDirection(mouse: CGPoint(x: head.x - 300, y: head.y), stage: stage)
        #expect(left.x == -0.5 && left.y == 0)
    }

    @Test func jsStringEscapes() {
        #expect(Live2DPanelController.jsString("ddlive2d://local/models/Mao/Mao.model3.json") == "\"ddlive2d:\\/\\/local\\/models\\/Mao\\/Mao.model3.json\"" ||
                Live2DPanelController.jsString("ddlive2d://local/models/Mao/Mao.model3.json") == "\"ddlive2d://local/models/Mao/Mao.model3.json\"")
        #expect(Live2DPanelController.jsString("a\"b\n') ") == "\"a\\\"b\\n') \"")
    }

    @Test func loudnessEnvelope() {
        let silence = [Float](repeating: 0, count: 480)
        let loud = [Float](repeating: 0.5, count: 480)
        let levels = CompanionSpeaker.envelope(silence + loud, sampleRate: 48_000, window: 0.01)
        #expect(levels.count == 2)
        #expect(levels[0] == 0)
        #expect(levels[1] == 1)
        let quiet = CompanionSpeaker.envelope([Float](repeating: 0.01, count: 480), sampleRate: 48_000, window: 0.01)
        #expect(quiet[0] > 0.2 && quiet[0] < 0.35)
    }

    @Test func monoSamplesFromInt16() throws {
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 22_050, channels: 1, interleaved: true))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2))
        buffer.frameLength = 2
        buffer.int16ChannelData![0][0] = Int16.max
        buffer.int16ChannelData![0][1] = 0
        #expect(CompanionSpeaker.monoSamples(buffer) == [1, 0])
    }

    @Test func docksToTheReadersLowerRightCorner() {
        let host = CGRect(x: 100, y: 50, width: 1000, height: 800)
        let frame = Live2DPanelController.frame(host: host, dock: CGPoint(x: 24, y: 24), height: 450)
        #expect(frame == CGRect(x: 1100 - 24 - 300, y: 74, width: 300, height: 450))
        #expect(Live2DPanelController.dock(host: host, panel: frame) == CGPoint(x: 24, y: 24))
        let wider = CGRect(x: 100, y: 50, width: 1400, height: 800)
        let moved = Live2DPanelController.frame(host: wider, dock: CGPoint(x: 24, y: 24), height: 450)
        #expect(moved.maxX == wider.maxX - 24)
    }

    @Test func reactionMotionPrefersTapGroups() {
        #expect(Live2DPanelController.reactionGroup(in: ["Idle": 3, "TapBody": 4]) == "TapBody")
        #expect(Live2DPanelController.reactionGroup(in: ["Idle": 3, "Flick": 1, "Shake": 2]) == "Flick")
        #expect(Live2DPanelController.reactionGroup(in: ["Idle": 3]) == nil)
        #expect(Live2DPanelController.reactionGroup(in: ["TapBody": 0, "Idle": 2]) == nil)
    }
}
