import CryptoKit
import Foundation
import Network
import Testing
@testable import RemoteKit

struct SoftwareKey: SigningKey {
    let key: P256.Signing.PrivateKey
    let used = Counter()
    /// What happens while the owner is being asked.
    var meanwhile: @Sendable () async -> Void = {}
    init(_ key: P256.Signing.PrivateKey = .init()) { self.key = key }
    var publicKey: Data { key.publicKey.x963Representation }
    func sign(_ message: Data, reason: String) async throws -> Data { used.increment(); await meanwhile(); return try key.signature(for: message).rawRepresentation }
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

/// `signer`: the viewer key of the device where it was set. Otherwise of one that nobody knows.
func temporaryPINs(_ pin: String? = nil, by signer: SoftwareKey = SoftwareKey(), key: SymmetricKey = SymmetricKey(size: .bits256), file: URL? = nil) throws -> PINStore {
    let store = try PINStore(file: file ?? .temporaryDirectory.appending(path: "tiptop-tests/\(UUID().uuidString).pin"), sealingKey: key)
    // Few rounds: tests check the logic, not the slowness.
    if let pin { try store.pretend(.pretend(pin, by: signer.key)) }
    return store
}

struct TooLong: Error { let what: String }
/// Says what never came, instead of standing still. `work` has to end when it is cancelled.
func within<T: Sendable>(_ what: String, _ limit: Duration = .seconds(10), _ work: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await work() }
        group.addTask { try await Task.sleep(for: limit); throw TooLong(what: what) }
        defer { group.cancelAll() }
        return try await group.next()!
    }
}

/// Listens on a free port of 127.0.0.1 only, so that tests that run beside each other stay apart.
func localListener(_ parameters: NWParameters = .tcp) throws -> NWListener {
    parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    return try NWListener(using: parameters)
}

/// Calls it, from a port of its own. Without that, macOS sometimes reuses the route of an earlier connection of this process, in the other direction:
/// when the listener got a port from which somebody called a moment ago. The old source port comes with it, and the call fails with "Address already in use".
func localCall(_ port: NWEndpoint.Port) -> NWConnection {
    let parameters = NetworkStream.parameters
    parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    return NWConnection(host: "127.0.0.1", port: port, using: parameters)
}

/// A real TCP connection over loopback: (viewer end, host end).
func connectedPair() async throws -> (NetworkStream, NetworkStream) {
    let listener = try localListener(NetworkStream.parameters)
    let (incoming, feed) = AsyncStream.makeStream(of: NWConnection.self)
    listener.newConnectionHandler = { feed.yield($0) }
    let (ports, tell) = AsyncThrowingStream.makeStream(of: NWEndpoint.Port.self)
    listener.stateUpdateHandler = { state in
        if case .ready = state { tell.yield(listener.port!) }
        if case .failed(let error) = state { tell.finish(throwing: error) }
    }
    listener.start(queue: .global())
    defer { listener.stateUpdateHandler = nil; listener.cancel() }
    let port = try #require(try await within("a port") { try await ports.first { _ in true } })
    let viewer = NetworkStream(localCall(port))
    // Before waiting for the other end, or nobody hears why a call failed.
    try await viewer.start()
    let connection = try #require(try await within("the connection") { await incoming.first { _ in true } })
    let host = NetworkStream(connection)
    try await host.start()
    return (viewer, host)
}
