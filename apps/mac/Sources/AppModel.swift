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
    @ObservationIgnored var showWindow: (() -> Void)?

    init() {
        UserDefaults.standard.register(defaults: [ClipboardSync.setting: true, StayAwake.setting: true, IdleClose.setting: 15])
        FileTransfers.removeLeftovers(in: Inbox.folder)
        let name = Host.current().localizedName ?? "Mac"
        do {
            #if DEBUG
            if let demo = try Demo.ifAsked() {
                (host, viewer, pin, account) = (demo.host, demo.viewer, demo.pin, demo.account)
                return
            }
            #endif
            var folder = URL.applicationSupportDirectory.appending(path: "Tiptop"), port = LocalService.port, name = name
            #if DEBUG
            if let second = SecondCopy.ifAsked { (folder, port, name) = (second.folder, .any, second.name) }
            let hostKey: any SigningKey = try SecondCopy.key("host.key") ?? EnclaveKey(file: folder.appending(path: "host.key"), protection: .deviceOnly)
            let viewerKey: any SigningKey = try SecondCopy.key("viewer.key") ?? EnclaveKey(file: folder.appending(path: "viewer.key"), protection: .userPresence)
            #else
            let hostKey = try EnclaveKey(file: folder.appending(path: "host.key"), protection: .deviceOnly)
            let viewerKey = try EnclaveKey(file: folder.appending(path: "viewer.key"), protection: .userPresence)
            #endif
            pin = try PINStore(file: folder.appending(path: "pin"), sealingKey: EnclaveSealer.key(file: folder.appending(path: "storage.key")))
            host = HostService(key: hostKey, name: name, devices: try PeerStore(file: folder.appending(path: "devices.json")), pin: pin, port: port)
            viewer = ViewerService(key: viewerKey, deviceKey: hostKey, name: name,
                                   hosts: try PeerStore(file: folder.appending(path: "hosts.json")), pin: pin, ownHostID: Peer.id(of: hostKey.publicKey))
            account = try AccountSetup.server.flatMap {
                try AccountService(server: $0, file: folder.appending(path: "account.json"), viewerKey: viewerKey, deviceKey: hostKey, name: name, platform: .mac, look: DeviceLook.thisMac.hint)
            }
            if let account { join(account) }
            host.startIfEnabled()
            viewer.browse()
            #if DEBUG
            SecondCopy.play()
            #endif
        } catch {
            fatalErrorAfterAlert(error)
        }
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

@MainActor private func fatalErrorAfterAlert(_ error: Error) -> Never {
    let alert = NSAlert()
    alert.messageText = "Tiptop can’t start"
    alert.informativeText = error.localizedDescription
    alert.runModal()
    exit(1)
}
