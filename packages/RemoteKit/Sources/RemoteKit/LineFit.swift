import Foundation

/// Fits the picture to the line: how many may be on the way, and how big they are. Nothing else decides this.
///
/// It only knows when a picture left and when the viewer confirmed it. Times are in seconds and come from outside, so a test can
/// run it on a pretend line.
///
/// - A confirmation is late when it took 40 ms longer than the quickest one lately.
/// - Late: at once back to three on the way. If it isn't just a hiccup, they also get smaller, down to what got through.
/// - Smaller pictures are a try. If they don't get through faster, the line wasn't full: the viewer is slow, or the line uneven. Then
///   the size comes back, and that much lateness is allowed. Every ten seconds a few smaller ones ask whether it is still so.
/// - On time: one more on the way, up to what the round trip needs for 60 a second. Bigger pictures too, but slowly.
///
/// On a short, clean line it stays at three pictures and the highest rate, and nothing here changes anything.
struct LineFit {
    static let fewest = 3
    /// More than six gives a little more at 160 ms, but when the line suddenly gets narrow they are all in the way.
    /// PROTOCOL.md promises viewers this number.
    static let most = 6
    static let lateAfter = 0.04
    static let lowestRate = 2_000_000
    static let highestRate = 40_000_000

    private(set) var pictures = fewest
    private(set) var bitsPerSecond: Int
    private let mostPictures: Int
    private let mostBits: Int

    /// `onTheWay` and `count`: everything that was on the way when it left, itself included.
    struct Flight { let number: UInt32; let bytes: Int; let left: Double; let onTheWay: Int; let count: Int; let isRepeat: Bool }
    private(set) var flights: [Flight] = []
    private var onTheWay = 0
    /// The quickest confirmation in this stretch of ten seconds and in the one before: a line can change for good.
    private var quickest = (now: Double.infinity, before: Double.infinity, since: 0.0)
    /// How big pictures have been lately, in bytes.
    private var usualSize = 0.0
    /// Late pictures up to this one are one and the same event.
    private var warned: UInt32?
    /// Late rounds in a row, with nothing on time in between.
    private var lateRounds = 0
    private var lateInARow = 0
    private var lastConfirmed = 0.0
    private var lastCut = -Double.infinity
    private var lastGrowth = 0.0
    /// The rate at which the line last had enough. Close to it, growing gets much slower, so the size doesn't swing.
    private var enough = Double.infinity

    /// Pictures, and how long each kept the others waiting.
    private struct Sum {
        var count = 0, bits = 0.0, time = 0.0
        mutating func add(_ bytes: Int, _ time: Double) { count += 1; bits += Double(bytes * 8); self.time += time }
        var eachBits: Double { max(1, bits) / Double(max(1, count)) }
        var eachTime: Double { max(1e-6, time) / Double(max(1, count)) }
    }
    /// Pictures of another size than before: does that change how fast they get through?
    private struct Trial {
        /// The rate to keep if it doesn't, and the one if it does.
        let otherwise: Double, back: Int?
        /// Nothing is late, it only asks whether the viewer is still the slow one.
        var isCheck = false
        let before: Sum
        /// Only those that left after this one count.
        var since: UInt32
        var now = Sum()
        /// How late the latest of them was.
        var latest = 0.0
        /// These end by themselves, after a few pictures.
        var isShort: Bool { isCheck || back != nil }
    }
    /// So many pictures show whether their size matters.
    private static let tried = 8
    /// When they take this much longer than the slow viewer did, it isn't only the viewer any more.
    private static let worse = 1.25
    /// Seconds until the next try, when even the smallest are late.
    private static let again = 5.0
    /// Lines more uneven than this are rare, and allowing more would hide a full one.
    private static let loosest = 0.1
    /// Of the late ones in a row.
    private var lateOnes = Sum()
    private var trial: Trial?
    private var lastTrial = -Double.infinity
    /// What every picture takes, however small, when the viewer is slow. And what they take now.
    private var each = 0.0, pace = 0.0
    /// How late even small ones came: an uneven line. That much is no reason to make them smaller.
    private var loose = 0.0
    /// The round trip of the empty line.
    private var empty: Double

    init(mostPictures: Int = most, mostBits: Int = highestRate, roundTrip: Double? = nil) {
        self.mostPictures = max(Self.fewest, mostPictures)
        self.mostBits = min(mostBits, Self.highestRate)
        bitsPerSecond = self.mostBits
        // Without it, a line that is full from the first picture on would look as if it were always that slow.
        quickest.now = roundTrip ?? .infinity
        empty = roundTrip ?? 0
    }

    /// The line had enough, so fewer pictures must not mean bigger ones.
    var isTight: Bool { bitsPerSecond < mostBits }

    // MARK: Standing still

    static let stillAfter = 0.1
    /// A repeated picture adds what was left out while things moved. On a tight line each adds very little, about 1 KB, and only after this
    /// many small text is as sharp as at home. See `Repeats`.
    var mostRepeats: Int { isTight ? 300 : 90 }
    /// More than usual, because nothing else needs the line now. Below 20 Mbit/s the encoder adds so little to a still picture that small
    /// text takes twice as long to get sharp.
    var repeatBits: Int { min(Self.highestRate, max(20_000_000, bitsPerSecond * 5 / 2)) }
    /// Always leaves a place for a picture with something new.
    var repeatsOnTheWay: Int { pictures - 1 }

    // MARK: The line

    mutating func sent(_ number: UInt32, bytes: Int, isRepeat: Bool = false, at now: Double) {
        onTheWay += bytes
        flights.append(Flight(number: number, bytes: bytes, left: now, onTheWay: onTheWay, count: flights.count + 1, isRepeat: isRepeat))
    }

    mutating func confirmed(_ number: UInt32, at now: Double) {
        guard let index = flights.firstIndex(where: { $0.number == number }) else { return }
        let flight = flights.remove(at: index)
        onTheWay -= flight.bytes
        if !flight.isRepeat { usualSize += (Double(flight.bytes) - usualSize) / 8 }

        let took = now - flight.left, gap = now - lastConfirmed
        // The handshake may have had bad luck.
        empty = min(empty, took)
        // Since the one before it was through, or since it could be there itself.
        let alone = max(0, now - max(lastConfirmed, flight.left + empty))
        lastConfirmed = now
        if now - quickest.since > 10 { quickest = (.infinity, quickest.now, now) }
        quickest.now = min(quickest.now, took)
        let usual = min(quickest.now, quickest.before), extra = took - usual
        if flight.count > 1 {
            pace += (alone - pace) / 8
            // No longer true: the viewer got quicker, or now the line is slow too.
            if pace < each * 0.5 || pace > each * Self.worse { each = 0 }
        }
        // At a slow viewer they wait for each other.
        let waits = each > 0 ? max(0, empty + min(each, pace) * Double(flight.count) - usual) : 0
        // A big picture may take longer, as long as a line of the current rate needs for it.
        let allowed = Self.lateAfter + min(0.02, Double(flight.bytes * 8) / Double(bitsPerSecond)) + max(waits, loose)
        if !flight.isRepeat {
            lateOnes.add(flight.bytes, alone)
            tried(flight, alone: alone, extra: extra, at: now)
            check(at: now)
        }
        if extra > allowed { late(flight, extra: extra, gap: gap, at: now) } else { onTime(usual: usual, at: now) }
    }

    /// What 60 pictures a second would take. Not what really passed: on a long way fewer pictures arrive, and that is no reason to stay small.
    private var used: Double { usualSize * 8 * 60 }

    private mutating func late(_ flight: Flight, extra: Double, gap: Double, at now: Double) {
        pictures = Self.fewest
        lateInARow += 1
        // The third in a row, and it came slower than its size allows: a full line. After a hiccup they come all at once.
        let isFull = mostBits < Self.highestRate && lateInARow >= 3 && gap * Double(bitsPerSecond) > Double(flight.bytes * 8)
        // Repeats are bigger than the rate on purpose, so a late one says nothing about it.
        if flight.isRepeat { return }
        if let warned, flight.number <= warned, !(isFull && lateRounds == 1) { return }
        warned = flights.last?.number ?? flight.number
        lateRounds += isFull ? 2 : 1
        // A hiccup or an uneven line makes some pictures late, a full one makes all of them late. So a relay needs a second round with nothing
        // on time in between, and a direct line a third: a busy computer alone must not cost sharpness there.
        guard lateRounds >= (mostBits < Self.highestRate ? 2 : 3) else { return }
        if trial?.isShort == true { return }
        // About as small as it gets, and still late. Maybe that is no use.
        if bitsPerSecond <= Self.lowestRate / 4 * 5 {
            // The way down is a try too. It had its time when it ended here a while ago.
            guard now - lastTrial > Self.again, trial == nil || now - lastCut > 2 else { return }
            trial = nil
            lastTrial = now
            // Much bigger: with a lot on the screen the encoder can't make them as small as the lowest rate asks.
            bitsPerSecond = Self.lowestRate * 3
            tryFrom(bitsPerSecond, back: Self.lowestRate)
            return
        }
        // Less than one picture's share was on the way, so it wasn't our pictures that filled the line. Smaller ones wouldn't help.
        guard Double(flight.onTheWay * 8) > Double(bitsPerSecond) / 60 else { return }
        // What was on the way, and how long the line needed for it.
        var fits = Double(flight.onTheWay * 8) / extra * 0.8
        // That can be too hopeful. If the pictures really use the rate, a step down is right in any case.
        if used > Double(bitsPerSecond) / 2 { fits = min(fits, Double(bitsPerSecond) * 0.85) }
        guard fits < Double(bitsPerSecond) else { return }
        lastCut = now
        enough = Double(bitsPerSecond)
        tryFrom(bitsPerSecond)
        bitsPerSecond = max(Self.lowestRate, Int(fits))
    }

    /// A try that goes on keeps what was before its first step.
    private mutating func tryFrom(_ otherwise: Int, back: Int? = nil) {
        if trial == nil { trial = Trial(otherwise: Double(otherwise), back: back, before: lateOnes, since: 0) }
        trial?.since = warned ?? 0
        trial?.now = Sum()
        trial?.latest = 0
    }

    private mutating func tried(_ flight: Flight, alone: Double, extra: Double, at now: Double) {
        guard var trial, flight.number > trial.since else { return }
        trial.now.add(flight.bytes, alone)
        trial.latest = max(trial.latest, extra)
        self.trial = trial
        guard trial.now.count >= Self.tried else { return }
        let size = log(trial.now.eachBits / trial.before.eachBits)
        guard abs(size) >= 0.25 else {
            self.trial?.now = Sum()
            if trial.isCheck { bitsPerSecond = Int(trial.otherwise); self.trial = nil }
            return
        }
        let times = trial.now.eachTime / trial.before.eachTime
        // On a full line half the size takes half the time.
        if log(times) / size < 0.5 {
            // If the bigger ones did take longer, the line can't carry all of it either.
            bitsPerSecond = max(bitsPerSecond, Int(trial.otherwise * min(1, times)))
            each = trial.now.eachTime
            pace = each
            loose = min(Self.loosest, trial.latest)
            enough = .infinity
            lateRounds = 0
            lastTrial = now
            warned = flights.last?.number ?? flight.number
        } else {
            (each, loose) = (0, 0)
            if let back = trial.back { bitsPerSecond = back; lastCut = now }
        }
        self.trial = nil
    }

    /// A narrow line can hide behind a viewer that was slow. A few pictures that are a little smaller show it.
    private mutating func check(at now: Double) {
        guard each > 0 || loose > 0, trial == nil, now - lastTrial >= 10, used > Double(bitsPerSecond) / 2 else { return }
        trial = Trial(otherwise: Double(bitsPerSecond), back: nil, isCheck: true, before: Sum(count: 1, bits: usualSize * 8, time: pace), since: flights.last?.number ?? 0)
        (lastTrial, lastCut) = (now, now)
        bitsPerSecond = max(Self.lowestRate, bitsPerSecond / 5 * 3)
    }

    private mutating func onTime(usual: Double, at now: Double) {
        lateRounds = 0
        lateInARow = 0
        lateOnes = Sum()
        // Three are enough for 60 a second when the round trip is short. Else one is being made, one is being shown, the rest travel.
        // Measured on pretend lines: at 30 ms a relay gains from more than three. A direct line doesn't, and with losses it only waits longer.
        let short = mostBits < Self.highestRate ? 0.03 : 0.035
        // With a slow viewer more of them would only wait there.
        let needed = each > 0 ? Int((empty / max(each, 1.0 / 60)).rounded(.up)) + 2 : usual < short ? Self.fewest : Int((usual * 60).rounded(.up)) + 2
        if pictures < min(mostPictures, needed) { pictures += 1 }
        guard bitsPerSecond < mostBits, now - lastCut > 1, now - lastGrowth > 0.25 else { return }
        lastGrowth = now
        // Small pictures prove little about what bigger ones would do.
        guard used > Double(bitsPerSecond) / 4 else { return }
        let step = Double(bitsPerSecond) < enough * 0.85 || Double(bitsPerSecond) > enough * 1.2 ? 1.08 : 1.02
        bitsPerSecond = min(mostBits, Int(Double(bitsPerSecond) * step))
        // Almost as big as before, and on time: nothing left to find out.
        if let trial, Double(bitsPerSecond) > trial.otherwise * 0.8 { self.trial = nil }
    }
}
