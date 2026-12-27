import Testing
@testable import RemoteKit

@MainActor struct HeldRowTests {
    let start = ContinuousClock.now
    private func at(_ milliseconds: Int) -> ContinuousClock.Instant { start + .milliseconds(milliseconds) }

    private func pressed(_ from: Int, _ to: Int) -> HeldRow {
        let row = HeldRow()
        row.isPressed(true, now: at(from)); row.isPressed(false, now: at(to))
        return row
    }

    @Test func aTapOpens() {
        #expect(HeldRow().opens(now: at(0)), "Also when nothing was told of it")
        #expect(pressed(0, 90).opens(now: at(90)))
        let row = HeldRow()
        row.isPressed(true, now: at(0))
        #expect(row.opens(now: at(90)), "Also before its end is told")
    }

    @Test func theEndOfATouchThatBroughtTheMenuOpensNothing() {
        let before = HeldRow()
        before.isPressed(true, now: at(0)); before.menu(isUp: true)
        #expect(!before.opens(now: at(510)))
        #expect(before.offersMenu)
        let late = pressed(0, 520)
        late.menu(isUp: true)
        #expect(!late.opens(now: at(5000)), "However late")
    }

    @Test func aHeldRowOpensNothingBeforeItsMenuIsThere() {
        #expect(!pressed(0, 1200).opens(now: at(1200)))
        let row = HeldRow()
        row.isPressed(true, now: at(0))
        #expect(!row.opens(now: at(1200)))
    }

    /// The app was stuck, and heard of the beginning and the end of a hold at the same moment. It can't be told from a tap.
    @Test func onceItOpensTheSameTouchHasNoMenu() {
        let row = HeldRow()
        #expect(row.offersMenu)
        row.isPressed(true, now: at(1200))
        #expect(row.opens(now: at(1201)))
        #expect(!row.offersMenu)
        row.isPressed(false, now: at(1201))
        #expect(!row.offersMenu, "The end of it changes nothing")
        row.isPressed(true, now: at(9000))
        #expect(row.offersMenu, "The next touch has one again")
    }

    @Test func theMenuIsBackWithTheRowsAlsoWithoutATouch() {
        let row = HeldRow()
        #expect(row.opens(now: at(0)))
        row.isBack()
        #expect(row.offersMenu)
    }

    @Test func theNextTapOpensAgain() {
        let row = HeldRow()
        row.isPressed(true, now: at(0)); row.menu(isUp: true); row.isPressed(false, now: at(1200))
        // The end of the menu was never told.
        row.isPressed(true, now: at(3000))
        #expect(row.opens(now: at(3080)))
    }

    @Test func aMenuWhoseEndWasNeverToldStopsOnePressAtMost() {
        let row = HeldRow()
        row.isPressed(true, now: at(0)); row.menu(isUp: true)
        #expect(!row.opens(now: at(1200)))
        #expect(row.opens(now: at(9000)), "One that comes without a touch, as from a keyboard")
    }

    @Test func aLongScrollBeforeIsNotAHold() {
        #expect(pressed(0, 2000).opens(now: at(4000)))
    }
}
