import Foundation
import Network
import Testing
@testable import RemoteKit

/// "Start your own", "Ways to sign in" and a viewer key that was made anew, against a pretend server that says what a test needs.
@MainActor @Suite(.timeLimit(.minutes(2)))
struct OwnAccountTests {
    /// One pretend device. Its folder and its keys outlive the app.
    @MainActor final class Machine {
        let folder = URL.temporaryDirectory.appending(path: "tiptop-tests/\(UUID().uuidString)")
        var deviceKey = SoftwareKey(), viewerKey = SoftwareKey()
        /// Paired by hand, in both directions.
        let hosts: PeerStore, devices: PeerStore
        /// The next tries to make new keys fail.
        var keyFailures = 0
        /// The same, but the new ones count already.
        var lateFailures = 0
        let owner = Owner()
        private(set) var trusted: [DeviceRecord]?
        private(set) var account: AccountService!
        private let server: PretendServer
        private var disk: Disk?

        init(_ server: PretendServer) throws { self.server = server; hosts = try temporaryStore(); devices = try temporaryStore(); try open() }
        var id: String { Peer.id(of: deviceKey.publicKey) }
        var file: URL { folder.appending(path: ListName.account) }
        var record: Data { get throws { try JSONEncoder().encode(DeviceRecord(viewerKey: viewerKey.publicKey, deviceKey: deviceKey.publicKey, name: "Mine", platform: .mac)) } }
        /// As if the app was quit and opened again.
        func open() throws {
            account?.pause()
            disk?.quit()
            let disk = Disk(folder)
            self.disk = disk
            trusted = nil
            let keys = DeviceKeys(viewer: AskingKey(key: viewerKey, owner: owner), device: deviceKey) { [unowned self] in
                let new = (viewer: SoftwareKey(), device: SoftwareKey())
                return .init(viewer: new.viewer, device: new.device) { counts in
                    (self.viewerKey, self.deviceKey) = new
                    counts()
                    if self.lateFailures > 0 { self.lateFailures -= 1; throw IdentityError.keychain(-1) }
                }
            }
            account = try #require(try AccountService(server: server.url, lists: disk, viewerKey: keys.viewer, deviceKey: keys.device, name: "Mine", platform: .mac, look: nil))
            account.makeNewKeys = { [unowned self] in
                try keys.renew {
                    try hosts.removeAll(); try devices.removeAll()
                    if keyFailures > 0 { keyFailures -= 1; throw IdentityError.keychain(-1) }
                }
            }
            account.hasPairings = { [unowned self] in !hosts.all.isEmpty || !devices.all.isEmpty }
            account.trust = { [weak self] in self?.trusted = $0 }
            account.start()
        }
    }

    /// Whoever is asked for the biometric.
    final class Owner: @unchecked Sendable {
        private let lock = NSLock()
        private var no = false, count = 0
        /// How often they were asked.
        var asked: Int { lock.withLock { count } }
        func ask() -> Bool { lock.withLock { count += 1; return !no } }
        var saysNotNow: Bool { get { lock.withLock { no } } set { lock.withLock { no = newValue } } }
    }
    private struct AskingKey: SigningKey {
        let key: SoftwareKey, owner: Owner
        var publicKey: Data { key.publicKey }
        func sign(_ message: Data, reason: String) async throws -> Data {
            guard owner.ask() else { throw IdentityError.cancelled }
            return try await key.sign(message, reason: reason)
        }
    }

    /// What one run of the app can save. An answer that comes after it was quit changes nothing any more.
    private final class Disk: Lists, @unchecked Sendable {
        private let lists: PlainLists, lock = NSLock()
        private var isOver = false
        init(_ folder: URL) { lists = PlainLists(folder) }
        func quit() { lock.withLock { isOver = true } }
        var isUnsaved: Bool { lists.isUnsaved }
        func read(_ name: String) throws -> Data? { try lists.read(name) }
        func write(_ name: String, _ data: Data, takesAway: Bool) throws { try lock.withLock { if !isOver { try lists.write(name, data, takesAway: takesAway) } } }
        func remove(_ name: String) throws { try lock.withLock { if !isOver { try lists.remove(name) } } }
    }

    let server: PretendServer
    let google = AccountService.Provider(id: "google") { _ in .init(idToken: "{}") }
    let other = Other()

    init() async throws { server = try await PretendServer() }

    /// Somebody else's computer, on an account of its own.
    struct Other {
        let viewerKey = SoftwareKey(), deviceKey = SoftwareKey(), code = RecoveryCode()
        var record: Data { get throws { try JSONEncoder().encode(DeviceRecord(viewerKey: viewerKey.publicKey, deviceKey: deviceKey.publicKey, name: "Other", platform: .mac)) } }
        func start(_ account: String) async throws -> AccountLog {
            var log = AccountLog(account: account)
            try log.append(try await log.entry(.start, device: record, recoveryKey: code.key.publicKey, signedBy: viewerKey))
            return log
        }
    }

    private func until(_ what: String, seconds: Double = 15, _ check: () -> Bool) async throws {
        let end = Date.now + seconds
        while !check() {
            guard Date.now < end else { Issue.record("never happened: \(what)"); throw CancellationError() }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Its sign-in led to the other's account, and it waits there.
    private func waiting() async throws -> Machine {
        server.set { $0.canLeave = true }
        server.put(try await other.start(server.leadsTo))
        let mine = try Machine(server)
        await mine.account.signIn(google)
        try #require(mine.account.phase == .waiting(code: nil), "\(mine.account.problem ?? "")")
        return mine
    }

    // MARK: Start your own

    @Test func leavesTheOtherAccountAndStartsANewOne() async throws {
        let mine = try await waiting(), theirs = server.leadsTo, before = server.list(theirs)
        #expect(mine.account.canStartOwn && server.signIns.last?.insteadOf == nil)
        mine.account.openOwnStart()
        #expect(mine.account.ownStart == .init(provider: "google", step: .asks) && server.signIns.count == 1, "The link alone does nothing")
        await mine.account.startOwn(google)
        #expect(server.signIns.count == 2 && server.signIns.last?.insteadOf == theirs)
        #expect(mine.account.phase == .active && mine.account.recoveryCode != nil && mine.account.ownStart == nil && !mine.account.canStartOwn)
        #expect(server.leadsTo != theirs && server.list(server.leadsTo)?.devices.map(\.id) == [mine.id])
        #expect(server.list(theirs) == before, "Nothing changes on the other list")
        #expect(mine.trusted == [])
    }

    @Test func anOlderServerOffersNothing() async throws {
        server.put(try await other.start(server.leadsTo))
        let mine = try Machine(server)
        await mine.account.signIn(google)
        #expect(mine.account.phase == .waiting(code: nil) && !mine.account.canStartOwn)
        mine.account.openOwnStart()
        #expect(mine.account.ownStart == nil)
    }

    @Test func cancellingGoesBackWithoutAWord() async throws {
        let mine = try await waiting()
        mine.account.openOwnStart()
        await mine.account.startOwn(.init(id: "google") { _ in throw IdentityError.cancelled })
        #expect(mine.account.ownStart?.step == .asks && mine.account.problem == nil && server.signIns.count == 1)
        // Another way to sign in wouldn't free this one.
        await mine.account.startOwn(.init(id: "apple") { _ in .init(idToken: "{}") })
        #expect(server.signIns.count == 1)
        mine.account.closeOwnStart()
        #expect(mine.account.ownStart == nil && mine.account.phase == .waiting(code: nil) && mine.account.canStartOwn)
        #expect(mine.account.requestEnded, "They said that it isn't theirs, so nobody there may add this device any more")
    }

    @Test(arguments: [
        ("403 madeAccount", AccountService.OwnStart.Step.madeAccount, true), ("403 noNewAccounts", .noNewAccounts, false),
        ("429 busy", .failed(AccountError.busy.localizedDescription), true), ("401 token", .failed(AccountError.signInFailed.localizedDescription), true),
    ])
    func everyNoHasItsWords(answer: String, step: AccountService.OwnStart.Step, isOfferedAgain: Bool) async throws {
        let mine = try await waiting(), theirs = server.leadsTo
        server.set { $0.refusal = answer }
        mine.account.openOwnStart()
        await mine.account.startOwn(google)
        #expect(mine.account.ownStart?.step == step && mine.account.phase == .waiting(code: nil) && server.leadsTo == theirs)
        mine.account.closeOwnStart()
        #expect(mine.account.canStartOwn == isOfferedAgain && mine.account.problem == nil)
    }

    @Test func aServerThatDoesNotKnowTheQuestionChangesNothing() async throws {
        let mine = try await waiting()
        server.set { $0.ignoresInsteadOf = true }
        mine.account.openOwnStart()
        await mine.account.startOwn(google)
        #expect(mine.account.ownStart?.step == .sameAccount && mine.account.phase == .waiting(code: nil) && !mine.account.canStartOwn)
    }

    @Test func withoutANetworkItStaysThere() async throws {
        let mine = try await waiting()
        mine.account.openOwnStart()
        server.set { $0.drops = "POST challenge" }
        await mine.account.startOwn(google)
        #expect(mine.account.ownStart?.step == .failed(AccountError.offline.localizedDescription) && mine.account.phase == .waiting(code: nil) && server.signIns.count == 1)
        server.set { $0.drops = nil }
        await mine.account.startOwn(google)
        #expect(mine.account.phase == .active)
    }

    /// The server did it, or not. Only signing in again tells.
    @Test(arguments: [nil, "500 broken"]) func aLostAnswerSignsOut(refusal: String?) async throws {
        let mine = try await waiting(), theirs = server.leadsTo
        mine.account.openOwnStart()
        server.set { $0.refusal = refusal; $0.drops = refusal == nil ? "POST signin" : nil }
        await mine.account.startOwn(google)
        #expect(mine.account.phase == .signedOut && mine.account.ownStart == nil && !mine.account.canStartOwn)
        #expect(mine.account.problem == (refusal == nil ? AccountError.offline : .server("broken")).localizedDescription)
        #expect((server.leadsTo == theirs) == (refusal != nil))
        guard refusal == nil else { return }
        server.set { $0.drops = nil }
        await mine.account.signIn(google)
        #expect(mine.account.phase == .active && mine.account.problem == nil)
    }

    private func sayYes(_ theirs: String, to mine: Machine) async throws {
        var list = try #require(server.list(theirs))
        try list.append(try await list.entry(.add, device: mine.record, signedBy: other.viewerKey))
        server.put(list)
    }

    /// Somebody there had said yes already. It is off that list before they sign in, once, and stays the device that it was.
    @Test func leavesTheOtherListFirst() async throws {
        let mine = try await waiting(), theirs = server.leadsTo, id = mine.id
        try await sayYes(theirs, to: mine)
        mine.account.openOwnStart()
        await mine.account.startOwn(google)
        #expect(mine.account.phase == .active && server.signIns.count == 2 && mine.id == id)
        #expect(server.list(theirs)?.devices.map(\.id) == [Peer.id(of: other.deviceKey.publicKey)])
    }

    /// The yes comes while they sign in. That account could do it over and over, so this device becomes another one.
    private func addedMeanwhile(_ mine: Machine) async throws {
        let theirs = server.leadsTo
        mine.account.openOwnStart()
        await mine.account.startOwn(.init(id: "google") { _ in try await sayYes(theirs, to: mine); return .init(idToken: "{}") })
    }

    @Test(arguments: [true, false]) func afterAYesInTheMiddleItIsANewDevice(hasPairings: Bool) async throws {
        let mine = try await waiting(), theirs = server.leadsTo, old = (id: mine.id, viewer: mine.viewerKey.publicKey, device: mine.deviceKey.publicKey), asked = server.joins
        if hasPairings {
            _ = try mine.hosts.trust(key: SoftwareKey().publicKey, name: "Paired Mac")
            _ = try mine.devices.trust(key: SoftwareKey().publicKey, name: "Paired iPhone")
        }
        try await addedMeanwhile(mine)
        try await until("it is off that list") { mine.account.ownStart?.step == .onceMore }
        #expect(server.list(theirs)?.devices.map(\.id) == [Peer.id(of: other.deviceKey.publicKey)] && server.leadsTo == theirs)
        // Nothing is given up before the person goes on, also when they look away in between.
        #expect(mine.account.ownStart?.losesPairings == hasPairings && mine.account.ownStart?.isNewDevice == false && mine.id == old.id && mine.hosts.all.isEmpty != hasPairings)
        mine.account.closeOwnStart()
        #expect(mine.account.phase == .waiting(code: nil) && mine.account.canStartOwn)
        mine.account.openOwnStart()
        #expect(mine.account.ownStart?.step == .onceMore && mine.account.ownStart?.losesPairings == hasPairings)

        // The keys can't be made: nobody is asked at Google with the old ones.
        mine.keyFailures = 1
        await mine.account.startOwn(google)
        if case .failed = mine.account.ownStart?.step {} else { Issue.record("\(String(describing: mine.account.ownStart))") }
        #expect(server.signIns.count == 2 && mine.id == old.id)

        // They press again, and change their mind at Google. The old keys are gone by then.
        await mine.account.startOwn(.init(id: "google") { _ in throw IdentityError.cancelled })
        #expect(mine.id != old.id && mine.viewerKey.publicKey != old.viewer && mine.deviceKey.publicKey != old.device && mine.hosts.all.isEmpty && mine.devices.all.isEmpty)
        #expect(mine.account.ownStart?.step == .onceMore && mine.account.ownStart?.lostPairings == hasPairings && mine.account.ownStart?.isNewDevice == true)
        // The app comes back from the background: the server doesn't know the new device, and may not sign it out.
        mine.account.pause(); mine.account.resume()
        try await Task.sleep(for: .milliseconds(200))
        #expect(mine.account.phase == .waiting(code: nil) && server.joins == asked, "Nobody there hears of the new keys")
        await mine.account.startOwn(google)
        #expect(mine.account.phase == .active && server.leadsTo != theirs && server.list(server.leadsTo)?.devices.map(\.id) == [mine.id])
        // And it stays that one.
        try mine.open()
        #expect(mine.account.phase == .active)
    }

    /// The app is closed, and the account puts the old keys on its list, again and again. They can still say that it isn't theirs.
    @Test(arguments: [true, false]) func addedWhileTheAppWasClosed(againAndAgain: Bool) async throws {
        let mine = try await waiting(), theirs = server.leadsTo, old = mine.id
        mine.account.pause()
        try await sayYes(theirs, to: mine)
        try mine.open()
        // Google leads there, but Apple made it.
        server.set { $0.ways = [("apple", true), ("google", false)]; if againAndAgain { $0.holds = "POST token" } }
        async let signedIn: Void = mine.account.signIn(google)
        if againAndAgain {
            try await until("it is off that list") { server.list(theirs)?.devices.count == 1 }
            try await sayYes(theirs, to: mine)
            server.release()
        }
        await signedIn
        #expect(mine.account.phase == .waiting(code: nil) && mine.account.problem == nil && mine.account.canStartOwn)
        #expect(mine.account.requestEnded == againAndAgain && !mine.account.onlyCodeHelps)
        let list = server.list(theirs), asked = server.joins
        mine.account.openOwnStart()
        #expect(mine.account.ownStart?.step == .onceMore && mine.id == old, "Told first, and nothing has happened yet")
        await mine.account.startOwn(google)
        #expect(mine.account.phase == .active && mine.id != old && server.leadsTo != theirs && server.joins == asked)
        #expect(server.list(theirs) == list && server.list(server.leadsTo)?.devices.map(\.id) == [mine.id])
    }

    /// Also when the server doesn't say who made it.
    @Test(arguments: [[("google", true), ("apple", false)], nil] as [[(String, Bool)]?]) func whoMadeTheAccountGetsNoOffer(ways: [(String, Bool)]?) async throws {
        let mine = try await waiting(), theirs = server.leadsTo
        try await sayYes(theirs, to: mine)
        try mine.open()
        server.set { $0.ways = ways }
        await mine.account.signIn(google)
        #expect(mine.account.phase == .waiting(code: nil) && !mine.account.requestEnded && !mine.account.canStartOwn)
        mine.account.openOwnStart()
        #expect(mine.account.ownStart == nil && server.list(theirs)?.devices.count == 1)
    }

    /// Alone on that list with a viewer key that is gone. The recovery code there isn't theirs, so the link is the only way on.
    @Test func whereOnlyTheCodeHelpsTheLinkIsThereToo() async throws {
        let mine = try await waiting(), theirs = server.leadsTo, old = mine.id
        try await sayYes(theirs, to: mine)
        var list = try #require(server.list(theirs))
        try list.append(try await list.entry(.remove, deviceID: Peer.id(of: other.deviceKey.publicKey), signedBy: other.deviceKey))
        server.put(list)
        server.set { $0.ways = [("apple", true)] }
        mine.viewerKey = SoftwareKey()
        try mine.open()
        await mine.account.signIn(google)
        #expect(mine.account.onlyCodeHelps && mine.account.canStartOwn)
        mine.account.openOwnStart()
        #expect(mine.account.ownStart?.step == .onceMore)
        await mine.account.startOwn(google)
        #expect(mine.account.phase == .active && !mine.account.onlyCodeHelps && mine.id != old && server.leadsTo != theirs && server.list(theirs) == list)
    }

    @Test func backWithNewKeysSignsOut() async throws {
        let mine = try await waiting()
        try await addedMeanwhile(mine)
        try await until("it is off that list") { mine.account.ownStart?.step == .onceMore }
        await mine.account.startOwn(.init(id: "google") { _ in throw IdentityError.cancelled })
        mine.account.closeOwnStart()
        #expect(mine.account.phase == .signedOut && mine.account.problem == nil && mine.account.ownStart == nil)
    }

    /// The keychain fails after the new keys count. The app knows itself by them from then on, and nobody is asked at Google before it is done.
    @Test func afterAHalfFailureItIsTheNewDevice() async throws {
        let mine = try await waiting(), old = mine.id
        try await addedMeanwhile(mine)
        try await until("it is off that list") { mine.account.ownStart?.step == .onceMore }
        mine.lateFailures = 1
        await mine.account.startOwn(google)
        guard case .failed = mine.account.ownStart?.step else { Issue.record("\(String(describing: mine.account.ownStart))"); return }
        let second = mine.id
        #expect(server.signIns.count == 2 && second != old && mine.account.ownStart?.isNewDevice == true)
        await mine.account.startOwn(google)
        #expect(mine.id != second && mine.account.phase == .active && server.list(server.leadsTo)?.devices.map(\.id) == [mine.id])
    }

    /// They agreed, typed a code that was wrong, and then say that it isn't their account while the server stumbles.
    @Test func theNoComesBeforeEverythingThatCanFail() async throws {
        let mine = try await waiting()
        await mine.account.recover(with: RecoveryCode())
        #expect(mine.account.problem == AccountError.wrongRecoveryCode.localizedDescription)
        server.set { $0.drops = "GET entries?after=-1" }
        mine.account.openOwnStart()
        await mine.account.startOwn(google)
        #expect(server.signIns.count == 1, "Google hasn't opened")
        #expect(mine.account.requestEnded && !mine.account.hasAgreed && mine.account.canStartOwn)
        server.set { $0.drops = nil }
        await mine.account.startOwn(google)
        #expect(mine.account.phase == .active && server.signIns.last?.insteadOf != nil)
    }

    /// Somebody added it and then left. Nobody could open that list again without it, so the list stays, and this device goes on as a new one.
    @Test func aloneOnThatListItLeavesTheListAsItIs() async throws {
        let mine = try await waiting(), theirs = server.leadsTo, id = mine.id
        try await sayYes(theirs, to: mine)
        var list = try #require(server.list(theirs))
        try list.append(try await list.entry(.remove, deviceID: Peer.id(of: other.deviceKey.publicKey), signedBy: other.deviceKey))
        server.put(list)
        mine.account.openOwnStart()
        await mine.account.startOwn(google)
        try await until("it knows") { mine.account.ownStart?.step == .onceMore }
        #expect(server.signIns.count == 1 && mine.id == id, "Google hasn't opened yet")
        await mine.account.startOwn(google)
        #expect(mine.id != id && mine.account.phase == .active && server.leadsTo != theirs && server.list(theirs) == list)
    }

    /// Alone on that list, "Back" ends on the page that waits, also when it isn't known yet that nobody else is there. Nothing is taken over.
    @Test(arguments: [true, false]) func backWhenAloneThereEnds(isEarly: Bool) async throws {
        let mine = try await waiting(), theirs = server.leadsTo, id = mine.id
        mine.account.openOwnStart()
        if isEarly {
            await mine.account.startOwn(.init(id: "google") { _ in
                try await leaveAlone(mine, on: theirs)
                server.set { $0.holds = "GET entries?after=-1" }
                return .init(idToken: "{}")
            })
            #expect(mine.account.ownStart?.step == .takingOff)
            mine.account.closeOwnStart()
            // Pressed again before the answer is there, it doesn't offer new keys yet.
            mine.account.openOwnStart()
            #expect(mine.account.ownStart?.step == .takingOff)
            mine.account.closeOwnStart()
            server.release()
        } else {
            try await leaveAlone(mine, on: theirs)
            await mine.account.startOwn(google)
            try await until("it knows") { mine.account.ownStart?.step == .onceMore }
            mine.account.closeOwnStart()
        }
        let list = server.list(theirs)
        try await until("it doesn't go on trying") { !mine.account.mayBeListed }
        // Also when news comes from the server.
        mine.account.lookAgain()
        try await Task.sleep(for: .milliseconds(300))
        #expect(mine.account.phase == .waiting(code: nil) && mine.account.requestEnded && !mine.account.mayBeListed && mine.account.canStartOwn && mine.account.problem == nil)
        #expect(server.list(theirs) == list && mine.id == id && mine.account.recoveryCode == nil)
        mine.account.openOwnStart()
        #expect(mine.account.ownStart?.step == .onceMore)
        await mine.account.startOwn(google)
        #expect(mine.account.phase == .active && mine.id != id && server.leadsTo != theirs && server.list(theirs) == list)
    }

    /// The other adds this device and leaves.
    private func leaveAlone(_ mine: Machine, on theirs: String) async throws {
        try await sayYes(theirs, to: mine)
        var list = try #require(server.list(theirs))
        try list.append(try await list.entry(.remove, deviceID: Peer.id(of: other.deviceKey.publicKey), signedBy: other.deviceKey))
        server.put(list)
    }

    /// Alone on a list that nobody here agreed to: nobody is asked, it stays as it is, and the way to an own account is open.
    @Test(arguments: [true, false]) func aloneOnAListItTakesNothingOver(bySignIn: Bool) async throws {
        let mine = try await waiting(), theirs = server.leadsTo, id = mine.id
        server.set { $0.ways = [("apple", true), ("google", false)] }
        try await leaveAlone(mine, on: theirs)
        let list = server.list(theirs)
        if bySignIn {
            try mine.open()
            await mine.account.signIn(google)
        } else {
            mine.account.openOwnStart()
            await mine.account.startOwn(google)
            try await until("it knows") { mine.account.ownStart?.step == .onceMore }
            mine.account.closeOwnStart()
            try #require(mine.account.requestEnded && !mine.account.onlyCodeHelps)
            await mine.account.askAgain()
        }
        #expect(mine.account.phase == .waiting(code: nil) && mine.account.onlyCodeHelps && !mine.account.mayBeListed && mine.account.canStartOwn && mine.account.problem == nil)
        #expect(mine.owner.asked == 0 && server.list(theirs) == list && mine.id == id && mine.account.recoveryCode == nil)
        mine.account.openOwnStart()
        #expect(mine.account.ownStart?.step == .onceMore)
        await mine.account.startOwn(google)
        #expect(mine.account.phase == .active && mine.id != id && server.leadsTo != theirs && server.list(theirs) == list)
    }

    /// A "no" after they had added this device, and then they left: it stops trying and takes nothing over. "Ask again" and "Start your own" go on.
    @Test(arguments: [true, false]) func aNoWhenAloneThereEnds(asksAgain: Bool) async throws {
        let mine = try await waiting(), theirs = server.leadsTo, id = mine.id
        server.set { $0.ways = [("apple", true), ("google", false)] }
        try await leaveAlone(mine, on: theirs)
        let list = server.list(theirs)
        // As long as the list can't be read, it goes on.
        server.set { $0.drops = "GET entries?after=-1" }
        mine.account.refuse()
        try await Task.sleep(for: .milliseconds(300))
        #expect(mine.account.mayBeListed)
        server.set { $0.drops = nil }
        try await until("it doesn't go on trying") { mine.account.requestEnded && !mine.account.mayBeListed }
        mine.account.lookAgain()
        try await Task.sleep(for: .milliseconds(300))
        #expect(mine.account.phase == .waiting(code: nil) && !mine.account.mayBeListed && !mine.account.onlyCodeHelps && mine.account.problem == nil)
        #expect(mine.owner.asked == 0 && server.list(theirs) == list && mine.id == id)
        if asksAgain {
            await mine.account.askAgain()
            #expect(mine.account.onlyCodeHelps && mine.account.canStartOwn && mine.owner.asked == 0 && server.list(theirs) == list)
        } else {
            mine.account.openOwnStart()
            await mine.account.startOwn(google)
            try await until("it knows") { mine.account.ownStart?.step == .onceMore }
            #expect(mine.id == id)
            await mine.account.startOwn(google)
            #expect(mine.account.phase == .active && mine.id != id && server.leadsTo != theirs && server.list(theirs) == list)
        }
    }

    /// The same with a code made here that nobody has seen: nobody is asked before the press, and then it ends on their account.
    @Test func aNoAfterALostRecoveryKeepsTheAccount() async throws {
        let mine = try await waiting(), theirs = server.leadsTo, id = mine.id
        server.set { $0.drops = "GET entries?after=-1" }
        await mine.account.recover(with: other.code)
        try #require(server.list(theirs)?.devices.map(\.id) == [id])
        server.set { $0.drops = nil }
        let list = server.list(theirs), asked = mine.owner.asked
        mine.account.refuse()
        try await until("it doesn't go on trying") { mine.account.requestEnded && !mine.account.mayBeListed }
        mine.account.lookAgain()
        try await Task.sleep(for: .milliseconds(300))
        #expect(mine.account.phase == .waiting(code: nil) && !mine.account.mayBeListed && mine.owner.asked == asked && server.list(theirs) == list)
        mine.account.openOwnStart()
        await mine.account.startOwn(google)
        try await until("it is on the account") { mine.account.phase == .active }
        #expect(mine.id == id && server.leadsTo == theirs && mine.account.recoveryCode != nil)
    }

    /// Whoever made the account with this sign-in has it back. Without an answer nothing is taken over and nothing is offered.
    @Test(arguments: [true, false]) func aloneOnItsOwnList(isKnown: Bool) async throws {
        let mine = try await waiting(), theirs = server.leadsTo, id = mine.id
        server.set { $0.ways = isKnown ? [("google", true), ("apple", false)] : nil }
        try await leaveAlone(mine, on: theirs)
        let list = server.list(theirs)
        try mine.open()
        await mine.account.signIn(google)
        if isKnown {
            #expect(mine.account.phase == .active && mine.account.recoveryCode != nil && mine.id == id && server.leadsTo == theirs)
        } else {
            #expect(mine.account.phase == .waiting(code: nil) && mine.account.onlyCodeHelps && !mine.account.canStartOwn)
            #expect(mine.owner.asked == 0 && server.list(theirs) == list)
        }
    }

    /// The answer to whose account it is gets lost: nothing is taken over, it says so, and trying again helps.
    @Test(arguments: [true, false]) func aloneWithoutAnAnswerTheyTryAgain(bySignIn: Bool) async throws {
        let mine = try await waiting(), theirs = server.leadsTo, id = mine.id
        server.set { $0.ways = [("apple", !bySignIn), ("google", bySignIn)] }
        try await leaveAlone(mine, on: theirs)
        let list = server.list(theirs)
        if bySignIn { try mine.open() } else {
            mine.account.openOwnStart()
            await mine.account.startOwn(google)
            try await until("it knows") { mine.account.ownStart?.step == .onceMore }
            mine.account.closeOwnStart()
        }
        server.set { $0.drops = "GET signins" }
        if bySignIn { await mine.account.signIn(google) } else { await mine.account.askAgain() }
        #expect(mine.account.problem == AccountError.offline.localizedDescription && !mine.account.onlyCodeHelps && !mine.account.mayBeListed)
        #expect(mine.account.phase == (bySignIn ? .signedOut : .waiting(code: nil)) && mine.account.requestEnded == !bySignIn)
        #expect(mine.owner.asked == 0 && server.list(theirs) == list && mine.id == id)
        server.set { $0.drops = nil }
        if bySignIn {
            await mine.account.signIn(google)
            #expect(mine.account.phase == .active && mine.account.recoveryCode != nil && mine.id == id && server.leadsTo == theirs)
        } else {
            await mine.account.askAgain()
            #expect(mine.account.onlyCodeHelps && mine.account.canStartOwn && mine.owner.asked == 0 && server.list(theirs) == list)
        }
    }

    /// Only the right code makes such a list theirs.
    @Test func aloneOnAListTheRightCodeTakesIt() async throws {
        let mine = try await waiting(), theirs = server.leadsTo, id = mine.id
        try await leaveAlone(mine, on: theirs)
        let list = server.list(theirs)
        try mine.open()
        await mine.account.signIn(google)
        await mine.account.recover(with: RecoveryCode())
        #expect(mine.account.problem == AccountError.wrongRecoveryCode.localizedDescription && mine.account.onlyCodeHelps)
        #expect(mine.owner.asked == 0 && server.list(theirs) == list)
        await mine.account.recover(with: other.code)
        #expect(mine.account.phase == .active && mine.account.recoveryCode != nil && mine.id == id && server.leadsTo == theirs)
        #expect(server.list(theirs)?.devices.map(\.id) == [id] && server.list(theirs)?.recoveryKey == mine.account.recoveryCode?.key.publicKey)
    }

    /// They typed the code of that account, and only the answer was missing. Then it is theirs, and nothing is given up.
    @Test func afterALostRecoveryItKeepsTheAccount() async throws {
        let mine = try await waiting(), theirs = server.leadsTo, id = mine.id
        server.set { $0.drops = "GET entries?after=-1" }
        await mine.account.recover(with: other.code)
        try #require(mine.account.phase == .waiting(code: nil) && server.list(theirs)?.devices.map(\.id) == [mine.id])
        server.set { $0.drops = nil }
        mine.account.openOwnStart()
        await mine.account.startOwn(google)
        try await until("it is on the account") { mine.account.phase == .active }
        #expect(mine.id == id && server.leadsTo == theirs && server.signIns.count == 1 && mine.account.recoveryCode != nil)
    }

    /// The same where new keys were due already, because it was on that list before without a yes here. It looks first, however long that takes.
    @Test(arguments: [true, false]) func afterALostRecoveryItLooksBeforeNewKeys(isAlone: Bool) async throws {
        let mine = try await waiting(), theirs = server.leadsTo, id = mine.id
        server.set { $0.ways = [("apple", true), ("google", false)] }
        if isAlone { try await leaveAlone(mine, on: theirs) } else { try await sayYes(theirs, to: mine) }
        try mine.open()
        await mine.account.signIn(google)
        try #require(mine.account.phase == .waiting(code: nil) && mine.account.canStartOwn && mine.account.onlyCodeHelps == isAlone)
        server.set { $0.drops = "POST entries" }
        await mine.account.recover(with: other.code)
        try #require(mine.account.phase == .waiting(code: nil) && server.list(theirs)?.devices.map(\.id) == [id] && server.list(theirs)?.recoveryKey != other.code.key.publicKey)
        server.set { $0.drops = "GET entries?after=-1" }
        mine.account.openOwnStart()
        #expect(mine.account.ownStart?.step == .takingOff)
        try await Task.sleep(for: .milliseconds(300))
        #expect(mine.account.ownStart?.step == .takingOff && mine.account.mayBeListed)
        server.set { $0.drops = nil }
        try await until("it is on the account") { mine.account.phase == .active }
        #expect(mine.id == id && server.leadsTo == theirs && mine.account.recoveryCode != nil)
        #expect(server.list(theirs)?.recoveryKey == mine.account.recoveryCode?.key.publicKey)
    }

    /// A wrong code changes nothing about that: the press gets to the new keys, and to an own account.
    @Test(arguments: [true, false]) func afterAWrongCodeItGoesOn(isAlone: Bool) async throws {
        let mine = try await waiting(), theirs = server.leadsTo, id = mine.id
        server.set { $0.ways = [("apple", true), ("google", false)] }
        if isAlone { try await leaveAlone(mine, on: theirs) } else { try await sayYes(theirs, to: mine) }
        try mine.open()
        await mine.account.signIn(google)
        let list = server.list(theirs)
        await mine.account.recover(with: RecoveryCode())
        try #require(mine.account.problem == AccountError.wrongRecoveryCode.localizedDescription && mine.account.canStartOwn)
        mine.account.openOwnStart()
        try await until("it gets to the new keys") { mine.account.ownStart?.step == .onceMore }
        #expect(mine.id == id && !mine.account.mayBeListed)
        await mine.account.startOwn(google)
        #expect(mine.account.phase == .active && mine.id != id && server.leadsTo != theirs && server.list(theirs) == list)
    }

    /// "Not now" to that question, then "Back": it doesn't go on trying, and the next press asks again.
    @Test func notNowToTheirOwnListEnds() async throws {
        let mine = try await waiting(), theirs = server.leadsTo, id = mine.id
        server.set { $0.drops = "GET entries?after=-1" }
        await mine.account.recover(with: other.code)
        try #require(server.list(theirs)?.devices.map(\.id) == [mine.id])
        server.set { $0.drops = nil }
        let list = server.list(theirs)
        mine.owner.saysNotNow = true
        mine.account.openOwnStart()
        await mine.account.startOwn(google)
        try await until("they said not now") { mine.account.ownStart?.step == .asks }
        mine.account.closeOwnStart()
        try await until("it doesn't go on trying") { !mine.account.mayBeListed }
        mine.account.lookAgain()
        try await Task.sleep(for: .milliseconds(300))
        #expect(mine.account.phase == .waiting(code: nil) && !mine.account.mayBeListed && server.list(theirs) == list && mine.id == id)
        mine.owner.saysNotNow = false
        mine.account.openOwnStart()
        #expect(mine.account.ownStart?.step == .asks)
        await mine.account.startOwn(google)
        try await until("it is on the account") { mine.account.phase == .active }
        #expect(mine.id == id && server.leadsTo == theirs && mine.account.recoveryCode != nil)
    }

    // MARK: Signing out

    /// The live connection hears first that this device isn't on the account any more. The person wanted just that, so nothing is said about it.
    @Test(arguments: [true, false]) func leavingLeavesNoProblemBehind(deletes: Bool) async throws {
        let mine = try Machine(server)
        await mine.account.signIn(google)
        try #require(mine.account.phase == .active)
        if !deletes {
            var list = try #require(server.list(server.leadsTo))
            try list.append(try await list.entry(.add, device: other.record, signedBy: mine.viewerKey))
            server.put(list)
        }
        server.set { $0.holds = deletes ? "DELETE account" : "POST entries" }
        let leaving = Task { if deletes { await mine.account.deleteAccount() } else { await mine.account.signOut() } }
        try await until("the connection hears of it") { mine.account.phase == .signedOut }
        #expect(mine.account.problem != nil)
        server.release()
        await leaving.value
        #expect(mine.account.phase == .signedOut && mine.account.problem == nil)
    }

    // MARK: Ways to sign in

    private func active(_ ways: [(String, Bool)]?) async throws -> Machine {
        let mine = try Machine(server)
        await mine.account.signIn(google)
        try #require(mine.account.phase == .active, "\(mine.account.problem ?? "")")
        mine.account.recoveryCodeSaved()
        server.set { $0.ways = ways }
        await mine.account.loadWays()
        return mine
    }

    @Test func showsOnlyWaysItKnows() async throws {
        let mine = try await active([("apple", false), ("<b>Bank</b>", false), ("google", true)])
        #expect(mine.account.ways == [.init(id: "google", role: .maker), .init(id: "apple", role: .joined)] && mine.account.ways?.map(\.name) == ["Google", "Apple"])
        server.set { $0.ways = [("google", true)] }
        await mine.account.loadWays()
        #expect(mine.account.ways == [.init(id: "google", role: .maker), .init(id: "apple", role: .none)], "One that went is still named")
        // An older server.
        server.set { $0.ways = nil }
        await mine.account.loadWays()
        #expect(mine.account.ways == nil && mine.account.problem == nil)
    }

    @Test func takesOneOffWithTheOwnersSignature() async throws {
        let mine = try await active([("google", true), ("apple", false)]), asked = mine.viewerKey.used.value
        await mine.account.takeOff(.init(id: "google", role: .maker))
        #expect(mine.viewerKey.used.value == asked, "The one that made the account stays")
        await mine.account.takeOff(.init(id: "apple", role: .joined))
        #expect(mine.viewerKey.used.value == asked + 1 && mine.account.ways?.map(\.role) == [.maker, .none] && mine.account.problem == nil && mine.account.takingOff == nil)
        let sent = try #require(server.takenOff.last), account = try #require(Data(hex: server.leadsTo))
        #expect(sent.provider == "apple" && isValid(sent.signature, of: Data("tiptop take off v1127.0.0.1".utf8) + [0] + sent.nonce + account + Data("apple".utf8), by: mine.viewerKey.publicKey))
    }

    @Test(arguments: [("403 madeAccount", "Apple made this account, so it stays.", .joined), ("500 broken", "That didn’t work. Try again.", .joined), ("404 noSignIn", nil, .none)] as [(String, String?, AccountService.Way.Role)])
    func aNoWhenTakingOff(answer: String, words: String?, role: AccountService.Way.Role) async throws {
        let mine = try await active([("google", true), ("apple", false)])
        server.set { $0.takeOffRefusal = answer }
        await mine.account.takeOff(.init(id: "apple", role: .joined))
        #expect(mine.account.problem == words && mine.account.ways?.last?.role == role)
    }

    // MARK: A no that this app doesn't know

    /// A server that is newer than this app, or one that is protecting itself, may refuse for a reason that this app has never heard of.
    @Test(arguments: ["POST challenge", "POST token", "GET live", "GET entries", "GET relay", ""]) func anUnknownNoTakesNothingAway(call: String) async throws {
        let mine = try await added(), id = mine.id, viewer = mine.viewerKey.publicKey, file = try Data(contentsOf: mine.file), list = server.list(server.leadsTo)
        server.set { $0.refuses = (call, "403 blocked") }
        try mine.open()
        mine.account.lookAgain()
        _ = try? await mine.account.relay(to: "other").receive(exactly: 1)
        try await Task.sleep(for: .milliseconds(400))
        #expect(mine.account.phase == .active && mine.account.problem == nil && mine.trusted?.count == 1)
        #expect(try mine.id == id && mine.viewerKey.publicKey == viewer && Data(contentsOf: mine.file) == file && server.list(server.leadsTo) == list)
    }

    @Test func anUnknownNoLeavesARequestWaiting() async throws {
        let mine = try await waiting(), id = mine.id, phase = mine.account.phase
        server.set { $0.refuses = ("GET ", "403 blocked") }
        mine.account.lookAgain()
        try await Task.sleep(for: .milliseconds(300))
        #expect(mine.account.phase == phase && mine.account.problem == nil && mine.id == id)
    }

    /// Nobody was let through to the computer, so nothing is said about who it is.
    @Test(arguments: ["403 blocked", "404 notFound", "429 slowDown", "503 busy"]) func aRefusedRelayIsAComputerThatDidNotAnswer(answer: String) async throws {
        let mine = try await added(), other = Peer(key: other.deviceKey.publicKey, name: "Other"), account = mine.account!
        _ = try await account.relay(to: other.id)
        server.set { $0.refuses = ("GET relay", answer) }
        for _ in 0..<10 {
            do {
                _ = try await Ways(direct: nil, relay: { try await account.relay(to: other.id) }).prove(.known(other.key, name: other.name), hosts: nil, patience: .seconds(10))
                Issue.record("It went on")
            } catch { #expect(OpeningProblem(error) == .noAnswer, "\(error)") }
        }
    }

    @Test func aRefusedTokenBeforeTheRelayIsTheSame() async throws {
        let mine = try await added()
        func problem() async -> OpeningProblem? { do { _ = try await mine.account.relay(to: "other"); return nil } catch { return OpeningProblem(error) } }
        for (answer, words) in [("403 blocked", OpeningProblem.noAnswer), ("503 busy", .noAnswer), ("429 slowDown", .tooManyTries)] {
            server.set { $0.refuses = ("POST ", answer) }
            try mine.open()
            #expect(await problem() == words, "\(answer)")
        }
        server.set { $0.refuses = nil; $0.drops = "POST challenge" }
        try mine.open()
        #expect(await problem() == .noInternet)
    }

    @Test func refusedLooksComeMoreAndMoreSlowly() {
        #expect([0, 1, 2, 3, 4, 5, 6, .max].map { AccountService.pause(after: $0) } == [0, 4, 8, 16, 32, 60, 60, 60].map { .seconds($0) })
    }

    // MARK: What the app says about itself

    @Test func onlySigningInAndTokensSayTheVersion() async throws {
        let api = try #require(AccountServer(url: server.url, app: "ios 0.26.1229 1")), some = Data([1])
        api.use("token")
        _ = try? await api.challenge()
        _ = try? await api.signIn(provider: "google", idToken: "{}", nonce: some, device: some, signature: some)
        _ = try? await api.renew(device: "a", nonce: some, signature: some)
        _ = try? await api.collect(code: "a", secret: some)
        _ = try? await api.entries(after: -1)
        _ = try? await api.ask(commit: some)
        _ = try? await api.joins()
        _ = try? await api.signIns()
        _ = try? await api.setPush(address: some, sandbox: false)
        _ = try? await RelayStream(api.socket("relay?to=a")).receive(exactly: 1)
        let asked = server.asked
        #expect(asked.count == 10)
        for (call, app) in asked { #expect(app == (["POST signin", "POST token"].contains(call) ? "ios 0.26.1229 1" : nil), "\(call)") }
    }

    @Test func theVersionIsAVersionAndNothingElse() {
        func says(_ version: String?, _ build: String? = "1") -> String? { AccountServer.appName(.ios, version: version, build: build) }
        #expect(says("0.26.1229") == "ios 0.26.1229 1" && AccountServer.appName(.mac, version: "0.26.1229", build: "12") == "mac 0.26.1229 12")
        for build in [nil, "", "1.2", "a", "\u{0661}", "99999999999999999999999"] { #expect(says("0.26.1229", build) == "ios 0.26.1229 0") }
        for wrong in [nil, "", "0.26 beta", "0.26\r\nHost: a", "123456789.123456789.1", "\u{0661}.2"] { #expect(says(wrong) == nil) }
    }

    // MARK: A viewer key that was made anew

    /// On the other's account, and approved there.
    private func added() async throws -> Machine {
        let mine = try Machine(server)
        await mine.account.signIn(google)
        try #require(mine.account.phase == .active, "\(mine.account.problem ?? "")")
        mine.account.recoveryCodeSaved()
        var list = try #require(server.list(server.leadsTo))
        try list.append(try await list.entry(.add, device: other.record, signedBy: mine.viewerKey))
        server.put(list)
        // It keeps the list with both.
        struct Saved: Codable { var server: URL; var account: String; var entries: [AccountEntry]; var person: String? }
        mine.account.pause()
        try PlainLists(mine.folder).write(ListName.account, JSONEncoder().encode(Saved(server: server.url, account: list.account, entries: list.entries, person: nil)), takesAway: false)
        try mine.open()
        try #require(mine.account.phase == .active && mine.trusted?.count == 1)
        return mine
    }

    @Test func aNewViewerKeyIsNotOnTheAccount() async throws {
        let mine = try await added(), old = mine.viewerKey, file = try Data(contentsOf: mine.file)
        mine.viewerKey = SoftwareKey()
        try mine.open()
        #expect(mine.account.phase == .signedOut && mine.account.problem == AccountError.notOnAccount.localizedDescription && mine.trusted == [], "It trusts nobody by that list")
        // A sign-in that is broken off takes nothing away.
        await mine.account.signIn(.init(id: "google") { _ in throw IdentityError.cancelled })
        #expect(try Data(contentsOf: mine.file) == file)
        // The old key is back, and with it the account.
        mine.viewerKey = old
        try mine.open()
        #expect(mine.account.phase == .active && mine.account.problem == nil && mine.trusted?.count == 1)
    }

    @Test func withANewViewerKeyItAsksToBeAddedAgain() async throws {
        let mine = try await added()
        mine.viewerKey = SoftwareKey()
        try mine.open()
        await mine.account.signIn(google)
        #expect(mine.account.phase == .waiting(code: nil) && !mine.account.onlyCodeHelps && !mine.account.requestEnded)
        #expect(server.list(server.leadsTo)?.devices.map(\.id) == [Peer.id(of: other.deviceKey.publicKey)])
    }

    @Test func theOnlyDeviceNeedsItsRecoveryCode() async throws {
        let mine = try Machine(server)
        await mine.account.signIn(google)
        let code = try #require(mine.account.recoveryCode)
        mine.account.recoveryCodeSaved()
        mine.viewerKey = SoftwareKey()
        try mine.open()
        let before = server.list(server.leadsTo)
        await mine.account.signIn(google)
        #expect(mine.account.phase == .waiting(code: nil) && mine.account.onlyCodeHelps && mine.account.requestEnded && !mine.account.mayBeListed)
        await mine.account.askAgain()
        await mine.account.recover(with: RecoveryCode())
        #expect(mine.account.problem == AccountError.wrongRecoveryCode.localizedDescription && mine.account.onlyCodeHelps)
        #expect(server.list(server.leadsTo) == before, "The list stays until the right code was typed")
        await mine.account.recover(with: code)
        #expect(mine.account.phase == .active && !mine.account.onlyCodeHelps && mine.account.recoveryCode != nil, "\(mine.account.problem ?? "")")
        #expect(server.list(server.leadsTo)?.devices.map(\.viewerKey) == [mine.viewerKey.publicKey])
    }
}

/// The few calls that these tests need. It checks the lists as the real one does, and signs nobody out.
final class PretendServer: @unchecked Sendable {
    struct State {
        var leadsTo = PretendServer.newAccount(), lists: [String: AccountLog] = [:], refusal: String?, takeOffRefusal: String?
        var canLeave = false, ignoresInsteadOf = false
        var ways: [(String, Bool)]?
        /// What every call that begins like this is told instead.
        var refuses: (call: String, answer: String)?
        /// The answer to this call gets lost.
        var drops: String?
        /// The answer to this one waits for `release`.
        var holds: String?
        fileprivate var held: (() -> Void)?
        fileprivate var asked: [(call: String, app: String?)] = []
        fileprivate var signIns: [SignIn] = [], takenOff: [TakenOff] = [], joins: Set<String> = [], home = "", device = ""
    }
    struct SignIn: Decodable { var provider: String; var device: Data; var insteadOf: String? }
    struct TakenOff { var provider: String; var nonce, signature: Data }

    private let listener: NWListener, queue = DispatchQueue(label: "pretend server"), lock = NSLock()
    private var state = State()
    var url: URL { URL(string: "http://127.0.0.1:\(listener.port!.rawValue)")! }
    var leadsTo: String { lock.withLock { state.leadsTo } }
    /// Every call, and what the app said about itself.
    var asked: [(call: String, app: String?)] { lock.withLock { state.asked } }
    var signIns: [SignIn] { lock.withLock { state.signIns } }
    var takenOff: [TakenOff] { lock.withLock { state.takenOff } }
    var joins: Set<String> { lock.withLock { state.joins } }
    func release() { lock.withLock { let held = state.held; (state.held, state.holds) = (nil, nil); return held }?() }
    func list(_ account: String) -> AccountLog? { lock.withLock { state.lists[account] } }
    func put(_ list: AccountLog) { lock.withLock { state.lists[list.account] = list } }
    func set(_ change: (inout State) -> Void) { lock.withLock { change(&state) } }

    static func newAccount() -> String { Data.random(16).map { String(format: "%02x", $0) }.joined() }

    init() async throws {
        listener = try localListener()
        listener.newConnectionHandler = { [weak self] in self?.read($0, Data()) }
        listener.start(queue: queue)
        while listener.port?.rawValue ?? 0 == 0 { try await Task.sleep(for: .milliseconds(5)) }
    }
    deinit { listener.cancel() }

    private func read(_ app: NWConnection, _ had: Data) {
        if app.state == .setup { app.start(queue: queue) }
        app.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self, let data else { return app.cancel() }
            let all = had + data
            guard let end = all.range(of: Data("\r\n\r\n".utf8)) else { return isComplete || error != nil ? app.cancel() : read(app, all) }
            let head = String(decoding: all[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n"), body = all[end.upperBound...]
            let length = head.first { $0.lowercased().hasPrefix("content-length:") }.flatMap { Int($0.dropFirst(15).trimmingCharacters(in: .whitespaces)) } ?? 0
            guard body.count >= length else { return isComplete || error != nil ? app.cancel() : read(app, all) }
            let line = head[0].split(separator: " ")
            let call = "\(line[0]) \(line[1].dropFirst(4))"
            let version = head.first { $0.lowercased().hasPrefix("tiptop-app:") }?.dropFirst(11).trimmingCharacters(in: .whitespaces)
            let (status, answer) = lock.withLock {
                state.asked.append((call, version))
                if let refuses = state.refuses, call.hasPrefix(refuses.call) { return no(refuses.answer) }
                return self.answer(call, Data(body))
            }
            if lock.withLock({ state.drops }) == call { return app.forceCancel() }
            let text = (try? JSONSerialization.data(withJSONObject: answer)) ?? Data()
            let send = { app.send(content: Data("HTTP/1.1 \(status) X\r\nContent-Type: application/json\r\nContent-Length: \(text.count)\r\nConnection: close\r\n\r\n".utf8) + text,
                     contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in app.cancel() }) }
            if lock.withLock({ if state.holds == call { state.held = send; return true }; return false }) { return }
            send()
        }
    }

    private func no(_ words: String) -> (Int, [String: Any]) { let parts = words.split(separator: " "); return (Int(parts[0])!, ["error": String(parts[1])]) }
    private var isListed: Bool { state.lists[state.home]?.devices.contains { $0.id == state.device } == true }

    private func answer(_ call: String, _ body: Data) -> (Int, [String: Any]) {
        let list = state.lists[state.home] ?? AccountLog(account: state.home)
        struct Signed: Decodable { var nonce, signature: Data }
        switch call {
        case "POST challenge": return (200, ["nonce": Data.random(32).base64EncodedString()])
        case "POST signin":
            guard let asked: SignIn = try? body.decoded(), let device = try? DeviceRecord.read(asked.device) else { return no("400 malformed") }
            state.signIns.append(asked)
            if asked.insteadOf == state.leadsTo, !state.ignoresInsteadOf {
                if let refusal = state.refusal { return no(refusal) }
                if state.lists[state.leadsTo]?.devices.contains(where: { $0.id == device.id }) == true { return no("403 onList") }
                state.leadsTo = Self.newAccount()
            }
            state.device = device.id
            state.home = state.leadsTo
            let standing = state.lists[state.home] == nil ? "new" : isListed ? "active" : "pending"
            var answer: [String: Any] = ["account": state.home, "deviceId": device.id, "state": standing, "token": "token"]
            if standing == "pending", state.canLeave { answer["canStartOwn"] = true }
            return (200, answer)
        case "POST token":
            struct Asked: Decodable { var deviceId: String }
            guard (try? body.decoded(as: Asked.self))?.deviceId == state.device else { return no("401 signIn") }
            return (200, ["state": isListed ? "active" : list.entries.isEmpty ? "new" : "pending", "token": "token"])
        case "GET head": return (200, ["sequence": list.entries.count, "previous": list.head.base64EncodedString()])
        case "POST entries":
            guard let entry: AccountEntry = try? body.decoded(), let sent = entry.body.readStrictly(as: AccountEntry.Body.self) else { return no("400 malformed") }
            guard sent.sequence == list.entries.count, sent.previous == list.head else { return no("409 notNext") }
            var next = list
            do { try next.append(entry) } catch { return no("400 refused") }
            state.lists[state.home] = next
            return (200, [:])
        case "POST joins":
            if isListed { return no("403 onList") }
            let id = UUID().uuidString; state.joins.insert(id); return (200, ["id": id])
        case "DELETE account": state.lists[state.home] = nil; state.device = ""; return (200, [:])
        case "GET signins":
            guard let ways = state.ways else { return no("404 notFound") }
            return (200, ["signIns": ways.map { ["provider": $0.0, "made": $0.1] }])
        case _ where call.hasPrefix("GET entries?after="):
            guard isListed else { return no("403 notOnList") }
            let new = list.entries.dropFirst(Int(call.dropFirst(18))! + 1)
            return (200, ["entries": new.map { ["body": $0.body.base64EncodedString(), "signer": $0.signer.base64EncodedString(), "signature": $0.signature.base64EncodedString()] }])
        case _ where call.hasPrefix("DELETE signins/"):
            guard let asked: Signed = try? body.decoded() else { return no("400 malformed") }
            if let refusal = state.takeOffRefusal { return no(refusal) }
            let provider = String(call.dropFirst(15))
            state.takenOff.append(.init(provider: provider, nonce: asked.nonce, signature: asked.signature))
            state.ways?.removeAll { $0.0 == provider }
            return (200, [:])
        case _ where call.hasSuffix("/decline"): return (200, [:])
        // Also the live connection. Without it the app only does what it is asked to.
        default: return no("404 notFound")
        }
    }
}

#if os(macOS)
/// Both keys at once, and never half: whatever fails, the next start or the next try is right again.
@MainActor @Suite struct DeviceKeysTests {
    let folder = URL.temporaryDirectory.appending(path: "tiptop-tests/\(UUID().uuidString)"), keychain = PretendKeychain(), chip = PretendChip()
    private struct Stop: Error {}

    private func start() throws -> DeviceKeys { try DeviceKeys(viewer: KeyName.viewer, device: KeyName.host, in: KeychainStorage(folder: folder, keychain: keychain), chip: chip) }
    private func both(_ keys: DeviceKeys) -> [Data] { [keys.viewer.publicKey, keys.device.publicKey] }

    @Test func aNewDeviceStaysOneAfterARestart() async throws {
        let keys = try start(), before = both(keys), storage = try EnclaveSealer.key(KeyName.storage, in: KeychainStorage(folder: folder, keychain: keychain), chip: chip)
        try keys.renew {}
        #expect(Set(both(keys)).isDisjoint(with: before))
        #expect(try both(start()) == both(keys))
        #expect(isValid(try await keys.device.sign(Data("a".utf8), reason: ""), of: Data("a".utf8), by: keys.device.publicKey))
        // The PIN is sealed with this one.
        #expect(try EnclaveSealer.key(KeyName.storage, in: KeychainStorage(folder: folder, keychain: keychain), chip: chip) == storage)
    }

    @Test func nothingHasHappenedWhenTheOthersCantBeForgotten() throws {
        let keys = try start(), before = both(keys), kept = keychain.items
        #expect(throws: Stop.self) { try keys.renew { throw Stop() } }
        #expect(both(keys) == before && keychain.items == kept)
    }

    private var next: Data? { keychain.items[NextKeys.name] }

    /// Closed at every step there is. Afterwards both are the old ones or both are new, and what the app went on with is what the next start finds.
    @Test(arguments: 0...4) func cutOffItIsNeverHalf(steps: Int) throws {
        let keys = try start(), before = both(keys)
        keychain.stepsLeft = steps
        // Written down, the two keys, and the note goes. Only without the last one everything is done.
        if steps < 3 { #expect(throws: IdentityError.self) { try keys.renew {} } } else { try keys.renew {} }
        keychain.stepsLeft = .max
        #expect(both(keys) == before || Set(both(keys)).isDisjoint(with: before))
        #expect((both(keys) == before) == (steps == 0))
        #expect(try both(start()) == both(keys) && next == nil)
        try keys.renew {}
        #expect(try both(start()) == both(keys) && Set(both(keys)).isDisjoint(with: before))
    }

    /// A keychain that doesn't answer isn't one without keys: nothing starts with the old keys, and nothing is deleted.
    @Test func aStartThatCantFinishStops() throws {
        let keys = try start()
        keychain.stepsLeft = 2
        #expect(throws: IdentityError.self) { try keys.renew {} }
        keychain.stepsLeft = 0
        let kept = keychain.items
        #expect(throws: IdentityError.self) { try start() }
        keychain.refusesToRead = true
        #expect(throws: IdentityError.self) { try start() }
        #expect(keychain.items == kept)
        (keychain.stepsLeft, keychain.refusesToRead) = (.max, false)
        #expect(try both(start()) == both(keys))
    }

    /// The chip may never see damaged keys.
    @Test func damagedOnItsWayNothingChanges() throws {
        let keys = try start(), before = both(keys)
        keychain.damaged = NextKeys.name
        #expect(throws: IdentityError.keychain(errSecDecode)) { try keys.renew {} }
        keychain.damaged = nil
        #expect(both(keys) == before && next == nil)
        var damaged = try NextKeys.write([KeyName.viewer: Data([1]), KeyName.host: Data([2])])
        #expect(NextKeys.read(damaged)?.count == 2)
        damaged = Data(String(decoding: damaged, as: UTF8.self).replacing("AQ==", with: "Aw==").utf8)
        keychain.items[NextKeys.name] = damaged
        #expect(try both(start()) == before && next == nil)
        // One of the two comes back damaged after they count. The next start writes it again.
        keychain.damaged = KeyName.host
        #expect(throws: IdentityError.keychain(errSecDecode)) { try keys.renew {} }
        keychain.damaged = nil
        #expect(try both(start()) == both(keys) && Set(both(keys)).isDisjoint(with: before))
    }

    @Test func onAPhoneTheyAreFiles() throws {
        func start() throws -> DeviceKeys { try DeviceKeys(viewer: "viewer.key", device: "device.key", in: KeyFolder(folder), chip: chip) }
        let keys = try start(), before = both(keys)
        try keys.renew {}
        #expect(try both(start()) == both(keys) && Set(both(keys)).isDisjoint(with: before))
        // Closed right after they were written down.
        let blobs = ["viewer.key": try chip.newSigningKey(.userPresence), "device.key": try chip.newSigningKey(.deviceOnly)]
        try NextKeys.write(blobs).writePrivately(to: folder.appending(path: NextKeys.name))
        #expect(try both(start()) == [chip.publicKey(of: blobs["viewer.key"]!), chip.publicKey(of: blobs["device.key"]!)])
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: NextKeys.name).path))
    }
}
#endif
