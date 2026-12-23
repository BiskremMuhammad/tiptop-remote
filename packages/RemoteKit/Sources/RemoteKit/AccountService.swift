import Foundation
import Observation

/// Signing in, adding devices and keeping the list of them. Shared by the Mac and iPhone apps.
/// It decides which devices are the owner's. It never opens one: that still takes a biometric or the PIN, every time.
@MainActor @Observable
public final class AccountService {
    public enum Phase: Equatable, Sendable {
        case signedOut
        case working
        /// Signed in, but a device already on the account must say yes. The code is nil until someone looks at the request there.
        case waiting(code: String?)
        case active
    }
    public struct Device: Identifiable, Equatable, Sendable {
        public let id: String, name: String, platform: DeviceRecord.Platform, look: String?
        public let isThis: Bool, isOnline: Bool, isHosting: Bool, lastSeen: Date?
    }
    /// Someone signed in on a new device and wants to be added.
    public struct Request: Equatable, Sendable, Identifiable {
        public let id: String
        public let platform: String
        /// Both are nil until the person here chose to look.
        public fileprivate(set) var name: String?
        public fileprivate(set) var code: String?
        fileprivate var nonce = Data(), head = Data(), commit = Data(), record = Data()
    }
    /// How the app asks Apple or Google who this is. Returns the ID token made for `nonce`.
    public struct Provider: Sendable {
        public let id: String
        let ask: @Sendable (_ nonce: String) async throws -> String
        public init(id: String, ask: @escaping @Sendable (_ nonce: String) async throws -> String) { self.id = id; self.ask = ask }
    }

    public private(set) var phase = Phase.signedOut
    public private(set) var devices: [Device] = []
    public private(set) var request: Request?
    /// Set once, right after it is made. Forgotten when the person says they saved it.
    public private(set) var recoveryCode: RecoveryCode?
    /// Who signed in, as the provider named them. Kept on this device only.
    public private(set) var person: String?
    public private(set) var isConnected = false
    public private(set) var lastChecked: Date?
    public var problem: String?

    /// The other devices on the account, whenever that changes.
    @ObservationIgnored public var trust: (([DeviceRecord]) -> Void)?
    /// Another of the owner's devices wants to open this one through the relay.
    @ObservationIgnored public var called: ((RelayStream) -> Void)?

    private struct Saved: Codable { var server: URL; var account: String; var entries: [AccountEntry]; var person: String? }
    private struct Joining { var id: String; var nonce: Data; var commit: Data; var head: Data?; var agreed = false; let started = Date.now }

    @ObservationIgnored private let file: URL
    @ObservationIgnored private let server: AccountServer
    @ObservationIgnored private let viewerKey: any SigningKey
    @ObservationIgnored private let deviceKey: any SigningKey
    @ObservationIgnored private let record: Data
    @ObservationIgnored private let id: String
    @ObservationIgnored private var log: AccountLog?
    @ObservationIgnored private var account: String?
    @ObservationIgnored private var presence: [AccountServer.Presence] = []
    @ObservationIgnored private var joining: Joining?
    @ObservationIgnored private var hosting = false
    @ObservationIgnored private var live: URLSessionWebSocketTask?
    @ObservationIgnored private var connection: Task<Void, Never>?
    @ObservationIgnored private var dismissed: Set<String> = []
    @ObservationIgnored private var retryDelay = 1.0
    /// Goes up with every sign-out. Work that began before it has no say after it.
    @ObservationIgnored private var era = 0
    @ObservationIgnored private var isSyncing = false
    @ObservationIgnored private var syncAgain = false
    /// The last look at the server didn't succeed.
    @ObservationIgnored private var isBehind = false

    /// Nil when `server` isn't a safe address.
    public init?(server: URL, file: URL, viewerKey: any SigningKey, deviceKey: any SigningKey, name: String, platform: DeviceRecord.Platform, look: String?) throws {
        guard let api = AccountServer(url: server) else { return nil }
        self.server = api; self.file = file; self.viewerKey = viewerKey; self.deviceKey = deviceKey
        id = Peer.id(of: deviceKey.publicKey)
        record = try JSONEncoder().encode(DeviceRecord(viewerKey: viewerKey.publicKey, deviceKey: deviceKey.publicKey, name: name, platform: platform, look: look))
        // The saved list is checked again from its first signature.
        if FileManager.default.fileExists(atPath: file.path), let saved: Saved = try? Data(contentsOf: file).decoded(), saved.server == server,
           let log = try? AccountLog(account: saved.account, entries: saved.entries), log.devices.contains(where: { $0.id == id }) {
            self.log = log; account = saved.account; person = saved.person; phase = .active
        }
    }

    /// Call once the app is ready. Reports the saved devices straight away, so they work without the server.
    public func start() {
        if phase == .active { publish(); connect() }
    }
    /// For an app that goes to the background.
    public func pause() { disconnect() }
    public func resume() { if phase != .signedOut { connect() } }

    /// Tells the owner's other devices whether this one can be opened.
    public func setHosting(_ on: Bool) { hosting = on; sayHosting() }

    /// Whether the server is one for development, on this device or this network.
    public nonisolated static func isLocal(_ server: URL) -> Bool { server.host().map(AccountServer.isLocal) ?? false }

    // MARK: Signing in

    public func signIn(_ provider: Provider) async {
        guard phase == .signedOut else { return }
        phase = .working
        problem = nil
        do {
            let nonce = try await server.challenge()
            let idToken = try await provider.ask(nonce.base64EncodedString())
            let signature = try await deviceKey.sign(server.message("tiptop signin v1", nonce, record), reason: "")
            var signedIn = try await server.signIn(provider: provider.id, idToken: idToken, nonce: nonce, device: record, signature: signature)
            account = signedIn.account
            person = Self.person(in: idToken)
            if signedIn.state == .active {
                // The server has this device on a list this device no longer holds. Its word isn't enough, so start over as a new device.
                try await leaveUnverified(signedIn.account)
                signedIn.state = .pending
            }
            if signedIn.state == .new { try await startAccount(signedIn.account) } else { try await askToJoin() }
        } catch { fail(error) }
    }

    private func startAccount(_ account: String) async throws {
        let code = RecoveryCode(), empty = AccountLog(account: account)
        let entry = try await empty.entry(.start, device: record, recoveryKey: code.key.publicKey, signedBy: viewerKey, reason: "start your account with this device")
        try await server.post(entry)
        recoveryCode = code
        try adopt(AccountLog(account: account, entries: [entry]))
    }

    private func leaveUnverified(_ account: String) async throws {
        let head = try await server.head()
        try await server.post(AccountEntry(account: account, sequence: head.sequence, previous: head.previous, action: .remove, deviceID: id, signedBy: deviceKey))
        try await renew()
    }

    // MARK: This device is new

    private func askToJoin() async throws {
        let nonce = Data.random(32), commit = JoinCode.commitment(nonce: nonce, record: record)
        joining = Joining(id: try await server.ask(commit: commit), nonce: nonce, commit: commit)
        phase = .waiting(code: nil)
        connect()
    }

    /// The person says the other device shows the same code. Without this, a dishonest server could hand us a made-up list.
    public func codesMatch() {
        joining?.agreed = true
        Task { await sync() }
    }

    /// Every other device is lost: the code makes this the only one on the account.
    public func recover(with code: RecoveryCode) async {
        guard case .waiting = phase, let account else { return }
        problem = nil
        do {
            let old = joining?.id
            _ = try await viewerKey.sign(Data("tiptop present v1".utf8) + Data.random(32), reason: "make this your only device")
            let next = RecoveryCode()
            let head = try await server.head()
            let entry = try await AccountEntry(account: account, sequence: head.sequence, previous: head.previous, action: .recover, device: record,
                                               recoveryKey: next.key.publicKey, signedBy: code.key)
            do { try await server.post(entry) } catch let refusal as AccountServer.Refusal where refusal.status == 400 { throw AccountError.wrongRecoveryCode }
            let recovered = try AccountLog(account: account, entries: await server.entries(after: -1))
            guard recovered.entries.last == entry else { throw AccountError.untrustedList }
            if let old { try? await server.decline(old) }
            joining = nil
            recoveryCode = next
            try adopt(recovered)
        } catch { if !Self.isCancel(error) { problem = Self.text(error) } }
    }

    /// While waiting to be added.
    public func cancelJoining() {
        let id = joining?.id
        Task { if let id { try? await server.decline(id) }; forget() }
    }

    private func checkJoin() async throws {
        guard var mine = joining, let account else { return }
        let join = try await server.joins().first { $0.id == mine.id }
        guard joining?.id == mine.id else { return }
        if join?.declined == true { throw AccountError.declined }
        if let answer = join?.answer, mine.head == nil {
            // Refused with 409 when it already got there but we never heard.
            do { try await server.reveal(mine.id, .init(nonce: mine.nonce, device: record)) } catch let refusal as AccountServer.Refusal where refusal.status == 409 {}
            guard joining?.id == mine.id else { return }
            mine.head = answer.head
            joining?.head = answer.head
            let code = try JoinCode.digits(account: account, commitment: mine.commit, answer: answer.nonce, head: answer.head, nonce: mine.nonce, record: record)
            phase = .waiting(code: code)
        }
        let isLate = mine.started.timeIntervalSinceNow < -600
        guard joining?.agreed == true, let head = joining?.head else { if isLate { throw AccountError.expired }; return }
        let entries: [AccountEntry]
        do { entries = try await server.entries(after: -1) }
        // Not approved yet: the server shows the list only to devices that are on it.
        catch let refusal as AccountServer.Refusal where refusal.status == 403 { if isLate { throw AccountError.expired }; return }
        guard joining?.id == mine.id else { return }
        let log = try AccountLog(account: account, entries: entries)
        guard log.devices.contains(where: { $0.id == id }) else { throw AccountError.untrustedList }
        guard log.continues(from: head, adding: record) else { throw AccountError.untrustedList }
        joining = nil
        try adopt(log)
    }

    // MARK: Another device is new

    /// The person here wants to see the request. Only now does this device commit to an answer.
    public func look(at id: String) async {
        guard let asked = request, asked.id == id, asked.code == nil, let log else { return }
        // Known here before it is sent: the other device may answer before this call returns.
        if asked.nonce.isEmpty { request?.nonce = .random(32); request?.head = log.head }
        guard let mine = request else { return }
        do {
            try await authorized { try await server.answer(id, .init(nonce: mine.nonce, head: mine.head)) }
        } catch let refusal as AccountServer.Refusal where refusal.status == 409 {
            // Another device is already on it, or our own answer did arrive. The next look at the list tells.
        } catch { problem = Self.text(error) }
        await sync()
    }

    /// The person here says both codes match.
    public func approve() async {
        guard let request, request.code != nil else { return }
        do {
            try await change(.add, device: request.record, reason: "add \(request.name ?? "a device") to your account")
            dismissed.insert(request.id)
            if self.request?.id == request.id { self.request = nil }
        } catch { if !Self.isCancel(error) { problem = Self.text(error) } }
    }

    public func decline() {
        guard let request else { return }
        dismissed.insert(request.id)
        self.request = nil
        Task { try? await server.decline(request.id) }
    }

    private func checkRequests() async throws {
        guard let account, phase == .active else { return }
        let era = era, joins = try await server.joins()
        guard era == self.era else { return }
        if var current = request {
            guard let join = joins.first(where: { $0.id == current.id }), join.declined != true else { request = nil; return }
            if let answer = join.answer, current.nonce != answer.nonce { request = nil; return }
            if let reveal = join.reveal, !current.nonce.isEmpty, current.code == nil {
                guard JoinCode.commitment(nonce: reveal.nonce, record: reveal.device) == current.commit, let device = try? DeviceRecord.read(reveal.device) else { decline(); return }
                current.record = reveal.device
                current.name = device.name.asDeviceName
                current.code = try JoinCode.digits(account: account, commitment: current.commit, answer: current.nonce, head: current.head, nonce: reveal.nonce, record: reveal.device)
                request = current
            }
        } else if let join = joins.first(where: { $0.answer == nil && $0.declined != true && !dismissed.contains($0.id) }) {
            request = Request(id: join.id, platform: join.platform ?? "", commit: join.commit)
        }
    }

    // MARK: Managing

    public func remove(_ device: Device) async {
        if device.isThis { await signOut(); return }
        await manage { try await self.change(.remove, deviceID: device.id, reason: "remove \(device.name) from your account") }
    }

    public func newRecoveryCode() async {
        let code = RecoveryCode()
        if await manage({ try await self.change(.recovery, recoveryKey: code.key.publicKey, reason: "make a new recovery code") }) { recoveryCode = code }
    }
    public func recoveryCodeSaved() { recoveryCode = nil }

    public var isOnlyDevice: Bool { log?.devices.count == 1 }

    /// Takes this device off the account. The last device deletes the account instead, because nothing could open it again.
    public func signOut() async {
        guard let log else { forget(); return }
        if log.devices.count == 1 { await deleteAccount(); return }
        do {
            _ = try await send(.remove, deviceID: id, signedBy: deviceKey, reason: "")
            forget()
            problem = nil
        } catch AccountError.notOnAccount { forget()
        } catch { problem = Self.text(error) }
    }

    public func deleteAccount() async {
        guard let account, let id = Data(hex: account) else { return }
        do {
            let nonce = try await server.challenge()
            let signature = try await viewerKey.sign(server.message("tiptop delete v1", nonce, id), reason: "delete your account")
            try await authorized { try await server.deleteAccount(nonce: nonce, signature: signature) }
            forget()
        } catch { if !Self.isCancel(error) { problem = Self.text(error) } }
    }

    @discardableResult
    private func manage(_ work: () async throws -> Void) async -> Bool {
        problem = nil
        do { try await work(); return true } catch { if !Self.isCancel(error) { problem = Self.text(error) }; return false }
    }

    private func change(_ action: AccountLog.Action, device: Data? = nil, deviceID: String? = nil, recoveryKey: Data? = nil, reason: String) async throws {
        try adopt(await send(action, device: device, deviceID: deviceID, recoveryKey: recoveryKey, signedBy: viewerKey, reason: reason))
    }

    /// Signs one change and sends it. If another device was quicker, signs once more on top of its change. Returns the new list.
    private func send(_ action: AccountLog.Action, device: Data? = nil, deviceID: String? = nil, recoveryKey: Data? = nil, signedBy key: any SigningKey, reason: String) async throws -> AccountLog {
        let era = era
        var tries = 0
        while true {
            try await fetchEntries()
            guard var log, era == self.era else { throw AccountError.notOnAccount }
            let entry = try await log.entry(action, device: device, deviceID: deviceID, recoveryKey: recoveryKey, signedBy: key, reason: reason)
            try log.append(entry)
            do {
                try await authorized { try await server.post(entry) }
                guard era == self.era else { throw CancellationError() }
                return log
            } catch let refusal as AccountServer.Refusal where refusal.status == 409 && tries < 2 { tries += 1 }
        }
    }

    // MARK: Relay

    /// Reaches a device that isn't on this network.
    public func relay(to device: String) async throws -> RelayStream {
        if !server.tokenIsFresh { try await renew() }
        return RelayStream(server.socket("relay?to=\(device)"))
    }

    // MARK: Staying up to date

    private func connect() {
        guard connection == nil else { return }
        connection = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    guard let self else { return }
                    try await renewAndCheckStanding()
                    let socket = server.socket("live")
                    live = socket
                    socket.resume()
                    sayHosting()
                    // Beside the reading, never before it: the system only sees the answer to a ping while something reads.
                    let greeting = Task {
                        try await self.answer(from: socket)
                        guard self.live === socket else { return }
                        self.isConnected = true
                        self.retryDelay = 1
                        await self.sync()
                    }
                    defer { greeting.cancel() }
                    try await listen(to: socket)
                } catch AccountError.notOnAccount where !Task.isCancelled { self?.fail(AccountError.notOnAccount); return
                } catch {}
                guard let self, !Task.isCancelled else { return }
                isConnected = false
                live = nil
                // Spread out, so a restarted server isn't hit by everyone at once.
                try? await Task.sleep(for: .seconds(retryDelay * .random(in: 0.7...1.3)))
                retryDelay = min(retryDelay * 2, 60)
            }
        }
    }

    private func disconnect() {
        connection?.cancel()
        connection = nil
        live?.cancel(with: .goingAway, reason: nil)
        live = nil
        isConnected = false
    }

    /// Closes the connection when it stays silent for 10 seconds.
    private func answer(from socket: URLSessionWebSocketTask) async throws {
        let limit = Task { do { try await Task.sleep(for: .seconds(10)) } catch { return }; socket.cancel(with: .goingAway, reason: nil) }
        defer { limit.cancel() }
        try await ping(socket)
    }

    private func ping(_ socket: URLSessionWebSocketTask) async throws {
        // A stream, not a continuation: when a connection breaks, the system may answer one ping twice, or never.
        let (answers, feed) = AsyncThrowingStream.makeStream(of: Never.self)
        socket.sendPing { error in feed.finish(throwing: error) }
        for try await _ in answers {}
        try Task.checkCancellation()
    }

    private func listen(to socket: URLSessionWebSocketTask) async throws {
        // A sleeping Mac or a changed network leaves a dead connection behind; a ping finds out.
        let pulse = Task { [weak self] in
            while !Task.isCancelled {
                try await Task.sleep(for: .seconds(25))
                try await self?.answer(from: socket)
            }
        }
        // Hints can get lost, and while someone waits for a code every second counts.
        let backup = Task { [weak self] in
            for tick in 1... {
                try await Task.sleep(for: .seconds(2))
                guard let self else { return }
                if isBehind || joining != nil || request != nil || tick % 30 == 0 { await sync() }
            }
        }
        defer { pulse.cancel(); backup.cancel() }
        while !Task.isCancelled {
            guard case .string(let text) = try await socket.receive(), let hint: AccountServer.Hint = try? Data(text.utf8).decoded() else { continue }
            if let call = hint.call, hosting, call.count <= 64, call.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) {
                called?(RelayStream(server.socket("relay?call=\(call)")))
            }
            // Not awaited, so this keeps reading.
            if hint.changed != nil { Task { await sync() } }
        }
    }

    private func sayHosting() {
        struct Status: Encodable { var hosting: Bool }
        guard let live, let text = try? JSONEncoder().encode(Status(hosting: hosting)) else { return }
        live.send(.string(String(decoding: text, as: UTF8.self))) { _ in }
    }

    /// One at a time; asking while it runs makes it go round once more.
    private func sync() async {
        guard !isSyncing else { syncAgain = true; return }
        isSyncing = true
        isBehind = true
        defer { isSyncing = false }
        repeat {
            syncAgain = false
            let era = era
            do {
                switch phase {
                case .waiting: try await checkJoin()
                case .active:
                    try await fetchEntries()
                    let now = try await server.devices()
                    guard era == self.era else { continue }
                    presence = now
                    lastChecked = .now
                    showDevices()
                    try await checkRequests()
                default: break
                }
                isBehind = false
            } catch let refusal as AccountServer.Refusal where refusal.status == 401 { _ = try? await renew()
            } catch AccountError.offline, AccountError.busy {   // the next round will do
            } catch is AccountServer.Refusal {
            } catch is CancellationError {
            } catch { if era == self.era { fail(error) } }
        } while syncAgain
    }

    private func fetchEntries() async throws {
        guard var log else { return }
        let new = try await authorized { try await server.entries(after: log.entries.count - 1) }
        guard !new.isEmpty, self.log == log else { return }
        // Checked one by one. What was already verified is never replaced.
        for entry in new { try log.append(entry) }
        guard log.devices.contains(where: { $0.id == id }) else { throw AccountError.notOnAccount }
        try adopt(log)
    }

    /// Runs a call again once with a fresh token.
    private func authorized<T>(_ call: () async throws -> T) async throws -> T {
        do { return try await call() } catch let refusal as AccountServer.Refusal where refusal.status == 401 {
            try await renew()
            return try await call()
        }
    }

    @discardableResult
    private func renew() async throws -> AccountServer.Standing {
        let era = era, nonce = try await server.challenge()
        let reply = try await server.renew(device: id, nonce: nonce, signature: deviceKey.sign(server.message("tiptop token v1", nonce), reason: ""))
        guard era == self.era else { throw CancellationError() }
        server.use(reply.token)
        return reply.state
    }

    private func renewAndCheckStanding() async throws {
        do {
            let standing = try await renew()
            if phase == .active, standing != .active { throw AccountError.notOnAccount }
        } catch let refusal as AccountServer.Refusal where refusal.status == 401 || refusal.status == 404 { throw AccountError.notOnAccount }
    }

    // MARK: State

    private func adopt(_ log: AccountLog) throws {
        try JSONEncoder().encode(Saved(server: server.url, account: log.account, entries: log.entries, person: person)).writePrivately(to: file)
        self.log = log
        account = log.account
        phase = .active
        problem = nil
        publish()
        connect()
    }

    private func publish() {
        showDevices()
        trust?(log?.devices.filter { $0.id != id } ?? [])
    }

    private func showDevices() {
        devices = (log?.devices ?? []).map { device in
            let now = presence.first { $0.id == device.id }
            return Device(id: device.id, name: device.name.asDeviceName, platform: device.platform, look: device.look, isThis: device.id == id,
                          isOnline: device.id == id ? isConnected : isConnected && now?.online == true, isHosting: device.id == id ? hosting : now?.hosting == true,
                          lastSeen: now?.lastSeen.map { Date(timeIntervalSince1970: Double($0) / 1000) })
        }
    }

    private func forget() {
        era += 1
        disconnect()
        server.use(nil)
        try? FileManager.default.removeItem(at: file)
        log = nil; account = nil; person = nil; joining = nil; request = nil; presence = []; dismissed = []; recoveryCode = nil; lastChecked = nil
        phase = .signedOut
        publish()
    }

    private func fail(_ error: Error) {
        let text = Self.isCancel(error) ? nil : Self.text(error)
        switch error {
        case AccountError.notOnAccount: forget()
        case AccountError.untrustedList where log != nil, AccountError.needsUpdate where log != nil: break   // keep the last good list
        default: if phase != .active { let id = joining?.id; forget(); if let id { Task { try? await server.decline(id) } } }
        }
        problem = text
    }

    private static func isCancel(_ error: Error) -> Bool {
        if case IdentityError.cancelled = error { return true }
        return error is CancellationError
    }
    private static func text(_ error: Error) -> String {
        if let refusal = error as? AccountServer.Refusal { return (refusal.status == 401 ? AccountError.signInFailed : .server(refusal.code)).localizedDescription }
        return error.localizedDescription
    }

    /// The email in the ID token, to show who is signed in. For the eye only; the server decides who it is.
    private static func person(in idToken: String) -> String? {
        struct Claims: Decodable { var email: String?; var sub: String? }
        if let claims: Claims = try? Data(idToken.utf8).decoded() { return claims.email ?? claims.sub }
        let parts = idToken.split(separator: ".")
        guard parts.count == 3 else { return nil }
        var payload = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        return Data(base64Encoded: payload).flatMap { try? $0.decoded(as: Claims.self) }?.email
    }
}

#if DEBUG
/// For the apps' demo modes: every account screen, without a server.
public extension AccountService {
    enum Scene: String, CaseIterable { case signin, waiting, code, request, approve, recovery, devices }

    static func pretend(_ scene: Scene, viewerKey: any SigningKey, deviceKey: any SigningKey, name: String, platform: DeviceRecord.Platform) throws -> AccountService {
        let service = try AccountService(server: URL(string: "http://127.0.0.1:9")!, file: .temporaryDirectory.appending(path: "tiptop-demo-\(UUID().uuidString)/account.json"),
                                         viewerKey: viewerKey, deviceKey: deviceKey, name: name, platform: platform, look: nil)!
        service.show(scene, name: name, platform: platform)
        return service
    }

    func show(_ scene: Scene, name: String, platform: DeviceRecord.Platform) {
        person = "you@example.com"
        devices = [.init(id: "this", name: name, platform: platform, look: nil, isThis: true, isOnline: true, isHosting: false, lastSeen: nil),
                   .init(id: "air", name: "MacBook Air", platform: .mac, look: "laptop-slim", isThis: false, isOnline: true, isHosting: true, lastSeen: .now),
                   .init(id: "phone", name: "iPhone", platform: .ios, look: nil, isThis: false, isOnline: false, isHosting: false, lastSeen: .now - 7200)]
        isConnected = true
        request = nil
        recoveryCode = nil
        switch scene {
        case .signin: phase = .signedOut; devices = []; person = nil
        case .waiting: phase = .waiting(code: nil)
        case .code: phase = .waiting(code: "402917")
        case .request: phase = .active; request = Request(id: "demo", platform: "ios")
        case .approve: phase = .active; request = Request(id: "demo", platform: "ios", name: "New iPhone", code: "402917")
        case .recovery: phase = .active; recoveryCode = RecoveryCode()
        case .devices: phase = .active
        }
    }
}
#endif
