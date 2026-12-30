import Foundation

/// Says when a finger that came down was held for long enough. The one who hears that it moved or went up stops it.
///
/// If the app was busy, the finger may be up long ago, with that still waiting behind this, and a tap must not become a hold. So it waits in
/// two steps, and between them comes what waits. Windows does the same in `SessionFingers.cs`.
@MainActor public final class HoldTimer {
    /// The second step, in seconds.
    static let last = 0.05

    private var timer: Timer?
    public init() {}

    public func start(_ seconds: Double, then: @escaping @MainActor () -> Void) {
        wait(seconds - Self.last) { [weak self] in self?.wait(Self.last, then) }
    }
    public func stop() { timer?.invalidate(); timer = nil }

    private func wait(_ seconds: Double, _ then: @escaping @MainActor () -> Void) {
        stop()
        timer = .scheduledTimer(withTimeInterval: seconds, repeats: false) { _ in MainActor.assumeIsolated { then() } }
    }
}
