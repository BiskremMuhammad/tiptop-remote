import AppKit
import ApplicationServices
import LocalAuthentication
import Network
import Observation
import RemoteKit
import os

let log = Logger(subsystem: "com.tiptopremote.mac", category: "app")

/// Lets paired devices open this Mac. Off until the user turns it on.
@MainActor @Observable
final class HostService {
    nonisolated static let port: NWEndpoint.Port = 47110
    static let bonjourType = "_tiptop._tcp"

    struct Request { let deviceName: String; let code: String }

    private(set) var isOn = false
    private(set) var problem: String?
    private(set) var viewerName: String?
    private(set) var devices: [Peer] = []
    private(set) var pairingEnds: Date?
    private(set) var request: Request?
    private(set) var canCapture = CGPreflightScreenCaptureAccess()
    private(set) var canControl = AXIsProcessTrusted()

    @ObservationIgnored private let key: any SigningKey
    @ObservationIgnored private let name: String
    @ObservationIgnored private let store: PeerStore
    @ObservationIgnored private let pin: PINStore
    /// Brings the window up so a pairing request is seen.
    @ObservationIgnored var needsWindow: (() -> Void)?
    /// Tells the account whether this Mac can be opened.
    @ObservationIgnored var hostingChanged: ((Bool) -> Void)?
    @ObservationIgnored private let awake = StayAwake()
    @ObservationIgnored private let port: NWEndpoint.Port
    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private var session: HostSession?
    @ObservationIgnored private var viewerKey: Data?
    /// Connections that haven't proved anything yet, oldest first.
    @ObservationIgnored private var strangers: [(address: String, stream: any ByteStream)] = []
    @ObservationIgnored private var answer: CheckedContinuation<Bool?, Never>?
    @ObservationIgnored private var answerID = UUID()

    init(key: any SigningKey, name: String, devices: PeerStore, pin: PINStore, port: NWEndpoint.Port = HostService.port) {
        self.key = key; self.name = name; store = devices; self.pin = pin; self.port = port
        self.devices = devices.all
    }

    func startIfEnabled() {
        #if DEBUG
        if SecondCopy.ifAsked != nil { if SecondCopy.hosts { start() }; return }
        #endif
        if UserDefaults.standard.bool(forKey: "hostEnabled") { start() }
    }

    func setOn(_ on: Bool) {
        guard on else { UserDefaults.standard.set(false, forKey: "hostEnabled"); stop(); return }
        Task {
            guard await Self.ownerIsHere("let your devices open this Mac") else { return }
            UserDefaults.standard.set(true, forKey: "hostEnabled")
            // Being reachable after a restart is the point. It can be turned off right below.
            LoginItem.set(true)
            start()
        }
    }

    func settingsChanged() { awake.update(hosting: isOn) }

    /// Someone at an unlocked Mac must not be able to give themselves a way back in.
    static func ownerIsHere(_ reason: String) async -> Bool {
        let context = LAContext()
        defer { context.invalidate() }
        return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) == true
    }

    func refreshPermissions() {
        canCapture = CGPreflightScreenCaptureAccess()
        canControl = AXIsProcessTrusted()
    }

    func askForCapture() { if !CGRequestScreenCaptureAccess() { openSettings("Privacy_ScreenCapture") } }
    func askForControl() {
        if !AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary) { openSettings("Privacy_Accessibility") }
    }
    private func openSettings(_ pane: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }

    // MARK: Listening

    private func start() {
        guard listener == nil else { return }
        problem = nil
        do {
            let listener = try NWListener(using: NetworkStream.parameters, on: port)
            listener.service = NWListener.Service(name: name, type: Self.bonjourType, txtRecord: NWTXTRecord(["id": Peer.id(of: key.publicKey), "look": DeviceLook.thisMac.hint]))
            listener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor in await self?.answer(connection) }
            }
            listener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    if case .failed(let error) = state { self?.stop(); self?.problem = "Couldn't start: \(error.localizedDescription)" }
                }
            }
            listener.start(queue: .main)
            self.listener = listener
            isOn = true
            hostingChanged?(true)
            settingsChanged()
        } catch {
            problem = "Couldn't start: \(error.localizedDescription)"
        }
    }

    private func stop() {
        listener?.cancel()
        listener = nil
        isOn = false
        hostingChanged?(false)
        settingsChanged()
        closePairing()
        disconnectViewer()
    }

    private func answer(_ connection: NWConnection) async {
        let stream = NetworkStream(connection)
        guard (try? await stream.start()) != nil else { return }
        let address = if case .hostPort(let host, _) = connection.endpoint { "\(host)" } else { "" }
        await welcome(stream, from: address)
    }

    /// Someone is at the door, over this network or through the relay. Nobody gets further than `HostAuthenticator` without proof.
    func welcome(_ stream: any ByteStream, from address: String) async {
        guard isOn else { stream.close(); return }
        // Bounds what someone on the network can tie up without proving anything.
        // The oldest gives way, so idle connections can't lock the owner out.
        if strangers.filter({ $0.address == address }).count >= 3, let i = strangers.firstIndex(where: { $0.address == address }) { strangers.remove(at: i).stream.close() }
        else if strangers.count >= 16 { strangers.removeFirst().stream.close() }
        strangers.append((address, stream))
        let authenticator = HostAuthenticator(key: key, name: name, look: DeviceLook.thisMac.hint, devices: store, pin: pin) { prompt in await self.askToPair(prompt) }
        do {
            let (channel, peer) = try await authenticator.authenticate(stream)
            strangers.removeAll { $0.stream === stream }
            devices = store.all
            await serve(peer, channel)
        } catch {
            strangers.removeAll { $0.stream === stream }
            log.info("Connection refused: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func serve(_ peer: Peer, _ channel: SecureChannel) async {
        guard isOn, store.peer(withKey: peer.key) != nil else { channel.close(); return }
        // One viewer at a time: the newest wins.
        session?.end()
        let session = HostSession(channel: channel)
        self.session = session
        viewerName = peer.name
        viewerKey = peer.key
        await session.run()
        if self.session === session { self.session = nil; viewerName = nil; viewerKey = nil }
    }

    func disconnectViewer() { session?.end() }

    /// The account's list of devices changed.
    func trust(_ peers: [Peer]) {
        do { try store.matchAccount(peers) } catch { problem = error.localizedDescription }
        devices = store.all
        if let viewerKey, store.peer(withKey: viewerKey) == nil { disconnectViewer() }
    }

    func remove(_ device: Peer) {
        do { try store.remove(key: device.key) } catch { problem = error.localizedDescription }
        devices = store.all
        disconnectViewer()
    }

    // MARK: Pairing

    var isPairing: Bool { pairingEnds.map { $0 > .now } ?? false }

    func openPairing() {
        let ends = Date.now.addingTimeInterval(120)
        pairingEnds = ends
        Task {
            try? await Task.sleep(for: .seconds(120))
            if pairingEnds == ends, request == nil { pairingEnds = nil }
        }
    }

    func closePairing() { pairingEnds = nil; reply(nil) }
    func reply(_ allow: Bool?) {
        answer?.resume(returning: allow)
        answer = nil
        request = nil
        if allow != nil { pairingEnds = nil }
    }

    /// Adding a device gives lasting access, so "Allow" needs the owner, not just someone at the keyboard.
    func allow() {
        guard let code = request?.code else { return }
        Task { if await Self.ownerIsHere("add \(request?.deviceName ?? "a device")"), request?.code == code { reply(true) } }
    }

    private func askToPair(_ prompt: HostAuthenticator.PairingPrompt) async -> Bool? {
        guard isPairing, answer == nil else { return nil }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(returning: nil); return }
                answerID = id
                answer = continuation
                request = Request(deviceName: prompt.deviceName, code: prompt.code)
                NSApp.requestUserAttention(.criticalRequest)
                needsWindow?()
            }
        } onCancel: {
            Task { @MainActor in if self.answerID == id { self.reply(nil) } }
        }
    }
}
