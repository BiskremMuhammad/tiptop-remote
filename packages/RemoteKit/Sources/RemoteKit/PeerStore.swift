import CryptoKit
import Foundation

public struct Peer: Codable, Sendable, Identifiable, Equatable {
    public var key: Data
    public var name: String
    public var added: Date
    /// Short public name for a key, advertised on the local network. Never proof of anything.
    public var id: String { Peer.id(of: key) }

    public static func id(of key: Data) -> String {
        SHA256.hash(data: key).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

/// The devices this one trusts, by public key.
public final class PeerStore: @unchecked Sendable {
    private let file: URL
    private let lock = NSLock()
    private var peers: [Peer]

    public init(file: URL) throws {
        self.file = file
        peers = FileManager.default.fileExists(atPath: file.path) ? try Data(contentsOf: file).decoded() : []
    }

    public var all: [Peer] { lock.withLock { peers } }
    public func peer(withKey key: Data) -> Peer? { all.first { $0.key == key } }

    public func trust(key: Data, name: String) throws -> Peer {
        let peer = Peer(key: key, name: name, added: .now)
        try update { $0.removeAll { $0.key == key }; $0.append(peer) }
        return peer
    }

    public func remove(key: Data) throws { try update { $0.removeAll { $0.key == key } } }

    private func update(_ change: (inout [Peer]) -> Void) throws {
        try lock.withLock {
            var next = peers
            change(&next)
            try JSONEncoder().encode(next).writePrivately(to: file)
            peers = next
        }
    }
}
