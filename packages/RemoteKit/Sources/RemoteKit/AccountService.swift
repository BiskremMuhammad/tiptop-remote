import Foundation
import Observation

/// Signing in, adding devices and keeping the list of them. Shared by the Mac and iPhone apps.
/// It decides which devices are the owner's. It never opens one: that still takes a biometric or the PIN, every time.
@MainActor @Observable
public final class AccountService {
    public enum Phase: Equatable, Sendable {
        case signedOut
        case working
        /// Signed in, but a device already on the account must say yes. The code is nil until someone looks at the request there.
        case waiting(code: String?)
        case active
    }
    public struct Device: Identifiable, Equatable, Sendable {
        public let id: String, name: String
        /// What it called itself when it was added. Signed, unlike a name given later.
        public let ownName: String
        public let platform: DeviceRecord.Platform, look: String?
        public let isThis: Bool, isOnline: Bool, isHosting: Bool, lastSeen: Date?
    }
    /// Someone signed in on a new device and wants to be added.
    public struct Request: Equatable, Sendable, Identifiable {
        public let id: String
        public let platform: String
        /// Both are nil until the person here chose to look.
        public fileprivate(set) var name: String?
        public fileprivate(set) var code: String?
        fileprivate var nonce = Data(), head = Data(), commit = Data(), record = Data()
    }
    /// What Apple or Google says about the person.
    public struct Identity: Sendable {
        let idToken: String, name: String?
        public init(idToken: String, name: String? = nil) { self.idToken = idToken; self.name = name }
    }
    /// How the app asks Apple or Google who this is. The ID token is made for `nonce`.
    public struct Provider: Sendable {
        public let id: String
        let ask: @Sendable (_ server: AccountServer, _ nonce: String) async throws -> Identity
        public init(id: String, ask: @escaping @Sendable (_ nonce: String) async throws -> Identity) { self.init(id: id) { _, nonce in try await ask(nonce) } }
        /// For an answer that comes by way of our server.
        init(id: String, through ask: @escaping @Sendable (_ server: AccountServer, _ nonce: String) async throws -> Identity) { self.id = id; self.ask = ask }
    }

    /// "Not your account? Start your own": the page for it, from the press on the link until "Back" or a new account.
    public struct OwnStart: Equatable, Sendable {
        public enum Step: Equatable, Sendable {
            /// Nothing has happened yet, and nothing went wrong.
            case asks
            case working
            /// Somebody had said yes at the other account. This device has left it, unless nobody else is there, and gets new keys when the person goes on.
            case onceMore
            /// The same, until it is certain. It goes on trying.
            case takingOff
            case failed(String)
            /// The server is older and signed them in at the same account.
            case sameAccount
            /// This sign-in made that account, so it can't leave it.
            case madeAccount
            case noNewAccounts
        }
        /// The one they signed in with. Another one wouldn't free this sign-in.
        public let provider: String
        public fileprivate(set) var step: Step
        /// It has new keys, so nobody may say any more that nothing has changed.
        public fileprivate(set) var isNewDevice = false
        /// There are devices that were paired by hand. They would have to be paired again, so the person hears it before they go on.
        public fileprivate(set) var losesPairings = false
        /// They are gone.
        public fileprivate(set) var lostPairings = false
    }
    /// One way to sign in, and what it is to this account. Only the server's word, so nothing may depend on it.
    public struct Way: Equatable, Sendable, Identifiable {
        public enum Role: Sendable { case maker, joined, none }
        public let id: String
        /// The maker made the account, and stays.
        public fileprivate(set) var role: Role
        /// Our own word, never the server's.
        public var name: String { AccountService.names[id] ?? "" }
    }
    public nonisolated static let names = ["apple": "Apple", "google": "Google"]

    public private(set) var phase = Phase.signedOut
    /// While it isn't nil, nothing else about this device's request is shown, above all not the six digits: a stranger would choose the moment.
    public private(set) var ownStart: OwnStart?
    /// Whether the sign-in could leave the account that it led to.
    public var canStartOwn: Bool { if case .waiting = phase { notMine != nil } else { false } }
    /// All that we know, the maker first. Nil while it isn't known, and with an older server.
    public private(set) var ways: [Way]?
    /// The way that is being taken off right now.
    public private(set) var takingOff: String?
    /// This is the only device on the list, but with a viewer key that it no longer has, or it isn't known that the account is theirs.
    /// Nobody can add it, so only the recovery code helps.
    public private(set) var onlyCodeHelps = false
    public private(set) var devices: [Device] = []
    public private(set) var request: Request?
    /// This device still waits, but nobody can add it any more. The recovery code still works, and `askAgain` makes a new request.
    public private(set) var requestEnded = false
    /// Another device said no, or it took too long. Not a `problem`, because it stays true whatever goes wrong afterwards. Nil with
    /// `requestEnded`: this device took it back itself.
    public private(set) var endReason: String?
    /// After a request ended: it isn't known yet that this device is off the account's list. It goes on trying.
    public private(set) var mayBeListed = false
    /// The person here has said that the codes are the same. Now the other device has to say yes.
    public private(set) var hasAgreed = false
    /// This device asks its owner something right now. Leaving can wait until they answered.
    public private(set) var isOwnerAsked = false
    /// Set once, right after it is made. Forgotten when the person says they saved it.
    public private(set) var recoveryCode: RecoveryCode?
    /// Nobody ever saved the code that works now: the app was closed too soon, or the answer that would have shown it was lost.
    public private(set) var needsRecoveryCode = false
    /// Who signed in, as the provider named them. Kept on this device only.
    public private(set) var person: String?
    private var profile = Profile()
    /// The owner's name and picture, the same on all their devices.
    public var name: String? { profile.name }
    public var photo: Data? { profile.photo }
    public private(set) var isConnected = false
    public private(set) var lastChecked: Date?
    /// When the last look began that showed whether a new device asks.
    public private(set) var lastLooked: Date?
    public var problem: String?

    /// The other devices on the account, whenever that changes.
    @ObservationIgnored public var trust: (([DeviceRecord]) -> Void)?
    /// This device signed out, or was removed from the account.
    @ObservationIgnored public var left: (() -> Void)?
    /// Another of the owner's devices wants to open this one through the relay.
    @ObservationIgnored public var called: ((RelayStream) -> Void)?

    private struct Saved: Codable { var server: URL; var account: String; var entries: [AccountEntry]; var person: String?; var unsavedCodes: [Data]?; var profile: Profile?; var profileVersion: Int? }
    private struct Joining { var id: String; var nonce: Data; var commit: Data; var head: Data?; var agreed = false; let started = Date.now }
    /// How long a request may be answered. The server keeps it as long. Tests wait for less.
    @ObservationIgnored var requestLasts: TimeInterval = 600

    @ObservationIgnored private let lists: any Lists
    @ObservationIgnored private let server: AccountServer
    @ObservationIgnored private let viewerKey: any SigningKey
    @ObservationIgnored private let deviceKey: any SigningKey
    /// Others only see it once the person compares the codes, and it changes with the keys.
    @ObservationIgnored private var record: Data
    @ObservationIgnored private var id: String
    @ObservationIgnored private let describe: @Sendable (_ viewerKey: Data, _ deviceKey: Data) throws -> Data
    /// Gives this device new keys, and forgets everybody who was paired by hand. Set by the app: see `DeviceKeys`.
    @ObservationIgnored public var makeNewKeys: (@MainActor () throws -> Void)?
    /// Whether anybody was paired by hand, in either direction.
    @ObservationIgnored public var hasPairings: @MainActor () -> Bool = { false }
    /// The account that isn't theirs had this device on its list, and could put it back there with the old keys. They aren't used for a sign-in again.
    @ObservationIgnored private var needsNewKeys = false
    /// The server doesn't know the new keys before the next sign-in. Until then it isn't asked for anything: its no would end the sign-in.
    @ObservationIgnored private var isUnknownThere = false
    @ObservationIgnored private var log: AccountLog?
    @ObservationIgnored private var account: String?
    @ObservationIgnored private var presence: [AccountServer.Presence] = []
    /// Which one the server gave us. 0 is none yet, -1 that we haven't asked.
    @ObservationIgnored private var profileVersion = -1
    /// Name and picture from Apple or Google, for an account that has none.
    @ObservationIgnored private var introduction: (name: String?, picture: URL?)?
    /// The account that the last sign-in led to, and by which provider, while the server says that it can leave it.
    private var notMine: (provider: String, account: String)?
    /// The one of the last sign-in.
    @ObservationIgnored private var provider: String?
    @ObservationIgnored private var joining: Joining? { didSet { if hasAgreed != joining?.agreed { hasAgreed = joining?.agreed ?? false } } }
    /// The last request that ended without this device on the account, whoever ended it. See `takeBack`.
    @ObservationIgnored private var refused: String?
    @ObservationIgnored private var takingBack: Task<Void, Never>?
    @ObservationIgnored private var isAskingAgain = false
    /// What `askAgain` left in `problem` the last time.
    @ObservationIgnored private var askingFailed: String?
    /// From then on it no longer matters what others say to the request to join.
    @ObservationIgnored private var isRecovering = false
    /// The newest recovery code made here, until the list says that it counts.
    @ObservationIgnored private var newCode: RecoveryCode?
    /// Public keys of recovery codes made here that nobody said they saved.
    @ObservationIgnored private var unsavedCodes: [Data] = []
    /// This device is on its own list with a viewer key that it no longer has.
    @ObservationIgnored private var hasOldKey = false
    #if DEBUG
    /// For the demo: there is no server to ask.
    @ObservationIgnored private var isPretending = false
    #endif
    @ObservationIgnored private var hosting = false
    @ObservationIgnored private var live: URLSessionWebSocketTask?
    @ObservationIgnored private var connection: Task<Void, Never>?
    @ObservationIgnored private var dismissed: Set<String> = []
    @ObservationIgnored private var retryDelay = 1.0
    /// Goes up with every sign-out. Work that began before it has no say after it.
    @ObservationIgnored private var era = 0
    @ObservationIgnored private(set) var isSyncing = false
    @ObservationIgnored private var syncAgain = false
    /// The last look at the server didn't succeed.
    @ObservationIgnored private var isBehind = false
    /// How many looks in a row the server has refused, and when it last did. One that something asked for before the next was due doesn't count.
    @ObservationIgnored private var refusedLooks = 0
    @ObservationIgnored private var refusedAt: ContinuousClock.Instant?
    /// For the waiting after a no. A test moves its own.
    @ObservationIgnored var now: () -> ContinuousClock.Instant = { .now }

    /// Nil when `server` isn't a safe address.
    public init?(server: URL, lists: any Lists, viewerKey: any SigningKey, deviceKey: any SigningKey, name: String, platform: DeviceRecord.Platform, look: String?) throws {
        let info = Bundle.main.infoDictionary, app = AccountServer.appName(platform, version: info?["CFBundleShortVersionString"] as? String, build: info?["CFBundleVersion"] as? String)
        guard let api = AccountServer(url: server, app: app) else { return nil }
        self.server = api; self.lists = lists; self.viewerKey = viewerKey; self.deviceKey = deviceKey
        id = Peer.id(of: deviceKey.publicKey)
        describe = { try JSONEncoder().encode(DeviceRecord(viewerKey: $0, deviceKey: $1, name: name, platform: platform, look: look)) }
        record = try describe(viewerKey.publicKey, deviceKey.publicKey)
        // The saved list is checked again from its first signature.
        let kept: Data?
        do { kept = try lists.read(ListName.account) } catch let error as ListError { throw error } catch { kept = nil }
        if let saved: Saved = try? kept?.decoded(), saved.server == server,
           let log = try? AccountLog(account: saved.account, entries: saved.entries), let listed = log.devices.first(where: { $0.id == id }) {
            guard listed.viewerKey == viewerKey.publicKey else {
                // Its viewer key was made anew. With that one it can neither open the others nor sign for them, so it has to be added again.
                // The file stays, in case the old key comes back.
                problem = AccountError.notOnAccount.localizedDescription
                hasOldKey = true
                return
            }
            self.log = log; account = saved.account; person = saved.person; phase = .active
            unsavedCodes = saved.unsavedCodes ?? []
            profile = saved.profile ?? Profile(); profileVersion = saved.profileVersion ?? -1
            needsRecoveryCode = unsavedCodes.contains(log.recoveryKey)
        }
    }

    /// Call once the app is ready. Reports the saved devices straight away, so they work without the server.
    public func start() {
        if phase == .active { publish(); connect() }
        // It isn't on the account, so it trusts nobody there.
        if hasOldKey { publish() }
    }
    /// For an app that goes to the background.
    public func pause() { disconnect() }
    /// Not during a sign-in: the server doesn't know this device yet, and its no would end the sign-in. That one connects by itself.
    public func resume() {
        switch phase {
        case .waiting, .active: connect()
        case .signedOut, .working: break
        }
    }

    /// Tells the owner's other devices whether this one can be opened.
    public func setHosting(_ on: Bool) { hosting = on; sayHosting() }

    /// Whether the server is one for development, on this device or this network.
    public nonisolated static func isLocal(_ server: URL) -> Bool { server.host().map(AccountServer.isLocal) ?? false }

    // MARK: Signing in

    /// Set by an app that locks itself. Someone may have left it to fetch a code, and then its lock asks first.
    public var untilUnlocked: @MainActor () async throws -> Void = {}

    public func signIn(_ provider: Provider) async {
        guard phase == .signedOut else { return }
        // A sign-out that is still waiting could be saved later, and take the new sign-in away.
        guard !lists.isUnsaved else { problem = ListError.notYet.localizedDescription; return }
        let era = era
        phase = .working
        problem = nil
        isUnwanted = false
        do {
            let (signedIn, identity) = try await tellServer(provider)
            guard era == self.era else { throw CancellationError() }
            try await goOn(signedIn, identity, provider.id, era)
        // Whoever left meanwhile may be signing in again already.
        } catch { if era == self.era { fail(error) } }
    }

    /// Asks Apple or Google who this is, and tells our server.
    private func tellServer(_ provider: Provider, insteadOf account: String? = nil) async throws -> (AccountServer.SignedIn, Identity) {
        let nonce = try await server.challenge()
        // Before asking, so that Apple's or Google's page never opens on a lock, and after it, because of the code.
        try await untilUnlocked()
        if isUnwanted { throw CancellationError() }
        let identity = try await ask(provider, nonce)
        try await untilUnlocked()
        if isUnwanted { throw CancellationError() }
        let signature = try await deviceKey.sign(server.message("tiptop signin v1", nonce, record), reason: "")
        if isUnwanted { throw CancellationError() }
        do { return (try await server.signIn(provider: provider.id, idToken: identity.idToken, nonce: nonce, device: record, signature: signature, insteadOf: account), identity) }
        catch where account != nil && (AccountServer.isUnknown(error) || error as? AccountError == .server("reply")) { throw LostAnswer(error: error) }
    }
    /// The server may have done it. Nobody knows which account this device is at.
    private struct LostAnswer: Error { let error: Error }

    /// The server knows who this is, and says where that leads.
    private func goOn(_ signedIn: AccountServer.SignedIn, _ identity: Identity, _ provider: String, _ era: Int) async throws {
        isUnknownThere = false
        server.use(signedIn.token)
        account = signedIn.account
        self.provider = provider
        notMine = signedIn.canStartOwn == true ? (provider, signedIn.account) : nil
        let claims = Claims(idToken: identity.idToken)
        person = claims?.email ?? (provider == "test" ? claims?.sub : nil)
        introduction = (identity.name ?? claims?.name, claims?.picture.flatMap(URL.init))
        if signedIn.state == .active {
            // The server has this device on a list that this device doesn't hold. Its word isn't enough, so start over as a new device.
            return try await takeUp(signedIn.account, era)
        }
        if signedIn.state == .new {
            // Another device of the same person was a moment faster.
            do { return try await startAccount(signedIn.account) } catch let refusal as AccountServer.Refusal where refusal.status == 409 {
                guard era == self.era else { throw CancellationError() }
                newCode = nil; unsavedCodes = []
            }
        }
        try await askToJoin()
    }

    // MARK: Not your account? Start your own

    /// The link. Nothing happens yet.
    public func openOwnStart() {
        guard canStartOwn, ownStart == nil, !isRecovering, let notMine else { return }
        problem = nil
        ownStart = OwnStart(provider: notMine.provider, step: .asks)
        guard needsNewKeys else { return }
        // New keys only once it is certain whose list it is. Their own, with a code that nobody has seen, would be locked for good.
        // A recovery may have worked without us hearing of it.
        guard mayBeListed || !unsavedCodes.isEmpty else { return sayOnceMore() }
        ownStart?.step = .takingOff
        // Or it would stop at the first lost answer.
        mayBeListed = true
        takeBack()
    }
    /// "Back". Not while the server may be at it. With new keys this device waits nowhere any more, so it is signed out.
    public func closeOwnStart() {
        guard let own = ownStart, own.step != .working else { return }
        if own.isNewDevice { forget() } else { ownStart = nil }
    }

    /// Signs in once more, for a new and empty account. The sign-in leaves the one that it leads to, and nobody there has to agree.
    /// From the first moment on nothing that still comes from there counts, whatever happens to the rest.
    public func startOwn(_ provider: Provider) async {
        guard case .waiting = phase, let step = ownStart?.step, let notMine, provider.id == notMine.provider else { return }
        switch step { case .working, .takingOff, .sameAccount, .madeAccount, .noNewAccounts: return; case .asks, .onceMore, .failed: break }
        let era = era
        ownStart?.step = .working
        problem = nil
        isUnwanted = false
        defer {
            // It may still be on the list there.
            if era == self.era, ownStart?.step != .takingOff { takeBack() }
        }
        do {
            if let id = joining?.id {
                letGoOfRequest(nil)
                refused = id; mayBeListed = true
            }
            await stopTakingBack()
            guard era == self.era else { return }
            if needsNewKeys { try becomeNewDevice() }
            // Before the person signs in, or that would be for nothing.
            if mayBeListed, let refused {
                try await takeBackOnce(notMine.account, refused, era)
                mayBeListed = false
            }
            guard era == self.era else { return }
            let (signedIn, identity) = try await tellServer(provider, insteadOf: notMine.account)
            guard era == self.era else { return }
            guard signedIn.account != notMine.account else {
                server.use(signedIn.token)
                self.notMine = nil
                ownStart?.step = .sameAccount
                return
            }
            // Nothing of the other account stays, and work for it that still runs has no say any more.
            endWaiting()
            phase = .working
            let era = self.era
            do {
                try await goOn(signedIn, identity, provider.id, era)
                if era == self.era { ownStart = nil }
            // From here on it is like every first sign-in: the old account is left already.
            } catch { if era == self.era { fail(error) } }
        } catch {
            guard era == self.era else { return }
            switch error {
            case _ where Self.isCancel(error):
                let isNew = ownStart?.isNewDevice == true
                ownStart?.step = isNew ? .onceMore : .asks
            // The next sign-in finds out.
            case let lost as LostAnswer: fail(lost.error)
            case AccountError.notOnAccount: fail(error)
            // Alone on that list, it doesn't take itself off, so it could always be put back.
            case _ where error as? AccountError == .onlyDevice || error as? AccountServer.Refusal == .init(status: 403, code: "onList"):
                ownStart?.step = .takingOff
                needsNewKeys = true
                mayBeListed = true
                takeBack()
            // Another sign-in than before. With the first one it still works.
            case let refusal as AccountServer.Refusal where refusal == .init(status: 403, code: "madeAccount"): ownStart?.step = .madeAccount
            case let refusal as AccountServer.Refusal where refusal == .init(status: 403, code: "noNewAccounts"):
                self.notMine = nil
                ownStart?.step = .noNewAccounts
            default: ownStart?.step = .failed(Self.text(error))
            }
        }
    }

    /// That account had this device on its list and could put it back there, again and again. So it goes on as another device, but not by itself:
    /// a dishonest server could bring this about, and the pairings go with the old keys.
    private func sayOnceMore() {
        needsNewKeys = true
        ownStart?.step = .onceMore
        ownStart?.losesPairings = hasPairings()
    }

    private func becomeNewDevice() throws {
        guard let makeNewKeys else { throw IdentityError.keysLost }
        // Also when it fails after this. They were told.
        if hasPairings() { ownStart?.lostPairings = true }
        let made = Result { try makeNewKeys() }
        // The old keys may still lie there after a failure, but this is the new device already. It gets new ones once more before it goes on.
        if case .failure(let error) = made, Peer.id(of: deviceKey.publicKey) == id { throw error }
        if case .success = made { needsNewKeys = false }
        // First, so that nothing goes out with the old name.
        id = Peer.id(of: deviceKey.publicKey)
        record = try describe(viewerKey.publicKey, deviceKey.publicKey)
        isUnknownThere = true
        disconnect()
        server.use(nil)
        joining = nil; refused = nil; mayBeListed = false
        // A list with the keys from before is nobody's now.
        try? lists.remove(ListName.account)
        hasOldKey = false
        ownStart?.isNewDevice = true
        try made.get()
    }

    /// This device waits at that account no more. What still runs for it has no say.
    private func endWaiting() {
        era += 1
        takingBack?.cancel()
        disconnect()
        server.use(nil)
        takingBack = nil; refused = nil; mayBeListed = false; joining = nil; requestEnded = false; endReason = nil; onlyCodeHelps = false; notMine = nil; dismissed = []; needsNewKeys = false
    }

    private var asking: Task<Identity, Error>?
    /// For the whole sign-in, because it doesn't ask Apple or Google all the time.
    private var isUnwanted = false
    /// "Not now", also while the page of Apple or Google is open. Once our server is told who it is, the sign-in goes on to its end.
    public func stopAsking() { isUnwanted = true; asking?.cancel() }

    private func ask(_ provider: Provider, _ nonce: Data) async throws -> Identity {
        let asking = Task { [server] in try await provider.ask(server, nonce.base64EncodedString()) }
        self.asking = asking
        defer { self.asking = nil }
        let answer = await asking.result
        if isUnwanted { throw CancellationError() }
        return try answer.get()
    }

    private func startAccount(_ account: String) async throws {
        let era = era, empty = AccountLog(account: account)
        let entry = try await empty.entry(.start, device: record, recoveryKey: makeRecoveryCode(), signedBy: viewerKey, reason: "start your account with this device")
        guard era == self.era else { throw CancellationError() }
        try await deliver(entry, era)
        guard era == self.era else { throw CancellationError() }
        adopt(try AccountLog(account: account, entries: [entry]))
    }

    /// Nil when it can't be believed.
    private func readList(_ account: String) async throws -> AccountLog? {
        let entries = try await server.entries(after: -1)
        return try? AccountLog(account: account, entries: entries)
    }

    /// Taken without anyone vouching for it only when this is the one device on the list, because then it trusts nobody.
    /// That happens when the answer to the entry that put it there was lost, or its own copy was.
    /// But whoever knows the list's recovery code could replace it, and if the server made this list up, that is the server.
    /// So the code changes first. Its owner may never have seen the old one anyway.
    private func takeOwnList(_ list: AccountLog?, _ era: Int) async throws -> Bool {
        guard era == self.era else { throw CancellationError() }
        guard var log = list, log.devices.count == 1, log.devices[0].id == id, log.devices[0].viewerKey == viewerKey.publicKey else { return false }
        let entry = try await asking { [log] in try await log.entry(.recovery, recoveryKey: makeRecoveryCode(), signedBy: viewerKey, reason: "make a new recovery code") }
        try log.append(entry)
        // Whoever left meanwhile isn't signed in without having seen the new code. Signing in again makes another one.
        guard era == self.era else { throw CancellationError() }
        try await deliver(entry, era)
        guard era == self.era else { throw CancellationError() }
        // The request isn't shown here as another device that asks.
        if let old = joining?.id { dismissed.insert(old); server.declineAndGo(old) }
        joining = nil
        adopt(log)
        return true
    }

    /// The server has this device on a list that this device doesn't hold. Unless it is their own, it leaves that list and has to ask.
    private func takeUp(_ account: String, _ era: Int) async throws {
        let list = try await readList(account)
        // Nobody here agreed to that list, so it may not be their account. Only a device on a list can ask this, and in a moment it may not be on it.
        let ways: [AccountServer.Way]?, noAnswer: Error?
        do { (ways, noAnswer) = (try await authorized { try await server.signIns() }, nil) } catch { (ways, noAnswer) = (nil, error) }
        guard era == self.era else { throw CancellationError() }
        let isAlone = list.map { $0.devices.count == 1 && $0.devices[0].id == id } == true
        // Nil without an answer. Then it takes nothing over and offers nothing.
        let madeIt = ways.map { $0.contains { $0.made && $0.provider == provider } }
        // Alone on it, the list is theirs when they made the account with this sign-in, or when its recovery code was made here.
        if madeIt == true || list.map({ unsavedCodes.contains($0.recoveryKey) }) == true, try await takeOwnList(list, era) { return }
        // A lost answer says nothing about whose list it is, so they try again. An older server doesn't know the question, and never will.
        if isAlone, let noAnswer, (noAnswer as? AccountServer.Refusal)?.status != 404 { throw noAnswer }
        notMine = madeIt == false ? provider.map { ($0, account) } : nil
        // Whoever put these keys there can do it again.
        needsNewKeys = true
        if isAlone {
            // Not known to be theirs, or listed with a viewer key that it no longer has, and nobody is left who could add it. The list stays as it is
            // until the code was typed.
            guard era == self.era else { throw CancellationError() }
            waitWithoutRequest()
            onlyCodeHelps = true
            return
        }
        try await leaveUnverified(account, list, era)
        do { try await askToJoin() } catch let refusal as AccountServer.Refusal where refusal.status == 403 && notMine != nil {
            // On the list again already. Whoever does that can't keep the person from saying that it isn't their account.
            guard era == self.era else { throw CancellationError() }
            waitWithoutRequest()
        }
    }
    private func waitWithoutRequest() {
        joining = nil; refused = nil; mayBeListed = false
        requestEnded = true; endReason = nil
        phase = .waiting(code: nil)
        connect()
    }

    /// `list`: the one that was just read. This goes right behind it, and the server refuses it when anything changed meanwhile: the others may have left,
    /// and then nobody would be on the list any more.
    private func leaveUnverified(_ account: String, _ list: AccountLog?, _ era: Int) async throws {
        let entry: AccountEntry
        if let list { entry = try await list.entry(.remove, deviceID: id, signedBy: deviceKey) } else {
            let head = try await server.head()
            entry = try await AccountEntry(account: account, sequence: head.sequence, previous: head.previous, action: .remove, deviceID: id, signedBy: deviceKey)
        }
        guard era == self.era else { throw CancellationError() }
        try await server.post(entry)
        guard era == self.era else { throw CancellationError() }
        try await renew()
    }

    // MARK: This device is new

    private func askToJoin() async throws {
        let era = era, nonce = Data.random(32), commit = JoinCode.commitment(nonce: nonce, record: record), id = try await server.ask(commit: commit)
        guard era == self.era else { throw CancellationError() }
        joining = Joining(id: id, nonce: nonce, commit: commit)
        refused = nil; mayBeListed = false
        requestEnded = false; endReason = nil; onlyCodeHelps = false
        phase = .waiting(code: nil)
        connect()
    }

    /// The person says the other device shows the same code. Without this, a dishonest server could hand us a made-up list.
    /// Every device on that account will be able to open this one, so it has to be this device's owner.
    /// Returns false when it didn't come to that, so that they can try again.
    public func codesMatch() async -> Bool {
        guard let mine = joining, mine.head != nil, ownStart == nil else { return false }
        problem = nil
        do { try await ownerIsHere(reason: "add this device to your account") } catch {
            if !Self.isCancel(error) { problem = Self.text(error) }
            return false
        }
        guard joining?.id == mine.id else { return false }
        joining?.agreed = true
        Task { await sync() }
        return true
    }

    /// For what needs the owner but no signature of theirs.
    private func ownerIsHere(reason: String) async throws {
        _ = try await asking { try await viewerKey.sign(Data("tiptop present v1".utf8) + Data.random(32), reason: reason) }
    }

    /// Around a question to the owner of this device, so that the app knows when one is on the screen.
    private func asking<T>(_ question: () async throws -> T) async rethrows -> T {
        isOwnerAsked = true
        defer { isOwnerAsked = false }
        return try await question()
    }

    /// Every other device is lost: the code makes this the only one on the account.
    public func recover(with code: RecoveryCode) async {
        guard case .waiting = phase, let account, !isRecovering else { return }
        let era = era
        problem = nil
        isRecovering = true
        defer {
            // Whoever left meanwhile may be recovering again already.
            if era == self.era {
                isRecovering = false
                // Whatever came meanwhile and wasn't looked at.
                if phase != .active { Task { await sync() } }
            }
        }
        do {
            await stopTakingBack()
            guard era == self.era else { throw CancellationError() }
            let old = joining?.id
            var isListed = try await renew() == .active, wasAsked = false, sent: AccountEntry?
            while sent == nil {
                var list: AccountLog?
                if isListed {
                    list = try await readList(account)
                    // With the right code a list of only this device is theirs. An earlier try may also have worked without us hearing of it, and
                    // the code typed now is no longer good then.
                    if let list, list.recoveryKey == code.key.publicKey || unsavedCodes.contains(list.recoveryKey), try await takeOwnList(list, era) { return }
                    // Before it leaves for nothing.
                    if let list, list.recoveryKey != code.key.publicKey { throw AccountError.wrongRecoveryCode }
                }
                if !wasAsked { try await ownerIsHere(reason: "make this your only device"); wasAsked = true }
                guard era == self.era else { throw CancellationError() }
                if isListed {
                    // The other device has added this one meanwhile, and nobody on a list can recover it. That "yes" is used up, and only the code helps now.
                    try await leaveUnverified(account, list, era)
                    guard era == self.era else { throw CancellationError() }
                    letGoOfRequest(nil)
                }
                let head = try await server.head()
                guard era == self.era else { throw CancellationError() }
                let entry = try await AccountEntry(account: account, sequence: head.sequence, previous: head.previous, action: .recover, device: record,
                                                   recoveryKey: makeRecoveryCode(), signedBy: code.key)
                do { try await deliver(entry, era); sent = entry } catch let refusal as AccountServer.Refusal where refusal.status == 400 {
                    // It may have been added while its owner was asked.
                    guard !isListed, try await renew() == .active else { throw AccountError.wrongRecoveryCode }
                    isListed = true
                }
            }
            let recovered = try AccountLog(account: account, entries: await server.entries(after: -1))
            guard recovered.entries.last == sent else { throw AccountError.untrustedList }
            guard era == self.era else { throw CancellationError() }
            // First, or our own "no" to the old request would count as somebody's, and the new code would be forgotten before it is shown.
            joining = nil
            // Nor is it shown here as another device that asks.
            if let old { dismissed.insert(old) }
            adopt(recovered)
            if let old { try? await server.decline(old) }
        // After "Not now" there is nothing to say.
        } catch { if era == self.era, !Self.isCancel(error) { problem = Self.text(error) } }
    }

    /// While waiting to be added.
    public func cancelJoining() {
        if let id = joining?.id { server.declineAndGo(id) }
        forget()
        problem = nil
    }

    /// The person here says no to this request: the codes differ, or they changed their mind. Only the request ends. This device stays signed in, and
    /// can ask again or use the recovery code.
    public func refuse() {
        guard case .waiting = phase, let id = joining?.id, !isRecovering else { return }
        problem = nil
        letGoOfRequest(nil)
        takeBack(id)
    }

    /// The request is over, but that doesn't say that this device isn't on the list.
    private func takeBack(_ id: String?) {
        guard let id else { return }
        refused = id
        mayBeListed = true
        takeBack()
    }

    /// The other device may have said yes already, or says it at this very moment. Then this one is on the list, and takes itself off again, and nobody else.
    /// Without a network it goes on trying, and until it knows, `mayBeListed` says so.
    private func takeBack() {
        guard takingBack == nil, ownStart?.step != .working, refused != nil || ownStart?.step == .takingOff, let account else { return }
        let era = era, refused = refused
        takingBack = Task {
            defer { if era == self.era { takingBack = nil } }
            var pause = 1.0
            while !Task.isCancelled, era == self.era {
                let wasUnsure = mayBeListed
                do {
                    do {
                        try await takeBackOnce(account, refused, era)
                        mayBeListed = false
                    } catch AccountError.onlyDevice {
                        // They typed its recovery code before, and only the answer was missing. Then it is theirs.
                        if let list = try await readList(account), unsavedCodes.contains(list.recoveryKey) {
                            // After "Back" nobody is asked for anything. The next press on the button gets here again.
                            if ownStart?.step != .takingOff { needsNewKeys = false } else if try await takeOwnList(list, era) { return }
                        }
                        guard era == self.era else { return }
                        // An empty list helps nobody, so it stays as it is, and nothing is left to do there, also after a "no" or "Back".
                        self.refused = nil
                        mayBeListed = false
                    }
                    if ownStart?.step == .takingOff { return sayOnceMore() }
                    // Such as "no internet", from asking again in between. Anything else, such as a wrong recovery code, is still true.
                    if wasUnsure, problem == askingFailed { problem = nil }
                    return
                } catch AccountError.notOnAccount {
                    if era == self.era { fail(AccountError.notOnAccount) }
                    return
                // "Not now" to their own list. It isn't asked again by itself.
                } catch where era == self.era && ownStart?.step == .takingOff && Self.isCancel(error) && !Task.isCancelled {
                    ownStart?.step = .asks
                    needsNewKeys = false
                    // It stays on their own list, so nothing is left to do there. The next press finds that out again.
                    self.refused = nil
                    mayBeListed = false
                    return
                } catch {}
                guard era == self.era, mayBeListed, (try? await Task.sleep(for: .seconds(pause))) != nil else { return }
                pause = min(pause * 2, 30)
            }
        }
    }

    /// Fails with `notOnAccount` when the server doesn't know this device at all.
    private func takeBackOnce(_ account: String, _ refused: String?, _ era: Int) async throws {
        do {
            try await authorized {
                // Heard there before anything else is asked.
                if let refused { do { try await server.decline(refused) } catch let refusal as AccountServer.Refusal where [404, 409].contains(refusal.status) {} }
                do {
                    let list = try await readList(account)
                    guard era == self.era else { throw CancellationError() }
                    mayBeListed = true
                    // All the others have left meanwhile. An empty list helps nobody, and `takeUp` knows whether this one is theirs.
                    guard list?.devices.contains(where: { $0.id != id }) ?? true else { throw AccountError.onlyDevice }
                    try await leaveUnverified(account, list, era)
                // Only in the server's own words: it shows the list to nobody who isn't on it.
                } catch let refusal as AccountServer.Refusal where refusal == Self.notListed {}
            }
        } catch let refusal as AccountServer.Refusal where refusal == .init(status: 401, code: "signIn") { throw AccountError.notOnAccount }
        guard era == self.era else { throw CancellationError() }
    }

    /// Before something that looks after the list by itself.
    private func stopTakingBack() async {
        guard let takingBack else { return }
        takingBack.cancel()
        await takingBack.value
    }

    /// A new request with a new code, after the last one ended. Nobody has to sign in again for it.
    public func askAgain() async {
        guard case .waiting = phase, requestEnded, !onlyCodeHelps, !isRecovering, !isAskingAgain, let account else { return }
        let era = era
        isAskingAgain = true
        problem = nil; askingFailed = nil
        defer {
            isAskingAgain = false
            // It didn't come to a new request, so the old one still has to be taken back.
            if era == self.era, requestEnded { takeBack() }
        }
        do {
            await stopTakingBack()
            guard era == self.era else { return }
            // As when signing in: a yes that came too late counts for nothing.
            if try await renew() == .active { try await takeUp(account, era) } else { try await askToJoin() }
        } catch let refusal as AccountServer.Refusal where refusal == .init(status: 401, code: "signIn") { if era == self.era { fail(AccountError.notOnAccount) }
        } catch { if era == self.era, !Self.isCancel(error) { askingFailed = Self.text(error); problem = askingFailed } }
    }

    private func checkJoin() async throws {
        guard var mine = joining, let account, !isRecovering else { return }
        let join = try await server.joins().first { $0.id == mine.id }
        guard joining?.id == mine.id, !isRecovering else { return }
        if join?.declined == true { throw AccountError.declined }
        if let answer = join?.answer, mine.head == nil {
            // Refused with 409 when it already got there but we never heard.
            do { try await server.reveal(mine.id, .init(nonce: mine.nonce, device: record)) } catch let refusal as AccountServer.Refusal where refusal.status == 409 {}
            guard joining?.id == mine.id, !isRecovering else { return }
            mine.head = answer.head
            joining?.head = answer.head
            let code = try JoinCode.digits(account: account, commitment: mine.commit, answer: answer.nonce, head: answer.head, nonce: mine.nonce, record: record)
            phase = .waiting(code: code)
        }
        let isLate = mine.started.timeIntervalSinceNow < -requestLasts
        guard joining?.agreed == true, let head = joining?.head else { if isLate { throw AccountError.expired }; return }
        let answer: Result<[AccountEntry], any Error>
        do { answer = .success(try await server.entries(after: -1)) } catch { answer = .failure(error) }
        // Whatever it says, the account may have been recovered meanwhile, and then it doesn't count.
        guard joining?.id == mine.id, !isRecovering else { return }
        let entries: [AccountEntry]
        do { entries = try answer.get() }
        // Not approved yet: the server shows the list only to devices that are on it.
        catch let refusal as AccountServer.Refusal where refusal.status == 403 {
            if isLate { throw AccountError.expired }
            // Any other no is one, and the next looks come more slowly.
            guard refusal == Self.notListed else { throw refusal }
            return
        }
        let log = try AccountLog(account: account, entries: entries)
        guard log.devices.contains(where: { $0.id == id }) else { throw AccountError.untrustedList }
        guard log.continues(from: head, adding: record) else { throw AccountError.untrustedList }
        joining = nil
        adopt(log)
    }

    // MARK: Another device is new

    /// The person here wants to see the request. Only now does this device commit to an answer.
    public func look(at id: String) async {
        guard let asked = request, asked.id == id, asked.code == nil, let log else { return }
        // Known here before it is sent: the other device may answer before this call returns.
        if asked.nonce.isEmpty { request?.nonce = .random(32); request?.head = log.head }
        guard let mine = request else { return }
        do {
            try await authorized { try await server.answer(id, .init(nonce: mine.nonce, head: mine.head)) }
        } catch let refusal as AccountServer.Refusal where refusal.status == 409 {
            // Another device is already on it, or our own answer did arrive. The next look at the list tells.
        } catch { problem = Self.text(error) }
        await sync()
    }

    /// The person here says both codes match.
    public func approve() async {
        guard let request, request.code != nil else { return }
        do {
            try await change(.add, device: request.record, reason: "add \(request.name ?? "a device") to your account") { self.request?.id == request.id }
            dismissed.insert(request.id)
            if self.request?.id == request.id { self.request = nil }
        } catch { if !Self.isCancel(error) { problem = Self.text(error) } }
    }

    /// The person here says no to this request, the one they saw. It may have ended just then, and a no is never for the next one.
    public func decline(_ id: String) {
        guard request?.id == id else { return }
        dismissed.insert(id)
        request = nil
        Task { try? await server.decline(id) }
        // Another device may be waiting behind it.
        Task { await sync() }
    }

    private func checkRequests() async throws {
        guard let account, phase == .active else { return }
        let era = era, joins = try await server.joins()
        guard era == self.era else { return }
        if var current = request {
            guard let join = joins.first(where: { $0.id == current.id }), join.declined != true else { request = nil; return }
            if let answer = join.answer, current.nonce != answer.nonce { request = nil; return }
            if let reveal = join.reveal, !current.nonce.isEmpty, current.code == nil {
                guard JoinCode.commitment(nonce: reveal.nonce, record: reveal.device) == current.commit, let device = try? DeviceRecord.read(reveal.device) else { decline(current.id); return }
                current.record = reveal.device
                current.name = device.name.asDeviceName
                current.code = try JoinCode.digits(account: account, commitment: current.commit, answer: current.nonce, head: current.head, nonce: reveal.nonce, record: reveal.device)
                request = current
            }
        } else if let join = joins.first(where: { $0.answer == nil && $0.declined != true && !dismissed.contains($0.id) }) {
            request = Request(id: join.id, platform: join.platform ?? "", commit: join.commit)
            // On the question about the new device it would read like a warning.
            if problem == Self.text(AccountError.onlyDevice) { problem = nil }
        }
    }

    // MARK: Managing

    public func remove(_ device: Device) async {
        if device.isThis { await signOut(); return }
        await manage { try await self.change(.remove, deviceID: device.id, reason: "remove \(device.fullName) from your account") }
    }

    public func newRecoveryCode() async {
        let key = makeRecoveryCode()
        save()
        await manage { try await self.change(.recovery, recoveryKey: key, reason: "make a new recovery code") }
    }
    public func recoveryCodeSaved() {
        recoveryCode = nil
        unsavedCodes = []
        save()
    }

    /// Returns its public key. The code is shown once the list says that it counts, however late we hear that.
    private func makeRecoveryCode() -> Data {
        let code = RecoveryCode(), key = code.key.publicKey
        newCode = code
        unsavedCodes.append(key)
        return key
    }

    public var isOnlyDevice: Bool { log?.devices.count == 1 }

    /// Takes this device off the account. The last one stays, because nothing could open the account again: its owner can only delete it.
    public func signOut() async {
        guard log != nil else { forget(); return }
        problem = nil
        let era = era
        do {
            _ = try await send(.remove, deviceID: id, signedBy: deviceKey, reason: "")
            hasLeft(era)
        } catch AccountError.notOnAccount { hasLeft(era)
        } catch { if era == self.era { problem = Self.text(error) } else { hasLeft(era) } }
    }

    /// The person wanted to leave. The live connection may have heard first that this device isn't on the account any more, and said so: that is no
    /// news to them. Nor is it when they are signing in again already.
    private func hasLeft(_ era: Int) {
        if era == self.era { forget() }
        if phase == .signedOut { problem = nil }
    }

    public func deleteAccount() async {
        guard let account, let id = Data(hex: account) else { return }
        problem = nil
        let era = era
        do {
            let nonce = try await server.challenge()
            let signature = try await viewerKey.sign(server.message("tiptop delete v1", nonce, id), reason: "delete your account")
            try await authorized { try await server.deleteAccount(nonce: nonce, signature: signature) }
            hasLeft(era)
        } catch { if era == self.era, !Self.isCancel(error) { problem = Self.text(error) } }
    }

    /// Whenever the page with them opens. No old answer is shown.
    public func loadWays() async {
        #if DEBUG
        if isPretending { return }
        #endif
        guard phase == .active else { return }
        ways = nil
        await readWays()
    }

    private func readWays() async {
        let era = era, answer = try? await authorized { try await server.signIns() }
        guard era == self.era else { return }
        var known: [Way] = []
        guard let answer else { ways = nil; return }
        for id in Self.names.keys.sorted() { known.append(Way(id: id, role: answer.first { $0.provider == id }.map { $0.made ? .maker : .joined } ?? .none)) }
        ways = known.filter { $0.role == .maker } + known.filter { $0.role == .joined } + known.filter { $0.role == .none }
    }

    /// Asks the owner every time. The devices that were added by it stay.
    public func takeOff(_ way: Way) async {
        guard phase == .active, takingOff == nil, way.role == .joined, let account, let id = Data(hex: account) else { return }
        let era = era
        takingOff = way.id
        problem = nil
        defer { if era == self.era { takingOff = nil } }
        do {
            let nonce = try await server.challenge()
            let signature = try await viewerKey.sign(server.message("tiptop take off v1", nonce, id, Data(way.id.utf8)), reason: "take \(way.name) off your account")
            guard era == self.era else { return }
            do { try await authorized { try await server.takeOff(way.id, nonce: nonce, signature: signature) } }
            // It was off already.
            catch let refusal as AccountServer.Refusal where refusal == .init(status: 404, code: "noSignIn") {}
            if era == self.era, let index = ways?.firstIndex(where: { $0.id == way.id }) { ways?[index].role = .none }
        } catch {
            guard era == self.era, !Self.isCancel(error) else { return }
            // Nobody knows what became of it, so the server is asked.
            await readWays()
            guard era == self.era else { return }
            if error as? AccountServer.Refusal == .init(status: 403, code: "madeAccount") { problem = "\(way.name) made this account, so it stays."
            } else if error as? AccountError == .busy || ways == nil { problem = Self.text(error)
            } else if ways?.contains(where: { $0.id == way.id && $0.role != .none }) == true { problem = AccountError.notDone.localizedDescription }
        }
    }

    private func manage(_ work: () async throws -> Void) async {
        problem = nil
        do { try await work() } catch { if !Self.isCancel(error) { problem = Self.text(error) } }
    }

    private func change(_ action: AccountLog.Action, device: Data? = nil, deviceID: String? = nil, recoveryKey: Data? = nil, reason: String, ifStill isWanted: () -> Bool = { true }) async throws {
        let next = try await send(action, device: device, deviceID: deviceID, recoveryKey: recoveryKey, signedBy: viewerKey, reason: reason, ifStill: isWanted)
        // A look at the server in between may have brought even more.
        if next.entries.count > log?.entries.count ?? 0 { adopt(next) }
    }

    /// Signs one change and sends it. If another device was quicker, signs once more on top of its change. Returns the new list.
    /// `isWanted`: asked once the owner has answered, because the other side may have said no meanwhile. Then nothing is sent.
    private func send(_ action: AccountLog.Action, device: Data? = nil, deviceID: String? = nil, recoveryKey: Data? = nil, signedBy key: any SigningKey, reason: String, ifStill isWanted: () -> Bool = { true }) async throws -> AccountLog {
        let era = era
        var tries = 0, sent: AccountEntry?
        while true {
            try await fetchEntries()
            guard var log, era == self.era else { throw AccountError.notOnAccount }
            // It got there after all, and another change came on top.
            if let sent, log.entries.contains(sent) { return log }
            // It has just left by itself, and that is all its owner wanted.
            if action == .remove, !log.devices.contains(where: { $0.id == deviceID }) { return log }
            // Nothing could open an empty list again, except a recovery code that may never have been saved. Asked on every try, because the others may leave
            // at the same time.
            if action == .remove, log.devices.count == 1 { throw AccountError.onlyDevice }
            let entry = try await log.entry(action, device: device, deviceID: deviceID, recoveryKey: recoveryKey, signedBy: key, reason: reason)
            guard isWanted() else { throw CancellationError() }
            try log.append(entry)
            do {
                sent = entry
                try await deliver(entry, era)
                guard era == self.era else { throw CancellationError() }
                return log
            } catch let refusal as AccountServer.Refusal where refusal.status == 409 && tries < 2 { tries += 1 }
        }
    }

    /// Sends an entry until it is known what became of it: when only the answer got lost, it counts all the same.
    private func deliver(_ entry: AccountEntry, _ era: Int) async throws {
        var mayBeThere = false
        for wait in [0.5, 1, 2, nil] {
            guard era == self.era else { throw CancellationError() }
            do { return try await authorized { try await server.post(entry) } } catch let refusal as AccountServer.Refusal where refusal.status == 409 && mayBeThere {
                if try await server.head().previous == entry.hash { return }
                throw refusal
            } catch where AccountServer.isUnknown(error) {
                guard let wait else { throw error }
                mayBeThere = true
                try await Task.sleep(for: .seconds(wait))
            }
        }
    }

    // MARK: Notifications

    public func lookAgain() { Task { await sync() } }
    public func setPush(_ address: Data, _ service: PushService) async throws -> Bool {
        try await authorized { try await server.setPush(address: address, sandbox: service == .sandbox) }
    }
    public func unsetPush() async throws -> Bool { try await authorized { try await server.unsetPush() } }

    // MARK: Relay

    /// Reaches a device that isn't on this network.
    public func relay(to device: String) async throws -> RelayStream {
        if !server.tokenIsFresh {
            // The same words as when it refuses the relay itself.
            do { try await renew() } catch is AccountServer.Refusal { throw RelayStream.refusal } catch AccountError.server { throw RelayStream.refusal }
        }
        return RelayStream(server.socket("relay?to=\(device)"))
    }

    // MARK: Staying up to date

    private func connect() {
        guard connection == nil, !isUnknownThere else { return }
        connection = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    guard let self else { return }
                    try await renewAndCheckStanding()
                    let socket = server.socket("live")
                    live = socket
                    socket.resume()
                    sayHosting()
                    // Beside the reading, never before it: the system only sees the answer to a ping while something reads.
                    let greeting = Task {
                        try await self.answer(from: socket)
                        guard self.live === socket else { return }
                        self.isConnected = true
                        self.retryDelay = 1
                        await self.sync()
                    }
                    defer { greeting.cancel() }
                    try await listen(to: socket)
                } catch AccountError.notOnAccount where !Task.isCancelled { self?.fail(AccountError.notOnAccount); return
                } catch {}
                guard let self, !Task.isCancelled else { return }
                isConnected = false
                live = nil
                // Spread out, so a restarted server isn't hit by everyone at once.
                try? await Task.sleep(for: .seconds(retryDelay * .random(in: 0.7...1.3)))
                retryDelay = min(retryDelay * 2, 60)
            }
        }
    }

    private func disconnect() {
        connection?.cancel()
        connection = nil
        live?.cancel(with: .goingAway, reason: nil)
        live = nil
        isConnected = false
    }

    /// Closes the connection when it stays silent for 10 seconds.
    private func answer(from socket: URLSessionWebSocketTask) async throws {
        let limit = Task { do { try await Task.sleep(for: .seconds(10)) } catch { return }; socket.cancel(with: .goingAway, reason: nil) }
        defer { limit.cancel() }
        try await ping(socket)
    }

    private func ping(_ socket: URLSessionWebSocketTask) async throws {
        // A stream, not a continuation: when a connection breaks, the system may answer one ping twice, or never.
        let (answers, feed) = AsyncThrowingStream.makeStream(of: Never.self)
        socket.sendPing { error in feed.finish(throwing: error) }
        for try await _ in answers {}
        try Task.checkCancellation()
    }

    private func listen(to socket: URLSessionWebSocketTask) async throws {
        // A sleeping Mac or a changed network leaves a dead connection behind; a ping finds out.
        let pulse = Task { [weak self] in
            while !Task.isCancelled {
                try await Task.sleep(for: .seconds(25))
                try await self?.answer(from: socket)
            }
        }
        // Hints can get lost, and while someone waits for a code every second counts.
        let backup = Task { [weak self] in
            for tick in 1... {
                try await Task.sleep(for: .seconds(2))
                guard let self else { return }
                // The one every minute comes whatever was refused, so that a removal is never heard of later.
                // Not while a slow one still runs: that would ask again at once, also after a no.
                if tick % 30 == 0 || mayLook && !isSyncing && (isBehind || joining != nil || request != nil) { await sync() }
            }
        }
        defer { pulse.cancel(); backup.cancel() }
        while !Task.isCancelled {
            guard case .string(let text) = try await socket.receive(), let hint: AccountServer.Hint = try? Data(text.utf8).decoded() else { continue }
            if let call = hint.call, hosting, call.count <= 64, call.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) {
                called?(RelayStream(server.socket("relay?call=\(call)")))
            }
            // Not awaited, so this keeps reading.
            if hint.changed != nil { Task { await sync() } }
        }
    }

    private func sayHosting() {
        struct Status: Encodable { var hosting: Bool }
        guard let live, let text = try? JSONEncoder().encode(Status(hosting: hosting)) else { return }
        live.send(.string(String(decoding: text, as: UTF8.self))) { _ in }
    }

    /// How long the next look waits by itself after this many refused ones in a row. A hint from the server never waits. The engine has the same numbers.
    static func pause(after refusals: Int) -> Duration {
        refusals < 1 ? .zero : min(.seconds(2 << min(refusals, 5)), .seconds(60))
    }

    /// Whether the wait after the last refused look is over.
    private var mayLook: Bool { refusedAt.map { $0.duration(to: now()) >= Self.pause(after: refusedLooks) } ?? true }

    /// One at a time; asking while it runs makes it go round once more.
    private func sync() async {
        guard !isSyncing else { syncAgain = true; return }
        isSyncing = true
        isBehind = true
        defer { isSyncing = false }
        repeat {
            syncAgain = false
            let era = era, began = Date.now
            var isRefused = false
            defer {
                if era == self.era {
                    // Something may have asked for this one in between. Then the next one comes when it would have come anyway.
                    if !isRefused { (refusedLooks, refusedAt) = (0, nil) } else if mayLook { (refusedLooks, refusedAt) = (refusedLooks + 1, self.now()) }
                }
            }
            do {
                switch phase {
                case .waiting:
                    do { try await checkJoin() } catch where isRecovering {}
                    // Also when their yes was on its way while this device said no.
                    if joining == nil, !isRecovering, !isAskingAgain { takeBack() }
                case .active:
                    try await fetchEntries()
                    // Before the devices, so a new one shows up with its name. Without it everything else still works.
                    do { try await fetchProfile() } catch is AccountServer.Refusal {}
                    let now = try await server.devices()
                    guard era == self.era else { continue }
                    presence = now
                    lastChecked = .now
                    showDevices()
                    let hadRequest = request != nil
                    try await checkRequests()
                    guard era == self.era else { continue }
                    // It only saw that one end. Another device may be waiting behind it, so this look doesn't count and the next one follows at once.
                    if hadRequest, request == nil { syncAgain = true; continue }
                    lastLooked = began
                default: break
                }
                isBehind = false
            } catch let refusal as AccountServer.Refusal where refusal.status == 401 { isRefused = true; _ = try? await renew()
            } catch AccountError.offline {   // the next round will do
            } catch AccountError.busy { isRefused = true
            } catch is AccountServer.Refusal { isRefused = true
            } catch is CancellationError {
            } catch {
                if case AccountError.server = error { isRefused = true }
                if era == self.era { fail(error) }
            }
        } while syncAgain
    }

    // MARK: Name, picture and device names

    public func rename(_ name: String) async { await manage { try await self.edit { $0.name = name.asName } } }
    /// Any picture; nil takes it away.
    public func setPhoto(_ picture: Data?) async {
        guard let picture else { return await manage { try await self.edit { $0.photo = nil } } }
        guard let photo = await Task.detached(operation: { ProfilePhoto.make(from: picture) }).value else { problem = "Tiptop can't read that picture."; return }
        await manage { try await self.edit { $0.photo = photo } }
    }
    /// Changes what the owner's devices call it, everywhere. An empty name gives it back its own.
    public func rename(device id: String, to name: String) async {
        await manage {
            try await self.edit { profile in
                let own = self.log?.devices.first { $0.id == id }?.name.asDeviceName, name = name.asName
                // Those that left the account go too.
                var names = (profile.devices ?? [:]).filter { item in self.log?.devices.contains { $0.id == item.key } == true }
                names[id] = name == own ? nil : name
                profile.devices = names
            }
        }
    }

    private func fetchProfile() async throws {
        let era = era, had = profileVersion, now = try await authorized { try await server.profile(unless: had) }
        guard era == self.era, had == profileVersion else { return }
        if now.version != had {
            // One we can't read is as good as none.
            use(now.body.flatMap(Profile.read) ?? Profile(), version: now.version)
        }
        if now.version == 0, let new = introduction, phase == .active {
            introduction = nil
            var photo: Data?
            if let picture = new.picture { photo = await ProfilePhoto.fetch(picture) }
            guard era == self.era, new.name?.asName != nil || photo != nil else { return }
            // Whatever a person typed meanwhile counts more.
            try? await edit { if $0.name == nil { $0.name = new.name?.asName }; if $0.photo == nil { $0.photo = photo } }
        } else if now.version > 0 { introduction = nil }
    }

    /// Makes one change on top of the newest profile, and again if another device was quicker.
    private func edit(_ change: (inout Profile) -> Void) async throws {
        let era = era
        for attempt in 0... {
            var next = profile
            change(&next)
            if next == profile, profileVersion >= 0 { return }
            let version = max(profileVersion, 0) + 1
            do {
                let body = try JSONEncoder().encode(next)
                try await authorized { try await server.setProfile(body, version: version) }
                guard era == self.era else { return }
                return use(next, version: version)
            } catch let refusal as AccountServer.Refusal where refusal.status == 409 && attempt < 3 {
                let now = try await authorized { try await server.profile(unless: -1) }
                guard era == self.era else { return }
                use(now.body.flatMap(Profile.read) ?? Profile(), version: now.version)
            }
        }
    }

    private func use(_ profile: Profile, version: Int) {
        let renamed = profile.devices != self.profile.devices
        self.profile = profile
        profileVersion = version
        save()
        if renamed { publish() }
    }

    private func fetchEntries() async throws {
        guard var log else { return }
        let new = try await authorized { try await server.entries(after: log.entries.count - 1) }
        guard !new.isEmpty, self.log == log else { return }
        // Checked one by one. What was already verified is never replaced.
        for entry in new {
            try log.append(entry)
            // Even if a later one adds it again. It would know, because it has to ask for that itself.
            guard log.devices.contains(where: { $0.id == id }) else { throw AccountError.notOnAccount }
        }
        adopt(log)
    }

    /// Runs a call again once with a fresh token.
    private func authorized<T>(_ call: () async throws -> T) async throws -> T {
        do { return try await call() } catch let refusal as AccountServer.Refusal where refusal.status == 401 {
            try await renew()
            return try await call()
        }
    }

    @discardableResult
    private func renew() async throws -> AccountServer.Standing {
        let era = era, nonce = try await server.challenge()
        let reply = try await server.renew(device: id, nonce: nonce, signature: deviceKey.sign(server.message("tiptop token v1", nonce), reason: ""))
        guard era == self.era else { throw CancellationError() }
        server.use(reply.token)
        return reply.state
    }

    private func renewAndCheckStanding() async throws {
        do {
            let standing = try await renew()
            if phase == .active, standing != .active { throw AccountError.notOnAccount }
        // Only in the server's own words. A broken proxy in front of it also says no, and that must not make devices forget each other.
        } catch let refusal as AccountServer.Refusal where refusal == .init(status: 401, code: "signIn") { throw AccountError.notOnAccount }
    }

    // MARK: State

    /// Believes a list. A removal must count at once, so this can't fail, even with a full disk.
    private func adopt(_ log: AccountLog) {
        let isNew = phase != .active, left = Set(log.devices.map(\.id)), takesAway = self.log?.devices.contains { !left.contains($0.id) } ?? false
        self.log = log
        account = log.account
        phase = .active
        problem = nil
        requestEnded = false; endReason = nil; refused = nil; mayBeListed = false; onlyCodeHelps = false; notMine = nil; ownStart = nil; hasOldKey = false; needsNewKeys = false
        if let newCode, newCode.key.publicKey == log.recoveryKey { recoveryCode = newCode; self.newCode = nil }
        save(takesAway: takesAway)
        publish()
        connect()
        // Who is online, and who is asking.
        if isNew { Task { await sync() } }
    }

    private func save(takesAway: Bool = false) {
        needsRecoveryCode = recoveryCode == nil && log.map { unsavedCodes.contains($0.recoveryKey) } ?? false
        guard let log else { return }
        do {
            let saved = try JSONEncoder().encode(Saved(server: server.url, account: log.account, entries: log.entries, person: person, unsavedCodes: unsavedCodes.isEmpty ? nil : unsavedCodes,
                                         profile: profileVersion >= 0 ? profile : nil, profileVersion: profileVersion))
            try lists.write(ListName.account, saved, takesAway: takesAway)
        } catch ListError.notYet {} catch { problem = error.localizedDescription }
    }

    private func publish() {
        showDevices()
        trust?((log?.devices ?? []).filter { $0.id != id }.map { var device = $0; device.name = name(of: $0); return device })
    }

    private func name(of device: DeviceRecord) -> String { profile.devices?[device.id] ?? device.name.asDeviceName }

    private func showDevices() {
        devices = (log?.devices ?? []).map { device in
            let now = presence.first { $0.id == device.id }
            return Device(id: device.id, name: name(of: device), ownName: device.name.asDeviceName, platform: device.platform, look: device.look, isThis: device.id == id,
                          isOnline: device.id == id ? isConnected : isConnected && now?.online == true, isHosting: device.id == id ? hosting : now?.hosting == true,
                          lastSeen: now?.lastSeen.map { Date(timeIntervalSince1970: Double($0) / 1000) })
        }
    }

    private func forget() {
        let wasIn = log != nil
        era += 1
        takingBack?.cancel()
        takingBack = nil; refused = nil; mayBeListed = false; onlyCodeHelps = false; notMine = nil; ownStart = nil; ways = nil; takingOff = nil; isUnknownThere = false; needsNewKeys = false
        disconnect()
        server.use(nil)
        // The one with the old key stays until another takes its place, also when a sign-in is broken off.
        if !hasOldKey { try? lists.remove(ListName.account) }
        log = nil; account = nil; provider = nil; person = nil; joining = nil; requestEnded = false; endReason = nil; isRecovering = false; request = nil; presence = []; dismissed = []; recoveryCode = nil; lastChecked = nil; lastLooked = nil
        newCode = nil; unsavedCodes = []; needsRecoveryCode = false; profile = Profile(); profileVersion = -1; introduction = nil
        phase = .signedOut
        publish()
        if wasIn { left?() }
    }

    private func fail(_ error: Error) {
        let text = Self.isCancel(error) ? nil : Self.text(error)
        switch error {
        case AccountError.notOnAccount: forget()
        // It goes on waiting, because its owner may still have the recovery code.
        case AccountError.declined, AccountError.expired:
            let id = joining?.id
            letGoOfRequest(text)
            // The other device may have added this one before that, only nobody here said that the codes match.
            takeBack(id)
            return
        case AccountError.untrustedList where log != nil, AccountError.needsUpdate where log != nil: break   // keep the last good list
        default: if phase != .active { cancelJoining() }
        }
        problem = text
    }

    private func letGoOfRequest(_ reason: String?) {
        // Nor is it shown here as another device that asks.
        if let old = joining?.id { dismissed.insert(old); server.declineAndGo(old) }
        joining = nil
        requestEnded = true; endReason = reason
        phase = .waiting(code: nil)
    }

    private static let notListed = AccountServer.Refusal(status: 403, code: "notOnList")
    private static func isCancel(_ error: Error) -> Bool {
        if case IdentityError.cancelled = error { return true }
        return error is CancellationError
    }
    private static func text(_ error: Error) -> String {
        guard let refusal = error as? AccountServer.Refusal else { return error.localizedDescription }
        let problem: AccountError = switch (refusal.status, refusal.code) {
        case (401, _): .signInFailed
        case (403, "noNewAccounts"): .noAccountHere
        default: .server(refusal.code)
        }
        return problem.localizedDescription
    }

    /// What the ID token says, to show who is signed in. For the eye only; the server decides who it is.
    private struct Claims: Decodable {
        var email, sub, name, picture: String?

        init?(idToken: String) {
            // The test provider's isn't signed.
            if let claims: Claims = try? Data(idToken.utf8).decoded() { self = claims; return }
            let parts = idToken.split(separator: ".")
            guard parts.count == 3 else { return nil }
            var payload = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
            guard let claims: Claims = try? Data(base64Encoded: payload)?.decoded() else { return nil }
            self = claims
        }
    }
}

extension AccountService: NoticeAccount {
    public var isActive: Bool { phase == .active }
    public var requestID: String? { request?.id }
    public var stay: Int { era }
}

public extension AccountService.Device {
    /// With its signed name when that is another one, for when it matters which device this is.
    var fullName: String { name == ownName ? name : "\(name) (\(ownName))" }
}

#if DEBUG
/// For the apps' demo modes: every account screen, without a server.
public extension AccountService {
    enum Scene: String, CaseIterable { case signin, waiting, code, agreed, ended, unsure, onlycode, own, ownonce, ownpairs, ownpaired, ownsame, ownoff, ownfailed, ownmade, ownclosed, request, approve, recovery, unsaved, devices, joined, joinedfailed }

    static func pretend(_ scene: Scene, viewerKey: any SigningKey, deviceKey: any SigningKey, name: String, platform: DeviceRecord.Platform) throws -> AccountService {
        let service = try AccountService(server: URL(string: "http://127.0.0.1:9")!, lists: PlainLists(.temporaryDirectory.appending(path: "tiptop-demo-\(UUID().uuidString)")),
                                         viewerKey: viewerKey, deviceKey: deviceKey, name: name, platform: platform, look: nil)!
        service.show(scene, name: name, platform: platform)
        return service
    }

    func show(_ scene: Scene, name: String, platform: DeviceRecord.Platform) {
        person = "you@example.com"
        profile.name = "Alex Morgan"
        devices = [.init(id: "this", name: name, ownName: name, platform: platform, look: nil, isThis: true, isOnline: true, isHosting: false, lastSeen: nil),
                   .init(id: "air", name: "Travel Mac", ownName: "MacBook Air", platform: .mac, look: "laptop-slim", isThis: false, isOnline: true, isHosting: true, lastSeen: .now),
                   .init(id: "phone", name: "iPhone", ownName: "iPhone", platform: .ios, look: nil, isThis: false, isOnline: false, isHosting: false, lastSeen: .now - 7200)]
        isConnected = true
        request = nil
        recoveryCode = nil
        isPretending = true
        notMine = ("google", "demo")
        ways = [Way(id: "google", role: .maker), Way(id: "apple", role: .none)]
        func own(_ step: OwnStart.Step) { phase = .waiting(code: nil); ownStart = OwnStart(provider: "google", step: step) }
        switch scene {
        case .signin: phase = .signedOut; devices = []; person = nil; profile = Profile()
        case .waiting: phase = .waiting(code: nil)
        case .code: phase = .waiting(code: "402917")
        case .agreed: phase = .waiting(code: "402917"); hasAgreed = true
        case .ended: phase = .waiting(code: nil); requestEnded = true
        case .unsure: phase = .waiting(code: nil); requestEnded = true; mayBeListed = true
        case .onlycode: phase = .waiting(code: nil); requestEnded = true; onlyCodeHelps = true; notMine = nil
        case .own: own(.asks)
        case .ownonce: own(.onceMore)
        case .ownpairs: own(.onceMore); ownStart?.losesPairings = true
        case .ownpaired: own(.onceMore); ownStart?.isNewDevice = true; ownStart?.lostPairings = true
        case .ownsame: own(.sameAccount)
        case .ownoff: own(.takingOff); requestEnded = true; mayBeListed = true
        case .ownfailed: own(.failed(AccountError.offline.localizedDescription))
        case .ownmade: own(.madeAccount)
        case .ownclosed: own(.noNewAccounts)
        case .request: phase = .active; request = Request(id: "demo", platform: "ios")
        case .approve: phase = .active; request = Request(id: "demo", platform: "ios", name: "New iPhone", code: "402917")
        case .recovery: phase = .active; recoveryCode = RecoveryCode()
        case .unsaved: phase = .active; needsRecoveryCode = true
        case .devices: phase = .active
        case .joined, .joinedfailed:
            phase = .active
            ways = [Way(id: "google", role: .maker), Way(id: "apple", role: .joined)]
            if scene == .joinedfailed { problem = AccountError.notDone.localizedDescription }
        }
    }
}
#endif
