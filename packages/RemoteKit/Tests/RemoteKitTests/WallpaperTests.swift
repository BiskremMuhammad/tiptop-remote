import Foundation
@testable import RemoteKit
import Testing

struct WallpaperTests {
    private func kept(_ picture: String, light: Bool = true, sign: Data? = nil) -> WallpaperStore.Kept { .init(picture: Data(picture.utf8), sign: sign, hasLightBar: light) }

    @Test func theBarIsTheOneOfTheComputer() {
        #expect(Wallpaper.of(kept("a"), .windows, before: nil).bar == "windows")
        #expect(Wallpaper.of(kept("a", light: false), .windows, before: nil).bar == "windows-dark")
        // Nobody else has a choice of two.
        #expect(Wallpaper.of(kept("a", light: false), .mac, before: nil).bar == "mac")
        #expect(Wallpaper.of(kept("a", light: false), .linux, before: nil).bar == "linux")
        #expect(Wallpaper.ours.bar == "mac")
        #expect(Wallpaper.ours.file == nil)
    }

    /// What was drawn from the old one is no longer used once this gives another one.
    @Test func itIsDrawnAnewWhenThePictureOrTheBarChanges() {
        let first = Wallpaper.of(kept("a"), .windows, before: nil)
        #expect(Wallpaper.of(kept("a"), .windows, before: first) == first)
        #expect(Wallpaper.of(kept("a", sign: Data([1])), .windows, before: first) == first, "A sign changes nothing")
        let dark = Wallpaper.of(kept("a", light: false), .windows, before: first)
        #expect(dark != first && dark.id != first.id && dark.bar == "windows-dark", "Only the colour of the bar")
        #expect(Wallpaper.of(kept("b"), .windows, before: first) != first)
        #expect(Wallpaper.of(kept("a"), .mac, before: first) != first)
    }
}
