import AVFoundation
import AppKit
import RemoteKit

/// A window showing one remote device. Closing it ends the session; opening again needs Touch ID again.
@MainActor
final class SessionWindow: NSObject, NSWindowDelegate {
    var onEnd: ((String?) -> Void)?

    private let window: NSWindow
    private let screen: RemoteScreenView
    private let channel: SecureChannel
    private var reader: Task<Void, Never>?
    private var ticker: Timer?
    private var keys: Any?
    private var ended = false

    init(channel: SecureChannel, title: String) {
        self.channel = channel
        screen = RemoteScreenView(channel: channel)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 780), styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        super.init()
        window.title = title
        window.subtitle = "Connecting…"
        window.contentView = screen
        window.backgroundColor = .black
        window.isReleasedWhenClosed = false
        window.collectionBehavior = .fullScreenPrimary
        window.acceptsMouseMovedEvents = true
        window.delegate = self
        window.center()

        // Ahead of the menu bar, so ⌘Q and ⌘W go to the remote device, and ⌘-key releases aren't lost.
        keys = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
            guard let self, window.isKeyWindow, event.window === window || event.window == nil else { return event }
            screen.sendKey(event)
            return nil
        }
        read()
        ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    func show() {
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(screen)
        NSApp.activate()
    }

    func close() { end(nil) }

    func windowWillClose(_ notification: Notification) { end(nil, alreadyClosing: true) }
    func windowDidResignKey(_ notification: Notification) { screen.releaseAll() }

    private func end(_ reason: String?, alreadyClosing: Bool = false) {
        guard !ended else { return }
        ended = true
        ticker?.invalidate()
        if let keys { NSEvent.removeMonitor(keys) }
        channel.close()
        reader?.cancel()
        window.delegate = nil
        if !alreadyClosing { window.close() }
        onEnd?(reason)
    }

    // MARK: Receiving

    private let meter = Meter()

    private func read() {
        let renderer = screen.renderer
        reader = Task.detached(priority: .userInitiated) { [channel, meter, weak self] in
            var assembler = VideoAssembler()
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
                        if let sample = try assembler.sample(frame) { renderer.enqueue(sample) }
                        try channel.send(.videoAck, json: VideoAck(sequence: frame.sequence))
                        meter.countFrame()
                    case .pong: meter.countPong(payload)
                    default: throw ChannelError.unexpected(type)
                    }
                }
            } catch {
                await self?.end("The connection to that device ended.")
            }
        }
    }

    private func tick() {
        try? channel.send(.ping, Meter.stamp())
        window.subtitle = meter.summary()
    }
}

/// Frames per second and network round trip, for the title bar.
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
            return roundTrip.map { String(format: "%d fps · %.0f ms", frames, $0) } ?? "Connected"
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
        guard let window, !window.styleMask.contains(.fullScreen) else { return }
        window.contentAspectRatio = size
        window.setContentSize(NSSize(width: bounds.width, height: bounds.width * size.height / size.width))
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
        guard let usage = MacKeyCodes.usage(forKeyCode: event.keyCode) else { return }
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
        if flags.contains(.option) { result.insert(.option) }
        if flags.contains(.command) { result.insert(.command) }
        if flags.contains(.capsLock) { result.insert(.capsLock) }
        if flags.contains(.function) { result.insert(.function) }
        return result
    }
}
