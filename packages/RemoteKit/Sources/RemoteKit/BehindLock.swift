/// How long an open computer stays connected behind the lock of the phone apps, after the app was left. Without any screen, and the time comes from outside.
///
/// - It counts from leaving until the lock is open again, not until somebody is back. Leaving once more while it is locked doesn't start it anew.
/// - Only the device's own question brings the computer back: the biometric or the device's passcode. Our PIN opens the app, and the computer is closed before.
/// - The clock goes on while the device sleeps and the app stands still.
public struct BehindLock: Sendable {
    public enum Key: Sendable { case owner, pin }
    /// Shorter than what iOS usually gives an app that was left, so that the other computer still hears the goodbye.
    public static let longest = Duration.seconds(25)

    private let longest: Duration
    private var left: ContinuousClock.Instant?

    public init(longest: Duration = Self.longest) { self.longest = longest }

    public var isWaiting: Bool { left != nil }

    /// The app was left. Whether the computer stays connected. `isOpen`: one is, and its picture was seen.
    public mutating func leave(isOpen: Bool, phoneIsLocked: Bool, now: ContinuousClock.Instant = .now) -> Bool {
        guard isOpen, !phoneIsLocked else { end(); return false }
        if left == nil { left = now }
        return !isOver(now: now)
    }
    /// Also when nothing waits.
    public func isOver(now: ContinuousClock.Instant = .now) -> Bool { rest(now: now) <= .zero }
    /// What is left of the time.
    public func rest(now: ContinuousClock.Instant = .now) -> Duration { left.map { longest - (now - $0) } ?? .zero }

    /// Call before the lock opens. Whether the computer comes back; if not, it has to be closed first.
    public mutating func unlock(with key: Key, now: ContinuousClock.Instant = .now) -> Bool {
        defer { end() }
        return key == .owner && !isOver(now: now)
    }
    /// It was closed.
    public mutating func end() { left = nil }
}
