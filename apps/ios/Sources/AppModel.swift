import Observation
import RemoteKit
import UIKit

@MainActor @Observable
final class AppModel {
    let viewer: ViewerService
    let pin: PINStore
    /// Nil when this copy was built without a server.
    let account: AccountService?
    let firstStart: FirstStartMemory
    /// Nil without an account server.
    private(set) var notices: Notices?
    @ObservationIgnored private var isAway = false

    init() throws {
        UserDefaults.standard.register(defaults: [ClipboardSync.setting: true, IdleClose.setting: 15])
        FileTransfers.removeLeftovers(in: Inbox.folder)
        PhotoCopy.removeLeftovers()
        #if DEBUG
        if let demo = try Demo.ifAsked() {
            (viewer, pin, account, firstStart) = (demo.viewer, demo.pin, demo.account, FirstStartMemory(demo: FirstStartMemory.scene))
            notices = SystemNotices.demo(demo.account)
            return
        }
        #endif
        var folder = URL.applicationSupportDirectory.appending(path: "Tiptop")
        #if DEBUG
        if let copy = SoftCopy.ifAsked { folder = copy }
        #endif
        // The keys only work in this one chip. Restored from a backup onto another phone they would be useless, and in the way.
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)

        // No other app can read this folder. In the keychain the keys would even outlive the app when it is deleted.
        let keys = KeyFolder(folder)
        #if DEBUG && targetEnvironment(simulator)
        let chip = SoftwareChip()
        #else
        let chip = try SecureEnclaveChip()
        #endif
        #if DEBUG
        let deviceKey: any SigningKey = try SoftCopy.key("device.key") ?? EnclaveKey("device.key", in: keys, protection: .deviceOnly, chip: chip)
        let viewerKey: any SigningKey = try SoftCopy.key("viewer.key") ?? EnclaveKey("viewer.key", in: keys, protection: .userPresence, chip: chip)
        #else
        let deviceKey = try EnclaveKey("device.key", in: keys, protection: .deviceOnly, chip: chip)
        let viewerKey = try EnclaveKey("viewer.key", in: keys, protection: .userPresence, chip: chip)
        #endif
        let name = UIDevice.current.name
        let sealingKey = try EnclaveSealer.key("storage.key", in: keys, chip: chip), hosts = try PeerStore(file: folder.appending(path: "hosts.json"))
        pin = try PINStore(file: folder.appending(path: "pin"), sealingKey: sealingKey)
        // It asks for wallpapers only while `LockKeeper` says that the app is in front and open.
        viewer = ViewerService(key: viewerKey, deviceKey: deviceKey, name: name, hosts: hosts, pin: pin, ownHostID: Peer.id(of: deviceKey.publicKey),
                               wallpapers: WallpaperStore(folder: folder.appending(path: "Wallpapers"), sealingKey: sealingKey, hosts: hosts))
        account = try AccountSetup.server.flatMap {
            try AccountService(server: $0, lists: PlainLists(folder), viewerKey: viewerKey, deviceKey: deviceKey, name: name, platform: .ios, look: nil)
        }
        firstStart = FirstStartMemory()
        if let account { join(account) }
        search()
    }

    /// Goes on behind the lock. But the first time ever iOS asks whether Tiptop may look around in this network, and that waits until it is unlocked.
    private func search() { if UserDefaults.standard.bool(forKey: Self.hasSearched) { viewer.browse() } }
    private static let hasSearched = "hasSearched"
    func unlocked() {
        Task { await notices?.refresh() }
        #if DEBUG
        if Demo.isOn { return }
        #endif
        guard !UserDefaults.standard.bool(forKey: Self.hasSearched) else { return }
        UserDefaults.standard.set(true, forKey: Self.hasSearched)
        viewer.browse()
    }

    /// The account says which devices are the owner's. Opening one still asks, every time. Nothing can open this one.
    private func join(_ account: AccountService) {
        viewer.account = account
        account.trust = { [viewer] records in viewer.trust(records.compactMap(\.computer)) }
        watch(account)
        notices = SystemNotices.start(account)
        account.start()
    }

    private func watch(_ account: AccountService) {
        withObservationTracking { _ = account.devices } onChange: { [weak self] in
            Task { @MainActor in
                self?.viewer.accountChanged()
                self?.watch(account)
            }
        }
    }

    /// In the background nothing stays open. Opening again asks again.
    func wentAway() {
        isAway = true
        // A moment longer, so the other computer hears it now. A suspended app would leave it waiting.
        var task = UIBackgroundTaskIdentifier.invalid
        func done() { UIApplication.shared.endBackgroundTask(task); task = .invalid }
        task = UIApplication.shared.beginBackgroundTask { done() }
        viewer.pictures.isInUse(false)
        viewer.closeAll()
        account?.pause()
        Task { try? await Task.sleep(for: .seconds(2)); if task != .invalid { done() } }
    }

    func cameBack() {
        guard isAway else { return }
        isAway = false
        #if DEBUG
        if Demo.isOn { return }
        #endif
        search()
        account?.resume()
    }
}
