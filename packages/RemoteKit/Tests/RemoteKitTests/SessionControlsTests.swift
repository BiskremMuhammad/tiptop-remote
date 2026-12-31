import Foundation
import Testing
@testable import RemoteKit

@Suite struct SessionControlsTests {
    /// What the other computer believes is pressed.
    private struct Other {
        var gate = KeyGate(), down: Set<UInt16> = [], cover = KeyGate.Cover.none
        /// On this keyboard.
        var held: Set<UInt16> = []
        @discardableResult mutating func change(_ modifier: UInt16) -> KeyGate.Answer {
            let isDown = held.insert(modifier).inserted
            if !isDown { held.remove(modifier) }
            return take(.modifier(modifier, down: isDown))
        }
        mutating func cover(_ now: KeyGate.Cover) { if cover == .none, now != .none { down = [] }; cover = now }
        @discardableResult mutating func take(_ event: KeyGate.Event, isShortcut: Bool = false) -> KeyGate.Answer {
            let answer = gate.take(event, cover: cover, isShortcut: isShortcut)
            switch (answer, event) {
            case (.send(let isDown, _), .down(let key, _)), (.send(let isDown, _), .up(let key)), (.send(let isDown, _), .modifier(let key, _)): if isDown { down.insert(key) } else { down.remove(key) }
            case (.openControls, _): cover(.asks)
            case (.closeTips, _): cover(.none)
            default: break
            }
            return answer
        }
    }
    private let control: UInt16 = 59, option: UInt16 = 58, shift: UInt16 = 56, command: UInt16 = 55, t: UInt16 = 17, escape: UInt16 = 53

    @Test func everyOtherKeyReachesTheOtherComputer() {
        var other = Other()
        for key in UInt16(0)...127 {
            #expect(other.take(.down(key, isRepeat: false)) == .send(down: true))
            #expect(other.take(.down(key, isRepeat: true)) == .send(down: true, isRepeat: true))
            #expect(other.take(.up(key)) == .send(down: false))
            #expect(other.change(key) == .send(down: true))
            #expect(other.change(key) == .send(down: false))
        }
        #expect(other.take(.capsLock) == .sendCapsLock)
        #expect(other.down.isEmpty)
    }

    @Test func theShortcutLeavesNothingPressed() {
        var other = Other()
        for key in [control, option, shift] { other.change(key) }
        #expect(other.down.count == 3)
        #expect(other.take(.down(t, isRepeat: false), isShortcut: true) == .openControls)
        #expect(other.down.isEmpty && other.cover == .asks)
        #expect(other.take(.down(t, isRepeat: true), isShortcut: true) == .nothing)
        // Closed while all of it is still held. T never says anything over there.
        other.cover(.none)
        #expect(other.take(.down(t, isRepeat: true), isShortcut: true) == .nothing)
        #expect(other.take(.up(t)) == .nothing)
        for key in [control, option, shift] { other.change(key) }
        #expect(other.down.isEmpty)
        #expect(other.take(.down(t, isRepeat: false)) == .send(down: true), "Without the others it is a letter again")
    }

    @Test func theKeyThatClosesNeverGoesThrough() {
        var other = Other()
        other.cover(.asks)
        #expect(other.take(.down(escape, isRepeat: false)) == .window)
        other.cover(.none)
        #expect(other.take(.down(escape, isRepeat: true)) == .nothing)
        #expect(other.take(.up(escape)) == .nothing)
        other.cover(.tips)
        // ⌘ alone doesn't close them, or the Q after it would quit something over there.
        #expect(other.change(command) == .window)
        #expect(other.cover == .tips)
        #expect(other.take(.down(12, isRepeat: false)) == .closeTips)
        #expect(other.cover == .none)
        #expect(other.take(.up(12)) == .nothing)
        #expect(other.change(command) == .nothing)
        #expect(other.down.isEmpty)
        #expect(other.take(.down(12, isRepeat: false)) == .send(down: true))
    }

    /// Whatever somebody presses in whatever order: once every key is up here, none is down there, and while something lies over the picture none ever is.
    @Test func nothingStaysPressed() {
        var random = SystemRandomNumberGenerator()
        for _ in 0..<2000 {
            var other = Other(), keys: Set<UInt16> = [], held: Set<UInt16> = []
            func check() { if other.cover != .none { #expect(other.down.isEmpty) } }
            for _ in 0..<40 {
                switch Int.random(in: 0..<10, using: &random) {
                case 0: other.cover([.none, .asks, .tips].randomElement(using: &random)!)
                case 1...3:
                    let key = [control, option, shift, command].randomElement(using: &random)!
                    if held.insert(key).inserted == false { held.remove(key) }
                    other.change(key)
                case 4...6: let key = [t, escape, 0, 1].randomElement(using: &random)!; other.take(.down(key, isRepeat: !keys.insert(key).inserted), isShortcut: key == t && held.count == 3)
                default: if let key = keys.randomElement(using: &random) { keys.remove(key); other.take(.up(key)) }
                }
                check()
            }
            for key in keys { other.take(.up(key)) }
            for key in held { other.change(key) }
            #expect(other.down.isEmpty)
        }
    }

    @Test func onlyTheLeftKeysAreTheShortcut() {
        let leftControl: UInt = 1, leftShift: UInt = 2, rightShift: UInt = 4, leftCommand: UInt = 8, leftOption: UInt = 0x20, rightOption: UInt = 0x40, rightControl: UInt = 0x2000
        func isIt(_ flags: UInt, _ key: UInt16 = 17, _ letter: String? = "T") -> Bool { KeyGate.isShortcut(flags: flags, key: key, letter: letter) }
        #expect(isIt(leftControl | leftOption | leftShift) && isIt(leftControl | leftOption | rightShift))
        for wrong in [leftControl | leftOption, leftControl | leftShift, leftOption | leftShift, rightControl | leftOption | leftShift, leftControl | rightOption | leftShift,
                      leftControl | leftOption | leftShift | leftCommand, leftControl | leftOption | rightOption | leftShift] { #expect(!isIt(wrong)) }
        let all = leftControl | leftOption | leftShift
        #expect(!isIt(all, 16, "Y") && isIt(all, 40, "T"), "What stands on the key counts")
        #expect(isIt(all, 17, "Е") && !isIt(all, 16, "Н") && !isIt(all, 17, "Y"))
    }

    @Test func aPressEndsWhereItBegan() {
        var gate = ButtonGate()
        #expect(gate.passes(0, down: true, isCovered: false) == true)
        #expect(gate.passes(0, down: false, isCovered: false) == true)
        #expect(gate.passes(0, down: true, isCovered: true) == false, "The press that closed the controls")
        #expect(gate.passes(0, down: false, isCovered: false) == false, "The press that closed the controls")
        #expect(gate.passes(1, down: true, isCovered: false) == true)
        gate.forget()
        #expect(gate.passes(1, down: false, isCovered: true) == false, "It was let go over there when they opened")
    }

    @Test func theWheelMovesOrClicks() {
        var wheel = WheelDrag()
        let there = CGPoint(x: 0.25, y: 0.5)
        #expect(wheel.move(to: .zero) == nil && wheel.end() == nil, "Not pressed for us")
        wheel.press(at: CGPoint(x: 100, y: 100), there: there)
        #expect(wheel.move(to: CGPoint(x: 104, y: 100)) == .zero && wheel.move(to: CGPoint(x: 98, y: 102)) == .zero)
        #expect(wheel.end() == .click(there), "Where it was pressed")
        wheel.press(at: CGPoint(x: 100, y: 100), there: there)
        #expect(wheel.move(to: CGPoint(x: 105, y: 100)) == CGVector(dx: 5, dy: 0), "The picture stays under the pointer")
        #expect(wheel.move(to: CGPoint(x: 104, y: 98)) == CGVector(dx: -1, dy: -2))
        #expect(wheel.move(to: CGPoint(x: 100, y: 100)) == CGVector(dx: -4, dy: 2))
        #expect(wheel.end() == .moved, "Back where it began is no click")
        #expect(wheel.end() == nil)
        wheel.press(at: .zero, there: there)
        wheel.forget()
        #expect(wheel.move(to: CGPoint(x: 50, y: 0)) == nil && wheel.end() == nil, "Something came over the picture")
    }

    @Test func zoomGoesInSteps() {
        var zoom = 1.0, seen: [Int] = []
        while let next = ZoomSteps.closer(than: zoom) { zoom = next; seen.append(ZoomSteps.percent(zoom)) }
        #expect(seen == [125, 150, 200, 300, 400, 500])
        #expect(ZoomSteps.closer(than: 1.37) == 1.5 && ZoomSteps.further(than: 1.37) == 1.25)
        #expect(ZoomSteps.further(than: 1) == nil && ZoomSteps.further(than: 1.1) == 1 && ZoomSteps.further(than: 5) == 4)
        #expect(ZoomSteps.closer(than: 1.2499) == 1.5 && ZoomSteps.isFit(1.004) && !ZoomSteps.isFit(1.01))
    }

    @Test func copiedFilesAreNewsOnlyOnce() {
        let three = CopiedFiles(id: 2, name: "Report.pdf", count: 3), again = CopiedFiles(id: 4, name: "Report.pdf", count: 3), other = CopiedFiles(id: 6, name: "Plan.pdf", count: 1)
        var offers = FileOffers()
        offers.askHow()
        #expect(offers.line == .howTo && !offers.isNew)
        offers.came(nil)
        #expect(offers.line == .howTo, "It stays until files are copied")
        offers.came(three)
        #expect(offers.line == .save(three) && offers.isNew)
        offers.close(.howTo)
        #expect(offers.line == .save(three), "An old cross closes nothing else")
        offers.close(.save(three))
        #expect(offers.line == nil && offers.isNew && offers.now == three)
        offers.askHow()
        #expect(offers.line == nil)
        offers.save(99)
        #expect(offers.now == three)
        offers.save(2)
        #expect(offers.now == nil && !offers.isNew)
        offers.came(again)
        #expect(offers.now == again && !offers.isNew && offers.line == nil)
        offers.came(other)
        #expect(offers.isNew && offers.line == .save(other))
        offers.came(nil)
        #expect(offers == FileOffers())
        offers.came(again)
        #expect(offers.isNew, "Copied by hand once more")
    }

    @Test func hardlyCloserIsAllOfIt() {
        #expect(ZoomSteps.snapped(1.049) == 1 && ZoomSteps.snapped(1.05) == 1.05 && ZoomSteps.snapped(0.4) == 1 && ZoomSteps.snapped(9) == 5)
        #expect(ZoomSteps.factor(scrolled: 0.1, isPrecise: false) == 1.1 && ZoomSteps.factor(scrolled: 7, isPrecise: false) == 1.1)
        #expect(abs(ZoomSteps.factor(scrolled: -3, isPrecise: false) * 1.1 - 1) < 1e-9)
        #expect(abs(ZoomSteps.factor(scrolled: 20, isPrecise: true) - 1.1) < 1e-9 && ZoomSteps.factor(scrolled: 0, isPrecise: true) == 1)
        #expect(ZoomSteps.factor(scrolled: .infinity, isPrecise: true) == 1)
    }

    @Test func thePointerPushesAtTheEdges() {
        #expect(EdgePush.speed(at: 32, length: 1000) == 0 && EdgePush.speed(at: 500, length: 1000) == 0 && EdgePush.speed(at: 968, length: 1000) == 0)
        #expect(EdgePush.speed(at: 0, length: 1000) == -1200 && EdgePush.speed(at: 1000, length: 1000) == 1200)
        #expect(EdgePush.speed(at: 16, length: 1000) == -700 && EdgePush.speed(at: 984, length: 1000) == 700)
        #expect(EdgePush.speed(at: -300, length: 1000) == -1200 && EdgePush.speed(at: 1300, length: 1000) == 1200)
        #expect(EdgePush.speed(at: 31.9, length: 1000) < -200 && EdgePush.speed(at: 31.9, length: 1000) > -210)
    }

    /// Another app was in front in between, and nobody heard what was let go or pressed there.
    @Test func modifiersAreNeverTheWrongWayRound() {
        var gate = KeyGate()
        #expect(gate.take(.modifier(command, down: true), cover: .none) == .send(down: true))
        gate.forget()
        #expect(gate.take(.modifier(command, down: false), cover: .none) == .send(down: false))
        #expect(gate.take(.modifier(command, down: true), cover: .none) == .send(down: true))
        #expect(gate.take(.modifier(control, down: true), cover: .asks) == .window)
        #expect(gate.take(.modifier(control, down: true), cover: .none) == .send(down: true), "Its end was lost")
        #expect(gate.take(.modifier(control, down: false), cover: .none) == .send(down: false))
    }

    @Test func tabGoesRound() {
        var ring = FocusRing<Int>()
        ring.move(back: false, through: [])
        #expect(ring.now == nil)
        var way: [Int?] = []
        for _ in 0..<4 { ring.move(back: false, through: [1, 2, 3]); way.append(ring.now) }
        #expect(way == [1, 2, 3, 1])
        ring.move(back: true, through: [1, 2, 3])
        #expect(ring.now == 3)
        // Files are on their way, and their tile is off.
        ring.move(back: true, through: [1, 2])
        #expect(ring.now == 2)
        ring = FocusRing()
        ring.move(back: true, through: [1, 2, 3])
        #expect(ring.now == 3)
    }
}
