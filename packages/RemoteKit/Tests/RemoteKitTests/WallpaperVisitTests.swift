import CryptoKit
import Foundation
import Testing
@testable import RemoteKit

@Suite struct WallpaperVisitTests {
    let hostKey = SoftwareKey(), viewerKey = SoftwareKey(), deviceKey = SoftwareKey()
    let devices: PeerStore, pin: PINStore, visits = WallpaperVisits()
    let list: URL, tries: URL
    let wallpaper: WallpaperFile

    init() throws {
        let folder = keyFolder()
        (list, tries) = (folder.appending(path: "devices.json"), folder.appending(path: "pin"))
        devices = try PeerStore(file: list)
        pin = try temporaryPINs("246810", file: tries)
        wallpaper = try #require(WallpaperFile(painted(800, 500, noise: true)))
        _ = try devices.trust(key: viewerKey.publicKey, name: "Phone", deviceKey: deviceKey.publicKey)
        visits.show(wallpaper)
    }

    var me: Peer { Peer(key: hostKey.publicKey, name: "Studio") }
    func host(_ mayGoOn: @escaping @Sendable () async -> Bool = { true }) -> HostAuthenticator {
        HostAuthenticator(key: hostKey, name: "Studio", devices: devices, pin: pin, timeout: .seconds(10), visits: visits, visitMayGoOn: mayGoOn) { _ in true }
    }
    /// How the host's side ended. A session is never what we want here.
    func answer(_ stream: any ByteStream, _ host: HostAuthenticator? = nil) async -> any Error {
        do { _ = try await (host ?? self.host()).authenticate(stream); return Opened() } catch { return error }
    }
    struct Opened: Error {}

    func visit(as key: SoftwareKey? = nil, device: (any SigningKey)? = nil, to expected: Peer? = nil, have: Data? = nil) async throws -> (news: Result<WallpaperNews, any Error>, host: any Error) {
        let (near, far) = try await connectedPair()
        async let host = answer(far)
        let news: Result<WallpaperNews, any Error>
        do { news = .success(try await WallpaperVisitor(viewerKey: (key ?? viewerKey).publicKey, deviceKey: device ?? deviceKey, timeout: .seconds(10)).visit(near, host: expected ?? me, have: have)) } catch { news = .failure(error) }
        return await (news, host)
    }

    /// A viewer that says what we want. Has read hostAuth.
    func call(_ stream: any ByteStream) async throws -> (SecureChannel, HostAuth) {
        let channel = try await SecureChannel.connect(over: stream)
        let (type, payload) = try await channel.receive()
        #expect(type == .hostAuth)
        return (channel, try payload.decoded())
    }
    func request(_ channel: SecureChannel, have: Data? = nil) async throws -> WallpaperRequest {
        WallpaperRequest(key: viewerKey.publicKey, signature: try await deviceKey.sign(Proof.wallpaper(channel.transcript, host: hostKey.publicKey), reason: ""), have: have)
    }
    func isWasVisit(_ error: any Error) -> Bool { if case AuthError.wasVisit = error { true } else { false } }
    func isUnexpected(_ error: any Error, _ type: MessageType) -> Bool { if case ChannelError.unexpected(type) = error { true } else { false } }
    func isMalformed(_ error: any Error) -> Bool { if case ChannelError.malformed = error { true } else { false } }
    func isDenied(_ error: any Error, _ reason: DenialReason) -> Bool { if case AuthError.denied(reason) = error { true } else { false } }

    static let all: [MessageType] = (1...255).compactMap { MessageType(rawValue: $0) }

    // MARK: Never an opened computer

    /// The most important one. A yes from the owner in the same connection changes nothing either.
    @Test(arguments: all.filter { $0 != .wallpaperAck }) func afterTheRequestEveryOtherMessageEndsIt(_ type: MessageType) async throws {
        let before = (try Data(contentsOf: list), try Data(contentsOf: tries))
        let (near, far) = try await connectedPair()
        async let ended = answer(far)
        let (channel, _) = try await call(near)
        try await channel.send(.wallpaperRequest, json: request(channel))
        #expect(try await channel.receive().type == .wallpaper)
        #expect(try await channel.receive().type == .wallpaperData)
        // As good as it gets: signed by the right key, for this connection.
        let payload: Data = switch type {
        case .unlock: try await JSONEncoder().encode(Unlock(key: viewerKey.publicKey, signature: viewerKey.sign(Proof.unlock(channel, host: hostKey.publicKey), reason: ""), deviceKey: SoftwareKey().publicKey, pin: PINRecord(pin: "111111", rounds: 1000)))
        case .pinRequest: try await JSONEncoder().encode(PINRequest(key: viewerKey.publicKey, signature: deviceKey.sign(Proof.pinRequest(channel, host: hostKey.publicKey), reason: "")))
        case .pinProof: try JSONEncoder().encode(PINProof(proof: #require(pin.record).proof("246810", for: Proof.pin(channel, host: hostKey.publicKey))))
        case .pairRequest: try JSONEncoder().encode(PairRequest(name: "New", key: SoftwareKey().publicKey))
        case .wallpaperRequest: try await JSONEncoder().encode(request(channel))
        default: Data("{}".utf8)
        }
        try channel.send(type, payload)
        let error = await ended
        #expect(isUnexpected(error, type), "\(error)")
        // Nothing more came: no `accepted`, and no other piece.
        await #expect(throws: (any Error).self) { _ = try await channel.receive() }
        #expect(try Data(contentsOf: list) == before.0 && Data(contentsOf: tries) == before.1)
        near.close()
    }

    @Test func theRequestIsOnlyAllowedFirst() async throws {
        // While the PIN is being typed.
        let (near, far) = try await connectedPair()
        async let first = answer(far)
        let (channel, _) = try await call(near)
        try await channel.send(.pinRequest, json: PINRequest(key: viewerKey.publicKey, signature: deviceKey.sign(Proof.pinRequest(channel, host: hostKey.publicKey), reason: "")))
        #expect(try await channel.receive().type == .pinChallenge)
        try await channel.send(.wallpaperRequest, json: request(channel))
        let whilePIN = await first
        #expect(isUnexpected(whilePIN, .wallpaperRequest))
        near.close()

        // While the code is on the screen.
        let (newcomer, door) = try await connectedPair()
        let pairing = HostAuthenticator(key: hostKey, name: "Studio", devices: devices, pin: pin, timeout: .seconds(10), visits: visits) { _ in try? await Task.sleep(for: .seconds(30)); return nil }
        async let second = answer(door, pairing)
        let (stranger, _) = try await call(newcomer)
        try stranger.send(.pairRequest, json: PairRequest(name: "New", key: SoftwareKey().publicKey))
        try await stranger.send(.wallpaperRequest, json: request(stranger))
        let whilePairing = await second
        #expect(isUnexpected(whilePairing, .wallpaperRequest))
        newcomer.close()
        #expect(devices.all.count == 1)
    }

    /// While it opens a computer the viewer doesn't take these either.
    @Test(arguments: [MessageType.wallpaper, .wallpaperData, .wallpaperAck, .wallpaperRequest]) func theViewerTakesNoWallpaperWhileOpening(_ type: MessageType) async throws {
        let hosts = try temporaryStore(), (near, far) = try await connectedPair()
        _ = try hosts.trust(key: hostKey.publicKey, name: "Studio")
        let viewer = ViewerAuthenticator(key: viewerKey, deviceKey: deviceKey, name: "Phone", hosts: hosts, pin: try temporaryPINs(), timeout: .seconds(10), askPIN: { _, _ in .cancel }, confirmCode: { _, _ in true })
        async let opened = viewer.authenticate(near, expected: hostKey.publicKey)
        let channel = try await SecureChannel.accept(over: far)
        try await channel.send(.hostAuth, json: HostAuth(name: "Studio", key: hostKey.publicKey, signature: hostKey.sign(Proof.host(channel), reason: ""), wallpaper: true))
        #expect(try await channel.receive().type == .unlock)
        try channel.send(type, Data("{}".utf8))
        do { _ = try await opened; Issue.record("It was opened") } catch { #expect(isUnexpected(error, type)) }
        far.close()
    }

    // MARK: What a visit brings

    @Test func aVisitBringsThePictureAndNothingElse() async throws {
        let before = (try Data(contentsOf: list), try Data(contentsOf: tries))
        let (news, host) = try await visit()
        guard case .picture(let new) = try news.get() else { Issue.record("No picture"); return }
        #expect(new.parcel.opened()?.wallpaper == wallpaper && new.parcel.sign == nil && new.parcel.lightBar == nil && isWasVisit(host))
        #expect(viewerKey.used.value == 0 && deviceKey.used.value == 1, "Nobody is asked")
        #expect(try Data(contentsOf: list) == before.0 && Data(contentsOf: tries) == before.1)
    }

    @Test func theSameOneIsNotSentAgain() async throws {
        let (news, host) = try await visit(have: wallpaper.fingerprint)
        guard case .same = try news.get() else { Issue.record("Not the same"); return }
        #expect(isWasVisit(host))
        guard case .picture = try await visit(have: Data(count: 32)).news.get() else { Issue.record("Another one has to come"); return }
    }

    @Test func noneIsAnAnswerToo() async throws {
        visits.show(nil)
        guard case .nothing = try await visit(have: wallpaper.fingerprint).news.get() else { Issue.record("Something came"); return }
    }

    /// Like an older version, which doesn't know visits at all.
    @Test func aComputerThatDoesNotOfferItIsLeftAlone() async throws {
        let (near, far) = try await connectedPair(), older = HostAuthenticator(key: hostKey, name: "Studio", devices: devices, pin: pin, timeout: .seconds(10)) { _ in nil }
        async let ended = answer(far, older)
        guard case .notOffered = try await WallpaperVisitor(viewerKey: viewerKey.publicKey, deviceKey: deviceKey).visit(near, host: me, have: nil) else { Issue.record("Something came"); return }
        _ = await ended
        #expect(deviceKey.used.value == 0)

        let (again, other) = try await connectedPair(), notReady = HostAuthenticator(key: hostKey, name: "Studio", devices: devices, pin: pin, timeout: .seconds(10), visits: WallpaperVisits()) { _ in nil }
        async let second = answer(other, notReady)
        guard case .notOffered = try await WallpaperVisitor(viewerKey: viewerKey.publicKey, deviceKey: deviceKey).visit(again, host: me, have: nil) else { Issue.record("Something came"); return }
        _ = await second
    }

    // MARK: Who may

    @Test func strangersAndWrongKeysGetNothing() async throws {
        let stranger = try await visit(as: SoftwareKey())
        guard case .unknownHere = try stranger.news.get() else { Issue.record("Not refused"); return }
        #expect(isDenied(stranger.host, .unknownDevice))
        // The viewer key is on the list, but the signature isn't by the device key kept for it.
        #expect(isDenied(try await visit(device: SoftwareKey()).host, .badSignature))
        let noDeviceKey = SoftwareKey()
        _ = try devices.trust(key: noDeviceKey.publicKey, name: "Old")
        #expect(isDenied(try await visit(as: noDeviceKey).host, .badSignature))
        // Another computer under the same id.
        let changed = try await visit(to: Peer(key: SoftwareKey().publicKey, name: "Studio"))
        #expect(throws: AuthError.self) { try changed.news.get() }
    }

    @Test func aSignatureFitsOneConnectionOneHostAndOnePurpose() async throws {
        let messages: [@Sendable (SecureChannel, Data) -> Data] = [
            { _, host in Proof.wallpaper(Data(count: 32), host: host) },
            { channel, _ in Proof.wallpaper(channel.transcript, host: SoftwareKey().publicKey) },
            { Proof.pinRequest($0, host: $1) },
        ]
        for message in messages {
            let (near, far) = try await connectedPair()
            async let ended = answer(far)
            let (channel, _) = try await call(near)
            var request = try await request(channel)
            request.signature = try await deviceKey.sign(message(channel, hostKey.publicKey), reason: "")
            try channel.send(.wallpaperRequest, json: request)
            let error = await ended
            #expect(isDenied(error, .badSignature))
            near.close()
        }
    }

    @Test func theSignatureMatchesThePublishedVector() throws {
        let request = try WallpaperVectors.read().request
        #expect(Proof.wallpaper(request.transcript, host: request.hostKey) == request.message)
        #expect(isValid(request.signature, of: request.message, by: request.deviceKey))
    }

    @Test func removedInTheMiddleItEndsAtTheNextPiece() async throws {
        let (near, far) = try await connectedPair()
        async let ended = answer(far)
        let (channel, _) = try await call(near)
        try await channel.send(.wallpaperRequest, json: request(channel))
        _ = try await channel.receive(); _ = try await channel.receive()
        try devices.remove(key: viewerKey.publicKey)
        try channel.send(.wallpaperAck, json: WallpaperAck(pieces: 1))
        let error = await ended
        #expect(error is StreamError)
        await #expect(throws: (any Error).self) { _ = try await channel.receive() }
        near.close()
    }

    @Test func removedItEndsAtOnceAndSoDoesTurningHostingOff() async throws {
        for turnedOff in [false, true] {
            let (near, far) = try await connectedPair()
            async let ended = answer(far)
            let (channel, _) = try await call(near)
            try await channel.send(.wallpaperRequest, json: request(channel))
            _ = try await channel.receive(); _ = try await channel.receive()
            if turnedOff { visits.endAll() } else { try devices.remove(key: viewerKey.publicKey); visits.leaveUntrusted(devices) }
            let error = await ended
            #expect(!isWasVisit(error))
            _ = try devices.trust(key: viewerKey.publicKey, name: "Phone", deviceKey: deviceKey.publicKey)
            near.close()
        }
        let (near, far) = try await connectedPair()
        async let ended = answer(far, host { false })
        await #expect(throws: (any Error).self) { try await WallpaperVisitor(viewerKey: viewerKey.publicKey, deviceKey: deviceKey).visit(near, host: me, have: nil) }
        let error = await ended
        #expect(error is StreamError)
    }

    // MARK: Limits

    @Test func twoAtATimeAndOneForEachDevice() async throws {
        /// Stops after the first piece and stays.
        func stay(_ key: SoftwareKey, _ device: SoftwareKey) async throws -> (SecureChannel, Task<any Error, Never>, any Error?) {
            let (near, far) = try await connectedPair()
            let ended = Task { await answer(far) }
            let (channel, _) = try await call(near)
            let signature = try await device.sign(Proof.wallpaper(channel.transcript, host: hostKey.publicKey), reason: "")
            try channel.send(.wallpaperRequest, json: WallpaperRequest(key: key.publicKey, signature: signature))
            do { _ = try await channel.receive(); _ = try await channel.receive(); return (channel, ended, nil) } catch { return (channel, ended, error) }
        }
        let second = SoftwareKey(), third = SoftwareKey()
        for key in [second, third] { _ = try devices.trust(key: key.publicKey, name: "Other", deviceKey: key.publicKey) }
        let one = try await stay(viewerKey, deviceKey)
        #expect(one.2 == nil)
        #expect(try await stay(viewerKey, deviceKey).2 != nil, "The same device twice")
        let two = try await stay(second, second)
        #expect(two.2 == nil)
        #expect(try await stay(third, third).2 != nil, "A third one")
        one.0.close()
        _ = await one.1.value
        let three = try await stay(third, third)
        #expect(three.2 == nil, "There is room again")
        two.0.close(); three.0.close()
        _ = await two.1.value; _ = await three.1.value
    }

    @Test func tenPicturesInAnHour() async throws {
        let clock = Clock(), visits = WallpaperVisits { clock.now }
        visits.show(wallpaper)
        func gets(have: Data? = nil) async throws -> Bool {
            let (near, far) = try await connectedPair()
            let host = HostAuthenticator(key: hostKey, name: "Studio", devices: devices, pin: pin, timeout: .seconds(10), visits: visits) { _ in nil }
            async let ended = answer(far, host)
            let news = try? await WallpaperVisitor(viewerKey: viewerKey.publicKey, deviceKey: deviceKey).visit(near, host: me, have: have)
            _ = await ended
            return news != nil
        }
        for _ in 1...10 { #expect(try await gets()) }
        #expect(try await !gets())
        #expect(try await gets(have: wallpaper.fingerprint), "Asking isn't a picture")
        clock.add(.seconds(3601))
        #expect(try await gets())
    }

    @Test func confirmationsHaveToFit() async throws {
        for pieces in [0, 2, -1] {
            let (near, far) = try await connectedPair()
            async let ended = answer(far)
            let (channel, _) = try await call(near)
            try await channel.send(.wallpaperRequest, json: request(channel))
            _ = try await channel.receive(); _ = try await channel.receive()
            try channel.send(.wallpaperAck, json: WallpaperAck(pieces: pieces))
            let error = await ended
            #expect(isMalformed(error))
            near.close()
        }
        let (near, far) = try await connectedPair()
        async let ended = answer(far)
        let (channel, _) = try await call(near)
        try await channel.send(.wallpaperRequest, json: request(channel, have: Data(count: 31)))
        let error = await ended
        #expect(isMalformed(error))
        near.close()
    }

    // MARK: A computer that was taken over

    /// Says these after a proper hostAuth and the request.
    func visited(_ says: [(MessageType, Data)]) async throws -> Result<WallpaperNews, any Error> {
        let (near, far) = try await connectedPair()
        async let news: WallpaperNews = WallpaperVisitor(viewerKey: viewerKey.publicKey, deviceKey: deviceKey, timeout: .seconds(5)).visit(near, host: me, have: wallpaper.fingerprint)
        let channel = try await SecureChannel.accept(over: far)
        try await channel.send(.hostAuth, json: HostAuth(name: "Studio", key: hostKey.publicKey, signature: hostKey.sign(Proof.host(channel), reason: ""), wallpaper: true))
        #expect(try await channel.receive().type == .wallpaperRequest)
        for (type, payload) in says { try channel.send(type, payload) }
        defer { far.close() }
        do { return .success(try await news) } catch { return .failure(error) }
    }
    func said(_ fingerprint: Data?, _ size: Int?, sign: Int? = nil, light: Bool? = nil) throws -> (MessageType, Data) {
        (.wallpaper, try JSONEncoder().encode(WallpaperAnswer(fingerprint: fingerprint, size: size, sign: sign, lightBar: light)))
    }

    /// From a Windows PC.
    @Test func aStartSignComesInTheSameFile() async throws {
        let sign = try #require(WallpaperFile(painted(96, 96))), both = wallpaper.data + sign.data, bytes = WallpaperPieces.fill(both)
        let pieces = (0..<WallpaperPieces.count(both.count)).map { (MessageType.wallpaperData, bytes.subdata(in: ($0 * 16_384)..<(($0 + 1) * 16_384))) }
        guard case .picture(let new) = try await visited([said(WallpaperFile.fingerprint(both), both.count, sign: sign.data.count, light: true)] + pieces).get() else { Issue.record("No picture"); return }
        let opened = try #require(new.parcel.opened())
        #expect(opened.wallpaper == wallpaper && opened.sign == sign && new.parcel.lightBar == true)
    }

    @Test func theViewerClosesOnAnAnswerThatDoesNotFit() async throws {
        let other = Data(count: 32), piece = (MessageType.wallpaperData, Data(count: 16_384))
        let bad: [(String, [(MessageType, Data)])] = [
            ("no size", [try said(other, nil)]), ("size 0", [try said(other, 0)]), ("less than nothing", [try said(other, -1)]), ("too big", [try said(other, 524_289)]),
            ("a size without a picture", [try said(nil, 5)]), ("a size for the same one", [try said(wallpaper.fingerprint, 5)]), ("a sign bigger than allowed", [try said(other, 20_000, sign: 16_385)]), ("a sign of 0", [try said(other, 500, sign: 0)]),
            ("nothing but a sign", [try said(other, 500, sign: 500)]), ("a sign without a picture", [try said(nil, nil, sign: 5)]),
            ("a bar for the same one", [try said(wallpaper.fingerprint, nil, light: true)]), ("a short fingerprint", [try said(Data(count: 31), 5)]),
            ("a piece before the answer", [piece]), ("answered twice", [try said(other, 5), try said(other, 5)]),
            ("a short piece", [try said(other, 5), (.wallpaperData, Data(count: 16_383))]), ("a long piece", [try said(other, 5), (.wallpaperData, Data(count: 16_385))]),
        ]
        for (name, says) in bad {
            guard case .failure(let error) = try await visited(says) else { Issue.record("Taken: \(name)"); continue }
            #expect(error is ChannelError, "\(name): \(error)")
        }
    }

    @Test(arguments: all.filter { ![.wallpaper, .denied].contains($0) }) func theViewerTakesNothingElse(_ type: MessageType) async throws {
        guard case .failure(let error) = try await visited([(type, Data("{}".utf8))]) else { Issue.record("Taken: \(type)"); return }
        #expect(isUnexpected(error, type))
    }

    @Test func aVisitCanBeEndedAtOnce() async throws {
        let (near, far) = try await connectedPair()
        let task = Task { try await WallpaperVisitor(viewerKey: viewerKey.publicKey, deviceKey: deviceKey).visit(near, host: me, have: nil) }
        try await Task.sleep(for: .milliseconds(100))
        let started = ContinuousClock.now
        task.cancel()
        await #expect(throws: (any Error).self) { _ = try await task.value }
        #expect(ContinuousClock.now - started < .seconds(3))
        far.close()
    }
}

private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var time = ContinuousClock.now
    var now: ContinuousClock.Instant { lock.withLock { time } }
    func add(_ more: Duration) { lock.withLock { time += more } }
}
