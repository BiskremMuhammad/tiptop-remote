import CryptoKit
import Foundation
import LocalAuthentication
import Testing
@testable import RemoteKit

/// Stands in for the Secure Enclave wherever a key is damaged, foreign, swapped or not a key at all. Remembers all it was given.
final class PretendChip: Chip, @unchecked Sendable {
    private var keys: [Data: (key: P256.Signing.PrivateKey, asks: Bool)] = [:], sealing: [Data: SymmetricKey] = [:]
    private(set) var given: [Data] = []
    /// What it says to every key, for as long as it is set.
    var answers: Error?
    var isLocked = false
    /// Runs when it gets a key, before it answers. The Mac could go down right then.
    var whenGiven: () -> Void = {}

    static let damaged = NSError(domain: "CryptoTokenKit", code: -3)
    static let locked = NSError(domain: "CryptoTokenKit", code: -1, userInfo: [NSUnderlyingErrorKey: NSError(domain: NSOSStatusErrorDomain, code: Int(errSecInteractionNotAllowed))])

    private func blob() -> Data { Data((0..<324).map { _ in UInt8.random(in: 0...255) }) }
    private func take<Key>(_ blob: Data, _ keys: [Data: Key]) throws -> Key {
        given.append(blob)
        whenGiven()
        if let answers { throw answers }
        guard let key = keys[blob] else { throw Self.damaged }
        return key
    }

    func newSigningKey(_ protection: EnclaveKey.Protection) throws -> Data { let new = blob(); keys[new] = (.init(), protection == .userPresence); return new }
    func newSealingKey() throws -> Data { let new = blob(); sealing[new] = SymmetricKey(size: .bits256); return new }
    func publicKey(of blob: Data) throws -> Data { try take(blob, keys).key.publicKey.x963Representation }
    func secret(of blob: Data) throws -> SymmetricKey { try take(blob, sealing) }
    func sign(_ message: Data, with blob: Data, _ context: LAContext) throws -> Data {
        let (key, asks) = try take(blob, keys)
        if asks, isLocked { throw Self.locked }
        if asks, context.interactionNotAllowed { throw LAError(.notInteractive) }
        return try key.signature(for: message).rawRepresentation
    }
}

@Suite struct FreshKeysOnlyTests {
    @Test func aKeyThatWasNotMadeHereNeverReachesTheChip() throws {
        let inner = PretendChip(), chip = FreshKeysOnly(instead: inner), nobody = LAContext()
        let mine = try chip.newSigningKey(.deviceOnly), sealing = try chip.newSealingKey(), foreign = try inner.newSigningKey(.deviceOnly)
        _ = try chip.sign(Data(), with: mine, nobody); _ = try chip.publicKey(of: mine); _ = try chip.secret(of: sealing)
        var changed = mine; changed[100] ^= 1
        for bad in [changed, foreign, mine.prefix(300), Data(), Data("text".utf8)] {
            #expect(throws: FreshKeysOnly.NotMadeHere.self) { try chip.publicKey(of: bad) }
            #expect(throws: FreshKeysOnly.NotMadeHere.self) { try chip.sign(Data(), with: bad, nobody) }
            #expect(throws: FreshKeysOnly.NotMadeHere.self) { try chip.secret(of: bad) }
        }
        #expect(inner.given == [mine, mine, sealing])
    }
}
