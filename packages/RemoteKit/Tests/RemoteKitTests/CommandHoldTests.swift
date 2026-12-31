import Foundation
import Testing
@testable import RemoteKit

@Suite struct CommandHoldTests {
    private static let left: UInt16 = 0xE3, right: UInt16 = 0xE7, shift: UInt16 = 0xE1, c: UInt16 = 0x06
    private static let bits: [UInt16: UInt] = [left: 0x10_0008, right: 0x10_0010, shift: 0x2_0002]

    /// A keyboard and a mouse here, and what the other computer hears, as the screen passes it on.
    private struct Desk {
        var hold = CommandHold(), here: Set<UInt16> = [], there: Set<UInt16> = [], heard: [String] = [], isDragging = false
        var flags: UInt { here.reduce(0) { $0 | (bits[$1] ?? 0) } }
        mutating func say(_ key: UInt16, _ isDown: Bool) { heard.append("\(key == c ? "C" : key == shift ? "shift" : "cmd") \(isDown ? "down" : "up")"); if isDown { there.insert(key) } else { there.remove(key) } }
        mutating func pass() { if let key = hold.goThrough(flags: flags) { say(key, true) } }
        mutating func down(_ key: UInt16) {
            here.insert(key)
            if hold.waits(key, flags: flags, isDragging: isDragging) { return }
            pass(); say(key, true)
        }
        mutating func up(_ key: UInt16) {
            here.remove(key)
            guard let isTap = hold.up(key) else { return say(key, false) }
            if isTap { say(key, true); say(key, false) }
        }
        mutating func click() { pass(); heard.append("click") }
        mutating func zoom() { hold.used() }
        mutating func cover() { hold.forget(); there = []; heard.append("release all") }
    }

    @Test(arguments: [left, right]) func nobodyThereHearsOfAZoom(key: UInt16) {
        var desk = Desk()
        desk.down(key)
        #expect(desk.hold.hidden == key)
        desk.zoom(); desk.zoom(); desk.up(key)
        #expect(desk.heard.isEmpty && desk.hold.hidden == nil)
        desk.down(key); desk.up(key)
        #expect(desk.heard == ["cmd down", "cmd up"], "The next tap counts again")
    }

    @Test func everythingElseGoesThereInItsOrder() {
        var desk = Desk()
        desk.down(Self.left); desk.down(Self.c); desk.up(Self.c); desk.up(Self.left)
        #expect(desk.heard == ["cmd down", "C down", "C up", "cmd up"])
        desk = Desk()
        desk.down(Self.left); desk.click(); desk.up(Self.left)
        #expect(desk.heard == ["cmd down", "click", "cmd up"])
        desk = Desk()
        desk.down(Self.left); desk.down(Self.shift); desk.up(Self.left); desk.up(Self.shift)
        #expect(desk.heard == ["cmd down", "shift down", "cmd up", "shift up"])
        desk = Desk()
        desk.down(Self.shift); desk.down(Self.left)
        #expect(desk.heard == ["shift down", "cmd down"], "It waits only alone")
        desk = Desk(); desk.isDragging = true
        desk.down(Self.left)
        #expect(desk.heard == ["cmd down"], "In the middle of a drag it counts at once")
        desk = Desk()
        desk.down(Self.left); desk.zoom(); desk.down(Self.c); desk.up(Self.c); desk.up(Self.left)
        #expect(desk.heard == ["cmd down", "C down", "C up", "cmd up"], "Zoomed, then copied, without letting go")
    }

    /// The system took its end, as with its own shortcuts.
    @Test func aLostEndHoldsNothing() {
        for next in [{ $0.down(Self.c); $0.up(Self.c) }, { $0.click() }, { $0.down(Self.shift); $0.up(Self.shift) }] as [(inout Desk) -> Void] {
            var desk = Desk()
            desk.down(Self.left); desk.here = []
            next(&desk)
            #expect(desk.there.isEmpty && desk.hold.hidden == nil && !desk.heard.contains("cmd down"))
        }
        var hold = CommandHold()
        #expect(hold.waits(Self.left, flags: 0x10_0000, isDragging: false) && hold.goThrough(flags: 0x10_0000) == Self.left, "From a program that doesn't say which side")
    }

    @Test func nothingIsPressedAnewAfterACover() {
        var desk = Desk()
        desk.down(Self.left); desk.cover(); desk.up(Self.left)
        #expect(desk.heard == ["release all", "cmd up"])
    }

    @Test func nothingStaysPressed() {
        var random = SystemRandomNumberGenerator()
        for _ in 0..<2000 {
            var desk = Desk()
            for _ in 0..<30 {
                switch Int.random(in: 0..<9, using: &random) {
                case 0: desk.zoom()
                case 1: desk.click()
                case 2: desk.cover()
                default:
                    let key = [Self.left, Self.right, Self.shift, Self.c].randomElement(using: &random)!
                    if desk.here.contains(key) { desk.up(key) } else { desk.down(key) }
                }
                #expect(desk.there.isSubset(of: desk.here))
            }
            for key in desk.here { desk.up(key) }
            #expect(desk.there.isEmpty && desk.hold.hidden == nil)
        }
    }

    @Test func onlyCommandAloneZooms() {
        let left = Self.bits[Self.left]!, right = Self.bits[Self.right]!, option = OwnKey.rightOption, command = OwnKey.rightCommand
        for own in [nil, option] { #expect(CommandHold.zooms(flags: left, own: own) && CommandHold.zooms(flags: right, own: own)) }
        #expect(CommandHold.zooms(flags: left, own: command) && !CommandHold.zooms(flags: right, own: command), "There it is the key for shortcuts")
        #expect(CommandHold.zooms(flags: left | 0x1_0000, own: option), "Caps lock is no key that one holds")
        for other: UInt in [0x2_0002, 0x4_0001, 0x8_0020, 0x8_0040] { #expect(!CommandHold.zooms(flags: left | other, own: option)) }
        #expect(!CommandHold.zooms(flags: 0, own: option) && !CommandHold.zooms(flags: 0x4_0001 | 0x8_0020, own: option), "Control and Option belong to the other computer")
    }
}
