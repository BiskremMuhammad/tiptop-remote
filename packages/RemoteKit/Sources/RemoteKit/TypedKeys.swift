/// Which key types a character, for on-screen keyboards, which give text instead of keys. As on a US keyboard, because the
/// computer reads keys by their place. Characters it doesn't have, such as é, have no key.
public enum TypedKeys {
    public static func key(for character: Character) -> (usage: UInt16, shift: Bool)? { keys[character] }

    private static let keys: [Character: (usage: UInt16, shift: Bool)] = {
        var keys: [Character: (usage: UInt16, shift: Bool)] = [:]
        for (i, letter) in "abcdefghijklmnopqrstuvwxyz".enumerated() {
            keys[letter] = (0x04 + UInt16(i), false)
            keys[Character(letter.uppercased())] = (0x04 + UInt16(i), true)
        }
        for (plain, shifted, usage) in [("1234567890", "!@#$%^&*()", 0x1E), ("-=[]\\", "_+{}|", 0x2D), (";'`,./", ":\"~<>?", 0x33)] as [(String, String, UInt16)] {
            for (i, character) in plain.enumerated() { keys[character] = (usage + UInt16(i), false) }
            for (i, character) in shifted.enumerated() { keys[character] = (usage + UInt16(i), true) }
        }
        keys["\n"] = (0x28, false)
        keys["\t"] = (0x2B, false)
        keys[" "] = (0x2C, false)
        // What phones put in their place.
        for (fancy, plain) in ["\u{2019}": "'", "\u{2018}": "'", "\u{201C}": "\"", "\u{201D}": "\"", "\u{2013}": "-", "\u{2014}": "-", "\u{A0}": " "] as [Character: Character] { keys[fancy] = keys[plain] }
        return keys
    }()
}
