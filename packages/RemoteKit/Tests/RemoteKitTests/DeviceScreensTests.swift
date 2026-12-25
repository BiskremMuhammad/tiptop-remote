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
        #expect(abs(new.box.minX - 0.2) < 1e-9 && abs(new.box.width - 0.6) < 1e-9 && abs(new.box.height - 0.4) < 1e-9, "Once it faces you")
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
        abs(one.red - other.red) <= 3 && abs(one.green - other.green) <= 3 && abs(one.blue - other.blue) <= 3 && abs(one.alpha - other.alpha) <= 3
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
        for (one, next) in zip(face.pieces, face.pieces.dropFirst()) { #expect(one.place.maxX == next.place.minX + 26 && one.flat.maxX == next.flat.minX) }
        #expect(face.pieces.reduce(0) { $0 + $1.image.width } == Int((2.4846 * 640).rounded()) + 4 + 11 * 26, "Each lies a little under the next")
        #expect(ScreenFace(wallpaper: green, bar: nil, ratio: .nan, corner: 0, height: 100) == nil)
    }
}
