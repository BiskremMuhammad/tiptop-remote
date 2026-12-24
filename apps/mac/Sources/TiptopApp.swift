import SwiftUI

@main
struct TiptopApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var model = AppModel()

    var body: some Scene {
        Window("Tiptop Remote", id: "main") {
            MainWindow().environment(model)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1080, height: 700)

        MenuBarExtra("Tiptop Remote", systemImage: model.host.viewerName == nil ? "rectangle.on.rectangle" : "rectangle.inset.filled.on.rectangle") {
            StatusMenu().environment(model)
        }
    }
}

private struct MainWindow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        MainView().onAppear { model.showWindow = { openWindow(id: "main"); NSApp.activate() } }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    // Closing the window must not cut off a device that is connected to this Mac.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

private struct StatusMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if let name = model.host.viewerName {
            Text("\(name) is viewing this Mac")
            Button("Disconnect \(name)") { model.host.disconnectViewer() }
        } else {
            Text(model.host.isOn ? "Your devices can open this Mac" : "This Mac can't be opened")
        }
        Divider()
        Button("Open Tiptop Remote") { openWindow(id: "main"); NSApp.activate() }
        Button("Quit Tiptop Remote") { NSApp.terminate(nil) }
    }
}
