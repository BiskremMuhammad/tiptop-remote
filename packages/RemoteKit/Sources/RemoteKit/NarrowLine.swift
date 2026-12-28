/// How much pictures may take on the way through the relay: all it lets through, or on a line that is clearly too narrow for that, a fixed
/// smaller step. Now and then it tries the big one again. At home, on the direct way, nothing ever changes.
///
/// It only looks at how much later than the quickest one a picture is confirmed. `packages/engine/src/line.rs` does the same. Times are in
/// seconds.
struct NarrowLine {
    static let narrowBits = 4_000_000, late = 0.09, inARow = 8, firstWait = 10.0, longestWait = 60.0
    /// The way may change, so older ones are forgotten.
    static let remembered = 30.0

    private let mostBits: Int, isRelay: Bool
    private(set) var isNarrow = false
    /// Before, and since `since`.
    private var quickest = (before: Double.infinity, now: Double.infinity), since = 0.0
    private var lateOnes = 0, wait = firstWait, changed = -Double.infinity

    init(mostBits: Int) { self.mostBits = mostBits; isRelay = mostBits < VideoEncoder.mostBits }

    var bitsPerSecond: Int { isNarrow ? min(Self.narrowBits, mostBits) : mostBits }

    /// A new picture was confirmed that long after it left.
    mutating func confirmed(after took: Double, at now: Double) {
        guard isRelay else { return }
        if now - since > Self.remembered { (quickest, since) = ((quickest.now, .infinity), now) }
        quickest.now = min(quickest.now, took)
        lateOnes = took - min(quickest.before, quickest.now) > Self.late ? lateOnes + 1 : 0
        if isNarrow {
            guard now - changed >= wait else { return }
            isNarrow = false
        } else {
            guard lateOnes >= Self.inARow else { return }
            isNarrow = true
            // The last try was for nothing.
            wait = now - changed < Self.firstWait ? min(Self.longestWait, wait * 2) : Self.firstWait
        }
        (changed, lateOnes) = (now, 0)
    }
}
