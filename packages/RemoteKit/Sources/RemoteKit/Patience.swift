import Foundation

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
    private var asked: ContinuousClock.Instant?

    public init(now: ContinuousClock.Instant = .now) { since = now; last = now }

    /// Whether to ask for a whole picture once more, because the system can't go on with what came. It may be large, so not while something large
    /// is still arriving, and not before the last one had time to begin.
    public mutating func asksAgain(at channel: SecureChannel, now: ContinuousClock.Instant = .now) -> Bool { asksAgain(piece: channel.lastPiece, now: now) }

    mutating func asksAgain(piece: ContinuousClock.Instant?, now: ContinuousClock.Instant) -> Bool {
        if let latest = [asked, piece].compactMap({ $0 }).max(), now - latest < Self.settled { return false }
        asked = now
        return true
    }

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
