import AppKit
import RemoteKit

extension WallpaperSharing {
    /// What macOS says about the wallpaper of the main screen, for the space that is shown there. It only names a file. `OwnWallpaper` decides
    /// whether that may be read.
    static func ask() -> Answer {
        // The first one has the menu bar. `NSScreen.main` is the one with the keyboard.
        guard let screen = NSScreen.screens.first else { return .sameAsBefore }
        guard let file = NSWorkspace.shared.desktopImageURL(for: screen), file.isFileURL else { return .unknown }
        let options = NSWorkspace.shared.desktopImageOptions(for: screen) ?? [:]
        let scaling = (options[.imageScaling] as? NSNumber).flatMap { NSImageScaling(rawValue: $0.uintValue) } ?? .scaleProportionallyUpOrDown
        let place: OwnWallpaper.Place = switch scaling {
        case .scaleAxesIndependently: .stretch
        case .scaleNone: .center
        default: (options[.allowClipping] as? NSNumber)?.boolValue == true ? .fill : .fit
        }
        let colour = (options[.fillColor] as? NSColor)?.usingColorSpace(.sRGB)
        return .found(OwnWallpaper(path: file.path(percentEncoded: false), screen: screen.frame.size, scale: screen.backingScaleFactor, place: place,
                                   colour: colour.map { [$0.redComponent, $0.greenComponent, $0.blueComponent] } ?? [0, 0, 0]))
    }
}
