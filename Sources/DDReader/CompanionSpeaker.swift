import AVFoundation

/// Speaks a line with a macOS voice and reports how loud it is right now, so the
/// Live2D mouth can follow the sound. The speech is rendered to buffers first, the
/// loudness envelope is worked out from those samples, and playback position picks
/// the current level. That keeps all work on the main actor, with no audio tap.
@MainActor
final class CompanionSpeaker {
    /// Called about 60 times a second while speaking, with 0…1; once more with 0 at the end.
    var onLevel: ((Double) -> Void)?

    private let synthesizer = AVSpeechSynthesizer()
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var format: AVAudioFormat?
    private var levels: [Float] = []
    /// How much sound has been handed to the player for a line in pieces.
    private var soundLength: TimeInterval = 0
    private var pending = 0
    private var finishedRendering = false
    private var timer: Timer?
    private var generation = 0
    /// The line being rendered, kept so it can be spoken directly if rendering gives no sound.
    private var fallback: AVSpeechUtterance?
    private var heardAudio = false
    private var watchdog: DispatchWorkItem?

    nonisolated static let window = 1.0 / 60.0

    init() {
        engine.attach(player)
    }

    var isSpeaking: Bool { timer != nil || synthesizer.isSpeaking }

    /// Says `text` with an installed macOS voice for `language`. Returns false, and says
    /// nothing, when this Mac has no voice for that language.
    @discardableResult
    func speak(_ text: String, language: String = "zh-CN", pitch: Float = 1.2,
               rate: Float = AVSpeechUtteranceDefaultSpeechRate) -> Bool {
        stop()
        generation += 1
        guard let voice = Self.voice(for: language) else { return false }
        let current = generation
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        utterance.pitchMultiplier = pitch
        utterance.rate = rate
        fallback = utterance
        heardAudio = false
        // Some voices (Siri and downloaded premium ones among them) render nothing to
        // buffers. If no sound arrives soon, speak the line directly instead.
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == current, !self.heardAudio else { return }
                self.speakDirectly()
            }
        }
        watchdog = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
        // Explicitly @Sendable: the voice calls back on its own queue, not the main actor.
        synthesizer.write(utterance) { @Sendable [weak self] buffer in
            guard let pcm = buffer as? AVAudioPCMBuffer else { return }
            let samples = Self.monoSamples(pcm)
            let rate = pcm.format.sampleRate
            let speaker = self
            Task { @MainActor in
                guard let speaker, speaker.generation == current else { return }
                speaker.receive(samples, sampleRate: rate)
            }
        }
        return true
    }

    /// The voice to use for a language: an installed, non-novelty voice for that exact
    /// language if there is one, else one for the same language family, best quality first.
    /// Nil when the Mac has none, so a Japanese line is never read by a Chinese voice.
    nonisolated static func voice(for language: String) -> AVSpeechSynthesisVoice? {
        let voices = AVSpeechSynthesisVoice.speechVoices().filter { !$0.voiceTraits.contains(.isNoveltyVoice) }
        let family = language.prefix(2).lowercased()
        let exact = voices.filter { $0.language.caseInsensitiveCompare(language) == .orderedSame }
        let related = voices.filter { $0.language.prefix(2).lowercased() == family }
        let pool = exact.isEmpty ? related : exact
        return pool.max { $0.quality.rawValue < $1.quality.rawValue }
    }

    /// What to tell the reader when no voice is installed for her language.
    nonisolated static func missingVoiceMessage(language: String) -> String {
        let name = switch language.prefix(2).lowercased() {
        case "ja": tr("日语")
        case "en": tr("英语")
        default: tr("中文")
        }
        return tr("这台 Mac 还没有\(name)的系统语音，所以我先不出声。可以在「系统设置 › 辅助功能 › 朗读内容 › 系统嗓音 › 管理嗓音…」里下载一个\(name)声音，或者装上 VOICEVOX。")
    }

    /// Plays the line straight to the speakers, for voices that do not render to buffers.
    /// The mouth does not follow this sound.
    private func speakDirectly() {
        guard let utterance = fallback else { return }
        fallback = nil
        heardAudio = true
        // Buffers still on their way belong to the abandoned rendering.
        generation += 1
        synthesizer.stopSpeaking(at: .immediate)
        let copy = AVSpeechUtterance(string: utterance.speechString)
        copy.voice = utterance.voice
        copy.pitchMultiplier = utterance.pitchMultiplier
        copy.rate = utterance.rate
        synthesizer.speak(copy)
    }

    /// Plays audio a voice engine made, with the mouth following it.
    func play(_ audio: WAVDecoder.Audio) {
        stop()
        generation += 1
        guard !audio.samples.isEmpty else { return }
        receive(audio.samples, sampleRate: audio.sampleRate)
        receive([], sampleRate: audio.sampleRate)
    }

    /// Plays the first piece of a line whose other pieces are still being made. The number
    /// it gives belongs to this line: pieces for a line she no longer says are not played.
    func begin(_ first: WAVDecoder.Audio) -> Int {
        stop()
        generation += 1
        if !first.samples.isEmpty { receive(first.samples, sampleRate: first.sampleRate) }
        soundLength = first.duration
        return generation
    }

    /// Adds the next piece. False when she has moved on to something else.
    @discardableResult
    func append(_ part: WAVDecoder.Audio, to line: Int) -> Bool {
        guard line == generation else { return false }
        guard !part.samples.isEmpty else { return true }
        // If the sound ran out before this piece came, the mouth was shut meanwhile.
        soundLength = max(soundLength, played ?? 0)
        Self.fit(&levels, to: soundLength)
        receive(part.samples, sampleRate: part.sampleRate)
        soundLength += part.duration
        return true
    }

    /// The last piece is in: she is done once it has been heard.
    func end(_ line: Int) {
        guard line == generation else { return }
        receive([], sampleRate: format?.sampleRate ?? 24000)
    }

    /// Makes the mouth's levels as long as the sound before the next piece, so that the
    /// two do not drift apart piece by piece.
    nonisolated static func fit(_ levels: inout [Float], to seconds: TimeInterval) {
        let count = max(0, Int((seconds / window).rounded()))
        if levels.count > count {
            levels.removeLast(levels.count - count)
        } else {
            levels += [Float](repeating: 0, count: count - levels.count)
        }
    }

    /// About how long the macOS voice takes to say `text`, for pacing the balloon.
    nonisolated static func estimatedDuration(of text: String, rate: Float) -> TimeInterval {
        let speed = Double(max(0.2, rate) / AVSpeechUtteranceDefaultSpeechRate)
        let japanese = CompanionLanguage.detect(text) == .japanese
        // A Latin letter is a small part of a word; a Chinese character is a syllable.
        let latin = text.unicodeScalars.filter { $0.isASCII }.count * 5 > text.unicodeScalars.count * 4
        return Double(text.count) / ((japanese ? 7.5 : latin ? 14 : 4.5) * speed)
    }

    func stop() {
        generation += 1
        watchdog?.cancel()
        watchdog = nil
        fallback = nil
        synthesizer.stopSpeaking(at: .immediate)
        timer?.invalidate()
        timer = nil
        if engine.isRunning {
            player.stop()
            engine.stop()
        }
        levels = []
        pending = 0
        finishedRendering = false
        onLevel?(0)
    }

    // MARK: Rendering

    private func receive(_ samples: [Float], sampleRate: Double) {
        if samples.isEmpty {
            if !heardAudio, fallback != nil {
                // The voice finished without any sound: let it speak the line itself.
                speakDirectly()
                return
            }
            finishedRendering = true
            checkDone()
            return
        }
        heardAudio = true
        if format?.sampleRate != sampleRate {
            guard let mono = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else { return }
            if engine.isRunning { engine.stop() }
            engine.disconnectNodeOutput(player)
            engine.connect(player, to: engine.mainMixerNode, format: mono)
            format = mono
        }
        guard let format, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { source in
            buffer.floatChannelData![0].update(from: source.baseAddress!, count: samples.count)
        }
        levels += Self.envelope(samples, sampleRate: sampleRate, window: Self.window)
        let current = generation
        pending += 1
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { @Sendable [weak self] _ in
            let speaker = self
            Task { @MainActor in
                guard let speaker, speaker.generation == current else { return }
                speaker.pending -= 1
                speaker.checkDone()
            }
        }
        if !engine.isRunning {
            do { try engine.start() } catch { return }
        }
        if !player.isPlaying {
            player.play()
            startMeter()
        }
    }

    private func startMeter() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: Self.window, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    /// Seconds since the player started on this line.
    private var played: TimeInterval? {
        guard let nodeTime = player.lastRenderTime, let time = player.playerTime(forNodeTime: nodeTime), time.sampleRate > 0 else { return nil }
        return Double(time.sampleTime) / time.sampleRate
    }

    private func tick() {
        guard let seconds = played else { return }
        let index = Int(seconds / Self.window)
        onLevel?(index >= 0 && index < levels.count ? Double(levels[index]) : 0)
    }

    private func checkDone() {
        guard finishedRendering, pending == 0, timer != nil else { return }
        timer?.invalidate()
        timer = nil
        player.stop()
        onLevel?(0)
    }

    // MARK: Pure helpers (tested)

    /// Channel 0 of a buffer as floats in -1…1, whatever sample format the voice used.
    nonisolated static func monoSamples(_ buffer: AVAudioPCMBuffer) -> [Float] {
        let count = Int(buffer.frameLength)
        guard count > 0 else { return [] }
        let stride = buffer.format.isInterleaved ? Int(buffer.format.channelCount) : 1
        if let data = buffer.floatChannelData {
            return (0..<count).map { data[0][$0 * stride] }
        }
        if let data = buffer.int16ChannelData {
            return (0..<count).map { Float(data[0][$0 * stride]) / Float(Int16.max) }
        }
        if let data = buffer.int32ChannelData {
            return (0..<count).map { Float(data[0][$0 * stride]) / Float(Int32.max) }
        }
        return []
    }

    /// Loudness per `window` seconds, mapped from about -50 dBFS (closed) to -10 dBFS (wide open).
    nonisolated static func envelope(_ samples: [Float], sampleRate: Double, window: Double) -> [Float] {
        let size = max(1, Int(sampleRate * window))
        return stride(from: 0, to: samples.count, by: size).map { start in
            let slice = samples[start..<min(start + size, samples.count)]
            let power = slice.reduce(Float(0)) { $0 + $1 * $1 } / Float(slice.count)
            let rms = power.squareRoot()
            guard rms > 0 else { return 0 }
            let db = 20 * log10(rms)
            return min(1, max(0, (db + 50) / 40))
        }
    }
}
