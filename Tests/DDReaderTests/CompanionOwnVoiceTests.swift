import Foundation
import Testing
@testable import DDReader

/// An installed voice folder whose program is a small shell script, so no model is needed.
/// The script answers a line by what it says: 静 gives no sound, 坏 breaks the program,
/// 慢 sends one piece and waits; anything else is two pieces.
private struct StandInVoices {
    let url: URL

    init(script: String = StandInVoices.script) throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("own-voices-\(UUID().uuidString)")
        let bin = url.appendingPathComponent("venv/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try Data("#".utf8).write(to: url.appendingPathComponent("voice_helper.py"))
        let speech = #"{"seed":"1.wav","text":"你好","keep":["在"]}"#
        try Data(#"{"cat":{"name":"味增","zh":\#(speech),"ja":\#(speech)},"dog":{"name":"旺财","zh":\#(speech)}}"#.utf8)
            .write(to: url.appendingPathComponent("voices.json"))
        let python = bin.appendingPathComponent("python")
        try Data(script.utf8).write(to: python)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: python.path)
    }

    var asked: [String] {
        ((try? String(contentsOf: url.appendingPathComponent("asked.txt"), encoding: .utf8)) ?? "")
            .split(separator: "\n").map(String.init)
    }

    static let script = """
    #!/bin/sh
    echo '{"ready":true}'
    while IFS= read -r line; do
      printf '%s\\n' "$line" >> asked.txt
      id=$(printf '%s' "$line" | sed -n 's/.*"id":\\([0-9]*\\).*/\\1/p')
      case "$line" in
        *'"cancel"'*|*'"warm"'*) ;;
        *静*) echo "{\\"id\\":$id,\\"error\\":\\"no sound\\"}" ;;
        *坏*) exit 3 ;;
        *慢*) echo "{\\"id\\":$id,\\"pcm\\":\\"AAAAQA==\\",\\"rate\\":24000}" ;;
        *) echo "{\\"id\\":$id,\\"pcm\\":\\"AAAAQA==\\",\\"rate\\":24000}"
           echo "{\\"id\\":$id,\\"pcm\\":\\"AMA=\\",\\"rate\\":24000}"
           echo "{\\"id\\":$id,\\"done\\":true}" ;;
      esac
    done
    """
}

private struct NoEngines: AIHTTPTransport {
    func send(_ request: URLRequest) async throws -> (Data, Int) { throw URLError(.cannotConnectToHost) }
}

@MainActor
struct CompanionOwnVoiceTests {
    private func makeVoice(_ helper: OwnVoiceHelper) -> CompanionVoice {
        let settings = FileManager.default.temporaryDirectory.appendingPathComponent("no-settings-\(UUID().uuidString).json")
        return CompanionVoice(settingsURL: settings, transport: NoEngines(), own: helper)
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<100 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(30))
        }
        return condition()
    }

    @Test func answersArriveInAnyCut() {
        let text = Data("{\"ready\":true}\nnoise\n{\"id\":7,\"pcm\":\"AAAAQA==\",\"rate\":24000}\n{\"id\":7,\"done\":true}\n".utf8)
        for size in [1, 5, 1000] {
            let answers = OwnVoiceAnswers()
            var got: [OwnVoiceAnswers.Answer] = []
            for start in stride(from: 0, to: text.count, by: size) {
                got += answers.receive(text.subdata(in: start..<min(start + size, text.count)))
            }
            #expect(got.count == 3)
            #expect(got[1].id == 7)
            #expect(got[1].audio == WAVDecoder.Audio(samples: [0, 0.5], sampleRate: 24000))
            #expect(got[2].done == true)
        }
    }

    @Test func herOwnVoiceComesFirst() {
        #expect(CompanionVoice.plan(mode: .character, language: .chinese, character: nil, own: true) == [.own, .system])
        #expect(CompanionVoice.plan(mode: .character, language: .japanese, character: nil, own: true) == [.own, .voicevox, .system])
        #expect(CompanionVoice.plan(mode: .system, language: .chinese, character: nil, own: true) == [.system])
        #expect(CompanionVoice.plan(mode: .off, language: .chinese, character: nil, own: true).isEmpty)
    }

    @Test func aFolderWithAPartMissingCountsAsNotInstalled() throws {
        let installed = try StandInVoices()
        let folder = OwnVoiceFolder(url: installed.url)
        #expect(folder.speaks("cat", .japanese))
        #expect(folder.speaks("Dog", .chinese))
        #expect(!folder.speaks("dog", .japanese))
        #expect(!folder.speaks("Hiyori", .chinese))
        try FileManager.default.removeItem(at: folder.program)
        #expect(folder.entries().isEmpty)
        let helper = OwnVoiceHelper(folder: installed.url)
        helper.warm()
        #expect(helper.starts == 0)
    }

    @Test func aLineArrivesInPieces() async throws {
        let installed = try StandInVoices()
        let helper = OwnVoiceHelper(folder: installed.url)
        let voice = makeVoice(helper)
        #expect(voice.waits(mode: .character, line: "你好", model: "cat"))
        guard case let .parts(parts, credit) = await voice.render("今天也一起看书吧", model: "cat", mode: .character) else {
            Issue.record("expected pieces")
            return
        }
        #expect(credit == voice.lastCredit)
        #expect(parts.first.samples == [0, 0.5])
        #expect(parts.expected > 1)
        var rest: [Float] = []
        for try await part in parts.rest { rest += part.samples }
        #expect(rest == [-0.5])
        // The next line goes to the same program.
        _ = await voice.render("再来一句", model: "cat", mode: .character)
        #expect(helper.starts == 1)
        helper.quit()
        #expect(!helper.isRunning)
    }

    @Test func withoutSoundTheMacVoiceTakesOver() async throws {
        let installed = try StandInVoices()
        let helper = OwnVoiceHelper(folder: installed.url)
        let voice = makeVoice(helper)
        let quiet = await voice.render("静", model: "cat", mode: .character)
        guard case .system = quiet else {
            Issue.record("expected the macOS voice, got \(quiet)")
            return
        }
        // One bad line does not put her voice aside; a broken program does, for a minute.
        #expect(voice.waits(mode: .character, line: "你好", model: "cat"))
        let broken = await voice.render("坏", model: "cat", mode: .character)
        guard case .system = broken else {
            Issue.record("expected the macOS voice, got \(broken)")
            return
        }
        #expect(!voice.waits(mode: .character, line: "你好", model: "cat"))
    }

    @Test func aProgramThatWasJustLeavingIsStartedAgain() async throws {
        // The first run ends by itself after reading a line, as if its quiet minutes were over.
        let script = StandInVoices.script.replacingOccurrences(
            of: "while IFS=", with: "if [ ! -e once ]; then touch once; read -r line; exit 0; fi\nwhile IFS=")
        let installed = try StandInVoices(script: script)
        let helper = OwnVoiceHelper(folder: installed.url)
        let result = await makeVoice(helper).render("你好", model: "cat", mode: .character)
        guard case .parts = result else {
            Issue.record("expected her own voice, got \(result)")
            return
        }
        #expect(helper.starts == 2)
        helper.quit()
    }

    @Test func stoppingALineTellsTheProgram() async throws {
        let installed = try StandInVoices()
        let helper = OwnVoiceHelper(folder: installed.url)
        let voice = makeVoice(helper)
        guard case let .parts(parts, _) = await voice.render("慢", model: "cat", mode: .character) else {
            Issue.record("expected pieces")
            return
        }
        voice.stop(parts)
        for try await _ in parts.rest { Issue.record("nothing should follow") }
        #expect(await eventually { installed.asked.contains { $0.contains("\"cancel\"") } })
        helper.quit()
    }

    @Test func aProgramThatSaysNothingIsGivenUp() async throws {
        let installed = try StandInVoices(script: "#!/bin/sh\nwhile read -r line; do :; done\n")
        let helper = OwnVoiceHelper(folder: installed.url, patience: 0.3)
        let result = await makeVoice(helper).render("你好", model: "cat", mode: .character)
        guard case .system = result else {
            Issue.record("expected the macOS voice, got \(result)")
            return
        }
        helper.quit()
    }

    @Test func theMouthStaysWithTheSound() {
        var levels: [Float] = [1, 1, 1, 1]
        CompanionSpeaker.fit(&levels, to: 3.2 / 60)
        #expect(levels == [1, 1, 1])
        CompanionSpeaker.fit(&levels, to: 5.0 / 60)
        #expect(levels == [1, 1, 1, 0, 0])
    }

    /// The voices the installer puts in place: all seven characters, and the lines kept ready
    /// are the ones the characters really say.
    @Test func theVoiceBookMatchesTheCharacters() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("Scripts/companion-voice/voices.json"))
        let book = try JSONDecoder().decode([String: OwnVoiceFolder.Entry].self, from: data)
        #expect(Set(book.keys) == Set(PixelLibrary.builtIn.map(\.id)))
        for (id, _) in PixelLibrary.builtIn {
            let persona = CompanionPersona.forModel(id)
            // Their own voices were made for Chinese and Japanese; English has the system's.
            #expect(book[id]?.speech(.english) == nil)
            for language in [CompanionLanguage.chinese, .japanese] {
                let lines = [CompanionNudge.greeting, .selection].map { $0.offlineLine(persona: persona, page: 1, language: language) }
                #expect(book[id]?.speech(language)?.keep == lines, "\(id) \(language)")
                // Her own voice is chosen by what the line is written in.
                #expect(lines.allSatisfy { CompanionLanguage.detect($0) == language })
            }
        }
    }
}
