import AppKit
import RemoteKit
import ScreenCaptureKit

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
                                   colour: colour.map { [$0.redComponent, $0.greenComponent, $0.blueComponent] } ?? [0, 0, 0]),
                      // Of macOS itself. Tiptop can have another theme.
                      isDark: UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark")
    }
}

extension WallpaperSharing.Window {
    /// Only asks whether recording is allowed, and never for it.
    static let ofThisMac = Self(mayTake: { CGPreflightScreenCaptureAccess() }) { wallpaper, mayGoOn in
        do {
            let content = try await giveUp(after: .seconds(10)) { Listed(content: try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)) }.content
            // The one with the menu bar, as in `ask`.
            let screen = CGDisplayBounds(CGMainDisplayID())
            let all = content.windows.map {
                WallpaperWindow(id: $0.windowID, owner: $0.owningApplication?.bundleIdentifier, level: $0.windowLayer, frame: $0.frame, isOnScreen: $0.isOnScreen)
            }
            guard mayGoOn(), let id = WallpaperWindow.certain(among: all, screen: screen), let window = content.windows.first(where: { $0.windowID == id }) else { return .noWindow }
            let small = min(1, CGFloat(WallpaperFile.longestSide) / max(screen.width, screen.height)), configuration = SCStreamConfiguration()
            configuration.width = max(1, Int((screen.width * small).rounded()))
            configuration.height = max(1, Int((screen.height * small).rounded()))
            configuration.showsCursor = false
            // The wallpaper's own window and nothing that hangs on it.
            if #available(macOS 14.2, *) { configuration.includeChildWindows = false }
            configuration.colorSpaceName = CGColorSpace.sRGB
            let filter = Listed(content: SCContentFilter(desktopIndependentWindow: window)), setup = Listed(content: configuration)
            return .picture(try await giveUp(after: .seconds(10)) {
                try await withCheckedThrowingContinuation { done in
                    SCScreenshotManager.captureImage(contentFilter: filter.content, configuration: setup.content) { image, error in
                        if let image { done.resume(returning: image) } else { done.resume(throwing: error ?? CocoaError(.fileReadUnknown)) }
                    }
                }
            })
        } catch {
            log.info("No picture of the wallpaper: \(error.localizedDescription, privacy: .public)")
            return .failed
        }
    }
    private struct Listed<T>: @unchecked Sendable { let content: T }
}
