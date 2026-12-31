import Carbon
import RemoteKit
import SwiftUI

@main
struct TiptopApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var starting: Starting<AppModel>
    /// Beside the app itself, so that a version that can't start can still be replaced.
    @State private var updates: Updates?
    @AppStorage("appearance") private var appearance = "auto"
    private var model: AppModel? { try? starting.result.get() }

    init() {
        let starting = Starting { try AppModel() }
        _starting = State(initialValue: starting)
        let isBusy = { (try? starting.result.get())?.isBusy ?? false }
        #if DEBUG
        _updates = State(initialValue: Demo.updates(isBusy))
        #else
        _updates = State(initialValue: Updates(isBusy: isBusy))
        #endif
    }

    var body: some Scene {
        Window("Tiptop Remote", id: "main") {
            Group {
                switch starting.result {
                case .success(let model): MainWindow(updates: updates).environment(model)
                case .failure(ListError.refused): LockedView { starting.tryAgain { try AppModel(.newLists) } }
                case .failure(let error): CannotStart(error: error) { starting.tryAgain() }
                }
            }
            .overlay(alignment: .bottom) { if model == nil, let updates, updates.wantsHelp { UpdateCard(updates: updates) } }
            .frame(minWidth: 820, minHeight: 600)
            .preferredColorScheme(appearance == "light" ? .light : appearance == "dark" ? .dark : nil)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1080, height: 700)
        .commands { if let updates { CommandGroup(after: .appInfo) { LookForUpdates(updates: updates) } } }

        MenuBarExtra("Tiptop Remote", systemImage: model?.host.viewerName == nil ? "rectangle.on.rectangle" : "rectangle.inset.filled.on.rectangle") {
            StatusMenu(model: model, updates: updates)
        }
    }
}

private struct LookForUpdates: View {
    let updates: Updates
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("Check for updates") {
            openWindow(id: "main")
            updates.lookInHelp()
        }
    }
}

private struct MainWindow: View {
    let updates: Updates?
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        VStack(spacing: 0) {
            MainView(updates: updates)
            if model.isUnsaved {
                Text("Tiptop couldn’t save your last change, and keeps trying. Until then, a restart could undo it, and a device you removed could open this Mac again.")
                    .font(.system(size: 13)).foregroundStyle(Theme.accent).multilineTextAlignment(.center).frame(maxWidth: 460).padding(16)
                    .frame(maxWidth: .infinity).background(Theme.base)
            }
        }.onAppear {
            model.showWindow = { openWindow(id: "main"); NSApp.activate() }
            updates?.showWindow = model.showWindow
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    // Not SwiftUI's way: that one opens the window for every link, and hands over an address that was already read and tidied up.
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(open(_:reply:)), forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
    }
    /// Only the invitation to get test versions. While another question is open, it is ignored like every other link.
    @MainActor @objc private func open(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let link = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue, NSApp.modalWindow == nil, !NSApp.windows.contains(where: { $0.attachedSheet != nil }) else { return }
        Updates.current?.open(link)
    }

    // Closing the window must not cut off a device that is connected to this Mac.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if Updates.current?.mayQuit == false { return .terminateCancel }
        guard let host = HostService.current, host.mustLock, !isMacEnding else { return .terminateNow }
        // Not `.terminateLater`: whoever quits from a task would then wait for a task that can't run.
        if !isLocking {
            isLocking = true
            Task {
                await host.quit()
                sender.terminate(nil)
                // Only gets here when something else said no meanwhile, such as an update that waits.
                host.staysOn()
                Updates.current?.staysOpen()
                isLocking = false
            }
        }
        return .terminateCancel
    }
    func applicationWillTerminate(_ notification: Notification) { if !isMacEnding { Updates.current?.willEnd() } }
    private var isLocking = false
    /// Logging out, restarting and shutting down close everything themselves, and must not be held up.
    private var isMacEnding: Bool {
        let reason = NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason))?.enumCodeValue
        return [kAELogOut, kAEReallyLogOut, kAERestart, kAEShowRestartDialog, kAEShutDown, kAEShowShutdownDialog].contains { reason == OSType($0) }
    }

    func application(_ application: NSApplication, didRegisterForRemoteNotificationsWithDeviceToken address: Data) { SystemNotices.current?.got(address) }
    func application(_ application: NSApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error) { SystemNotices.current?.got(nil) }
}

private struct StatusMenu: View {
    let model: AppModel?
    let updates: Updates?
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        // For somebody who refused notifications.
        if model?.account?.request != nil {
            Button("New sign-in request…") { openWindow(id: "main"); NSApp.activate() }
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
        if let updates, updates.isOffered {
            if model?.isBusy == true { Text(UpdateRow(updates: updates).note) }
            else if case .ready = updates.state { Button("Restart Tiptop", action: updates.press) }
            else { Button("Update Tiptop") { openWindow(id: "main"); NSApp.activate(); updates.wantsHelp = true } }
        }
        Button("Open Tiptop Remote") { openWindow(id: "main"); NSApp.activate() }
        Button("Quit Tiptop Remote") { NSApp.terminate(nil) }
    }
}
