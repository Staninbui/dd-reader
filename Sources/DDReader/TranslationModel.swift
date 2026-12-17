import Foundation

enum TranslationSupport { case installed, missing, unsupported }

@MainActor
protocol DeviceTranslating {
    func status() async -> TranslationSupport
    func prepare() async throws
    func translate(_ source: String) async throws -> String
}

@MainActor
final class TranslationModel {
    enum State: Equatable {
        case idle, checking, missing, unsupported, preparing, declined, translating, failed
        case result(String)
    }

    private let service: any DeviceTranslating
    private(set) var pending: Task<Void, Never>?
    private(set) var state = State.idle { didSet { onChange?() } }
    var onChange: (() -> Void)?

    init(service: any DeviceTranslating) { self.service = service }

    func clear() {
        pending?.cancel()
        pending = nil
        state = .idle
    }

    @discardableResult
    func request(_ source: String, download: Bool = false) -> Task<Void, Never> {
        pending?.cancel()
        state = .checking
        let task = Task { [weak self, service] in
            do {
                var support = await service.status()
                try Task.checkCancellation()
                if support == .missing && download {
                    self?.state = .preparing
                    try await service.prepare()
                    try Task.checkCancellation()
                    support = await service.status()
                    try Task.checkCancellation()
                }
                switch support {
                case .unsupported: self?.state = .unsupported
                case .missing: self?.state = download ? .declined : .missing
                case .installed:
                    self?.state = .translating
                    let result = try await service.translate(source)
                    try Task.checkCancellation()
                    self?.state = result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? .failed : .result(result)
                }
            } catch {
                guard !Task.isCancelled else { return }
                self?.state = self?.state == .preparing ? .declined : .failed
            }
        }
        pending = task
        return task
    }
}
