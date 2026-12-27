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
        let deviceKey = SoftwareKey()
        var viewerKey = SoftwareKey()
        private(set) var trusted: [DeviceRecord]?
        private(set) var account: AccountService!
        private let server: PretendServer

        init(_ server: PretendServer) throws { self.server = server; try open() }
        var id: String { Peer.id(of: deviceKey.publicKey) }
        var file: URL { folder.appending(path: ListName.account) }
        var record: Data { get throws { try JSONEncoder().encode(DeviceRecord(viewerKey: viewerKey.publicKey, deviceKey: deviceKey.publicKey, name: "Mine", platform: .mac)) } }
        /// As if the app was quit and opened again.
        func open() throws {
            account?.pause()
            trusted = nil
            account = try #require(try AccountService(server: server.url, lists: PlainLists(folder), viewerKey: viewerKey, deviceKey: deviceKey, name: "Mine", platform: .mac, look: nil))
            account.trust = { [weak self] in self?.trusted = $0 }
            account.start()
        }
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
    }

    @Test(arguments: [
        ("403 madeAccount", AccountService.OwnStart.Step.madeAccount, false), ("403 noNewAccounts", .noNewAccounts, false),
        ("429 busy", .failed("Too many tries. Wait a minute, then try again."), true), ("500 broken", .failed("That didn’t work. Try again."), true),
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
        #expect(mine.account.ownStart?.step == .failed("That didn’t work. Try again.") && mine.account.phase == .waiting(code: nil))
    }

    /// Somebody there had said yes. This device takes itself off that list, nobody else, and then it works.
    @Test func leavesTheOtherListFirst() async throws {
        let mine = try await waiting(), theirs = server.leadsTo
        var list = try #require(server.list(theirs))
        try list.append(try await list.entry(.add, device: mine.record, signedBy: other.viewerKey))
        server.put(list)
        mine.account.openOwnStart()
        await mine.account.startOwn(google)
        try await until("it is off that list") { mine.account.ownStart?.step == .onceMore }
        #expect(server.list(theirs)?.devices.map(\.id) == [Peer.id(of: other.deviceKey.publicKey)] && server.leadsTo == theirs)
        await mine.account.startOwn(google)
        #expect(mine.account.phase == .active && server.leadsTo != theirs)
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
        let mine = try await active([("apple", false), ("<b>Bank</b>", false), ("google", true), ("apple", true)])
        #expect(mine.account.ways == [.init(id: "google", isMaker: true), .init(id: "apple", isMaker: false)] && mine.account.ways?.map(\.name) == ["Google", "Apple"])
        // An older server.
        server.set { $0.ways = nil }
        await mine.account.loadWays()
        #expect(mine.account.ways == nil && mine.account.problem == nil)
    }

    @Test func takesOneOffWithTheOwnersSignature() async throws {
        let mine = try await active([("google", true), ("apple", false)]), asked = mine.viewerKey.used.value
        await mine.account.takeOff(.init(id: "google", isMaker: true))
        #expect(mine.viewerKey.used.value == asked, "The one that made the account stays")
        await mine.account.takeOff(.init(id: "apple", isMaker: false))
        #expect(mine.viewerKey.used.value == asked + 1 && mine.account.ways?.map(\.id) == ["google"] && mine.account.problem == nil && mine.account.takingOff == nil)
        let sent = try #require(server.takenOff.last), account = try #require(Data(hex: server.leadsTo))
        #expect(sent.provider == "apple" && isValid(sent.signature, of: Data("tiptop take off v1127.0.0.1".utf8) + [0] + sent.nonce + account + Data("apple".utf8), by: mine.viewerKey.publicKey))
    }

    @Test(arguments: [("403 madeAccount", "Apple made this account, so it stays.", 2), ("500 broken", "That didn’t work. Try again.", 2), ("404 noSignIn", nil, 1)] as [(String, String?, Int)])
    func aNoWhenTakingOff(answer: String, words: String?, left: Int) async throws {
        let mine = try await active([("google", true), ("apple", false)])
        server.set { $0.takeOffRefusal = answer }
        await mine.account.takeOff(.init(id: "apple", isMaker: false))
        #expect(mine.account.problem == words && mine.account.ways?.count == left)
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
        fileprivate var signIns: [SignIn] = [], takenOff: [TakenOff] = [], joins: Set<String> = [], home = "", device = ""
    }
    struct SignIn: Decodable { var provider: String; var device: Data; var insteadOf: String? }
    struct TakenOff { var provider: String; var nonce, signature: Data }

    private let listener: NWListener, queue = DispatchQueue(label: "pretend server"), lock = NSLock()
    private var state = State()
    var url: URL { URL(string: "http://127.0.0.1:\(listener.port!.rawValue)")! }
    var leadsTo: String { lock.withLock { state.leadsTo } }
    var signIns: [SignIn] { lock.withLock { state.signIns } }
    var takenOff: [TakenOff] { lock.withLock { state.takenOff } }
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
            let (status, answer) = lock.withLock { self.answer("\(line[0]) \(line[1].dropFirst(4))", Data(body)) }
            let text = (try? JSONSerialization.data(withJSONObject: answer)) ?? Data()
            app.send(content: Data("HTTP/1.1 \(status) X\r\nContent-Type: application/json\r\nContent-Length: \(text.count)\r\nConnection: close\r\n\r\n".utf8) + text,
                     contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in app.cancel() })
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
            state.device = device.id
            if asked.insteadOf == state.leadsTo, !state.ignoresInsteadOf {
                if let refusal = state.refusal { return no(refusal) }
                if state.lists[state.leadsTo]?.devices.contains(where: { $0.id == device.id }) == true { return no("403 onList") }
                state.leadsTo = Self.newAccount()
            }
            state.home = state.leadsTo
            let standing = state.lists[state.home] == nil ? "new" : isListed ? "active" : "pending"
            var answer: [String: Any] = ["account": state.home, "deviceId": device.id, "state": standing, "token": "token"]
            if standing == "pending", state.canLeave { answer["canStartOwn"] = true }
            return (200, answer)
        case "POST token": return (200, ["state": isListed ? "active" : list.entries.isEmpty ? "new" : "pending", "token": "token"])
        case "GET head": return (200, ["sequence": list.entries.count, "previous": list.head.base64EncodedString()])
        case "POST entries":
            guard let entry: AccountEntry = try? body.decoded(), let sent = entry.body.readStrictly(as: AccountEntry.Body.self) else { return no("400 malformed") }
            guard sent.sequence == list.entries.count, sent.previous == list.head else { return no("409 notNext") }
            var next = list
            do { try next.append(entry) } catch { return no("400 refused") }
            state.lists[state.home] = next
            return (200, [:])
        case "POST joins": let id = UUID().uuidString; state.joins.insert(id); return (200, ["id": id])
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
