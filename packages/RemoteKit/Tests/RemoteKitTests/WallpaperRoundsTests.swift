import CryptoKit
import Foundation
import Testing
@testable import RemoteKit

/// When a device asks, and what makes it stop.
@MainActor @Suite(.timeLimit(.minutes(1))) struct WallpaperRoundsTests {
    /// A computer that answers visits. It can take its time.
    @MainActor final class Computer {
        let key = SoftwareKey(), devices: PeerStore, visits = WallpaperVisits(), pin: PINStore
        var calls = 0, ended = 0, isSlow = false, streams: [any ByteStream] = []
        init(_ viewer: SoftwareKey, _ device: SoftwareKey, _ file: WallpaperFile?) throws {
            devices = try temporaryStore(); pin = try temporaryPINs()
            _ = try devices.trust(key: viewer.publicKey, name: "Phone", deviceKey: device.publicKey)
            visits.show(file)
        }
        var peer: Peer { Peer(key: key.publicKey, name: "Studio") }
        func connect() async throws -> any ByteStream {
            // On its own: a visit that ends while it connects must not cancel the helper in the middle.
            let (near, far) = try await Task { try await connectedPair() }.value
            calls += 1
            streams.append(near)
            let isSlow = isSlow
            let host = HostAuthenticator(key: key, name: "Studio", devices: devices, pin: pin, timeout: .seconds(20), visits: visits, visitMayGoOn: {
                if isSlow { try? await Task.sleep(for: .seconds(15)) }
                return !Task.isCancelled
            }) { _ in nil }
            Task { do { _ = try await host.authenticate(far); Issue.record("It was opened") } catch {}; ended += 1 }
            return near
        }
    }

    let viewerKey = SoftwareKey(), deviceKey = SoftwareKey(), hosts: PeerStore, store: WallpaperStore, settings = temporarySettings()
    let studio: Computer, air: Computer
    let changes = Counter(), rounds: WallpaperRounds

    init() throws {
        let hosts = try temporaryStore(), file = try #require(WallpaperFile(painted(200, 120)))
        let studio = try Computer(viewerKey, deviceKey, file), air = try Computer(viewerKey, deviceKey, file)
        for computer in [studio, air] { _ = try hosts.trust(key: computer.key.publicKey, name: "Studio") }
        store = WallpaperStore(folder: keyFolder().appending(path: "Wallpapers"), sealingKey: SymmetricKey(size: .bits256), hosts: hosts, settings: settings)
        let changes = changes
        rounds = WallpaperRounds(store: store, hosts: hosts, visitor: WallpaperVisitor(viewerKey: viewerKey.publicKey, deviceKey: deviceKey), pause: .milliseconds(50), ways: { id in
            let computer = id == studio.peer.id ? studio : air
            return Ways(direct: { _ in try await computer.connect() })
        }, changed: { changes.increment() })
        (self.hosts, self.studio, self.air) = (hosts, studio, air)
    }

    var ids: [String] { [studio.peer.id, air.peer.id] }
    func has(_ computer: Computer) -> Bool { rounds.wallpaper(of: computer.peer.id) != nil }
    /// Not more often: each look opens a file, and all these tests share the main thread with others.
    func until(_ what: Comment, _ check: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(45)
        while .now < end { if check() { return }; try await Task.sleep(for: .milliseconds(50)) }
        Issue.record(what)
    }
    /// Long enough for a round to begin, if one wanted to.
    func moment() async throws { try await Task.sleep(for: .milliseconds(300)) }

    /// Which system it runs and its picture are told together, or our own picture would light up in between.
    @Test func aFirstVisitIsToldOnce() async throws {
        let id = studio.peer.id, hosts = hosts, store = store, studio = studio
        var told: [Bool] = []
        let rounds = WallpaperRounds(store: store, hosts: hosts, visitor: WallpaperVisitor(viewerKey: viewerKey.publicKey, deviceKey: deviceKey), pause: .seconds(30),
                                     ways: { _ in Ways(direct: { _ in try await studio.connect() }) }, changed: { told.append(hosts.all.first { $0.id == id }?.system != nil && store.wallpaper(of: id) != nil) })
        rounds.reachable = [id]
        rounds.isInUse = true
        try await until("It was told") { !told.isEmpty }
        try await moment()
        #expect(told == [true])
        rounds.isInUse = false
    }

    /// Until the pictures of the devices have black screens there is nowhere to show a wallpaper.
    @Test func withoutBlackScreensNobodyIsAsked() async throws {
        let calls = Counter(), rounds = WallpaperRounds(store: store, hosts: hosts, visitor: WallpaperVisitor(viewerKey: viewerKey.publicKey, deviceKey: deviceKey), canShow: false, pause: .milliseconds(50),
                                                        ways: { _ in calls.increment(); throw StreamError.closed }, changed: {})
        rounds.reachable = ids
        rounds.isInUse = true
        rounds.setOn(false); rounds.setOn(true)
        try await moment()
        #expect(calls.value == 0)
    }

    @Test func itAsksOnlyWhileTheAppIsInFrontAndUnlocked() async throws {
        rounds.reachable = ids
        try await moment()
        #expect(studio.calls == 0 && air.calls == 0)
        rounds.isInUse = true
        try await until("both pictures, and the screen hears of both") { has(studio) && has(air) && changes.value >= 2 }
        #expect(studio.calls == 1 && air.calls == 1)
        #expect(viewerKey.used.value == 0, "Nobody was asked")
        try await moment()
        #expect(studio.calls == 1 && air.calls == 1, "Not again today")
    }

    @Test func aComputerThatCannotBeReachedIsLeftAlone() async throws {
        rounds.isInUse = true
        try await moment()
        #expect(studio.calls == 0)
        rounds.reachable = [studio.peer.id]
        try await until("the picture") { has(studio) }
        #expect(air.calls == 0)
    }

    /// As on a phone, where `isInUse` always is what the lock says.
    @Test func aLockThatClosesEndsAVisit() async throws {
        var lock = AppLock()
        studio.isSlow = true
        rounds.reachable = [studio.peer.id]
        lock.becameActive()
        rounds.isInUse = lock.isInUse
        try await moment()
        #expect(studio.calls == 0, "In front, but locked")
        let asked = lock.askByItself(), isOpen = lock.answered(try #require(asked), .yes)
        #expect(isOpen)
        rounds.isInUse = lock.isInUse
        try await until("a call") { studio.calls == 1 }
        // Even the app switcher is enough, and then it locks.
        lock.becameInactive()
        #expect(!lock.isInUse)
        rounds.isInUse = lock.isInUse
        let stream = try #require(studio.streams.first), started = ContinuousClock.now
        await #expect(throws: (any Error).self) { while true { _ = try await stream.receive(exactly: 1) } }
        #expect(ContinuousClock.now - started < .seconds(5))
        lock.wentToBackground()
        lock.becameActive()
        rounds.isInUse = lock.isInUse
        try await moment()
        #expect(studio.calls == 1 && !has(studio), "Nobody has unlocked it again")
    }

    @Test func oneAfterTheOther() async throws {
        studio.isSlow = true
        rounds.reachable = ids
        rounds.isInUse = true
        try await until("a call") { studio.calls + air.calls == 1 }
        try await moment()
        #expect(studio.calls + air.calls == 1)
        rounds.isInUse = false
    }

    @Test(arguments: ["a computer is opened", "the app is left", "all are turned off", "this one is turned off", "it is removed", "signed out"])
    func aVisitEndsAtOnceWhen(_ what: String) async throws {
        studio.isSlow = true
        rounds.reachable = [studio.peer.id]
        rounds.isInUse = true
        try await until("a call") { studio.calls == 1 }
        try await Task.sleep(for: .milliseconds(150))
        let id = studio.peer.id
        switch what {
        case "a computer is opened": rounds.isBusy = true
        case "the app is left": rounds.isInUse = false
        case "all are turned off": rounds.setOn(false)
        case "this one is turned off": rounds.setOn(false, for: id)
        case "it is removed": try hosts.remove(key: studio.key.publicKey); rounds.listChanged()
        default: rounds.signedOut()
        }
        // Our end is closed, long before the slow computer is done.
        let stream = try #require(studio.streams.first), started = ContinuousClock.now
        await #expect(throws: (any Error).self) { while true { _ = try await stream.receive(exactly: 1) } }
        #expect(ContinuousClock.now - started < .seconds(5))
        #expect(!has(studio))
        // Signing out leaves the computers that were paired by hand, so it may ask those again at once.
        guard what != "signed out" else { rounds.isInUse = false; return }
        try await moment()
        #expect(studio.calls == 1)
    }

    @Test func nothingIsAskedWhileAComputerIsOpenAndItGoesOnAfterwards() async throws {
        rounds.isBusy = true
        rounds.reachable = ids
        rounds.isInUse = true
        try await moment()
        #expect(studio.calls == 0 && air.calls == 0)
        rounds.isBusy = false
        try await until("both pictures") { has(studio) && has(air) }
    }

    @Test func turningOffDeletesAndTurningOnAsksAgain() async throws {
        rounds.reachable = ids
        rounds.isInUse = true
        try await until("both pictures") { has(studio) && has(air) }
        rounds.setOn(false, for: studio.peer.id)
        #expect(!has(studio) && has(air) && settings.isOn && !settings.isOn(for: studio.peer.id))
        rounds.setOn(false)
        #expect(!has(air) && !settings.isOn)
        try await moment()
        #expect(studio.calls == 1 && air.calls == 1)
        rounds.setOn(true)
        try await until("the one that is on") { has(air) }
        #expect(!has(studio) && studio.calls == 1)
        rounds.setOn(true, for: studio.peer.id)
        try await until("the other one") { has(studio) }
    }

    @Test func removingAndSigningOutDelete() async throws {
        rounds.reachable = ids
        rounds.isInUse = true
        try await until("both pictures") { has(studio) && has(air) }
        rounds.setOn(false, for: studio.peer.id)
        try hosts.remove(key: studio.key.publicKey)
        rounds.forget(studio.peer.id)
        #expect(settings.isOn(for: studio.peer.id), "If it comes back, it starts anew")
        #expect(has(air))
        rounds.isUnknown(at: air.peer.id)
        #expect(!has(air))
        rounds.isInUse = false
        rounds.signedOut()
        #expect(!has(air) && hosts.all.count == 1, "Only the pictures go")
    }

    @Test func afterASessionItAsksAgain() async throws {
        let id = studio.peer.id, own = WallpaperVisitor(viewerKey: viewerKey.publicKey, deviceKey: deviceKey)
        // Its picture came a moment ago, so there would be a day until the next visit.
        let news = try await own.visit(studio.connect(), host: studio.peer, have: nil)
        #expect(store.take(news, from: id))
        rounds.reachable = [id]
        rounds.isInUse = true
        try await moment()
        #expect(studio.calls == 1, "Not yet")
        rounds.isBusy = true
        store.opened(id, offersWallpaper: true)
        // Its owner doesn't want it shown any more.
        studio.visits.show(nil)
        try await moment()
        #expect(studio.calls == 1 && has(studio), "It is open")
        // The app isn't in front when the session ends.
        rounds.isInUse = false
        rounds.isBusy = false
        try await moment()
        #expect(studio.calls == 1)
        rounds.isInUse = true
        try await until("the picture is gone") { !has(studio) }
        try await moment()
        #expect(studio.calls == 2, "Once")
    }

    @Test func theScreenHearsWhichSystemAComputerRuns() async throws {
        studio.visits.show(nil)
        rounds.reachable = [studio.peer.id]
        rounds.isInUse = true
        try await until("the system") { hosts.peer(withKey: studio.key.publicKey)?.system == HostSystem.here && changes.value == 1 }
        #expect(!has(studio))
    }

    /// The list couldn't let it go, so it is still one of the owner's.
    @Test func onlyAComputerThatIsReallyGoneIsForgotten() async throws {
        let id = studio.peer.id
        rounds.reachable = [id]
        rounds.isInUse = true
        try await until("the picture") { has(studio) }
        rounds.forget(id)
        #expect(has(studio))
        rounds.setOn(false, for: id)
        rounds.forget(id)
        #expect(!settings.isOn(for: id))
        try hosts.remove(key: studio.key.publicKey)
        rounds.forget(id)
        #expect(settings.isOn(for: id) && !has(studio))
    }

    /// The computer is there, but says no or breaks off: never one call after the other.
    @Test func aFailedVisitIsNotRepeatedAllTheTime() async throws {
        try studio.devices.remove(key: viewerKey.publicKey)
        air.visits.show(nil)
        rounds.reachable = ids
        rounds.isInUse = true
        try await until("both calls") { studio.calls == 1 && air.calls == 1 }
        try await moment()
        #expect(studio.calls == 1 && air.calls == 1 && hosts.all.count == 2, "And the computer stays on the list")
    }
}
