import CoreGraphics
import Foundation

/// Where the devices stand in their pictures, from the `floor.json` next to them. Android and Windows do the same sums.
public struct DeviceFloors: Sendable {
    /// The lower edge of each shape at every step of its turn, as fractions of the picture's height and the same for all finishes.
    public let edges: [String: [CGFloat]]

    /// `{"laptop-pro": [16 numbers], ...}`. `steps`: how many pictures a turn has. What can't be read is left out.
    public init(_ data: Data, steps: Int) {
        let all = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        edges = all.compactMapValues { row in
            guard let row = row as? [Double], row.count == steps, row.allSatisfy({ $0 > 0 && $0 <= 1 }) else { return nil }
            return row.map { CGFloat($0) }
        }
    }

    public func edge(_ shape: String, step: Int) -> CGFloat? {
        guard let row = edges[shape], row.indices.contains(step) else { return nil }
        return row[step]
    }

    /// The middle of the shadow: a little under the lower edge. Without one, where most of them stand.
    public static func shadow(under edge: CGFloat?) -> CGFloat { edge.map { $0 + 0.02 } ?? 0.895 }

    /// The lower edge of a device that faces you, where all of them have the same place in their picture.
    public static let facing: CGFloat = 0.88
    /// How far the picture moves down, as a fraction of its height. The further the device has `turned`, from 0 to 1, the nearer its lower edge comes to
    /// `facing`, so that what is below it always has the same room.
    public static func shift(_ edge: CGFloat?, turned: CGFloat) -> CGFloat { edge.map { (facing - $0) * turned } ?? 0 }
}
