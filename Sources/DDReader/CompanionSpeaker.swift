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
    private var pending = 0
    private var finishedRendering = false
    private var timer: Timer?
    private var generation = 0

    static let window = 1.0 / 60.0

    init() {
        engine.attach(player)
    }

    var isSpeaking: Bool { timer != nil }

    func speak(_ text: String, language: String = "zh-CN", pitch: Float = 1.2,
               rate: Float = AVSpeechUtteranceDefaultSpeechRate) {
        stop()
        generation += 1
        let current = generation
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: language) ?? AVSpeechSynthesisVoice(language: "zh-CN")
        utterance.pitchMultiplier = pitch
        utterance.rate = rate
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
    }

    /// Plays audio a voice engine made, with the mouth following it.
    func play(_ audio: WAVDecoder.Audio) {
        stop()
        generation += 1
        guard !audio.samples.isEmpty else { return }
        receive(audio.samples, sampleRate: audio.sampleRate)
        receive([], sampleRate: audio.sampleRate)
    }

    /// About how long the macOS voice takes to say `text`, for pacing the balloon.
    nonisolated static func estimatedDuration(of text: String, rate: Float) -> TimeInterval {
        let speed = Double(max(0.2, rate) / AVSpeechUtteranceDefaultSpeechRate)
        let japanese = CompanionLanguage.detect(text) == .japanese
        return Double(text.count) / ((japanese ? 7.5 : 4.5) * speed)
    }

    func stop() {
        generation += 1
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
            finishedRendering = true
            checkDone()
            return
        }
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

    private func tick() {
        guard let nodeTime = player.lastRenderTime, let time = player.playerTime(forNodeTime: nodeTime), time.sampleRate > 0 else { return }
        let seconds = Double(time.sampleTime) / time.sampleRate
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
