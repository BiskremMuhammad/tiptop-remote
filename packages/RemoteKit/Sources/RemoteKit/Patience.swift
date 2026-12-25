import Foundation
import os

/// On the device that shows a computer: whether the connection is slow. Few pictures don't count, because a still screen sends none.
public struct Slowness: Sendable {
    /// From here on, one feels it while typing.
    static let slow = Duration.milliseconds(200)
    /// Pings are a second apart. This long without an answer is as bad.
    static let silent = Duration.seconds(2)
    /// It comes and goes only after as many looks in a row, or it would flicker.
    static let looks = 3

    public private(set) var isSlow = false
    private var others = 0
    public init() {}

    /// Call it every second. `roundTrip`: of the newest answer. `silence`: how long ago that came, or since the beginning.
    public mutating func look(roundTrip: Duration?, silence: Duration) -> Bool {
        let isBad = silence > Self.silent || (roundTrip ?? .zero) >= Self.slow
        others = isBad == isSlow ? 0 : others + 1
        if others == Self.looks { (isSlow, others) = (isBad, 0) }
        return isSlow
    }
}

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
    /// Also while something large arrives, because it may be a file. Nobody can tell before all of it is there.
    static let busyPause = Duration.seconds(10)
    /// Something has to arrive this long after a request before the next one. On a silent line they would only pile up.
    static let answer = Duration.seconds(1)
    private struct State {
        var isMissing = false
        var asked: ContinuousClock.Instant?, looked: ContinuousClock.Instant?
        /// When a whole one came, until it is certain that it stays on the screen.
        var came: ContinuousClock.Instant?
        /// How long, without the time in which the other computer was silent: since the last piece of something large, and in all.
        var missed = Duration.zero, lacked = Duration.zero

        mutating func settle(_ now: ContinuousClock.Instant) {
            guard let since = came, now - since >= Patience.settled else { return }
            (came, missed, lacked) = (nil, .zero, .zero)
        }
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    public init() {}
    public var isMissing: Bool { state.withLock { $0.isMissing } }

    /// Returns whether to ask for one now.
    public func isNeeded(now: ContinuousClock.Instant = .now) -> Bool {
        state.withLock {
            guard !$0.isMissing else { return false }
            $0.settle(now)
            // Unless the last one failed as well: then the time goes on.
            if $0.came == nil { ($0.looked, $0.missed, $0.lacked) = (now, .zero, .zero) }
            ($0.isMissing, $0.asked, $0.came) = (true, now, nil)
            return true
        }
    }
    /// Others may follow every second. The first one counts, until something fails.
    public func came(now: ContinuousClock.Instant = .now) { state.withLock { if $0.isMissing { ($0.isMissing, $0.came) = (false, now) } } }

    /// Call it every second. The one that was asked for may never come, because the other computer's encoder gave up. On a still screen no other
    /// one comes by itself, and the old picture would stay for ever: it looks live, and somebody goes on typing into it.
    /// `isStuck`: the system can't go on, and nobody noticed yet, because nothing came since.
    public func look(at channel: SecureChannel, isStuck: Bool) -> Next { look(heard: channel.lastHeard, piece: channel.lastPiece, isStuck: isStuck, now: .now) }

    func look(heard: ContinuousClock.Instant?, piece: ContinuousClock.Instant?, isStuck: Bool, now: ContinuousClock.Instant) -> Next {
        state.withLock {
            let before = $0.looked ?? now
            $0.looked = now
            $0.settle(now)
            guard $0.isMissing || isStuck || $0.came != nil else { ($0.missed, $0.lacked) = (.zero, .zero); return .wait }
            if let heard, heard > before {
                // Not the time this device slept either.
                let time = min(now - before, Self.pause)
                $0.lacked += time
                $0.missed += time
            }
            if let piece, piece > before { $0.missed = .zero }
            if $0.missed >= Patience.picture || $0.lacked >= Patience.longest { return .giveUp }
            guard $0.isMissing || isStuck else { return .wait }
            if let asked = $0.asked {
                guard now - max(asked, piece ?? asked) >= Self.pause || now - asked >= Self.busyPause, let heard, heard - asked >= Self.answer else { return .wait }
            }
            // Or whoever reads would ask at once for the same one.
            ($0.isMissing, $0.asked, $0.came) = (true, now, nil)
            return .ask
        }
    }
}

/// How long the viewer has been silent, for the computer that is shown.
struct Silence {
    let limit: Duration, slept: Duration
    private var since: ContinuousClock.Instant, last: ContinuousClock.Instant

    init(limit: Duration = Patience.answer, slept: Duration = Patience.slept, now: ContinuousClock.Instant = .now) { self.limit = limit; self.slept = slept; since = now; last = now }

    /// Call it every second.
    mutating func isTooLong(heard: ContinuousClock.Instant?, now: ContinuousClock.Instant = .now) -> Bool {
        // This computer slept, and what came meanwhile is only read now.
        if now - last > slept { since = now }
        last = now
        return now - max(since, heard ?? since) >= limit
    }
}

public extension SecureChannel {
    /// On the computer that is shown: every viewer there ever was sends a ping each second, so one that is silent for 20 seconds is gone, for
    /// example without its network. Counts from the call, not from the first ping. Returns when it closed the channel, or is cancelled.
    func closeWhenSilent() async { await close(when: Silence(), look: .seconds(1)) }

    internal func close(when silence: Silence, look: Duration) async {
        var silence = silence
        while (try? await Task.sleep(for: look)) != nil {
            if silence.isTooLong(heard: lastHeard) { return close() }
        }
    }
}
