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
    /// For the end of the app.
    @ObservationIgnored private(set) static weak var current: HostService?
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
    /// This Mac's own, when it opens others.
    @ObservationIgnored private let ownViewerKey: any SigningKey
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
    @ObservationIgnored private let lockAgain = ScreenLock.again()
    @ObservationIgnored private var isQuitting = false
    /// Quitting now would leave a screen open that was locked.
    var mustLock: Bool { lockAgain.isOwed }
    @ObservationIgnored private var strangers = Strangers()
    /// Devices that fetch this Mac's wallpaper without opening it. Until `show` was called once they wait, and then fail.
    @ObservationIgnored let visits = WallpaperVisits()
    @ObservationIgnored private let wallpaper: WallpaperSharing
    /// "Share my wallpaper", for the owner's own devices only.
    private(set) var sharesWallpaper = WallpaperSharingSetting().isOn
    private(set) var sharingProblem: String?
    private var sharingHint = WallpaperSharing.Hint.none
    /// Under the switch.
    var sharingWords: String {
        if let sharingProblem { return sharingProblem }
        return switch sharingHint {
        case .none: "With my own devices"
        case .afterOpening: "Shows after you next open this Mac"
        case .impossible: "Put the picture in Pictures and set it again"
        }
    }
    @ObservationIgnored private var answer: CheckedContinuation<Bool?, Never>?
    @ObservationIgnored private var answerID = UUID()

    init(key: any SigningKey, ownViewerKey: any SigningKey, name: String, devices: PeerStore, pin: PINStore, hosting: HostingSwitch, wallpaper: OwnWallpaperStore, port: NWEndpoint.Port = LocalService.port) {
        self.key = key; self.ownViewerKey = ownViewerKey; self.name = name; store = devices; self.pin = pin; control = HostingControl(hosting); self.port = port
        self.wallpaper = WallpaperSharing(visits, saved: wallpaper, window: .ofThisMac) { WallpaperSharing.ask() }
        self.devices = devices.all
        Self.current = self
        self.wallpaper.hinted = { [weak self] in self?.sharingHint = $0 }
        // They hear at once that there is none, until this Mac can be opened and shares its own.
        visits.show(nil)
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

    /// The task ends when the owner has answered.
    @discardableResult func setOn(_ on: Bool) -> Task<Void, Never>? {
        guard on else { control.turnOff(); return nil }
        #if DEBUG
        // The demo only looks turned on. The real app may run beside it, with the same port.
        if Demo.folder != nil { (control.listen, control.isChosenChanged) = (nil, nil); return control.turnOn { true } isSaved: { LoginItem.set(true) } }
        #endif
        // Being reachable after a restart is the point. It can be turned off right below.
        return control.turnOn { await ThisDevice.ownerIsHere("let your devices open this Mac") } isSaved: { LoginItem.set(true) }
    }

    func setSharesWallpaper(_ on: Bool) {
        // Also when it fails twice in a row, the switch has to go back.
        sharingProblem = nil
        do { try WallpaperSharingSetting().set(on); sharesWallpaper = on } catch { sharingProblem = error.localizedDescription }
        #if DEBUG
        if Demo.folder != nil { return }
        #endif
        // While this Mac is turned off, nobody could get it. `isChosenChanged` says it then.
        wallpaper.isOn = control.isChosen && sharesWallpaper
    }

    func settingsChanged() {
        #if DEBUG
        if Demo.folder != nil { return }
        #endif
        awake.update(hosting: control.isChosen)
    }

    func refreshPermissions() {
        #if DEBUG
        if pretends { return }
        #endif
        canCapture = CGPreflightScreenCaptureAccess()
        canControl = AXIsProcessTrusted()
    }

    /// macOS doesn't announce when they change.
    func watchPermissions() async {
        while !Task.isCancelled {
            refreshPermissions()
            try? await Task.sleep(for: .seconds(2))
        }
    }
    #if DEBUG
    @ObservationIgnored private var pretends = false
    /// For the demo: on, but nobody can really come in, and macOS isn't asked for anything.
    func pretend(canCapture: Bool, canControl: Bool) {
        (pretends, self.canCapture, self.canControl) = (true, canCapture, canControl)
        control.listen = nil
        control.isChosenChanged = nil
        control.start()
    }
    func pretendRequest() { request = Request(deviceName: "Old Mac", code: "402917") }
    #endif

    /// Recent macOS versions often leave Tiptop off the list in System Settings after this. The row then says how to add it.
    func askForCapture() {
        #if DEBUG
        if Demo.folder != nil { (pretends, canCapture) = (true, true); return }
        #endif
        guard !CGRequestScreenCaptureAccess() else { return refreshPermissions() }
        askedForCapture = true
        openSettings("Privacy_ScreenCapture")
    }
    func askForControl() {
        #if DEBUG
        if Demo.folder != nil { (pretends, canControl) = (true, true); return }
        #endif
        if !AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary) { openSettings("Privacy_Accessibility") }
    }
    private func openSettings(_ pane: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }

    // MARK: Listening

    private var service: NWListener.Service {
        NWListener.Service(name: name, type: LocalService.bonjourType, txtRecord: NWTXTRecord(["id": Peer.id(of: key.publicKey), "look": DeviceLook.thisMac.hint]))
    }

    private func listen() throws {
        guard listener == nil else { return }
        let listener = try NWListener(using: NetworkStream.parameters, on: port)
        listener.service = service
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
        // Also while no listener works: devices may come through the relay.
        wallpaper.isOn = isChosen && sharesWallpaper
        hostingChanged?(isChosen)
        settingsChanged()
        guard !isChosen else { sharingProblem = nil; return }
        strangers.leaveAll()
        closePairing()
        visits.endAll()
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
        strangers.add(stream, from: address)
        let authenticator = HostAuthenticator(key: key, viewerKey: ownViewerKey, name: name, look: DeviceLook.thisMac.hint, devices: store, pin: pin,
                                              visits: visits, visitMayGoOn: { await self.letVisitGoOn(stream) },
                                              isTypingPIN: { await self.isTypingPIN(stream, $0) }) { prompt in await self.askToPair(prompt) }
        do {
            let (channel, peer) = try await authenticator.authenticate(stream)
            // Turned off at the last moment, and perhaps on again.
            guard strangers.remove(stream) else { return channel.close() }
            devices = store.all
            await serve(peer, channel)
        } catch AuthError.wasVisit {
            strangers.remove(stream)
        } catch {
            strangers.remove(stream)
            log.info("Connection refused: \(error.forLog, privacy: .public)")
        }
    }

    /// It comes from a known device, so it gives its place back: visits must not push out somebody who is typing a PIN.
    private func letVisitGoOn(_ stream: any ByteStream) -> Bool {
        // Not there any more: it was turned off, and perhaps on again.
        strangers.remove(stream) && control.isChosen
    }

    private func isTypingPIN(_ stream: any ByteStream, _ device: Data) {
        strangers.isTypingPIN(stream, device: device)
        // Removed just before this.
        strangers.leaveUntrusted(store)
    }

    private func serve(_ peer: Peer, _ channel: SecureChannel) async {
        guard control.isChosen, !isQuitting, store.peer(withKey: peer.key) != nil else { channel.close(); return }
        let id = UUID()
        // Before the older one ends, or its end would lock the new one's screen.
        lockAgain.began(id)
        // One viewer at a time: the newest wins.
        session?.end()
        let session = HostSession(channel: channel) { [weak self] isSending in
            guard let self else { return }
            if !isSending { lockAgain.ended(id) }
            // Everybody on this list is one of the owner's own, and got here with the biometric or the PIN.
            if isSending { wallpaper.sessionBegan(id) { [store] in store.peer(withKey: peer.key) != nil } } else { wallpaper.sessionEnds(id) }
        }
        self.session = session
        viewerName = peer.name
        viewerKey = peer.key
        await session.run()
        if self.session === session { self.session = nil; viewerName = nil; viewerKey = nil }
    }

    func disconnectViewer() { session?.end() }

    /// Returns when the screen is locked again, if it was locked before or while somebody had this Mac open. Nobody gets in any more.
    func quit() async {
        isQuitting = true
        disconnectViewer()
        await lockAgain.quit()
    }
    /// It didn't end after all.
    func staysOn() { isQuitting = false }

    /// This Mac left the account.
    func signedOut() { wallpaper.forget() }

    /// The account's list of devices changed.
    func trust(_ peers: [Peer]) {
        do { try store.matchAccount(peers) } catch ListError.notYet {} catch { control.failure = error.localizedDescription }
        devices = store.all
        visits.leaveUntrusted(store)
        strangers.leaveUntrusted(store)
        if let viewerKey, store.peer(withKey: viewerKey) == nil { disconnectViewer() }
    }

    func remove(_ device: Peer) {
        do { try store.remove(key: device.key) } catch ListError.notYet {} catch { control.failure = error.localizedDescription }
        devices = store.all
        visits.leaveUntrusted(store)
        strangers.leaveUntrusted(store)
        disconnectViewer()
    }

    /// Only for a device paired by hand, and only here: it doesn't hear of it, and stays trusted by its key.
    func rename(_ device: Peer, to name: String) {
        do { try store.rename(key: device.key, to: name) } catch ListError.notYet {} catch { control.failure = error.localizedDescription }
        devices = store.all
        if let viewerKey, let peer = store.peer(withKey: viewerKey) { viewerName = peer.name }
    }

    var knowsAnybody: Bool { !store.all.isEmpty }
    /// This Mac gets new keys, and none of these devices would know it.
    func forgetAll() throws {
        defer {
            devices = store.all
            visits.leaveUntrusted(store)
            strangers.leaveAll()
            closePairing()
            disconnectViewer()
        }
        try store.removeAll()
    }
    func hasNewKeys() { listener?.service = service }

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
