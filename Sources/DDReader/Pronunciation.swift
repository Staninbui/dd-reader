import AVFoundation

@MainActor
protocol Pronouncing {
    var voices: [String] { get }
    func speak(_ term: String, language: String)
    func stop()
}

@MainActor
final class Pronunciation: Pronouncing {
    private let synthesizer = AVSpeechSynthesizer()
    private let available = AVSpeechSynthesisVoice.speechVoices().filter {
        $0.language.hasPrefix("en-") && $0.identifier.hasPrefix("com.apple.")
    }

    var voices: [String] {
        let languages = Set(available.map(\.language))
        let preferred = ["en-US", "en-GB"]
        return preferred.filter(languages.contains) + languages.subtracting(preferred).sorted()
    }

    func speak(_ term: String, language: String) {
        guard let voice = available.first(where: { $0.language == language }) else { return }
        stop()
        let utterance = AVSpeechUtterance(string: term)
        utterance.voice = voice
        synthesizer.speak(utterance)
    }

    func stop() {
        synthesizer.stopSpeaking(at: .immediate)
    }
}
