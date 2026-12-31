import Foundation

/// How far the picture of an open computer can be brought closer, and in which steps. 1 shows all of it. The same on every platform.
public enum ZoomSteps {
    public static let all: [Double] = [1, 1.25, 1.5, 2, 3, 4, 5]
    /// A pinch stops between two steps, and rounding must not make a step of nothing.
    private static let close = 0.005

    public static func isFit(_ zoom: Double) -> Bool { zoom < 1 + close }
    /// Nil at the end.
    public static func closer(than zoom: Double) -> Double? { all.first { $0 > zoom + close } }
    public static func further(than zoom: Double) -> Double? { all.last { $0 < zoom - close } }
    public static func percent(_ zoom: Double) -> Int { Int((zoom * 100).rounded()) }

    /// With a mouse: hardly closer than all of it is all of it. For what one pinched or scrolled to, which itself goes on from where it was.
    public static func snapped(_ zoom: Double) -> Double { zoom < 1.05 ? 1 : min(5, zoom) }
    /// Scrolling with the key for it held. `scrolled` is positive away from the person. A wheel turns in notches, however far each says it went; a trackpad says points.
    public static func factor(scrolled: Double, isPrecise: Bool) -> Double {
        guard scrolled.isFinite, scrolled != 0 else { return 1 }
        return pow(1.1, isPrecise ? max(-5, min(5, scrolled / 20)) : scrolled > 0 ? 1 : -1)
    }
}

/// The pressed wheel of a mouse moves a zoomed picture. Until it moved, it may be a click for the other computer.
public struct WheelDrag: Sendable {
    /// In points. More than that is no click.
    public static let slack = 4.0
    public enum End: Sendable, Equatable { case moved
        /// Where on the other screen it was pressed.
        case click(CGPoint)
    }
    private var last: CGPoint?, there = CGPoint.zero, isMoving = false

    public init() {}

    /// `there`: the same place on the other screen.
    public mutating func press(at place: CGPoint, there: CGPoint) { (last, self.there, isMoving) = (place, there, false) }
    /// How far the picture goes, nothing while it may be a click. Nil: the wheel isn't pressed for us.
    public mutating func move(to place: CGPoint) -> CGVector? {
        guard let last else { return nil }
        let way = CGVector(dx: place.x - last.x, dy: place.y - last.y)
        guard isMoving || hypot(way.dx, way.dy) > Self.slack else { return .zero }
        (self.last, isMoving) = (place, true)
        return way
    }
    /// Let go. Nil: it wasn't pressed for us.
    public mutating func end() -> End? {
        defer { forget() }
        return last == nil ? nil : isMoving ? .moved : .click(there)
    }
    public mutating func forget() { self = WheelDrag() }
}

/// The pointer pushes a picture that is larger than its room. The same on every platform with a mouse.
public enum EdgePush {
    public static let zone = 32.0, slowest = 200.0, fastest = 1200.0
    /// Points a second, along one side of the room. Below zero towards its start. Beyond the edge, while dragging, it is as fast as at the edge.
    public static func speed(at place: Double, length: Double) -> Double {
        func push(_ distance: Double) -> Double { distance >= zone ? 0 : slowest + (fastest - slowest) * (1 - max(0, distance) / zone) }
        let end = length - place
        return place < end ? -push(place) : push(end)
    }
}
