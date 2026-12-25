import Foundation

/// What is drawn on the screen of a computer: the picture that it sent, or our own, and the bar over it.
/// The same one stays the same, with everything that was drawn from it. Another picture or another bar is another one, and is drawn anew.
public final class Wallpaper: Hashable, Sendable {
    public let id = UUID()
    /// A plain JPEG. Nil: ours.
    public let file: Data?
    /// `mac`, `windows`, `windows-dark` or `linux`: as the pictures of the bars are called.
    public let bar: String

    private init(_ file: Data?, _ bar: String) { self.file = file; self.bar = bar }
    public static let ours = Wallpaper(nil, HostSystem.mac.rawValue)

    /// `before`: the one that this computer had until now. A Start sign that came along isn't drawn.
    public static func of(_ kept: WallpaperStore.Kept, _ system: HostSystem, before: Wallpaper?) -> Wallpaper {
        let bar = system.rawValue + (system == .windows && !kept.hasLightBar ? "-dark" : "")
        if let before, before.file == kept.picture, before.bar == bar { return before }
        return Wallpaper(kept.picture, bar)
    }

    public static func == (one: Wallpaper, other: Wallpaper) -> Bool { one === other }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

public enum OnScreen: Hashable, Sendable {
    /// Only what the picture of the device has there itself.
    case nothing
    case off
    case showing(Wallpaper)
}

/// Which screen shows what.
public struct ShownWallpapers: Sendable {
    /// The computers that may be opened.
    public var listed: Set<String> = []
    /// Of those: the wallpapers, and the systems as they were when these were read, so that both change together.
    private var wallpapers: [String: Wallpaper] = [:], systems: [String: HostSystem] = [:]
    public init() {}

    public mutating func read(_ wallpapers: [String: Wallpaper], _ systems: [String: HostSystem]) { self.wallpapers = wallpapers; self.systems = systems }
    public subscript(_ id: String) -> Wallpaper? { wallpapers[id] }
    public var all: [String: Wallpaper] { wallpapers }

    /// `system`: what is known about it now. This device itself is on no list, and then that is all there is to know.
    /// Without a picture of its own only a Mac has something on its screen, and that is ours.
    public func on(_ id: String, _ system: HostSystem?, isWanted: Bool) -> OnScreen {
        guard let system, let now = listed.contains(id) ? systems[id] : system else { return .off }
        if isWanted, let own = wallpapers[id] { return .showing(own) }
        return now == .mac ? .showing(.ours) : .off
    }
}
