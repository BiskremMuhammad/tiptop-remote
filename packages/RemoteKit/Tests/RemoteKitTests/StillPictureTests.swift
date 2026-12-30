import CoreVideo
import Foundation
import Testing
import VideoToolbox
@testable import RemoteKit

/// Through the relay moving pictures get less. The real sender, encoder and channel; only what the way may carry is pretended.
@Suite(.serialized) struct StillPictureTests {
    static let width = 1920, height = 1080

    /// Something like small text: the hardest for an encoder, and what people read. Lines of 20 rows with 12 rows of letters, 8 wide, each
    /// of 2 by 2 dots.
    static let text: [UInt8] = (0..<height + 1000).flatMap { row -> [UInt8] in
        let letters = (0..<width / 8).map { place in
            var random = Pretend(state: UInt64(row / 20 * 1009 + place)); _ = random.next()
            return random.next()
        }
        return (0..<width).map { x -> UInt8 in
            let isInk = row % 20 < 12 && x % 8 < 6 && letters[x / 8] >> UInt64(row % 20 / 2 * 3 + x % 8 / 2) & 1 == 1
            return isInk ? 30 : 230
        }
    }

    func page(_ top: Int) -> CVPixelBuffer {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, Self.width, Self.height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &made)
        let buffer = made!
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        memset(CVPixelBufferGetBaseAddressOfPlane(buffer, 1), 128, CVPixelBufferGetBytesPerRowOfPlane(buffer, 1) * Self.height / 2)
        let luma = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!, stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        Self.text.withUnsafeBytes { text in
            for y in 0..<Self.height { memcpy(luma + y * stride, text.baseAddress! + (y + top) * Self.width, Self.width) }
        }
        return buffer
    }

    /// Small and cheap to make. Noise needs every bit it can get.
    func noise(cursor: Bool = false) -> CVPixelBuffer {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, 640, 360, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &made)
        let buffer = made!
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        memset(CVPixelBufferGetBaseAddressOfPlane(buffer, 1), 128, CVPixelBufferGetBytesPerRowOfPlane(buffer, 1) * 180)
        let luma = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!, stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        var random = Pretend(state: 3)
        for y in 0..<360 { for x in Swift.stride(from: 0, to: 640, by: 8) { luma.storeBytes(of: random.next(), toByteOffset: y * stride + x, as: UInt64.self) } }
        if cursor { for y in 100..<116 { memset(luma + y * stride + 200, 16, 2) } }
        return buffer
    }

    /// How close two pictures are, in dB. From about 45 on nobody sees a difference. `box`: only look there.
    static func closeness(_ a: CVPixelBuffer, _ b: CVPixelBuffer, box: (width: Int, height: Int)? = nil) -> Double {
        for one in [a, b] { CVPixelBufferLockBaseAddress(one, .readOnly) }
        defer { for one in [a, b] { CVPixelBufferUnlockBaseAddress(one, .readOnly) } }
        let first = CVPixelBufferGetBaseAddressOfPlane(a, 0)!.assumingMemoryBound(to: UInt8.self), second = CVPixelBufferGetBaseAddressOfPlane(b, 0)!.assumingMemoryBound(to: UInt8.self)
        let strides = (CVPixelBufferGetBytesPerRowOfPlane(a, 0), CVPixelBufferGetBytesPerRowOfPlane(b, 0))
        let rows = box.map { 400..<400 + $0.height } ?? 0..<height, columns = box.map { 400..<400 + $0.width } ?? 0..<width
        var sum = 0
        for y in rows { for x in columns { let off = Int(first[y * strides.0 + x]) - Int(second[y * strides.1 + x]); sum += off * off } }
        return 10 * log10(255 * 255 / max(Double(sum) / Double(rows.count * columns.count), 1e-9))
    }

    /// A sender whose way carries `limit`, and a viewer that confirms and decodes every picture.
    func watched(limit: Int, bits: Double = 1e9, delay: Double = 0, width: Int, height: Int, encoder: VideoEncoder? = nil) async throws -> (sender: VideoSender, viewer: SecureChannel, seen: Watched) {
        let (near, far) = try await connectedPair()
        async let v = SecureChannel.connect(over: near)
        async let h = SecureChannel.accept(over: NarrowStream(far, limit: limit, bits: bits, delay: delay))
        let (viewer, host) = try await (v, h)
        viewer.allowLargeFrames(); host.allowLargeFrames()
        // As the app makes it: what the stream may carry has to reach the encoder by itself.
        let sender = VideoSender(encoder: try encoder ?? VideoEncoder(width: width, height: height), channel: host), seen = Watched()
        Task {
            while let message = try? await viewer.receive() {
                if message.type == .videoConfig { try seen.configure(message.payload.decoded()) }
                guard message.type == .videoFrame, let frame = VideoFrame(payload: message.payload) else { continue }
                try seen.add(frame)
                sender.confirm(frame.sequence)
            }
        }
        return (sender, viewer, seen)
    }

    /// The page, but only a box in it scrolls, like a small list.
    func box(_ top: Int, width: Int, height: Int) -> CVPixelBuffer {
        let buffer = page(0)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let luma = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!, stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        Self.text.withUnsafeBytes { text in
            for y in 400..<400 + height { memcpy(luma + y * stride + 400, text.baseAddress! + (y + top) * Self.width + 400, width) }
        }
        return buffer
    }

    /// Only with `TIPTOP_ALONE=1`, in `make speed`: beside hundreds of other tests the pictures come too late, and it would slow those down.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TIPTOP_ALONE"] == "1")) func aStillPageIsAsSharpThroughTheRelayAsAtHome() async throws {
        var sharp: [Double] = [], moving: [Int] = []
        for limit in [Int.max, 16_000_000] {
            let encoder = try LossCounter(width: Self.width, height: Self.height)
            let (sender, viewer, seen) = try await watched(limit: limit, width: Self.width, height: Self.height, encoder: encoder)
            let pages = (0..<40).map { page($0 * 23) }
            for one in pages { sender.submit(one); try await Task.sleep(for: .milliseconds(17)) }
            moving.append(seen.usual)
            // All that come again. This computer may stand still for a second in the middle, so nothing new isn't the end while the page isn't good yet.
            // An old page is about 7 dB. How long it may take is for the test below.
            let since = ContinuousClock.now, goal = max(45, (sharp.first ?? 0) - 2)
            var close = 0.0
            repeat {
                _ = try await seen.rest()
                close = seen.last.map { Self.closeness($0, pages[39]) } ?? 0
            } while close <= goal && .now - since < .seconds(30)
            sharp.append(close)
            print("SHARP \(limit == .max ? "direct" : "relay"): \(String(format: "%.1f dB", close)) after \(ContinuousClock.now - since), the encoder lost \(encoder.lost.value), longest between two pictures \(seen.longestGap)")
            viewer.close()
        }
        print("SHARP a page that moved: \(moving) bytes each, then still: \(sharp.map { String(format: "%.1f dB", $0) })")
        #expect(moving[1] < moving[0] * 2 / 3, "less while it moves")
        #expect(sharp[0] > 45 && sharp[1] > 45 && sharp[1] > sharp[0] - 2, "\(sharp)")
    }

    /// Text is there to be read once it stands still, on every line.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TIPTOP_ALONE"] == "1"), arguments: [10.0, 5, 2])
    func aPageGetsSharpOnEveryLine(megabits: Double) async throws {
        let (sender, viewer, seen) = try await watched(limit: 16_000_000, bits: megabits * 1e6, delay: 0.02, width: Self.width, height: Self.height)
        let pages = (0..<40).map { page($0 * 23) }
        for step in 0..<240 { sender.submit(pages[step % 40]); try await Task.sleep(for: .milliseconds(17)) }
        // It stops, and later jumps once.
        for last in [pages[39], page(700)] {
            if last !== pages[39] { sender.submit(last) }
            let since = ContinuousClock.now
            var closeness = 0.0
            while closeness < 45, .now - since < .seconds(30) {
                try await Task.sleep(for: .milliseconds(250))
                closeness = seen.last.map { Self.closeness($0, last) } ?? 0
            }
            print("SHARP on \(megabits) Mbit/s: \(String(format: "%.1f dB", closeness)) after \(ContinuousClock.now - since)")
            #expect(closeness >= 45)
        }
        viewer.close()
    }

    /// Whatever moved, on both ways: a small list, a single letter, one jump of the page.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TIPTOP_ALONE"] == "1"), arguments: [Int.max, 16_000_000]) func smallAndSingleMovementsGetSharpToo(limit: Int) async throws {
        for (what, size, count) in [("list", (320, 200), 40), ("letter", (16, 20), 1), ("jump", nil, 1)] as [(String, (width: Int, height: Int)?, Int)] {
            let (sender, viewer, seen) = try await watched(limit: limit, width: Self.width, height: Self.height)
            sender.submit(page(0))
            try await seen.wait(for: 1)
            _ = try await seen.rest()
            let pages = (1...count).map { top in size.map { box(top * 23, width: $0.width, height: $0.height) } ?? page(700) }
            for one in pages { sender.submit(one); try await Task.sleep(for: .milliseconds(17)) }
            _ = try await seen.rest()
            let sharp = Self.closeness(try #require(seen.last), pages[count - 1], box: size)
            print("SHARP \(what), \(limit == .max ? "direct" : "relay"): \(String(format: "%.1f dB", sharp))")
            #expect(sharp > 45, "\(what): \(sharp)")
            viewer.close()
        }
    }

    /// In pretend time: after a pause a jump gets its ten at once. A cursor that blinks for an hour gets five a second, and a jump then has
    /// its ten after two seconds.
    @Test func aBlinkingCursorCostsLittle() {
        var repeats = Repeats(), now = 100.0
        /// How many come until nothing is owed, or for that long.
        func run(_ seconds: Double) -> Int {
            let end = now + seconds
            var count = 0
            while now < end {
                if repeats.wait(at: now) == 0 { repeats.take(at: now); count += 1 }
                now += 1.0 / 60
            }
            return count
        }
        #expect(run(1) == 0 && repeats.wait(at: now) == nil)
        repeats.earn()
        #expect(run(0.2) == 10 && repeats.wait(at: now) == nil)
        // Each half second ends with a whole step, so the hour is a little longer than one.
        let start = now
        var count = 0
        for _ in 0..<7200 { repeats.earn(); count += run(0.5) }
        let refilled = Int((now - start) * Repeats.eachSecond)
        #expect((refilled...refilled + Repeats.most).contains(count), "\(count), \(refilled) refilled")
        repeats.earn()
        #expect((9...11).contains(run(2)))
        // It ends, and the store is full again after a while.
        _ = run(60)
        #expect(repeats.owed == 0)
        for _ in 0..<20 { repeats.earn() }
        #expect(run(1.6) == 90)
    }

    /// It comes again, sharper, and that ends. Also while a cursor blinks: each blink gets a few, not a long row.
    @Test(arguments: [Int.max, 16_000_000]) func aStillPictureIsRepeatedAndThatEnds(limit: Int) async throws {
        let (sender, viewer, seen) = try await watched(limit: limit, width: 640, height: 360)
        let each = 1 + Repeats.forEach
        sender.submit(noise())
        // A busy computer may need long for the first one.
        try await seen.wait(for: each)
        #expect(try await seen.rest() == each)
        for blink in 1...4 {
            sender.submit(noise(cursor: blink % 2 == 1))
            try await seen.wait(for: each * (blink + 1))
        }
        #expect(try await seen.rest() == each * 5)
        viewer.close()
    }
}

/// The real one. It counts the pictures that never came out.
final class LossCounter: VideoEncoder, @unchecked Sendable {
    let lost = Counter()
    override func encode(_ image: CVImageBuffer, keyframe: Bool, evenly: Bool, completion: @escaping @Sendable (Output?) -> Void) throws {
        try super.encode(image, keyframe: keyframe, evenly: evenly) { [lost] output in
            if output == nil { lost.increment() }
            completion(output)
        }
    }
}

/// What a viewer got.
final class Watched: @unchecked Sendable {
    private let lock = NSLock()
    private var assembler = VideoAssembler(), decoder: VTDecompressionSession?, sizes: [Int] = [], image: CVPixelBuffer?
    private var newest: ContinuousClock.Instant?, gap = Duration.zero
    var count: Int { lock.withLock { sizes.count } }
    var last: CVPixelBuffer? { lock.withLock { image } }
    /// Between two pictures.
    var longestGap: Duration { lock.withLock { gap } }
    /// Until that many have come, or for ten seconds.
    func wait(for wanted: Int) async throws {
        let end = ContinuousClock.now + .seconds(10)
        while count < wanted, .now < end { try await Task.sleep(for: .milliseconds(5)) }
        #expect(count >= wanted)
    }
    /// How many there are once none came for a second.
    func rest() async throws -> Int {
        while true {
            let before = count
            try await Task.sleep(for: .seconds(1))
            if count == before { return before }
        }
    }
    /// A smaller one of those that moved, without the first, which is a whole one. After a hiccup of this computer some are repeats.
    var usual: Int { lock.withLock { let all = sizes.dropFirst().sorted(); return all.isEmpty ? 0 : all[all.count / 4] } }
    func configure(_ config: VideoConfig) throws { try lock.withLock { try assembler.configure(config); decoder = nil } }
    func add(_ frame: VideoFrame) throws {
        try lock.withLock {
            sizes.append(frame.data.count)
            let now = ContinuousClock.now
            if let newest { gap = max(gap, now - newest) }
            newest = now
            guard let sample = try assembler.sample(frame) else { return }
            if decoder == nil {
                let kind = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange] as CFDictionary
                VTDecompressionSessionCreate(allocator: nil, formatDescription: sample.formatDescription!, decoderSpecification: nil,
                                             imageBufferAttributes: kind, outputCallback: nil, decompressionSessionOut: &decoder)
            }
            guard let decoder else { return }
            let box = Box()
            VTDecompressionSessionDecodeFrame(decoder, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { _, _, image, _, _ in box.image = image }
            VTDecompressionSessionWaitForAsynchronousFrames(decoder)
            image = box.image ?? image
        }
    }
    private final class Box: @unchecked Sendable { var image: CVPixelBuffer? }
}
