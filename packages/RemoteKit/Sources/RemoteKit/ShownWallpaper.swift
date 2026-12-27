#if os(macOS)
import CoreGraphics
import CryptoKit
import Foundation
import UniformTypeIdentifiers

// For a wallpaper whose file may not be read or is gone: macOS goes on showing it. While one of the owner's devices has this Mac open, and it is
// being recorded anyway, one picture of the wallpaper's own window is taken. Never at another time, because macOS shows a sign for it.

/// The window that macOS draws the wallpaper in. Nothing else may ever be taken for it.
public struct WallpaperWindow: Sendable, Equatable {
    public let id: CGWindowID, owner: String?, level: Int, frame: CGRect, isOnScreen: Bool
    public init(id: CGWindowID, owner: String?, level: Int, frame: CGRect, isOnScreen: Bool) {
        self.id = id; self.owner = owner; self.level = level; self.frame = frame; self.isOnScreen = isOnScreen
    }

    /// The one that shows the wallpaper of the screen at `screen`. Nil when none fits, and also when several do: then it isn't certain.
    /// It doesn't go by the window's name, which could be another one in another language. The Finder's icons and the widgets are higher.
    public static func certain(among all: [WallpaperWindow], screen: CGRect, desktopLevel: Int = Int(CGWindowLevelForKey(.desktopWindow))) -> CGWindowID? {
        let fitting = all.filter { $0.owner == "com.apple.WindowManager" && $0.level == desktopLevel - 1 && $0.isOnScreen && $0.frame == screen }
        return fitting.count == 1 ? fitting[0].id : nil
    }
}

extension OwnWallpaper {
    /// Which wallpaper it is, whatever the screen. A picture made of one is never shown for another.
    /// But it goes by the file's name, because the file itself may not be read: after another picture was put there under the same name, the old one
    /// is shown until the next session.
    var identity: Data {
        let parts = [path, "\(place)"] + colour.map { "\($0)" }
        return Data(SHA256.hash(data: Data(parts.map { "\($0.utf8.count):\($0)" }.joined().utf8)))
    }
    /// A folder has changing pictures under the same name, so one of them could stand for another.
    var namesOnePicture: Bool { UTType(filenameExtension: (path as NSString).pathExtension)?.conforms(to: .image) ?? false }
}

/// The finished small picture of such a wallpaper, sealed, so that it is there again after a restart. One that can't be read is as good as none.
public final class OwnWallpaperStore: Sendable {
    private struct Record: Codable { let identity: Data, picture: Data }
    private static let bound = Data("tiptop own wallpaper v1".utf8)
    private let file: URL, sealingKey: SymmetricKey

    public init(file: URL, sealingKey: SymmetricKey) { self.file = file; self.sealingKey = sealingKey }

    /// Another one that is saved goes at once.
    func picture(of wallpaper: Data) -> WallpaperFile? {
        guard let sealed = try? Data(contentsOf: file) else { return nil }
        guard let box = try? ChaChaPoly.SealedBox(combined: sealed), let plain = try? ChaChaPoly.open(box, using: sealingKey, authenticating: Self.bound),
              let record = try? plain.decoded(as: Record.self), record.identity == wallpaper, let picture = WallpaperFile(record.picture) else { delete(); return nil }
        return picture
    }
    func save(_ picture: WallpaperFile, of wallpaper: Data) throws {
        let sealed = try ChaChaPoly.seal(JSONEncoder().encode(Record(identity: wallpaper, picture: picture.data)), using: sealingKey, authenticating: Self.bound).combined
        // An older one must not stay when the new one can't be written.
        do {
            try sealed.writePrivately(to: file, whileUnlocked: true)
            // Every time, because each one is a new file. Like the wallpapers of the others, it isn't for a backup.
            var file = file, values = URLResourceValues()
            values.isExcludedFromBackup = true
            try file.setResourceValues(values)
        } catch { delete(); throw error }
    }
    func delete() { try? FileManager.default.removeItem(at: file) }
}
#endif
