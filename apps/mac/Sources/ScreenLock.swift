import AppKit
import Carbon.HIToolbox
import RemoteKit

/// This Mac's lock screen. macOS has no call for locking that apps may use, so Tiptop presses Lock Screen's keys, Control-Command-Q, with the right
/// it already has for the keyboard.
@MainActor
enum ScreenLock {
    /// Also while another user is in front, or nobody: then keys would reach them, not us.
    static var isLocked: Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return true }
        return session["CGSSessionScreenIsLocked"] as? Bool == true || session[kCGSessionOnConsoleKey] as? Bool != true
    }

    static func again() -> LockAgain {
        LockAgain(isLocked: { isLocked }, lock: lock) { news in
            switch news {
            case .locks(1): log.info("Locks the screen again")
            case .locks(let attempt): log.error("The screen isn't locked yet, try \(attempt, privacy: .public)")
            case .isLocked: log.info("The screen is locked again")
            case .givesUp: log.error("The screen could not be locked again")
            }
        }
    }

    private static func lock() {
        #if DEBUG
        // A copy for trying things out never locks the Mac of whoever tries.
        log.info("Would lock the screen now")
        #else
        guard AXIsProcessTrusted() else { return log.error("Tiptop may not press keys here") }
        let source = CGEventSource(stateID: .hidSystemState), code = keyCodeOfQ
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
            event?.flags = [.maskControl, .maskCommand]
            event?.post(tap: .cghidEventTap)
        }
        #endif
    }

    /// Shortcuts go by the letter, and Q is elsewhere on a French keyboard. One without Latin letters has them while Command is held.
    static var keyCodeOfQ: CGKeyCode {
        let usual = CGKeyCode(kVK_ANSI_Q)
        guard let keyboard = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(keyboard, kTISPropertyUnicodeKeyLayoutData) else { return usual }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        return data.withUnsafeBytes { bytes in
            guard let layout = bytes.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return usual }
            func types(_ code: CGKeyCode) -> Bool {
                var dead: UInt32 = 0, length = 0, characters = [UniChar](repeating: 0, count: 4)
                let result = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDown), UInt32(cmdKey >> 8), UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask),
                                            &dead, characters.count, &length, &characters)
                return result == noErr && String(utf16CodeUnits: characters, count: length).lowercased() == "q"
            }
            return types(usual) ? usual : (0..<128).first(where: types) ?? usual
        }
    }
}
