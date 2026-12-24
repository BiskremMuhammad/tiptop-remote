import CryptoKit
import Foundation
import LocalAuthentication

public protocol SigningKey: Sendable {
    /// P-256, X9.63 (65 bytes).
    var publicKey: Data { get }
    /// ECDSA over SHA-256, raw r|s (64 bytes). `reason` completes "Tiptop is trying to …" in the system prompt.
    func sign(_ message: Data, reason: String) async throws -> Data
}

public enum IdentityError: LocalizedError, Equatable {
    case noSecureEnclave, cancelled
    /// The system keychain refused.
    case keychain(OSStatus)
    /// This Mac had keys, and they are gone.
    case keysLost
    /// A key that must ask for its owner signs without. Tiptop never makes one like that.
    case unguarded

    public var errorDescription: String? {
        switch self {
        case .noSecureEnclave: "This device has no Secure Enclave, so Tiptop can't protect its key."
        case .cancelled: "Not unlocked, so nothing was opened."
        case .keychain(let status): "macOS didn't let Tiptop use its keys (\(status)). Install the newest Tiptop Remote or restart this Mac, then open Tiptop again."
        case .keysLost: "The keys of this Mac are gone. That happens on a new Mac, or one restored from a backup. To start over, move the folder “Tiptop” from “Application Support” in your Library to the Trash. Then open Tiptop and add this Mac like a new one."
        case .unguarded: "The key that opens your other devices doesn't ask for you, so Tiptop won't use it. Other software may have put it there."
        }
    }
}

/// What this device calls its biometric, for sentences.
public enum Biometric {
    public static var name: String {
        #if os(macOS)
        "Touch ID"
        #else
        let context = LAContext()
        // The type is only known after asking.
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        return switch context.biometryType { case .faceID: "Face ID"; case .touchID: "Touch ID"; case .opticID: "Optic ID"; default: "your passcode" }
        #endif
    }
}

/// A key that never leaves this device's Secure Enclave. What is stored is only a blob this one chip can use.
public struct EnclaveKey: SigningKey {
    public enum Protection: Sendable {
        /// Face ID / Touch ID, falling back to the device passcode or password, for every signature. Enforced by the chip, not by our code.
        case userPresence
        /// Signs unattended. Used by a host to prove it is the same computer as before.
        case deviceOnly
    }

    public let publicKey: Data
    private let blob: Data
    private let protection: Protection

    public init(_ name: String, in storage: any KeyStorage, protection: Protection) throws {
        guard SecureEnclave.isAvailable else { throw IdentityError.noSecureEnclave }
        self.protection = protection
        blob = try storage.blob(name, works: { try Self.works($0, protection) }) {
            try SecureEnclave.P256.Signing.PrivateKey(accessControl: Self.accessControl(protection)).dataRepresentation
        }
        publicKey = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: blob).publicKey.x963Representation
    }

    /// Whether this chip can use the key. Never prompts, and gets no signature from a key that needs a person:
    /// the chip then only says that it needs one, which it doesn't say about a key it can't use.
    private static func works(_ blob: Data, _ protection: Protection) throws -> Bool {
        let nobody = LAContext()
        nobody.interactionNotAllowed = true
        defer { nobody.invalidate() }
        do {
            _ = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: blob, authenticationContext: nobody).signature(for: Data("tiptop key check v1".utf8))
        } catch { return protection == .userPresence && (error as? LAError)?.code == .notInteractive }
        if protection == .userPresence { throw IdentityError.unguarded }
        return true
    }

    public func sign(_ message: Data, reason: String) async throws -> Data {
        // A new context every time: reusing one would let a second signature skip the prompt.
        let context = LAContext()
        context.touchIDAuthenticationAllowableReuseDuration = 0
        defer { context.invalidate() }
        let dismiss = Dismiss(context: context)
        if protection == .userPresence {
            do {
                // Cancelling the task takes the prompt off the screen, for "Use PIN instead".
                _ = try await withTaskCancellationHandler {
                    try await context.evaluateAccessControl(Self.accessControl(protection), operation: .useKeySign, localizedReason: reason)
                } onCancel: { dismiss.context.invalidate() }
            } catch let error as LAError where [.userCancel, .appCancel, .systemCancel, .authenticationFailed, .invalidContext, .userFallback].contains(error.code) {
                throw IdentityError.cancelled
            }
        }
        return try sign(message, context: context)
    }

    func sign(_ message: Data, context: LAContext) throws -> Data {
        try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: blob, authenticationContext: context)
            .signature(for: message).rawRepresentation
    }

    private static func accessControl(_ protection: Protection) throws -> SecAccessControl {
        var error: Unmanaged<CFError>?
        let (accessible, flags): (CFString, SecAccessControlCreateFlags) = switch protection {
        case .userPresence: (kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage, .userPresence])
        case .deviceOnly: (kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, .privateKeyUsage)
        }
        guard let control = SecAccessControlCreateWithFlags(nil, accessible, flags, &error) else { throw error!.takeRetainedValue() }
        return control
    }
}

func isValid(_ signature: Data, of message: Data, by publicKey: Data) -> Bool {
    guard let key = try? P256.Signing.PublicKey(x963Representation: publicKey),
          let signature = try? P256.Signing.ECDSASignature(rawRepresentation: signature) else { return false }
    return key.isValidSignature(signature, for: message)
}

extension Data {
    func writePrivately(to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}

/// `LAContext.invalidate` may be called from any thread.
private struct Dismiss: @unchecked Sendable { let context: LAContext }
