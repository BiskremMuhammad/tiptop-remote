import AppKit
import RemoteKit

/// Replays a viewer's mouse and keyboard on this Mac. Used by one at a time only.
final class InputInjector {
    /// Where positions count. After `releaseAll` it may change.
    var display: CGDirectDisplayID
    private let source = CGEventSource(stateID: .hidSystemState)
    private var position = CGPoint.zero
    private var buttons: Set<Int> = []
    private var keys: Set<UInt16> = []
    private var scrollRemainder = CGPoint.zero

    init(display: CGDirectDisplayID) { self.display = display }

    /// One that was just unplugged has no place any more, and everything would land in the corner of another one.
    private var isThere: Bool { !CGDisplayBounds(display).isEmpty }

    func move(_ pointer: Pointer) {
        guard isThere else { return }
        let target = point(pointer.x, pointer.y)
        let held = buttons.min()
        let type: CGEventType = switch held { case nil: .mouseMoved; case 0: .leftMouseDragged; case 1: .rightMouseDragged; default: .otherMouseDragged }
        let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: target, mouseButton: button(held ?? 0))
        event?.setIntegerValueField(.mouseEventDeltaX, value: Int64(target.x - position.x))
        event?.setIntegerValueField(.mouseEventDeltaY, value: Int64(target.y - position.y))
        position = target
        event?.post(tap: .cghidEventTap)
    }

    func press(_ press: Button, isHere: Bool = true) {
        guard (0..<32).contains(press.button), isThere || !press.down else { return }
        // What isn't held can't be let go. In a picture that isn't shown any more, it is let go where the pointer is.
        if press.down { buttons.insert(press.button) } else if buttons.remove(press.button) == nil { return }
        if isHere, isThere { position = point(press.x, press.y) }
        post(press.button, down: press.down, clicks: press.clicks, flags: flags(press.modifiers))
    }

    private func post(_ number: Int, down: Bool, clicks: Int, flags: CGEventFlags) {
        let type: CGEventType = switch number {
        case 0: down ? .leftMouseDown : .leftMouseUp
        case 1: down ? .rightMouseDown : .rightMouseUp
        default: down ? .otherMouseDown : .otherMouseUp
        }
        let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: position, mouseButton: button(number))
        event?.setIntegerValueField(.mouseEventClickState, value: Int64(max(1, min(clicks, 5))))
        event?.flags = flags
        event?.post(tap: .cghidEventTap)
    }

    func scroll(_ scroll: Scroll) {
        guard scroll.dx.isFinite, scroll.dy.isFinite else { return }
        // Events carry whole units; keep the fraction so slow scrolling still moves.
        scrollRemainder.x += max(-10_000, min(10_000, scroll.dx))
        scrollRemainder.y += max(-10_000, min(10_000, scroll.dy))
        let x = scrollRemainder.x.rounded(.towardZero), y = scrollRemainder.y.rounded(.towardZero)
        guard x != 0 || y != 0 else { return }
        scrollRemainder.x -= x
        scrollRemainder.y -= y
        let event = CGEvent(scrollWheelEvent2Source: source, units: scroll.precise ? .pixel : .line, wheelCount: 2, wheel1: Int32(y), wheel2: Int32(x), wheel3: 0)
        event?.flags = flags(scroll.modifiers)
        event?.post(tap: .cghidEventTap)
    }

    func key(_ key: Key) {
        guard let code = MacKeyCodes.keyCode(forUsage: key.usage) else { return }
        if key.down { keys.insert(code) } else { keys.remove(code) }
        post(code, down: key.down, isRepeat: key.isRepeat, flags: flags(key.modifiers))
    }

    private func post(_ code: UInt16, down: Bool, isRepeat: Bool, flags: CGEventFlags) {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { return }
        // Keep what macOS sets for the key itself (arrows, keypad), replace only the modifiers.
        event.flags = event.flags.subtracting(Self.modifierFlags).union(flags)
        event.setIntegerValueField(.keyboardEventAutorepeat, value: isRepeat ? 1 : 0)
        event.post(tap: .cghidEventTap)
    }

    /// Types the characters themselves, whatever keyboard language this Mac uses.
    func type(_ typed: Typed) { for event in Self.typing(typed, source) { event.post(tap: .cghidEventTap) } }

    static func typing(_ typed: Typed, _ source: CGEventSource?) -> [CGEvent] {
        var events: [CGEvent] = []
        for character in typed.characters {
            // The key it has on a US keyboard, for apps that look at that too.
            let key = TypedKeys.key(for: character), code = key.flatMap { MacKeyCodes.keyCode(forUsage: $0.usage) } ?? 0
            let units = Array(String(character).utf16)
            // One event carries at most 20 units. Only emoji made of many parts are longer.
            for start in stride(from: 0, to: units.count, by: 20) {
                let piece = Array(units[start..<min(start + 20, units.count)])
                for down in [true, false] {
                    guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { continue }
                    event.flags = key?.shift == true ? .maskShift : []
                    event.keyboardSetUnicodeString(stringLength: piece.count, unicodeString: piece)
                    events.append(event)
                }
            }
        }
        return events
    }

    /// Nothing may stay pressed after a viewer looks away or drops off.
    func releaseAll() {
        for code in keys { post(code, down: false, isRepeat: false, flags: []) }
        for number in buttons { post(number, down: false, clicks: 1, flags: []) }
        keys = []
        buttons = []
    }

    private func point(_ x: Double, _ y: Double) -> CGPoint {
        let bounds = CGDisplayBounds(display)
        func clamp(_ value: Double) -> Double { value.isFinite ? max(0, min(1, value)) : 0 }
        return CGPoint(x: bounds.minX + clamp(x) * (bounds.width - 1), y: bounds.minY + clamp(y) * (bounds.height - 1))
    }

    private func button(_ number: Int) -> CGMouseButton { CGMouseButton(rawValue: UInt32(number)) ?? .left }

    private static let modifierFlags: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskCommand, .maskAlphaShift]
    private func flags(_ modifiers: Modifiers) -> CGEventFlags {
        var flags: CGEventFlags = []
        if modifiers.contains(.shift) { flags.insert(.maskShift) }
        if modifiers.contains(.control) { flags.insert(.maskControl) }
        if modifiers.contains(.option) { flags.insert(.maskAlternate) }
        if modifiers.contains(.command) { flags.insert(.maskCommand) }
        if modifiers.contains(.capsLock) { flags.insert(.maskAlphaShift) }
        if modifiers.contains(.function) { flags.insert(.maskSecondaryFn) }
        return flags
    }
}
