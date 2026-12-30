import Foundation

/// The rules of "Several displays" in PROTOCOL.md for the device that shows the computer: which display one sees, what may be clicked and typed
/// meanwhile, and what there is to say. Times are in seconds of any steady clock.
public struct SeenDisplays: Sendable {
    /// With the number that the display had.
    public enum Note: Sendable, Hashable {
        case cannotShow(Int), disconnected(Int)
        /// Something was typed that went nowhere.
        case clickFirst
        /// How long it stays. Nil: until something is done about it.
        public var seconds: Double? { switch self { case .cannotShow: 10; case .disconnected: 4; case .clickFirst: nil } }
    }

    /// Before it says that it takes long.
    public static let slow = 1.0
    /// Without a piece of anything large. At most `longest` while the computer hasn't even begun with the new one.
    static let patience = 5.0, longest = 15.0

    /// The last list. Empty: this computer never sent one.
    public private(set) var all: [Display] = []
    /// In the picture on the screen.
    public private(set) var shown: DisplayID?
    /// Asked for, and not on the screen yet.
    public private(set) var wanted: DisplayID?
    private var askedAt = 0.0, begunAt: Double?
    /// The number of the one that was shown and is gone.
    private var goneNumber: Int?
    public private(set) var note: Note?

    /// Where the last click was, and so the window that gets the keys.
    private var home: DisplayID?
    private var isTypingOpen = true
    /// Only one display is left. Its next picture lets typing go on.
    private var opensWithPicture = false
    /// The last key that went down went nowhere, so its repeats don't either.
    private var isKeyLost = false

    public init() {}

    /// What one can choose from: two or more, or none.
    public var choice: [Display] { all.count > 1 ? all : [] }
    /// As people see it: its place in the list.
    public func number(_ id: DisplayID?) -> Int? { all.firstIndex { $0.id == id }.map { $0 + 1 } }
    /// The one that has the line around it: where one is, or is about to be.
    public var target: DisplayID? { wanted ?? shown }
    /// Pressed again while it still changes, it goes one further. After the last one comes the first.
    public var next: DisplayID? { choice.isEmpty ? nil : all[(number(target) ?? 0) % all.count].id }

    // MARK: Changing

    /// Whether to send `showDisplay`. Everything that is held down has to be let go then.
    public mutating func ask(_ id: DisplayID, at time: Double) -> Bool {
        guard number(id) != nil, id != target else { return false }
        note = nil
        // Asking for the one that is there ends the change.
        wanted = id == shown ? nil : id
        (askedAt, begunAt) = (time, nil)
        return true
    }

    /// The number of the one that is waited for, once that takes longer.
    public func slowNumber(at time: Double) -> Int? { wanted != nil && time - askedAt >= Self.slow ? number(wanted) : nil }

    /// Ask it a few times a second while one is wanted. `piece`: when the last piece of something large came.
    /// The answer is the old one, to ask for again so that the new one can't come late, by surprise.
    public mutating func look(piece: Double?, at time: Double) -> DisplayID? {
        guard wanted != nil, time - max(askedAt, begunAt ?? askedAt, piece ?? askedAt) >= Self.patience || begunAt == nil && time - askedAt >= Self.longest else { return nil }
        return fail(number(wanted))
    }
    private mutating func fail(_ number: Int?) -> DisplayID? {
        wanted = nil
        note = number.map(Note.cannotShow)
        return shown
    }

    /// A list came. The answer as with `look`: any list ends the waiting.
    public mutating func listed(_ list: [Display]) -> DisplayID? {
        let failed = number(wanted), before = number(shown), isWaiting = wanted != nil
        all = list
        if number(shown) != nil { goneNumber = nil } else { goneNumber = goneNumber ?? before }
        opensWithPicture = list.count == 1
        guard isWaiting else { return nil }
        let old = fail(failed)
        return number(old) == nil ? nil : old
    }

    /// The videoConfig for this one came. Its picture follows.
    public mutating func begun(_ id: DisplayID?, at time: Double) { if let id, id == wanted { begunAt = time } }

    /// The first picture after a videoConfig is on the screen. Whether it is another display than before.
    public mutating func sees(_ id: DisplayID?) -> Bool {
        let isFirst = shown == nil, isOther = id != shown, isAlone = all.count == 1
        if isOther {
            shown = id
            if isFirst { home = id }
            isTypingOpen = id == home
            if let goneNumber, id != wanted { note = .disconnected(goneNumber) }
            goneNumber = nil
        }
        if id == wanted { wanted = nil }
        if opensWithPicture, isAlone || !isOther { isTypingOpen = true; if note == .clickFirst { note = nil } }
        opensWithPicture = false
        return isOther && !isFirst
    }

    // MARK: Clicking and typing

    /// For a pointer, scrolling and a button that goes down. One that is let go always counts.
    public var acceptsPointer: Bool { wanted == nil }
    /// What they say about where they belong. A computer that sent no list gets nothing it doesn't know.
    public var said: DisplayID? { all.isEmpty ? nil : shown }

    /// A button went down over there. Only the left and the right one bring the keys along.
    public mutating func clicked(_ button: Int) {
        guard button == 0 || button == 1 else { return }
        (home, isTypingOpen) = (shown, true)
        if note == .clickFirst { note = nil }
    }

    /// Before a key goes down, or text or a paste goes out. False: it goes nowhere, also not later, and the person is told.
    /// Not for Shift, Control, Alt and Command alone.
    public mutating func types(isRepeat: Bool = false) -> Bool {
        if isRepeat, isKeyLost { return false }
        let isGone = !all.isEmpty && shown != nil && number(shown) == nil
        isKeyLost = !isTypingOpen || wanted != nil || isGone
        // Where one is about to be. Back where the last click was, or with one display, it goes on by itself.
        let there = wanted ?? (isGone ? all[0].id : shown)
        if isKeyLost, there != home || wanted == nil && !isGone, all.count > 1 { note = .clickFirst }
        return !isKeyLost
    }

    public mutating func forgetNote() { note = nil }
}

/// Where the shapes of the displays stand in the panel. The same on every platform.
public enum DeskShapes {
    public static let gap = 4.0
    public static let row = CGSize(width: 76, height: 52), manyWidth = 52.0

    /// As on the desk, at most so wide and high, in the order of the list. When one would be too small to press, all in rows.
    public static func places(_ displays: [Display], width: Double, height: Double, least: Double) -> [CGRect] {
        guard !displays.isEmpty else { return [] }
        let left = displays.map(\.x).min()!, top = displays.map(\.y).min()!
        let wide = Double(displays.map { $0.x + $0.width }.max()! - left), high = Double(displays.map { $0.y + $0.height }.max()! - top)
        // As if each had half a gap around it.
        let scale = min((width + gap) / wide, (height + gap) / high)
        let real = displays.map { CGRect(x: Double($0.x - left) * scale, y: Double($0.y - top) * scale, width: max(0, Double($0.width) * scale - gap), height: max(0, Double($0.height) * scale - gap)) }
        return real.allSatisfy { $0.width >= least && $0.height >= least } ? real : rows(displays, width: width)
    }

    /// All equally big: from left to right, then from top to bottom. More than fit go on below.
    public static func rows(_ displays: [Display], width: Double, height: Double = row.height) -> [CGRect] {
        let wide = displays.count > 3 ? manyWidth : row.width, many = max(1, Int((width + gap) / (wide + gap)))
        let order = displays.indices.sorted { (displays[$0].x, displays[$0].y, $0) < (displays[$1].x, displays[$1].y, $1) }
        return displays.indices.map { place in
            let at = order.firstIndex(of: place)!
            return CGRect(x: Double(at % many) * (wide + gap), y: Double(at / many) * (height + gap), width: wide, height: height)
        }
    }

    /// On a phone on its side: at most four beside each other, so that what is beside them keeps its room.
    public static func rowWidth(_ count: Int) -> Double { count > 3 ? Double(min(count, 4)) * (manyWidth + gap) - gap : Double(count) * (row.width + gap) - gap }

    public enum Way: Sendable { case left, right, up, down }
    /// Which shape an arrow key goes to: the closest one that way. Nil: there is none.
    public static func neighbour(of place: Int, _ way: Way, in places: [CGRect]) -> Int? {
        guard places.indices.contains(place) else { return nil }
        let from = places[place]
        func far(_ to: CGRect) -> (ahead: Double, aside: Double) {
            let x = to.midX - from.midX, y = to.midY - from.midY
            return switch way { case .left: (-x, abs(y)); case .right: (x, abs(y)); case .up: (-y, abs(x)); case .down: (y, abs(x)) }
        }
        return places.indices.filter { $0 != place && far(places[$0]).ahead > 1 }.min { a, b in
            let a = far(places[a]), b = far(places[b])
            return a.ahead + 2 * a.aside < b.ahead + 2 * b.aside
        }
    }
}
