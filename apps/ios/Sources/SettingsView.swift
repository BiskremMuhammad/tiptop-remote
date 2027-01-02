import RemoteKit
import SwiftUI

struct SettingsView: View {
    let model: AppModel
    let signingIn: Bool
    let signIn: () -> Void
    let done: () -> Void
    fileprivate var pictures: RealWallpapers { model.viewer.pictures }
    @AppStorage(IdleClose.setting) private var idleMinutes = 0
    @AppStorage(ClipboardSync.setting) private var clipboard = true
    @AppStorage(KeySwap.setting) private var altIsCommand = false
    @AppStorage(SmallControls.setting) private var hasSmallControls = false
    @State private var showsReport = false

    var body: some View {
        ZStack {
            all.opacity(showsReport ? 0 : 1).disabled(showsReport).accessibilityHidden(showsReport)
            if showsReport, let sent = model.report?.last { LastReportPage(sent: sent) { showsReport = false }.transition(.opacity) }
        }
        .animation(Theme.quick, value: showsReport)
    }

    private var all: some View {
        ScrollingPage(above: 52, done: done) {
            VStack(spacing: 24) {
                Text("Settings").font(.system(size: Theme.text(30), weight: .semibold))
                if let account = model.account { AccountPage(account: account, viewer: model.viewer, signingIn: signingIn, signIn: signIn) }
                Panel("Security") {
                    PINRow(pin: model.pin, viewer: model.viewer)
                    if let account = model.account, account.phase == .active { Line(); RecoveryRow(account: account) }
                    if let notices = model.notices, notices.isOffered { Line(); NoticesRow(notices: notices) }
                    Line()
                    wide("Close when I stop using it", "Also soon after you leave the app") {
                        Choice([(5, "5 min"), (15, "15 min"), (60, "1 hour"), (0, "Never")], $idleMinutes)
                    }
                }
                if let report = model.report { Panel("Make Tiptop better") { ReportRows(report: report) { showsReport = true } } }
                Panel("Experience") {
                    ThemePicker()
                    Line()
                    if pictures.hasSwitches {
                        SwitchRow("Real wallpapers", "Of each computer", Binding { pictures.isOn } set: { pictures.set($0) })
                        Line()
                    }
                    Row("Share the clipboard", "Copy on one computer, paste on the other") { Switch("Share the clipboard", $clipboard) }
                    Line()
                    Row("Alt works as Command", "For a Windows keyboard on this \(ThisDevice.name)") { Switch("Alt works as Command", $altIsCommand) }
                    Line()
                    wide("Shortcuts", "Hold this key to see them") { WithShortcutKey { Choice(ShortcutKey.choices, $0) } }
                    Line()
                    Row("Small controls", "One icon instead of the bar") { Switch("Small controls", $hasSmallControls) }
                }
            }
            .frame(maxWidth: 560).padding(.horizontal, 16)
        }
    }

    /// Beside its name where there is room, else below.
    private func wide(_ title: String, _ note: String = "", @ViewBuilder _ control: () -> some View) -> some View {
        let control = control()
        return ViewThatFits(in: .horizontal) {
            Row(title, note) { control }.frame(minWidth: 440)
            VStack(alignment: .leading, spacing: 0) { Row(title, note) { EmptyView() }; control.padding(.bottom, 16) }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
