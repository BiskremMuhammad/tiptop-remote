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

    /// Set as soon as there is one, so that quitting can ask it.
    private(set) static var current: Updates?
    private(set) var state = State.quiet
    /// Somebody pressed the button while somebody was connected. It happens afterwards.
    private(set) var isWaiting = false
    /// Load new versions, and put them in while nobody is here. It looks for them once a day either way.
    var isAutomatic = true {
        didSet {
            guard isAutomatic != oldValue else { return }
            updater?.automaticallyDownloadsUpdates = isAutomatic
            if isAutomatic, begin != nil { press() }
        }
    }
    /// The way to Help, from a menu.
    var wantsHelp = false
    /// Something is there to press, and nobody is connected. So the dot shows.
    var isOffered: Bool {
        switch state {
        case .found, .ready: !isBusy()
        default: false
        }
    }

    /// Somebody is using a computer through this app, or is in the middle of something.
    @ObservationIgnored private let isBusy: () -> Bool
    /// Nobody is at this Mac, so nobody sees the app go and come back.
    @ObservationIgnored private let isAway: () -> Bool
    @ObservationIgnored private let wait: TimeInterval
    @ObservationIgnored private let check: UpdateCheck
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
    @ObservationIgnored private var missedLook = false
    /// The row already says what went wrong, and Sparkle ends that look only afterwards.
    @ObservationIgnored private var wasTold = false
    /// Our own check said no to what was loaded, so whatever Sparkle says about it afterwards, that is the reason.
    @ObservationIgnored private var wasRefused = false
    /// Somebody was connected when it had loaded. It is loaded and checked again afterwards.
    @ObservationIgnored private var wasPutOff = false
    /// Something from an earlier update is still there and can't be removed. Until it is gone, no new one is loaded.
    @ObservationIgnored private var isBlocked = false
    @ObservationIgnored private var version = ""
    @ObservationIgnored private var expected: UInt64 = 0
    @ObservationIgnored private var received: UInt64 = 0
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var soon: Task<Void, Never>?
    @ObservationIgnored private var aDay: Timer?

    /// Nil in a copy that wasn't made for people: it has no update key, and nothing may replace it.
    init?(wait: TimeInterval = 30, check: UpdateCheck = .ours, isBusy: @escaping () -> Bool, isAway: @escaping () -> Bool = Updates.nobodyIsHere) {
        guard let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String, !key.isEmpty,
              let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String, !feed.isEmpty else { return nil }
        (self.wait, self.check, self.isBusy, self.isAway) = (wait, check, isBusy, isAway)
        super.init()
        let updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: self, delegate: self)
        // Our website and GitHub see the internet address, because there is no other way, and nothing else: not which version this is, nor the
        // languages of this Mac, which the system would add. The privacy page says so.
        updater.userAgentString = "Tiptop"
        updater.httpHeaders = ["Accept-Language": "en"]
        isAutomatic = updater.automaticallyDownloadsUpdates
        self.updater = updater
        // Now, because nothing that was loaded is still needed.
        clear()
        do { try updater.start() } catch { NSLog("Updates can't start: %@", error.localizedDescription); return nil }
        Self.current = self
    }

    #if DEBUG
    /// For looking at a state: nothing is fetched, and no button does anything.
    init(showing state: State, isWaiting: Bool = false, isBusy: @escaping () -> Bool = { false }) {
        (self.wait, self.check, self.isBusy, self.isAway) = (0, .ours, isBusy, { false })
        super.init()
        (self.state, self.isWaiting) = (state, isWaiting)
    }
    #endif

    nonisolated static func nobodyIsHere() -> Bool {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!) > 10 * 60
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
        guard isInstalling, isBusy() else { return true }
        isInstalling = false
        isWaiting = wasAsked
        waitForTheMoment()
        return false
    }

    private func clear() {
        isBlocked = false
        do { try FileManager.default.removeItem(at: UpdateCheck.downloads) } catch CocoaError.fileNoSuchFile {} catch {
            NSLog("An earlier update is still there, so no new one is loaded: %@", error.localizedDescription)
            isBlocked = true
        }
    }

    private func waitForTheMoment() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: wait, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tryNow() } }
    }

    private func tryNow() {
        guard !isBusy() else { isWaiting = wasAsked; return waitForTheMoment() }
        // Somebody who pressed the button is waiting for it.
        if install != nil, !wasAsked, !(isAutomatic && isAway()) { return }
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
        } else if missedLook {
            // It may still be tidying up after the last time.
            guard updater?.sessionInProgress == false else { return waitForTheMoment() }
            missedLook = false
            updater?.checkForUpdatesInBackground()
        }
    }

    private func show(_ state: State) {
        soon?.cancel()
        soon = nil
        aDay?.invalidate()
        if self.state != state { self.state = state }
        guard state == .upToDate else { return }
        aDay = Timer.scheduledTimer(withTimeInterval: 24 * 60 * 60, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.show(.quiet) } }
    }

    /// It may be looking or loading by itself right now, and then this shows how that ends. Or it is still tidying up after the last time.
    private func lookWhenFree() {
        guard let updater else { return }
        guard updater.sessionInProgress else { return updater.checkForUpdates() }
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
        let offline = [NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed, NSURLErrorDataNotAllowed, NSURLErrorInternationalRoamingOff]
        return all.contains { $0.domain == NSURLErrorDomain && offline.contains($0.code) } ? .offline : .failed
    }

    private func gaveUp() {
        // Otherwise the next one would go in at once, as if somebody had pressed for that one.
        if isInstalling { wasAsked = false }
        (begin, stopLoading, install, isInstalling) = (nil, nil, nil, false)
    }

    private func nothingNew(_ error: any Error) {
        takesNext = false
        let info = (error as NSError).userInfo, reason = (info[SPUNoUpdateFoundReasonKey] as? NSNumber)?.int32Value
        let newest = info[SPULatestAppcastItemFoundKey] as? SUAppcastItem
        if reason == SPUNoUpdateFoundReason.systemIsTooOld.rawValue, let newest { show(.tooOld(newest.displayVersionString)) } else { show(.upToDate) }
    }
}

// MARK: What Sparkle asks

extension Updates: SPUUpdaterDelegate {
    /// It doesn't look by itself while somebody is busy. It does so afterwards.
    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        if isBlocked { clear() }
        if isBlocked { throw CocoaError(.fileWriteNoPermission) }
        guard updateCheck != .updates, isBusy() else { return }
        missedLook = true
        waitForTheMoment()
        throw CocoaError(.userCancelled)
    }

    /// So that afterwards nothing but the new file is there.
    func updater(_ updater: SPUUpdater, willDownloadUpdate item: SUAppcastItem, with request: NSMutableURLRequest) {
        try? FileManager.default.removeItem(at: UpdateCheck.downloads)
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
        guard let refusal = check.refusal(length: item.contentLength, signature: signature, key: Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String) else { return }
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
        (install, wasAsked) = (immediateInstallHandler, false)
        show(.ready(item.displayVersionString))
        waitForTheMoment()
        return true
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: any Error) { nothingNew(error) }

    /// Also at the end of each look that found nothing. A failure that nobody waited for shows nothing: it looks again the next day.
    func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
        defer { (wasRefused, wasPutOff) = (false, false) }
        gaveUp()
        if case .ready(let version) = state { show(.found(version)) }
        if wasTold { return wasTold = false }
        if wasPutOff {
            missedLook = true
            return waitForTheMoment()
        }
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
        if takesNext || isAutomatic && state.stage == .notDownloaded {
            takesNext = false
            return reply(.install)
        }
        begin = reply
        // As long as this waits, Sparkle doesn't look again. After a day there may be a newer one.
        aDay = Timer.scheduledTimer(withTimeInterval: 24 * 60 * 60, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let begin = self.begin else { return }
                self.begin = nil
                begin(.dismiss)
            }
        }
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
