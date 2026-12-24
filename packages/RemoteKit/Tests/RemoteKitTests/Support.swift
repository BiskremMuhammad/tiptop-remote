import CryptoKit
import Foundation
import Network
@testable import RemoteKit

struct SoftwareKey: SigningKey {
    let key: P256.Signing.PrivateKey
    let used = Counter()
    init(_ key: P256.Signing.PrivateKey = .init()) { self.key = key }
    var publicKey: Data { key.publicKey.x963Representation }
    func sign(_ message: Data, reason: String) async throws -> Data { used.increment(); return try key.signature(for: message).rawRepresentation }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock(); private var n = 0
    var value: Int { lock.withLock { n } }
    func increment() { lock.withLock { n += 1 } }
}

func keyFolder() -> URL { URL.temporaryDirectory.appending(path: "tiptop-tests/\(UUID().uuidString)", directoryHint: .isDirectory) }

func temporaryStore() throws -> PeerStore {
    try PeerStore(file: FileManager.default.temporaryDirectory.appending(path: "tiptop-tests/\(UUID().uuidString).json"))
}

func temporaryPINs(_ pin: String? = nil, key: SymmetricKey = SymmetricKey(size: .bits256), file: URL? = nil) throws -> PINStore {
    let store = try PINStore(file: file ?? .temporaryDirectory.appending(path: "tiptop-tests/\(UUID().uuidString).pin"), sealingKey: key)
    // Few rounds: tests check the logic, not the slowness.
    if let pin { try store.adopt(PINRecord(pin: pin, rounds: 1000)) }
    return store
}

/// A real TCP connection over loopback: (viewer end, host end).
func connectedPair() async throws -> (NetworkStream, NetworkStream) {
    let listener = try NWListener(using: NetworkStream.parameters, on: .any)
    let (incoming, feed) = AsyncStream.makeStream(of: NWConnection.self)
    listener.newConnectionHandler = { feed.yield($0) }
    let port: NWEndpoint.Port = try await withCheckedThrowingContinuation { continuation in
        listener.stateUpdateHandler = { state in
            if case .ready = state { continuation.resume(returning: listener.port!) }
            if case .failed(let error) = state { continuation.resume(throwing: error) }
        }
        listener.start(queue: .global())
    }
    let viewer = NetworkStream(NWConnection(host: "127.0.0.1", port: port, using: NetworkStream.parameters))
    async let started: Void = viewer.start()
    let host = NetworkStream(await incoming.first { _ in true }!)
    try await host.start()
    try await started
    listener.stateUpdateHandler = nil
    listener.cancel()
    return (viewer, host)
}
