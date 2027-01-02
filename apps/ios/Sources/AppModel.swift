import Observation
import RemoteKit
import UIKit

@MainActor @Observable
final class AppModel {
    let viewer: ViewerService
    let pin: PINStore
    /// Nil when this copy was built without a server.
    let account: AccountService?
    let firstStart: FirstStartMemory
    /// Nil without a server that could take one.
    let report: WeeklyReport?
    /// Nil without an account server.
    private(set) var notices: Notices?
    @ObservationIgnored private var isAway = false
    #if DEBUG
    /// A test doesn't wait so long.
    @ObservationIgnored private var behind = BehindLock(longest: ProcessInfo.processInfo.environment["TIPTOP_STAYS"].flatMap(Int.init).map { .seconds($0) } ?? BehindLock.longest)
    #else
    @ObservationIgnored private var behind = BehindLock()
    #endif
    @ObservationIgnored private var watch: Task<Void, Never>?
    @ObservationIgnored private var background = UIBackgroundTaskIdentifier.invalid

    init() throws {
        UserDefaults.standard.register(defaults: [ClipboardSync.setting: true, IdleClose.setting: 0])
        FileTransfers.removeLeftovers(in: Inbox.folder)
        PhotoCopy.removeLeftovers()
        #if DEBUG
        if let demo = try Demo.ifAsked() {
            (viewer, pin, account, firstStart) = (demo.viewer, demo.pin, demo.account, FirstStartMemory(demo: FirstStartMemory.scene))
            notices = SystemNotices.demo(demo.account)
            report = Demo.report
            viewer.report = report
            return
        }
        #endif
        var folder = URL.applicationSupportDirectory.appending(path: "Tiptop")
        #if DEBUG
        if let copy = SoftCopy.ifAsked { folder = copy }
        #endif
        // The keys only work in this one chip. Restored from a backup onto another phone they would be useless, and in the way.
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)

        // No other app can read this folder. In the keychain the keys would even outlive the app when it is deleted.
        let keys = KeyFolder(folder)
        #if DEBUG && targetEnvironment(simulator)
        let chip = SoftwareChip()
        #else
        let chip = try SecureEnclaveChip()
        #endif
        #if DEBUG
        let own = try SoftCopy.keys(viewer: "viewer.key", device: "device.key") ?? DeviceKeys(viewer: "viewer.key", device: "device.key", in: keys, chip: chip)
        #else
        let own = try DeviceKeys(viewer: "viewer.key", device: "device.key", in: keys, chip: chip)
        #endif
        let name = UIDevice.current.name
        let sealingKey = try EnclaveSealer.key("storage.key", in: keys, chip: chip), hosts = try PeerStore(file: folder.appending(path: "hosts.json"))
        pin = try PINStore(file: folder.appending(path: "pin"), sealingKey: sealingKey)
        // It asks for wallpapers only while `LockKeeper` says that the app is in front and open.
        viewer = ViewerService(key: own.viewer, deviceKey: own.device, name: name, hosts: hosts, pin: pin,
                               wallpapers: WallpaperStore(folder: folder.appending(path: "Wallpapers"), sealingKey: sealingKey, hosts: hosts))
        account = try AccountSetup.server.flatMap {
            try AccountService(server: $0, lists: PlainLists(folder), viewerKey: own.viewer, deviceKey: own.device, name: name, platform: .ios, look: nil)
        }
        firstStart = FirstStartMemory()
        report = AccountSetup.server.flatMap(ReportSender.init).map { sender in
            #if DEBUG
            let send: (@Sendable (Data) async -> Void)? = nil
            #else
            let send: (@Sendable (Data) async -> Void)? = { await sender.send($0) }
            #endif
            // The App Store updates the app, and doesn't tell it whether there is a newer one.
            return WeeklyReport(folder: folder.appending(path: "WeeklyReport"), kind: .ios, tells: WeeklyNote.Use.allCases, version: { .unknown }, send: send)
        }
        viewer.report = report
        // Until the app is in front. iOS may start it in the background.
        report?.pause()
        if let account { join(account, own) }
        search()
    }

    /// Goes on behind the lock. But the first time ever iOS asks whether Tiptop may look around in this network, and that waits until it is unlocked.
    private func search() { if UserDefaults.standard.bool(forKey: Self.hasSearched) { viewer.browse() } }
    private static let hasSearched = "hasSearched"
    func unlocked() {
        Task { await notices?.refresh() }
        #if DEBUG
        if Demo.isOn { return }
        #endif
        guard !UserDefaults.standard.bool(forKey: Self.hasSearched) else { return }
        UserDefaults.standard.set(true, forKey: Self.hasSearched)
        viewer.browse()
    }

    /// The account says which devices are the owner's. Opening one still asks, every time. Nothing can open this one.
    private func join(_ account: AccountService, _ keys: DeviceKeys) {
        viewer.account = account
        account.makeNewKeys = { [viewer] in try keys.renew { try viewer.forgetAll() } }
        account.hasPairings = { [viewer] in viewer.knowsAnybody }
        account.trust = { [viewer] records in viewer.trust(records) }
        watch(account)
        notices = SystemNotices.start(account)
        account.start()
    }

    private func watch(_ account: AccountService) {
        withObservationTracking { _ = account.devices } onChange: { [weak self] in
            Task { @MainActor in
                self?.viewer.accountChanged()
                self?.watch(account)
            }
        }
    }

    // MARK: Leaving, and coming back

    /// An opening ends. An open computer stays connected behind the lock for a moment, see `BehindLock`. `mayStay`: a lock lies over the app.
    func wentAway(mayStay: Bool) {
        isAway = true
        report?.pause()
        viewer.isInUse = false
        viewer.cancel()
        account?.pause()
        let before = background
        background = UIApplication.shared.beginBackgroundTask(withName: "Close the computer") { [weak self] in
            // iOS wants to stop the app now.
            self?.close()
            self?.endBackground()
        }
        if before != .invalid { UIApplication.shared.endBackgroundTask(before) }
        let isOpen = mayStay && background != .invalid && viewer.session?.hasPicture == true
        guard behind.leave(isOpen: isOpen, phoneIsLocked: Self.phoneIsLocked), let session = viewer.session else { return close() }
        session.goBehindLock()
        watch?.cancel()
        watch = Task { [weak self] in
            while let rest = self?.restBehindLock {
                try? await Task.sleep(for: min(rest, .seconds(1)))
                guard !Task.isCancelled else { return }
            }
            self?.close()
        }
    }

    /// Nil when it has to close now.
    private var restBehindLock: Duration? {
        guard viewer.session != nil, behind.isWaiting, !behind.isOver(), !Self.phoneIsLocked else { return nil }
        return behind.rest()
    }
    /// iOS says it some seconds after the phone was locked, and there is no sooner sign.
    private static var phoneIsLocked: Bool { !UIApplication.shared.isProtectedDataAvailable }

    private func close() {
        watch?.cancel(); watch = nil
        behind.end()
        viewer.closeAll()
        // A moment longer, so the other computer hears it now. A suspended app would leave it waiting.
        let task = background
        Task { try? await Task.sleep(for: .seconds(2)); if task == background { endBackground() } }
    }
    private func endBackground() {
        guard background != .invalid else { return }
        UIApplication.shared.endBackgroundTask(background)
        background = .invalid
    }

    /// The right answer is there, and the lock is about to open. What mustn't come back is closed first.
    func willUnlock(with key: BehindLock.Key) {
        guard behind.isWaiting else { return }
        guard behind.unlock(with: key) else { return close() }
        watch?.cancel(); watch = nil
    }
    /// The lock has just opened.
    func didUnlock() { viewer.session?.comeBack() }

    func cameBack() {
        report?.resume()
        guard isAway else { return }
        isAway = false
        // The app may have stood still since long ago.
        if behind.isWaiting, restBehindLock == nil { close() }
        endBackground()
        #if DEBUG
        if Demo.isOn { return }
        #endif
        search()
        account?.resume()
    }
}
