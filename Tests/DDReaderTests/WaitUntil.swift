import Foundation

/// Polls until `condition` holds, so a test waits for async work to finish instead of guessing how
/// long it takes. It returns silently at the timeout; the `#expect` that follows reports the failure.
@MainActor
func waitUntil(timeout: Duration = .seconds(10), _ condition: () -> Bool) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while !condition(), clock.now < deadline {
        try await Task.sleep(for: .milliseconds(5))
    }
}
