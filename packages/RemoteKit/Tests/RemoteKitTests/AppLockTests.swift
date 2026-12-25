import CryptoKit
import Foundation
import Testing
@testable import RemoteKit

/// The lock as a class, because `#expect` can't call what changes a struct.
private final class Phone {
    private var lock = AppLock()
    var isLocked: Bool { lock.isLocked }
    func shows(ownQuestion: Bool, computerIsOpen: Bool = false) -> AppLock.Page { lock.shows(ownQuestion: ownQuestion, computerIsOpen: computerIsOpen) }
    func becameActive() { lock.becameActive() }
    func becameInactive() { lock.becameInactive() }
    func wentToBackground() { lock.wentToBackground() }
    func askByItself() -> AppLock.Ticket? { lock.askByItself() }
    func ask() -> AppLock.Ticket? { lock.ask() }
    @discardableResult func usePIN() -> Bool { lock.usePIN() }
    func isWaiting(for ticket: AppLock.Ticket) -> Bool { lock.isWaiting(for: ticket) }
    func tookTooLong(_ ticket: AppLock.Ticket) -> Bool { lock.tookTooLong(ticket) }
    func checkPIN() -> AppLock.Ticket? { lock.checkPIN() }
    func answered(_ ticket: AppLock.Ticket, _ answer: AppLock.Answer) -> Bool { lock.answered(ticket, answer) }
    func answered(_ ticket: AppLock.Ticket, _ verdict: PINStore.Verdict) -> Bool { lock.answered(ticket, verdict) }
}

@Suite struct AppLockTests {
    private func shown(_ lock: Phone) -> AppLock.Page { lock.shows(ownQuestion: false) }

    /// Started, asked and answered with yes.
    private func unlocked() throws -> Phone {
        let lock = Phone()
        lock.becameActive()
        let ticket = try #require(lock.askByItself())
        #expect(lock.answered(ticket, .yes))
        return lock
    }
    /// Asked, and the person pressed Cancel.
    private func cancelled() throws -> Phone {
        let lock = Phone()
        lock.becameActive()
        let ticket = try #require(lock.askByItself())
        #expect(!lock.answered(ticket, .cancelled))
        return lock
    }

    @Test func itStartsLockedAndAsksOnceItIsActive() {
        let lock = Phone()
        #expect(lock.isLocked && shown(lock) == .asking)
        #expect(lock.askByItself() == nil)
        lock.becameActive()
        #expect(lock.askByItself() != nil && lock.isLocked)
    }

    @Test func aYesOpensIt() throws {
        #expect(try shown(unlocked()) == .open)
    }

    @Test func theLockPageIsThereUnderItsOwnQuestion() {
        let lock = Phone()
        lock.becameActive()
        _ = lock.askByItself()
        lock.becameInactive()
        #expect(shown(lock) == .asking && lock.shows(ownQuestion: true) == .asking)
    }

    /// The question makes the app inactive and then active again. That must not start another one.
    @Test func faceIDDoesNotAskInACircle() throws {
        let lock = Phone()
        lock.becameActive()
        let ticket = try #require(lock.askByItself())
        lock.becameInactive()
        #expect(lock.askByItself() == nil)
        #expect(lock.answered(ticket, .yes))
        #expect(shown(lock) == .covered)
        lock.becameActive()
        #expect(shown(lock) == .open && lock.askByItself() == nil)
    }

    @Test func aLookIntoTheSwitcherOnlyCovers() throws {
        let lock = try unlocked()
        lock.becameInactive()
        #expect(shown(lock) == .covered && !lock.isLocked)
        lock.becameActive()
        #expect(shown(lock) == .open && lock.askByItself() == nil)
    }

    @Test func theBackgroundLocksAndComingBackAsks() throws {
        let lock = try unlocked()
        lock.becameInactive()
        lock.wentToBackground()
        #expect(lock.isLocked && shown(lock) == .asking && lock.askByItself() == nil)
        lock.becameActive()
        #expect(lock.askByItself() != nil && shown(lock) == .asking)
    }

    /// Opening a computer asks too. The app stays visible under that, but not in the background, and not once the question is over.
    @Test func ourOwnQuestionDoesNotCoverUnlessTheAppIsLeft() throws {
        let lock = try unlocked()
        lock.becameInactive()
        #expect(lock.shows(ownQuestion: true) == .open && lock.shows(ownQuestion: false) == .covered)
        lock.wentToBackground()
        #expect(lock.shows(ownQuestion: true) == .asking && lock.isLocked)
    }

    @Test func anOpenComputerIsCoveredEvenUnderOurOwnQuestion() throws {
        let lock = try unlocked()
        #expect(lock.shows(ownQuestion: false, computerIsOpen: true) == .open)
        lock.becameInactive()
        #expect(lock.shows(ownQuestion: true, computerIsOpen: true) == .covered)
        #expect(lock.shows(ownQuestion: false, computerIsOpen: true) == .covered)
        lock.becameActive()
        #expect(lock.shows(ownQuestion: true, computerIsOpen: true) == .open)
    }

    @Test func theFirstOfTwoQuestionsInOneLockComesTooLate() throws {
        let lock = Phone()
        lock.becameActive()
        let first = try #require(lock.askByItself())
        #expect(!lock.answered(first, .cancelled))
        let second = try #require(lock.ask())
        #expect(!lock.answered(first, .yes) && lock.isLocked && shown(lock) == .asking)
        #expect(lock.answered(second, .yes) && !lock.isLocked)
    }

    @Test func aLateYesDoesNothing() throws {
        let lock = Phone()
        lock.becameActive()
        let old = try #require(lock.askByItself())
        lock.becameInactive()
        lock.wentToBackground()
        #expect(!lock.answered(old, .yes) && lock.isLocked)
        lock.becameActive()
        #expect(!lock.answered(old, .yes) && lock.isLocked)
        let new = try #require(lock.askByItself())
        #expect(!lock.answered(old, .yes) && lock.isLocked)
        #expect(lock.answered(new, .yes) && !lock.isLocked)
    }

    @Test func aYesFromBeforeDoesNotOpenALaterLock() throws {
        let lock = Phone()
        lock.becameActive()
        let used = try #require(lock.askByItself())
        #expect(lock.answered(used, .yes))
        lock.wentToBackground()
        lock.becameActive()
        #expect(!lock.answered(used, .yes) && lock.isLocked)
        #expect(!lock.answered(used, PINStore.Verdict.right) && lock.isLocked)
    }

    @Test func afterCancelItWaitsForATap() throws {
        let lock = try cancelled()
        #expect(shown(lock) == .choices && lock.isLocked)
        lock.becameInactive()
        lock.becameActive()
        #expect(lock.askByItself() == nil && shown(lock) == .choices)
        let ticket = try #require(lock.ask())
        #expect(shown(lock) == .asking && lock.ask() == nil)
        #expect(lock.answered(ticket, .yes))
    }

    private func overdue() throws -> (Phone, AppLock.Ticket) {
        let lock = Phone()
        lock.becameActive()
        let ticket = try #require(lock.askByItself())
        #expect(lock.tookTooLong(ticket) && lock.isWaiting(for: ticket) && shown(lock) == .choices && lock.isLocked)
        return (lock, ticket)
    }

    /// The system never shows its question.
    @Test func aQuestionThatTakesTooLongLeavesTheButtons() throws {
        let (lock, slow) = try overdue()
        #expect(!lock.tookTooLong(slow) && lock.askByItself() == nil)
        #expect(lock.usePIN())
        #expect(shown(lock) == .pin(.first) && !lock.isWaiting(for: slow))
        #expect(!lock.answered(slow, .yes) && !lock.answered(slow, .cancelled) && lock.isLocked && shown(lock) == .pin(.first), "The question is over")
        let typed = try #require(lock.checkPIN())
        #expect(lock.answered(typed, PINStore.Verdict.right) && shown(lock) == .open)
    }

    /// A late tap on "Use PIN" must not end the question that came after it.
    @Test func thePINWaitsForAnOpenQuestion() throws {
        let lock = Phone()
        lock.becameActive()
        let ticket = try #require(lock.askByItself())
        #expect(!lock.usePIN() && lock.isWaiting(for: ticket) && shown(lock) == .asking)
        #expect(lock.answered(ticket, .yes) && !lock.usePIN())
    }

    @Test func aQuestionThatTakesTooLongCanBeAskedAgain() throws {
        let (lock, slow) = try overdue()
        let second = try #require(lock.ask())
        #expect(shown(lock) == .asking && lock.ask() == nil)
        #expect(!lock.answered(slow, .yes) && !lock.tookTooLong(slow) && lock.isLocked && shown(lock) == .asking)
        #expect(lock.answered(second, .yes) && shown(lock) == .open)
    }

    @Test func aSlowYesStillCounts() throws {
        let (lock, slow) = try overdue()
        lock.becameInactive()
        #expect(shown(lock) == .asking, "Under the system's question there is only the plain page")
        #expect(lock.answered(slow, .yes) && !lock.isLocked)
    }

    @Test func aSlowYesDoesNotOpenTheNextLock() throws {
        let (lock, slow) = try overdue()
        lock.wentToBackground()
        lock.becameActive()
        #expect(!lock.answered(slow, .yes) && !lock.tookTooLong(slow) && lock.isLocked && shown(lock) == .asking)
        let new = try #require(lock.askByItself())
        #expect(lock.ask() == nil && !lock.answered(slow, .yes))
        #expect(lock.answered(new, .yes))
    }

    @Test func leavingAfterCancelAsksAgain() throws {
        let lock = try cancelled()
        lock.wentToBackground()
        lock.becameActive()
        #expect(lock.askByItself() != nil)
    }

    /// A call came in, for example. It asks again on coming back, but not for ever.
    @Test func aQuestionTheSystemTookAwayIsAskedOnceMore() throws {
        let lock = Phone()
        lock.becameActive()
        let first = try #require(lock.askByItself())
        lock.becameInactive()
        #expect(!lock.answered(first, .takenAway) && shown(lock) == .asking && lock.askByItself() == nil)
        lock.becameActive()
        let second = try #require(lock.askByItself())
        #expect(!lock.answered(second, .takenAway) && lock.askByItself() == nil)
        #expect(shown(lock) == .choices && lock.isLocked)
    }

    @Test func anErrorStaysLocked() throws {
        for answer in [AppLock.Answer.failed, .impossible, .cancelled, .takenAway, .usePIN] {
            let lock = Phone()
            lock.becameActive()
            let ticket = try #require(lock.askByItself())
            #expect(!lock.answered(ticket, answer) && lock.isLocked && shown(lock) != .open)
        }
    }

    @Test func withoutAPasscodeItSaysSoAndCanBeTriedAgain() throws {
        let lock = Phone()
        lock.becameActive()
        let ticket = try #require(lock.askByItself())
        #expect(!lock.answered(ticket, .impossible) && shown(lock) == .impossible)
        #expect(lock.askByItself() == nil && lock.ask() != nil)
    }

    @Test func thePINOpensItToo() throws {
        let lock = try cancelled()
        #expect(lock.checkPIN() == nil)
        lock.usePIN()
        #expect(shown(lock) == .pin(.first))
        let wrong = try #require(lock.checkPIN())
        #expect(lock.checkPIN() == nil)
        #expect(!lock.answered(wrong, PINStore.Verdict.wrong(left: 4)) && shown(lock) == .pin(.wrong(left: 4)))
        let right = try #require(lock.checkPIN())
        #expect(lock.answered(right, PINStore.Verdict.right) && shown(lock) == .open)
    }

    @Test func aPINThatIsOffGoesBackToTheChoices() throws {
        let lock = try cancelled()
        lock.usePIN()
        let ticket = try #require(lock.checkPIN())
        #expect(!lock.answered(ticket, PINStore.Verdict.locked) && shown(lock) == .choices && lock.isLocked)
    }

    /// Checking takes a moment, and the app may be left in it.
    @Test func aRightPINThatComesLateDoesNothing() throws {
        let lock = try cancelled()
        lock.usePIN()
        let ticket = try #require(lock.checkPIN())
        lock.wentToBackground()
        #expect(!lock.answered(ticket, PINStore.Verdict.right) && lock.isLocked)
        lock.becameActive()
        #expect(!lock.answered(ticket, PINStore.Verdict.right) && lock.isLocked && shown(lock) == .asking)
    }

    @Test func thePINPageIsGoneAfterLeaving() throws {
        let lock = try cancelled()
        lock.usePIN()
        lock.wentToBackground()
        #expect(shown(lock) == .asking)
    }

    /// Not even how many digits were typed, or that the PIN is used up. Coming straight back, it is where it was.
    @Test func theAppSwitcherShowsOnlyThePlainPage() throws {
        let lock = try cancelled()
        #expect(shown(lock) == .choices)
        lock.becameInactive()
        #expect(shown(lock) == .asking)
        lock.becameActive()
        lock.usePIN()
        #expect(shown(lock) == .pin(.first))
        lock.becameInactive()
        #expect(shown(lock) == .asking && lock.shows(ownQuestion: true) == .asking)
        lock.becameActive()
        #expect(shown(lock) == .pin(.first) && lock.isLocked)
    }

    @Test func nothingIsAskedOnceItIsOpen() throws {
        let lock = try unlocked()
        lock.usePIN()
        #expect(lock.ask() == nil && lock.checkPIN() == nil && shown(lock) == .open)
    }
}

/// One count for the whole app, so one test at a time.
@Suite(.serialized) struct OwnQuestionTests {
    struct No: Error {}
    private func asked(then: () throws -> Void = {}) throws { OwnQuestion.begin(); defer { OwnQuestion.end() }; try then() }

    @Test func itIsOpenUntilTheLastOneIsOver() async throws {
        let ended = Counter()
        OwnQuestion.onEnd { ended.increment() }
        defer { OwnQuestion.onEnd {} }
        #expect(!OwnQuestion.isOpen)
        OwnQuestion.begin()
        try asked { #expect(OwnQuestion.isOpen) }
        #expect(OwnQuestion.isOpen)
        OwnQuestion.end()
        #expect(!OwnQuestion.isOpen)
        // Other tests may hold the main thread for a while.
        let end = ContinuousClock.now + .seconds(45)
        while ended.value == 0, .now < end { try await Task.sleep(for: .milliseconds(20)) }
        #expect(ended.value == 1)
    }

    @Test func anErrorEndsItToo() {
        #expect(throws: No.self) { try asked { throw No() } }
        #expect(!OwnQuestion.isOpen)
    }
}

/// The PIN checked on the phone itself.
@Suite struct PINHereTests {
    @Test func onlyTheRightPINIsRight() async throws {
        let store = try temporaryPINs("246810")
        #expect(await store.isThePIN("246811") == .wrong(left: 4))
        #expect(await store.isThePIN("246810") == .right)
        #expect(await store.isThePIN("000000") == .wrong(left: 4))
    }

    @Test func fiveWrongOnesTurnItOffAlsoAfterARestartUntilTheOwnerWasThere() async throws {
        let key = SymmetricKey(size: .bits256), file = keyFolder().appending(path: "pin")
        let store = try temporaryPINs("246810", key: key, file: file)
        for left in [4, 3, 2, 1] { #expect(await store.isThePIN("000000") == .wrong(left: left)) }
        let reopened = try PINStore(file: file, sealingKey: key)
        #expect(await reopened.isThePIN("000000") == .locked)
        #expect(await reopened.isThePIN("246810") == .locked)
        #expect(try await PINStore(file: file, sealingKey: key).isThePIN("246810") == .locked)
        try reopened.forgive()
        #expect(await reopened.isThePIN("246810") == .right)
    }

    @Test func withoutAPINNothingIsRight() async throws {
        #expect(try await temporaryPINs().isThePIN("246810") == .locked)
    }

    /// A try that can't be counted is a no, also with the right PIN.
    @Test func aTryThatCannotBeSavedIsANo() async throws {
        final class Full: Lists, @unchecked Sendable {
            struct NoRoom: Error {}
            private let lock = NSLock()
            private var saved: Data?, full = false
            func fill() { lock.withLock { full = true } }
            func read(_ name: String) throws -> Data? { lock.withLock { saved } }
            func write(_ name: String, _ data: Data, takesAway: Bool) throws { try lock.withLock { if full { throw NoRoom() }; saved = data } }
            func remove(_ name: String) throws {}
        }
        let lists = Full(), store = try PINStore("pin", in: lists, sealingKey: SymmetricKey(size: .bits256))
        try store.adopt(PINRecord(pin: "246810", rounds: 1000))
        lists.fill()
        #expect(await store.isThePIN("246810") == .wrong(left: 5))
    }
}
