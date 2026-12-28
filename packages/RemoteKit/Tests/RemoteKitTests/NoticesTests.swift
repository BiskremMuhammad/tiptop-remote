import Foundation
import Observation
import Testing
@testable import RemoteKit

@MainActor @Suite(.timeLimit(.minutes(1)))
struct NoticesTests {
    @MainActor @Observable final class Account: NoticeAccount {
        var isActive = true
        var isConnected = true
        var stay = 0
        /// Holds back the server's answer.
        @ObservationIgnored var isSlow = false
        var requestID: String?
        var lastLooked: Date?
        @ObservationIgnored var answers = true
        @ObservationIgnored var can = true
        @ObservationIgnored var fails = 0
        /// What the server was told, in order. Nil is "no address".
        @ObservationIgnored var heard: [Data?] = []
        @ObservationIgnored var services: [PushService] = []
        func lookAgain() { if answers { lastLooked = .now } }
        func setPush(_ address: Data, _ service: PushService) async throws -> Bool { try hear(address); services.append(service); let answer = can; while isSlow { try await Task.sleep(for: .milliseconds(5)) }; return answer }
        func unsetPush() async throws -> Bool { try hear(nil); return can }
        func leave() { stay += 1; isActive = false }
        private func hear(_ word: Data?) throws { if fails > 0 { fails -= 1; throw AccountError.offline }; heard.append(word) }
    }
    @MainActor final class System: NoticeSystem {
        var push: PushService?, staysRunning: Bool, isInFront = true, wasAsked = false, wasPutOff = false, rang: [Date] = [], now = Notices.Permission.neverAsked, answer = Notices.Permission.allowed
        var asked = 0, registered = 0, unregistered = 0, shown = 0, cleared = 0, settings = 0, windows = 0
        init(_ push: PushService?, mac: Bool) { self.push = push; staysRunning = mac }
        func permission() async -> Notices.Permission { now }
        func ask() async { asked += 1; now = answer }
        func register() { registered += 1 }
        func unregister() { unregistered += 1 }
        func show() async { shown += 1 }
        func clear() { cleared += 1 }
        func openSettings() { settings += 1 }
        func openWindow() { windows += 1 }
    }
    /// They react only while somebody holds them, as the app does.
    @MainActor final class Kept { var all: [Notices] = [] }
    let account = Account(), address = Data([7, 7, 7]), kept = Kept()

    private func make(_ push: PushService? = .production, mac: Bool = false, _ permission: Notices.Permission = .neverAsked) async -> (Notices, System) {
        let system = System(push, mac: mac)
        system.now = permission
        let notices = Notices(account: account, system: system)
        notices.times = .init(momentAfter: 0.03, offlineAfter: 0.2, tellAgainAfter: 0.02, waitsForApple: 0.1, tick: 0.01)
        kept.all.append(notices)
        notices.start()
        await until { notices.permission != nil }
        return (notices, system)
    }
    private func until(_ line: SourceLocation = #_sourceLocation, _ check: () -> Bool) async {
        let end = Date.now + 10
        while !check(), .now < end { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(check(), sourceLocation: line)
    }
    private func aMoment() async { try? await Task.sleep(for: .milliseconds(300)) }

    // MARK: When to ask

    @Test func thePhoneOffersItOnceTheServerCanAndOnlyOnce() async {
        account.isConnected = false
        let (notices, system) = await make()
        #expect(!notices.offersNow, "Nobody knows yet whether the server can")
        account.isConnected = true
        await until { notices.offersNow }
        #expect(notices.comeWhenClosed && account.heard == [nil])
        notices.ask()
        #expect(!notices.offersNow, "The card goes at once")
        await until { system.registered == 1 }
        #expect(system.asked == 1 && notices.permission == .allowed && !notices.offersNow)
    }

    @Test func aPhoneThatNobodyCanReachPromisesNothing() async {
        let (off, _) = await make(nil)
        #expect(!off.offersNow && !off.isOffered && account.heard.isEmpty, "Built without it")
        account.can = false
        let (old, _) = await make()
        await until { !account.heard.isEmpty && !old.isOffered }
        #expect(!old.offersNow, "A server that doesn't know it")
    }

    @Test func aMacOffersWhatItCanDoByItself() async {
        let (off, _) = await make(nil, mac: true)
        #expect(off.offersNow && !off.comeWhenClosed && account.heard.isEmpty)
        account.can = false
        let (old, _) = await make(mac: true)
        await until { old.offersNow }
        #expect(!old.comeWhenClosed)
    }

    @Test func nobodyIsAskedWithoutAnAccountOrAfterAnAnswer() async {
        let (refused, _) = await make(nil, mac: true, .refused)
        #expect(!refused.offersNow && refused.isOffered)
        account.isActive = false
        let (out, _) = await make(nil, mac: true)
        #expect(!out.offersNow && !out.isOffered)
    }

    /// The Mac's question is small and can be missed. Then the card doesn't come back, and the button still leads somewhere.
    @Test func theButtonInSettingsAlwaysLeadsSomewhere() async {
        let (mac, system) = await make(nil, mac: true)
        system.answer = .neverAsked
        mac.change()
        await until { system.asked == 1 }
        #expect(system.wasAsked && !mac.offersNow)
        mac.change()
        #expect(system.asked == 1 && system.settings == 1)
        let (again, _) = await make(nil, mac: true, .refused)
        #expect(!again.offersNow)
    }

    /// "Not now" asks nobody and opens nothing. The card stays away, also after a restart, and the button in Settings still asks the system.
    @Test(arguments: [true, false]) func notNowAsksNobody(mac: Bool) async {
        let (notices, system) = await make(mac: mac)
        await until { notices.offersNow }
        notices.putOff()
        #expect(!notices.offersNow, "The card goes at once")
        await notices.refresh()
        await aMoment()
        #expect(!notices.offersNow && system.asked == 0 && system.settings == 0 && system.registered == 0 && !system.wasAsked)
        let again = Notices(account: account, system: system)
        kept.all.append(again)
        again.start()
        await until { again.permission != nil && again.comeWhenClosed }
        #expect(!again.offersNow && again.isOffered)
        again.change()
        await until { again.permission == .allowed }
        #expect(system.asked == 1 && system.settings == 0)
    }

    // MARK: The address

    @Test func theAddressIsSentAtEveryStartAndOnlyWhenAllowed() async {
        let (notices, system) = await make(.sandbox)
        notices.gotAddress(address)
        await until { account.heard == [nil] }
        system.now = .allowed
        await notices.refresh()
        await until { account.heard == [nil, address] }
        #expect(account.services == [.sandbox])
        await notices.refresh()
        await aMoment()
        #expect(account.heard.count == 2, "Once in each run")
        notices.gotAddress(Data([8]))
        await until { account.heard.last == Data([8]) }
        system.now = .refused
        await notices.refresh()
        await until { account.heard.last == .some(nil) }
        let (next, _) = await make(.sandbox, .allowed)
        next.gotAddress(address)
        await until { account.heard.last == address }
    }

    @Test func whatFailedIsSentAgain() async {
        account.fails = 2
        let (notices, _) = await make(.production, .allowed)
        notices.gotAddress(address)
        await until { account.heard == [address] }
    }

    @Test func anotherAccountGetsTheAddressToo() async {
        let (notices, system) = await make(.production, .allowed)
        notices.gotAddress(address)
        await until { account.heard == [address] }
        #expect(system.unregistered == 0)
        account.leave()
        await until { system.unregistered == 1 }
        // Apple's answer to an earlier question.
        notices.gotAddress(address)
        await aMoment()
        #expect(account.heard == [address] && system.unregistered == 1, "The server forgets it by itself")
        account.isActive = true
        await until { system.registered == 2 }
        #expect(account.heard == [address], "Not the one from before")
        notices.gotAddress(Data([8]))
        await until { account.heard == [address, Data([8])] }
    }

    @Test(arguments: [true, false]) func anAnswerForTheAccountBeforeSaysNothingAboutTheNext(asLong: Bool) async {
        let (notices, system) = await make(.production, .allowed)
        account.isSlow = true
        account.can = false
        notices.gotAddress(address)
        await until { account.heard == [address] }
        account.leave()
        // So fast that nobody sees it signed out, or not.
        if asLong { await until { system.unregistered == 1 } }
        account.isActive = true
        account.can = true
        if asLong { await until { system.registered == 2 }; notices.gotAddress(address) }
        await aMoment()
        #expect(account.heard == [address])
        account.isSlow = false
        await until { account.heard == [address, address] && notices.comeWhenClosed }
    }

    @Test func aDeviceThatWasSignedOutBeforeThisRunIsUnregisteredOnce() async {
        account.isActive = false
        let (notices, system) = await make(.production, .allowed), (_, without) = await make(nil, .allowed)
        await until { system.unregistered == 1 }
        await notices.refresh()
        #expect(system.unregistered == 1 && system.registered == 0 && without.unregistered == 0)
    }

    @Test func theServiceIsReadFromTheProfile() {
        func profile(_ key: String, _ value: String) -> Data {
            Data([0x30, 0x82, 0xFF]) + Data("<?xml version=\"1.0\"?><plist version=\"1.0\"><dict><key>Entitlements</key><dict><key>\(key)</key><string>\(value)</string></dict></dict></plist>".utf8) + Data([0, 0xFE])
        }
        #expect(PushService(profile: nil) == .production)
        #expect(PushService(profile: Data([1, 2, 3])) == .production)
        #expect(PushService(profile: profile("aps-environment", "development")) == .sandbox)
        #expect(PushService(profile: profile("aps-environment", "production")) == .production)
        #expect(PushService(profile: profile("com.apple.developer.aps-environment", "development")) == .sandbox)
    }

    // MARK: A Mac by itself

    @Test func aMacWithoutAppleNotifiesByItselfAndTakesItAway() async {
        let (_, system) = await make(nil, mac: true, .allowed)
        system.isInFront = false
        account.requestID = "one"
        await until { system.shown == 1 }
        #expect(system.windows == 0, "The window never comes by itself")
        let cleared = system.cleared
        account.requestID = nil
        await until { system.cleared > cleared }
    }

    @Test func neverTwoOnAMac() async {
        let (notices, system) = await make(mac: true, .allowed)
        system.isInFront = false
        notices.gotAddress(address)
        await until { account.heard == [address] }
        await aMoment()
        account.requestID = "one"
        await aMoment()
        #expect(system.shown == 0, "Apple brings it")
    }

    @Test(arguments: [true, false]) func aMacThatAppleDoesNotReachNotifiesByItself(serverKnows: Bool) async {
        account.can = serverKnows
        let (notices, system) = await make(mac: true, .allowed)
        system.isInFront = false
        // Either Apple has no answer, or the server has no use for it.
        notices.gotAddress(serverKnows ? nil : address)
        await until { account.heard.count == 1 }
        account.requestID = "one"
        await until { system.shown == 1 }
    }

    @Test func nothingRingsInFrontOrWhenRefusedOrOnAPhone() async {
        let (_, front) = await make(nil, mac: true, .allowed), (_, refused) = await make(nil, mac: true, .refused), (_, phone) = await make(nil, .allowed)
        refused.isInFront = false; phone.isInFront = false
        account.requestID = "one"
        await aMoment()
        #expect(front.shown + refused.shown + phone.shown == 0)
        // The same one rings once it isn't in front any more, so it was able to.
        front.isInFront = false
        account.requestID = "two"
        await until { front.shown == 1 }
        #expect(refused.shown + phone.shown == 0)
    }

    @Test func everyNewRequestNotifiesAtOnceAndTheSameOneOnlyOnce() async {
        let (_, system) = await make(nil, mac: true, .allowed)
        system.isInFront = false
        for (count, request) in ["one", "two", "three", "four", "five", "six"].enumerated() {
            account.requestID = request
            await until { system.shown == count + 1 }
            // The person says no, or it ends.
            if request != "six" { let cleared = system.cleared; account.requestID = nil; await until { system.cleared > cleared } }
        }
        account.lookAgain()
        await aMoment()
        #expect(system.shown == 6, "The last one is still open")
    }

    @Test func onlyAFloodIsHeldBack() {
        var limit = NoticeLimit()
        let start = Date.now
        let first = (0..<10).map { limit.allows(start + Double($0)) }
        #expect(first == Array(repeating: true, count: 10), "Ten at once are fine")
        // Each makes room for another one when it is 10 minutes old.
        let later = [10.0, 599, 600, 600, 601].map { limit.allows(start + $0) }
        #expect(later == [false, false, true, false, true])
        var wrong = NoticeLimit(rang: [start + 3600])
        let isAllowed = wrong.allows(start)
        #expect(isAllowed, "The clock was wrong")
    }

    @Test func aRestartDoesNotSetTheLimitBack() async {
        let (_, system) = await make(nil, mac: true, .allowed)
        system.isInFront = false
        account.requestID = "one"
        await until { system.shown == 1 }
        let (_, next) = await make(nil, mac: true, .allowed)
        next.isInFront = false
        #expect(system.rang.count == 1)
        next.rang = Array(repeating: system.rang[0], count: 10)
        account.requestID = "two"
        await aMoment()
        #expect(next.shown == 0)
        next.rang[0] = .now - 601
        account.requestID = "three"
        await until { next.shown == 1 }
        #expect(next.rang.count == 10)
    }

    // MARK: A tap

    @Test func aTapWithNothingWaitingSaysSo() async {
        let (notices, system) = await make(.production, .allowed)
        notices.tapped()
        await until { notices.card == .nothing }
        #expect(system.windows == 1)
        notices.endTap()
        #expect(notices.card == nil)
    }

    @Test func aTapWaitsThenSaysOffline() async {
        account.answers = false
        account.lastLooked = .now - 60
        let (notices, _) = await make(.production, .allowed)
        notices.tapped()
        await until { notices.card == .moment }
        await until { notices.card == .offline }
        account.requestID = "one"
        await until { notices.card == nil }
    }

    @Test func behindTheLockNothingIsCounted() async {
        account.answers = false
        let (notices, system) = await make(.production, .allowed)
        system.isInFront = false
        notices.tapped()
        await aMoment()
        #expect(notices.card == nil)
        system.isInFront = true
        await until { notices.card == .moment }
        notices.endTap()
        await aMoment()
        #expect(notices.card == nil, "Cancelled")
    }

    @Test func aTapWithARequestShowsOnlyThat() async {
        account.requestID = "one"
        let (notices, _) = await make(.production, .allowed)
        notices.tapped()
        await aMoment()
        #expect(notices.card == nil)
        // It was shown before, and answered elsewhere while the app was away.
        account.answers = false
        notices.tapped()
        account.requestID = nil
        account.lastLooked = .now + 1
        await until { notices.card == .nothing }
    }

    @Test func openingTheAppShowsNoneOfThem() async {
        let (notices, _) = await make(.production, .allowed)
        account.lookAgain()
        await aMoment()
        #expect(notices.card == nil)
    }
}
