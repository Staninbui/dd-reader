import Foundation

/// The language she speaks in. Her replies are asked for in it, and it picks the voice engine.
enum CompanionLanguage: String, CaseIterable, Sendable {
    case chinese = "zh"
    case japanese = "ja"
    case english = "en"

    var title: String {
        switch self {
        case .chinese: "中文" // kept: each language is named in itself
        case .japanese: "日本語" // kept
        case .english: "English"
        }
    }

    /// Until the reader picks one, she speaks the language of the menus.
    static var firstChoice: CompanionLanguage {
        switch AppLanguage.current {
        case .simplified, .traditional: .chinese
        case .japanese: .japanese
        case .english: .english
        }
    }

    /// What a line in Latin letters is read as while she speaks this language: English when she
    /// speaks it or the app's own messages are in it.
    var latin: CompanionLanguage { self == .english || AppLanguage.current == .english ? .english : .chinese }

    /// The macOS voice used when no engine of her own is running.
    var systemVoice: String {
        switch self {
        case .chinese: "zh-CN"
        case .japanese: "ja-JP"
        case .english: "en-US"
        }
    }

    /// The line in her instructions that sets the language of her replies.
    var promptRule: String {
        switch self {
        // kept: begin, for the model
        case .chinese:
            AppLanguage.current == .traditional ? "用繁体中文，用词照台湾的习惯。原文是英文时，术语保留英文。" : "用简体中文。原文是英文时，术语保留英文。"
        case .japanese: "用自然的日语口语回答，适合朗读，不要用罗马字。原文是英文时，术语保留英文。"
        case .english: "用自然的英语口语回答，适合朗读，不要夹中文。"
        // kept: end
        }
    }

    /// What a line is written in: any kana makes it Japanese. `latin` is what a line without
    /// Chinese or Japanese is; an English line may quote a few characters of the book.
    static func detect(_ text: String, latin: CompanionLanguage = .chinese) -> CompanionLanguage {
        if latin == .english {
            let wide = text.unicodeScalars.filter { LanguageDetector.isCJK($0) }.count
            let letters = text.unicodeScalars.filter { $0.properties.isAlphabetic }.count - wide
            if letters > wide * 3 { return .english }
        }
        let kana = text.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) || (0x31F0...0x31FF).contains($0.value) }
        return kana ? .japanese : .chinese
    }
}

/// The language the reader speaks to her in, for push-to-talk.
enum CompanionHearing: String, CaseIterable, Sendable {
    case chinese = "zh-CN"
    case japanese = "ja-JP"
    case english = "en-US"

    var title: String {
        switch self {
        case .chinese: "中文" // kept: each language is named in itself
        case .japanese: "日本語" // kept
        case .english: "English"
        }
    }

    /// Until the reader picks one, she listens for the language of the menus.
    static var firstChoice: CompanionHearing {
        switch AppLanguage.current {
        case .simplified, .traditional: .chinese
        case .japanese: .japanese
        case .english: .english
        }
    }
}

/// Whether and how she reads her lines out.
enum CompanionVoiceMode: String, CaseIterable, Sendable {
    case off
    case system
    case character

    var title: String {
        switch self {
        case .off: tr("不出声")
        case .system: tr("系统语音")
        case .character: tr("角色声线（在本机生成，没装就用系统语音）")
        }
    }
}

/// Each sample character's default voice.
struct CompanionVoiceProfile: Equatable, Sendable {
    /// VOICEVOX character and style that suit her.
    let voicevoxSpeaker: String
    let voicevoxStyle: String
    /// macOS voice adjustments, so the three do not sound the same.
    let pitch: Float
    let rate: Float

    static func forModel(_ model: String) -> CompanionVoiceProfile {
        // kept: begin, VOICEVOX's own names
        switch model.lowercased() {
        case "hiyori": CompanionVoiceProfile(voicevoxSpeaker: "春日部つむぎ", voicevoxStyle: "ノーマル", pitch: 1.35, rate: 0.53)
        case "mao": CompanionVoiceProfile(voicevoxSpeaker: "四国めたん", voicevoxStyle: "ツンツン", pitch: 1.25, rate: 0.5)
        case "haru": CompanionVoiceProfile(voicevoxSpeaker: "冥鳴ひまり", voicevoxStyle: "ノーマル", pitch: 1.1, rate: 0.46)
        case "cat": CompanionVoiceProfile(voicevoxSpeaker: "猫使ビィ", voicevoxStyle: "ノーマル", pitch: 1.4, rate: 0.5)
        case "dog": CompanionVoiceProfile(voicevoxSpeaker: "雨晴はう", voicevoxStyle: "ノーマル", pitch: 1.3, rate: 0.54)
        case "ella", "catgirl": CompanionVoiceProfile(voicevoxSpeaker: "東北ずん子", voicevoxStyle: "ノーマル", pitch: 1.25, rate: 0.47)
        case "ellie", "doggirl": CompanionVoiceProfile(voicevoxSpeaker: "満別花丸", voicevoxStyle: "ノーマル", pitch: 1.35, rate: 0.55)
        case "turing": CompanionVoiceProfile(voicevoxSpeaker: "ナースロボ＿タイプＴ", voicevoxStyle: "ノーマル", pitch: 1.05, rate: 0.5)
        case "yuanbao": CompanionVoiceProfile(voicevoxSpeaker: "栗田まろん", voicevoxStyle: "ノーマル", pitch: 1.15, rate: 0.42)
        case "doctor": CompanionVoiceProfile(voicevoxSpeaker: "ちび式じい", voicevoxStyle: "ノーマル", pitch: 0.75, rate: 0.45)
        default: CompanionVoiceProfile(voicevoxSpeaker: "ずんだもん", voicevoxStyle: "ノーマル", pitch: 1.2, rate: 0.5)
        }
        // kept: end
    }
}

/// The reader's voice setup, in companion-voices.json. Engines are reached only on this Mac.
struct CompanionVoiceSettings: Codable, Equatable, Sendable {
    struct SoVITS: Codable, Equatable, Sendable {
        /// Optional: loaded into the server when she starts speaking, so each character can have her own.
        var gptWeights: String?
        var sovitsWeights: String?
        /// A 3 to 10 second clip of the voice, and exactly what is said in it.
        var refAudio: String
        var promptText: String
        var promptLang: String
        var speed: Double?

        var isUsable: Bool { !refAudio.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    struct Character: Codable, Equatable, Sendable {
        var gptSoVITS: SoVITS?
        var voicevoxSpeaker: String?
        var voicevoxStyle: String?
        var voicevoxSpeed: Double?
    }

    var gptSoVITSURL: String?
    var voicevoxURL: String?
    var characters: [String: Character]?

    static let defaultGPTSoVITS = "http://127.0.0.1:9880"
    static let defaultVoicevox = "http://127.0.0.1:50021"

    static func defaultStorageURL(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let custom = environment["DDREADER_COMPANION_VOICES_PATH"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !custom.isEmpty {
            return URL(fileURLWithPath: custom)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("DDReader/companion-voices.json")
    }

    static func load(from url: URL) -> CompanionVoiceSettings {
        guard let data = try? Data(contentsOf: url),
              let settings = try? JSONDecoder().decode(CompanionVoiceSettings.self, from: data) else { return CompanionVoiceSettings() }
        return settings
    }

    /// An engine address, only if it is on this Mac. Anything else is ignored, so a line
    /// she says never leaves the computer.
    static func localURL(_ string: String?, fallback: String) -> URL? {
        let text = string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let url = URL(string: text.isEmpty ? fallback : text),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              AIEndpoint.isLocal(url) else { return nil }
        return url
    }

    var gptSoVITSEndpoint: URL? { Self.localURL(gptSoVITSURL, fallback: Self.defaultGPTSoVITS) }
    var voicevoxEndpoint: URL? { Self.localURL(voicevoxURL, fallback: Self.defaultVoicevox) }

    func character(_ model: String) -> Character? {
        characters?.first { $0.key.caseInsensitiveCompare(model) == .orderedSame }?.value
    }

    /// The file "编辑声线设置…" creates: every sample and pixel character with her VOICEVOX voice and
    /// an empty GPT-SoVITS entry to fill in.
    static func template() -> CompanionVoiceSettings {
        var characters: [String: Character] = [:]
        for model in ["Hiyori", "Mao", "Haru"] + PixelLibrary.builtIn.map(\.id) {
            let profile = CompanionVoiceProfile.forModel(model)
            characters[model] = Character(
                gptSoVITS: SoVITS(gptWeights: "", sovitsWeights: "", refAudio: "", promptText: "", promptLang: "zh", speed: 1.0),
                voicevoxSpeaker: profile.voicevoxSpeaker, voicevoxStyle: profile.voicevoxStyle, voicevoxSpeed: 1.0)
        }
        return CompanionVoiceSettings(gptSoVITSURL: defaultGPTSoVITS, voicevoxURL: defaultVoicevox, characters: characters)
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}

enum CompanionVoiceError: Error, Equatable, Sendable {
    case unreachable
    case http(Int)
    case badAudio
    case notConfigured
}

/// Reads a WAV file into mono samples. Engines answer with 16-bit PCM, but 8, 24 and
/// 32-bit integer and 32 or 64-bit float are read too.
enum WAVDecoder {
    struct Audio: Equatable, Sendable {
        let samples: [Float]
        let sampleRate: Double

        var duration: TimeInterval { sampleRate > 0 ? Double(samples.count) / sampleRate : 0 }
    }

    static func decode(_ data: Data) -> Audio? {
        let bytes = [UInt8](data)
        guard bytes.count >= 12, ascii(bytes, 0) == "RIFF", ascii(bytes, 8) == "WAVE" else { return nil }
        var offset = 12
        var format: (code: Int, channels: Int, rate: Int, bits: Int)?
        var body: Range<Int>?
        while offset + 8 <= bytes.count {
            let id = ascii(bytes, offset)
            let start = offset + 8
            // Streaming writers leave the size as 0 or 0xFFFFFFFF; read what is there.
            var size = min(Int(u32(bytes, offset + 4)), bytes.count - start)
            if id == "data", size == 0 { size = bytes.count - start }
            if id == "fmt ", size >= 16 {
                var code = Int(u16(bytes, start))
                if code == 0xFFFE, size >= 26 { code = Int(u16(bytes, start + 24)) }
                format = (code, Int(u16(bytes, start + 2)), Int(u32(bytes, start + 4)), Int(u16(bytes, start + 14)))
            } else if id == "data" {
                body = start..<(start + size)
            }
            if format != nil, body != nil { break }
            offset = start + size + (size & 1)
        }
        guard let format, let body, format.channels > 0, format.rate > 0, format.bits % 8 == 0, format.bits > 0 else { return nil }
        let width = format.bits / 8
        let frameBytes = width * format.channels
        let frames = body.count / frameBytes
        var samples = [Float]()
        samples.reserveCapacity(frames)
        for frame in 0..<frames {
            var sum: Float = 0
            for channel in 0..<format.channels {
                guard let value = sample(bytes, at: body.lowerBound + frame * frameBytes + channel * width,
                                         code: format.code, bits: format.bits) else { return nil }
                sum += value
            }
            samples.append(sum / Float(format.channels))
        }
        return Audio(samples: samples, sampleRate: Double(format.rate))
    }

    private static func sample(_ bytes: [UInt8], at index: Int, code: Int, bits: Int) -> Float? {
        switch (code, bits) {
        case (1, 8): return (Float(bytes[index]) - 128) / 128
        case (1, 16): return Float(Int16(bitPattern: u16(bytes, index))) / 32768
        case (1, 24):
            let raw = UInt32(bytes[index]) << 8 | UInt32(bytes[index + 1]) << 16 | UInt32(bytes[index + 2]) << 24
            return Float(Int32(bitPattern: raw) >> 8) / 8_388_608
        case (1, 32): return Float(Double(Int32(bitPattern: u32(bytes, index))) / 2_147_483_648)
        case (3, 32): return Float(bitPattern: u32(bytes, index))
        case (3, 64): return Float(Double(bitPattern: UInt64(u32(bytes, index)) | UInt64(u32(bytes, index + 4)) << 32))
        default: return nil
        }
    }

    private static func ascii(_ bytes: [UInt8], _ offset: Int) -> String {
        guard offset + 4 <= bytes.count else { return "" }
        return String(decoding: bytes[offset..<(offset + 4)], as: UTF8.self)
    }

    private static func u16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
    }

    private static func u32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8 | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
    }
}

/// Query items with "+" escaped too, which URLComponents leaves alone.
private func queryURL(_ base: URL, path: String, _ items: [(String, String)]) -> URL? {
    var allowed = CharacterSet.urlQueryAllowed
    allowed.remove(charactersIn: "+&=?")
    guard var components = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false) else { return nil }
    components.percentEncodedQuery = items.map { name, value in
        "\(name)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")"
    }.joined(separator: "&")
    return components.url
}

private func fetch(_ request: URLRequest, with transport: any AIHTTPTransport) async throws -> Data {
    let response: (data: Data, status: Int)
    do {
        response = try await transport.send(request)
    } catch let error as URLError {
        if error.code == .cancelled { throw CancellationError() }
        throw CompanionVoiceError.unreachable
    }
    guard response.status == 200 else { throw CompanionVoiceError.http(response.status) }
    return response.data
}

/// VOICEVOX's engine (the VOICEVOX app runs it while open). Japanese text only.
struct VoicevoxClient: Sendable {
    let base: URL
    let transport: any AIHTTPTransport

    struct Speaker: Decodable, Equatable, Sendable {
        struct Style: Decodable, Equatable, Sendable {
            let name: String
            let id: Int
        }
        let name: String
        let styles: [Style]
    }

    /// The style to use: the named character and style, else that character's first
    /// style, else the first voice the engine has.
    static func styleID(in speakers: [Speaker], speaker: String, style: String) -> (id: Int, credit: String)? {
        let named = speakers.first { $0.name == speaker } ?? speakers.first { $0.name.contains(speaker) || speaker.contains($0.name) }
        if let named, let chosen = named.styles.first(where: { $0.name == style }) ?? named.styles.first {
            return (chosen.id, named.name)
        }
        guard let first = speakers.first(where: { !$0.styles.isEmpty }) else { return nil }
        return (first.styles[0].id, first.name)
    }

    func speakers() async throws -> [Speaker] {
        var request = URLRequest(url: base.appendingPathComponent("speakers"))
        request.timeoutInterval = 5
        let data = try await fetch(request, with: transport)
        guard let list = try? JSONDecoder().decode([Speaker].self, from: data) else { throw CompanionVoiceError.badAudio }
        return list
    }

    func queryRequest(_ text: String, style: Int) -> URLRequest? {
        guard let url = queryURL(base, path: "audio_query", [("text", text), ("speaker", String(style))]) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        return request
    }

    func synthesisRequest(query: Data, style: Int, speed: Double?) -> URLRequest? {
        guard let url = queryURL(base, path: "synthesis", [("speaker", String(style))]) else { return nil }
        var body = query
        if let speed, var object = (try? JSONSerialization.jsonObject(with: query)) as? [String: Any] {
            object["speedScale"] = speed
            body = (try? JSONSerialization.data(withJSONObject: object)) ?? query
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("audio/wav", forHTTPHeaderField: "Accept")
        request.httpBody = body
        return request
    }

    func synthesize(_ text: String, style: Int, speed: Double?) async throws -> Data {
        guard let first = queryRequest(text, style: style) else { throw CompanionVoiceError.notConfigured }
        let query = try await fetch(first, with: transport)
        guard let second = synthesisRequest(query: query, style: style, speed: speed) else { throw CompanionVoiceError.notConfigured }
        return try await fetch(second, with: transport)
    }
}

/// GPT-SoVITS's api_v2.py server (python api_v2.py -a 127.0.0.1 -p 9880).
struct GPTSoVITSClient: Sendable {
    let base: URL
    let transport: any AIHTTPTransport

    private struct Body: Encodable {
        let text: String
        let textLang: String
        let refAudioPath: String
        let promptText: String
        let promptLang: String
        let textSplitMethod = "cut5"
        let batchSize = 1
        let speedFactor: Double
        let mediaType = "wav"
        let streamingMode = false

        enum CodingKeys: String, CodingKey {
            case text
            case textLang = "text_lang"
            case refAudioPath = "ref_audio_path"
            case promptText = "prompt_text"
            case promptLang = "prompt_lang"
            case textSplitMethod = "text_split_method"
            case batchSize = "batch_size"
            case speedFactor = "speed_factor"
            case mediaType = "media_type"
            case streamingMode = "streaming_mode"
        }
    }

    func ttsRequest(_ text: String, language: CompanionLanguage, voice: CompanionVoiceSettings.SoVITS) throws -> URLRequest {
        let body = Body(text: text, textLang: language.rawValue, refAudioPath: voice.refAudio,
                        promptText: voice.promptText, promptLang: voice.promptLang.lowercased(),
                        speedFactor: voice.speed ?? 1.0)
        var request = URLRequest(url: base.appendingPathComponent("tts"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        return request
    }

    /// Requests that load her own model weights, for the paths that are filled in.
    func weightRequests(_ voice: CompanionVoiceSettings.SoVITS) -> [URLRequest] {
        [("set_gpt_weights", voice.gptWeights), ("set_sovits_weights", voice.sovitsWeights)].compactMap { path, value in
            guard let value = value?.trimmingCharacters(in: .whitespaces), !value.isEmpty,
                  let url = queryURL(base, path: path, [("weights_path", value)]) else { return nil }
            var request = URLRequest(url: url)
            request.timeoutInterval = 120
            return request
        }
    }

    func loadWeights(_ voice: CompanionVoiceSettings.SoVITS) async throws {
        for request in weightRequests(voice) {
            _ = try await fetch(request, with: transport)
        }
    }

    func synthesize(_ text: String, language: CompanionLanguage, voice: CompanionVoiceSettings.SoVITS) async throws -> Data {
        try await fetch(try ttsRequest(text, language: language, voice: voice), with: transport)
    }
}

/// Turns one of her lines into sound with the best voice that is running.
@MainActor
final class CompanionVoice {
    enum Engine: Equatable, Sendable {
        /// The pixel characters' own voices, spoken by the program DD Reader runs itself.
        case own
        case gptSoVITS
        case voicevox
        case system
    }

    enum Rendition: Equatable, Sendable {
        /// Audio from an engine, and the credit to show for it.
        case audio(WAVDecoder.Audio, credit: String)
        /// The beginning of a line whose other pieces follow while she speaks.
        case parts(CompanionVoiceParts, credit: String)
        case system(language: String, pitch: Float, rate: Float)
        case silent
    }

    private let settingsURL: URL
    private let transport: any AIHTTPTransport
    private let own: OwnVoiceHelper
    private var voicevoxSpeakers: [VoicevoxClient.Speaker]?
    private var loadedWeights: CompanionVoiceSettings.SoVITS?
    /// An engine that just refused the connection is skipped for a minute, so a line is not held up.
    private var resting: [Engine: Date] = [:]
    static let rest: TimeInterval = 60
    /// What spoke the last line, for the menu.
    private(set) var lastCredit = ""

    init(settingsURL: URL = CompanionVoiceSettings.defaultStorageURL(),
         transport: any AIHTTPTransport = URLSessionAITransport(timeout: 40),
         own: OwnVoiceHelper? = nil) {
        self.settingsURL = settingsURL
        self.transport = transport
        self.own = own ?? OwnVoiceHelper()
    }

    var storageURL: URL { settingsURL }

    /// The engines to try for one line, best first. A pixel character's own voice comes first
    /// where it is installed. Then Chinese goes to GPT-SoVITS when it is set up for her, and
    /// Japanese goes to VOICEVOX first. The macOS voice is always last.
    nonisolated static func plan(mode: CompanionVoiceMode, language: CompanionLanguage,
                                 character: CompanionVoiceSettings.Character?, own: Bool = false) -> [Engine] {
        switch mode {
        case .off: return []
        case .system: return [.system]
        case .character:
            let first: [Engine] = own ? [.own] : []
            let sovits: [Engine] = character?.gptSoVITS?.isUsable == true ? [.gptSoVITS] : []
            switch language {
            case .chinese: return first + sovits + [.system]
            case .japanese: return first + [.voicevox] + sovits + [.system]
            // Her own voices were made for Chinese and Japanese only.
            case .english: return sovits + [.system]
            }
        }
    }

    /// Gets her own voice ready when she is about to say something, so the line comes sooner.
    func warm(mode: CompanionVoiceMode, language: CompanionLanguage, model: String) {
        guard mode == .character, !isResting(.own), own.folder.speaks(model, language) else { return }
        own.warm()
    }

    /// Frees the memory her own voice takes.
    func rest() { own.quit() }

    /// Ends a line that arrives in pieces, wherever it is. Safe after it is over.
    func stop(_ parts: CompanionVoiceParts) { own.cancel(parts.id) }

    /// True when the first engine has to make the sound first, so the line takes a moment to arrive.
    func waits(mode: CompanionVoiceMode, line: String, model: String, latin: CompanionLanguage = .chinese) -> Bool {
        let settings = CompanionVoiceSettings.load(from: settingsURL)
        let language = CompanionLanguage.detect(line, latin: latin)
        let plan = Self.plan(mode: mode, language: language, character: settings.character(model),
                             own: own.folder.speaks(model, language))
        return plan.first.map { $0 != .system && !isResting($0) } ?? false
    }

    func render(_ line: String, model: String, mode: CompanionVoiceMode, latin: CompanionLanguage = .chinese) async -> Rendition {
        let settings = CompanionVoiceSettings.load(from: settingsURL)
        let character = settings.character(model)
        let language = CompanionLanguage.detect(line, latin: latin)
        let profile = CompanionVoiceProfile.forModel(model)
        let plan = Self.plan(mode: mode, language: language, character: character,
                             own: own.folder.speaks(model, language))
        for engine in plan where !isResting(engine) {
            if Task.isCancelled { return .silent }
            switch engine {
            case .own:
                if let parts = await ownVoice(line, model: model, language: language) { return parts }
            case .system:
                lastCredit = tr("系统语音")
                return .system(language: language.systemVoice, pitch: profile.pitch, rate: profile.rate)
            case .voicevox:
                guard let base = settings.voicevoxEndpoint else { continue }
                if let audio = await voicevox(line, base: base, character: character, profile: profile) { return audio }
            case .gptSoVITS:
                guard let base = settings.gptSoVITSEndpoint, let voice = character?.gptSoVITS, voice.isUsable else { continue }
                if let audio = await gptSoVITS(line, base: base, language: language, voice: voice) { return audio }
            }
        }
        return .silent
    }

    private func isResting(_ engine: Engine) -> Bool {
        guard let since = resting[engine] else { return false }
        return Date().timeIntervalSince(since) < Self.rest
    }

    private func failed(_ engine: Engine, _ error: any Error) {
        NSLog("Companion voice %@: %@", String(describing: engine), String(describing: error))
        if (error as? CompanionVoiceError) == .unreachable { resting[engine] = Date() }
    }

    private func ownVoice(_ line: String, model: String, language: CompanionLanguage) async -> Rendition? {
        // Her voice learned from Simplified text, and the lines kept ready are in it.
        let (id, sound) = own.say(language == .chinese ? Script.simplified(line) : line, voice: model, language: language)
        do {
            guard let first = try await Self.first(of: sound) else {
                // No sound and no error: the line was called off.
                if Task.isCancelled { own.cancel(id) } else { failed(.own, CompanionVoiceError.badAudio) }
                return nil
            }
            lastCredit = tr("角色自己的声音（本机生成）")
            let expected = max(first.duration, Double(line.count) / (language == .japanese ? 7 : 4.5))
            return .parts(CompanionVoiceParts(id: id, first: first, rest: sound, expected: expected), credit: lastCredit)
        } catch {
            failed(.own, error)
            return nil
        }
    }

    private nonisolated static func first(of sound: AsyncThrowingStream<WAVDecoder.Audio, any Error>) async throws -> WAVDecoder.Audio? {
        for try await part in sound { return part }
        return nil
    }

    private func voicevox(_ line: String, base: URL, character: CompanionVoiceSettings.Character?,
                          profile: CompanionVoiceProfile) async -> Rendition? {
        let client = VoicevoxClient(base: base, transport: transport)
        do {
            let speakers: [VoicevoxClient.Speaker]
            if let cached = voicevoxSpeakers {
                speakers = cached
            } else {
                speakers = try await client.speakers()
                voicevoxSpeakers = speakers
            }
            guard let style = VoicevoxClient.styleID(in: speakers, speaker: character?.voicevoxSpeaker ?? profile.voicevoxSpeaker,
                                                     style: character?.voicevoxStyle ?? profile.voicevoxStyle) else {
                throw CompanionVoiceError.notConfigured
            }
            let data = try await client.synthesize(line, style: style.id, speed: character?.voicevoxSpeed)
            guard let audio = WAVDecoder.decode(data) else { throw CompanionVoiceError.badAudio }
            lastCredit = "VOICEVOX:\(style.credit)"
            return .audio(audio, credit: lastCredit)
        } catch {
            if (error as? CompanionVoiceError) == .unreachable { voicevoxSpeakers = nil }
            failed(.voicevox, error)
            return nil
        }
    }

    private func gptSoVITS(_ line: String, base: URL, language: CompanionLanguage,
                           voice: CompanionVoiceSettings.SoVITS) async -> Rendition? {
        let client = GPTSoVITSClient(base: base, transport: transport)
        do {
            if loadedWeights?.gptWeights != voice.gptWeights || loadedWeights?.sovitsWeights != voice.sovitsWeights {
                try await client.loadWeights(voice)
                loadedWeights = voice
            }
            let data = try await client.synthesize(line, language: language, voice: voice)
            guard let audio = WAVDecoder.decode(data) else { throw CompanionVoiceError.badAudio }
            lastCredit = "GPT-SoVITS"
            return .audio(audio, credit: lastCredit)
        } catch {
            if (error as? CompanionVoiceError) == .unreachable { loadedWeights = nil }
            failed(.gptSoVITS, error)
            return nil
        }
    }

    /// Writes the template if there is no file yet, and returns where it is.
    func prepareSettingsFile() throws -> URL {
        if !FileManager.default.fileExists(atPath: settingsURL.path) {
            try FileManager.default.createDirectory(at: settingsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try CompanionVoiceSettings.template().encoded().write(to: settingsURL, options: .atomic)
        }
        return settingsURL
    }
}
