#if os(macOS)
import Foundation
import Testing
@testable import RemoteKit

@MainActor @Suite struct HostingControlTests {
    struct Taken: LocalizedError { var errorDescription: String? { "Address already in use" } }
    struct Full: Error {}
    /// Lists in memory, on a disk that may be full.
    final class Memory: Lists, @unchecked Sendable {
        private let lock = NSLock()
        private var kept: [String: Data] = [:]
        var isFull = false
        func read(_ name: String) throws -> Data? { lock.withLock { kept[name] } }
        func write(_ name: String, _ data: Data, takesAway: Bool) throws { if isFull { throw Full() }; lock.withLock { kept[name] = data } }
        func remove(_ name: String) throws { lock.withLock { kept[name] = nil }; if isFull { throw ListError.notYet } }
    }
    /// What the control told the app to do.
    final class App { var listens = false, isTaken = false, tries = 0, heard: [Bool] = [], saves = 0 }

    let lists = Memory(), app = App(), control: HostingControl
    /// As after a restart.
    var isSaved: Bool { HostingSwitch(in: lists).isOn }

    init() {
        control = HostingControl(HostingSwitch(in: lists), calm: .milliseconds(100), pause: .milliseconds(200))
        control.listen = { [app] in app.tries += 1; if app.isTaken { throw Taken() }; app.listens = true }
        control.stopListening = { [app] in app.listens = false }
        control.isChosenChanged = { [app] in app.heard.append($0) }
    }
    /// Longer than anything that waits here.
    func aWhile() async throws { try await Task.sleep(for: .milliseconds(400)) }
    func turnOn(_ ownerIsHere: @escaping @MainActor () async -> Bool = { true }) -> Task<Void, Never> { control.turnOn(ownerIsHere: ownerIsHere) { [app] in app.saves += 1 } }

    /// The one that matters: otherwise the switch looks off, a click only turns it on again, and a restart opens this Mac.
    @Test(arguments: [true, false]) func whatDoesNotStartCanBeTurnedOff(atOnce: Bool) async throws {
        app.isTaken = atOnce
        await turnOn().value
        if !atOnce { control.failed(Taken()) }
        try await until { control.isStuck }
        #expect(control.isChosen && !control.isOpen && isSaved && control.problem == "Couldn't start: Address already in use")
        control.turnOff()
        #expect(!control.isChosen && !isSaved && control.problem == nil && !app.listens && app.heard == [true, false])
        // Too late, for something that was stopped.
        control.listens()
        control.failed(Taken())
        #expect(!control.isOpen && !control.isStuck && control.problem == nil)
        let tries = app.tries
        try await aWhile()
        control.tryAgain()
        #expect(app.tries == tries && !app.listens, "Off ends the tries")
    }

    private func until(_ what: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(45)
        while !what(), .now < end { try await Task.sleep(for: .milliseconds(10)) }
        try #require(what())
    }

    /// A restart in the middle of the first start: the remembered step chooses the page, and only the owner's yes makes this Mac listen.
    @Test func aRememberedStepTurnsNothingOn() async throws {
        let name = "tiptop-tests-\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        FirstStartMemory(defaults).isAllowing = true
        // They pressed "Turn on", and then no.
        await turnOn { false }.value

        let memory = FirstStartMemory(defaults)
        #expect(memory.isAllowing && !memory.wasAsked)
        control.startIfChosen()
        func page() -> FirstStart? {
            var facts = FirstStart.Facts()
            facts.isSignedOut = false; facts.isOnAccount = true; facts.canBeOpened = true; facts.isAllowed = false
            facts.isOn = control.isChosen; facts.wasAsked = memory.wasAsked; facts.isAllowing = memory.isAllowing
            return FirstStart.now(facts)
        }
        #expect(page() == .question, "It asks again")
        memory.wasAsked = true
        #expect(page() == nil)
        try await aWhile()
        #expect(!control.isChosen && !control.isOpen && !isSaved && !app.listens && app.tries == 0 && app.heard.isEmpty)
        await turnOn().value
        #expect(page() == .permissions && app.listens && isSaved)
    }

    /// After a restart too.
    @Test func whatWasChosenIsShownWhenItDoesNotStart() async throws {
        await turnOn().value
        let next = HostingControl(HostingSwitch(in: lists), calm: .milliseconds(1), pause: .seconds(60))
        next.listen = { throw Taken() }
        next.startIfChosen()
        try await until { next.isStuck }
        #expect(next.isChosen && !next.isOpen && next.problem != nil)
        next.turnOff()
        let last = HostingControl(HostingSwitch(in: lists))
        last.listen = { Issue.record("It listens") }
        last.startIfChosen()
        #expect(!last.isChosen)
    }

    /// Without an account there is only this network.
    @Test func whatItSaysWithoutAnAccount() async throws {
        await turnOn().value
        try await aWhile()
        #expect(control.isOpen && control.problem == nil && app.listens && app.saves == 1, "Calm until there is a problem")
        control.waits(isNotAllowed: false)
        #expect(control.isOpen && control.problem == nil, "And for a moment after")
        try await until { control.isStuck }
        #expect(control.isChosen && !control.isOpen && control.problem == "No network right now. It goes on by itself.")
        control.waits(isNotAllowed: true)
        #expect(!control.isOpen && control.problem == "Tiptop Remote may not use this network. Turn on Local Network for it.")
        control.listens()
        #expect(control.isOpen && control.problem == nil, "Good news counts at once")
        #expect(app.heard == [true] && app.tries == 1, "The one that waits goes on by itself")
        control.turnOff()
        #expect(!control.isOpen && !isSaved && control.problem == nil && app.heard == [true, false])
    }

    @Test func whatItSaysWithTheRelay() async throws {
        control.relay(isConnected: true)
        #expect(!control.isOpen, "Not chosen")
        await turnOn().value
        control.waits(isNotAllowed: false)
        #expect(control.isOpen && control.problem == "Only over the internet right now, not over this network")
        control.waits(isNotAllowed: true)
        let without = "Only over the internet. For this network too, turn on Local Network for Tiptop Remote."
        #expect(control.isOpen && control.problem == without)
        // It is lost and back at once, again and again.
        for _ in 0..<8 {
            control.relay(isConnected: false)
            #expect(control.isOpen && control.problem == without)
            try await Task.sleep(for: .milliseconds(20))
            control.relay(isConnected: true)
        }
        #expect(control.isOpen && control.problem == without)
        control.relay(isConnected: false)
        try await until { control.isStuck }
        #expect(!control.isOpen && control.problem?.contains("internet") == false)
        control.relay(isConnected: true)
        #expect(control.isOpen && control.problem == without)
        control.listens()
        control.relay(isConnected: false)
        try await aWhile()
        #expect(control.isOpen && control.problem == nil)
    }

    /// Nobody may be sitting at this Mac.
    @Test func whatFailedIsTriedAgain() async throws {
        app.isTaken = true
        control.relay(isConnected: true)
        await turnOn().value
        #expect(control.isOpen && control.problem == "Only over the internet right now, not over this network", "The relay goes on")
        try await until { app.tries >= 3 }
        #expect(app.heard == [true], "Nobody is sent away")
        // Right after waking up. Then nothing is left to try.
        app.isTaken = false
        control.tryAgain()
        #expect(app.listens)
        control.listens()
        let tries = app.tries
        control.tryAgain()
        try await aWhile()
        #expect(app.tries == tries && control.problem == nil)
    }

    /// 0.2, 0.4 and 0.8 seconds later. A slow computer only makes it later.
    @Test func itTriesLessOften() async throws {
        var tries: [ContinuousClock.Instant] = []
        control.listen = { tries.append(.now); throw Taken() }
        await turnOn().value
        try await until { tries.count >= 4 }
        for (number, wait) in [200, 400, 800].enumerated() where tries.count > number + 1 { #expect(tries[number + 1] - tries[number] >= .milliseconds(wait)) }
    }

    @Test func theNewerMessageWins() async throws {
        await turnOn().value
        control.waits(isNotAllowed: false)
        try await until { control.isStuck }
        control.failure = "Couldn't remove it"
        #expect(control.problem == "Couldn't remove it")
        control.waits(isNotAllowed: false)
        #expect(control.problem == "Couldn't remove it", "Nothing new")
        control.waits(isNotAllowed: true)
        #expect(control.problem == "Tiptop Remote may not use this network. Turn on Local Network for it.")
        // Each new try brings one of these back. The message about the device stays until something else happens.
        control.failure = "Couldn't remove it"
        for isNotAllowed in [false, true, false] { control.waits(isNotAllowed: isNotAllowed); #expect(control.problem == "Couldn't remove it") }
        // It worked in between, so this is news again.
        control.listens()
        control.waits(isNotAllowed: false)
        #expect(control.failure == nil)
    }

    /// Whoever is still proving who they are when it is turned off has to come again, also when it is on again a moment later.
    @Test(.timeLimit(.minutes(1))) func offClosesEveryConnectionAtTheDoor() async throws {
        let hostKey = SoftwareKey(), viewerKey = SoftwareKey(), devices = try temporaryStore(), hosts = try temporaryStore()
        _ = try devices.trust(key: viewerKey.publicKey, name: "Pro")
        _ = try hosts.trust(key: hostKey.publicKey, name: "Air")
        /// Face ID takes until this is told.
        struct Waiting: SigningKey {
            let key: SoftwareKey, asked: Counter, goOn: Counter
            var publicKey: Data { key.publicKey }
            func sign(_ message: Data, reason: String) async throws -> Data {
                asked.increment()
                while goOn.value == 0 { try await Task.sleep(for: .milliseconds(5)) }
                return try await key.sign(message, reason: reason)
            }
        }
        let key = Waiting(key: viewerKey, asked: Counter(), goOn: Counter())
        let host = HostAuthenticator(key: hostKey, name: "Air", devices: devices, pin: try temporaryPINs(), timeout: .seconds(30)) { _ in nil }
        let viewer = ViewerAuthenticator(key: key, deviceKey: SoftwareKey(), name: "Pro", hosts: hosts, pin: try temporaryPINs(), wallpapers: nil, timeout: .seconds(30), askPIN: { _, _ in .cancel }, confirmCode: { _, _ in false })
        let (near, far) = try await connectedPair()
        var strangers = Strangers()
        strangers.add(far, from: "relay")
        let hosting = Task { try await host.authenticate(far) }
        let viewing = Task { try await viewer.authenticate(near, picked: .known(hostKey.publicKey, name: "Air")) }
        try await until { key.asked.value == 1 }
        await turnOn().value
        control.turnOff()
        strangers.leaveAll()
        await turnOn().value
        key.goOn.increment()
        await #expect(throws: (any Error).self) { try await hosting.value }
        await #expect(throws: (any Error).self) { try await viewing.value }
        let isStillThere = strangers.remove(far)
        #expect(!isStillThere, "Also one that had just proved everything")
        let (other, next) = try await connectedPair()
        strangers.add(next, from: "relay")
        let isThere = strangers.remove(next)
        #expect(isThere)
        other.close(); next.close()
    }

    /// Someone who said no to Local Network still opens this Mac from elsewhere. Turned off, nobody does.
    @Test(.timeLimit(.minutes(1))) func openingOverTheRelayWhileTheListenerWaits() async throws {
        let hostKey = SoftwareKey(), viewerKey = SoftwareKey(), devices = try temporaryStore(), hosts = try temporaryStore()
        _ = try devices.trust(key: viewerKey.publicKey, name: "Pro")
        _ = try hosts.trust(key: hostKey.publicKey, name: "Air")
        let host = HostAuthenticator(key: hostKey, name: "Air", devices: devices, pin: try temporaryPINs(), timeout: .seconds(10)) { _ in nil }
        let viewer = ViewerAuthenticator(key: viewerKey, deviceKey: SoftwareKey(), name: "Pro", hosts: hosts, pin: try temporaryPINs(), wallpapers: nil, timeout: .seconds(10), askPIN: { _, _ in .cancel }, confirmCode: { _, _ in false })
        /// The door, as in the app.
        func open() async throws -> String {
            let (near, far) = try await connectedPair()
            async let answered: Void = { @MainActor [control] in if control.letsIn(far) { _ = try? await host.authenticate(far) } }()
            defer { near.close() }
            let (_, peer) = try await viewer.authenticate(near, picked: .known(hostKey.publicKey, name: "Air"))
            await answered
            return peer.name
        }
        await #expect(throws: (any Error).self) { try await open() }
        await turnOn().value
        control.waits(isNotAllowed: true)
        #expect(try await open() == "Air")
        control.turnOff()
        await #expect(throws: (any Error).self) { try await open() }
        // Another app has the port.
        await turnOn().value
        control.failed(Taken())
        #expect(try await open() == "Air")
        control.turnOff()
        await #expect(throws: (any Error).self) { try await open() }
    }

    @Test func onlyTheLastClickCounts() async {
        // Off while the owner is still asked, who then says yes.
        let late = turnOn { [control] in control.turnOff(); return true }
        await late.value
        #expect(!control.isChosen && !isSaved && !app.listens && app.saves == 0)
        // Also before the question is there.
        let early = turnOn()
        control.turnOff()
        await early.value
        #expect(!control.isChosen && !isSaved)
        await turnOn { false }.value
        #expect(!control.isChosen && !isSaved)
    }

    @Test func whatCannotBeSaved() async {
        lists.isFull = true
        await turnOn().value
        #expect(!control.isChosen && !app.listens && control.problem?.hasPrefix("Couldn’t turn this on") == true)
        lists.isFull = false
        await turnOn().value
        control.listens()
        lists.isFull = true
        control.turnOff()
        #expect(!control.isChosen && !control.isOpen && !app.listens && !isSaved)
    }
}
#endif
