#if os(macOS)
import CryptoKit
import Foundation
import Testing
@testable import RemoteKit

/// `swift test` may not use the real keychain, so this one stands in for it and can refuse at every step.
final class PretendKeychain: Keychain {
    var items: [String: Data] = [:]
    var refusesToRead = false, refusesToAdd = false, refusesToReplace = false, replacesLeft = Int.max, forgets = false, damages = false
    /// Only this one comes back damaged.
    var damaged: String?
    /// Another copy of the app puts this in just before our own add.
    var faster: Data?
    /// The next adds that still work, and the next changes of any kind.
    var addsLeft = Int.max, stepsLeft = Int.max
    private func step() throws { if stepsLeft == 0 { throw IdentityError.keychain(errSecInteractionNotAllowed) }; stepsLeft -= 1 }
    /// Without the fingerprints.
    var keys: [String: Data] { items.filter { $0.key != GuardedLists.item } }

    func read(_ name: String) throws -> Data? {
        if refusesToRead { throw IdentityError.keychain(errSecInteractionNotAllowed) }
        return damages || damaged == name ? items[name].map { $0 + [0] } : items[name]
    }
    func add(_ name: String, _ data: Data) throws -> Bool {
        if refusesToAdd || addsLeft == 0 { throw IdentityError.keychain(errSecMissingEntitlement) }
        try step()
        addsLeft -= 1
        if let faster, name != GuardedLists.item { items[name] = faster }
        guard items[name] == nil else { return false }
        if !forgets { items[name] = data }
        return true
    }
    func remove(_ name: String) throws { try step(); items[name] = nil }
    func replace(_ name: String, _ data: Data) throws {
        if refusesToReplace || replacesLeft == 0 || items[name] == nil { throw IdentityError.keychain(errSecItemNotFound) }
        try step()
        replacesLeft -= 1
        items[name] = data
    }
}

@Suite struct KeyStorageTests {
    let folder = keyFolder(), keychain = PretendKeychain(), made = Counter()
    let old = Data("the key of an older version".utf8)
    var file: URL { folder.appending(path: "host.key") }

    /// One start of the app. Every start makes a new storage, like the app does.
    func start() throws -> Data {
        try KeychainStorage(folder: folder, keychain: keychain).blob("host.key", check: { _ in }) { made.increment(); return Data("new key \(made.value)".utf8) }
    }
    func cleanUp() { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path); try? FileManager.default.removeItem(at: folder) }

    // MARK: A new Mac

    @Test func aNewMacMakesOneKeyAndNeverWritesItToAFile() throws {
        defer { cleanUp() }
        let first = try start()
        #expect(keychain.keys == ["host.key": first])
        #expect(KeychainStorage.isMark(file))
        for _ in 1...3 { #expect(try start() == first) }
        #expect(made.value == 1)
    }

    @Test func withoutTheKeychainANewMacGetsNoKeyAtAll() throws {
        defer { cleanUp() }
        keychain.refusesToAdd = true
        #expect(throws: IdentityError.self) { try start() }
        keychain.refusesToRead = true
        #expect(throws: IdentityError.self) { try start() }
        #expect(!FileManager.default.fileExists(atPath: file.path) && keychain.items.isEmpty)
    }

    @Test(arguments: [true, false]) func aNewKeyTheKeychainDoesNotGiveBackIsNotUsed(_ damages: Bool) throws {
        defer { cleanUp() }
        (keychain.forgets, keychain.damages) = (!damages, damages)
        #expect(throws: IdentityError.keychain(errSecDecode)) { try start() }
        #expect(!FileManager.default.fileExists(atPath: file.path) && keychain.items.isEmpty)
    }

    @Test func twoCopiesStartedAtOnceUseTheSameKey() throws {
        defer { cleanUp() }
        keychain.faster = Data("the other copy's".utf8)
        #expect(try start() == keychain.faster)
        #expect(try start() == keychain.faster)
    }

    // MARK: Never a new identity by accident

    @Test func aMacWhoseKeysAreGoneSaysSo() throws {
        defer { cleanUp() }
        _ = try start()
        // Restored on another Mac: the files came along, the keychain didn't.
        keychain.items = [:]
        #expect(throws: IdentityError.keysLost) { try start() }
        keychain.refusesToRead = true
        #expect(throws: IdentityError.keychain(errSecInteractionNotAllowed)) { try start() }
        #expect(made.value == 1 && keychain.keys.isEmpty)
    }

    @Test func aFileThatCannotBeReadIsNoReasonForANewKey() throws {
        defer { cleanUp() }
        try old.writePrivately(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        #expect(throws: CocoaError.self) { try start() }
        #expect(throws: CocoaError.self) { try KeyFolder(folder).blob("host.key", check: { _ in }) { made.increment(); return Data() } }
        #expect(made.value == 0 && keychain.items.isEmpty)
    }

    @Test func aKeyPutInTheFileLaterIsIgnored() throws {
        defer { cleanUp() }
        let mine = try start(), planted = Data("planted".utf8)
        try FileManager.default.removeItem(at: file)
        try planted.writePrivately(to: file)
        #expect(try start() == mine)
        #expect(try Data(contentsOf: file) == planted && keychain.items["host.key"] == mine)
    }

    /// A program without the app's signature hears "not allowed", never "nothing there".
    @Test func theRealKeychainIsClosedToOtherPrograms() {
        #expect(throws: IdentityError.keychain(errSecMissingEntitlement)) { try SystemKeychain().read("test.key") }
        #expect(throws: IdentityError.keychain(errSecMissingEntitlement)) { try SystemKeychain().add("test.key", Data([1])) }
    }
}
/// A keychain that fails for a moment must never make the app believe a file that other software can change.
@Suite struct FailingKeychainTests {
    let folder = keyFolder(), keychain = PretendKeychain(), names = ["host.key", "viewer.key", "storage.key"], evil = SoftwareKey()
    func file(_ name: String) -> URL { folder.appending(path: name) }
    /// One start of the app, up to who is on the list.
    func start() throws -> [String] {
        let keys = KeychainStorage(folder: folder, keychain: keychain)
        for name in names { _ = try keys.blob(name, check: { _ in }) { Data("new".utf8) } }
        return try PeerStore(ListName.devices, in: keys.lists()).all.map(\.name)
    }
    func plant(_ keys: [String]) throws {
        for name in keys { try FileManager.default.removeItem(at: file(name)); try Data("planted".utf8).writePrivately(to: file(name)) }
        try JSONEncoder().encode([Peer(key: evil.publicKey, name: "Evil")]).writePrivately(to: file(ListName.devices))
    }

    @Test(arguments: [["host.key"], ["host.key", "viewer.key", "storage.key"]]) func afterTheKeychainWasUsedPlantedFilesGetNobodyIn(_ planted: [String]) throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(try start().isEmpty)
        let kept = keychain.items
        try plant(planted)
        keychain.refusesToRead = true
        #expect(throws: IdentityError.self) { try start() }
        keychain.refusesToRead = false
        // The next try works: this Mac's own keys and list, nothing to set up again.
        #expect(try start().isEmpty && keychain.items == kept)
    }

    // MARK: Trying again by itself

    func files() throws -> [String: Data] {
        guard FileManager.default.fileExists(atPath: folder.path) else { return [:] }
        return try Dictionary(uniqueKeysWithValues: FileManager.default.contentsOfDirectory(atPath: folder.path).map { ($0, KeychainStorage.isMark(file($0)) ? Data("a folder".utf8) : try Data(contentsOf: file($0))) })
    }
    /// A Mac in use with one device, whose keychain stops answering.
    func inUseThenFailing() throws {
        _ = try start()
        let keys = KeychainStorage(folder: folder, keychain: keychain)
        for name in names { _ = try keys.blob(name, check: { _ in }) { Data() } }
        _ = try PeerStore(ListName.devices, in: keys.lists()).trust(key: SoftwareKey().publicKey, name: "Phone")
        keychain.refusesToRead = true
    }

    @Test @MainActor func afterThreeFailuresItStartsByItselfAndChangedNothing() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try inUseThenFailing()
        let before = try files(), kept = keychain.items, clock = PretendClock()
        var attempts = 0
        let starting = Starting(sleep: clock.sleep) { attempts += 1; return try start() }
        for wait in [2, 5, 15] {
            await clock.isWaiting()
            #expect(clock.waits.last == .seconds(wait) && (try? starting.result.get()) == nil)
            #expect(try files() == before && keychain.items == kept)
            if wait == 15 { keychain.refusesToRead = false }
            await clock.ring()
        }
        await until { attempts == 4 }
        #expect(try starting.result.get() == ["Phone"] && attempts == 4)
        #expect(try files() == before && keychain.items == kept && clock.waits.count == 3)
    }

    @Test @MainActor func itGoesOnEveryMinute() async throws {
        let clock = PretendClock()
        let starting = Starting<Int>(sleep: clock.sleep) { throw IdentityError.keychain(errSecInteractionNotAllowed) }
        for _ in 1...6 { await clock.isWaiting(); await clock.ring() }
        await clock.isWaiting()
        #expect(clock.waits == [2, 5, 15, 30, 60, 60, 60].map { .seconds($0) })
        // Waking up doesn't wait for the minute, and there is still only one timer.
        starting.keychainMayWork()
        await until { clock.waits.count == 8 }
        await clock.isWaiting()
        #expect(clock.waits.count == 8 && clock.sleepers == 1)
    }

    @Test @MainActor func aListThatTurnsOutChangedIsRefusedAndNotTriedAgain() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try inUseThenFailing()
        for slot in [ListName.devices, ListName.devices + ".2"] { try JSONEncoder().encode([Peer(key: evil.publicKey, name: "Evil")]).write(to: file(slot)) }
        let clock = PretendClock()
        var attempts = 0
        let starting = Starting(sleep: clock.sleep) { attempts += 1; return try start() }
        await clock.isWaiting()
        keychain.refusesToRead = false
        await clock.ring()
        await until { attempts == 2 }
        #expect(throws: ListError.refused) { try starting.result.get() }
        starting.keychainMayWork()
        for _ in 1...20 { await Task.yield() }
        #expect(attempts == 2 && clock.waits.count == 1 && clock.sleepers == 0)
    }

    /// During an update the old copy may still be quitting.
    @Test @MainActor func itStartsOnceTheOtherCopyIsGone() async throws {
        let clock = PretendClock()
        var isOpenTwice = true
        let starting = Starting<Int>(sleep: clock.sleep) { if isOpenTwice { throw ListError.openTwice }; return 1 }
        await clock.isWaiting()
        #expect(clock.waits == [.seconds(2)])
        isOpenTwice = false
        await clock.ring()
        await until { (try? starting.result.get()) != nil }
        #expect(try starting.result.get() == 1 && clock.sleepers == 0)
    }

    /// Lost keys, and everything else that isn't the keychain failing.
    @Test @MainActor func lostKeysAreNotTriedAgain() async {
        let clock = PretendClock()
        var attempts = 0
        let starting = Starting<Int>(sleep: clock.sleep) { attempts += 1; throw IdentityError.keysLost }
        starting.keychainMayWork()
        for _ in 1...20 { await Task.yield() }
        #expect(attempts == 1 && clock.waits.isEmpty)
        starting.tryAgain()
        #expect(attempts == 2)
    }

    /// In both orders, and pressed while an attempt runs: the app starts once.
    @Test(arguments: [true, false]) @MainActor func theButtonAndTheTimerAtTheSameMomentStartOnce(_ timerFirst: Bool) async {
        let clock = PretendClock()
        var attempts = 0, running = 0, most = 0, fails = true
        var again: () -> Void = {}
        let starting = Starting<Int>(sleep: clock.sleep) {
            attempts += 1; running += 1; most = max(most, running)
            defer { running -= 1 }
            again()
            if fails { throw IdentityError.keychain(errSecInteractionNotAllowed) }
            return attempts
        }
        again = { starting.tryAgain(); starting.keychainMayWork() }
        await clock.isWaiting()
        fails = false
        if timerFirst { await clock.ring(); starting.tryAgain() } else { clock.ringWithoutWaiting(); starting.tryAgain() }
        for _ in 1...20 { await Task.yield() }
        #expect((try? starting.result.get()) == 2 && attempts == 2 && most == 1 && clock.waits.count == 1)
    }

    @Test @MainActor func settingUpAgainIsNeverRepeatedByTheTimer() async {
        let clock = PretendClock()
        var normal = 0, startedOver = 0
        let starting = Starting<Int>(sleep: clock.sleep) { normal += 1; throw ListError.refused }
        starting.tryAgain { startedOver += 1; throw IdentityError.keychain(errSecInteractionNotAllowed) }
        await clock.isWaiting()
        await clock.ring()
        await until { normal == 2 }
        #expect(startedOver == 1 && normal == 2)
        #expect(throws: ListError.refused) { try starting.result.get() }
    }
}

/// Time only passes when the test says so.
@MainActor final class PretendClock {
    private(set) var waits: [Duration] = []
    private var asleep: [Int: CheckedContinuation<Void, Never>] = [:]
    var sleepers: Int { asleep.count }

    nonisolated var sleep: @Sendable (Duration) async throws -> Void {
        { [self] wait in
            let id = await add(wait)
            await withTaskCancellationHandler { await rest(id) } onCancel: { Task { @MainActor in self.wake(id) } }
        }
    }
    private func add(_ wait: Duration) -> Int { waits.append(wait); return waits.count }
    private func rest(_ id: Int) async { await withCheckedContinuation { if Task.isCancelled { $0.resume() } else { asleep[id] = $0 } } }
    private func wake(_ id: Int) { asleep.removeValue(forKey: id)?.resume() }

    /// Until exactly the newest wait is left.
    func isWaiting() async { await until { asleep.count == 1 && asleep[waits.count] != nil } }
    func ringWithoutWaiting() { for id in asleep.keys { wake(id) } }
    /// What it wakes may need longer than this. A test that needs the result waits for it with `until`.
    func ring() async { ringWithoutWaiting(); for _ in 1...20 { await Task.yield() } }
}

/// Waits for something that will come, however slow the machine is. After 45 seconds the check that follows says what is missing: long, because a small
/// machine that runs all tests at once may do nothing else for twenty, and less than the minute that some suites have.
@MainActor func until(_ what: () -> Bool) async {
    let end = ContinuousClock.now + .seconds(45)
    while !what(), .now < end { try? await Task.sleep(for: .milliseconds(1)) }
}
#endif
