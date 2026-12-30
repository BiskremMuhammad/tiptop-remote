import CoreGraphics
import CoreVideo
import Foundation
import VideoToolbox
import os

// Small still pictures of the displays, for the choice between them. See "Small pictures of the displays" in PROTOCOL.md.
// `packages/engine/src/previews.rs` has the same numbers. Nobody keeps them, and they never go to the disk or into a log.

/// No more than four in a second, and the same display not so soon again. Both sides keep to it.
enum PreviewPace {
    static let each = 0.25, same = 2.0
    /// While the line is narrow.
    static let eachNarrow = 1.0
    /// A picture that takes longer is none.
    static let late = 1.0
    /// The one before hangs, so there is none.
    static let stuck = 3.0
    /// The viewer asks no more after this long without an answer.
    static let noAnswer = 5.0
}

extension Preview {
    /// Smaller and plainer until it is at most `most` bytes. Nil: it doesn't get that small.
    public static func made(of image: CGImage, atMost most: Int) -> Data? {
        for side in [longestSide, 320, 200, 120] {
            guard let small = WallpaperFile.redrawn(image, longest: side) else { return nil }
            for quality in [0.75, 0.55, 0.35] {
                if let file = WallpaperFile.jpeg(small, quality), file.count <= most, size(of: file) != nil { return file }
            }
        }
        return nil
    }

    /// Its pixels in a new picture. Nil when there is none. Not on the main thread, nor on the one that reads the network.
    public var image: CGImage? {
        guard let picture, let size = Self.size(of: picture), let image = WallpaperFile.decoded(picture, size: size) else { return nil }
        return WallpaperFile.redrawn(image, longest: Self.longestSide)
    }

    /// As small, from the live picture. That one is there already, so nobody is asked for it.
    public static func still(of buffer: CVPixelBuffer) -> CGImage? {
        var image: CGImage?
        VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image)
        return image.flatMap { WallpaperFile.redrawn($0, longest: longestSide) }
    }
}

// MARK: The viewer's side

/// Which display to ask for next while the choice is open. Times are in seconds of any steady clock.
public struct AskedPreviews: Sendable {
    public enum Step: Sendable, Equatable {
        case ask(DisplayID)
        /// Nil: until something happens.
        case wait(until: Double?)
    }
    public private(set) var isOpen = false
    /// How often it was opened, so that a picture from before doesn't count.
    public private(set) var round = 0
    private var due: [DisplayID] = []
    private var asked: (id: DisplayID, since: Double)?
    /// Nothing came the last time. It asks no more until it is opened again.
    private var isSilent = false
    /// An answer is being read. The next question waits for that.
    private var isReading = false
    // Both also count when the choice was closed meanwhile.
    private var last = -Double.infinity
    private var each: [DisplayID: Double] = [:]

    public init() {}

    /// `others`: all but the one that is shown.
    public mutating func open(_ others: [DisplayID]) {
        guard !isOpen else { return }
        (isOpen, isSilent, due) = (true, false, others)
        round += 1
    }
    public mutating func close() { (isOpen, asked, due) = (false, nil, []) }

    /// A new list, or another one is shown.
    public mutating func listed(_ others: [DisplayID], all: [DisplayID]) {
        guard isOpen else { return }
        due = others
        // Nobody answers for one that isn't on the list any more.
        if let asked, !all.contains(asked.id) { self.asked = nil }
    }

    public mutating func next(at now: Double) -> Step {
        if let asked {
            let end = asked.since + PreviewPace.noAnswer
            guard now >= end else { return .wait(until: end) }
            (self.asked, isSilent) = (nil, true)
        }
        guard !isReading, !isSilent else { return .wait(until: nil) }
        each = each.filter { $0.value + PreviewPace.same > now }
        func when(_ id: DisplayID) -> Double { max(last + PreviewPace.each, (each[id] ?? -.infinity) + PreviewPace.same) }
        // The first of those that can be asked for soonest.
        guard let at = due.indices.min(by: { max(now, when(due[$0])) < max(now, when(due[$1])) }) else { return .wait(until: nil) }
        let id = due[at], time = when(id)
        guard time <= now else { return .wait(until: time) }
        due.remove(at: at)
        (each[id], last, asked) = (now, now, (id, now))
        return .ask(id)
    }

    /// The round it belongs to. Nil: nobody asked for it, so throw it away unread.
    public mutating func answered(_ id: DisplayID) -> Int? {
        guard asked?.id == id else { return nil }
        (asked, isReading) = (nil, true)
        return round
    }

    /// It is read. Whether somebody still wants to see it.
    public mutating func read(_ round: Int) -> Bool {
        isReading = false
        return isOpen && self.round == round
    }
}

// MARK: The opened side

/// When a display may have its picture taken. One for all sessions of this computer, because the limits count for all together.
struct PreviewTurns {
    enum Turn: Equatable { case go, wait(until: Double), busy }
    private var isBusy = false
    private var last = -Double.infinity
    private var each: [String: Double] = [:]

    mutating func take(_ key: String, at now: Double) -> Turn {
        if isBusy { return .busy }
        each = each.filter { $0.value + PreviewPace.same > now }
        let due = max(last + PreviewPace.each, (each[key] ?? -.infinity) + PreviewPace.same)
        guard due <= now else { return .wait(until: due) }
        (each[key], last, isBusy) = (now, now, true)
        return .go
    }
    mutating func done() { isBusy = false }
}

/// Makes them. One for all sessions.
public final class PreviewMaker: Sendable {
    enum Made { case picture(Data?), wait(until: Double), busy }
    private let turns = OSAllocatedUnfairLock(initialState: PreviewTurns())
    private let late: Double
    private let paint: @Sendable (String) async -> CGImage?

    /// `paint` gets the `key` of a display and gives a picture of it as it is now, upright and without the pointer. It may take its time.
    public convenience init(_ paint: @escaping @Sendable (String) async -> CGImage?) { self.init(late: PreviewPace.late, paint) }
    init(late: Double, _ paint: @escaping @Sendable (String) async -> CGImage?) { self.late = late; self.paint = paint }

    func make(_ key: String, atMost most: Int) async -> Made {
        switch turns.withLock({ $0.take(key, at: PreviewAnswers.now) }) {
        case .busy: return .busy
        case .wait(let until): return .wait(until: until)
        case .go: break
        }
        let made = try? await giveUp(after: .seconds(late)) { [self] () -> Data? in
            // Also when nobody waits for it any more.
            defer { turns.withLock { $0.done() } }
            return await paint(key).flatMap { Preview.made(of: $0, atMost: most) }
        }
        return .picture(made ?? nil)
    }
}

/// What one viewer's wish does after each try: wait a little, or be answered.
struct PreviewPatience {
    enum Step: Equatable { case pause(Double), answer(Data?) }
    static let looks = 0.05
    private var stuckSince: Double?

    mutating func after(_ made: PreviewMaker.Made, at now: Double) -> Step {
        switch made {
        case .picture(let picture):
            stuckSince = nil
            return .answer(picture)
        case .wait(let until):
            // The one before is done, so nothing hangs.
            stuckSince = nil
            return .pause(max(0.001, until - now))
        case .busy:
            let since = stuckSince ?? now
            stuckSince = since
            guard now - since >= PreviewPace.stuck else { return .pause(Self.looks) }
            stuckSince = nil
            return .answer(nil)
        }
    }
}

/// Answers one viewer, one picture after the other. Of its wishes only the last one waits.
public final class PreviewAnswers: Sendable {
    private struct State { var wish: DisplayID?, isRunning = false, isOver = false }
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let maker: PreviewMaker, video: VideoSender, channel: SecureChannel
    private let look: @Sendable (DisplayID) -> (key: String?, isChanging: Bool)
    static var now: Double { ProcessInfo.processInfo.systemUptime }

    /// `look`: how the system calls this display now, nil when it is gone, and whether another display is about to be shown. That comes first.
    public init(maker: PreviewMaker, video: VideoSender, channel: SecureChannel, look: @escaping @Sendable (DisplayID) -> (key: String?, isChanging: Bool)) {
        self.maker = maker; self.video = video; self.channel = channel; self.look = look
    }

    /// Only for one that was on the last list.
    public func wish(_ id: DisplayID) {
        let starts = state.withLock { state in
            guard !state.isOver else { return false }
            state.wish = id
            defer { state.isRunning = true }
            return !state.isRunning
        }
        if starts { Task.detached(priority: .utility) { [self] in await run() } }
    }
    public func stop() { state.withLock { ($0.wish, $0.isOver) = (nil, true) } }

    private func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

    private func run() async {
        var patience = PreviewPatience()
        while let id = state.withLock({ state in if state.wish == nil { state.isRunning = false }; return state.wish }) {
            let (key, isChanging) = look(id)
            if isChanging { await pause(PreviewPatience.looks); continue }
            let made = if let key { await maker.make(key, atMost: video.mostForPreview) } else { PreviewMaker.Made.picture(nil) }
            let picture: Data?
            switch patience.after(made, at: Self.now) {
            case .pause(let seconds): await pause(seconds); continue
            case .answer(let made): picture = made
            }
            let isWanted = state.withLock { state in
                if state.wish == id { state.wish = nil }
                return !state.isOver
            }
            guard isWanted else { continue }
            let answer = Preview(id: id, picture: picture).payload
            video.beside { [channel] in try? channel.send(.preview, answer) }
            await pause(video.isNarrow ? PreviewPace.eachNarrow : PreviewPace.each)
        }
    }
}
