import CoreVideo
import CryptoKit
import Foundation
import Network
import os
import Testing
@testable import RemoteKit

/// Nobody waits for ever, whatever the other computer does or doesn't do.
@Suite(.timeLimit(.minutes(1))) struct PatienceTests {
    let hostKey = SoftwareKey(), viewerKey = SoftwareKey(), deviceKey = SoftwareKey()

    func viewer(key: (any SigningKey)? = nil, hosts: PeerStore, patience: Duration = .milliseconds(300)) throws -> ViewerAuthenticator {
        ViewerAuthenticator(key: key ?? viewerKey, deviceKey: deviceKey, name: "Pro", hosts: hosts, pin: try temporaryPINs(), wallpapers: nil, timeout: .seconds(30), patience: patience, askPIN: { _, _ in .cancel }, confirmCode: { _, _ in true })
    }
    func trusted() throws -> PeerStore {
        let hosts = try temporaryStore()
        _ = try hosts.trust(key: hostKey.publicKey, name: "Air")
        return hosts
    }
    func isTimedOut(_ error: any Error) -> Bool { if case AuthError.timedOut = error { true } else { false } }
    func channels() async throws -> (viewer: SecureChannel, host: SecureChannel) {
        let (near, far) = try await connectedPair()
        async let v = SecureChannel.connect(over: near)
        async let h = SecureChannel.accept(over: far)
        let (viewer, host) = try await (v, h)
        viewer.allowLargeFrames(); host.allowLargeFrames()
        return (viewer, host)
    }

    // MARK: Opening

    /// It accepts the connection, and then: nothing at all, no proof of who it is, or no answer to the fingerprint.
    @Test(arguments: 0..<3) func aSilentComputerIsGivenUp(after steps: Int) async throws {
        let (near, far) = try await connectedPair(), started = ContinuousClock.now
        let host = Task { [hostKey] in
            guard steps > 0 else { return }
            let channel = try await SecureChannel.accept(over: far)
            guard steps > 1 else { return }
            try await channel.send(.hostAuth, json: HostAuth(name: "Air", key: hostKey.publicKey, signature: hostKey.sign(Proof.host(channel), reason: "")))
            _ = try? await channel.receive()
        }
        // Long enough for a busy computer to get as far as it should.
        let error = await #expect(throws: (any Error).self) { try await viewer(hosts: trusted(), patience: .seconds(3)).authenticate(near, picked: .known(hostKey.publicKey, name: "Air")) }
        #expect(error.map(isTimedOut) == true && ContinuousClock.now - started < .seconds(10), "\(String(describing: error))")
        // It got as far as it should, and was silent only then.
        try await host.value
        far.close()
    }

    @Test func aSilentDeviceIsGivenUp() async throws {
        let (near, far) = try await connectedPair(), started = ContinuousClock.now
        let host = HostAuthenticator(key: hostKey, name: "Air", devices: try temporaryStore(), pin: try temporaryPINs(), timeout: .seconds(30), patience: .milliseconds(300)) { _ in nil }
        let error = await #expect(throws: (any Error).self) { try await host.authenticate(far) }
        #expect(error.map(isTimedOut) == true && ContinuousClock.now - started < .seconds(10))
        near.close()
    }

    /// Face ID may take longer than a computer may.
    @Test func thePersonHasTheirOwnTime() async throws {
        struct Slow: SigningKey {
            let key: SoftwareKey, time: Duration, asked = Counter(), answered = OSAllocatedUnfairLock<ContinuousClock.Instant?>(initialState: nil)
            var publicKey: Data { key.publicKey }
            func sign(_ message: Data, reason: String) async throws -> Data {
                asked.increment()
                try? await Task.sleep(for: time)
                answered.withLock { $0 = .now }
                return try await key.sign(message, reason: reason)
            }
        }
        // On a slow machine the computers themselves may miss the short limit, before the person is asked or after the answer. Only then the long one follows.
        for limit in [Duration.seconds(2), .seconds(15)] {
            let (near, far) = try await connectedPair(), devices = try temporaryStore(), person = Slow(key: viewerKey, time: limit + .seconds(1))
            _ = try devices.trust(key: viewerKey.publicKey, name: "Pro")
            let host = HostAuthenticator(key: hostKey, name: "Air", devices: devices, pin: try temporaryPINs(), timeout: .seconds(30), patience: limit) { _ in nil }
            do {
                async let accepted = host.authenticate(far)
                let (channel, peer) = try await viewer(key: person, hosts: trusted(), patience: limit).authenticate(near, picked: .known(hostKey.publicKey, name: "Air"))
                _ = try await accepted
                #expect(peer.name == "Air")
                channel.close()
                return
            } catch where limit == .seconds(2) && (person.asked.value == 0 || person.answered.withLock { $0.map { .now - $0 >= limit } } == true) {}
        }
    }

    /// Cancel works at once, also while the computer says nothing.
    @Test func callingItOffEndsTheWait() async throws {
        let (near, far) = try await connectedPair(), viewer = try self.viewer(hosts: trusted(), patience: .seconds(30))
        let opening = Task { [hostKey] in try await viewer.authenticate(near, picked: .known(hostKey.publicKey, name: "Air")) }
        try await Task.sleep(for: .milliseconds(200))
        let started = ContinuousClock.now
        opening.cancel()
        await #expect(throws: (any Error).self) { try await opening.value }
        #expect(ContinuousClock.now - started < .seconds(5))
        far.close()
    }

    @Test func closingEndsWhoeverReads() async throws {
        let (near, far) = try await connectedPair()
        let waiting = Task { try await near.receive(exactly: 100) }
        try await Task.sleep(for: .milliseconds(100))
        near.close()
        await #expect(throws: StreamError.self) { try await waiting.value }
        await #expect(throws: StreamError.self) { try await near.receive(exactly: 1) }
        far.close()
    }

    /// What was said right before closing still arrives.
    @Test func theLastWordGetsOut() async throws {
        let (near, far) = try await connectedPair()
        far.send(Data("denied".utf8))
        far.close()
        #expect(try await near.receive(exactly: 6) == Data("denied".utf8))
        near.close()
    }

    /// The connection breaks right after the reason, before anybody read it. Now and then the system itself throws away what it had, and nobody
    /// can prevent that. So this tries a few times: when the app is at fault, it never works.
    @Test func whatArrivedBeforeItBrokeIsStillRead() async throws {
        let listener = try localListener()
        let (incoming, feed) = AsyncStream.makeStream(of: NWConnection.self)
        listener.newConnectionHandler = { $0.start(queue: .global()); feed.yield($0) }
        listener.start(queue: .global())
        defer { listener.cancel() }
        while listener.port?.rawValue ?? 0 == 0 { try await Task.sleep(for: .milliseconds(5)) }
        for tries in 1...5 {
            let near = NetworkStream(localCall(listener.port!))
            try await near.start()
            defer { near.close() }
            let far = try #require(try await within("the connection") { await incoming.first { _ in true } })
            far.send(content: Data("12denied".utf8), completion: .idempotent)
            #expect(try await near.receive(exactly: 2) == Data("12".utf8))
            far.forceCancel()
            try await Task.sleep(for: .milliseconds(300))
            do { #expect(try await near.receive(exactly: 6) == Data("denied".utf8)) } catch where tries < 5 { continue }
            let started = ContinuousClock.now
            await #expect(throws: (any Error).self) { try await near.receive(exactly: 1) }
            #expect(ContinuousClock.now - started < .seconds(5))
            return
        }
    }

    // MARK: The computer that is shown

    @Test func aSilentViewerIsGone() async throws {
        // Not even a first ping.
        let (viewer, host) = try await channels(), started = ContinuousClock.now
        let watching = Task { await host.close(when: Silence(limit: .milliseconds(500)), look: .milliseconds(20)) }
        await #expect(throws: (any Error).self) { try await host.receive() }
        await watching.value
        #expect(ContinuousClock.now - started >= .milliseconds(500))
        viewer.close()
    }

    /// When a viewer is gone that was last heard at these seconds. `asleep`: when this computer didn't look.
    func isGone(within seconds: Int, heard: (Int) -> Int?, asleep: Range<Int> = 0..<0) -> Int? {
        var silence = Silence(now: start)
        return (1...seconds).first { second in !asleep.contains(second) && silence.isTooLong(heard: heard(second).map { start + .seconds($0) }, now: start + .seconds(second)) }
    }

    @Test func onlyASilentViewerIsGone() {
        #expect(isGone(within: 60, heard: { _ in nil }) == 20, "Not even a first ping")
        #expect(isGone(within: 300, heard: { $0 }) == nil, "One that pings stays")
        #expect(isGone(within: 300, heard: { $0 / 19 * 19 }) == nil, "Also on a bad line")
        #expect(isGone(within: 300, heard: { min($0, 100) }) == 120)
        // This computer slept, so the time starts anew. If the viewer is still there, it is heard again.
        #expect(isGone(within: 300, heard: { $0 < 200 ? min($0, 100) : $0 }, asleep: 101..<200) == nil)
        #expect(isGone(within: 300, heard: { min($0, 100) }, asleep: 101..<200) == 220)
    }

    // MARK: The first picture

    let start = ContinuousClock.now
    /// Looks every second, as the app does. Returns when it gave up.
    func gaveUp(within seconds: Int, heard: (Int) -> Int?, piece: (Int) -> Int?, picture: Int? = nil, fails: (Int) -> Bool = { _ in false }, asleep: Range<Int> = 0..<0) -> (at: Int, why: Patience.End)? {
        var patience = Patience(now: start)
        func time(_ second: Int?) -> ContinuousClock.Instant? { second.map { start + .seconds($0) } }
        for second in 1...seconds where !asleep.contains(second) {
            if let why = patience.look(heard: time(heard(second)), piece: time(piece(second)), hasPicture: picture.map { second >= $0 } ?? false, isFailing: fails(second), now: start + .seconds(second)) { return (second, why) }
        }
        return nil
    }

    @Test func noPictureEndsItAfterFifteenSeconds() {
        // Silent, and one that only answers pings.
        for heard in [{ _ in nil }, { $0 }] as [(Int) -> Int?] {
            let end = gaveUp(within: 60, heard: heard, piece: { _ in nil })
            #expect(end?.at == 15 && end?.why == .noPicture)
        }
        // A slow network: pieces come in for 50 seconds, and then no more.
        let slow = gaveUp(within: 100, heard: { min($0, 50) }, piece: { min($0, 50) })
        #expect(slow?.at == 65 && slow?.why == .noPicture)
        #expect(gaveUp(within: 300, heard: { $0 }, piece: { $0 }, picture: 60) == nil)
        let endless = gaveUp(within: 300, heard: { $0 }, piece: { $0 })
        #expect(endless?.at == 120 && endless?.why == .noPicture)
    }

    @Test func picturesThatCantBeShownEndItToo() {
        // The first one comes after 3 seconds. Every one fails, or every other one, so that it looks fine now and then.
        for fails in [{ _ in true }, { $0 % 2 == 0 }] as [(Int) -> Bool] {
            let dark = gaveUp(within: 60, heard: { $0 }, piece: { min($0, 3) }, picture: 3, fails: fails)
            #expect(dark?.at == 18 && dark?.why == .noPicture)
            // The next one takes 20 seconds, and then it works.
            #expect(gaveUp(within: 300, heard: { $0 }, piece: { min($0, 23) }, picture: 3, fails: { $0 < 23 && fails($0) }) == nil)
            // Large ones for ever, and none of them works.
            let endless = gaveUp(within: 300, heard: { $0 }, piece: { $0 }, picture: 3, fails: fails)
            #expect(endless?.at == 120 && endless?.why == .noPicture)
        }
        // It recovers, and a failure much later has its own way back.
        #expect(gaveUp(within: 100, heard: { $0 }, piece: { $0 }, picture: 3, fails: { $0 < 10 || $0 > 60 }) == nil)
    }

    @Test func itAsksAgainOnlyWhenNothingArrives() {
        let whole = WholePicture()
        var asked: [Int] = []
        // The first answer comes in for 10 seconds, and it can't be shown either.
        for second in 1...16 where whole.look(heard: start + .seconds(second), piece: second < 2 ? nil : start + .seconds(min(second, 12)), isStuck: true, now: start + .seconds(second)) == .ask { asked.append(second) }
        // After ten seconds also while something arrives, because that may be anything.
        #expect(asked == [1, 11, 14, 16])
        whole.came()
        #expect(whole.look(heard: start + .seconds(60), piece: nil, isStuck: false, now: start + .seconds(60)) == .wait, "Nothing is missing")
    }

    @Test func whoeverReadsDoesNotAskForTheSameOne() {
        let whole = WholePicture()
        #expect(whole.look(heard: start, piece: nil, isStuck: true, now: start) == .ask)
        #expect(!whole.isNeeded(now: start))
        whole.came()
        #expect(whole.isNeeded(now: start))
    }

    /// The first request goes out at 0. Looks every second, and returns when it asked again and when it gave up.
    func missing(within seconds: Int, heard: (Int) -> Int?, piece: (Int) -> Int? = { _ in nil }, asleep: Range<Int> = 0..<0) -> (asked: [Int], end: Int?) {
        let whole = WholePicture()
        var asked: [Int] = []
        func time(_ second: Int?) -> ContinuousClock.Instant? { second.map { start + .seconds($0) } }
        #expect(whole.isNeeded(now: start))
        for second in 1...seconds where !asleep.contains(second) {
            switch whole.look(heard: time(heard(second)), piece: time(piece(second)), isStuck: false, now: start + .seconds(second)) {
            case .ask: asked.append(second)
            case .giveUp: return (asked, second)
            case .wait: break
            }
        }
        return (asked, nil)
    }

    @Test func aSilentLineCollectsNoRequests() {
        let silent = missing(within: 10, heard: { _ in nil })
        #expect(silent.asked == [] && silent.end == nil)
        #expect(missing(within: 5, heard: { $0 }).asked == [2, 4])
        // Silent for ten seconds, and then it answers again.
        #expect(missing(within: 14, heard: { $0 > 10 ? $0 : 0 }).asked == [11, 13])
    }

    /// The old picture looks live, and somebody would go on typing into it.
    @Test func aWholePictureThatStaysAwayEndsIt() {
        #expect(missing(within: 60, heard: { $0 }).end == 15)
        // Ten silent seconds don't count, nor does a minute of sleep.
        #expect(missing(within: 60, heard: { $0 > 10 ? $0 : 0 }).end == 25)
        #expect(missing(within: 100, heard: { $0 }, asleep: 5..<65).end == 74)
        // One that is still arriving may take longer.
        #expect(missing(within: 60, heard: { $0 }, piece: { min($0, 30) }).end == 45)
    }

    /// Nobody can tell the pieces of a file from those of a picture.
    @Test func aLongFileDoesNotKeepAnOldPicture() {
        let end = missing(within: 300, heard: { $0 }, piece: { $0 })
        #expect(end.asked == Array(stride(from: 10, to: 120, by: 10)) && end.end == 120)
    }

    /// Whole pictures come, and the system can't show any of them.
    @Test func onlyAPictureThatStaysOnTheScreenCounts() {
        let whole = WholePicture()
        /// One comes right before the look at `second`, and fails a moment later.
        func fails(_ second: Int) -> WholePicture.Next {
            whole.came(now: start + .seconds(second))
            let next = whole.look(heard: start + .seconds(second), piece: nil, isStuck: false, now: start + .seconds(second))
            _ = whole.isNeeded(now: start + .milliseconds(second * 1000 + 300))
            return next
        }
        func isFine(_ seconds: ClosedRange<Int>) -> Bool {
            seconds.allSatisfy { whole.look(heard: start + .seconds($0), piece: nil, isStuck: false, now: start + .seconds($0)) == .wait }
        }
        // Ten seconds like that, and then one works. The next failure has its whole time.
        #expect((1...10).allSatisfy { fails($0) != .giveUp })
        whole.came(now: start + .seconds(11))
        #expect(isFine(11...20))
        let end = (21...60).first { fails($0) == .giveUp }
        #expect((34...37).contains(end ?? 0), "\(String(describing: end))")
    }

    /// The other computer gives up on the first one, as one from before did, and the screen is still. The old picture must not stay for ever.
    @Test func aWholePictureThatNeverComesIsAskedForAgain() async throws {
        let (viewer, host) = try await channels(), encoder = try Forgetful(width: 640, height: 360), whole = WholePicture()
        let sender = VideoSender(encoder: encoder, channel: host, window: 3, pause: .milliseconds(20), longPause: .seconds(60), trying: .milliseconds(100))
        sender.repeatsForEach = 0
        sender.submit(VideoTests().picture(640, 360, shade: 90))
        #expect(try await viewer.receive().type == .videoConfig)
        let first = try #require(VideoFrame(payload: try await viewer.receive().payload))
        sender.confirm(first.sequence)
        // Here showing it failed.
        encoder.drops = .max
        let failed = ContinuousClock.now
        #expect(whole.isNeeded(now: failed) && !whole.isNeeded(now: failed), "Once")
        sender.requestKeyframe()
        await until { encoder.calls.value > 1 }
        try await Task.sleep(for: .seconds(1))
        let tried = encoder.calls.value
        try await Task.sleep(for: .milliseconds(500))
        #expect(encoder.calls.value == tried, "It gave up")
        encoder.drops = 0
        #expect(whole.look(heard: failed + .seconds(1), piece: nil, isStuck: false, now: failed + .seconds(1)) == .wait)
        #expect(whole.look(heard: failed + .seconds(2), piece: nil, isStuck: false, now: failed + .seconds(2)) == .ask)
        sender.requestKeyframe()
        #expect(try await within("a picture") { try await viewer.receive() }.type == .videoConfig)
        #expect(VideoFrame(payload: try await viewer.receive().payload)?.isKeyframe == true)
        whole.came()
        #expect(whole.look(heard: failed + .seconds(60), piece: nil, isStuck: false, now: failed + .seconds(60)) == .wait)
        viewer.close(); host.close()
    }

    @Test func noAnswerEndsItAfterTwentySeconds() {
        let gone = gaveUp(within: 100, heard: { min($0, 30) }, piece: { _ in 1 }, picture: 1)
        #expect(gone?.at == 50 && gone?.why == .noAnswer)
        // A still screen sends no picture, only answers.
        #expect(gaveUp(within: 300, heard: { $0 }, piece: { _ in 1 }, picture: 1) == nil)
        // This device slept for a minute. Then the other one has its time again.
        let slept = gaveUp(within: 200, heard: { min($0, 30) }, piece: { _ in 1 }, picture: 1, asleep: 31..<91)
        #expect(slept?.at == 111 && slept?.why == .noAnswer)
    }

    @Test func piecesOfSomethingBigAreNoticed() async throws {
        let (viewer, host) = try await channels()
        #expect(viewer.lastHeard == nil && viewer.lastPiece == nil)
        try host.send(.pong, Data(count: 8))
        #expect(try await viewer.receive().type == .pong)
        #expect(viewer.lastHeard != nil && viewer.lastPiece == nil)
        try host.send(.videoFrame, Data(count: 5000))
        #expect(try await viewer.receive().payload.count == 5000)
        let before = try #require(viewer.lastPiece, "A simple screen makes a small picture")
        let big = Data((0..<500_000).map { UInt8(truncatingIfNeeded: $0 / 7) })
        try host.send(.videoFrame, big)
        #expect(try await viewer.receive().payload == big)
        #expect(viewer.lastPiece! > before)
        viewer.close(); host.close()
    }

    // MARK: A dropped picture

    /// Says nil, or fails, the first few times. That is how the real one drops a picture.
    final class Forgetful: VideoEncoder, @unchecked Sendable {
        struct Busy: Error {}
        let calls = Counter()
        var drops = 0, fails = false
        override func encode(_ image: CVImageBuffer, keyframe: Bool, evenly: Bool, completion: @escaping @Sendable (Output?) -> Void) throws {
            calls.increment()
            guard calls.value <= drops else { return try super.encode(image, keyframe: keyframe, evenly: evenly, completion: completion) }
            if fails { throw Busy() }
            completion(nil)
        }
    }

    @Test(arguments: [(1, false), (5, false), (5, true)]) func theFirstPictureOfAStillScreenComesAgain(drops: Int, fails: Bool) async throws {
        let (viewer, host) = try await channels(), encoder = try Forgetful(width: 640, height: 360)
        (encoder.drops, encoder.fails) = (drops, fails)
        let sender = VideoSender(encoder: encoder, channel: host, window: 3, pause: .milliseconds(20))
        sender.repeatsForEach = 0
        sender.submit(VideoTests().picture(640, 360, shade: 90))
        #expect(try await within("a picture") { try await viewer.receive() }.type == .videoConfig)
        let frame = try #require(VideoFrame(payload: try await viewer.receive().payload))
        #expect(frame.isKeyframe && encoder.calls.value == drops + 1)
        withExtendedLifetime(sender) {}
        viewer.close(); host.close()
    }

    /// Only for a while it tries quickly. Also when each try takes long.
    @Test func itSoonTriesSlowly() async throws {
        let (viewer, host) = try await channels(), encoder = try Forgetful(width: 640, height: 360)
        encoder.drops = .max
        let sender = VideoSender(encoder: encoder, channel: host, window: 3, pause: .milliseconds(100), longPause: .seconds(60), trying: .milliseconds(350))
        sender.submit(VideoTests().picture(640, 360, shade: 90))
        await until { encoder.calls.value > 1 }
        // Time for all twenty. A slow machine only makes it fewer than five.
        try await Task.sleep(for: .seconds(2))
        #expect((2...5).contains(encoder.calls.value))
        withExtendedLifetime(sender) {}
        viewer.close(); host.close()
    }

    /// More losses than it tries quickly, and nothing moves. The viewer would keep an old page.
    @Test func aStillPageGetsThroughAfterManyLosses() async throws {
        let (viewer, host) = try await channels(), encoder = try Forgetful(width: 640, height: 360)
        encoder.drops = 25
        let sender = VideoSender(encoder: encoder, channel: host, window: 3, pause: .milliseconds(5), longPause: .milliseconds(50))
        sender.repeatsForEach = 0
        sender.submit(VideoTests().picture(640, 360, shade: 90))
        #expect(try await within("a picture") { try await viewer.receive() }.type == .videoConfig)
        #expect(try await viewer.receive().type == .videoFrame)
        // It came through, so that was the last try.
        try await Task.sleep(for: .milliseconds(300))
        #expect(encoder.calls.value == 26)
        withExtendedLifetime(sender) {}
        viewer.close(); host.close()
    }

    /// The slow tries end with a newer picture, and with the sender.
    @Test func slowTriesEnd() async throws {
        let (viewer, host) = try await channels(), encoder = try Forgetful(width: 640, height: 360)
        encoder.drops = 25
        var sender: VideoSender? = VideoSender(encoder: encoder, channel: host, window: 3, pause: .milliseconds(5), longPause: .milliseconds(400))
        sender!.repeatsForEach = 0
        sender!.submit(VideoTests().picture(640, 360, shade: 90))
        await until { encoder.calls.value >= 21 }
        // Now it waits to try slowly. The newer one comes in between, and is tried quickly again.
        sender!.submit(VideoTests().picture(640, 360, shade: 120))
        #expect(try await within("a picture") { try await viewer.receive() }.type == .videoConfig)
        #expect(try await viewer.receive().type == .videoFrame)
        try await Task.sleep(for: .milliseconds(900))
        #expect(encoder.calls.value == 26, "Nothing comes of the older one any more")

        encoder.drops = .max
        sender!.submit(VideoTests().picture(640, 360, shade: 60))
        await until { encoder.calls.value >= 26 + 21 }
        sender = nil
        try await Task.sleep(for: .milliseconds(200))
        let before = encoder.calls.value
        try await Task.sleep(for: .milliseconds(1200))
        #expect(encoder.calls.value == before)
        viewer.close(); host.close()
    }

    // MARK: What never answers

    @Test func whatNeverAnswersIsGivenUp() async throws {
        #expect(try await giveUp(after: .seconds(10)) { 7 } == 7)
        await #expect(throws: StreamError.self) { try await giveUp(after: .seconds(10)) { () -> Int in throw StreamError.closed } }
        // It doesn't care about being cancelled either.
        let late = Counter(), go = DispatchSemaphore(value: 0)
        await #expect(throws: AuthError.self) {
            try await giveUp(after: .milliseconds(100), late: { (_: Int) in late.increment() }) {
                await withCheckedContinuation { done in Thread.detachNewThread { _ = go.wait(timeout: .now() + 30); done.resume(returning: 7) } }
            }
        }
        #expect(late.value == 0)
        // Only now it answers. A busy Mac may need long to get to it.
        go.signal()
        let limit = ContinuousClock.now + .seconds(30)
        while late.value == 0, ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(50)) }
        try await Task.sleep(for: .milliseconds(300))
        #expect(late.value == 1, "What came too late is put away, once")
    }

    @Test func onlySoManyTriesAreQuick() async throws {
        let (viewer, host) = try await channels(), encoder = try Forgetful(width: 640, height: 360)
        encoder.drops = .max
        let sender = VideoSender(encoder: encoder, channel: host, window: 3, pause: .milliseconds(2), longPause: .seconds(60), trying: .seconds(40))
        sender.submit(VideoTests().picture(640, 360, shade: 90))
        await until { encoder.calls.value > VideoSender.quickTries }
        try await Task.sleep(for: .milliseconds(500))
        #expect(encoder.calls.value == 1 + VideoSender.quickTries)
        withExtendedLifetime(sender) {}
        viewer.close(); host.close()
    }
}

@Suite struct SlownessTests {
    /// What it says after each look, a second apart.
    func says(_ looks: [(trip: Int?, silence: Int)]) -> [Bool] {
        var slowness = Slowness()
        return looks.map { slowness.look(roundTrip: $0.trip.map { .milliseconds($0) }, silence: .milliseconds($0.silence)) }
    }

    @Test func itComesAndGoesAfterThreeLooks() {
        #expect(says([(250, 0), (250, 0), (200, 0), (10, 0), (10, 0), (10, 0)]) == [false, false, true, true, true, false])
        // One slow answer now and then says nothing, and one quick one doesn't end it.
        #expect(says([(250, 0), (250, 0), (199, 0), (250, 0), (250, 0)]).allSatisfy { !$0 })
        #expect(says([(250, 0), (250, 0), (250, 0), (10, 0), (250, 0), (10, 0), (10, 0)]).last == true)
    }

    @Test func noAnswerIsSlowToo() {
        #expect(says([(nil, 1000), (nil, 2000), (nil, 3000), (nil, 4000), (nil, 5000)]) == [false, false, false, false, true])
        #expect(says([(10, 3000), (10, 4000), (10, 5000)]).last == true)
        #expect(says([(nil, 500), (10, 1000), (10, 1000), (10, 1000)]).allSatisfy { !$0 })
    }
}
