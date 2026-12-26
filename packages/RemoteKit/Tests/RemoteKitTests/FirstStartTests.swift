import Testing
@testable import RemoteKit

@Suite struct FirstStartTests {
    private func facts(_ change: (inout FirstStart.Facts) -> Void = { _ in }) -> FirstStart.Facts { var facts = FirstStart.Facts(); change(&facts); return facts }

    @Test func aNewMacGoesThroughAllOfIt() {
        var mac = facts { $0.canBeOpened = true; $0.isAllowed = false }
        #expect(FirstStart.now(mac) == .welcome)
        // The other device still has to say yes.
        mac.isSignedOut = false
        #expect(FirstStart.now(mac) == nil)
        mac.isOnAccount = true
        #expect(FirstStart.now(mac) == .question)
        // Pressing "Turn on" isn't enough. It stays until the owner was there.
        mac.isAllowing = true
        #expect(FirstStart.now(mac) == .question)
        mac.isOn = true
        #expect(FirstStart.now(mac) == .permissions)
        mac.wasAsked = true
        #expect(FirstStart.now(mac) == .permissions, "Also after macOS restarted the app")
        mac.isAllowed = true
        #expect(FirstStart.now(mac) == nil)
    }

    @Test func everyNoCounts() {
        #expect(FirstStart.now(facts { $0.skippedWelcome = true }) == nil)
        var mac = facts { $0.canBeOpened = true; $0.isSignedOut = false; $0.isOnAccount = true; $0.wasAsked = true; $0.isAllowed = false }
        #expect(FirstStart.now(mac) == nil)
        // Turned on in Settings later, which has its own rows for the permissions.
        mac.isOn = true
        #expect(FirstStart.now(mac) == nil)
    }

    @Test func aMacWithComputersIsAskedToo() {
        #expect(FirstStart.now(facts { $0.canBeOpened = true; $0.isSignedOut = false; $0.isOnAccount = true; $0.hasComputers = true }) == .question)
    }

    @Test func whoeverUsesItWithoutAnAccountSeesNothingNew() {
        #expect(FirstStart.now(facts { $0.hasComputers = true; $0.canBeOpened = true }) == nil)
        #expect(FirstStart.now(facts { $0.isOn = true; $0.canBeOpened = true; $0.isAllowed = false }) == nil)
        #expect(FirstStart.now(facts { $0.hasServer = false; $0.canBeOpened = true }) == nil)
    }

    @Test func aPhoneIsNeverAskedToBeOpened() {
        #expect(FirstStart.now(facts { $0.isSignedOut = false; $0.isOnAccount = true }) == nil)
        #expect(FirstStart.now(facts()) == .welcome)
    }
}
