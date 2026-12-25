import AppKit
import ApplicationServices
import dnssd
import Network
import Observation
import RemoteKit
import os

let log = Logger(subsystem: "com.biskremer.tiptop", category: "app")

/// Lets paired devices open this Mac. Off until the user turns it on.
@MainActor @Observable
final class HostService {
    struct Request { let deviceName: String; let code: String }

    let control: HostingControl
    /// Whether devices can open this Mac now. For what the owner chose there is `control.isChosen`.
    var isOn: Bool { control.isOpen }
    var problem: String? { control.problem }
    private(set) var viewerName: String?
    private(set) var devices: [Peer] = []
    private(set) var pairingEnds: Date?
    private(set) var request: Request?
    private(set) var canCapture = CGPreflightScreenCaptureAccess()
    private(set) var canControl = AXIsProcessTrusted()
    private(set) var askedForCapture = false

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
    /// Which listener it is. An old one can still say something.
    @ObservationIgnored private var starts = 0
    @ObservationIgnored private var session: HostSession?
    @ObservationIgnored private var viewerKey: Data?
    /// Connections that haven't proved anything yet, oldest first.
    @ObservationIgnored private var strangers: [(address: String, stream: any ByteStream)] = []
    @ObservationIgnored private var answer: CheckedContinuation<Bool?, Never>?
    @ObservationIgnored private var answerID = UUID()

    init(key: any SigningKey, name: String, devices: PeerStore, pin: PINStore, hosting: HostingSwitch, port: NWEndpoint.Port = LocalService.port) {
        self.key = key; self.name = name; store = devices; self.pin = pin; control = HostingControl(hosting); self.port = port
        self.devices = devices.all
        control.listen = { [weak self] in try self?.listen() }
        control.stopListening = { [weak self] in self?.stopListening() }
        control.isChosenChanged = { [weak self] isChosen in self?.isChosenChanged(isChosen) }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.control.tryAgain() }
        }
    }

    func startIfEnabled() {
        #if DEBUG
        if SecondCopy.ifAsked != nil { if SecondCopy.hosts { control.start() }; return }
        #endif
        control.startIfChosen()
    }

    func setOn(_ on: Bool) {
        guard on else { return control.turnOff() }
        // Being reachable after a restart is the point. It can be turned off right below.
        control.turnOn { await ThisDevice.ownerIsHere("let your devices open this Mac") } isSaved: { LoginItem.set(true) }
    }

    func settingsChanged() { awake.update(hosting: control.isChosen) }

    func refreshPermissions() {
        canCapture = CGPreflightScreenCaptureAccess()
        canControl = AXIsProcessTrusted()
    }

    /// Recent macOS versions often leave Tiptop off the list in System Settings after this. The row then says how to add it.
    func askForCapture() {
        guard !CGRequestScreenCaptureAccess() else { return refreshPermissions() }
        askedForCapture = true
        openSettings("Privacy_ScreenCapture")
    }
    func askForControl() {
        if !AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary) { openSettings("Privacy_Accessibility") }
    }
    private func openSettings(_ pane: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }

    // MARK: Listening

    private func listen() throws {
        guard listener == nil else { return }
        let listener = try NWListener(using: NetworkStream.parameters, on: port)
        listener.service = NWListener.Service(name: name, type: LocalService.bonjourType, txtRecord: NWTXTRecord(["id": Peer.id(of: key.publicKey), "look": DeviceLook.thisMac.hint]))
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in await self?.answer(connection) }
        }
        starts += 1
        listener.stateUpdateHandler = { [weak self, starts] state in
            Task { @MainActor in self?.heard(state, from: starts) }
        }
        listener.start(queue: .main)
        self.listener = listener
    }

    private func heard(_ state: NWListener.State, from start: Int) {
        guard start == starts, listener != nil else { return }
        switch state {
        case .ready: control.listens()
        case .waiting(let error): control.waits(isNotAllowed: error == .dns(DNSServiceErrorType(kDNSServiceErr_PolicyDenied)))
        case .failed(let error): control.failed(error)
        default: break
        }
    }

    private func stopListening() {
        listener?.cancel()
        listener = nil
    }

    private func isChosenChanged(_ isChosen: Bool) {
        hostingChanged?(isChosen)
        settingsChanged()
        guard !isChosen else { return }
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
        guard control.letsIn(stream) else { return }
        // Bounds what someone on the network can tie up without proving anything.
        // The oldest gives way, so idle connections can't lock the owner out.
        if strangers.filter({ $0.address == address }).count >= 3, let i = strangers.firstIndex(where: { $0.address == address }) { strangers.remove(at: i).stream.close() }
        else if strangers.count >= 16 { strangers.remove(at: Self.crowd(strangers.map(\.address))).stream.close() }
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

    /// The first of whoever has the most places. One machine can have any number of IPv6 addresses, but they start the same.
    static func crowd(_ addresses: [String]) -> Int {
        let networks = addresses.map { address in
            guard let ip = IPv6Address(address), ip.asIPv4 == nil else { return address }
            return ip.rawValue.prefix(8).map { String(format: "%02x", $0) }.joined()
        }
        let counts = networks.map { network in networks.count { $0 == network } }
        return counts.firstIndex(of: counts.max() ?? 0) ?? 0
    }

    private func serve(_ peer: Peer, _ channel: SecureChannel) async {
        guard control.isChosen, store.peer(withKey: peer.key) != nil else { channel.close(); return }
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
        do { try store.matchAccount(peers) } catch ListError.notYet {} catch { control.failure = error.localizedDescription }
        devices = store.all
        if let viewerKey, store.peer(withKey: viewerKey) == nil { disconnectViewer() }
    }

    func remove(_ device: Peer) {
        do { try store.remove(key: device.key) } catch ListError.notYet {} catch { control.failure = error.localizedDescription }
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
        Task { if await ThisDevice.ownerIsHere("add \(request?.deviceName ?? "a device")"), request?.code == code { reply(true) } }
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
