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
    final class App { var listens = false, isTaken = false, hasRelay = false, heard: [Bool] = [], saves = 0 }

    let lists = Memory(), app = App(), control: HostingControl
    /// As after a restart.
    var isSaved: Bool { HostingSwitch(in: lists).isOn }

    init() {
        control = HostingControl(HostingSwitch(in: lists))
        control.listen = { [app] in if app.isTaken { throw Taken() }; app.listens = true }
        control.stopListening = { [app] in app.listens = false }
        control.isStartedChanged = { [app] in app.heard.append($0) }
    }
    func turnOn(_ ownerIsHere: @escaping @MainActor () async -> Bool = { true }) -> Task<Void, Never> { control.turnOn(ownerIsHere: ownerIsHere) { [app] in app.saves += 1 } }

    /// The one that matters: otherwise the switch looks off, a click only turns it on again, and a restart opens this Mac.
    @Test(arguments: [true, false]) func whatDoesNotStartCanBeTurnedOff(atOnce: Bool) async {
        app.isTaken = atOnce
        await turnOn().value
        if !atOnce { control.failed(Taken()) }
        #expect(control.isChosen && !control.isOpen && isSaved && control.problem == "Couldn't start: Address already in use")
        control.turnOff()
        #expect(!control.isChosen && !isSaved && control.problem == nil && !app.listens && app.heard == (atOnce ? [] : [true, false]))
        // Too late, for something that was stopped.
        control.listens()
        control.failed(Taken())
        #expect(!control.isOpen && control.problem == nil)
    }

    /// After a restart too.
    @Test func whatWasChosenIsShownWhenItDoesNotStart() async {
        await turnOn().value
        let next = HostingControl(HostingSwitch(in: lists))
        next.listen = { throw Taken() }
        next.startIfChosen()
        #expect(next.isChosen && !next.isOpen && next.problem != nil)
        next.turnOff()
        let last = HostingControl(HostingSwitch(in: lists))
        last.listen = { Issue.record("It listens") }
        last.startIfChosen()
        #expect(!last.isChosen)
    }

    /// Without an account there is only this network.
    @Test func itIsOnlyOpenWhileItListens() async {
        await turnOn().value
        #expect(control.isChosen && !control.isOpen && app.listens && app.saves == 1 && app.heard == [true])
        control.listens()
        #expect(control.isOpen)
        control.waits(Taken())
        #expect(control.isChosen && !control.isOpen && control.problem == "Couldn't start: Address already in use")
        control.waits(Taken(), isNotAllowed: true)
        #expect(!control.isOpen && control.problem == "Tiptop may not use this network. Turn on Local Network for it.")
        control.listens()
        #expect(control.isOpen && control.problem == nil && app.heard == [true], "Waiting changes nothing for the account")
        control.failed(Taken())
        #expect(control.isChosen && !control.isOpen && !app.listens && control.problem != nil && app.heard == [true, false])
        control.turnOff()
        #expect(!control.isOpen && !isSaved && control.problem == nil && app.heard == [true, false])
    }

    /// The words follow both ways.
    @Test func theRelayIsAWayOfItsOwn() async {
        control.hasRelay = { [app] in app.hasRelay }
        app.hasRelay = true
        #expect(!control.isOpen, "Not chosen")
        await turnOn().value
        control.waits(Taken())
        #expect(control.isOpen && control.problem == "Only over the internet right now, not over this network")
        control.waits(Taken(), isNotAllowed: true)
        #expect(control.isOpen && control.problem == "Only over the internet. For this network too, turn on Local Network for Tiptop.")
        app.hasRelay = false
        #expect(!control.isOpen && control.problem?.contains("internet") == false)
        control.listens()
        #expect(control.isOpen && control.problem == nil)
        app.hasRelay = true
        control.failed(Taken())
        #expect(!control.isOpen && !control.isStarted)
    }

    /// Someone who said no to Local Network still opens this Mac from elsewhere. Turned off, nobody does.
    @Test(.timeLimit(.minutes(1))) func openingOverTheRelayWhileTheListenerWaits() async throws {
        let hostKey = SoftwareKey(), viewerKey = SoftwareKey(), devices = try temporaryStore(), hosts = try temporaryStore()
        _ = try devices.trust(key: viewerKey.publicKey, name: "Pro")
        _ = try hosts.trust(key: hostKey.publicKey, name: "Air")
        let host = HostAuthenticator(key: hostKey, name: "Air", devices: devices, pin: try temporaryPINs(), timeout: .seconds(10)) { _ in nil }
        let viewer = ViewerAuthenticator(key: viewerKey, deviceKey: SoftwareKey(), name: "Pro", hosts: hosts, pin: try temporaryPINs(), timeout: .seconds(10), askPIN: { _, _ in .cancel }, confirmCode: { _, _ in false })
        /// The door, as in the app.
        func open() async throws -> String {
            let (near, far) = try await connectedPair()
            async let answered: Void = { @MainActor [control] in if control.letsIn(far) { _ = try? await host.authenticate(far) } }()
            defer { near.close() }
            let (_, peer) = try await viewer.authenticate(near, expected: hostKey.publicKey)
            await answered
            return peer.name
        }
        await #expect(throws: (any Error).self) { try await open() }
        await turnOn().value
        control.waits(Taken(), isNotAllowed: true)
        #expect(try await open() == "Air")
        control.turnOff()
        await #expect(throws: (any Error).self) { try await open() }
        await turnOn().value
        control.failed(Taken())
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
