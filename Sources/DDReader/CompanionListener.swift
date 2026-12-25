import AVFoundation
import Speech

/// Push-to-talk: listens to the microphone while the reader holds the key or presses on
/// her, and turns it into text with Apple's on-device recognition. Audio never leaves
/// the Mac: if this language cannot be recognized on the Mac, it says so instead of
/// falling back to Apple's servers.
@MainActor
final class CompanionListener {
    enum Failure: Equatable, Sendable {
        case notBundled
        case speechDenied
        case microphoneDenied
        case unavailable
        case notOnDevice(String)
        case microphone
    }

    /// The words heard so far, while listening.
    var onPartial: ((String) -> Void)?

    /// There only while listening. Merely asking an engine for its input makes macOS ask for
    /// the microphone and holds up the app until that is answered, so nothing but
    /// push-to-talk may create it.
    private var engine: AVAudioEngine?
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var latest = ""
    private var finished: ((String) -> Void)?
    private var deadline: DispatchWorkItem?
    private var generation = 0
    private(set) var isListening = false

    /// True once the microphone has been opened and not yet let go.
    var usesMicrophone: Bool { engine != nil }

    nonisolated static func message(for failure: Failure) -> String {
        switch failure {
        case .notBundled:
            tr("要用麦克风，请用 Scripts/run.sh 启动 DD Reader，这样系统才会问你要不要给麦克风权限。")
        case .speechDenied:
            tr("没有语音识别权限。可以在「系统设置 › 隐私与安全性 › 语音识别」里允许 DD Reader。")
        case .microphoneDenied:
            tr("没有麦克风权限。可以在「系统设置 › 隐私与安全性 › 麦克风」里允许 DD Reader。")
        case .unavailable:
            tr("语音识别现在用不了，过一会儿再试试？")
        case let .notOnDevice(language):
            tr("这台 Mac 还不能离线识别\(language)。在「系统设置 › 键盘 › 听写」里打开听写并加上这个语言，下载好再试。")
        case .microphone:
            tr("打不开麦克风，看看是不是被别的应用占用了。")
        }
    }

    /// Asks for permission the first time, then starts listening. Returns why it could not.
    func start(locale: CompanionHearing) async -> Failure? {
        cancel()
        generation += 1
        let current = generation
        let info = Bundle.main.infoDictionary ?? [:]
        guard info["NSMicrophoneUsageDescription"] != nil, info["NSSpeechRecognitionUsageDescription"] != nil else {
            return .notBundled
        }
        if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
            _ = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                SFSpeechRecognizer.requestAuthorization { @Sendable status in
                    continuation.resume(returning: status == .authorized)
                }
            }
        }
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else { return .speechDenied }
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            _ = await AVCaptureDevice.requestAccess(for: .audio)
        }
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { return .microphoneDenied }
        // The reader may have let go while the permission prompts were up.
        guard current == generation else { return nil }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: locale.rawValue)), recognizer.isAvailable else {
            return .unavailable
        }
        guard recognizer.supportsOnDeviceRecognition else { return .notOnDevice(locale.title) }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = true
        request.addsPunctuation = true
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else { return .microphone }
        let box = RequestBox(request)
        // Explicitly @Sendable: the tap runs on the audio thread.
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { @Sendable buffer, _ in
            box.request.append(buffer)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            return .microphone
        }
        self.engine = engine
        self.recognizer = recognizer
        self.request = request
        latest = ""
        isListening = true
        task = recognizer.recognitionTask(with: request) { @Sendable [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let final = result?.isFinal ?? false
            let failed = error != nil
            let listener = self
            Task { @MainActor in
                listener?.received(text, final: final || failed, generation: current)
            }
        }
        return nil
    }

    /// Stops listening and hands over what was heard, after waiting briefly for the last words.
    func stop(then completion: @escaping (String) -> Void) {
        guard isListening else {
            cancel()
            completion("")
            return
        }
        finished = completion
        stopAudio()
        request?.endAudio()
        let current = generation
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == current else { return }
                self.deliver()
            }
        }
        deadline = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    /// Stops without handing anything over.
    func cancel() {
        generation += 1
        finished = nil
        deadline?.cancel()
        deadline = nil
        stopAudio()
        task?.cancel()
        task = nil
        request = nil
        isListening = false
    }

    private func stopAudio() {
        guard let engine else { return }
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        self.engine = nil
    }

    private func received(_ text: String?, final: Bool, generation current: Int) {
        guard current == generation else { return }
        if let text, !text.isEmpty {
            latest = text
            if finished == nil { onPartial?(text) }
        }
        if final, finished != nil { deliver() }
    }

    private func deliver() {
        let text = latest.trimmingCharacters(in: .whitespacesAndNewlines)
        let completion = finished
        cancel()
        completion?(text)
    }
}

/// Apple documents appending audio to a recognition request from any thread.
private final class RequestBox: @unchecked Sendable {
    let request: SFSpeechAudioBufferRecognitionRequest
    init(_ request: SFSpeechAudioBufferRecognitionRequest) { self.request = request }
}
