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
    /// The same place for something longer, such as the pill with two signs: where the round button would have its middle, as far as there is room.
    public static func middle(_ place: Double, size: Double, long: Double, width: Double, left: Double = 0, right: Double = 0) -> Double {
        let (first, last) = ends(long, width, left, right)
        return max(first, min(last, middle(place, size: size, width: width, left: left, right: right)))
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

/// When the bar over the picture comes and goes, with a mouse. Pushing against the top edge brings it, so the top of the other screen stays reachable.
public struct TopBar: Equatable, Sendable {
    /// This close to the top is pushing. The system puts the mouse right at the edge in full screen, not in a window.
    public static let push = 6.0, pushInFullScreen = 2.0
    /// Below this it goes again.
    public static let away = 80.0
    /// So often `look` is asked while the bar is there, in seconds.
    public static let every = 0.2

    public private(set) var isShown = false
    private var pushes = false
    public init() {}

    /// The mouse is over the picture, this far below the top of the window. First the picture goes to its top, then the bar comes.
    public mutating func moved(to y: Double, isFull: Bool, isAtTop: Bool, isOpen: Bool) {
        pushes = y < (isFull ? Self.pushInFullScreen : Self.push)
        if pushes { if isAtTop { isShown = true } } else if y > Self.away, !isOpen { isShown = false }
    }
    /// The picture got to its top while the mouse still pushes.
    public mutating func pictureIsAtTop() { if pushes { isShown = true } }
    /// The mouse isn't over the picture any more. That may be the window's own buttons, so the bar stays.
    public mutating func left() { pushes = false }
    /// Where the mouse is, asked again and again: nobody says when it goes from the window's buttons over the edge.
    /// Both on the whole screen. The very edge is still inside, there the mouse is in full screen.
    public mutating func look(mouse: CGPoint, window: CGRect, isOpen: Bool) {
        let isInside = mouse.x >= window.minX && mouse.x <= window.maxX && mouse.y >= window.minY && mouse.y <= window.maxY
        if !isInside, !isOpen { self = TopBar() }
    }
}
