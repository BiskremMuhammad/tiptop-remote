#if os(macOS)
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// This Mac's own wallpaper, for its picture on the owner's other devices. It comes from the picture file that macOS names. Only when that can't
// be read, it comes from the wallpaper's own window, see `ShownWallpaper.swift`. The Rust version is `keeper.rs` and `windows/wallpaper.rs`.

/// Goes from one look at the wallpaper to the next, and says when the picture is made again. `Look`: everything that it depends on.
struct WallpaperKeeper<Look: Equatable> {
    /// Looks in a row without a picture, before others are told that there is none.
    static var patience: Int { 3 }
    /// Then one that couldn't be read gets its second and last try. Another program may only have been writing it.
    static var secondTry: Duration { .seconds(3600) }

    private var shown: Look?
    /// No picture came of this one. Reading it again could cost hundreds of megabytes and bring the same.
    private var failed: (look: Look, first: ContinuousClock.Instant, hadSecondTry: Bool)?
    private var failures = 0

    /// `now`: nil when it couldn't be found out. Returns what to show from now on, or nil when that stays the same. The inner nil: none at all.
    mutating func look<Picture>(_ now: Look?, at time: ContinuousClock.Instant, make: (Look) -> Picture?) -> Picture?? {
        if let now, now == shown {
            failures = 0   // only those in a row count
            return nil
        }
        if let now {
            let before = failed?.look == now ? failed : nil
            if before.map({ !$0.hadSecondTry && time - $0.first >= Self.secondTry }) ?? true {
                if let picture = make(now) {
                    (shown, failed, failures) = (now, nil, 0)
                    return .some(picture)
                }
                failed = (now, before?.first ?? time, before != nil)
            }
        }
        failures += 1
        guard failures == Self.patience else { return nil }
        shown = nil
        return .some(nil)
    }

    /// Whether the picture of this one is what others get.
    func shows(_ look: Look?) -> Bool { look != nil && shown == look }
    var hasGivenUp: Bool { failures >= Self.patience }
    /// Something else is shown instead. What couldn't be read is still remembered.
    mutating func hide() { shown = nil }
}
extension WallpaperKeeper: Sendable where Look: Sendable {}

/// Where the wallpaper is and how it lies on the main screen.
public struct OwnWallpaper: Sendable, Equatable {
    public enum Place: Sendable { case fill, fit, stretch, center }
    let path: String
    /// In points, and how many pixels one has.
    let screen: CGSize, scale: CGFloat
    let place: Place
    /// Red, green and blue in sRGB, for what the picture leaves free.
    let colour: [CGFloat]

    public init(path: String, screen: CGSize, scale: CGFloat, place: Place, colour: [CGFloat]) {
        self.path = path; self.screen = screen; self.scale = scale; self.place = place; self.colour = colour
    }

    /// With the file as it was at that moment. When all of it is the same, so is the picture.
    struct Look: Sendable, Equatable { let wallpaper: OwnWallpaper, file: Mark }
    struct Mark: Sendable, Equatable { let inode: UInt64, size: Int64, seconds: Int, nanoseconds: Int }

    static let largest: Int64 = 200 * 1024 * 1024
    /// Of the picture itself. A small file can hold one of 60,000 by 60,000, which takes more memory than a Mac has. Also in `layout.rs`.
    static func isSmallEnough(_ wide: Double, _ tall: Double) -> Bool { wide >= 1 && tall >= 1 && wide * tall <= 100_000_000 }

    // MARK: Which files

    /// macOS asks the person before an app may read the desktop, documents, downloads, cloud folders, other disks or the photo library.
    /// Because of a wallpaper that question must never come up. So nothing outside these folders is even touched.
    static func folder(of path: String, home: String) -> String? {
        // By bytes, as macOS does it: for Swift a slash and an accent after it are one character, and no slash. A zero would end the path early.
        guard !path.utf8.contains(0) else { return nil }
        let parts = path.utf8.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false).dropFirst().map { String(decoding: $0, as: UTF8.self) }
        // "Photos Library.photoslibrary" and the like belong to other apps.
        guard path.hasPrefix("/"), !parts.contains(where: { ["", ".", ".."].contains($0) || $0.lowercased().hasSuffix("library") && $0 != "Library" }) else { return nil }
        return [system, "/Library/Desktop Pictures", "/Users/Shared", home + "/Pictures"].first { path.hasPrefix($0 + "/") }
    }
    /// The system's own, which nobody else can write to.
    private static let system = "/System/Library"

    /// Whether `path` is on a disk that is no server, and on the same one as `other`. Another one, also a USB stick, may be mounted in the
    /// middle of a folder, and macOS could ask about it.
    static func isLocal(_ path: String, onDiskOf other: String) -> Bool {
        var disk = statfs(), its = statfs()
        return statfs(path, &disk) == 0 && disk.f_flags & UInt32(MNT_LOCAL) != 0 && statfs(other, &its) == 0 && disk.f_fsid.val == its.f_fsid.val
    }

    /// Only a real file, and all of it. Everything is found out before it is opened, because opening is what macOS asks about.
    static func open(_ path: String, home: String) -> (file: FileHandle, mark: Mark)? {
        guard let folder = Self.folder(of: path, home: home) else { return nil }
        // macOS links its default wallpaper itself. Everywhere else a link could lead anywhere, also one in the middle of the way.
        let isSystem = folder == system
        var before = stat(), about = stat()
        guard fstatat(AT_FDCWD, path, &before, isSystem ? 0 : AT_SYMLINK_NOFOLLOW_ANY) == 0, before.st_mode & S_IFMT == S_IFREG,
              // Still in a cloud: reading it would download it.
              before.st_flags & UInt32(SF_DATALESS) == 0,
              // With a second name, a hard link, it could be a file from a folder that macOS asks about. The disk is compared with the folder
              // around it, because somebody may have mounted one right there. The system's own files are on two, and nobody else can write there.
              isSystem || before.st_nlink == 1 && isLocal(path, onDiskOf: String(folder[..<folder.lastIndex(of: "/")!])) else { return nil }
        let number = Darwin.open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | (isSystem ? 0 : O_NOFOLLOW_ANY))
        guard number >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: number, closeOnDealloc: true)
        // Still the same one.
        guard fstat(number, &about) == 0, about.st_dev == before.st_dev, about.st_ino == before.st_ino, (1...largest).contains(about.st_size) else { return nil }
        return (file, Mark(inode: about.st_ino, size: about.st_size, seconds: about.st_mtimespec.tv_sec, nanoseconds: about.st_mtimespec.tv_nsec))
    }

    /// Nil when it is nothing that may be read: a folder with changing pictures, a file somewhere else, or none.
    func look(home: String = NSHomeDirectory()) -> Look? {
        Self.open(path, home: home).map { Look(wallpaper: self, file: $0.mark) }
    }

    // MARK: The picture

    /// The formats that people have wallpapers in. Of one that changes with the day, the picture that stands for it.
    private static let formats = [UTType.heic, .heif, .jpeg, .png, .tiff, .gif, .bmp].map(\.identifier)
    /// `kCGImageSourceAllowableTypes`, which came with macOS 27 and is written out here because GitHub's Xcode doesn't have it. Older ones
    /// ignore it.
    private static var only: CFDictionary { ["kCGImageSourceAllowableTypes": formats] as CFDictionary }
    private static let beginnings: [[UInt8]] = [[0xFF, 0xD8, 0xFF], [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A], Array("GIF8".utf8), Array("BM".utf8),
                                                [0x49, 0x49, 0x2A, 0], [0x4D, 0x4D, 0, 0x2A]]   // the last two: TIFF
    private static let kindsOfHEIF = ["heic", "heix", "heim", "heis", "hevc", "hevx", "mif1", "msf1"]

    /// By how the file begins, for those older ones. Most other formats never reach ImageIO this way. Camera RAW files that begin like TIFF,
    /// and AVIF files that begin with "mif1", still do, far enough to be recognised. `drawn` then refuses them before their pixels are decoded.
    static func isKnown(_ bytes: Data) -> Bool {
        let start = Array(bytes.prefix(12))
        if start.count == 12, start[4..<8].elementsEqual("ftyp".utf8) {
            return kindsOfHEIF.contains { start[8...].elementsEqual($0.utf8) }
        }
        return beginnings.contains { start.starts(with: $0) }
    }

    func make(home: String = NSHomeDirectory()) -> WallpaperFile? {
        guard let opened = Self.open(path, home: home), let bytes = try? opened.file.read(upToCount: Int(Self.largest)) else { return nil }
        if path.hasPrefix(Self.system + "/"), path.hasSuffix(".madesktop") {
            // One of Apple's that macOS loads later. The small picture of it is there from the start.
            guard let about = try? PropertyListSerialization.propertyList(from: bytes, format: nil) as? [String: Any], let small = about["thumbnailPath"] as? String,
                  small.hasPrefix(Self.system + "/"), !small.hasSuffix(".madesktop") else { return nil }
            return OwnWallpaper(path: small, screen: screen, scale: scale, place: .fill, colour: colour).make(home: home)
        }
        return drawn(bytes).flatMap { WallpaperFile($0) }
    }

    /// As it lies on the screen, no bigger than what travels.
    func drawn(_ bytes: Data) -> CGImage? {
        guard Self.isKnown(bytes), let source = CGImageSourceCreateWithData(bytes as CFData, Self.only), let format = CGImageSourceGetType(source) as String?, Self.formats.contains(format),
              CGImageSourceGetCount(source) > 0, screen.width >= 1, screen.height >= 1, scale > 0, colour.count == 3 else { return nil }
        let small = min(1, CGFloat(WallpaperFile.longestSide) / max(screen.width, screen.height)), index = CGImageSourceGetPrimaryImageIndex(source)
        let area = CGSize(width: max(1, (screen.width * small).rounded()), height: max(1, (screen.height * small).rounded()))
        guard let about = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              let wide = (about[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue, let tall = (about[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              Self.isSmallEnough(wide, tall) else { return nil }
        // Photos may lie on their side. The decoder turns them.
        let isTurned = (5...8).contains((about[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1)
        let rect = Self.rect(of: isTurned ? CGSize(width: tall, height: wide) : CGSize(width: wide, height: tall), place, in: area, pixel: small / scale)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCache: false,
            kCGImageSourceThumbnailMaxPixelSize: Int(min(max(wide, tall), max(rect.width, rect.height).rounded(.up), 4096)),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary),
              let context = CGContext(data: nil, width: Int(area.width), height: Int(area.height), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(CGColor(srgbRed: colour[0], green: colour[1], blue: colour[2], alpha: 1))
        context.fill(CGRect(origin: .zero, size: area))
        context.interpolationQuality = .high
        context.draw(image, in: rect)
        return context.makeImage()
    }

    /// `pixel`: the side of one of the picture's pixels when it isn't scaled.
    static func rect(of picture: CGSize, _ place: Place, in area: CGSize, pixel: CGFloat) -> CGRect {
        let across = area.width / picture.width, down = area.height / picture.height
        let size: CGSize = switch place {
        case .fill: CGSize(width: picture.width * max(across, down), height: picture.height * max(across, down))
        case .fit: CGSize(width: picture.width * min(across, down), height: picture.height * min(across, down))
        case .stretch: area
        case .center: CGSize(width: picture.width * pixel, height: picture.height * pixel)
        }
        return CGRect(x: (area.width - size.width) / 2, y: (area.height - size.height) / 2, width: size.width, height: size.height)
    }
}

/// "Share my wallpaper": what the owner chose on this Mac. On until they turn it off.
public struct WallpaperSharingSetting {
    struct NotSaved: LocalizedError { var errorDescription: String? { "Couldn’t save this. Try again." } }

    private static let name = "shareWallpaper"
    private let defaults: UserDefaults
    public init(_ defaults: UserDefaults = .standard) { self.defaults = defaults }

    public var isOn: Bool { defaults.object(forKey: Self.name) as? Bool ?? true }

    /// When it can't be saved it stays as it was: otherwise it would look turned off, and be on again after a restart.
    public func set(_ on: Bool) throws {
        let before = defaults.object(forKey: Self.name)
        defaults.set(on, forKey: Self.name)
        // Read again, because a company's rules for a Mac win over what is set here.
        if defaults.synchronize(), isOn == on { return }
        if let before { defaults.set(before, forKey: Self.name) } else { defaults.removeObject(forKey: Self.name) }
        throw NotSaved()
    }
}

/// Keeps what the owner's devices get up to date, while it is on. While it is off nothing is looked at, and they hear that there is none.
/// Turning it off also ends the visits that are going on.
///
/// The file goes first. When it can't be read, a picture of the wallpaper's own window is taken, but only while one of the owner's devices has
/// this Mac open: once each time, and again when something about the wallpaper changes meanwhile.
@MainActor public final class WallpaperSharing {
    /// What the app found out. `sameAsBefore`: nobody can tell right now, for example without a screen. `isDark`: whether macOS is, because
    /// some wallpapers look different then.
    public enum Answer: Sendable { case sameAsBefore, unknown, found(OwnWallpaper, isDark: Bool = false) }
    /// `noWindow`: it wasn't certain which one it is, so nothing was taken.
    public enum Taken: @unchecked Sendable { case picture(CGImage), noWindow, failed }
    /// For the owner of this Mac.
    public enum Hint: Sendable, Equatable { case none, afterOpening, impossible }

    /// Takes the picture of the wallpaper's window, and of nothing else.
    public struct Window {
        let mayTake: @MainActor () -> Bool, take: @MainActor (OwnWallpaper, _ mayGoOn: @MainActor () -> Bool) async -> Taken
        /// `mayTake`: whether macOS allows it already. It must never ask because of a wallpaper. `mayGoOn` is false as soon as the session is over,
        /// and then nothing may be taken any more.
        public init(mayTake: @escaping @MainActor () -> Bool, take: @escaping @MainActor (OwnWallpaper, @MainActor () -> Bool) async -> Taken) { self.mayTake = mayTake; self.take = take }
    }
    /// What a picture was taken of, and in which session. The same one isn't taken twice.
    private struct Occasion: Equatable { let session: UUID, wallpaper: OwnWallpaper, isDark: Bool }

    private let visits: WallpaperVisits, saved: OwnWallpaperStore, pause: Duration, untilSign: Duration, home: String
    private let find: @MainActor () -> Answer, window: Window
    private var going: Task<Void, Never>?, nap: Task<Void, Never>?
    private var session: (id: UUID, began: ContinuousClock.Instant, isOwners: @MainActor () -> Bool)?
    private var taken: Occasion?
    /// The wallpaper that no picture came of.
    private var couldNot: Data?
    /// What is shown when the file can't be read.
    private enum FromWindow: Equatable { case notUsed, nothing, picture(of: Data) }
    private var fromWindow = FromWindow.notUsed
    /// Somebody woke it while it was looking.
    private var isAwake = false
    public private(set) var hint = Hint.none { didSet { if hint != oldValue { hinted?(hint) } } }
    public var hinted: ((Hint) -> Void)?

    /// One look every 30 seconds also sees another space, another screen and a changed file, and costs next to nothing.
    public convenience init(_ visits: WallpaperVisits, saved: OwnWallpaperStore, window: Window, find: @escaping @MainActor () -> Answer) {
        self.init(visits, saved: saved, pause: .seconds(30), untilSign: .seconds(2), home: NSHomeDirectory(), window: window, find: find)
    }
    init(_ visits: WallpaperVisits, saved: OwnWallpaperStore, pause: Duration, untilSign: Duration, home: String, window: Window, find: @escaping @MainActor () -> Answer) {
        self.visits = visits; self.saved = saved; self.pause = pause; self.untilSign = untilSign; self.home = home; self.window = window; self.find = find
        visits.show(nil)
    }
    deinit { going?.cancel(); nap?.cancel() }

    public var isOn = false {
        didSet {
            // Also when it was off already: something may be left from before.
            if !isOn { forget() }
            guard isOn != oldValue else { return }
            // Somebody may have half of it.
            guard isOn else { return visits.endAll() }
            start()
        }
    }

    /// Off, or this Mac left the account: nothing of it stays. While it is on, the next session brings a new one.
    public func forget() {
        stop()
        saved.delete()
        visits.show(nil)
        (taken, couldNot, fromWindow, hint) = (nil, nil, .notUsed, .none)
        if isOn { start() }
    }

    // MARK: While somebody has this Mac open

    /// Its screen is being sent now, so macOS shows its sign already. `isOwners`: whether that device is one of the owner's own. Nothing is taken
    /// for anybody else, such as somebody who helps.
    public func sessionBegan(_ id: UUID, isOwners: @escaping @MainActor () -> Bool) {
        session = (id, .now, isOwners)
        wake()
    }
    /// Before the sending ends.
    public func sessionEnds(_ id: UUID) { if session?.id == id { session = nil } }

    private var mayTake: Bool { session.map { $0.isOwners() } == true && window.mayTake() }

    // MARK: Looking

    private func start() {
        // Whoever asks before the first picture is made waits a little for it.
        visits.prepare()
        going = Task { [weak self, pause] in
            var keeper = WallpaperKeeper<OwnWallpaper.Look>()
            while !Task.isCancelled {
                guard let next = await self?.look(keeper) else { return }
                keeper = next
                guard self?.isAwake == false else { continue }
                let nap = Task { _ = try? await Task.sleep(for: pause) }
                self?.nap = nap
                await nap.value
            }
        }
    }
    private func stop() {
        going?.cancel()
        going = nil
        wake()
    }
    private func wake() { isAwake = true; nap?.cancel() }

    /// Nil when it was turned off meanwhile. That happens on this same thread, so nothing is shown afterwards.
    private func look(_ keeper: WallpaperKeeper<OwnWallpaper.Look>) async -> WallpaperKeeper<OwnWallpaper.Look>? {
        isAwake = false
        let answer = find()
        let found: OwnWallpaper?, isDark: Bool
        switch answer {
        case .sameAsBefore: return keeper
        case .unknown: (found, isDark) = (nil, false)
        case .found(let wallpaper, let dark): (found, isDark) = (wallpaper, dark)
        }
        // Files are read elsewhere, so that a slow disk never holds up the screen.
        var (keeper, news, isFile) = await Task.detached(priority: .utility) { [keeper, home] in
            var keeper = keeper
            let look = found?.look(home: home)
            let news = keeper.look(look, at: .now) { $0.wallpaper.make(home: home) }
            return (keeper, news, keeper.shows(look))
        }.value
        guard !Task.isCancelled else { return nil }

        if isFile {
            if let news { visits.show(news) }
            if fromWindow != .notUsed || news != nil { saved.delete() }
            (fromWindow, hint) = (.notUsed, .none)
            return keeper
        }
        guard let found else {
            if fromWindow != .notUsed { (fromWindow, hint) = (.notUsed, .none); visits.show(nil) } else if let news { visits.show(news) }
            return keeper
        }
        // A file that may be read gets its time: another program may only be writing it.
        if fromWindow == .notUsed, OwnWallpaper.folder(of: found.path, home: home) != nil, !keeper.hasGivenUp { return keeper }
        keeper.hide()
        await lookAtWindow(found, isDark)
        return Task.isCancelled ? nil : keeper
    }

    private func lookAtWindow(_ found: OwnWallpaper, _ isDark: Bool) async {
        let identity = found.identity
        guard found.namesOnePicture else {
            if fromWindow != .nothing { saved.delete(); visits.show(nil) }
            (fromWindow, hint) = (.nothing, .impossible)
            return
        }
        if fromWindow != .picture(of: identity) {
            // Reading it deletes the one of another wallpaper.
            let picture = saved.picture(of: identity)
            if picture != nil || fromWindow != .nothing { visits.show(picture) }
            fromWindow = picture == nil ? .nothing : .picture(of: identity)
        }
        defer {
            if !Task.isCancelled {
                hint = fromWindow == .picture(of: identity) ? .none : couldNot == identity || !window.mayTake() ? .impossible : .afterOpening
            }
        }
        guard let session, mayTake else { return }
        let occasion = Occasion(session: session.id, wallpaper: found, isDark: isDark)
        guard occasion != taken else { return }
        func mayGoOn() -> Bool { !Task.isCancelled && self.session?.id == session.id && mayTake }
        // The sign comes a moment after the sending begins. By then it is there for sure, so it doesn't come and go because of this.
        let left = session.began + untilSign - .now
        if left > .zero { try? await Task.sleep(for: left) }
        guard mayGoOn() else { return }

        // Whoever asks right after this session waits for it.
        let hadNone = fromWindow == .nothing
        if hadNone { visits.prepare() }
        let result = await window.take(found, mayGoOn)
        var picture: WallpaperFile?
        if case .picture(let image) = result { picture = await Task.detached(priority: .utility) { WallpaperFile(image) }.value }
        // Turned off meanwhile: it is thrown away.
        guard !Task.isCancelled else { return }
        // Another wallpaper by now: nobody knows which of the two it shows. The next look is for that one.
        guard case .found(found, isDark) = find() else {
            if hadNone { visits.show(nil) }
            return wake()
        }
        // Without a window nothing was taken, so it is tried again at the next look.
        if case .noWindow = result {} else { taken = occasion }
        guard let picture else {
            if hadNone { visits.show(nil) }
            if mayGoOn() { couldNot = identity }
            return
        }
        couldNot = nil
        // When it can't be saved, it is gone after a restart, and the next session brings it again.
        try? saved.save(picture, of: identity)
        visits.show(picture)
        fromWindow = .picture(of: identity)
    }
}
#endif
