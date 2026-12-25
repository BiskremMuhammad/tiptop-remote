import SwiftUI

/// Every shipped look must stand on the same line on a phone: the lowest solid edge of the device, never its shadow, at most a point away.
/// It uses the app's own code, and finds the edge itself in the full picture. Run it with `make test-looks`.
@main
struct Looks {
    @MainActor static func main() {
        var wrong = 0, count = 0
        // Every one of them has its name in the list, or nobody could choose it.
        let all = DeviceArt.names.filter { $0.hasSuffix("-00") }.count
        for kind in DeviceKind.allCases {
            for shape in DeviceLook.shapes(kind) {
                for finish in DeviceLook.Finish.allCases {
                    let look = DeviceLook(kind: kind, shape: shape.id, finish: finish)
                    guard let image = DeviceArt.still(look), let edge = lowestEdge(image) else { print("\(look.id) has no picture"); wrong += 1; continue }
                    count += 1
                    // iPhone SE and Pro Max, as large as the home screen shows it there.
                    for width in [375.0, 440] {
                        let device = DeviceShape.of(look), off = (edge - device.bounds.maxY) * device.picture(within: CGSize(width: width * 0.76, height: width * 0.66)).height
                        if abs(off) > 1 { print("\(look.id) stands \(off) points off the line on a phone \(Int(width)) points wide"); wrong += 1 }
                    }
                }
            }
        }
        print("\(count) of \(all) looks, \(wrong) wrong")
        exit(wrong == 0 && count == all && count >= 75 ? 0 : 1)
    }

    /// The end of the last line with a solid point, as a fraction of the picture's height.
    private static func lowestEdge(_ image: CGImage) -> CGFloat? {
        let width = image.width, height = image.height
        var alpha = [UInt8](repeating: 0, count: width * height)
        alpha.withUnsafeMutableBytes {
            CGContext(data: $0.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                      bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue)?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return alpha.lastIndex { $0 > 127 }.map { CGFloat($0 / width + 1) / CGFloat(height) }
    }
}
