#if os(macOS)
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// This Mac's own wallpaper, for its picture on the owner's other devices. It comes from the picture file that macOS names, never from the
// screen. The Rust version is `keeper.rs` and `windows/wallpaper.rs`.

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

    // MARK: Which files

    /// macOS asks the person before an app may read the desktop, documents, downloads, cloud folders, other disks or the photo library.
    /// Because of a wallpaper that question must never come up. So nothing outside these folders is even touched.
    static func folder(of path: String, home: String) -> String? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
        // "Photos Library.photoslibrary" and the like belong to other apps.
        guard path.hasPrefix("/"), !parts.contains(where: { ["", ".", ".."].contains($0) || $0.lowercased().hasSuffix("library") && $0 != "Library" }) else { return nil }
        return [system, "/Library/Desktop Pictures", "/Users/Shared", home + "/Pictures"].first { path.hasPrefix($0 + "/") }
    }
    /// The system's own, which nobody else can write to.
    private static let system = "/System/Library"

    /// Only a real file on a disk in this Mac, and all of it. Opening one reads nothing of it yet.
    static func open(_ path: String, home: String) -> (file: FileHandle, mark: Mark)? {
        guard let folder = Self.folder(of: path, home: home) else { return nil }
        var disk = statfs(), about = stat()
        // Somebody's home folder may be on a server.
        guard statfs(folder, &disk) == 0, disk.f_flags & UInt32(MNT_LOCAL) != 0 else { return nil }
        // A link could lead anywhere. macOS links its default wallpaper itself.
        let number = Darwin.open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | (folder == system ? 0 : O_NOFOLLOW_ANY))
        guard number >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: number, closeOnDealloc: true)
        guard fstatfs(number, &disk) == 0, disk.f_flags & UInt32(MNT_LOCAL) != 0, fstat(number, &about) == 0, about.st_mode & S_IFMT == S_IFREG,
              // Still in a cloud: reading it would download it.
              about.st_flags & UInt32(SF_DATALESS) == 0, (1...largest).contains(about.st_size) else { return nil }
        return (file, Mark(inode: about.st_ino, size: about.st_size, seconds: about.st_mtimespec.tv_sec, nanoseconds: about.st_mtimespec.tv_nsec))
    }

    /// Nil when it is nothing that may be read: a folder with changing pictures, a file somewhere else, or none.
    func look(home: String = NSHomeDirectory()) -> Look? {
        Self.open(path, home: home).map { Look(wallpaper: self, file: $0.mark) }
    }

    // MARK: The picture

    /// The formats that people have wallpapers in. Of one that changes with the day, the picture that stands for it.
    private static let formats = [UTType.heic, .heif, .jpeg, .png, .tiff, .gif, .bmp].map(\.identifier)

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
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil), let format = CGImageSourceGetType(source) as String?, Self.formats.contains(format),
              CGImageSourceGetCount(source) > 0, screen.width >= 1, screen.height >= 1, scale > 0, colour.count == 3 else { return nil }
        let small = min(1, CGFloat(WallpaperFile.longestSide) / max(screen.width, screen.height)), index = CGImageSourceGetPrimaryImageIndex(source)
        let area = CGSize(width: max(1, (screen.width * small).rounded()), height: max(1, (screen.height * small).rounded()))
        guard let about = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              let wide = (about[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue, let tall = (about[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              wide >= 1, tall >= 1 else { return nil }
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

/// Keeps what the owner's devices get up to date, while it is on. While it is off nothing is looked at, and they hear that there is none.
@MainActor public final class WallpaperSharing {
    /// What the app found out. `sameAsBefore`: nobody can tell right now, for example without a screen.
    public enum Answer: Sendable { case sameAsBefore, unknown, found(OwnWallpaper) }

    private let visits: WallpaperVisits, pause: Duration, home: String
    private let find: @MainActor () -> Answer
    private var going: Task<Void, Never>?

    /// One look every 30 seconds also sees another space, another screen and a changed file, and costs next to nothing.
    public convenience init(_ visits: WallpaperVisits, find: @escaping @MainActor () -> Answer) {
        self.init(visits, pause: .seconds(30), home: NSHomeDirectory(), find: find)
    }
    init(_ visits: WallpaperVisits, pause: Duration, home: String, find: @escaping @MainActor () -> Answer) {
        self.visits = visits; self.pause = pause; self.home = home; self.find = find
        visits.show(nil)
    }
    deinit { going?.cancel() }

    public var isOn = false {
        didSet {
            guard isOn != oldValue else { return }
            going?.cancel()
            going = nil
            guard isOn else { return visits.show(nil) }
            // Whoever asks before the first picture is made waits a little for it.
            visits.prepare()
            going = Task { [visits, pause, home, find] in
                var keeper = WallpaperKeeper<OwnWallpaper.Look>()
                while !Task.isCancelled {
                    let answer = find()
                    let found: OwnWallpaper? = if case .found(let wallpaper) = answer { wallpaper } else { nil }
                    if case .sameAsBefore = answer {} else {
                        // Files are read elsewhere, so that a slow disk never holds up the screen.
                        let (next, news) = await Task.detached(priority: .utility) { [keeper] in
                            var keeper = keeper
                            let news = keeper.look(found?.look(home: home), at: .now) { $0.wallpaper.make(home: home) }
                            return (keeper, news)
                        }.value
                        // Turned off meanwhile. That happens on this same thread, so nothing is shown afterwards.
                        guard !Task.isCancelled else { return }
                        keeper = next
                        if let news { visits.show(news) }
                    }
                    try? await Task.sleep(for: pause)
                }
            }
        }
    }
}
#endif
