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
        var name: String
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

    private(set) var devices: [Device] = []
    private let questions = Opening()
    /// The one that is being opened, and the same one also while it is open.
    var opening: String? { questions.opening }
    var pressed: String? { questions.pressed }
    /// The name of that computer, from the press until it is closed.
    var openingName: String { questions.name }
    var stage: Opening.Stage { questions.stage }
    var codeCheck: Opening.CodeCheck? { questions.codeCheck }
    /// Something that has to be said until the next try.
    struct Problem: Equatable {
        let words: String
        /// The computer that this is about. Nil when it is about none.
        var id: String?
        /// Its name, for a place where that isn't clear. Nil when the words say it.
        var name: String?
        /// The button says "Try again".
        var canTryAgain = false
    }
    private(set) var problem: Problem?
    /// What stands in place of its state.
    func problem(of device: Device) -> Problem? { problem?.id == device.id ? problem : nil }
    /// One that has no computer on the screen to stand with.
    var looseProblem: Problem? { problem.flatMap { problem in devices.contains { $0.id == problem.id } ? nil : problem } }
    private(set) var session: RemoteSession?
    /// The system doesn't let the app look around on this network.
    private(set) var isBlocked = false

    @ObservationIgnored private let key: any SigningKey
    @ObservationIgnored private let deviceKey: any SigningKey
    @ObservationIgnored private let pin: PINStore
    @ObservationIgnored private let accountKeys = AccountKeys()
    @ObservationIgnored private let name: String
    @ObservationIgnored private let store: PeerStore
    @ObservationIgnored private var openKey: Data?
    /// As it was when it was pressed. It stays among `devices` like that until it is closed again or didn't open.
    @ObservationIgnored private var pressedDevice: Device?
    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored weak var account: AccountService? { didSet { account?.left = { [weak self] in self?.wallpapers?.signedOut(); self?.signedOut() } } }
    /// Hears how openings went, and has no say in them. Nil where nothing is ever reported.
    @ObservationIgnored var report: WeeklyReport?
    /// Nil in the demo.
    @ObservationIgnored private(set) var wallpapers: WallpaperRounds?
    /// The same for the screen, with the switches.
    @ObservationIgnored private(set) var pictures = RealWallpapers(nil)
    /// This app is in front, and its lock is open.
    @ObservationIgnored var isInUse = false { didSet { pictures.isInUse(isInUse); session?.displays.isInUse = isInUse } }
    @ObservationIgnored private var nearby: [String: (name: String, endpoint: NWEndpoint, look: String?)] = [:]
    @ObservationIgnored private var attempt: Task<Void, Never>?
    @ObservationIgnored private var prompt = BiometricPrompt()

    init(key: any SigningKey, deviceKey: any SigningKey, name: String, hosts: PeerStore, pin: PINStore, wallpapers: WallpaperStore? = nil) {
        self.key = key; self.deviceKey = deviceKey; self.pin = pin; self.name = name; store = hosts
        if let wallpapers {
            // Only the public half of the viewer key: fetching a wallpaper must never ask for a fingerprint.
            self.wallpapers = WallpaperRounds(store: wallpapers, hosts: hosts, visitor: WallpaperVisitor(viewerKey: { key.publicKey }, deviceKey: deviceKey), canShow: DeviceArt.screens.areBlack, ways: { [weak self] id in
                guard let self, let device = devices.first(where: { $0.id == id }), device.isPaired, device.isReachable else { throw StreamError.closed }
                return ways(to: device)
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
                    found[id] = (name.asDeviceName, result.endpoint, record["look"])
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
        for item in found { if let endpoint = item.endpoint() { nearby[item.id] = (item.name.asDeviceName, endpoint, item.look) } }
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
            Task { await account.rename(device: device.id, to: name); if let trouble = account.problem { problem = Problem(words: trouble) } }
        } else {
            do { try store.rename(key: peer.key, to: name) } catch { say(.notSaved) }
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
        let known = Set(paired.map(\.id) + [Peer.id(of: deviceKey.publicKey)])
        let new = nearby.filter { !known.contains($0.key) }.map { Device(id: $0.key, name: $0.value.name, endpoint: $0.value.endpoint, isPaired: false, look: look($0.key, $0.value.look)) }
        if questions.pressed == nil { pressedDevice = nil }
        pressedDevice?.name = questions.name
        devices = HomeRow.with(paired + new, pressed: pressedDevice).sorted { ($0.isPaired ? 0 : 1, $0.name, $0.id) < ($1.isPaired ? 0 : 1, $1.name, $1.id) }
        pictures.list(Dictionary(uniqueKeysWithValues: store.all.map { ($0.id, $0.system) }))
        wallpapers?.reachable = devices.filter { $0.isPaired && $0.isReachable }.map(\.id)
    }

    /// The account's list of devices, or which of them are online, changed.
    func trust(_ records: [DeviceRecord]) {
        accountKeys.become(records.map(\.viewerKey))
        do { try store.matchAccount(records.compactMap(\.computer)) } catch ListError.notYet {} catch { say(.notSaved) }
        leaveUntrusted()
        wallpapers?.listChanged()
        refresh()
    }
    func accountChanged() { refresh() }

    /// Asks its owner first. See `PINStore.change`.
    func changePIN() async throws -> PINChange { try await pin.change(with: key) }

    /// A computer that was removed gets nothing more from this device, also when it is open right now.
    private func leaveUntrusted() {
        if let openKey, store.peer(withKey: openKey) == nil { session?.leave() }
    }

    private func say(_ what: OpeningProblem, about id: String? = nil) { problem = Problem(words: what.words, id: id, name: id == nil ? nil : questions.name, canTryAgain: id != nil && what.canTryAgain) }
    private func sayGone(_ id: String, _ name: String) { problem = Problem(words: NameWords.gone(name), id: id) }
    /// Where nobody sees which row or page it belongs to.
    var spokenProblem: String? { problem.map { [$0.name, $0.words].compactMap { $0 }.joined(separator: ". ") } }
    func forgetProblem() { problem = nil }

    /// False when nothing comes of the press. One computer opens at a time, the one that was pressed first.
    /// What opens is settled here: this key or this id, under this name.
    @discardableResult func open(_ device: Device) -> Bool {
        guard questions.pressed == nil, device.isReachable else { return false }
        guard device.isPaired else { return connect(to: device, .new(id: device.id)) }
        // Without its key, a paired computer isn't opened at all.
        guard let key = store.all.first(where: { $0.id == device.id })?.key else {
            sayGone(device.id, device.name)
            refresh()
            return true
        }
        return connect(to: device, .known(key, name: device.name))
    }

    /// Which of them is used is up to who proves to be this computer.
    private func ways(to device: Device) -> Ways {
        guard device.isRemote else { return Ways(endpoint: device.endpoint, relay: nil) }
        return Ways(endpoint: device.endpoint, relay: { [account] in
            guard let account else { throw AccountError.offline }
            return try await account.relay(to: device.id)
        })
    }

    private func connect(to device: Device, _ picked: Picked) -> Bool {
        guard questions.begin(device.id, name: device.name) else { return false }
        pressedDevice = device
        // Ends a visit first.
        wallpapers?.isBusy = true
        forgetProblem()
        let expected: Data? = if case .known(let key, _) = picked { key } else { nil }
        // Pairing isn't counted.
        if expected != nil { report?.begins() }
        let prompt = BiometricPrompt()
        self.prompt = prompt
        attempt = Task { [self] in
            // Said before, if there was a reason.
            defer { if session == nil { report?.ends(nil) } }
            defer { questions.end(isOpen: session != nil); attempt = nil; wallpapers?.isBusy = session != nil; refresh(); pictures.look() }
            do {
                let authenticator = ViewerAuthenticator(key: key, deviceKey: deviceKey, name: name, hosts: store, accountKeys: accountKeys, pin: pin, prompt: prompt, wallpapers: wallpapers?.store,
                                                        asks: { await self.questions.asks($0); if !$0 { await self.report?.answered() } },
                                                        askPIN: { _, question in await self.questions.askPIN(question) },
                                                        confirmCode: { host, code in await self.questions.confirm(host: host, code: code) })
                let proved = try await authenticator.reach(picked, by: ways(to: device))
                let (channel, peer) = try await authenticator.authenticate(proved)
                // It may have been removed while the person was asked, or called off at the last moment, for example by leaving the app.
                guard store.peer(withKey: peer.key) != nil, !Task.isCancelled else {
                    channel.close()
                    if !Task.isCancelled { sayGone(device.id, questions.name) }
                    return
                }
                let session = RemoteSession(channel: channel, name: questions.name)
                report?.letIn(peer.system, isDirect: proved.isDirect)
                session.onPicture = { [report] in report?.showsPicture() }
                session.controls.used = { [report] in report?.uses($0) }
                session.onEnd = { [weak self, weak session] reason in
                    guard let self, let session, self.session === session else { return }
                    self.session = nil
                    openKey = nil
                    report?.ends(reason)
                    if let reason { say(reason, about: device.id) }
                    questions.closed()
                    wallpapers?.isBusy = opening != nil
                    refresh()
                }
                session.displays.isInUse = isInUse
                self.session = session
                openKey = peer.key
            } catch where Task.isCancelled {
                // The user changed their mind; nothing to explain.
            } catch IdentityError.cancelled, AuthError.codeRejected {
                // The same.
            } catch AuthError.hostChanged where expected.map({ store.peer(withKey: $0) == nil }) == true {
                // Removed after it was pressed.
                sayGone(device.id, questions.name)
            } catch AuthError.denied(.unknownDevice) {
                report?.ends(.notSignedInThere)
                if let expected { wallpapers?.isUnknown(at: Peer.id(of: expected)) }
                // It proved who it is and said it doesn't know this device. Then pairing again is the only way in, so it shows up as new.
                if let expected, let peer = store.peer(withKey: expected), peer.fromAccount == true {
                    say(.notSignedInThere, about: device.id)
                } else {
                    if let expected { try? store.remove(key: expected); wallpapers?.listChanged() }
                    sayGone(device.id, questions.name)
                }
            } catch {
                report?.ends(OpeningProblem(error))
                say(OpeningProblem(error), about: device.id)
            }
        }
        return true
    }

    func cancel() {
        questions.cancel()
        prompt.dismiss()
        attempt?.cancel()
    }

    /// A computer that only waits behind the lock doesn't outlive the account.
    private func signedOut() {
        #if os(iOS)
        if session?.screen.isBehindLock == true { session?.leave() }
        #endif
    }

    /// Nothing stays open, and nothing goes on opening.
    func closeAll() {
        cancel()
        session?.leave()
    }

    func remove(_ device: Device) {
        guard let peer = store.all.first(where: { $0.id == device.id }) else { return }
        do { try store.remove(key: peer.key) } catch ListError.notYet {} catch { say(.notSaved) }
        leaveUntrusted()
        UserDefaults.standard.removeObject(forKey: "look." + device.id)
        wallpapers?.forget(device.id)
        refresh()
    }

    var knowsAnybody: Bool { !store.all.isEmpty }
    /// This device gets new keys, and none of these computers would know it.
    func forgetAll() throws {
        let all = store.all
        cancel()
        defer {
            leaveUntrusted()
            for peer in all { UserDefaults.standard.removeObject(forKey: "look." + peer.id); wallpapers?.forget(peer.id) }
            refresh()
        }
        try store.removeAll()
    }

    // MARK: PIN

    /// Takes the biometric prompt away; the authenticator then asks for the PIN.
    var hasPIN: Bool { pin.isSet }
    func usePIN() { prompt.dismiss() }
    /// It is a new one, and the PIN is no way to pair.
    var isPairing: Bool { questions.saidYes }

    func answerPIN(_ reply: PINAnswer) {
        if case .pin = reply { report?.answered() }
        questions.answerPIN(reply)
    }

    /// With the yes, the page has the name that the computer gave itself too.
    func answerCode(_ matches: Bool) { questions.answerCode(matches); refresh() }
}

/// For a paired computer that is gone.
struct RemoveLink: View {
    let viewer: ViewerService
    let device: ViewerService.Device
    @State private var removing: ViewerService.Device?

    var body: some View {
        if device.isPaired, device.isOwnPair, !device.isReachable {
            Button("Remove") { removing = device }.buttonStyle(LinkButton()).padding(.top, 4)
                .asksIfSure("Remove \(device.name)?", $removing) { device in
                    Button("Remove", role: .destructive) { viewer.remove(device) }
                } note: { _ in Text("To open it again, pair with it again.") }
        }
    }
}
