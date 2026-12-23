import CryptoKit
import Foundation
import Testing
@testable import RemoteKit

@Suite struct PINTests {
    let hostKey = SoftwareKey(), viewerKey = SoftwareKey(), deviceKey = SoftwareKey()
    let devices: PeerStore, hosts: PeerStore
    init() throws {
        devices = try temporaryStore(); hosts = try temporaryStore()
        _ = try devices.trust(key: viewerKey.publicKey, name: "Pro", deviceKey: deviceKey.publicKey)
        _ = try hosts.trust(key: hostKey.publicKey, name: "Air")
    }

    /// The biometric prompt was dismissed.
    struct Dismissed: SigningKey {
        let publicKey: Data
        func sign(_ message: Data, reason: String) async throws -> Data { throw IdentityError.cancelled }
    }
    final class Answers: @unchecked Sendable {
        private let lock = NSLock(); private var left: [PINAnswer]; private var seen: [PINQuestion] = []
        init(_ answers: [PINAnswer]) { left = answers }
        var questions: [PINQuestion] { lock.withLock { seen } }
        func next(_ question: PINQuestion) -> PINAnswer { lock.withLock { seen.append(question); return left.isEmpty ? .cancel : left.removeFirst() } }
    }

    func open(host pin: PINStore, viewer own: PINStore? = nil, key: (any SigningKey)? = nil, device: SoftwareKey? = nil, _ answers: Answers) async throws -> (host: Error?, viewer: Error?) {
        let (near, far) = try await connectedPair()
        let host = HostAuthenticator(key: hostKey, name: "Air", devices: devices, pin: pin, timeout: .seconds(10)) { _ in nil }
        let viewer = ViewerAuthenticator(key: key ?? Dismissed(publicKey: viewerKey.publicKey), deviceKey: device ?? deviceKey, name: "Pro", hosts: hosts,
                                         pin: try own ?? temporaryPINs(), timeout: .seconds(10), askPIN: { _, question in answers.next(question) }, confirmCode: { _, _ in false })
        func failure(_ work: () async throws -> (SecureChannel, Peer)) async -> Error? { do { _ = try await work(); return nil } catch { return error } }
        async let h = failure { try await host.authenticate(far) }
        async let v = failure { try await viewer.authenticate(near, expected: hostKey.publicKey) }
        return await (h, v)
    }
    func isDenied(_ error: Error?, _ reason: DenialReason) -> Bool { if case AuthError.denied(let actual)? = error { actual == reason } else { false } }

    @Test func theRightPINOpensAfterTheBiometricIsDismissed() async throws {
        let answers = Answers([.pin("246810")])
        let result = try await open(host: temporaryPINs("246810"), answers)
        #expect(result.host == nil && result.viewer == nil)
        #expect(answers.questions == [.first])
    }

    @Test func thePINIsNeverAskedWhenTheBiometricWorks() async throws {
        let answers = Answers([])
        let result = try await open(host: temporaryPINs("246810"), key: viewerKey, answers)
        #expect(result.host == nil && result.viewer == nil && answers.questions.isEmpty)
    }

    @Test func everyOpenAsksForThePINAgain() async throws {
        let pin = try temporaryPINs("246810")
        for _ in 1...3 {
            let answers = Answers([.pin("246810")])
            _ = try await open(host: pin, answers)
            #expect(answers.questions.count == 1)
        }
    }

    @Test func aWrongPINCanBeRetriedAndCountsDown() async throws {
        let pin = try temporaryPINs("246810"), answers = Answers([.pin("111111"), .pin("222222"), .pin("246810")])
        let result = try await open(host: pin, answers)
        #expect(result.host == nil && result.viewer == nil)
        #expect(answers.questions == [.first, .wrong(left: 4, differs: false), .wrong(left: 3, differs: false)])
    }

    @Test func fiveWrongPINsTurnItOffUntilTheBiometric() async throws {
        let pin = try temporaryPINs("246810")
        // Spread over connections: reconnecting must not give more guesses.
        _ = try await open(host: pin, Answers([.pin("000001"), .pin("000002")]))
        let last = try await open(host: pin, Answers([.pin("000003"), .pin("000004"), .pin("000005"), .pin("246810")]))
        #expect(isDenied(last.host, .pinLocked) && isDenied(last.viewer, .pinLocked))
        #expect(isDenied(try await open(host: pin, Answers([.pin("246810")])).viewer, .pinLocked))
        #expect(try await open(host: pin, key: viewerKey, Answers([])).host == nil)
        #expect(try await open(host: pin, Answers([.pin("246810")])).host == nil)
    }

    @Test func wrongTriesSurviveARestart() throws {
        let key = SymmetricKey(size: .bits256), file = URL.temporaryDirectory.appending(path: "tiptop-tests/\(UUID().uuidString).pin")
        let store = try temporaryPINs("246810", key: key, file: file)
        for left in [4, 3, 2, 1] { #expect(try store.check(Data(count: 32), for: Data()) == .wrong(left: left)) }
        let reopened = try PINStore(file: file, sealingKey: key)
        #expect(try reopened.check(Data(count: 32), for: Data()) == .locked)
        #expect(reopened.isLocked)
        #expect(throws: (any Error).self) { try PINStore(file: file, sealingKey: SymmetricKey(size: .bits256)) }
    }

    @Test func thePINAloneIsNotEnough() async throws {
        let pin = try temporaryPINs("246810")
        // A copied public key, the right PIN, but not the trusted device.
        #expect(isDenied(try await open(host: pin, device: SoftwareKey(), Answers([.pin("246810")])).host, .badSignature))
        try devices.remove(key: viewerKey.publicKey)
        #expect(isDenied(try await open(host: pin, Answers([.pin("246810")])).host, .unknownDevice))
        #expect(!pin.isLocked)
    }

    @Test func withoutAPINThereIsNoPINDoor() async throws {
        #expect(isDenied(try await open(host: temporaryPINs(), Answers([.pin("246810")])).viewer, .pinNotSet))
    }

    @Test func aBiometricOpenSpreadsTheNewestPINBothWays() async throws {
        let old = try temporaryPINs(), new = try temporaryPINs(), empty = try temporaryPINs()
        try old.adopt(PINRecord(pin: "111111", changed: .now.addingTimeInterval(-60), rounds: 1000))
        try new.adopt(PINRecord(pin: "222222", rounds: 1000))
        _ = try await open(host: old, viewer: new, key: viewerKey, Answers([]))
        #expect(old.record == new.record)
        _ = try await open(host: old, viewer: empty, key: viewerKey, Answers([]))
        #expect(empty.record == new.record)
    }

    @Test func aPINOpenNeverSpreadsAPIN() async throws {
        let old = try temporaryPINs(), new = try temporaryPINs("222222")
        try old.adopt(PINRecord(pin: "111111", changed: .now.addingTimeInterval(-60), rounds: 1000))
        let before = old.record, answers = Answers([.pin("222222"), .pin("111111")])
        #expect(try await open(host: old, viewer: new, answers).host == nil)
        #expect(old.record == before && answers.questions.last == .wrong(left: 4, differs: true))
    }

    @Test func onlySixDigitsAreAllowed() {
        #expect(PINRecord.isAllowed("012345"))
        for bad in ["", "12345", "1234567", "12345a", "١٢٣٤٥٦"] { #expect(!PINRecord.isAllowed(bad)) }
    }

    /// The answer comes from Python, so other platforms stretch the PIN the same way.
    @Test func stretchingMatchesPythonsHashlib() throws {
        #expect(try PINRecord.stretch("246810", salt: Data(0..<16), rounds: 1000).hex == "5f24ead33ae7a13106e8b40eee798dbef1c6ee6e35904e51c3b8dfd32a7d3f24")
    }
}
