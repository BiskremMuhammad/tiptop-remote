import CoreVideo
import Foundation
import Testing
@testable import RemoteKit

/// The real decisions on a pretend line, in pretend time.
struct LineFitTests {
    /// 60 pictures a second, each as big as the rate allows, over a line with a queue in front of it.
    struct Line {
        var fit: LineFit
        var roundTrip: Double
        var bits: Double
        var now = 0.0
        private var free = 0.0, number: UInt32 = 0, coming: [(at: Double, number: UInt32)] = []
        private(set) var longest = 0.0
        /// How long the viewer needs for each, however small.
        var viewer = 0.0

        init(_ fit: LineFit, roundTrip: Double, bits: Double) { self.fit = fit; self.roundTrip = roundTrip; self.bits = bits }

        /// `stall`: how much longer everything takes that is sent at this moment.
        /// `size`: of each picture, if not as big as the rate allows.
        mutating func run(_ seconds: Double, size: Int? = nil, stall: (Double) -> Double = { _ in 0 }) {
            let end = now + seconds
            longest = 0
            while now < end {
                while let next = coming.first, next.at <= now { coming.removeFirst(); fit.confirmed(next.number, at: next.at) }
                if coming.count < fit.pictures {
                    number += 1
                    let bytes = size ?? fit.bitsPerSecond / 8 / 60
                    free = max(free, now) + Double(bytes * 8) / bits
                    let at = max(free + roundTrip + stall(now), coming.last?.at ?? 0) + viewer
                    fit.sent(number, bytes: bytes, at: now)
                    coming.append((at, number))
                    longest = max(longest, at - now)
                }
                now += 1.0 / 60
            }
        }
    }

    @Test(arguments: [0.002, 0.01, 0.016]) func atHomeNothingChanges(roundTrip: Double) {
        var line = Line(LineFit(mostPictures: 6), roundTrip: roundTrip, bits: 300e6)
        for _ in 0..<200 {
            line.run(0.1)
            #expect(line.fit.pictures == 3 && line.fit.bitsPerSecond == LineFit.highestRate && line.fit.repeatBits == LineFit.highestRate && line.fit.mostRepeats == 90)
        }
    }

    /// Wi-Fi stops for a tenth of a second now and then.
    @Test func aHiccupAtHomeChangesNothing() {
        var line = Line(LineFit(mostPictures: 6), roundTrip: 0.005, bits: 300e6)
        line.run(60) { $0.truncatingRemainder(dividingBy: 2) < 0.02 ? 0.1 : 0 }
        #expect(line.fit.bitsPerSecond == LineFit.highestRate)
    }

    /// Or the computer is so busy that two rounds in a row are late.
    @Test func aBusyComputerAtHomeChangesNothing() {
        var line = Line(LineFit(mostPictures: 6, roundTrip: 0.004), roundTrip: 0.005, bits: 300e6)
        line.run(60) { $0.truncatingRemainder(dividingBy: 1) < 0.09 ? 0.06 : 0 }
        #expect(line.fit.bitsPerSecond == LineFit.highestRate)
    }

    @Test func aLongCleanLineGetsMoreOnTheWay() {
        var line = Line(LineFit(mostPictures: 6), roundTrip: 0.08, bits: 50e6)
        line.run(5)
        #expect(line.fit.pictures == 6 && line.fit.bitsPerSecond == LineFit.highestRate)
        var far = Line(LineFit(), roundTrip: 0.3, bits: 50e6)
        far.run(5)
        #expect(far.fit.pictures == 6, "never more than PROTOCOL.md promises")
    }

    /// Losses would make a fourth picture wait, and a clean direct line doesn't need it. On a relay it helps.
    @Test func atThirtyMillisecondsOnlyARelayGetsMoreThanThree() {
        var direct = Line(LineFit(), roundTrip: 0.03, bits: 300e6), relay = Line(LineFit(mostBits: 16_000_000), roundTrip: 0.03, bits: 50e6)
        direct.run(5); relay.run(5)
        #expect(direct.fit.pictures == 3 && relay.fit.pictures > 3, "\(direct.fit.pictures) and \(relay.fit.pictures)")
    }

    @Test func aNarrowLineGetsSmallerPicturesAtOnceAndBiggerOnesSlowly() {
        var line = Line(LineFit(mostPictures: 6, mostBits: 16_000_000), roundTrip: 0.08, bits: 50e6)
        line.run(5)
        #expect(line.fit.bitsPerSecond == 16_000_000)
        line.bits = 5e6
        line.run(1)
        #expect(line.fit.bitsPerSecond <= 9_000_000)
        line.run(2)
        #expect(line.fit.bitsPerSecond <= 8_000_000)
        // It then stays a little above what the line carries. That costs some pictures a second. What must not happen is a growing delay.
        for _ in 0..<10 {
            line.run(3)
            #expect(line.longest < 0.2 && line.fit.bitsPerSecond < 10_000_000)
        }
        line.bits = 50e6
        line.run(2)
        #expect(line.fit.bitsPerSecond < 16_000_000)
        line.run(28)
        #expect(line.fit.bitsPerSecond == 16_000_000)
    }

    /// Full from the first picture on, so it is never seen empty. Only the handshake knows how quick it can be.
    @Test func aLineThatIsNarrowFromTheStart() {
        var line = Line(LineFit(mostPictures: 6, mostBits: 16_000_000, roundTrip: 0.04), roundTrip: 0.04, bits: 5e6)
        line.run(4)
        #expect(line.fit.bitsPerSecond < 7_000_000)
        line.run(5)
        #expect(line.longest < 0.25)
    }

    @Test func theSizeSettlesInsteadOfSwinging() {
        var line = Line(LineFit(mostPictures: 6, mostBits: 16_000_000), roundTrip: 0.04, bits: 8e6)
        line.run(20)
        var rates: [Int] = []
        for _ in 0..<400 { line.run(0.1); rates.append(line.fit.bitsPerSecond) }
        // It touches the limit now and then to notice when the line gets better, in small steps.
        #expect(Double(rates.max()!) < Double(rates.min()!) * 1.35 && rates.max()! < 13_000_000, "\(rates.min()!) to \(rates.max()!)")
        let cuts = zip(rates, rates.dropFirst()).filter { $1 < $0 }.count
        #expect(cuts < 25, "\(cuts) in 40 seconds")
    }

    /// While typing, pictures are tiny. One stop of 150 ms says nothing about what the line can carry.
    @Test(arguments: [3_000, nil]) func aHiccupOnARelayCostsNothing(size: Int?) {
        var line = Line(LineFit(mostBits: 16_000_000, roundTrip: 0.06), roundTrip: 0.06, bits: 50e6), lowest = Int.max
        // Everything sent during the stop arrives right after it.
        for _ in 0..<300 { line.run(0.1, size: size) { let into = ($0 + 0.06).truncatingRemainder(dividingBy: 5); return into < 0.15 ? 0.15 - into : 0 }; lowest = min(lowest, line.fit.bitsPerSecond) }
        #expect(lowest == 16_000_000)
    }

    /// The way itself got 100 ms longer while only a cursor blinks. Smaller pictures wouldn't make it shorter.
    @Test func aLongerWayDoesNotShrinkSmallPictures() {
        var line = Line(LineFit(mostBits: 16_000_000, roundTrip: 0.06), roundTrip: 0.06, bits: 50e6)
        line.run(5, size: 2_000)
        line.roundTrip = 0.16
        line.run(5, size: 2_000)
        #expect(line.fit.bitsPerSecond == 16_000_000)
    }

    /// Up to 30 ms more each way, as on a mobile network. In order, because it is one connection.
    @Test func anUnevenLineKeepsItsRate() {
        var random = Pretend(state: 1), line = Line(LineFit(mostBits: 16_000_000, roundTrip: 0.06), roundTrip: 0.06, bits: 50e6), rates: [Int] = []
        for _ in 0..<300 { line.run(0.1) { _ in .random(in: 0...0.03, using: &random) + .random(in: 0...0.03, using: &random) }; rates.append(line.fit.bitsPerSecond) }
        #expect(rates.reduce(0, +) / rates.count > 14_000_000 && rates.min()! > 8_000_000, "\(rates.min()!)")
    }

    /// And when it really gets narrow, being uneven is no excuse.
    @Test func anUnevenLineThatGetsNarrow() {
        var random = Pretend(state: 1), line = Line(LineFit(mostBits: 16_000_000, roundTrip: 0.06), roundTrip: 0.06, bits: 50e6)
        line.run(5) { _ in .random(in: 0...0.06, using: &random) }
        line.bits = 5e6
        line.run(3) { _ in .random(in: 0...0.06, using: &random) }
        #expect(line.fit.bitsPerSecond < 7_000_000)
        line.run(10) { _ in .random(in: 0...0.06, using: &random) }
        #expect(line.longest < 0.32, "\(line.longest)")
    }

    /// Few pictures arrive in a second on a long way. The rate must come back all the same.
    @Test(arguments: [0.3, 0.4]) func aLongLineRecovers(roundTrip: Double) {
        var line = Line(LineFit(mostBits: 16_000_000, roundTrip: roundTrip), roundTrip: roundTrip, bits: 3e6)
        line.run(10)
        #expect(line.fit.bitsPerSecond < 8_000_000)
        line.bits = 50e6
        line.run(45)
        #expect(line.fit.bitsPerSecond == 16_000_000)
    }

    /// Pictures wait at the viewer then, whatever their size, so smaller ones are no use.
    @Test(arguments: [16_000_000, LineFit.highestRate], [0.03, 0.08]) func aSlowViewerIsNoNarrowLine(most: Int, roundTrip: Double) {
        for (viewer, uneven) in [(0.03, 0.0), (0.03, 0.06), (0.06, 0.0), (0.06, 0.06), (0.1, 0.06)] {
            var random = Pretend(state: 1), line = Line(LineFit(mostBits: most, roundTrip: roundTrip), roundTrip: roundTrip, bits: 60e6)
            line.viewer = viewer
            line.run(4) { _ in .random(in: 0...max(uneven, 1e-9), using: &random) }
            var small = 0, stretch = 0, longest = 0, delay = 0.0
            for _ in 0..<1200 {
                line.run(0.1) { _ in .random(in: 0...max(uneven, 1e-9), using: &random) }
                stretch = line.fit.bitsPerSecond < most / 5 * 3 ? stretch + 1 : 0
                small += stretch > 0 ? 1 : 0
                longest = max(longest, stretch)
                delay = max(delay, line.longest)
            }
            // Once in minutes an uneven line may cost a moment.
            #expect(small <= 12 && longest <= 10 && delay < 0.32, "\(small), \(longest), \(delay) at \(viewer), \(uneven)")
        }
    }

    @Test func aViewerBecomesSlowAndThenTheLineNarrow() {
        var line = Line(LineFit(mostBits: 16_000_000, roundTrip: 0.03), roundTrip: 0.03, bits: 60e6)
        line.run(20)
        line.viewer = 0.06
        line.run(4)
        #expect(line.fit.bitsPerSecond == 16_000_000)
        line.run(20)
        #expect(line.fit.bitsPerSecond >= 9_600_000)
        (line.viewer, line.bits) = (0, 5e6)
        line.run(14)
        #expect(line.fit.bitsPerSecond < 10_000_000)
        line.run(10)
        #expect(line.longest < 0.25, "\(line.longest)")
    }

    /// Small already, and then the viewer gets slow too. That must not keep them small once the line has room again.
    @Test(arguments: [0.03, 0.06, 0.1]) func aNarrowLineGetsBetterWhileTheViewerIsSlow(viewer: Double) {
        var line = Line(LineFit(mostBits: 16_000_000, roundTrip: 0.03), roundTrip: 0.03, bits: 2e6)
        line.run(10)
        line.viewer = viewer
        line.run(10)
        line.bits = 60e6
        line.run(30)
        #expect(line.fit.bitsPerSecond >= 9_600_000, "\(line.fit.bitsPerSecond)")
    }

    /// Up to 120 ms more, as on bad Wi-Fi. There was room all the time.
    /// The handshake may be the unlucky one.
    @Test(arguments: [16_000_000, LineFit.highestRate], [(0.09, 0.03), (0.12, 0.03), (0.12, 0.15)]) func aVeryUnevenLineWithRoomKeepsItsRate(most: Int, line known: (uneven: Double, handshake: Double)) {
        let uneven = known.uneven
        var small = 0
        for seed in 1...6 as ClosedRange<UInt64> {
            var random = Pretend(state: seed), line = Line(LineFit(mostBits: most, roundTrip: known.handshake), roundTrip: 0.03, bits: 60e6)
            line.run(4) { _ in .random(in: 0...uneven, using: &random) }
            for _ in 0..<1200 {
                line.run(0.1) { _ in .random(in: 0...uneven, using: &random) }
                small += line.fit.bitsPerSecond < most / 5 * 3 ? 1 : 0
            }
        }
        // Before the tries it was nearly all of them.
        #expect(small < 7200 / 7, "\(small) of 7200")
    }
}

/// The real sender, encoder and channel. Only the line between them is pretended.
@Suite(.serialized) struct FittingSenderTests {
    /// A sender on a line, and a viewer that confirms every picture. `sizes`: when each came, and its bytes.
    func watched(_ line: NarrowStream, near: NetworkStream, encoder: VideoEncoder? = nil, confirm: (@Sendable (VideoSender, UInt32) async -> Void)? = nil) async throws -> (sender: VideoSender, viewer: SecureChannel, seen: Seen) {
        async let v = SecureChannel.connect(over: near)
        async let h = SecureChannel.accept(over: line)
        let (viewer, host) = try await (v, h)
        #expect(host.roundTrip != nil && viewer.roundTrip == nil)
        viewer.allowLargeFrames(); host.allowLargeFrames()
        // As the app makes it: what the stream may carry has to reach the encoder by itself.
        let sender = VideoSender(encoder: try encoder ?? VideoEncoder(width: 640, height: 360), channel: host), seen = Seen()
        Task {
            while let message = try? await viewer.receive() {
                guard message.type == .videoFrame, let frame = VideoFrame(payload: message.payload) else { continue }
                seen.add(frame.data.count)
                if let confirm { await confirm(sender, frame.sequence) } else { sender.confirm(frame.sequence) }
            }
        }
        return (sender, viewer, seen)
    }

    /// Noise needs every bit it can get, so the pictures are as big as the rate allows.
    func noise(_ random: inout Pretend, rows: Int = 360) -> CVPixelBuffer {
        let buffer = still()
        CVPixelBufferLockBaseAddress(buffer, [])
        let luma = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!, stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        for row in 0..<rows { for at in Swift.stride(from: 0, to: 640, by: 8) { luma.storeBytes(of: random.next(), toByteOffset: row * stride + at, as: UInt64.self) } }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        return buffer
    }
    func still() -> CVPixelBuffer {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, 640, 360, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &made)
        let buffer = made!
        CVPixelBufferLockBaseAddress(buffer, [])
        for plane in 0..<2 { memset(CVPixelBufferGetBaseAddressOfPlane(buffer, plane), 128, CVPixelBufferGetBytesPerRowOfPlane(buffer, plane) * CVPixelBufferGetHeightOfPlane(buffer, plane)) }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        return buffer
    }
    func move(_ sender: VideoSender, _ random: inout Pretend, seconds: Double) async throws {
        let end = ContinuousClock.now + .seconds(seconds)
        while .now < end { sender.submit(noise(&random)); try await Task.sleep(for: .milliseconds(16)) }
    }

    /// Only with `TIPTOP_ALONE=1`, in `make speed`: beside hundreds of other tests every line looks slow.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TIPTOP_ALONE"] == "1")) func pictureSizesFollowTheLine() async throws {
        let (near, far) = try await connectedPair(), line = NarrowStream(far, limit: 16_000_000, bits: 60e6, delay: 0.02)
        let (sender, viewer, seen) = try await watched(line, near: near)
        var random = Pretend(state: 3)
        try await move(sender, &random, seconds: 2.5)
        // After a hiccup of this computer they first have to grow again.
        for _ in 0..<10 where seen.usual(1) <= 18_000 { try await move(sender, &random, seconds: 1) }
        let wide = seen.usual(1)
        #expect(wide > 18_000 && wide < 45_000, "the relay's 16 Mbit/s, not the 40 of a direct line: \(wide)")
        line.bits = 3e6
        try await move(sender, &random, seconds: 4)
        for _ in 0..<10 where seen.usual(1) >= wide / 2 { try await move(sender, &random, seconds: 1) }
        let narrow = seen.usual(1)
        #expect(narrow > 0 && narrow < wide / 2, "\(narrow) of \(wide)")
        line.bits = 60e6
        try await move(sender, &random, seconds: 7)
        for _ in 0..<10 where seen.usual(1) <= narrow * 3 / 2 { try await move(sender, &random, seconds: 1) }
        #expect(seen.usual(1) > narrow * 3 / 2, "\(seen.usual(1)) of \(narrow)")
        viewer.close()
    }

    /// A slow computer on either side of a line with room. Smaller pictures wouldn't make it quicker.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TIPTOP_ALONE"] == "1"), arguments: [(0.06, 0.0), (0.0, 0.03), (0.0, 0.06)])
    func pictureSizesStayWithASlowComputer(encoder: Double, viewer: Double) async throws {
        let (near, far) = try await connectedPair(), line = NarrowStream(far, limit: 16_000_000, bits: 60e6, delay: 0.02)
        let (sender, channel, seen) = try await watched(line, near: near, encoder: BlockingEncoder(encoder)) { sender, number in
            if viewer > 0 { try? await Task.sleep(for: .seconds(viewer)) }
            sender.confirm(number)
        }
        var random = Pretend(state: 3), small = 0
        try await move(sender, &random, seconds: 5)
        for _ in 0..<20 {
            try await move(sender, &random, seconds: 0.5)
            // Now and then it checks with smaller ones, for a moment.
            if sender.bitsPerSecond < 9_600_000 { small += 1 }
        }
        print("SIZES encoder \(encoder), viewer \(viewer): \(small) of 20 small, \(seen.usual(5)) bytes")
        #expect(small <= 4 && seen.usual(5) > 18_000, "\(small) of 20, \(seen.usual(5)) bytes")
        channel.close()
    }

    /// Confirming what wasn't sent yet must not leave anything behind.
    @Test func confirmingInAdvanceLeavesNothingBehind() async throws {
        let (near, far) = try await connectedPair()
        let (sender, viewer, seen) = try await watched(NarrowStream(far, limit: 16_000_000, bits: 300e6, delay: 0), near: near) { sender, _ in for number in 0..<400 { sender.confirm(UInt32(number)) } }
        for number in 0..<400 { sender.confirm(UInt32(number)) }
        var random = Pretend(state: 3)
        let flood = Task { while !Task.isCancelled { for number in 0..<200 { sender.confirm(UInt32(number)) }; try await Task.sleep(for: .milliseconds(1)) } }
        try await move(sender, &random, seconds: 1)
        // A busy computer may need longer for them.
        for _ in 0..<20 where seen.count <= 10 { try await move(sender, &random, seconds: 1) }
        flood.cancel()
        try await Task.sleep(for: .milliseconds(300))
        #expect(seen.count > 10 && sender.unfinished <= LineFit.most, "\(sender.unfinished)")
        viewer.close()
    }
}

/// Keeps the sender waiting for each picture, as one without a chip for it does.
private final class BlockingEncoder: VideoEncoder, @unchecked Sendable {
    private let pause: Double
    init(_ pause: Double) throws { self.pause = pause; try super.init(width: 640, height: 360) }
    override func encode(_ image: CVImageBuffer, keyframe: Bool, evenly: Bool, completion: @escaping @Sendable (Output?) -> Void) throws {
        if pause > 0 { Thread.sleep(forTimeInterval: pause) }
        try super.encode(image, keyframe: keyframe, evenly: evenly, completion: completion)
    }
}

/// How big the pictures were, and when they came.
final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [(at: ContinuousClock.Instant, bytes: Int)] = []
    var count: Int { lock.withLock { all.count } }
    func add(_ bytes: Int) { lock.withLock { all.append((.now, bytes)) } }
    /// The middle one of the last seconds.
    func usual(_ seconds: Double) -> Int { lock.withLock { let last = all.filter { $0.at > .now - .seconds(seconds) }.map(\.bytes).sorted(); return last.isEmpty ? 0 : last[last.count / 2] } }
}

/// A real connection made slower: what goes out waits its turn and then travels.
final class NarrowStream: ByteStream, @unchecked Sendable {
    let limit: Int
    private let stream: NetworkStream, delay: Double, lock = NSLock(), queue = DispatchQueue(label: "narrow")
    private var speed: Double, free = DispatchTime.now()
    var bits: Double { get { lock.withLock { speed } } set { lock.withLock { speed = newValue } } }
    init(_ stream: NetworkStream, limit: Int, bits: Double, delay: Double) { self.stream = stream; self.limit = limit; speed = bits; self.delay = delay }
    func send(_ data: Data) {
        lock.withLock {
            free = max(free, .now()) + Double(data.count * 8) / speed
            queue.asyncAfter(deadline: free + delay) { [stream] in stream.send(data) }
        }
    }
    func receive(exactly count: Int) async throws -> Data { try await stream.receive(exactly: count) }
    func close() { stream.close() }
    func allowLargeFrames() { stream.allowLargeFrames() }
}

/// The same numbers every time.
struct Pretend: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 { state = state &* 6364136223846793005 &+ 1442695040888963407; var x = state; x ^= x >> 33; x = x &* 0xff51afd7ed558ccd; x ^= x >> 33; return x }
}
