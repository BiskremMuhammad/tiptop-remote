import Foundation
import Network

/// Connections that haven't proved anything yet, oldest first. Bounds what someone on the network can tie up.
/// The oldest gives way, so idle connections can't lock the owner out.
public struct Strangers {
    static let mostFromOne = 3, most = 16
    /// `device`: its device key was right, and now its owner types the PIN. It gives way last.
    private var all: [(address: String, stream: any ByteStream, device: Data?)] = []
    public init() {}

    public mutating func add(_ stream: any ByteStream, from address: String) {
        let same = all.indices.filter { all[$0].address == address }
        if same.count >= Self.mostFromOne { giveWay(same) } else if all.count >= Self.most { giveWay(Self.crowd(all.map(\.address))) }
        all.append((address, stream, nil))
    }

    /// Returns false if it was sent away meanwhile. Then it must not go on, whatever it proved.
    @discardableResult public mutating func remove(_ stream: any ByteStream) -> Bool {
        let count = all.count
        all.removeAll { $0.stream === stream }
        return all.count < count
    }

    /// Turned off, all of them have to come again.
    public mutating func leaveAll() {
        let over = all
        all = []
        over.forEach { $0.stream.close() }
    }

    /// One such place for each device, or a stolen one could keep everybody else out. Its older one is closed.
    public mutating func isTypingPIN(_ stream: any ByteStream, device: Data) {
        // Another stream than this one: a connection asks for the PIN only once.
        close { $0 == device }
        if let index = all.firstIndex(where: { $0.stream === stream }) { all[index].device = device }
    }
    /// Closes the places of devices that aren't on the list any more. Call it whenever one is removed.
    public mutating func leaveUntrusted(_ devices: PeerStore) { close { devices.peer(withKey: $0) == nil } }

    private mutating func close(_ isOver: (Data) -> Bool) {
        let over = all.filter { $0.device.map(isOver) == true }
        all.removeAll { $0.device.map(isOver) == true }
        over.forEach { $0.stream.close() }
    }

    private mutating func giveWay(_ places: [Int]) {
        guard let index = places.first(where: { all[$0].device == nil }) ?? places.first else { return }
        all.remove(at: index).stream.close()
    }

    /// The places of whoever has the most. One machine can have any number of IPv6 addresses, but they start the same.
    static func crowd(_ addresses: [String]) -> [Int] {
        let networks = addresses.map { address in
            guard let ip = IPv6Address(address), ip.asIPv4 == nil else { return address }
            return ip.rawValue.prefix(8).map { String(format: "%02x", $0) }.joined()
        }
        let counts = networks.map { network in networks.filter { $0 == network }.count }
        guard let first = counts.firstIndex(of: counts.max() ?? 0) else { return [] }
        return networks.indices.filter { networks[$0] == networks[first] }
    }
}
