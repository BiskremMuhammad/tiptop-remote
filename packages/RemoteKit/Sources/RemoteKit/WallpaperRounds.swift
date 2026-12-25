import Foundation

/// What the person chose on this device: wallpapers at all, and for each computer. On until somebody turns it off.
public struct WallpaperSettings: @unchecked Sendable {
    private let defaults: UserDefaults
    public init(_ defaults: UserDefaults = .standard) { self.defaults = defaults }

    private static let all = "wallpapers"
    private static func key(_ id: String) -> String { "wallpaper." + id }

    public var isOn: Bool { defaults.object(forKey: Self.all) as? Bool ?? true }
    public func isOn(for id: String) -> Bool { defaults.object(forKey: Self.key(id)) as? Bool ?? true }
    /// Both have to be on.
    func isWanted(_ id: String) -> Bool { isOn && isOn(for: id) }

    func set(_ on: Bool) { defaults.set(on, forKey: Self.all) }
    func set(_ on: Bool, for id: String) { defaults.set(on, forKey: Self.key(id)) }
    func forget(_ id: String) { defaults.removeObject(forKey: Self.key(id)) }
}

/// Fetches the wallpapers of the computers on the list, one after the other, and only while nothing else is going on.
/// See "When a device asks" in PROTOCOL.md. When each one is due is up to `WallpaperStore`.
@MainActor public final class WallpaperRounds {
    public let settings: WallpaperSettings
    /// Whoever opens a computer passes it to `ViewerAuthenticator`.
    public let store: WallpaperStore
    /// Whether the pictures of the devices have black screens to put wallpapers on. Without them nobody is asked.
    public let canShow: Bool
    private let hosts: PeerStore, visitor: WallpaperVisitor
    private let reach: @MainActor (String) async throws -> any ByteStream
    private let changed: @MainActor () -> Void
    private let pause: Duration

    /// Which round is the current one. One that was ended stops as soon as it notices.
    private var round = 0
    private var going: Task<Void, Never>?
    private var visiting: String?
    private var clock: Task<Void, Never>?

    /// `reach` connects to a computer by its id. `changed` is called when a picture came or went.
    public init(store: WallpaperStore, hosts: PeerStore, visitor: WallpaperVisitor, canShow: Bool = true, pause: Duration = .seconds(60),
                reach: @escaping @MainActor (String) async throws -> any ByteStream, changed: @escaping @MainActor () -> Void) {
        self.store = store; self.hosts = hosts; self.visitor = visitor; self.canShow = canShow; self.pause = pause; self.reach = reach; self.changed = changed
        settings = store.settings
    }

    /// The app is in front, and where it has a lock, it is open.
    public var isInUse = false { didSet { if isInUse != oldValue { mayGo ? look() : stop() } } }
    /// This device opens a computer, or has one open. A visit ends before that begins.
    public var isBusy = false { didSet { if isBusy != oldValue { mayGo ? look() : stop() } } }
    /// Ids of the computers that can be reached now.
    public var reachable: [String] = [] { didSet { if reachable != oldValue { look() } } }

    public func wallpaper(of id: String) -> WallpaperStore.Kept? { store.wallpaper(of: id) }

    public func setOn(_ on: Bool) { settings.set(on); settingsChanged() }
    public func setOn(_ on: Bool, for id: String) { settings.set(on, for: id); settingsChanged() }
    private func settingsChanged() { drop { !settings.isWanted($0) } }

    /// A computer came or went. Call it after every change of the list.
    public func listChanged() { drop { id in !hosts.all.contains { $0.id == id } } }

    /// The person removed it. If it comes back, it starts with everything on. While it is still on the list, nothing is forgotten.
    public func forget(_ id: String) {
        if !hosts.all.contains(where: { $0.id == id }) { settings.forget(id) }
        listChanged()
    }

    /// While it was being opened, the computer said that it doesn't know this device.
    public func isUnknown(at id: String) { if store.take(.unknownHere, from: id) { changed() } }

    /// This device signed out or was removed from the account.
    public func signedOut() { stop(); store.removeAll(); changed(); look() }

    private func drop(_ isOver: (String) -> Bool) {
        if let visiting, isOver(visiting) { stop() }
        store.removeUnwanted()
        changed()
        look()
    }

    private var mayGo: Bool { canShow && isInUse && !isBusy }

    /// At once: the connection is closed before this returns, or as soon as there is one.
    private func stop() {
        round += 1
        going?.cancel(); clock?.cancel()
        (going, clock, visiting) = (nil, nil, nil)
    }

    private func look() {
        guard mayGo, settings.isOn else { return }
        if clock == nil {
            clock = Task { [weak self, pause] in
                while !Task.isCancelled { try? await Task.sleep(for: pause); if !Task.isCancelled { self?.look() } }
            }
        }
        guard going == nil else { return }
        let mine = round
        going = Task { [weak self] in
            await self?.go(mine)
            if let self, self.round == mine { self.going = nil }
        }
    }

    private func go(_ mine: Int) async {
        // Reading, checking and saving happens elsewhere, so that it never holds up the screen.
        let store = store
        while true {
            let ids = reachable
            guard let id = await Task.detached(operation: { store.next(of: ids) }).value, round == mine, let host = hosts.all.first(where: { $0.id == id }) else { return }
            visiting = id
            let have = await Task.detached { store.isAsking(id); return store.fingerprint(of: id) }.value
            guard round == mine else { return }
            let news = try? await visit(host, have)
            // It may have said which system it runs, even if there is no news about the wallpaper. If there is, both are told at once:
            // our own picture must not light up on a Mac just before its real one comes.
            let saidSystem = hosts.peer(withKey: host.key).map { $0.system != host.system } ?? false
            guard round == mine else { if saidSystem { changed() }; return }
            visiting = nil
            // Couldn't be reached, or broke off. Its turn comes again later.
            guard let news else { if saidSystem { changed() }; continue }
            if await Task.detached(operation: { store.take(news, from: id) }).value || saidSystem { changed() }
            guard round == mine else { return }
        }
    }

    private func visit(_ host: Peer, _ have: Data?) async throws -> WallpaperNews {
        let stream = try await reach(host.id)
        guard !Task.isCancelled else { stream.close(); throw CancellationError() }
        return try await visitor.visit(stream, host: host, have: have, hosts: hosts)
    }
}
