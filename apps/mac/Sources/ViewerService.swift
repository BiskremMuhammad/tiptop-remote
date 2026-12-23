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
    }
    struct CodeCheck { let hostName: String; let code: String }

    private(set) var devices: [Device] = []
    private(set) var opening: String?
    private(set) var problem: String?
    private(set) var codeCheck: CodeCheck?

    @ObservationIgnored private let key: any SigningKey
    @ObservationIgnored private let name: String
    @ObservationIgnored private let store: PeerStore
    @ObservationIgnored private let ownHostID: String
    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var nearby: [String: (name: String, endpoint: NWEndpoint)] = [:]
    @ObservationIgnored private var windows: [String: SessionWindow] = [:]
    @ObservationIgnored private var answer: CheckedContinuation<Bool, Never>?

    init(key: any SigningKey, name: String, hosts: PeerStore, ownHostID: String) {
        self.key = key; self.name = name; store = hosts; self.ownHostID = ownHostID
        refresh()
    }

    func browse() {
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: HostService.bonjourType, domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor in
                self?.nearby = results.reduce(into: [:]) { found, result in
                    guard case .service(let name, _, _, _) = result.endpoint, case .bonjour(let record) = result.metadata, let id = record["id"] else { return }
                    found[id] = (name, result.endpoint)
                }
                self?.refresh()
            }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    private func refresh() {
        let paired = store.all.map { Device(id: $0.id, name: $0.name, endpoint: nearby[$0.id]?.endpoint, isPaired: true) }
        let known = Set(paired.map(\.id) + [ownHostID])
        let new = nearby.filter { !known.contains($0.key) }.map { Device(id: $0.key, name: $0.value.name, endpoint: $0.value.endpoint, isPaired: false) }
        devices = (paired + new).sorted { ($0.isPaired ? 0 : 1, $0.name) < ($1.isPaired ? 0 : 1, $1.name) }
    }

    func open(_ device: Device) {
        if let window = windows[device.id] { window.show(); return }
        guard let endpoint = device.endpoint else { return }
        connect(to: endpoint, label: device.id, expected: store.all.first { $0.id == device.id }?.key)
    }

    /// For a device that isn't on this network, such as one reached over a VPN.
    func open(address: String) {
        connect(to: .hostPort(host: NWEndpoint.Host(address), port: HostService.port), label: address, expected: nil)
    }

    private func connect(to endpoint: NWEndpoint, label: String, expected: Data?) {
        guard opening == nil else { return }
        opening = label
        problem = nil
        Task {
            defer { opening = nil; codeCheck = nil; refresh() }
            let stream = NetworkStream(NWConnection(to: endpoint, using: NetworkStream.parameters))
            do {
                try await stream.start()
                let authenticator = ViewerAuthenticator(key: key, name: name, hosts: store) { host, code in await self.confirm(host, code) }
                let (channel, peer) = try await authenticator.authenticate(stream, expected: expected)
                windows[peer.id]?.close()
                let window = SessionWindow(channel: channel, title: peer.name)
                track(window, id: peer.id)
                window.show()
            } catch IdentityError.cancelled, AuthError.codeRejected {
                // The user changed their mind; nothing to explain.
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    private func track(_ window: SessionWindow, id: String) {
        windows[id] = window
        window.onEnd = { [weak self, weak window] reason in
            guard let self, let window, windows[id] === window else { return }
            windows[id] = nil
            if let reason { problem = reason }
        }
    }

    func remove(_ device: Device) {
        guard let peer = store.all.first(where: { $0.id == device.id }) else { return }
        windows[device.id]?.close()
        do { try store.remove(key: peer.key) } catch { problem = error.localizedDescription }
        refresh()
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
