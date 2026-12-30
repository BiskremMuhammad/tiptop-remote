import CoreGraphics
import Foundation
import Testing
import os
@testable import RemoteKit

/// The small pictures of the displays, on both sides.
@Suite(.timeLimit(.minutes(1))) struct PreviewTests {
    /// #expect can't look at something that changes what it is asked.
    private func same<T: Equatable>(_ one: T, _ other: T, _ place: SourceLocation = #_sourceLocation) { #expect(one == other, sourceLocation: place) }
    private func id(_ number: UInt32) -> DisplayID { DisplayID(number)! }

    /// Dots of any colour are the hardest to make small.
    private static func image(_ width: Int, _ height: Int, noisy: Bool = false) -> CGImage {
        var random = SystemRandomNumberGenerator()
        var pixels = (0..<width * height).map { place in noisy ? UInt32.random(in: 0...0xFF_FFFF, using: &random) : UInt32(place % width * 255 / width) }
        return pixels.withUnsafeMutableBytes {
            CGContext(data: $0.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!.makeImage()!
        }
    }

    // MARK: Asking

    @Test func oneAfterTheOther() {
        var asking = AskedPreviews()
        same(asking.next(at: 0), .wait(until: nil))
        asking.open([id(2), id(3)])
        same(asking.next(at: 0), .ask(id(2)))
        same(asking.next(at: 0.1), .wait(until: 5))
        // One that nobody asked for.
        same(asking.answered(id(3)), nil)
        let round = asking.answered(id(2))
        #expect(round == 1)
        // While it is read, nothing more is asked for.
        same(asking.next(at: 1), .wait(until: nil))
        same(asking.read(1), true)
        same(asking.next(at: 0.1), .wait(until: 0.25))
        same(asking.next(at: 0.25), .ask(id(3)))
        _ = asking.answered(id(3)); _ = asking.read(1)
        // Each of them only once.
        same(asking.next(at: 100), .wait(until: nil))
        same(asking.answered(id(3)), nil)
    }

    @Test func theSameOneOnlyEveryTwoSeconds() {
        var asking = AskedPreviews()
        asking.open([id(2)])
        same(asking.next(at: 0), .ask(id(2)))
        asking.close()
        same(asking.next(at: 0.1), .wait(until: nil))
        asking.open([id(2), id(3)])
        // The other one may be asked for sooner.
        same(asking.next(at: 0.3), .ask(id(3)))
        _ = asking.answered(id(3)); _ = asking.read(2)
        same(asking.next(at: 0.6), .wait(until: 2))
        same(asking.next(at: 2), .ask(id(2)))
    }

    @Test func aPictureFromBeforeDoesNotCount() {
        var asking = AskedPreviews()
        asking.open([id(2)])
        _ = asking.next(at: 0)
        let before = asking.answered(id(2))!
        asking.close()
        same(asking.read(before), false)
        _ = asking.next(at: 0)
        asking.open([id(2)])
        same(asking.next(at: 3), .ask(id(2)))
        let now = asking.answered(id(2))!
        same(asking.read(before), false); same(asking.read(now), true)
    }

    @Test func withoutAnAnswerItAsksNoMoreUntilItIsOpenedAgain() {
        var asking = AskedPreviews()
        asking.open([id(2), id(3)])
        _ = asking.next(at: 0)
        same(asking.next(at: 4.9), .wait(until: 5))
        same(asking.next(at: 5), .wait(until: nil))
        same(asking.answered(id(2)), nil)
        asking.listed([id(3)], all: [id(1), id(3)])
        same(asking.next(at: 60), .wait(until: nil))
        asking.close(); asking.open([id(3)])
        same(asking.next(at: 61), .ask(id(3)))
    }

    @Test func anotherListAsksAgain() {
        var asking = AskedPreviews()
        asking.listed([id(2)], all: [id(1), id(2)])
        same(asking.next(at: 0), .wait(until: nil))
        asking.open([id(2)])
        same(asking.next(at: 0), .ask(id(2)))
        // That one is gone, so nobody will answer.
        asking.listed([id(3)], all: [id(1), id(3)])
        same(asking.next(at: 1), .ask(id(3)))
        // This one is still on the list, so its answer comes first.
        asking.listed([id(3), id(4)], all: [id(1), id(3), id(4)])
        same(asking.next(at: 3.5), .wait(until: 6))
    }

    // MARK: Making

    @Test func allSessionsTogetherKeepToTheLimits() {
        var turns = PreviewTurns()
        same(turns.take("a", at: 0), .go)
        same(turns.take("b", at: 1), .busy)
        turns.done()
        same(turns.take("b", at: 0.1), .wait(until: 0.25))
        same(turns.take("a", at: 0.3), .wait(until: 2))
        same(turns.take("b", at: 0.3), .go)
        turns.done()
        same(turns.take("a", at: 2), .go)
    }

    @Test(arguments: [8_192, 16_384, 32_768]) func theyFitWhatTheLineTakes(most: Int) throws {
        for (image, longest) in [(Self.image(2560, 1440), 480), (Self.image(600, 1600), 480), (Self.image(300, 200), 300), (Self.image(1600, 1000, noisy: true), nil)] {
            let file = try #require(Preview.made(of: image, atMost: most)), size = try #require(Preview.size(of: file))
            #expect(file.count <= most)
            if let longest { #expect(max(size.width, size.height) == longest) }
            #expect(abs(Double(size.width) / Double(size.height) - Double(image.width) / Double(image.height)) < 0.03)
            let read = try #require(Preview.read(Preview(id: id(7), picture: file).payload)?.image)
            #expect(read.width == size.width && read.height == size.height)
        }
        #expect(Preview.made(of: Self.image(1600, 1000, noisy: true), atMost: 500) == nil)
    }

    @Test func whatBreaksTheRulesIsNone() throws {
        let good = try #require(Preview.made(of: Self.image(480, 300), atMost: 32_768))
        // A wallpaper may be as big as this. A small picture may not.
        let wallpaper = try #require(WallpaperFile(Self.image(800, 500))).data
        for bad in [Data(), good.dropLast(), good + [0], Data(good.dropFirst()), wallpaper, Data("no picture".utf8)] {
            let payload = withUnsafeBytes(of: UInt32(7).bigEndian) { Data($0) } + bad
            #expect(Preview.id(in: payload) == id(7))
            #expect(Preview.read(payload)?.image == nil)
        }
    }

    // MARK: Together

    private func pair() async throws -> (viewer: SecureChannel, host: SecureChannel) {
        let (near, far) = try await connectedPair()
        async let v = SecureChannel.connect(over: near)
        async let h = SecureChannel.accept(over: far)
        let (viewer, host) = try await (v, h)
        viewer.allowLargeFrames(); host.allowLargeFrames()
        return (viewer, host)
    }
    private func answer(_ viewer: SecureChannel) async throws -> Preview {
        while true { let m = try await viewer.receive(); if m.type == .preview { return try #require(Preview.read(m.payload)) } }
    }

    @Test func aViewerGetsOneOfEach() async throws {
        let (viewer, host) = try await pair()
        // Not while somebody waits for it: these dots take long.
        let picture = Self.image(1600, 1000)
        let painted = OSAllocatedUnfairLock(initialState: [String]())
        // The app gives up after a second. A busy test machine may need longer.
        let maker = PreviewMaker(late: 30) { key in
            painted.withLock { $0.append(key) }
            return key == "asleep" ? nil : picture
        }
        let video = VideoSender(encoder: try VideoEncoder(width: 640, height: 360), channel: host)
        let changing = OSAllocatedUnfairLock(initialState: true)
        let small = PreviewAnswers(maker: maker, video: video, channel: host) { id in ([2: "two", 3: "asleep", 4: "four"][id.number], changing.withLock { $0 }) }
        // Of two wishes that wait, the last one counts, and both wait for the other display.
        small.wish(id(3)); small.wish(id(2))
        try await Task.sleep(for: .milliseconds(200))
        #expect(painted.withLock { $0 } == [])
        changing.withLock { $0 = false }
        let first = try await answer(viewer)
        #expect(first.id == id(2) && first.image?.width == 480)
        small.wish(id(3))
        #expect(try await answer(viewer) == Preview(id: id(3), picture: nil))
        // It is gone, so nobody is asked for a picture.
        small.wish(id(9))
        #expect(try await answer(viewer) == Preview(id: id(9), picture: nil))
        #expect(painted.withLock { $0 } == ["two", "asleep"])
        small.stop(); small.wish(id(4))
        try await Task.sleep(for: .milliseconds(400))
        #expect(painted.withLock { $0.count } == 2)
        viewer.close()
    }

    /// The way it goes in the app: the question comes through the same `receive` as everything else, and the click after it still counts.
    @Test func aQuestionOverTheLineIsAnswered() async throws {
        let (viewer, host) = try await pair()
        let picture = Self.image(320, 200)
        let video = VideoSender(encoder: try VideoEncoder(width: 640, height: 360), channel: host)
        let small = PreviewAnswers(maker: PreviewMaker(late: 30) { _ in picture }, video: video, channel: host) { _ in ("two", false) }
        try viewer.send(.previewRequest, json: PreviewRequest(id: id(2)))
        try viewer.send(.button, Data("click".utf8))
        let question = try await host.receive()
        #expect(question.type == .previewRequest)
        small.wish(try #require(PreviewRequest.read(question.payload)).id)
        #expect(try await host.receive().type == .button)
        let picked = try await answer(viewer)
        #expect(picked.id == id(2) && picked.image?.width == 320)
        small.stop(); viewer.close()
    }

    /// Another viewer has its turn, then this one waits for the two seconds, then the other one again. Together that is longer than a picture may hang.
    @Test func waitingForOthersTwiceIsNotHanging() async throws {
        let (viewer, host) = try await pair()
        let picture = Self.image(320, 200)
        let painted = OSAllocatedUnfairLock(initialState: [String]())
        let maker = PreviewMaker(late: 30) { key in
            let isFirst = painted.withLock { $0.append(key); return $0.count == 1 }
            if key == "other" { try? await Task.sleep(for: .seconds(2.8)) } else if isFirst { try? await Task.sleep(for: .seconds(0.5)) }
            return picture
        }
        let video = VideoSender(encoder: try VideoEncoder(width: 640, height: 360), channel: host)
        let small = PreviewAnswers(maker: maker, video: video, channel: host) { _ in ("same", false) }
        async let first = maker.make("same", atMost: 32_768)
        while painted.withLock({ $0.isEmpty }) { try await Task.sleep(for: .milliseconds(5)) }
        small.wish(id(2))
        _ = await first
        try await Task.sleep(for: .milliseconds(600))
        async let other = maker.make("other", atMost: 32_768)
        #expect(try await answer(viewer).picture != nil)
        _ = await other
        #expect(painted.withLock { $0 } == ["same", "other", "same"])
        small.stop(); viewer.close()
    }

    /// A part of the system that never answers.
    @Test func oneThatHangsIsNone() async throws {
        let (viewer, host) = try await pair()
        let maker = PreviewMaker { _ in try? await Task.sleep(for: .seconds(300)); return nil }
        let video = VideoSender(encoder: try VideoEncoder(width: 640, height: 360), channel: host)
        let small = PreviewAnswers(maker: maker, video: video, channel: host) { id in ("\(id.number)", false) }
        for number in [UInt32(2), 3] {
            small.wish(id(number))
            #expect(try await answer(viewer) == Preview(id: id(number), picture: nil))
        }
        small.stop(); viewer.close()
    }
}
