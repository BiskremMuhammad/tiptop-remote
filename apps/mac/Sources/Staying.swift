import AppKit
import IOKit.ps
import IOKit.pwr_mgt
import RemoteKit
import ServiceManagement

/// A Mac that restarted can only be opened if Tiptop is running.
enum LoginItem {
    #if DEBUG
    /// The demo only looks switched.
    @MainActor private static var looksOn = false
    #endif
    @MainActor static var isOn: Bool {
        #if DEBUG
        if Demo.folder != nil { return looksOn }
        #endif
        return SMAppService.mainApp.status == .enabled
    }
    @MainActor static func set(_ on: Bool) {
        #if DEBUG
        if Demo.folder != nil { looksOn = on; return }
        #endif
        do { try on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister() }
        catch { log.error("Login item: \(error.localizedDescription, privacy: .public)") }
    }
}

/// A sleeping Mac can't be opened. While hosting on mains power this one stays awake; its screen still turns off.
@MainActor
final class StayAwake {
    static let setting = "staysAwake"
    private var assertion: IOPMAssertionID?
    private var timer: Timer?
    private var wanted = false

    func update(hosting: Bool) {
        wanted = hosting && UserDefaults.standard.bool(forKey: Self.setting)
        timer?.invalidate()
        // The power cable may come and go.
        timer = wanted ? Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.apply() } } : nil
        apply()
    }

    private func apply() {
        let source = IOPSGetProvidingPowerSourceType(IOPSCopyPowerSourcesInfo().takeRetainedValue()).takeUnretainedValue() as String
        let now = wanted && source == kIOPMACPowerKey
        if now, assertion == nil {
            var id: IOPMAssertionID = 0
            if IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleSystemSleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), "Your devices can open this Mac" as CFString, &id) == kIOReturnSuccess { assertion = id }
        } else if !now, let id = assertion {
            IOPMAssertionRelease(id)
            assertion = nil
        }
    }
}

/// Closes an open device when nobody is using it, or when this Mac locks or sleeps, and keeps this screen on until then. Opening it again asks again.
@MainActor
final class IdleClose {
    /// Minutes. 0 is never, and that is how it begins.
    static let setting = "idleMinutes"
    private var awake: IOPMAssertionID?
    private var timer: Timer?
    private var watching: [(NotificationCenter, Any)] = []

    init(close: @escaping @MainActor (OpeningProblem?) -> Void) {
        // Nobody touches anything while they only watch. A screen that goes dark by itself would lock this Mac and close the device, whatever was chosen.
        var id: IOPMAssertionID = 0
        if IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleDisplaySleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), "Viewing another computer" as CFString, &id) == kIOReturnSuccess { awake = id }
        timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { _ in
            MainActor.assumeIsolated {
                let minutes = UserDefaults.standard.integer(forKey: Self.setting)
                // Any key, click or movement on this Mac counts, whichever app it goes to.
                let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
                if minutes > 0, idle > Double(minutes) * 60 { close(.unused) }
            }
        }
        let locked = (DistributedNotificationCenter.default() as NotificationCenter, Notification.Name("com.apple.screenIsLocked"))
        let asleep = (NSWorkspace.shared.notificationCenter, NSWorkspace.screensDidSleepNotification), sleeping = (NSWorkspace.shared.notificationCenter, NSWorkspace.willSleepNotification)
        for (center, name) in [locked, asleep, sleeping] {
            watching.append((center, center.addObserver(forName: name, object: nil, queue: .main) { _ in MainActor.assumeIsolated { close(nil) } }))
        }
    }

    func stop() {
        timer?.invalidate()
        for (center, token) in watching { center.removeObserver(token) }
        watching = []
        if let awake { IOPMAssertionRelease(awake) }
        awake = nil
    }
}
