import Foundation

/// On the device that shows a computer: when to stop waiting for it. See "Never wait for ever" in PROTOCOL.md.
public struct Patience: Sendable {
    public enum End: Sendable, Equatable { case noPicture, noAnswer }

    static let picture = Duration.seconds(15), answer = Duration.seconds(20)
    /// Looks are a second apart. After a longer break this device slept, and nothing could arrive meanwhile.
    static let slept = Duration.seconds(5)

    private var since: ContinuousClock.Instant
    private var last: ContinuousClock.Instant

    public init(now: ContinuousClock.Instant = .now) { since = now; last = now }

    /// Call it every second. A slow network may bring the first picture late, so the time counts from the last piece of something big.
    /// An answer to a ping only shows that the computer is there, so it doesn't count for the picture.
    public mutating func look(at channel: SecureChannel, hasPicture: Bool, now: ContinuousClock.Instant = .now) -> End? {
        look(heard: channel.lastHeard, piece: channel.lastPiece, hasPicture: hasPicture, now: now)
    }

    mutating func look(heard: ContinuousClock.Instant?, piece: ContinuousClock.Instant?, hasPicture: Bool, now: ContinuousClock.Instant) -> End? {
        if now - last > Self.slept { since = now }
        last = now
        if !hasPicture { return now - max(since, piece ?? since) >= Self.picture ? .noPicture : nil }
        return now - max(since, heard ?? since) >= Self.answer ? .noAnswer : nil
    }
}
