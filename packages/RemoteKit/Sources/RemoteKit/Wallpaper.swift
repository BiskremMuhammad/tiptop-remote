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
