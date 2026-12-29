#if os(macOS)
import Foundation
import Observation

/// Locked once, locked after: a screen that was locked when somebody opened this computer, or at any moment while they had it open, is locked as soon
/// as nobody has it open any more. It doesn't matter who unlocked it, from away or sitting there.
///
/// A new session counts as the same stay while an older one is still open, or while the lock isn't back yet.
/// It says when to lock and never how, so that tests can pretend.
@MainActor @Observable
public final class LockAgain {
    /// `away`: another user of this computer is in front, or nobody. Coming back needs the password, so nothing has to be locked then. It counts as
    /// locked for somebody who finds it so, but switching users in the middle of a stay isn't locking.
    public enum Screen: Sendable { case open, locked, away }
    public enum News: Equatable, Sendable { case locks(attempt: Int), isLocked, givesUp }

    private let screen: () -> Screen, lock: () -> Void, say: (News) -> Void
    private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var open: Set<UUID> = []
    private var wasLocked = false
    /// Looks for a lock while somebody is in, and locks after that.
    @ObservationIgnored private var task: Task<Void, Never>?

    public init(screen: @escaping () -> Screen, lock: @escaping () -> Void, say: @escaping (News) -> Void = { _ in },
                sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.screen = screen; self.lock = lock; self.say = say; self.sleep = sleep
    }

    /// The screen still has to be locked, now or when the last session ends.
    public var isOwed: Bool { wasLocked }

    /// Call it before the session wakes the screen or takes any input.
    public func began(_ id: UUID) {
        task?.cancel()
        task = nil
        if !wasLocked { wasLocked = open.isEmpty ? screen() != .open : screen() == .locked }
        open.insert(id)
        if !wasLocked { watch() }
    }

    /// However it ended. Call it when nothing can be typed any more. A second time does nothing.
    public func ended(_ id: UUID) {
        guard open.remove(id) != nil, open.isEmpty else { return }
        begin()
    }

    /// The app is quitting: nobody has this computer open any more, whatever still runs. Returns when it is locked, or after `most`.
    public func quit(within most: Duration = .seconds(5)) async {
        if !open.isEmpty || wasLocked { open = []; begin() }
        var waited = Duration.zero
        while wasLocked, waited < most, (try? await sleep(LockingAgain.look)) != nil { waited += LockingAgain.look }
        if wasLocked { stop(.givesUp) }
    }

    private func watch() {
        task = Task { [weak self, sleep] in
            while (try? await sleep(LockingAgain.glance)) != nil, !Task.isCancelled, let self, !wasLocked {
                if screen() == .locked { wasLocked = true }
            }
        }
    }

    private func begin() {
        task?.cancel()
        task = nil
        // Locked since the last glance.
        if !wasLocked { wasLocked = screen() == .locked }
        guard wasLocked else { return }
        task = Task { [weak self, sleep] in
            var locking = LockingAgain()
            while !Task.isCancelled, self?.look(&locking) == true {
                guard (try? await sleep(LockingAgain.look)) != nil else { return }
            }
        }
    }

    /// Returns whether to look again.
    private func look(_ locking: inout LockingAgain) -> Bool {
        switch locking.next(isLocked: screen() != .open) {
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

    /// How often to look for a lock while somebody has the computer open.
    static let glance = Duration.seconds(1)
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
