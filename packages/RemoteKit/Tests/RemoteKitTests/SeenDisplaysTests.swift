import Foundation
import Testing
@testable import RemoteKit

@Suite struct SeenDisplaysTests {
    /// The macro can't look into calls that change something.
    func yes(_ isTrue: Bool, _ why: Comment? = nil, at place: SourceLocation = #_sourceLocation) { #expect(isTrue, why, sourceLocation: place) }
    func id(_ number: UInt32) -> DisplayID { DisplayID(number)! }
    func list(_ ids: UInt32...) -> [Display] { ids.enumerated().map { Display(id: id($1), x: $0 * 1920, y: 0, width: 1920, height: 1080) } }
    func seen(_ all: [Display]) -> SeenDisplays { var seen = SeenDisplays(); _ = seen.listed(all); _ = seen.sees(all[0].id); return seen }

    /// A computer from before, or with one display: as it always was.
    @Test func withoutAListNothingChanges() {
        var old = SeenDisplays()
        yes(!old.sees(nil) && old.said == nil && old.acceptsPointer && old.types() && old.next == nil && old.choice.isEmpty)
        yes(!old.ask(id(1), at: 0))
        // Not even when its videoConfig said one.
        _ = old.sees(id(1))
        yes(old.said == nil && old.types())
        let one = seen(list(5))
        yes(one.choice.isEmpty && one.next == nil && one.said == id(5))
    }

    @Test func noClickBetweenAskingAndSeeing() {
        var seen = seen(list(1, 2))
        yes(seen.said == id(1) && seen.acceptsPointer)
        yes(!seen.ask(id(1), at: 0), "Already there")
        yes(!seen.ask(id(9), at: 0) && seen.acceptsPointer)
        yes(seen.ask(id(2), at: 0) && !seen.acceptsPointer && seen.said == id(1) && seen.target == id(2))
        yes(seen.sees(id(2)))
        yes(seen.acceptsPointer && seen.said == id(2) && seen.note == nil)
    }

    @Test func nextGoesOneFurtherWhileItChanges() {
        var seen = seen(list(4, 7, 5))
        yes(seen.next == id(7))
        yes(seen.ask(id(7), at: 0) && seen.next == id(5) && seen.ask(id(5), at: 0.1) && seen.next == id(4))
        // The one before is there first. Still no click.
        yes(seen.sees(id(7)) && !seen.acceptsPointer && seen.said == id(7))
        yes(seen.sees(id(5)) && seen.acceptsPointer)
        yes(seen.number(id(5)) == 3)
    }

    @Test func askingForTheOldOneEndsIt() {
        var seen = seen(list(1, 2))
        _ = seen.ask(id(2), at: 0)
        yes(seen.ask(id(1), at: 1) && seen.acceptsPointer && seen.look(piece: nil, at: 60) == nil && seen.note == nil && seen.types())
        // It comes after all, and then the old one again.
        yes(seen.sees(id(2)) && seen.said == id(2) && !seen.types())
        yes(seen.sees(id(1)) && seen.types())
    }

    @Test func afterASecondItSaysSoAfterFiveItGivesUp() {
        var seen = seen(list(1, 2))
        _ = seen.ask(id(2), at: 10)
        yes(seen.slowNumber(at: 10.9) == nil && seen.slowNumber(at: 11) == 2)
        yes(seen.look(piece: 3, at: 14.9) == nil)
        yes(seen.look(piece: 3, at: 15) == id(1) && seen.note == .cannotShow(2) && seen.acceptsPointer && seen.slowNumber(at: 15) == nil)
    }

    /// The new picture may take long on a slow line. The old display's own large ones don't keep it waiting for ever.
    @Test func piecesKeepItWaiting() {
        var seen = seen(list(1, 2))
        _ = seen.ask(id(2), at: 0)
        yes(seen.look(piece: 4, at: 8.9) == nil && seen.look(piece: 14.9, at: 14.9) == nil)
        var other = seen
        yes(other.look(piece: 15, at: 15) == id(1))
        seen.begun(id(2), at: 14.9)
        yes(seen.look(piece: 15, at: 15) == nil && seen.look(piece: 30, at: 34.9) == nil && seen.look(piece: 30, at: 35) == id(1))
    }

    @Test func aListEndsTheWaiting() {
        var seen = seen(list(1, 2, 3))
        _ = seen.ask(id(3), at: 0)
        // With the number it had when it was chosen.
        yes(seen.listed(list(1, 3)) == id(1) && seen.note == .cannotShow(3) && seen.acceptsPointer)
        yes(seen.listed(list(1, 3)) == nil && seen.note == .cannotShow(3))
        // Comes after all.
        yes(seen.sees(id(3)) && seen.said == id(3))
        // The old one isn't there any more, so there is nothing to ask for.
        _ = seen.ask(id(1), at: 9)
        yes(seen.listed(list(1)) == nil)
    }

    @Test func unpluggedItSaysWhichOne() {
        var seen = seen(list(1, 2, 3))
        _ = seen.ask(id(3), at: 0); _ = seen.sees(id(3))
        yes(seen.listed(list(1, 2)) == nil && seen.note == nil, "It may be back in a moment")
        yes(seen.listed(list(2, 1)) == nil)
        yes(seen.sees(id(2)) && seen.note == .disconnected(3))
        yes(!seen.types() && seen.note == .clickFirst)
    }
    @Test func backBeforeItChangedOrLeftByHand() {
        var back = seen(list(1, 2))
        _ = back.listed(list(2)); _ = back.listed(list(1, 2))
        _ = back.ask(id(2), at: 5); _ = back.sees(id(2))
        yes(back.note == nil)
        var byHand = seen(list(1, 2, 3))
        _ = byHand.listed(list(2, 3)); _ = byHand.ask(id(3), at: 1); _ = byHand.sees(id(3))
        yes(byHand.note == nil)
    }

    @Test func typingWaitsForAClick() {
        var seen = seen(list(1, 2))
        yes(seen.types())
        _ = seen.ask(id(2), at: 0)
        yes(!seen.types() && seen.note == .clickFirst, "Nobody knows yet where it would go")
        _ = seen.sees(id(2))
        yes(!seen.types() && seen.note == .clickFirst)
        seen.forgetNote()
        yes(!seen.types(isRepeat: true) && seen.note == nil, "The same key, still held")
        yes(!seen.types() && seen.note == .clickFirst)
        seen.clicked(2)
        yes(seen.note == .clickFirst)
        seen.clicked(1)
        yes(seen.note == nil && !seen.types(isRepeat: true) && seen.types() && seen.types(isRepeat: true))
        // Back to the first one, where the last click isn't any more, and here again.
        _ = seen.ask(id(1), at: 9); _ = seen.sees(id(1))
        yes(!seen.types())
        _ = seen.ask(id(2), at: 10)
        yes(seen.note == nil && !seen.types() && seen.note == nil, "There it goes on by itself")
        _ = seen.sees(id(2))
        yes(seen.types())
    }

    @Test func withOneDisplayLeftTypingGoesOnWithItsPicture() {
        // The other one goes.
        var stays = seen(list(1, 2))
        _ = stays.ask(id(2), at: 0); _ = stays.sees(id(2))
        yes(!stays.types())
        _ = stays.listed(list(2))
        yes(!stays.types())
        yes(!stays.sees(id(2)) && stays.note == nil && stays.types())
        // The one that is shown goes.
        var goes = seen(list(1, 2))
        _ = goes.listed(list(2))
        yes(!goes.types() && goes.note == nil)
        yes(goes.sees(id(2)) && goes.types() && goes.note == .disconnected(1))
        // Another one is connected again before the picture came.
        var again = seen(list(1, 2))
        _ = again.listed(list(2)); _ = again.listed(list(2, 3)); _ = again.sees(id(2))
        yes(!again.types())
    }

    /// The one that was asked for is gone before its picture comes.
    @Test func aLatePictureOfOneThatIsGoneDoesNotShutTyping() {
        var seen = seen(list(1, 2, 3))
        _ = seen.ask(id(2), at: 0); _ = seen.sees(id(2))
        _ = seen.ask(id(3), at: 1)
        _ = seen.listed(list(1)); _ = seen.sees(id(3))
        yes(!seen.types(), "What one sees isn't there any more")
        _ = seen.sees(id(1))
        yes(seen.types() && seen.note != .clickFirst)
        // Connected again before the picture of the first one came.
        var back = self.seen(list(1, 2, 3))
        _ = back.ask(id(3), at: 1); _ = back.listed(list(1)); _ = back.sees(id(3)); _ = back.listed(list(1, 3))
        yes(!back.types(), "Nobody clicked there")
    }

    /// Typed on the only one: the keys are there now, as if it had been clicked.
    @Test func beingAloneCountsAsTheLastClick() {
        var seen = self.seen(list(1, 2))
        _ = seen.ask(id(2), at: 0); _ = seen.sees(id(2))
        _ = seen.listed(list(2)); _ = seen.sees(id(2))
        yes(seen.types())
        _ = seen.listed(list(1, 2)); _ = seen.ask(id(1), at: 9); _ = seen.sees(id(1))
        yes(!seen.types())
        _ = seen.ask(id(2), at: 10); _ = seen.sees(id(2))
        yes(seen.types())
    }

    /// It comes after all, but the old one was asked for by then and follows. The message says why one is back there.
    @Test func aPictureThatComesTooLateDoesNotTakeTheMessageAway() {
        var seen = seen(list(1, 2))
        _ = seen.ask(id(2), at: 0)
        yes(seen.look(piece: nil, at: 5) == id(1) && seen.note == .cannotShow(2))
        yes(seen.sees(id(2)) && seen.sees(id(1)) && seen.note == .cannotShow(2))
        yes(seen.types())
    }

    // MARK: Against the other side

    /// Both sides with the same wishes, breaks and clicks, and messages that cross: a click never counts for another display than the one that was
    /// seen, and once all is quiet both mean the same one.
    @Test func neverOnAnotherDisplay() {
        struct Random: RandomNumberGenerator { var state: UInt64; mutating func next() -> UInt64 { state = state &* 6364136223846793005 &+ 1442695040888963407; return state ^ state >> 29 } }
        enum ToViewer { case list([Display]), picture(DisplayID) }
        enum ToHost { case show(DisplayID), click(DisplayID?), key, confirm }
        var changes = 0, clicks = 0, keys = 0, alone = 0
        for seed in 1...400 as ClosedRange<UInt64> {
            var random = Random(state: seed), time = 0.0
            let all = (0..<4).map { HostDisplays.Seen(key: "\($0)", x: $0 * 1000, y: 0, width: 1000, height: 800, isMain: $0 == 0) }
            var desk = all, host = HostDisplays(all)!, viewer = SeenDisplays()
            var down: [ToViewer] = [], up: [ToHost] = [], starting: DisplayID?
            func act(_ acts: [HostDisplays.Act]) {
                for act in acts {
                    switch act {
                    case .list(let list): down.append(.list(list.displays))
                    case .start(let id, _): starting = id
                    case .whole: down.append(.picture(host.shown))
                    case .giveUp: break
                    }
                }
            }
            act(host.look(desk, at: 0)); down.append(.picture(host.shown))
            for _ in 0..<300 {
                time += 0.1
                switch Int.random(in: 0..<12, using: &random) {
                case 0: if let wish = viewer.all.randomElement(using: &random)?.id, viewer.ask(wish, at: time) { up.append(.show(wish)) }
                case 1: if let wish = viewer.next, viewer.ask(wish, at: time) { up.append(.show(wish)) }
                case 2: if Int.random(in: 0..<4, using: &random) == 0 { desk = all.filter { _ in Bool.random(using: &random) }; if desk.isEmpty { desk = [all[1]] }; if !desk.contains(where: \.isMain) { desk[0].isMain = true } }
                case 3, 4: if viewer.acceptsPointer, viewer.shown != nil { up.append(.click(viewer.said)); viewer.clicked(0) }
                case 5, 6: if viewer.types() { up.append(.key) }
                case 7: if let id = starting {
                    starting = nil
                    let isShown = host.isWanted(id) && Int.random(in: 0..<5, using: &random) > 0
                    act(host.ended(id, isShown: isShown, at: time))
                    if isShown { down.append(.picture(id)); changes += 1 }
                }
                default: break
                }
                act(host.look(desk, at: time))
                if let old = viewer.look(piece: nil, at: time) { up.append(.show(old)) }
                if !down.isEmpty, Bool.random(using: &random) {
                    switch down.removeFirst() {
                    case .list(let list): if let old = viewer.listed(list) { up.append(.show(old)) }
                    case .picture(let id): _ = viewer.sees(id); up.append(.confirm)
                    }
                }
                if !up.isEmpty, Bool.random(using: &random) {
                    switch up.removeFirst() {
                    case .show(let id): act(host.show(id, at: time))
                    case .click(let display): if host.accepts(button: 0, on: display) { yes(display == host.shown); clicks += 1 }
                    case .key: if host.acceptsTyping { keys += 1 }
                    case .confirm: host.confirmed()
                    }
                }
            }
            // Once all is quiet, both mean the same display.
            for _ in 0..<40 {
                time += 0.5
                if let id = starting { starting = nil; act(host.ended(id, isShown: host.isWanted(id), at: time)); if host.shown == id { down.append(.picture(id)) } }
                act(host.look(desk, at: time))
                for one in down { switch one { case .list(let list): if let old = viewer.listed(list) { up.append(.show(old)) }; case .picture(let id): _ = viewer.sees(id); up.append(.confirm) } }
                down = []
                if let old = viewer.look(piece: nil, at: time) { up.append(.show(old)) }
                for one in up { switch one { case .show(let id): act(host.show(id, at: time)); case .confirm: host.confirmed(); default: break } }
                up = []
            }
            yes(viewer.shown == host.shown && viewer.acceptsPointer && viewer.number(viewer.shown) != nil, "\(seed)")
            if viewer.all.count == 1 { yes(viewer.types() && host.acceptsTyping, "\(seed): one display needs no click"); alone += 1 }
        }
        yes(changes > 1000 && clicks > 1000 && keys > 1000 && alone > 50)
    }

    // MARK: Shapes

    private let laptop = Display(id: DisplayID(7)!, x: 0, y: 0, width: 1440, height: 900)
    private let onItsLeft = Display(id: DisplayID(3)!, x: -1920, y: -100, width: 1920, height: 1080)
    private let upright = Display(id: DisplayID(9)!, x: 1440, y: -400, width: 1080, height: 1920)

    @Test func asOnTheDeskFourApart() {
        for (width, least) in [(268.0, 28.0), (288.0, 44.0)] {
            for all in [[laptop, onItsLeft], [laptop, onItsLeft, upright]] {
                let places = DeskShapes.places(all, width: width, height: 96, least: least)
                yes(abs(places.map(\.minX).min()!) < 0.01 && abs(places.map(\.minY).min()!) < 0.01)
                yes(places.map(\.maxX).max()! < width + 0.01 && places.map(\.maxY).max()! < 96.01)
            }
        }
        let places = DeskShapes.places([laptop, onItsLeft], width: 268, height: 96, least: 28)
        yes(abs(places[0].minX - places[1].maxX - 4) < 0.01 && places[1].minY < places[0].minY)
        yes(DeskShapes.places([], width: 268, height: 96, least: 28).isEmpty)
    }

    @Test func tooSmallToPressMeansRows() {
        let wall = (0..<7).map { Display(id: id(UInt32($0) + 1), x: $0 * 1920, y: 0, width: 1920, height: 1080) }
        let places = DeskShapes.places(wall, width: 288, height: 96, least: 44)
        yes(Set(places.map { [$0.width, $0.height] }) == [[52, 52]] && places.map(\.maxX).max()! <= 288)
        yes(places.filter { $0.minY == 0 }.count == 5)
        // The main one isn't always the first from the left.
        let few = DeskShapes.places([laptop, Display(id: id(3), x: -9000, y: 0, width: 9000, height: 400)], width: 268, height: 96, least: 28)
        yes(few[1] == CGRect(x: 0, y: 0, width: 76, height: 52) && few[0].minX == 80)
        // The farthest a list may say.
        let far = DeskShapes.places([Display(id: id(1), x: -1_000_000, y: 0, width: 1, height: 1), Display(id: id(2), x: 1_000_000, y: 1_000_000, width: 1_000_000, height: 1)], width: 268, height: 96, least: 28)
        yes(far.allSatisfy { $0.width == 76 })
        yes(DeskShapes.rowWidth(2) == 156 && DeskShapes.rowWidth(4) == 220 && DeskShapes.rowWidth(9) == 220)
    }

    /// Where the round button stands, the pill stands too, and comes back to.
    @Test func thePillHasTheSameMiddle() {
        func at(_ place: Double, _ long: Double) -> Double { TopEdge.middle(place, size: 36, long: long, width: 390) }
        yes(at(0.5, 88) == 195 && at(0.3, 88) == at(0.3, 36) && at(0.3, 36) == TopEdge.middle(0.3, size: 36, width: 390))
        yes(at(0, 88) == 12 + 44 && at(1, 88) == 390 - 12 - 44)
    }

    @Test func arrowsGoToTheNeighbour() {
        let places = DeskShapes.places([laptop, onItsLeft, upright], width: 268, height: 96, least: 28)
        yes(DeskShapes.neighbour(of: 0, .left, in: places) == 1 && DeskShapes.neighbour(of: 0, .right, in: places) == 2)
        yes(DeskShapes.neighbour(of: 1, .right, in: places) == 0 && DeskShapes.neighbour(of: 1, .left, in: places) == nil && DeskShapes.neighbour(of: 9, .left, in: places) == nil)
    }
}
