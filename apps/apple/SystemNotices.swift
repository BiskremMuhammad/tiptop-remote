import RemoteKit
import SwiftUI
import UserNotifications

/// Carries out what `Notices` decides. There is only one kind of notification, and nothing in it is ever read.
@MainActor
final class SystemNotices: NSObject, NoticeSystem {
    private(set) static var current: SystemNotices?
    /// The server gives its notifications this name too, so that one always takes the place of the other.
    private static let name = "request"

    private var notices: Notices?
    private var center: UNUserNotificationCenter { .current() }

    /// Before the app has finished starting, or a tap that started it gets lost.
    static func start(_ account: AccountService) -> Notices {
        let system = SystemNotices(), notices = Notices(account: account, system: system)
        system.notices = notices
        current = system
        system.center.delegate = system
        NotificationCenter.default.addObserver(forName: didBecomeActive, object: nil, queue: .main) { [weak notices] _ in
            Task { @MainActor in await notices?.refresh() }
        }
        notices.start()
        return notices
    }

    /// Never the address in a log.
    func got(_ address: Data?) { notices?.gotAddress(address) }

    // MARK: What there is

    let push: PushService? = {
        #if DEBUG
        // Debug copies have another identifier, and Apple knows only the real one.
        return nil
        #else
        guard Bundle.main.object(forInfoDictionaryKey: "TiptopPush") as? String == "YES" else { return nil }
        #if os(macOS)
        let profile = Bundle.main.bundleURL.appending(path: "Contents/embedded.provisionprofile")
        #else
        let profile = Bundle.main.bundleURL.appending(path: "embedded.mobileprovision")
        #endif
        return PushService(profile: try? Data(contentsOf: profile))
        #endif
    }()

    #if os(macOS)
    let staysRunning = true
    private static let didBecomeActive = NSApplication.didBecomeActiveNotification
    private static let asked = "askedForNotifications"
    var wasAsked: Bool {
        get { UserDefaults.standard.bool(forKey: Self.asked) }
        set { UserDefaults.standard.set(newValue, forKey: Self.asked) }
    }
    var showWindow: (() -> Void)?
    func openWindow() { showWindow?() }
    /// Not when it is closed, minimised, on another desktop or behind the lock of the Mac.
    var isInFront: Bool { NSApp?.isActive == true && NSApp.windows.contains { $0.canBecomeMain && $0.isVisible && !$0.isMiniaturized && $0.occlusionState.contains(.visible) } }
    #else
    let staysRunning = false
    private static let didBecomeActive = UIApplication.didBecomeActiveNotification
    /// The system's question can't be missed, so what the system says is enough.
    var wasAsked = false
    func openWindow() {}
    /// Set by the lock.
    var isUnlocked: () -> Bool = { false }
    var isInFront: Bool { isUnlocked() }
    #endif

    var wasPutOff: Bool {
        get { UserDefaults.standard.bool(forKey: "putOffNotifications") }
        set { UserDefaults.standard.set(newValue, forKey: "putOffNotifications") }
    }

    var rang: [Date] {
        get { UserDefaults.standard.array(forKey: "notifiedByItself") as? [Date] ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "notifiedByItself") }
    }

    // MARK: What to do

    func permission() async -> Notices.Permission {
        switch await center.notificationSettings().authorizationStatus {
        case .notDetermined: .neverAsked
        case .denied: .refused
        default: .allowed
        }
    }

    func ask() async {
        // The app isn't active meanwhile, but nobody left it.
        OwnQuestion.begin()
        defer { OwnQuestion.end() }
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
    }

    func register() {
        #if os(macOS)
        NSApplication.shared.registerForRemoteNotifications()
        #else
        UIApplication.shared.registerForRemoteNotifications()
        #endif
    }

    func unregister() {
        #if os(macOS)
        NSApplication.shared.unregisterForRemoteNotifications()
        #else
        UIApplication.shared.unregisterForRemoteNotifications()
        #endif
    }

    func show() async {
        // Apple may have brought it before the app was started.
        guard await !center.deliveredNotifications().contains(where: { $0.request.identifier == Self.name }) else { return }
        let content = UNMutableNotificationContent()
        content.body = NSString.localizedUserNotificationString(forKey: "SOMETHING_NEEDS_YOU", arguments: nil)
        content.sound = .default
        try? await center.add(UNNotificationRequest(identifier: Self.name, content: content, trigger: nil))
    }

    func clear() { center.removeAllDeliveredNotifications() }

    func openSettings() {
        #if os(macOS)
        let id = Bundle.main.bundleIdentifier ?? ""
        if let page = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)") { NSWorkspace.shared.open(page) }
        #else
        if let page = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(page) }
        #endif
    }

    #if DEBUG
    /// TIPTOP_NOTICES=ask, asklocal, allowed, refused, moment, nothing or offline shows that in the demo, and the system isn't asked. =system asks it at
    /// once and takes real notifications, for `xcrun simctl push`.
    static func demo(_ account: AccountService?) -> Notices? {
        guard let account, let wish = ProcessInfo.processInfo.environment["TIPTOP_NOTICES"] else { return nil }
        if wish == "system" { let notices = start(account); notices.ask(); return notices }
        guard let scene = Notices.Scene(rawValue: wish) else { return nil }
        #if os(macOS)
        return .pretend(scene, account: account, staysRunning: true)
        #else
        return .pretend(scene, account: account, staysRunning: false)
        #endif
    }
    #endif
}

extension SystemNotices: UNUserNotificationCenterDelegate {
    /// Whoever sees the app sees the request itself.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        DispatchQueue.main.async { done(MainActor.assumeIsolated { self.isInFront } ? [] : [.banner, .list, .sound]) }
    }

    /// Whatever it says or carries, a tap only opens the app, and that through its lock.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler done: @escaping () -> Void) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated { self.notices?.tapped() }
            done()
        }
    }
}
