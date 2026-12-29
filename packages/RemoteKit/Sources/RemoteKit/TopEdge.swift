import Foundation

/// Where the one round button of the small controls stands along the top edge. The same on every platform.
public enum TopEdge {
    /// Before the corners of the screen.
    public static let margin = 12.0
    /// Before a drag begins it is a press.
    public static let stillWithMouse = 4.0, stillToTouch = 8.0

    /// `place` is 0 at the left end, 1 at the right one, so that it means the same when the room changes. The answer is the middle of the button.
    /// `left` and `right`: what the system keeps for itself at the sides.
    public static func middle(_ place: Double, size: Double, width: Double, left: Double = 0, right: Double = 0) -> Double {
        let (first, last) = ends(size, width, left, right)
        return first + (last - first) * max(0, min(1, place))
    }
    public static func place(_ middle: Double, size: Double, width: Double, left: Double = 0, right: Double = 0) -> Double {
        let (first, last) = ends(size, width, left, right)
        return last > first ? max(0, min(1, (middle - first) / (last - first))) : 0.5
    }
    private static func ends(_ size: Double, _ width: Double, _ left: Double, _ right: Double) -> (Double, Double) {
        let first = max(margin, left) + size / 2, last = width - max(margin, right) - size / 2
        return last > first ? (first, last) : (width / 2, width / 2)
    }

    /// For those who can't drag: the start, the middle and the end. Nil when there is nothing further that way.
    public static func further(left: Bool, than place: Double) -> Double? {
        left ? [1, 0.5, 0].first { $0 < place - 0.01 } : [0, 0.5, 1].first { $0 > place + 0.01 }
    }
}

/// One press on the round button: it opens the controls, or drags the button. Never both.
public struct PressOrDrag: Sendable {
    private let still: Double
    public private(set) var isDrag = false
    public init(still: Double) { self.still = still }
    /// How far to the side it went since it came down. The answer is how far the button goes along, nil while it is still a press.
    /// Once it is a drag it stays one, also back where it began.
    public mutating func moved(_ x: Double, _ y: Double) -> Double? {
        if hypot(x, y) >= still { isDrag = true }
        return isDrag ? x : nil
    }
}
