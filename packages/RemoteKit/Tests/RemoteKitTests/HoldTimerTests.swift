import Foundation
import Testing
@testable import RemoteKit

@Suite(.serialized) @MainActor struct HoldTimerTests {
    /// Lets the app do what waits, for that long.
    func go(_ seconds: Double) { RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds)) }
    /// Something that the app hears of after that time.
    func after(_ seconds: Double, _ what: @escaping @MainActor () -> Void) {
        Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { _ in MainActor.assumeIsolated { what() } }
    }

    /// The app is busy from the moment the finger is down until long after it is up. It hears of that just after the timer.
    @Test func aTapWhileTheAppIsBusyIsNoHold() {
        let hold = HoldTimer()
        var held = 0
        hold.start(0.03) { held += 1 }
        after(0.031) { hold.stop() }
        Thread.sleep(forTimeInterval: 0.2)
        go(0.3)
        #expect(held == 0)
    }

    @Test func aFingerThatStaysIsHeldOnce() {
        let hold = HoldTimer()
        var held = 0
        hold.start(0.03) { held += 1 }
        go(0.3)
        #expect(held == 1)
        // Also when the app was busy: only a little later.
        hold.start(0.03) { held += 1 }
        Thread.sleep(forTimeInterval: 0.2)
        go(0.3)
        #expect(held == 2)
    }

    @Test func stoppedItSaysNothing() {
        let hold = HoldTimer()
        var held = 0
        hold.start(0.03) { held += 1 }
        hold.stop()
        go(0.2)
        #expect(held == 0)
    }
}
