import RemoteKit
import SwiftUI

struct SettingsView: View {
    let model: AppModel
    let signingIn: Bool
    let signIn: () -> Void
    let done: () -> Void
    fileprivate var pictures: RealWallpapers { model.viewer.pictures }
    @AppStorage(IdleClose.setting) fileprivate var idleMinutes = 0
    @AppStorage(ClipboardSync.setting) fileprivate var clipboard = true
    @AppStorage(KeySwap.setting) fileprivate var altIsCommand = false
    @AppStorage(SmallControls.setting) fileprivate var hasSmallControls = false

    private enum Page: Hashable { case account, thisMac, security, experience }
    @State private var page: Page?
    @State private var isTyping = false
    @State fileprivate var showsReport = false
    private var shown: Page { page ?? (model.account == nil ? .thisMac : .account) }

    var body: some View {
        ZStack {
            ScrollViewReader { reader in pages.environment(\.focusScroll, reader) }
            .background(Backdrop())
            .overlay(alignment: .topTrailing) {
                Button("Done", action: done).buttonStyle(QuietButton()).keyboardShortcut(isTyping || showsReport ? nil : .cancelAction).padding(.trailing, 12).padding(.top, 8).ignoresSafeArea()
            }
            .opacity(showsReport ? 0 : 1).disabled(showsReport).accessibilityHidden(showsReport)
            if showsReport, let sent = model.report?.last { LastReportPage(sent: sent) { showsReport = false }.transition(.opacity) }
        }
        .animation(Theme.quick, value: showsReport)
        .onPreferenceChange(IsTypingName.self) { now in MainActor.assumeIsolated { isTyping = now } }
        .task { await model.host.watchPermissions() }
        // The person may answer the system's question, or change it in its settings, beside this window.
        .task { while !Task.isCancelled { await model.notices?.readPermission(); try? await Task.sleep(for: .seconds(2)) } }
    }

    private var pages: some View {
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
    }
}

private extension SettingsView {
    var security: some View {
        VStack(spacing: 28) {
            Panel {
                PINRow(pin: model.pin, viewer: model.viewer)
                if let account = model.account, account.phase == .active { Line(); RecoveryRow(account: account) }
                if let notices = model.notices, notices.isOffered { Line(); NoticesRow(notices: notices) }
                Line()
                Row("Close when I stop using it", "Also when this Mac locks") {
                    Choice([(5, "5 min"), (15, "15 min"), (60, "1 hour"), (0, "Never")], $idleMinutes)
                }
            }
            if let report = model.report { Panel { ReportRows(report: report) { showsReport = true } } }
        }
    }
    var experience: some View {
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
            Line()
            Row("Shortcuts", "Hold this key to see them") { WithShortcutKey { Choice(ShortcutKey.choices, $0) } }
            Line()
            Row("Small controls", "One icon instead of the bar") { Switch("Small controls", $hasSmallControls) }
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
                    Row("Share my wallpaper", host.sharingWords) { Switch("Share my wallpaper", Binding { host.sharesWallpaper } set: { host.setSharesWallpaper($0) }) }
                }
            }
            if host.control.isChosen, !hasAccount || !paired.isEmpty {
                Panel("Paired without an account") {
                    ForEach(paired) { device in PairedRow(device: device, host: host); if device != paired.last || !hasAccount { Line() } }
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

/// As a `Row`, with a name that can be changed as in the account's list. It is only the name here: the device doesn't hear of it.
private struct PairedRow: View {
    let device: Peer, host: HostService
    @State private var editing = false
    @State private var removing: Peer?
    var body: some View {
        Beside(spacing: 24, alignment: .leading) {
            EditableName(device.name, "Rename \(device.name)", size: Theme.body, isTitle: false, editing: $editing) { host.rename(device, to: $0) }.comesIntoView()
            if !Theme.isHuge { Spacer(minLength: 0) }
            // What was typed isn't kept.
            Button("Remove") { editing = false; removing = device }.buttonStyle(LinkButton()).fixedSize().comesIntoView()
        }
        .padding(.vertical, 10).frame(maxWidth: Theme.isHuge ? .infinity : nil, minHeight: 54, alignment: .leading)
        .asksIfSure("Remove \(device.name)?", $removing) { device in
            Button("Remove", role: .destructive) { host.remove(device) }
        } note: { _ in Text("It can’t open this Mac any more.") }
    }
}
