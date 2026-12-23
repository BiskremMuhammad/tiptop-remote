import RemoteKit
import SwiftUI

struct SettingsView: View {
    let model: AppModel
    let signIn: () -> Void
    let done: () -> Void
    @AppStorage(IdleClose.setting) private var idleMinutes = 15
    @AppStorage("appearance") private var appearance = "auto"
    @AppStorage(ClipboardSync.setting) private var clipboard = true
    @AppStorage(KeySwap.setting) private var altIsCommand = false

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                Text("Settings").font(.system(size: 28, weight: .semibold)).padding(.bottom, 22)
                if let account = model.account { AccountRows(account: account, signIn: signIn); Line() }
                PINRow(pin: model.pin)
                Line()
                ThisMacRows(host: model.host, hasAccount: model.account?.phase == .active)
                Line()
                Row("Share the clipboard", "Copy on one, paste on the other") { Switch("Share the clipboard", $clipboard) }
                Line()
                Row("Alt works as Command", "For a Windows keyboard on this Mac") { Switch("Alt works as Command", $altIsCommand) }
                Line()
                Row("Close when I stop using it", "It also closes when this Mac locks or sleeps") {
                    Choice([(5, "5 min"), (15, "15 min"), (60, "1 hour"), (0, "Never")], $idleMinutes)
                }
                Line()
                Row("Appearance") { Choice([("auto", "Auto"), ("light", "Light"), ("dark", "Dark")], $appearance) }
                Text("Tiptop Remote \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
                    .font(.system(size: 12)).foregroundStyle(Theme.soft).padding(.top, 26)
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

// MARK: This Mac

private struct ThisMacRows: View {
    let host: HostService
    let hasAccount: Bool
    @State private var opensAtLogin = LoginItem.isOn
    @AppStorage(StayAwake.setting) private var staysAwake = true

    /// With an account, its devices are listed there and nobody needs a pairing code.
    private var paired: [Peer] { host.devices.filter { $0.fromAccount != true } }

    var body: some View {
        VStack(spacing: 0) {
            Row("Let my devices open this Mac", host.problem ?? "Touch ID or your PIN, every time") { Switch("Let my devices open this Mac", Binding { host.isOn } set: { host.setOn($0) }) }
            if host.isOn {
                if !host.canCapture { small("Allow screen recording, so they can see this Mac", "Allow…", host.askForCapture) }
                if !host.canControl { small("Allow control, so they can use its mouse and keyboard", "Allow…", host.askForControl) }
                option("Open Tiptop when this Mac starts", Binding { opensAtLogin } set: { LoginItem.set($0); opensAtLogin = LoginItem.isOn })
                option("Keep this Mac awake while plugged in", $staysAwake)
                ForEach(paired) { device in small(device.name, "Remove") { host.remove(device) } }
                if !hasAccount {
                    if host.isPairing { small("Now click Pair on your other device", "Cancel", host.closePairing) }
                    else { small(paired.isEmpty ? "No devices added yet" : "", "Add a device", host.openPairing) }
                }
            }
        }
        .padding(.bottom, host.isOn ? 10 : 0)
        .onChange(of: host.isOn) { opensAtLogin = LoginItem.isOn }
        .onChange(of: staysAwake) { host.settingsChanged() }
    }

    private func small(_ text: String, _ button: String, _ action: @escaping () -> Void) -> some View { SmallRow(text, "", button, action) }
    private func option(_ text: String, _ on: Binding<Bool>) -> some View {
        HStack {
            Text(text).font(.system(size: 13)).foregroundStyle(Theme.soft)
            Spacer()
            Switch(text, on).controlSize(.mini).padding(.trailing, 10)
        }
        .frame(height: 32).padding(.leading, 14)
    }
}
