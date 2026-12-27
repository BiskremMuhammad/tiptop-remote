import RemoteKit
import SwiftUI

struct SettingsView: View {
    let model: AppModel
    let signingIn: Bool
    let signIn: () -> Void
    let done: () -> Void
    fileprivate var pictures: RealWallpapers { model.viewer.pictures }
    @AppStorage(IdleClose.setting) fileprivate var idleMinutes = 15
    @AppStorage(ClipboardSync.setting) fileprivate var clipboard = true
    @AppStorage(KeySwap.setting) fileprivate var altIsCommand = false

    private enum Page: Hashable { case account, thisMac, security, experience }
    @State private var page: Page?
    @State private var isTyping = false
    private var shown: Page { page ?? (model.account == nil ? .thisMac : .account) }

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                Choice((model.account == nil ? [] : [(Page.account, "Account")]) + [(.thisMac, "This Mac"), (.security, "Security"), (.experience, "Experience")], Binding { shown } set: { page = $0 })
                Group {
                    switch shown {
                    case .account: if let account = model.account { AccountPage(account: account, viewer: model.viewer, signingIn: signingIn, signIn: signIn) }
                    case .thisMac: ThisMacPage(host: model.host, hasAccount: model.account?.phase == .active)
                    case .security: security
                    case .experience: experience
                    }
                }
                .transition(.opacity)
            }
            .animation(.easeOut(duration: 0.2), value: shown)
            .frame(maxWidth: 560).padding(.horizontal, 24).padding(.top, 56).padding(.bottom, 40).frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Backdrop())
        .overlay(alignment: .topTrailing) {
            Button("Done", action: done).buttonStyle(QuietButton()).keyboardShortcut(isTyping ? nil : .cancelAction).padding(.trailing, 12).padding(.top, 8).ignoresSafeArea()
        }
        .onPreferenceChange(IsTypingName.self) { now in MainActor.assumeIsolated { isTyping = now } }
        .task { await model.host.watchPermissions() }
    }
}

private extension SettingsView {
    var security: some View {
        Panel {
            PINRow(pin: model.pin)
            if let account = model.account, account.phase == .active { Line(); RecoveryRow(account: account) }
            Line()
            Row("Close when I stop using it", "Also when this Mac locks") {
                Choice([(5, "5 min"), (15, "15 min"), (60, "1 hour"), (0, "Never")], $idleMinutes)
            }
        }
    }
    var experience: some View {
        VStack(spacing: 24) {
            Panel {
                ThemePicker()
                Line()
                if pictures.hasSwitches {
                    SwitchRow("Real wallpapers", "Of each computer", Binding { pictures.isOn } set: { pictures.set($0) })
                    Line()
                }
                Row("Share the clipboard", "Copy on one computer, paste on the other") { Switch("Share the clipboard", $clipboard) }
                Line()
                Row("Alt works as Command", "For a Windows keyboard on this Mac") { Switch("Alt works as Command", $altIsCommand) }
                if let updates = model.updates {
                    Line()
                    Row("Updates", updates.isReady ? "A new version is ready" : "They come by themselves while nobody uses this Mac") {
                        Button(updates.isReady ? "Restart" : "Check now", action: updates.go).buttonStyle(LinkButton(inRow: true))
                    }
                }
            }
            Text("Tiptop Remote \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
                .font(.system(size: 12)).foregroundStyle(Theme.soft)
        }
    }
}

// MARK: This Mac

private struct ThisMacPage: View {
    let host: HostService
    let hasAccount: Bool
    @State private var opensAtLogin = LoginItem.isOn
    @AppStorage(StayAwake.setting) private var staysAwake = true

    /// With an account, its devices are listed there and nobody needs a pairing code.
    private var paired: [Peer] { host.devices.filter { $0.fromAccount != true } }

    var body: some View {
        VStack(spacing: 22) {
            Panel {
                Row("Let my devices open this Mac", host.problem ?? "See and use this Mac from your other devices. Each time, they first ask for your fingerprint, your face or your PIN.") {
                    Switch("Let my devices open this Mac", Binding { host.control.isChosen } set: { host.setOn($0) })
                }
                if host.control.isChosen {
                    if !host.canCapture { Line(); Row("Allow screen recording", host.askedForCapture ? "Not in the list? Click + there and choose Tiptop Remote." : "So your devices can see this Mac") { Button("Allow…", action: host.askForCapture).buttonStyle(LinkButton()) } }
                    if !host.canControl { Line(); Row("Allow control", "So they can use its mouse and keyboard") { Button("Allow…", action: host.askForControl).buttonStyle(LinkButton()) } }
                    Line()
                    Row("Open Tiptop when this Mac starts") { Switch("Open Tiptop when this Mac starts", Binding { opensAtLogin } set: { LoginItem.set($0); opensAtLogin = LoginItem.isOn }) }
                    Line()
                    Row("Keep this Mac awake while plugged in") { Switch("Keep this Mac awake while plugged in", $staysAwake) }
                    Line()
                    Row("Share my wallpaper", host.sharingProblem ?? "With my own devices") { Switch("Share my wallpaper", Binding { host.sharesWallpaper } set: { host.setSharesWallpaper($0) }) }
                }
            }
            if host.control.isChosen, !hasAccount || !paired.isEmpty {
                Panel("Paired without an account") {
                    ForEach(paired) { device in Row(device.name) { Button("Remove") { host.remove(device) }.buttonStyle(LinkButton()) }; if device != paired.last || !hasAccount { Line() } }
                    if !hasAccount {
                        if host.isPairing { Row("Now click Pair on your other device") { Button("Cancel", action: host.closePairing).buttonStyle(LinkButton()) } }
                        else { Row(paired.isEmpty ? "No devices added yet" : "Another device") { Button("Add a device", action: host.openPairing).buttonStyle(LinkButton()) } }
                    }
                }
            }
        }
        .animation(.easeOut(duration: 0.2), value: host.control.isChosen)
        .onChange(of: host.control.isChosen) { opensAtLogin = LoginItem.isOn }
        .onChange(of: staysAwake) { host.settingsChanged() }
    }
}
