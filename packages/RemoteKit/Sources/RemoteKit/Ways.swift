import Foundation
import Network

/// A connection whose other end has proved that it is the computer that was picked. The person hasn't been asked anything yet, and whatever
/// they answer counts for this connection only.
public struct ProvedHost: Sendable {
    let stream: any ByteStream, channel: SecureChannel, host: HostAuth, picked: Picked
    /// Over this network, and not through our server.
    public var isDirect: Bool { !(stream is RelayStream) }

    /// Asks nobody. Closes the stream if it fails. `limit` is for the handshake and the proof together.
    static func hear(_ stream: any ByteStream, _ picked: Picked, hosts: PeerStore?, limit: Duration) async throws -> ProvedHost {
        try await closing(stream, after: limit) {
            let channel = try await SecureChannel.connect(over: stream)
            let (type, payload) = try await channel.receive()
            guard type == .hostAuth else { throw ChannelError.unexpected(type) }
            let host: HostAuth = try payload.decoded()
            guard isValid(host.signature, of: Proof.host(channel), by: host.key) else { throw AuthError.hostNotGenuine }
            switch picked {
            case .known(let key, _):
                guard key == host.key else { throw AuthError.hostNotGenuine }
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
        if let direct {
            guard relay != nil else { return try await Self.last(direct(Self.connecting), picked, hosts, patience) }
            let end = ContinuousClock.now + directLimit
            do {
                let stream = try await direct(directLimit), left = end - .now
                guard left > .zero else { stream.close(); throw AuthError.timedOut }
                return try await ProvedHost.hear(stream, picked, hosts: hosts, limit: left)
            } catch {
                // Called off, so no other way is tried either.
                try Task.checkCancellation()
            }
        }
        guard let relay else { throw StreamError.closed }
        return try await Self.last(relay(), picked, hosts, patience)
    }

    /// There is no other way after this one, so the person hears why. Of one on the list only that it didn't prove who it is, whatever went wrong,
    /// unless the server let nobody through to it.
    private static func last(_ stream: any ByteStream, _ picked: Picked, _ hosts: PeerStore?, _ patience: Duration) async throws -> ProvedHost {
        do { return try await ProvedHost.hear(stream, picked, hosts: hosts, limit: patience) } catch {
            try Task.checkCancellation()
            guard case .known = picked else { throw error }
            if case ChannelError.wrongVersion = error { throw error }
            if case StreamError.unreachable = error { throw error }
            throw AuthError.hostNotGenuine
        }
    }
}
