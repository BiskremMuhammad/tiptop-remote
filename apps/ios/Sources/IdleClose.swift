import RemoteKit
import UIKit

/// Closes an open computer when nobody is touching this device, and keeps the screen on until then. Opening it again asks again.
@MainActor
final class IdleClose {
    /// Minutes. 0 is never, and that is how it begins.
    static let setting = "idleMinutes"
    private static var lastTouch = ProcessInfo.processInfo.systemUptime
    static func touched() { lastTouch = ProcessInfo.processInfo.systemUptime }

    private var timer: Timer?

    init(close: @escaping @MainActor (OpeningProblem?) -> Void) {
        Self.touched()
        UIApplication.shared.isIdleTimerDisabled = true
        timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { _ in
            MainActor.assumeIsolated {
                let minutes = UserDefaults.standard.integer(forKey: Self.setting)
                if minutes > 0, ProcessInfo.processInfo.systemUptime - Self.lastTouch > Double(minutes) * 60 { close(.unused) }
            }
        }
    }

    func stop() {
        timer?.invalidate()
        UIApplication.shared.isIdleTimerDisabled = false
    }
}
