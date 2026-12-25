import Foundation
import Network

/// Connections that haven't proved anything yet, oldest first. Bounds what someone on the network can tie up.
/// The oldest gives way, so idle connections can't lock the owner out.
public struct Strangers {
    static let mostFromOne = 3, most = 16
    private var all: [(address: String, stream: any ByteStream)] = []
    public init() {}

    public mutating func add(_ stream: any ByteStream, from address: String) {
        if all.filter({ $0.address == address }).count >= Self.mostFromOne, let index = all.firstIndex(where: { $0.address == address }) { all.remove(at: index).stream.close() }
        else if all.count >= Self.most { all.remove(at: Self.crowd(all.map(\.address))).stream.close() }
        all.append((address, stream))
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

    /// The first of whoever has the most places. One machine can have any number of IPv6 addresses, but they start the same.
    static func crowd(_ addresses: [String]) -> Int {
        let networks = addresses.map { address in
            guard let ip = IPv6Address(address), ip.asIPv4 == nil else { return address }
            return ip.rawValue.prefix(8).map { String(format: "%02x", $0) }.joined()
        }
        let counts = networks.map { network in networks.filter { $0 == network }.count }
        return counts.firstIndex(of: counts.max() ?? 0) ?? 0
    }
}
