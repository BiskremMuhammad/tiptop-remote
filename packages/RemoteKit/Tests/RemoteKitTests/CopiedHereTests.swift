import Testing
@testable import RemoteKit

@Suite struct CopiedHereTests {
    @Test func copiedWhileLockedNeverGoesOut() {
        var here = CopiedHere(seen: 5)
        #expect(here.look(5, isLocked: true) == .nothing)
        #expect(here.look(6, isLocked: true) == .kept)
        #expect(here.look(6, isLocked: true) == .nothing)
        #expect(here.look(6, isLocked: false) == .nothing, "Also not after unlocking")
        #expect(here.look(6, isLocked: false) == .nothing)
        #expect(here.look(7, isLocked: false) == .new, "What is copied after that does")
    }

    @Test func copiedBeforeGoesOutOnce() {
        var here = CopiedHere(seen: 5)
        #expect(here.look(6, isLocked: false) == .new)
        #expect(here.look(6, isLocked: true) == .nothing && here.look(6, isLocked: false) == .nothing)
    }

    /// Between two looks nobody knows what came first.
    @Test func betweenTwoLooksItStaysHere() {
        var here = CopiedHere(seen: 5)
        #expect(here.look(6, isLocked: true) == .kept, "Copied, and locked right after")
        #expect(here.look(7, isLocked: false) == .kept, "Copied, and unlocked right after")
        #expect(here.look(8, isLocked: false) == .new)
        #expect(here.look(8, isLocked: true) == .nothing && here.look(8, isLocked: false) == .nothing && here.look(9, isLocked: false) == .new, "Locked and unlocked, and only then copied")
    }

    @Test func whatCameInIsNoNews() {
        var here = CopiedHere(seen: 5)
        #expect(here.look(5, isLocked: true) == .nothing)
        here.received(6)
        #expect(here.look(6, isLocked: true) == .nothing && here.look(6, isLocked: false) == .nothing)
        #expect(here.look(7, isLocked: false) == .new)
    }

    /// As when somebody opens a computer: what they copied just before is there at once.
    @Test func theOneThatOpensSendsWhatItHas() {
        var here = CopiedHere(seen: 4)
        #expect(here.look(5, isLocked: false) == .new)
    }
}
