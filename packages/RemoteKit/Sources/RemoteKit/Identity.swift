import CryptoKit
import Foundation
import LocalAuthentication
import os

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
    #if os(macOS)
    public static let name = "Touch ID"
    #else
    private struct Known: Sendable { var name: String, isUsable: Bool }
    private static let known = OSAllocatedUnfairLock(initialState: Known(name: expected(on: model), isUsable: true))
    public static var name: String { known.withLock { $0.name } }
    /// For a button. Without the biometric, the system asks for the passcode.
    public static var use: String { known.withLock { $0.isUsable ? "Use \($0.name)" : "Use passcode" } }

    private static var model: String {
        if let pretended = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return pretended }
        var system = utsname()
        uname(&system)
        return withUnsafeBytes(of: &system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    private static let service = SlowCall<Bool>("Biometric") {
        let context = LAContext()
        // The type is only known after asking.
        let isUsable = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        let name = switch context.biometryType { case .faceID: "Face ID"; case .touchID: "Touch ID"; case .opticID: "Optic ID"; default: "your passcode" }
        known.withLock { $0 = Known(name: name, isUsable: isUsable) }
        return isUsable
    }

    /// Whether it can be used now. Nil when the system hasn't said so within `limit` seconds: under load its service has taken minutes.
    @discardableResult public static func isUsable(within limit: TimeInterval) async -> Bool? { await service.answer(within: limit) }
    #endif

    /// Until the system has answered. All with iOS 17 or newer; one we don't know has what its family usually has.
    static func expected(on model: String) -> String {
        let numbers = model.split { !$0.isNumber }.compactMap { Int($0) }
        guard numbers.count == 2 else { return "Face ID" }
        let kind = (numbers[0], numbers[1])
        if model.hasPrefix("iPhone") { return kind == (12, 8) || kind == (14, 6) ? "Touch ID" : "Face ID" }
        switch kind {
        // The iPad Pros.
        case (8, _), (13, 4...11), (14, 3...6), (16, 3...6), (17, 1...4): return "Face ID"
        default: return "Touch ID"
        }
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
    private let chip: any Chip

    public init(_ name: String, in storage: any KeyStorage, protection: Protection, chip: any Chip) throws {
        self.protection = protection; self.chip = chip
        blob = try storage.blob(name, check: { try Self.check($0, protection, chip) }) { try chip.newSigningKey(protection) }
        publicKey = try chip.publicKey(of: blob)
    }
    /// `blob` is one that this chip has just made.
    init(_ blob: Data, protection: Protection, chip: any Chip) throws {
        self.protection = protection; self.chip = chip; self.blob = blob
        publicKey = try chip.publicKey(of: blob)
    }

    /// Fails when the chip can't use the key. Never prompts, and gets no signature from a key that needs a person:
    /// the chip then only says that it needs one, which it doesn't say about a key it can't use.
    private static func check(_ blob: Data, _ protection: Protection, _ chip: any Chip) throws {
        let nobody = LAContext()
        nobody.interactionNotAllowed = true
        defer { nobody.invalidate() }
        do { _ = try chip.sign(Data("tiptop key check v1".utf8), with: blob, nobody) }
        catch let error as LAError where protection == .userPresence && error.code == .notInteractive { return }
        if protection == .userPresence { throw IdentityError.unguarded }
    }

    public func sign(_ message: Data, reason: String) async throws -> Data {
        // A new context every time: reusing one would let a second signature skip the prompt.
        let context = LAContext()
        context.touchIDAuthenticationAllowableReuseDuration = 0
        defer { context.invalidate() }
        let dismiss = Dismiss(context: context)
        if protection == .userPresence {
            OwnQuestion.begin()
            defer { OwnQuestion.end() }
            do {
                // Cancelling the task takes the prompt off the screen, for "Use PIN instead".
                _ = try await withTaskCancellationHandler {
                    try await context.evaluateAccessControl(protection.accessControl(), operation: .useKeySign, localizedReason: OwnQuestion.text(reason))
                } onCancel: { dismiss.context.invalidate() }
            } catch let error as LAError where [.userCancel, .appCancel, .systemCancel, .authenticationFailed, .invalidContext, .userFallback].contains(error.code) {
                throw IdentityError.cancelled
            }
        }
        return try sign(message, context: context)
    }

    func sign(_ message: Data, context: LAContext) throws -> Data { try chip.sign(message, with: blob, context) }
}

extension EnclaveKey.Protection {
    func accessControl() throws -> SecAccessControl {
        var error: Unmanaged<CFError>?
        let (accessible, flags): (CFString, SecAccessControlCreateFlags) = switch self {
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
    /// `whileUnlocked`: on a phone nothing can read or write the file while it is locked.
    func writePrivately(to file: URL, whileUnlocked: Bool = false) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        #if os(iOS)
        try write(to: file, options: whileUnlocked ? [.atomic, .completeFileProtection] : .atomic)
        #else
        try write(to: file, options: .atomic)
        #endif
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}

/// `LAContext.invalidate` may be called from any thread.
private struct Dismiss: @unchecked Sendable { let context: LAContext }
