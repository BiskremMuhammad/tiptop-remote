#if os(macOS)
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import RemoteKit

@Suite struct OwnWallpaperTests {
    // MARK: When it is made again, as in keeper.rs

    /// Looks at wallpapers with these names, every 30 seconds. Those with an "x" can't be read.
    func after(_ looks: [String?]) -> (shown: [String?], read: [String]) {
        var keeper = WallpaperKeeper<String>(), shown: [String?] = [], read: [String] = [], time = ContinuousClock.now
        for look in looks {
            if let news = keeper.look(look, at: time, make: { name -> String? in read.append(name); return name.contains("x") ? nil : name }) { shown.append(news) }
            time += .seconds(30)
        }
        return (shown, read)
    }

    @Test func oneThatCannotBeReadIsTriedTwice() {
        // Once in the first hour, once after it, and then never again.
        for (looks, tries) in [(120, 1), (121, 2), (1000, 2)] {
            let (shown, read) = after(Array(repeating: "x", count: looks))
            #expect(shown == [nil] && read == Array(repeating: "x", count: tries), "\(looks)")
        }
        // Something in it changed, so once more, and then it is there.
        let changed = after(["x", "x", "x2", "x2", "a"])
        #expect(changed.shown == [nil, "a"] && changed.read == ["x", "x2", "a"])
        // Not finding out what it is in between changes nothing.
        #expect(after(["x", nil, "x", nil, "x"]).read == ["x"])
    }

    @Test func aPictureIsMadeOnceAndStaysForAWhile() {
        let still = after(Array(repeating: "a", count: 100))
        #expect(still.shown == ["a"] && still.read == ["a"])
        // Twice nothing, whatever the reason: it stays.
        let stays = after(["a", nil, "x", "a", nil, nil, "a"])
        #expect(stays.shown == ["a"] && stays.read == ["a", "x"])
        // Three times: gone, said once. Then the same one is made again.
        let gone = after(["a", nil, "x", nil, nil, "a"])
        #expect(gone.shown == ["a", nil, "a"] && gone.read == ["a", "x", "a"])
    }

    // MARK: Which files

    @Test func onlyPlacesThatNobodyIsAskedAbout() {
        let home = "/Users/me"
        for path in ["/System/Library/CoreServices/DefaultDesktop.heic", "/System/Library/Desktop Pictures/iMac Blue.heic", "/Library/Desktop Pictures/a.jpg",
                     "/Users/Shared/a.png", "/Users/me/Pictures/a.jpg", "/Users/me/Pictures/Trips/a.jpg"] {
            #expect(OwnWallpaper.folder(of: path, home: home) != nil, "\(path)")
        }
        for path in ["/Users/me/Desktop/a.jpg", "/Users/me/Documents/a.jpg", "/Users/me/Downloads/a.jpg", "/Users/me/a.jpg", "/Users/you/Pictures/a.jpg",
                     "/Users/me/Pictures/Photos Library.photoslibrary/originals/a.heic", "/Users/me/Pictures/../Documents/a.jpg", "/Users/me/Pictures/./a.jpg", "/Users/me/Pictures//a.jpg",
                     "/Users/me/Library/Containers/com.example/a.jpg", "/Users/me/Library/Mobile Documents/a.jpg", "/Users/me/Library/CloudStorage/a.jpg",
                     "/Volumes/Server/a.jpg", "/System/Volumes/Data/Users/me/Documents/a.jpg", "/Users/me/Pictures", "/Users/me/Pictures2/a.jpg", "Pictures/a.jpg", ""] {
            #expect(OwnWallpaper.folder(of: path, home: home) == nil, "\(path)")
        }
    }

    /// A home folder without any link on the way, as real ones are.
    func home() throws -> String {
        let folder = keyFolder()
        try FileManager.default.createDirectory(at: folder.appending(path: "Pictures"), withIntermediateDirectories: true)
        let real = try #require(realpath(folder.path, nil))
        defer { free(real) }
        return String(cString: real)
    }
    /// Left half red, right half blue.
    func picture(_ width: Int, _ height: Int, _ type: UTType = .png) throws -> Data {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        for (x, colour) in [(0, CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)), (width / 2, CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))] {
            context.setFillColor(colour)
            context.fill(CGRect(x: x, y: 0, width: width - x, height: height))
        }
        let file = NSMutableData(), writer = try #require(CGImageDestinationCreateWithData(file, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(writer, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(writer))
        return file as Data
    }
    func wallpaper(_ path: String, _ place: OwnWallpaper.Place = .fill, screen: CGSize = CGSize(width: 640, height: 360)) -> OwnWallpaper {
        OwnWallpaper(path: path, screen: screen, scale: 1, place: place, colour: [0, 1, 0])
    }

    @Test func aChangedFileIsNoticedAndLinksAndFoldersAreLeftAlone() throws {
        let home = try home(), path = home + "/Pictures/a.png", file = URL(filePath: path)
        #expect(wallpaper(path).look(home: home) == nil)
        try picture(400, 200).write(to: file)
        let first = try #require(wallpaper(path).look(home: home))
        #expect(wallpaper(path).look(home: home) == first && wallpaper(path, .fit).look(home: home) != first)
        try picture(500, 200).write(to: file)
        #expect(wallpaper(path).look(home: home) != first)
        #expect(wallpaper(path).make(home: home) != nil)

        // Links, also in the middle of the way, could lead to a folder that macOS asks about.
        try FileManager.default.createDirectory(atPath: home + "/Documents", withIntermediateDirectories: true)
        try picture(400, 200).write(to: URL(filePath: home + "/Documents/b.png"))
        try FileManager.default.createSymbolicLink(atPath: home + "/Pictures/b.png", withDestinationPath: home + "/Documents/b.png")
        try FileManager.default.createSymbolicLink(atPath: home + "/Pictures/c", withDestinationPath: home + "/Documents")
        try FileManager.default.createDirectory(atPath: home + "/Pictures/folder", withIntermediateDirectories: true)
        try Data().write(to: URL(filePath: home + "/Pictures/empty.png"))
        for path in ["Pictures/b.png", "Pictures/c/b.png", "Pictures/folder", "Pictures/empty.png", "Documents/b.png"] {
            let one = wallpaper(home + "/" + path)
            #expect(one.look(home: home) == nil && one.make(home: home) == nil, "\(path)")
        }
    }

    // MARK: The picture

    @Test func itLiesAsOnTheScreen() {
        let area = CGSize(width: 1280, height: 720), square = CGSize(width: 1000, height: 1000)
        for (place, rect) in [(OwnWallpaper.Place.fill, CGRect(x: 0, y: -280, width: 1280, height: 1280)), (.fit, CGRect(x: 280, y: 0, width: 720, height: 720)),
                              (.stretch, CGRect(x: 0, y: 0, width: 1280, height: 720)), (.center, CGRect(x: 390, y: 110, width: 500, height: 500))] {
            #expect(OwnWallpaper.rect(of: square, place, in: area, pixel: 0.5) == rect, "\(place)")
        }
    }

    @Test func aFileBecomesThePictureThatTravels() throws {
        // 640 by 320, with 20 rows of the colour above and below.
        let image = try #require(wallpaper("", .fit).drawn(try picture(400, 200)))
        #expect(image.width == 640 && image.height == 360)
        var bytes = [UInt8](repeating: 0, count: 640 * 360 * 4)
        try bytes.withUnsafeMutableBytes { memory in
            let context = try #require(CGContext(data: memory.baseAddress, width: 640, height: 360, bitsPerComponent: 8, bytesPerRow: 640 * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                 bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: 640, height: 360))
        }
        for (x, y, colour) in [(100, 5, [0, 255, 0]), (100, 180, [255, 0, 0]), (500, 180, [0, 0, 255]), (500, 355, [0, 255, 0])] {
            let at = (y * 640 + x) * 4
            #expect(zip(bytes[at..<(at + 3)], colour).allSatisfy { abs(Int($0) - $1) < 24 }, "\(x) \(y) \(bytes[at..<(at + 3)])")
        }
        let large = try #require(wallpaper("", screen: CGSize(width: 2560, height: 1440)).drawn(try picture(3000, 2000, .jpeg)))
        #expect(large.width == 1280 && large.height == 720)
        #expect(wallpaper("").drawn(Data("not a picture".utf8)) == nil && wallpaper("", screen: .zero).drawn(try picture(4, 4)) == nil)
    }

    // MARK: On and off

    @MainActor @Test func whileItIsOffNothingIsLookedAt() async throws {
        let home = try home(), path = home + "/Pictures/a.png", visits = WallpaperVisits(), asked = Counter()
        try picture(400, 200).write(to: URL(filePath: path))
        let wallpaper = wallpaper(path)
        let sharing = WallpaperSharing(visits, pause: .milliseconds(20), home: home) { asked.increment(); return .found(wallpaper) }
        func shows(_ wanted: Bool) async throws {
            for _ in 0..<500 { if (visits.shown != nil) == wanted { return }; try await Task.sleep(for: .milliseconds(10)) }
            Issue.record("It never came to \(wanted)")
        }
        try await Task.sleep(for: .milliseconds(100))
        #expect(asked.value == 0 && visits.shown == nil)
        for _ in 0..<2 {
            sharing.isOn = true
            try await shows(true)
            sharing.isOn = false
            #expect(visits.shown == nil, "At once")
            let before = asked.value
            try await Task.sleep(for: .milliseconds(150))
            #expect(asked.value == before && visits.shown == nil)
        }
        // The file goes away: first it stays, and then there is none.
        sharing.isOn = true
        try await shows(true)
        try FileManager.default.removeItem(atPath: path)
        try await shows(false)
        sharing.isOn = false
    }
}
#endif
