import AVFoundation
import AppKit
import RemoteKit
import SwiftUI

/// Draws the remote picture and turns local mouse and keys into messages.
final class RemoteScreenView: NSView {
    private let channel: SecureChannel
    private var video = AVSampleBufferDisplayLayer()
    private var turning: PictureTurn?
    private let displays: SessionDisplays
    private var viewport = Viewport()
    /// Where a pinch or ⌘ scrolling is. It can be a little closer than Fit while the picture still shows all.
    private var reached = 1.0
    /// What began as zooming goes on as that, also when the key is let go first.
    private var scrollZooms = false
    /// The fingers let go over another display.
    private var runsOnFromBefore = false
    /// Over the picture, or dragged beyond it.
    private var pointer: CGPoint?
    private var pushing: CADisplayLink?
    private var gate = KeyGate()
    private var command = CommandHold()
    private var buttons = ButtonGate()
    private var wheel = WheelDrag()
    private let controls: SessionControls
    private let shortcuts: Shortcuts
    /// With the last key, click or scroll.
    private var flags: NSEvent.ModifierFlags = []
    private var keys: Any?
    private var lookedAway: Any?
    /// Takes what is dropped on the picture.
    weak var files: SharedFiles?
    /// It has a window. That comes before `onAppear` or after it.
    var entered: ((NSWindow) -> Void)? { didSet { tellWindow() } }
    private func tellWindow() {
        // SwiftUI is still putting its views in place.
        DispatchQueue.main.async { [weak self] in if let self, let window { entered?(window) } }
    }
    /// By a question of this Mac.
    var isAsked = false { didSet { if isAsked != oldValue { look() } } }
    /// Then the keys are for that, and nothing stays down on the other computer.
    private var cover = KeyGate.Cover.none
    private func look() {
        let was = cover
        cover = isAsked ? .asks : controls.cover
        if cover != .none { stopPushing() }
        if was == .none, cover != .none {
            // Not the gate: what is down here is let go sometime.
            forgetHeld()
            try? channel.send(.releaseAll)
        }
        if cover != .none { shortcuts.covered(byQuestion: isAsked) }
        if !controls.isListing { shortcuts.listClosed() }
    }

    var renderer: AVSampleBufferVideoRenderer { video.sampleBufferRenderer }

    init(channel: SecureChannel, controls: SessionControls, displays: SessionDisplays) {
        self.channel = channel; self.controls = controls; self.displays = displays
        shortcuts = Shortcuts(controls)
        super.init(frame: .zero)
        shortcuts.send = { [weak self] in self?.sendOwn($0, down: $1) }
        shortcuts.now = { [weak self] in self?.now(NSEvent.modifierFlags) ?? .init(own: nil) }
        controls.changed = { [weak self] in self?.look() }
        wantsLayer = true
        layer?.masksToBounds = true
        video.videoGravity = .resizeAspect
        video.backgroundColor = .black
        layer?.addSublayer(video)
        displays.letGo = { [weak self] in self?.letGo() }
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

    /// Whether the other computer or the controls took it. Else it is for this window.
    func take(_ event: NSEvent, _ clipboard: ClipboardSync) -> Bool {
        let key = event.keyCode, kind: KeyGate.Event = switch event.type {
        case .flagsChanged: key == MacKeyCodes.capsLock ? .capsLock : .modifier(key, down: MacKeyCodes.isDown(modifier: key, flags: event.modifierFlags.rawValue))
        case .keyDown: .down(key, isRepeat: event.isARepeat)
        default: .up(key)
        }
        // Before `cover` is looked at: it may put something over the picture.
        if isOurs(event) { return true }
        let isShortcut = event.type == .keyDown && KeyGate.isShortcut(flags: event.modifierFlags.rawValue, key: key, letter: event.characters(byApplyingModifiers: []))
        switch gate.take(kind, cover: cover, isShortcut: isShortcut) {
        case .send(let isDown, let isRepeat):
            if waits(event, down: isDown) { break }
            // Shift and the like alone are no typing, and what is let go always counts.
            if event.type == .keyDown, !displays.types(isRepeat: isRepeat) { break }
            // So copy here, then paste there, works however fast you are.
            if event.type == .keyDown, event.modifierFlags.contains(.command) { clipboard.check() }
            sendKey(event, down: isDown, isRepeat: isRepeat)
        case .sendCapsLock: passCommand(); sendKey(event, down: true); sendKey(event, down: false)
        case .openControls: controls.openByKeyboard()
        case .closeTips: controls.closeTips()
        case .nothing: break
        case .window:
            // ⌘ with a key is for the menu bar.
            guard event.type == .keyDown, !isAsked, controls.isOpen, !event.modifierFlags.contains(.command) else { return false }
            // One that was down already when they opened only repeats.
            guard !event.isARepeat else { return true }
            switch key {
            case MacKeyCodes.escape: controls.close()
            case MacKeyCodes.tab: controls.moveFocus(back: event.modifierFlags.contains(.shift))
            case MacKeyCodes.enter, MacKeyCodes.padEnter, MacKeyCodes.space: controls.pressFocus()
            default: if let usage = MacKeyCodes.usage(forKeyCode: key) { pressForDisplays(usage) }
            }
        }
        return true
    }

    /// In the controls: an arrow goes from one shape to the next, a digit chooses.
    private func pressForDisplays(_ usage: UInt16) {
        let ways: [UInt16: DeskShapes.Way] = [0x50: .left, 0x4F: .right, 0x52: .up, 0x51: .down]
        if let way = ways[usage] { return controls.moveFocus(way) }
        guard let digit = OwnKey.letter(usage, written: nil), digit.isNumber else { return }
        controls.pressDisplay?(digit)
    }

    /// The shortcuts come first: with their key held, nothing else may hear of our letters.
    private func isOurs(_ event: NSEvent) -> Bool {
        let code = event.keyCode, now = now(event.modifierFlags)
        flags = event.modifierFlags
        // A key without a name on the wire, such as fn, is still another key.
        let usage = MacKeyCodes.usage(forKeyCode: code) ?? 0
        switch event.type {
        case .keyDown: return shortcuts.down(usage, written: event.characters(byApplyingModifiers: []), isRepeat: event.isARepeat, now)
        case .keyUp: return shortcuts.up(usage, now)
        // It says only once that it was pressed.
        case .flagsChanged where code == MacKeyCodes.capsLock: defer { _ = shortcuts.up(usage, now) }; return shortcuts.down(usage, written: nil, now)
        case .flagsChanged: return MacKeyCodes.isDown(modifier: code, flags: event.modifierFlags.rawValue) ? shortcuts.down(usage, written: nil, now) : shortcuts.up(usage, now)
        default: return false
        }
    }
    private func now(_ flags: NSEvent.ModifierFlags) -> OwnKey.Now { .init(own: ShortcutKey.now.usage, down: shortcuts.held, macFlags: flags.rawValue, cover: isAsked ? .question : cover == .none ? .none : .ours) }

    func stop() {
        turning?.stop(); turning = nil
        shortcuts.forget()
        stopPushing()
        if let keys { NSEvent.removeMonitor(keys) }
        if let lookedAway { NotificationCenter.default.removeObserver(lookedAway) }
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    /// Without a bar the other computer's own menu bar is at the very top of the window.
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        guard bounds != viewport.full, !bounds.isEmpty else { return }
        setRoom(focus: viewport.full.isEmpty ? CGPoint(x: 0.5, y: 0.5) : viewport.fraction(CGPoint(x: viewport.full.midX, y: viewport.full.midY)))
    }

    private func setRoom(focus: CGPoint) {
        viewport.setRoom(full: bounds, free: bounds, focus: focus)
        place()
    }
    private func place(animated: Bool = false) {
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        video.frame = viewport.frame
        CATransaction.commit()
        let zoom = Double(viewport.zoom)
        if controls.zoom != zoom { controls.zoom = zoom }
        if controls.isAtTop != viewport.isAtTop { controls.isAtTop = viewport.isAtTop }
    }

    /// Of the display that is shown already.
    func setPictureSize(_ size: CGSize) {
        turning?.stop(); turning = nil
        guard size != viewport.picture, size.width > 0, size.height > 0 else { return }
        let focus = viewport.full.isEmpty ? CGPoint(x: 0.5, y: 0.5) : viewport.fraction(CGPoint(x: bounds.midX, y: bounds.midY))
        viewport.setPicture(size)
        setRoom(focus: focus)
    }

    /// Pictures of another display come. `seen`: as soon as one sees them. Until then all stays as it is.
    func change(to size: CGSize, seen: @escaping () -> Void) -> AVSampleBufferVideoRenderer {
        turning?.stop()
        let next = AVSampleBufferDisplayLayer()
        next.videoGravity = .resizeAspect
        next.backgroundColor = .black
        var fresh = Viewport()
        fresh.setPicture(size)
        fresh.setRoom(full: bounds, free: bounds, focus: CGPoint(x: 0.5, y: 0.5))
        layer?.insertSublayer(next, above: video)
        turning = PictureTurn(from: video, to: next, at: fresh.frame) { [weak self] in
            guard let self else { return }
            turning = nil
            letGo()
            // The whole of it, to see where one is.
            (video, viewport, reached) = (next, fresh, 1)
            seen()
            setRoom(focus: CGPoint(x: 0.5, y: 0.5))
            // The other computer's pointer is still on the old one.
            if cover == .none, let window { let at = convert(window.mouseLocationOutsideOfEventStream, from: nil); if bounds.contains(at) { point(at: at) } }
        }
        return next.sampleBufferRenderer
    }
    /// Another display comes. The shortcut's key may be down here all the same.
    private func letGo() {
        stopPushing()
        runsOnFromBefore = true
        forgetHeld()
        try? channel.send(.releaseAll)
        shortcuts.covered(byQuestion: false)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        window.acceptsMouseMovedEvents = true
        window.makeFirstResponder(self)
        tellWindow()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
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

    private func move(_ event: NSEvent) {
        guard cover == .none else { return }
        let at = convert(event.locationInWindow, from: nil)
        pointer = at
        point(at: at)
        startPushing()
    }
    private func point(at place: CGPoint) {
        guard displays.acceptsPointer else { return }
        let to = viewport.fraction(place)
        try? channel.send(.pointer, json: Pointer(x: to.x, y: to.y, display: displays.said))
    }
    /// `there`: the place on the other screen, if it isn't the one under the mouse.
    private func press(_ event: NSEvent, down: Bool, there: CGPoint? = nil) {
        if there == nil, event.buttonNumber == 2, isForWheel(event, down: down) { return }
        // Until the new picture is there nobody knows what is under the mouse.
        if down, cover == .none, !displays.acceptsPointer { return }
        guard buttons.passes(event.buttonNumber, down: down, isCovered: cover != .none) else {
            // Beside the controls. It closes them and does nothing else.
            if down, !isAsked { controls.closeAll() }
            return
        }
        // A drag that ended beyond the edge pushes no longer.
        if !down, !isOver(event) { pointer = nil; stopPushing() }
        if down { goesThere(event) }
        let p = there ?? viewport.fraction(convert(event.locationInWindow, from: nil))
        try? channel.send(.button, json: Button(x: p.x, y: p.y, button: event.buttonNumber, down: down, clicks: event.clickCount, modifiers: modifiers(event), display: displays.said))
        if down { displays.clicked(event.buttonNumber) }
    }

    /// Zoomed in, the wheel waits until it is clear whether it moves the picture or clicks there. Decided when it is pressed.
    private func isForWheel(_ event: NSEvent, down: Bool) -> Bool {
        let at = convert(event.locationInWindow, from: nil)
        if down {
            wheel.forget()
            guard cover == .none, displays.acceptsPointer, !ZoomSteps.isFit(viewport.zoom), !buttons.isPressing else { return false }
            stopPushing()
            wheel.press(at: at, there: viewport.fraction(at))
            return true
        }
        guard let end = wheel.end() else { return false }
        pointer = isOver(event) ? at : nil
        if case .click(let there) = end { press(event, down: true, there: there); press(event, down: false, there: there) }
        return true
    }
    private func drag(_ event: NSEvent) {
        let at = convert(event.locationInWindow, from: nil)
        guard let way = wheel.move(to: at) else { return move(event) }
        // No pushing at the edges meanwhile.
        pointer = at
        guard way != .zero else { return }
        command.used()
        viewport.move(by: way)
        place()
    }

    /// The very edges belong to it: the pointer stops there in full screen.
    private func isOver(_ event: NSEvent) -> Bool {
        let at = convert(event.locationInWindow, from: nil)
        return at.x >= bounds.minX && at.x <= bounds.maxX && at.y >= bounds.minY && at.y <= bounds.maxY
    }
    override func mouseMoved(with event: NSEvent) {
        move(event)
        // Having the keys, it hears of the pointer everywhere in the window. Only a drag pushes from outside.
        if !isOver(event) { pointer = nil; stopPushing() }
    }
    override func mouseDragged(with event: NSEvent) { drag(event) }
    override func rightMouseDragged(with event: NSEvent) { drag(event) }
    override func otherMouseDragged(with event: NSEvent) { drag(event) }
    override func mouseDown(with event: NSEvent) { press(event, down: true) }
    override func mouseUp(with event: NSEvent) { press(event, down: false) }
    override func rightMouseDown(with event: NSEvent) { press(event, down: true) }
    override func rightMouseUp(with event: NSEvent) { press(event, down: false) }
    override func otherMouseDown(with event: NSEvent) { press(event, down: true) }
    override func otherMouseUp(with event: NSEvent) { press(event, down: false) }
    override func scrollWheel(with event: NSEvent) {
        // One of a trackpad has a beginning. A wheel just turns. Also under the controls: they may close before it ends.
        if event.phase.isEmpty && event.momentumPhase.isEmpty || !event.phase.isDisjoint(with: [.mayBegin, .began]) {
            scrollZooms = CommandHold.zooms(flags: event.modifierFlags.rawValue, own: ShortcutKey.now.usage)
        }
        if event.momentumPhase.isEmpty { runsOnFromBefore = false }
        guard cover == .none else { return }
        if scrollZooms {
            // It doesn't run on by itself.
            guard event.momentumPhase.isEmpty else { return }
            let away = event.scrollingDeltaY * (event.isDirectionInvertedFromDevice ? -1 : 1)
            return zoom(by: ZoomSteps.factor(scrolled: away, isPrecise: event.hasPreciseScrollingDeltas), around: event)
        }
        guard displays.acceptsPointer, !runsOnFromBefore else { return }
        if event.momentumPhase.isEmpty { goesThere(event) }
        try? channel.send(.scroll, json: Scroll(dx: event.scrollingDeltaX, dy: event.scrollingDeltaY, precise: event.hasPreciseScrollingDeltas, modifiers: modifiers(event), display: displays.said))
    }

    override func mouseExited(with event: NSEvent) { if NSEvent.pressedMouseButtons == 0 { pointer = nil; stopPushing() } }

    // MARK: Zoom

    /// Only here. The other computer never hears of it.
    override func magnify(with event: NSEvent) {
        if event.phase.contains(.began) { reached = viewport.zoom }
        zoom(by: 1 + event.magnification, around: event)
    }
    /// Two fingers tapped twice.
    override func smartMagnify(with event: NSEvent) {
        guard cover == .none else { return }
        zoom(to: ZoomSteps.isFit(viewport.zoom) ? 2 : 1, around: convert(event.locationInWindow, from: nil), animated: true)
    }
    /// From the controls, around the middle.
    func setZoom(_ zoom: Double) { self.zoom(to: zoom, around: CGPoint(x: bounds.midX, y: bounds.midY), animated: true) }

    private func zoom(by factor: Double, around event: NSEvent) {
        guard cover == .none, factor.isFinite, factor > 0 else { return }
        if factor != 1 { command.used() }
        let next = max(1, min(Double(Viewport.furthest), reached * factor))
        zoom(to: ZoomSteps.snapped(next), around: convert(event.locationInWindow, from: nil))
        reached = next
    }
    private func zoom(to zoom: Double, around place: CGPoint, animated: Bool = false) {
        reached = zoom
        viewport.zoom(by: zoom / viewport.zoom, around: place)
        self.place(animated: animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        if cover == .none, let pointer { point(at: pointer) }
    }

    /// Near an edge the pointer pushes the picture that way, for as long as it stays there.
    private func push() -> CGVector {
        guard let pointer, cover == .none, !ZoomSteps.isFit(viewport.zoom), window?.isKeyWindow == true, !(controls.hasBarAbove && pointer.y < 40) else { return .zero }
        return CGVector(dx: -EdgePush.speed(at: pointer.x, length: bounds.width), dy: -EdgePush.speed(at: pointer.y, length: bounds.height))
    }
    private func startPushing() {
        guard pushing == nil, push() != .zero else { return }
        pushing = displayLink(target: Weak(self), selector: #selector(Weak.tick))
        pushing?.add(to: .main, forMode: .common)
    }
    private func stopPushing() { pushing?.invalidate(); pushing = nil }
    fileprivate func pushOn(_ link: CADisplayLink) { pushOn(for: min(0.05, max(0, link.targetTimestamp - link.timestamp))) }
    func pushOn(for seconds: Double) {
        let speed = push(), before = viewport.frame.origin
        viewport.move(by: CGVector(dx: speed.dx * seconds, dy: speed.dy * seconds))
        // At its end, or the pointer is away from the edge.
        guard viewport.frame.origin != before, let pointer else { return stopPushing() }
        place()
        // Something else is under it now. What is dragged comes along.
        point(at: pointer)
    }
    /// A display link keeps its target alive.
    private final class Weak: NSObject {
        weak var view: RemoteScreenView?
        init(_ view: RemoteScreenView) { self.view = view }
        @MainActor @objc func tick(_ link: CADisplayLink) { if let view { view.pushOn(link) } else { link.invalidate() } }
    }

    // MARK: Keyboard

    private func sendKey(_ event: NSEvent, down: Bool, isRepeat: Bool = false) {
        guard let key = MacKeyCodes.usage(forKeyCode: event.keyCode) else { return }
        let usage = KeySwap.isOn ? KeySwap.swap(key) : key
        if usage != key { controls.used?(.keyMapping) }
        try? channel.send(.key, json: Key(usage: usage, down: down, isRepeat: isRepeat, modifiers: modifiers(event)))
    }

    /// Whether ⌘ waits for what comes next, or ended here. Any other key goes on its way, behind it.
    private func waits(_ event: NSEvent, down: Bool) -> Bool {
        let usage = MacKeyCodes.usage(forKeyCode: event.keyCode) ?? 0
        if down {
            if command.waits(usage, flags: event.modifierFlags.rawValue, isDragging: buttons.isPressing) { return true }
            passCommand()
            return false
        }
        guard let isTap = command.up(usage) else { return false }
        if isTap { sendOwn(usage, down: true); sendOwn(usage, down: false) }
        return true
    }
    private func passCommand() { if let key = command.goThrough(flags: flags.rawValue) { sendOwn(key, down: true) } }
    /// A click or a scroll is on its way. The keys that wait go ahead of it.
    private func goesThere(_ event: NSEvent) { flags = event.modifierFlags; shortcuts.clicked(); passCommand() }
    /// The other computer lets go of everything.
    private func forgetHeld() { command.forget(); buttons.forget(); wheel.forget() }

    /// A key that waited: ⌘, or the one of the shortcuts when it wasn't for them.
    private func sendOwn(_ usage: UInt16, down: Bool) {
        if down { passCommand() }
        let swap = KeySwap.isOn, others = modifiers(MacKeyCodes.flags(flags.rawValue, without: usage)), own: Modifiers = (usage == OwnKey.rightOption) != swap ? .option : .command
        if swap { controls.used?(.keyMapping) }
        try? channel.send(.key, json: Key(usage: swap ? KeySwap.swap(usage) : usage, down: down, isRepeat: false, modifiers: down ? others.union(own) : others))
    }

    private func releaseAll() {
        shortcuts.forget(); gate.forget(); forgetHeld()
        try? channel.send(.releaseAll)
    }

    /// Nothing says that a key is held while the other computer doesn't know, or it would write with it.
    private func modifiers(_ event: NSEvent) -> Modifiers { modifiers(MacKeyCodes.flags(MacKeyCodes.flags(event.modifierFlags.rawValue, without: shortcuts.hidden), without: command.hidden)) }
    private func modifiers(_ flags: UInt) -> Modifiers {
        var result: Modifiers = []
        let flags = NSEvent.ModifierFlags(rawValue: flags)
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
    func updateNSView(_ view: RemoteScreenView, context: Context) { view.isAsked = isCovered }
}
