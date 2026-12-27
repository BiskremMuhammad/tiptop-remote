import RemoteKit
import SwiftUI

/// On the page that opens Tiptop itself. The one that opens a computer names it.
extension PINQuestion {
    var title: String {
        switch self {
        case .first: "Enter your PIN"
        case .wrong(let left): NameWords.wrong(left)
        }
    }
}

/// Six dots and our own number keys. Deliberately not a text field: the system, password managers and other keyboards have
/// nothing to fill in, save, suggest or read.
struct PINField: View {
    let label: String
    let done: (String) -> Void
    @State private var digits = ""
    @FocusState private var focused: Bool
    @Environment(\.isEnabled) private var enabled
    /// Compact on a phone that lies on its side.
    @Environment(\.verticalSizeClass) private var room
    private var tall: Bool { room != .compact }
    private var key: CGSize { CGSize(width: 88, height: tall ? 52 : 44) }

    var body: some View {
        VStack(spacing: tall ? 20 : 10) {
            HStack(spacing: 16) {
                ForEach(0..<6, id: \.self) { i in Circle().fill(i < digits.count ? Theme.text : Theme.line).frame(width: 12, height: 12) }
            }
            .frame(height: 20)
            .accessibilityElement().accessibilityLabel(label).accessibilityValue("\(digits.count) of 6 numbers typed")
            VStack(spacing: tall ? 8 : 5) {
                ForEach([["1", "2", "3"], ["4", "5", "6"], ["7", "8", "9"]], id: \.self) { row in HStack(spacing: 8) { ForEach(row, id: \.self, content: number) } }
                HStack(spacing: 8) {
                    Color.clear.frame(width: key.width, height: key.height)
                    number("0")
                    Button { _ = digits.popLast() } label: { Image(systemName: "delete.left").font(.system(size: 20)).frame(width: key.width, height: key.height).contentShape(.rect) }
                        .buttonStyle(.plain).foregroundStyle(Theme.soft).opacity(digits.isEmpty ? 0 : 1).accessibilityLabel("Delete")
                }
            }
        }
        // A connected keyboard works too.
        .focusable().focusEffectDisabled().focused($focused)
        .onKeyPress(phases: [.down, .repeat]) { press in
            if press.key == .delete || press.characters == "\u{7F}" || press.characters == "\u{8}" { _ = digits.popLast(); return .handled }
            guard press.phase == .down, press.characters.count == 1, let digit = press.characters.first?.wholeNumberValue else { return .ignored }
            type(String(digit))
            return .handled
        }
        .onAppear { focused = true }
        // After a page that lay over it.
        .onChange(of: enabled) { if $1 { focused = true } }
        .onDisappear { digits = "" }
    }

    private func number(_ digit: String) -> some View {
        Button { type(digit) } label: { Text(digit) }.buttonStyle(NumberKey(size: key))
    }

    private func type(_ digit: String) {
        guard digits.count < 6 else { return }
        digits += digit
        guard digits.count == 6 else { return }
        let pin = digits
        digits = ""
        done(pin)
    }
}

private struct NumberKey: ButtonStyle {
    let size: CGSize
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: Theme.text(26, atMost: 34))).foregroundStyle(Theme.text).frame(width: size.width, height: size.height)
            .background(Theme.fill, in: .capsule).contentShape(.capsule).opacity(configuration.isPressed ? 0.5 : 1)
    }
}
