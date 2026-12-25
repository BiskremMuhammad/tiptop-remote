import Foundation
import os

/// The answer of `work`, or `AuthError.timedOut` after `limit`, also when `work` never ends: parts of the system sometimes just don't answer.
/// What comes too late goes to `late`, to be put away.
public func giveUp<T: Sendable>(after limit: Duration, late: @escaping @Sendable (T) async -> Void = { _ in }, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
    let waiting = OSAllocatedUnfairLock<CheckedContinuation<T, any Error>?>(initialState: nil)
    return try await withCheckedThrowingContinuation { continuation in
        waiting.withLock { $0 = continuation }
        /// Whoever comes first gets it.
        let take = { @Sendable in waiting.withLock { waiting in defer { waiting = nil }; return waiting } }
        let timer = Task {
            try await Task.sleep(for: limit)
            take()?.resume(throwing: AuthError.timedOut)
        }
        Task {
            do {
                let answer = try await work()
                timer.cancel()
                if let waiting = take() { waiting.resume(returning: answer) } else { await late(answer) }
            } catch {
                timer.cancel()
                take()?.resume(throwing: error)
            }
        }
    }
}
