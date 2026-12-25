import Foundation

/// The folder that Scripts/companion-voice/install.sh fills: the pixel characters' own voices,
/// the model that speaks them, and the small program that runs it. Most Macs do not have it.
struct OwnVoiceFolder: Equatable, Sendable {
    let url: URL

    static func defaultURL(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let custom = environment["DDREADER_VOICES_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return URL(fileURLWithPath: custom)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("DDReader/Voices")
    }

    struct Entry: Decodable, Equatable, Sendable {
        struct Speech: Decodable, Equatable, Sendable {
            /// The clip that gives the voice, and what is said in it.
            let seed: String
            let text: String
            /// Lines made ahead of time, so they start at once.
            let keep: [String]?
        }
        let zh: Speech?
        let ja: Speech?

        func speech(_ language: CompanionLanguage) -> Speech? {
            switch language {
            case .chinese: zh
            case .japanese: ja
            case .english: nil
            }
        }
    }

    var python: URL { url.appendingPathComponent("venv/bin/python") }
    var program: URL { url.appendingPathComponent("voice_helper.py") }
    var log: URL { url.appendingPathComponent("log.txt") }

    /// What is installed, by character. Empty when a part is missing.
    func entries() -> [String: Entry] {
        let files = FileManager.default
        guard files.isExecutableFile(atPath: python.path), files.fileExists(atPath: program.path),
              let data = try? Data(contentsOf: url.appendingPathComponent("voices.json")) else { return [:] }
        return (try? JSONDecoder().decode([String: Entry].self, from: data)) ?? [:]
    }

    func speaks(_ model: String, _ language: CompanionLanguage) -> Bool {
        entries()[model.lowercased()]?.speech(language) != nil
    }
}

/// A line that arrives in pieces: the first is here, the rest are still being made.
struct CompanionVoiceParts: Equatable, Sendable {
    let id: Int
    let first: WAVDecoder.Audio
    let rest: AsyncThrowingStream<WAVDecoder.Audio, any Error>
    /// About how long the whole line will be.
    let expected: TimeInterval

    static func == (left: CompanionVoiceParts, right: CompanionVoiceParts) -> Bool { left.id == right.id }
}

/// Splits what the voice program writes into its answers. Used from one queue at a time.
final class OwnVoiceAnswers: @unchecked Sendable {
    struct Answer: Decodable, Equatable, Sendable {
        var id: Int?
        var pcm: String?
        var rate: Double?
        var done: Bool?
        var error: String?

        var audio: WAVDecoder.Audio? {
            guard let pcm, let rate, rate > 0, let data = Data(base64Encoded: pcm) else { return nil }
            let bytes = [UInt8](data)
            let samples = stride(from: 0, to: bytes.count - 1, by: 2).map { index in
                Float(Int16(bitPattern: UInt16(bytes[index]) | UInt16(bytes[index + 1]) << 8)) / 32768
            }
            return WAVDecoder.Audio(samples: samples, sampleRate: rate)
        }
    }

    private var rest = Data()

    /// The answers completed by `data`. A line that is not an answer is left out.
    func receive(_ data: Data) -> [Answer] {
        rest.append(data)
        var answers: [Answer] = []
        while let end = rest.firstIndex(of: 0x0A) {
            let line = Data(rest[rest.startIndex..<end])
            rest = Data(rest[rest.index(after: end)...])
            if let answer = try? JSONDecoder().decode(Answer.self, from: line) { answers.append(answer) }
        }
        return answers
    }
}

/// Runs the voice program while there is something to say. They talk over pipes, so no port is
/// opened and nothing leaves this Mac. The program ends by itself after a few quiet minutes,
/// and with DD Reader, whose end closes its input.
@MainActor
final class OwnVoiceHelper {
    private struct Request: Encodable {
        let id: Int
        let voice: String
        let language: String
        let text: String
    }

    private struct Line {
        let request: Request
        let sound: AsyncThrowingStream<WAVDecoder.Audio, any Error>.Continuation
        var heard = false
        var asked = 1
    }

    let folder: OwnVoiceFolder
    /// How long the first sound may take, with the model still to be loaded.
    private let patience: TimeInterval
    private var process: Process?
    private var input: FileHandle?
    private var lines: [Int: Line] = [:]
    private var number = 0
    /// How often the program was started, for tests.
    private(set) var starts = 0

    init(folder: URL = OwnVoiceFolder.defaultURL(), patience: TimeInterval = 40) {
        self.folder = OwnVoiceFolder(url: folder)
        self.patience = patience
    }

    var isRunning: Bool { process != nil }

    /// Starts the program and has it load the model, so that the next line comes sooner.
    func warm() {
        guard start() else { return }
        write(["warm": true])
    }

    /// Asks for a line and gives its number and its sound, which arrives in pieces.
    func say(_ text: String, voice: String, language: CompanionLanguage) -> (id: Int, sound: AsyncThrowingStream<WAVDecoder.Audio, any Error>) {
        number += 1
        let id = number
        let (sound, continuation) = AsyncThrowingStream<WAVDecoder.Audio, any Error>.makeStream()
        guard start() else {
            continuation.finish(throwing: CompanionVoiceError.unreachable)
            return (id, sound)
        }
        let request = Request(id: id, voice: voice.lowercased(), language: language.rawValue, text: text)
        lines[id] = Line(request: request, sound: continuation)
        continuation.onTermination = { @Sendable [weak self] reason in
            guard case .cancelled = reason else { return }
            let helper = self
            Task { @MainActor in helper?.cancel(id) }
        }
        write(request)
        Task { [weak self, patience] in
            try? await Task.sleep(for: .seconds(patience))
            self?.giveUp(id)
        }
        return (id, sound)
    }

    /// Stops a line. Nothing happens if it is over already.
    func cancel(_ id: Int) {
        guard let line = lines.removeValue(forKey: id) else { return }
        write(["cancel": id])
        line.sound.finish()
    }

    /// Ends the program and frees its memory.
    func quit() {
        for line in lines.values { line.sound.finish(throwing: CompanionVoiceError.unreachable) }
        lines = [:]
        try? input?.close()
        input = nil
        process = nil
    }

    private func giveUp(_ id: Int) {
        guard let line = lines[id], !line.heard else { return }
        lines[id] = nil
        write(["cancel": id])
        line.sound.finish(throwing: CompanionVoiceError.unreachable)
    }

    private func start() -> Bool {
        if process != nil { return true }
        guard !folder.entries().isEmpty else { return false }
        let child = Process()
        let toChild = Pipe()
        let fromChild = Pipe()
        child.executableURL = folder.python
        child.arguments = [folder.program.path]
        child.currentDirectoryURL = folder.url
        child.standardInput = toChild
        child.standardOutput = fromChild
        FileManager.default.createFile(atPath: folder.log.path, contents: nil)
        child.standardError = FileHandle(forWritingAtPath: folder.log.path) ?? FileHandle.nullDevice
        let writer = toChild.fileHandleForWriting
        // A program that is gone must give an error here, not end DD Reader with a signal.
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        let answers = OwnVoiceAnswers()
        fromChild.fileHandleForReading.readabilityHandler = { @Sendable [weak self] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            let new = answers.receive(data)
            guard !new.isEmpty else { return }
            let helper = self
            // The main queue keeps the pieces in order.
            DispatchQueue.main.async {
                MainActor.assumeIsolated { new.forEach { helper?.take($0) } }
            }
        }
        let run = ObjectIdentifier(child)
        child.terminationHandler = { @Sendable [weak self] ended in
            let clean = ended.terminationReason == .exit && ended.terminationStatus == 0
            let helper = self
            DispatchQueue.main.async {
                MainActor.assumeIsolated { helper?.ended(run, clean: clean) }
            }
        }
        do {
            try child.run()
        } catch {
            NSLog("Companion voice program: %@", String(describing: error))
            return false
        }
        starts += 1
        process = child
        input = writer
        return true
    }

    private func take(_ answer: OwnVoiceAnswers.Answer) {
        guard let id = answer.id, let line = lines[id] else { return }
        if let audio = answer.audio {
            lines[id]?.heard = true
            line.sound.yield(audio)
        } else if answer.done == true {
            lines[id] = nil
            line.sound.finish()
        } else if let error = answer.error {
            NSLog("Companion voice program: %@", error)
            lines[id] = nil
            line.sound.finish(throwing: CompanionVoiceError.badAudio)
        }
    }

    private func ended(_ run: ObjectIdentifier, clean: Bool) {
        guard let process, ObjectIdentifier(process) == run else { return }
        self.process = nil
        input = nil
        let waiting = lines
        lines = [:]
        for (id, line) in waiting.sorted(by: { $0.key < $1.key }) {
            // It ended because it was idle, just as this line was asked for: ask once more.
            if clean, !line.heard, line.asked < 2, start() {
                var again = line
                again.asked += 1
                lines[id] = again
                write(line.request)
            } else {
                line.sound.finish(throwing: CompanionVoiceError.unreachable)
            }
        }
    }

    private func write(_ message: some Encodable) {
        guard let input, var data = try? JSONEncoder().encode(message) else { return }
        data.append(0x0A)
        // A failure means the program has just ended; `ended` deals with its lines.
        try? input.write(contentsOf: data)
    }
}
