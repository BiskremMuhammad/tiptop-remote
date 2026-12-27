import AppKit
import Observation
import Sparkle

/// Brings new versions by itself. Sparkle fetches and checks them: what it insists on is in project.yml. Here is only when one may go in,
/// because putting it in quits the app for a few seconds, and that must never cut anybody off.
@MainActor @Observable
final class Updates: NSObject, SPUUpdaterDelegate {
    /// Set as soon as there is one, so that quitting can ask it.
    private(set) static var current: Updates?
    /// A new version is here and checked, and waits for its moment.
    var isReady: Bool { install != nil }

    /// Somebody is using a computer through this app, or is in the middle of something.
    @ObservationIgnored private let isBusy: () -> Bool
    /// Nobody is at this Mac, so nobody sees the app go and come back.
    @ObservationIgnored private let isAway: () -> Bool
    @ObservationIgnored private let wait: TimeInterval
    @ObservationIgnored private var controller: SPUStandardUpdaterController!
    /// Puts in the update that is ready, and starts the new version.
    private var install: (() -> Void)?
    @ObservationIgnored private var wasAsked = false
    @ObservationIgnored private var isInstalling = false
    @ObservationIgnored private var missedLook = false
    @ObservationIgnored private var timer: Timer?

    /// Nil in a copy that wasn't made for people: it has no update key, and nothing may replace it.
    init?(wait: TimeInterval = 30, isBusy: @escaping () -> Bool, isAway: @escaping () -> Bool = Updates.nobodyIsHere) {
        guard let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String, !key.isEmpty,
              let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String, !feed.isEmpty else { return nil }
        (self.wait, self.isBusy, self.isAway) = (wait, isBusy, isAway)
        super.init()
        controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
        do { try controller.updater.start() } catch { NSLog("Updates can't start: %@", error.localizedDescription); return nil }
        Self.current = self
    }

    nonisolated static func nobodyIsHere() -> Bool {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!) > 10 * 60
    }

    /// The button in Settings: looks for a new version, or puts in the one that is ready.
    func go() {
        guard isReady else { return controller.checkForUpdates(nil) }
        wasAsked = true
        tryNow()
    }

    /// Between "put it in" and the end of the app somebody may have come in. Then it waits again.
    var mayQuit: Bool {
        guard isInstalling, isBusy() else { return true }
        isInstalling = false
        waitForTheMoment()
        return false
    }

    private func waitForTheMoment() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: wait, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tryNow() } }
    }

    private func tryNow() {
        guard !isBusy() else { return }
        // Somebody who pressed "Install" is waiting for it.
        if install != nil, !wasAsked, !isAway() { return }
        timer?.invalidate()
        timer = nil
        if let install {
            isInstalling = true
            install()
        } else if missedLook {
            missedLook = false
            controller.updater.checkForUpdatesInBackground()
        }
    }

    // MARK: What Sparkle asks

    /// It doesn't look by itself, and shows nothing, while somebody is busy. It does so afterwards.
    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        guard updateCheck != .updates, isBusy() else { return }
        missedLook = true
        waitForTheMoment()
        throw CocoaError(.userCancelled)
    }

    /// One was fetched and checked. When the app is quit first, Sparkle puts it in then.
    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem, immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        (install, wasAsked) = (immediateInstallHandler, false)
        waitForTheMoment()
        return true
    }

    /// Somebody pressed "Install and Relaunch".
    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem, untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        guard isBusy() else { isInstalling = true; return false }
        (install, wasAsked) = (installHandler, true)
        waitForTheMoment()
        return true
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) { (install, isInstalling) = (nil, false) }
}
