import Foundation

/// The whole glass as a trackpad: what fingers do to the pointer of the open computer. The same on every platform with a touch screen.
/// It knows no places on the other screen, only what the fingers mean.
public struct MousePad: Sendable {
    public struct Point: Equatable, Sendable {
        public var x: Double, y: Double
        public init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
        fileprivate func distance(_ to: Point) -> Double { hypot(x - to.x, y - to.y) }
    }
    public enum Act: Equatable, Sendable {
        /// Of the pointer, on this screen.
        case move(Double, Double)
        case click(count: Int), rightClick
        /// The first button goes down where the pointer is, and up again.
        case hold, letGo
        /// Two fingers begin to scroll. The other computer has to know where the pointer is.
        case startScroll
        case scroll(Double, Double)
        /// They left the glass while scrolling.
        case endScroll
        /// By how much, around where the fingers are, which moved this far.
        case pinch(Double, around: Point, Double, Double)
    }

    /// Held this long without sliding it is a drag.
    public static let holdTime = 0.4
    /// A finger never stands quite still. Less than this isn't sliding when one holds, and when one taps.
    static let still = 6.0, tap = 10.0
    /// Two taps this close together are a double click, and two fingers this quickly up again a right click.
    static let twice = 0.35, pairTime = 0.5

    /// How much further than the finger the pointer goes: up to a slow finger's speed, and from a fast one's, in points a second. Evenly in between.
    static let slow = (speed: 300.0, gain: 1.5), fast = (speed: 1500.0, gain: 3.0)
    public static func gain(_ speed: Double) -> Double {
        guard speed.isFinite else { return slow.gain }
        return slow.gain + (fast.gain - slow.gain) * max(0, min(1, (speed - slow.speed) / (fast.speed - slow.speed)))
    }

    private enum State: Equatable {
        case none
        /// One finger, not decided yet. The pointer already goes along, so that small ways are exact.
        case touching(start: Point, at: Double, count: Int, furthest: Double, pointer: Point)
        case moving, dragging
        /// Two fingers, not decided yet.
        case pair(middle: Point, apart: Double, at: Double, isTap: Bool)
        case scrolling, pinching
        /// Nothing more until every finger is up, or a second one comes again to scroll on.
        case finished
        /// Something lay over the picture. Not even together with another finger.
        case closed
    }
    private var state = State.none
    private var last = Point(0, 0), lastApart = 0.0, lastTime = 0.0, speed = 0.0
    private var lastTap: (at: Double, count: Int)?

    public init() {}

    /// Whether the first button is down over there.
    public var isDragging: Bool { state == .dragging }
    /// The pointer goes where one finger goes. Only then it pushes the picture at the edges.
    public var isPointing: Bool { switch state { case .touching, .moving, .dragging: true; default: false } }
    /// `held` is worth asking after `holdTime`.
    public var mayHold: Bool { if case .touching = state { true } else { false } }

    private static func middle(_ a: Point, _ b: Point) -> Point { Point((a.x + b.x) / 2, (a.y + b.y) / 2) }

    /// A finger came down. `fingers`: all that are down now, the oldest first.
    public mutating func began(_ fingers: [Point], at time: Double) -> [Act] {
        switch (fingers.count, state) {
        case (1, _):
            let count = lastTap.map { time - $0.at <= Self.twice ? $0.count + 1 : 1 } ?? 1
            lastTap = nil
            (last, lastTime, speed) = (fingers[0], time, 0)
            state = .touching(start: fingers[0], at: time, count: count, furthest: 0, pointer: Point(0, 0))
        case (2, .touching(_, let began, _, let furthest, let pointer)):
            pair(fingers, at: began, isTap: furthest <= Self.tap)
            // Two fingers never land together. What the first did meanwhile was nothing.
            if furthest <= Self.tap { return back(pointer) }
        case (2, .moving), (2, .finished): pair(fingers, at: time, isTap: false)
        case (3..., .pair): state = .finished
        default: break
        }
        return []
    }
    private mutating func pair(_ fingers: [Point], at time: Double, isTap: Bool) {
        state = .pair(middle: Self.middle(fingers[0], fingers[1]), apart: fingers[0].distance(fingers[1]), at: time, isTap: isTap)
    }
    private func back(_ pointer: Point) -> [Act] { pointer == Point(0, 0) ? [] : [.move(-pointer.x, -pointer.y)] }

    public mutating func moved(_ fingers: [Point], at time: Double) -> [Act] {
        guard let first = fingers.first else { return [] }
        switch state {
        case .touching(let start, let began, let count, let furthest, let pointer):
            guard let way = slide(first, time) else { return [] }
            let far = max(furthest, start.distance(first))
            state = far > Self.tap ? .moving : .touching(start: start, at: began, count: count, furthest: far, pointer: Point(pointer.x + way.x, pointer.y + way.y))
            return [.move(way.x, way.y)]
        case .moving, .dragging: return slide(first, time).map { [.move($0.x, $0.y)] } ?? []
        case .pair(let start, let apart, _, _) where fingers.count >= 2:
            let middle = Self.middle(fingers[0], fingers[1]), nowApart = fingers[0].distance(fingers[1])
            (last, lastApart) = (middle, nowApart)
            if abs(nowApart - apart) > 14 { state = .pinching } else if start.distance(middle) > 8 { state = .scrolling; return [.startScroll] }
        case .scrolling where fingers.count >= 2:
            let middle = Self.middle(fingers[0], fingers[1]), way = Point(middle.x - last.x, middle.y - last.y)
            last = middle
            return way == Point(0, 0) ? [] : [.scroll(way.x, way.y)]
        case .pinching where fingers.count >= 2:
            let middle = Self.middle(fingers[0], fingers[1]), apart = fingers[0].distance(fingers[1]), way = Point(middle.x - last.x, middle.y - last.y)
            let factor = lastApart > 1 ? apart / lastApart : 1
            (last, lastApart) = (middle, apart)
            return [.pinch(factor, around: middle, way.x, way.y)]
        default: break
        }
        return []
    }
    /// How far the pointer goes for it.
    private mutating func slide(_ now: Point, _ time: Double) -> Point? {
        let x = now.x - last.x, y = now.y - last.y, passed = max(0.004, time - lastTime)
        guard x != 0 || y != 0 else { return nil }
        speed = 0.6 * speed + 0.4 * hypot(x, y) / passed
        (last, lastTime) = (now, time)
        let gain = Self.gain(speed)
        return Point(x * gain, y * gain)
    }

    /// `holdTime` after the finger came down.
    public mutating func held() -> [Act] {
        guard case .touching(_, _, _, let furthest, let pointer) = state, furthest <= Self.still else { return [] }
        state = .dragging
        // It takes hold of what the pointer was on.
        return back(pointer) + [.hold]
    }

    /// Some fingers went up. `first`: the oldest was among them. `left`: how many are still down.
    /// Cancelled: the system took them away. That clicks nothing, but lets go of what was held.
    public mutating func ended(first: Bool, left: Int, at time: Double, isCancelled: Bool = false) -> [Act] {
        var acts: [Act] = []
        switch state {
        case .touching(_, let began, let count, _, let pointer):
            if !isCancelled, time - began <= Self.holdTime {
                acts = back(pointer) + [.click(count: count)]
                lastTap = (time, count)
            }
        case .dragging where first: acts = [.letGo]; state = .finished
        case .moving where first: state = .finished
        case .pair(_, _, let began, let isTap):
            if isTap, !isCancelled, time - began <= Self.pairTime { acts = [.rightClick] }
            state = .finished
        case .scrolling: acts = isCancelled ? [] : [.endScroll]; state = .finished
        case .pinching: state = .finished
        default: break
        }
        if left == 0 { state = .none }
        return acts
    }

    /// Something came over the picture, and the other computer was told to let go of everything. Nothing more until every finger is up.
    public mutating func forget() { state = .closed; lastTap = nil }
}

/// How far the tip of the pointer gets that a finger moves, along one side of the screen. The whole arrow stays visible as long as there is more picture there.
public enum PointerReach {
    /// Of the arrow, which lies to the right of its tip and below it.
    public static let right = 16.0, bottom = 24.0
    /// `room` is what one sees, `picture` where the picture lies now, both from their start to their end. `arrow` is `right` or `bottom`.
    /// `EdgePush` counts from here too: the length is that of the answer, and then all four sides are equally fast.
    public static func along(room: (start: Double, end: Double), picture: (start: Double, end: Double), arrow: Double) -> (start: Double, end: Double) {
        let start = max(room.start, picture.start), end = min(room.end, picture.end)
        // Sizes are rounded, so less than a point too much is none.
        return (start, max(start, picture.end > room.end + 0.5 ? end - arrow : end))
    }
}
