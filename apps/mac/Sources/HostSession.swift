import AppKit
import IOKit.pwr_mgt
import RemoteKit
import ScreenCaptureKit
import os

/// One authenticated viewer: sends one of this Mac's displays and applies its input.
final class HostSession: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let channel: SecureChannel
    private let captureQueue = DispatchQueue(label: "tiptop.capture", qos: .userInteractive)

    /// The pictures of one display.
    private struct Capture: @unchecked Sendable { let stream: SCStream, display: CGDirectDisplayID, width: Int, height: Int }
    /// What changes together when another display is shown, so all of it is behind one lock.
    private struct Desk {
        var displays: HostDisplays
        let input: InputInjector
        /// Whose pictures go out, and the one that only starts, until its first picture.
        var live: Capture?, next: (id: DisplayID, capture: Capture)?
        var sender: VideoSender?
        /// Answers with small pictures of the displays.
        var small: PreviewAnswers?
        /// Nothing may be shown or typed any more.
        var isClosed = false
    }
    private let lock = NSLock()
    private var desk: Desk?

    private let ended = OSAllocatedUnfairLock(initialState: false)

    /// True once the screen is being sent. False once at the end, always, when nothing can be typed any more.
    private let isSending: @MainActor (Bool) -> Void

    init(channel: SecureChannel, isSending: @escaping @MainActor (Bool) -> Void) { self.channel = channel; self.isSending = isSending }

    /// Takes effect at once: closing lets the last bytes out first, and nothing more may be shown or typed meanwhile.
    func end() { ended.withLock { $0 = true }; channel.close() }
    private var isOver: Bool { ended.withLock { $0 } }
    private static var now: Double { ProcessInfo.processInfo.systemUptime }

    /// Returns when the viewer leaves or something breaks.
    func run() async {
        var awake: IOPMAssertionID = 0, activity: IOPMAssertionID = 0
        IOPMAssertionDeclareUserActivity("Tiptop viewer connected" as CFString, kIOPMUserActiveRemote, &activity)
        IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleDisplaySleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                    "Tiptop viewer connected" as CFString, &awake)
        let files = FileTransfers(channel: channel, isHost: true, inbox: Inbox.folder) { progress in
            if case .stopped(let why) = progress.state { log.info("Files stopped: \(why.localizedDescription, privacy: .public)") }
        }
        defer { files.close() }
        let clipboard = await ClipboardSync(channel: channel, sendsCurrent: false) { files.copied($0) }
        do {
            do {
                // macOS doesn't always answer. Nobody should wait for that, and the menu shouldn't say that somebody is viewing.
                try await giveUp(after: .seconds(10)) { try await self.begin() }
            } catch {
                sayNoPicture()
                // What starts too late must show nothing.
                end()
                throw error
            }
            await isSending(true)
            let silence = Task { [channel] in await channel.closeWhenSilent() }
            defer { silence.cancel() }
            let looking = Task { [weak self] in
                while !Task.isCancelled {
                    try await Task.sleep(for: .milliseconds(250))
                    self?.look()
                }
            }
            defer { looking.cancel() }
            while true {
                let (type, payload) = try await channel.receive()
                if isOver { throw StreamError.closed }
                switch type {
                case .videoAck:
                    let sequence = try decode(payload, VideoAck.self).sequence
                    change { if $0.sender?.confirm(sequence) == true { $0.displays.confirmed() }; return [] }
                case .keyframeRequest: change { $0.sender?.requestKeyframe(); return [] }
                case .videoRequest: try lock.withLock { desk?.sender }?.use(try decode(payload))
                case .showDisplay: if let wish = ShowDisplay.read(payload) { change { $0.displays.show(wish.id, at: Self.now) } }
                case .pointer: let pointer: Pointer = try decode(payload); input { if $0.displays.accepts(pointer.display) { $0.input.move(pointer) } }
                case .scroll: let scroll: Scroll = try decode(payload); input { if $0.displays.accepts(scroll.display) { $0.input.scroll(scroll) } }
                case .button:
                    let button: Button = try decode(payload)
                    input {
                        if !button.down { $0.input.press(button, isHere: $0.displays.accepts(button.display)) }
                        else if $0.displays.accepts(button: button.button, on: button.display) { $0.input.press(button) }
                    }
                case .key: let key: Key = try decode(payload); input { if !key.down || $0.displays.acceptsTyping { $0.input.key(key) } }
                case .text: let text: Typed = try decode(payload); input { if $0.displays.acceptsTyping { $0.input.type(text) } }
                case .releaseAll: input { $0.input.releaseAll() }
                case .clipboard: await clipboard.receive(try decode(payload))
                case .ping: try channel.send(.pong, payload)
                case .previewRequest:
                    if let id = PreviewRequest.read(payload)?.id { lock.withLock { desk?.displays.isListed(id) == true ? desk?.small : nil }?.wish(id) }
                default: guard try files.receive(type, payload) else { throw ChannelError.unexpected(type) }
                }
            }
        } catch {
            log.info("Session ended: \(error.forLog, privacy: .public)")
        }
        // Also when the viewer left by itself: a capture that starts only now stops again.
        end()
        let captures = lock.withLock { () -> [Capture] in
            guard let old = desk else { return [] }
            old.input.releaseAll()
            desk?.isClosed = true
            desk?.sender = nil
            desk?.small?.stop()
            desk?.small = nil
            return [old.live, old.next?.capture].compactMap { $0 }
        }
        await isSending(false)
        channel.close()
        await clipboard.stop()
        for capture in captures { await Self.stop(capture.stream) }
        IOPMAssertionRelease(awake)
        IOPMAssertionRelease(activity)
    }

    private func decode<T: Decodable>(_ payload: Data, _ type: T.Type = T.self) throws -> T { try JSONDecoder().decode(type, from: payload) }

    /// Otherwise the other device only sees that the connection ended.
    private func sayNoPicture() { try? channel.send(.noPicture, json: NoPicture(isAllowed: CGPreflightScreenCaptureAccess())) }

    // MARK: The displays

    private func input(_ act: (inout Desk) -> Void) { change { act(&$0); return [] } }

    /// Everything about the displays goes through here, one at a time.
    private func change(_ act: (inout Desk) -> [HostDisplays.Act]) {
        lock.withLock {
            // Also after waiting for the lock: once it is over, nothing more is typed.
            guard desk != nil, !desk!.isClosed, !isOver else { return }
            for next in act(&desk!) {
                switch next {
                case .list(let list): try? channel.send(.displays, json: list)
                case .whole: desk!.sender?.wholePicture()
                case .start(let id, let key): Task { await self.start(id, key) }
                case .giveUp: sayNoPicture(); channel.close()
                }
            }
        }
    }

    private func look() {
        let now = Self.displaysOn()
        change { $0.displays.look(now, at: Self.now) }
    }

    /// All that are on. Of those that show the same, macOS calls one the main one of them.
    private static func displaysOn() -> [HostDisplays.Seen] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 64), count: UInt32 = 0
        guard CGGetActiveDisplayList(UInt32(ids.count), &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).filter { CGDisplayMirrorsDisplay($0) == kCGNullDirectDisplay }.map { id in
            let place = CGDisplayBounds(id)
            return .init(key: key(id), x: Int(place.minX), y: Int(place.minY), width: Int(place.width), height: Int(place.height), isMain: id == CGMainDisplayID())
        }
    }
    /// macOS may give a number again to another display. Two of the same kind may have the same name. Both together are sure enough.
    private static func key(_ id: CGDirectDisplayID) -> String {
        let name = CGDisplayCreateUUIDFromDisplayID(id).flatMap { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String? } ?? ""
        return "\(id) \(name)"
    }

    private func begin() async throws {
        let capture = try await makeCapture(nil)
        let seen = Self.displaysOn(), key = Self.key(capture.display)
        guard var displays = HostDisplays(seen, first: key) else { throw StreamError.closed }
        let sender = VideoSender(encoder: try VideoEncoder(width: capture.width, height: capture.height), channel: channel, display: displays.shown)
        // The list is out before the first picture.
        for case .list(let list) in displays.look(seen, at: Self.now) { try channel.send(.displays, json: list) }
        let small = PreviewAnswers(maker: Self.small, video: sender, channel: channel) { [weak self] id in
            self?.lock.withLock { self?.desk.map { ($0.displays.key(of: id), $0.displays.isChanging) } } ?? (nil, false)
        }
        lock.withLock { desk = Desk(displays: displays, input: InputInjector(display: capture.display), live: capture, sender: sender, small: small) }
        try await capture.stream.startCapture()
        // Too late: macOS would show that this Mac is being recorded.
        if isOver { await Self.stop(capture.stream) }
    }

    /// Another display. The old one goes on until the new one has a picture.
    private func start(_ id: DisplayID, _ key: String) async {
        var started: Capture?
        do {
            let capture = try await giveUp(after: .seconds(3), late: { [self] in if !isLive($0) { await Self.stop($0.stream) } }) { [self] in
                let capture = try await makeCapture(key)
                let isWanted = lock.withLock { () -> Bool in
                    guard let desk, !desk.isClosed, desk.displays.isWanted(id) else { return false }
                    self.desk!.next = (id, capture)
                    return true
                }
                guard isWanted else { throw StreamError.closed }
                try await capture.stream.startCapture()
                // Too late: macOS would show that this Mac is being recorded.
                if isOver { await Self.stop(capture.stream); throw StreamError.closed }
                return capture
            }
            started = capture
            // Its first picture comes at once, also when nothing moves there.
            for _ in 0..<40 where lock.withLock({ desk?.next?.capture.stream === capture.stream && desk?.displays.isWanted(id) == true }) { try await Task.sleep(for: .milliseconds(50)) }
        } catch {
            log.info("Another display didn't start: \(error.localizedDescription, privacy: .public)")
        }
        var unused: Capture?
        change { [started] desk in
            if let started, desk.live?.stream === started.stream { return [] }
            unused = desk.next?.capture ?? started
            desk.next = nil
            return desk.displays.ended(id, isShown: false, at: Self.now)
        }
        if let unused { await Self.stop(unused.stream) }
    }

    private func isLive(_ capture: Capture) -> Bool { lock.withLock { desk?.live?.stream === capture.stream } }

    /// Nor does macOS always answer to this.
    private static func stop(_ stream: SCStream) async { try? await giveUp(after: .seconds(3)) { try await stream.stopCapture() } }

    /// For all sessions together. The picture is made when it is asked for, in the same way as the live one.
    private static let small = PreviewMaker { key in
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
              let display = content.displays.first(where: { HostSession.key($0.displayID) == key }), CGDisplayIsAsleep(display.displayID) == 0 else { return nil }
        let configuration = SCStreamConfiguration(), scale = min(1, Double(Preview.longestSide) / Double(max(display.width, display.height, 1)))
        configuration.width = max(1, Int(Double(display.width) * scale))
        configuration.height = max(1, Int(Double(display.height) * scale))
        configuration.colorSpaceName = CGColorSpace.sRGB
        configuration.showsCursor = false
        return try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: display, excludingWindows: []), configuration: configuration)
    }

    /// Nil: the main one. It is looked up again each time.
    private func makeCapture(_ key: String?) async throws -> Capture {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        // Too late: macOS would show that this Mac is being recorded.
        guard !isOver else { throw StreamError.closed }
        let wanted = content.displays.first { key.map { [id = $0.displayID] in $0 == Self.key(id) } ?? ($0.displayID == CGMainDisplayID()) }
        guard let display = wanted ?? (key == nil ? content.displays.first : nil) else { throw StreamError.closed }
        let mode = CGDisplayCopyDisplayMode(display.displayID)
        // Encoders need even sizes.
        let width = (mode?.pixelWidth ?? display.width) & ~1, height = (mode?.pixelHeight ?? display.height) & ~1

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
        return Capture(stream: stream, display: display.displayID, width: width, height: height)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !isOver, type == .screen, let image = sample.imageBuffer,
              let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let status = info[.status] as? Int, status == SCFrameStatus.complete.rawValue else { return }
        // Pictures are told apart by where they come from: two displays are often equally big.
        var isNew = false
        let sender = lock.withLock { () -> VideoSender? in
            isNew = desk?.next?.capture.stream === stream
            return desk?.live?.stream === stream ? desk?.sender : nil
        }
        sender?.submit(image)
        if isNew { change(to: stream, image) }
    }

    private func change(to stream: SCStream, _ image: CVPixelBuffer) {
        var old: Capture?, unused: Capture?
        change { desk in
            guard let next = desk.next, next.capture.stream === stream, desk.displays.isWanted(next.id) else { return [] }
            // Before the first picture, while the old display still counts.
            desk.input.releaseAll()
            do { try desk.sender?.show(next.id, width: next.capture.width, height: next.capture.height, image: image) } catch {
                log.error("No pictures of another display: \(error.localizedDescription, privacy: .public)")
                // Once is enough.
                unused = next.capture
                desk.next = nil
                return []
            }
            old = desk.live
            (desk.live, desk.next) = (next.capture, nil)
            desk.input.display = next.capture.display
            return desk.displays.ended(next.id, isShown: true, at: Self.now)
        }
        for capture in [old, unused].compactMap({ $0 }) { Task { await Self.stop(capture.stream) } }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        log.error("Capture stopped: \(error.localizedDescription, privacy: .public)")
        // Somebody pressed "Stop" in this Mac's menu bar.
        if (error as? SCStreamError)?.code == .userStopped { sayNoPicture(); end(); return }
        change { $0.live?.stream === stream ? $0.displays.stopped(at: Self.now) : [] }
    }
}
