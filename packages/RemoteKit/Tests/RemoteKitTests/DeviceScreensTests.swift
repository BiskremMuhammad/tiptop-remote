import CoreGraphics
import Foundation
import Testing
@testable import RemoteKit

@Suite struct DeviceScreensTests {
    private func read(_ text: String) -> DeviceScreens { DeviceScreens(Data(text.utf8), steps: 2) }

    /// The pictures of today, and those with black screens. One can come before the other.
    @Test func bothKindsOfPicturesAreRead() throws {
        let all = read("""
        {"desktop-old":{"x":0.2,"y":0.3,"w":0.6,"h":0.4},
         "desktop-new":[{"ratio":1.6,"corner":0.1,"bar":"1.60-0.10","points":[[0.1,0.2,0.1,0.6,0.5,0.2,0.5,0.6],[0.2,0.3,0.2,0.7,0.8,0.3,0.8,0.7]]},
                        {"ratio":4,"corner":0,"bar":null,"points":[[0,0,0,1,1,0,1,1],[0,0,0,1,1,0,1,1]]}]}
        """)
        #expect(all.areBlack)
        let old = try #require(all.shapes["desktop-old"]), new = try #require(all.shapes["desktop-new"])
        #expect(old.screens.isEmpty && old.box == CGRect(x: 0.2, y: 0.3, width: 0.6, height: 0.4))
        #expect(new.screens.count == 2 && new.screens[0].bar == "1.60-0.10" && new.screens[1].bar == nil && new.screens[0].pieces == 1)
        let offs: [CGFloat] = [new.box.minX - 0.2, new.box.width - 0.6, new.box.height - 0.4]
        #expect(offs.allSatisfy { abs($0) < 1e-9 }, "Once it faces you")
        #expect(new.screens[0].corners(ofPiece: 0, step: 0) == [CGPoint(x: 0.1, y: 0.2), CGPoint(x: 0.5, y: 0.2), CGPoint(x: 0.5, y: 0.6), CGPoint(x: 0.1, y: 0.6)])
        #expect(!read(#"{"desktop-old":{"x":0.2,"y":0.3,"w":0.6,"h":0.4}}"#).areBlack)
    }

    @Test func aBrokenListIsLeftOut() {
        for text in ["", "[]", #"{"a":[]}"#, #"{"a":{"x":1}}"#, #"{"a":[{"ratio":0,"corner":0,"points":[[0,0,0,1,1,0,1,1],[0,0,0,1,1,0,1,1]]}]}"#,
                     #"{"a":[{"ratio":1,"corner":0,"points":[[0,0,0,1,1,0,1,1]]}]}"#, #"{"a":[{"ratio":1,"corner":0,"points":[[0,0,0,1,1,0],[0,0,0,1,1,0]]}]}"#] {
            #expect(read(text).shapes.isEmpty, "\(text)")
        }
    }

    @Test func cornersLandOnCorners() throws {
        let flat = CGRect(x: -3, y: 5, width: 200, height: 100)
        let seen = [CGPoint(x: 20, y: 40), CGPoint(x: 80, y: 20), CGPoint(x: 82, y: 80), CGPoint(x: 20, y: 60)]
        let way = try #require(Perspective(flat, onto: seen))
        for (from, to) in zip([CGPoint(x: -3, y: 5), CGPoint(x: 197, y: 5), CGPoint(x: 197, y: 105), CGPoint(x: -3, y: 105)], seen) {
            #expect(abs(way(from).x - to.x) < 1e-6 && abs(way(from).y - to.y) < 1e-6)
        }
        // Farther away is smaller, so the middle isn't in the middle.
        #expect(way(CGPoint(x: 97, y: 55)).x < 45)
        #expect(Perspective(flat, onto: [.zero, CGPoint(x: 1, y: 1), CGPoint(x: 2, y: 2), CGPoint(x: 3, y: 3)]) == nil)
        #expect(Perspective(flat, onto: [.zero, CGPoint(x: Double.nan, y: 1), CGPoint(x: 2, y: 2), CGPoint(x: 0, y: 3)]) == nil)
    }

    private struct Colour: Equatable { var red, green, blue, alpha: Int }
    private func image(_ width: Int, _ height: Int, _ paint: (CGContext) -> Void) throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        paint(context)
        return try #require(context.makeImage())
    }
    /// From the top left.
    private func colour(_ image: CGImage, _ x: Int, _ y: Int) throws -> Colour {
        let context = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
        let pixel = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        return Colour(red: Int(pixel[0]), green: Int(pixel[1]), blue: Int(pixel[2]), alpha: Int(pixel[3]))
    }
    private func fill(_ context: CGContext, _ rect: CGRect, _ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) {
        context.setFillColor(CGColor(srgbRed: red, green: green, blue: blue, alpha: 1)); context.fill(rect)
    }
    private func isNear(_ one: Colour, _ other: Colour) -> Bool {
        let offs: [Int] = [one.red - other.red, one.green - other.green, one.blue - other.blue, one.alpha - other.alpha]
        return offs.allSatisfy { abs($0) <= 3 }
    }

    /// Red, green and blue side by side, three times as wide as the screen: only green is left. The bar is at the bottom.
    @Test func theWallpaperFillsTheScreenAndTheBarLiesOverIt() throws {
        let wide = try image(900, 100) {
            fill($0, CGRect(x: 0, y: 0, width: 300, height: 100), 1, 0, 0)
            fill($0, CGRect(x: 300, y: 0, width: 300, height: 100), 0, 1, 0)
            fill($0, CGRect(x: 600, y: 0, width: 300, height: 100), 0, 0, 1)
        }
        let bar = try image(300, 100) { fill($0, CGRect(x: 0, y: 0, width: 300, height: 20), 1, 1, 1) }
        let face = try #require(ScreenFace(wallpaper: wide, bar: bar, ratio: 3, corner: 0.2, height: 100))
        #expect(face.pieces.count == 1 && face.pieces[0].flat == CGRect(x: 0, y: 0, width: 300, height: 100))
        let drawn = face.pieces[0].image, green = Colour(red: 0, green: 240, blue: 0, alpha: 255), white = Colour(red: 240, green: 240, blue: 240, alpha: 255)
        for x in [8, 150, 294] { let seen = try colour(drawn, x, 50); #expect(isNear(seen, green), "\(x)") }
        let bottom = try colour(drawn, 150, 95), above = try colour(drawn, 150, 75)
        #expect(isNear(bottom, white) && isNear(above, green))
        for (x, y) in [(0, 0), (3, 3), (300, 100), (150, 0)] { let seen = try colour(drawn, x, y); #expect(seen.alpha == 0, "The corners are round, and the edge is empty") }
    }

    /// These pass the checks of a picture that arrives. Blown up whole, one would be millions of points high.
    @Test(arguments: [(1, 1280), (1280, 1), (1, 1)]) func aVeryThinWallpaperFillsTheScreenToo(_ width: Int, _ height: Int) throws {
        let green = try image(width, height) { fill($0, CGRect(x: 0, y: 0, width: width, height: height), 0, 1, 0) }
        let face = try #require(ScreenFace(wallpaper: green, bar: nil, ratio: 1.6, corner: 0, height: 640)), drawn = face.pieces[0].image
        for (x, y) in [(3, 3), (512, 320), (1020, 640)] { let seen = try colour(drawn, x, y); #expect(isNear(seen, Colour(red: 0, green: 240, blue: 0, alpha: 255)), "\(x) \(y)") }
    }

    /// Four stripes from top to bottom, twice as high as the screen: the two in the middle are left, and up stays up.
    @Test func aHighWallpaperIsCutAboveAndBelow() throws {
        let high = try image(160, 200) {
            fill($0, CGRect(x: 0, y: 150, width: 160, height: 50), 1, 1, 1)
            fill($0, CGRect(x: 0, y: 100, width: 160, height: 50), 1, 0, 0)
            fill($0, CGRect(x: 0, y: 50, width: 160, height: 50), 0, 0, 1)
        }
        let drawn = try #require(ScreenFace(wallpaper: high, bar: nil, ratio: 1.6, corner: 0, height: 100)).pieces[0].image
        for y in [4, 45] { let seen = try colour(drawn, 80, y); #expect(isNear(seen, Colour(red: 240, green: 0, blue: 0, alpha: 255)), "\(y)") }
        for y in [58, 99] { let seen = try colour(drawn, 80, y); #expect(isNear(seen, Colour(red: 0, green: 0, blue: 240, alpha: 255)), "\(y)") }
    }

    @Test func aScreenThatIsOffHasNoBar() throws {
        let bar = try image(160, 100) { fill($0, CGRect(x: 0, y: 0, width: 160, height: 100), 1, 1, 1) }
        let face = try #require(ScreenFace(wallpaper: nil, bar: bar, ratio: 1.6, corner: 0, height: 100))
        let middle = try colour(face.pieces[0].image, 82, 42), corner = try colour(face.pieces[0].image, 160, 100)
        #expect(isNear(middle, Colour(red: 39, green: 33, blue: 29, alpha: 255)), "Brightest above the middle")
        #expect(corner.red < 27 && corner.red >= 20 && corner.alpha == 255)
    }

    @Test func aBentScreenComesInPiecesWithoutGaps() throws {
        let green = try image(160, 100) { fill($0, CGRect(x: 0, y: 0, width: 160, height: 100), 0, 1, 0) }
        let face = try #require(ScreenFace(wallpaper: green, bar: nil, ratio: 2.4846, corner: 0.03, pieces: 12, height: 640))
        #expect(face.pieces.count == 12)
        for (one, next) in zip(face.pieces, face.pieces.dropFirst()) {
            let under: CGFloat = one.place.maxX - next.place.minX
            #expect(under == 26)
            #expect(one.flat.maxX == next.flat.minX)
        }
        // 1590 wide, 2 empty at each end, and 11 times 26.
        let widths: [Int] = face.pieces.map(\.image.width), all: Int = widths.reduce(0, +), wanted: Int = 1590 + 4 + 286
        #expect(all == wanted, "Each lies a little under the next")
        #expect(ScreenFace(wallpaper: green, bar: nil, ratio: .nan, corner: 0, height: 100) == nil)
    }

    // MARK: What the apps ship

    /// As `DeviceArt.frames` in the apps.
    private static let steps = 16

    /// The shapes that have pictures, and which of their looks have more or fewer than a whole turn. `laptop-slim-sand-07.webp` is step 7 of the look `laptop-slim-sand`.
    private func turns(_ files: Set<String>, _ steps: Int) -> (shapes: Set<String>, faults: [String]) {
        var found: [String: Set<Int>] = [:]
        for file in files where ["desktop-", "laptop-", "tower-"].contains(where: file.hasPrefix) {
            let parts: [Substring] = file.split(separator: ".")[0].split(separator: "-")
            if let step = Int(parts.last ?? "") { found[parts.dropLast().joined(separator: "-"), default: []].insert(step) }
        }
        let shapes: [String] = found.keys.map { $0.split(separator: "-").dropLast().joined(separator: "-") }
        let wrong: [String] = found.keys.sorted().filter { found[$0] != Set(0..<steps) }
        // The small picture of each look, for the list.
        let small = Set(files.filter { $0.hasPrefix("s-") && $0.hasSuffix(".webp") }.map { String($0.dropFirst(2).dropLast(5)) }), turning = Set(found.keys)
        let alone: [String] = turning.subtracting(small).sorted().map { "\($0) has no small picture" } + small.subtracting(turning).sorted().map { "\($0) has only a small picture" }
        return (Set(shapes), wrong.map { "\($0) has no whole turn" } + alone)
    }

    /// Everything that is wrong with a list and the files next to it, in words. Nothing is left out silently, as the app itself does.
    private func faults(_ data: Data, files: Set<String>, steps: Int) throws -> [String] {
        let raw = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any]), read = DeviceScreens(data, steps: steps), turns = turns(files, steps)
        var faults: [String] = turns.faults
        faults += raw.keys.sorted().filter { read.shapes[$0] == nil }.map { "\($0) can't be read" }
        faults += raw.keys.sorted().filter { !turns.shapes.contains($0) }.map { "\($0) has no pictures" }
        // The older pictures have no black screens, and towers weren't on their list.
        guard raw.values.contains(where: { $0 is [Any] }) else { return faults }
        faults += turns.shapes.subtracting(raw.keys).sorted().map { "\($0) isn't on the list" }
        if !files.contains("wall-mac.webp") { faults.append("wall-mac.webp is missing") }
        for (name, shape) in read.shapes.sorted(by: { $0.key < $1.key }) {
            if shape.screens.isEmpty { faults.append("\(name) is still of the older kind") }
            for bar in shape.screens.compactMap(\.bar) {
                let bars: [String] = ["mac", "windows", "windows-dark", "linux"].map { "bar-\($0)-\(bar).webp" }
                faults += bars.filter { !files.contains($0) }.map { "\(name) needs \($0)" }
            }
        }
        return faults
    }

    /// The day the new pictures come, this looks at every one of them. Until then nothing may switch itself on.
    @Test func thePicturesThatShipAreAllThere() throws {
        let folder = URL(filePath: #filePath).appending(path: "../../../../../apps/mac/Resources/Devices").standardized
        let files = Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)), data = try Data(contentsOf: folder.appending(path: "screens.json"))
        let wrong = try faults(data, files: files, steps: Self.steps)
        #expect(wrong.isEmpty, "\(wrong.joined(separator: ", "))")
        #expect(turns(files, Self.steps).shapes.count >= 15)
        #expect(DeviceScreens(data, steps: Self.steps).areBlack == files.contains { $0.hasPrefix("bar-") }, "Black screens and bars come together")
    }

    @Test func aFaultInThePicturesIsFound() throws {
        let a = #""laptop-a":[{"ratio":1.6,"corner":0,"bar":"1.60-0.00","points":[[0,0,0,1,1,0,1,1],[0,0,0,1,1,0,1,1]]}]"#
        let dark = "bar-windows-dark-1.60-0.00.webp", old = #"{"x":0.1,"y":0.1,"w":0.5,"h":0.5}"#
        let all: Set = ["bar-mac-1.60-0.00.webp", "bar-windows-1.60-0.00.webp", dark, "bar-linux-1.60-0.00.webp", "wall-mac.webp", "s-laptop-a-sand.webp", "screens.json",
                        "laptop-a-sand-00.webp", "laptop-a-sand-01.webp"]
        let b: Set = ["laptop-b-sand-00.webp", "laptop-b-sand-01.webp", "s-laptop-b-sand.webp"], late: Set = ["laptop-a-sand-02.webp"]
        func faults(_ text: String, _ files: Set<String>) throws -> [String] { try self.faults(Data("{\(text)}".utf8), files: files, steps: 2) }
        #expect(try faults(a, all) == [])
        #expect(try faults(a, all.subtracting([dark])) == ["laptop-a needs \(dark)"])
        #expect(try faults(a, all.subtracting(["wall-mac.webp"])) == ["wall-mac.webp is missing"])
        #expect(try faults(a, all.union(b)) == ["laptop-b isn't on the list"])
        #expect(try faults(a, all.subtracting(["s-laptop-a-sand.webp"])) == ["laptop-a-sand has no small picture"])
        #expect(try faults(a, all.union(["s-laptop-a-snow.webp"])) == ["laptop-a-snow has only a small picture"])
        #expect(try faults(a, all.union(late)) == ["laptop-a-sand has no whole turn"])
        #expect(try faults(a, all.subtracting(["laptop-a-sand-01.webp"])) == ["laptop-a-sand has no whole turn"])
        #expect(try faults(a + #","laptop-b":[{"ratio":1}]"#, all.union(b)) == ["laptop-b can't be read"])
        #expect(try faults(a + #","laptop-b":"# + old, all.union(b)) == ["laptop-b is still of the older kind"])
        #expect(try faults(a + #","laptop-b":"# + old, all) == ["laptop-b has no pictures", "laptop-b is still of the older kind"])
    }
}
