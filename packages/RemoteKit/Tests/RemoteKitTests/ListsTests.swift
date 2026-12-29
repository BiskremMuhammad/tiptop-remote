#if os(macOS)
import CryptoKit
import Foundation
import os
import Testing
@testable import RemoteKit

/// Another program of the same user can change every file of the Mac app, but not its keychain.
@Suite struct ListsTests {
    let folder = keyFolder(), keychain = PretendKeychain(), phone = SoftwareKey(), laptop = SoftwareKey(), evil = SoftwareKey()
    let secret = SymmetricKey(size: .bits256)
    func cleanUp() { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path); try? FileManager.default.removeItem(at: folder) }
    func file(_ name: String) -> URL { folder.appending(path: name) }

    /// One start of the app.
    func start() throws -> GuardedLists { try GuardedLists(folder: folder, keychain: keychain, names: ListName.all) }
    func names(_ lists: any Lists, _ name: String = ListName.devices) throws -> [String] { try PeerStore(name, in: lists).all.map(\.name) }
    func bytes(_ peers: [(SoftwareKey, String)]) throws -> Data { try JSONEncoder().encode(peers.map { Peer(key: $0.0.publicKey, name: $0.1) }) }
    /// A Mac in use, with two devices, a computer and a PIN with one wrong try.
    @discardableResult func inUse() throws -> GuardedLists {
        let lists = try start(), devices = try PeerStore(ListName.devices, in: lists)
        _ = try devices.trust(key: phone.publicKey, name: "Phone")
        _ = try devices.trust(key: laptop.publicKey, name: "Laptop")
        _ = try PeerStore(ListName.hosts, in: lists).trust(key: SoftwareKey().publicKey, name: "Studio")
        let pin = try PINStore(ListName.pin, in: lists, sealingKey: secret)
        try pin.pretend("246810")
        _ = try pin.check(Data(count: 32), for: Data())
        return lists
    }
    /// All files as they are now, and putting them back.
    func copy() throws -> [String: Data] {
        try Dictionary(uniqueKeysWithValues: FileManager.default.contentsOfDirectory(atPath: folder.path).map { ($0, try Data(contentsOf: file($0))) })
    }
    func putBack(_ files: [String: Data]) throws { for (name, data) in files { try data.write(to: file(name)) } }

    // MARK: The two attacks. With plain files, as before, they work.

    @Test(arguments: [false, true]) func aProgramThatPutsItselfOnTheList(isGuarded: Bool) async throws {
        defer { cleanUp() }
        let first: any Lists = isGuarded ? try start() : PlainLists(folder)
        _ = try PeerStore(ListName.devices, in: first).trust(key: phone.publicKey, name: "Phone")
        for name in [ListName.devices, ListName.devices + ".2"] { try bytes([(phone, "Phone"), (evil, "Evil")]).write(to: file(name)) }
        if isGuarded {
            let lists = try start()
            #expect(lists.refused == [ListName.devices])
            #expect(throws: ListError.refused) { try PeerStore(ListName.devices, in: lists) }
            return
        }
        let host = SoftwareKey(), owner = SoftwareKey(), known = AccountKeys(), pin = try temporaryPINs("246810", by: owner), stolen = try temporaryPINs(), hosts = try temporaryStore()
        _ = try hosts.trust(key: host.publicKey, name: "Mac")
        known.become([owner.publicKey])
        let (near, far) = try await connectedPair()
        let mac = HostAuthenticator(key: host, name: "Mac", devices: try PeerStore(ListName.devices, in: PlainLists(folder)), pin: pin, timeout: .seconds(10)) { _ in nil }
        let viewer = ViewerAuthenticator(key: evil, deviceKey: SoftwareKey(), name: "Evil", hosts: hosts, accountKeys: known, pin: stolen, wallpapers: nil, timeout: .seconds(10), askPIN: { _, _ in .cancel }, confirmCode: { _, _ in false })
        async let opened = mac.authenticate(far)
        async let inside = viewer.authenticate(near, picked: .known(host.publicKey, name: "Air"))
        _ = try await (opened, inside)
        #expect(stolen.record == pin.record)
    }

    @Test(arguments: [false, true]) @MainActor func aMadeUpAccount(isGuarded: Bool) async throws {
        defer { cleanUp() }
        let viewer = SoftwareKey(), device = SoftwareKey(), id = String(repeating: "ab", count: 16), server = URL(string: "https://api.example.com")!
        func record(_ viewer: SoftwareKey, _ device: SoftwareKey, _ name: String) throws -> Data {
            try JSONEncoder().encode(DeviceRecord(viewerKey: viewer.publicKey, deviceKey: device.publicKey, name: name, platform: .mac, look: nil))
        }
        func account(by owner: SoftwareKey) async throws -> Data {
            var log = AccountLog(account: id)
            try log.append(try await log.entry(.start, device: record(owner, SoftwareKey(), "First"), recoveryKey: SoftwareKey().publicKey, signedBy: owner, reason: ""))
            try log.append(try await log.entry(.add, device: record(viewer, device, "Mac"), signedBy: owner, reason: ""))
            struct Saved: Encodable { var server: URL, account: String, entries: [AccountEntry] }
            return try JSONEncoder().encode(Saved(server: server, account: id, entries: log.entries))
        }
        func open(_ lists: any Lists) throws -> AccountService.Phase? {
            let service = try AccountService(server: server, lists: lists, viewerKey: viewer, deviceKey: device, name: "Mac", platform: .mac, look: nil)
            return service?.phase
        }
        let real = try await account(by: phone), fake = try await account(by: evil)
        // The real one was saved by the app, and works.
        if isGuarded { try start().write(ListName.account, real, takesAway: false) } else { try real.writePrivately(to: file(ListName.account)) }
        if isGuarded { #expect(try open(start()) == .active) }
        try fake.write(to: file(ListName.account))
        if isGuarded { #expect(throws: ListError.refused) { try open(start()) } } else { #expect(try open(PlainLists(folder)) == .active) }
    }

    // MARK: What is refused

    @Test(arguments: [ListName.devices, ListName.hosts, ListName.account, ListName.pin]) func aChangedMissingOrSwappedListIsRefused(_ name: String) throws {
        defer { cleanUp() }
        let lists = try inUse()
        if name == ListName.account { try lists.write(name, Data("an account".utf8), takesAway: false) }
        let good = try copy(), slots = good.keys.filter { $0.hasPrefix(name) }
        func isRefused() throws { #expect(try start().refused == [name]); #expect(throws: ListError.refused) { try start().read(name) } }
        for slot in slots { try (good[slot]! + [32]).write(to: file(slot)) }
        try isRefused()
        let other = name == ListName.devices ? ListName.hosts : ListName.devices
        for slot in slots { try good.first { $0.key.hasPrefix(other) }!.value.write(to: file(slot)) }
        try isRefused()
        for slot in slots { try FileManager.default.removeItem(at: file(slot)) }
        try isRefused()
        try putBack(good)
        #expect(try start().refused.isEmpty)
    }

    @Test func theSameBytesUnderAnotherNameAreRefused() throws {
        defer { cleanUp() }
        let lists = try start(), same = try bytes([(phone, "Phone")])
        try lists.write(ListName.devices, same, takesAway: false)
        let print = try #require((JSONDecoder().decode([String: Data].self, from: keychain.items[GuardedLists.item]!))[ListName.devices])
        try lists.write(ListName.hosts, same, takesAway: false)
        #expect(try JSONDecoder().decode([String: Data].self, from: keychain.items[GuardedLists.item]!)[ListName.hosts] != print)
    }

    @Test func anOlderListDoesNotBringBackARemovedDevice() throws {
        defer { cleanUp() }
        let lists = try inUse(), before = try copy()
        try PeerStore(ListName.devices, in: lists).remove(key: laptop.publicKey)
        #expect(try names(start()) == ["Phone"])
        try putBack(before)
        for slot in [ListName.devices, ListName.devices + ".2"] { if before[slot] == nil { try? FileManager.default.removeItem(at: file(slot)) } }
        #expect((try? names(start()))?.contains("Laptop") != true)
        // And with nothing but old ones in both places it is refused.
        for slot in [ListName.devices, ListName.devices + ".2"] { try bytes([(phone, "Phone"), (laptop, "Laptop")]).write(to: file(slot)) }
        #expect(try start().refused == [ListName.devices])
    }

    @Test func anOlderPINFileDoesNotGiveNewTries() throws {
        defer { cleanUp() }
        let lists = try inUse(), before = try copy(), pin = try PINStore(ListName.pin, in: lists, sealingKey: secret)
        for _ in 1...4 { _ = try pin.check(Data(count: 32), for: Data()) }
        #expect(pin.isLocked)
        for slot in [ListName.pin, ListName.pin + ".2"] { try (before[slot] ?? before[ListName.pin]!).write(to: file(slot)) }
        #expect(throws: ListError.refused) { try PINStore(ListName.pin, in: start(), sealingKey: secret) }
    }

    // MARK: Cut off

    /// The new file is written, the keychain never heard of it: the old list counts, and the unused one can't be slipped in.
    @Test func cutOffBeforeTheKeychainTheOldListCounts() throws {
        defer { cleanUp() }
        let lists = try inUse()
        keychain.refusesToReplace = true
        #expect(throws: IdentityError.self) { try PeerStore(ListName.devices, in: lists).trust(key: evil.publicKey, name: "New") }
        keychain.refusesToReplace = false
        let next = try start()
        #expect(try next.refused.isEmpty && names(next) == ["Phone", "Laptop"])
        _ = try PeerStore(ListName.devices, in: next).trust(key: evil.publicKey, name: "New")
        #expect(try names(start()) == ["Phone", "Laptop", "New"])
    }

    /// The keychain has the new fingerprint: only the new file counts, though the old one is still there.
    @Test func cutOffAfterTheKeychainTheNewListCounts() throws {
        defer { cleanUp() }
        let lists = try inUse()
        for wanted in [["Phone"], []] as [[String]] {
            let store = try PeerStore(ListName.devices, in: lists)
            try store.remove(key: store.all.last!.key)
            #expect(try start().refused.isEmpty && names(start()) == wanted)
        }
    }

    /// The disk is full, or somebody locked the folder so that a removal can't be saved.
    @Test func aRemovalThatCannotBeSavedStillHolds() throws {
        defer { cleanUp() }
        let lists = try inUse(), store = try PeerStore(ListName.devices, in: lists)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        #expect(throws: (any Error).self) { try store.trust(key: evil.publicKey, name: "New") }
        #expect(try names(start()) == ["Phone", "Laptop"])
        // The keychain takes the shorter list itself, so the other devices are still there after a restart.
        try store.remove(key: phone.publicKey)
        #expect(try store.all.map(\.name) == ["Laptop"] && start().refused.isEmpty && names(start()) == ["Laptop"])
        // With room again, the next change goes into a file as always, and the keychain has only fingerprints.
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        try store.rename(key: laptop.publicKey, to: "My laptop")
        #expect(try names(start()) == ["My laptop"])
        #expect(try JSONDecoder().decode([String: Data].self, from: keychain.items[GuardedLists.item]!).values.allSatisfy { $0.count <= 32 })
    }

    /// The owner is told until the removal holds, and it is tried again until it does.
    @Test(arguments: [false, true]) @MainActor func aRemovalIsTriedUntilTheKeychainTakesIt(isWholeList: Bool) async throws {
        defer { cleanUp() }
        let lists = try inUse(), store = try PeerStore(ListName.devices, in: lists), clock = PretendClock(), said = OSAllocatedUnfairLock<[Bool]>(initialState: [])
        lists.keepTrying(sleep: clock.sleep) { waiting in said.withLock { $0.append(waiting) } }
        keychain.refusesToReplace = true
        #expect(throws: ListError.notYet) { if isWholeList { try lists.remove(ListName.devices) } else { try store.remove(key: phone.publicKey) } }
        if !isWholeList { #expect(store.all.map(\.name) == ["Laptop"]) }
        for _ in 1...3 { await clock.isWaiting(); await clock.ring() }
        #expect(said.withLock { $0 } == [true])
        // Adding somebody fails meanwhile, and doesn't undo the removal.
        if !isWholeList { #expect(throws: IdentityError.self) { try store.trust(key: evil.publicKey, name: "New") } }
        keychain.refusesToReplace = false
        await clock.isWaiting(); await clock.ring()
        await until { said.withLock { $0.count } == 2 }
        #expect(said.withLock { $0 } == [true, false] && clock.sleepers == 0)
        #expect(try start().refused.isEmpty && names(start()) == (isWholeList ? [] : ["Laptop"]))
        // The next failure starts it again.
        keychain.refusesToReplace = true
        #expect(throws: ListError.notYet) { try lists.remove(ListName.hosts) }
        await clock.isWaiting()
        #expect(said.withLock { $0 } == [true, false, true])
        keychain.refusesToReplace = false
        await clock.ring()
        await until { !lists.isUnsaved }
        #expect(try names(start(), ListName.hosts) == [])
    }

    /// Otherwise the waiting sign-out could be saved after the new sign-in, and take it away.
    @Test @MainActor func nobodySignsInWhileASignOutIsWaiting() async throws {
        defer { cleanUp() }
        let lists = try inUse(), clock = PretendClock()
        // Nobody listens there, so a sign-in that does begin fails at once.
        let account = try #require(try AccountService(server: URL(string: "http://127.0.0.1:9")!, lists: lists, viewerKey: SoftwareKey(), deviceKey: SoftwareKey(), name: "Mac", platform: .mac, look: nil))
        let provider = AccountService.Provider(id: "test") { _ in throw IdentityError.cancelled }
        lists.keepTrying(sleep: clock.sleep) { _ in }
        try lists.write(ListName.account, Data("an account".utf8), takesAway: false)
        keychain.refusesToReplace = true
        account.cancelJoining()
        await clock.isWaiting()
        await account.signIn(provider)
        #expect(account.phase == .signedOut && account.problem == ListError.notYet.localizedDescription)
        keychain.refusesToReplace = false
        await clock.ring()
        await until { !lists.isUnsaved }
        await account.signIn(provider)
        #expect(account.problem != nil && account.problem != ListError.notYet.localizedDescription)
        #expect(try start().read(ListName.account) == nil)
    }

    /// A newer change that is saved replaces the waiting one, which must not come back over it.
    @Test @MainActor func aWaitingRemovalNeverUndoesANewerChange() async throws {
        defer { cleanUp() }
        let lists = try inUse(), store = try PeerStore(ListName.devices, in: lists), clock = PretendClock(), isOver = OSAllocatedUnfairLock(initialState: false)
        lists.keepTrying(sleep: clock.sleep) { waiting in isOver.withLock { $0 = !waiting } }
        keychain.refusesToReplace = true
        #expect(throws: ListError.notYet) { try store.remove(key: phone.publicKey) }
        await clock.isWaiting()
        keychain.refusesToReplace = false
        _ = try store.trust(key: evil.publicKey, name: "New")
        await clock.ring()
        await until { isOver.withLock { $0 } }
        #expect(isOver.withLock { $0 })
        #expect(try names(start()) == ["Laptop", "New"] && clock.sleepers == 0)
    }

    @Test func aSecondCopyOfTheAppCannotPutAnOldListBack() throws {
        defer { cleanUp() }
        let first = try inUse(), second = try start(), old = try PeerStore(ListName.devices, in: second)
        try PeerStore(ListName.devices, in: first).remove(key: laptop.publicKey)
        #expect(throws: ListError.openTwice) { try old.trust(key: evil.publicKey, name: "New") }
        #expect(try names(start()) == ["Phone"])
    }

    // MARK: Hosting

    /// Turned on by another program, put back, or damaged: hosting is off, and nothing else happens.
    @Test func onlyTiptopTurnsHostingOn() throws {
        defer { cleanUp() }
        let on = HostingSwitch.newOn(), slots = [ListName.hosting, ListName.hosting + ".2"]
        func plant() throws { for slot in slots { try on.writePrivately(to: file(slot)) } }
        #expect(try !HostingSwitch(in: start()).isOn)
        try plant()
        #expect(try !HostingSwitch(in: start()).isOn)
        try HostingSwitch(in: start()).turnOn()
        #expect(try HostingSwitch(in: start()).isOn)
        try HostingSwitch(in: start()).turnOff()
        try plant()
        #expect(try !HostingSwitch(in: start()).isOn && start().refused.isEmpty)
        try HostingSwitch(in: start()).turnOn()
        for slot in slots { try Data("no".utf8).writePrivately(to: file(slot)) }
        #expect(try !HostingSwitch(in: start()).isOn && start().refused.isEmpty)
        // And the owner can turn it on again.
        try HostingSwitch(in: start()).turnOn()
        #expect(try HostingSwitch(in: start()).isOn)
    }

    /// Off has to work without the owner, and stay off, even when the keychain fails.
    @Test func turningHostingOffHoldsWhenTheKeychainFails() throws {
        defer { cleanUp() }
        let hosting = try HostingSwitch(in: start())
        try hosting.turnOn()
        let copy = try Data(contentsOf: file(ListName.hosting))
        keychain.refusesToReplace = true
        #expect(throws: IdentityError.self) { try hosting.turnOff() }
        #expect(!hosting.isOn)
        keychain.refusesToReplace = false
        // Trying again, as the app does, settles it: even an exact copy put back is off.
        try hosting.turnOff()
        for slot in [ListName.hosting, ListName.hosting + ".2"] { try copy.writePrivately(to: file(slot)) }
        #expect(try !HostingSwitch(in: start()).isOn)
    }

    /// The same when the app was closed before the keychain worked again. The next start settles it.
    @Test func hostingWithoutItsFileIsSettledAtTheNextStart() throws {
        defer { cleanUp() }
        let app = { try KeychainStorage(folder: folder, keychain: keychain).lists() }, hosting = try HostingSwitch(in: app())
        try hosting.turnOn()
        let copy = try Data(contentsOf: file(ListName.hosting))
        keychain.refusesToReplace = true
        #expect(throws: IdentityError.self) { try hosting.turnOff() }
        keychain.refusesToReplace = false
        #expect(try !HostingSwitch(in: app()).isOn)
        for slot in [ListName.hosting, ListName.hosting + ".2"] { try copy.writePrivately(to: file(slot)) }
        #expect(try !HostingSwitch(in: app()).isOn)
    }

    // MARK: Starting over

    @Test func aNewMacBelievesNoFiles() throws {
        defer { cleanUp() }
        try bytes([(evil, "Evil")]).writePrivately(to: file(ListName.devices))
        let keys = KeychainStorage(folder: folder, keychain: keychain)
        _ = try keys.blob("host.key") { Data("new".utf8) }
        #expect(try names(keys.lists()).isEmpty)
    }

    @Test func startingOverIsEmptyAndDropsWhatTheAccountBrought() throws {
        defer { cleanUp() }
        let lists = try inUse()
        try lists.write(ListName.account, Data("an account".utf8), takesAway: false)
        try PeerStore(ListName.devices, in: lists).matchAccount([Peer(key: evil.publicKey, name: "From the account")])
        try FileManager.default.removeItem(at: file(ListName.account))
        let next = try start()
        #expect(next.refused == [ListName.account])
        // Cut off at any step, the account is still refused, so nobody stays trusted without it.
        for steps in 0...1 {
            keychain.replacesLeft = steps
            #expect(throws: (any Error).self) { try start().startOver() }
            keychain.replacesLeft = .max
            #expect(try start().refused == [ListName.account])
        }
        try start().startOver()
        #expect(try start().refused.isEmpty && start().read(ListName.account) == nil)
        #expect(try names(start()) == ["Phone", "Laptop"])
    }
}
#endif
