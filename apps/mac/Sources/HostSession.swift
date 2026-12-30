import AppKit
import IOKit.pwr_mgt
import RemoteKit
import ScreenCaptureKit
import os

/// One authenticated viewer: sends this Mac's main display and applies its input.
final class HostSession: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let channel: SecureChannel
    private let captureQueue = DispatchQueue(label: "tiptop.capture", qos: .userInteractive)
    private var sender: VideoSender?

    private let ended = OSAllocatedUnfairLock(initialState: false)

    /// True once the screen is being sent. False once at the end, always, when nothing can be typed any more.
    private let isSending: @MainActor (Bool) -> Void

    init(channel: SecureChannel, isSending: @escaping @MainActor (Bool) -> Void) { self.channel = channel; self.isSending = isSending }

    /// Takes effect at once: closing lets the last bytes out first, and nothing more may be shown or typed meanwhile.
    func end() { ended.withLock { $0 = true }; channel.close() }
    private var isOver: Bool { ended.withLock { $0 } }

    /// Returns when the viewer leaves or something breaks.
    func run() async {
        var awake: IOPMAssertionID = 0, activity: IOPMAssertionID = 0
        IOPMAssertionDeclareUserActivity("Tiptop viewer connected" as CFString, kIOPMUserActiveRemote, &activity)
        IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleDisplaySleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                    "Tiptop viewer connected" as CFString, &awake)
        var capture: Capture?
        let files = FileTransfers(channel: channel, isHost: true, inbox: Inbox.folder) { progress in
            if case .stopped(let why) = progress.state { log.info("Files stopped: \(why.localizedDescription, privacy: .public)") }
        }
        defer { files.close() }
        let clipboard = await ClipboardSync(channel: channel, sendsCurrent: false) { files.copied($0) }
        do {
            let started: Capture
            do {
                // macOS doesn't always answer. Nobody should wait for that, and the menu shouldn't say that somebody is viewing.
                started = try await giveUp(after: .seconds(10), late: { try? await $0.stream.stopCapture() }) { try await self.startCapture() }
            } catch {
                sayNoPicture()
                // What starts too late must show nothing.
                end()
                throw error
            }
            capture = started
            await isSending(true)
            let silence = Task { [channel] in await channel.closeWhenSilent() }
            defer { silence.cancel() }
            let input = InputInjector(display: started.display)
            defer { input.releaseAll() }
            while true {
                let (type, payload) = try await channel.receive()
                if isOver { throw StreamError.closed }
                switch type {
                case .videoAck: sender?.confirm(try decode(payload, VideoAck.self).sequence)
                case .keyframeRequest: sender?.requestKeyframe()
                case .videoRequest: try sender?.use(try decode(payload))
                case .pointer: input.move(try decode(payload))
                case .button: input.press(try decode(payload))
                case .scroll: input.scroll(try decode(payload))
                case .key: input.key(try decode(payload))
                case .text: input.type(try decode(payload))
                case .releaseAll: input.releaseAll()
                case .clipboard: await clipboard.receive(try decode(payload))
                case .ping: try channel.send(.pong, payload)
                case .showDisplay, .previewRequest: break // Not on a list, because this Mac sends none yet.
                default: guard try files.receive(type, payload) else { throw ChannelError.unexpected(type) }
                }
            }
        } catch {
            log.info("Session ended: \(error.forLog, privacy: .public)")
        }
        await isSending(false)
        channel.close()
        await clipboard.stop()
        // Nor does it always answer to this.
        if let capture { try? await giveUp(after: .seconds(3)) { try await capture.stream.stopCapture() } }
        IOPMAssertionRelease(awake)
        IOPMAssertionRelease(activity)
    }

    private func decode<T: Decodable>(_ payload: Data, _ type: T.Type = T.self) throws -> T { try JSONDecoder().decode(type, from: payload) }

    /// Otherwise the other device only sees that the connection ended.
    private func sayNoPicture() { try? channel.send(.noPicture, json: NoPicture(isAllowed: CGPreflightScreenCaptureAccess())) }

    private struct Capture: @unchecked Sendable { let stream: SCStream, display: CGDirectDisplayID }

    private func startCapture() async throws -> Capture {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        // Too late: macOS would show that this Mac is being recorded.
        guard !isOver else { throw StreamError.closed }
        guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) ?? content.displays.first else { throw StreamError.closed }
        let mode = CGDisplayCopyDisplayMode(display.displayID)
        // Encoders need even sizes.
        let width = (mode?.pixelWidth ?? display.width) & ~1, height = (mode?.pixelHeight ?? display.height) & ~1

        let sender = VideoSender(encoder: try VideoEncoder(width: width, height: height), channel: channel)
        self.sender = sender

        let configuration = SCStreamConfiguration()
        configuration.width = width
        configuration.height = height
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        configuration.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        configuration.colorSpaceName = CGColorSpace.sRGB
        configuration.colorMatrix = kCVImageBufferYCbCrMatrix_ITU_R_709_2
        configuration.queueDepth = 6
        // The viewer's own pointer moves with no delay; a second one in the picture would trail behind it.
        configuration.showsCursor = false

        let stream = SCStream(filter: SCContentFilter(display: display, excludingWindows: []), configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: captureQueue)
        try await stream.startCapture()
        return Capture(stream: stream, display: display.displayID)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !isOver, type == .screen, let image = sample.imageBuffer,
              let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let status = info[.status] as? Int, status == SCFrameStatus.complete.rawValue else { return }
        sender?.submit(image)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        log.error("Capture stopped: \(error.localizedDescription, privacy: .public)")
        sayNoPicture()
        channel.close()
    }
}
