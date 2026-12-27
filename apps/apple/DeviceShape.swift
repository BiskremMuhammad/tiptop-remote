import SwiftUI

/// The outline of a device, without the air around it: for each line of its picture, from the first solid point to the last.
struct DeviceShape: Shape {
    private let lines: [ClosedRange<CGFloat>?]
    /// All of it, as fractions of the picture.
    let bounds: CGRect
    @MainActor private static var known: [DeviceLook: DeviceShape] = [:]

    @MainActor static func of(_ look: DeviceLook) -> DeviceShape {
        if let shape = known[look] { return shape }
        let shape = DeviceShape(DeviceArt.still(look))
        known[look] = shape
        return shape
    }

    /// Measured away from the main thread. Afterwards `of` has it at once.
    @MainActor static func isKnown(_ look: DeviceLook) -> Bool { known[look] != nil }
    @MainActor static func keep(_ shape: DeviceShape, of look: DeviceLook) { known[look] = shape }

    init(_ image: CGImage?) {
        let width = 300, height = 240
        let alpha = Self.alpha(image, width, height)
        let lines: [ClosedRange<CGFloat>?] = (0..<height).map { y in
            let solid = (0..<width).filter { alpha[y * width + $0] > 127 }
            return solid.isEmpty ? nil : CGFloat(solid.first!) / CGFloat(width)...CGFloat(solid.last! + 1) / CGFloat(width)
        }
        self.lines = lines
        let all = lines.compactMap { $0 }
        guard !all.isEmpty else { bounds = CGRect(x: 0, y: 0, width: 1, height: 1); return }
        let left = all.map(\.lowerBound).min()!, right = all.map(\.upperBound).max()!
        let top = CGFloat(lines.firstIndex { $0 != nil }!) / CGFloat(height), bottom = Self.lowestEdge(image) ?? 1
        bounds = CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    /// On an upright phone all devices stand on one line, so this comes from the full picture. A small one would be a point off.
    private static func lowestEdge(_ image: CGImage?) -> CGFloat? {
        guard let image else { return nil }
        return alpha(image, image.width, image.height).lastIndex { $0 > 127 }.map { CGFloat($0 / image.width + 1) / CGFloat(image.height) }
    }

    private static func alpha(_ image: CGImage?, _ width: Int, _ height: Int) -> [UInt8] {
        var alpha = [UInt8](repeating: 0, count: width * height)
        alpha.withUnsafeMutableBytes {
            guard let image, let context = CGContext(data: $0.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                                     space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return alpha
    }

    /// The size of its whole picture when the device alone is as large as `largest` allows.
    func picture(within largest: CGSize) -> CGSize {
        let width = min(largest.width / bounds.width, largest.height / bounds.height / 0.8)
        return CGSize(width: width, height: width * 0.8)
    }

    func path(in rect: CGRect) -> Path {
        let height = rect.height / CGFloat(lines.count)
        return Path { path in
            for (y, line) in lines.enumerated() {
                guard let line else { continue }
                path.addRect(CGRect(x: rect.minX + line.lowerBound * rect.width, y: rect.minY + CGFloat(y) * height, width: (line.upperBound - line.lowerBound) * rect.width, height: height))
            }
        }
    }
}
