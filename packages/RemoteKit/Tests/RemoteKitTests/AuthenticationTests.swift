import CryptoKit
import Foundation
import LocalAuthentication
import Testing
@testable import RemoteKit

@Suite(.timeLimit(.minutes(1))) struct AuthenticationTests {
    let hostKey = SoftwareKey(), viewerKey = SoftwareKey()
    let deviceKey = SoftwareKey()
    let devices: PeerStore, hosts: PeerStore, hostPIN: PINStore, viewerPIN: PINStore
    init() throws { devices = try temporaryStore(); hosts = try temporaryStore(); hostPIN = try temporaryPINs(); viewerPIN = try temporaryPINs() }

    func host(key: SoftwareKey? = nil, timeout: Duration = .seconds(10), approve: @escaping @Sendable (HostAuthenticator.PairingPrompt) async -> Bool? = { _ in nil }) -> HostAuthenticator {
        HostAuthenticator(key: key ?? hostKey, name: "Air", devices: devices, pin: hostPIN, timeout: timeout, approve: approve)
    }
    func viewer(key: (any SigningKey)? = nil, timeout: Duration = .seconds(10), confirm: @escaping @Sendable (String, String) async -> Bool = { _, _ in true }) -> ViewerAuthenticator {
        ViewerAuthenticator(key: key ?? viewerKey, deviceKey: deviceKey, name: "Pro", hosts: hosts, pin: viewerPIN, wallpapers: nil, timeout: timeout, askPIN: { _, _ in .cancel }, confirmCode: confirm)
    }
    /// Runs both ends and returns each side's result.
    func meet(_ host: HostAuthenticator, _ viewer: ViewerAuthenticator, expected: Data? = nil) async throws -> (host: Result<Peer, Error>, viewer: Result<Peer, Error>) {
        let (near, far) = try await connectedPair()
        async let h = result { try await host.authenticate(far) }
        async let v = result { try await viewer.authenticate(near, picked: expected.map { .known($0, name: "Air") } ?? .new(id: Peer.id(of: host.key.publicKey))) }
        return await (h, v)
    }
    func result(_ work: () async throws -> (SecureChannel, Peer)) async -> Result<Peer, Error> {
        do { let (channel, peer) = try await work(); _ = channel; return .success(peer) } catch { return .failure(error) }
    }
    func trustEachOther() throws {
        _ = try devices.trust(key: viewerKey.publicKey, name: "Pro")
        _ = try hosts.trust(key: hostKey.publicKey, name: "Air")
    }

    @Test func pairingShowsTheSameCodeAndRemembersBothSides() async throws {
        let codes = Codes()
        let outcome = try await meet(host { codes.add($0.code); return true }, viewer { codes.add($1); return true })
        #expect(try outcome.host.get().name == "Pro")
        #expect(try outcome.viewer.get().name == "Air")
        #expect(codes.all.count == 2 && Set(codes.all).count == 1 && codes.all[0].count == 6)
        #expect(devices.peer(withKey: viewerKey.publicKey) != nil && hosts.peer(withKey: hostKey.publicKey) != nil)
    }

    /// The name the owner gave a device is only for this list. The key stays the one that counts, and nothing the device says changes the name.
    @Test func theOwnersNameForAPairedDeviceStays() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "tiptop-tests/\(UUID().uuidString).json"), devices = try PeerStore(file: file)
        let host = HostAuthenticator(key: hostKey, name: "Air", devices: devices, pin: hostPIN, timeout: .seconds(10)) { _ in true }
        _ = try await meet(host, viewer()).host.get()
        let before = try #require(devices.all.first), listed = SoftwareKey()
        try devices.matchAccount([Peer(key: listed.publicKey, name: "Listed")])
        try devices.rename(key: viewerKey.publicKey, to: "  Mum\u{202E}’s phone ")
        try devices.rename(key: viewerKey.publicKey, to: " ")
        try devices.rename(key: listed.publicKey, to: "Mine")
        try devices.rename(key: SoftwareKey().publicKey, to: "Nobody")
        var after = before
        after.name = "Mum’s phone"
        #expect(devices.all.count == 2 && devices.peer(withKey: viewerKey.publicKey) == after && devices.peer(withKey: listed.publicKey)?.name == "Listed")

        // It opens this computer, then forgets it and pairs again. The question shows what it calls itself.
        #expect(try await meet(host, viewer(), expected: hostKey.publicKey).host.get().name == "Mum’s phone")
        try hosts.remove(key: hostKey.publicKey)
        let asked = Codes()
        let again = HostAuthenticator(key: hostKey, name: "Air", devices: devices, pin: hostPIN, timeout: .seconds(10)) { asked.add($0.deviceName); return true }
        #expect(try await meet(again, viewer()).host.get().name == "Mum’s phone" && asked.all == ["Pro"])
        #expect(try PeerStore(file: file).peer(withKey: viewerKey.publicKey)?.name == "Mum’s phone")
        // Once it was removed, it is a new one.
        try devices.remove(key: viewerKey.publicKey)
        #expect(try devices.trust(key: viewerKey.publicKey, name: "Pro").name == "Pro")
    }

    @Test func everyOpenAsksForAFreshSignature() async throws {
        try trustEachOther()
        for attempt in 1...3 {
            let outcome = try await meet(host(), viewer(), expected: hostKey.publicKey)
            _ = try outcome.host.get(); _ = try outcome.viewer.get()
            #expect(viewerKey.used.value == attempt)
        }
    }

    @Test func cancellingTheFingerprintOpensNothing() async throws {
        try trustEachOther()
        struct Cancelled: SigningKey {
            let publicKey: Data
            func sign(_ message: Data, reason: String) async throws -> Data { throw IdentityError.cancelled }
        }
        let outcome = try await meet(host(), viewer(key: Cancelled(publicKey: viewerKey.publicKey)), expected: hostKey.publicKey)
        #expect(throws: (any Error).self) { try outcome.host.get() }
        #expect(throws: IdentityError.cancelled) { try outcome.viewer.get() }
    }

    @Test func knowingThePublicKeyIsNotEnough() async throws {
        try trustEachOther()
        struct Impostor: SigningKey {
            let publicKey: Data; let own = P256.Signing.PrivateKey()
            func sign(_ message: Data, reason: String) async throws -> Data { try own.signature(for: message).rawRepresentation }
        }
        let outcome = try await meet(host(), viewer(key: Impostor(publicKey: viewerKey.publicKey)), expected: hostKey.publicKey)
        expect(outcome.host, .badSignature); expect(outcome.viewer, .badSignature)
    }

    @Test func aRecordedUnlockCannotBeReplayed() async throws {
        try trustEachOther()
        let recorder = Recorder(viewerKey)
        _ = try await meet(host(), viewer(key: recorder), expected: hostKey.publicKey).host.get()
        let outcome = try await meet(host(), viewer(key: Replayer(publicKey: viewerKey.publicKey, signature: recorder.last!)), expected: hostKey.publicKey)
        expect(outcome.host, .badSignature)
    }

    @Test func removedDeviceIsRefused() async throws {
        try trustEachOther()
        try devices.remove(key: viewerKey.publicKey)
        let outcome = try await meet(host(), viewer(), expected: hostKey.publicKey)
        expect(outcome.host, .unknownDevice); expect(outcome.viewer, .unknownDevice)
    }

    @Test func strangersCannotPairUnlessPairingIsOpen() async throws {
        // The viewer never answers its dialog: the refusal alone must end the attempt.
        let outcome = try await meet(host(), viewer { _, _ in try? await Task.sleep(for: .seconds(60)); return false })
        expect(outcome.host, .pairingClosed); expect(outcome.viewer, .pairingClosed)
        #expect(devices.all.isEmpty && hosts.all.isEmpty)
    }

    @Test func pairingNeedsBothSides() async throws {
        let declined = try await meet(host { _ in false }, viewer())
        expect(declined.viewer, .declined)
        // The code didn't match on the viewer, so the host's open dialog must be dismissed too.
        let mismatch = try await meet(host { _ in try? await Task.sleep(for: .seconds(60)); return nil }, viewer { _, _ in false })
        #expect(throws: (any Error).self) { try mismatch.host.get() }
        #expect(throws: (any Error).self) { try mismatch.viewer.get() }
        #expect(devices.all.isEmpty && hosts.all.isEmpty)
    }

    @Test func aDifferentComputerUnderTheSameNameIsRefusedBeforeAnyFingerprint() async throws {
        try trustEachOther()
        let outcome = try await meet(host(key: SoftwareKey()), viewer(), expected: hostKey.publicKey)
        #expect(throws: (any Error).self) { try outcome.host.get() }
        #expect { try outcome.viewer.get() } throws: { if case AuthError.hostNotGenuine = $0 { true } else { false } }
        #expect(viewerKey.used.value == 0)
    }

    @Test func someoneInTheMiddleGetsDifferentCodes() async throws {
        let (viewerEnd, evilHostEnd) = try await connectedPair(), (evilViewerEnd, hostEnd) = try await connectedPair()
        async let a = SecureChannel.connect(over: viewerEnd)
        async let b = SecureChannel.accept(over: evilHostEnd)
        async let c = SecureChannel.connect(over: evilViewerEnd)
        async let d = SecureChannel.accept(over: hostEnd)
        let (seenByViewer, _, _, seenByHost) = try await (a, b, c, d)
        #expect(seenByViewer.transcript != seenByHost.transcript)
        #expect(seenByViewer.code != seenByHost.code) // 1 in a million flake, by design
    }

    @Test func silentStrangersAreDisconnected() async throws {
        let (near, far) = try await connectedPair()
        let started = ContinuousClock.now
        await #expect(throws: AuthError.self) { try await host(timeout: .milliseconds(200)).authenticate(far) }
        #expect(ContinuousClock.now - started < .seconds(3))
        near.close()
    }

    @Test func tamperedAndOversizedFramesAreRejected() async throws {
        let (near, far) = try await connectedPair()
        async let v = SecureChannel.connect(over: near)
        async let h = SecureChannel.accept(over: far)
        let (viewer, host) = try await (v, h)
        try viewer.send(.ping, Data("hi".utf8))
        #expect(try await host.receive().payload == Data("hi".utf8))
        near.send(Data([0, 0, 0, 20]) + Data(repeating: 7, count: 20))
        await #expect(throws: CryptoKitError.self) { try await host.receive() }
        near.send(Data([0x7f, 0xff, 0xff, 0xff]))
        await #expect(throws: ChannelError.self) { try await host.receive() }
        viewer.close()
    }

    /// The point of the whole app: the chip itself refuses to sign when nobody can be asked.
    @Test(.enabled(if: FreshKeysOnly.isThere), .disabled(if: FreshKeysOnly.isLocked, "the screen is locked")) func theChipWillNotSignWithoutAPerson() throws {
        let keys = keyFolder(), chip = try FreshKeysOnly()
        defer { try? FileManager.default.removeItem(at: keys) }
        let key = try EnclaveKey("viewer.key", in: KeyFolder(keys), protection: .userPresence, chip: chip)
        let nobody = LAContext()
        nobody.interactionNotAllowed = true
        #expect(throws: (any Error).self) { try key.sign(Data("open".utf8), context: nobody) }
        #expect(try EnclaveKey("viewer.key", in: KeyFolder(keys), protection: .userPresence, chip: chip).publicKey == key.publicKey)
    }

    @Test(.enabled(if: FreshKeysOnly.isThere), .disabled(if: FreshKeysOnly.isLocked, "the screen is locked")) func theHostKeySignsUnattended() async throws {
        let keys = keyFolder(), chip = try FreshKeysOnly()
        defer { try? FileManager.default.removeItem(at: keys) }
        let key = try EnclaveKey("host.key", in: KeyFolder(keys), protection: .deviceOnly, chip: chip)
        #expect(isValid(try await key.sign(Data("me".utf8), reason: ""), of: Data("me".utf8), by: key.publicKey))
    }

    func expect(_ result: Result<Peer, Error>, _ reason: DenialReason, sourceLocation: SourceLocation = #_sourceLocation) {
        if case .failure(AuthError.denied(let actual)) = result { #expect(actual == reason, sourceLocation: sourceLocation) }
        else { Issue.record("expected \(reason), got \(result)", sourceLocation: sourceLocation) }
    }
}

final class Codes: @unchecked Sendable {
    private let lock = NSLock(); private var codes: [String] = []
    var all: [String] { lock.withLock { codes } }
    func add(_ code: String) { lock.withLock { codes.append(code) } }
}

final class Recorder: SigningKey, @unchecked Sendable {
    let inner: SoftwareKey; var last: Data?
    init(_ inner: SoftwareKey) { self.inner = inner }
    var publicKey: Data { inner.publicKey }
    func sign(_ message: Data, reason: String) async throws -> Data { let s = try await inner.sign(message, reason: reason); last = s; return s }
}
struct Replayer: SigningKey {
    let publicKey: Data, signature: Data
    func sign(_ message: Data, reason: String) async throws -> Data { signature }
}
