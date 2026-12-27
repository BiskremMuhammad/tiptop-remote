import Foundation
import Observation

/// Whether the end of a touch opens the row it was on. A row that is held shows its menu, and then letting go must open nothing.
/// The system ends the press by itself when the menu comes, but on a busy device that can be late. And when the app hears of a whole hold only at its end,
/// it looks like a tap: then the row opens, and the menu must not come any more.
@Observable @MainActor public final class HeldRow {
    /// Later than the system's menu, so that a slow tap without one still opens.
    static let hold = Duration.milliseconds(800)
    @ObservationIgnored private var began: ContinuousClock.Instant?
    @ObservationIgnored private var ended: ContinuousClock.Instant?
    @ObservationIgnored private var hasMenu = false
    /// Whether the menu has anything in it. An empty one never comes.
    public private(set) var offersMenu = true

    public init() {}

    /// A new touch, or the end of one. A touch that became a scroll ends too.
    public func isPressed(_ pressed: Bool, now: ContinuousClock.Instant = .now) {
        if pressed { began = now; ended = nil; hasMenu = false; isBack() } else { ended = now }
    }
    /// The rows can be pressed again, after what was opened. A menu can also come without a press, with the second button of a mouse.
    public func isBack() { if !offersMenu { offersMenu = true } }
    public func menu(isUp: Bool) { hasMenu = isUp }

    /// Asked once for each press that counts, just before or after its end is told.
    public func opens(now: ContinuousClock.Instant = .now) -> Bool {
        // A touch ends once. What is left of it must not stop a press that comes without one, as from a keyboard.
        defer { began = nil; ended = nil; hasMenu = false }
        let opens = !hasMenu && !wasHeld(now)
        if opens { offersMenu = false }
        return opens
    }
    private func wasHeld(_ now: ContinuousClock.Instant) -> Bool {
        // Nothing is known of this touch: the times are from one before.
        guard let began, ended.map({ now - $0 < .milliseconds(300) }) ?? true else { return false }
        return (ended ?? now) - began >= Self.hold
    }
}
