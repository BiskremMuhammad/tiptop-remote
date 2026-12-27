import Testing
@testable import RemoteKit

@MainActor struct HeldRowTests {
    let start = ContinuousClock.now
    private func at(_ milliseconds: Int) -> ContinuousClock.Instant { start + .milliseconds(milliseconds) }

    @Test func aTapOpens() {
        let row = HeldRow()
        #expect(row.opens(now: at(0)), "Also when nothing was told of it")
        row.isPressed(true, now: at(0))
        #expect(row.opens(now: at(90)))
        row.isPressed(false, now: at(90))
        #expect(row.opens(now: at(90)), "Whichever of the two comes first")
    }

    @Test func theEndOfATouchThatBroughtTheMenuOpensNothing() {
        let row = HeldRow()
        row.isPressed(true, now: at(0))
        row.menu(isUp: true)
        #expect(!row.opens(now: at(510)))
        row.isPressed(false, now: at(520))
        #expect(!row.opens(now: at(5000)), "However late")
    }

    @Test func aHeldRowOpensNothingBeforeItsMenuIsThere() {
        let row = HeldRow()
        row.isPressed(true, now: at(0))
        #expect(!row.opens(now: at(1200)))
        row.isPressed(false, now: at(1200))
        #expect(!row.opens(now: at(1200)))
    }

    @Test func theNextTapOpensAgain() {
        let row = HeldRow()
        row.isPressed(true, now: at(0)); row.menu(isUp: true); row.isPressed(false, now: at(1200))
        // The menu's end may be told late, or not at all.
        row.isPressed(true, now: at(3000))
        #expect(row.opens(now: at(3080)))
        // And its beginning.
        row.isPressed(false, now: at(3080)); row.menu(isUp: false)
        #expect(row.opens(now: at(6000)))
    }

    @Test func aLongScrollBeforeIsNotAHold() {
        let row = HeldRow()
        row.isPressed(true, now: at(0)); row.isPressed(false, now: at(2000))
        #expect(row.opens(now: at(4000)))
    }
}
