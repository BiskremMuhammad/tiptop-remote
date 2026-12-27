import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import Testing
@testable import RemoteKit

/// packages/protocol/vectors/wallpaper-v1.json, which every platform's reader has to agree with.
struct WallpaperVectors: Decodable {
    struct Request: Decodable { let key, deviceKey, hostKey, transcript, message, signature: Data }
    struct Good: Decodable { let name: String, file: Data, width: Int, height: Int, fingerprint: Data }
    struct Refused: Decodable { let name: String, file: Data }
    struct GoodSign: Decodable { let name: String, file: Data, sign: Int, width: Int, height: Int, fingerprint: Data }
    struct RefusedSign: Decodable { let name: String, file: Data, sign: Int }
    /// What a computer says in a wallpaper message, kept as JSON.
    struct Answer: Decodable {
        let name: String, answer: [String: Value], brings: String?, lightBar: Bool?
        var message: Data { get throws { try JSONEncoder().encode(answer) } }
        enum Value: Codable {
            case flag(Bool), number(Int), text(String)
            init(from decoder: any Decoder) throws {
                let value = try decoder.singleValueContainer()
                if let flag = try? value.decode(Bool.self) { self = .flag(flag) } else if let number = try? value.decode(Int.self) { self = .number(number) } else { self = .text(try value.decode(String.self)) }
            }
            func encode(to encoder: any Encoder) throws {
                var value = encoder.singleValueContainer()
                switch self {
                case .flag(let flag): try value.encode(flag)
                case .number(let number): try value.encode(number)
                case .text(let text): try value.encode(text)
                }
            }
        }
    }
    struct Answers: Decodable { let have: Data, good: [Answer], refused: [Answer] }
    let answers: Answers
    let request: Request, good: [Good], refused: [Refused], goodSigns: [GoodSign], refusedSigns: [RefusedSign]
    static func read() throws -> WallpaperVectors {
        try JSONDecoder().decode(Self.self, from: Data(contentsOf: URL(filePath: #filePath).appending(path: "../../../../protocol/vectors/wallpaper-v1.json").standardized))
    }
}

/// A picture with something in it, so that it can't be packed to nothing.
func painted(_ width: Int, _ height: Int, noise: Bool = false) throws -> CGImage {
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    if noise {
        arc4random_buf(try #require(context.data), width * height * 4)
    } else {
        for step in 0..<16 {
            context.setFillColor(CGColor(srgbRed: Double(step) / 16, green: 0.4, blue: 1 - Double(step) / 16, alpha: 1))
            context.fill(CGRect(x: Double(width * step) / 16, y: 0, width: Double(width), height: Double(height)))
        }
    }
    return try #require(context.makeImage())
}

@Suite struct WallpaperFileTests {
    @Test func theReaderAgreesWithTheExamples() throws {
        let examples = try WallpaperVectors.read()
        #expect(examples.good.count == 9 && examples.refused.count == 57 && examples.goodSigns.count == 3 && examples.refusedSigns.count == 12)
        for example in examples.good {
            let size = WallpaperFile.size(of: example.file)
            #expect(size?.width == example.width && size?.height == example.height, "\(example.name)")
            let file = try #require(WallpaperFile(example.file), "\(example.name)")
            #expect(file.fingerprint == example.fingerprint, "\(example.name)")
            #expect(file.remade() != nil, "\(example.name)")
        }
        for example in examples.refused { #expect(WallpaperFile(example.file) == nil, "\(example.name)") }
        for example in examples.goodSigns {
            let parcel = WallpaperParcel(fingerprint: example.fingerprint, size: example.file.count, sign: example.sign, bytes: WallpaperPieces.fill(example.file))
            let both = try #require(parcel.opened(), "\(example.name)"), size = WallpaperFile.size(of: both.wallpaper.data)
            #expect(size?.width == example.width && size?.height == example.height, "\(example.name)")
            #expect(both.sign?.data.count == example.sign, "\(example.name)")
        }
        for example in examples.refusedSigns {
            let parcel = WallpaperParcel(fingerprint: WallpaperFile.fingerprint(example.file), size: example.file.count, sign: example.sign, bytes: WallpaperPieces.fill(example.file))
            #expect(parcel.opened() == nil, "\(example.name)")
        }
    }

    /// No byte may make the reader itself fall over.
    @Test func cutOrChangedAnywhereNeverCrashes() throws {
        let file = try #require(try WallpaperVectors.read().good.first).file
        for count in 0..<file.count { #expect(WallpaperFile(file.prefix(count)) == nil) }
        for index in file.indices { for value in [0, 0xFF, file[index] ^ 0x10] as [UInt8] { var bad = file; bad[index] = value; _ = WallpaperFile(bad) } }
    }

    @Test(arguments: [(5120, 2880, 1280, 720), (1000, 4000, 320, 1280), (640, 480, 640, 480), (1, 1, 1, 1), (9000, 1, 1280, 1)])
    func whatWeMakePassesOurOwnReader(_ width: Int, _ height: Int, _ becomes: Int, _ high: Int) throws {
        let file = try #require(WallpaperFile(painted(width, height))), size = try #require(WallpaperFile.size(of: file.data))
        #expect(size == (becomes, high))
        #expect(file.remade() != nil)
    }

    @Test func theHardestPictureStillFits() throws {
        #expect(try #require(WallpaperFile(painted(1280, 1280, noise: true))).data.count <= WallpaperFile.largest)
    }

    @Test func theParcelHasToFitItsFingerprintAndEndInZeros() throws {
        let file = try #require(WallpaperFile(painted(64, 40))), full = file.data + Data(count: 65_536 - file.data.count)
        func opened(_ fingerprint: Data, _ size: Int, _ bytes: Data) -> WallpaperFile? { WallpaperParcel(fingerprint: fingerprint, size: size, bytes: bytes).opened()?.wallpaper }
        #expect(opened(file.fingerprint, file.data.count, full) == file)
        #expect(opened(Data(count: 32), file.data.count, full) == nil)
        #expect(opened(file.fingerprint, file.data.count + 1, full) == nil)
        #expect(opened(file.fingerprint, file.data.count - 1, full) == nil)
        #expect(opened(file.fingerprint, 65_537, full) == nil && opened(file.fingerprint, 0, full) == nil)
        var dirty = full
        dirty[dirty.count - 1] = 1
        #expect(opened(file.fingerprint, file.data.count, dirty) == nil)
    }
}
