import CoreVideo
import Foundation

/// Encodes and sends the newest picture, never a backlog.
///
/// At most `window` frames may be unconfirmed by the viewer. While the window is full only the latest picture is kept,
/// so a slow network costs frame rate instead of building up delay.
///
/// Moving pictures leave something out. Once the screen stands still, the same picture is
/// sent again and again, each a little sharper, until something new comes.
public final class VideoSender: @unchecked Sendable {
    private let queue = DispatchQueue(label: "tiptop.video", qos: .userInteractive)
    private var encoder: VideoEncoder
    private let channel: SecureChannel
    private let window: Int

    private var sequence: UInt32 = 0
    private var unconfirmed: Set<UInt32> = []
    /// When each of them left. Repeats aren't in it: they may be bigger than the line can take.
    private var left: [UInt32: Double] = [:]
    private var latest: CVPixelBuffer?
    private var latestIsSent = true
    private var needsKeyframe = true
    /// How often the last picture was sent again because the encoder dropped it.
    private var tries = 0
    static let mostTries = 20
    private let pause: DispatchTimeInterval
    /// For all of them together, because a broken encoder may take a second to fail.
    private let trying: Duration
    private var droppedSince: ContinuousClock.Instant?

    static let stillAfter = 0.1
    private let isRelay: Bool
    private var line: NarrowLine
    var isNarrow: Bool { queue.sync { line.isNarrow } }
    /// Goes up with every new picture, so that repeats of an older one stop.
    private var version = 0
    private var repeats = Repeats()
    /// Tests that look at single pictures set it to 0, before the first one.
    var repeatsForEach = Repeats.forEach

    public convenience init(encoder: VideoEncoder, channel: SecureChannel, window: Int = 3) {
        self.init(encoder: encoder, channel: channel, window: window, pause: .milliseconds(100))
    }
    init(encoder: VideoEncoder, channel: SecureChannel, window: Int, pause: DispatchTimeInterval, trying: Duration = .seconds(5)) {
        self.encoder = encoder; self.channel = channel; self.window = window; self.pause = pause; self.trying = trying
        let mostBits = min(channel.mostBits, VideoEncoder.mostBits)
        isRelay = mostBits < VideoEncoder.mostBits
        line = NarrowLine(mostBits: mostBits)
    }

    public func submit(_ image: CVPixelBuffer) {
        nonisolated(unsafe) let image = image
        queue.async { [self] in
            latest = image
            sendLatest()
        }
    }

    public func confirm(_ sequence: UInt32) {
        // Now, not when the queue has time: an encoder may keep it waiting.
        let now = Self.now
        queue.async { [self] in
            unconfirmed.remove(sequence)
            if let left = left.removeValue(forKey: sequence) { line.confirmed(after: now - left, at: now) }
            pump()
        }
    }

    public func requestKeyframe() {
        queue.async { [self] in
            // The screen may be still, so send the last picture again.
            needsKeyframe = true
            sendLatest()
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
                sendLatest()
                return
            }
            throw ChannelError.malformed
        }
    }

    private func sendLatest() {
        latestIsSent = false
        (tries, droppedSince) = (0, nil)
        version += 1
        pump()
    }

    private func pump() {
        guard let latest, !latestIsSent, unconfirmed.count < window else { return }
        latestIsSent = true
        send(latest, bits: line.bitsPerSecond, version: version)
    }

    /// Always leaves a place for a picture with something new.
    private func sharpen(_ version: Int) {
        guard version == self.version, let latest, let wait = repeats.wait(at: Self.now) else { return }
        if wait == 0, unconfirmed.count < window - 1 {
            repeats.take(at: Self.now)
            // Nothing else needs the line now.
            send(latest, bits: VideoEncoder.mostBits)
        }
        queue.asyncAfter(deadline: .now() + max(wait, 1.0 / 60)) { [weak self] in self?.sharpen(version) }
    }

    private static var now: Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }

    private func made(_ number: UInt32, _ version: Int) {
        let now = Self.now
        queue.async { [self] in
            if unconfirmed.contains(number) { left[number] = now }
            repeats.earn(repeatsForEach)
            queue.asyncAfter(deadline: .now() + Self.stillAfter) { [weak self] in self?.sharpen(version) }
        }
    }

    /// `version` is only given for a new picture, not for a repeat.
    private func send(_ image: CVPixelBuffer, bits: Int, version: Int? = nil) {
        sequence &+= 1
        let number = sequence, keyframe = needsKeyframe
        unconfirmed.insert(number)
        needsKeyframe = false
        encoder.aim(at: bits)
        do {
            try encoder.encode(image, keyframe: keyframe, evenly: isRelay && version != nil) { [weak self, channel] output in
                guard let output else { self?.dropped(number, keyframe: keyframe, isRepeat: version == nil); return }
                if let version { self?.made(number, version) }
                if output.isKeyframe { try? channel.send(.videoConfig, json: output.config) }
                try? channel.send(.videoFrame, VideoFrame(sequence: number, isKeyframe: output.isKeyframe, data: output.data).payload)
            }
        } catch {
            dropped(number, keyframe: keyframe, isRepeat: version == nil)
        }
    }

    private func dropped(_ number: UInt32, keyframe: Bool, isRepeat: Bool) {
        queue.async { [self] in
            unconfirmed.remove(number)
            if keyframe { needsKeyframe = true }
            // The next repeat is due soon anyway.
            if isRepeat { return pump() }
            // A newer one waits for this place.
            guard latestIsSent else { return pump() }
            // On a still screen no newer one comes, and the viewer would see nothing.
            let now = ContinuousClock.now, since = droppedSince ?? now
            droppedSince = since
            guard number == sequence, tries < Self.mostTries, now - since < trying else { return }
            tries += 1
            queue.asyncAfter(deadline: .now() + pause) { [weak self] in
                guard let self, latestIsSent, number == sequence else { return }
                latestIsSent = false
                pump()
            }
        }
    }
}

/// How often a still picture comes again. Every new picture earns some, and a long movement earns many. It doesn't go by size: small
/// pictures leave something out too, and a cursor on a sharp page can take as much as a whole line of text. Ten make a page sharp that
/// jumped once.
///
/// They come out of a store that fills up slowly, because a cursor may blink for hours. What is owed waits for it. Times are in seconds.
struct Repeats {
    static let forEach = 10, most = 90, eachSecond = 5.0
    private(set) var owed = 0
    private var store = Double(most), filled = 0.0

    mutating func earn(_ count: Int = forEach) { owed = min(Self.most, owed + count) }

    /// How long until the store has one. `nil`: nothing is owed.
    func wait(at now: Double) -> Double? { owed > 0 ? max(0, (1 - filledStore(at: now)) / Self.eachSecond) : nil }

    mutating func take(at now: Double) {
        store = filledStore(at: now) - 1
        filled = now
        owed -= 1
    }

    private func filledStore(at now: Double) -> Double { min(Double(Self.most), store + (now - filled) * Self.eachSecond) }
}
