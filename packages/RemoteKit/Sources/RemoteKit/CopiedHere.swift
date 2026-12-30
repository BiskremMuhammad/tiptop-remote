/// What was copied on this computer since the last look, and whether the other one may have it. The system only counts the changes, and doesn't
/// say when they were. So it looks a few times a second.
///
/// While the screen is locked, nothing that is newly copied goes out, also not later. What comes in isn't asked here.
public struct CopiedHere: Sendable {
    /// `kept`: something new was copied, and stays here. It still took the place of what was copied before.
    public enum News: Equatable, Sendable { case nothing, new, kept }

    private var seen: Int
    private var wasLocked = false

    /// `seen`: the count that is no news any more.
    public init(seen: Int) { self.seen = seen }

    public mutating func look(_ count: Int, isLocked: Bool) -> News {
        // It may have been copied since the last look, and unlocked after that.
        let mayBeFromThen = isLocked || wasLocked
        wasLocked = isLocked
        guard count != seen else { return .nothing }
        seen = count
        return mayBeFromThen ? .kept : .new
    }

    /// This came from the other computer and doesn't go back.
    public mutating func received(_ count: Int) { seen = count }
}
