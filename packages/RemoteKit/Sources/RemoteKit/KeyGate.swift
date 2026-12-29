import Foundation

/// Decides for each key of a Mac whether it goes to the open computer. Tiptop keeps one shortcut, and all of them only while it asks or shows something.
/// Whatever was pressed here for Tiptop never reaches the other computer, not even its end, and nothing stays down there.
public struct KeyGate: Sendable {
    public enum Event: Sendable, Equatable {
        case down(UInt16, isRepeat: Bool), up(UInt16)
        /// The system says only that it changed.
        case modifier(UInt16)
        /// It says only once that it was pressed.
        case capsLock
    }
    /// What lies over the picture.
    public enum Cover: Sendable, Equatable {
        case none
        /// A question of this Mac, or the controls. They may want every key.
        case asks
        /// Any key closes them.
        case tips
    }
    public enum Answer: Sendable, Equatable {
        /// To the other computer.
        case send(down: Bool, isRepeat: Bool = false), sendCapsLock
        /// To this app.
        case window
        case nothing, closeTips, openControls
    }

    /// Down on this keyboard right now, whoever they are for.
    private var modifiers: Set<UInt16> = []
    /// Pressed for Tiptop, and not let go yet. Until then they mean nothing to the other computer.
    private var own: Set<UInt16> = []
    /// Of the shortcut, while it is held. Nobody wants its repeats.
    private var ofShortcut: UInt16?

    public init() {}

    public mutating func take(_ event: Event, cover: Cover, isShortcut: Bool = false) -> Answer {
        switch event {
        case .capsLock: return cover == .none ? .sendCapsLock : .window
        case .modifier(let key):
            let isDown = modifiers.insert(key).inserted
            if !isDown { modifiers.remove(key) }
            if cover != .none { if isDown { own.insert(key) } else { own.remove(key) }; return .window }
            if own.remove(key) != nil { return .nothing }
            return .send(down: isDown)
        case .down(let key, let isRepeat):
            if isRepeat, ofShortcut == key { return .nothing }
            if cover == .tips { own.insert(key); return isRepeat ? .nothing : .closeTips }
            if cover == .asks { own.insert(key); return .window }
            if own.contains(key) {
                if isRepeat { return .nothing }
                own.remove(key)
            }
            if isShortcut, !isRepeat { own.insert(key); ofShortcut = key; return .openControls }
            return .send(down: true, isRepeat: isRepeat)
        case .up(let key):
            if ofShortcut == key { ofShortcut = nil }
            let wasOwn = own.remove(key) != nil
            return cover != .none ? .window : wasOwn ? .nothing : .send(down: false)
        }
    }

    /// The window isn't in front any more, so nobody hears what is let go.
    public mutating func forget() { self = KeyGate() }

    /// ⌃ ⌥ ⇧ T, for people without a mouse. Only the left ⌃ and ⌥: with the right ones people type characters. `flags` as the system has them, with the
    /// bits that tell left from right. `letter` is what the key means on this keyboard. Where it isn't a Latin one, the place of the key counts.
    public static func isShortcut(flags: UInt, key: UInt16, letter: String?) -> Bool {
        let leftControl: UInt = 0x1, leftOption: UInt = 0x20, shifts: UInt = 0x2 | 0x4, others: UInt = 0x8 | 0x10 | 0x40 | 0x2000
        guard flags & leftControl != 0, flags & leftOption != 0, flags & shifts != 0, flags & others == 0 else { return false }
        let letter = letter?.lowercased() ?? ""
        return letter == "t" || key == 17 && !letter.allSatisfy(\.isASCII)
    }
}

/// The buttons of a mouse, and the finger that stands for one. The end of a press only goes to the other computer when its beginning did.
public struct ButtonGate: Sendable {
    private var down: Set<Int> = []
    public init() {}
    public mutating func passes(_ button: Int, down isDown: Bool, isCovered: Bool) -> Bool {
        guard isDown else { return down.remove(button) != nil }
        guard !isCovered else { return false }
        down.insert(button)
        return true
    }
    /// The other computer was told to let go of everything.
    public mutating func forget() { down = [] }
}
