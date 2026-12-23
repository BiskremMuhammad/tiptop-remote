import CoreMedia
import Foundation
import VideoToolbox

public enum VideoError: LocalizedError {
    case codec(OSStatus)
    public var errorDescription: String? { if case .codec(let status) = self { "Video failed (\(status))." } else { nil } }
}

private func check(_ status: OSStatus) throws { if status != noErr { throw VideoError.codec(status) } }

/// Hardware HEVC, tuned for delay: real time, no frame reordering, nothing held back.
public final class VideoEncoder: @unchecked Sendable {
    public struct Output: Sendable { public let isKeyframe: Bool; public let config: VideoConfig; public let data: Data }

    private let session: VTCompressionSession
    private let width: Int, height: Int

    public init(width: Int, height: Int, framesPerSecond: Int = 60, bitsPerSecond: Int = 40_000_000) throws {
        self.width = width; self.height = height
        var created: VTCompressionSession?
        try check(VTCompressionSessionCreate(allocator: nil, width: Int32(width), height: Int32(height), codecType: kCMVideoCodecType_HEVC,
                                             encoderSpecification: nil, imageBufferAttributes: nil, compressedDataAllocator: nil,
                                             outputCallback: nil, refcon: nil, compressionSessionOut: &created))
        session = created!
        for (key, value) in [
            (kVTCompressionPropertyKey_RealTime, true),
            (kVTCompressionPropertyKey_AllowFrameReordering, false),
            (kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_HEVC_Main_AutoLevel),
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

    /// `completion` gets nil when the encoder dropped the frame. It may run on any thread.
    public func encode(_ image: CVImageBuffer, keyframe: Bool, completion: @escaping @Sendable (Output?) -> Void) throws {
        let options = keyframe ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        try check(VTCompressionSessionEncodeFrame(session, imageBuffer: image, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                                  duration: .invalid, frameProperties: options, infoFlagsOut: nil) { [width, height] status, _, sample in
            completion(status == noErr ? sample.flatMap { Self.output($0, width: width, height: height) } : nil)
        })
    }

    private static func output(_ sample: CMSampleBuffer, width: Int, height: Int) -> Output? {
        guard let block = sample.dataBuffer, let format = sample.formatDescription else { return nil }
        var data = Data(count: block.dataLength)
        guard data.withUnsafeMutableBytes({ CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) }) == noErr else { return nil }
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
        let isKeyframe = !(attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false)

        var count = 0
        CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(format, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil,
                                                           parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil)
        let sets = (0..<count).compactMap { index -> Data? in
            var pointer: UnsafePointer<UInt8>?, size = 0
            CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(format, parameterSetIndex: index, parameterSetPointerOut: &pointer,
                                                               parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
            return pointer.map { Data(bytes: $0, count: size) }
        }
        return Output(isKeyframe: isKeyframe, config: VideoConfig(codec: "hevc", width: width, height: height, parameterSets: sets), data: data)
    }
}

/// Turns received video back into sample buffers a display layer can decode.
public struct VideoAssembler {
    private var format: CMVideoFormatDescription?
    public init() {}

    public mutating func configure(_ config: VideoConfig) throws {
        guard config.codec == "hevc", !config.parameterSets.isEmpty, config.parameterSets.allSatisfy({ !$0.isEmpty }) else { throw ChannelError.malformed }
        let sets = config.parameterSets.map { $0 as NSData }
        try withExtendedLifetime(sets) {
            try check(CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                allocator: nil, parameterSetCount: sets.count, parameterSetPointers: sets.map { $0.bytes.assumingMemoryBound(to: UInt8.self) },
                parameterSetSizes: sets.map(\.length), nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &format))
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
