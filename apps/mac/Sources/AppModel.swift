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
    /// The keys couldn't be moved into the keychain, so other programs on this Mac can still use them.
    private(set) var hasExposedKeys = false
    @ObservationIgnored var showWindow: (() -> Void)?

    /// `startsOver`: the owner was just asked, and wants to set up again the lists that can't be believed.
    init(startsOver: Bool = false) throws {
        UserDefaults.standard.register(defaults: [ClipboardSync.setting: true, StayAwake.setting: true, IdleClose.setting: 15])
        FileTransfers.removeLeftovers(in: Inbox.folder)
        let macName = Host.current().localizedName ?? "Mac"
        #if DEBUG
        if let demo = try Demo.ifAsked() {
            (host, viewer, pin, account) = (demo.host, demo.viewer, demo.pin, demo.account)
            return
        }
        #endif
        #if DEBUG
        // A device of its own, with its keys in files: trying things out must never touch the keys of the real app.
        var folder = URL.applicationSupportDirectory.appending(path: "Tiptop Debug"), port = LocalService.port, name = macName
        if let second = SecondCopy.ifAsked { (folder, port, name) = (second.folder, .any, second.name) }
        let keys = KeyFolder(folder)
        let hostKey: any SigningKey = try SecondCopy.key("host.key") ?? EnclaveKey("host.key", in: keys, protection: .deviceOnly)
        let viewerKey: any SigningKey = try SecondCopy.key("viewer.key") ?? EnclaveKey("viewer.key", in: keys, protection: .userPresence)
        #else
        let folder = URL.applicationSupportDirectory.appending(path: "Tiptop"), port = LocalService.port, name = macName
        let keys = KeychainStorage(folder: folder)
        let hostKey = try EnclaveKey("host.key", in: keys, protection: .deviceOnly)
        let viewerKey = try EnclaveKey("viewer.key", in: keys, protection: .userPresence)
        #endif
        let sealingKey = try EnclaveSealer.key("storage.key", in: keys)
        #if DEBUG
        let lists = PlainLists(folder)
        #else
        let lists = try keys.lists()
        if let guarded = lists as? GuardedLists, !guarded.refused.isEmpty {
            guard startsOver else { throw ListError.refused }
            try guarded.startOver()
        }
        #endif
        pin = try PINStore(ListName.pin, in: lists, sealingKey: sealingKey)
        host = HostService(key: hostKey, name: name, devices: try PeerStore(ListName.devices, in: lists), pin: pin, port: port)
        viewer = ViewerService(key: viewerKey, deviceKey: hostKey, name: name,
                               hosts: try PeerStore(ListName.hosts, in: lists), pin: pin, ownHostID: Peer.id(of: hostKey.publicKey))
        account = try AccountSetup.server.flatMap {
            try AccountService(server: $0, lists: lists, viewerKey: viewerKey, deviceKey: hostKey, name: name, platform: .mac, look: DeviceLook.thisMac.hint)
        }
        #if !DEBUG
        hasExposedKeys = keys.problem != nil
        #endif
        if let account { join(account) }
        host.startIfEnabled()
        viewer.browse()
        #if DEBUG
        SecondCopy.play()
        #endif
    }

    /// The account says which devices are the owner's. Opening one still asks, every time.
    private func join(_ account: AccountService) {
        viewer.account = account
        account.trust = { [host, viewer] records in
            host.trust(records.map { Peer(key: $0.viewerKey, name: $0.name, deviceKey: $0.deviceKey) })
            viewer.trust(records.filter(\.platform.canBeOpened).map { Peer(key: $0.deviceKey, name: $0.name, look: $0.look) })
        }
        account.called = { [host] stream in Task { await host.welcome(stream, from: "relay") } }
        host.hostingChanged = { [weak account] on in account?.setHosting(on) }
        watch(account)
        account.start()
    }

    /// Online or not, and requests that need an answer even when the window is closed.
    private func watch(_ account: AccountService) {
        let asked = account.request?.id
        withObservationTracking { _ = (account.devices, account.request) } onChange: { [weak self] in
            Task { @MainActor in
                self?.viewer.accountChanged()
                if let now = account.request?.id, now != asked { NSApp.requestUserAttention(.criticalRequest); self?.showWindow?() }
                self?.watch(account)
            }
        }
    }
}
