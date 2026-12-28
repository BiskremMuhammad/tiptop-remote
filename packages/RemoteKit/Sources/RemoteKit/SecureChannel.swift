import CryptoKit
import Foundation

public enum ChannelError: LocalizedError {
    case notTiptop, wrongVersion, commitmentMismatch, frameTooLarge, malformed, unexpected(MessageType)

    /// The same words wherever it is shown. The log takes `forLog`.
    public var errorDescription: String? { OpeningProblem(self).words }
}

/// Encrypted, ordered message pipe. See packages/protocol/PROTOCOL.md for the handshake and why it is shaped this way.
/// A channel is private but NOT yet trusted: who is on the other end is settled by `HostAuthenticator` / `ViewerAuthenticator`.
public final class SecureChannel: @unchecked Sendable {
    /// Hash of the whole handshake. Signatures cover it, so they can't be replayed on another connection.
    public let transcript: Data
    /// Six digits that match on both screens only if nobody sits in the middle.
    public let code: String

    /// How long the viewer's answer took in the handshake, in seconds: the line while it was still empty. Only the host measures it.
    let roundTrip: Double?

    private let stream: ByteStream
    private let sendKey: SymmetricKey
    private let receiveKey: SymmetricKey
    private let lock = NSLock()
    private var sendCounter: UInt64 = 0
    private var receiveCounter: UInt64 = 0
    private var limit = 64 * 1024
    static let largestFrame = 32 * 1024 * 1024
    /// Pongs and the like are smaller. Longer messages are read in pieces, to notice that one is still coming in, also on a slow network.
    static let large = 4096, piece = 16 * 1024
    private var heard: ContinuousClock.Instant?, pieced: ContinuousClock.Instant?
    /// When something came from the other side: a message, or a piece of a long one.
    public var lastHeard: ContinuousClock.Instant? { lock.withLock { heard } }
    /// When a piece of a long message came. Nearly always it is a picture.
    public var lastPiece: ContinuousClock.Instant? { lock.withLock { pieced } }
    /// Unknown messages in a row, from someone who hasn't proved who they are.
    static let mostSkipped = 64

    private init(stream: ByteStream, transcript: Data, secret: SharedSecret, isHost: Bool, roundTrip: Double? = nil) {
        func derive(_ label: String, _ count: Int = 32) -> SymmetricKey {
            secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: transcript, sharedInfo: Data(label.utf8), outputByteCount: count)
        }
        let toHost = derive("tiptop viewer-to-host v1"), toViewer = derive("tiptop host-to-viewer v1")
        self.stream = stream
        self.roundTrip = roundTrip
        self.transcript = transcript
        sendKey = isHost ? toViewer : toHost
        receiveKey = isHost ? toHost : toViewer
        let digits = derive("tiptop code v1", 8).withUnsafeBytes { $0.reduce(UInt64(0)) { $0 << 8 | UInt64($1) } }
        code = String(format: "%06d", Int(digits % 1_000_000))
    }

    // MARK: Handshake

    struct Ephemeral {
        var key = Curve25519.KeyAgreement.PrivateKey()
        var nonce = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        var reveal: Data { key.publicKey.rawRepresentation + nonce }
    }

    private static let header = Data("TTOP".utf8) + [1]
    private static func commitment(to reveal: Data) -> Data { Data(SHA256.hash(data: Data("tiptop commit v1".utf8) + reveal)) }
    private static func transcript(_ parts: Data...) -> Data {
        Data(SHA256.hash(data: parts.reduce(Data("tiptop handshake v1".utf8), +)))
    }
    private static func body(of message: Data) throws -> Data {
        guard message.prefix(4) == header.prefix(4) else { throw ChannelError.notTiptop }
        guard message.prefix(5) == header else { throw ChannelError.wrongVersion }
        return Data(message.dropFirst(5))
    }

    /// The viewer commits to its key before seeing the host's. That is what makes a six-digit code enough:
    /// an attacker in the middle gets one blind guess instead of unlimited offline tries.
    public static func connect(over stream: ByteStream) async throws -> SecureChannel {
        try await connect(over: stream, ephemeral: Ephemeral())
    }

    static func connect(over stream: ByteStream, ephemeral: Ephemeral) async throws -> SecureChannel {
        let hello = header + commitment(to: ephemeral.reveal)
        stream.send(hello)
        let answer = try await stream.receive(exactly: 69)
        let host = try body(of: answer)
        stream.send(ephemeral.reveal)
        let secret = try ephemeral.key.sharedSecretFromKeyAgreement(with: .init(rawRepresentation: host.prefix(32)))
        return SecureChannel(stream: stream, transcript: transcript(hello, answer, ephemeral.reveal), secret: secret, isHost: false)
    }

    public static func accept(over stream: ByteStream) async throws -> SecureChannel {
        try await accept(over: stream, ephemeral: Ephemeral())
    }

    static func accept(over stream: ByteStream, ephemeral: Ephemeral) async throws -> SecureChannel {
        let hello = try await stream.receive(exactly: 37)
        let commitment = try body(of: hello)
        let answer = header + ephemeral.reveal
        let asked = DispatchTime.now().uptimeNanoseconds
        stream.send(answer)
        let reveal = try await stream.receive(exactly: 64)
        let roundTrip = Double(DispatchTime.now().uptimeNanoseconds - asked) / 1e9
        guard Self.commitment(to: reveal) == commitment else { throw ChannelError.commitmentMismatch }
        let secret = try ephemeral.key.sharedSecretFromKeyAgreement(with: .init(rawRepresentation: reveal.prefix(32)))
        return SecureChannel(stream: stream, transcript: transcript(hello, answer, reveal), secret: secret, isHost: true, roundTrip: roundTrip)
    }

    // MARK: Messages

    /// The most the way in between is allowed to carry, in bits a second.
    var mostBits: Int { stream.limit }

    /// Strangers only get small frames. Call once the other side has proved who it is.
    public func allowLargeFrames() {
        lock.withLock { limit = Self.largestFrame }
        stream.allowLargeFrames()
    }

    public func send(_ type: MessageType, _ payload: Data = Data()) throws {
        // Sealing and queueing happen under one lock so counters reach the wire in order.
        try lock.withLock {
            let length = withUnsafeBytes(of: UInt32(payload.count + 1 + 16).bigEndian) { Data($0) }
            let box = try ChaChaPoly.seal(Data([type.rawValue]) + payload, using: sendKey, nonce: Self.nonce(sendCounter), authenticating: length)
            sendCounter += 1
            stream.send(length + box.ciphertext + box.tag)
        }
    }

    public func send(_ type: MessageType, json: some Encodable) throws { try send(type, JSONEncoder().encode(json)) }

    /// One reader at a time. Message types from a newer version are skipped.
    /// Cancelling the task closes the channel, because a half-read stream can't be resumed.
    public func receive() async throws -> (type: MessageType, payload: Data) {
        try await withTaskCancellationHandler { try await receiveNext() } onCancel: { stream.close() }
    }

    private func receiveNext() async throws -> (type: MessageType, payload: Data) {
        var skipped = 0
        while true {
            let length = try await stream.receive(exactly: 4)
            let count = Int(length.reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
            guard count >= 17 else { throw ChannelError.malformed }
            guard count <= lock.withLock({ limit }) else { throw ChannelError.frameTooLarge }
            let sealed = try await body(count)
            let counter = lock.withLock { defer { receiveCounter += 1 }; return receiveCounter }
            let box = try ChaChaPoly.SealedBox(nonce: Self.nonce(counter), ciphertext: sealed.dropLast(16), tag: sealed.suffix(16))
            let plain = try ChaChaPoly.open(box, using: receiveKey, authenticating: length)
            if let type = MessageType(rawValue: plain[plain.startIndex]) { return (type, Data(plain.dropFirst())) }
            // A stranger could keep us busy with these.
            skipped += 1
            guard skipped <= Self.mostSkipped || lock.withLock({ limit == Self.largestFrame }) else { throw ChannelError.malformed }
        }
    }

    private func body(_ count: Int) async throws -> Data {
        guard count > Self.large else {
            let all = try await stream.receive(exactly: count)
            lock.withLock { heard = .now }
            return all
        }
        var all = Data()
        while all.count < count {
            all.append(try await stream.receive(exactly: min(Self.piece, count - all.count)))
            lock.withLock { heard = .now; pieced = heard }
        }
        return all
    }

    public func close() { stream.close() }

    private static func nonce(_ counter: UInt64) throws -> ChaChaPoly.Nonce {
        try ChaChaPoly.Nonce(data: Data(count: 4) + withUnsafeBytes(of: counter.bigEndian) { Data($0) })
    }
}

extension Data {
    func decoded<T: Decodable>(as type: T.Type = T.self) throws -> T { try JSONDecoder().decode(type, from: self) }
}
