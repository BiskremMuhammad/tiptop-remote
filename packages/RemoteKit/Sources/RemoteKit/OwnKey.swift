/// The one key of a keyboard that is Tiptop's own: right Option, or what the person chose. Held with one of our letters it does something here.
/// Held alone for half a second it shows the list of them. With every other key or a click it goes to the other computer, ahead of that, as if it was never ours.
///
/// Without a screen or a clock, so that tests can walk through all of it. Android has the same in `OwnKey.kt`. Keys are named as on the wire.
public struct OwnKey: Sendable {
    /// Until the list shows.
    public static let patience = 0.5
    public static let rightOption: UInt16 = 0xE6, rightCommand: UInt16 = 0xE7

    public enum Act: Sendable, Equatable {
        /// To the other computer: our key, because it wasn't for us.
        case send(UInt16, down: Bool)
        case press(Character)
        case list(Bool)
        /// Something in the list was chosen by this letter, so the list goes. `press` follows.
        case light(Character)
        /// Say `waited` after `patience`, or don't any more.
        case clock(Bool)
    }
    /// `isOurs`: nothing else may hear of this key. Else it goes on its way, after `acts`.
    public struct Answer: Sendable, Equatable { public let isOurs: Bool, acts: [Act] }

    /// How things stand while a key comes.
    public struct Now: Sendable {
        public enum Cover: Sendable { case none
            /// Controls, tips or the list. Our key works, but nothing goes to the other computer.
            case ours
            /// A question. All keys are for that.
            case question
        }
        /// Nil: switched off.
        public var own: UInt16?
        /// No other Shift, Control, Option or Command is down.
        public var isAlone: Bool
        /// Whether our key is down, as the system knows it: the one that is held, else `own`. Nil: it can't tell.
        public var isHeld: Bool?
        public var cover: Cover
        public init(own: UInt16?, isAlone: Bool = true, isHeld: Bool? = nil, cover: Cover = .none) { (self.own, self.isAlone, self.isHeld, self.cover) = (own, isAlone, isHeld, cover) }
    }

    private enum Phase {
        case up
        /// Down, and the other computer doesn't know.
        case waiting
        /// The same, and the list doesn't come any more.
        case used
        case listed
        /// The list goes, and one still sees it. Until `gone` only our letters do something.
        case leaving
        /// The other computer has it.
        case through
    }
    private var phase = Phase.up
    /// The one that is down. What counts may be changed meanwhile.
    private var held: UInt16 = 0
    /// What went down here goes up here.
    private var kept: Set<UInt16> = []
    private let letters: Set<Character>
    private let onlyInList: Set<Character>

    /// `letters`: ours on this device. They are ours also when there is nothing to do, so that nothing surprising happens over there. The digits always are.
    /// `onlyInList`: those of them that do something only while the list shows. Else they do nothing, and don't go through either.
    public init(letters: String, onlyInList: String = "") { self.letters = Set(letters + "123456789"); self.onlyInList = Set(onlyInList) }

    /// Our key while it is down and the other computer doesn't know. Nothing that goes there may say that it is held.
    public var hidden: UInt16? { phase == .up || phase == .through ? nil : held }
    /// Whether other keys still do nothing, because the list isn't gone yet.
    public var isLeaving: Bool { phase == .leaving }
    /// Our key while it is down at all. It stays this one also when another one was chosen meanwhile, or another keyboard.
    public var down: UInt16? { phase == .up ? nil : held }

    /// `can`: whether a letter has something to do now.
    public mutating func down(_ key: UInt16, letter: Character?, isRepeat: Bool = false, _ now: Now, can: (Character) -> Bool) -> Answer {
        var acts = endIfLost(key, now)
        if isRepeat { return Answer(isOurs: phase == .listed || phase == .leaving || kept.contains(key) || key == held && phase != .up, acts: acts) }
        kept.remove(key)
        if phase != .up, key == held || key == now.own {
            // A system that holds keys for people never says that it was let go.
            if key == held, phase == .listed, now.cover != .question { phase = .leaving; return Answer(isOurs: true, acts: acts + [.list(false)]) }
            if key != held { kept.insert(held) }
            acts += end()
        }
        guard now.cover != .question else { return Answer(isOurs: false, acts: acts) }
        if key == now.own {
            held = key
            if now.isAlone { phase = .waiting; acts.append(.clock(true)) }
            else if now.cover == .none { phase = .through; acts.append(.send(key, down: true)) }
            else { phase = .used }
            return Answer(isOurs: true, acts: acts)
        }
        if let letter, letters.contains(letter), now.isAlone, phase != .up || now.own != nil && now.isHeld == true {
            kept.insert(key)
            if phase == .waiting { phase = .used; acts.append(.clock(false)) }
            guard can(letter), phase == .listed || !onlyInList.contains(letter) else { return Answer(isOurs: true, acts: acts) }
            if phase == .listed { phase = .leaving; acts.append(.light(letter)) }
            return Answer(isOurs: true, acts: acts + [.press(letter)])
        }
        if phase == .listed || phase == .leaving { kept.insert(key); return Answer(isOurs: true, acts: acts) }
        return Answer(isOurs: false, acts: acts + goThrough(now))
    }

    /// `isCancelled`: the system took it away, nobody let it go.
    public mutating func up(_ key: UInt16, isCancelled: Bool = false, _ now: Now) -> Answer {
        guard phase != .up, key == held else { return Answer(isOurs: kept.remove(key) != nil, acts: []) }
        let isTap = phase == .waiting && !isCancelled && now.cover == .none
        // Alone and short: some keyboards change the language with it.
        return Answer(isOurs: true, acts: end() + (isTap ? [.send(key, down: true), .send(key, down: false)] : []))
    }

    public mutating func waited(_ now: Now) -> [Act] {
        let lost = endIfLost(nil, now)
        guard phase == .waiting else { return lost }
        guard now.cover != .question else { phase = .used; return [] }
        phase = .listed
        return [.list(true)]
    }

    /// A click or a scroll is on its way.
    public mutating func clicked(_ now: Now) -> [Act] { let lost = endIfLost(nil, now); return phase == .listed ? lost : lost + goThrough(now) }

    /// Something came over the picture, and the other computer was told to let go of everything.
    public mutating func covered(byQuestion: Bool) -> [Act] {
        if phase == .through { phase = .used }
        guard byQuestion, phase != .up else { return [] }
        defer { phase = .used }
        return switch phase { case .waiting: [.clock(false)]; case .listed: [.list(false)]; default: [] }
    }

    /// The list was closed, or something in it was pressed. It doesn't come again before our key was let go.
    public mutating func closed() { if phase == .listed { phase = .leaving } }
    /// Nobody sees the list any more.
    public mutating func gone() { if phase == .leaving { phase = .used } }

    /// Nobody says any more what is let go. The other computer has to be told to let go of everything.
    public mutating func forget() -> [Act] {
        let acts = end().filter { if case .send = $0 { false } else { true } }
        kept = []
        return acts
    }

    private mutating func goThrough(_ now: Now) -> [Act] {
        guard phase == .waiting || phase == .used else { return [] }
        let clock: [Act] = phase == .waiting ? [.clock(false)] : []
        guard now.cover == .none else { phase = .used; return clock }
        phase = .through
        return clock + [.send(held, down: true)]
    }
    /// Its end went somewhere else.
    private mutating func endIfLost(_ key: UInt16?, _ now: Now) -> [Act] { phase != .up && now.isHeld == false && key != held ? end() : [] }
    private mutating func end() -> [Act] {
        defer { phase = .up }
        return switch phase { case .up, .used, .leaving: []; case .waiting: [.clock(false)]; case .listed: [.list(false)]; case .through: [.send(held, down: false)] }
    }

    /// Which letter or digit a key is. `written`: what it writes by itself on the keyboard in use. Digits always count by their place, also on the number pad.
    /// What isn't Latin, as in Arabic, Greek or Russian, counts by its place too: the Latin letters are usually printed there.
    public static func letter(_ key: UInt16, written: String?) -> Character? {
        switch key {
        case 0x1E...0x26: return Character(UnicodeScalar(UInt8(0x31 + key - 0x1E)))
        case 0x59...0x61: return Character(UnicodeScalar(UInt8(0x31 + key - 0x59)))
        default: break
        }
        guard let written, let first = written.unicodeScalars.first else { return nil }
        if first.value < 0x250 || (0x1E00...0x1EFF).contains(first.value) {
            // Not by its first letter: a large ß is two S.
            let large = written.uppercased()
            guard large.count == 1, let letter = large.first, ("A"..."Z").contains(letter) else { return nil }
            return letter
        }
        return (0x04...0x1D).contains(key) ? Character(UnicodeScalar(UInt8(0x41 + key - 0x04))) : nil
    }
}

extension OwnKey.Now {
    /// On a Mac, where every event says exactly what is held. `down`: from `OwnKey`. `flags` with the bits that tell left from right.
    public init(own: UInt16?, down: UInt16?, macFlags flags: UInt, cover: Cover) {
        self.init(own: own, isAlone: MacKeyCodes.isAlone(modifier: own.flatMap(MacKeyCodes.keyCode), flags: flags), isHeld: (down ?? own).flatMap(MacKeyCodes.keyCode).flatMap { MacKeyCodes.isSurelyDown(modifier: $0, flags: flags) }, cover: cover)
    }
}
