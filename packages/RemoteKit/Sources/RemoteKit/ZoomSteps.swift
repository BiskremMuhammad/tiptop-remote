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
}
