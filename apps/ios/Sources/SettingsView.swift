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
                Text("Settings").font(.system(size: 30, weight: .semibold)).padding(.bottom, 18)
                if let account = model.account { AccountRows(account: account, signIn: signIn); Line() }
                PINRow(pin: model.pin)
                Line()
                Row("Share the clipboard", "Copy on one, paste on the other") { Switch("Share the clipboard", $clipboard) }
                Line()
                Row("Alt works as Command", "For a Windows keyboard on this \(ThisDevice.name)") { Switch("Alt works as Command", $altIsCommand) }
                Line()
                wide("Close when I stop using it", "And when I leave the app") {
                    Choice([(5, "5 min"), (15, "15 min"), (60, "1 hour"), (0, "Never")], $idleMinutes)
                }
                Line()
                wide("Appearance") { Choice([("auto", "Auto"), ("light", "Light"), ("dark", "Dark")], $appearance) }
                Text("Tiptop Remote \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
                    .font(.system(size: 13)).foregroundStyle(Theme.soft).padding(.top, 26)
            }
            .frame(maxWidth: 520).padding(.horizontal, 24).padding(.top, 52).padding(.bottom, 32).frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Backdrop())
        .overlay(alignment: .topTrailing) {
            Button("Done", action: done).buttonStyle(QuietButton()).keyboardShortcut(.cancelAction).padding(.trailing, 6)
        }
    }

    /// Beside its name where there is room, else below.
    private func wide(_ title: String, _ note: String = "", @ViewBuilder _ control: () -> some View) -> some View {
        let control = control()
        return ViewThatFits(in: .horizontal) {
            Row(title, note) { control }.frame(minWidth: 480)
            VStack(alignment: .leading, spacing: 0) { Row(title, note) { EmptyView() }; control.padding(.bottom, 16) }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
