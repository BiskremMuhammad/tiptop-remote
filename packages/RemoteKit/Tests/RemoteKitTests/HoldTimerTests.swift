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

    /// The app is busy from the moment the finger is down. It hears that the finger is up just after it would have been held for long enough.
    /// Busy until right then, or for much longer.
    @Test(arguments: [0.105, 0.11, 0.13, 0.3]) func aTapWhileTheAppIsBusyIsNoHold(busy: Double) {
        let hold = HoldTimer()
        var held = 0
        hold.start(0.1) { held += 1 }
        after(0.101) { hold.stop() }
        Thread.sleep(forTimeInterval: busy)
        go(0.3)
        #expect(held == 0)
    }

    /// Also when the app was busy: only a little later.
    @Test(arguments: [0, 0.3]) func aFingerThatStaysIsHeldOnce(busy: Double) {
        let hold = HoldTimer()
        var held = 0
        hold.start(0.1) { held += 1 }
        Thread.sleep(forTimeInterval: busy)
        #expect(held == 0)
        // This computer may stand still for a while.
        let end = Date(timeIntervalSinceNow: 10)
        while held == 0, .now < end { go(0.01) }
        #expect(held == 1)
        go(0.2)
        #expect(held == 1)
    }

    @Test func stoppedItSaysNothing() {
        let hold = HoldTimer()
        var held = 0
        hold.start(0.1) { held += 1 }
        hold.stop()
        go(0.3)
        #expect(held == 0)
        // Also between the two steps.
        hold.start(HoldTimer.last + 0.01) { held += 1 }
        after(0.011) { hold.stop() }
        Thread.sleep(forTimeInterval: 0.02)
        go(0.3)
        #expect(held == 0)
    }
}
