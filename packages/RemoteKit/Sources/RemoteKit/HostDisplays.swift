import Foundation

/// The rules of "Several displays" in PROTOCOL.md for the computer that is opened: what is on the list, which display is shown, and what may be clicked
/// and typed there. It starts no pictures itself and only says when to. Times are in seconds of any steady clock.
public struct HostDisplays: Sendable {
    /// One that is on, as the system tells it. `key` is the same only for surely the same display. Displays that show the same are one.
    public struct Seen: Sendable, Equatable {
        public var key: String, x: Int, y: Int, width: Int, height: Int, isMain: Bool
        public init(key: String, x: Int, y: Int, width: Int, height: Int, isMain: Bool) {
            self.key = key; self.x = x; self.y = y; self.width = width; self.height = height; self.isMain = isMain
        }
    }
    public enum Act: Sendable, Equatable {
        case list(Displays)
        /// Get pictures of this one, then ask `isWanted`, and say how it went with `ended`.
        case start(DisplayID, key: String)
        /// Send a videoConfig and a keyframe, and say `confirmed` once the viewer has it.
        case whole
        /// Nothing can be shown any more.
        case giveUp
    }

    /// So long the one that is shown may be away.
    public static let away = 2.0
    static let betweenLists = 1.0, betweenTries = 1.0, mostTries = 5

    private var desk: [Seen]
    private var ids: [String: DisplayID] = [:]
    private var made: UInt32 = 0
    private var sent: [Display] = [], sentAt = -Double.infinity
    /// Also when nothing in it changed.
    private var mustAnswer = false
    private var mustSend: Bool { mustAnswer || list != sent }

    public private(set) var shown: DisplayID
    private var awaySince: Double?
    /// Its pictures stopped.
    private var stoppedAt: Double?
    private var starting: (id: DisplayID, isWish: Bool)?
    /// Asked for while another one starts.
    private var wish: DisplayID?
    private var failures = 0, failedAt = -Double.infinity

    /// Where the last click was, and so the window that gets the keys.
    private var home: DisplayID
    private var isTypingOpen = true
    private var opensWhenConfirmed = false
    /// The viewer has that picture, and still thinks that there is one display.
    private var isAloneThere = false
    /// The host changed by itself: a viewer that doesn't say which display it means may still see the old one.
    private var isUnconfirmed = false

    /// Nil: there is no display. `first`: the one that is shown at the beginning, otherwise the main one.
    public init?(_ desk: [Seen], first: String? = nil) {
        guard let start = desk.first(where: { $0.key == first }) ?? desk.first(where: \.isMain) ?? desk.first else { return nil }
        self.desk = desk
        shown = DisplayID(1)!
        home = shown
        for one in Self.ordered(desk) { _ = Self.id(of: one.key, &ids, &made) }
        shown = ids[start.key]!
        home = shown
    }

    // MARK: What the system says

    /// What is on now. Call it a few times a second, also when nothing changed: some things only wait.
    public mutating func look(_ now: [Seen], at time: Double) -> [Act] {
        // For a moment there may be none. Then everything stays as it is.
        if !now.isEmpty, now != desk {
            desk = now
            for one in Self.ordered(now) { _ = Self.id(of: one.key, &ids, &made) }
        }
        let isThere = key(of: shown) != nil
        awaySince = isThere ? nil : awaySince ?? time
        var acts: [Act] = []
        if mustSend, time - sentAt >= Self.betweenLists {
            (sent, sentAt, mustAnswer) = (list, time, false)
            acts.append(.list(Displays(displays: sent)))
            if sent.count == 1, isThere, stoppedAt == nil { opensWhenConfirmed = true; acts.append(.whole) }
        }
        openWhenAlone()
        guard starting == nil else { return acts }
        // The new list is out before the new picture.
        if let awaySince, time - awaySince >= Self.away, !mustSend, let main = list.first { return acts + start(main.id, isWish: false, time) }
        if isThere, let stoppedAt, time - stoppedAt >= 0.5 { return acts + start(shown, isWish: false, time) }
        return acts
    }

    /// The pictures of the one that is shown stopped. With no other display that is the end, as ever.
    public mutating func stopped(at time: Double) -> [Act] {
        // It may be off the desk already, and then the one that is left comes next.
        guard desk.count > 1 || key(of: shown) == nil else { return [.giveUp] }
        stoppedAt = stoppedAt ?? time
        return []
    }

    // MARK: Changing

    public mutating func show(_ id: DisplayID, at time: Double) -> [Act] {
        guard sent.contains(where: { $0.id == id }) else { return [] }
        if starting != nil { wish = id; return [] }
        // Another one that starts by itself after it went away.
        return id == shown ? [] : start(id, isWish: true, time)
    }

    private mutating func start(_ id: DisplayID, isWish: Bool, _ time: Double) -> [Act] {
        guard isWish || time - failedAt >= Self.betweenTries else { return [] }
        guard let key = key(of: id) else { return failed(isWish, time) }
        starting = (id, isWish)
        return [.start(id, key: key)]
    }

    /// Whether the pictures that just started are still to be shown. Another wish may have come meanwhile, or the old display is back.
    public func isWanted(_ id: DisplayID) -> Bool {
        guard let starting, starting.id == id, wish == nil || wish == id else { return false }
        return starting.isWish || id == shown || key(of: shown) == nil || wish == id
    }

    /// `isShown`: its first picture goes out now, and the last of the old one is behind.
    public mutating func ended(_ id: DisplayID, isShown: Bool, at time: Double) -> [Act] {
        guard let old = starting, old.id == id else { return [] }
        let next = wish, wasWanted = isWanted(id)
        (starting, wish) = (nil, nil)
        if isShown {
            (stoppedAt, failures, failedAt) = (nil, 0, -.infinity)
            if id != shown {
                shown = id
                isTypingOpen = id == home
                isUnconfirmed = !old.isWish
                awaySince = nil
            }
            opensWhenConfirmed = desk.count == 1
        }
        // Whoever asked for the old one has it already.
        if let next, next != id { return next == shown ? [] : start(next, isWish: true, time) }
        return isShown || !wasWanted ? [] : failed(old.isWish, time)
    }

    private mutating func failed(_ isWish: Bool, _ time: Double) -> [Act] {
        // The list again is the answer.
        if isWish { mustAnswer = true; return [] }
        failures += 1
        failedAt = time
        return failures >= Self.mostTries ? [.giveUp] : []
    }

    /// The viewer has the picture that was asked for with `whole`, or the first one of a new display.
    public mutating func confirmed() {
        isUnconfirmed = false
        if opensWhenConfirmed { isAloneThere = true }
        opensWhenConfirmed = false
        openWhenAlone()
    }

    /// With one display all windows are on it, so typing needs no click. Not while another one is back that the viewer hasn't heard of.
    private mutating func openWhenAlone() {
        if sent.count != 1 { isAloneThere = false }
        guard isAloneThere, desk.count == 1, key(of: shown) != nil else { return }
        (home, isTypingOpen, isAloneThere) = (shown, true, false)
    }

    // MARK: Small pictures

    public func isListed(_ id: DisplayID) -> Bool { sent.contains { $0.id == id } }
    /// How the system calls it. Nil: it is gone.
    public func key(of id: DisplayID) -> String? { desk.first { ids[$0.key] == id }?.key }
    /// Another one is about to be shown, and that comes first.
    public var isChanging: Bool { starting != nil }

    // MARK: Clicking and typing

    private var isAway: Bool { awaySince != nil }

    /// For a pointer and for scrolling.
    public func accepts(_ display: DisplayID?) -> Bool {
        guard !isAway else { return false }
        return display.map { $0 == shown } ?? !isUnconfirmed
    }

    /// A button goes down. Only the left and the right one bring the keys along.
    public mutating func accepts(button: Int, on display: DisplayID?) -> Bool {
        guard accepts(display) else { return false }
        if button == 0 || button == 1 { home = shown; isTypingOpen = true }
        return true
    }

    /// For text, and for a key that goes down. One that is let go always counts.
    public var acceptsTyping: Bool { isTypingOpen && !isAway }

    // MARK: The list

    /// The main one first, then from left to right and from top to bottom.
    private static func ordered(_ desk: [Seen]) -> [Seen] {
        desk.sorted { ($0.isMain ? 0 : 1, $0.x, $0.y, $0.key) < ($1.isMain ? 0 : 1, $1.x, $1.y, $1.key) }
    }
    private static func id(of key: String, _ ids: inout [String: DisplayID], _ made: inout UInt32) -> DisplayID {
        if let known = ids[key] { return known }
        made += 1
        let new = DisplayID(made)!
        ids[key] = new
        return new
    }

    private var list: [Display] {
        let all = Self.ordered(desk), main = all[0]
        var few = Array(all.prefix(Displays.most))
        if all.count > few.count, let seen = all.first(where: { ids[$0.key] == shown }), !few.contains(seen) { few[few.count - 1] = seen }
        return few.map { Display(id: ids[$0.key]!, x: $0.x - main.x, y: $0.y - main.y, width: max(1, $0.width), height: max(1, $0.height)) }
    }
}
