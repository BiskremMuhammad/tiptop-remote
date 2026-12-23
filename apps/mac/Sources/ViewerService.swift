import AppKit
import Network
import Observation
import RemoteKit

/// Finds other devices and opens them. Every open asks for Touch ID; nothing here remembers that you unlocked.
@MainActor @Observable
final class ViewerService {
    struct Device: Identifiable, Equatable {
        let id: String
        let name: String
        let endpoint: NWEndpoint?
        let isPaired: Bool
        let look: DeviceLook
        var isReachable: Bool { endpoint != nil }
    }
    enum Stage: Equatable { case reaching, biometric, checkingPIN, pin(PINQuestion) }
    struct CodeCheck { let hostName: String; let code: String }

    private(set) var devices: [Device] = []
    private(set) var opening: String?
    private(set) var stage = Stage.reaching
    var problem: String?
    private(set) var session: RemoteSession?
    private(set) var codeCheck: CodeCheck?

    @ObservationIgnored private let key: any SigningKey
    @ObservationIgnored private let deviceKey: any SigningKey
    @ObservationIgnored private let pin: PINStore
    @ObservationIgnored private let name: String
    @ObservationIgnored private let store: PeerStore
    @ObservationIgnored private let ownHostID: String
    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var nearby: [String: (name: String, endpoint: NWEndpoint, look: String?)] = [:]
    @ObservationIgnored private var attempt: Task<Void, Never>?
    @ObservationIgnored private var prompt = BiometricPrompt()
    @ObservationIgnored private var answer: CheckedContinuation<Bool, Never>?
    @ObservationIgnored private var pinAnswer: CheckedContinuation<PINAnswer, Never>?

    init(key: any SigningKey, deviceKey: any SigningKey, name: String, hosts: PeerStore, pin: PINStore, ownHostID: String) {
        self.key = key; self.deviceKey = deviceKey; self.pin = pin; self.name = name; store = hosts; self.ownHostID = ownHostID
        refresh()
    }

    func browse() {
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: HostService.bonjourType, domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor in
                self?.nearby = results.reduce(into: [:]) { found, result in
                    guard case .service(let name, _, _, _) = result.endpoint, case .bonjour(let record) = result.metadata, let id = record["id"] else { return }
                    found[id] = (name, result.endpoint, record["look"])
                }
                self?.refresh()
            }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    #if DEBUG
    struct Nearby { let id: String, name: String, look: String; let endpoint: () -> NWEndpoint? }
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

    private func refresh() {
        let paired = store.all.map { Device(id: $0.id, name: $0.name, endpoint: nearby[$0.id]?.endpoint, isPaired: true, look: look($0.id, nearby[$0.id]?.look ?? $0.look)) }
        let known = Set(paired.map(\.id) + [ownHostID])
        let new = nearby.filter { !known.contains($0.key) }.map { Device(id: $0.key, name: $0.value.name, endpoint: $0.value.endpoint, isPaired: false, look: look($0.key, $0.value.look)) }
        devices = (paired + new).sorted { ($0.isPaired ? 0 : 1, $0.name, $0.id) < ($1.isPaired ? 0 : 1, $1.name, $1.id) }
    }

    func open(_ device: Device) {
        guard let endpoint = device.endpoint else { return }
        connect(to: endpoint, label: device.id, expected: store.all.first { $0.id == device.id }?.key)
    }

    /// For a computer that isn't on this network, such as one reached over a VPN.
    func open(address: String) {
        connect(to: .hostPort(host: NWEndpoint.Host(address), port: HostService.port), label: address, expected: nil)
    }

    private func connect(to endpoint: NWEndpoint, label: String, expected: Data?) {
        guard opening == nil, session == nil else { return }
        opening = label
        stage = .reaching
        problem = nil
        let prompt = BiometricPrompt()
        self.prompt = prompt
        attempt = Task { [self] in
            defer { opening = nil; codeCheck = nil; attempt = nil; refresh() }
            let stream = NetworkStream(NWConnection(to: endpoint, using: NetworkStream.parameters))
            do {
                try await stream.start()
                stage = .biometric
                let authenticator = ViewerAuthenticator(key: key, deviceKey: deviceKey, name: name, hosts: store, pin: pin, prompt: prompt,
                                                        askPIN: { _, question in await self.askPIN(question) },
                                                        confirmCode: { host, code in await self.confirm(host, code) })
                let (channel, peer) = try await authenticator.authenticate(stream, expected: expected)
                let session = RemoteSession(channel: channel, name: peer.name)
                session.onEnd = { [weak self, weak session] reason in
                    guard let self, let session, self.session === session else { return }
                    self.session = nil
                    problem = reason
                }
                self.session = session
            } catch IdentityError.cancelled, AuthError.codeRejected {
                // The user changed their mind; nothing to explain.
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription }
            }
        }
    }

    func cancel() {
        answerPIN(.cancel)
        prompt.dismiss()
        attempt?.cancel()
    }

    func remove(_ device: Device) {
        guard let peer = store.all.first(where: { $0.id == device.id }) else { return }
        do { try store.remove(key: peer.key) } catch { problem = error.localizedDescription }
        UserDefaults.standard.removeObject(forKey: "look." + device.id)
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
