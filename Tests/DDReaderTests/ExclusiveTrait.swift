import Foundation
import Testing
@testable import DDReader

/// Runs one test at a time across all suites, so the default parallel `swift test` is stable.
///
/// These are AppKit integration tests sharing one main thread and `NSApplication`. Every live
/// `PDFView` also starts PDFKit's background Vision page analysis; interleaving dozens of them
/// exhausts the GCD thread pool and deadlocks the test process. `.serialized` only orders tests
/// inside one suite, so every suite must carry `.exclusive`.
///
/// It also points every default store path at a temporary directory, so a test that forgets to
/// inject one can never write to the user's real `~/Library/Application Support/DDReader`.
struct ExclusiveTrait: SuiteTrait, TestTrait, TestScoping {
    var isRecursive: Bool { true }

    func provideScope(for test: Test,
                      testCase: Test.Case?,
                      performing function: @Sendable () async throws -> Void) async throws {
        _ = temporaryStoreDirectory
        await ExclusiveGate.shared.acquire()
        do {
            try await WordPreview.$dictionary.withValue(nil) { try await function() }
        } catch {
            await ExclusiveGate.shared.release()
            throw error
        }
        await ExclusiveGate.shared.release()
    }
}

extension Trait where Self == ExclusiveTrait {
    static var exclusive: Self { Self() }
}

private let temporaryStoreDirectory: URL = {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("DDReader-tests-\(UUID().uuidString)")
    for (variable, file) in [("DDREADER_NOTION_QUEUE_PATH", "notion-send-queue.json"),
                             ("DDREADER_NOTION_CONFIG_PATH", "notion-config.json"),
                             ("DDREADER_NOTES_PATH", "notes.json"),
                             ("DDREADER_VOCABULARY_PATH", "vocabulary.json"),
                             ("DDREADER_HISTORY_PATH", "reading-history.json"),
                             ("DDREADER_LIBRARY_PATH", "library.json"),
                             ("DDREADER_BACKUP_DIR", "backups"),
                             ("DDREADER_COVERS_PATH", "covers"),
                             ("DDREADER_ONLINE_ACCESS_PATH", "online-access.json"),
                             ("DDREADER_AI_CONFIG_PATH", "ai-service.json"),
                             ("DDREADER_ASSISTANT_PATH", "assistant"),
                             ("DDREADER_ASSISTANT_MODEL_PATH", "assistant-model.json"),
                             ("DDREADER_USER_MEMORY_PATH", "user-memory.json"),
                             ("DDREADER_TRANSLATION_LANGUAGES_PATH", "translation-languages.json")] {
        setenv(variable, directory.appendingPathComponent(file).path, 1)
    }
    // Never read or write the reader's real AI key.
    setenv("DDREADER_AI_KEYCHAIN_SERVICE", "com.ddreader.ai.tests", 1)
    return directory
}()

private actor ExclusiveGate {
    static let shared = ExclusiveGate()

    private var isHeld = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func acquire() async {
        guard isHeld else {
            isHeld = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        if waiters.isEmpty {
            isHeld = false
        } else {
            waiters.removeFirst().resume()
        }
    }
}
