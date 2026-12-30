import Foundation
import Testing
@testable import RemoteKit

@Suite struct HostDisplaysTests {
    typealias Seen = HostDisplays.Seen
    let main = Seen(key: "main", x: 0, y: 0, width: 1512, height: 982, isMain: true)
    let left = Seen(key: "left", x: -1920, y: -200, width: 1920, height: 1080, isMain: false)
    let right = Seen(key: "right", x: 1512, y: 0, width: 2560, height: 1440, isMain: false)
    func id(_ number: UInt32) -> DisplayID { DisplayID(number)! }

    /// The usual beginning: the list is out, the main one is shown.
    func desk(_ all: [Seen]) -> HostDisplays { var desk = HostDisplays(all)!; _ = desk.look(all, at: 0); return desk }
    /// The numbers on the list that goes out.
    func list(_ acts: [HostDisplays.Act]) -> [UInt32]? { acts.lazy.compactMap { if case .list(let all) = $0 { all.displays.map(\.id.number) } else { nil } }.first }
    func starts(_ acts: [HostDisplays.Act]) -> [String] { acts.compactMap { if case .start(_, let key) = $0 { key } else { nil } } }
    func change(_ desk: inout HostDisplays, to number: UInt32, at time: Double) {
        #expect(desk.show(id(number), at: time).count == 1)
        #expect(desk.isWanted(id(number)))
        #expect(desk.ended(id(number), isShown: true, at: time) == [])
        #expect(desk.shown == id(number))
    }

    @Test func theMainOneIsFirstAndShown() throws {
        var desk = try #require(HostDisplays([right, main, left]))
        #expect(HostDisplays([]) == nil)
        guard case .list(let all) = desk.look([right, main, left], at: 0).first else { Issue.record("no list"); return }
        #expect(all.displays.map(\.x) == [0, -1920, 1512] && all.displays[1].y == -200 && all.displays[0].id == desk.shown)
        #expect(Displays.read(try JSONEncoder().encode(all)) == all, "A viewer takes it")
        #expect(desk.look([left, main, right], at: 5) == [], "Another order is no news")
    }

    /// The place is seen from the main one, wherever the system counts from.
    @Test func anotherMainOneChangesTheNumbersNotThePicture() {
        var desk = desk([main, left]), other = [main, left]
        other[0].isMain = false; other[1].isMain = true
        guard case .list(let all) = desk.look(other, at: 3).first else { Issue.record("no list"); return }
        #expect(all.displays.map(\.id.number) == [2, 1] && all.displays[1].x == 1920 && all.displays[1].y == 200)
        #expect(desk.shown == id(1) && desk.accepts(id(1)))
    }

    @Test func newsAtMostOnceASecond() {
        var desk = desk([main])
        #expect(list(desk.look([main, left], at: 0.5)) == nil)
        #expect(desk.show(id(2), at: 0.6) == [], "Not on a list that was sent")
        #expect(list(desk.look([main, left], at: 1.1)) == [1, 2])
        #expect(list(desk.look([main], at: 1.5)) == nil && list(desk.look([main, left], at: 1.8)) == nil && list(desk.look([main, left], at: 3)) == nil, "Back before anybody heard of it")
        // The same one keeps its number, another one never gets it.
        #expect(list(desk.look([main, right], at: 4)) == [1, 3])
        #expect(list(desk.look([main, left, right], at: 6)) == [1, 2, 3])
    }

    @Test func neverMoreThanSixteenAndAlwaysTheShownOne() {
        let many = (0..<20).map { Seen(key: "\($0)", x: $0 * 100, y: 0, width: 100, height: 100, isMain: $0 == 0) }
        var desk = desk(Array(many.suffix(1)) + [many[0]])
        change(&desk, to: 2, at: 1)
        let all = list(desk.look(many, at: 3))
        #expect(all?.count == 16 && all?.first == 1 && all?.last == 2)
    }

    @Test func onlyTheLastWishCounts() {
        var desk = desk([main, left, right])
        #expect(starts(desk.show(id(2), at: 1)) == ["left"])
        for _ in 0..<10 { #expect(desk.show(id(2), at: 1) == []); #expect(desk.show(id(3), at: 1) == [], "One at a time") }
        #expect(!desk.isWanted(id(2)))
        #expect(starts(desk.ended(id(2), isShown: false, at: 2)) == ["right"])
        #expect(desk.ended(id(3), isShown: true, at: 2) == [] && desk.shown == id(3))
        #expect(desk.show(id(9), at: 3) == [] && desk.show(id(3), at: 3) == [])
    }

    /// Whoever doesn't want to wait any longer asks for the old one.
    @Test func askingForTheOldOneEndsIt() {
        var desk = desk([main, left])
        _ = desk.show(id(2), at: 1)
        #expect(desk.show(id(1), at: 2) == [] && !desk.isWanted(id(2)))
        #expect(desk.ended(id(2), isShown: false, at: 3) == [] && desk.shown == id(1))
        #expect(desk.look([main, left], at: 4) == [], "No answer is needed")
        #expect(desk.accepts(id(1)) && desk.acceptsTyping)
    }

    @Test func theListAgainWhenItCannotBeShown() {
        var desk = desk([main, left])
        _ = desk.show(id(2), at: 0.2)
        #expect(desk.ended(id(2), isShown: false, at: 0.4) == [])
        #expect(desk.look([main, left], at: 0.6) == [])
        #expect(list(desk.look([main, left], at: 1.2)) == [1, 2])
        #expect(desk.shown == id(1) && desk.accepts(id(1)))
        // It went while it was chosen.
        _ = desk.look([main], at: 1.3)
        #expect(desk.show(id(2), at: 1.4) == [])
        #expect(list(desk.look([main], at: 2.5)) == [1])
    }

    // MARK: Clicking and typing

    @Test func aClickOnTheOldPictureLandsNowhere() {
        var desk = desk([main, left])
        #expect(desk.accepts(id(1)) && desk.accepts(nil))
        change(&desk, to: 2, at: 1)
        #expect(!desk.accepts(id(1)) && !desk.accepts(button: 0, on: id(1)) && !desk.acceptsTyping)
        #expect(desk.accepts(id(2)))
    }

    @Test func typingWaitsForAClick() {
        var desk = desk([main, left])
        #expect(desk.acceptsTyping, "Right after opening")
        change(&desk, to: 2, at: 1)
        #expect(!desk.acceptsTyping)
        desk.confirmed()
        #expect(!desk.acceptsTyping)
        let middle = desk.accepts(button: 2, on: id(2))
        #expect(middle && !desk.acceptsTyping, "The middle one doesn't count")
        change(&desk, to: 1, at: 2)
        #expect(desk.acceptsTyping, "Where the session began")
        change(&desk, to: 2, at: 3)
        let right = desk.accepts(button: 1, on: id(2))
        #expect(right && desk.acceptsTyping)
        change(&desk, to: 1, at: 4)
        #expect(!desk.acceptsTyping, "The last click was on the other one")
        change(&desk, to: 2, at: 5)
        #expect(desk.acceptsTyping)
    }

    // MARK: One goes away

    @Test func theMainOneComesAfterTwoSeconds() {
        var desk = desk([main, left])
        change(&desk, to: 2, at: 1)
        _ = desk.accepts(button: 0, on: id(2))
        var acts = desk.look([main], at: 5)
        #expect(list(acts) == [1] && !acts.contains(.whole) && starts(acts) == [])
        #expect(!desk.accepts(id(2)) && !desk.accepts(nil) && !desk.accepts(button: 0, on: id(2)) && !desk.acceptsTyping)
        #expect(desk.look([main], at: 6.9) == [])
        acts = desk.look([main], at: 7)
        #expect(starts(acts) == ["main"])
        _ = desk.ended(id(1), isShown: true, at: 7.2)
        #expect(desk.accepts(id(1)) && !desk.accepts(nil), "One that doesn't say which display it means waits for the picture")
        #expect(!desk.acceptsTyping)
        desk.confirmed()
        #expect(desk.accepts(nil) && desk.acceptsTyping, "Only one is left, so all windows are there")
        // It comes back: nothing changes by itself.
        #expect(starts(desk.look([main, left], at: 9)) == [] && desk.shown == id(1) && desk.acceptsTyping)
    }

    /// The smaller desk is seen before macOS says that the pictures stopped, or after it.
    @Test(arguments: [true, false]) func unpluggingTheShownOneIsNotTheEnd(isSeenFirst: Bool) {
        var desk = desk([main, left])
        change(&desk, to: 2, at: 1)
        if isSeenFirst { _ = desk.look([main], at: 5) }
        #expect(desk.stopped(at: 5.1) == [])
        _ = desk.look([main], at: 5.2)
        #expect(starts(desk.look([main], at: 7.3)) == ["main"])
        _ = desk.ended(id(1), isShown: true, at: 7.4)
        #expect(desk.shown == id(1))
        #expect(desk.stopped(at: 8) == [.giveUp], "Really the only one")
    }

    /// The other one drops out for a moment and is back before the viewer has the whole picture.
    @Test func aShortDropOutOpensNoTyping() {
        var desk = desk([main, left])
        change(&desk, to: 2, at: 1)
        #expect(desk.look([left], at: 3).contains(.whole))
        _ = desk.look([main, left], at: 3.3)
        desk.confirmed()
        #expect(!desk.acceptsTyping, "The last click was on the one that is back")
        // Gone again before the viewer heard that it was back. It types, so this must count.
        #expect(desk.look([left], at: 3.6) == [])
        #expect(desk.acceptsTyping)
    }

    @Test func aListWithTwoEndsBeingAlone() {
        var desk = desk([main, left])
        change(&desk, to: 2, at: 1)
        _ = desk.look([left], at: 3)
        _ = desk.look([main, left], at: 3.3)
        desk.confirmed()
        #expect(list(desk.look([main, left], at: 4.1)) == [1, 2])
        #expect(!desk.acceptsTyping)
        #expect(desk.look([left], at: 4.3) == [] && !desk.acceptsTyping, "The viewer waits for a click too")
    }

    /// Typed on the only one: the keys are there now, as if it had been clicked.
    @Test func beingAloneCountsAsTheLastClick() {
        var desk = desk([main, left])
        change(&desk, to: 2, at: 1)
        _ = desk.look([left], at: 3)
        desk.confirmed()
        #expect(desk.acceptsTyping)
        _ = desk.look([main, left], at: 5)
        change(&desk, to: 1, at: 6)
        #expect(!desk.acceptsTyping)
        change(&desk, to: 2, at: 7)
        #expect(desk.acceptsTyping)
    }

    @Test func typingStillWaitsWithTwoLeft() {
        var desk = desk([main, left, right])
        change(&desk, to: 2, at: 1)
        _ = desk.look([main, right], at: 5)
        #expect(starts(desk.look([main, right], at: 7)) == ["main"])
        _ = desk.ended(id(1), isShown: true, at: 7)
        desk.confirmed()
        #expect(desk.acceptsTyping, "The session began there, and no click came after that")
        change(&desk, to: 3, at: 8)
        _ = desk.accepts(button: 0, on: id(3))
        _ = desk.look([main, left], at: 10)
        #expect(starts(desk.look([main, left], at: 12)) == ["main"])
        _ = desk.ended(id(1), isShown: true, at: 12)
        desk.confirmed()
        #expect(!desk.acceptsTyping)
    }

    @Test func aShortBreakChangesNothing() {
        var desk = desk([main, left])
        change(&desk, to: 2, at: 1)
        _ = desk.look([main], at: 5)
        #expect(starts(desk.look([main, left], at: 6.5)) == [])
        #expect(starts(desk.look([main, left], at: 20)) == [] && desk.shown == id(2) && desk.accepts(id(2)))
        // Back while the main one was already starting.
        _ = desk.look([main], at: 21)
        #expect(starts(desk.look([main], at: 23)) == ["main"])
        _ = desk.look([main, left], at: 23.1)
        #expect(!desk.isWanted(id(1)))
        #expect(desk.ended(id(1), isShown: false, at: 23.2) == [] && desk.shown == id(2))
    }

    /// Unplugging also stops the pictures. After it is back they have to start again.
    @Test func itsPicturesStartAgain() {
        var desk = desk([main, left])
        change(&desk, to: 2, at: 1)
        _ = desk.accepts(button: 0, on: id(2))
        #expect(desk.stopped(at: 5) == [])
        #expect(starts(desk.look([main], at: 5.6)) == [])
        #expect(starts(desk.look([main, left], at: 6)) == ["left"])
        #expect(desk.isWanted(id(2)))
        _ = desk.ended(id(2), isShown: true, at: 6.3)
        #expect(desk.accepts(id(2)) && desk.accepts(nil) && desk.acceptsTyping && starts(desk.look([main, left], at: 9)) == [])
    }

    @Test func itEndsWhenNothingCanBeShown() {
        var alone = desk([main])
        #expect(alone.stopped(at: 1) == [.giveUp])
        var desk = desk([main, left]), ends = 0, tries = 0, time = 1.0
        #expect(desk.stopped(at: time) == [])
        while time < 60, ends == 0 {
            time += 0.25
            let acts = desk.look([main, left], at: time)
            if starts(acts) == ["main"] { tries += 1; ends = desk.ended(id(1), isShown: false, at: time).count }
        }
        #expect(tries == HostDisplays.mostTries && time < 10)
    }

    /// Only the shown one stays: typing goes on with a fresh picture, not before.
    @Test func theOtherOneGoes() {
        var desk = desk([main, left])
        change(&desk, to: 2, at: 1)
        #expect(!desk.acceptsTyping)
        var alone = left
        (alone.isMain, alone.x, alone.y) = (true, 0, 0)
        let acts = desk.look([alone], at: 3)
        #expect(list(acts) == [2] && acts.last == .whole && !desk.acceptsTyping)
        desk.confirmed()
        #expect(desk.acceptsTyping)
        // None at all for a moment, as when everything sleeps.
        #expect(desk.look([], at: 5) == [] && desk.shown == id(2) && desk.accepts(id(2)))
    }
}
