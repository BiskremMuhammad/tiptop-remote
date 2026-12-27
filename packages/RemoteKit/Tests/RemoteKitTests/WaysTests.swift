import Foundation
import Testing
@testable import RemoteKit

/// A computer proves itself before the question. Until then the next way is taken, afterwards never.
@Suite(.timeLimit(.minutes(1))) struct WaysTests {
    let hostKey = SoftwareKey(), viewerKey = SoftwareKey(), deviceKey = SoftwareKey()
    let hosts: PeerStore, devices: PeerStore
    init() throws {
        hosts = try temporaryStore(); devices = try temporaryStore()
        _ = try hosts.trust(key: hostKey.publicKey, name: "Studio")
        _ = try devices.trust(key: viewerKey.publicKey, name: "Pro", deviceKey: deviceKey.publicKey)
    }
    var picked: Picked { .known(hostKey.publicKey, name: "Studio") }

    enum Answer: CaseIterable, Sendable { case otherKey, foreignSignature, garbage, nothing, breaksOff, breaksOffLater }

    /// One way: what is at its end, and what happened there.
    final class End: @unchecked Sendable {
        let calls = Counter(), opened = Counter()
        private let lock = NSLock()
        private var work: [Task<[MessageType], Never>] = []
        func add(_ task: Task<[MessageType], Never>) { lock.withLock { work.append(task) } }
        var isConnected: Bool { lock.withLock { !work.isEmpty } }
        /// The messages that came after the handshake. Waits until every connection is closed.
        func heard() async -> [MessageType] {
            var all: [MessageType] = []
            for task in lock.withLock({ work }) { all += await task.value }
            return all
        }
    }

    /// Never the computer that was picked, whatever it says.
    func wrong(_ answer: Answer, _ end: End) -> @Sendable () async throws -> any ByteStream {
        { [hostKey] in
            end.calls.increment()
            let (near, far) = try await connectedPair()
            end.add(Task {
                var heard: [MessageType] = []
                defer { far.close() }
                do {
                    switch answer {
                    case .breaksOff: return []
                    case .garbage: far.send(Data(repeating: 7, count: 69))
                    case .nothing: break
                    case .otherKey, .foreignSignature, .breaksOffLater:
                        let channel = try await SecureChannel.accept(over: far), own = SoftwareKey()
                        if answer == .breaksOffLater { return [] }
                        let key = answer == .otherKey ? own.publicKey : hostKey.publicKey
                        try channel.send(.hostAuth, json: HostAuth(name: "Studio", key: key, signature: await own.sign(Proof.host(channel), reason: "")))
                        while true { heard.append(try await channel.receive().type) }
                    }
                    while true { _ = try await far.receive(exactly: 1) }
                } catch { return heard }
            })
            return near
        }
    }

    /// The computer that was picked.
    func right(_ end: End, knows devices: PeerStore? = nil) throws -> @Sendable () async throws -> any ByteStream {
        let host = HostAuthenticator(key: hostKey, name: "Studio", devices: devices ?? self.devices, pin: try temporaryPINs(), timeout: .seconds(30)) { _ in nil }
        return {
            end.calls.increment()
            let (near, far) = try await connectedPair()
            end.add(Task {
                if (try? await host.authenticate(far)) != nil { end.opened.increment() }
                return []
            })
            return near
        }
    }

    func viewer(_ key: (any SigningKey)? = nil, patience: Duration = .seconds(15)) throws -> ViewerAuthenticator {
        ViewerAuthenticator(key: key ?? viewerKey, deviceKey: deviceKey, name: "Pro", hosts: hosts, pin: try temporaryPINs(), wallpapers: nil, timeout: .seconds(30), patience: patience,
                            askPIN: { _, _ in Issue.record("It asked for the PIN"); return .cancel }, confirmCode: { _, _ in Issue.record("It wanted to pair"); return false })
    }
    /// As the app does it.
    func open(_ ways: Ways, _ viewer: ViewerAuthenticator) async throws {
        let (channel, peer) = try await viewer.authenticate(viewer.reach(picked, by: ways))
        #expect(peer.key == hostKey.publicKey)
        channel.close()
    }

    @Test func theNumberIsTheSameAsInTheEngine() { #expect(Ways.directLimit == .seconds(3) && Ways(direct: nil).directLimit == .seconds(3)) }

    @Test(arguments: Answer.allCases) func whoeverDoesNotProveItIsLeftForTheRelay(_ answer: Answer) async throws {
        let near = End(), far = End(), direct = wrong(answer, near), started = ContinuousClock.now
        // One that answers has its time, so that it isn't the clock that ends it.
        let ways = Ways(direct: { _ in try await direct() }, relay: try right(far), directLimit: answer == .nothing ? .milliseconds(300) : .seconds(20))
        let proved = try await viewer().reach(picked, by: ways)
        #expect(viewerKey.used.value == 0, "Nobody was asked yet")
        #expect(await near.heard().isEmpty, "It is closed, and got nothing")
        #expect(ContinuousClock.now - started < .seconds(15))
        let (channel, _) = try await viewer().authenticate(proved)
        _ = await far.heard()
        channel.close()
        #expect(near.calls.value == 1 && far.calls.value == 1 && far.opened.value == 1 && viewerKey.used.value == 1)
    }

    /// Connecting counts too: the right one that comes too late isn't used either.
    @Test func theTimeIsForConnectingAndTheProofTogether() async throws {
        let near = End(), far = End(), direct = try right(near)
        try await open(Ways(direct: { limit in
            #expect(limit == .milliseconds(100))
            try await Task.sleep(for: .milliseconds(150))
            return try await direct()
        }, relay: right(far), directLimit: .milliseconds(100)), viewer())
        _ = await (near.heard(), far.heard())
        #expect(near.opened.value == 0 && far.opened.value == 1 && viewerKey.used.value == 1)
    }

    /// The only way there is: direct, or the relay.
    func only(_ way: @escaping @Sendable () async throws -> any ByteStream, relay: Bool) -> Ways {
        relay ? Ways(direct: nil, relay: way) : Ways(direct: { limit in #expect(limit == .seconds(10)); return try await way() })
    }

    @Test(arguments: Answer.allCases, [false, true]) func onTheLastWayItSaysThatItWasNotProved(_ answer: Answer, relay: Bool) async throws {
        let end = End(), viewer = try viewer(patience: answer == .nothing ? .milliseconds(300) : .seconds(15))
        do { _ = try await viewer.reach(picked, by: only(wrong(answer, end), relay: relay)); Issue.record("It went on") } catch AuthError.hostNotGenuine {}
        #expect(await end.heard().isEmpty && end.calls.value == 1 && viewerKey.used.value == 0)
        #expect(hosts.peer(withKey: hostKey.publicKey) != nil, "It stays on the list")
    }

    /// Each of the two steps alone would be in time.
    @Test(arguments: [false, true]) func theHandshakeAndTheProofHaveOneLimitTogether(relay: Bool) async throws {
        let end = End(), hostKey = hostKey
        let slow: @Sendable () async throws -> any ByteStream = {
            let (near, far) = try await connectedPair()
            end.add(Task {
                defer { far.close() }
                try? await Task.sleep(for: .milliseconds(600))
                guard let channel = try? await SecureChannel.accept(over: far) else { return [] }
                try? await Task.sleep(for: .milliseconds(600))
                try? channel.send(.hostAuth, json: HostAuth(name: "Studio", key: hostKey.publicKey, signature: try await hostKey.sign(Proof.host(channel), reason: "")))
                // Ends when the other side closes.
                return ((try? await channel.receive().type).map { [$0] }) ?? []
            })
            return near
        }
        do { _ = try await viewer(patience: .seconds(1)).reach(picked, by: only(slow, relay: relay)); Issue.record("It went on") } catch AuthError.hostNotGenuine {}
        #expect(await end.heard().isEmpty && viewerKey.used.value == 0)
    }

    @Test func removedAfterThePressItIsNoLongerPaired() async throws {
        let near = End(), direct = try right(near), viewer = try viewer()
        let proved = try await viewer.reach(picked, by: only(direct, relay: false))
        try hosts.remove(key: hostKey.publicKey)
        do { _ = try await viewer.authenticate(proved); Issue.record("It opened") } catch AuthError.hostChanged {}
        #expect(viewerKey.used.value == 0)
    }

    @Test func withoutARelayOneThatIsAwayIsJustAway() async throws {
        await #expect(throws: StreamError.self) { try await viewer().reach(picked, by: Ways(direct: { _ in throw StreamError.unreachable("") })) }
        await #expect(throws: StreamError.self) { try await viewer().reach(picked, by: Ways(direct: nil)) }
    }

    /// The person takes longer than a computer may, and the connection is still the same one.
    @Test func afterTheProofItStays() async throws {
        // On a slow machine the proof may miss the short limit, and then the relay is right. That says nothing about the time after the proof, so the long one follows.
        for limit in [Duration.seconds(2), .seconds(15)] {
            let near = End(), far = End(), direct = try right(near)
            var slow = viewerKey
            slow.meanwhile = { try? await Task.sleep(for: limit + .seconds(1)) }
            let viewer = try viewer(slow), ways = Ways(direct: { _ in try await direct() }, relay: { far.calls.increment(); throw StreamError.closed }, directLimit: limit)
            guard let proved = try? await viewer.reach(picked, by: ways) else {
                #expect(far.calls.value == 1, "Too late for the direct way, so the relay was asked")
                #expect(viewerKey.used.value == 0, "Nobody was asked yet")
                continue
            }
            let (channel, _) = try await viewer.authenticate(proved)
            _ = await near.heard()
            channel.close()
            #expect(near.opened.value == 1)
            #expect(far.calls.value == 0)
            #expect(viewerKey.used.value == 1)
            return
        }
        Issue.record("It never proved itself in time")
    }

    @Test func aNoFromThePersonIsFinal() async throws {
        struct No: SigningKey {
            let publicKey: Data, asked = Counter()
            func sign(_ message: Data, reason: String) async throws -> Data { asked.increment(); throw IdentityError.cancelled }
        }
        let near = End(), far = End(), direct = try right(near), no = No(publicKey: viewerKey.publicKey)
        let ways = Ways(direct: { _ in try await direct() }, relay: try right(far), directLimit: .seconds(20))
        do { try await open(ways, viewer(no)); Issue.record("It opened") } catch IdentityError.cancelled {}
        _ = await near.heard()
        #expect(no.asked.value == 1 && near.calls.value == 1 && near.opened.value == 0 && far.calls.value == 0)
    }

    @Test func aNoFromTheComputerIsFinalToo() async throws {
        let near = End(), far = End(), direct = try right(near, knows: temporaryStore())
        let ways = Ways(direct: { _ in try await direct() }, relay: try right(far), directLimit: .seconds(20))
        do { try await open(ways, viewer()); Issue.record("It opened") } catch AuthError.denied(.unknownDevice) {}
        #expect(viewerKey.used.value == 1 && far.calls.value == 0)
    }

    @Test func calledOffNoOtherWayIsTried() async throws {
        let near = End(), far = End(), direct = wrong(.nothing, near), viewer = try viewer()
        let ways = Ways(direct: { _ in try await direct() }, relay: try right(far), directLimit: .seconds(20))
        let opening = Task { [picked] in try await viewer.reach(picked, by: ways) }
        try await within("the connection") { while !near.isConnected { try await Task.sleep(for: .milliseconds(5)) } }
        opening.cancel()
        await #expect(throws: (any Error).self) { try await opening.value }
        _ = await near.heard()
        #expect(far.calls.value == 0 && viewerKey.used.value == 0)
    }

    @Test(arguments: [false, true]) func calledOffOnTheLastWayItEndsAtOnce(relay: Bool) async throws {
        let end = End(), viewer = try viewer(patience: .seconds(50)), ways = only(wrong(.nothing, end), relay: relay)
        let opening = Task { [picked] in try await viewer.reach(picked, by: ways) }
        try await within("the connection") { while !end.isConnected { try await Task.sleep(for: .milliseconds(5)) } }
        let started = ContinuousClock.now
        opening.cancel()
        await #expect(throws: CancellationError.self) { try await opening.value }
        _ = await end.heard()
        #expect(ContinuousClock.now - started < .seconds(20) && viewerKey.used.value == 0)
    }

    @Test func calledOffAfterTheProofNothingIsAsked() async throws {
        let near = End(), direct = try right(near), viewer = try viewer()
        let proved = try await viewer.reach(picked, by: Ways(direct: { _ in try await direct() }))
        let opening = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await viewer.authenticate(proved)
        }
        await #expect(throws: (any Error).self) { try await opening.value }
        _ = await near.heard()
        #expect(near.opened.value == 0 && viewerKey.used.value == 0)
    }

    @Test(arguments: Answer.allCases) func aWallpaperVisitTakesTheSameWays(_ answer: Answer) async throws {
        let near = End(), far = End(), direct = wrong(answer, near), host = try #require(hosts.peer(withKey: hostKey.publicKey))
        let ways = Ways(direct: { _ in try await direct() }, relay: try right(far), directLimit: answer == .nothing ? .milliseconds(300) : .seconds(20))
        // This one has no wallpapers to give.
        guard case .notOffered = try await WallpaperVisitor(viewerKey: viewerKey.publicKey, deviceKey: deviceKey).visit(ways, host: host, have: nil, hosts: hosts) else { Issue.record("Something came"); return }
        #expect(await near.heard().isEmpty && far.calls.value == 1 && deviceKey.used.value == 0 && viewerKey.used.value == 0)
    }

    @Test func theTimeOfAVisitStartsWithConnecting() async throws {
        let near = End(), direct = try right(near), host = try #require(hosts.peer(withKey: hostKey.publicKey))
        let visitor = WallpaperVisitor(viewerKey: viewerKey.publicKey, deviceKey: deviceKey, timeout: .milliseconds(300))
        do {
            _ = try await visitor.visit(Ways(direct: { _ in try await Task.sleep(for: .milliseconds(400)); return try await direct() }), host: host, have: nil)
            Issue.record("It went on")
        } catch AuthError.timedOut {}
        _ = await near.heard()
        #expect(deviceKey.used.value == 0)
    }
}
