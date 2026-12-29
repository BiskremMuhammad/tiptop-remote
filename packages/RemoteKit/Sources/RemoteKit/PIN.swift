import CommonCrypto
import CryptoKit
import Foundation

/// What a device keeps instead of the PIN: the public half of a key made from it. It can check a PIN but can't stand in for one.
/// Six digits can still be guessed from it with enough computing, so it only travels between paired devices after a biometric
/// unlock, and is stored encrypted.
///
/// Signed by the device where the PIN was set: its viewer key signs a key for this one change, and that key signs the rest.
/// Only one that `isGenuine` counts.
public struct PINRecord: Codable, Sendable, Equatable {
    public static let digits = 6
    static let newRounds = 600_000
    static let allowedRounds = 1000...5_000_000
    /// From the biometric to the saved PIN, in seconds.
    static let timeToType: TimeInterval = 300

    var salt: Data
    var rounds: Int
    /// P-256, X9.63.
    var publicKey: Data
    var changed: Date

    /// The viewer key of the device where the PIN was set.
    var signer: Data
    /// When its owner said yes.
    var started: Date
    /// The public half of the key for this change.
    var changeKey: Data
    /// Over `Proof.pinChange`, by `signer`.
    var changeSignature: Data
    /// Over `Proof.pinRecord`, by the key for this change.
    var signature = Data()

    public static func isAllowed(_ pin: String) -> Bool { pin.count == digits && pin.allSatisfy { $0.isASCII && $0.isNumber } }

    /// Whether it has the right form, both signatures are good, and the PIN came in time after the biometric. It says nothing about who `signer` is.
    var isGenuine: Bool {
        let began = started.timeIntervalSinceReferenceDate, ended = changed.timeIntervalSinceReferenceDate
        return salt.count == 16 && Self.allowedRounds.contains(rounds)
            && [publicKey, signer, changeKey].allSatisfy { $0.count == 65 }
            && [began, ended].allSatisfy { $0.isFinite && $0 > 0 }
            && began <= ended && ended <= began + Self.timeToType
            && isValid(changeSignature, of: Proof.pinChange(signer: signer, changeKey: changeKey, started: started), by: signer)
            && isValid(signature, of: Proof.pinRecord(self), by: changeKey)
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
        guard salt.count == 16, allowedRounds.contains(rounds) else { throw ChannelError.malformed }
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

extension KeyedDecodingContainer {
    /// What isn't a whole record counts as none, in a message and in the file, and never ends a connection: apps from before the signatures send those.
    /// The messages and `PINStore` read theirs through this without saying so.
    func decodeIfPresent(_ type: PINRecord.Type, forKey key: Key) throws -> PINRecord? { try? decode(type, forKey: key) }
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
        let saved: State? = try lists.read(name).map { try ChaChaPoly.open(.init(combined: $0), using: sealingKey).decoded() }
        // One that isn't genuine counts as no PIN. Whether its signer is still on the list isn't asked.
        state = saved?.record?.isGenuine == true ? saved! : State()
    }
    public convenience init(file: URL, sealingKey: SymmetricKey) throws {
        try self.init(file.lastPathComponent, in: PlainLists(file.deletingLastPathComponent()), sealingKey: sealingKey)
    }

    public var isSet: Bool { record != nil }
    public var isLocked: Bool { lock.withLock { state.failures >= Self.maxTries } }
    var record: PINRecord? { lock.withLock { state.record } }

    /// The only way to a new PIN. Asks for the biometric, and then there are 5 minutes to type it and `finish`. `key`: this device's viewer key.
    public func change(with key: any SigningKey) async throws -> PINChange { try await change(with: key, within: .seconds(PINRecord.timeToType)) }
    func change(with key: any SigningKey, within limit: Duration) async throws -> PINChange {
        let until = ContinuousClock.now + limit, old = record
        let secret = P256.Signing.PrivateKey(), started = Self.after(old), signer = key.publicKey, changeKey = secret.publicKey.x963Representation
        let signature = try await key.sign(Proof.pinChange(signer: signer, changeKey: changeKey, started: started), reason: old == nil ? "set your PIN" : "change your PIN")
        return PINChange(self, secret: secret, until: until, signer: signer, started: started, changeKey: changeKey, changeSignature: signature)
    }

    /// Now, or later than the PIN that is replaced, even if another device's clock runs ahead.
    private static func after(_ old: PINRecord?, now: Date = .now) -> Date { max(now, old.map { $0.changed.addingTimeInterval(1) } ?? now) }

    /// `change` gets the time for the new record, and returns nil when it is too late. Then nothing is saved.
    fileprivate func replace(now: Date, _ change: (_ changed: Date) throws -> PINRecord?) throws -> Bool {
        struct TooLate: Error {}
        do {
            try update { state in
                guard let record = try change(Self.after(state.record, now: now)), record.isGenuine else { throw TooLate() }
                state = State(record: record)
            }
            return true
        } catch is TooLate { return false }
    }

    /// The newest PIN wins. Only for a record from a trusted device that just passed the biometric. Who brings it doesn't matter, only who signed it:
    /// `vouches` says whether that counts here. Anything else is ignored.
    func adopt(_ other: PINRecord?, vouches: (_ signer: Data) -> Bool) throws {
        guard let other, other.isGenuine, other.changed <= .now.addingTimeInterval(300) else { return }
        try update { if other.changed > $0.record?.changed ?? .distantPast, vouches(other.signer) { $0 = State(record: other) } }
    }

    #if DEBUG
    /// For the demo and tests: a PIN that nobody typed, signed by a software key.
    public func pretend(_ pin: String, by key: P256.Signing.PrivateKey = .init()) throws { try pretend(.pretend(pin, by: key)) }
    func pretend(_ record: PINRecord?) throws { try update { $0 = State(record: record) } }
    #endif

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

    private func update(_ change: (inout State) throws -> Void) throws {
        try lock.withLock {
            var next = state
            try change(&next)
            try lists.write(name, ChaChaPoly.seal(JSONEncoder().encode(next), using: sealingKey).combined, takesAway: false)
            state = next
        }
    }
}

/// The person said yes to a new PIN and is typing it. Good for one, within 5 minutes.
public final class PINChange: @unchecked Sendable {
    public let until: ContinuousClock.Instant
    private let store: PINStore
    private let signer: Data, started: Date, changeKey: Data, changeSignature: Data
    private let lock = NSLock()
    /// Only here, and gone after the first use, on cancel, or when the time is up.
    private var secret: P256.Signing.PrivateKey?
    private var timer: Task<Void, Never>?

    fileprivate init(_ store: PINStore, secret: P256.Signing.PrivateKey, until: ContinuousClock.Instant, signer: Data, started: Date, changeKey: Data, changeSignature: Data) {
        self.store = store; self.secret = secret; self.until = until
        self.signer = signer; self.started = started; self.changeKey = changeKey; self.changeSignature = changeSignature
        timer = Task { [weak self] in
            try? await Task.sleep(until: until, clock: .continuous)
            self?.cancel()
        }
    }
    deinit { timer?.cancel() }

    /// The person doesn't want a new PIN after all. Nothing is saved.
    public func cancel() { lock.withLock { secret = nil } }

    /// Slow. False when it is too late, or it was used or cancelled: nothing is saved then, and the person starts again.
    public func finish(_ pin: String) throws -> Bool { try finish(pin, rounds: PINRecord.newRounds) }

    func finish(_ pin: String, rounds: Int, now: () -> Date = { .now }) throws -> Bool {
        guard PINRecord.isAllowed(pin) else { throw ChannelError.malformed }
        // The slow part comes first, so that a cancel or the end of the time still counts during it.
        let salt = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
        let publicKey = try PINRecord.key(pin, salt: salt, rounds: rounds).publicKey.x963Representation
        return try store.replace(now: now()) { changed in
            guard let secret = take() else { return nil }
            var record = PINRecord(salt: salt, rounds: rounds, publicKey: publicKey, changed: changed, signer: signer, started: started, changeKey: changeKey, changeSignature: changeSignature)
            record.signature = try secret.signature(for: Proof.pinRecord(record)).rawRepresentation
            return record
        }
    }

    private func take() -> P256.Signing.PrivateKey? {
        lock.withLock {
            defer { secret = nil }
            return ContinuousClock.now < until ? secret : nil
        }
    }
}

#if DEBUG
extension PINRecord {
    static func pretend(_ pin: String, by viewer: P256.Signing.PrivateKey = .init(), started: Date? = nil, changed: Date = .now, rounds: Int = 1000) throws -> PINRecord {
        let salt = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }, change = P256.Signing.PrivateKey(), started = started ?? changed
        let signer = viewer.publicKey.x963Representation, changeKey = change.publicKey.x963Representation
        var record = PINRecord(salt: salt, rounds: rounds, publicKey: try key(pin, salt: salt, rounds: rounds).publicKey.x963Representation, changed: changed, signer: signer, started: started, changeKey: changeKey,
                               changeSignature: try viewer.signature(for: Proof.pinChange(signer: signer, changeKey: changeKey, started: started)).rawRepresentation)
        record.signature = try change.signature(for: Proof.pinRecord(record)).rawRepresentation
        return record
    }
}
#endif

/// The viewer keys of the devices on the account's verified list, phones too. Whoever opens others takes over a PIN only when one of these signed it.
/// In memory: `AccountService` checks the saved list and says who is on it before the first opening.
public final class AccountKeys: @unchecked Sendable {
    private let lock = NSLock()
    private var keys: Set<Data> = []
    public init() {}
    public func become(_ keys: [Data]) { lock.withLock { self.keys = Set(keys) } }
    func contains(_ key: Data) -> Bool { lock.withLock { keys.contains(key) } }
}

public enum EnclaveSealer {
    /// A secret only this chip can work out, so a copied file is useless elsewhere.
    public static func key(_ name: String, in storage: any KeyStorage, chip: any Chip) throws -> SymmetricKey {
        try chip.secret(of: storage.blob(name) { try chip.newSealingKey() })
    }
}
