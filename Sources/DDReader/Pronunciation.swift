import AVFoundation

@MainActor
protocol Pronouncing {
    /// Installed voice locales that read the language, best first.
    func voices(for language: String) -> [String]
    func speak(_ term: String, language: String)
    func stop()
}

@MainActor
final class Pronunciation: Pronouncing {
    private let synthesizer = AVSpeechSynthesizer()
    private let available = AVSpeechSynthesisVoice.speechVoices().filter { $0.identifier.hasPrefix("com.apple.") }

    func voices(for language: String) -> [String] {
        ReadingLanguage.named(language).voices(among: available.map(\.language))
    }

    func speak(_ term: String, language: String) {
        // Prefer an enhanced or premium voice when the reader has downloaded one.
        let matching = available.filter { $0.language == language }
        guard let voice = matching.max(by: { $0.quality.rawValue < $1.quality.rawValue }) else { return }
        stop()
        let utterance = AVSpeechUtterance(string: term)
        utterance.voice = voice
        synthesizer.speak(utterance)
    }

    func stop() {
        synthesizer.stopSpeaking(at: .immediate)
    }
}
