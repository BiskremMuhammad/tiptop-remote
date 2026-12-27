#if os(macOS)
import CoreGraphics
import CryptoKit
import Foundation
import Testing
@testable import RemoteKit

/// A wallpaper whose file can't be read: which way is taken, when, and what becomes of its picture.
@MainActor @Suite struct ShownWallpaperTests {
    /// A Mac with a wallpaper. Its window shows a picture as wide as `width`.
    @MainActor final class Mac {
        let visits = WallpaperVisits(), file = keyFolder().appending(path: "OwnWallpaper"), key = SymmetricKey(size: .bits256), home: String
        var wallpaper: OwnWallpaper?, isDark = false
        var isAllowed = true, isOwners = true, width = 60, hasWindow = true
        /// Called while a picture is being taken.
        var meanwhile: (() async -> Void)?
        private(set) var taken = 0, asked = 0, looks = 0
        private(set) var sharing: WallpaperSharing!

        init(_ path: String = "/Users/me/Downloads/a.png", home: String = "/Users/me") { self.home = home; wallpaper = Self.wallpaper(path); start() }
        static func wallpaper(_ path: String) -> OwnWallpaper { OwnWallpaper(path: path, screen: CGSize(width: 640, height: 360), scale: 1, place: .fill, colour: [0, 0, 0]) }
        var saved: OwnWallpaperStore { OwnWallpaperStore(file: file, sealingKey: key) }
        var isSaved: Bool { FileManager.default.fileExists(atPath: file.path) }

        /// As after a restart.
        func start() {
            sharing = WallpaperSharing(visits, saved: saved, pause: .milliseconds(10), untilSign: .milliseconds(1), home: home, window: .init(mayTake: { [unowned self] in isAllowed }) { [unowned self] _, mayGoOn in
                asked += 1
                guard hasWindow, mayGoOn() else { return .noWindow }
                taken += 1
                guard let image = try? painted(width, 40) else { return .failed }
                await meanwhile?()
                return .picture(image)
            }) { [unowned self] in
                looks += 1
                return wallpaper.map { .found($0, isDark: isDark) } ?? .unknown
            }
        }
        func open(_ id: UUID = UUID()) -> UUID { sharing.sessionBegan(id) { [unowned self] in isOwners }; return id }
        /// Some more looks at the wallpaper.
        func waits() async throws {
            let end = looks + 5
            try await until { self.looks >= end }
        }
        func until(_ isSo: () -> Bool) async throws {
            let end = ContinuousClock.now + .seconds(45)
            while !isSo() { if .now >= end { Issue.record("It never came to that"); return }; try await Task.sleep(for: .milliseconds(5)) }
        }
        var shownWidth: Int? { visits.shown.flatMap { WallpaperFile.size(of: $0.data)?.width } }
    }

    // MARK: Which window

    @Test func onlyOneCertainWindowCounts() {
        let screen = CGRect(x: 0, y: 0, width: 2560, height: 1440), desktop = -2_147_483_623
        func window(_ id: CGWindowID, _ owner: String? = "com.apple.WindowManager", _ level: Int = -2_147_483_624, _ frame: CGRect = CGRect(x: 0, y: 0, width: 2560, height: 1440), isOnScreen: Bool = true) -> WallpaperWindow {
            WallpaperWindow(id: id, owner: owner, level: level, frame: frame, isOnScreen: isOnScreen)
        }
        // As on a Mac with two screens and several spaces.
        let others = [window(91, "com.apple.finder", -2_147_483_603), window(40, "com.apple.wallpaper.agent", -2_147_483_625, isOnScreen: false), window(4, "", -2_147_483_626), window(5, nil),
                      window(26, frame(-1512, 1512, 982)), window(24, isOnScreen: false), window(155, "com.apple.notificationcenterui", -2_147_483_601), window(7, "com.example.app"), window(8, "com.apple.WindowManager", 0)]
        func certain(_ all: [WallpaperWindow]) -> CGWindowID? { WallpaperWindow.certain(among: all, screen: screen, desktopLevel: desktop) }
        #expect(certain(others + [window(23)]) == 23)
        #expect(certain(others) == nil && certain([]) == nil)
        #expect(certain(others + [window(23), window(22)]) == nil, "Two: nobody knows which")
        func window(_ id: CGWindowID, _ frame: CGRect) -> WallpaperWindow { window(id, "com.apple.WindowManager", -2_147_483_624, frame) }
        func frame(_ x: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect { CGRect(x: x, y: 0, width: width, height: height) }
        #expect(certain([window(23, frame(0, 2560, 1439))]) == nil)
    }

    // MARK: Which way

    @Test func aFileThatMayBeReadGoesFirst() async throws {
        let home = try OwnWallpaperTests().home(), path = home + "/Pictures/a.png"
        try OwnWallpaperTests().picture(400, 200).write(to: URL(filePath: path))
        let mac = Mac(path, home: home)
        _ = mac.open()
        mac.sharing.isOn = true
        try await mac.until { mac.shownWidth == 640 }
        try await mac.waits()
        #expect(mac.asked == 0 && !mac.isSaved && mac.sharing.hint == .none)
        // It goes away, and macOS goes on showing it.
        try FileManager.default.removeItem(atPath: path)
        try await mac.until { mac.shownWidth == 60 }
        #expect(mac.taken == 1 && mac.isSaved)
        // It is there again.
        try OwnWallpaperTests().picture(400, 200).write(to: URL(filePath: path))
        try await mac.until { mac.shownWidth == 640 }
        #expect(!mac.isSaved)
        mac.sharing.isOn = false
    }

    @Test func aPictureIsTakenOnlyWhileTheOwnerHasThisMacOpen() async throws {
        let mac = Mac()
        mac.sharing.isOn = true
        try await mac.until { mac.sharing.hint == .afterOpening }
        try await mac.waits()
        #expect(mac.asked == 0 && mac.visits.shown == nil)

        // Once for each session.
        var id = mac.open()
        try await mac.until { mac.visits.shown != nil }
        try await mac.waits()
        #expect(mac.taken == 1 && mac.sharing.hint == .none && mac.isSaved)
        mac.sharing.sessionEnds(id)
        // It looks different, but nobody is here.
        mac.isDark = true
        try await mac.waits()
        #expect(mac.taken == 1 && mac.visits.shown != nil)
        id = mac.open()
        try await mac.until { mac.taken == 2 }
        // Light or dark, and another screen.
        mac.isDark = false
        try await mac.until { mac.taken == 3 }
        mac.wallpaper = OwnWallpaper(path: "/Users/me/Downloads/a.png", screen: CGSize(width: 800, height: 600), scale: 2, place: .fill, colour: [0, 0, 0])
        try await mac.until { mac.taken == 4 }
        try await mac.waits()
        #expect(mac.taken == 4)
        // One that is over can't end the next one, and the end of the last one counts.
        let next = mac.open()
        mac.sharing.sessionEnds(id)
        try await mac.until { mac.taken == 5 }
        mac.sharing.sessionEnds(next)
        mac.isDark = true
        try await mac.waits()
        #expect(mac.taken == 5)
        mac.sharing.isOn = false
    }

    @Test func nothingIsTakenForSomebodyWhoHelps() async throws {
        let mac = Mac()
        mac.isOwners = false
        mac.sharing.isOn = true
        _ = mac.open()
        try await mac.waits()
        #expect(mac.asked == 0 && mac.visits.shown == nil && !mac.isSaved && mac.sharing.hint == .afterOpening)
        mac.sharing.isOn = false
    }

    @Test func withoutPermissionOrACertainWindowThereIsNone() async throws {
        let mac = Mac()
        mac.isAllowed = false
        mac.sharing.isOn = true
        let id = mac.open()
        try await mac.until { mac.sharing.hint == .impossible }
        #expect(mac.asked == 0)
        // Allowed now, but nobody can tell which window it is. It goes on looking, because nothing was taken.
        (mac.isAllowed, mac.hasWindow) = (true, false)
        try await mac.until { mac.asked >= 2 }
        #expect(mac.taken == 0 && mac.visits.shown == nil && mac.sharing.hint == .impossible)
        mac.hasWindow = true
        try await mac.until { mac.visits.shown != nil }
        #expect(mac.taken == 1 && mac.sharing.hint == .none)
        mac.sharing.sessionEnds(id)
        mac.sharing.isOn = false
    }

    @Test func aFolderOfChangingPicturesHasNone() async throws {
        let mac = Mac("/Users/me/Downloads/Holiday")
        mac.sharing.isOn = true
        _ = mac.open()
        try await mac.until { mac.sharing.hint == .impossible }
        try await mac.waits()
        #expect(mac.asked == 0 && mac.visits.shown == nil)
        mac.sharing.isOn = false
    }

    // MARK: Things that happen meanwhile

    @Test func whatIsTakenWhileItIsTurnedOffIsThrownAway() async throws {
        for signsOut in [false, true] {
            let mac = Mac()
            mac.meanwhile = { [unowned mac] in
                mac.meanwhile = nil
                mac.hasWindow = false
                if signsOut { mac.sharing.forget() } else { mac.sharing.isOn = false }
            }
            mac.sharing.isOn = true
            _ = mac.open()
            try await mac.until { mac.taken == 1 }
            if signsOut { try await mac.waits() } else { try await Task.sleep(for: .milliseconds(150)) }
            #expect(mac.visits.shown == nil && !mac.isSaved)
            mac.sharing.isOn = false
        }
    }

    @Test func aWallpaperThatChangesMeanwhileIsNotMixedUp() async throws {
        let mac = Mac(), other = Mac.wallpaper("/Users/me/Downloads/b.png")
        mac.meanwhile = { [unowned mac] in (mac.meanwhile, mac.wallpaper, mac.width) = (nil, other, 80) }
        mac.sharing.isOn = true
        _ = mac.open()
        try await mac.until { mac.visits.shown != nil }
        #expect(mac.shownWidth == 80 && mac.taken == 2)
        #expect(mac.saved.picture(of: other.identity) != nil)
        mac.sharing.isOn = false
    }

    // MARK: What is saved

    @Test func anotherWallpaperNeverShowsTheOldPicture() async throws {
        let mac = Mac()
        mac.sharing.isOn = true
        let id = mac.open()
        try await mac.until { mac.visits.shown != nil }
        mac.sharing.sessionEnds(id)
        mac.wallpaper = Mac.wallpaper("/Users/me/Downloads/b.png")
        try await mac.until { mac.visits.shown == nil }
        #expect(!mac.isSaved)
        try await mac.until { mac.sharing.hint == .afterOpening }
        // Nor when the first one is back.
        mac.wallpaper = Mac.wallpaper("/Users/me/Downloads/a.png")
        try await mac.waits()
        #expect(mac.visits.shown == nil && mac.taken == 1)
        mac.sharing.isOn = false
    }

    @Test func itIsThereAgainAfterARestartUnlessTheWallpaperIsAnother() async throws {
        for path in ["/Users/me/Downloads/a.png", "/Users/me/Downloads/b.png"] {
            let mac = Mac()
            mac.sharing.isOn = true
            _ = mac.open()
            try await mac.until { mac.visits.shown != nil }
            mac.visits.show(nil)
            mac.wallpaper = Mac.wallpaper(path)
            mac.start()
            mac.sharing.isOn = true
            try await mac.until { mac.sharing.hint != .none || mac.visits.shown != nil }
            let isSame = path.hasSuffix("a.png")
            #expect((mac.visits.shown != nil) == isSame && mac.isSaved == isSame && mac.taken == 1)
            mac.sharing.isOn = false
            #expect(!mac.isSaved && mac.visits.shown == nil)
        }
    }

    /// Also the second one, which takes the place of the first.
    @Test func itStaysOutOfBackups() throws {
        let mac = Mac(), picture = try #require(WallpaperFile(painted(60, 40)))
        for wallpaper in [Data([1]), Data([2])] {
            try mac.saved.save(picture, of: wallpaper)
            #expect(try URL(filePath: mac.file.path).resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        }
    }

    @Test func itIsSealedAndADamagedOneIsAsGoodAsNone() throws {
        let mac = Mac(), wallpaper = Data([1]), picture = try #require(WallpaperFile(painted(60, 40)))
        try mac.saved.save(picture, of: wallpaper)
        #expect(try Data(contentsOf: mac.file).range(of: picture.data.prefix(40)) == nil)
        #expect(mac.saved.picture(of: wallpaper) == picture)
        #expect(OwnWallpaperStore(file: mac.file, sealingKey: SymmetricKey(size: .bits256)).picture(of: wallpaper) == nil && !mac.isSaved)
        try mac.saved.save(picture, of: wallpaper)
        var bytes = try Data(contentsOf: mac.file)
        bytes[bytes.count - 1] ^= 1
        try bytes.write(to: mac.file)
        #expect(mac.saved.picture(of: wallpaper) == nil && !mac.isSaved)
        // Turned off at the start: what is left from before goes.
        try mac.saved.save(picture, of: wallpaper)
        mac.sharing.isOn = false
        #expect(!mac.isSaved)
    }
}
#endif
