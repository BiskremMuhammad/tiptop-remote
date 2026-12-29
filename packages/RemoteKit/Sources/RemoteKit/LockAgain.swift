#if os(macOS)
import Foundation

/// Locked before, locked after: a screen that was locked when somebody opened this computer is locked again as soon as nobody has it open any more.
///
/// A new session counts as the same stay while an older one is still open, or while the lock isn't back yet: the first one decides.
/// It says when to lock and never how, so that tests can pretend.
@MainActor
public final class LockAgain {
    public enum News: Equatable, Sendable { case locks(attempt: Int), isLocked, givesUp }

    private let isLocked: () -> Bool, lock: () -> Void, say: (News) -> Void
    private let sleep: @Sendable (Duration) async throws -> Void
    private var open: Set<UUID> = []
    private var wasLocked = false
    private var task: Task<Void, Never>?

    public init(isLocked: @escaping () -> Bool, lock: @escaping () -> Void, say: @escaping (News) -> Void = { _ in },
                sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.isLocked = isLocked; self.lock = lock; self.say = say; self.sleep = sleep
    }

    /// The screen still has to be locked, now or when the last session ends.
    public var isOwed: Bool { wasLocked }

    /// Call it before the session wakes the screen or takes any input.
    public func began(_ id: UUID) {
        task?.cancel()
        task = nil
        if open.isEmpty, !wasLocked { wasLocked = isLocked() }
        open.insert(id)
    }

    /// However it ended. Call it when nothing can be typed any more. A second time does nothing.
    public func ended(_ id: UUID) {
        guard open.remove(id) != nil, open.isEmpty else { return }
        begin()
    }

    /// The app is quitting: nobody has this computer open any more, whatever still runs. Returns when it is locked, or after `most`.
    public func quit(within most: Duration = .seconds(5)) async {
        open = []
        begin()
        var waited = Duration.zero
        while wasLocked, waited < most, (try? await sleep(LockingAgain.look)) != nil { waited += LockingAgain.look }
        if wasLocked { stop(.givesUp) }
    }

    private func begin() {
        guard wasLocked else { return }
        task?.cancel()
        task = Task { [weak self, sleep] in
            var locking = LockingAgain()
            while !Task.isCancelled, self?.look(&locking) == true {
                guard (try? await sleep(LockingAgain.look)) != nil else { return }
            }
        }
    }

    /// Returns whether to look again.
    private func look(_ locking: inout LockingAgain) -> Bool {
        switch locking.next(isLocked: isLocked()) {
        case .wait: return true
        case .lock:
            say(.locks(attempt: locking.tries))
            lock()
            return true
        case .done: stop(.isLocked)
        case .giveUp: stop(.givesUp)
        }
        return false
    }

    private func stop(_ news: News) {
        task?.cancel()
        (task, wasLocked) = (nil, false)
        say(news)
    }
}

/// When to lock, and when to try again. Every host does it with these numbers.
struct LockingAgain {
    enum Next: Equatable { case wait, lock, done, giveUp }

    /// Call `next` this often.
    static let look = Duration.milliseconds(250)
    /// A screen that is still locked at the end is watched this long: a password typed just before may open it only now.
    static let watch = Duration.seconds(3)
    /// How long each try has. After the last one it gives up: later, somebody may be sitting there, and it would lock in the middle of their work.
    static let waits: [Duration] = [2, 2, 5, 10, 30, 30, 30, 30, 30, 30].map { .seconds($0) }

    private(set) var tries = 0
    private var passed = Duration.zero

    mutating func next(isLocked: Bool) -> Next {
        defer { passed += Self.look }
        if isLocked { return tries > 0 || passed >= Self.watch ? .done : .wait }
        if tries > 0, passed < Self.waits[tries - 1] { return .wait }
        guard tries < Self.waits.count else { return .giveUp }
        tries += 1
        passed = .zero
        return .lock
    }
}
#endif
