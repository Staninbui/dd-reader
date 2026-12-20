import SwiftUI
import Translation

extension TranslationPair {
    var from: Locale.Language { Locale.Language(identifier: source) }
    var to: Locale.Language { Locale.Language(identifier: target) }
}

@MainActor
final class AppleTranslator: DeviceTranslating {
    weak var container: NSView?
    /// Pairs whose high-fidelity model is installed, found by the last status check.
    private var highFidelity: Set<TranslationPair> = []

    func status(_ pair: TranslationPair) async -> TranslationSupport {
        if #available(macOS 26.4, *) {
            let high = LanguageAvailability(preferredStrategy: .highFidelity)
            if await high.status(from: pair.from, to: pair.to) == .installed {
                highFidelity.insert(pair)
                return .installed
            }
            highFidelity.remove(pair)
        }
        switch await LanguageAvailability().status(from: pair.from, to: pair.to) {
        case .installed: return .installed
        case .supported: return .missing
        case .unsupported: return .unsupported
        @unknown default: return .unsupported
        }
    }

    func prepare(_ pair: TranslationPair) async throws {
        _ = try await hosted(source: nil, pair: pair)
    }

    func translate(_ source: String, pair: TranslationPair) async throws -> String {
        if #available(macOS 26, *) {
            return try await Self.installed(source, pair: pair, highFidelity: highFidelity.contains(pair))
        }
        return try await hosted(source: source, pair: pair)
    }

    @available(macOS 26, *)
    private nonisolated static func installed(_ source: String, pair: TranslationPair,
                                              highFidelity: Bool) async throws -> String {
        let session: TranslationSession
        if #available(macOS 26.4, *), highFidelity {
            session = TranslationSession(installedSource: pair.from, target: pair.to, preferredStrategy: .highFidelity)
        } else {
            session = TranslationSession(installedSource: pair.from, target: pair.to)
        }
        return try await translate(source, pair: pair, with: session)
    }

    private nonisolated static func translate(_ source: String, pair: TranslationPair,
                                              with session: TranslationSession) async throws -> String {
        var input = source
        // The phrasal-verb fix reads English grammar; other languages go in as they are.
        var verbs: [(Range<String.Index>, String)] = []
        if pair.source == "en" { verbs = await TechnicalTranslation.ambiguousVerbs(source) }
        for (range, lemma) in verbs.reversed() {
            try Task.checkCancellation()
            if let term = try? await session.translate(lemma).targetText,
               term.unicodeScalars.contains(where: { $0.properties.isIdeographic }) {
                input.replaceSubrange(range, with: term)
            }
        }
        try Task.checkCancellation()
        return try await TechnicalTranslation.translate(input) { part in
            try Task.checkCancellation()
            return try await session.translate(part).targetText
        }
    }

    // macOS 15 sessions and system download prompts need a live SwiftUI view.
    // Each request owns its host so an old completion cannot resume a new one.
    @MainActor private final class Bridge {
        var continuation: CheckedContinuation<String, Error>?
        var host: NSView?
        @MainActor func finish(_ result: Result<String, Error>) {
            let reply = continuation
            continuation = nil
            host?.removeFromSuperview()
            host = nil
            reply?.resume(with: result)
        }
    }

    private func hosted(source: String?, pair: TranslationPair) async throws -> String {
        guard let container, container.window != nil else { throw CancellationError() }
        let bridge = Bridge()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                bridge.continuation = continuation
                let content = Color.clear.translationTask(source: pair.from, target: pair.to,
                                                         action: Self.operation(source, pair, bridge))
                let host = NSHostingView(rootView: content)
                host.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
                bridge.host = host
                container.addSubview(host)
            }
        } onCancel: {
            Task { @MainActor in bridge.finish(.failure(CancellationError())) }
        }
    }

    private nonisolated static func operation(_ source: String?, _ pair: TranslationPair,
                                              _ bridge: Bridge) -> (TranslationSession) async -> Void {
        { session in
            do {
                try Task.checkCancellation()
                let value: String
                if let source {
                    value = try await translate(source, pair: pair, with: session)
                } else {
                    try await session.prepareTranslation()
                    value = ""
                }
                await bridge.finish(.success(value))
            } catch { await bridge.finish(.failure(error)) }
        }
    }
}
