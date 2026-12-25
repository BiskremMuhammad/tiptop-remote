import CommonCrypto
import CryptoKit
import Foundation

/// What a device keeps instead of the PIN: the public half of a key made from it. It can check a PIN but can't stand in for one.
/// Six digits can still be guessed from it with enough computing, so it only travels between paired devices after a biometric
/// unlock, and is stored encrypted.
public struct PINRecord: Codable, Sendable, Equatable {
    public static let digits = 6
    static let newRounds = 600_000

    var salt: Data
    var rounds: Int
    /// P-256, X9.63.
    var publicKey: Data
    var changed: Date

    public static func isAllowed(_ pin: String) -> Bool { pin.count == digits && pin.allSatisfy { $0.isASCII && $0.isNumber } }

    init(pin: String, changed: Date = .now, rounds: Int = newRounds) throws {
        salt = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
        self.rounds = rounds
        self.changed = changed
        publicKey = try Self.key(pin, salt: salt, rounds: rounds).publicKey.x963Representation
    }

    /// The stretched PIN is the private key. (One salt in four billion gives no valid key; setting the PIN then fails and can be repeated.)
    static func key(_ pin: String, salt: Data, rounds: Int) throws -> P256.Signing.PrivateKey {
        try P256.Signing.PrivateKey(rawRepresentation: stretch(pin, salt: salt, rounds: rounds))
    }

    /// Always made with this device's own salt, never one the other side picked.
    func proof(_ pin: String, for message: Data) throws -> Data {
        try Self.key(pin, salt: salt, rounds: rounds).signature(for: message).rawRepresentation
    }

    /// Slow on purpose: a PIN has few possibilities. PBKDF2-HMAC-SHA256, 32 bytes.
    static func stretch(_ pin: String, salt: Data, rounds: Int) throws -> Data {
        guard salt.count == 16, (1000...5_000_000).contains(rounds) else { throw ChannelError.malformed }
        var out = Data(count: 32)
        let status = out.withUnsafeMutableBytes { out in
            salt.withUnsafeBytes { salt in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pin, pin.utf8.count, salt.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                     CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(rounds), out.bindMemory(to: UInt8.self).baseAddress, 32)
            }
        }
        guard status == kCCSuccess else { throw ChannelError.malformed }
        return out
    }
}

/// The owner's one PIN, as this device knows it, and how many wrong tries it has seen.
public final class PINStore: @unchecked Sendable {
    public static let maxTries = 5
    public enum Verdict: Equatable, Sendable { case right, wrong(left: Int), locked }

    private struct State: Codable { var record: PINRecord?; var failures = 0 }
    private let name: String, lists: any Lists
    private let sealingKey: SymmetricKey
    private let lock = NSLock()
    private var state: State

    public init(_ name: String, in lists: any Lists, sealingKey: SymmetricKey) throws {
        self.name = name; self.lists = lists
        self.sealingKey = sealingKey
        state = try lists.read(name).map { try ChaChaPoly.open(.init(combined: $0), using: sealingKey).decoded() } ?? State()
    }
    public convenience init(file: URL, sealingKey: SymmetricKey) throws {
        try self.init(file.lastPathComponent, in: PlainLists(file.deletingLastPathComponent()), sealingKey: sealingKey)
    }

    public var isSet: Bool { record != nil }
    public var isLocked: Bool { lock.withLock { state.failures >= Self.maxTries } }
    var record: PINRecord? { lock.withLock { state.record } }

    /// Ask for the biometric before calling this.
    public func set(_ pin: String) throws {
        // Later than the PIN it replaces, even if another device's clock runs ahead.
        let record = try PINRecord(pin: pin, changed: max(.now, (self.record?.changed ?? .distantPast).addingTimeInterval(1)))
        try update { $0 = State(record: record) }
    }

    /// The newest PIN wins. Only for a record from a paired device that just passed the biometric.
    func adopt(_ other: PINRecord?) throws {
        guard let other, other.salt.count == 16, other.publicKey.count == 65, (1000...5_000_000).contains(other.rounds),
              other.changed < .now.addingTimeInterval(300) else { return }
        try update { if other.changed > $0.record?.changed ?? .distantPast { $0 = State(record: other) } }
    }

    /// Whether this is the owner's PIN, for the lock of the app on a phone. No computer has to be near. Each try counts on disk before it is
    /// checked, like one from another device, and whatever goes wrong is a no. Slow on purpose, so it doesn't run where it is called.
    /// Only for a device that can't be opened itself: there both kinds of tries would share one count.
    public func isThePIN(_ pin: String) async -> Verdict {
        await Task.detached(priority: .userInitiated) { self.checkHere(pin) }.value
    }
    private func checkHere(_ pin: String) -> Verdict {
        guard !isLocked, let record else { return .locked }
        // Fresh bytes that never leave this function: the proof is good for nothing else.
        let message = Data("tiptop app lock v1".utf8) + Data.random(32)
        do { return try check(record.proof(pin, for: message), for: message) }
        catch { return .wrong(left: lock.withLock { Self.maxTries - state.failures }) }
    }

    /// The biometric or the device's own passcode clears the wrong tries. Only call it right after one of them.
    public func forgive() throws { if lock.withLock({ state.failures > 0 }) { try update { $0.failures = 0 } } }

    /// Counts the try on disk before checking it, so quitting the app can't win extra guesses.
    func check(_ proof: Data, for message: Data) throws -> Verdict {
        var verdict = Verdict.locked
        try update { state in
            guard state.record != nil, state.failures < Self.maxTries else { return }
            state.failures += 1
            verdict = .wrong(left: Self.maxTries - state.failures)
        }
        guard verdict != .locked, let record, isValid(proof, of: message, by: record.publicKey) else {
            return verdict == .wrong(left: 0) ? .locked : verdict
        }
        try forgive()
        return .right
    }

    private func update(_ change: (inout State) -> Void) throws {
        try lock.withLock {
            var next = state
            change(&next)
            try lists.write(name, ChaChaPoly.seal(JSONEncoder().encode(next), using: sealingKey).combined, takesAway: false)
            state = next
        }
    }
}

public enum EnclaveSealer {
    /// A secret only this chip can work out, so a copied file is useless elsewhere.
    public static func key(_ name: String, in storage: any KeyStorage, chip: any Chip) throws -> SymmetricKey {
        try chip.secret(of: storage.blob(name, check: { _ = try chip.secret(of: $0) }) { try chip.newSealingKey() })
    }
}
