import Testing
@testable import RemoteKit

@Suite struct TypedKeysTests {
    @Test func everyPrintableCharacterHasAKeyTheMacKnows() {
        for code in UInt8(32)...126 {
            let character = Character(UnicodeScalar(code)), key = TypedKeys.key(for: character)
            #expect(key.flatMap { MacKeyCodes.keyCode(forUsage: $0.usage) } != nil, "\(character)")
        }
    }

    @Test func keysAreWhereAUSKeyboardHasThem() {
        for (character, usage, shift) in [("a", 0x04, false), ("Z", 0x1D, true), ("1", 0x1E, false), (")", 0x27, true), ("\\", 0x31, false), (";", 0x33, false),
                                          ("~", 0x35, true), ("/", 0x38, false), ("?", 0x38, true), ("\n", 0x28, false), ("’", 0x34, false)] as [(Character, UInt16, Bool)] {
            let key = TypedKeys.key(for: character)
            #expect(key?.usage == usage && key?.shift == shift, "\(character)")
        }
        #expect(TypedKeys.key(for: "é") == nil)
    }
}
