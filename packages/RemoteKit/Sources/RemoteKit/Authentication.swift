import Foundation

public enum AuthError: LocalizedError {
    case hostNotGenuine, hostChanged, codeRejected, denied(DenialReason), timedOut

    public var errorDescription: String? {
        switch self {
        case .hostNotGenuine: "That device couldn't prove who it is, so it was not opened."
        case .hostChanged: "This isn't the device you paired with, so it was not opened. If you reinstalled RemoteDesk there, remove it here and pair again."
        case .codeRejected: "Pairing cancelled."
        case .denied(.unknownDevice): "That device no longer trusts this one. Remove it here and pair again."
        case .denied(.pairingClosed): "On the other device, click Add a Device first, then try again."
        case .denied(.declined): "The other device declined."
        case .denied(.badSignature): "The other device rejected this one's key."
        case .timedOut: "Took too long, so the connection was closed."
        }
    }
}

/// What each signature means. Distinct labels stop a signature made for one purpose passing as another.
enum Proof {
    static func host(_ channel: SecureChannel) -> Data { Data("remotedesk host v1".utf8) + channel.transcript }
    static func unlock(_ channel: SecureChannel, host: Data) -> Data { Data("remotedesk unlock v1".utf8) + channel.transcript + host }
    static func pair(_ channel: SecureChannel, host: Data) -> Data { Data("remotedesk pair v1".utf8) + channel.transcript + host }
}

private enum PairingStep: Sendable {
    case answered(Bool?)
    case message((type: MessageType, payload: Data))
}

/// Runs on the computer being opened. Returning a peer is the ONLY path to a session.
public struct HostAuthenticator: Sendable {
    public struct PairingPrompt: Sendable { public let deviceName: String; public let code: String }

    let key: any SigningKey
    let name: String
    let devices: PeerStore
    let timeout: Duration
    /// Returns nil when pairing isn't open. Must return promptly if its task is cancelled.
    let approve: @Sendable (PairingPrompt) async -> Bool?

    public init(key: any SigningKey, name: String, devices: PeerStore, timeout: Duration = .seconds(90),
                approve: @escaping @Sendable (PairingPrompt) async -> Bool?) {
        self.key = key; self.name = name; self.devices = devices; self.timeout = timeout; self.approve = approve
    }

    public func authenticate(_ stream: ByteStream) async throws -> (SecureChannel, Peer) {
        try await closing(stream, after: timeout) {
            let channel = try await SecureChannel.accept(over: stream)
            let proof = try await key.sign(Proof.host(channel), reason: "prove this is \(name)")
            try channel.send(.hostAuth, json: HostAuth(name: name, key: key.publicKey, signature: proof))

            let peer: Peer
            let (type, payload) = try await channel.receive()
            switch type {
            case .unlock:
                let unlock: Unlock = try payload.decoded()
                guard let known = devices.peer(withKey: unlock.key) else { throw try deny(channel, .unknownDevice) }
                guard isValid(unlock.signature, of: Proof.unlock(channel, host: key.publicKey), by: known.key) else {
                    throw try deny(channel, .badSignature)
                }
                peer = known
            case .pairRequest:
                peer = try await pair(channel, payload.decoded())
            default:
                throw ChannelError.unexpected(type)
            }
            channel.allowLargeFrames()
            try channel.send(.accepted)
            return (channel, peer)
        }
    }

    private func pair(_ channel: SecureChannel, _ request: PairRequest) async throws -> Peer {
        let deviceName = request.name.asDeviceName
        let prompt = PairingPrompt(deviceName: deviceName, code: channel.code)
        // Both sides must agree, in either order. If one gives up, the other's dialog goes away.
        let confirm: PairConfirm = try await withThrowingTaskGroup(of: PairingStep.self) { group in
            group.addTask { .answered(await approve(prompt)) }
            group.addTask { try await .message(channel.receive()) }
            var confirm: PairConfirm?
            for try await step in group {
                switch step {
                case .answered(nil): throw try deny(channel, .pairingClosed)
                case .answered(false?): throw try deny(channel, .declined)
                case .answered(true?): break
                case .message((.pairConfirm, let payload)): confirm = try payload.decoded()
                case .message((let type, _)): throw ChannelError.unexpected(type)
                }
            }
            return confirm!
        }
        guard isValid(confirm.signature, of: Proof.pair(channel, host: key.publicKey), by: request.key) else {
            throw try deny(channel, .badSignature)
        }
        return try devices.trust(key: request.key, name: deviceName)
    }

    private func deny(_ channel: SecureChannel, _ reason: DenialReason) throws -> Error {
        try channel.send(.denied, json: Denied(reason: reason))
        return AuthError.denied(reason)
    }
}

/// Runs on the device in your hands.
public struct ViewerAuthenticator: Sendable {
    let key: any SigningKey
    let name: String
    let hosts: PeerStore
    let timeout: Duration
    /// Shows the code and returns whether the user says it matches the other screen. Must return promptly if its task is cancelled.
    let confirmCode: @Sendable (_ hostName: String, _ code: String) async -> Bool

    public init(key: any SigningKey, name: String, hosts: PeerStore, timeout: Duration = .seconds(90),
                confirmCode: @escaping @Sendable (String, String) async -> Bool) {
        self.key = key; self.name = name; self.hosts = hosts; self.timeout = timeout; self.confirmCode = confirmCode
    }

    /// `expected` pins the host: pass the stored key whenever the user picked a device they already paired.
    public func authenticate(_ stream: ByteStream, expected: Data?) async throws -> (SecureChannel, Peer) {
        try await closing(stream, after: timeout) {
            let channel = try await SecureChannel.connect(over: stream)
            let (type, payload) = try await channel.receive()
            guard type == .hostAuth else { throw ChannelError.unexpected(type) }
            let host: HostAuth = try payload.decoded()
            // Settle who the host is before asking for a fingerprint.
            guard isValid(host.signature, of: Proof.host(channel), by: host.key) else { throw AuthError.hostNotGenuine }
            if let expected, expected != host.key { throw AuthError.hostChanged }

            let hostName = host.name.asDeviceName
            let known = hosts.peer(withKey: host.key)
            if known != nil {
                let signature = try await key.sign(Proof.unlock(channel, host: host.key), reason: "open \(hostName)")
                try channel.send(.unlock, json: Unlock(key: key.publicKey, signature: signature))
            } else {
                try channel.send(.pairRequest, json: PairRequest(name: name, key: key.publicKey))
                try await withThrowingTaskGroup(of: PairingStep.self) { group in
                    group.addTask { .answered(await confirmCode(hostName, channel.code)) }
                    group.addTask { try await .message(channel.receive()) }
                    for try await step in group {
                        switch step {
                        case .answered(true?):
                            let signature = try await key.sign(Proof.pair(channel, host: host.key), reason: "pair with \(hostName)")
                            try channel.send(.pairConfirm, json: PairConfirm(signature: signature))
                        case .answered: throw AuthError.codeRejected
                        case .message(let message): try Self.checkAccepted(message)
                        }
                    }
                }
                channel.allowLargeFrames()
                return (channel, try hosts.trust(key: host.key, name: hostName))
            }
            try Self.checkAccepted(await channel.receive())
            channel.allowLargeFrames()
            return (channel, known!)
        }
    }

    private static func checkAccepted(_ message: (type: MessageType, payload: Data)) throws {
        switch message.type {
        case .accepted: return
        case .denied: throw AuthError.denied(try message.payload.decoded(as: Denied.self).reason)
        default: throw ChannelError.unexpected(message.type)
        }
    }
}

/// Closes the stream if `work` fails or overruns. Closing is what unblocks a pending receive.
private func closing<T: Sendable>(_ stream: ByteStream, after timeout: Duration, _ work: () async throws -> T) async throws -> T {
    let expired = Flag()
    let timer = Task {
        try await Task.sleep(for: timeout)
        expired.set()
        stream.close()
    }
    defer { timer.cancel() }
    do {
        let result = try await work()
        if expired.isSet { throw AuthError.timedOut }
        return result
    } catch {
        stream.close()
        throw expired.isSet ? AuthError.timedOut : error
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

extension String {
    /// Names come from the other side: keep them short and free of control characters.
    var asDeviceName: String {
        let clean = String(unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && !$0.properties.isBidiControl }.prefix(48))
            .trimmingCharacters(in: .whitespaces)
        return clean.isEmpty ? "Unnamed device" : clean
    }
}
