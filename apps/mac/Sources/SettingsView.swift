import LocalAuthentication
import RemoteKit
import SwiftUI

struct SettingsView: View {
    let model: AppModel
    let done: () -> Void
    @AppStorage("appearance") private var appearance = "auto"
    @AppStorage(ClipboardSync.setting) private var clipboard = true
    @AppStorage(KeySwap.setting) private var altIsCommand = false

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                Text("Settings").font(.system(size: 28, weight: .semibold)).padding(.bottom, 22)
                PINRow(pin: model.pin)
                Line()
                ThisMacRows(host: model.host)
                Line()
                Row("Share the clipboard", "Copy on one, paste on the other") { Switch("Share the clipboard", $clipboard) }
                Line()
                Row("Alt works as Command", "For a Windows keyboard on this Mac") { Switch("Alt works as Command", $altIsCommand) }
                Line()
                Row("Appearance") {
                    HStack(spacing: 0) {
                        ForEach(["auto", "light", "dark"], id: \.self) { mode in
                            Button { appearance = mode } label: {
                                Text(mode.capitalized).font(.system(size: 13)).foregroundStyle(mode == appearance ? Theme.text : Theme.soft).padding(.horizontal, 16).frame(height: 30)
                                    .background(mode == appearance ? Theme.panel : .clear, in: .rect(cornerRadius: 10)).contentShape(.rect)
                            }
                            .buttonStyle(.plain).accessibilityAddTraits(mode == appearance ? .isSelected : [])
                        }
                    }
                    .padding(3).background(Theme.fill, in: .rect(cornerRadius: 13))
                }
            }
            .frame(maxWidth: 520).padding(.horizontal, 24).padding(.vertical, 56).frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .defaultScrollAnchor(.center)
        .background(Backdrop())
        .overlay(alignment: .topTrailing) {
            Button("Done", action: done).buttonStyle(QuietButton()).keyboardShortcut(.cancelAction).padding(.trailing, 12).padding(.top, 8).ignoresSafeArea()
        }
        .task {
            // macOS doesn't announce permission changes.
            while !Task.isCancelled {
                model.host.refreshPermissions()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }
}

private struct Line: View { var body: some View { Theme.line.frame(height: 1) } }

private struct Row<Control: View>: View {
    let title: String, note: String
    let control: Control
    init(_ title: String, _ note: String = "", @ViewBuilder control: () -> Control) { self.title = title; self.note = note; self.control = control() }
    var body: some View {
        HStack(spacing: 24) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).fontWeight(.medium)
                if !note.isEmpty { Text(note).font(.system(size: 13)).foregroundStyle(Theme.soft).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 0)
            control
        }
        .frame(minHeight: 64)
    }
}

private struct Switch: View {
    let label: String
    @Binding var on: Bool
    init(_ label: String, _ on: Binding<Bool>) { self.label = label; _on = on }
    var body: some View { Toggle(label, isOn: $on).labelsHidden().toggleStyle(.switch).tint(Theme.accent) }
}

// MARK: PIN

private struct PINRow: View {
    enum Step: Equatable { case idle, new, again(String) }
    let pin: PINStore
    @State private var step = Step.idle
    @State private var note = ""

    var body: some View {
        VStack(spacing: 0) {
            Row("Your PIN", note.isEmpty ? (pin.isSet ? "One PIN for all your devices, if Touch ID can’t be used" : "Not set. Use it when Touch ID can’t be used") : note) {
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
        VStack(spacing: 8) { Text(title).font(.system(size: 13)).foregroundStyle(Theme.soft); PINField(label: title, done: next) }.padding(.bottom, 18)
    }

    /// Someone at an unlocked Mac must not be able to give themselves a PIN.
    private func start() async {
        note = ""
        let context = LAContext()
        defer { context.invalidate() }
        if (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: pin.isSet ? "change your PIN" : "set your PIN")) == true { step = .new }
    }

    private func finish(_ first: String, _ second: String) {
        guard first == second else { note = "Those didn’t match. Try again."; step = .new; return }
        do { try pin.set(first); note = "Saved. Each computer gets it the next time you open it with Touch ID." } catch { note = error.localizedDescription }
        step = .idle
    }
}

// MARK: This Mac

private struct ThisMacRows: View {
    let host: HostService

    var body: some View {
        VStack(spacing: 0) {
            Row("Let my devices open this Mac", host.problem ?? "Touch ID or your PIN, every time") { Switch("Let my devices open this Mac", Binding { host.isOn } set: { host.setOn($0) }) }
            if host.isOn {
                if !host.canCapture { small("Allow screen recording, so they can see this Mac", "Allow…", host.askForCapture) }
                if !host.canControl { small("Allow control, so they can use its mouse and keyboard", "Allow…", host.askForControl) }
                ForEach(host.devices) { device in small(device.name, "Remove") { host.remove(device) } }
                if host.isPairing { small("Now click Pair on your other device", "Cancel", host.closePairing) }
                else { small(host.devices.isEmpty ? "No devices added yet" : "", "Add a device", host.openPairing) }
            }
        }
        .padding(.bottom, host.isOn ? 10 : 0)
    }

    private func small(_ text: String, _ button: String, _ action: @escaping () -> Void) -> some View {
        HStack {
            Text(text).font(.system(size: 13)).foregroundStyle(Theme.soft).lineLimit(1)
            Spacer()
            Button(button, action: action).buttonStyle(LinkButton())
        }
        .frame(height: 32).padding(.leading, 14)
    }
}
