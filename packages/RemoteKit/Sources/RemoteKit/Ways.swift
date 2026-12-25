import Foundation
import Network

/// A connection whose other end has proved that it is the computer that was picked. The person hasn't been asked anything yet, and whatever
/// they answer counts for this connection only.
public struct ProvedHost: Sendable {
    let stream: any ByteStream, channel: SecureChannel, host: HostAuth, picked: Picked

    /// Asks nobody. Closes the stream if it fails. `limit` is for everything together, `patience` for each answer.
    static func hear(_ stream: any ByteStream, _ picked: Picked, hosts: PeerStore?, limit: Duration? = nil, patience: Duration) async throws -> ProvedHost {
        try await closing(stream, after: limit ?? patience * 2) {
            let channel = try await closing(stream, after: patience) { try await SecureChannel.connect(over: stream) }
            let (type, payload) = try await closing(stream, after: patience) { try await channel.receive() }
            guard type == .hostAuth else { throw ChannelError.unexpected(type) }
            let host: HostAuth = try payload.decoded()
            guard isValid(host.signature, of: Proof.host(channel), by: host.key) else { throw AuthError.hostNotGenuine }
            switch picked {
            case .known(let key, _):
                guard key == host.key else { throw AuthError.hostChanged }
                hosts?.note(system: host.system, of: host.key)
            case .new(let announced):
                // Before the id, so that the person hears this wherever it is true.
                guard hosts?.peer(withKey: host.key) == nil else { throw AuthError.alreadyKnown }
                guard Peer.id(of: host.key) == announced.lowercased() else { throw AuthError.otherHost }
            }
            return ProvedHost(stream: stream, channel: channel, host: host, picked: picked)
        }
    }
}

/// How one computer can be reached: straight over this network when possible, else through the relay.
/// A computer proves itself before the question. Until then the next way may still be taken, afterwards never.
public struct Ways: Sendable {
    /// For the direct way when there is a relay too: connecting and the proof together. The engine has the same number.
    public static let directLimit = Duration.seconds(3)
    /// For connecting when there is no relay.
    static let connecting = Duration.seconds(10)

    /// Gets the time it has for connecting.
    let direct: (@Sendable (Duration) async throws -> any ByteStream)?
    let relay: (@Sendable () async throws -> any ByteStream)?
    let directLimit: Duration

    public init(endpoint: NWEndpoint?, relay: (@Sendable () async throws -> any ByteStream)?) {
        guard let endpoint else { self.init(direct: nil, relay: relay); return }
        self.init(direct: { limit in
            let stream = NetworkStream(NWConnection(to: endpoint, using: NetworkStream.parameters))
            try await stream.start(timeout: limit / .seconds(1))
            return stream
        }, relay: relay)
    }
    init(direct: (@Sendable (Duration) async throws -> any ByteStream)?, relay: (@Sendable () async throws -> any ByteStream)? = nil, directLimit: Duration = Ways.directLimit) {
        self.direct = direct; self.relay = relay; self.directLimit = directLimit
    }

    /// The first connection on which it proved to be the one that was picked. Each way starts from zero.
    func prove(_ picked: Picked, hosts: PeerStore?, patience: Duration) async throws -> ProvedHost {
        guard let direct else {
            guard let relay else { throw StreamError.closed }
            return try await ProvedHost.hear(relay(), picked, hosts: hosts, patience: patience)
        }
        guard let relay else {
            let stream = try await direct(Self.connecting)
            do { return try await ProvedHost.hear(stream, picked, hosts: hosts, patience: patience) } catch {
                try Task.checkCancellation()
                throw Self.reason(error, picked)
            }
        }
        let end = ContinuousClock.now + directLimit
        do {
            let stream = try await direct(directLimit)
            let left = end - .now
            guard left > .zero else { stream.close(); throw AuthError.timedOut }
            return try await ProvedHost.hear(stream, picked, hosts: hosts, limit: left, patience: patience)
        } catch {
            // Called off, so no other way is tried either.
            try Task.checkCancellation()
        }
        return try await ProvedHost.hear(relay(), picked, hosts: hosts, patience: patience)
    }

    /// What the person hears when there is no other way. Of one on the list only that it wasn't confirmed, whatever went wrong.
    private static func reason(_ error: any Error, _ picked: Picked) -> any Error {
        guard case .known = picked else { return error }
        if case ChannelError.wrongVersion = error { return error }
        return AuthError.notConfirmed
    }
}
