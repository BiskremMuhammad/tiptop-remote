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

    @Test func eachScreenShowsWhatIsKnownAboutItsComputer() {
        let own = Wallpaper.of(kept("a"), .mac, before: nil), pc = Wallpaper.of(kept("b"), .windows, before: nil)
        var shown = ShownWallpapers()
        shown.listed = ["studio", "office", "older", "new"]
        shown.read(["studio": own, "office": pc], ["studio": .mac, "office": .windows, "older": .mac])
        #expect(shown.on("studio", .mac, isWanted: true) == .showing(own))
        #expect(shown.on("office", .windows, isWanted: true) == .showing(pc))
        #expect(shown.on("studio", .mac, isWanted: false) == .showing(.ours))
        #expect(shown.on("office", .windows, isWanted: false) == .off, "Nothing is drawn for a PC")
        #expect(shown.on("older", .mac, isWanted: true) == .showing(.ours))
    }

    /// Its system is known a moment before its picture was read. Our own picture must not light up in between.
    @Test func aListedComputerWaitsUntilItsPictureWasRead() {
        var shown = ShownWallpapers()
        shown.listed = ["studio"]
        #expect(shown.on("studio", .mac, isWanted: true) == .off)
        shown.read([:], ["studio": .mac])
        #expect(shown.on("studio", .mac, isWanted: true) == .showing(.ours))
        #expect(shown.on("studio", nil, isWanted: true) == .off)
    }

    /// "Your devices" in Settings shows this Mac too, which is never on its own list.
    @Test func thisMacIsntDark() {
        var shown = ShownWallpapers()
        shown.listed = ["studio"]
        shown.read([:], ["studio": .mac])
        #expect(shown.on("this Mac", .mac, isWanted: true) == .showing(.ours))
        #expect(shown.on("this PC", .windows, isWanted: true) == .off)
        #expect(shown.on("a phone", nil, isWanted: true) == .off)
    }
}
