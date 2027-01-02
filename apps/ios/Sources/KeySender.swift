import Foundation
import Observation
import RemoteKit

/// Turns keys into messages: those of a connected keyboard, the row on screen, and what the on-screen keyboard types.
@MainActor @Observable
final class KeySender {
    static let shift: UInt16 = 0xE1, command: UInt16 = 0xE3, capsLock: UInt16 = 0x39, v: UInt16 = 0x19, escape: UInt16 = 0x29

    /// Ctrl, option or command tapped on screen. They stay down for the next key or click.
    private(set) var held: [UInt16] = []
    /// Something lies over the picture. Nothing goes to the other computer then, whoever asks for it.
    @ObservationIgnored var isCovered = false
    /// Before a key that doesn't come from the on-screen keyboard's text.
    @ObservationIgnored var interrupts: (() -> Void)?
    /// Whether what is typed may go out now. It may wait for a click after a change of the display, and then it is gone. `isRepeat`: of a held key.
    @ObservationIgnored var mayType: ((_ isRepeat: Bool) -> Bool)?
    /// For the weekly report.
    @ObservationIgnored var used: ((WeeklyNote.Use) -> Void)?
    @ObservationIgnored private let channel: SecureChannel
    /// What is down on a connected keyboard.
    @ObservationIgnored private var down: [UInt16] = []
    @ObservationIgnored private var hasCapsLock = false
    @ObservationIgnored private var repeating: Timer?

    init(channel: SecureChannel) { self.channel = channel }

    private static let meaning: [UInt16: Modifiers] = [0xE0: .control, 0xE1: .shift, 0xE2: .option, 0xE3: .command, 0xE4: .control, 0xE5: .shift, 0xE6: .option, 0xE7: .command]
    static func isModifier(_ usage: UInt16) -> Bool { meaning[usage] != nil || usage == capsLock }
    var modifiers: Modifiers { (held + down).reduce(hasCapsLock ? .capsLock : []) { $0.union(Self.meaning[$1] ?? []) } }

    private func send(_ usage: UInt16, down: Bool, isRepeat: Bool = false) {
        try? channel.send(.key, json: Key(usage: usage, down: down, isRepeat: isRepeat, modifiers: modifiers))
    }

    // MARK: A connected keyboard

    func press(_ key: UInt16, capsLock: Bool? = nil) {
        guard !isCovered else { return }
        IdleClose.touched()
        interrupts?()
        if let capsLock { hasCapsLock = capsLock }
        if key == Self.capsLock { send(key, down: true); send(key, down: false); return }
        let usage = KeySwap.isOn ? KeySwap.swap(key) : key
        guard !down.contains(usage) else { return }
        // Shift and the like alone are no typing.
        guard Self.meaning[usage] != nil || mayType?(false) != false else { return }
        down.append(usage)
        if usage != key { used?(.keyMapping) }
        send(usage, down: true)
        stopRepeating()
        guard Self.meaning[usage] == nil else { return }
        // iOS says when a key goes down and up, not that it repeats.
        repeating = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.repeating = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in MainActor.assumeIsolated { if self?.mayType?(true) != false { self?.send(usage, down: true, isRepeat: true) } } }
            }
        }
    }

    func release(_ key: UInt16) {
        let usage = KeySwap.isOn ? KeySwap.swap(key) : key
        guard let place = down.firstIndex(of: usage) else { return }
        down.remove(at: place)
        send(usage, down: false)
        stopRepeating()
        if Self.meaning[usage] == nil { letGo() }
        else if Self.meaning[usage] == .command {
            // The system may keep the end of a ⌘ shortcut to itself. Nothing may stay down.
            for key in down where Self.meaning[key] == nil { down.removeAll { $0 == key }; send(key, down: false) }
        }
    }

    private func stopRepeating() { repeating?.invalidate(); repeating = nil }

    // MARK: On screen

    func tap(_ usage: UInt16, shift: Bool = false) {
        guard !isCovered else { return }
        IdleClose.touched()
        interrupts?()
        guard mayType?(false) != false else { return letGo() }
        if shift { held.append(Self.shift); send(Self.shift, down: true) }
        send(usage, down: true)
        send(usage, down: false)
        letGo()
    }

    /// Characters go as they are, so the computer's keyboard language doesn't matter. Shortcuts, Return, Tab and the space bar are keys.
    func type(_ text: String) {
        guard !isCovered else { return }
        IdleClose.touched()
        guard mayType?(false) != false else { return letGo() }
        let isShortcut = !modifiers.isDisjoint(with: [.control, .option, .command])
        var plain = ""
        func send() { for part in Typed.parts(plain) { try? channel.send(.text, json: part) }; plain = "" }
        for character in text {
            if let key = TypedKeys.key(for: character), isShortcut || character.isWhitespace { send(); tap(key.usage, shift: key.shift) }
            else if !isShortcut { plain.append(character) }
        }
        send()
    }

    /// ⌘V, after the text itself was sent.
    func paste() {
        guard mayType?(false) != false else { return letGo() }
        if !modifiers.contains(.command) { toggle(Self.command) }
        tap(Self.v)
    }

    func toggle(_ usage: UInt16) {
        guard !isCovered else { return }
        IdleClose.touched()
        interrupts?()
        if held.contains(usage) { held.removeAll { $0 == usage }; send(usage, down: false) }
        else { held.append(usage); send(usage, down: true) }
    }

    /// After the key or click they were meant for.
    func letGo() { while let usage = held.popLast() { send(usage, down: false) } }

    func releaseAll() {
        stopRepeating()
        down = []; held = []
        try? channel.send(.releaseAll)
    }
}
