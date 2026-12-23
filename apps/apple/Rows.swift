import RemoteKit
import SwiftUI

// What the settings pages are made of.

struct Line: View { var body: some View { Theme.line.frame(height: 1) } }

/// A few words side by side; one is chosen.
struct Choice<Value: Hashable>: View {
    let options: [(Value, String)]
    @Binding var chosen: Value
    init(_ options: [(Value, String)], _ chosen: Binding<Value>) { self.options = options; _chosen = chosen }
    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.0) { value, name in
                Button { chosen = value } label: {
                    Text(name).font(.system(size: Theme.small)).foregroundStyle(value == chosen ? Theme.text : Theme.soft).padding(.horizontal, options.count > 3 ? 11 : 16).frame(height: Theme.choiceHeight)
                        .background(value == chosen ? Theme.panel : .clear, in: .rect(cornerRadius: 10)).contentShape(.rect)
                }
                .buttonStyle(.plain).accessibilityAddTraits(value == chosen ? .isSelected : [])
            }
        }
        .padding(3).background(Theme.fill, in: .rect(cornerRadius: 13)).fixedSize()
    }
}

struct SmallRow: View {
    let text: String, note: String, button: String?
    let action: () -> Void
    init(_ text: String, _ note: String = "", _ button: String?, _ action: @escaping () -> Void) { self.text = text; self.note = note; self.button = button; self.action = action }
    var body: some View {
        HStack(spacing: 8) {
            Text(text).font(.system(size: Theme.small)).foregroundStyle(Theme.soft).lineLimit(1)
            Spacer()
            Text(note).font(.system(size: Theme.small - 1)).foregroundStyle(Theme.soft).lineLimit(1).padding(.trailing, button == nil ? 10 : 0)
            if let button { Button(button, action: action).buttonStyle(LinkButton()) }
        }
        .frame(minHeight: Theme.rowHeight).padding(.leading, 14)
    }
}

struct Row<Control: View>: View {
    let title: String, note: String
    let control: Control
    init(_ title: String, _ note: String = "", @ViewBuilder control: () -> Control) { self.title = title; self.note = note; self.control = control() }
    var body: some View {
        HStack(spacing: 24) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).fontWeight(.medium)
                if !note.isEmpty { Text(note).font(.system(size: Theme.small)).foregroundStyle(Theme.soft).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 0)
            control
        }
        .frame(minHeight: 64)
    }
}

struct Switch: View {
    let label: String
    @Binding var on: Bool
    init(_ label: String, _ on: Binding<Bool>) { self.label = label; _on = on }
    var body: some View { Toggle(label, isOn: $on).labelsHidden().toggleStyle(.switch).tint(Theme.accent) }
}

// MARK: PIN

struct PINRow: View {
    enum Step: Equatable { case idle, new, again(String) }
    let pin: PINStore
    @State private var step = Step.idle
    @State private var note = ""

    var body: some View {
        VStack(spacing: 0) {
            Row("Your PIN", note.isEmpty ? (pin.isSet ? "One PIN for all your devices, if \(Biometric.name) can’t be used" : "Not set. Use it when \(Biometric.name) can’t be used") : note) {
                if step == .idle { Button(pin.isSet ? "Change" : "Set") { Task { await start() } }.buttonStyle(LinkButton()) }
                else { Button("Cancel") { step = .idle; note = "" }.buttonStyle(LinkButton()) }
            }
            switch step {
            case .idle: EmptyView()
            case .new: field("New PIN, 6 numbers") { step = .again($0) }.id(1)
            case .again(let first): field("Type it again") { finish(first, $0) }.id(2)
            }
        }
    }

    private func field(_ title: String, _ next: @escaping (String) -> Void) -> some View {
        VStack(spacing: 8) { Text(title).font(.system(size: Theme.small)).foregroundStyle(Theme.soft); PINField(label: title, done: next) }.padding(.bottom, 18)
    }

    /// Someone at an unlocked device must not be able to give themselves a PIN.
    private func start() async {
        note = ""
        if await ThisDevice.ownerIsHere(pin.isSet ? "change your PIN" : "set your PIN") { step = .new }
    }

    private func finish(_ first: String, _ second: String) {
        guard first == second else { note = "Those didn’t match. Try again."; step = .new; return }
        do { try pin.set(first); note = "Saved. Each computer gets it the next time you open it with \(Biometric.name)." } catch { note = error.localizedDescription }
        step = .idle
    }
}
