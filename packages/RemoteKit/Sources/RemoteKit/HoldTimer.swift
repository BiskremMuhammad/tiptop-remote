import Foundation

/// Says when a finger that came down was held for long enough. The one who hears that it moved or went up stops it.
///
/// If the app was busy, the finger may be up long ago, with that still waiting behind this, and a tap must not become a hold. So one that
/// comes late waits a little more, once, and what waits comes first. Windows does the same in `SessionFingers.cs`.
@MainActor public final class HoldTimer {
    /// In seconds. With nothing else to do it is less late than this.
    static let late = 0.05

    private var timer: Timer?
    public init() {}

    public func start(_ seconds: Double, then: @escaping @MainActor () -> Void) { wait(seconds, mayPutOff: true, then) }
    public func stop() { timer?.invalidate(); timer = nil }

    private func wait(_ seconds: Double, mayPutOff: Bool, _ then: @escaping @MainActor () -> Void) {
        stop()
        let due = Self.now + seconds
        timer = .scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.timer = nil
                if mayPutOff, Self.now - due > Self.late { self.wait(Self.late, mayPutOff: false, then) } else { then() }
            }
        }
    }
    private static var now: Double { ProcessInfo.processInfo.systemUptime }
}
