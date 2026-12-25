import CoreMedia
import Foundation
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
    @Test(arguments: [VideoCodec.hevc, .h264]) func picturesSurviveTheWholeTripQuickly(codec: VideoCodec) async throws {
        let (near, far) = try await connectedPair()
        async let v = SecureChannel.connect(over: near)
        async let h = SecureChannel.accept(over: far)
        let (viewer, host) = try await (v, h)
        viewer.allowLargeFrames(); host.allowLargeFrames()
        let sender = VideoSender(encoder: try VideoEncoder(width: 3024, height: 1964, codec: codec), channel: host)
        let acks = Task { while let m = try? await host.receive() { if m.type == .videoAck { sender.confirm(try m.payload.decoded(as: VideoAck.self).sequence) } } }

        var assembler = VideoAssembler(), decoder: VTDecompressionSession?, times: [Duration] = []
        for shade in stride(from: UInt8(40), to: 220, by: 6) {
            let started = ContinuousClock.now
            sender.submit(picture(3024, 1964, shade: shade))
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
                let luma = Codes()
                VTDecompressionSessionDecodeFrame(try #require(decoder), sampleBuffer: sample, flags: [], infoFlagsOut: nil) { status, _, image, _, _ in
                    guard status == noErr, let image else { return }
                    CVPixelBufferLockBaseAddress(image, .readOnly)
                    luma.add(String(CVPixelBufferGetBaseAddressOfPlane(image, 0)!.load(fromByteOffset: 2000, as: UInt8.self)))
                    CVPixelBufferUnlockBaseAddress(image, .readOnly)
                }
                VTDecompressionSessionWaitForAsynchronousFrames(decoder!)
                times.append(ContinuousClock.now - started)
                let seen = try #require(luma.all.first.flatMap(Int.init))
                #expect(abs(seen - Int(shade)) <= 4)
                try viewer.send(.videoAck, json: VideoAck(sequence: frame.sequence))
                break
            }
        }
        let sorted = times.sorted()
        print("\(codec) picture to decoded: median \(sorted[sorted.count / 2]), worst after first \(times.dropFirst().max()!)")
        #expect(sorted[sorted.count / 2] < .milliseconds(60))
        viewer.close(); _ = try await acks.value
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
