import CoreGraphics
import Foundation
import ImageIO
import Network
import Observation
import os
import SQLite3
import Testing
@testable import RemoteKit

/// The app's account code against the real server. Start one and name it:
/// TIPTOP_TEST_SERVER=http://127.0.0.1:8080 swift test --filter AccountServerTests
private let testServer = ProcessInfo.processInfo.environment["TIPTOP_TEST_SERVER"].flatMap(URL.init)
/// The server's own file, for the tests in which it is dishonest: TIPTOP_TEST_DATABASE.
private let testDatabase = ProcessInfo.processInfo.environment["TIPTOP_TEST_DATABASE"]

@MainActor @Suite(.enabled(if: testServer != nil), .timeLimit(.minutes(2)))
struct AccountServerTests {
    /// One pretend device with everything an app has.
    @MainActor final class Machine {
        private(set) var viewerKey: SoftwareKey, deviceKey: SoftwareKey
        private var keys: DeviceKeys!
        let hosts: PeerStore, trusted: PeerStore, file: URL, name: String, platform: DeviceRecord.Platform
        private(set) var account: AccountService
        var calls: [RelayStream] = []
        private let server: URL

        init(_ name: String, _ platform: DeviceRecord.Platform = .mac, through server: URL = testServer!, viewerKey: SoftwareKey = .init(), deviceKey: SoftwareKey = .init()) throws {
            self.viewerKey = viewerKey; self.deviceKey = deviceKey; self.name = name; self.platform = platform; self.server = server
            hosts = try temporaryStore(); trusted = try temporaryStore()
            file = .temporaryDirectory.appending(path: "tiptop-tests/\(UUID().uuidString)/account.json")
            account = try #require(try AccountService(server: server, lists: PlainLists(file.deletingLastPathComponent()), viewerKey: viewerKey, deviceKey: deviceKey, name: name, platform: platform, look: nil))
            keys = DeviceKeys(viewer: viewerKey, device: deviceKey) { [unowned self] in
                let new = (viewer: SoftwareKey(), device: SoftwareKey())
                return .init(viewer: new.viewer, device: new.device) { counts in (self.viewerKey, self.deviceKey) = new; counts() }
            }
            try restart(starts: false)
        }
        var id: String { Peer.id(of: deviceKey.publicKey) }

        /// As if the app was quit and opened again.
        func restart(starts: Bool = true) throws {
            account.pause()
            account = try #require(try AccountService(server: server, lists: PlainLists(file.deletingLastPathComponent()), viewerKey: keys.viewer, deviceKey: keys.device, name: name, platform: platform, look: nil))
            wire()
            if starts { account.start() }
        }
        /// To what is on the screen.
        func sayNo() { if let request = account.request { account.decline(request.id) } }
        /// Everything but its keys is gone.
        func wipe() throws {
            account.pause()
            try FileManager.default.removeItem(at: file)
            try restart()
        }
        /// The list it has verified and kept.
        var list: AccountLog {
            get throws {
                struct Saved: Decodable { var account: String; var entries: [AccountEntry] }
                let saved: Saved = try Data(contentsOf: file).decoded()
                return try AccountLog(account: saved.account, entries: saved.entries)
            }
        }
        /// As it stands on the list.
        var record: Data {
            get throws {
                let records = try list.entries.compactMap { $0.body.readStrictly(as: AccountEntry.Body.self)?.device }
                return try #require(records.last { (try? DeviceRecord.read($0))?.id == id })
            }
        }
        private func wire() {
            account.trust = { [hosts, trusted] records in
                try? trusted.matchAccount(records.map { Peer(key: $0.viewerKey, name: $0.name, deviceKey: $0.deviceKey) })
                try? hosts.matchAccount(records.filter(\.platform.canBeOpened).map { Peer(key: $0.deviceKey, name: $0.name) })
            }
            account.called = { [weak self] in self?.calls.append($0) }
            account.makeNewKeys = { [keys, hosts, trusted] in try keys!.renew { try hosts.removeAll(); try trusted.removeAll() } }
            account.hasPairings = { [hosts, trusted] in !hosts.all.isEmpty || !trusted.all.isEmpty }
        }
    }

    let person = "person-\(UUID().uuidString)"

    private func until(_ what: String, seconds: Double = 15, _ check: () -> Bool) async throws {
        // Counted in looks, not by the clock: GitHub's Macs sometimes stand still for 15 seconds, and then the app had no time either.
        for _ in 0..<Int(seconds * 50) {
            if check() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        guard check() else { Issue.record("never happened: \(what)"); throw CancellationError() }
    }

    private func first(_ name: String) async throws -> (Machine, RecoveryCode) {
        let machine = try Machine(name)
        await machine.account.signIn(SignIn.test(name: person))
        try #require(machine.account.phase == .active, "\(machine.account.problem ?? "")")
        let code = try #require(machine.account.recoveryCode)
        machine.account.recoveryCodeSaved()
        try await until("first device connects") { machine.account.isConnected }
        return (machine, code)
    }

    /// Everything two people-sides do: sign in, look, compare, approve, agree.
    private func add(_ new: Machine, by old: Machine) async throws {
        await new.account.signIn(SignIn.test(name: person))
        try #require(new.account.phase == .waiting(code: nil), "\(new.account.problem ?? "")")
        try await until("the request arrives") { old.account.request != nil }
        #expect(old.account.request?.name == nil && old.account.request?.code == nil, "Nothing is shown before the person chose to look")
        #expect(old.account.problem == nil)
        await old.account.look(at: old.account.request!.id)
        try await until("the old device shows a code") { old.account.request?.code != nil }
        try await until("the new device shows a code") { if case .waiting(.some) = new.account.phase { true } else { false } }
        #expect(new.account.phase == .waiting(code: old.account.request?.code) && old.account.request?.name == new.name)
        await old.account.approve()
        // Approved there, but the person here hasn't said the codes match, so this device believes nothing yet.
        try await Task.sleep(for: .milliseconds(300))
        #expect(new.account.phase != .active && new.hosts.all.isEmpty)
        // Whoever says so has to be the owner of this device: everyone on that account will be able to open it.
        let asked = new.viewerKey.used.value
        #expect(await new.account.codesMatch() && new.viewerKey.used.value == asked + 1)
        try await until("the new device is on the account") { new.account.phase == .active }
    }

    @Test func devicesFindEachOtherAndOpenThroughTheRelay() async throws {
        let (mac, _) = try await first("Studio"), phone = try Machine("Phone", .ios)
        let asked = mac.viewerKey.used.value
        try await add(phone, by: mac)
        #expect(mac.viewerKey.used.value == asked + 1, "Approving takes one biometric")
        try await until("the Mac trusts the phone") { mac.trusted.peer(withKey: phone.viewerKey.publicKey) != nil }
        #expect(phone.hosts.peer(withKey: mac.deviceKey.publicKey)?.name == "Studio", "The Mac shows up by itself")
        #expect(mac.hosts.all.isEmpty, "A phone can't be opened")

        // Remote access is off, then on.
        #expect(phone.account.devices.first { $0.id == mac.id }?.isHosting == false)
        mac.account.setHosting(true)
        try await until("the phone sees the Mac is on") { phone.account.devices.first { $0.id == mac.id }.map { $0.isOnline && $0.isHosting } == true }

        for attempt in 1...2 {
            let before = phone.viewerKey.used.value
            let near = try await phone.account.relay(to: mac.id)
            async let v = ViewerAuthenticator(key: phone.viewerKey, deviceKey: phone.deviceKey, name: "Phone", hosts: phone.hosts, pin: try temporaryPINs(), wallpapers: nil, timeout: .seconds(15), askPIN: { _, _ in .cancel }, confirmCode: { _, _ in false })
                .authenticate(near, picked: .known(mac.deviceKey.publicKey, name: "Air"))
            try await until("the Mac is called") { mac.calls.count == attempt }
            let host = HostAuthenticator(key: mac.deviceKey, name: "Studio", devices: mac.trusted, pin: try temporaryPINs(), timeout: .seconds(15)) { _ in nil }
            let (far, peer) = try await host.authenticate(mac.calls[attempt - 1])
            let viewer = try await v.0
            #expect(peer.name == "Phone" && phone.viewerKey.used.value == before + 1, "Every open asks again")
            // Bigger than one relay message, both ways, in order.
            let picture = Data.random(300_000)
            for _ in 0..<5 { try far.send(.videoFrame, picture) }
            for _ in 0..<5 { #expect(try await viewer.receive().payload == picture) }
            try viewer.send(.ping, Data("tap".utf8))
            #expect(try await far.receive().payload == Data("tap".utf8))
            viewer.close()
            await #expect(throws: (any Error).self) { try await far.receive() }
        }
    }

    /// The whole point: turn it on, sign in, and it is there.
    @Test func namesAndThePictureAreTheSameEverywhere() async throws {
        let (mac, _) = try await first("Studio"), phone = try Machine("Phone", .ios)
        await mac.account.rename("  Sam\u{202E} Doe ")
        #expect(mac.account.name == "Sam Doe" && mac.account.problem == nil)
        await mac.account.setPhoto(try picture(width: 900, height: 500))
        await mac.account.rename(device: mac.id, to: "Desk")
        try await add(phone, by: mac)
        try await until("the phone hears the names") { phone.account.name == "Sam Doe" && phone.hosts.peer(withKey: mac.deviceKey.publicKey)?.name == "Desk" }
        #expect(phone.account.photo == mac.account.photo && phone.account.photo != nil)
        #expect(phone.account.devices.first { $0.id == mac.id }?.fullName == "Desk (Studio)")

        // Both at once: neither change is lost.
        async let one: Void = mac.account.rename(device: phone.id, to: "Pocket")
        async let two: Void = phone.account.rename(device: mac.id, to: "Office")
        _ = await (one, two)
        try await until("both know both") { [mac, phone].allSatisfy { $0.account.devices.first { $0.id == mac.id }?.name == "Office" && $0.account.devices.first { $0.id == phone.id }?.name == "Pocket" } }
        #expect(phone.account.problem == nil && mac.account.problem == nil)

        // Nothing typed means its own name again. And it is all kept.
        await phone.account.rename(device: mac.id, to: " ")
        #expect(phone.hosts.peer(withKey: mac.deviceKey.publicKey)?.name == "Studio")
        phone.account.pause()
        try phone.restart()
        #expect(phone.account.name == "Sam Doe" && phone.account.devices.first { $0.id == phone.id }?.name == "Pocket")
        await phone.account.setPhoto(Data("not a picture".utf8))
        #expect(phone.account.problem != nil && phone.account.photo != nil)
    }

    private func picture(width: Int, height: Int) throws -> Data {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.8, green: 0.4, blue: 0.2, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let file = NSMutableData(), writer = try #require(CGImageDestinationCreateWithData(file, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(writer, try #require(context.makeImage()), nil)
        try #require(CGImageDestinationFinalize(writer))
        return file as Data
    }

    @Test func aComputerThatIsAlreadyOnShowsUpAsSoonAsItIsAdded() async throws {
        let (phone, _) = try await first("Phone"), mac = try Machine("Studio")
        mac.account.setHosting(true)
        try await add(mac, by: phone)
        try await until("the phone sees the Mac is on") { phone.account.devices.first { $0.id == mac.id }.map { $0.isOnline && $0.isHosting } == true }
        // And after it lost its connection for a moment.
        mac.account.pause()
        try await until("it is gone") { phone.account.devices.first { $0.id == mac.id }?.isHosting == false }
        mac.account.resume()
        try await until("it is back") { phone.account.devices.first { $0.id == mac.id }.map { $0.isOnline && $0.isHosting } == true }
    }

    @Test func aStrangerOnTheRelayGetsNowhere() async throws {
        let (mac, _) = try await first("Studio"), phone = try Machine("Phone", .ios)
        try await add(phone, by: mac)
        mac.account.setHosting(true)
        try await until("the phone sees the Mac is on") { phone.account.devices.first { $0.id == mac.id }?.isHosting == true }
        let near = try await phone.account.relay(to: mac.id), thief = SoftwareKey()
        async let v = ViewerAuthenticator(key: thief, deviceKey: thief, name: "Phone", hosts: phone.hosts, pin: try temporaryPINs(), wallpapers: nil, timeout: .seconds(15), askPIN: { _, _ in .cancel }, confirmCode: { _, _ in false })
            .authenticate(near, picked: .known(mac.deviceKey.publicKey, name: "Air"))
        try await until("the Mac is called") { mac.calls.count == 1 }
        await #expect(throws: (any Error).self) { try await HostAuthenticator(key: mac.deviceKey, name: "Studio", devices: mac.trusted, pin: try temporaryPINs(), timeout: .seconds(15)) { _ in nil }.authenticate(mac.calls[0]) }
        do { _ = try await v; Issue.record("The thief got in") } catch {}

        // Someone else's account can't even call.
        let other = try Machine("Other")
        await other.account.signIn(SignIn.test(name: "someone-else-\(UUID().uuidString)"))
        let stream = try await other.account.relay(to: mac.id)
        await #expect(throws: (any Error).self) { try await stream.receive(exactly: 1) }
        #expect(mac.calls.count == 1)
    }

    @Test func aRemovedDeviceIsOutAtOnceAndCanComeBack() async throws {
        let (mac, _) = try await first("Studio"), laptop = try Machine("Laptop")
        try await add(laptop, by: mac)
        await mac.account.remove(try #require(mac.account.devices.first { $0.id == laptop.id }))
        #expect(mac.trusted.all.isEmpty && mac.hosts.all.isEmpty)
        try await until("the laptop notices") { laptop.account.phase == .signedOut }
        #expect(laptop.hosts.all.isEmpty && laptop.trusted.all.isEmpty && !FileManager.default.fileExists(atPath: laptop.file.path))
        try await add(laptop, by: mac)
        #expect(laptop.hosts.all.map(\.name) == ["Studio"])
        let left = Counter()
        laptop.account.left = { left.increment() }
        await laptop.account.signOut()
        #expect(left.value == 1)
        #expect(laptop.account.phase == .signedOut, "\(laptop.account.problem ?? "no problem")")
        try await until("the Mac notices") { mac.trusted.all.isEmpty }
    }

    private func staysAlone(_ machine: Machine) -> Bool {
        machine.account.phase == .active && machine.account.problem == AccountError.onlyDevice.localizedDescription && machine.account.devices.map(\.name) == [machine.name] && machine.account.isOnlyDevice
    }

    // MARK: Start your own

    /// Two ways to sign in with one address. The name is too short to exist at Gmail, so it is nobody's.
    private func way(_ provider: String, _ address: String) -> AccountService.Provider {
        .init(id: provider) { nonce in
            let words: [String: Any] = ["sub": "\(provider)-\(address)", "nonce": nonce, "email": "\(address)@gmail.com", "email_verified": true]
            return .init(idToken: String(decoding: try JSONSerialization.data(withJSONObject: words), as: UTF8.self))
        }
    }
    /// The Mac made the account, and the other one was led there by the address.
    private func two() async throws -> (mac: Machine, new: Machine, address: String) {
        let address = "t" + String(UInt16.random(in: 4096...65535), radix: 16), mac = try Machine("Studio"), new = try Machine("New Mac")
        await mac.account.signIn(way("test", address))
        try #require(mac.account.phase == .active, "\(mac.account.problem ?? "")")
        mac.account.recoveryCodeSaved()
        try await until("the Mac connects") { mac.account.isConnected }
        await new.account.signIn(way("test2", address))
        try #require(new.account.phase == .waiting(code: nil) && new.account.canStartOwn, "\(new.account.problem ?? "")")
        return (mac, new, address)
    }

    @Test func aSignInLeavesTheAccountItLedTo() async throws {
        let (mac, new, address) = try await two(), list = try mac.list
        new.account.openOwnStart()
        await new.account.startOwn(way("test2", address))
        #expect(new.account.phase == .active && new.account.recoveryCode != nil && new.account.devices.map(\.name) == ["New Mac"], "\(new.account.problem ?? "")")
        #expect(try mac.list == list)
        // That sign-in leads to the new account from now on.
        let third = try Machine("Third")
        await third.account.signIn(way("test2", address))
        try await until("the new account is asked") { new.account.request != nil }
        #expect(mac.account.request == nil)
    }

    /// They say yes there at the last moment.
    @Test func addedInTheMiddleItStartsItsOwnAsANewDevice() async throws {
        let (mac, new, address) = try await two(), before = (id: new.id, viewer: new.viewerKey.publicKey), record = try JSONEncoder().encode(DeviceRecord(viewerKey: new.viewerKey.publicKey, deviceKey: new.deviceKey.publicKey, name: "New Mac", platform: .mac))
        _ = try new.hosts.trust(key: SoftwareKey().publicKey, name: "Paired")
        new.account.openOwnStart()
        let api = AccountServer(url: testServer!)!, sign = way("test2", address)
        await new.account.startOwn(.init(id: "test2") { nonce in
            let own = try await api.challenge()
            api.use(try await api.renew(device: mac.id, nonce: own, signature: mac.deviceKey.sign(api.message("tiptop token v1", own), reason: "")).token)
            try await api.post(try await mac.list.entry(.add, device: record, signedBy: mac.viewerKey))
            return try await sign.ask(api, nonce)
        })
        try await until("it is off that list") { new.account.ownStart?.step == .onceMore }
        #expect(new.id == before.id && new.hosts.all.count == 1 && new.account.ownStart?.losesPairings == true)
        try await until("the Mac sees it leave") { (try? mac.list.entries.count) == 3 && mac.account.devices.count == 1 }
        await new.account.startOwn(sign)
        #expect(new.id != before.id && new.viewerKey.publicKey != before.viewer && new.hosts.all.isEmpty)
        #expect(new.account.phase == .active && new.account.devices.map(\.id) == [new.id], "\(new.account.problem ?? "")")
        try new.restart()
        try await until("the server knows it by its new keys") { new.account.isConnected }
    }

    @Test func aJoinedSignInIsTakenOff() async throws {
        let (mac, new, address) = try await two()
        try await until("the request arrives") { mac.account.request != nil }
        await mac.account.look(at: mac.account.request!.id)
        try await until("both show a code") { if case .waiting(.some) = new.account.phase { mac.account.request?.code != nil } else { false } }
        await mac.account.approve()
        #expect(await new.account.codesMatch())
        try await until("it is on the account") { new.account.phase == .active }
        await mac.account.takeOff(.init(id: "test", role: .joined))
        #expect(mac.account.problem?.contains("made this account") == true)
        await mac.account.takeOff(.init(id: "test2", role: .joined))
        #expect(mac.account.problem == nil && mac.account.devices.count == 2, "The devices stay")
        // It is only led there by its address again.
        let third = try Machine("Third")
        await third.account.signIn(way("test2", address))
        #expect(third.account.phase == .waiting(code: nil) && third.account.canStartOwn)
    }

    /// Its own list still shows two devices.
    @Test func signingOutNeverLeavesAnEmptyList() async throws {
        let (mac, _) = try await first("Studio"), laptop = try Machine("Laptop")
        try await add(laptop, by: mac)
        try await until("the laptop connects") { laptop.account.isConnected }
        laptop.account.pause()
        await mac.account.signOut()
        #expect(mac.account.phase == .signedOut)
        await laptop.account.signOut()
        #expect(staysAlone(laptop))
        // The owner chose that.
        await laptop.account.deleteAccount()
        #expect(laptop.account.phase == .signedOut && laptop.account.problem == nil)
        await mac.account.signIn(SignIn.test(name: person))
        #expect(mac.account.phase == .active, "It was deleted")
    }

    /// Its own connection hears of it first, while the answer is still on its way. Whoever leaves on purpose doesn't have to be told that they are out.
    @Test(arguments: [false, true]) func deletingSaysNothingWhenTheAnswerIsLate(signsInAgain: Bool) async throws {
        let network = try await LossyNetwork(to: testServer!), mac = try Machine("Studio", through: network.url)
        await mac.account.signIn(SignIn.test(name: person))
        try await until("it connects") { mac.account.isConnected }
        network.hold("DELETE /v1/account")
        let deleting = Task { await mac.account.deleteAccount() }
        try await until("the server deleted it") { network.isHolding }
        try await until("the connection hears of it") { mac.account.phase == .signedOut }
        if signsInAgain {
            await mac.account.signIn(SignIn.test(name: person))
            try #require(mac.account.phase == .active && mac.account.recoveryCode != nil)
        }
        network.letGo()
        await deleting.value
        #expect(mac.account.problem == nil, "\(mac.account.problem ?? "")")
        #expect(mac.account.phase == (signsInAgain ? .active : .signedOut) && (mac.account.recoveryCode != nil) == signsInAgain, "The old answer is about the old account")
    }

    @Test func signingOutSaysNothingWhenTheAnswerIsLate() async throws {
        let network = try await LossyNetwork(to: testServer!), (mac, _) = try await first("Studio"), laptop = try Machine("Laptop", through: network.url)
        try await add(laptop, by: mac)
        try await until("it connects") { laptop.account.isConnected }
        network.hold("POST /v1/entries")
        let leaving = Task { await laptop.account.signOut() }
        try await until("the server took it off") { network.isHolding }
        try await until("the connection hears of it") { laptop.account.phase == .signedOut }
        network.letGo()
        await leaving.value
        #expect(laptop.account.phase == .signedOut && laptop.account.problem == nil, "\(laptop.account.problem ?? "")")
    }

    @Test func removingADeviceThatHasJustLeftIsDoneAlready() async throws {
        let (mac, _) = try await first("Studio"), laptop = try Machine("Laptop")
        try await add(laptop, by: mac)
        try await until("the Mac has the new list") { mac.account.devices.count == 2 }
        mac.account.pause()
        let asked = mac.viewerKey.used.value, old = try #require(mac.account.devices.first { !$0.isThis })
        await laptop.account.signOut()
        await mac.account.remove(old)
        #expect(mac.account.phase == .active && mac.account.problem == nil && mac.account.devices.map(\.name) == ["Studio"])
        #expect(mac.viewerKey.used.value == asked, "Nothing left to sign")
    }

    @Test func ofTwoThatSignOutAtOnceOneStays() async throws {
        let (mac, _) = try await first("Studio")
        // The Mac leaves between the laptop's look at the list and its signature, so the server refuses that one.
        let isLeaving = Counter()
        var key = SoftwareKey()
        key.meanwhile = { if isLeaving.value == 1 { isLeaving.increment(); await mac.account.signOut() } }
        let laptop = try Machine("Laptop", deviceKey: key)
        try await add(laptop, by: mac)
        // Connecting signs with the same key.
        try await until("the laptop connects") { laptop.account.isConnected }
        let used = key.used.value
        isLeaving.increment()
        await laptop.account.signOut()
        #expect(mac.account.phase == .signedOut && staysAlone(laptop))
        #expect(key.used.value == used + 1, "It signs no second one")

        // And without any order. The message has nothing to say on the question about the new device, which `add` checks.
        try await add(mac, by: laptop)
        async let one: Void = mac.account.signOut()
        async let other: Void = laptop.account.signOut()
        _ = await (one, other)
        #expect((mac.account.phase == .signedOut) != (laptop.account.phase == .signedOut))
        #expect(staysAlone(mac.account.phase == .signedOut ? laptop : mac))
    }

    @Test func theRecoveryCodeWorksOnceAndRemovesEverythingElse() async throws {
        let (lost, code) = try await first("Lost Mac"), new = try Machine("New Mac")
        await new.account.signIn(SignIn.test(name: person))
        await new.account.recover(with: RecoveryCode())
        #expect(new.account.phase == .waiting(code: nil) && new.account.problem == AccountError.wrongRecoveryCode.localizedDescription)
        await new.account.recover(with: code)
        try #require(new.account.phase == .active, "\(new.account.problem ?? "")")
        #expect(new.account.recoveryCode != nil && new.account.recoveryCode != code && new.account.devices.map(\.name) == ["New Mac"])
        try await until("the lost Mac is out") { lost.account.phase == .signedOut }
        let thief = try Machine("Thief")
        await thief.account.signIn(SignIn.test(name: person))
        await thief.account.recover(with: code)
        #expect(thief.account.phase != .active)
    }

    /// Whoever has the lost device can't stop its owner, nor keep the new code from them.
    @Test func sayingNoDoesNotStopARecovery() async throws {
        let (lost, code) = try await first("Lost Mac")
        var key = SoftwareKey()
        key.meanwhile = {
            await lost.sayNo()
            try? await Task.sleep(for: .seconds(1))
        }
        let new = try Machine("New Mac", viewerKey: key)
        await new.account.signIn(SignIn.test(name: person))
        try await until("the request arrives") { lost.account.request != nil }
        await new.account.recover(with: code)
        try #require(new.account.phase == .active, "\(new.account.problem ?? "")")
        #expect(new.account.recoveryCode != nil && new.account.recoveryCode != code && new.account.problem == nil)
        try await until("the lost Mac is out") { lost.account.phase == .signedOut }
    }

    /// The "no" came before the code was typed. It ends the request, and the code still works.
    @Test func sayingNoBeforeARecoveryDoesNotStopItEither() async throws {
        let (lost, code) = try await first("Lost Mac"), new = try Machine("New Mac")
        await new.account.signIn(SignIn.test(name: person))
        try await until("the request arrives") { lost.account.request != nil }
        lost.sayNo()
        try await until("the new Mac hears it") { new.account.requestEnded }
        #expect(new.account.problem == nil)
        await new.account.recover(with: RecoveryCode())
        #expect(new.account.phase == .waiting(code: nil) && new.account.problem == AccountError.wrongRecoveryCode.localizedDescription)
        #expect(new.account.requestEnded && new.account.endReason == AccountError.declined.localizedDescription)
        await new.account.recover(with: code)
        try #require(new.account.phase == .active, "\(new.account.problem ?? "")")
        #expect(new.account.recoveryCode != nil && new.account.recoveryCode != code && new.account.problem == nil && new.account.request == nil && new.account.endReason == nil)
        try await until("the lost Mac is out") { lost.account.phase == .signedOut }
    }

    /// The "no" is heard right after the wrong code. Both are true, and neither takes the other's place.
    @Test func sayingNoDoesNotHideThatTheCodeWasWrong() async throws {
        let (lost, _) = try await first("Lost Mac"), asked = Asked()
        var key = SoftwareKey()
        key.meanwhile = { await lost.sayNo(); await asked.look() }
        let new = try Machine("New Mac", viewerKey: key)
        asked.account = new.account
        await new.account.signIn(SignIn.test(name: person))
        try await until("the request arrives") { lost.account.request != nil }
        await new.account.recover(with: RecoveryCode())
        try await until("the new Mac hears it") { new.account.requestEnded }
        // Taking it off the list ends a moment later, and that doesn't make the code right.
        try await until("it is known to be off the list") { !new.account.mayBeListed }
        #expect(new.account.problem == AccountError.wrongRecoveryCode.localizedDescription && new.account.endReason == AccountError.declined.localizedDescription)
        #expect(asked.was == true && !new.account.isOwnerAsked, "So the app doesn't offer to leave while it asks")
    }
    @MainActor private final class Asked {
        var account: AccountService?, was: Bool?
        func look() { was = account?.isOwnerAsked }
    }

    /// Whoever has the lost device says yes, and the codes are on the screen, or the person here already said that they match, or the server has this
    /// device on the list. The recovery code works all the same, and removes that device.
    @Test(arguments: [(false, false), (true, false), (false, true)]) func sayingYesDoesNotStopARecoveryEither(hasAgreed: Bool, isApproved: Bool) async throws {
        let (lost, code) = try await first("Lost Mac"), new = try Machine("New Mac")
        await new.account.signIn(SignIn.test(name: person))
        try await until("the request arrives") { lost.account.request != nil }
        await lost.account.look(at: lost.account.request!.id)
        try await until("the old device shows a code") { lost.account.request?.code != nil }
        try await until("the new device shows a code") { if case .waiting(.some) = new.account.phase { true } else { false } }
        if hasAgreed { #expect(await new.account.codesMatch()) }
        if isApproved { await lost.account.approve(); #expect(lost.account.devices.count == 2) }
        let count = lost.account.devices.count
        await new.account.recover(with: RecoveryCode())
        #expect(new.account.problem == AccountError.wrongRecoveryCode.localizedDescription && lost.account.phase == .active && lost.account.devices.count == count)
        #expect({ if case .waiting = new.account.phase { true } else { false } }())
        #expect(!new.account.requestEnded && new.account.endReason == nil, "It leaves the list only for the right code")
        await new.account.recover(with: code)
        try #require(new.account.phase == .active, "\(new.account.problem ?? "")")
        #expect(new.account.recoveryCode != nil && new.account.recoveryCode != code && new.account.devices.map(\.name) == ["New Mac"] && new.account.request == nil && !new.account.requestEnded)
        try await until("the lost Mac is out") { lost.account.phase == .signedOut }
    }

    /// Both devices show the code, and `during` happens once, while the new one's owner is asked.
    private func compared(_ during: @escaping @MainActor @Sendable (Machine) async -> Void) async throws -> (lost: Machine, new: Machine, code: RecoveryCode) {
        let (lost, code) = try await first("Lost Mac"), asked = Counter()
        var key = SoftwareKey()
        key.meanwhile = { asked.increment(); if asked.value == 1 { await during(lost) } }
        let new = try Machine("New Mac", viewerKey: key)
        await new.account.signIn(SignIn.test(name: person))
        try await until("the request arrives") { lost.account.request != nil }
        await lost.account.look(at: lost.account.request!.id)
        try await until("the old device shows a code") { lost.account.request?.code != nil }
        try await until("the new device shows a code") { if case .waiting(.some) = new.account.phase { true } else { false } }
        return (lost, new, code)
    }

    /// The device that said yes goes while the new one's owner is asked. If the new one left then as well, nobody would be on the list, and the account
    /// would be lost.
    @Test func theLastDeviceNeverLeavesAnEmptyList() async throws {
        let (lost, new, code) = try await compared { await $0.account.signOut() }
        await lost.account.approve()
        await new.account.recover(with: code)
        #expect(lost.account.phase == .signedOut && new.account.problem != nil && new.account.problem != AccountError.wrongRecoveryCode.localizedDescription)
        #expect({ if case .waiting = new.account.phase { true } else { false } }() && !new.account.requestEnded)
        // Now it is the only one, so the list is its own.
        await new.account.recover(with: code)
        try #require(new.account.phase == .active, "\(new.account.problem ?? "")")
        #expect(new.account.recoveryCode != nil && new.account.recoveryCode != code && new.account.devices.map(\.name) == ["New Mac"])
    }

    /// The yes comes while the owner is asked for the recovery. They aren't asked twice, and don't hear that the code is wrong.
    @Test func aYesDuringTheQuestionDoesNotMakeTheCodeWrong() async throws {
        let (lost, new, code) = try await compared { await $0.account.approve() }
        let asked = new.viewerKey.used.value
        await new.account.recover(with: code)
        try #require(new.account.phase == .active, "\(new.account.problem ?? "")")
        #expect(new.viewerKey.used.value == asked + 1 && new.account.devices.map(\.name) == ["New Mac"])
        try await until("the lost Mac is out") { lost.account.phase == .signedOut }
    }

    /// The server took it, but this device never heard so, and its owner gave up. Nobody has seen the code that counts, so signing in again makes another one.
    @Test func leavingAfterTheServerAgreedLosesNothing() async throws {
        let (lost, code) = try await first("Lost Mac"), network = try await LossyNetwork(to: testServer!), new = try Machine("New Mac", through: network.url)
        await new.account.signIn(SignIn.test(name: person))
        network.lose(4)
        await new.account.recover(with: code)
        try #require(new.account.phase == .waiting(code: nil) && network.lost == 4)
        try await until("the server took it") { lost.account.phase == .signedOut }
        new.account.cancelJoining()
        await new.account.signIn(SignIn.test(name: person))
        #expect(new.account.phase == .active && new.account.recoveryCode != nil && new.account.recoveryCode != code, "\(new.account.problem ?? "")")
    }

    /// "Not now" while the owner is being asked: nothing is recovered, and the code still works.
    @Test func leavingEndsARecovery() async throws {
        let (lost, code) = try await first("Lost Mac"), leaving = Leaving()
        var key = SoftwareKey()
        key.meanwhile = { await leaving.account?.cancelJoining() }
        let new = try Machine("New Mac", viewerKey: key)
        leaving.account = new.account
        await new.account.signIn(SignIn.test(name: person))
        await new.account.recover(with: code)
        #expect(new.account.phase == .signedOut && new.account.problem == nil && lost.account.phase == .active)
        let again = try Machine("New Mac")
        await again.account.signIn(SignIn.test(name: person))
        await again.account.recover(with: code)
        #expect(again.account.phase == .active, "\(again.account.problem ?? "")")
    }
    /// The first try counted, but its answer was lost. Whoever then leaves while being asked again isn't signed in without ever seeing the new code.
    @Test func leavingEndsTheSecondTryToo() async throws {
        let (_, code) = try await first("Lost Mac"), leaving = Leaving(), network = try await LossyNetwork(to: testServer!)
        var key = SoftwareKey()
        key.meanwhile = { await leaving.account?.cancelJoining() }
        let new = try Machine("New Mac", through: network.url, viewerKey: key)
        await new.account.signIn(SignIn.test(name: person))
        network.lose(4)
        await new.account.recover(with: code)
        try #require(new.account.phase != .active && network.lost == 4)
        leaving.account = new.account
        await new.account.recover(with: code)
        try await Task.sleep(for: .milliseconds(300))
        #expect(new.account.phase == .signedOut && new.account.problem == nil)
        leaving.account = nil
        await new.account.signIn(SignIn.test(name: person))
        #expect(new.account.phase == .active && new.account.recoveryCode != nil && new.account.request == nil, "\(new.account.problem ?? "")")
    }
    @MainActor private final class Leaving { var account: AccountService? }

    @Test func sayingNoStopsTheNewDevice() async throws {
        let (mac, _) = try await first("Studio"), stranger = try Machine("Stranger")
        await stranger.account.signIn(SignIn.test(name: person))
        try await until("the request arrives") { mac.account.request != nil }
        mac.sayNo()
        try await until("the stranger is told") { stranger.account.requestEnded }
        #expect(stranger.account.phase == .waiting(code: nil) && stranger.account.problem == nil && stranger.account.endReason == AccountError.declined.localizedDescription && mac.trusted.all.isEmpty)
        stranger.account.cancelJoining()
        #expect(stranger.account.phase == .signedOut && !stranger.account.requestEnded)
    }

    /// Two devices ask at once, and the first request ends without a hint. The other one comes right after it, and no look in between counts.
    @Test(.enabled(if: testDatabase != nil)) func afterARequestTheNextOneShowsAtOnce() async throws {
        let (mac, _) = try await first("Studio"), one = try Machine("Phone", .ios), two = try Machine("Air")
        await one.account.signIn(SignIn.test(name: person))
        try await until("the first one") { mac.account.request != nil }
        let first = try #require(mac.account.request?.id)
        await two.account.signIn(SignIn.test(name: person))
        // From here on neither of them says anything, so the server gives no hint.
        one.account.pause(); two.account.pause()
        try await Task.sleep(for: .milliseconds(500))
        try #require(mac.account.request?.id == first)
        try change("UPDATE joins SET declined = 1 WHERE id = X'\(first)';")
        // A look that began before this doesn't count.
        let changed = Date.now
        // As after a tap on the notification.
        mac.account.lookAgain()
        try await until("a look that counts") { (mac.account.lastLooked ?? .distantPast) >= changed && mac.account.request?.id != first }
        #expect(mac.account.request != nil, "The second one is there with it")
    }

    /// Also when the no doesn't get through, and the server gives no hint.
    @Test func afterANoTheNextRequestShowsAtOnce() async throws {
        let network = try await LossyNetwork(to: testServer!), mac = try Machine("Studio", through: network.url), one = try Machine("Phone", .ios), two = try Machine("Air")
        await mac.account.signIn(SignIn.test(name: person))
        try await until("first device connects") { mac.account.isConnected }
        await one.account.signIn(SignIn.test(name: person))
        try await until("the first one") { mac.account.request != nil }
        let first = try #require(mac.account.request?.id)
        await two.account.signIn(SignIn.test(name: person))
        try await Task.sleep(for: .milliseconds(500))
        network.stop("/decline ")
        mac.account.decline(first)
        try await until("the second one") { mac.account.request != nil }
        #expect(mac.account.request?.id != first && !one.account.requestEnded)
    }

    /// A no that was meant for the request before doesn't touch the next one.
    @Test func aNoIsOnlyForTheRequestOnTheScreen() async throws {
        let (mac, _) = try await first("Studio"), one = try Machine("Phone", .ios), two = try Machine("Air")
        await one.account.signIn(SignIn.test(name: person))
        try await until("the first one") { mac.account.request != nil }
        let first = try #require(mac.account.request?.id)
        await two.account.signIn(SignIn.test(name: person))
        try await Task.sleep(for: .milliseconds(500))
        try #require(mac.account.request?.id == first)
        mac.account.decline(first)
        #expect(mac.account.request == nil)
        try await until("the second one") { mac.account.request != nil }
        let second = try #require(mac.account.request?.id)
        #expect(second != first)
        mac.account.decline(first)
        #expect(mac.account.request?.id == second)
        try await until("the first device is told") { one.account.requestEnded }
        try await Task.sleep(for: .milliseconds(500))
        #expect(mac.account.request?.id == second && !two.account.requestEnded)
    }

    /// Both sides show the code.
    private func bothSeeTheCode(_ new: Machine, _ old: Machine) async throws {
        try await until("the request arrives") { old.account.request != nil }
        await old.account.look(at: old.account.request!.id)
        try await until("both show the code") { if case .waiting(.some) = new.account.phase { old.account.request?.code != nil } else { false } }
    }

    /// Without a key from Apple, or older than notifications: the app hears that quietly, and all else works.
    @Test func aServerThatCannotNotifySaysSo() async throws {
        let mac = try Machine("Mac")
        await mac.account.signIn(SignIn.test(name: person))
        try await until("the account") { mac.account.phase == .active && mac.account.lastLooked != nil }
        #expect(try await mac.account.setPush(Data([1, 2, 3]), .production) == false)
        _ = try await mac.account.unsetPush()
        #expect(mac.account.phase == .active && mac.account.problem == nil)
    }

    /// "No" on the new device ends the request there and here. It is still signed in, and asking again needs no second sign-in.
    @Test func sayingNoOnTheNewDeviceEndsOnlyTheRequest() async throws {
        let (mac, _) = try await first("Studio"), new = try Machine("New Mac")
        await new.account.signIn(SignIn.test(name: person))
        await new.account.askAgain()
        try await bothSeeTheCode(new, mac)
        let before = new.account.phase
        #expect(await new.account.codesMatch() && new.account.hasAgreed)
        new.account.refuse()
        #expect(new.account.phase == .waiting(code: nil) && new.account.requestEnded && new.account.endReason == nil && !new.account.hasAgreed)
        try await until("the question goes away there") { mac.account.request == nil }
        #expect(try mac.list.devices.count == 1 && new.hosts.all.isEmpty)
        // Twice at once is one request.
        async let one: Void = new.account.askAgain()
        async let two: Void = new.account.askAgain()
        _ = await (one, two)
        #expect(!new.account.requestEnded && new.account.problem == nil)
        try await bothSeeTheCode(new, mac)
        #expect(new.account.phase != before, "Another request has another code")
        await mac.account.approve()
        try await Task.sleep(for: .milliseconds(300))
        #expect(new.account.phase != .active, "The yes to the first code counts for nothing")
        #expect(await new.account.codesMatch())
        try await until("the new device is on the account") { new.account.phase == .active }
    }

    /// The other device had already said yes. Then this one takes itself off the list again, and only itself.
    @Test func sayingNoAfterTheYesThereLeavesTheList() async throws {
        let (mac, _) = try await first("Studio"), other = try Machine("Air"), new = try Machine("New Mac")
        try await add(other, by: mac)
        await new.account.signIn(SignIn.test(name: person))
        try await bothSeeTheCode(new, mac)
        await mac.account.approve()
        try #require(try mac.list.devices.count == 3, "\(mac.account.problem ?? "")")
        new.account.refuse()
        #expect(new.account.mayBeListed, "Not known yet")
        try await until("it is off the list") { (try? mac.list.devices.count) == 2 }
        try await until("it knows that") { !new.account.mayBeListed }
        #expect(try Set(mac.list.devices.map(\.id)) == [mac.id, other.id] && other.account.phase == .active && mac.account.phase == .active)
        #expect(new.account.phase == .waiting(code: nil) && new.account.requestEnded && new.hosts.all.isEmpty)
        await new.account.askAgain()
        try await bothSeeTheCode(new, mac)
        await mac.account.approve()
        #expect(await new.account.codesMatch())
        try await until("the new device is on the account") { new.account.phase == .active }
    }

    /// They said yes there, nobody said anything here, and then the request ended: by a no from the other side, or after its 10 minutes.
    /// It says that it isn't added only when that is true.
    @Test(.enabled(if: testDatabase != nil), arguments: [true, false]) func aRequestThatEndsAfterTheYesLeavesTheList(isDeclined: Bool) async throws {
        let (mac, _) = try await first("Studio"), other = try Machine("Air"), new = try Machine("New Mac")
        try await add(other, by: mac)
        await new.account.signIn(SignIn.test(name: person))
        try await bothSeeTheCode(new, mac)
        await mac.account.approve()
        try #require(try mac.list.devices.count == 3, "\(mac.account.problem ?? "")")
        // Looked at in the moment it ends: a server on the same Mac answers before anybody could ask again.
        let end = End()
        withObservationTracking { _ = new.account.requestEnded } onChange: { Task { @MainActor in end.saidUnsure = new.account.mayBeListed } }
        if isDeclined { try change("UPDATE joins SET declined = 1 WHERE device = X'\(new.id)';") } else { new.account.requestLasts = 0 }
        try await until("the request ends") { new.account.requestEnded && end.saidUnsure != nil }
        #expect(end.saidUnsure == true, "Not known yet")
        try await until("it knows that it is off") { !new.account.mayBeListed }
        #expect(new.account.phase == .waiting(code: nil) && new.account.endReason == (isDeclined ? AccountError.declined : .expired).localizedDescription && new.hosts.all.isEmpty)
        try await until("it is off the list there") { (try? mac.list.devices.count) == 2 }
        #expect(try Set(mac.list.devices.map(\.id)) == [mac.id, other.id] && other.account.phase == .active)
        new.account.requestLasts = 600
        await new.account.askAgain()
        try await bothSeeTheCode(new, mac)
        #expect(!new.account.requestEnded && !new.account.mayBeListed)
    }

    @MainActor private final class End { var saidUnsure: Bool? }

    /// No network when the no comes after their yes. It never says that it is off before it is, and goes on by itself.
    @Test func sayingNoWithoutANetworkGoesOnTrying() async throws {
        let network = try await LossyNetwork(to: testServer!), (mac, _) = try await first("Studio"), other = try Machine("Air"), new = try Machine("New Mac", through: network.url)
        try await add(other, by: mac)
        await new.account.signIn(SignIn.test(name: person))
        try await bothSeeTheCode(new, mac)
        await mac.account.approve()
        try #require(try mac.list.devices.count == 3, "\(mac.account.problem ?? "")")
        // Whoever stands in between isn't believed either.
        for status in ["503 Service Unavailable", "403 Forbidden"] {
            network.answer(status)
            if !new.account.requestEnded { new.account.refuse() }
            try await Task.sleep(for: .seconds(1.5))
            #expect(new.account.mayBeListed && new.account.requestEnded && new.account.phase == .waiting(code: nil), "\(status)")
            #expect(try mac.list.devices.count == 3)
        }
        // Asking again doesn't get through, and changes nothing about that.
        await new.account.askAgain()
        #expect(new.account.mayBeListed && new.account.requestEnded && new.account.problem != nil)
        network.answer(nil)
        try await until("it is off the list") { (try? mac.list.devices.count) == 2 }
        try await until("it knows that") { !new.account.mayBeListed }
        #expect(new.account.problem == nil, "What asking again left behind is over")
        #expect(try Set(mac.list.devices.map(\.id)) == [mac.id, other.id] && new.hosts.all.isEmpty && new.account.phase == .waiting(code: nil))
    }

    /// The owner is being asked on the other device when the no comes. Their yes then adds nobody.
    @Test func sayingNoDuringTheQuestionThereAddsNobody() async throws {
        let holder = Leaving(), new = try Machine("New Mac")
        var key = SoftwareKey()
        key.meanwhile = {
            guard let old = await holder.account, await old.request?.code != nil else { return }
            await new.account.refuse()
            for _ in 0..<500 where await old.request != nil { try? await Task.sleep(for: .milliseconds(20)) }
        }
        let mac = try Machine("Studio", viewerKey: key)
        holder.account = mac.account
        await mac.account.signIn(SignIn.test(name: person))
        try #require(mac.account.phase == .active, "\(mac.account.problem ?? "")")
        await new.account.signIn(SignIn.test(name: person))
        try await bothSeeTheCode(new, mac)
        await mac.account.approve()
        #expect(mac.account.request == nil && mac.account.problem == nil)
        #expect(try mac.list.devices.count == 1 && new.account.phase == .waiting(code: nil))
    }

    @Test func aRestartKeepsTheAccountAndDeletingForgetsIt() async throws {
        let (mac, _) = try await first("Studio"), laptop = try Machine("Laptop")
        try await add(laptop, by: mac)
        try mac.restart()
        #expect(mac.account.phase == .active && mac.hosts.all.map(\.name) == ["Laptop"], "Known before the server is reached")
        try await until("it connects again") { mac.account.isConnected }
        await mac.account.deleteAccount()
        #expect(mac.account.phase == .signedOut && mac.hosts.all.isEmpty)
        try await until("the laptop notices") { laptop.account.phase == .signedOut }
        // The same person can start again from nothing.
        await mac.account.signIn(SignIn.test(name: person))
        #expect(mac.account.phase == .active && mac.account.devices.count == 1, "\(mac.account.phase) \(mac.account.problem ?? "no problem") \(mac.account.devices.map(\.name))")
    }

    // MARK: A network that loses answers

    @Test func oneLostAnswerIsNotEvenNoticed() async throws {
        let network = try await LossyNetwork(to: testServer!), mac = try Machine("Studio", through: network.url)
        network.lose(1)
        await mac.account.signIn(SignIn.test(name: person))
        #expect(mac.account.phase == .active && mac.account.problem == nil && network.lost == 1)
        let first = try #require(mac.account.recoveryCode)
        mac.account.recoveryCodeSaved()
        network.lose(1)
        await mac.account.newRecoveryCode()
        #expect(mac.account.problem == nil && network.lost == 2)
        #expect(mac.account.recoveryCode != nil && mac.account.recoveryCode != first)
    }

    @Test func aFirstSignInWhoseAnswersAreAllLostCanBeRepeated() async throws {
        let network = try await LossyNetwork(to: testServer!), mac = try Machine("Studio", through: network.url)
        network.lose(4)
        await mac.account.signIn(SignIn.test(name: person))
        #expect(mac.account.phase == .signedOut && mac.account.problem != nil && network.lost == 4)
        await mac.account.signIn(SignIn.test(name: person))
        try #require(mac.account.phase == .active, "\(mac.account.problem ?? "")")
        #expect(mac.account.devices.map(\.name) == ["Studio"])
        // The first code was never on screen, so this is another one.
        let code = try #require(mac.account.recoveryCode)
        #expect(!mac.account.needsRecoveryCode)
        // Closing the app while the code is on screen isn't saving it.
        try mac.restart()
        #expect(mac.account.needsRecoveryCode)
        let new = try Machine("New Mac")
        await new.account.signIn(SignIn.test(name: person))
        await new.account.recover(with: code)
        #expect(new.account.phase == .active, "\(new.account.problem ?? "")")
    }

    @Test func aNewCodeIsShownHoweverLateItsAnswer() async throws {
        let network = try await LossyNetwork(to: testServer!), mac = try Machine("Studio", through: network.url)
        await mac.account.signIn(SignIn.test(name: person))
        mac.account.recoveryCodeSaved()
        #expect(!mac.account.needsRecoveryCode)
        try await until("it connects") { mac.account.isConnected }
        network.lose(4)
        await mac.account.newRecoveryCode()
        try await until("the code shows up by itself") { mac.account.recoveryCode != nil }
        let code = mac.account.recoveryCode!
        mac.account.recoveryCodeSaved()
        #expect(network.lost == 4 && !mac.account.needsRecoveryCode)

        // The same while recovering: the old code no longer works then, so trying again must not need it.
        let other = try await LossyNetwork(to: testServer!), new = try Machine("New Mac", through: other.url)
        await new.account.signIn(SignIn.test(name: person))
        other.lose(4)
        await new.account.recover(with: code)
        #expect(new.account.phase != .active && new.account.problem != nil && other.lost == 4)
        await new.account.recover(with: code)
        #expect(new.account.phase == .active && new.account.recoveryCode != nil && new.account.recoveryCode != code, "\(new.account.problem ?? "")")
    }

    @Test func aNewDeviceSeesAtOnceWhatIsOn() async throws {
        let (mac, _) = try await first("Studio"), phone = try Machine("Phone", .ios)
        mac.account.setHosting(true)
        try await add(phone, by: mac)
        try await until("the phone sees the Mac is on", seconds: 5) { phone.account.devices.first { $0.id == mac.id }.map { $0.isOnline && $0.isHosting } == true }
    }

    /// A server that is being moved, or one behind a broken proxy, must not make devices forget each other.
    @Test func onlyAClearNoSignsOut() async throws {
        let network = try await LossyNetwork(to: testServer!), mac = try Machine("Studio", through: network.url)
        await mac.account.signIn(SignIn.test(name: person))
        mac.account.recoveryCodeSaved()
        try await add(Machine("Phone", .ios), by: mac)
        #expect(mac.trusted.all.count == 1)
        for status in ["404 Not Found", "401 Unauthorized", "403 Forbidden", "500 Internal Server Error", "200 OK"] {
            network.answer(status)
            do { _ = try await AccountServer(url: network.url)!.challenge(); Issue.record("answered") } catch let refusal as AccountServer.Refusal { #expect(status.hasPrefix("\(refusal.status)")) } catch { #expect(status == "200 OK", "\(error)") }
            try mac.restart()
            try await Task.sleep(for: .milliseconds(400))
            #expect(mac.account.phase == .active && mac.trusted.all.count == 1 && !mac.account.isConnected, "\(status)")
        }
        network.answer(nil)
        try mac.restart()
        try await until("it is back") { mac.account.isConnected }
    }

    /// The live connection stays, and every look is refused. How long it waits goes by a clock that only this test moves, so a slow machine changes nothing.
    @Test func refusedLooksWaitLongerAndAHintDoesNot() async throws {
        let network = try await LossyNetwork(to: testServer!), mac = try Machine("Studio", through: network.url)
        // The server says "changed" after every connection, and on a slow machine that could come at any moment and start a look that nobody here counts.
        network.hidesHints()
        let began = ContinuousClock.now
        var time = began
        mac.account.now = { time }
        await mac.account.signIn(SignIn.test(name: person))
        mac.account.recoveryCodeSaved()
        try await until("it connects") { mac.account.isConnected }
        try await Task.sleep(for: .milliseconds(500))
        try await until("it has looked") { !mac.account.isSyncing }
        let list = try mac.list
        var looks = 0
        /// One more look, and its no has arrived.
        func looksAgain(_ why: String) async throws {
            looks += 1
            try await until(why) { network.answered >= looks && !mac.account.isSyncing }
            counts(why)
        }
        /// It asks itself every 2 seconds whether to look.
        func staysQuiet(_ why: String) async throws {
            try await Task.sleep(for: .seconds(3))
            counts(why)
        }
        /// The look of every minute comes in any case.
        func counts(_ why: String) {
            if began.duration(to: .now) < .seconds(55) { #expect(network.answered == looks, "\(why)") } else { looks = network.answered }
        }
        // So slow that it asks itself once more meanwhile.
        network.answer("403 Forbidden", after: 2.5)
        mac.account.lookAgain()
        try await looksAgain("a hint")
        network.answer("403 Forbidden")
        time += .milliseconds(3900)
        try await staysQuiet("4 seconds after the first no")
        time += .milliseconds(100)
        try await looksAgain("after 4 seconds")
        time += .milliseconds(7900)
        try await staysQuiet("8 seconds after the second")
        // The clock stands still, so these don't wait. They don't push the next one away either.
        for _ in 0..<4 {
            mac.account.lookAgain()
            try await looksAgain("a hint in the middle of waiting")
        }
        time += .milliseconds(100)
        try await looksAgain("8 seconds after the second, whatever came in between")
        #expect(try mac.account.phase == .active && mac.account.problem == nil && mac.account.isConnected && mac.list == list)
        // One that works sets it back.
        let looked = mac.account.lastLooked
        network.answer(nil)
        mac.account.lookAgain()
        try await until("it works") { mac.account.lastLooked != looked && !mac.account.isSyncing }
        network.answer("403 Forbidden")
        mac.account.lookAgain()
        try await looksAgain("a hint after one that worked")
        time += .seconds(4)
        try await looksAgain("after 4 seconds again")
    }

    @Test func twoFirstDevicesAtTheSameMoment() async throws {
        let a = try Machine("One"), b = try Machine("Two")
        async let one: Void = a.account.signIn(SignIn.test(name: person))
        async let two: Void = b.account.signIn(SignIn.test(name: person))
        _ = await (one, two)
        let (first, second) = a.account.phase == .active ? (a, b) : (b, a)
        #expect(first.account.phase == .active && second.account.phase == .waiting(code: nil), "\(a.account.problem ?? "") \(b.account.problem ?? "")")
        #expect(second.account.recoveryCode == nil && !second.account.needsRecoveryCode)
        try await until("the request arrives") { first.account.request != nil }
        // Changing one's mind takes the question away on the other device too.
        second.account.cancelJoining()
        #expect(second.account.phase == .signedOut)
        try await until("the question goes away") { first.account.request == nil }
    }

    /// It knows everything about a device from its sign-in, except its keys. So it can make up a list with only that device left
    /// on it, and keep the recovery code.
    @Test(.enabled(if: testDatabase != nil)) func aDishonestServerCantAddItsOwnDevice() async throws {
        let (mac, _) = try await first("Studio"), record = try mac.record
        func invented() throws -> (viewer: SoftwareKey, device: SoftwareKey, record: Data) {
            let viewer = SoftwareKey(), device = SoftwareKey()
            return (viewer, device, try JSONEncoder().encode(DeviceRecord(viewerKey: viewer.publicKey, deviceKey: device.publicKey, name: "Studio 2", platform: .mac)))
        }
        let bait = try invented(), thief = try invented(), kept = RecoveryCode()
        var log = AccountLog(account: try mac.list.account)
        try log.append(await log.entry(.start, device: bait.record, recoveryKey: kept.key.publicKey, signedBy: bait.viewer))
        try log.append(await log.entry(.add, device: record, signedBy: bait.viewer))
        try log.append(await log.entry(.remove, deviceID: Peer.id(of: bait.device.publicKey), signedBy: bait.viewer))
        try show(log)

        // The owner signs in again, and the server hands out that list.
        try mac.wipe()
        let asked = mac.viewerKey.used.value
        await mac.account.signIn(SignIn.test(name: person))
        try #require(mac.account.phase == .active, "\(mac.account.problem ?? "")")
        #expect(mac.account.devices.map(\.name) == ["Studio"] && mac.account.recoveryCode != nil && mac.viewerKey.used.value == asked + 1)

        // Now it uses the code it kept, and puts the Mac back beside its own device.
        let own = try mac.list, recover = try await own.entry(.recover, device: thief.record, recoveryKey: RecoveryCode().key.publicKey, signedBy: kept.key)
        #expect(throws: AccountError.self) { var log = own; try log.append(recover) }
        try log.append(await log.entry(.recover, device: thief.record, recoveryKey: RecoveryCode().key.publicKey, signedBy: kept.key))
        try log.append(await log.entry(.add, device: record, signedBy: thief.viewer))
        try show(log)
        try mac.restart()
        try await until("it notices") { mac.account.problem == AccountError.untrustedList.localizedDescription }
        #expect(mac.account.devices.map(\.name) == ["Studio"] && mac.trusted.all.isEmpty && mac.hosts.all.isEmpty)
    }

    /// Being taken off ends the account here, whatever comes after it.
    @Test(.enabled(if: testDatabase != nil)) func aDeviceComesBackOnlyWhenItsOwnPersonAsks() async throws {
        let (mac, _) = try await first("Studio"), laptop = try Machine("Laptop")
        try await add(laptop, by: mac)
        laptop.account.pause()
        var log = try laptop.list
        let record = try laptop.record
        try log.append(await log.entry(.remove, deviceID: laptop.id, signedBy: mac.viewerKey))
        try log.append(await log.entry(.add, device: record, signedBy: mac.viewerKey))
        try show(log)
        laptop.account.resume()
        try await until("it is out") { laptop.account.phase == .signedOut && laptop.trusted.all.isEmpty && laptop.hosts.all.isEmpty }
    }

    /// It answers in the approving device's place, and then passes its answer on with another list.
    @Test(.enabled(if: testDatabase != nil)) func aDishonestServerIsCaught() async throws {
        let (mac, _) = try await first("Studio"), laptop = try Machine("Laptop", .windows)
        await laptop.account.signIn(SignIn.test(name: person))
        try await until("the request arrives") { mac.account.request != nil }
        try change("UPDATE joins SET answer_nonce = zeroblob(32), answer_head = zeroblob(32) WHERE device = X'\(laptop.id)';")
        try await until("the laptop shows a code") { laptop.account.phase != .waiting(code: nil) }
        try await until("the Mac leaves it to whoever answered") { mac.account.request == nil }
        laptop.account.cancelJoining()

        await laptop.account.signIn(SignIn.test(name: person))
        laptop.account.pause()
        try await until("the request arrives") { mac.account.request != nil }
        await mac.account.look(at: mac.account.request!.id)
        try change("UPDATE joins SET answer_head = zeroblob(32) WHERE device = X'\(laptop.id)';")
        laptop.account.resume()
        try await until("both show a code") { laptop.account.phase != .waiting(code: nil) && mac.account.request?.code != nil }
        #expect(laptop.account.phase != .waiting(code: mac.account.request?.code))
        // Even if the person doesn't compare anything, the list must go on from what the other device showed.
        await mac.account.approve()
        #expect(await laptop.account.codesMatch())
        try await until("the laptop refuses") { laptop.account.phase == .signedOut }
        #expect(laptop.account.problem == AccountError.untrustedList.localizedDescription)
        #expect(laptop.hosts.all.isEmpty && laptop.trusted.all.isEmpty)
    }

    /// The server hands the approving device another record than the one the new device committed to.
    @Test(.enabled(if: testDatabase != nil)) func aSwappedRevealAddsNobody() async throws {
        let (mac, _) = try await first("Studio"), laptop = try Machine("Laptop", .windows)
        await laptop.account.signIn(SignIn.test(name: person))
        // It never gets to reveal its own.
        laptop.account.pause()
        try await until("the request arrives") { mac.account.request != nil }
        await mac.account.look(at: mac.account.request!.id)
        func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }
        let other = try JSONEncoder().encode(DeviceRecord(viewerKey: SoftwareKey().publicKey, deviceKey: SoftwareKey().publicKey, name: "Laptop", platform: .windows))
        try change("UPDATE joins SET reveal_nonce = X'\(hex(Data(repeating: 7, count: 32)))', reveal_device = X'\(hex(other))' WHERE device = X'\(laptop.id)';")
        try await until("the Mac drops the request") { mac.account.request == nil }
        await mac.account.approve()
        laptop.account.resume()
        try await Task.sleep(for: .seconds(1))
        #expect(try mac.list.devices.count == 1 && mac.account.devices.map(\.name) == ["Studio"], "nobody was added")
        #expect(laptop.account.phase != .active && laptop.trusted.all.isEmpty && mac.trusted.all.isEmpty)
    }

    /// The server goes back to the list from before a removal. Devices that have the newer one keep it.
    @Test(.enabled(if: testDatabase != nil)) func anOlderListDoesNotBringARemovedDeviceBack() async throws {
        let (mac, _) = try await first("Studio"), laptop = try Machine("Laptop", .windows), phone = try Machine("Phone", .ios)
        try await add(laptop, by: mac)
        try await add(phone, by: mac)
        try await until("the laptop knows the phone") { laptop.account.devices.contains { $0.id == phone.id } }
        await mac.account.remove(try #require(mac.account.devices.first { $0.id == phone.id }))
        try await until("the laptop hears") { !laptop.account.devices.contains { $0.id == phone.id } }

        let newer = try mac.list
        let older = try AccountLog(account: newer.account, entries: Array(newer.entries.dropLast()))
        #expect(older.devices.contains { $0.id == phone.id })
        try show(older)
        try mac.restart()
        try laptop.restart()
        try await until("both connect") { mac.account.isConnected && laptop.account.isConnected }
        try await Task.sleep(for: .seconds(2))
        for machine in [mac, laptop] {
            #expect(machine.account.phase == .active, "\(machine.name)")
            #expect(!machine.account.devices.contains { $0.id == phone.id }, "\(machine.name)")
            #expect(machine.trusted.peer(withKey: phone.viewerKey.publicKey) == nil, "\(machine.name)")
        }

        // A change on top of what it has: the server knows nothing newer. It gives up and says so. The suite's time limit catches one that never does.
        await mac.account.newRecoveryCode()
        #expect(mac.account.problem != nil)
        #expect(!mac.account.devices.contains { $0.id == phone.id } && mac.trusted.peer(withKey: phone.viewerKey.publicKey) == nil)
    }

    /// From now on the server has this list for the account, whatever it was before.
    private func show(_ log: AccountLog) throws {
        func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }
        var sql = "DELETE FROM entries WHERE account = X'\(log.account)';"
        for (number, entry) in log.entries.enumerated() {
            sql += "INSERT INTO entries VALUES (X'\(log.account)', \(number), X'\(hex(entry.body))', X'\(hex(entry.signer))', X'\(hex(entry.signature))');"
        }
        try change(sql)
    }

    private func change(_ sql: String) throws {
        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        try #require(sqlite3_open(testDatabase, &database) == SQLITE_OK)
        sqlite3_busy_timeout(database, 5000)
        try #require(sqlite3_exec(database, "BEGIN; " + sql + "COMMIT;", nil, nil, nil) == SQLITE_OK, "\(String(cString: sqlite3_errmsg(database)))")
    }
}

/// Passes everything on to the server, but can lose its answers to changes of the list, or hold one back.
private final class LossyNetwork: @unchecked Sendable {
    private let listener: NWListener, server: NWEndpoint, lock = NSLock(), queue = DispatchQueue(label: "lossy")
    private var toLose = 0, hasLost = 0, hasAnswered = 0, status: String?, toHold: Data?, toStop: Data?, delay = 0.0, isHiding = false, held: [@Sendable () -> Void] = []
    var isHolding: Bool { lock.withLock { !held.isEmpty } }
    var lost: Int { lock.withLock { hasLost } }
    var url: URL { URL(string: "http://127.0.0.1:\(listener.port!.rawValue)")! }

    init(to url: URL) async throws {
        server = .hostPort(host: .init(url.host()!), port: .init(rawValue: UInt16(url.port!))!)
        listener = try localListener()
        listener.newConnectionHandler = { [weak self] in self?.join($0) }
        listener.start(queue: queue)
        while listener.port?.rawValue ?? 0 == 0 { try await Task.sleep(for: .milliseconds(5)) }
    }
    deinit { listener.cancel() }

    func lose(_ count: Int) { lock.withLock { toLose = count } }
    /// The server gets this request, but its answer waits.
    func hold(_ request: String) { lock.withLock { toHold = Data(request.utf8) } }
    func letGo() {
        let all = lock.withLock { defer { held = []; toHold = nil }; return held }
        queue.async { all.forEach { $0() } }
    }
    /// The server never gets these requests.
    func stop(_ request: String) { lock.withLock { toStop = Data(request.utf8) } }
    /// Answers everything itself, as a broken proxy does.
    func answer(_ status: String?, after seconds: Double = 0) { lock.withLock { self.status = status; delay = seconds } }
    /// The app never hears that something changed.
    func hidesHints() { lock.withLock { isHiding = true } }
    /// How many it has answered itself.
    var answered: Int { lock.withLock { hasAnswered } }

    private func join(_ app: NWConnection) {
        let far = NWConnection(to: server, using: .tcp)
        let dropsAnswer = OSAllocatedUnfairLock(initialState: false), holdsAnswer = OSAllocatedUnfairLock(initialState: false)
        @Sendable func pass(from: NWConnection, to: NWConnection, isAnswer: Bool) {
            from.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] data, _, isComplete, error in
                var data = data
                // As long as before, so that the frame around it stays right.
                if isAnswer, lock.withLock({ isHiding }), let word = data?.range(of: Data(#"{"changed":"#.utf8)) { data?.replaceSubrange(word, with: Data(#"{"nothing":"#.utf8)) }
                if data != nil, isAnswer, dropsAnswer.withLock({ $0 }) {
                    lock.withLock { hasLost += 1 }
                    app.forceCancel(); far.cancel()
                    return
                }
                if let data, !isAnswer, let toStop = lock.withLock({ toStop }), data.range(of: toStop) != nil {
                    app.forceCancel(); far.cancel()
                    return
                }
                // A request begins with a letter. What goes over an open WebSocket doesn't, and passes.
                if let first = data?.first, first < 0x80, !isAnswer, let (status, delay) = lock.withLock({ status.map { ($0, delay) } }) {
                    lock.withLock { hasAnswered += 1 }
                    queue.asyncAfter(deadline: .now() + delay) {
                        app.send(content: Data("HTTP/1.1 \(status)\r\nContent-Type: text/html\r\nContent-Length: 6\r\nConnection: close\r\n\r\n<html>".utf8), contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in far.cancel() })
                    }
                    return
                }
                if let data, isAnswer, holdsAnswer.withLock({ holds in let now = holds; holds = false; return now }) {
                    lock.withLock { held.append { to.send(content: data, completion: .idempotent); pass(from: from, to: to, isAnswer: true) } }
                    return
                }
                if let data {
                    if !isAnswer, let toHold = lock.withLock({ toHold }), data.range(of: toHold) != nil { holdsAnswer.withLock { $0 = true } }
                    if !isAnswer, data.range(of: Data("POST /v1/entries".utf8)) != nil {
                        let drops = lock.withLock { () -> Bool in if toLose > 0 { toLose -= 1; return true }; return false }
                        dropsAnswer.withLock { $0 = drops }
                    }
                    to.send(content: data, completion: .idempotent)
                }
                if isComplete || error != nil { app.cancel(); far.cancel(); return }
                pass(from: from, to: to, isAnswer: isAnswer)
            }
        }
        app.start(queue: queue); far.start(queue: queue)
        pass(from: app, to: far, isAnswer: false)
        pass(from: far, to: app, isAnswer: true)
    }
}
