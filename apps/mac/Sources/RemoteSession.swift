import AVFoundation
import AppKit
import Observation
import RemoteKit
import SwiftUI

/// One open device. Leaving ends it; opening again asks again.
@MainActor @Observable
final class RemoteSession {
    let name: String
    private(set) var hasPicture = false
    private(set) var status = ""
    let screen: RemoteScreenView

    @ObservationIgnored var onEnd: ((String?) -> Void)?
    @ObservationIgnored private let channel: SecureChannel
    @ObservationIgnored private let clipboard: ClipboardSync
    @ObservationIgnored private let meter = Meter()
    @ObservationIgnored private var reader: Task<Void, Never>?
    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private var keys: Any?
    @ObservationIgnored private var lookedAway: Any?
    @ObservationIgnored private var idle: IdleClose?
    @ObservationIgnored private var ended = false

    init(channel: SecureChannel, name: String) {
        self.channel = channel; self.name = name
        screen = RemoteScreenView(channel: channel)
        clipboard = ClipboardSync(channel: channel, sendsCurrent: true)

        // Ahead of the menu bar, so ⌘Q and ⌘W go to the remote device, and ⌘-key releases aren't lost.
        keys = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
            guard let self, let window = screen.window, window.isKeyWindow, event.window === window || event.window == nil else { return event }
            // So copy here, then paste there, works however fast you are.
            if event.type == .keyDown, event.modifierFlags.contains(.command) { clipboard.check() }
            screen.sendKey(event)
            return nil
        }
        lookedAway = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: nil, queue: .main) { [weak self] note in
            let window = note.object as AnyObject?
            MainActor.assumeIsolated { if let self, window === self.screen.window { self.screen.releaseAll() } }
        }
        idle = IdleClose { [weak self] reason in self?.end(reason) }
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
        if let keys { NSEvent.removeMonitor(keys) }
        if let lookedAway { NotificationCenter.default.removeObserver(lookedAway) }
        channel.close()
        reader?.cancel()
        onEnd?(reason)
    }

    private func read() {
        let renderer = screen.renderer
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
                    case .pong: meter.countPong(payload)
                    case .clipboard: await self?.clipboard.receive(try JSONDecoder().decode(Clipboard.self, from: payload))
                    default: throw ChannelError.unexpected(type)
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

/// Draws the remote picture and turns local mouse and keys into messages.
final class RemoteScreenView: NSView {
    private let channel: SecureChannel
    private let video = AVSampleBufferDisplayLayer()
    private var pictureSize = CGSize(width: 16, height: 10)
    private var heldModifiers: Set<UInt16> = []

    var renderer: AVSampleBufferVideoRenderer { video.sampleBufferRenderer }

    init(channel: SecureChannel) {
        self.channel = channel
        super.init(frame: .zero)
        wantsLayer = true
        video.videoGravity = .resizeAspect
        video.backgroundColor = .black
        layer?.addSublayer(video)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        video.frame = bounds
        CATransaction.commit()
    }

    func setPictureSize(_ size: CGSize) {
        guard size != pictureSize, size.width > 0, size.height > 0 else { return }
        pictureSize = size
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.acceptsMouseMovedEvents = true
        window?.makeFirstResponder(self)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    // MARK: Mouse

    private func position(_ event: NSEvent) -> (x: Double, y: Double) {
        let picture = AVMakeRect(aspectRatio: pictureSize, insideRect: bounds), point = convert(event.locationInWindow, from: nil)
        func fraction(_ value: Double, _ start: Double, _ length: Double) -> Double { length > 0 ? max(0, min(1, (value - start) / length)) : 0 }
        return (fraction(point.x, picture.minX, picture.width), fraction(point.y, picture.minY, picture.height))
    }
    private func move(_ event: NSEvent) { let p = position(event); try? channel.send(.pointer, json: Pointer(x: p.x, y: p.y)) }
    private func press(_ event: NSEvent, down: Bool) {
        let p = position(event)
        try? channel.send(.button, json: Button(x: p.x, y: p.y, button: event.buttonNumber, down: down, clicks: event.clickCount, modifiers: modifiers(event)))
    }

    override func mouseMoved(with event: NSEvent) { move(event) }
    override func mouseDragged(with event: NSEvent) { move(event) }
    override func rightMouseDragged(with event: NSEvent) { move(event) }
    override func otherMouseDragged(with event: NSEvent) { move(event) }
    override func mouseDown(with event: NSEvent) { press(event, down: true) }
    override func mouseUp(with event: NSEvent) { press(event, down: false) }
    override func rightMouseDown(with event: NSEvent) { press(event, down: true) }
    override func rightMouseUp(with event: NSEvent) { press(event, down: false) }
    override func otherMouseDown(with event: NSEvent) { press(event, down: true) }
    override func otherMouseUp(with event: NSEvent) { press(event, down: false) }
    override func scrollWheel(with event: NSEvent) {
        try? channel.send(.scroll, json: Scroll(dx: event.scrollingDeltaX, dy: event.scrollingDeltaY, precise: event.hasPreciseScrollingDeltas, modifiers: modifiers(event)))
    }

    // MARK: Keyboard

    func sendKey(_ event: NSEvent) {
        guard let usage = MacKeyCodes.usage(forKeyCode: event.keyCode).map({ KeySwap.isOn ? KeySwap.swap($0) : $0 }) else { return }
        func send(_ down: Bool, isRepeat: Bool = false) {
            try? channel.send(.key, json: Key(usage: usage, down: down, isRepeat: isRepeat, modifiers: modifiers(event)))
        }
        switch event.type {
        case .keyDown: send(true, isRepeat: event.isARepeat)
        case .keyUp: send(false)
        case .flagsChanged where event.keyCode == MacKeyCodes.capsLock:
            send(true); send(false)
        case .flagsChanged:
            let down = heldModifiers.insert(event.keyCode).inserted
            if !down { heldModifiers.remove(event.keyCode) }
            send(down)
        default: break
        }
    }

    func releaseAll() {
        heldModifiers = []
        try? channel.send(.releaseAll)
    }

    private func modifiers(_ event: NSEvent) -> Modifiers {
        var result: Modifiers = []
        let flags = event.modifierFlags
        if flags.contains(.shift) { result.insert(.shift) }
        if flags.contains(.control) { result.insert(.control) }
        let swap = KeySwap.isOn
        if flags.contains(.option) { result.insert(swap ? .command : .option) }
        if flags.contains(.command) { result.insert(swap ? .option : .command) }
        if flags.contains(.capsLock) { result.insert(.capsLock) }
        if flags.contains(.function) { result.insert(.function) }
        return result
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

struct RemoteScreen: NSViewRepresentable {
    let session: RemoteSession
    func makeNSView(context: Context) -> RemoteScreenView { session.screen }
    func updateNSView(_ view: RemoteScreenView, context: Context) {}
}
