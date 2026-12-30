import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The one kind of picture that travels: a plain JPEG that passed `size(of:)`. See "Wallpaper" in PROTOCOL.md.
public struct WallpaperFile: Sendable, Equatable {
    public static let largest = 512 * 1024, longestSide = 1280
    public let data: Data
    public let fingerprint: Data

    init?(_ data: Data) {
        // Never a slice of something bigger.
        let data = Data(data)
        guard Self.size(of: data) != nil else { return nil }
        self.data = data
        fingerprint = Self.fingerprint(data)
    }

    static func fingerprint(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }

    // MARK: Making one

    /// From pixels, never from somebody's file: that may say where a photo was taken.
    public init?(_ image: CGImage) {
        guard let small = Self.redrawn(image, longest: Self.longestSide) else { return nil }
        var best: WallpaperFile?
        for quality in [0.8, 0.6, 0.4, 0.2] {
            guard let plain = Self.jpeg(small, quality) else { return nil }
            if let made = WallpaperFile(plain) { best = made }
            if let best, best.data.count <= 200_000 { break }
        }
        guard let best else { return nil }
        self = best
    }

    /// The same pixels in a new picture: sRGB, not see-through, and no bigger than allowed.
    static func redrawn(_ image: CGImage, longest: Int) -> CGImage? {
        guard image.width > 0, image.height > 0 else { return nil }
        let scale = min(1, Double(longest) / Double(max(image.width, image.height)))
        let width = max(1, Int((Double(image.width) * scale).rounded())), height = max(1, Int((Double(image.height) * scale).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let all = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        context.fill(all)
        context.interpolationQuality = .high
        context.draw(image, in: all)
        return context.makeImage()
    }

    static func jpeg(_ image: CGImage, _ quality: Double) -> Data? {
        let file = NSMutableData()
        guard let writer = CGImageDestinationCreateWithData(file, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(writer, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(writer) ? plain(file as Data) : nil
    }

    /// Without the notes the system adds, such as the colour profile. Everything is sRGB.
    private static func plain(_ file: Data) -> Data? {
        let bytes = [UInt8](file)
        guard bytes.starts(with: [0xFF, 0xD8]) else { return nil }
        var out = Array(bytes[..<2]), at = 2
        while at + 4 <= bytes.count, bytes[at] == 0xFF {
            let end = at + 2 + (Int(bytes[at + 2]) << 8 | Int(bytes[at + 3]))
            guard end <= bytes.count else { return nil }
            if bytes[at + 1] == 0xDA { return Data(out + bytes[at...]) }
            if [0xDB, 0xC4, 0xC0, 0xDD].contains(bytes[at + 1]) { out += bytes[at..<end] }
            at = end
        }
        return nil
    }

    // MARK: Checking one

    /// Width and height, or nil for anything but the plainest JPEG. Nothing reaches the system's decoder before this.
    static func size(of data: Data) -> (width: Int, height: Int)? {
        guard data.count <= largest else { return nil }
        var reader = Reader(bytes: [UInt8](data))
        return reader.size()
    }

    private struct Reader {
        struct Component { let id: UInt8, table: UInt8 }
        let bytes: [UInt8]
        var at = 0
        var quantisation: Set<UInt8> = [], huffman: Set<UInt8> = []
        var frame: (width: Int, height: Int, components: [Component])?
        var restarts = false

        init(bytes: [UInt8]) { self.bytes = bytes }

        mutating func size() -> (width: Int, height: Int)? {
            guard bytes.starts(with: [0xFF, 0xD8]) else { return nil }
            at = 2
            while at + 4 <= bytes.count, bytes[at] == 0xFF {
                let type = bytes[at + 1], isFirst = at == 2, length = Int(bytes[at + 2]) << 8 | Int(bytes[at + 3])
                let end = at + 2 + length
                guard length >= 2, end <= bytes.count else { return nil }
                let body = Array(bytes[(at + 4)..<end])
                at = end
                let isGood = switch type {
                case 0xE0: isFirst && body.count == 14 && body.starts(with: Array("JFIF\0".utf8)) && body[12] == 0 && body[13] == 0
                case 0xDB: readQuantisation(body)
                case 0xC4: readHuffman(body)
                case 0xC0: readFrame(body)
                case 0xDD: readRestarts(body)
                case 0xDA: true
                default: false
                }
                guard isGood else { return nil }
                if type == 0xDA {
                    guard let frame, fits(body, frame.components), endsWell() else { return nil }
                    return (frame.width, frame.height)
                }
            }
            return nil
        }

        private mutating func readQuantisation(_ body: [UInt8]) -> Bool {
            guard !body.isEmpty, body.count % 65 == 0 else { return false }
            for start in stride(from: 0, to: body.count, by: 65) {
                guard body[start] <= 3 else { return false }
                quantisation.insert(body[start])
            }
            return true
        }

        private mutating func readHuffman(_ body: [UInt8]) -> Bool {
            var rest = body[...]
            guard !rest.isEmpty else { return false }
            while let name = rest.first {
                guard [0x00, 0x01, 0x10, 0x11].contains(name), rest.count >= 17 else { return false }
                let counts = rest.dropFirst().prefix(16).map(Int.init), total = counts.reduce(0, +)
                var codes = 0
                for (index, count) in counts.enumerated() {
                    codes = codes * 2 + count
                    guard codes <= 1 << (index + 1) else { return false }
                }
                let values = rest.dropFirst(17).prefix(total)
                guard total > 0, values.count == total else { return false }
                if name < 0x10 {
                    guard total <= 12, values.allSatisfy({ $0 <= 11 }) else { return false }
                } else {
                    guard total <= 162, values.allSatisfy({ $0 == 0 || $0 == 0xF0 || (1...10).contains($0 & 15) }) else { return false }
                }
                huffman.insert(name)
                rest = rest.dropFirst(17 + total)
            }
            return true
        }

        private mutating func readFrame(_ body: [UInt8]) -> Bool {
            guard frame == nil, body.count >= 6, body[0] == 8 else { return false }
            let height = Int(body[1]) << 8 | Int(body[2]), width = Int(body[3]) << 8 | Int(body[4]), count = Int(body[5])
            guard (1...longestSide).contains(width), (1...longestSide).contains(height), count == 1 || count == 3, body.count == 6 + 3 * count else { return false }
            var components: [Component] = []
            for start in stride(from: 6, to: body.count, by: 3) {
                let id = body[start], sampling = body[start + 1], table = body[start + 2]
                let isPlain = components.isEmpty ? (1...2).contains(sampling >> 4) && (1...2).contains(sampling & 15) : sampling == 0x11
                guard isPlain, table <= 3, !components.contains(where: { $0.id == id }) else { return false }
                components.append(Component(id: id, table: table))
            }
            frame = (width, height, components)
            return true
        }

        private mutating func readRestarts(_ body: [UInt8]) -> Bool {
            guard body.count == 2 else { return false }
            restarts = body != [0, 0]
            return true
        }

        /// The header of the picture itself: every component, in the same order, with tables that are there.
        private func fits(_ body: [UInt8], _ components: [Component]) -> Bool {
            guard body.count == 4 + 2 * components.count, Int(body[0]) == components.count, body.suffix(3) == [0, 63, 0] else { return false }
            return components.enumerated().allSatisfy { index, component in
                let id = body[1 + 2 * index], tables = body[2 + 2 * index]
                return id == component.id && quantisation.contains(component.table) && tables >> 4 <= 1 && tables & 15 <= 1
                    && huffman.contains(tables >> 4) && huffman.contains(0x10 | tables & 15)
            }
        }

        /// From the first byte of the picture itself to EOI, which has to be the end of the file.
        private func endsWell() -> Bool {
            var next = at, restart: UInt8 = 0
            while next + 1 < bytes.count {
                guard bytes[next] == 0xFF else { next += 1; continue }
                switch bytes[next + 1] {
                case 0x00: break
                case 0xD0 + restart where restarts: restart = (restart + 1) % 8
                case 0xD9: return next > at && next + 2 == bytes.count
                default: return false
                }
                next += 2
            }
            return false
        }
    }
}

/// What came from another computer, whole but not believed yet.
struct WallpaperParcel: Sendable {
    let fingerprint: Data, size: Int
    /// How many of the last bytes are the Start sign of a Windows PC, and whether its bar is light.
    var sign: Int?, hasLightBar = true
    /// The file, filled up with zeros.
    let bytes: Data

    /// Steps 1 and 2 under "Wallpaper" in PROTOCOL.md. Both pictures are good, or neither counts.
    func opened() -> (wallpaper: WallpaperFile, sign: WallpaperFile?)? {
        guard size > 0, size <= bytes.count, bytes.dropFirst(size).allSatisfy({ $0 == 0 }) else { return nil }
        let file = Data(bytes.prefix(size))
        guard WallpaperFile.fingerprint(file) == fingerprint else { return nil }
        guard let sign else {
            guard let wallpaper = WallpaperFile(file) else { return nil }
            return (wallpaper, nil)
        }
        guard (1...WallpaperSign.largest).contains(sign), sign < size, let wallpaper = WallpaperFile(file.prefix(size - sign)),
              let start = WallpaperFile(Data(file.suffix(sign))), let side = WallpaperFile.size(of: start.data), side == (WallpaperSign.side, WallpaperSign.side) else { return nil }
        return (wallpaper, start)
    }
}

/// The Start sign that a Windows PC draws from what is installed there. No other computer sends one.
enum WallpaperSign { static let side = 96, largest = 16_384 }

extension WallpaperFile {
    /// Steps 4 and 5: the system's decoder, as JPEG only, and then a new picture of the pixels. Only after its fingerprint was written down.
    func remade() -> WallpaperFile? {
        Self.size(of: data).flatMap { Self.decoded(data, size: $0) }.flatMap { WallpaperFile($0) }
    }

    /// With the size that was read before.
    static func decoded(_ data: Data, size: (width: Int, height: Int)) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceTypeIdentifierHint: UTType.jpeg.identifier] as CFDictionary),
              CGImageSourceGetType(source) as String? == UTType.jpeg.identifier, CGImageSourceGetCount(source) == 1,
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary),
              image.width == size.width, image.height == size.height else { return nil }
        return image
    }
}
