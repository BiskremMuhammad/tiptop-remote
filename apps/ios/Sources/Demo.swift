#if DEBUG
import CryptoKit
import Foundation
import Network
import RemoteKit

/// TIPTOP_DEMO=1 fills the app with pretend computers, so every screen can be seen in the simulator, which has no Face ID for keys.
/// TIPTOP_DEMO=pin acts as if the Face ID prompt was dismissed. The PIN is 246810. With =forgotten the computers don't know this device any more,
/// and with =gone the only one can't be found. =leaves is =forgotten, and then the computer is gone from the list. =silent: they never answer. TIPTOP_ACCOUNT shows an account screen, and with
/// TIPTOP_FIRST=welcome the first start is still to come.
/// TIPTOP_LIST=0 begins in the carousel and =1 in the list. Without it the choice from before stays.
/// TIPTOP_ASKS=1 asks for Face ID with the system's own question before a computer opens.
/// TIPTOP_HOST=<port> shows only a computer that listens on this Mac, to try a real connection from the simulator.
@MainActor
struct Demo {
    let viewer: ViewerService, pin: PINStore, account: AccountService?

    private static let environment = ProcessInfo.processInfo.environment
    static var isOn: Bool { environment["TIPTOP_DEMO"] != nil }
    /// TIPTOP_REPORT=ask, off, on or sent shows the weekly report: its question, or what Settings has. =third: the question comes after the next computer.
    static let report = environment["TIPTOP_REPORT"].flatMap(WeeklyReport.Scene.init).map { WeeklyReport.pretend($0, .ios) }
    static func ifAsked() throws -> Demo? { try isOn ? Demo() : nil }

    private init() throws {
        if let list = Self.environment["TIPTOP_LIST"].flatMap(Int.init) { UserDefaults.standard.set(list == 1, forKey: HomeStyle.key) }
        // One test must not leave the mouse, or where the small button stands, to the next.
        for key in SmallControls.places { UserDefaults.standard.removeObject(forKey: key) }
        UserDefaults.standard.set(false, forKey: SessionControls.mouse)
        let folder = URL.temporaryDirectory.appending(path: "tiptop-demo-\(UUID().uuidString)")
        let secret = SymmetricKey(size: .bits256)
        let me = SoftKey(), mine = SoftKey(), mode = Self.environment["TIPTOP_DEMO"]
        pin = try PINStore(file: folder.appending(path: "pin"), sealingKey: secret)
        try pin.pretend("246810", by: me.key)
        try FileManager.default.copyItem(at: folder.appending(path: "pin"), to: folder.appending(path: "their-pin"))
        let theirPIN = try PINStore(file: folder.appending(path: "their-pin"), sealingKey: secret)
        let hosts = try PeerStore(file: folder.appending(path: "hosts.json")), trusted = try PeerStore(file: folder.appending(path: "devices.json"))
        if mode != "forgotten", mode != "leaves" { _ = try trusted.trust(key: me.publicKey, name: "iPhone", deviceKey: mine.publicKey) }
        account = try AccountSetup.scene.map { try .pretend($0, viewerKey: me, deviceKey: mine, name: ThisDevice.name, platform: .ios) }

        let found: [ViewerService.Nearby]
        if let port = Self.environment["TIPTOP_HOST"].flatMap(UInt16.init).flatMap(NWEndpoint.Port.init) {
            found = [.init(id: "test", name: "Test Mac", look: "laptop-pro") { .hostPort(host: "127.0.0.1", port: port) }]
        } else { found = mode == "empty" ? [] : mode == "gone" ? try DemoComputers.gone(hosts: hosts) : try DemoComputers.start(viewers: trusted, pin: theirPIN, hosts: hosts) }
        viewer = ViewerService(key: SoftKey(me.key, refuses: mode == "pin", asks: Self.environment["TIPTOP_ASKS"] != nil), deviceKey: mine, name: "iPhone", hosts: hosts, pin: pin, wallpapers: DemoComputers.store(folder, secret, hosts))
        viewer.account = account
        DemoComputers.account = account
        let viewer = viewer
        Task { try? await Task.sleep(for: .milliseconds(300)); viewer.pretend(found); if mode == "leaves" { await DemoComputers.leave(viewer) } }
    }
}

/// TIPTOP_COPY=<name> runs the app with software keys and its own folder, so accounts can be tested in the simulator against a development server.
enum SoftCopy {
    static let ifAsked = ProcessInfo.processInfo.environment["TIPTOP_COPY"].map { URL.applicationSupportDirectory.appending(path: "Copy-" + $0) }
    @MainActor static func keys(viewer: String, device: String) throws -> DeviceKeys? { try ifAsked.map { try SoftKey.keys(viewer: $0.appending(path: viewer), device: $0.appending(path: device)) } }
}
#endif
