import AppKit
import Observation
import Sparkle

/// Brings new versions by itself. Sparkle fetches and checks them: what it insists on is in project.yml. Here is what people see of it, which is
/// one row on the Help page and a dot, never a window. And when one may go in, because that quits the app for a few seconds, and that must
/// never cut anybody off. It lives beside the rest of the app, so that a version that can't start can still be replaced.
@MainActor @Observable
final class Updates: NSObject {
    enum State: Equatable {
        case quiet, checking, upToDate
        /// Of a newer version, by its name.
        case found(String), downloading(String, percent: Int?), preparing(String), ready(String), tooOld(String)
        case offline, failed, unsafe, misplaced
    }

    /// How often it looks, and how long it waits.
    struct Pace: Equatable {
        /// Until the next look. Never the same for everybody, and Sparkle's own hour in project.yml is only there in case this one fails.
        var every: ClosedRange<TimeInterval> = 45 * 60...60 * 60
        /// By itself it never looks again sooner than this.
        var pause: TimeInterval = 10 * 60
        /// A new version goes in when nobody has touched this Mac for that long.
        var quiet: TimeInterval = 10 * 60

        /// A Mac that gets versions first is there to try them soon.
        static func usual(isFirst: Bool) -> Pace { isFirst ? Pace(every: 4.5 * 60...5.5 * 60, pause: 4 * 60, quiet: 2 * 60) : Pace() }
    }
    /// Set as soon as there is one, so that quitting can ask it.
    private(set) static var current: Updates?
    private(set) var state = State.quiet
    /// Somebody pressed the button while somebody was connected. It happens afterwards.
    private(set) var isWaiting = false
    /// Load new versions, and put them in while nobody is here. It looks for them either way.
    var isAutomatic = true {
        didSet {
            guard isAutomatic != oldValue else { return }
            updater?.automaticallyDownloadsUpdates = isAutomatic
            if isAutomatic, begin != nil { press() }
        }
    }
    /// The way to Help, from a menu.
    var wantsHelp = false
    /// A newer version is there and isn't in yet, whether it waits for a press, for a quiet moment or for the end of a connection. So the dot shows.
    var isOffered: Bool {
        switch state {
        case .found, .ready: true
        default: false
        }
    }

    /// Of a link that somebody just opened, as long as nobody said yes or no.
    var asked: String?
    /// This Mac takes part because of such a link.
    private(set) var isTester = false
    /// The last look found nothing newer. Until one did, and when there is something, nobody knows.
    private(set) var isNewest = false
    /// Brings the window with the question to the front.
    @ObservationIgnored var showWindow: (() -> Void)?

    /// Somebody is using a computer through this app, or is in the middle of something.
    @ObservationIgnored private let isBusy: () -> Bool
    /// Nobody has been at this Mac for that long, so nobody sees the app go and come back.
    @ObservationIgnored private let isAway: (TimeInterval) -> Bool
    @ObservationIgnored private let wait: TimeInterval
    @ObservationIgnored private let pace: (Bool) -> Pace
    @ObservationIgnored private let check: UpdateCheck
    @ObservationIgnored private let tester: TestVersions
    @ObservationIgnored private let testers: () async -> Data?
    /// The list of testers is loading.
    @ObservationIgnored private var asking: Task<Void, Never>?
    /// For which number it was loaded, for the look that comes now, and when, by a clock that nobody sets.
    @ObservationIgnored private var heard: (number: String, at: TimeInterval)?
    /// The one beside the list in the app, on the same website.
    private static var early: String? {
        guard let usual = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String, usual.hasSuffix("/mac.xml") else { return nil }
        return usual.dropLast("mac.xml".count) + "early.xml"
    }
    /// This Mac gets new versions first: somebody was invited, or its settings name the early list as `SUFeedURL`, and Sparkle asks that instead of the one in the app.
    /// Only exactly the one beside ours counts, on the same website. Nothing is less strict there: only what our key signed goes in.
    var isFirst: Bool {
        guard let early = Self.early else { return false }
        return updater?.feedURL?.absoluteString == early
    }
    @ObservationIgnored private var updater: SPUUpdater?
    /// Answers Sparkle: load the one that was found.
    @ObservationIgnored private var begin: ((SPUUserUpdateChoice) -> Void)?
    @ObservationIgnored private var stopLoading: (() -> Void)?
    /// Puts in the update that is ready, and starts the new version.
    @ObservationIgnored private var install: (() -> Void)?
    /// Somebody pressed the button, and it is still to be done.
    @ObservationIgnored private var wasAsked = false
    /// Whoever pressed "Update" doesn't have to press it again when Sparkle finds the same one once more.
    @ObservationIgnored private var takesNext = false
    /// It failed while it was loading. "Try again" goes on with that.
    @ObservationIgnored private var brokeOff = false
    @ObservationIgnored private var isInstalling = false
    /// The new version went in although nobody here said so: Sparkle's helper took this app for one that had ended. It can't go on like that, because
    /// the system doesn't know a running app any more whose files are gone. So it ends at once, also when somebody is connected, and opens again.
    @ObservationIgnored private var wasReplaced = false
    /// Somebody quit the app, or the Mac ends. Then it stays closed.
    @ObservationIgnored private var isLeaving = false
    /// Preparing takes seconds, but Sparkle would wait for its helper for ever. After this long the helper is ended.
    @ObservationIgnored private let patience: TimeInterval
    @ObservationIgnored private var tooLong: Timer?
    @ObservationIgnored private var missedLook = false
    /// It found one by itself while somebody was connected, which can be for days. It says so, and looks once more afterwards to load it.
    @ObservationIgnored private var foundWhileBusy = false
    /// The row already says what went wrong, and Sparkle ends that look only afterwards.
    @ObservationIgnored private var wasTold = false
    /// Our own check said no to what was loaded, so whatever Sparkle says about it afterwards, that is the reason.
    @ObservationIgnored private var wasRefused = false
    /// Somebody was connected when it had loaded. It is loaded and checked again afterwards.
    @ObservationIgnored private var wasPutOff = false
    /// Something from an earlier update is still there and can't be removed. Until it is gone, no new one is loaded.
    @ObservationIgnored private var isBlocked = false
    /// Our signed list says that this one must not wait: it goes in as soon as nobody is connected, also with the switch off.
    @ObservationIgnored private var isCritical = false
    /// Somebody was connected a moment ago, and may only have lost the connection. A critical one lets one more round pass.
    @ObservationIgnored private var wasBusy = true
    /// One that was loaded and didn't go in, or that somebody cancelled. By itself it isn't loaded again on the same day.
    @ObservationIgnored private var leftOut: (build: String, until: Date)?
    @ObservationIgnored private var loading: String?
    @ObservationIgnored private var lastLook = Date.distantPast
    @ObservationIgnored private var hasStarted = false
    @ObservationIgnored private var next: Timer?
    @ObservationIgnored private var version = ""
    @ObservationIgnored private var expected: UInt64 = 0
    @ObservationIgnored private var received: UInt64 = 0
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var soon: Task<Void, Never>?
    @ObservationIgnored private var anHour: Timer?

    /// Nil in a copy that wasn't made for people: it has no update key, and nothing may replace it.
    init?(wait: TimeInterval = 30, patience: TimeInterval = 5 * 60, pace: @escaping (Bool) -> Pace = Pace.usual, check: UpdateCheck = .ours, tester: TestVersions = TestVersions(), testers: @escaping () async -> Data? = { await TestVersions.load() },
          isBusy: @escaping () -> Bool, isAway: @escaping (TimeInterval) -> Bool = Updates.nobodyIsHere) {
        guard let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String, !key.isEmpty,
              let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String, !feed.isEmpty else { return nil }
        (self.wait, self.pace, self.check, self.isBusy, self.isAway) = (wait, pace, check, isBusy, isAway)
        (self.tester, self.testers, self.patience) = (tester, testers, patience)
        super.init()
        isTester = tester.number != nil
        let updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: self, delegate: self)
        // Whoever keeps the list and the files for us sees the internet address, because there is no other way, and nothing else: not which version this is, nor the
        // languages of this Mac, which the system would add. The privacy page says so.
        updater.userAgentString = "Tiptop"
        updater.httpHeaders = ["Accept-Language": "en"]
        isAutomatic = updater.automaticallyDownloadsUpdates
        self.updater = updater
        // Now, because nothing that was loaded is still needed.
        clear()
        lastLook = updater.lastUpdateCheckDate ?? .distantPast
        do { try updater.start() } catch { NSLog("Updates can't start: %@", error.localizedDescription); return nil }
        Self.current = self
        planNext()
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.lookByItself() }
        }
        // A little later, because the network has to wake up too.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                Timer.scheduledTimer(withTimeInterval: self.wait, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.lookByItself() } }
            }
        }
    }

    #if DEBUG
    /// For looking at a state: nothing is fetched, and no button does anything.
    init(showing state: State, isWaiting: Bool = false, isTester: Bool = false, asked: String? = nil, isBusy: @escaping () -> Bool = { false }) {
        (self.wait, self.pace, self.check, self.isBusy, self.isAway) = (0, Pace.usual, .ours, isBusy, { _ in false })
        (tester, testers, patience) = (TestVersions(), { nil }, 0)
        super.init()
        (self.state, self.isWaiting, self.isTester, self.asked) = (state, isWaiting, isTester, asked)
    }
    #endif

    nonisolated static func nobodyIsHere(for quiet: TimeInterval) -> Bool {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!) > quiet
    }

    /// The button in the row: looks for a new version, loads the one that was found, or puts in the one that is ready.
    func press() {
        guard updater != nil else { return }
        wasAsked = true
        tryNow()
    }

    func cancel() { stopLoading?() }

    /// "Check for updates" in the menu of the app.
    func lookInHelp() {
        wantsHelp = true
        switch state {
        case .found, .ready, .downloading, .preparing: break
        default: press()
        }
    }

    /// Between "put it in" and the end of the app somebody may have come in. Then it waits again.
    var mayQuit: Bool {
        if !isInstalling, !wasReplaced {
            if isAskedByHelper { wasReplaced = !isLeaving } else { isLeaving = true }
        }
        guard isInstalling, isBusy() else { return true }
        isInstalling = false
        isWaiting = wasAsked
        waitForTheMoment()
        return false
    }

    /// Sparkle's helper wants this app to end, and not a person. That can arrive before Sparkle says why.
    private var isAskedByHelper: Bool {
        guard let sender = NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))?.int32Value else { return false }
        return NSRunningApplication(processIdentifier: sender)?.bundleIdentifier == "org.sparkle-project.Sparkle.Updater"
    }

    /// It didn't end after all.
    func staysOpen() { isLeaving = false }

    /// The last thing before the end.
    func willEnd() {
        guard wasReplaced else { return }
        OpenAgain.afterwards(build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "", requirement: check.requirement)
    }

    /// A link from outside, which anybody can send. All it does is ask, one question at a time and never while somebody is connected or signs in.
    func open(_ link: String) {
        guard let number = TestVersions.number(in: link), asked == nil, number != tester.number, !isBusy() else { return }
        asked = number
        showWindow?()
    }

    /// The answer was yes.
    func join(_ number: String) {
        asked = nil
        tester.join(number)
        lookAnew()
    }

    func stopTesting() {
        tester.stop()
        lookAnew()
    }

    /// In the list that counts from now on.
    private func lookAnew() {
        (isTester, heard, lastLook) = (tester.number != nil, nil, .distantPast)
        planNext()
        lookByItself()
    }

    /// Before each look for a new version, a tester's number is looked up. On every other Mac this does nothing but go on.
    private func lookUp(then look: @escaping () -> Void) {
        guard tester.number != nil, !isHeard else { return look() }
        Task {
            while let number = tester.number, !isHeard {
                let one = asking ?? Task {
                    let answer = TestVersions.answer(await testers(), for: number)
                    tester.heard(answer, about: number)
                    (heard, asking, isTester) = ((number, ProcessInfo.processInfo.systemUptime), nil, tester.number != nil)
                }
                asking = one
                await one.value
            }
            look()
        }
    }
    private var isHeard: Bool { heard.map { $0.number == tester.number && ProcessInfo.processInfo.systemUptime - $0.at < 60 } ?? false }

    private func lookInBackground() {
        lookUp { [weak self] in
            guard let updater = self?.updater, !updater.sessionInProgress else { return }
            updater.checkForUpdatesInBackground()
        }
    }

    private func clear() {
        isBlocked = false
        do { try FileManager.default.removeItem(at: UpdateCheck.downloads) } catch CocoaError.fileNoSuchFile {} catch {
            NSLog("An earlier update is still there, so no new one is loaded: %@", error.localizedDescription)
            isBlocked = true
        }
    }

    private func planNext() {
        next?.invalidate()
        next = Timer.scheduledTimer(withTimeInterval: .random(in: pace(isFirst).every), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.planNext()
                self?.lookByItself()
            }
        }
    }

    /// The last look is long enough ago. A date in the future comes from a clock that was wrong.
    private var isRested: Bool { !(0..<pace(isFirst).pause).contains(Date().timeIntervalSince(lastLook)) }

    /// Every hour or at its own pace, when the app starts, when this Mac wakes, and when the app comes to the front.
    private func lookByItself() {
        guard let updater, isRested, install == nil else { return }
        if let begin {
            // As long as one waits for a press, Sparkle doesn't look again, and there may be a newer one. The row and the dot stay.
            self.begin = nil
            missedLook = true
            begin(.dismiss)
            return waitForTheMoment()
        }
        guard !updater.sessionInProgress else { return }
        lookInBackground()
    }

    private func waitForTheMoment() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: wait, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tryNow() } }
    }

    private func tryNow() {
        guard !isBusy() else {
            (isWaiting, wasBusy) = (wasAsked, true)
            if missedLook, !wasAsked, install == nil { lookAgain() }
            return waitForTheMoment()
        }
        // Somebody who pressed the button is waiting for it.
        if install != nil, !wasAsked, !(isAutomatic && isAway(pace(isFirst).quiet)) {
            guard isCritical else { return }
            if wasBusy { return wasBusy = false }
        }
        timer?.invalidate()
        (timer, isWaiting) = (nil, false)
        if let install {
            isInstalling = true
            install()
        } else if wasAsked {
            (wasAsked, missedLook) = (false, false)
            if let begin {
                self.begin = nil
                begin(.install)
            } else {
                if case .found = state { takesNext = true }
                if brokeOff { (takesNext, brokeOff) = (true, false) }
                look()
                lookWhenFree()
            }
        } else if missedLook || foundWhileBusy, !lookAgain() { waitForTheMoment() }
    }

    /// False: not yet. It may still be tidying up after the last time.
    @discardableResult private func lookAgain() -> Bool {
        guard updater?.sessionInProgress == false, isRested else { return false }
        (missedLook, foundWhileBusy) = (false, false)
        lookInBackground()
        return true
    }

    private func show(_ state: State) {
        soon?.cancel()
        soon = nil
        anHour?.invalidate()
        if self.state != state { self.state = state }
        guard state == .upToDate else { return }
        anHour = Timer.scheduledTimer(withTimeInterval: 60 * 60, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.show(.quiet) } }
    }

    /// It may be looking or loading by itself right now, and then this shows how that ends. Or it is still tidying up after the last time.
    private func lookWhenFree() {
        guard let updater else { return }
        guard updater.sessionInProgress else {
            return lookUp { [weak self] in
                // One by itself may have begun meanwhile.
                if updater.sessionInProgress { self?.lookWhenFree() } else { updater.checkForUpdates() }
            }
        }
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            if let self, self.isAnswering { self.lookWhenFree() }
        }
    }

    /// Says that it looks, but only when that takes longer than a second.
    private func look() {
        soon?.cancel()
        soon = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { self?.show(.checking) }
        }
    }
    /// Somebody pressed the button, and sees nothing of the answer yet.
    private var isAnswering: Bool { soon != nil || state == .checking }

    /// What went wrong, in the row's words. Sparkle wraps one error in another.
    private func problem(_ error: any Error) -> State {
        if wasRefused { return .unsafe }
        var next: NSError? = error as NSError
        var all: [NSError] = []
        while let one = next, all.count < 8 { all.append(one); next = one.userInfo[NSUnderlyingErrorKey] as? NSError }
        func isOurs(_ codes: SUError...) -> Bool { all.contains { one in one.domain == SUSparkleErrorDomain && codes.contains { Int($0.rawValue) == one.code } } }
        if isOurs(.runningFromDiskImageError, .runningTranslocated) { return .misplaced }
        if isOurs(.signatureError, .validationError) { return .unsafe }
        let offline = [NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorTimedOut, NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed, NSURLErrorDataNotAllowed, NSURLErrorInternationalRoamingOff]
        return all.contains { $0.domain == NSURLErrorDomain && offline.contains($0.code) } ? .offline : .failed
    }

    private func gaveUp() {
        tooLong?.invalidate()
        // Otherwise the next one would go in at once, as if somebody had pressed for that one.
        if isInstalling { wasAsked = false }
        (begin, stopLoading, install, isInstalling, wasBusy) = (nil, nil, nil, false, true)
    }

    /// Without its helper Sparkle gives up by itself, and the next try begins from the start. Nothing was put in yet. A helper that hangs would also stop the next start of the app.
    private func giveUpPreparing() {
        guard !wasReplaced, let id = Bundle.main.bundleIdentifier else { return }
        NSLog("The update didn't work: preparing it takes too long")
        for part in ["updater", "progress"] {
            let end = Process()
            (end.executableURL, end.arguments) = (URL(filePath: "/bin/launchctl"), ["remove", "\(id)-sparkle-\(part)"])
            do { try end.run() } catch { NSLog("Sparkle's helper can't be ended: %@", error.localizedDescription) }
        }
        guard case .preparing = state else { return }
        brokeOff = true
        show(.failed)
    }

    private func nothingNew(_ error: any Error) {
        takesNext = false
        let info = (error as NSError).userInfo, reason = (info[SPUNoUpdateFoundReasonKey] as? NSNumber)?.int32Value
        let newest = info[SPULatestAppcastItemFoundKey] as? SUAppcastItem
        isNewest = false
        if reason == SPUNoUpdateFoundReason.systemIsTooOld.rawValue, let newest { show(.tooOld(newest.displayVersionString)) } else { isNewest = true; show(.upToDate) }
    }
}

// MARK: What Sparkle asks

extension Updates: SPUUpdaterDelegate {
    /// Also while somebody is connected. What it finds then is loaded afterwards.
    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        if isBlocked { clear() }
        if isBlocked { throw CocoaError(.fileWriteNoPermission) }
        // Sparkle's own look, which didn't ask first whether this Mac still takes part.
        let isTooEarly = updateCheck != .updates && tester.number != nil && !isHeard
        guard isTooEarly else {
            (lastLook, missedLook, foundWhileBusy, loading, hasStarted, heard) = (Date(), false, false, nil, true, nil)
            return planNext()
        }
        missedLook = true
        waitForTheMoment()
        throw CocoaError(.userCancelled)
    }

    /// Nil leaves it to the settings and the app.
    func feedURLString(for updater: SPUUpdater) -> String? { tester.isIn ? Self.early : nil }

    /// A version that not everybody gets yet is marked "first" in the signed list. Only a Mac that asks the early list takes it.
    func allowedChannels(for updater: SPUUpdater) -> Set<String> { isFirst ? ["first"] : [] }

    /// Sparkle looks by itself at the start only when its hour is over. If it isn't, this one does.
    func updater(_ updater: SPUUpdater, willScheduleUpdateCheckAfterDelay delay: TimeInterval) {
        guard !hasStarted else { return }
        hasStarted = true
        Task { self.lookByItself() }
    }

    /// While somebody is connected, nothing is loaded. And one that didn't go in would be loaded again every hour: it waits for a press instead, or for the next day.
    func updater(_ updater: SPUUpdater, shouldProceedWithUpdate item: SUAppcastItem, updateCheck: SPUUpdateCheck) throws {
        guard updateCheck != .updates, isAutomatic || item.isCriticalUpdate else { return }
        let isLeftOut = leftOut.map { $0.build == item.versionString && $0.until > Date() } ?? false
        guard isLeftOut || isBusy() else { return }
        if !isLeftOut {
            foundWhileBusy = true
            waitForTheMoment()
        }
        if !isAnswering { show(.found(item.displayVersionString)) }
        throw CocoaError(.userCancelled)
    }

    /// Also when it loads by itself, of which Sparkle says nothing until it is ready. If that fails, it is still there to press.
    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        (version, isCritical, isNewest) = (item.displayVersionString, item.isCriticalUpdate, false)
        if !isAnswering { show(.found(version)) }
    }

    func updater(_ updater: SPUUpdater, userDidCancelDownload item: SUAppcastItem) { leaveOut(item.versionString) }

    private func leaveOut(_ build: String) { leftOut = (build, Date(timeIntervalSinceNow: 24 * 60 * 60)) }

    /// So that afterwards nothing but the new file is there.
    func updater(_ updater: SPUUpdater, willDownloadUpdate item: SUAppcastItem, with request: NSMutableURLRequest) {
        try? FileManager.default.removeItem(at: UpdateCheck.downloads)
        loading = item.versionString
    }

    /// The last moment for our own check. As soon as Sparkle's helper has the file, it puts it in when the app ends, whatever the reason.
    /// Without the file Sparkle gives up. The app stands still for a few seconds meanwhile, so not while somebody is connected.
    func updater(_ updater: SPUUpdater, willExtractUpdate item: SUAppcastItem) {
        if isBusy() {
            NSLog("The update is checked when nobody is connected")
            wasPutOff = true
            return takeAway()
        }
        let signature = (item.propertiesDictionary["enclosure"] as? [String: Any])?["sparkle:edSignature"] as? String
        guard let refusal = check.refusal(length: item.contentLength, signature: signature, key: Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String) else {
            tooLong?.invalidate()
            tooLong = Timer.scheduledTimer(withTimeInterval: patience, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.giveUpPreparing() } }
            return
        }
        NSLog("The update was refused: %@", refusal)
        wasRefused = true
        takeAway()
    }

    private func takeAway() {
        do { try FileManager.default.removeItem(at: UpdateCheck.downloads) } catch {
            // It must not go on with it, whatever the reason. Also if there was nothing to remove, because then the file is somewhere else.
            NSLog("The update can't be removed: %@", error.localizedDescription)
            exit(1)
        }
    }

    /// One was loaded by itself and checked. When the app is quit first, Sparkle puts it in then.
    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem, immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        tooLong?.invalidate()
        (install, wasAsked, takesNext) = (immediateInstallHandler, false, false)
        show(.ready(item.displayVersionString))
        waitForTheMoment()
        return true
    }

    /// It goes in now. If that wasn't us, the app has to end, and the helper may not see it this time either.
    func updater(_ updater: SPUUpdater, willInstallUpdate item: SUAppcastItem) {
        guard !isInstalling, !isLeaving else { return }
        NSLog("The new version went in by itself, so the app opens again")
        wasReplaced = true
        // Again, should a question on the screen hold it.
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in MainActor.assumeIsolated { NSApp.terminate(nil) } }
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: any Error) { nothingNew(error) }

    /// Also at the end of each look that found nothing. A failure that nobody waited for says nothing: what was found is still there to press.
    func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
        defer { (wasRefused, wasPutOff, loading) = (false, false, nil) }
        gaveUp()
        // A lost connection may be back in an hour, and one that stood still may move again.
        if let loading, !wasPutOff, problem(error) != .offline { leaveOut(loading) }
        if case .ready(let version) = state { show(.found(version)) }
        if wasTold { return wasTold = false }
        if wasPutOff {
            missedLook = true
            return waitForTheMoment()
        }
        // It was us who stopped that look. A press during it gets one of its own.
        if (error as? CocoaError)?.code == .userCancelled { return }
        guard isAnswering, (error as NSError).code != Int(SUError.noUpdateError.rawValue) else { return }
        show(problem(error))
    }
}

/// Everything Sparkle would show in windows of its own.
extension Updates: SPUUserDriver {
    /// It never asks this, because project.yml has the answer.
    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: true, sendSystemProfile: false))
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) { if !isAnswering { look() } }

    func showUpdateFound(with item: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        version = item.displayVersionString
        guard state.stage != .installing else {
            install = { reply(.install) }
            show(.ready(version))
            return waitForTheMoment()
        }
        show(.found(version))
        // One that is loaded but wasn't put in needs an administrator. The system asks for that, so only after a press.
        if takesNext || (isAutomatic || isCritical) && state.stage == .notDownloaded {
            takesNext = false
            return reply(.install)
        }
        begin = reply
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}
    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: any Error) {}

    func showUpdateNotFoundWithError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        nothingNew(error)
        acknowledgement()
    }

    func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        NSLog("The update didn't work: %@", error.localizedDescription)
        gaveUp()
        if wasPutOff {
            show(.found(version))
            (wasAsked, isWaiting) = (true, true)
            waitForTheMoment()
        } else {
            switch state {
            case .downloading, .preparing: brokeOff = true
            default: break
            }
            show(problem(error))
        }
        wasTold = true
        acknowledgement()
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        (stopLoading, expected, received) = (cancellation, 0, 0)
        show(.downloading(version, percent: nil))
    }

    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) { expected = expectedContentLength }

    func showDownloadDidReceiveData(ofLength length: UInt64) {
        received += length
        if expected > 0 { show(.downloading(version, percent: Int(min(100, received * 100 / expected)))) }
    }

    func showDownloadDidStartExtractingUpdate() {
        stopLoading = nil
        show(.preparing(version))
    }

    func showExtractionReceivedProgress(_ progress: Double) {}

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        tooLong?.invalidate()
        install = { reply(.install) }
        show(.ready(version))
        waitForTheMoment()
    }

    func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool, retryTerminatingApplication: @escaping () -> Void) {}
    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) { acknowledgement() }
    func showUpdateInFocus() { wantsHelp = true }

    /// The end of it, whatever it was. What was found is still there, also after "Cancel" and after a no to the system's question.
    func dismissUpdateInstallation() {
        gaveUp()
        switch state {
        case .checking: show(.quiet)
        case .downloading(let version, _), .preparing(let version), .ready(let version): show(.found(version))
        default: soon?.cancel(); soon = nil
        }
    }
}
