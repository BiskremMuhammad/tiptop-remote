import Foundation
import Observation
import RemoteKit

/// One open device. Leaving ends it; opening again asks again.
@MainActor @Observable
final class RemoteSession {
    let name: String
    private(set) var hasPicture = false
    private(set) var status = ""
    /// Draws the picture and turns the person's hands into messages. Each platform has its own.
    let screen: RemoteScreenView
    let clipboard: ClipboardSync
    let files: SharedFiles

    @ObservationIgnored var onEnd: ((String?) -> Void)?
    @ObservationIgnored private let channel: SecureChannel
    @ObservationIgnored private let meter = Meter()
    @ObservationIgnored private var reader: Task<Void, Never>?
    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private var idle: IdleClose?
    @ObservationIgnored private var ended = false

    init(channel: SecureChannel, name: String) {
        self.channel = channel; self.name = name
        screen = RemoteScreenView(channel: channel)
        clipboard = ClipboardSync(channel: channel, sendsCurrent: true)
        files = SharedFiles(channel: channel, computer: name)
        screen.start(clipboard)
        idle = IdleClose { [weak self] reason in
            // A big file may take longer than the person stays. It asks again in a few seconds.
            guard let self, reason == nil || !files.isBusy else { return }
            end(reason)
        }
        ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        read()
    }

    func leave() { end(nil) }

    private func end(_ reason: String?) {
        guard !ended else { return }
        ended = true
        ticker?.invalidate()
        idle?.stop()
        clipboard.stop()
        files.close()
        screen.stop()
        channel.close()
        reader?.cancel()
        onEnd?(reason)
    }

    private func read() {
        let renderer = screen.renderer, transfers = files.transfers
        reader = Task.detached(priority: .userInitiated) { [channel, meter, weak self] in
            var assembler = VideoAssembler()
            var shown = false
            do {
                while true {
                    let (type, payload) = try await channel.receive()
                    switch type {
                    case .videoConfig:
                        let config = try JSONDecoder().decode(VideoConfig.self, from: payload)
                        try assembler.configure(config)
                        await self?.screen.setPictureSize(CGSize(width: config.width, height: config.height))
                    case .videoFrame:
                        guard let frame = VideoFrame(payload: payload) else { throw ChannelError.malformed }
                        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
                            renderer.flush()
                            try channel.send(.keyframeRequest)
                        }
                        if let sample = try assembler.sample(frame) {
                            renderer.enqueue(sample)
                            if !shown { shown = true; await self?.pictureArrived() }
                        }
                        try channel.send(.videoAck, json: VideoAck(sequence: frame.sequence))
                        meter.countFrame()
                    case .noPicture:
                        let why = try JSONDecoder().decode(NoPicture.self, from: payload)
                        await self?.end(why.isAllowed ? "That computer couldn’t show its screen. Try again." : "Tiptop isn’t allowed to show that computer’s screen. Allow it there, in Tiptop’s settings.")
                        return
                    case .pong: meter.countPong(payload)
                    case .clipboard: await self?.clipboard.receive(try JSONDecoder().decode(Clipboard.self, from: payload))
                    default: guard try transfers.receive(type, payload) else { throw ChannelError.unexpected(type) }
                    }
                }
            } catch {
                await self?.end("The connection to that computer ended.")
            }
        }
    }

    private func pictureArrived() { hasPicture = true }

    private func tick() {
        try? channel.send(.ping, Meter.stamp())
        status = meter.summary()
    }
}

/// Frames per second and network round trip, for the bar above the picture.
private final class Meter: @unchecked Sendable {
    private let lock = NSLock()
    private var frames = 0
    private var roundTrip: Double?

    static func stamp() -> Data { withUnsafeBytes(of: DispatchTime.now().uptimeNanoseconds) { Data($0) } }
    func countFrame() { lock.withLock { frames += 1 } }
    func countPong(_ payload: Data) {
        guard payload.count == 8 else { return }
        let sent = payload.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }, now = DispatchTime.now().uptimeNanoseconds
        if now > sent { lock.withLock { roundTrip = Double(now - sent) / 1_000_000 } }
    }
    func summary() -> String {
        lock.withLock {
            defer { frames = 0 }
            return roundTrip.map { String(format: "%d fps · %.0f ms", frames, $0) } ?? ""
        }
    }
}

/// "Alt works as Command": on a Windows keyboard, Alt sits where Command does on a Mac.
enum KeySwap {
    static let setting = "altIsCommand"
    static var isOn: Bool { UserDefaults.standard.bool(forKey: setting) }
    static func swap(_ usage: UInt16) -> UInt16 {
        switch usage { case 0xE2: 0xE3; case 0xE3: 0xE2; case 0xE6: 0xE7; case 0xE7: 0xE6; default: usage }
    }
}
