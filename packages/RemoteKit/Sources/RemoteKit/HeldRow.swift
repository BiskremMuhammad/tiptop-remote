import Foundation

/// Whether the end of a touch opens the row it was on. A row that is held shows its menu, and then letting go must open nothing.
/// The system ends the press by itself when the menu comes, but on a busy device that can be late.
@MainActor public final class HeldRow {
    /// Later than the system's menu, so that a slow tap without one still opens.
    static let hold = Duration.milliseconds(800)
    private var began: ContinuousClock.Instant?, ended: ContinuousClock.Instant?
    private var hasMenu = false

    public init() {}

    /// A new touch, or the end of one. A touch that became a scroll ends too.
    public func isPressed(_ pressed: Bool, now: ContinuousClock.Instant = .now) {
        if pressed { began = now; ended = nil; hasMenu = false } else { ended = now }
    }
    public func menu(isUp: Bool) { hasMenu = isUp }

    /// Asked when the press counts, just before or after its end is told.
    public func opens(now: ContinuousClock.Instant = .now) -> Bool {
        if hasMenu { return false }
        // Nothing is known of this touch: the times are from one before.
        guard let began, ended.map({ now - $0 < .milliseconds(300) }) ?? true else { return true }
        return (ended ?? now) - began < Self.hold
    }
}
