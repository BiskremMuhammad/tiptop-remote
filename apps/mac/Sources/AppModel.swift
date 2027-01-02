import AppKit
import Observation
import RemoteKit

@MainActor @Observable
final class AppModel {
    let host: HostService
    let viewer: ViewerService
    let pin: PINStore
    /// Nil when this copy was built without a server.
    let account: AccountService?
    let firstStart: FirstStartMemory
    /// Nil without a server that could take one.
    let report: WeeklyReport?
    /// Nil without an account server.
    private(set) var notices: Notices?
    /// Something was removed or turned off, and a restart now could undo it. It is tried again until it holds.
    private(set) var isUnsaved = false
    @ObservationIgnored var showWindow: (() -> Void)?

    enum Way {
        case normal
        /// The owner was just asked, and wants to set up again the lists that can't be believed.
        case newLists
    }

    init(_ way: Way = .normal) throws {
        UserDefaults.standard.register(defaults: [ClipboardSync.setting: true, StayAwake.setting: true, IdleClose.setting: 0])
        FileTransfers.removeLeftovers(in: Inbox.folder)
        let macName = Host.current().localizedName ?? "Mac"
        #if DEBUG
        if let demo = try Demo.ifAsked() {
            (host, viewer, pin, account, firstStart) = (demo.host, demo.viewer, demo.pin, demo.account, FirstStartMemory(demo: FirstStartMemory.scene))
            notices = SystemNotices.demo(demo.account)
            report = Demo.report
            askForWallpapersInFront()
            return
        }
        #endif
        #if DEBUG
        // A device of its own, with its keys in files: trying things out must never touch the keys of the real app.
        var folder = URL.applicationSupportDirectory.appending(path: "Tiptop Debug"), port = LocalService.port, name = macName
        if let second = SecondCopy.ifAsked { (folder, port, name) = (second.folder, .any, second.name) }
        let keys = KeyFolder(folder), chip = SoftwareChip()
        let own = try SecondCopy.keys(viewer: "viewer.key", device: "host.key") ?? DeviceKeys(viewer: "viewer.key", device: "host.key", in: keys, chip: chip)
        #else
        // Also an older version that still runs: two copies would save over each other's lists.
        let copies = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
        guard copies.allSatisfy({ $0.isTerminated || $0.processIdentifier == getpid() }) else { throw ListError.openTwice }
        let folder = URL.applicationSupportDirectory.appending(path: "Tiptop"), port = LocalService.port, name = macName
        let keys = KeychainStorage(folder: folder), chip = try SecureEnclaveChip()
        let own = try DeviceKeys(viewer: "viewer.key", device: "host.key", in: keys, chip: chip)
        #endif
        let sealingKey = try EnclaveSealer.key("storage.key", in: keys, chip: chip)
        #if DEBUG
        let lists = PlainLists(folder)
        #else
        let lists = try keys.lists()
        if !lists.refused.isEmpty {
            guard way == .newLists else { throw ListError.refused }
            try lists.startOver()
        }
        #endif
        pin = try PINStore(ListName.pin, in: lists, sealingKey: sealingKey)
        host = HostService(key: own.device, ownViewerKey: own.viewer, name: name, devices: try PeerStore(ListName.devices, in: lists), pin: pin, hosting: HostingSwitch(in: lists),
                           wallpaper: OwnWallpaperStore(file: folder.appending(path: "OwnWallpaper"), sealingKey: sealingKey), port: port)
        let hosts = try PeerStore(ListName.hosts, in: lists)
        viewer = ViewerService(key: own.viewer, deviceKey: own.device, name: name, hosts: hosts, pin: pin,
                               wallpapers: WallpaperStore(folder: folder.appending(path: "Wallpapers"), sealingKey: sealingKey, hosts: hosts))
        account = try AccountSetup.server.flatMap {
            try AccountService(server: $0, lists: lists, viewerKey: own.viewer, deviceKey: own.device, name: name, platform: .mac, look: DeviceLook.thisMac.hint)
        }
        firstStart = FirstStartMemory()
        report = AccountSetup.server.flatMap(ReportSender.init).map { sender in
            #if DEBUG
            let send: (@Sendable (Data) async -> Void)? = nil
            #else
            let send: (@Sendable (Data) async -> Void)? = { await sender.send($0) }
            #endif
            // Dictation is the Mac's own, and the app never hears of it.
            return WeeklyReport(folder: folder.appending(path: "WeeklyReport"), kind: .mac, tells: [.clipboard, .files, .secondDisplay, .keyMapping, .zoom],
                                version: { Updates.current?.isNewest == true ? .newest : .unknown }, send: send)
        }
        viewer.report = report
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak report] _ in
            MainActor.assumeIsolated { report?.ends(nil) }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak report] _ in
            MainActor.assumeIsolated { report?.pause() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak report] _ in
            MainActor.assumeIsolated { report?.resume() }
        }
        #if !DEBUG
        // Before the account, which can bring a removal at once.
        lists.keepTrying { [weak self] _ in Task { @MainActor in self?.isUnsaved = lists.isUnsaved } }
        #endif
        if let account { join(account, own) }
        host.startIfEnabled()
        viewer.browse()
        askForWallpapersInFront()
        #if DEBUG
        SecondCopy.play()
        #endif
    }

    /// Quitting now would cut somebody off, or undo something: this Mac is open, it has another one open, or somebody is adding a device.
    var isBusy: Bool {
        if host.viewerName != nil || host.mustLock || host.isPairing || host.request != nil { return true }
        if viewer.session != nil || viewer.opening != nil || viewer.codeCheck != nil || isUnsaved { return true }
        guard let account else { return false }
        return account.request != nil || account.recoveryCode != nil || ![.active, .signedOut].contains(account.phase)
    }

    private func askForWallpapersInFront() {
        viewer.isInUse = NSApp?.isActive == true
        for (name, isInUse) in [(NSApplication.didBecomeActiveNotification, true), (NSApplication.didResignActiveNotification, false)] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.viewer.isInUse = isInUse }
            }
        }
    }

    /// The account says which devices are the owner's. Opening one still asks, every time.
    private func join(_ account: AccountService, _ keys: DeviceKeys) {
        viewer.account = account
        let left = account.left
        account.left = { [host] in left?(); host.signedOut() }
        account.trust = { [host, viewer] records in
            host.trust(records.map { Peer(key: $0.viewerKey, name: $0.name, deviceKey: $0.deviceKey) })
            viewer.trust(records)
        }
        account.makeNewKeys = { [host, viewer] in
            // Also when it fails: the keys may be new by then.
            defer { host.hasNewKeys() }
            try keys.renew { try host.forgetAll(); try viewer.forgetAll() }
        }
        account.hasPairings = { [host, viewer] in host.knowsAnybody || viewer.knowsAnybody }
        account.called = { [host] stream in Task { await host.welcome(stream, from: "relay") } }
        host.hostingChanged = { [weak account] on in account?.setHosting(on) }
        watch(account)
        notices = SystemNotices.start(account)
        SystemNotices.current?.showWindow = { [weak self] in self?.showWindow?() }
        account.start()
    }

    /// Online or not. A request never brings the window to the front: `notices` tells its owner, and only a click opens it.
    private func watch(_ account: AccountService) {
        host.control.relay(isConnected: account.isConnected)
        withObservationTracking { _ = (account.devices, account.isConnected) } onChange: { [weak self] in
            Task { @MainActor in
                self?.viewer.accountChanged()
                self?.watch(account)
            }
        }
    }
}
