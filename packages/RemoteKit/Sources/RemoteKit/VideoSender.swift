import CoreVideo
import Foundation

/// Encodes and sends the newest picture, never a backlog.
///
/// At most `window` frames may be unconfirmed by the viewer. While the window is full only the latest picture is kept,
/// so a slow network costs frame rate instead of building up delay.
public final class VideoSender: @unchecked Sendable {
    private let queue = DispatchQueue(label: "tiptop.video", qos: .userInteractive)
    private var encoder: VideoEncoder
    private let channel: SecureChannel
    private let window: Int

    private var sequence: UInt32 = 0
    private var unconfirmed: Set<UInt32> = []
    private var latest: CVPixelBuffer?
    private var latestIsSent = true
    private var needsKeyframe = true

    public init(encoder: VideoEncoder, channel: SecureChannel, window: Int = 3) {
        self.encoder = encoder; self.channel = channel; self.window = window
    }

    public func submit(_ image: CVPixelBuffer) {
        nonisolated(unsafe) let image = image
        queue.async { [self] in
            latest = image
            latestIsSent = false
            pump()
        }
    }

    public func confirm(_ sequence: UInt32) {
        queue.async { [self] in
            unconfirmed.remove(sequence)
            pump()
        }
    }

    public func requestKeyframe() {
        queue.async { [self] in
            // The screen may be still, so send the last picture again.
            needsKeyframe = true
            latestIsSent = false
            pump()
        }
    }

    /// Uses the first codec the viewer asks for that this device can make. Throws if there is none.
    public func use(_ request: VideoRequest) throws {
        try queue.sync {
            for codec in request.codecs.prefix(8).compactMap(VideoCodec.init) {
                if codec == encoder.codec { return }
                guard let other = try? VideoEncoder(width: encoder.source.width, height: encoder.source.height, codec: codec) else { continue }
                encoder = other
                needsKeyframe = true
                latestIsSent = false
                pump()
                return
            }
            throw ChannelError.malformed
        }
    }

    private func pump() {
        guard let latest, !latestIsSent, unconfirmed.count < window else { return }
        sequence &+= 1
        let number = sequence, keyframe = needsKeyframe
        unconfirmed.insert(number)
        latestIsSent = true
        needsKeyframe = false
        do {
            try encoder.encode(latest, keyframe: keyframe) { [weak self, channel] output in
                guard let output else { self?.dropped(number, keyframe: keyframe); return }
                if output.isKeyframe { try? channel.send(.videoConfig, json: output.config) }
                try? channel.send(.videoFrame, VideoFrame(sequence: number, isKeyframe: output.isKeyframe, data: output.data).payload)
            }
        } catch {
            dropped(number, keyframe: keyframe)
        }
    }

    private func dropped(_ number: UInt32, keyframe: Bool) {
        queue.async { [self] in
            unconfirmed.remove(number)
            if keyframe { needsKeyframe = true }
        }
    }
}
