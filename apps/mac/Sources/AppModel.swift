import AppKit
import Observation
import RemoteKit

@MainActor @Observable
final class AppModel {
    let host: HostService
    let viewer: ViewerService

    init() {
        let folder = URL.applicationSupportDirectory.appending(path: "RemoteDesk")
        let name = Host.current().localizedName ?? "Mac"
        do {
            let hostKey = try EnclaveKey(file: folder.appending(path: "host.key"), protection: .deviceOnly)
            host = HostService(key: hostKey, name: name, devices: try PeerStore(file: folder.appending(path: "devices.json")))
            viewer = ViewerService(key: try EnclaveKey(file: folder.appending(path: "viewer.key"), protection: .userPresence), name: name,
                                   hosts: try PeerStore(file: folder.appending(path: "hosts.json")), ownHostID: Peer.id(of: hostKey.publicKey))
            host.startIfEnabled()
            viewer.browse()
        } catch {
            fatalErrorAfterAlert(error)
        }
    }
}

@MainActor private func fatalErrorAfterAlert(_ error: Error) -> Never {
    let alert = NSAlert()
    alert.messageText = "RemoteDesk can't start"
    alert.informativeText = error.localizedDescription
    alert.runModal()
    exit(1)
}
