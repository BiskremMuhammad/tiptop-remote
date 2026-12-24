import CryptoKit
import Foundation

public struct Peer: Codable, Sendable, Identifiable, Equatable {
    public var key: Data
    public var name: String
    public var added: Date
    /// Signs this device's PIN requests. Learned when it paired or last opened with the biometric.
    public var deviceKey: Data?
    /// What it says it looks like, such as "laptop-pro". Only for drawing it.
    public var look: String?
    /// Set when the account's device list vouches for it, instead of a pairing code.
    public var fromAccount: Bool?
    public init(key: Data, name: String, added: Date = .now, deviceKey: Data? = nil, look: String? = nil) {
        self.key = key; self.name = name; self.added = added; self.deviceKey = deviceKey; self.look = look
    }

    /// Short public name for a key, advertised on the local network. Never proof of anything.
    public var id: String { Peer.id(of: key) }

    public static func id(of key: Data) -> String {
        SHA256.hash(data: key).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

/// The devices this one trusts, by public key.
public final class PeerStore: @unchecked Sendable {
    private let name: String, lists: any Lists
    private let lock = NSLock()
    private var peers: [Peer]

    public init(_ name: String, in lists: any Lists) throws {
        self.name = name; self.lists = lists
        peers = try lists.read(name)?.decoded() ?? []
    }
    public convenience init(file: URL) throws { try self.init(file.lastPathComponent, in: PlainLists(file.deletingLastPathComponent())) }

    public var all: [Peer] { lock.withLock { peers } }
    public func peer(withKey key: Data) -> Peer? { all.first { $0.key == key } }

    public func trust(key: Data, name: String, deviceKey: Data? = nil, look: String? = nil) throws -> Peer {
        let peer = Peer(key: key, name: name, added: .now, deviceKey: deviceKey, look: look)
        try update { $0.removeAll { $0.key == key }; $0.append(peer) }
        return peer
    }

    func learn(deviceKey: Data?, for key: Data) throws {
        guard let deviceKey, peer(withKey: key)?.deviceKey != deviceKey else { return }
        try update { peers in for i in peers.indices where peers[i].key == key { peers[i].deviceKey = deviceKey } }
    }

    /// Makes the trusted devices match the account's list. Devices paired by hand stay as they are.
    public func matchAccount(_ peers: [Peer]) throws {
        let keys = Set(peers.map(\.key))
        let next = all.filter { $0.fromAccount != true && !keys.contains($0.key) } + peers.map { new in
            var peer = new
            peer.fromAccount = true
            if let old = self.peer(withKey: new.key) { peer.added = old.added }
            return peer
        }
        if next != all { try update { $0 = next } }
    }

    /// For a device paired by hand. Those on the account get their names from there.
    public func rename(key: Data, to name: String) throws {
        guard let name = name.asName else { return }
        try update { peers in if let index = peers.firstIndex(where: { $0.key == key && $0.fromAccount != true }) { peers[index].name = name } }
    }

    public func remove(key: Data) throws { try update { $0.removeAll { $0.key == key } } }

    private func update(_ change: (inout [Peer]) -> Void) throws {
        try lock.withLock {
            let before = peers
            change(&peers)
            let kept = Set(peers.map(\.key))
            do { try lists.write(name, JSONEncoder().encode(peers), takesAway: before.contains { !kept.contains($0.key) }) } catch ListError.notYet {
                // All of it is waiting to be saved.
                throw ListError.notYet
            } catch {
                // The disk may be full. What was removed stays removed; nothing else changes.
                peers = before.filter { kept.contains($0.key) }
                throw error
            }
        }
    }
}
