import AppKit
import Observation
import RemoteKit

@MainActor @Observable
final class AppModel {
    let host: HostService
    let viewer: ViewerService
    let pin: PINStore
    @ObservationIgnored var showWindow: (() -> Void)?

    init() {
        UserDefaults.standard.register(defaults: [ClipboardSync.setting: true])
        let name = Host.current().localizedName ?? "Mac"
        do {
            #if DEBUG
            if let demo = try Demo.ifAsked() {
                (host, viewer, pin) = (demo.host, demo.viewer, demo.pin)
                return
            }
            #endif
            let folder = URL.applicationSupportDirectory.appending(path: "Tiptop")
            let hostKey = try EnclaveKey(file: folder.appending(path: "host.key"), protection: .deviceOnly)
            pin = try PINStore(file: folder.appending(path: "pin"), sealingKey: EnclaveSealer.key(file: folder.appending(path: "storage.key")))
            host = HostService(key: hostKey, name: name, devices: try PeerStore(file: folder.appending(path: "devices.json")), pin: pin)
            viewer = ViewerService(key: try EnclaveKey(file: folder.appending(path: "viewer.key"), protection: .userPresence), deviceKey: hostKey, name: name,
                                   hosts: try PeerStore(file: folder.appending(path: "hosts.json")), pin: pin, ownHostID: Peer.id(of: hostKey.publicKey))
            host.startIfEnabled()
            viewer.browse()
        } catch {
            fatalErrorAfterAlert(error)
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
