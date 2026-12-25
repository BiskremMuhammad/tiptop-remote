import Foundation
import Network
import Observation
import dnssd
import RemoteKit
import SwiftUI

/// Finds other devices and opens them. Every open asks for Touch ID or Face ID; nothing here remembers that you unlocked.
@MainActor @Observable
final class ViewerService {
    struct Device: Identifiable, Equatable {
        let id: String
        let name: String
        let endpoint: NWEndpoint?
        let isPaired: Bool
        let look: DeviceLook
        /// Nil until it said so, and as long as it isn't paired. Only for its picture.
        var system: HostSystem?
        /// Not on this network, but connected to the account server.
        var isRemote = false
        /// Paired without an account. Those on the account are removed in Settings.
        var isOwnPair = false
        var isReachable: Bool { endpoint != nil || isRemote }
    }
    enum Stage: Equatable { case reaching, biometric, checkingPIN, pin(PINQuestion) }
    struct CodeCheck { let hostName: String; let code: String }

    private(set) var devices: [Device] = []
    private(set) var opening: String?
    /// The name of that computer.
    private(set) var openingName = ""
    private(set) var stage = Stage.reaching
    var problem: String?
    private(set) var session: RemoteSession?
    private(set) var codeCheck: CodeCheck?
    /// The system doesn't let the app look around on this network.
    private(set) var isBlocked = false

    @ObservationIgnored private let key: any SigningKey
    @ObservationIgnored private let deviceKey: any SigningKey
    @ObservationIgnored private let pin: PINStore
    @ObservationIgnored private let name: String
    @ObservationIgnored private let store: PeerStore
    @ObservationIgnored private var openKey: Data?
    @ObservationIgnored private let ownHostID: String
    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored weak var account: AccountService? { didSet { account?.left = { [weak self] in self?.wallpapers?.signedOut() } } }
    /// Nil in the demo.
    @ObservationIgnored private(set) var wallpapers: WallpaperRounds?
    /// The same for the screen, with the switches.
    @ObservationIgnored private(set) var pictures = RealWallpapers(nil)
    @ObservationIgnored private var nearby: [String: (name: String, endpoint: NWEndpoint, look: String?)] = [:]
    @ObservationIgnored private var attempt: Task<Void, Never>?
    @ObservationIgnored private var prompt = BiometricPrompt()
    @ObservationIgnored private var answer: CheckedContinuation<Bool, Never>?
    @ObservationIgnored private var pinAnswer: CheckedContinuation<PINAnswer, Never>?

    init(key: any SigningKey, deviceKey: any SigningKey, name: String, hosts: PeerStore, pin: PINStore, ownHostID: String, wallpapers: WallpaperStore? = nil) {
        self.key = key; self.deviceKey = deviceKey; self.pin = pin; self.name = name; store = hosts; self.ownHostID = ownHostID
        if let wallpapers {
            // Only the public half of the viewer key: fetching a wallpaper must never ask for a fingerprint.
            self.wallpapers = WallpaperRounds(store: wallpapers, hosts: hosts, visitor: WallpaperVisitor(viewerKey: key.publicKey, deviceKey: deviceKey), canShow: DeviceArt.screens.areBlack, reach: { [weak self] id in
                guard let self, let device = devices.first(where: { $0.id == id }), device.isPaired, device.isReachable else { throw StreamError.closed }
                return try await reach(device.endpoint, relay(to: device))
            }, changed: { [weak self] in
                // It may also have said for the first time which system it runs.
                self?.refresh()
                self?.pictures.look()
            })
            pictures = RealWallpapers(self.wallpapers)
        }
        refresh()
    }

    /// Also after the app was in the background, where iOS ends the search.
    func browse() {
        browser?.cancel()
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: LocalService.bonjourType, domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor in
                self?.nearby = results.reduce(into: [:]) { found, result in
                    guard case .service(let name, _, _, _) = result.endpoint, case .bonjour(let record) = result.metadata, let id = record["id"] else { return }
                    found[id] = (name, result.endpoint, record["look"])
                }
                self?.refresh()
            }
        }
        browser.stateUpdateHandler = { [weak self] state in
            var blocked = false
            if case .waiting(.dns(let code)) = state, code == kDNSServiceErr_PolicyDenied { blocked = true }
            Task { @MainActor in self?.isBlocked = blocked }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    #if DEBUG
    struct Nearby { let id: String, name: String, look: String; let endpoint: () -> NWEndpoint? }
    func pretendGone(_ id: String) { nearby[id] = nil; refresh() }
    func pretend(_ found: [Nearby]) {
        for item in found { if let endpoint = item.endpoint() { nearby[item.id] = (item.name, endpoint, item.look) } }
        refresh()
    }
    #endif

    /// The style the user chose, or else the one that matches the kind of computer it says it is.
    private func look(_ id: String, _ hint: String?) -> DeviceLook {
        DeviceLook(UserDefaults.standard.string(forKey: "look." + id)) ?? DeviceLook(hint) ?? .fallback
    }
    func setLook(_ look: DeviceLook, for device: Device) {
        UserDefaults.standard.set(look.id, forKey: "look." + device.id)
        refresh()
    }

    /// On the account it changes on all the owner's devices, and in Settings. Without one, only here.
    func rename(_ device: Device, to name: String) {
        guard device.isPaired, let peer = store.all.first(where: { $0.id == device.id }) else { return }
        if peer.fromAccount == true, let account {
            Task { await account.rename(device: device.id, to: name); if let trouble = account.problem { problem = trouble } }
        } else {
            do { try store.rename(key: peer.key, to: name) } catch { problem = error.localizedDescription }
            refresh()
        }
    }
    func look(of device: AccountService.Device) -> DeviceLook { look(device.id, device.look) }

    private func refresh() {
        let online = Dictionary((account?.devices ?? []).map { ($0.id, $0) }) { a, _ in a }
        let paired = store.all.compactMap { peer -> Device? in
            let near = nearby[peer.id], now = online[peer.id]
            // A computer on the account shows up once it may be opened, and stays while it is away.
            if peer.fromAccount == true, near == nil, let now, now.lastSeen != nil, !now.isHosting { return nil }
            return Device(id: peer.id, name: peer.name, endpoint: near?.endpoint, isPaired: true, look: look(peer.id, near?.look ?? peer.look), system: peer.system, isRemote: now?.isOnline == true && now?.isHosting == true, isOwnPair: peer.fromAccount != true)
        }
        let known = Set(paired.map(\.id) + [ownHostID])
        let new = nearby.filter { !known.contains($0.key) }.map { Device(id: $0.key, name: $0.value.name, endpoint: $0.value.endpoint, isPaired: false, look: look($0.key, $0.value.look)) }
        devices = (paired + new).sorted { ($0.isPaired ? 0 : 1, $0.name, $0.id) < ($1.isPaired ? 0 : 1, $1.name, $1.id) }
        pictures.list(Dictionary(uniqueKeysWithValues: store.all.map { ($0.id, $0.system) }))
        wallpapers?.reachable = devices.filter { $0.isPaired && $0.isReachable }.map(\.id)
    }

    /// The account's list of devices, or which of them are online, changed.
    func trust(_ peers: [Peer]) {
        do { try store.matchAccount(peers) } catch ListError.notYet {} catch { problem = error.localizedDescription }
        leaveUntrusted()
        wallpapers?.listChanged()
        refresh()
    }
    func accountChanged() { refresh() }

    /// A computer that was removed gets nothing more from this device, also when it is open right now.
    private func leaveUntrusted() {
        if let openKey, store.peer(withKey: openKey) == nil { session?.leave() }
    }

    /// Whether it begins. One computer opens at a time, the one that was pressed first.
    @discardableResult func open(_ device: Device) -> Bool {
        guard device.isReachable else { return false }
        return connect(to: device.endpoint, relay: relay(to: device), label: device.id, name: device.name, expected: store.all.first { $0.id == device.id }?.key)
    }

    private func relay(to device: Device) -> (() async throws -> any ByteStream)? {
        guard device.isRemote else { return nil }
        return { [account] in
            guard let account else { throw AccountError.offline }
            return try await account.relay(to: device.id)
        }
    }

    /// For a computer that isn't on this network, such as one reached over a VPN.
    func open(address: String) {
        connect(to: .hostPort(host: NWEndpoint.Host(address), port: LocalService.port), relay: nil, label: address, name: address, expected: nil)
    }

    /// Straight over this network when possible, else through the relay.
    private func reach(_ endpoint: NWEndpoint?, _ relay: (() async throws -> any ByteStream)?) async throws -> any ByteStream {
        if let endpoint {
            let stream = NetworkStream(NWConnection(to: endpoint, using: NetworkStream.parameters))
            do { try await stream.start(timeout: relay == nil ? 10 : 3); return stream } catch { if relay == nil || Task.isCancelled { throw error } }
        }
        guard let relay else { throw StreamError.closed }
        return try await relay()
    }

    @discardableResult private func connect(to endpoint: NWEndpoint?, relay: (() async throws -> any ByteStream)?, label: String, name shown: String, expected: Data?) -> Bool {
        guard opening == nil, session == nil else { return false }
        // Ends a visit first.
        wallpapers?.isBusy = true
        opening = label
        openingName = shown
        stage = .reaching
        problem = nil
        let prompt = BiometricPrompt()
        self.prompt = prompt
        attempt = Task { [self] in
            defer { opening = nil; codeCheck = nil; attempt = nil; wallpapers?.isBusy = session != nil; refresh(); pictures.look() }
            do {
                let stream = try await reach(endpoint, relay)
                stage = .biometric
                let authenticator = ViewerAuthenticator(key: key, deviceKey: deviceKey, name: name, hosts: store, pin: pin, prompt: prompt, wallpapers: wallpapers?.store,
                                                        askPIN: { _, question in await self.askPIN(question) },
                                                        confirmCode: { host, code in await self.confirm(host, code) })
                let (channel, peer) = try await authenticator.authenticate(stream, expected: expected)
                // It may have been removed while the person was asked, or called off at the last moment, for example by leaving the app.
                guard store.peer(withKey: peer.key) != nil, !Task.isCancelled else { channel.close(); return }
                let session = RemoteSession(channel: channel, name: peer.name)
                session.onEnd = { [weak self, weak session] reason in
                    guard let self, let session, self.session === session else { return }
                    self.session = nil
                    openKey = nil
                    problem = reason
                    wallpapers?.isBusy = opening != nil
                }
                self.session = session
                openKey = peer.key
            } catch IdentityError.cancelled, AuthError.codeRejected {
                // The user changed their mind; nothing to explain.
            } catch AuthError.denied(.unknownDevice) {
                if let expected { wallpapers?.isUnknown(at: Peer.id(of: expected)) }
                // It proved who it is and said it doesn't know this device. Then pairing again is the only way in, so it shows up as new.
                if let expected, let peer = store.peer(withKey: expected), peer.fromAccount == true {
                    problem = "That computer doesn’t know this device yet. Check that Tiptop is signed in there, then try again."
                } else {
                    if let expected { try? store.remove(key: expected); wallpapers?.listChanged() }
                    // The marks keep a name in another direction of writing in its place.
                    problem = "\u{2068}\(shown)\u{2069} is no longer paired. Pair it again."
                }
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription }
            }
        }
        return true
    }

    func cancel() {
        answerPIN(.cancel)
        prompt.dismiss()
        attempt?.cancel()
    }

    /// Nothing stays open, and nothing goes on opening.
    func closeAll() {
        cancel()
        session?.leave()
    }

    func remove(_ device: Device) {
        guard let peer = store.all.first(where: { $0.id == device.id }) else { return }
        do { try store.remove(key: peer.key) } catch ListError.notYet {} catch { problem = error.localizedDescription }
        leaveUntrusted()
        UserDefaults.standard.removeObject(forKey: "look." + device.id)
        wallpapers?.forget(device.id)
        refresh()
    }

    // MARK: PIN

    /// Takes the biometric prompt away; the authenticator then asks for the PIN.
    var hasPIN: Bool { pin.isSet }
    func usePIN() { prompt.dismiss() }

    func answerPIN(_ reply: PINAnswer) {
        guard let pinAnswer else { return }
        self.pinAnswer = nil
        stage = if case .pin = reply { .checkingPIN } else { .biometric }
        pinAnswer.resume(returning: reply)
    }

    private func askPIN(_ question: PINQuestion) async -> PINAnswer {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(returning: .cancel); return }
                pinAnswer = continuation
                stage = .pin(question)
            }
        } onCancel: {
            Task { @MainActor in self.answerPIN(.cancel) }
        }
    }

    // MARK: Pairing code

    func answerCode(_ matches: Bool) {
        answer?.resume(returning: matches)
        answer = nil
        codeCheck = nil
    }

    private func confirm(_ hostName: String, _ code: String) async -> Bool {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(returning: false); return }
                answer = continuation
                codeCheck = CodeCheck(hostName: hostName, code: code)
            }
        } onCancel: {
            // Only one connection can be opening, so this can't hit someone else's question.
            Task { @MainActor in self.answerCode(false) }
        }
    }
}

/// For a paired computer that is gone.
struct RemoveLink: View {
    let viewer: ViewerService
    let device: ViewerService.Device
    @State private var asks = false

    var body: some View {
        if device.isPaired, device.isOwnPair, !device.isReachable {
            Button("Remove") { asks = true }.buttonStyle(LinkButton()).padding(.top, 4)
                .confirmationDialog("Remove \(device.name)?", isPresented: $asks, titleVisibility: .visible) {
                    Button("Remove", role: .destructive) { viewer.remove(device) }
                } message: { Text("To open it again, pair with it again.") }
        }
    }
}
