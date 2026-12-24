import CryptoKit
import Foundation
import LocalAuthentication

/// What is needed of the Secure Enclave. Its keys are blobs that only work in the chip that made them.
///
/// Damaged key data in the real chip has crashed a whole Mac, twice. So whoever hands it a blob names the chip, and tests that need a
/// damaged or foreign key use a pretend one.
public protocol Chip: Sendable {
    func newSigningKey(_ protection: EnclaveKey.Protection) throws -> Data
    func publicKey(of blob: Data) throws -> Data
    func sign(_ message: Data, with blob: Data, _ context: LAContext) throws -> Data
    func newSealingKey() throws -> Data
    func secret(of blob: Data) throws -> SymmetricKey
}

public struct SecureEnclaveChip: Chip {
    public init() throws { guard SecureEnclave.isAvailable else { throw IdentityError.noSecureEnclave } }

    public func newSigningKey(_ protection: EnclaveKey.Protection) throws -> Data {
        try SecureEnclave.P256.Signing.PrivateKey(accessControl: protection.accessControl()).dataRepresentation
    }
    public func publicKey(of blob: Data) throws -> Data {
        try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: blob).publicKey.x963Representation
    }
    public func sign(_ message: Data, with blob: Data, _ context: LAContext) throws -> Data {
        try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: blob, authenticationContext: context).signature(for: message).rawRepresentation
    }
    public func newSealingKey() throws -> Data {
        try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: EnclaveKey.Protection.deviceOnly.accessControl()).dataRepresentation
    }
    public func secret(of blob: Data) throws -> SymmetricKey {
        let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: blob)
        return try key.sharedSecretFromKeyAgreement(with: key.publicKey)
            .hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(), sharedInfo: Data("tiptop storage v1".utf8), outputByteCount: 32)
    }
}
