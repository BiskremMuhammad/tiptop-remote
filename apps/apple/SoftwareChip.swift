#if DEBUG
import CryptoKit
import Foundation
import LocalAuthentication
import RemoteKit

/// Debug copies on a Mac, the iPhone simulator included, keep their keys in files that any program can change, and damaged key data in the
/// real chip has crashed a whole Mac. So their keys are software, and the chip never gets anything from them. `EnclaveKey` still asks for the person.
struct SoftwareChip: Chip {
    struct NotOurs: LocalizedError {
        var errorDescription: String? { "The saved keys of this Debug copy are damaged or come from an older one. Move its folder, “Tiptop Debug” in “Application Support”, to the Trash, then try again." }
    }
    private func read(_ blob: Data) throws -> P256.Signing.PrivateKey {
        do { return try .init(rawRepresentation: blob) } catch { throw NotOurs() }
    }
    func newSigningKey(_ protection: EnclaveKey.Protection) throws -> Data { P256.Signing.PrivateKey().rawRepresentation }
    func publicKey(of blob: Data) throws -> Data { try read(blob).publicKey.x963Representation }
    func sign(_ message: Data, with blob: Data, _ context: LAContext) throws -> Data { try read(blob).signature(for: message).rawRepresentation }
    func newSealingKey() throws -> Data { try newSigningKey(.deviceOnly) }
    func secret(of blob: Data) throws -> SymmetricKey { SymmetricKey(data: SHA256.hash(data: try read(blob).rawRepresentation)) }
}
#endif
