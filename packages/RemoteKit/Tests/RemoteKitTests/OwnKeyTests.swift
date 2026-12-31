import Foundation
import Testing
@testable import RemoteKit

@Suite struct OwnKeyTests {
    private static let right = OwnKey.rightOption, left: UInt16 = 0xE2, shift: UInt16 = 0xE1, control: UInt16 = 0xE0, command: UInt16 = 0xE3
    private static let c: UInt16 = 0x06, d: UInt16 = 0x07, s: UInt16 = 0x16, x: UInt16 = 0x1B, tab: UInt16 = 0x2B
    private var right: UInt16 { Self.right }

    /// A Mac as its screen puts it together: `OwnKey` first, then `KeyGate`. `there` is what the other computer believes is pressed.
    private struct Mac {
        var own = OwnKey(letters: "DSGFCL"), gate = KeyGate(), key: UInt16? = OwnKey.rightOption
        var there: Set<UInt16> = [], did: [String] = [], cannot: Set<Character> = []
        var lists = false, clock = false, controls = false, question = false
        /// "Alt works as Command".
        var swaps = false
        /// With an Arabic keyboard no key writes a Latin letter.
        var writes: (UInt16) -> String? = { TypedKeys.letters[$0] }
        /// On this keyboard.
        var held: Set<UInt16> = []

        private static let bits: [UInt16: UInt] = [0xE1: 0x2_0002, 0xE5: 0x2_0004, 0xE0: 0x4_0001, 0xE4: 0x4_2000, 0xE2: 0x8_0020, 0xE6: 0x8_0040, 0xE3: 0x10_0008, 0xE7: 0x10_0010]
        static func isModifier(_ key: UInt16) -> Bool { bits[key] != nil }
        var flags: UInt { held.reduce(0) { $0 | (Self.bits[$1] ?? 0) } }
        var now: OwnKey.Now { .init(own: key, down: own.down, macFlags: flags, cover: question ? .question : isCovered ? .ours : .none) }
        var isCovered: Bool { question || lists || controls || own.isLeaving }

        mutating func send(_ usage: UInt16, _ down: Bool) {
            let usage = swaps ? [0xE2: 0xE3, 0xE3: 0xE2, 0xE6: 0xE7, 0xE7: 0xE6][usage] ?? usage : usage
            #expect(!down || !isCovered, "Nothing goes there while something lies over the picture")
            if down { there.insert(usage) } else { there.remove(usage) }
            did.append(String(usage, radix: 16) + (down ? "+" : "-"))
        }
        /// The same in one step for everything that lies over the picture.
        mutating func cover(_ change: (inout Mac) -> Void) {
            let was = isCovered, asked = question
            change(&self)
            if !was, isCovered { there = [] }
            if isCovered, !was || question != asked { act(own.covered(byQuestion: question)) }
            if !lists { own.closed() }
        }
        mutating func act(_ acts: [OwnKey.Act]) {
            for act in acts {
                switch act {
                case .send(let key, let down): send(key, down)
                case .press(let letter): did.append(String(letter)); if letter == "C" { cover { $0.controls = true } }
                case .list(let shows): if lists != shows { did.append(shows ? "list" : "gone"); cover { $0.lists = shows; if shows { $0.controls = false } } }
                case .light(let letter): did.append("light \(letter)"); cover { $0.lists = false }
                case .clock(let runs): clock = runs
                }
            }
        }
        mutating func down(_ key: UInt16, isRepeat: Bool = false) {
            held.insert(key)
            let answer = own.down(key, letter: OwnKey.letter(key, written: writes(key)), isRepeat: isRepeat, now) { [cannot] in !cannot.contains($0) }
            act(answer.acts)
            guard !answer.isOurs else { return }
            pass(Self.isModifier(key) ? .modifier(key, down: true) : .down(key, isRepeat: isRepeat), key)
        }
        mutating func up(_ key: UInt16) {
            held.remove(key)
            let answer = own.up(key, now)
            act(answer.acts)
            if !answer.isOurs { pass(Self.isModifier(key) ? .modifier(key, down: false) : .up(key), key) }
        }
        private mutating func pass(_ event: KeyGate.Event, _ key: UInt16) {
            if case .send(let isDown, let isRepeat) = gate.take(event, cover: isCovered ? .asks : .none) { if isRepeat { #expect(!isCovered); there.insert(swaps ? [0xE2: 0xE3, 0xE3: 0xE2][key] ?? key : key); did.append(String(key, radix: 16) + "*") } else { send(key, isDown) } }
        }
        mutating func wait() { if clock { clock = false; act(own.waited(now)) } }
        mutating func click() { act(own.clicked(now)) }
        /// The list faded away.
        mutating func fade() { own.gone() }
        /// Another app comes to the front.
        mutating func leave() { act(own.forget()); gate.forget(); there = [] }
        mutating func said() -> [String] { defer { did = [] }; return did }
    }

    @Test func aLetterWorksAtOnceAndAgainWithoutTheList() {
        var mac = Mac()
        mac.down(right); mac.down(Self.d); mac.down(Self.d, isRepeat: true); mac.up(Self.d); mac.down(Self.d); mac.up(Self.d)
        #expect(!mac.clock)
        mac.wait(); mac.up(right)
        #expect(mac.said() == ["D", "D"])
    }

    /// iPhone and iPad: right Option and L is @ on a German keyboard.
    @Test func leavingNeedsTheListThere() {
        let l: UInt16 = 0x0F
        var pad = Mac(own: OwnKey(letters: "DSGMCL", onlyInList: "L"))
        pad.down(right); pad.down(l); pad.up(l); pad.wait(); pad.down(l); pad.up(l); pad.up(right); #expect(pad.said() == [], "Quick, and once more")
        pad.down(right); pad.down(Self.d); pad.up(Self.d); pad.down(l); pad.up(l); pad.up(right); #expect(pad.said() == ["D"])
        pad.down(right); pad.down(Self.x); pad.up(Self.x); pad.down(l); pad.up(l); pad.up(right); #expect(pad.said() == ["e6+", "1b+", "1b-", "e6-"])
        pad.down(right); pad.down(Self.c); pad.up(Self.c); pad.down(l); pad.up(l); pad.up(right); #expect(pad.said() == ["C"], "Over the controls too")
        pad.cover { $0.controls = false }
        pad.down(right); pad.wait(); pad.down(l); pad.up(l); pad.up(right); #expect(pad.said() == ["list", "light L", "L"])
        pad.down(Self.left); pad.down(l); pad.up(l); pad.up(Self.left); #expect(pad.said() == ["e2+", "f+", "f-", "e2-"], "With the left one it writes")
        var mac = Mac()
        mac.down(right); mac.down(l); mac.up(l); mac.up(right); #expect(mac.said() == ["L"])
    }

    /// Another keyboard is chosen between two keys. On Dvorak L is where P is on QWERTY, with an Arabic one the place counts.
    @Test func leavingNeedsTheListOnAnotherKeyboardToo() {
        let l: UInt16 = 0x0F, p: UInt16 = 0x13
        let keyboards: [((UInt16) -> String?, UInt16)] = [({ TypedKeys.letters[$0] }, l), ({ $0 == p ? "l" : $0 == l ? "n" : TypedKeys.letters[$0] }, p), ({ _ in "\u{0645}" }, l)]
        for (first, one) in keyboards { for (second, two) in keyboards {
            var pad = Mac(own: OwnKey(letters: "DSGMCL", onlyInList: "L"))
            pad.writes = first
            pad.down(right); pad.down(one); pad.writes = second; pad.up(one); pad.down(two); pad.up(two); pad.up(right)
            #expect(pad.said() == [] && pad.there.isEmpty, "Quick")
            pad.writes = first
            pad.down(right); pad.wait(); pad.writes = second; pad.down(two); pad.writes = first; pad.up(two); pad.up(right)
            #expect(pad.said() == ["list", "light L", "L"] && pad.there.isEmpty && pad.own.down == nil, "In the list")
        } }
    }

    @Test func theListComesAloneAndGoesWithTheKey() {
        var mac = Mac()
        mac.down(right); #expect(mac.said() == [] && mac.own.hidden == right)
        mac.wait(); #expect(mac.said() == ["list"])
        mac.up(right); #expect(mac.said() == ["gone"] && mac.own.hidden == nil)
        mac.down(right); mac.wait(); mac.down(Self.s); mac.up(Self.s); mac.wait()
        #expect(mac.said() == ["list", "light S", "S"], "It doesn't come back before the key was let go")
        mac.down(Self.d); mac.up(right); mac.up(Self.d)
        #expect(mac.said() == ["D"])
    }

    /// After a choice, or a press beside it, one still sees it for a moment.
    @Test func whileTheListGoesOnlyOurKeysWork() {
        for leave in [{ $0.down(Self.s); $0.up(Self.s) }, { $0.cover { $0.lists = false } }] as [(inout Mac) -> Void] {
            var mac = Mac()
            mac.down(right); mac.wait(); leave(&mac); mac.did = []
            #expect(mac.own.isLeaving && mac.own.hidden == right)
            mac.down(Self.x); mac.down(Self.x, isRepeat: true); mac.down(Self.shift); mac.up(Self.shift); mac.click()
            #expect(mac.said() == [], "Nothing slips through")
            mac.down(Self.d); mac.up(Self.d); mac.wait(); #expect(mac.said() == ["D"], "At once, without a light, and it doesn't come back")
            mac.fade(); mac.up(Self.x); #expect(mac.said() == [])
            mac.down(Self.x); mac.up(Self.x); mac.up(right); #expect(mac.said() == ["e6+", "1b+", "1b-", "e6-"], "It is gone, and the key still held")
        }
    }

    @Test func onceLetGoTheKeysGoThereAtOnce() {
        var mac = Mac()
        mac.down(right); mac.wait(); mac.down(Self.s); mac.up(right); mac.did = []
        #expect(!mac.own.isLeaving && !mac.isCovered)
        mac.down(Self.x); mac.up(Self.x); mac.up(Self.s); #expect(mac.said() == ["1b+", "1b-"], "Also while it still fades")
        mac.down(right); mac.fade(); mac.down(Self.d); mac.up(Self.d); mac.up(right); #expect(mac.said() == ["D"], "The next time doesn't wait for the last")
        // A question comes while it goes.
        mac.down(right); mac.wait(); mac.down(Self.s); mac.cover { $0.question = true }; #expect(!mac.own.isLeaving)
        mac.up(Self.s); mac.up(right); mac.cover { $0.question = false }
        #expect(mac.there.isEmpty && mac.own.down == nil)
    }

    @Test func underTheListNothingGetsThroughAlsoNotLater() {
        var mac = Mac()
        mac.down(right); mac.wait(); mac.down(Self.shift); mac.down(Self.x); mac.down(Self.d); mac.up(right)
        #expect(mac.said() == ["list", "gone"], "With Shift, D isn't ours")
        mac.down(Self.x, isRepeat: true); mac.up(Self.x); mac.up(Self.shift); mac.up(Self.d)
        #expect(mac.said() == [])
    }

    @Test func aLetterWithNothingToDoGoesNowhereAndTheListStays() {
        var mac = Mac()
        mac.cannot = ["D"]
        mac.down(right); mac.down(Self.d); mac.up(Self.d); mac.up(right); #expect(mac.said() == [])
        mac.down(right); mac.wait(); mac.down(Self.d); mac.up(Self.d); #expect(mac.said() == ["list"])
        mac.up(right); #expect(mac.said() == ["gone"])
    }

    @Test func anotherKeyTakesOursAlong() {
        var mac = Mac()
        mac.down(right); mac.down(Self.x); mac.up(Self.x); mac.up(right); #expect(mac.said() == ["e6+", "1b+", "1b-", "e6-"])
        mac.down(right); mac.down(Self.x); mac.up(right); mac.up(Self.x); #expect(mac.said() == ["e6+", "1b+", "e6-", "1b-"])
        mac.down(right); mac.down(Self.x); mac.up(Self.x); mac.down(Self.s); mac.up(Self.s); mac.up(right)
        #expect(mac.said() == ["e6+", "1b+", "1b-", "S", "e6-"], "Ours is still ours")
        // One that was down before only repeats.
        mac.down(Self.x); mac.down(right); mac.down(Self.x, isRepeat: true); mac.wait(); mac.down(Self.x, isRepeat: true); mac.up(right); mac.up(Self.x)
        #expect(mac.said() == ["1b+", "1b*", "list", "gone", "1b-"])
    }

    @Test func aloneAndShortItIsForTheOtherComputer() {
        var mac = Mac()
        mac.down(right); mac.up(right); #expect(mac.said() == ["e6+", "e6-"] && !mac.clock)
        mac.swaps = true
        mac.down(right); mac.up(right); #expect(mac.said() == ["e7+", "e7-"], "Alt works as Command")
        mac.down(right); mac.down(Self.x); mac.up(Self.x); mac.up(right); #expect(mac.said() == ["e7+", "1b+", "1b-", "e7-"])
        mac.down(right); mac.down(Self.s); mac.up(Self.s); mac.up(right); #expect(mac.said() == ["S"], "The place of the key is what counts")
        var own = OwnKey(letters: "S")
        _ = own.down(right, letter: nil, .init(own: right)) { _ in true }
        #expect(own.up(right, isCancelled: true, .init(own: right)) == .init(isOurs: true, acts: [.clock(false)]), "Nobody let it go")
    }

    @Test func aClickTakesItAlong() {
        var mac = Mac()
        mac.down(right); mac.click(); mac.click(); mac.up(right); #expect(mac.said() == ["e6+", "e6-"])
        mac.down(right); mac.down(Self.d); mac.click(); mac.up(Self.d); mac.up(right); #expect(mac.said() == ["D", "e6+", "e6-"])
        mac.click(); #expect(mac.said() == [])
    }

    @Test func withAnotherModifierItIsNotOurs() {
        for other in [Self.shift, Self.control, Self.command, Self.left] {
            let name = String(other, radix: 16)
            var mac = Mac()
            mac.down(other); mac.down(right); mac.down(Self.s); mac.up(Self.s); mac.up(right); mac.up(other)
            #expect(mac.said() == ["\(name)+", "e6+", "16+", "16-", "e6-", "\(name)-"])
            mac.down(right); mac.down(other); mac.down(Self.s); mac.up(Self.s); mac.up(other); mac.up(right)
            #expect(mac.said() == ["e6+", "\(name)+", "16+", "16-", "\(name)-", "e6-"])
        }
    }

    @Test func itTakesThePlaceOfTheControls() {
        var mac = Mac()
        mac.down(right); mac.down(Self.c); mac.up(Self.c); #expect(mac.controls)
        mac.down(Self.tab); mac.up(Self.tab); mac.up(right); #expect(mac.said() == ["C"], "Tab is for the controls")
        mac.down(right); mac.wait(); #expect(mac.lists && !mac.controls)
        mac.up(right)
        // Opened while the other computer has our key: that let go of it there.
        mac.did = []
        mac.down(right); mac.down(Self.x); mac.up(Self.x); mac.down(Self.c); mac.up(Self.c); #expect(mac.there.isEmpty && mac.controls)
        mac.cover { $0.controls = false }
        mac.down(Self.x); mac.up(Self.x); mac.up(right)
        #expect(mac.said() == ["e6+", "1b+", "1b-", "C", "e6+", "1b+", "1b-", "e6-"], "It is down there again for the next key")
    }

    @Test func aQuestionHasAllTheKeys() {
        var mac = Mac()
        mac.down(right); mac.wait(); mac.cover { $0.question = true }; #expect(!mac.lists)
        mac.down(Self.s); mac.up(Self.s); mac.up(right); #expect(mac.said() == ["list", "gone"])
        mac.down(right); #expect(!mac.clock)
        mac.cover { $0.question = false }
        mac.down(Self.s); mac.up(Self.s); mac.up(right); #expect(mac.said() == ["S"] && mac.there.isEmpty)
    }

    @Test func aLostEndHoldsNothing() {
        var mac = Mac()
        mac.down(right); mac.down(Self.x); mac.up(Self.x); mac.held = []
        mac.down(Self.s); mac.up(Self.s); #expect(mac.said() == ["e6+", "1b+", "1b-", "e6-", "16+", "16-"])
        mac.down(right); mac.held = []; mac.wait(); #expect(!mac.lists)
        mac.down(right); mac.wait(); mac.leave(); #expect(!mac.lists && mac.own.hidden == nil)
        mac.did = []
        // Still held when the window comes back.
        mac.down(Self.s); mac.up(Self.s); #expect(mac.said() == ["S"])
        // Where the system holds it, once more closes the list.
        mac.held = []; mac.down(right); mac.wait(); mac.down(right); #expect(mac.said() == ["list", "gone"])
        mac.up(right); #expect(mac.said() == [])
    }

    @Test func anotherChoiceOrNone() {
        var mac = Mac()
        mac.key = OwnKey.rightCommand
        mac.down(right); mac.down(Self.s); mac.up(Self.s); mac.up(right); #expect(mac.said() == ["e6+", "16+", "16-", "e6-"])
        mac.down(OwnKey.rightCommand); mac.down(Self.s); mac.up(Self.s); mac.up(OwnKey.rightCommand); #expect(mac.said() == ["S"])
        mac.key = nil
        mac.down(right); mac.wait(); mac.down(Self.s); mac.up(Self.s); mac.up(right); #expect(mac.said() == ["e6+", "16+", "16-", "e6-"])
    }

    /// Another keyboard was chosen while the key is held, so the other one counts from now on.
    @Test(arguments: [OwnKey.rightOption, OwnKey.rightCommand], [false, true]) func anotherKeyboardWhileItIsHeld(first: UInt16, swaps: Bool) {
        let second = first == OwnKey.rightOption ? OwnKey.rightCommand : OwnKey.rightOption
        let before: [(inout Mac) -> Void] = [
            { _ in }, { $0.wait() }, { $0.down(Self.d); $0.up(Self.d) }, { $0.down(Self.x); $0.up(Self.x) }, { $0.down(Self.x) }, { $0.click() }, { $0.down(Self.c); $0.up(Self.c) },
        ]
        let after: [(inout Mac) -> Void] = [
            { _ in }, { $0.wait() }, { $0.down(Self.x); $0.up(Self.x) }, { $0.down(Self.s); $0.up(Self.s) }, { $0.click() },
            { $0.down(second); $0.up(second) }, { $0.down(second); $0.wait(); $0.up(second) }, { $0.down(second); $0.down(Self.x); $0.up(second); $0.up(Self.x) }, { $0.key = nil }, { $0.key = first },
        ]
        for (a, one) in before.enumerated() { for (b, two) in after.enumerated() { for isLost in [false, true] {
            var mac = Mac()
            (mac.key, mac.swaps) = (first, swaps)
            mac.down(first); one(&mac)
            mac.key = second
            two(&mac)
            // Its end may go to the system's own list of keyboards. The next key tells.
            if isLost { mac.held.remove(first); mac.cover { $0.controls = false }; mac.down(0x1D) } else { mac.up(first) }
            for key in mac.held { mac.up(key) }
            #expect(mac.there.isEmpty && !mac.lists && !mac.clock && mac.own.down == nil, "\(a), \(b), lost: \(isLost)")
            mac.cover { $0.controls = false }
            mac.key = second; mac.did = []
            mac.down(second); mac.down(Self.s); mac.up(Self.s); mac.up(second)
            #expect(mac.said() == ["S"], "\(a), \(b): the other one works")
        } } }
    }

    /// VoiceOver's own keys are Control and Option.
    @Test func withControlThereIsNoList() {
        for keys in [[Self.control, right], [right, Self.control]] {
            var mac = Mac()
            for key in keys { mac.down(key) }
            mac.wait(); #expect(!mac.lists && !mac.clock)
            mac.down(Self.d); mac.up(Self.d)
            for key in keys { mac.up(key) }
            #expect(!mac.did.contains("D") && mac.there.isEmpty)
        }
    }

    /// Whatever is pressed in whatever order: with every key up here none is down there, and nothing is ever down there that isn't held here.
    @Test(arguments: [false, true], [false, true]) func nothingStaysHeld(swaps: Bool, isArabic: Bool) {
        let keys = [right, right, right, OwnKey.rightCommand, Self.shift, Self.control, Self.left, Self.command, Self.c, Self.d, Self.s, Self.x, 0x1E]
        var random = Seeded(state: swaps ? 1 : 2)
        for round in 0..<4000 {
            var mac = Mac(), pressed: [UInt16] = []
            mac.swaps = swaps
            if isArabic { mac.writes = { _ in "س" } }
            for _ in 0..<40 {
                switch Int.random(in: 0..<15, using: &random) {
                case 0...4: let key = keys.randomElement(using: &random)!; if !pressed.contains(key) { pressed.append(key); mac.down(key) }
                case 5...7: if let key = pressed.randomElement(using: &random) { pressed.removeAll { $0 == key }; mac.up(key) }
                case 8: mac.wait()
                case 9: if let key = pressed.last, !Mac.isModifier(key) { mac.down(key, isRepeat: true) }
                case 10: mac.click()
                case 13: mac.fade()
                case 11: mac.cover { $0.controls = Bool.random(using: &random); if $0.controls { $0.lists = false } }
                case 12: mac.cover { $0.question.toggle(); if $0.question { $0.controls = false } }
                default:
                    switch Int.random(in: 0..<4, using: &random) {
                    case 0: mac.leave()
                    case 1: mac.key = [right, OwnKey.rightCommand, nil].randomElement(using: &random)!
                    // It went up while another app was in front, and nobody said so.
                    case 2: mac.leave(); if let key = pressed.popLast() { mac.held.remove(key) }
                    default: mac.cover { $0.lists = false }
                    }
                }
                let here = Set(pressed.map { swaps ? [0xE2: 0xE3, 0xE3: 0xE2, 0xE6: 0xE7, 0xE7: 0xE6][$0] ?? $0 : $0 })
                #expect(mac.there.isSubset(of: here), "\(round): held there, not here")
                #expect(!mac.isCovered || mac.there.isEmpty, "\(round): held under a cover")
                if let hidden = mac.own.hidden { #expect(!mac.there.contains(swaps ? [0xE6: 0xE7, 0xE7: 0xE6][hidden]! : hidden), "\(round): it says it is hidden") }
            }
            for key in pressed.shuffled(using: &random) { mac.up(key) }
            #expect(mac.there.isEmpty && !mac.lists && !mac.clock, "\(round)")
        }
    }

    @Test func theLetterCountsAndWithoutLatinOnesThePlace() {
        #expect(OwnKey.letter(Self.s, written: "s") == "S" && OwnKey.letter(Self.s, written: "S") == "S")
        // French: M is right of L, and where the English M is there is a comma. é is on the 2.
        #expect(OwnKey.letter(0x33, written: "m") == "M" && OwnKey.letter(0x10, written: ",") == nil && OwnKey.letter(0x1F, written: "é") == "2")
        // Turkish F: ü where the English G is.
        #expect(OwnKey.letter(0x0A, written: "ü") == nil && OwnKey.letter(0x2D, written: "ß") == nil)
        for foreign in ["س", "σ", "ы", "ד", "ส", "्"] { #expect(OwnKey.letter(Self.s, written: foreign) == "S") }
        #expect(OwnKey.letter(0x05, written: "لا") == "B" && OwnKey.letter(0x34, written: "ط") == nil)
        #expect(OwnKey.letter(0x1E, written: "١") == "1" && OwnKey.letter(0x26, written: nil) == "9" && OwnKey.letter(0x27, written: "0") == nil)
        #expect(OwnKey.letter(0x59, written: nil) == "1" && OwnKey.letter(0x61, written: "9") == "9" && OwnKey.letter(0x62, written: "0") == nil)
        #expect(OwnKey.letter(Self.s, written: "") == nil && OwnKey.letter(Self.s, written: nil) == nil)
    }

    @Test func aMacSaysWhichSide() {
        func now(_ flags: UInt) -> OwnKey.Now { .init(own: right, down: nil, macFlags: flags, cover: .none) }
        #expect(now(0x8_0040).isHeld == true && now(0x8_0040).isAlone)
        #expect(now(0x8_0020).isHeld == false && !now(0x8_0020).isAlone)
        #expect(now(0x8_0060).isHeld == true && !now(0x8_0060).isAlone)
        #expect(now(0x8_0000).isHeld == nil && now(0x8_0000).isAlone, "From another program")
        #expect(now(0).isHeld == false && now(0).isAlone)
        for other: UInt in [0x2_0002, 0x2_0000, 0x4_2000, 0x10_0008] { #expect(!now(0x8_0040 | other).isAlone) }
        #expect(now(0x8_0040 | 0x1_0000 | 0x80_0000 | 0x20_0000).isAlone, "Caps lock, fn and the number pad are none")
        #expect(MacKeyCodes.flags(0xA_0042, without: right) == 0x2_0002 && MacKeyCodes.flags(0x8_0060, without: right) == 0x8_0020, "The left one still counts")
        #expect(MacKeyCodes.flags(0x8_0040, without: nil) == 0x8_0040 && MacKeyCodes.flags(0x10_0010, without: OwnKey.rightCommand) == 0)
    }

    private struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 { state &+= 0x9E37_79B9_7F4A_7C15; var z = state; z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9; z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB; return z ^ (z >> 31) }
    }
}

private extension TypedKeys {
    static let letters = Dictionary(uniqueKeysWithValues: "abcdefghijklmnopqrstuvwxyz".map { (key(for: $0)!.usage, String($0)) })
}
