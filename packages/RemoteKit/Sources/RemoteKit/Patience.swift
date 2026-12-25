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
    public enum Next: Sendable, Equatable { case wait, ask, giveUp }

    /// It may be large, so this counts from the last piece of something large.
    static let pause = Duration.seconds(2)
    /// Something has to arrive this long after a request before the next one. On a silent line they would only pile up.
    static let answer = Duration.seconds(1)
    private struct State {
        var isMissing = false
        var asked: ContinuousClock.Instant?, looked: ContinuousClock.Instant?
        /// How long, without the time in which the other computer was silent.
        var missed = Duration.zero
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    public init() {}
    public var isMissing: Bool { state.withLock { $0.isMissing } }

    /// Returns whether to ask for one now.
    public func isNeeded(now: ContinuousClock.Instant = .now) -> Bool {
        state.withLock {
            guard !$0.isMissing else { return false }
            $0 = State(isMissing: true, asked: now, looked: now)
            return true
        }
    }
    public func came() { state.withLock { ($0.isMissing, $0.missed) = (false, .zero) } }

    /// Call it every second. The one that was asked for may never come, because the other computer's encoder gave up. On a still screen no other
    /// one comes by itself, and the old picture would stay for ever: it looks live, and somebody goes on typing into it.
    /// `isStuck`: the system can't go on, and nobody noticed yet, because nothing came since.
    public func look(at channel: SecureChannel, isStuck: Bool) -> Next { look(heard: channel.lastHeard, piece: channel.lastPiece, isStuck: isStuck, now: .now) }

    func look(heard: ContinuousClock.Instant?, piece: ContinuousClock.Instant?, isStuck: Bool, now: ContinuousClock.Instant) -> Next {
        state.withLock {
            let before = $0.looked ?? now
            $0.looked = now
            guard $0.isMissing || isStuck else { $0.missed = .zero; return .wait }
            if let piece, piece > before { $0.missed = .zero }
            // Not the time this device slept either.
            else if let heard, heard > before { $0.missed += min(now - before, Self.pause) }
            if $0.missed >= Patience.picture { return .giveUp }
            if let asked = $0.asked {
                guard now - max(asked, piece ?? asked) >= Self.pause, let heard, heard - asked >= Self.answer else { return .wait }
            }
            // Or whoever reads would ask at once for the same one.
            ($0.isMissing, $0.asked) = (true, now)
            return .ask
        }
    }
}
