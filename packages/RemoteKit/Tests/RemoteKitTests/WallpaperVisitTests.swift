import CryptoKit
import Foundation
import Testing
@testable import RemoteKit

@Suite struct WallpaperVisitTests {
    let hostKey = SoftwareKey(), viewerKey = SoftwareKey(), deviceKey = SoftwareKey()
    let devices: PeerStore, pin: PINStore, visits = WallpaperVisits()
    let list: URL, tries: URL
    /// Several pieces long. Made once: these tests start a hundred times.
    static let shared = try? WallpaperFile(painted(800, 500, noise: true))
    let wallpaper: WallpaperFile

    init() throws {
        let folder = keyFolder()
        wallpaper = try #require(Self.shared)
        (list, tries) = (folder.appending(path: "devices.json"), folder.appending(path: "pin"))
        devices = try PeerStore(file: list)
        pin = try temporaryPINs("246810", file: tries)
        _ = try devices.trust(key: viewerKey.publicKey, name: "Phone", deviceKey: deviceKey.publicKey)
        visits.show(wallpaper)
    }

    var me: Peer { Peer(key: hostKey.publicKey, name: "Studio") }
    func host(visits: WallpaperVisits? = nil, _ mayGoOn: @escaping @Sendable () async -> Bool = { true }) -> HostAuthenticator {
        HostAuthenticator(key: hostKey, name: "Studio", devices: devices, pin: pin, timeout: .seconds(10), visits: visits ?? self.visits, visitMayGoOn: mayGoOn) { _ in true }
    }
    /// How the host's side ended. A session is never what we want here.
    func answer(_ stream: any ByteStream, _ host: HostAuthenticator? = nil) async -> any Error {
        do { _ = try await (host ?? self.host()).authenticate(stream); return Opened() } catch { return error }
    }
    struct Opened: Error {}

    func visit(as key: SoftwareKey? = nil, device: (any SigningKey)? = nil, to expected: Peer? = nil, have: Data? = nil, at computer: HostAuthenticator? = nil, hosts: PeerStore? = nil) async throws -> (news: Result<WallpaperNews, any Error>, host: any Error) {
        let (near, far) = try await connectedPair()
        async let host = answer(far, computer)
        let news: Result<WallpaperNews, any Error>
        do { news = .success(try await WallpaperVisitor(viewerKey: (key ?? viewerKey).publicKey, deviceKey: device ?? deviceKey, timeout: .seconds(10)).visit(near, host: expected ?? me, have: have, hosts: hosts)) } catch { news = .failure(error) }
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
        case .unlock: try await JSONEncoder().encode(Unlock(key: viewerKey.publicKey, signature: viewerKey.sign(Proof.unlock(channel, host: hostKey.publicKey), reason: ""), deviceKey: SoftwareKey().publicKey, pin: PINRecord.pretend("111111")))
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
        let viewer = ViewerAuthenticator(key: viewerKey, deviceKey: deviceKey, name: "Phone", hosts: hosts, pin: try temporaryPINs(), wallpapers: nil, timeout: .seconds(10), askPIN: { _, _ in .cancel }, confirmCode: { _, _ in true })
        async let opened = viewer.authenticate(near, picked: .known(hostKey.publicKey, name: "Air"))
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
        #expect(new.parcel.opened()?.wallpaper == wallpaper && new.parcel.sign == nil && new.parcel.hasLightBar && isWasVisit(host))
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
    }

    /// The computer has only just started.
    @Test func aPictureThatIsNotReadyIsWaitedFor() async throws {
        let time = PretendTime(), visits = WallpaperVisits(now: { time.now }, sleep: time.sleep), host = host(visits: visits)
        func offers() async throws -> Bool? {
            let (near, far) = try await connectedPair()
            async let ended = answer(far, host)
            let auth = try await call(near).1
            near.close()
            _ = await ended
            return auth.wallpaper
        }
        /// What a visit brings while `meanwhile` happens.
        func waits(_ meanwhile: () -> Void) async throws -> (news: Result<WallpaperNews, any Error>, host: any Error) {
            async let visited = visit(at: host)
            try await time.somebodySleeps()
            meanwhile()
            return try await visited
        }
        #expect(try await offers() == true)

        // Never ready: a failed visit, and no answer.
        let never = try await waits { time.add(.milliseconds(9900)); #expect(time.sleepers == 1, "Not yet"); time.add(.milliseconds(100)) }
        #expect({ if case AuthError.timedOut = never.host { true } else { false } }(), "\(never.host)")
        #expect(throws: (any Error).self) { try never.news.get() }

        guard case .picture(let new) = try await waits({ time.add(.seconds(9.5)); visits.show(wallpaper) }).news.get() else { Issue.record("No picture"); return }
        #expect(new.parcel.opened()?.wallpaper == wallpaper)
        // One that is there isn't waited for. The time stands still, so waiting would never end.
        visits.prepare()
        guard case .picture = try await visit(at: host).news.get() else { Issue.record("No picture"); return }

        // Turned off, it is still offered, and the answer says that there is none. So the device deletes the one it has.
        visits.show(nil)
        #expect(try await offers() == true)
        guard case .nothing = try await visit(at: host).news.get() else { Issue.record("Something came"); return }
        // On again, and off while somebody waits.
        visits.prepare()
        guard case .nothing = try await waits({ visits.show(nil) }).news.get() else { Issue.record("Something came"); return }
        #expect(time.sleepers == 0)
    }

    /// While the computer waits for its picture, the same rules hold as afterwards. The time stands still, so nothing here ends because it is up.
    @Test func waitingAllowsNothingAndEndsWhenItHasTo() async throws {
        let time = PretendTime(), visits = WallpaperVisits(now: { time.now }, sleep: time.sleep), host = host(visits: visits)
        func ask() async throws -> (stream: NetworkStream, channel: SecureChannel, ended: Task<any Error, Never>) {
            let (near, far) = try await connectedPair(), ended = Task { await answer(far, host) }
            let (channel, _) = try await call(near)
            try await channel.send(.wallpaperRequest, json: request(channel))
            try await time.somebodySleeps()
            return (near, channel, ended)
        }
        func isOver(_ one: (stream: NetworkStream, channel: SecureChannel, ended: Task<any Error, Never>)) async -> any Error {
            let error = await one.ended.value
            await #expect(throws: (any Error).self) { _ = try await one.channel.receive() }
            #expect(time.sleepers == 0)
            one.stream.close()
            return error
        }
        for type in [MessageType.unlock, .wallpaperAck] {
            let one = try await ask()
            try one.channel.send(type, Data("{}".utf8))
            let error = await isOver(one)
            #expect(isUnexpected(error, type), "\(error)")
        }
        // It counts as a visit.
        let first = try await ask()
        #expect(try await visit(at: host).host is StreamError)
        // When the device hangs up, its place is free at once.
        first.stream.close()
        _ = await isOver(first)
        // Removed.
        let second = try await ask()
        try devices.remove(key: viewerKey.publicKey)
        visits.leaveUntrusted(devices)
        _ = await isOver(second)
        // It gets another device key, and then the picture is ready.
        _ = try devices.trust(key: viewerKey.publicKey, name: "Phone", deviceKey: deviceKey.publicKey)
        let third = try await ask()
        _ = try devices.trust(key: viewerKey.publicKey, name: "Phone", deviceKey: SoftwareKey().publicKey)
        visits.show(wallpaper)
        let error = await isOver(third)
        #expect(error is StreamError, "\(error)")
    }

    /// The only thing about the computer that a visit changes.
    @Test func aVisitNotesTheSystem() async throws {
        let hosts = try temporaryStore(), known = try hosts.trust(key: hostKey.publicKey, name: "Studio")
        func computer(_ system: HostSystem?, key: (any SigningKey)? = nil, visits: WallpaperVisits?) -> HostAuthenticator {
            HostAuthenticator(key: key ?? hostKey, name: "New", look: "tower-cube", system: system, devices: devices, pin: pin, timeout: .seconds(10), visits: visits) { _ in nil }
        }
        func with(_ system: HostSystem?) -> Peer { var peer = known; peer.system = system; return peer }
        for system in [HostSystem.windows, nil, .linux] {
            guard case .picture = try await visit(at: computer(system, visits: visits), hosts: hosts).news.get() else { Issue.record("No picture"); return }
            #expect(hosts.all == [with(system)])
        }
        // Also when it answers no visits.
        guard case .notOffered = try await visit(at: computer(.mac, visits: nil), hosts: hosts).news.get() else { Issue.record("Something came"); return }
        #expect(hosts.all == [with(.mac)])
        // But not before it has proved who it is.
        let fake = try await visit(at: computer(.windows, key: Liar(publicKey: hostKey.publicKey), visits: visits), hosts: hosts)
        #expect(throws: AuthError.self) { try fake.news.get() }
        #expect(hosts.all == [with(.mac)])
    }
    /// Says that it has this key, and has another one.
    struct Liar: SigningKey {
        let publicKey: Data
        func sign(_ message: Data, reason: String) async throws -> Data { try await SoftwareKey().sign(message, reason: reason) }
    }

    /// Also when it is paired. And afterwards the computer is asked for its wallpaper again.
    @Test func openingNotesTheSystemAndThatAWallpaperIsOffered() async throws {
        let hosts = try temporaryStore(), store = WallpaperStore(folder: keyFolder().appending(path: "Wallpapers"), sealingKey: SymmetricKey(size: .bits256), hosts: hosts, settings: temporarySettings())
        func open(_ system: HostSystem?, _ visits: WallpaperVisits?) async throws {
            let (near, far) = try await connectedPair()
            let host = HostAuthenticator(key: hostKey, name: "Studio", system: system, devices: devices, pin: pin, timeout: .seconds(10), visits: visits) { _ in true }
            let viewer = ViewerAuthenticator(key: viewerKey, deviceKey: deviceKey, name: "Phone", hosts: hosts, pin: try temporaryPINs(), wallpapers: store, timeout: .seconds(10), askPIN: { _, _ in .cancel }, confirmCode: { _, _ in true })
            async let h = host.authenticate(far)
            async let v = viewer.authenticate(near, picked: hosts.peer(withKey: hostKey.publicKey).map { .known($0.key, name: $0.name) } ?? .new(id: me.id))
            let (theirs, mine) = try await (h, v)
            #expect(mine.1.system == system && hosts.all.map(\.system) == [system])
            theirs.0.close(); mine.0.close()
        }
        let start = Date.now.addingTimeInterval(-3600), id = me.id
        try await open(.linux, nil)
        try await open(.windows, visits)
        // An older version first, and then it has a newer one.
        store.take(.notOffered, from: id, now: start)
        try await open(nil, nil)
        #expect(store.next(of: [id]) == nil)
        try await open(.windows, visits)
        #expect(store.next(of: [id]) == id)
        // It has a picture, and may have another one now.
        store.take(.picture(WallpaperNew(parcel: WallpaperParcel(fingerprint: wallpaper.fingerprint, size: wallpaper.data.count, bytes: WallpaperPieces.fill(wallpaper.data)))), from: id, now: start)
        #expect(store.next(of: [id]) == nil)
        try await open(.windows, visits)
        #expect(store.next(of: [id]) == id)
    }

    /// Its owner removes the device while somebody types the PIN on it.
    @Test func aDeviceThatIsRemovedWhileItTypesIsSentAway() async throws {
        let (near, far) = try await connectedPair()
        async let ended = answer(far)
        let (channel, _) = try await call(near)
        try await channel.send(.pinRequest, json: PINRequest(key: viewerKey.publicKey, signature: deviceKey.sign(Proof.pinRequest(channel, host: hostKey.publicKey), reason: "")))
        #expect(try await channel.receive().type == .pinChallenge)
        try devices.remove(key: viewerKey.publicKey)
        let (type, payload) = try await channel.receive()
        #expect(type == .denied)
        #expect(try payload.decoded(as: Denied.self).reason == .unknownDevice)
        let error = await ended
        #expect(isDenied(error, .unknownDevice), "\(error)")
        near.close()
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

    @Test func removedItEndsAtOnceAndSoDoesTurningOff() async throws {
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
        #if os(macOS)
            // The owner stops sharing the wallpaper, and the computer can still be opened.
            let sharing = await WallpaperSharing(visits, saved: OwnWallpaperStore(file: keyFolder().appending(path: "OwnWallpaper"), sealingKey: SymmetricKey(size: .bits256)),
                                       window: .init(mayTake: { false }) { _, _ in .failed }) { .sameAsBefore }
            await MainActor.run { sharing.isOn = true }
            visits.show(wallpaper)
            let (phone, door) = try await connectedPair()
            async let over = answer(door)
            let (half, _) = try await call(phone)
            try await half.send(.wallpaperRequest, json: request(half))
            _ = try await half.receive(); _ = try await half.receive()
            await MainActor.run { sharing.isOn = false }
            let why = await over
            #expect(!isWasVisit(why))
            phone.close()
            guard case .nothing = try await visit().news.get() else { Issue.record("Something came"); return }
            visits.show(wallpaper)
        #endif
        let (near, far) = try await connectedPair()
        async let ended = answer(far, host { false })
        await #expect(throws: (any Error).self) { try await WallpaperVisitor(viewerKey: viewerKey.publicKey, deviceKey: deviceKey).visit(near, host: me, have: nil) }
        let error = await ended
        #expect(error is StreamError)
    }

    // MARK: Limits

    @Test func twoAtATimeAndOneForEachDevice() async throws {
        /// Stops after the first piece and stays.
        func stay(_ key: SoftwareKey, _ device: SoftwareKey) async throws -> (SecureChannel, Task<any Error, Never>, (any Error)?) {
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
        let clock = PretendTime(), visits = WallpaperVisits(now: { clock.now })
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
    func visited(_ says: [(MessageType, Data)], have: Data? = nil) async throws -> Result<WallpaperNews, any Error> {
        let (near, far) = try await connectedPair()
        async let news: WallpaperNews = WallpaperVisitor(viewerKey: viewerKey.publicKey, deviceKey: deviceKey, timeout: .seconds(30)).visit(near, host: me, have: have ?? wallpaper.fingerprint)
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
        guard case .picture(let new) = try await visited([said(WallpaperFile.fingerprint(both), both.count, sign: sign.data.count, light: false)] + pieces).get() else { Issue.record("No picture"); return }
        let opened = try #require(new.parcel.opened())
        #expect(opened.wallpaper == wallpaper && opened.sign == sign && !new.parcel.hasLightBar)
    }

    @Test func theViewerTakesAndRefusesTheSameAnswersAsEverywhere() async throws {
        let answers = try WallpaperVectors.read().answers
        // One that is refused is refused before the pieces.
        func news(_ example: WallpaperVectors.Answer) async throws -> Result<WallpaperNews, any Error> {
            try await visited([(.wallpaper, example.message)] + Array(repeating: (.wallpaperData, Data(count: 16_384)), count: 4), have: answers.have)
        }
        #expect(answers.good.count >= 9 && answers.refused.count >= 13)
        for example in answers.good {
            switch try await news(example).get() {
            case .nothing: #expect(example.brings == "nothing", "\(example.name)")
            case .same(let hasLightBar): #expect(example.brings == "same" && hasLightBar == example.lightBar, "\(example.name)")
            case .picture(let new): #expect(example.brings == "picture" && new.parcel.hasLightBar == example.lightBar, "\(example.name)")
            default: Issue.record("Something else: \(example.name)")
            }
        }
        for example in answers.refused {
            guard case .failure(let error) = try await news(example) else { Issue.record("Taken: \(example.name)"); continue }
            #expect(isMalformed(error) || error is DecodingError, "\(example.name): \(error)")
        }
    }

    @Test func theViewerClosesOnAnAnswerThatDoesNotFit() async throws {
        let other = Data(count: 32), piece = (MessageType.wallpaperData, Data(count: 16_384))
        let bad: [(String, [(MessageType, Data)])] = [
            ("no size", [try said(other, nil)]), ("size 0", [try said(other, 0)]), ("less than nothing", [try said(other, -1)]), ("too big", [try said(other, 524_289)]),
            ("a size without a picture", [try said(nil, 5)]), ("a size for the same one", [try said(wallpaper.fingerprint, 5)]), ("a sign bigger than allowed", [try said(other, 20_000, sign: 16_385)]), ("a sign of 0", [try said(other, 500, sign: 0)]),
            ("nothing but a sign", [try said(other, 500, sign: 500)]), ("a sign without a picture", [try said(nil, nil, sign: 5)]),
            ("a short fingerprint", [try said(Data(count: 31), 5)]),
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

    /// Whoever confirms nothing is out after the time for one visit, not after the longer one for typing a PIN.
    @Test func aVisitHasItsOwnTimeLimit() async throws {
        // Nor does it wait that long for one confirmation.
        for visits in [WallpaperVisits(longest: .milliseconds(300)), WallpaperVisits(patience: .milliseconds(300))] { try await confirmingNothingEnds(visits) }
        #expect(WallpaperVisits().longest == .seconds(60) && WallpaperVisitor.longest == .seconds(60) && WallpaperVisits().patience == .seconds(15))
    }

    func confirmingNothingEnds(_ visits: WallpaperVisits) async throws {
        let (near, far) = try await connectedPair()
        visits.show(wallpaper)
        async let ended = answer(far, HostAuthenticator(key: hostKey, name: "Studio", devices: devices, pin: pin, timeout: .seconds(30), visits: visits) { _ in nil })
        let (channel, _) = try await call(near), started = ContinuousClock.now
        try await channel.send(.wallpaperRequest, json: request(channel))
        let error = await ended
        #expect({ if case AuthError.timedOut = error { true } else { false } }(), "\(error)")
        #expect(ContinuousClock.now - started < .seconds(5))
        near.close()
    }

    /// Neither before it says who it is, nor after the question.
    @Test(arguments: [false, true]) func aSilentComputerIsGivenUpSoon(saysWho: Bool) async throws {
        let (near, far) = try await connectedPair(), started = ContinuousClock.now
        let silent = Task { [hostKey] in
            let channel = try await SecureChannel.accept(over: far)
            if saysWho { try await channel.send(.hostAuth, json: HostAuth(name: "Studio", key: hostKey.publicKey, signature: hostKey.sign(Proof.host(channel), reason: ""), wallpaper: true)) }
            while (try? await channel.receive()) != nil {}
        }
        // Long enough for a busy computer to get as far as it should.
        let visitor = WallpaperVisitor(viewerKey: viewerKey.publicKey, deviceKey: deviceKey, patience: .seconds(3))
        let error = await #expect(throws: (any Error).self) { _ = try await visitor.visit(near, host: me, have: nil) }
        #expect({ if case AuthError.timedOut? = error { true } else { false } }(), "\(String(describing: error))")
        #expect(ContinuousClock.now - started < .seconds(10) && WallpaperVisitor(viewerKey: Data(), deviceKey: deviceKey).patience == .seconds(15))
        // It got as far as it should, and was silent only then.
        try await silent.value
        far.close()
    }

    // MARK: Beside an opened computer

    func open(_ devices: PeerStore, _ host: HostAuthenticator) async throws -> (viewer: SecureChannel, host: SecureChannel) {
        let hosts = try temporaryStore(), (near, far) = try await connectedPair()
        _ = try hosts.trust(key: hostKey.publicKey, name: "Studio")
        let viewer = ViewerAuthenticator(key: viewerKey, deviceKey: deviceKey, name: "Phone", hosts: hosts, pin: try temporaryPINs(), wallpapers: nil, timeout: .seconds(10), askPIN: { _, _ in .cancel }, confirmCode: { _, _ in false })
        async let h = host.authenticate(far)
        async let v = viewer.authenticate(near, picked: .known(hostKey.publicKey, name: "Air"))
        return try await (v.0, h.0)
    }

    @Test func aVisitDoesNotDisturbAnOpenComputer() async throws {
        let opened = try await open(devices, host()), other = SoftwareKey()
        _ = try devices.trust(key: other.publicKey, name: "Tablet", deviceKey: other.publicKey)
        // Picture and keys go on in both directions while others visit.
        let working = Task {
            for number in 0..<200 {
                let bytes = Data("\(number)".utf8)
                try opened.host.send(.videoFrame, bytes); try opened.viewer.send(.key, bytes)
                guard try await opened.viewer.receive() == (.videoFrame, bytes), try await opened.host.receive() == (.key, bytes) else { throw Opened() }
                try await Task.sleep(for: .milliseconds(2))
            }
        }
        for _ in 1...3 {
            guard case .picture = try await visit(as: other, device: other).news.get() else { Issue.record("No picture"); return }
            guard case .picture = try await visit().news.get() else { Issue.record("No picture for the one that has it open"); return }
        }
        try await working.value
        opened.viewer.close()
    }

    /// What `HostSession` and `RemoteSession` don't know themselves they give to the files, and close when those don't know it either.
    @Test func anOpenComputerKnowsNoneOfTheseMessages() async throws {
        let opened = try await open(devices, host())
        for (isHost, channel) in [(true, opened.host), (false, opened.viewer)] {
            let files = FileTransfers(channel: channel, isHost: isHost, inbox: keyFolder()) { _ in }
            for type in [MessageType.wallpaperRequest, .wallpaper, .wallpaperData, .wallpaperAck] { #expect(try !files.receive(type, Data("{}".utf8))) }
            files.close()
        }
        try await opened.viewer.send(.wallpaperRequest, json: request(opened.viewer))
        #expect(try await opened.host.receive().type == .wallpaperRequest, "It reaches the session, and nobody answers it")
        opened.viewer.close()
    }

    /// All through the relay, so from one address.
    @Test func visitsDoNotPushOutSomebodyWhoIsTypingThePIN() async throws {
        let door = Door(), (near, far) = try await connectedPair()
        @Sendable func welcome(_ stream: any ByteStream) async -> (any Error)? {
            await door.add(stream)
            let host = HostAuthenticator(key: hostKey, name: "Studio", devices: devices, pin: pin, timeout: .seconds(20), visits: visits,
                                         visitMayGoOn: { await door.remove(stream); return true }, isTypingPIN: { await door.isTypingPIN(stream, $0) }) { _ in nil }
            do { _ = try await host.authenticate(stream); return nil } catch { return error }
        }
        async let typing = welcome(far)
        let (channel, _) = try await call(near)
        try await channel.send(.pinRequest, json: PINRequest(key: viewerKey.publicKey, signature: deviceKey.sign(Proof.pinRequest(channel, host: hostKey.publicKey), reason: "")))
        #expect(try await channel.receive().type == .pinChallenge)
        try await Task.sleep(for: .milliseconds(100))
        let others = (1...3).map { _ in SoftwareKey() }
        for key in others { _ = try devices.trust(key: key.publicKey, name: "Other", deviceKey: key.publicKey) }
        for _ in 1...3 {
            await withTaskGroup(of: Void.self) { group in
                for key in others {
                    group.addTask {
                        guard let (one, two) = try? await connectedPair() else { return }
                        async let ended = welcome(two)
                        _ = try? await WallpaperVisitor(viewerKey: key.publicKey, deviceKey: key).visit(one, host: me, have: nil)
                        _ = await ended
                    }
                }
            }
        }
        try channel.send(.pinProof, json: PINProof(proof: try #require(pin.record).proof("246810", for: Proof.pin(channel, host: hostKey.publicKey))))
        #expect(try await channel.receive().type == .accepted)
        let error = await typing
        #expect(error == nil)
        near.close()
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

/// Moves only when a test says so.
private final class PretendTime: @unchecked Sendable {
    private let lock = NSLock()
    private var time = ContinuousClock.now
    private var sleeping: [UUID: (until: ContinuousClock.Instant, wake: CheckedContinuation<Void, any Error>)] = [:]

    var now: ContinuousClock.Instant { lock.withLock { time } }
    var sleepers: Int { lock.withLock { sleeping.count } }

    func add(_ more: Duration) {
        let over = lock.withLock {
            time += more
            let over = sleeping.filter { $0.value.until <= time }
            for id in over.keys { sleeping[id] = nil }
            return over
        }
        for one in over.values { one.wake.resume() }
    }

    @Sendable func sleep(_ length: Duration) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (wake: CheckedContinuation<Void, any Error>) in
                let isCancelled = lock.withLock {
                    if !Task.isCancelled { sleeping[id] = (until: time + length, wake: wake) }
                    return sleeping[id] == nil
                }
                if isCancelled { wake.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            let one = lock.withLock { sleeping.removeValue(forKey: id) }
            one?.wake.resume(throwing: CancellationError())
        }
    }

    func somebodySleeps() async throws {
        for _ in 0..<1000 { if sleepers > 0 { return }; try await Task.sleep(for: .milliseconds(10)) }
        Issue.record("Nobody waits")
    }
}

private actor Door {
    private var strangers = Strangers()
    func add(_ stream: any ByteStream) { strangers.add(stream, from: "relay") }
    func remove(_ stream: any ByteStream) { strangers.remove(stream) }
    func isTypingPIN(_ stream: any ByteStream, _ device: Data) { strangers.isTypingPIN(stream, device: device) }
}
