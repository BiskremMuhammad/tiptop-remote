import RemoteKit
import SwiftUI

@main
struct TiptopApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var starting = Starting { try AppModel() }
    @AppStorage("appearance") private var appearance = "auto"
    private var model: AppModel? { try? starting.result.get() }

    var body: some Scene {
        Window("Tiptop Remote", id: "main") {
            Group {
                switch starting.result {
                case .success(let model): MainWindow().environment(model)
                case .failure(ListError.refused): LockedView { starting.tryAgain { try AppModel(.newLists) } }
                case .failure(let error as OldFileError): OldKeyView(error: error) { way in starting.tryAgain { try AppModel(way) } }
                case .failure(let error): CannotStart(error: error) { starting.tryAgain() }
                }
            }
            .frame(minWidth: 820, minHeight: 600)
            .preferredColorScheme(appearance == "light" ? .light : appearance == "dark" ? .dark : nil)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1080, height: 700)

        MenuBarExtra("Tiptop Remote", systemImage: model?.host.viewerName == nil ? "rectangle.on.rectangle" : "rectangle.inset.filled.on.rectangle") {
            StatusMenu(model: model)
        }
    }
}

private struct MainWindow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        VStack(spacing: 0) {
            MainView()
            if model.isUnsaved {
                Text("Tiptop couldn’t save your last change, and keeps trying. Until then, a restart could undo it, and a device you removed could open this Mac again.")
                    .font(.system(size: 13)).foregroundStyle(Theme.accent).multilineTextAlignment(.center).frame(maxWidth: 460).padding(16)
                    .frame(maxWidth: .infinity).background(Theme.base)
            }
        }.onAppear { model.showWindow = { openWindow(id: "main"); NSApp.activate() } }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    // Closing the window must not cut off a device that is connected to this Mac.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func application(_ application: NSApplication, didRegisterForRemoteNotificationsWithDeviceToken address: Data) { SystemNotices.current?.got(address) }
    func application(_ application: NSApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error) { SystemNotices.current?.got(nil) }
}

private struct StatusMenu: View {
    let model: AppModel?
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        // For somebody who refused notifications.
        if model?.account?.request != nil {
            Button("Something needs you…") { openWindow(id: "main"); NSApp.activate() }
            Divider()
        }
        if let model, let name = model.host.viewerName {
            Text("\(name) is viewing this Mac")
            Button("Disconnect \(name)") { model.host.disconnectViewer() }
        } else {
            Text(model?.host.isOn == true ? "Your devices can open this Mac" : model?.host.control.isChosen == true ? "Your devices may not reach this Mac right now" : "This Mac can't be opened")
        }
        if model?.isUnsaved == true { Text("Your last change isn’t saved yet") }
        Divider()
        Button("Open Tiptop Remote") { openWindow(id: "main"); NSApp.activate() }
        Button("Quit Tiptop Remote") { NSApp.terminate(nil) }
    }
}
