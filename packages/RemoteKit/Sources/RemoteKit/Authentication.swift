import Foundation

public enum AuthError: LocalizedError {
    case hostNotGenuine, hostChanged, alreadyKnown, otherHost, codeRejected, pinDiffers, denied(DenialReason), timedOut
    /// Not a failure: someone fetched the wallpaper, and that is all they can get from this connection.
    case wasVisit

    /// The same words wherever it is shown. The log takes `forLog`.
    public var errorDescription: String? { OpeningProblem(self).words }
}

/// What each signature means. Distinct labels stop a signature made for one purpose passing as another.
enum Proof {
    static func host(_ channel: SecureChannel) -> Data { Data("tiptop host v1".utf8) + channel.transcript }
    static func unlock(_ channel: SecureChannel, host: Data) -> Data { Data("tiptop unlock v1".utf8) + channel.transcript + host }
    static func pair(_ channel: SecureChannel, host: Data) -> Data { Data("tiptop pair v1".utf8) + channel.transcript + host }
    static func pinRequest(_ channel: SecureChannel, host: Data) -> Data { Data("tiptop pin request v1".utf8) + channel.transcript + host }
    static func pin(_ channel: SecureChannel, host: Data) -> Data { Data("tiptop pin v1".utf8) + channel.transcript + host }
    /// The biometric's yes to one new PIN, by the viewer key.
    static func pinChange(signer: Data, changeKey: Data, started: Date) -> Data { Data("tiptop pin change v1".utf8) + signer + changeKey + bytes(started) }
    /// The new PIN's record, by the key for that change. Every part has a fixed length: see `PINRecord.isGenuine`.
    static func pinRecord(_ record: PINRecord) -> Data {
        Data("tiptop pin record v1".utf8) + record.signer + record.changeKey + bytes(record.started) + record.salt
            + bytes(UInt64(bitPattern: Int64(record.rounds))) + record.publicKey + bytes(record.changed)
    }
    /// Seconds since 2001, as in JSON.
    private static func bytes(_ date: Date) -> Data { bytes(date.timeIntervalSinceReferenceDate.bitPattern) }
    private static func bytes(_ number: UInt64) -> Data { withUnsafeBytes(of: number.bigEndian) { Data($0) } }
    static func wallpaper(_ transcript: Data, host: Data) -> Data { Data("tiptop wallpaper v1".utf8) + transcript + host }
}

private enum PairingStep: Sendable {
    case answered(Bool?)
    case message((type: MessageType, payload: Data))
    case tooLate
}

/// Runs on the computer being opened. Returning a peer is the ONLY path to a session.
public struct HostAuthenticator: Sendable {
    public struct PairingPrompt: Sendable { public let deviceName: String; public let code: String }

    let key: any SigningKey
    /// The one with which this computer opens others. Only its public half is used, to know a PIN that was set here.
    let viewerKey: (any SigningKey)?
    let name: String
    let look: String?
    /// So that others can draw it with the right bar.
    let system: HostSystem?
    let devices: PeerStore
    let pin: PINStore
    let timeout: Duration
    /// For what the other side answers by itself. People have the whole `timeout`.
    let patience: Duration
    /// Returns nil when pairing isn't open. Must return promptly if its task is cancelled.
    let approve: @Sendable (PairingPrompt) async -> Bool?
    let visits: WallpaperVisits?
    /// Called once a visit has shown that it comes from a device on the list. False ends it.
    let visitMayGoOn: @Sendable () async -> Bool
    /// Called when a device on the list has asked for the PIN, and its owner is typing now.
    let isTypingPIN: @Sendable (_ device: Data) async -> Void

    public init(key: any SigningKey, viewerKey: (any SigningKey)? = nil, name: String, look: String? = nil, system: HostSystem? = HostSystem.here, devices: PeerStore, pin: PINStore, timeout: Duration = .seconds(120), patience: Duration = .seconds(15),
                visits: WallpaperVisits? = nil, visitMayGoOn: @escaping @Sendable () async -> Bool = { true },
                isTypingPIN: @escaping @Sendable (Data) async -> Void = { _ in },
                approve: @escaping @Sendable (PairingPrompt) async -> Bool?) {
        self.key = key; self.viewerKey = viewerKey; self.name = name; self.look = look; self.system = system; self.devices = devices; self.pin = pin; self.timeout = timeout; self.patience = patience; self.approve = approve
        self.visits = visits; self.visitMayGoOn = visitMayGoOn; self.isTypingPIN = isTypingPIN
    }

    public func authenticate(_ stream: ByteStream) async throws -> (SecureChannel, Peer) {
        let deadline = ContinuousClock.now + timeout
        return try await closing(stream, after: timeout) {
            let channel = try await closing(stream, after: patience) { try await SecureChannel.accept(over: stream) }
            let proof = try await key.sign(Proof.host(channel), reason: "prove this is \(name)")
            try channel.send(.hostAuth, json: HostAuth(name: name, key: key.publicKey, signature: proof, look: look, wallpaper: visits == nil ? nil : true, system: system))

            var asking: Peer?   // someone we know who is typing a PIN
            var watch: UUID?
            defer { if let watch { devices.stopWatching(watch) } }
            while true {
                let type: MessageType, payload: Data
                do { (type, payload) = try await channel.receive() } catch {
                    if let asking, devices.peer(withKey: asking.key) == nil { throw AuthError.denied(.unknownDevice) }
                    throw error
                }
                switch type {
                case .unlock:
                    let unlock: Unlock = try payload.decoded()
                    guard let known = devices.peer(withKey: unlock.key) else { throw try deny(channel, .unknownDevice) }
                    guard isValid(unlock.signature, of: Proof.unlock(channel, host: key.publicKey), by: known.key) else {
                        throw try deny(channel, .badSignature)
                    }
                    try devices.learn(deviceKey: unlock.deviceKey, for: known.key)
                    return try accept(channel, known, theirs: unlock.pin)
                case .pairRequest where asking == nil:
                    let (peer, theirs) = try await pair(channel, payload.decoded(), deadline)
                    return try accept(channel, peer, theirs: theirs)
                case .pinRequest where asking == nil:
                    let known = try allowPIN(channel, payload.decoded())
                    asking = known
                    // Its owner removes it while somebody types.
                    watch = devices.watch(known.key) { _ = try? deny(channel, .unknownDevice); stream.close() }
                    await isTypingPIN(known.key)
                case .wallpaperRequest where asking == nil:
                    guard let visits else { throw ChannelError.unexpected(type) }
                    // Finished in there. It has no way back to a session.
                    try await closing(stream, after: visits.longest) {
                        try await visits.serve(channel, stream, payload, key: key.publicKey, devices: devices, mayGoOn: visitMayGoOn)
                    }
                    throw AuthError.wasVisit
                case .pinProof:
                    guard let asking else { throw ChannelError.unexpected(type) }
                    switch try pin.check(payload.decoded(as: PINProof.self).proof, for: Proof.pin(channel, host: key.publicKey)) {
                    case .right:
                        guard devices.peer(withKey: asking.key) != nil else { throw try deny(channel, .unknownDevice) }
                        channel.allowLargeFrames()
                        try channel.send(.accepted, json: Accepted())
                        return (channel, asking)
                    case .wrong(let left): try channel.send(.pinWrong, json: PINWrong(left: left))
                    case .locked: throw try deny(channel, .pinLocked)
                    }
                default:
                    throw ChannelError.unexpected(type)
                }
            }
        }
    }

    /// Only after a biometric signature: turns the PIN back on and settles which PIN is newest.
    private func accept(_ channel: SecureChannel, _ peer: Peer, theirs: PINRecord?) throws -> (SecureChannel, Peer) {
        try pin.forgive()
        try pin.adopt(theirs) { devices.vouchesForPIN($0, byHand: peer.key) || $0 == viewerKey?.publicKey }
        channel.allowLargeFrames()
        try channel.send(.accepted, json: Accepted(pin: pin.record))
        return (channel, peer)
    }

    /// A PIN alone is never enough: the request must be signed by a device this one already trusts.
    private func allowPIN(_ channel: SecureChannel, _ request: PINRequest) throws -> Peer {
        guard let known = devices.peer(withKey: request.key) else { throw try deny(channel, .unknownDevice) }
        guard let deviceKey = known.deviceKey, let record = pin.record else { throw try deny(channel, .pinNotSet) }
        guard isValid(request.signature, of: Proof.pinRequest(channel, host: key.publicKey), by: deviceKey) else { throw try deny(channel, .badSignature) }
        guard !pin.isLocked else { throw try deny(channel, .pinLocked) }
        try channel.send(.pinChallenge, json: PINChallenge(salt: record.salt, rounds: record.rounds))
        return known
    }

    private func pair(_ channel: SecureChannel, _ request: PairRequest, _ deadline: ContinuousClock.Instant) async throws -> (Peer, PINRecord?) {
        let deviceName = request.name.asDeviceName
        let prompt = PairingPrompt(deviceName: deviceName, code: channel.code)
        // Both sides must agree, in either order. If one gives up, the other's dialog goes away.
        let confirm: PairConfirm = try await withThrowingTaskGroup(of: PairingStep.self) { group in
            group.addTask { .answered(await approve(prompt)) }
            group.addTask { try await .message(channel.receive()) }
            // Without this the dialog would outlive the connection, and a late "Allow" would still add the device.
            group.addTask { try await Task.sleep(until: deadline); return .tooLate }
            defer { group.cancelAll() }
            var confirm: PairConfirm?
            var allowed = false
            while confirm == nil || !allowed {
                guard let step = try await group.next() else { throw ChannelError.malformed }
                switch step {
                case .answered(nil): throw try deny(channel, .pairingClosed)
                case .answered(false?): throw try deny(channel, .declined)
                case .answered(true?): allowed = true
                case .tooLate: throw AuthError.timedOut
                case .message((.pairConfirm, let payload)): confirm = try payload.decoded()
                case .message((let type, _)): throw ChannelError.unexpected(type)
                }
            }
            return confirm!
        }
        guard ContinuousClock.now < deadline else { throw AuthError.timedOut }
        guard isValid(confirm.signature, of: Proof.pair(channel, host: key.publicKey), by: request.key) else {
            throw try deny(channel, .badSignature)
        }
        return (try devices.trust(key: request.key, name: deviceName, deviceKey: confirm.deviceKey), confirm.pin)
    }

    private func deny(_ channel: SecureChannel, _ reason: DenialReason) throws -> Error {
        try channel.send(.denied, json: Denied(reason: reason))
        return AuthError.denied(reason)
    }
}

/// Lets the screen offer "Use PIN instead" while the system's biometric prompt is up.
public final class BiometricPrompt: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<Data, Error>?
    public init() {}
    public func dismiss() { lock.withLock { task }?.cancel() }

    fileprivate func sign(_ message: Data, with key: any SigningKey, reason: String) async throws -> Data {
        let task = Task { try await key.sign(message, reason: reason) }
        lock.withLock { self.task = task }
        defer { lock.withLock { self.task = nil } }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }
}

public enum PINQuestion: Sendable, Equatable {
    case first
    case wrong(left: Int)
}
public enum PINAnswer: Sendable { case pin(String), biometric, cancel }

/// What the person pressed. It is settled then, and only that opens.
public enum Picked: Sendable {
    /// One on the list, by its key and the name it had there. It is never paired.
    case known(Data, name: String)
    /// One that isn't, by the id it announced. It is never opened without pairing.
    case new(id: String)
}

/// Runs on the device in your hands.
public struct ViewerAuthenticator: Sendable {
    let key: any SigningKey
    let deviceKey: any SigningKey
    let name: String
    let hosts: PeerStore
    let accountKeys: AccountKeys
    let pin: PINStore
    let prompt: BiometricPrompt
    /// Asked only after the biometric prompt went away without a yes. Must return promptly if its task is cancelled.
    let askPIN: @Sendable (_ hostName: String, PINQuestion) async -> PINAnswer
    /// True right before the system asks for the person, and false as soon as that is over, whatever came of it.
    let asks: @Sendable (Bool) async -> Void
    let timeout: Duration
    /// For what the other side answers by itself. People have the whole `timeout`.
    let patience: Duration
    /// Shows the code and returns whether the user says it matches the other screen. Must return promptly if its task is cancelled.
    let confirmCode: @Sendable (_ hostName: String, _ code: String) async -> Bool
    /// Hears of every opening, because afterwards that computer is asked for its wallpaper again. Without a default, so that nobody
    /// forgets it. Nil where no wallpapers are kept.
    let wallpapers: WallpaperStore?

    /// `key` must need a person for every signature. `deviceKey` signs without asking and only proves which device this is.
    public init(key: any SigningKey, deviceKey: any SigningKey, name: String, hosts: PeerStore, accountKeys: AccountKeys = .init(), pin: PINStore, prompt: BiometricPrompt = .init(), wallpapers: WallpaperStore?,
                timeout: Duration = .seconds(120), patience: Duration = .seconds(15), asks: @escaping @Sendable (Bool) async -> Void = { _ in }, askPIN: @escaping @Sendable (String, PINQuestion) async -> PINAnswer,
                confirmCode: @escaping @Sendable (String, String) async -> Bool) {
        self.key = key; self.deviceKey = deviceKey; self.name = name; self.hosts = hosts; self.accountKeys = accountKeys; self.pin = pin; self.prompt = prompt
        self.askPIN = askPIN; self.asks = asks; self.timeout = timeout; self.patience = patience; self.confirmCode = confirmCode; self.wallpapers = wallpapers
    }

    /// Finds the computer that was `picked`, and asks nobody. Closes every connection that isn't used.
    public func reach(_ picked: Picked, by ways: Ways) async throws -> ProvedHost {
        try await ways.prove(picked, hosts: hosts, patience: patience)
    }

    /// For a connection that is there already.
    func authenticate(_ stream: any ByteStream, picked: Picked) async throws -> (SecureChannel, Peer) {
        try await authenticate(ProvedHost.hear(stream, picked, hosts: hosts, limit: patience))
    }

    /// Asks the person, for exactly this connection. Whatever comes of it is final.
    public func authenticate(_ proved: ProvedHost) async throws -> (SecureChannel, Peer) {
        let stream = proved.stream, channel = proved.channel, host = proved.host
        return try await closing(stream, after: timeout) {
            // Called off in between, so nothing is asked.
            try Task.checkCancellation()
            let known = hosts.peer(withKey: host.key)
            switch proved.picked {
            case .known(_, let name):
                // It was removed since.
                guard let known else { throw AuthError.hostChanged }
                // Its first picture may arrive before we get to read that it said yes.
                stream.allowLargeFrames()
                // By the name it was picked under, whatever it calls itself.
                try await unlock(channel, stream, known, name)
                // People take their time, and it may have been removed meanwhile.
                try checkTrust(known)
                channel.allowLargeFrames()
                wallpapers?.opened(known.id, offersWallpaper: host.wallpaper == true)
                return (channel, known)
            case .new:
                guard known == nil else { throw AuthError.alreadyKnown }
                let hostName = host.name.asDeviceName
                try channel.send(.pairRequest, json: PairRequest(name: name, key: key.publicKey))
                let theirs = try await withThrowingTaskGroup(of: PairingStep.self) { group in
                    var confirmed = false, theirs: PINRecord?
                    group.addTask { .answered(await confirmCode(hostName, channel.code)) }
                    group.addTask { try await .message(channel.receive()) }
                    for try await step in group {
                        switch step {
                        case .answered(true?):
                            let signature = try await asking { try await key.sign(Proof.pair(channel, host: host.key), reason: "pair with \(hostName)") }
                            try channel.send(.pairConfirm, json: PairConfirm(signature: signature, deviceKey: deviceKey.publicKey, pin: pin.record))
                            confirmed = true
                        case .answered: throw AuthError.codeRejected
                        case .message(let message):
                            theirs = try checkAccepted(message)
                            // Nobody may be accepted before the person here has compared the codes.
                            guard confirmed else { throw ChannelError.unexpected(message.type) }
                        case .tooLate: break
                        }
                    }
                    return theirs
                }
                try adoptPIN(theirs)
                channel.allowLargeFrames()
                let peer = try hosts.trust(key: host.key, name: hostName, look: host.look.map { String($0.prefix(24)) }, system: host.system)
                wallpapers?.opened(peer.id, offersWallpaper: host.wallpaper == true)
                return (channel, peer)
            }
        }
    }

    /// What a computer that was paired by hand signed never counts here.
    private func adoptPIN(_ theirs: PINRecord?) throws { try pin.adopt(theirs) { accountKeys.contains($0) || $0 == key.publicKey } }

    private func checkTrust(_ host: Peer) throws { if hosts.peer(withKey: host.key) == nil { throw AuthError.hostChanged } }

    private func asking(_ question: () async throws -> Data) async throws -> Data {
        await asks(true)
        do {
            let signature = try await question()
            await asks(false)
            return signature
        } catch {
            await asks(false)
            throw error
        }
    }

    /// Biometric first, straight away. The PIN is offered only when that prompt is dismissed.
    private func unlock(_ channel: SecureChannel, _ stream: ByteStream, _ host: Peer, _ hostName: String) async throws {
        var record: PINRecord?
        var question = PINQuestion.first
        var tryBiometric = true
        while true {
            if tryBiometric {
                tryBiometric = false
                do {
                    let signature = try await asking { try await prompt.sign(Proof.unlock(channel, host: host.key), with: key, reason: "open \(hostName)") }
                    try checkTrust(host)
                    try channel.send(.unlock, json: Unlock(key: key.publicKey, signature: signature, deviceKey: deviceKey.publicKey, pin: pin.record))
                    let theirs = try checkAccepted(await answer(channel, stream))
                    try checkTrust(host)
                    return try adoptPIN(theirs)
                } catch IdentityError.cancelled { try Task.checkCancellation() }
            }
            // No PIN to fall back on: dismissing the prompt simply means no.
            guard pin.isSet else { throw IdentityError.cancelled }
            if record == nil {
                // Settled before asking, so nobody types a PIN that can't work.
                let signature = try await deviceKey.sign(Proof.pinRequest(channel, host: host.key), reason: "")
                try channel.send(.pinRequest, json: PINRequest(key: key.publicKey, signature: signature))
                let message = try await answer(channel, stream)
                guard message.type == .pinChallenge else { _ = try checkAccepted(message); throw ChannelError.unexpected(message.type) }
                let challenge: PINChallenge = try message.payload.decoded()
                // A proof only goes to a computer that already holds this same PIN's record, so it teaches it nothing new.
                guard let own = pin.record, own.salt == challenge.salt, own.rounds == challenge.rounds else { throw AuthError.pinDiffers }
                record = own
            }
            let typed: String
            switch await askPIN(hostName, question) {
            case .cancel: throw IdentityError.cancelled
            case .biometric: tryBiometric = true; continue
            case .pin(let pin): typed = pin
            }
            try channel.send(.pinProof, json: PINProof(proof: record!.proof(typed, for: Proof.pin(channel, host: host.key))))
            let message = try await answer(channel, stream)
            // A PIN that came along with a PIN open is ignored.
            guard message.type == .pinWrong else { _ = try checkAccepted(message); return }
            question = .wrong(left: try message.payload.decoded(as: PINWrong.self).left)
        }
    }

    /// For what the other computer answers by itself. The person's fingerprint and PIN, and the owner there who compares a code, have the whole time.
    private func answer(_ channel: SecureChannel, _ stream: ByteStream) async throws -> (type: MessageType, payload: Data) {
        try await closing(stream, after: patience) { try await channel.receive() }
    }

    /// The PIN record the host sent along, if any. Adopt it only after a biometric signature.
    private func checkAccepted(_ message: (type: MessageType, payload: Data)) throws -> PINRecord? {
        switch message.type {
        case .accepted: return try message.payload.decoded(as: Accepted.self).pin
        case .denied: throw AuthError.denied(try message.payload.decoded(as: Denied.self).reason)
        default: throw ChannelError.unexpected(message.type)
        }
    }
}

/// Closes the stream if `work` fails or overruns. Closing is what unblocks a pending receive.
func closing<T: Sendable>(_ stream: ByteStream, after timeout: Duration, _ work: () async throws -> T) async throws -> T {
    let race = Race()
    let timer = Task {
        try await Task.sleep(for: timeout)
        // Not when the work was done a moment earlier: then the stream goes on.
        if race.isWon(by: .timer) { stream.close() }
    }
    defer { timer.cancel() }
    do {
        // Also when the person calls it off while the other side is silent.
        let result = try await withTaskCancellationHandler { try await work() } onCancel: { stream.close() }
        guard race.isWon(by: .work) else { throw AuthError.timedOut }
        return result
    } catch {
        stream.close()
        throw race.isWon(by: .work) ? error : AuthError.timedOut
    }
}

/// The first one wins, and whoever asks later hears who it was.
private final class Race: @unchecked Sendable {
    enum Runner { case work, timer }
    private let lock = NSLock()
    private var winner: Runner?
    func isWon(by runner: Runner) -> Bool {
        lock.withLock {
            if winner == nil { winner = runner }
            return winner == runner
        }
    }
}

extension String {
    /// Names come from the other side: keep them short, on one line and free of control characters.
    public var asDeviceName: String {
        let clean = String(String.UnicodeScalarView(unicodeScalars.map { $0 == "\u{2028}" || $0 == "\u{2029}" ? " " : $0 }.filter { !CharacterSet.controlCharacters.contains($0) && !$0.properties.isBidiControl }.prefix(48)))
            .trimmingCharacters(in: .whitespaces)
        return clean.isEmpty ? "Unnamed device" : clean
    }
}
