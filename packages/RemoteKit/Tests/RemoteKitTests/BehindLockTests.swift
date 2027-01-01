import Foundation
import Testing
@testable import RemoteKit

@Suite struct BehindLockTests {
    private let start = ContinuousClock.now
    private func at(_ seconds: Double) -> ContinuousClock.Instant { start + .seconds(seconds) }
    /// Left at 0 with an open computer.
    private func left() -> BehindLock {
        var behind = BehindLock()
        let stays = behind.leave(isOpen: true, phoneIsLocked: false, now: start)
        #expect(stays && behind.isWaiting)
        return behind
    }

    @Test(arguments: [(0.0, true), (2, true), (24.9, true), (25, false), (25.1, false), (3600, false)])
    func onlyAYesInTimeBringsItBack(_ seconds: Double, _ comesBack: Bool) {
        var behind = left()
        #expect(behind.isOver(now: at(seconds)) == !comesBack)
        let isBack = behind.unlock(with: .owner, now: at(seconds))
        #expect(isBack == comesBack && !behind.isWaiting)
    }

    @Test func ourPINNeverDoes() {
        var behind = left()
        let isBack = behind.unlock(with: .pin, now: at(1))
        #expect(!isBack && !behind.isWaiting)
    }

    /// Nobody was there in between, so the time goes on.
    @Test func leavingAgainWhileLockedDoesNotStartItAnew() {
        var behind = left()
        let stays = behind.leave(isOpen: true, phoneIsLocked: false, now: at(20))
        #expect(stays && behind.rest(now: at(20)) == .seconds(5))
        let isTooLate = !behind.leave(isOpen: true, phoneIsLocked: false, now: at(26))
        #expect(isTooLate && behind.isOver(now: at(26)))
    }

    @Test func afterAnUnlockItStartsAnew() {
        var behind = left()
        _ = behind.unlock(with: .owner, now: at(20))
        let stays = behind.leave(isOpen: true, phoneIsLocked: false, now: at(21))
        #expect(stays && behind.rest(now: at(21)) == BehindLock.longest)
    }

    @Test func aLockedPhoneOrNothingOpenClosesAtOnce() {
        for (isOpen, phoneIsLocked) in [(true, true), (false, false)] {
            var behind = left()
            let stays = behind.leave(isOpen: isOpen, phoneIsLocked: phoneIsLocked, now: at(1))
            let isBack = behind.unlock(with: .owner, now: at(2))
            #expect(!stays && !isBack)
        }
    }

    /// Cancel and a wrong PIN don't touch the clock, and a yes to an older lock opens nothing.
    @Test func withTheLock() throws {
        var lock = AppLock(), behind = left()
        lock.wentToBackground()
        lock.becameActive()
        let asked = lock.askByItself(), first = try #require(asked)
        let isOpen = lock.answered(first, .cancelled)
        #expect(!isOpen && behind.rest(now: at(5)) == .seconds(20))
        let again = lock.ask(), second = try #require(again)
        lock.wentToBackground()
        #expect(!lock.isWaiting(for: second), "So it isn't even looked at")
        lock.becameActive()
        let last = lock.askByItself(), third = try #require(last)
        #expect(lock.isWaiting(for: third))
        let isBack = behind.unlock(with: .owner, now: at(24)), isOpenNow = lock.answered(third, .yes)
        #expect(isBack && isOpenNow)
    }

    private static let all = (0...255).compactMap { MessageType(rawValue: UInt8($0)) }
    /// Whatever isn't on this list stays here, also a kind that is added later.
    @Test func whatGoesOutWhileLocked() {
        #expect(Set(Self.all.filter(\.passesLock)) == [.ping, .videoAck, .keyframeRequest, .releaseAll, .fileOffer, .fileAck, .fileData, .fileStop])
    }

    @Test func whatIsHeldBackNeverArrives() async throws {
        let (near, far) = try await connectedPair()
        async let v = SecureChannel.connect(over: near)
        async let h = SecureChannel.accept(over: far)
        let (viewer, host) = try await (v, h)
        try viewer.send(.key, Data([1]))
        viewer.isShut = true
        for type in Self.all where !type.passesLock { try viewer.send(type, Data([2])) }
        try viewer.send(.ping, Data([3]))
        viewer.isShut = false
        try viewer.send(.text, Data([4]))
        var came: [UInt8] = []
        for _ in 0..<3 { came.append(try await within("a message") { try await host.receive() }.payload[0]) }
        #expect(came == [1, 3, 4])
        viewer.close(); host.close()
    }
}
