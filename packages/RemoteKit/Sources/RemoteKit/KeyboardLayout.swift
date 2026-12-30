#if os(macOS)
import Carbon
import Foundation

/// What a keyboard of the Mac writes, as far as the key of the shortcuts needs to know it.
@MainActor
public enum KeyboardLayout {
    /// Whether the keyboard in use needs Option for ordinary characters: a German one for @, a Polish one for ł. Then right Option is for typing.
    /// Cheap enough to ask with every key: it is worked out again only for another keyboard.
    public static var needsOption: Bool {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(), let name = name(source) else { return false }
        if last?.name != name { last = (name, needsOption(source)) }
        return last?.needs == true
    }
    private static var last: (name: String, needs: Bool)?

    /// The system tells every app when another one is chosen.
    public static let changed = Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String)

    static func name(_ source: TISInputSource) -> String? { property(source, kTISPropertyInputSourceID) as? String }
    private static func property(_ source: TISInputSource, _ key: CFString) -> AnyObject? { TISGetInputSourceProperty(source, key).map { Unmanaged<AnyObject>.fromOpaque($0).takeUnretainedValue() } }

    static func needsOption(_ source: TISInputSource) -> Bool {
        guard let layout = property(source, kTISPropertyUnicodeKeyLayoutData) as? Data else { return false }
        return !onlyWithOption(layout, language: (property(source, kTISPropertyInputSourceLanguages) as? [String])?.first).isEmpty
    }

    /// The ordinary characters that it writes with Option, or Option and Shift, but not without. € isn't one: the US keyboard has it only there too.
    static func onlyWithOption(_ layout: Data, language: String?) -> Set<String> {
        let own = language.flatMap { Locale(identifier: $0).exemplarCharacterSet }
        func isOrdinary(_ text: String) -> Bool {
            guard text.unicodeScalars.count == 1, let one = text.unicodeScalars.first else { return false }
            return "@#[]{}|\\~".unicodeScalars.contains(one) || one.properties.isAlphabetic && !CharacterSet.nonBaseCharacters.contains(one) && own?.contains(one) == true
        }
        let none: UInt32 = 0, shift = UInt32(shiftKey >> 8), option = UInt32(optionKey >> 8)
        return layout.withUnsafeBytes { bytes -> Set<String> in
            guard let start = bytes.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return [] }
            let kind = UInt32(LMGetKbdType())
            func write(_ key: UInt16, _ held: UInt32, after dead: inout UInt32) -> String {
                var count = 0, characters = [UniChar](repeating: 0, count: 8)
                UCKeyTranslate(start, key, UInt16(kUCKeyActionDown), held, kind, 0, &dead, characters.count, &count, &characters)
                return String(utf16CodeUnits: characters, count: count)
            }
            /// An accent alone writes nothing. With the space bar it writes itself, and with `letters` those.
            func all(_ held: [UInt32], after accents: Bool) -> Set<String> {
                var all: Set<String> = []
                for key in keys { for held in held {
                    var dead: UInt32 = 0
                    all.insert(write(key, held, after: &dead))
                    guard dead != 0 else { continue }
                    var alone = dead
                    all.insert(write(UInt16(kVK_Space), none, after: &alone))
                    if accents { for letter in keys { for held in [none, shift] { var accent = dead; all.insert(write(letter, held, after: &accent)) } } }
                } }
                return all
            }
            return all([option, option | shift], after: false).subtracting(all([none, shift], after: true)).filter(isOrdinary)
        }
    }
    /// Those that write.
    private nonisolated static let keys = (UInt16(0)...50).filter { ![kVK_Return, kVK_Tab, kVK_Space].contains(Int($0)) }
}
#endif
