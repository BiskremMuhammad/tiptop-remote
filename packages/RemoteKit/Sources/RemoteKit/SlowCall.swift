import Foundation

/// Asks something that may never answer, such as a system service. It has a queue of its own, so no thread that others need is ever stuck, and it runs
/// once at a time: whoever asks meanwhile gets the same answer.
final class SlowCall<Answer: Sendable>: @unchecked Sendable {
    private let queue: DispatchQueue
    private let call: @Sendable () -> Answer
    private let lock = NSLock()
    private var waiting: [UUID: CheckedContinuation<Answer?, Never>] = [:]
    private var isRunning = false

    init(_ label: String, _ call: @escaping @Sendable () -> Answer) {
        queue = DispatchQueue(label: label)
        self.call = call
    }

    /// Nil when it takes longer than `limit` seconds.
    func answer(within limit: TimeInterval) async -> Answer? {
        let id = UUID()
        return await withCheckedContinuation { continuation in
            let starts = lock.withLock { () -> Bool in
                waiting[id] = continuation
                defer { isRunning = true }
                return !isRunning
            }
            if starts { queue.async { self.run() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + limit) { self.giveUp(id) }
        }
    }

    private func run() {
        let answer = call()
        let everyone = lock.withLock { () -> [UUID: CheckedContinuation<Answer?, Never>] in
            defer { waiting = [:]; isRunning = false }
            return waiting
        }
        for one in everyone.values { one.resume(returning: answer) }
    }

    private func giveUp(_ id: UUID) {
        let one = lock.withLock { waiting.removeValue(forKey: id) }
        one?.resume(returning: nil)
    }
}
