import Foundation
import Observation

/// Which of Apple's two services an address is for. They don't mix.
public enum PushService: Sendable {
    case production, sandbox

    /// From the provisioning profile inside the app. One from TestFlight or the App Store has none.
    public init(profile: Data?) {
        struct Profile: Decodable {
            struct Rights: Decodable {
                var phone, mac: String?
                enum CodingKeys: String, CodingKey { case phone = "aps-environment", mac = "com.apple.developer.aps-environment" }
            }
            var Entitlements: Rights
        }
        // Signed, with the text readable in the middle.
        guard let profile, let start = profile.range(of: Data("<?xml".utf8)), let end = profile.range(of: Data("</plist>".utf8), in: start.lowerBound..<profile.endIndex),
              let rights = try? PropertyListDecoder().decode(Profile.self, from: profile[start.lowerBound..<end.upperBound]).Entitlements else { self = .production; return }
        self = (rights.mac ?? rights.phone) == "development" ? .sandbox : .production
    }
}

/// What notifications need to know of the account.
@MainActor public protocol NoticeAccount: AnyObject {
    var isActive: Bool { get }
    var isConnected: Bool { get }
    /// Another number once this device has left the account, also when it comes back to the same one.
    var stay: Int { get }
    /// Of the new device that asks.
    var requestID: String? { get }
    /// When the last look began that showed whether a device asks.
    var lastLooked: Date? { get }
    func lookAgain()
    /// Both say whether this server can notify at all.
    func setPush(_ address: Data, _ service: PushService) async throws -> Bool
    func unsetPush() async throws -> Bool
}

/// The system's side.
@MainActor public protocol NoticeSystem: AnyObject {
    /// Nil when this copy was built without the right to get notifications from Apple.
    var push: PushService? { get }
    /// A Mac: the app runs on with its window closed and can notify by itself. The system's question is only a small notification there, and can be missed.
    var staysRunning: Bool { get }
    /// The person can see a card now: the app is active, unlocked, and its window is there.
    var isInFront: Bool { get }
    var wasAsked: Bool { get set }
    /// "Not now" on the card. The system wasn't asked then, so it still can be.
    var wasPutOff: Bool { get set }
    /// When it notified by itself.
    var rang: [Date] { get set }
    func permission() async -> Notices.Permission
    /// Shows the system's question.
    func ask() async
    /// The answer comes to `gotAddress`.
    func register()
    /// Apple brings nothing any more, whatever anybody still sends.
    func unregister()
    func show() async
    func clear()
    func openSettings()
    /// Only after a click on the notification.
    func openWindow()
}

/// "A new device wants to join your account. Is it yours?", when one asks to be added. It never says more, and nothing is read from it: a tap opens the app, and what
/// waits is asked from the account. See `packages/protocol/ACCOUNT.md`.
@MainActor @Observable
public final class Notices {
    public enum Permission: Sendable { case neverAsked, refused, allowed }
    /// After a tap, when there is no request to show.
    public enum Card: Sendable { case moment, nothing, offline }
    private enum Word: Equatable { case address(Data), noAddress }

    /// Nil until the system said it.
    public private(set) var permission: Permission?
    public private(set) var card: Card?
    private var wasAsked: Bool
    private var wasPutOff: Bool
    /// Nil until it is known.
    private var serverCan: Bool?
    /// What the server knows of this device since the app started.
    private var told: (word: Word, stay: Int)?
    /// What Apple said. It is kept nowhere: Apple may give another one at every start.
    @ObservationIgnored private var address: Word?
    @ObservationIgnored private var isRegistering = false
    /// Also from an earlier run.
    @ObservationIgnored private var mayBeRegistered = true
    @ObservationIgnored private var telling: Task<Void, Never>?
    @ObservationIgnored private var tap: Task<Void, Never>?
    @ObservationIgnored private var seen: String?
    @ObservationIgnored private let account: any NoticeAccount
    @ObservationIgnored private let system: any NoticeSystem
    @ObservationIgnored var times = Times()
    /// In seconds. Tests wait for less.
    struct Times { var momentAfter = 0.5, offlineAfter = 10.0, tellAgainAfter = 60.0, waitsForApple = 5.0, tick = 0.1 }

    public init(account: any NoticeAccount, system: any NoticeSystem) {
        self.account = account; self.system = system
        wasAsked = system.wasAsked; wasPutOff = system.wasPutOff
    }

    public func start() {
        watch()
        Task { await refresh() }
    }

    // MARK: What the person sees

    /// There is something to turn on: notifications can really come.
    public var isOffered: Bool { account.isActive && (system.staysRunning || system.push != nil && serverCan != false) }
    /// Also while the app is closed.
    public var comeWhenClosed: Bool { system.push != nil && serverCan == true }
    /// The card that offers it, once. It waits until it can say what is true.
    public var offersNow: Bool { isOffered && permission == .neverAsked && !wasAsked && !wasPutOff && (system.push == nil || serverCan != nil) }

    /// "Not now" on the card. It doesn't come back, and the system isn't asked. The button in Settings still does that.
    public func putOff() {
        wasPutOff = true
        system.wasPutOff = true
    }

    /// "Turn on" on the card.
    public func ask() {
        wasAsked = true
        system.wasAsked = true
        Task {
            await system.ask()
            await refresh()
        }
    }

    /// The button in Settings.
    public func change() {
        // On a Mac the question may still be there unanswered, and asking again shows nothing.
        if permission == .neverAsked, !(system.staysRunning && wasAsked) { ask() } else { system.openSettings() }
    }

    /// Whenever the app comes to the front, because the person may have been in the system's settings.
    public func refresh() async {
        await readPermission()
        // Apple didn't answer the last time.
        if address == .noAddress { address = nil }
        if system.isInFront { system.clear() }
        update()
    }

    /// While the page with the row is open.
    public func readPermission() async {
        let now = await system.permission()
        guard permission != now else { return }
        permission = now
        update()
    }

    // MARK: The account

    private func watch() {
        withObservationTracking { _ = (account.isActive, account.isConnected, account.requestID, account.lastLooked) } onChange: { [weak self] in
            Task { @MainActor in
                self?.watch()
                self?.update()
            }
        }
    }

    private func update() {
        if !account.isActive {
            told = nil; serverCan = nil; address = nil; isRegistering = false
            endTap()
            if mayBeRegistered, system.push != nil { mayBeRegistered = false; system.unregister() }
        }
        if account.isActive, permission == .allowed, system.push != nil, address == nil, !isRegistering { isRegistering = true; mayBeRegistered = true; system.register() }
        tell()
        let now = account.requestID
        if now == nil, account.lastLooked != nil || seen != nil { system.clear() }
        guard now != seen else { return }
        seen = now
        guard let now else { return }
        endTap()
        if system.staysRunning, !system.isInFront { Task { await ring(for: now) } }
    }

    // MARK: The address at Apple

    /// Nil when Apple gave none.
    public func gotAddress(_ now: Data?) {
        // Too late: this device has left the account, and asks again on the next one.
        guard account.isActive else { return }
        isRegistering = false
        address = now.map(Word.address) ?? .noAddress
        update()
    }

    /// Nil as long as there is nothing to say.
    private var toTell: Word? {
        guard account.isActive, system.push != nil, let permission else { return nil }
        return permission == .allowed ? address : .noAddress
    }

    /// Only what the server of this stay on the account knows: it forgets a device that leaves.
    private var known: Word? { told?.stay == account.stay ? told?.word : nil }

    private func tell() {
        guard telling == nil, account.isConnected, let first = toTell, first != known else { return }
        telling = Task {
            defer { telling = nil }
            while account.isConnected, let word = toTell, word != known, let service = system.push {
                let stay = account.stay
                do {
                    switch word {
                    case .address(let address):
                        let can = try await account.setPush(address, service)
                        guard stay == account.stay else { continue }
                        serverCan = can
                    case .noAddress:
                        // A server without Apple's key says yes to this too, so it doesn't undo a no.
                        let can = try await account.unsetPush()
                        guard stay == account.stay else { continue }
                        if !can || serverCan == nil { serverCan = can }
                    }
                    told = (word, stay)
                } catch {
                    // The no was for the account before this one.
                    guard stay == account.stay else { continue }
                    try? await Task.sleep(for: .seconds(times.tellAgainAfter))
                }
            }
        }
    }

    // MARK: A Mac notifies by itself

    /// The system shows what Apple brings, also while the app runs.
    private var appleRings: Bool { if case .address = known { serverCan == true } else { false } }
    private var isUndecided: Bool { permission == nil || permission == .allowed && system.push != nil && (known == nil || known != toTell) }

    private func ring(for request: String) async {
        var left = times.waitsForApple
        while isUndecided, left > 0 { try? await Task.sleep(for: .seconds(times.tick)); left -= times.tick }
        guard account.requestID == request, permission == .allowed, !appleRings, !system.isInFront else { return }
        var limit = NoticeLimit(rang: system.rang)
        guard limit.allows(.now) else { return }
        system.rang = limit.rang
        await system.show()
    }

    // MARK: After a tap

    /// All that is known from the notification is that somebody tapped it.
    public func tapped() {
        system.openWindow()
        endTap()
        guard account.isActive else { return }
        let since = Date.now
        tap = Task {
            // Behind the lock nobody waits for a card.
            var waited = 0.0, nextLook = 0.0
            account.lookAgain()
            while !Task.isCancelled {
                if system.isInFront {
                    if let looked = account.lastLooked, looked >= since {
                        // One from before the tap may have been answered meanwhile.
                        if account.requestID == nil { card = .nothing }
                        return
                    }
                    let isShown = account.requestID != nil
                    if waited >= times.offlineAfter { if !isShown { card = .offline }; return }
                    if waited >= times.momentAfter, !isShown, card == nil { card = .moment }
                    if waited >= nextLook { nextLook += 2; account.lookAgain() }
                    waited += times.tick
                }
                try? await Task.sleep(for: .seconds(times.tick))
            }
        }
    }

    /// "OK" or "Cancel", or a request that takes the place of the card.
    public func endTap() {
        tap?.cancel()
        tap = nil
        if card != nil { card = nil }
    }
}

/// How often a Mac may notify by itself. Somebody with only the sign-in could ask again and again. The same numbers as the server's for an account.
struct NoticeLimit {
    /// Kept by the app, or a restart would set it back.
    var rang: [Date] = []
    mutating func allows(_ now: Date) -> Bool {
        // One from the future is from a clock that was wrong.
        rang.removeAll { !(0..<24 * 3600).contains(now.timeIntervalSince($0)) }
        guard rang.count < 5, rang.last.map({ now.timeIntervalSince($0) >= 120 }) ?? true else { return false }
        rang.append(now)
        return true
    }
}

#if DEBUG
/// For the apps' demo modes. It never reaches the system.
public extension Notices {
    enum Scene: String { case ask, asklocal, allowed, refused, moment, nothing, offline }

    private final class PretendSystem: NoticeSystem {
        let push: PushService?, staysRunning: Bool, isInFront = true
        var wasAsked = false, wasPutOff = false, rang: [Date] = [], answer: Permission
        init(push: PushService?, staysRunning: Bool, answer: Permission) { self.push = push; self.staysRunning = staysRunning; self.answer = answer }
        func permission() async -> Permission { answer }
        func ask() async { answer = .allowed }
        func register() {}
        func unregister() {}
        func show() async {}
        func clear() {}
        func openSettings() {}
        func openWindow() {}
    }

    static func pretend(_ scene: Scene, account: any NoticeAccount, staysRunning: Bool) -> Notices {
        let permission: Permission = switch scene { case .ask, .asklocal: .neverAsked; case .refused: .refused; default: .allowed }
        let notices = Notices(account: account, system: PretendSystem(push: scene == .asklocal ? nil : .production, staysRunning: staysRunning, answer: permission))
        notices.permission = permission
        notices.serverCan = true
        notices.card = switch scene { case .moment: .moment; case .nothing: .nothing; case .offline: .offline; default: nil }
        return notices
    }
}
#endif
