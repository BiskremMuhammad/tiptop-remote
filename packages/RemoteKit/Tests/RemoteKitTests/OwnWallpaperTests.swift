#if os(macOS)
import CoreGraphics
import CryptoKit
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
                     "/Volumes/Server/a.jpg", "/System/Volumes/Data/Users/me/Documents/a.jpg", "/Users/me/Pictures", "/Users/me/Pictures2/a.jpg", "Pictures/a.jpg", "",
                     // An accent right after a slash, and a zero.
                     "/Users/me/Pictures/../\u{301}/../Documents/a.jpg", "/Users/me/Pictures/Photos Library.photoslibrary/\u{301}a/a.heic", "/Users/me/Pictures/..\0/a.jpg"] {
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

        // The same file under a second name, until the first one is gone.
        let second = wallpaper(home + "/Pictures/d.png")
        try FileManager.default.linkItem(atPath: home + "/Documents/b.png", toPath: second.path)
        #expect(second.look(home: home) == nil && second.make(home: home) == nil)
        try FileManager.default.removeItem(atPath: home + "/Documents/b.png")
        #expect(second.look(home: home) != nil && second.make(home: home) != nil)
    }

    @Test func anotherDiskInTheMiddleIsNoticed() throws {
        let home = try home()
        #expect(OwnWallpaper.isLocal(home + "/Pictures", onDiskOf: home))
        // macOS always has one mounted there.
        #expect(!OwnWallpaper.isLocal("/dev/null", onDiskOf: "/"))
        #expect(!OwnWallpaper.isLocal(home + "/nothing", onDiskOf: home))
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
        #expect(wallpaper("").drawn(Data("not a picture".utf8)) == nil)
        let tiny = try picture(4, 4)
        #expect(wallpaper("", screen: .zero).drawn(tiny) == nil)
    }

    /// Black, with one bit for each point, so that even a huge one is a small file.
    func huge(_ width: Int, _ height: Int) throws -> Data {
        let row = (width + 7) / 8, points = try #require(CGDataProvider(data: Data(count: row * height) as CFData))
        let image = try #require(CGImage(width: width, height: height, bitsPerComponent: 1, bitsPerPixel: 1, bytesPerRow: row, space: CGColorSpaceCreateDeviceGray(),
                                         bitmapInfo: [], provider: points, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let file = NSMutableData(), writer = try #require(CGImageDestinationCreateWithData(file, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(writer, image, nil)
        #expect(CGImageDestinationFinalize(writer))
        return file as Data
    }

    @Test func aHugePictureInASmallFileIsNotOpened() throws {
        #expect(OwnWallpaper.isSmallEnough(10_000, 10_000) && !OwnWallpaper.isSmallEnough(10_001, 10_000) && !OwnWallpaper.isSmallEnough(60_000, 60_000) && !OwnWallpaper.isSmallEnough(0, 10))
        let large = try huge(10_001, 10_000)
        #expect(large.count < 1_000_000 && wallpaper("").drawn(large) == nil)
        #expect(try wallpaper("").drawn(huge(2000, 1000)) != nil)
    }

    @Test func otherFormatsNeverReachTheirReaders() throws {
        for type in [UTType.png, .jpeg, .tiff, .gif, .bmp] {
            let file = try picture(64, 64, type)
            #expect(OwnWallpaper.isKnown(file) && wallpaper("").drawn(file) != nil, "\(type)")
        }
        // As Apple's own begin. Not every Mac at GitHub can write one.
        #expect(OwnWallpaper.isKnown(Data("\0\0\0$ftypheic\0\0\0\0".utf8)))
        for start in ["%PDF-1.7 and more", "<svg xmlns=\"x\">", "RIFF1234WEBPVP8 ", "8BPS and more..", "1234ftypavif1234", "1234ftypqt  1234", "\u{1}2", ""] {
            #expect(!OwnWallpaper.isKnown(Data(start.utf8)), "\(start)")
        }
        // ImageIO can read this one, and it isn't on the list.
        let other = try picture(64, 64, .ico)
        #expect(!OwnWallpaper.isKnown(other) && wallpaper("").drawn(other) == nil)
    }

    // MARK: On and off

    @Test func theSwitchGoesBackWhenItCannotBeSaved() throws {
        let defaults = try #require(Volatile(suiteName: "tiptop-tests-\(UUID().uuidString)")), setting = WallpaperSharingSetting(defaults)
        #expect(setting.isOn, "Until somebody turns it off")
        defaults.saves = false
        #expect(throws: WallpaperSharingSetting.NotSaved.self) { try setting.set(false) }
        #expect(setting.isOn && defaults.object(forKey: "shareWallpaper") == nil)
        defaults.saves = true
        try setting.set(false)
        #expect(!setting.isOn && !WallpaperSharingSetting(defaults).isOn)
        defaults.saves = false
        #expect(throws: WallpaperSharingSetting.NotSaved.self) { try setting.set(true) }
        #expect(!setting.isOn)
        // A company's rules say no.
        (defaults.saves, defaults.isManaged) = (true, true)
        #expect(throws: WallpaperSharingSetting.NotSaved.self) { try setting.set(true) }
        #expect(!setting.isOn)
        defaults.isManaged = false
        try setting.set(true)
        #expect(setting.isOn)
    }

    func saved(_ key: SymmetricKey = SymmetricKey(size: .bits256)) -> OwnWallpaperStore { OwnWallpaperStore(file: keyFolder().appending(path: "OwnWallpaper"), sealingKey: key) }

    @MainActor @Test func whileItIsOffNothingIsLookedAt() async throws {
        let home = try home(), path = home + "/Pictures/a.png", visits = WallpaperVisits(), asked = Counter()
        try picture(400, 200).write(to: URL(filePath: path))
        let wallpaper = wallpaper(path)
        let sharing = WallpaperSharing(visits, saved: saved(), pause: .milliseconds(20), untilSign: .zero, home: home, window: .init(mayTake: { false }) { _, _ in .failed }) { asked.increment(); return .found(wallpaper) }
        func shows(_ wanted: Bool) async throws {
            let end = ContinuousClock.now + .seconds(45)
            while .now < end { if (visits.shown != nil) == wanted { return }; try await Task.sleep(for: .milliseconds(10)) }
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
