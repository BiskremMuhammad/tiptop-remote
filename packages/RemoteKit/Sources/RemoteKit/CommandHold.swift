/// ⌘ of a Mac's keyboard zooms here, held alone while one scrolls. So it waits for what comes next: anything for the other computer goes there behind it.
/// After a zoom that computer never hears of it, because a lone press opens the Start menu of a PC. Keys are named as on the wire.
public struct CommandHold: Sendable {
    /// Down here, and the other computer doesn't know. Nothing that goes there may say that it is held.
    public private(set) var hidden: UInt16?
    private var isUsed = false

    public init() {}

    /// Whether scrolling zooms: ⌘ is held and no other of these keys. Not with the right one where it is the key for shortcuts, `own`.
    /// `flags` as the system has them, with the bits that tell left from right.
    public static func zooms(flags: UInt, own: UInt16?) -> Bool {
        let command: UInt = 0x10_0000, others: UInt = 0x2_0000 | 0x4_0000 | 0x8_0000
        guard flags & (command | others) == command else { return false }
        return own != OwnKey.rightCommand || MacKeyCodes.isSurelyDown(modifier: 0x36, flags: flags) != true
    }

    /// Whether this key waits, now that it is down. Among other keys, or while something is dragged there, it counts at once.
    public mutating func waits(_ key: UInt16, flags: UInt, isDragging: Bool) -> Bool {
        guard key == 0xE3 || key == 0xE7, !isDragging, MacKeyCodes.isAlone(modifier: MacKeyCodes.keyCode(forUsage: key), flags: flags) else { return false }
        (hidden, isUsed) = (key, false)
        return true
    }
    /// It did something here.
    public mutating func used() { isUsed = hidden != nil }
    /// Something else is on its way. The key that has to be pressed there ahead of that. Nil also when it isn't down any more: its end went somewhere else,
    /// and nobody would ever let it go over there.
    public mutating func goThrough(flags: UInt) -> UInt16? {
        defer { forget() }
        return hidden.flatMap { MacKeyCodes.keyCode(forUsage: $0).flatMap { MacKeyCodes.isSurelyDown(modifier: $0, flags: flags) } == false ? nil : $0 }
    }
    /// Let go. Nil: the other computer has to hear it. Else whether it was only tapped, which it hears now.
    public mutating func up(_ key: UInt16) -> Bool? {
        guard key == hidden else { return nil }
        defer { forget() }
        return !isUsed
    }
    /// The other computer was told to let go of everything.
    public mutating func forget() { self = CommandHold() }
}
