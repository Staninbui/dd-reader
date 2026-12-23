import Foundation
import Testing
@testable import DDReader

/// Answers by URL path, like the voice engines on this Mac. Unknown paths refuse the connection.
private actor EngineStub: AIHTTPTransport {
    private let routes: [String: (Int, Data)]
    private(set) var requests: [URLRequest] = []

    init(_ routes: [String: (Int, Data)]) { self.routes = routes }

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        requests.append(request)
        guard let path = request.url?.path, let route = routes[path] else { throw URLError(.cannotConnectToHost) }
        return (route.1, route.0)
    }
}

/// A WAV file with the given samples as 16-bit PCM.
private func wav16(_ samples: [Int16], channels: Int = 1, rate: Int = 24000, dataSize: UInt32? = nil,
                   extraChunk: Bool = false) -> Data {
    var data = Data()
    func u32(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    func u16(_ value: UInt16) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    let body = UInt32(samples.count * 2)
    data.append(contentsOf: Array("RIFF".utf8)); u32(36 + body)
    data.append(contentsOf: Array("WAVE".utf8))
    if extraChunk {
        data.append(contentsOf: Array("LIST".utf8)); u32(3); data.append(contentsOf: [1, 2, 3, 0])
    }
    data.append(contentsOf: Array("fmt ".utf8)); u32(16)
    u16(1); u16(UInt16(channels)); u32(UInt32(rate)); u32(UInt32(rate * channels * 2)); u16(UInt16(channels * 2)); u16(16)
    data.append(contentsOf: Array("data".utf8)); u32(dataSize ?? body)
    for sample in samples { u16(UInt16(bitPattern: sample)) }
    return data
}

private func json(_ object: Any) -> Data {
    (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
}

private let speakersJSON = json([
    ["name": "四国めたん", "speaker_uuid": "a", "styles": [["name": "ノーマル", "id": 2], ["name": "ツンツン", "id": 6]]],
    ["name": "春日部つむぎ", "speaker_uuid": "b", "styles": [["name": "ノーマル", "id": 8]]]
])

private func temporaryFile(_ name: String) -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("companion-voice-\(UUID().uuidString)-\(name)")
}

struct CompanionVoiceTests {
    // MARK: WAV

    @Test func sixteenBitMonoIsRead() throws {
        let audio = try #require(WAVDecoder.decode(wav16([0, 16384, -32768, 32767])))
        #expect(audio.sampleRate == 24000)
        #expect(audio.samples.count == 4)
        #expect(audio.samples[1] == 0.5)
        #expect(audio.samples[2] == -1)
        #expect(abs(audio.duration - 4.0 / 24000) < 1e-9)
    }

    @Test func stereoIsMixedDownAndOtherChunksAreSkipped() throws {
        let audio = try #require(WAVDecoder.decode(wav16([16384, 0, -16384, -16384], channels: 2, rate: 32000, extraChunk: true)))
        #expect(audio.sampleRate == 32000)
        #expect(audio.samples == [0.25, -0.5])
    }

    @Test func streamingSizesReadWhatIsThere() throws {
        let unknown = try #require(WAVDecoder.decode(wav16([100, 200, 300], dataSize: 0xFFFF_FFFF)))
        #expect(unknown.samples.count == 3)
        let zero = try #require(WAVDecoder.decode(wav16([100, 200], dataSize: 0)))
        #expect(zero.samples.count == 2)
    }

    @Test func notAWAVIsRefused() {
        #expect(WAVDecoder.decode(Data("{\"message\":\"tts failed\"}".utf8)) == nil)
        #expect(WAVDecoder.decode(Data()) == nil)
    }

    // MARK: Settings

    @Test func enginesAreReachedOnlyOnThisMac() {
        #expect(CompanionVoiceSettings.localURL(nil, fallback: CompanionVoiceSettings.defaultVoicevox)?.port == 50021)
        #expect(CompanionVoiceSettings.localURL("http://localhost:9880", fallback: "")?.host == "localhost")
        #expect(CompanionVoiceSettings.localURL("http://192.168.1.5:9880", fallback: "") == nil)
        #expect(CompanionVoiceSettings.localURL("https://tts.example.com", fallback: "") == nil)
        #expect(CompanionVoiceSettings.localURL("ftp://127.0.0.1", fallback: "") == nil)
    }

    @Test func templateRoundTripsAndCharactersMatchAnyCase() throws {
        let template = CompanionVoiceSettings.template()
        let decoded = try JSONDecoder().decode(CompanionVoiceSettings.self, from: try template.encoded())
        #expect(decoded == template)
        #expect(decoded.character("hiyori")?.voicevoxSpeaker == "春日部つむぎ")
        #expect(decoded.character("MAO")?.voicevoxStyle == "ツンツン")
        #expect(decoded.character("Hiyori")?.gptSoVITS?.isUsable == false)
        #expect(decoded.character("cat")?.voicevoxSpeaker == "猫使ビィ")
        #expect(decoded.character("dog")?.voicevoxSpeaker == "雨晴はう")
    }

    @Test func missingOrBrokenFileMeansDefaults() throws {
        #expect(CompanionVoiceSettings.load(from: temporaryFile("none.json")) == CompanionVoiceSettings())
        let broken = temporaryFile("broken.json")
        try Data("{".utf8).write(to: broken)
        #expect(CompanionVoiceSettings.load(from: broken) == CompanionVoiceSettings())
        let custom = CompanionVoiceSettings.defaultStorageURL(environment: ["DDREADER_COMPANION_VOICES_PATH": "/tmp/v.json"])
        #expect(custom.path == "/tmp/v.json")
    }

    // MARK: Choosing a voice

    @Test func kanaMeansJapanese() {
        #expect(CompanionLanguage.detect("今日も一緒に読もうね！") == .japanese)
        #expect(CompanionLanguage.detect("カタカナ") == .japanese)
        #expect(CompanionLanguage.detect("今天也一起读书吧！") == .chinese)
        #expect(CompanionLanguage.detect("Attention is all you need") == .chinese)
    }

    @Test func planPutsHerOwnVoiceFirstAndTheSystemVoiceLast() {
        let sovits = CompanionVoiceSettings.Character(
            gptSoVITS: .init(gptWeights: nil, sovitsWeights: nil, refAudio: "/v/ref.wav", promptText: "你好", promptLang: "zh", speed: nil))
        let blank = CompanionVoiceSettings.Character(
            gptSoVITS: .init(gptWeights: nil, sovitsWeights: nil, refAudio: "  ", promptText: "", promptLang: "zh", speed: nil))
        #expect(CompanionVoice.plan(mode: .off, language: .chinese, character: sovits).isEmpty)
        #expect(CompanionVoice.plan(mode: .system, language: .japanese, character: sovits) == [.system])
        #expect(CompanionVoice.plan(mode: .character, language: .chinese, character: nil) == [.system])
        #expect(CompanionVoice.plan(mode: .character, language: .chinese, character: blank) == [.system])
        #expect(CompanionVoice.plan(mode: .character, language: .chinese, character: sovits) == [.gptSoVITS, .system])
        #expect(CompanionVoice.plan(mode: .character, language: .japanese, character: nil) == [.voicevox, .system])
        #expect(CompanionVoice.plan(mode: .character, language: .japanese, character: sovits) == [.voicevox, .gptSoVITS, .system])
    }

    @Test func voicevoxStyleFallsBackSensibly() throws {
        let speakers = try JSONDecoder().decode([VoicevoxClient.Speaker].self, from: speakersJSON)
        #expect(VoicevoxClient.styleID(in: speakers, speaker: "四国めたん", style: "ツンツン")?.id == 6)
        #expect(VoicevoxClient.styleID(in: speakers, speaker: "四国めたん", style: "ささやき")?.id == 2)
        let missing = VoicevoxClient.styleID(in: speakers, speaker: "冥鳴ひまり", style: "ノーマル")
        #expect(missing?.id == 2)
        #expect(missing?.credit == "四国めたん")
        #expect(VoicevoxClient.styleID(in: [], speaker: "x", style: "y") == nil)
    }

    // MARK: Requests

    @Test func voicevoxRequestsEncodeTheTextAndSpeed() throws {
        let client = VoicevoxClient(base: try #require(URL(string: "http://127.0.0.1:50021")), transport: EngineStub([:]))
        let query = try #require(client.queryRequest("1+1=2 だよ", style: 8))
        #expect(query.httpMethod == "POST")
        let address = try #require(query.url?.absoluteString)
        #expect(address.hasPrefix("http://127.0.0.1:50021/audio_query?text="))
        #expect(address.contains("1%2B1%3D2"))
        #expect(address.hasSuffix("&speaker=8"))
        let synthesis = try #require(client.synthesisRequest(query: json(["speedScale": 1.0, "accent_phrases": []]), style: 8, speed: 1.2))
        #expect(synthesis.url?.absoluteString == "http://127.0.0.1:50021/synthesis?speaker=8")
        #expect(synthesis.value(forHTTPHeaderField: "Content-Type") == "application/json")
        let body = try #require(synthesis.httpBody.flatMap { try JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        #expect(body["speedScale"] as? Double == 1.2)
    }

    @Test func gptSoVITSRequestNamesTheReferenceVoice() throws {
        let client = GPTSoVITSClient(base: try #require(URL(string: "http://127.0.0.1:9880")), transport: EngineStub([:]))
        let voice = CompanionVoiceSettings.SoVITS(gptWeights: "/m/a.ckpt", sovitsWeights: "", refAudio: "/m/ref.wav",
                                                  promptText: "今天天气不错", promptLang: "ZH", speed: 1.1)
        let request = try client.ttsRequest("你好呀", language: .chinese, voice: voice)
        #expect(request.url?.absoluteString == "http://127.0.0.1:9880/tts")
        let body = try #require(request.httpBody.flatMap { try JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        #expect(body["text"] as? String == "你好呀")
        #expect(body["text_lang"] as? String == "zh")
        #expect(body["ref_audio_path"] as? String == "/m/ref.wav")
        #expect(body["prompt_text"] as? String == "今天天气不错")
        #expect(body["prompt_lang"] as? String == "zh")
        #expect(body["media_type"] as? String == "wav")
        #expect(body["streaming_mode"] as? Bool == false)
        #expect(body["speed_factor"] as? Double == 1.1)
        let weights = client.weightRequests(voice)
        #expect(weights.count == 1)
        #expect(weights.first?.url?.absoluteString == "http://127.0.0.1:9880/set_gpt_weights?weights_path=/m/a.ckpt")
    }

    // MARK: Rendering

    @MainActor
    @Test func japaneseLinesUseVoicevoxWithItsCredit() async throws {
        let stub = EngineStub([
            "/speakers": (200, speakersJSON),
            "/audio_query": (200, json(["speedScale": 1.0])),
            "/synthesis": (200, wav16([0, 1000, -1000]))
        ])
        let voice = CompanionVoice(settingsURL: temporaryFile("none.json"), transport: stub)
        let result = await voice.render("今日も一緒に読もうね！", model: "Hiyori", mode: .character)
        guard case let .audio(audio, credit) = result else {
            Issue.record("expected audio, got \(result)")
            return
        }
        #expect(audio.samples.count == 3)
        #expect(credit == "VOICEVOX:春日部つむぎ")
        #expect(voice.lastCredit == credit)
        let paths = await stub.requests.compactMap { $0.url?.path }
        #expect(paths == ["/speakers", "/audio_query", "/synthesis"])
    }

    @MainActor
    @Test func aMissingEngineFallsBackToTheSystemVoiceAndRests() async throws {
        let stub = EngineStub([:])
        let voice = CompanionVoice(settingsURL: temporaryFile("none.json"), transport: stub)
        let profile = CompanionVoiceProfile.forModel("Mao")
        let first = await voice.render("ふん、別に。", model: "Mao", mode: .character)
        #expect(first == .system(language: "ja-JP", pitch: profile.pitch, rate: profile.rate))
        #expect(voice.lastCredit == "系统语音")
        _ = await voice.render("ふん。", model: "Mao", mode: .character)
        // The engine that refused is skipped for a while, so only the first line asked it.
        let asked = await stub.requests.count
        #expect(asked == 1)
        #expect(!voice.waits(mode: .character, line: "ふん。", model: "Mao"))
    }

    @MainActor
    @Test func chineseLinesWithoutGPTSoVITSUseTheSystemVoice() async throws {
        let voice = CompanionVoice(settingsURL: temporaryFile("none.json"), transport: EngineStub([:]))
        let result = await voice.render("今天也一起读书吧！", model: "Haru", mode: .character)
        #expect(result == .system(language: "zh-CN", pitch: CompanionVoiceProfile.forModel("Haru").pitch,
                                  rate: CompanionVoiceProfile.forModel("Haru").rate))
        let quiet = await voice.render("好", model: "Haru", mode: .off)
        #expect(quiet == .silent)
    }

    @MainActor
    @Test func gptSoVITSLoadsHerWeightsOnceThenSpeaks() async throws {
        let file = temporaryFile("voices.json")
        var settings = CompanionVoiceSettings.template()
        settings.characters?["Hiyori"]?.gptSoVITS = .init(gptWeights: "/m/h.ckpt", sovitsWeights: "/m/h.pth", refAudio: "/m/h.wav",
                                                           promptText: "你好", promptLang: "zh", speed: nil)
        try settings.encoded().write(to: file)
        let stub = EngineStub([
            "/set_gpt_weights": (200, json(["message": "success"])),
            "/set_sovits_weights": (200, json(["message": "success"])),
            "/tts": (200, wav16([1, 2, 3, 4]))
        ])
        let voice = CompanionVoice(settingsURL: file, transport: stub)
        #expect(voice.waits(mode: .character, line: "你好", model: "Hiyori"))
        _ = await voice.render("你好", model: "Hiyori", mode: .character)
        let result = await voice.render("再见", model: "Hiyori", mode: .character)
        guard case .audio(_, let credit) = result else {
            Issue.record("expected audio, got \(result)")
            return
        }
        #expect(credit == "GPT-SoVITS")
        let paths = await stub.requests.compactMap { $0.url?.path }
        #expect(paths == ["/set_gpt_weights", "/set_sovits_weights", "/tts", "/tts"])
    }

    @MainActor
    @Test func settingsFileIsCreatedFromTheTemplate() throws {
        let file = temporaryFile("new.json")
        let voice = CompanionVoice(settingsURL: file, transport: EngineStub([:]))
        #expect(try voice.prepareSettingsFile() == file)
        #expect(CompanionVoiceSettings.load(from: file) == CompanionVoiceSettings.template())
    }

    // MARK: Pacing and language

    @Test func balloonKeepsPaceWithTheVoice() {
        #expect(CompanionBubble.typingRate(characters: 20, duration: nil) == 30)
        #expect(CompanionBubble.typingRate(characters: 20, duration: 4) == 5)
        #expect(CompanionBubble.typingRate(characters: 2, duration: 10) == 4)
        #expect(CompanionBubble.typingRate(characters: 300, duration: 1) == 30)
    }

    @Test func systemVoiceDurationGrowsWithTheLine() {
        let short = CompanionSpeaker.estimatedDuration(of: "好的", rate: 0.5)
        let long = CompanionSpeaker.estimatedDuration(of: String(repeating: "好", count: 30), rate: 0.5)
        #expect(short > 0)
        #expect(long > short)
        #expect(CompanionSpeaker.estimatedDuration(of: "好的好的", rate: 0.6) < CompanionSpeaker.estimatedDuration(of: "好的好的", rate: 0.4))
    }

    @Test func aLanguageWithNoVoiceIsNotReadByAnotherLanguage() {
        #expect(CompanionSpeaker.voice(for: "zz-ZZ") == nil)
        if let voice = CompanionSpeaker.voice(for: "ja-JP") {
            #expect(voice.language.hasPrefix("ja"))
        }
        let japanese = CompanionSpeaker.missingVoiceMessage(language: "ja-JP")
        #expect(japanese.contains("日语"))
        #expect(japanese.contains("管理嗓音"))
        #expect(CompanionSpeaker.missingVoiceMessage(language: "zh-CN").contains("中文"))
    }

    @Test func japaneseModeAsksForJapaneseReplies() {
        let persona = CompanionPersona.forModel("Hiyori")
        #expect(CompanionPrompt.system(persona: persona, language: .japanese).contains(CompanionLanguage.japanese.promptRule))
        #expect(CompanionPrompt.system(persona: persona).contains(CompanionLanguage.chinese.promptRule))
        let messages = CompanionPrompt.messages(persona: persona, context: .init(pageNumber: 1, pageCount: 1, pageText: "x", selection: ""),
                                                history: [], userLine: "hi", nudge: nil, local: true, language: .japanese)
        #expect(messages[0].content.contains("日语"))
        let greeting = CompanionNudge.greeting.offlineLine(persona: persona, page: 1, language: .japanese)
        #expect(greeting.contains("日和"))
        #expect(CompanionLanguage.detect(greeting) == .japanese)
    }

    /// Typing to her, or closing the balloon, tidies up the listener. That must not reach for
    /// the microphone: macOS would ask for it and freeze the app until it is answered.
    @MainActor
    @Test func tidyingUpDoesNotTouchTheMicrophone() {
        let listener = CompanionListener()
        listener.cancel()
        #expect(!listener.usesMicrophone)
        var heard: String?
        listener.stop { heard = $0 }
        #expect(heard == "")
        #expect(!listener.usesMicrophone)
    }
}
