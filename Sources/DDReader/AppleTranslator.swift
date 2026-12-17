import SwiftUI
import Translation

private let english = Locale.Language(identifier: "en")
private let chinese = Locale.Language(identifier: "zh-Hans")

@MainActor
final class AppleTranslator: DeviceTranslating {
    weak var container: NSView?
    private var highFidelity = false

    func status() async -> TranslationSupport {
        if #available(macOS 26.4, *) {
            let high = LanguageAvailability(preferredStrategy: .highFidelity)
            highFidelity = await high.status(from: english, to: chinese) == .installed
            if highFidelity { return .installed }
        }
        switch await LanguageAvailability().status(from: english, to: chinese) {
        case .installed: return .installed
        case .supported: return .missing
        case .unsupported: return .unsupported
        @unknown default: return .unsupported
        }
    }

    func prepare() async throws {
        _ = try await hosted(source: nil)
    }

    func translate(_ source: String) async throws -> String {
        if #available(macOS 26, *) {
            return try await Self.installed(source, highFidelity: highFidelity)
        }
        return try await hosted(source: source)
    }

    @available(macOS 26, *)
    private nonisolated static func installed(_ source: String, highFidelity: Bool) async throws -> String {
        let session: TranslationSession
        if #available(macOS 26.4, *), highFidelity {
            session = TranslationSession(installedSource: english, target: chinese, preferredStrategy: .highFidelity)
        } else {
            session = TranslationSession(installedSource: english, target: chinese)
        }
        return try await translate(source, with: session)
    }

    private nonisolated static func translate(_ source: String, with session: TranslationSession) async throws -> String {
        var input = source
        for (range, lemma) in await TechnicalTranslation.ambiguousVerbs(source).reversed() {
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

    private func hosted(source: String?) async throws -> String {
        guard let container, container.window != nil else { throw CancellationError() }
        let bridge = Bridge()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                bridge.continuation = continuation
                let content = Color.clear.translationTask(source: english, target: chinese,
                                                         action: Self.operation(source, bridge))
                let host = NSHostingView(rootView: content)
                host.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
                bridge.host = host
                container.addSubview(host)
            }
        } onCancel: {
            Task { @MainActor in bridge.finish(.failure(CancellationError())) }
        }
    }

    private nonisolated static func operation(_ source: String?, _ bridge: Bridge) -> (TranslationSession) async -> Void {
        { session in
            do {
                try Task.checkCancellation()
                let value: String
                if let source {
                    value = try await translate(source, with: session)
                } else {
                    try await session.prepareTranslation()
                    value = ""
                }
                await bridge.finish(.success(value))
            } catch { await bridge.finish(.failure(error)) }
        }
    }
}
