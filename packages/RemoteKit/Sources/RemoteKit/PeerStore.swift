import CryptoKit
import Foundation

/// Which system a computer runs. It only decides how the computer is drawn, never anything about trust or rights.
public enum HostSystem: String, Codable, Sendable {
    case mac, windows, linux

    /// The one this app was built for. Nil on a phone.
    public static var here: HostSystem? {
        #if os(macOS)
        .mac
        #else
        nil
        #endif
    }

    /// Any value but the three names counts as missing, and never spoils what stands next to it.
    static func read<Key: CodingKey>(_ from: KeyedDecodingContainer<Key>, _ key: Key) -> HostSystem? { try? from.decode(HostSystem.self, forKey: key) }
}

public struct Peer: Codable, Sendable, Identifiable, Equatable {
    public var key: Data
    public var name: String
    public var added: Date
    /// Signs this device's PIN requests. Learned when it paired or last opened with the biometric.
    public var deviceKey: Data?
    /// What it says it looks like, such as "laptop-pro". Only for drawing it.
    public var look: String?
    /// What it said last, or for a computer on the account what the account says. Only for drawing it.
    public var system: HostSystem?
    /// Set when the account's device list vouches for it, instead of a pairing code.
    public var fromAccount: Bool?
    public init(key: Data, name: String, added: Date = .now, deviceKey: Data? = nil, look: String? = nil, system: HostSystem? = nil) {
        self.key = key; self.name = name; self.added = added; self.deviceKey = deviceKey; self.look = look; self.system = system
    }

    /// Short public name for a key, advertised on the local network. Never proof of anything.
    public var id: String { Peer.id(of: key) }

    public static func id(of key: Data) -> String {
        SHA256.hash(data: key).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

extension Peer {
    public init(from decoder: any Decoder) throws {
        let from = try decoder.container(keyedBy: CodingKeys.self)
        key = try from.decode(Data.self, forKey: .key)
        name = try from.decode(String.self, forKey: .name)
        added = try from.decode(Date.self, forKey: .added)
        deviceKey = try from.decodeIfPresent(Data.self, forKey: .deviceKey)
        look = try from.decodeIfPresent(String.self, forKey: .look)
        system = HostSystem.read(from, .system)
        fromAccount = try from.decodeIfPresent(Bool.self, forKey: .fromAccount)
    }
}

/// The devices this one trusts, by public key.
public final class PeerStore: @unchecked Sendable {
    private let name: String, lists: any Lists
    private let lock = NSLock()
    private var peers: [Peer]
    /// Who wants to know when a device is removed.
    private var watchers: [UUID: (key: Data, removed: @Sendable () -> Void)] = [:]

    public init(_ name: String, in lists: any Lists) throws {
        self.name = name; self.lists = lists
        peers = try lists.read(name)?.decoded() ?? []
    }
    public convenience init(file: URL) throws { try self.init(file.lastPathComponent, in: PlainLists(file.deletingLastPathComponent())) }

    public var all: [Peer] { lock.withLock { peers } }
    public func peer(withKey key: Data) -> Peer? { all.first { $0.key == key } }

    /// Whether this computer takes over a PIN that `signer` signed: a device on the account's list. Only while none is, also `byHand`, the device that is
    /// opening it right now.
    func vouchesForPIN(_ signer: Data, byHand: Data) -> Bool {
        let peers = all
        guard let signer = peers.first(where: { $0.key == signer }) else { return false }
        return signer.fromAccount == true || signer.key == byHand && !peers.contains { $0.fromAccount == true }
    }

    /// `name` is what the device calls itself. One that was paired by hand already keeps the name it has here: its owner may have chosen it.
    public func trust(key: Data, name: String, deviceKey: Data? = nil, look: String? = nil, system: HostSystem? = nil) throws -> Peer {
        var peer = Peer(key: key, name: name, added: .now, deviceKey: deviceKey, look: look, system: system)
        try update { peers in
            if let old = peers.first(where: { $0.key == key }), old.fromAccount != true { peer.name = old.name }
            peers.removeAll { $0.key == key }
            peers.append(peer)
        }
        return peer
    }

    func learn(deviceKey: Data?, for key: Data) throws {
        guard let deviceKey, peer(withKey: key)?.deviceKey != deviceKey else { return }
        try update { peers in for i in peers.indices where peers[i].key == key { peers[i].deviceKey = deviceKey } }
    }

    /// What a computer said about its system counts until it says something else, or nothing. For one on the account, the account
    /// knows. Nothing depends on it, so it is fine if this can't be saved.
    func note(system: HostSystem?, of key: Data) {
        guard let known = peer(withKey: key), known.fromAccount != true, known.system != system else { return }
        try? update { peers in for i in peers.indices where peers[i].key == key && peers[i].fromAccount != true { peers[i].system = system } }
    }

    /// Calls `removed` once this device isn't trusted any more, also when that is so already. Returns what `stopWatching` needs.
    func watch(_ key: Data, removed: @escaping @Sendable () -> Void) -> UUID {
        let id = UUID()
        lock.withLock { watchers[id] = (key, removed) }
        tellRemoved()
        return id
    }
    func stopWatching(_ id: UUID) { lock.withLock { watchers[id] = nil } }

    private func tellRemoved() {
        let gone = lock.withLock {
            let gone = watchers.filter { watcher in !peers.contains { $0.key == watcher.value.key } }
            for id in gone.keys { watchers[id] = nil }
            return gone
        }
        for watcher in gone.values { watcher.removed() }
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

    /// Also when there is nobody: an earlier try may not have been saved.
    public func removeAll() throws { try update { $0 = [] } }

    public func remove(key: Data) throws { try update { $0.removeAll { $0.key == key } } }

    private func update(_ change: (inout [Peer]) -> Void) throws {
        // Whoever was removed is out, also when that can't be saved.
        defer { tellRemoved() }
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
