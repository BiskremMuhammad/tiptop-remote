import CoreVideo
import Foundation
import Testing
@testable import RemoteKit

/// In pretend time, so how busy this computer is doesn't matter.
struct NarrowLineTests {
    /// Three pictures on the way at most, one after the other through the line and the viewer.
    struct Line {
        var rule: NarrowLine, bits: Double, viewer = 0.0, encoder = 0.0, uneven = 0.0, smallest = 0
        var now = 0.0, count = 0, steps = 0
        private var free = 0.0, coming: [(at: Double, left: Double)] = [], ready = 0.0, random = Pretend(state: 1)
        init(relay: Bool = true, bits: Double) { rule = NarrowLine(mostBits: relay ? 16_000_000 : VideoEncoder.mostBits); self.bits = bits }

        mutating func run(_ seconds: Double, bytes: Int? = nil) {
            let end = now + seconds
            (count, steps) = (0, 0)
            while now < end {
                while let next = coming.first, next.at <= now {
                    coming.removeFirst()
                    let before = rule.isNarrow
                    rule.confirmed(after: next.at - next.left, at: next.at)
                    if rule.isNarrow != before { steps += 1 }
                }
                if coming.count < 3, now >= ready {
                    let bytes = bytes ?? max(smallest, rule.bitsPerSecond / 8 / 60)
                    free = max(free, now) + Double(bytes * 8) / bits
                    coming.append((max(free + 0.04 + .random(in: 0...max(uneven, 1e-9), using: &random), coming.last?.at ?? 0) + viewer, now))
                    (count, ready) = (count + 1, now + encoder)
                }
                now += 1.0 / 60
            }
        }
    }

    /// Letters first, then a page moves.
    @Test(arguments: [5e6, 3e6, 2e6]) func aNarrowLineGetsSmallerPicturesWithinSeconds(bits: Double) {
        var line = Line(bits: bits)
        line.run(2, bytes: 2_000)
        line.run(3)
        #expect(line.rule.isNarrow && line.rule.bitsPerSecond == 4_000_000)
        // It tries the big ones again, and less and less often.
        line.run(300)
        #expect((8...20).contains(line.steps), "\(line.steps)")
        #expect(line.count > 300 * 20, "\(line.count)")
        line.bits = 60e6
        line.run(NarrowLine.longestWait + 5)
        #expect(!line.rule.isNarrow)
        line.run(120)
        #expect(line.steps == 0)
    }

    @Test(arguments: [(16e6, 0), (20e6, 0), (60e6, 0), (16e6, 80_000)]) func aLineWithRoomKeepsItsRate(bits: Double, smallest: Int) {
        var line = Line(bits: bits)
        line.smallest = smallest
        line.run(2, bytes: 2_000)
        line.run(300)
        #expect(line.steps == 0 && !line.rule.isNarrow)
    }

    @Test(arguments: [(0.03, 0.0, 0.0), (0.06, 0.0, 0.0), (0.0, 0.06, 0.0), (0.0, 0.0, 0.1)]) func aSlowComputerOrUnevenWiFiKeepsItToo(viewer: Double, encoder: Double, uneven: Double) {
        var line = Line(bits: 60e6)
        (line.viewer, line.encoder, line.uneven) = (viewer, encoder, uneven)
        line.run(2, bytes: 2_000)
        line.run(300)
        #expect(line.steps == 0 && !line.rule.isNarrow, "\(line.steps)")
    }

    /// It may take a very slow viewer for a narrow line, but not for good.
    @Test func afterAVerySlowViewerTheRateComesBack() {
        var line = Line(bits: 60e6)
        line.run(2, bytes: 2_000)
        line.viewer = 0.2
        line.run(60)
        #expect(line.steps > 0)
        line.viewer = 0
        line.run(NarrowLine.longestWait + 5)
        #expect(!line.rule.isNarrow)
    }

    @Test(arguments: [0.0, 0.2]) func atHomeItNeverChanges(viewer: Double) {
        for bits in [300e6, 2e6] {
            var line = Line(relay: false, bits: bits)
            line.viewer = viewer
            line.run(120)
            #expect(line.steps == 0 && line.rule.bitsPerSecond == VideoEncoder.mostBits)
        }
    }

    /// The way got longer for good, and there is room.
    @Test func aLongerWayIsForgotten() {
        var rule = NarrowLine(mostBits: 16_000_000), now = 0.0
        for step in 0..<18_000 { now = Double(step) / 60; rule.confirmed(after: step < 600 ? 0.04 : 0.2, at: now) }
        #expect(!rule.isNarrow)
    }
}

/// The real sender, encoder and channel. Only the line between them is pretended. The limits are wide: a computer at GitHub is slow.
@Suite(.serialized) struct NarrowSenderTests {
    /// Only with `TIPTOP_ALONE=1`, in `make speed`: beside hundreds of other tests every line looks slow.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TIPTOP_ALONE"] == "1")) func picturesGoOnThroughANarrowLine() async throws {
        let (near, far) = try await connectedPair(), line = NarrowStream(far, limit: 16_000_000, bits: 60e6, delay: 0.02)
        async let v = SecureChannel.connect(over: near)
        async let h = SecureChannel.accept(over: line)
        let (viewer, host) = try await (v, h)
        viewer.allowLargeFrames(); host.allowLargeFrames()
        let sender = VideoSender(encoder: try VideoEncoder(width: 640, height: 360), channel: host), seen = Seen()
        Task {
            while let message = try? await viewer.receive() {
                guard message.type == .videoFrame, let frame = VideoFrame(payload: message.payload) else { continue }
                seen.add(frame.data.count)
                sender.confirm(frame.sequence)
            }
        }
        var random = Pretend(state: 3)
        func move(_ seconds: Double, until done: () -> Bool = { false }) async throws {
            let end = ContinuousClock.now + .seconds(seconds)
            while .now < end, !done() { sender.submit(noise(&random)); try await Task.sleep(for: .milliseconds(16)) }
        }
        try await move(3)
        line.bits = 3e6
        try await move(20) { sender.isNarrow }
        #expect(sender.isNarrow)
        let before = seen.count
        try await move(8)
        let narrow = Double(seen.count - before) / 8
        print("NARROW \(String(format: "%.1f", narrow)) pictures a second, \(seen.usual(5)) bytes")
        // The size says it best, because it isn't about how fast this computer is. If the encoder saved up bits, it would be 67,000.
        #expect(narrow > 5 && seen.usual(5) < 25_000, "\(narrow), \(seen.usual(5))")
        line.bits = 60e6
        try await move(90) { !sender.isNarrow }
        #expect(!sender.isNarrow)
        viewer.close()
    }

    /// Noise needs every bit it can get, so the pictures are as big as the rate allows.
    func noise(_ random: inout Pretend) -> CVPixelBuffer {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, 640, 360, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &made)
        let buffer = made!
        CVPixelBufferLockBaseAddress(buffer, [])
        for plane in 0..<2 { memset(CVPixelBufferGetBaseAddressOfPlane(buffer, plane), 128, CVPixelBufferGetBytesPerRowOfPlane(buffer, plane) * CVPixelBufferGetHeightOfPlane(buffer, plane)) }
        let luma = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!, stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        for row in 0..<360 { for at in Swift.stride(from: 0, to: 640, by: 8) { luma.storeBytes(of: random.next(), toByteOffset: row * stride + at, as: UInt64.self) } }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        return buffer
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

/// A real connection made slower: what goes out waits its turn and then travels. `limit`: how much it says it may carry.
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
