import CryptoKit
import Foundation
import Testing
@testable import RemoteKit

/// Pins the wire format to packages/protocol/vectors, which every platform's implementation must reproduce.
/// Re-record only for a deliberate protocol change: RECORD_VECTORS=1 swift test --filter VectorTests
@Suite struct VectorTests {
    struct Vector: Codable, Equatable {
        var viewerPrivateKey, viewerNonce, hostPrivateKey, hostNonce: String
        var viewerBytes, hostBytes, transcript, code: String
        /// First frame each way: type ping (48), payload "hello".
        var firstViewerFrame, firstHostFrame: String
    }

    @Test func handshakeMatchesThePublishedVector() async throws {
        let file = URL(filePath: #filePath).appending(path: "../../../../protocol/vectors/handshake-v1.json").standardized
        let viewerSecret = Data(repeating: 0x11, count: 32), viewerNonce = Data(repeating: 0x22, count: 32)
        let hostSecret = Data(repeating: 0x33, count: 32), hostNonce = Data(repeating: 0x44, count: 32)
        let (near, far) = MemoryStream.pair()
        async let v = SecureChannel.connect(over: near, ephemeral: .init(key: try .init(rawRepresentation: viewerSecret), nonce: viewerNonce))
        async let h = SecureChannel.accept(over: far, ephemeral: .init(key: try .init(rawRepresentation: hostSecret), nonce: hostNonce))
        let (viewer, host) = try await (v, h)
        #expect(viewer.code == host.code && viewer.transcript == host.transcript)
        let handshake = (near.sent, far.sent)
        try viewer.send(.ping, Data("hello".utf8)); try host.send(.ping, Data("hello".utf8))
        let actual = Vector(viewerPrivateKey: viewerSecret.hex, viewerNonce: viewerNonce.hex, hostPrivateKey: hostSecret.hex, hostNonce: hostNonce.hex,
                            viewerBytes: handshake.0.hex, hostBytes: handshake.1.hex, transcript: viewer.transcript.hex, code: viewer.code,
                            firstViewerFrame: Data(near.sent.dropFirst(handshake.0.count)).hex, firstHostFrame: Data(far.sent.dropFirst(handshake.1.count)).hex)
        if ProcessInfo.processInfo.environment["RECORD_VECTORS"] == "1" {
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(actual).write(to: file)
        }
        #expect(try JSONDecoder().decode(Vector.self, from: Data(contentsOf: file)) == actual)
    }
}

extension Data { var hex: String { map { String(format: "%02x", $0) }.joined() } }

final class MemoryStream: ByteStream, @unchecked Sendable {
    private let lock = NSLock()
    private var log = Data(), inbox = Data()
    private weak var other: MemoryStream?
    var sent: Data { lock.withLock { log } }

    static func pair() -> (MemoryStream, MemoryStream) {
        let a = MemoryStream(), b = MemoryStream()
        a.other = b; b.other = a
        return (a, b)
    }
    func send(_ data: Data) { lock.withLock { log += data }; other?.deliver(data) }
    private func deliver(_ data: Data) { lock.withLock { inbox += data } }
    func receive(exactly count: Int) async throws -> Data {
        while true {
            try Task.checkCancellation()
            if let data = lock.withLock({ () -> Data? in
                guard inbox.count >= count else { return nil }
                defer { inbox = Data(inbox.dropFirst(count)) }
                return Data(inbox.prefix(count))
            }) { return data }
            try await Task.sleep(for: .milliseconds(1))
        }
    }
    func close() {}
}
