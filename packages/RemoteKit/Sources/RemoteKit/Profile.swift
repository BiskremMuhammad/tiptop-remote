import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The owner's name and picture and what they call their devices, the same on all of them. For showing only: the server could change it, so nothing depends on it.
struct Profile: Codable, Equatable, Sendable {
    var name: String?
    /// Our own small JPEG, see `ProfilePhoto`.
    var photo: Data?
    /// By device id. A device that isn't here goes by the name it gave itself.
    var devices: [String: String]?

    static let largest = 128 * 1024

    /// From the server, so not to be believed.
    static func read(_ body: Data) -> Profile? {
        guard body.count <= largest, var profile = try? body.decoded(as: Profile.self) else { return nil }
        profile.name = profile.name?.asName
        profile.devices = profile.devices.map { $0.filter { $0.key.count == 32 }.compactMapValues(\.asName) }
        if let photo = profile.photo, photo.count > ProfilePhoto.largest { profile.photo = nil }
        return profile
    }
}

public enum ProfilePhoto {
    static let side = 256, largest = 64 * 1024

    /// The middle of any picture as a small square. Leaves out everything else in the file, such as where it was taken.
    public static func make(from data: Data) -> Data? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 1024]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        guard let context else { return nil }
        // Pictures may be see-through.
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        context.interpolationQuality = .high
        let scale = CGFloat(side) / CGFloat(min(image.width, image.height)), width = CGFloat(image.width) * scale, height = CGFloat(image.height) * scale
        context.draw(image, in: CGRect(x: (CGFloat(side) - width) / 2, y: (CGFloat(side) - height) / 2, width: width, height: height))
        guard let small = context.makeImage() else { return nil }
        for quality in [0.85, 0.6, 0.3] {
            let file = NSMutableData()
            guard let writer = CGImageDestinationCreateWithData(file, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(writer, small, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            if CGImageDestinationFinalize(writer), file.length <= largest { return file as Data }
        }
        return nil
    }

    /// The person's picture at Google.
    static func fetch(_ address: URL) async -> Data? {
        guard address.scheme == "https", let host = address.host(), host.hasSuffix(".googleusercontent.com") else { return nil }
        var request = URLRequest(url: address)
        request.timeoutInterval = 15
        let session = URLSession(configuration: .ephemeral)
        guard let (bytes, response) = try? await session.bytes(for: request), (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        defer { bytes.task.cancel() }
        var data = Data()
        do { for try await byte in bytes { data.append(byte); if data.count > 1 << 20 { return nil } } } catch { return nil }
        return make(from: data)
    }
}

extension String {
    /// Without anything that could disguise it. Nil when nothing is left.
    var asName: String? {
        let clean = trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty || clean.asDeviceName == "Unnamed device" ? nil : clean.asDeviceName
    }
}
