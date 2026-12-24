import CoreGraphics
import CryptoKit
import Foundation
import LocalAuthentication
#if canImport(RemoteKit)
import RemoteKit
#endif

/// The only way a test gets to the real chip. It hands over nothing but keys that this chip made for this very test, byte for byte:
/// damaged key data has crashed a whole Mac, twice. `make test` refuses to run when another test file names the real chip.
struct FreshKeysOnly: Chip {
    struct NotMadeHere: Error {}
    private final class Made: @unchecked Sendable {
        private let lock = NSLock(); private var blobs: Set<Data> = []
        func add(_ blob: Data) -> Data { lock.withLock { _ = blobs.insert(blob) }; return blob }
        func check(_ blob: Data) throws -> Data { guard lock.withLock({ blobs.contains(blob) }) else { throw NotMadeHere() }; return blob }
    }
    private let chip: any Chip, made = Made()
    init() throws { chip = try SecureEnclaveChip() }
    /// To test the guard itself without the real chip.
    init(instead chip: any Chip) { self.chip = chip }

    func newSigningKey(_ protection: EnclaveKey.Protection) throws -> Data { made.add(try chip.newSigningKey(protection)) }
    func newSealingKey() throws -> Data { made.add(try chip.newSealingKey()) }
    func publicKey(of blob: Data) throws -> Data { try chip.publicKey(of: made.check(blob)) }
    func sign(_ message: Data, with blob: Data, _ context: LAContext) throws -> Data { try chip.sign(message, with: made.check(blob), context) }
    func secret(of blob: Data) throws -> SymmetricKey { try chip.secret(of: made.check(blob)) }

    static var isThere: Bool { SecureEnclave.isAvailable }
    #if os(macOS)
    /// Then the chip refuses keys that need a person, whatever the code does.
    static var isLocked: Bool { (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false }
    #else
    static let isLocked = false
    #endif
}
