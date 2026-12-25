import CoreGraphics
import Foundation

/// Where the screens are in the pictures of the devices, from the `screens.json` next to them.
public struct DeviceScreens: Sendable {
    public struct Screen: Equatable, Sendable {
        /// Width and corner radius when its height is 1.
        public let ratio, corner: Double
        /// Which drawn bar fits it. Nil where none belongs, as above a keyboard.
        public let bar: String?
        /// For each picture of the turn, as parts of it: top, then bottom, from left to right. Four points, or more on a bent screen.
        public let points: [[CGPoint]]
        /// A bent screen is made of several flat ones.
        public var pieces: Int { points[0].count / 2 - 1 }

        /// Top left, top right, bottom right, bottom left.
        public func corners(ofPiece piece: Int, step: Int) -> [CGPoint] {
            let points = points[step]
            return [points[piece * 2], points[piece * 2 + 2], points[piece * 2 + 3], points[piece * 2 + 1]]
        }
    }
    public struct Shape: Equatable, Sendable {
        /// Around the main screen once the device faces you.
        public let box: CGRect
        /// The main one first. Empty for the older pictures, which have something on their screens already.
        public let screens: [Screen]
    }
    public let shapes: [String: Shape]
    /// These pictures have black screens, for what the computers really show.
    public var areBlack: Bool { shapes.values.contains { !$0.screens.isEmpty } }

    /// `steps`: how many pictures a turn has. A shape that isn't as it should be is left out.
    public init(_ data: Data, steps: Int) {
        let all = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        shapes = all.compactMapValues { value in
            if let box = value as? [String: Double] {
                guard let x = box["x"], let y = box["y"], let width = box["w"], let height = box["h"] else { return nil }
                return Shape(box: CGRect(x: x, y: y, width: width, height: height), screens: [])
            }
            guard let list = value as? [[String: Any]], !list.isEmpty else { return nil }
            let screens = list.compactMap { Self.screen($0, steps) }
            guard screens.count == list.count, let last = screens[0].points.last else { return nil }
            let across = last.map(\.x), down = last.map(\.y)
            return Shape(box: CGRect(x: across.min()!, y: down.min()!, width: across.max()! - across.min()!, height: down.max()! - down.min()!), screens: screens)
        }
    }

    private static func screen(_ from: [String: Any], _ steps: Int) -> Screen? {
        guard let ratio = from["ratio"] as? Double, ratio > 0, let corner = from["corner"] as? Double, corner >= 0, let rows = from["points"] as? [[Double]],
              steps > 0, rows.count == steps, let count = rows.first?.count, count >= 8, count.isMultiple(of: 4), rows.allSatisfy({ $0.count == count }) else { return nil }
        let points = rows.map { row in stride(from: 0, to: count, by: 2).map { CGPoint(x: row[$0], y: row[$0 + 1]) } }
        return Screen(ratio: ratio, corner: corner, bar: from["bar"] as? String, points: points)
    }
}

/// How a flat picture looks from the side: where each of its points goes.
public struct Perspective: Equatable, Sendable {
    /// x = (a·u + b·v + c) / (g·u + h·v + i), y = (d·u + e·v + f) / (g·u + h·v + i)
    public private(set) var a, b, c, d, e, f, g, h, i: Double

    /// Lays `flat` onto these corners: top left, top right, bottom right, bottom left. Nil when they are on one line.
    public init?(_ flat: CGRect, onto corners: [CGPoint]) {
        guard corners.count == 4, flat.width > 0, flat.height > 0, corners.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return nil }
        // As in Heckbert's "Fundamentals of Texture Mapping", for a square with sides of 1.
        let (p0, p1, p2, p3) = (corners[0], corners[1], corners[2], corners[3])
        let dx1 = p1.x - p2.x, dy1 = p1.y - p2.y, dx2 = p3.x - p2.x, dy2 = p3.y - p2.y
        let sx = p0.x - p1.x + p2.x - p3.x, sy = p0.y - p1.y + p2.y - p3.y
        let area = dx1 * dy2 - dx2 * dy1
        guard abs(area) > 1e-9 else { return nil }
        let g = (sx * dy2 - dx2 * sy) / area, h = (dx1 * sy - sx * dy1) / area
        // Then for `flat` instead of the square.
        func through(_ u: Double, _ v: Double, _ one: Double) -> (Double, Double, Double) {
            (u / flat.width, v / flat.height, one - u * flat.minX / flat.width - v * flat.minY / flat.height)
        }
        (a, b, c) = through(p1.x - p0.x + g * p1.x, p3.x - p0.x + h * p3.x, p0.x)
        (d, e, f) = through(p1.y - p0.y + g * p1.y, p3.y - p0.y + h * p3.y, p0.y)
        (self.g, self.h, i) = through(g, h, 1)
    }

    public func callAsFunction(_ point: CGPoint) -> CGPoint {
        let scale = g * point.x + h * point.y + i
        return CGPoint(x: (a * point.x + b * point.y + c) / scale, y: (d * point.x + e * point.y + f) / scale)
    }
}

/// What is on one screen, drawn flat: the wallpaper with the bar of its system over it, or a screen that looks switched off.
public struct ScreenFace: @unchecked Sendable {
    public struct Piece {
        public let image: CGImage
        /// Where the image lies on the flat screen. A little larger than `flat`: with an empty edge that keeps it smooth, and under the next piece,
        /// so that nothing shows between them.
        public let place: CGRect
        public let flat: CGRect
    }
    public let pieces: [Piece]

    /// Behind glass, no screen is as bright as its picture.
    private static let brightness = 0.94

    /// Without a `wallpaper` it is switched off, and has no bar either. A bent screen needs several `pieces`, from left to right.
    public init?(wallpaper: CGImage?, bar: CGImage?, ratio: Double, corner: Double, pieces: Int = 1, height: Int) {
        guard ratio.isFinite, ratio > 0, ratio < 20, corner.isFinite, height > 0, height <= 2000 else { return nil }
        let edge = 2, size = CGSize(width: (Double(height) * ratio).rounded(), height: Double(height))
        guard pieces > 0, size.width >= Double(pieces),
              let context = CGContext(data: nil, width: Int(size.width) + 2 * edge, height: height + 2 * edge, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let all = CGRect(origin: .zero, size: size), round = min(max(0, corner * size.height), min(size.width, size.height) / 2)
        context.translateBy(x: CGFloat(edge), y: CGFloat(edge))
        context.interpolationQuality = .high
        context.addPath(CGPath(roundedRect: all, cornerWidth: round, cornerHeight: round, transform: nil))
        context.clip()
        if let wallpaper {
            // It fills the screen, and what doesn't fit is cut off on both sides. Cut first: a very thin one would be millions of points high otherwise.
            let whole = CGSize(width: wallpaper.width, height: wallpaper.height), scale = max(size.width / whole.width, size.height / whole.height)
            let seen = CGRect(x: (whole.width - size.width / scale) / 2, y: (whole.height - size.height / scale) / 2, width: size.width / scale, height: size.height / scale)
            let part = seen.integral.intersection(CGRect(origin: .zero, size: whole))
            guard let visible = wallpaper.cropping(to: part) else { return nil }
            // In the wallpaper down is down, here up is up.
            context.draw(visible, in: CGRect(x: (part.minX - seen.minX) * scale, y: (seen.maxY - part.maxY) * scale, width: part.width * scale, height: part.height * scale))
            if let bar { context.draw(bar, in: all) }
        } else { Self.switchOff(context, size) }
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1 - Self.brightness))
        context.fill(all)
        guard let image = context.makeImage() else { return nil }

        // Enough that it is still more than a point of the display when the screen is drawn small.
        let under = max(1, (size.height * 0.04).rounded())
        var cut: [Piece] = []
        for number in 0..<pieces {
            let from = (CGFloat(number) * size.width / CGFloat(pieces)).rounded(), to = (CGFloat(number + 1) * size.width / CGFloat(pieces)).rounded()
            let left = number == 0 ? -CGFloat(edge) : from, right = number == pieces - 1 ? size.width + CGFloat(edge) : min(size.width, to + under)
            let place = CGRect(x: left, y: -CGFloat(edge), width: right - left, height: size.height + 2 * CGFloat(edge))
            guard let part = image.cropping(to: place.offsetBy(dx: CGFloat(edge), dy: CGFloat(edge))) else { return nil }
            cut.append(Piece(image: part, place: place, flat: CGRect(x: from, y: 0, width: to - from, height: size.height)))
        }
        self.pieces = cut
    }

    /// With a little light from the room. The same in light and dark.
    private static func switchOff(_ context: CGContext, _ size: CGSize) {
        func colour(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> CGColor { CGColor(srgbRed: red / 255, green: green / 255, blue: blue / 255, alpha: 1) }
        guard let light = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [colour(0x2A, 0x23, 0x1F), colour(0x17, 0x13, 0x11)] as CFArray, locations: [0, 1]) else { return }
        context.saveGState()
        // Drawn in a square with sides of 1, so it is as wide and as high as the screen. Up is up here.
        context.scaleBy(x: size.width, y: size.height)
        let middle = CGPoint(x: 0.5, y: 0.6)
        context.drawRadialGradient(light, startCenter: middle, startRadius: 0, endCenter: middle, endRadius: 0.72, options: .drawsAfterEndLocation)
        context.restoreGState()
    }
}
