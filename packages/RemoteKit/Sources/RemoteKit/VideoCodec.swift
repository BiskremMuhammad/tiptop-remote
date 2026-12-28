import CoreMedia
import Foundation
import VideoToolbox

public enum VideoError: LocalizedError {
    case codec(OSStatus)
    public var errorDescription: String? { if case .codec(let status) = self { "Video failed (\(status))." } else { nil } }
}

private func check(_ status: OSStatus) throws { if status != noErr { throw VideoError.codec(status) } }

/// Every device can make and show H.264. HEVC looks better at the same size, so it is the usual choice.
public enum VideoCodec: String, Sendable {
    case hevc, h264

    fileprivate var type: CMVideoCodecType { self == .hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264 }
    fileprivate var profile: CFString { self == .hevc ? kVTProfileLevel_HEVC_Main_AutoLevel : kVTProfileLevel_H264_High_AutoLevel }

    /// The picture size to use for a screen. H.264 decoders stop at 4096 x 2304, so bigger screens are scaled down for it.
    func fit(_ width: Int, _ height: Int) -> (width: Int, height: Int) {
        let scale = self == .hevc ? 1 : min(1, 4096 / Double(width), 2304 / Double(height))
        return (Int(Double(width) * scale) & ~1, Int(Double(height) * scale) & ~1)
    }
}

/// Hardware video, tuned for delay: real time, no frame reordering, nothing held back.
public class VideoEncoder: @unchecked Sendable {
    public struct Output: Sendable { public let isKeyframe: Bool; public let config: VideoConfig; public let data: Data }

    private let session: VTCompressionSession
    public let codec: VideoCodec
    /// The most that pictures take, in bits a second.
    public static let mostBits = 40_000_000
    /// The size of the screen. The encoder scales the picture itself when the codec can't be that big.
    let source: (width: Int, height: Int)
    private let width: Int, height: Int
    private var bitsPerSecond: Int
    /// The time of the last picture as the encoder knows it, and how it differs from the clock.
    private var lastTime = CMTime.zero, saved = CMTime.zero

    public init(width: Int, height: Int, codec: VideoCodec = .hevc, framesPerSecond: Int = 60, bitsPerSecond: Int = mostBits) throws {
        self.codec = codec
        source = (width, height)
        let (width, height) = codec.fit(width, height)
        self.width = width; self.height = height; self.bitsPerSecond = bitsPerSecond
        var created: VTCompressionSession?
        try check(VTCompressionSessionCreate(allocator: nil, width: Int32(width), height: Int32(height), codecType: codec.type,
                                             encoderSpecification: nil, imageBufferAttributes: nil, compressedDataAllocator: nil,
                                             outputCallback: nil, refcon: nil, compressionSessionOut: &created))
        session = created!
        for (key, value) in [
            (kVTCompressionPropertyKey_RealTime, true),
            (kVTCompressionPropertyKey_AllowFrameReordering, false),
            (kVTCompressionPropertyKey_ProfileLevel, codec.profile),
            (kVTCompressionPropertyKey_ExpectedFrameRate, framesPerSecond),
            (kVTCompressionPropertyKey_AverageBitRate, bitsPerSecond),
            // Keyframes are big and cause a hitch; the viewer asks when it needs one.
            (kVTCompressionPropertyKey_MaxKeyFrameInterval, 100_000),
        ] as [(CFString, Any)] {
            try check(VTSessionSetProperty(session, key: key, value: value as CFTypeRef))
        }
        // Not every encoder supports these, and it works without them.
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality, value: kCFBooleanTrue)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxFrameDelayCount, value: 0 as CFNumber)
        try check(VTCompressionSessionPrepareToEncodeFrames(session))
    }

    deinit { VTCompressionSessionInvalidate(session) }

    /// From the next picture on. The encoder keeps running, so this costs no keyframe. Not while another thread calls `encode`.
    func aim(at bitsPerSecond: Int) {
        guard bitsPerSecond != self.bitsPerSecond else { return }
        self.bitsPerSecond = bitsPerSecond
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: bitsPerSecond as CFNumber)
    }

    /// The encoder saves up its bits while no picture comes, and then makes a huge one. With `evenly` it never sees more than a
    /// sixtieth of a second go by. The viewer doesn't get these times.
    private func time(evenly: Bool) -> CMTime {
        let clock = CMClockGetTime(CMClockGetHostTimeClock()), most = CMTime(value: 1, timescale: 60)
        let gap = clock - saved - lastTime
        if evenly, lastTime != .zero, gap > most { saved = saved + gap - most }
        lastTime = clock - saved
        return lastTime
    }

    /// `completion` gets nil when the encoder dropped the frame. It may run on any thread.
    public func encode(_ image: CVImageBuffer, keyframe: Bool, evenly: Bool = false, completion: @escaping @Sendable (Output?) -> Void) throws {
        let options = keyframe ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        try check(VTCompressionSessionEncodeFrame(session, imageBuffer: image, presentationTimeStamp: time(evenly: evenly),
                                                  duration: .invalid, frameProperties: options, infoFlagsOut: nil) { [codec, width, height] status, _, sample in
            completion(status == noErr ? sample.flatMap { Self.output($0, codec: codec, width: width, height: height) } : nil)
        })
    }

    private static func output(_ sample: CMSampleBuffer, codec: VideoCodec, width: Int, height: Int) -> Output? {
        guard let block = sample.dataBuffer, let format = sample.formatDescription else { return nil }
        var data = Data(count: block.dataLength)
        guard data.withUnsafeMutableBytes({ CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) }) == noErr else { return nil }
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
        let isKeyframe = !(attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false)

        let read = codec == .hevc ? CMVideoFormatDescriptionGetHEVCParameterSetAtIndex : CMVideoFormatDescriptionGetH264ParameterSetAtIndex
        var count = 0
        _ = read(format, 0, nil, nil, &count, nil)
        let sets = (0..<count).compactMap { index -> Data? in
            var pointer: UnsafePointer<UInt8>?, size = 0
            _ = read(format, index, &pointer, &size, nil, nil)
            return pointer.map { Data(bytes: $0, count: size) }
        }
        return Output(isKeyframe: isKeyframe, config: VideoConfig(codec: codec.rawValue, width: width, height: height, parameterSets: sets), data: data)
    }
}

/// Turns received video back into sample buffers a display layer can decode.
public struct VideoAssembler {
    private var format: CMVideoFormatDescription?
    public init() {}

    public mutating func configure(_ config: VideoConfig) throws {
        guard let codec = VideoCodec(rawValue: config.codec), !config.parameterSets.isEmpty, config.parameterSets.allSatisfy({ !$0.isEmpty }) else { throw ChannelError.malformed }
        let sets = config.parameterSets.map { $0 as NSData }
        try withExtendedLifetime(sets) {
            let pointers = sets.map { $0.bytes.assumingMemoryBound(to: UInt8.self) }, sizes = sets.map(\.length)
            try check(codec == .hevc
                ? CMVideoFormatDescriptionCreateFromHEVCParameterSets(allocator: nil, parameterSetCount: sets.count, parameterSetPointers: pointers,
                                                                      parameterSetSizes: sizes, nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &format)
                : CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: nil, parameterSetCount: sets.count, parameterSetPointers: pointers,
                                                                      parameterSetSizes: sizes, nalUnitHeaderLength: 4, formatDescriptionOut: &format))
        }
    }

    public func sample(_ frame: VideoFrame) throws -> CMSampleBuffer? {
        guard let format else { return nil }
        var block: CMBlockBuffer?
        try check(CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: frame.data.count, blockAllocator: nil, customBlockSource: nil,
                                                     offsetToData: 0, dataLength: frame.data.count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block))
        try check(frame.data.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block!, offsetIntoDestination: 0, dataLength: $0.count) })
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
        var size = frame.data.count
        var sample: CMSampleBuffer?
        try check(CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 1,
                                            sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample))
        if let sample, let list = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) {
            let first = unsafeBitCast(CFArrayGetValueAtIndex(list, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(first, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sample
    }
}
