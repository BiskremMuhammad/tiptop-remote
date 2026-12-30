import AVFoundation
import CoreMedia
import Foundation
import os
import Testing
import VideoToolbox
@testable import RemoteKit

@Suite(.serialized, .timeLimit(.minutes(1))) struct VideoTests {
    func picture(_ width: Int, _ height: Int, shade: UInt8) -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
        CVPixelBufferLockBaseAddress(buffer!, [])
        for plane in 0..<2 {
            memset(CVPixelBufferGetBaseAddressOfPlane(buffer!, plane), Int32(plane == 0 ? shade : 128),
                   CVPixelBufferGetBytesPerRowOfPlane(buffer!, plane) * CVPixelBufferGetHeightOfPlane(buffer!, plane))
        }
        CVPixelBufferUnlockBaseAddress(buffer!, [])
        return buffer!
    }

    /// Picture -> encoder -> encryption -> TCP -> decryption -> decoder, at MacBook resolution.
    /// How fast that is can only be measured with `TIPTOP_ALONE=1` and nothing else running: beside hundreds of other tests the times say nothing.
    /// GitHub's Macs are up to three times slower than a real one, and not always. So every picture also goes through the bare encoder and decoder,
    /// in turns with the real trip, which shows what our own code adds.
    @Test(arguments: [VideoCodec.hevc, .h264]) func picturesSurviveTheWholeTripQuickly(codec: VideoCodec) async throws {
        let trip = try await times(codec, VideoEncoder(width: 3024, height: 1964, codec: codec))
        guard Self.isAlone else { return }
        print("SPEED \(codec) \(trip)")
        #expect(trip.added < Self.mostAdded)
        // The whole trip says more about the machine than about our code, so it only counts on a real Mac.
        if !Self.isGitHub { #expect(trip.median < .milliseconds(60)) }
    }

    /// The proof that the test above notices something: a sender that is slower by this much would fail it.
    @Test(.enabled(if: isAlone), arguments: [10, 20]) func aSlowSenderIsNoticed(milliseconds: Int) async throws {
        let trip = try await times(.hevc, SlowEncoder(milliseconds))
        print("SPEED hevc, \(milliseconds) ms slower on purpose: \(trip)")
        #expect(trip.added > Self.mostAdded)
    }

    private static let isAlone = ProcessInfo.processInfo.environment["TIPTOP_ALONE"] == "1"
    private static let isGitHub = ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true"
    /// What encryption, sending, receiving and unpacking may add. A real Mac needs about 1 ms, GitHub's Macs 3 to 5 (measured on 25 December 2026).
    /// Theirs is below their 3 ms and another 10, so that 10 ms more are noticed there too.
    private static let mostAdded = Duration.milliseconds(isGitHub ? 10 : 8)

    private final class SlowEncoder: VideoEncoder, @unchecked Sendable {
        private let pause: Double
        init(_ milliseconds: Int) throws { pause = Double(milliseconds) / 1000; try super.init(width: 3024, height: 1964) }
        override func encode(_ image: CVImageBuffer, keyframe: Bool, evenly: Bool, completion: @escaping @Sendable (Output?) -> Void) throws {
            Thread.sleep(forTimeInterval: pause)
            try super.encode(image, keyframe: keyframe, evenly: evenly, completion: completion)
        }
    }

    private struct Trip: CustomStringConvertible {
        let whole: [Duration], bare: [Duration]
        /// The faster quarter: what slows a machine down for a moment isn't in it.
        private func quick(_ times: [Duration]) -> Duration { times.sorted()[times.count / 4] }
        var added: Duration { quick(whole) - quick(bare) }
        var median: Duration { whole.sorted()[whole.count / 2] }
        var description: String {
            func ms(_ time: Duration) -> String { String(format: "%.1f", time / .milliseconds(1)) }
            return "added \(ms(added)) ms, whole trip \(ms(quick(whole))), bare \(ms(quick(bare))), median \(ms(median)), worst after first \(ms(whole.dropFirst().max()!))"
        }
    }

    /// 30 pictures, each once through all of our code and once without it.
    private func times(_ codec: VideoCodec, _ encoder: VideoEncoder) async throws -> Trip {
        let (near, far) = try await connectedPair()
        async let v = SecureChannel.connect(over: near)
        async let h = SecureChannel.accept(over: far)
        let (viewer, host) = try await (v, h)
        viewer.allowLargeFrames(); host.allowLargeFrames()
        let sender = VideoSender(encoder: encoder, channel: host), bare = try BareVideo(codec, 3024, 1964)
        sender.repeatsForEach = 0
        let acks = Task { while let m = try? await host.receive() { if m.type == .videoAck { sender.confirm(try m.payload.decoded(as: VideoAck.self).sequence) } } }

        var assembler = VideoAssembler(), decoder: VTDecompressionSession?, whole: [Duration] = [], bareTimes: [Duration] = []
        for shade in stride(from: UInt8(40), to: 220, by: 6) {
            let image = picture(3024, 1964, shade: shade), started = ContinuousClock.now
            sender.submit(image)
            while true {
                let (type, payload) = try await viewer.receive()
                if type == .videoConfig { try assembler.configure(payload.decoded()); continue }
                let frame = try #require(VideoFrame(payload: payload))
                let sample = try #require(try assembler.sample(frame))
                if decoder == nil {
                    #expect(frame.isKeyframe)
                    VTDecompressionSessionCreate(allocator: nil, formatDescription: sample.formatDescription!, decoderSpecification: nil,
                                                 imageBufferAttributes: nil, outputCallback: nil, decompressionSessionOut: &decoder)
                }
                let seen = shown(sample, by: try #require(decoder))
                whole.append(ContinuousClock.now - started)
                #expect(abs(try #require(seen) - Int(shade)) <= 4)
                try viewer.send(.videoAck, json: VideoAck(sequence: frame.sequence))
                break
            }
            let again = ContinuousClock.now
            let seen = try await bare.trip(image) { shown($0, by: $1) }
            bareTimes.append(ContinuousClock.now - again)
            #expect(abs(try #require(seen) - Int(shade)) <= 4)
        }
        viewer.close(); _ = try await acks.value
        return Trip(whole: whole, bare: bareTimes)
    }

    /// How light the decoded picture is.
    private func shown(_ sample: CMSampleBuffer, by decoder: VTDecompressionSession) -> Int? {
        let luma = Codes()
        VTDecompressionSessionDecodeFrame(decoder, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { status, _, image, _, _ in
            guard status == noErr, let image else { return }
            CVPixelBufferLockBaseAddress(image, .readOnly)
            luma.add(String(CVPixelBufferGetBaseAddressOfPlane(image, 0)!.load(fromByteOffset: 2000, as: UInt8.self)))
            CVPixelBufferUnlockBaseAddress(image, .readOnly)
        }
        VTDecompressionSessionWaitForAsynchronousFrames(decoder)
        return luma.all.first.flatMap(Int.init)
    }

    /// Apple's encoder and decoder alone. The settings are written out here, so that a bad change to those of VideoEncoder shows as a difference.
    private final class BareVideo {
        private let encoder: VTCompressionSession
        private var decoder: VTDecompressionSession?
        private struct Sample: @unchecked Sendable { let buffer: CMSampleBuffer? }

        init(_ codec: VideoCodec, _ width: Int32, _ height: Int32) throws {
            var made: VTCompressionSession?
            VTCompressionSessionCreate(allocator: nil, width: width, height: height, codecType: codec == .hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264,
                                       encoderSpecification: nil, imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &made)
            encoder = try #require(made)
            let settings: [CFString: Any] = [
                kVTCompressionPropertyKey_RealTime: true, kVTCompressionPropertyKey_AllowFrameReordering: false,
                kVTCompressionPropertyKey_ProfileLevel: codec == .hevc ? kVTProfileLevel_HEVC_Main_AutoLevel : kVTProfileLevel_H264_High_AutoLevel,
                kVTCompressionPropertyKey_ExpectedFrameRate: 60, kVTCompressionPropertyKey_AverageBitRate: 40_000_000, kVTCompressionPropertyKey_MaxKeyFrameInterval: 100_000,
                kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality: true, kVTCompressionPropertyKey_MaxFrameDelayCount: 0]
            // Not every encoder supports the last two.
            for (key, value) in settings { VTSessionSetProperty(encoder, key: key, value: value as CFTypeRef) }
            VTCompressionSessionPrepareToEncodeFrames(encoder)
        }
        deinit { VTCompressionSessionInvalidate(encoder) }

        func trip(_ image: CVPixelBuffer, _ show: (CMSampleBuffer, VTDecompressionSession) -> Int?) async throws -> Int? {
            let made = await withCheckedContinuation { (done: CheckedContinuation<Sample, Never>) in
                let status = VTCompressionSessionEncodeFrame(encoder, imageBuffer: image, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), duration: .invalid,
                                                             frameProperties: nil, infoFlagsOut: nil) { _, _, sample in done.resume(returning: Sample(buffer: sample)) }
                if status != noErr { done.resume(returning: Sample(buffer: nil)) }
            }
            let sample = try #require(made.buffer)
            if decoder == nil {
                VTDecompressionSessionCreate(allocator: nil, formatDescription: sample.formatDescription!, decoderSpecification: nil,
                                             imageBufferAttributes: nil, outputCallback: nil, decompressionSessionOut: &decoder)
            }
            return show(sample, try #require(decoder))
        }
    }

    /// A stalled viewer must cost frames, not delay: when it catches up it gets the newest picture.
    @Test func aSlowViewerNeverBuildsABacklog() async throws {
        let (near, far) = try await connectedPair()
        async let v = SecureChannel.connect(over: near)
        async let h = SecureChannel.accept(over: far)
        let (viewer, host) = try await (v, h)
        viewer.allowLargeFrames(); host.allowLargeFrames()
        let sender = VideoSender(encoder: try VideoEncoder(width: 640, height: 360), channel: host, window: 3)
        for shade in 40..<100 { sender.submit(picture(640, 360, shade: UInt8(shade))); try await Task.sleep(for: .milliseconds(4)) }
        func next() async throws -> UInt32 {
            while true { let m = try await viewer.receive(); if m.type == .videoFrame { return try #require(VideoFrame(payload: m.payload)).sequence } }
        }
        #expect(try await [next(), next(), next()] == [1, 2, 3])
        sender.confirm(1)
        #expect(try await next() == 4) // 60 pictures went in; only the 4th message carries the newest one
        viewer.close()
    }

    /// Another display of the same computer: the numbers go on, what is unconfirmed still counts, and nothing of the old one follows.
    @Test func anotherDisplayGoesOnInTheSameSession() async throws {
        let (near, far) = try await connectedPair()
        async let v = SecureChannel.connect(over: near)
        async let h = SecureChannel.accept(over: far)
        let (viewer, host) = try await (v, h)
        viewer.allowLargeFrames(); host.allowLargeFrames()
        let first = try #require(DisplayID(1)), second = try #require(DisplayID(2))
        let sender = VideoSender(encoder: try VideoEncoder(width: 640, height: 360), channel: host, display: first)
        sender.repeatsForEach = 0
        func next() async throws -> (config: VideoConfig?, frame: VideoFrame) {
            var config: VideoConfig?
            while true {
                let m = try await viewer.receive()
                if m.type == .videoConfig { config = try m.payload.decoded() }
                if m.type == .videoFrame { return (config, try #require(VideoFrame(payload: m.payload))) }
            }
        }
        sender.submit(picture(640, 360, shade: 60))
        var got = try await next()
        #expect(got.config?.display == first && got.frame.isKeyframe && got.frame.sequence == 1)
        #expect(!sender.confirm(1), "Nobody waits for that one")

        sender.submit(picture(640, 360, shade: 90))
        sender.submit(picture(640, 360, shade: 95))
        try sender.show(second, width: 480, height: 640, image: picture(480, 640, shade: 120))
        var last: UInt32 = 1, isNew = false
        while !isNew {
            got = try await next()
            #expect(got.frame.sequence > last)
            last = got.frame.sequence
            isNew = got.config != nil
            if !isNew { #expect(!sender.confirm(last), "Still the old one") }
        }
        #expect(got.config?.display == second && got.config?.width == 480 && got.config?.height == 640 && got.frame.isKeyframe)
        #expect(sender.confirm(last) && !sender.confirm(last), "Once")

        sender.wholePicture()
        got = try await next()
        #expect(got.config?.display == second && got.frame.isKeyframe && sender.confirm(got.frame.sequence))
        // It stays with another codec.
        try sender.use(VideoRequest(codecs: ["h264"]))
        got = try await next()
        #expect(got.config?.display == second && got.config?.codec == "h264" && got.config?.width == 480)
        viewer.close()
    }

    private final class LateEncoder: VideoEncoder, @unchecked Sendable {
        init() throws { try super.init(width: 640, height: 360) }
        override func encode(_ image: CVImageBuffer, keyframe: Bool, evenly: Bool, completion: @escaping @Sendable (Output?) -> Void) throws {
            try super.encode(image, keyframe: keyframe, evenly: evenly) { output in DispatchQueue.global().asyncAfter(deadline: .now() + 0.4) { completion(output) } }
        }
    }

    /// A picture of the old display that was still being made when the new one came. Shown after it, a click would land on the wrong one.
    @Test func aLatePictureOfTheOldDisplayGoesNowhere() async throws {
        let (near, far) = try await connectedPair()
        async let v = SecureChannel.connect(over: near)
        async let h = SecureChannel.accept(over: far)
        let (viewer, host) = try await (v, h)
        viewer.allowLargeFrames(); host.allowLargeFrames()
        let first = try #require(DisplayID(1)), second = try #require(DisplayID(2))
        let sender = VideoSender(encoder: try LateEncoder(), channel: host, display: first)
        sender.repeatsForEach = 0
        sender.submit(picture(640, 360, shade: 60))
        try sender.show(second, width: 480, height: 640, image: picture(480, 640, shade: 120))
        Task { try await Task.sleep(for: .seconds(1)); try host.send(.pong) }
        var said: [DisplayID?] = [], frames = 0
        while true {
            let m = try await viewer.receive()
            if m.type == .pong { break }
            if m.type == .videoConfig { said.append(try m.payload.decoded(as: VideoConfig.self).display) }
            if m.type == .videoFrame { frames += 1 }
        }
        #expect(said == [second] && frames == 1)
        viewer.close()
    }

    /// Nothing comes out of it, and it ends only when it may.
    private final class HangingEncoder: VideoEncoder, @unchecked Sendable {
        let mayEnd: DispatchSemaphore, hasEnded: OSAllocatedUnfairLock<Bool>
        init(_ mayEnd: DispatchSemaphore, _ hasEnded: OSAllocatedUnfairLock<Bool>) throws {
            (self.mayEnd, self.hasEnded) = (mayEnd, hasEnded)
            try super.init(width: 640, height: 360)
        }
        override func encode(_ image: CVImageBuffer, keyframe: Bool, evenly: Bool, completion: @escaping @Sendable (Output?) -> Void) throws {}
        deinit {
            _ = mayEnd.wait(timeout: .now() + 10)
            hasEnded.withLock { $0 = true }
        }
    }
    /// Without the chip for it, an encoder may need seconds for what is still in it. The next display doesn't wait for that, nor for its places.
    @Test func anotherDisplayDoesNotWaitForTheOldEncoder() async throws {
        let (near, far) = try await connectedPair()
        async let v = SecureChannel.connect(over: near)
        async let h = SecureChannel.accept(over: far)
        let (viewer, host) = try await (v, h)
        viewer.allowLargeFrames(); host.allowLargeFrames()
        let first = try #require(DisplayID(1)), second = try #require(DisplayID(2))
        let mayEnd = DispatchSemaphore(value: 0), hasEnded = OSAllocatedUnfairLock(initialState: false)
        defer { mayEnd.signal(); viewer.close() }
        let sender = VideoSender(encoder: try HangingEncoder(mayEnd, hasEnded), channel: host, display: first)
        sender.repeatsForEach = 0
        for shade in [60, 70, 80] { sender.submit(picture(640, 360, shade: UInt8(shade))) }
        try sender.show(second, width: 480, height: 640, image: picture(480, 640, shade: 120))
        #expect(!hasEnded.withLock { $0 })
        Task { try? await Task.sleep(for: .seconds(8)); try? host.send(.pong) }
        while true {
            let m = try await viewer.receive()
            if m.type == .pong { Issue.record("The new picture never came"); break }
            if m.type == .videoConfig { #expect(try m.payload.decoded(as: VideoConfig.self).display == second); break }
        }
        #expect(!hasEnded.withLock { $0 }, "It came while the old one was still ending")
    }

    /// Something else took the line. What waited behind it says nothing about how good the line is.
    @Test func picturesBesideASmallOneDoNotCount() async throws {
        let (near, far) = try await connectedPair()
        async let v = SecureChannel.connect(over: near)
        async let h = SecureChannel.accept(over: far)
        let (viewer, host) = try await (v, h)
        viewer.allowLargeFrames(); host.allowLargeFrames()
        let sender = VideoSender(encoder: try VideoEncoder(width: 640, height: 360), channel: host)
        sender.repeatsForEach = 0
        func shown(_ shade: UInt8) async throws -> UInt32 {
            sender.submit(picture(640, 360, shade: shade))
            while true { let m = try await viewer.receive(); if m.type == .videoFrame { return try #require(VideoFrame(payload: m.payload)).sequence } }
        }
        let first = try await shown(60)
        #expect(sender.timed == [first])
        sender.beside {}
        #expect(sender.timed == [])
        // The next one isn't timed either, and only its answer ends it.
        let second = try await shown(90)
        sender.confirm(first)
        #expect(sender.timed == [])
        sender.confirm(second)
        let third = try await shown(120)
        #expect(sender.timed == [third])
        viewer.close()
    }

    /// A Windows viewer without HEVC, watching a 5K screen: the picture changes to H.264, scaled to what its decoders can show.
    @Test func aViewerCanAskForH264() async throws {
        let (near, far) = try await connectedPair()
        async let v = SecureChannel.connect(over: near)
        async let h = SecureChannel.accept(over: far)
        let (viewer, host) = try await (v, h)
        viewer.allowLargeFrames(); host.allowLargeFrames()
        let sender = VideoSender(encoder: try VideoEncoder(width: 5120, height: 2880), channel: host)
        func next() async throws -> VideoConfig {
            while true { let m = try await viewer.receive(); if m.type == .videoConfig { return try m.payload.decoded() } }
        }
        sender.submit(picture(5120, 2880, shade: 90))
        let usual = try await next()
        #expect(usual.codec == "hevc" && usual.width == 5120 && usual.height == 2880 && usual.parameterSets.count == 3)

        try sender.use(VideoRequest(codecs: ["av9", "h264", "hevc"]))   // the screen is still: the last picture comes again
        let asked = try await next()
        #expect(asked.codec == "h264" && asked.width == 4096 && asked.height == 2304 && asked.parameterSets.count == 2)
        var assembler = VideoAssembler()
        try assembler.configure(asked)
        let frame = try #require(VideoFrame(payload: try await viewer.receive().payload))
        #expect(frame.isKeyframe)
        let sample = try #require(try assembler.sample(frame))
        var decoder: VTDecompressionSession?
        VTDecompressionSessionCreate(allocator: nil, formatDescription: sample.formatDescription!, decoderSpecification: nil,
                                     imageBufferAttributes: nil, outputCallback: nil, decompressionSessionOut: &decoder)
        let seen = Codes()
        VTDecompressionSessionDecodeFrame(try #require(decoder), sampleBuffer: sample, flags: [], infoFlagsOut: nil) { status, _, image, _, _ in
            if status == noErr, let image { seen.add("\(CVPixelBufferGetWidth(image))x\(CVPixelBufferGetHeight(image))") }
        }
        VTDecompressionSessionWaitForAsynchronousFrames(decoder!)
        #expect(seen.all == ["4096x2304"])
        #expect(throws: ChannelError.self) { try sender.use(VideoRequest(codecs: ["av9"])) }
        viewer.close()
    }

    /// A PC sends H.264 until its graphics card is ready for HEVC, and goes back when that fails. What shows the pictures takes both in turns.
    @Test @MainActor func aComputerMayChangeTheCodecInTheMiddle() async throws {
        let layer = AVSampleBufferDisplayLayer(), renderer = layer.sampleBufferRenderer
        var assembler = VideoAssembler(), sequence: UInt32 = 0
        for codec in [VideoCodec.h264, .hevc, .h264] {
            let encoder = try VideoEncoder(width: 1280, height: 720, codec: codec)
            for (index, shade) in [UInt8(60), 120, 180].enumerated() {
                let image = picture(1280, 720, shade: shade)
                let made = try #require(try await withCheckedThrowingContinuation { (answer: CheckedContinuation<VideoEncoder.Output?, any Error>) in
                    do { try encoder.encode(image, keyframe: index == 0) { answer.resume(returning: $0) } } catch { answer.resume(throwing: error) }
                })
                #expect(made.isKeyframe == (index == 0))
                if made.isKeyframe { try assembler.configure(made.config) }
                sequence += 1
                let frame = VideoFrame(sequence: sequence, isKeyframe: made.isKeyframe, data: made.data)
                renderer.enqueue(try #require(try assembler.sample(frame)))
                try await Task.sleep(for: .milliseconds(100))
                #expect(renderer.status != .failed && !renderer.requiresFlushToResumeDecoding, "\(codec) \(index): \(String(describing: renderer.error))")
            }
        }
        #expect(renderer.status == .rendering)
    }

    @Test func frameBytesFollowTheProtocol() throws {
        let frame = VideoFrame(sequence: 0x01020304, isKeyframe: true, data: Data([9, 8]))
        #expect(frame.payload == Data([1, 2, 3, 4, 1, 9, 8]))
        #expect(VideoFrame(payload: frame.payload)?.sequence == 0x01020304)
        #expect(VideoFrame(payload: Data([1, 2, 3])) == nil)
    }

    @Test func keyCodesMapBothWays() {
        for code in UInt16(0)..<128 { if let usage = MacKeyCodes.usage(forKeyCode: code) { #expect(MacKeyCodes.keyCode(forUsage: usage) == code) } }
        #expect(MacKeyCodes.usage(forKeyCode: 0x00) == 0x04) // A
        #expect(MacKeyCodes.usage(forKeyCode: 0x37) == 0xE3) // left Command
    }
}
