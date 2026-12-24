import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import RemoteKit

struct ProfileTests {
    @Test func whatTheServerSaysIsCleanedUp() throws {
        let id = String(repeating: "a", count: 32)
        let sent = Profile(name: "\u{202E}Sam\n", photo: Data(count: ProfilePhoto.largest + 1), devices: [id: "  ", "short": "y"])
        let read = try #require(Profile.read(try JSONEncoder().encode(sent)))
        #expect(read.name == "Sam" && read.photo == nil && read.devices == [:])
        #expect(Profile.read(Data("nonsense".utf8)) == nil && Profile.read(Data(count: Profile.largest + 1)) == nil)
    }

    @Test(arguments: [(900, 300), (40, 700), (1, 1)]) func anyPictureBecomesASmallSquare(_ width: Int, _ height: Int) throws {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let file = NSMutableData(), writer = try #require(CGImageDestinationCreateWithData(file, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(writer, try #require(context.makeImage()), nil)
        try #require(CGImageDestinationFinalize(writer))
        let photo = try #require(ProfilePhoto.make(from: file as Data))
        let source = try #require(CGImageSourceCreateWithData(photo as CFData, nil)), image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == 256 && image.height == 256 && photo.count <= ProfilePhoto.largest)
    }

    @Test func onlyGooglesOwnPicturesAreFetched() async {
        for address in ["http://lh3.googleusercontent.com/a", "https://example.com/a", "https://googleusercontent.com.example.com/a"] {
            #expect(await ProfilePhoto.fetch(URL(string: address)!) == nil)
        }
    }
}
