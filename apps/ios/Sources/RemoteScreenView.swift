import AVFoundation
import RemoteKit
import SwiftUI
import UIKit

/// Draws the other computer's picture and turns fingers, a mouse and keys into messages.
/// Tap: click. Hold: right click. One finger: drag. Two fingers: scroll. Pinch: zoom, and move the picture around.
/// Or, when the person chose the mouse, `MousePad`: one finger moves a pointer that is drawn here, because the picture never has one.
final class RemoteScreenView: UIView {
    let keys: KeySender
    private let channel: SecureChannel
    private var video = AVSampleBufferDisplayLayer()
    private var turning: PictureTurn?
    private let displays: SessionDisplays
    private let typing = TypingView()
    private var wantsTyping = false
    /// It closed by itself.
    var keyboardWent: (() -> Void)?
    private let controls: SessionControls
    private let shortcuts: Shortcuts
    /// The left Option. What the system says beside a key doesn't tell left from right.
    private var isLeftDown = false
    private var buttons = ButtonGate()
    /// By a question of this device. Then the keys are for that.
    var isAsked = false { didSet { if isAsked != oldValue { look() } } }
    /// The app was left, and its lock isn't open yet.
    var isBehindLock = false { didSet { if isBehindLock != oldValue { if isBehindLock { lookedAway() }; look() } } }
    private var cover = KeyGate.Cover.none
    /// While something lies over the picture, nothing stays down on the other computer and nothing new goes there.
    private func look() {
        let was = cover
        cover = isAsked || isBehindLock ? .asks : controls.cover
        keys.isCovered = cover != .none
        showArrow()
        if was == .none, cover != .none {
            letGoOfAll()
            gesture = .closed
            pad.forget()
        }
        if cover != .none { shortcuts.covered(byQuestion: isAsked || isBehindLock) }
        if !controls.isListing { shortcuts.listClosed() }
        if isAsked || isBehindLock { typing.resignFirstResponder(); resignFirstResponder() } else if !controls.isOnlyListing { takeKeys() }
    }
    private var clipboard: ClipboardSync?
    private var viewport = Viewport()
    /// Where the person last did something, from 0 to 1.
    private var focus = CGPoint(x: 0.5, y: 0.5)

    var renderer: AVSampleBufferVideoRenderer { video.sampleBufferRenderer }

    init(channel: SecureChannel, controls: SessionControls, displays: SessionDisplays) {
        self.channel = channel; self.controls = controls; self.displays = displays
        keys = KeySender(channel: channel)
        shortcuts = Shortcuts(controls)
        super.init(frame: .zero)
        shortcuts.send = { [keys] usage, isDown in if isDown { keys.press(usage) } else { keys.release(usage) } }
        shortcuts.now = { [weak self] in self?.now(nil) ?? .init(own: nil) }
        isMultipleTouchEnabled = true
        video.videoGravity = .resizeAspect
        layer.addSublayer(video)
        layer.addSublayer(arrow)
        typing.keys = keys
        keys.used = { [controls] in controls.used?($0) }
        keys.interrupts = { [weak self] in self?.typing.interrupt() }
        addSubview(typing)
        addMouse()
        isAccessibilityElement = true
        accessibilityIdentifier = "screen"
        accessibilityTraits = .allowsDirectInteraction
        controls.changed = { [weak self] in self?.look() }
        keys.mayType = { [weak displays] in displays?.types(isRepeat: $0) ?? false }
        displays.letGo = { [weak self] in
            // What was said is still meant for the one that is there.
            self?.typing.interrupt()
            self?.letGo()
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    func start(_ clipboard: ClipboardSync) {
        self.clipboard = clipboard
        NotificationCenter.default.addObserver(self, selector: #selector(lookedAway), name: UIApplication.willResignActiveNotification, object: nil)
    }

    func stop() {
        turning?.stop(); turning = nil
        shortcuts.forget()
        NotificationCenter.default.removeObserver(self)
        letGoOfAll()
        keyboardWent = nil
    }

    private func letGoOfAll() {
        stopGliding()
        stopPushing()
        holding.stop()
        typing.forget()
        buttons.forget()
        keys.releaseAll()
        // The list stays only as long as the screen hears of its key.
        guard !controls.isOnlyListing else { return }
        isLeftDown = false
        typing.resignFirstResponder()
        resignFirstResponder()
    }

    @objc private func lookedAway() { shortcuts.forget(); isLeftDown = false; if typing.leave() { keyboardWent?() }; buttons.forget(); keys.releaseAll() }

    // MARK: The picture

    /// Of the display that is shown already.
    func setPictureSize(_ size: CGSize) {
        turning?.stop(); turning = nil
        guard size != viewport.picture else { return }
        viewport.setPicture(size)
        viewport.setRoom(full: viewport.full, free: viewport.free, focus: focus)
        place()
    }

    /// Takes what was last shown off the glass.
    func clear() { for case let shown as AVSampleBufferDisplayLayer in layer.sublayers ?? [] { shown.sampleBufferRenderer.flush(removingDisplayedImage: true) } }

    /// Pictures of another display come. `seen`: as soon as one sees them. Until then all stays as it is.
    func change(to size: CGSize, seen: @escaping () -> Void) -> AVSampleBufferVideoRenderer {
        turning?.stop()
        let next = AVSampleBufferDisplayLayer()
        next.videoGravity = .resizeAspect
        layer.insertSublayer(next, above: video)
        turning = PictureTurn(from: video, to: next, at: fresh(size).frame) { [weak self] in
            guard let self else { return }
            turning = nil
            letGo()
            // The whole of it, to see where one is.
            (video, viewport, focus) = (next, fresh(size), CGPoint(x: 0.5, y: 0.5))
            seen()
            if isMouse { pointer.toMiddle(of: viewport) }
            place()
            // The other computer's pointer is still on the old one.
            if let hover { mouseMoved(to: hover) } else if isMouse { point(at: tip) }
        }
        return next.sampleBufferRenderer
    }
    private func fresh(_ size: CGSize) -> Viewport {
        var fresh = Viewport()
        fresh.setPicture(size)
        fresh.setRoom(full: viewport.full, free: viewport.free, focus: CGPoint(x: 0.5, y: 0.5))
        return fresh
    }
    /// Another display comes. The keyboard stays, and fingers that are down do nothing more.
    private func letGo() {
        stopGliding()
        stopPushing()
        holding.stop()
        typing.forget()
        buttons.forget()
        keys.releaseAll()
        shortcuts.covered(byQuestion: false)
        if !fingers.isEmpty { gesture = .closed }
        pad.forget()
    }

    func setRoom(full: CGRect, free: CGRect) {
        guard full != viewport.full || free != viewport.free, full.width > 0, free.width > 0 else { return }
        let isFirst = viewport.full.isEmpty
        viewport.setRoom(full: full, free: free, focus: focus)
        place(animated: !isFirst)
    }

    private func place(animated: Bool = false) {
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        video.frame = viewport.frame
        CATransaction.commit()
        placeArrow()
        let zoom = Double(viewport.zoom)
        if controls.zoom != zoom { controls.zoom = zoom }
    }

    /// Around the middle of what is seen.
    func setZoom(_ zoom: Double) {
        let middle = CGPoint(x: viewport.free.midX, y: viewport.free.midY)
        viewport.zoom(by: zoom / viewport.zoom, around: middle)
        focus = viewport.fraction(middle)
        place(animated: !UIAccessibility.isReduceMotionEnabled)
    }

    // MARK: Fingers

    private enum Gesture: Equatable {
        case none
        /// One finger, not decided yet.
        case touching(CGPoint, clicks: Int)
        case dragging
        /// Two fingers, not decided yet.
        case pair(CGPoint, apart: CGFloat)
        case scrolling, pinching
        /// Nothing more until every finger is up.
        case finished
        /// The same for a press that closed the controls, or that they came over. Not even together with another finger.
        case closed
    }
    private var gesture = Gesture.none
    private var fingers: [UITouch] = []
    private let holding = HoldTimer()
    private var last = CGPoint.zero, lastApart: CGFloat = 0
    private var speed = CGVector.zero, lastTime: TimeInterval = 0
    private var gliding: CADisplayLink?

    // Three fingers would otherwise undo, copy or paste here.
    override var editingInteractionConfiguration: UIEditingInteractionConfiguration { .none }

    private func middle() -> CGPoint {
        let a = fingers[0].location(in: self), b = fingers[1].location(in: self)
        return CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
    }
    private func apart() -> CGFloat { distance(fingers[0].location(in: self), fingers[1].location(in: self)) }
    private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        IdleClose.touched()
        stopGliding()
        if fingers.isEmpty { isOnPad = isMouse && touches.allSatisfy { $0.type == .direct } }
        guard cover == .none else {
            fingers += touches.filter { $0.type != .indirectPointer }
            gesture = .closed
            pad.forget()
            if !isAsked { controls.closeAll() }
            return
        }
        for touch in touches {
            if touch.type == .indirectPointer { mouseDown(touch, event); continue }
            fingers.append(touch)
            if isOnPad {
                hasOwnPointer = false
                if fingers.count == 1 { pointer.began() }
                act(pad.began(places, at: touch.timestamp))
                holding.stop()
                if pad.mayHold { holding.start(MousePad.holdTime) { [weak self] in self?.heldOnPad() } }
                continue
            }
            let point = touch.location(in: self)
            switch (fingers.count, gesture) {
            case (1, _):
                // The black around the picture isn't part of the other screen. A little beyond the edge still counts as the edge.
                guard viewport.frame.insetBy(dx: -20, dy: -20).contains(point) else { gesture = .finished; break }
                gesture = .touching(point, clicks: touch.tapCount)
                holding.start(0.5) { [weak self] in self?.held() }
            case (2, .touching), (2, .finished):
                holding.stop()
                gesture = .pair(middle(), apart: apart())
            default: break
            }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        IdleClose.touched()
        for touch in touches where touch.type == .indirectPointer { mouseMoved(to: touch.location(in: self)) }
        guard let first = fingers.first, touches.contains(where: fingers.contains) else { return }
        if isOnPad { return act(pad.moved(places, at: touches.map(\.timestamp).max() ?? first.timestamp)) }
        switch gesture {
        case .touching(let start, let clicks):
            let now = first.location(in: self)
            guard distance(start, now) > 10 else { return }
            holding.stop()
            press(0, down: true, at: start, clicks: clicks)
            point(at: now)
            gesture = .dragging
        case .dragging: point(at: first.location(in: self))
        case .pair(let start, let startApart) where fingers.count >= 2:
            (last, lastApart, lastTime, speed) = (middle(), apart(), first.timestamp, .zero)
            if abs(lastApart - startApart) > 14 { gesture = .pinching }
            else if distance(start, last) > 8 {
                // What is under the fingers scrolls.
                point(at: start)
                gesture = .scrolling
            }
        case .scrolling where fingers.count >= 2:
            let now = middle()
            scroll(now.x - last.x, now.y - last.y)
            hurry(now.x - last.x, now.y - last.y, at: first.timestamp)
            last = now
        case .pinching where fingers.count >= 2:
            let now = middle(), nowApart = apart()
            pinch(lastApart > 1 ? nowApart / lastApart : 1, around: now, CGVector(dx: now.x - last.x, dy: now.y - last.y))
            (last, lastApart) = (now, nowApart)
        default: break
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { lift(touches, event, cancelled: false) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { lift(touches, event, cancelled: true) }

    private func lift(_ touches: Set<UITouch>, _ event: UIEvent?, cancelled: Bool) {
        for touch in touches where touch.type == .indirectPointer { mouseUp(touch) }
        guard let first = fingers.first, touches.contains(where: fingers.contains) else { return }
        if isOnPad {
            holding.stop()
            fingers.removeAll { touches.contains($0) }
            act(pad.ended(first: touches.contains(first), left: fingers.count, at: touches.map(\.timestamp).max() ?? first.timestamp, isCancelled: cancelled))
            if !pad.isPointing { stopPushing() }
            if fingers.isEmpty { gesture = .none }
            return
        }
        switch gesture {
        case .touching(let point, let clicks):
            holding.stop()
            if !cancelled { click(0, at: point, clicks: clicks) }
        case .dragging:
            guard touches.contains(first) else { break }
            press(0, down: false, at: first.location(in: self), clicks: 1)
            gesture = .finished
        case .scrolling:
            // Fingers that rested before lifting meant to stop.
            if !cancelled, first.timestamp - lastTime < 0.05 { glide() }
            gesture = .finished
        case .pair, .pinching: gesture = .finished
        case .none, .finished, .closed: break
        }
        fingers.removeAll { touches.contains($0) }
        if fingers.isEmpty { gesture = .none }
    }

    private func pinch(_ factor: Double, around: CGPoint, _ way: CGVector) {
        viewport.move(by: way)
        viewport.zoom(by: factor, around: around)
        focus = viewport.fraction(CGPoint(x: viewport.free.midX, y: viewport.free.midY))
        place()
    }
    /// How fast two fingers scroll, for when they let go.
    private func hurry(_ dx: CGFloat, _ dy: CGFloat, at time: TimeInterval) {
        let passed = max(0.004, time - lastTime)
        speed = CGVector(dx: 0.6 * speed.dx + 0.4 * dx / passed, dy: 0.6 * speed.dy + 0.4 * dy / passed)
        lastTime = time
    }

    /// Held still: a right click.
    private func held() {
        guard case .touching(let point, _) = gesture else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        click(1, at: point, clicks: 1)
        gesture = .finished
    }

    // MARK: Fingers that move a pointer

    /// Chosen in the controls. It begins in the middle of what is seen.
    var isMouse = false {
        didSet {
            guard isMouse != oldValue else { return }
            showArrow()
            if isMouse { pointer.toMiddle(of: viewport); placeArrow() }
        }
    }
    private var pad = MousePad()
    /// These fingers. A pen works as ever.
    private var isOnPad = false
    private var pointer = GlassPointer()
    private let arrow = Arrow()
    /// A connected mouse or trackpad was used last, and the system draws its pointer.
    private var hasOwnPointer = false { didSet { showArrow() } }
    /// The tips are see-through, and it would look like a stain on them.
    private func showArrow() { arrow.isHidden = !isMouse || hasOwnPointer || cover == .tips }
    private var pushing: CADisplayLink?
    private var places: [MousePad.Point] { fingers.map { let at = $0.location(in: self); return .init(at.x, at.y) } }
    private var tip: CGPoint { pointer.tip(in: viewport) }

    /// Never out of sight.
    private func placeArrow() {
        guard isMouse, !viewport.seen.isEmpty else { return }
        pointer.stay(in: viewport)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        arrow.position = tip
        CATransaction.commit()
    }
    private func act(_ acts: [MousePad.Act]) {
        for act in acts {
            switch act {
            case .move(let x, let y):
                pointer.move(x, y, in: viewport)
                showPointer()
                startPushing()
            case .back:
                pointer.back(in: viewport)
                showPointer()
            case .click(let count): click(0, at: tip, clicks: count)
            case .rightClick: click(1, at: tip, clicks: 1)
            case .hold:
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                point(at: tip)
                press(0, down: true, at: tip, clicks: 1)
            case .letGo: press(0, down: false, at: tip, clicks: 1)
            case .startScroll: (speed, lastTime) = (.zero, CACurrentMediaTime()); point(at: tip)
            case .scroll(let x, let y): scroll(x, y); hurry(x, y, at: CACurrentMediaTime())
            // Fingers that rested before lifting meant to stop.
            case .endScroll: if CACurrentMediaTime() - lastTime < 0.05 { glide() }
            case .pinch(let factor, let around, let x, let y): pinch(factor, around: CGPoint(x: around.x, y: around.y), CGVector(dx: x, dy: y))
            }
        }
    }
    private func showPointer() {
        focus = pointer.place
        placeArrow()
        point(at: tip)
    }
    private func heldOnPad() { act(pad.held()) }

    /// Near an edge the pointer pushes a picture that goes on there, for as long as the finger is down.
    private func startPushing() {
        guard pushing == nil, isMouse, pad.isPointing, cover == .none, pointer.isAtEdge(of: viewport) else { return }
        pushing = CADisplayLink(target: Weak(self), selector: #selector(Weak.push))
        pushing?.add(to: .main, forMode: .common)
    }
    private func stopPushing() { pushing?.invalidate(); pushing = nil }
    fileprivate func pushOn(_ link: CADisplayLink) {
        guard isMouse, pad.isPointing, cover == .none, pointer.push(&viewport, for: min(0.05, max(0, link.targetTimestamp - link.timestamp))) else { return stopPushing() }
        place()
        // What is dragged comes along.
        showPointer()
    }

    /// The usual arrow, never larger with zoom.
    private final class Arrow: CALayer {
        override init() {
            super.init()
            let path = TipSign.arrow.cgPath, edge = CAShapeLayer(), inside = CAShapeLayer()
            (edge.path, edge.fillColor, edge.strokeColor, edge.lineWidth, edge.lineJoin) = (path, UIColor.white.cgColor, UIColor.white.cgColor, 3, .round)
            (inside.path, inside.fillColor) = (path, UIColor(red: 0x24 / 255, green: 0x1D / 255, blue: 0x19 / 255, alpha: 1).cgColor)
            for part in [edge, inside] { part.contentsScale = UITraitCollection.current.displayScale; addSublayer(part) }
            isHidden = true
        }
        override init(layer: Any) { super.init(layer: layer) }
        required init?(coder: NSCoder) { fatalError() }
    }

    // MARK: A connected mouse or trackpad

    private var mouseButton = 0

    /// It has a pointer of its own. Ours goes along unseen until a finger comes back.
    private func mouseMoved(to place: CGPoint) {
        if isMouse { hasOwnPointer = true; pointer.put(place, in: viewport); placeArrow() }
        point(at: place)
    }

    private func addMouse() {
        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hovered)))
        for (scrolls, glides) in [(UIScrollTypeMask.continuous, true), (.discrete, false)] {
            let wheel = UIPanGestureRecognizer(target: self, action: glides ? #selector(trackpadScrolled) : #selector(wheelTurned))
            wheel.allowedScrollTypesMask = scrolls
            wheel.allowedTouchTypes = []   // fingers on the glass are handled above
            addGestureRecognizer(wheel)
        }
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(trackpadPinched))
        pinch.allowedTouchTypes = []
        addGestureRecognizer(pinch)
    }

    /// Where its pointer is over the picture.
    private var hover: CGPoint?
    @objc private func hovered(_ hover: UIHoverGestureRecognizer) {
        guard hover.state == .began || hover.state == .changed else { self.hover = nil; return }
        self.hover = hover.location(in: self)
        IdleClose.touched()
        mouseMoved(to: hover.location(in: self))
    }
    @objc private func trackpadScrolled(_ pan: UIPanGestureRecognizer) {
        wheelTurned(pan)
        if pan.state == .ended { speed = CGVector(dx: pan.velocity(in: self).x, dy: pan.velocity(in: self).y); glide() }
    }
    @objc private func wheelTurned(_ pan: UIPanGestureRecognizer) {
        IdleClose.touched()
        if pan.state == .began { stopGliding() }
        let moved = pan.translation(in: self)
        pan.setTranslation(.zero, in: self)
        scroll(moved.x, moved.y)
    }
    @objc private func trackpadPinched(_ pinch: UIPinchGestureRecognizer) {
        IdleClose.touched()
        if cover == .none { viewport.zoom(by: pinch.scale, around: pinch.location(in: self)) }
        pinch.scale = 1
        place()
    }

    private func mouseDown(_ touch: UITouch, _ event: UIEvent?) {
        let mask = event?.buttonMask ?? .primary
        mouseButton = mask.contains(.secondary) ? 1 : mask.contains(.button(3)) ? 2 : 0
        press(mouseButton, down: true, at: touch.location(in: self), clicks: touch.tapCount)
    }
    private func mouseUp(_ touch: UITouch) { press(mouseButton, down: false, at: touch.location(in: self), clicks: touch.tapCount) }

    // MARK: Messages

    private func point(at place: CGPoint) {
        guard cover == .none, displays.acceptsPointer else { return }
        let to = viewport.fraction(place)
        try? channel.send(.pointer, json: Pointer(x: to.x, y: to.y, display: displays.said))
    }
    private func press(_ button: Int, down: Bool, at place: CGPoint, clicks: Int) {
        guard buttons.passes(button, down: down, isCovered: cover != .none || !displays.acceptsPointer) else { return }
        if down { shortcuts.clicked() }
        focus = viewport.fraction(place)
        if down { typing.interrupt() }
        try? channel.send(.button, json: Button(x: focus.x, y: focus.y, button: button, down: down, clicks: max(1, clicks), modifiers: keys.modifiers, display: displays.said))
        if down { displays.clicked(button) }
        if !down { keys.letGo() }
    }
    private func click(_ button: Int, at place: CGPoint, clicks: Int) {
        // Moving there first, as a mouse would, wakes up things that react to the pointer.
        point(at: place)
        press(button, down: true, at: place, clicks: clicks)
        press(button, down: false, at: place, clicks: clicks)
    }

    /// Points on this screen. The other computer's content moves along with the fingers: it is usually drawn at two pixels to a point.
    private func scroll(_ dx: CGFloat, _ dy: CGFloat, byItself: Bool = false) {
        guard cover == .none, displays.acceptsPointer, dx != 0 || dy != 0, viewport.frame.width > 0 else { return }
        let scale = max(1, viewport.picture.width / 2 / viewport.frame.width)
        if !byItself { shortcuts.clicked() }
        try? channel.send(.scroll, json: Scroll(dx: dx * scale, dy: dy * scale, precise: true, modifiers: keys.modifiers, display: displays.said))
    }

    /// Scrolling runs on a little, as everywhere on iOS.
    private func glide() {
        guard hypot(speed.dx, speed.dy) > 60 else { return }
        gliding = CADisplayLink(target: Weak(self), selector: #selector(Weak.tick))
        gliding?.add(to: .main, forMode: .common)
    }
    private func stopGliding() { gliding?.invalidate(); gliding = nil }
    fileprivate func glideOn(_ link: CADisplayLink) {
        let passed = link.targetTimestamp - link.timestamp, slower = pow(0.135, passed / 0.5)
        scroll(speed.dx * passed, speed.dy * passed, byItself: true)
        speed = CGVector(dx: speed.dx * slower, dy: speed.dy * slower)
        if hypot(speed.dx, speed.dy) < 20 { stopGliding() }
    }
    /// A display link keeps its target alive.
    private final class Weak: NSObject {
        weak var view: RemoteScreenView?
        init(_ view: RemoteScreenView) { self.view = view }
        @objc func tick(_ link: CADisplayLink) { if let view { view.glideOn(link) } else { link.invalidate() } }
        @objc func push(_ link: CADisplayLink) { if let view { view.pushOn(link) } else { link.invalidate() } }
    }

    // MARK: Keys

    override var canBecomeFirstResponder: Bool { !isAsked && !isBehindLock }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { takeKeys() }
    }
    private func takeKeys() {
        guard !isAsked, !isBehindLock, window != nil else { return }
        if wantsTyping, cover == .none { typing.becomeFirstResponder() } else { becomeFirstResponder() }
    }

    /// Shows or hides the on-screen keyboard.
    func setTyping(_ on: Bool) {
        // What was said is still meant for the other computer.
        if !on, cover == .none { typing.interrupt() }
        wantsTyping = on
        takeKeys()
    }

    /// `flags`: as the system has them with a key. They don't tell left from right.
    private func now(_ flags: UIKeyModifierFlags?) -> OwnKey.Now {
        .init(own: ShortcutKey.now.usage, isAlone: !isLeftDown && (flags ?? []).isDisjoint(with: [.shift, .control, .command]), isHeld: flags?.contains(.alternate) == false ? false : nil,
              cover: isAsked || isBehindLock ? .question : cover == .none ? .none : .ours)
    }
    /// The shortcuts come first: with their key held, nothing else may hear of our letters.
    private func isOurs(_ key: UIKey) -> Bool {
        IdleClose.touched()
        let usage = UInt16(key.keyCode.rawValue)
        if usage == 0xE2 { isLeftDown = true }
        return shortcuts.down(usage, written: key.charactersIgnoringModifiers, now(key.modifierFlags))
    }

    // What a connected keyboard calls its keys is what the protocol calls them.
    override func pressesBegan(_ all: Set<UIPress>, with event: UIPressesEvent?) {
        // Of keys that come together, those that change others come first.
        let changes = all.filter { $0.key.map { KeySender.isModifier(UInt16($0.keyCode.rawValue)) } ?? false }
        let presses = Set((Array(changes) + all.subtracting(changes)).filter { $0.key.map { !isOurs($0) } ?? true })
        guard !presses.isEmpty else { return }
        guard cover == .none else {
            let pressed = presses.compactMap { $0.key.map { UInt16($0.keyCode.rawValue) } }
            if cover == .tips {
                // ⌘ alone doesn't close them, or the letter after it would do something over there.
                if pressed.contains(where: { !KeySender.isModifier($0) }) { controls.closeTips() }
            } else if !isAsked, controls.isOpen, pressed.contains(KeySender.escape) { controls.close() }
            else if !isAsked, let press = controls.pressDisplay, let digit = pressed.lazy.compactMap({ OwnKey.letter($0, written: nil) }).first { press(digit) }
            else { super.pressesBegan(presses, with: event) }
            return
        }
        for key in presses.compactMap(\.key) {
            let usage = UInt16(key.keyCode.rawValue)
            pasteFirst(usage)
            keys.press(usage, capsLock: key.modifierFlags.contains(.alphaShift))
        }
    }
    /// So copy here, then paste there, works.
    private func pasteFirst(_ usage: UInt16) { if usage == KeySender.v, keys.modifiers.contains(.command), displays.types() { clipboard?.sendCurrent() } }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) { ended(presses, isCancelled: false) }
    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) { ended(presses, isCancelled: true) }
    private func ended(_ presses: Set<UIPress>, isCancelled: Bool) {
        for key in presses.compactMap(\.key) {
            let usage = UInt16(key.keyCode.rawValue)
            if usage == 0xE2 { isLeftDown = false }
            if !shortcuts.up(usage, isCancelled: isCancelled, now(nil)) { keys.release(usage) }
        }
    }

    // iOS would use many ⌘ shortcuts for this app's own menus. They belong to the other computer.
    // It keeps a few to itself whatever an app says: ⌘Tab, ⌘Space, ⌘H, ⌘M and ⌘Q.
    override var keyCommands: [UIKeyCommand]? { cover == .asks ? nil : Self.shortcuts }
    private static let shortcuts: [UIKeyCommand] = {
        let special = [UIKeyCommand.inputLeftArrow, UIKeyCommand.inputRightArrow, UIKeyCommand.inputUpArrow, UIKeyCommand.inputDownArrow, "\r", "\u{8}"]
        return ("abcdefghijklmnopqrstuvwxyz1234567890-=[]\\;'`,./".map(String.init) + special).flatMap { input in
            ([.command, [.command, .shift], [.command, .alternate], [.command, .control], [.command, .alternate, .shift]] as [UIKeyModifierFlags]).map { flags in
                // ⌘V as the system's own paste, so iOS knows the person asked for the clipboard.
                let isPaste = input == "v" && flags == .command
                let command = UIKeyCommand(input: input, modifierFlags: flags, action: isPaste ? #selector(paste(_:)) : #selector(shortcut))
                command.wantsPriorityOverSystemBehavior = true
                command.repeatBehavior = .repeatable
                return command
            }
        }
    }()
    /// A shortcut closes the tips and does nothing else, like any key.
    private func passes() -> Bool {
        if cover == .tips { controls.closeTips(); return false }
        return cover == .none
    }
    @objc private func shortcut(_ command: UIKeyCommand) {
        guard passes(), let input = command.input else { return }
        let special: [String: UInt16] = [UIKeyCommand.inputLeftArrow: 0x50, UIKeyCommand.inputRightArrow: 0x4F, UIKeyCommand.inputUpArrow: 0x52, UIKeyCommand.inputDownArrow: 0x51, "\r": 0x28, "\u{8}": 0x2A]
        guard let usage = special[input] ?? input.first.flatMap(TypedKeys.key)?.usage else { return }
        pasteFirst(usage)
        keys.tap(usage)
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        action == #selector(UIResponderStandardEditActions.paste) || super.canPerformAction(action, withSender: sender)
    }
    override func paste(_ sender: Any?) {
        guard passes() else { return }
        // With a Windows keyboard's keys swapped, what iOS calls ⌘ is Option.
        if KeySwap.isOn, !keys.modifiers.contains(.command) { return keys.tap(KeySender.v) }
        if displays.types() { clipboard?.sendCurrent() }
        keys.paste()
    }
    /// The system's own paste button hands over the text without asking.
    func paste(text: String?) {
        if displays.types() { clipboard?.send(text) }
        keys.paste()
    }
}

struct RemoteScreen: UIViewRepresentable {
    let session: RemoteSession, isCovered: Bool, isMouse: Bool
    func makeUIView(context: Context) -> RemoteScreenView { session.screen }
    func updateUIView(_ view: RemoteScreenView, context: Context) { view.isAsked = isCovered; view.isMouse = isMouse }
}
