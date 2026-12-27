import CryptoKit
import Foundation
import Testing
@testable import RemoteKit

@Suite(.timeLimit(.minutes(1))) struct PINTests {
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
                                         pin: try own ?? sameAs(pin), wallpapers: nil, timeout: .seconds(10), askPIN: { _, question in answers.next(question) }, confirmCode: { _, _ in false })
        func failure(_ work: () async throws -> (SecureChannel, Peer)) async -> Error? { do { _ = try await work(); return nil } catch { return error } }
        async let h = failure { try await host.authenticate(far) }
        async let v = failure { try await viewer.authenticate(near, picked: .known(hostKey.publicKey, name: "Air")) }
        return await (h, v)
    }
    /// After any biometric open, both sides hold the same record.
    func sameAs(_ other: PINStore) throws -> PINStore { let store = try temporaryPINs(); try store.adopt(other.record); return store }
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
        #expect(answers.questions == [.first, .wrong(left: 4), .wrong(left: 3)])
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

    /// The lock of the phone app counts here, the computer counts there.
    @Test func wrongTriesAtThePhonesLockDoNotKeepItFromOpeningAComputer() async throws {
        let host = try temporaryPINs("246810"), phone = try sameAs(host)
        for _ in 1...5 { _ = await phone.isThePIN("000000") }
        #expect(phone.isLocked && !host.isLocked)
        let result = try await open(host: host, viewer: phone, Answers([.pin("246810")]))
        #expect(result.host == nil && result.viewer == nil)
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
        #expect(isDenied(try await open(host: temporaryPINs(), viewer: temporaryPINs("246810"), Answers([.pin("246810")])).viewer, .pinNotSet))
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
        let before = old.record, answers = Answers([.pin("222222")])
        // The new PIN must not even be proved to a computer that only knows the old one.
        let result = try await open(host: old, viewer: new, answers)
        #expect { if let error = result.viewer { throw error } } throws: { if case AuthError.pinDiffers = $0 { true } else { false } }
        #expect(old.record == before && answers.questions.isEmpty)
    }

    @Test func theStoredRecordCannotStandInForThePIN() throws {
        let store = try temporaryPINs("246810"), record = store.record!, message = Data("open".utf8)
        #expect((try? P256.Signing.PrivateKey(x963Representation: record.publicKey)) == nil)
        #expect(try store.check(record.proof("246811", for: message), for: message) == .wrong(left: 4))
        #expect(try store.check(record.proof("246810", for: Data("other".utf8)), for: message) == .wrong(left: 3))
        #expect(try store.check(record.proof("246810", for: message), for: message) == .right)
    }

    @Test func aNewPINBeatsOneFromAClockThatRunsAhead() throws {
        let store = try temporaryPINs(), ahead = try PINRecord(pin: "111111", changed: .now.addingTimeInterval(200), rounds: 1000)
        try store.adopt(ahead)
        try store.set("246810")
        let mine = store.record
        try store.adopt(ahead)
        #expect(store.record == mine && mine != ahead)
        try store.adopt(PINRecord(pin: "111111", changed: .now.addingTimeInterval(3600), rounds: 1000))
        #expect(store.record == mine)
    }

    /// A fake computer on the network answers "accepted" with its own PIN before anyone compared codes.
    @Test func aFakeComputerCannotPlantAPIN() async throws {
        let (near, far) = try await connectedPair(), own = try temporaryPINs(), fake = SoftwareKey()
        let attacker = Task {
            let channel = try await SecureChannel.accept(over: far)
            try channel.send(.hostAuth, json: HostAuth(name: "Air", key: fake.publicKey, signature: await fake.sign(Proof.host(channel), reason: "")))
            _ = try await channel.receive()
            try channel.send(.accepted, json: Accepted(pin: PINRecord(pin: "666666", rounds: 1000)))
            _ = try await channel.receive()
        }
        let viewer = ViewerAuthenticator(key: viewerKey, deviceKey: deviceKey, name: "Pro", hosts: hosts, pin: own, wallpapers: nil, timeout: .seconds(5),
                                         askPIN: { _, _ in .cancel }, confirmCode: { _, _ in try? await Task.sleep(for: .seconds(4)); return false })
        await #expect(throws: (any Error).self) { _ = try await viewer.authenticate(near, picked: .new(id: Peer.id(of: fake.publicKey))) }
        #expect(!own.isSet && hosts.peer(withKey: fake.publicKey) == nil && viewerKey.used.value == 0)
        attacker.cancel()
    }

    @Test func allowingAfterTheTimeIsUpAddsNobody() async throws {
        // The question has to be there before the time is up. When a slow Mac misses that, nobody was asked, and it has more time.
        for limit in [Duration.seconds(3), .seconds(20)] {
            let (near, far) = try await connectedPair(), fresh = try temporaryStore(), asked = Counter(), dismissed = Counter()
            let host = HostAuthenticator(key: hostKey, name: "Air", devices: fresh, pin: try temporaryPINs(), timeout: limit) { _ in
                asked.increment()
                do { try await Task.sleep(for: .seconds(30)) } catch { dismissed.increment() }
                return true
            }
            let viewer = ViewerAuthenticator(key: viewerKey, deviceKey: deviceKey, name: "Pro", hosts: try temporaryStore(), pin: try temporaryPINs(),
                                             wallpapers: nil, askPIN: { _, _ in .cancel }, confirmCode: { _, _ in true })
            async let v: Void = { _ = try? await viewer.authenticate(near, picked: .new(id: Peer.id(of: hostKey.publicKey))) }()
            await #expect(throws: (any Error).self) { _ = try await host.authenticate(far) }
            await v
            #expect(fresh.all.isEmpty)
            guard asked.value == 1 else { continue }
            #expect(dismissed.value == 1)
            return
        }
        Issue.record("The question never came")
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
