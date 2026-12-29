#if os(macOS)
import Foundation
import Testing
@testable import RemoteKit

/// With a pretend screen. Nothing here can lock a real one.
@MainActor @Suite struct LockAgainTests {
    final class Screen { var isLocked = true, isAway = false, works = true, locks = 0, news: [LockAgain.News] = [] }
    let screen = Screen(), again: LockAgain, one = UUID(), two = UUID()

    init() {
        again = LockAgain(screen: { [screen] in screen.isAway ? .away : screen.isLocked ? .locked : .open }, lock: { [screen] in screen.locks += 1; if screen.works { screen.isLocked = true } },
                          say: { [screen] in screen.news.append($0) }, sleep: { _ in try await Task.sleep(for: .milliseconds(1)) })
    }
    private func until(_ what: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(45)
        while !what(), .now < end { try await Task.sleep(for: .milliseconds(5)) }
        try #require(what())
    }
    private func aWhile() async throws { try await Task.sleep(for: .milliseconds(100)) }

    @Test func locksWhatWasLocked() async throws {
        again.began(one)
        screen.isLocked = false
        try await aWhile()
        #expect(screen.locks == 0 && again.isOwed, "Not while it is the same session, however quiet")
        again.ended(one)
        try await until { !again.isOwed }
        #expect(screen.isLocked && screen.locks == 1 && screen.news == [.locks(attempt: 1), .isLocked])
        again.ended(one)
        #expect(!again.isOwed)
    }

    /// It locks itself while they have it open, or somebody locks it, and it is opened again: from away or by hand, nobody can tell.
    @Test func lockedInTheMiddleCountsToo() async throws {
        screen.isLocked = false
        again.began(one)
        try await aWhile()
        #expect(!again.isOwed)
        screen.isLocked = true
        try await until { again.isOwed }
        #expect(screen.locks == 0, "Not while somebody is in")
        screen.isLocked = false
        again.ended(one)
        try await until { !again.isOwed }
        #expect(screen.isLocked && screen.locks == 1)
    }

    /// Locked since the last look, with a password on its way.
    @Test func lockedAtTheVeryEndCountsToo() async throws {
        screen.isLocked = false
        again.began(one)
        screen.isLocked = true
        again.ended(one)
        #expect(again.isOwed)
        screen.isLocked = false
        try await until { !again.isOwed }
        #expect(screen.isLocked && screen.locks == 1)
    }

    @Test func switchingUsersIsNotLocking() async throws {
        screen.isLocked = false
        again.began(one)
        screen.isAway = true
        try await aWhile()
        again.began(two)
        again.ended(one)
        screen.isAway = false
        try await aWhile()
        again.ended(two)
        try await aWhile()
        #expect(!again.isOwed && screen.locks == 0 && screen.news.isEmpty)
    }

    /// Found with another user in front counts as locked. And no key is pressed while they are.
    @Test func anotherUserInFrontGetsNoKeys() async throws {
        screen.isLocked = false
        screen.isAway = true
        again.began(one)
        #expect(again.isOwed)
        again.ended(one)
        try await until { !again.isOwed }
        #expect(screen.locks == 0)
        again.began(two)
        screen.isAway = false
        again.ended(two)
        try await until { !again.isOwed }
        #expect(screen.locks == 1 && screen.isLocked)
    }

    @Test func leavesAnOpenScreenAlone() async throws {
        screen.isLocked = false
        again.began(one)
        try await aWhile()
        again.ended(one)
        await again.quit()
        try await aWhile()
        #expect(screen.locks == 0 && screen.news.isEmpty && !again.isOwed)
    }

    /// The second comes before the first is gone, as when a line broke.
    @Test(arguments: [true, false]) func theFirstIsRememberedAndTheLastLocks(wasLocked: Bool) async throws {
        screen.isLocked = wasLocked
        again.began(one)
        screen.isLocked = false
        again.began(two)
        again.ended(one)
        try await aWhile()
        #expect(screen.locks == 0)
        again.ended(two)
        try await until { !again.isOwed }
        #expect(screen.locks == (wasLocked ? 1 : 0))
    }

    @Test func triesAgain() async throws {
        screen.works = false
        again.began(one)
        screen.isLocked = false
        again.ended(one)
        try await until { screen.locks == 3 }
        #expect(again.isOwed)
        screen.works = true
        try await until { !again.isOwed }
        #expect(screen.isLocked && screen.news.last == .isLocked)
    }

    @Test func saysWhenItGivesUp() async throws {
        screen.works = false
        again.began(one)
        screen.isLocked = false
        again.ended(one)
        try await until { !again.isOwed }
        #expect(screen.locks == LockingAgain.waits.count && screen.news.last == .givesUp)
    }

    /// Nobody is locked out while they are inside, and it isn't forgotten either.
    @Test func whoComesBackBeforeTheLockTakesItOver() async throws {
        screen.works = false
        again.began(one)
        screen.isLocked = false
        again.ended(one)
        try await until { screen.locks == 1 }
        again.began(two)
        let locks = screen.locks
        try await aWhile()
        #expect(screen.locks == locks && again.isOwed)
        screen.works = true
        again.ended(two)
        try await until { !again.isOwed }
        #expect(screen.isLocked)
    }

    @Test func eachStayDecidesForItself() async throws {
        again.began(one)
        screen.isLocked = false
        again.ended(one)
        try await until { !again.isOwed }
        screen.isLocked = false
        again.began(two)
        again.ended(two)
        try await aWhile()
        #expect(screen.locks == 1 && !screen.isLocked)
    }

    @Test func quittingLocksFirst() async throws {
        again.began(one)
        again.began(two)
        screen.isLocked = false
        await again.quit()
        #expect(screen.isLocked && screen.locks == 1 && !again.isOwed)
        again.ended(one)
        again.ended(two)
        #expect(screen.locks == 1)
    }

    @Test func quittingDoesNotWaitForEver() async throws {
        screen.works = false
        again.began(one)
        screen.isLocked = false
        await again.quit()
        #expect(!again.isOwed && screen.news.last == .givesUp && (1...3).contains(screen.locks))
    }

    // MARK: The numbers

    private func steps(_ locking: inout LockingAgain, _ seconds: Double, isLocked: Bool) -> [LockingAgain.Next] {
        (0..<Int(seconds * 4)).map { _ in locking.next(isLocked: isLocked) }
    }

    @Test func aPasswordTypedJustBeforeStillCounts() {
        var locking = LockingAgain()
        #expect(steps(&locking, 2.75, isLocked: true).allSatisfy { $0 == .wait })
        #expect(locking.next(isLocked: false) == .lock)
        // Its own lock is the end: whoever opens it now sits there.
        #expect(locking.next(isLocked: true) == .done)

        var quiet = LockingAgain()
        #expect(steps(&quiet, 3, isLocked: true).allSatisfy { $0 == .wait } && quiet.next(isLocked: true) == .done && quiet.tries == 0)
    }

    @Test func locksAtOnceAndThenLessOften() {
        var locking = LockingAgain(), at: [Double] = []
        for step in 0..<2000 {
            let next = locking.next(isLocked: false)
            if next == .lock { at.append(Double(step) / 4) }
            if next == .giveUp { at.append(Double(step) / 4); break }
        }
        #expect(at == [0, 2, 4, 9, 19, 49, 79, 109, 139, 169, 199])
    }
}
#endif
