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
    final class App { var listens = false, isTaken = false, heard: [Bool] = [], saves = 0 }

    let lists = Memory(), app = App(), control: HostingControl
    /// As after a restart.
    var isSaved: Bool { HostingSwitch(in: lists).isOn }

    init() {
        control = HostingControl(HostingSwitch(in: lists))
        control.listen = { [app] in if app.isTaken { throw Taken() }; app.listens = true }
        control.stopListening = { [app] in app.listens = false }
        control.isOpenChanged = { [app] in app.heard.append($0) }
    }
    func turnOn(_ ownerIsHere: @escaping @MainActor () async -> Bool = { true }) -> Task<Void, Never> { control.turnOn(ownerIsHere: ownerIsHere) { [app] in app.saves += 1 } }

    /// The one that matters: otherwise the switch looks off, a click only turns it on again, and a restart opens this Mac.
    @Test(arguments: [true, false]) func whatDoesNotStartCanBeTurnedOff(atOnce: Bool) async {
        app.isTaken = atOnce
        await turnOn().value
        if !atOnce { control.notOpen(Taken()) }
        #expect(control.isChosen && !control.isOpen && isSaved && control.problem == "Couldn't start: Address already in use")
        control.turnOff()
        #expect(!control.isChosen && !isSaved && control.problem == nil && !app.listens && app.heard.isEmpty)
        // Too late, for something that was stopped.
        control.opened()
        control.notOpen(Taken())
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

    @Test func itIsOnlyOpenWhileItListens() async {
        await turnOn().value
        #expect(control.isChosen && !control.isOpen && app.listens && app.saves == 1)
        control.opened()
        control.opened()
        #expect(control.isOpen && app.heard == [true])
        control.notOpen(Taken())
        #expect(control.isChosen && !control.isOpen && control.problem != nil && app.heard == [true, false])
        control.opened()
        #expect(control.isOpen && control.problem == nil)
        control.turnOff()
        #expect(!control.isOpen && !isSaved && !app.listens && app.heard == [true, false, true, false])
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
        control.opened()
        lists.isFull = true
        control.turnOff()
        #expect(!control.isChosen && !control.isOpen && !app.listens && !isSaved)
    }
}
#endif
