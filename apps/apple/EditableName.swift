import SwiftUI

/// While a name is being typed, Return and Esc belong to it.
struct IsTypingName: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

/// The app lock puts the keyboard away. That isn't clicking somewhere else: what was typed waits until it comes back.
@MainActor @Observable final class TypingPause {
    static let now = TypingPause()
    var isOn = false
}

extension View {
    /// The field that had the keyboard when the lock put it away gets it back. iOS may move the focus while the lock's own window has the keys.
    func typingGoesOn(_ focused: FocusState<Bool>.Binding) -> some View { modifier(TypingGoesOn(focused: focused)) }
}

private struct TypingGoesOn: ViewModifier {
    let focused: FocusState<Bool>.Binding
    @State private var wasInterrupted = false
    func body(content: Content) -> some View {
        content
            .onChange(of: focused.wrappedValue) { _, now in if !now, TypingPause.now.isOn { wasInterrupted = true } }
            .onChange(of: TypingPause.now.isOn) { _, isOn in
                if !isOn, wasInterrupted { wasInterrupted = false; focused.wrappedValue = true }
            }
    }
}

/// A name that turns into a text field when you click it.
struct EditableName: View {
    let name: String, label: String, size: CGFloat, isOn: Bool, placeholder: String
    /// In a row of the home screen, where only the field itself is needed.
    private let inRow: Bool
    private let isTitle: Bool?
    @Binding var editing: Bool
    let save: (String) -> Void
    @State private var typed = ""
    @State private var over = false
    @FocusState private var focused: Bool

    init(_ name: String, _ label: String, size: CGFloat, isTitle: Bool? = nil, isOn: Bool = true, placeholder: String = "Name", inRow: Bool = false, editing: Binding<Bool>, save: @escaping (String) -> Void) {
        self.name = name; self.label = label; self.size = size; self.isTitle = isTitle; self.isOn = isOn; self.placeholder = placeholder; self.inRow = inRow; _editing = editing; self.save = save
    }
    /// In the middle, and not in a row. By the designer's size: large text is large in rows too.
    private var isBig: Bool { isTitle ?? (size > 18) }
    /// In a list of Settings.
    private var inList: Bool { !isBig && !inRow }

    var body: some View {
        Group {
            if editing {
                TextField(placeholder, text: $typed).textFieldStyle(.plain).focused($focused).multilineTextAlignment(isBig ? .center : .leading)
                    .tint(Theme.accent).submitLabel(.done).onSubmit(finish).autocorrectionDisabled()
                    #if os(macOS)
                    .onExitCommand { editing = false }
                    #endif
                    .padding(.horizontal, 10).padding(.vertical, isBig ? 2 : 4).frame(maxWidth: inRow ? .infinity : isBig ? 360 : 240, minHeight: inRow ? 38 : nil).background(Theme.fill, in: .rect(cornerRadius: inRow ? 11 : isBig ? 12 : 8))
                    // Only the field around the letters is new. They stay where they are, and so does all around them.
                    .padding(.leading, inList ? -10 : 0).padding(.vertical, inList ? -4 : 0)
                    .overlay { if inRow { RoundedRectangle(cornerRadius: 11).strokeBorder(Theme.accent, lineWidth: 1.5) } }
                    .onAppear { typed = name; focused = true }
                    // Clicking somewhere else keeps what was typed.
                    .onChange(of: focused) { _, now in if !now, !TypingPause.now.isOn { finish() } }
                    .typingGoesOn($focused)
            } else if isOn {
                Button { editing = true } label: {
                    Text(name.isEmpty ? placeholder : name).foregroundStyle(name.isEmpty ? Theme.soft : Theme.text).lineLimit(Theme.lines(1)).minimumScaleFactor(Theme.isLarge || inList ? 1 : 0.6).multilineTextAlignment(isBig && Theme.isLarge ? .center : .leading)
                        .overlay(alignment: .trailing) {
                            Image(systemName: "pencil").font(.system(size: Theme.text(isBig ? 15 : 11, atMost: isBig ? 21 : 15))).foregroundStyle(Theme.soft).offset(x: isBig ? 24 : 18).opacity(shows ? 1 : 0).accessibilityHidden(true)
                        }
                        .padding(.trailing, isBig ? 0 : 20).contentShape(.rect)
                }
                .buttonStyle(.plain).onHover { over = $0 }.help("Rename").accessibilityLabel(name.isEmpty ? placeholder : name).accessibilityHint(label)
            } else { Text(name).lineLimit(Theme.lines(1)).minimumScaleFactor(Theme.isLarge ? 1 : 0.6).multilineTextAlignment(isBig && Theme.isLarge ? .center : .leading) }
        }
        .font(.system(size: size, weight: isBig || inRow ? .semibold : .medium))
        .preference(key: IsTypingName.self, value: editing)
    }

    #if os(macOS)
    private var shows: Bool { over }
    #else
    private var shows: Bool { true }
    #endif

    private func finish() {
        guard editing else { return }
        editing = false
        if typed.trimmingCharacters(in: .whitespacesAndNewlines) != name { save(typed) }
    }
}
