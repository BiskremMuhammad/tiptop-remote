import Foundation
import os

/// On the device that shows a computer: when to stop waiting for it. See "Never waiting for ever" in PROTOCOL.md.
public struct Patience: Sendable {
    public enum End: Sendable, Equatable { case noPicture, noAnswer }

    static let picture = Duration.seconds(15), answer = Duration.seconds(20)
    /// However slowly the first picture comes in, at some point it is too long.
    static let longest = Duration.seconds(120)
    /// Looks are a second apart. After a longer break this device slept, and nothing could arrive meanwhile.
    static let slept = Duration.seconds(5)
    /// This long without a failure, and the picture is really on the screen.
    static let settled = Duration.seconds(2)

    private var since: ContinuousClock.Instant
    private var last: ContinuousClock.Instant
    /// When the first picture came, and when showing it last failed.
    private var begun: ContinuousClock.Instant?, failed: ContinuousClock.Instant?
    private var isShown = false

    public init(now: ContinuousClock.Instant = .now) { since = now; last = now }

    /// Call it every second. A slow network may bring the first picture late, so the time counts from the last piece of something big.
    /// An answer to a ping only shows that the computer is there, so it doesn't count for the picture.
    /// `isFailing`: since the last look, the system couldn't show what came.
    public mutating func look(at channel: SecureChannel, hasPicture: Bool, isFailing: Bool, now: ContinuousClock.Instant = .now) -> End? {
        look(heard: channel.lastHeard, piece: channel.lastPiece, hasPicture: hasPicture, isFailing: isFailing, now: now)
    }

    mutating func look(heard: ContinuousClock.Instant?, piece: ContinuousClock.Instant?, hasPicture: Bool, isFailing: Bool, now: ContinuousClock.Instant) -> End? {
        if now - last > Self.slept { since = now }
        last = now
        guard hasPicture else {
            return now - max(since, piece ?? since) >= Self.picture || now - since >= Self.longest ? .noPicture : nil
        }
        let begun = begun ?? now
        self.begun = begun
        if isFailing { failed = now }
        if !isShown {
            isShown = now - max(begun, failed ?? begun) >= Self.settled
            // The next one may be the one that works, and it takes as long on a slow network.
            if !isShown, now - max(begun, since, piece ?? since) >= Self.picture || now - since >= Self.longest { return .noPicture }
        }
        return now - max(since, heard ?? since) >= Self.answer ? .noAnswer : nil
    }
}

/// After a failure this device can't show anything before a whole picture comes. Used by whoever reads, and by whoever looks every second.
public final class WholePicture: Sendable {
    /// It may be large, so this counts from the last piece of something large.
    static let pause = Duration.seconds(2)
    private struct State { var isMissing = false, asked: ContinuousClock.Instant? }
    private let state = OSAllocatedUnfairLock(initialState: State())

    public init() {}
    public var isMissing: Bool { state.withLock { $0.isMissing } }

    /// Returns whether to ask for one now.
    public func isNeeded(now: ContinuousClock.Instant = .now) -> Bool {
        state.withLock {
            guard !$0.isMissing else { return false }
            $0 = State(isMissing: true, asked: now)
            return true
        }
    }
    public func came() { state.withLock { $0.isMissing = false } }

    /// The one that was asked for may never come, because the other computer's encoder gave up. On a still screen no other one comes by itself,
    /// and the old picture would stay for ever. `isStuck`: the system can't go on, and nobody noticed yet, because nothing came since.
    public func asksAgain(at channel: SecureChannel, isStuck: Bool) -> Bool { asksAgain(piece: channel.lastPiece, isStuck: isStuck, now: .now) }

    func asksAgain(piece: ContinuousClock.Instant?, isStuck: Bool, now: ContinuousClock.Instant) -> Bool {
        state.withLock {
            guard $0.isMissing || isStuck else { return false }
            if let latest = [$0.asked, piece].compactMap({ $0 }).max(), now - latest < Self.pause { return false }
            $0.asked = now
            return true
        }
    }
}
