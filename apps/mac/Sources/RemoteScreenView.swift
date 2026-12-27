import AVFoundation
import AppKit
import RemoteKit
import SwiftUI

/// Draws the remote picture and turns local mouse and keys into messages.
final class RemoteScreenView: NSView {
    private let channel: SecureChannel
    private let video = AVSampleBufferDisplayLayer()
    private var pictureSize = CGSize(width: 16, height: 10)
    private var heldModifiers: Set<UInt16> = []
    private var keys: Any?
    private var lookedAway: Any?
    /// Takes what is dropped on the picture.
    weak var files: SharedFiles?
    /// By a question of this Mac. Then the keys are for that, and nothing stays down on the other computer.
    var isCovered = false {
        didSet {
            guard isCovered, !oldValue else { return }
            // Not `heldModifiers`: those are still down here, and are let go sometime.
            try? channel.send(.releaseAll)
        }
    }
    /// Pressed for a question, and not let go yet. Until then they mean nothing to the other computer.
    private var otherKeys: Set<UInt16> = []

    var renderer: AVSampleBufferVideoRenderer { video.sampleBufferRenderer }

    init(channel: SecureChannel) {
        self.channel = channel
        super.init(frame: .zero)
        wantsLayer = true
        video.videoGravity = .resizeAspect
        video.backgroundColor = .black
        layer?.addSublayer(video)
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError() }

    func start(_ clipboard: ClipboardSync) {
        // Ahead of the menu bar, so ⌘Q and ⌘W go to the remote device, and ⌘-key releases aren't lost.
        keys = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
            guard let self, let window, window.isKeyWindow, event.window === window || event.window == nil else { return event }
            return take(event, clipboard) ? nil : event
        }
        lookedAway = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: nil, queue: .main) { [weak self] note in
            let window = note.object as AnyObject?
            MainActor.assumeIsolated { if let self, window === self.window { self.releaseAll() } }
        }
    }

    /// Whether the key is for the other computer. It has it then.
    func take(_ event: NSEvent, _ clipboard: ClipboardSync) -> Bool {
        if event.type == .flagsChanged, event.keyCode == MacKeyCodes.capsLock {
            // It says only once that it was pressed.
            if isCovered { return false }
        } else if event.type == .flagsChanged {
            let down = heldModifiers.insert(event.keyCode).inserted
            if !down { heldModifiers.remove(event.keyCode) }
            if isCovered { if down { otherKeys.insert(event.keyCode) } else { otherKeys.remove(event.keyCode) }; return false }
        } else if isCovered {
            if event.type == .keyDown { otherKeys.insert(event.keyCode) } else { otherKeys.remove(event.keyCode) }
            return false
        }
        if otherKeys.contains(event.keyCode) {
            let isNew = event.type == .keyDown && !event.isARepeat
            if event.type != .keyDown || isNew { otherKeys.remove(event.keyCode) }
            if !isNew { return true }
        }
        // So copy here, then paste there, works however fast you are.
        if event.type == .keyDown, event.modifierFlags.contains(.command) { clipboard.check() }
        sendKey(event)
        return true
    }

    func stop() {
        if let keys { NSEvent.removeMonitor(keys) }
        if let lookedAway { NotificationCenter.default.removeObserver(lookedAway) }
    }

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

    // MARK: Files

    private func dragged(_ drag: NSDraggingInfo) -> [URL] {
        drag.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let files, !dragged(sender).isEmpty else { return [] }
        files.isDropping = true
        return .copy
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { files?.isDropping = false }
    override func draggingEnded(_ sender: NSDraggingInfo) { files?.isDropping = false }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = dragged(sender)
        files?.isDropping = false
        files?.send(urls)
        return !urls.isEmpty
    }

    // MARK: Mouse

    private func position(_ event: NSEvent) -> (x: Double, y: Double) {
        let picture = AVMakeRect(aspectRatio: pictureSize, insideRect: bounds), point = convert(event.locationInWindow, from: nil)
        func fraction(_ value: Double, _ start: Double, _ length: Double) -> Double { length > 0 ? max(0, min(1, (value - start) / length)) : 0 }
        return (fraction(point.x, picture.minX, picture.width), fraction(point.y, picture.minY, picture.height))
    }
    private func move(_ event: NSEvent) { guard !isCovered else { return }; let p = position(event); try? channel.send(.pointer, json: Pointer(x: p.x, y: p.y)) }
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

    private func sendKey(_ event: NSEvent) {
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
            send(heldModifiers.contains(event.keyCode))
        default: break
        }
    }

    private func releaseAll() {
        heldModifiers = []; otherKeys = []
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

struct RemoteScreen: NSViewRepresentable {
    let session: RemoteSession, isCovered: Bool
    func makeNSView(context: Context) -> RemoteScreenView { session.screen }
    func updateNSView(_ view: RemoteScreenView, context: Context) { view.isCovered = isCovered }
}
