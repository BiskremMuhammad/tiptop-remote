import CryptoKit
import Foundation

public enum AccountError: LocalizedError, Equatable {
    case untrustedList, needsUpdate, notOnAccount, signInFailed, declined, expired, wrongRecoveryCode, onlyDevice, busy, offline, noAppleHere, noAccountHere, notDone, server(String)

    public var errorDescription: String? {
        switch self {
        case .untrustedList: "The list of your devices doesn't add up, so nothing was changed. If you didn't expect this, remove devices you don't know."
        case .needsUpdate: "Another of your devices runs a newer Tiptop. Update this one."
        case .notOnAccount: "This device isn't on your account any more. Sign in again to add it."
        case .signInFailed: "Signing in didn't work. Try again."
        case .declined: "The request was declined, so this device was not added."
        case .expired: "That took too long. Try again."
        case .wrongRecoveryCode: "That recovery code isn't right. Check it and try again."
        case .onlyDevice: "This is now your only device. Signing out deletes your account."
        case .busy: "Too many tries. Wait a minute, then try again."
        case .offline: "Can’t reach the Tiptop server. Check your internet connection."
        case .noAppleHere: "Signing in with Apple doesn't work here yet. Try another way."
        case .noAccountHere: "New accounts aren't open yet. Have one? Sign in as you did before."
        case .notDone: "That didn’t work. Try again."
        case .server: "The Tiptop server had a problem. Try again in a moment."
        }
    }
}

/// What a device says about itself. Signed and hashed as the exact bytes it wrote.
public struct DeviceRecord: Codable, Sendable, Equatable, Identifiable {
    public enum Platform: String, Codable, Sendable {
        case mac, windows, linux, ios, android
        /// Nil for phones, which only open others.
        public var system: HostSystem? {
            switch self { case .mac: .mac; case .windows: .windows; case .linux: .linux; case .ios, .android: nil }
        }
        public var canBeOpened: Bool { system != nil }
    }
    /// Needs a person for every signature.
    public var viewerKey: Data
    /// Signs unattended. On a computer it is also the host key.
    public var deviceKey: Data
    public var name: String
    public var platform: Platform
    public var look: String?

    public init(viewerKey: Data, deviceKey: Data, name: String, platform: Platform, look: String? = nil) {
        self.viewerKey = viewerKey; self.deviceKey = deviceKey; self.name = name.asDeviceName; self.platform = platform; self.look = look
    }
    public var id: String { Peer.id(of: deviceKey) }

    /// As a computer that this device can open. Nil for a phone.
    public var computer: Peer? { platform.system.map { Peer(key: deviceKey, name: name, look: look, system: $0) } }

    static func read(_ bytes: Data) throws -> DeviceRecord {
        guard bytes.count <= 1024, let record: DeviceRecord = bytes.readStrictly(), record.viewerKey != record.deviceKey,
              record.name.unicodeScalars.count <= 48, record.look?.unicodeScalars.count ?? 0 <= 24,
              (try? P256.Signing.PublicKey(x963Representation: record.viewerKey)) != nil,
              (try? P256.Signing.PublicKey(x963Representation: record.deviceKey)) != nil else { throw AccountError.untrustedList }
        return record
    }
}

public struct AccountEntry: Codable, Sendable, Equatable {
    struct Body: Codable {
        /// Kept as text so an action from a newer version can be told apart from a broken entry.
        var version: Int, account: String, sequence: Int, previous: Data, time: Int64, action: String
        var device: Data?, deviceId: String?, recoveryKey: Data?
    }
    public var body: Data
    public var signer: Data
    public var signature: Data

    init(body: Data, signer: Data, signature: Data) { self.body = body; self.signer = signer; self.signature = signature }

    init(account: String, sequence: Int, previous: Data, action: AccountLog.Action, device: Data? = nil, deviceID: String? = nil, recoveryKey: Data? = nil,
         signedBy key: any SigningKey, reason: String = "") async throws {
        body = try JSONEncoder().encode(Body(version: 1, account: account, sequence: sequence, previous: previous, time: Int64(Date.now.timeIntervalSince1970 * 1000),
                                             action: action.rawValue, device: device, deviceId: deviceID, recoveryKey: recoveryKey))
        signer = key.publicKey
        signature = try await key.sign(Self.message(body), reason: reason)
    }

    static func message(_ body: Data) -> Data { Data("tiptop account v1".utf8) + body }
    var hash: Data { Data(SHA256.hash(data: Data("tiptop entry v1".utf8) + body)) }
}

/// The signed list of the owner's devices. See packages/protocol/ACCOUNT.md. The server only stores it: every entry is checked here.
public struct AccountLog: Sendable, Equatable {
    enum Action: String { case start, add, remove, recovery, recover }
    static let maxDevices = 32

    public let account: String
    public private(set) var entries: [AccountEntry] = []
    public private(set) var devices: [DeviceRecord] = []
    private(set) var recoveryKey = Data()
    private var hashes: [Data] = []

    public init(account: String) { self.account = account }

    public init(account: String, entries: [AccountEntry]) throws {
        self.init(account: account)
        for entry in entries { try append(entry) }
    }

    var head: Data { hashes.last ?? Data(count: 32) }

    public mutating func append(_ entry: AccountEntry) throws {
        // The version first: a newer one may have other fields.
        struct Version: Decodable { var version: Int }
        guard entry.body.count <= 4096, let version = (try? entry.body.decoded(as: Version.self))?.version else { throw AccountError.untrustedList }
        guard version == 1 else { throw version > 1 ? AccountError.needsUpdate : .untrustedList }
        guard let body: AccountEntry.Body = entry.body.readStrictly() else { throw AccountError.untrustedList }
        guard body.account == account, body.sequence == entries.count, body.previous == head,
              isValid(entry.signature, of: AccountEntry.message(entry.body), by: entry.signer) else { throw AccountError.untrustedList }
        guard let action = Action(rawValue: body.action) else { throw AccountError.needsUpdate }
        guard (action == .start) == entries.isEmpty else { throw AccountError.untrustedList }

        let signedByOwner = devices.contains { $0.viewerKey == entry.signer }
        var next = devices
        switch action {
        case .start:
            let device = try newDevice(body, among: [])
            guard entry.signer == device.viewerKey else { throw AccountError.untrustedList }
            next = [device]
        case .add:
            guard signedByOwner, devices.count < Self.maxDevices else { throw AccountError.untrustedList }
            next.append(try newDevice(body, among: devices))
        case .remove:
            guard let index = devices.firstIndex(where: { $0.id == body.deviceId }), signedByOwner || entry.signer == devices[index].deviceKey else { throw AccountError.untrustedList }
            next.remove(at: index)
        case .recovery:
            guard signedByOwner else { throw AccountError.untrustedList }
        case .recover:
            guard entry.signer == recoveryKey else { throw AccountError.untrustedList }
            next = [try newDevice(body, among: devices)]
        }
        if action == .start || action == .recovery || action == .recover {
            guard let key = body.recoveryKey, key != recoveryKey, (try? P256.Signing.PublicKey(x963Representation: key)) != nil else { throw AccountError.untrustedList }
            recoveryKey = key
        }
        devices = next
        entries.append(entry)
        hashes.append(entry.hash)
    }

    private func newDevice(_ body: AccountEntry.Body, among others: [DeviceRecord]) throws -> DeviceRecord {
        guard let bytes = body.device else { throw AccountError.untrustedList }
        let device = try DeviceRecord.read(bytes)
        let taken = Set(others.flatMap { [$0.viewerKey, $0.deviceKey] })
        guard !taken.contains(device.viewerKey), !taken.contains(device.deviceKey) else { throw AccountError.untrustedList }
        return device
    }

    // MARK: Writing

    /// The next entry on top of this list.
    func entry(_ action: Action, device: Data? = nil, deviceID: String? = nil, recoveryKey: Data? = nil, signedBy key: any SigningKey, reason: String = "") async throws -> AccountEntry {
        try await AccountEntry(account: account, sequence: entries.count, previous: head, action: action, device: device, deviceID: deviceID, recoveryKey: recoveryKey, signedBy: key, reason: reason)
    }

    // MARK: Joining

    /// Whether this list goes on from the one the approving device showed, and adds exactly this device after it, for good.
    func continues(from head: Data, adding record: Data) -> Bool {
        guard let start = hashes.firstIndex(of: head), let device = try? DeviceRecord.read(record), devices.contains(device) else { return false }
        var isAdded = false
        for entry in entries[(start + 1)...] {
            guard let body: AccountEntry.Body = entry.body.readStrictly() else { return false }
            let addsIt = body.action == Action.add.rawValue && body.device == record
            // It was off the list again for a moment. Whoever brought it back isn't who approved it.
            if isAdded, addsIt || body.action == Action.recover.rawValue { return false }
            isAdded = isAdded || addsIt
        }
        return isAdded
    }
}

/// Both screens show the same six digits only if the server didn't put itself in the middle.
enum JoinCode {
    static func commitment(nonce: Data, record: Data) -> Data {
        Data(SHA256.hash(data: Data("tiptop join commit v1".utf8) + nonce + Data(SHA256.hash(data: record))))
    }
    static func digits(account: String, commitment: Data, answer: Data, head: Data, nonce: Data, record: Data) throws -> String {
        guard let id = Data(hex: account), id.count == 16, commitment.count == 32, answer.count == 32, head.count == 32, nonce.count == 32 else { throw AccountError.untrustedList }
        let hash = SHA256.hash(data: Data("tiptop join code v1".utf8) + id + commitment + answer + head + nonce + Data(SHA256.hash(data: record)))
        return String(format: "%06d", Int(hash.prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) } % 1_000_000))
    }
}

/// For when every device is lost. Shown once, never stored.
public struct RecoveryCode: Sendable, Equatable {
    static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
    let characters: String

    init() { characters = String((0..<25).map { _ in Self.alphabet.randomElement()! }) }

    public init?(typed: String) {
        let clean = typed.uppercased().filter { !$0.isWhitespace && $0 != "-" }.map { $0 == "O" ? "0" : $0 == "I" || $0 == "L" ? "1" : $0 }
        guard clean.count == 25, clean.allSatisfy(Self.alphabet.contains) else { return nil }
        characters = String(clean)
    }

    /// Five groups of five.
    public var groups: [String] { stride(from: 0, to: 25, by: 5).map { String(characters.dropFirst($0).prefix(5)) } }
    public var text: String { groups.joined(separator: "-") }

    var key: MemoryKey {
        for counter in UInt8.min...UInt8.max {
            let bytes = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: Data(characters.utf8)), info: Data("tiptop recovery key v1".utf8) + [counter], outputByteCount: 32)
            if let key = try? P256.Signing.PrivateKey(rawRepresentation: bytes.withUnsafeBytes { Data($0) }) { return MemoryKey(key: key) }
        }
        fatalError("Not reachable: one try in four billion fails")
    }
}

/// A key in memory. Only for the recovery code, whose key is made, used once and forgotten.
struct MemoryKey: SigningKey {
    let key: P256.Signing.PrivateKey
    var publicKey: Data { key.publicKey.x963Representation }
    func sign(_ message: Data, reason: String) async throws -> Data { try key.signature(for: message).rawRepresentation }
}

extension Data {
    static func random(_ count: Int) -> Data { SymmetricKey(size: .init(bitCount: count * 8)).withUnsafeBytes { Data($0) } }

    init?(hex: String) {
        let digits = Array(hex.utf8)
        guard digits.count % 2 == 0 else { return nil }
        self.init(capacity: digits.count / 2)
        for i in stride(from: 0, to: digits.count, by: 2) {
            guard let byte = UInt8(String(decoding: digits[i...i + 1], as: UTF8.self), radix: 16) else { return nil }
            append(byte)
        }
    }
}
