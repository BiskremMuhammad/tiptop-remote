import Testing
@testable import RemoteKit

@Suite struct MacModifierTests {
    private let keys: [(code: UInt16, own: UInt, either: UInt)] = [
        (0x38, 0x2, 0x2_0000), (0x3C, 0x4, 0x2_0000), (0x3B, 0x1, 0x4_0000), (0x3E, 0x2000, 0x4_0000),
        (0x3A, 0x20, 0x8_0000), (0x3D, 0x40, 0x8_0000), (0x37, 0x8, 0x10_0000), (0x36, 0x10, 0x10_0000),
    ]

    /// ⌘ held while Tiptop comes to the front: the first thing it hears of that key is that it was let go.
    @Test func oneHeldBeforeIsLetGo() {
        for key in keys { #expect(!MacKeyCodes.isDown(modifier: key.code, flags: 0x100)) }
    }
    @Test func eachSideByItself() {
        for key in keys {
            #expect(MacKeyCodes.isDown(modifier: key.code, flags: key.own | key.either))
            for other in keys where other.code != key.code { #expect(!MacKeyCodes.isDown(modifier: key.code, flags: other.own | other.either), "\(key.code) while \(other.code) stays") }
            let all = keys.reduce(UInt(0)) { $0 | $1.own | $1.either }
            #expect(MacKeyCodes.isDown(modifier: key.code, flags: all))
        }
    }
    /// Another program's keys: only the kind of key is said.
    @Test func withoutASide() { for key in keys { #expect(MacKeyCodes.isDown(modifier: key.code, flags: key.either)) } }
}
