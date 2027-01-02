import Foundation
import Observation

/// Asks once whether this device may say once a week how well Tiptop works, and after a yes counts that and sends it. The rules are in NOTE.md.
///
/// Before a yes only one number is kept, 0 to 3: how often a computer was opened. After a no, only that it was asked.
/// It only hears what happened with an opening. It decides nothing about one, and nothing waits for it.
@MainActor @Observable
public final class WeeklyReport {
    /// What was sent last, for the person to see.
    public struct Sent: Codable, Equatable, Sendable { public let note: WeeklyNote, on: Date }

    public private(set) var isOn = false
    /// The question is on the screen.
    public private(set) var isAsking = false
    /// The question may come as soon as nothing else is going on. Once in the life of this copy of the app.
    public var isDue: Bool { !wasAsked && openings >= Self.enough }
    public var last: Sent? { saved?.last }

    private static let enough = 3
    private var wasAsked: Bool
    private var openings: Int

    /// Everything after a yes. In a file of its own, which no backup has, and gone as a whole with a no.
    private struct Saved: Codable, Equatable {
        /// In which week it was turned on.
        var since: Int
        var weeks: [Int: NoteCount] = [:]
        /// The last week that was sent. Written down before it is.
        var sent: Int?
        /// The last block of four weeks whose first week with an opening was sent.
        var block: Int?
        var last: Sent?
        /// When the report about that week goes out.
        var plan: Plan?
    }
    /// `left`: its moment passed while nobody had the app open, and so many seconds of it being open are still to wait. They go on the next time,
    /// because on a phone it is often open for less than a minute or two.
    private struct Plan: Codable, Equatable { var week: Int, at: Date, left: Double? = nil }
    private var saved: Saved?

    /// The one that opens or is open. Only one can be.
    private struct Current {
        let began: Date
        var isCounted: Bool
        /// The fingerprint or the PIN was done then.
        var answered: Double?
        var system: HostSystem?, isDirect = true
        var hasPicture = false
        /// Until then its time is counted.
        var banked = 0.0
    }
    @ObservationIgnored private var current: Current?
    @ObservationIgnored private var timer: Timer?
    /// The app was opened or came back then. Nil while it is away or the device sleeps, and then nothing is ever sent.
    @ObservationIgnored private var since: Date?
    @ObservationIgnored private var looked: Date

    @ObservationIgnored private let folder: URL
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let kind: WeeklyNote.Kind
    @ObservationIgnored private let tells: [WeeklyNote.Use]
    @ObservationIgnored private let version: @MainActor () -> WeeklyNote.Version
    @ObservationIgnored private let send: (@Sendable (Data) async -> Void)?
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let clock: () -> Double
    @ObservationIgnored private let random: (ClosedRange<Double>) -> Double
    private var file: URL { folder.appending(path: "week.json") }
    private static let asked = "wasAskedToShare", on = "sharesReport", number = "openedComputers"

    /// `folder`: for this alone. `tells`: what this app can know of. `send`: nil in debug copies, which never send. Then nothing is called sent either.
    /// `clock`: seconds that don't pass while the device sleeps.
    public init(folder: URL, defaults: UserDefaults = .standard, kind: WeeklyNote.Kind, tells: [WeeklyNote.Use], version: @escaping @MainActor () -> WeeklyNote.Version, send: (@Sendable (Data) async -> Void)?,
                now: @escaping () -> Date = { Date() }, clock: @escaping () -> Double = WeeklyReport.seconds, random: @escaping (ClosedRange<Double>) -> Double = { .random(in: $0) }) {
        self.folder = folder; self.defaults = defaults; self.kind = kind; self.tells = tells; self.version = version; self.send = send
        self.now = now; self.clock = clock; self.random = random
        wasAsked = defaults.bool(forKey: Self.asked)
        openings = defaults.integer(forKey: Self.number)
        (since, looked) = (now(), now())
        // Both have to say yes. So a yes never comes back with a backup, on this device or another one.
        if defaults.bool(forKey: Self.on), let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Saved.self, from: data) {
            (self.saved, isOn) = (saved, true)
            begin()
            tick()
        } else { forget() }
    }

    nonisolated private static let start = SuspendingClock.now
    nonisolated public static func seconds() -> Double { (SuspendingClock.now - start) / .seconds(1) }

    // MARK: The answer

    /// The question comes up. From now on it was asked, whatever happens to it.
    public func ask() {
        guard isDue, !isAsking else { return }
        noteAsked()
        isAsking = true
    }
    public func answer(_ yes: Bool) {
        guard isAsking else { return }
        isAsking = false
        set(yes)
    }
    /// Closing it is a no.
    public func closeQuestion() { answer(false) }

    /// The switch in Settings.
    public func set(_ on: Bool) {
        noteAsked()
        guard on != isOn else { return }
        guard on else { return forget() }
        let fresh = Saved(since: NoteWeek.number(now()))
        // Where nothing can be kept, nothing can be counted.
        guard keep(fresh) else { return }
        defaults.set(true, forKey: Self.on)
        (saved, isOn) = (fresh, true)
        tick()
    }

    private func noteAsked() {
        if !wasAsked { wasAsked = true; defaults.set(true, forKey: Self.asked) }
        openings = 0
        defaults.removeObject(forKey: Self.number)
    }

    private func forget() {
        timer?.invalidate()
        timer = nil
        // This alone is a no already, should the file stay.
        defaults.removeObject(forKey: Self.on)
        try? FileManager.default.removeItem(at: folder)
        (saved, isOn) = (nil, false)
        current?.isCounted = false
    }

    private func keep(_ new: Saved) -> Bool {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            // The folder and not the file, which is another one each time.
            var folder = folder, values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
            try JSONEncoder().encode(new).writePrivately(to: file)
            return true
        } catch { return false }
    }

    // MARK: What happens with an opening

    /// A computer of the owner's own was pressed. Not for pairing.
    public func begins() {
        let began = now()
        current = Current(began: began, isCounted: isOn && saved?.weeks[NoteWeek.number(began)]?.opened ?? 0 < NoteCount.most)
    }
    /// The person's fingerprint or PIN is done. The last time counts.
    public func answered() { current?.answered = clock() }
    /// It let this device in. `isDirect`: over this network, and not through our server.
    public func letIn(_ system: HostSystem?, isDirect: Bool) { current?.system = system; current?.isDirect = isDirect }

    /// Its first picture is on the screen. So the opening worked.
    public func showsPicture() {
        guard var one = current, !one.hasPicture else { return }
        let time = clock()
        (one.hasPicture, one.banked) = (true, time)
        current = one
        if !wasAsked, openings < Self.enough { openings += 1; defaults.set(openings, forKey: Self.number) }
        count { week in
            week.opened += 1
            week.worked += 1
            if let answered = one.answered { week.pictures[WeeklyNote.Picture(seconds: time - answered).rawValue, default: 0] += 1 }
            if one.isDirect { week.home += 1 } else { week.internet += 1 }
            week.days.insert(NoteWeek.day(one.began))
            if let system = one.system { week.computers.insert(system.rawValue) }
        }
    }

    /// Something was used in the open computer.
    public func uses(_ what: WeeklyNote.Use) {
        guard let one = current, one.hasPicture, one.isCounted, let week = saved?.weeks[NoteWeek.number(one.began)], !week.used.contains(what.rawValue) else { return }
        count { $0.used.insert(what.rawValue) }
    }

    /// It didn't open, or is closed again. Nil: the person here did that, or there is nothing to say about it.
    public func ends(_ problem: OpeningProblem?) {
        guard let one = current else { return }
        if one.hasPicture {
            let isLost = problem == .ended || problem == .stoppedAnswering
            count { [time = time()] week in
                week.seconds += time
                if isLost { week.lost += 1 }
            }
        } else if let problem, let reason = WeeklyNote.reason(problem) {
            count { week in
                week.opened += 1
                week.failed[reason.rawValue, default: 0] += 1
            }
        }
        current = nil
    }

    /// Since it was counted last.
    private func time() -> Double {
        guard let one = current, one.hasPicture else { return 0 }
        let time = clock()
        current?.banked = time
        return max(0, time - one.banked)
    }

    /// All of an opening belongs to the week it began in. Once that was sent, the rest is lost.
    private func count(_ change: (inout NoteCount) -> Void) {
        guard let one = current, one.isCounted, var next = saved else { return }
        let week = NoteWeek.number(one.began)
        guard week >= 0, week > next.sent ?? -1, week >= NoteWeek.number(now()) - 1 else { return }
        change(&next.weeks[week, default: NoteCount()])
        saved = next
        _ = keep(next)
    }

    // MARK: Sending

    /// Right when the app opens or comes back, the same internet address also signs in to the account. Nobody may be able to match the two.
    private static let quiet = 60.0
    private func soon(_ plan: Plan) -> Plan {
        let left = max(Self.quiet, plan.left ?? random(60...600))
        return Plan(week: plan.week, at: now().addingTimeInterval(left), left: left)
    }

    /// The app was left, or the device goes to sleep.
    public func pause() {
        guard since != nil else { return }
        since = nil
        timer?.invalidate()
        timer = nil
        bank()
        guard isOn, var next = saved, let plan = next.plan, plan.left != nil else { return }
        next.plan?.left = max(0, plan.at.timeIntervalSince(now()))
        saved = next
        _ = keep(next)
    }
    /// It is in front again, or awake. Does nothing without a `pause` before.
    public func resume() {
        guard since == nil else { return }
        begin()
        if isOn { tick() }
    }
    /// From now on the app is open. What is left goes on, and a moment that passed meanwhile becomes a later one.
    private func begin() {
        let now = now()
        (since, looked) = (now, now)
        if let plan = saved?.plan, plan.left != nil || plan.at <= now { saved?.plan = soon(plan) }
    }

    private func tick() {
        timer?.invalidate()
        guard since != nil else { return }
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.look() } }
        timer.tolerance = 10
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// So that little is missing when the app ends without a word.
    private func bank() { if current?.hasPicture == true { count { [time = time()] in $0.seconds += time } } }

    /// Once a minute while it is on and the app is open.
    func look() {
        guard isOn, since != nil else { return }
        // It stood still, and nobody said so.
        if abs(now().timeIntervalSince(looked)) > 2 * 60 { begin() }
        looked = now()
        bank()
        guard var next = saved, let since else { return }
        let now = now(), over = NoteWeek.number(now) - 1
        // Too late for these.
        next.weeks = next.weeks.filter { $0.key >= over }
        if send != nil, over >= max(0, next.since), over > next.sent ?? -1 {
            if let plan = next.plan, plan.week == over {
                if plan.at > now { if plan.left != nil { next.plan?.left = plan.at.timeIntervalSince(now) } }
                else if now.timeIntervalSince(since) >= Self.quiet { return send(over, next) }
            } else {
                let moment = NoteWeek.start(over + 1).addingTimeInterval(random(0...(2 * 24 * 60 * 60 - 1)))
                let plan = Plan(week: over, at: moment)
                next.plan = moment > now ? plan : soon(plan)
            }
        }
        guard next != saved else { return }
        saved = next
        _ = keep(next)
    }

    private func send(_ week: Int, _ before: Saved) {
        var next = before
        let count = next.weeks.removeValue(forKey: week) ?? NoteCount(), block = NoteWeek.block(week)
        let note = count.note(week, kind: kind, app: version(), tells: tells, firstNote: next.sent == nil, firstInBlock: next.block != block)
        if note.firstInBlock { next.block = block }
        (next.sent, next.plan, next.last) = (week, nil, Sent(note: note, on: now()))
        // First written down as sent, and never tried again. If that can't be written down, it doesn't go out.
        guard let send, let json = try? note.json, keep(next) else { return }
        saved = next
        Task.detached { await send(json) }
    }

    #if DEBUG
    /// For looking at the screens. Nothing is kept or sent.
    /// `third`: two were opened, so after the next one the question comes.
    public enum Scene: String { case ask, off, on, sent, third }
    public static func pretend(_ scene: Scene, _ kind: WeeklyNote.Kind) -> WeeklyReport {
        let name = "tiptop-demo-report", defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let report = WeeklyReport(folder: .temporaryDirectory.appending(path: name), defaults: defaults, kind: kind, tells: [], version: { .newest }, send: nil)
        report.isAsking = scene == .ask
        report.wasAsked = scene != .third
        if scene == .third { report.openings = 2 }
        if scene == .on || scene == .sent { report.set(true) }
        if scene == .sent {
            let count = NoteCount(opened: 12, worked: 9, failed: ["noAnswer": 2, "line": 1], pictures: ["1to2": 9], seconds: 85 * 60, days: [0, 1, 3, 4], home: 8, internet: 1, computers: ["mac"], used: ["clipboard", "zoom"])
            report.saved?.last = Sent(note: count.note(0, kind: kind, app: kind == .mac ? .newest : .unknown, tells: [.clipboard, .files, .secondDisplay, .keyMapping, .zoom], firstNote: false, firstInBlock: false), on: NoteWeek.start(1))
        }
        return report
    }
    #endif
}

/// Brings a report to the server, on a connection of its own. It says nothing about the person, this app or this system.
public struct ReportSender: Sendable {
    private let url: URL

    /// `server`: as for the account. Plain HTTP only reaches one on this network.
    public init?(server: URL) {
        guard let host = server.host(), server.scheme == "https" || server.scheme == "http" && AccountServer.isLocal(host) else { return nil }
        url = server.appending(path: "v1/note")
    }

    /// Whatever the answer is, or if there is none, it doesn't matter.
    public func send(_ json: Data) async {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        // The system would put the name of the app, its own version and the person's languages here.
        configuration.httpAdditionalHeaders = ["User-Agent": "", "Accept-Language": "*"]
        let session = URLSession(configuration: configuration, delegate: StaysThere(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = json
        if let (bytes, _) = try? await session.bytes(for: request) { bytes.task.cancel() }
    }

    /// Not to any other address, wherever the answer points.
    private final class StaysThere: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? { nil }
    }
}
