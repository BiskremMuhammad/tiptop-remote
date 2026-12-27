import Carbon
import SwiftUI

/// Six dots. Deliberately not a text field: the system and password managers have nothing to fill in, save or suggest.
struct PINField: View {
    let label: String
    let done: (String) -> Void
    @State private var digits = ""
    @FocusState private var focused: Bool
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        HStack(spacing: 14) {
            ForEach(0..<6, id: \.self) { i in
                Circle().fill(i < digits.count ? Theme.text : Theme.line).frame(width: 11, height: 11)
            }
        }
        .frame(width: 190, height: 46)
        .background(Theme.fill, in: .rect(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.accent, lineWidth: focused ? 1.5 : 0) }
        .contentShape(.rect)
        .focusable().focusEffectDisabled().focused($focused)
        .onTapGesture { focused = true }
        .onKeyPress(phases: [.down, .repeat]) { press in
            if press.key == .delete || press.characters == "\u{7F}" { _ = digits.popLast(); return .handled }
            guard press.phase == .down, press.characters.count == 1, let digit = press.characters.first?.wholeNumberValue, digits.count < 6 else { return .ignored }
            digits += String(digit)
            if digits.count == 6 {
                let pin = digits
                digits = ""
                done(pin)
            }
            return .handled
        }
        // While a PIN is typed, other apps can't read the keyboard.
        .onAppear { focused = true; EnableSecureEventInput() }
        .onDisappear { DisableSecureEventInput() }
        // After a page that lay over it.
        .onChange(of: enabled) { if $1 { focused = true } }
        .accessibilityElement().accessibilityLabel(label).accessibilityValue("\(digits.count) of 6 numbers typed")
    }
}
