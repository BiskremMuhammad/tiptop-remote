#if os(macOS)
import CryptoKit
import Foundation
import LocalAuthentication
import Testing
@testable import RemoteKit

/// Goes together with OldFiles.swift, before the first public release.
@Suite struct OldFilesTests {
    let folder = keyFolder(), keychain = PretendKeychain(), made = Counter()
    let old = Data("the key of an older version".utf8)
    var file: URL { folder.appending(path: "host.key") }

    /// One start of the app. Every start makes a new storage, like the app does.
    func start(works: Bool = true) throws -> (key: Data, problem: Error?) {
        let storage = KeychainStorage(folder: folder, keychain: keychain)
        let key = try storage.blob("host.key", works: { _ in works }) { made.increment(); return Data("new key \(made.value)".utf8) }
        return (key, storage.problem)
    }
    func onDisk() throws -> Data { try Data(contentsOf: file) }
    func cleanUp() { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path); try? FileManager.default.removeItem(at: folder) }

    // MARK: A Mac that had its keys in files

    @Test func anOldKeyMovesAndStaysTheSame() throws {
        defer { cleanUp() }
        try old.writePrivately(to: file)
        for _ in 1...3 {
            let now = try start()
            #expect(now.key == old && now.problem == nil)
            #expect(keychain.items == ["host.key": old])
            #expect(try onDisk() == KeychainStorage.mark)
        }
        #expect(made.value == 0)
    }

    /// Cut off after each step: nothing done yet, the keychain has it, the file is cleared.
    @Test(arguments: 0...2) func aMoveThatWasCutOffGoesOn(after steps: Int) throws {
        defer { cleanUp() }
        try (steps < 2 ? old : KeychainStorage.mark).writePrivately(to: file)
        if steps > 0 { keychain.items["host.key"] = old }
        #expect(try start().key == old)
        #expect(try onDisk() == KeychainStorage.mark && keychain.items["host.key"] == old && made.value == 0)
    }

    @Test(arguments: ["read", "add", "forgets", "damages"]) func whenTheKeychainRefusesNothingChangesUntilItWorks(why: String) throws {
        defer { cleanUp() }
        try old.writePrivately(to: file)
        keychain.refusesToRead = why == "read"; keychain.refusesToAdd = why == "add"; keychain.forgets = why == "forgets"; keychain.damages = why == "damages"
        for _ in 1...3 {
            #expect(throws: IdentityError.self) { try start() }
            #expect(try onDisk() == old && made.value == 0 && keychain.items.isEmpty)
        }
        (keychain.refusesToRead, keychain.refusesToAdd, keychain.forgets, keychain.damages) = (false, false, false, false)
        let later = try start()
        #expect(later.key == old && later.problem == nil)
        #expect(try onDisk() == KeychainStorage.mark)
    }

    @Test func aFileThatCannotBeClearedIsReportedAndClearedLater() throws {
        defer { cleanUp() }
        try old.writePrivately(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        for _ in 1...2 {
            let now = try start()
            #expect(now.key == old && now.problem != nil && keychain.items["host.key"] == old)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        #expect(try start().problem == nil)
        #expect(try onDisk() == KeychainStorage.mark)
    }

    @Test func aKeyThisChipCannotUseIsNotMoved() throws {
        defer { cleanUp() }
        try old.writePrivately(to: file)
        let now = try start(works: false)
        #expect(now.key == old && now.problem != nil)
        #expect(try onDisk() == old && keychain.items.isEmpty && made.value == 0)
    }

    // MARK: With the real chip

    /// A Mac as an older version left it: keys in files, a PIN with a wrong try, a trusted device. Then the update, twice.
    @Test(.enabled(if: SecureEnclave.isAvailable)) func theUpdateKeepsTheIdentityTheDevicesAndThePIN() async throws {
        defer { cleanUp() }
        func pins(_ keys: any KeyStorage) throws -> PINStore { try PINStore(file: folder.appending(path: "pin"), sealingKey: EnclaveSealer.key("storage.key", in: keys)) }
        func trusted() throws -> PeerStore { try PeerStore(file: folder.appending(path: "devices.json")) }
        let before = KeyFolder(folder), message = Data("open".utf8), names = ["host.key", "viewer.key", "storage.key"]
        let host = try EnclaveKey("host.key", in: before, protection: .deviceOnly), viewer = try EnclaveKey("viewer.key", in: before, protection: .userPresence)
        let pin = try pins(before), phone = SoftwareKey()
        try pin.adopt(PINRecord(pin: "246810", rounds: 1000))
        #expect(try pin.check(Data(count: 32), for: message) == .wrong(left: 4))
        _ = try trusted().trust(key: phone.publicKey, name: "Phone")
        let blobs = try names.map { try Data(contentsOf: folder.appending(path: $0)) }

        for _ in 1...2 {
            let now = KeychainStorage(folder: folder, keychain: keychain)
            let newHost = try EnclaveKey("host.key", in: now, protection: .deviceOnly), newViewer = try EnclaveKey("viewer.key", in: now, protection: .userPresence)
            let newPIN = try pins(now)
            #expect(newHost.publicKey == host.publicKey && newViewer.publicKey == viewer.publicKey && now.problem == nil)
            #expect(isValid(try await newHost.sign(message, reason: ""), of: message, by: host.publicKey))
            #expect(try newPIN.record == pin.record && trusted().all.map(\.name) == ["Phone"])
            // The chip still wants a person for this one.
            let nobody = LAContext()
            nobody.interactionNotAllowed = true
            #expect(throws: (any Error).self) { try newViewer.sign(message, context: nobody) }
        }
        #expect(names.map { keychain.items[$0] } == blobs)
        #expect(try names.allSatisfy { try Data(contentsOf: folder.appending(path: $0)) == KeychainStorage.mark })
        // The wrong try still counts, and the PIN is still the PIN.
        #expect(try pins(KeychainStorage(folder: folder, keychain: keychain)).check(Data(count: 32), for: message) == .wrong(left: 3))
        #expect(try pins(KeychainStorage(folder: folder, keychain: keychain)).check(pin.record!.proof("246810", for: message), for: message) == .right)

        // An older Tiptop started by mistake stops. It must not make a new key, or change anything.
        #expect(throws: (any Error).self) { try EnclaveKey("host.key", in: before, protection: .deviceOnly) }
        #expect(throws: (any Error).self) { try EnclaveKey("viewer.key", in: before, protection: .userPresence) }
        #expect(throws: (any Error).self) { try EnclaveSealer.key("storage.key", in: before) }
        #expect(try EnclaveKey("host.key", in: KeychainStorage(folder: folder, keychain: keychain), protection: .deviceOnly).publicKey == host.publicKey)
    }

    /// As if the files came from another Mac: the chip takes the blob but can't use it.
    @Test(.enabled(if: SecureEnclave.isAvailable), arguments: [EnclaveKey.Protection.deviceOnly, .userPresence]) func aBlobOfAnotherChipStaysOutOfTheKeychain(_ protection: EnclaveKey.Protection) throws {
        defer { cleanUp() }
        _ = try EnclaveKey("host.key", in: KeyFolder(folder), protection: protection)
        var blob = try onDisk()
        blob[blob.count - 40] ^= 1
        try blob.writePrivately(to: file)
        _ = try? EnclaveKey("host.key", in: KeychainStorage(folder: folder, keychain: keychain), protection: protection)
        #expect(try keychain.items.isEmpty && onDisk() == blob)
    }

    /// Other software could have put its own key there before the first start, one that signs without asking anybody.
    @Test(.enabled(if: SecureEnclave.isAvailable)) func aViewerKeyThatAsksNobodyIsRefused() throws {
        defer { cleanUp() }
        let planted = try EnclaveKey("host.key", in: KeyFolder(folder), protection: .deviceOnly)
        #expect(planted.publicKey.count == 65)
        #expect(throws: IdentityError.unguarded) { try EnclaveKey("host.key", in: KeychainStorage(folder: folder, keychain: keychain), protection: .userPresence) }
        #expect(keychain.items.isEmpty)
    }

}

@Suite struct OldListsTests {
    let folder = keyFolder(), keychain = PretendKeychain(), names = ["host.key", "viewer.key", "storage.key"], phone = SoftwareKey(), evil = SoftwareKey(), secret = SymmetricKey(size: .bits256)
    func file(_ name: String) -> URL { folder.appending(path: name) }
    /// One start of the app, up to who is on the list.
    func start() throws -> [String] {
        let keys = KeychainStorage(folder: folder, keychain: keychain)
        for name in names { _ = try keys.blob(name, works: { _ in true }) { Data("new".utf8) } }
        return try PeerStore(ListName.devices, in: keys.lists()).all.map(\.name)
    }
    @Test(arguments: ["read", "add"]) func beforeTheKeychainWasUsedTheAppWaitsAndChangesNothing(_ why: String) throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in names { try Data("old \(name)".utf8).writePrivately(to: file(name)) }
        try JSONEncoder().encode([Peer(key: evil.publicKey, name: "Phone")]).writePrivately(to: file(ListName.devices))
        (keychain.refusesToRead, keychain.refusesToAdd) = (why == "read", why == "add")
        for _ in 1...2 { #expect(throws: IdentityError.self) { try start() } }
        #expect(try names.allSatisfy { try Data(contentsOf: file($0)) == Data("old \($0)".utf8) } && keychain.items.isEmpty)
        (keychain.refusesToRead, keychain.refusesToAdd) = (false, false)
        #expect(try start() == ["Phone"])
        #expect(names.allSatisfy { keychain.items[$0] == Data("old \($0)".utf8) })
    }

    func cleanUp() { try? FileManager.default.removeItem(at: folder) }
    func lists() throws -> GuardedLists { try GuardedLists(folder: folder, keychain: keychain, names: ListName.all) { try Data(ifExists: file($0)) } }
    func names(_ lists: any Lists, _ name: String = ListName.devices) throws -> [String] { try PeerStore(name, in: lists).all.map(\.name) }
    func bytes(_ peers: [(SoftwareKey, String)]) throws -> Data { try JSONEncoder().encode(peers.map { Peer(key: $0.0.publicKey, name: $0.1) }) }
    func copy() throws -> [String: Data] {
        try Dictionary(uniqueKeysWithValues: FileManager.default.contentsOfDirectory(atPath: folder.path).map { ($0, try Data(contentsOf: file($0))) })
    }

    @Test func theUpdateKeepsEverythingAndBelievesFilesOnlyOnce() throws {
        defer { cleanUp() }
        let plain = PlainLists(folder), pin = try PINStore(ListName.pin, in: plain, sealingKey: secret)
        _ = try PeerStore(ListName.devices, in: plain).trust(key: phone.publicKey, name: "Phone")
        try pin.adopt(PINRecord(pin: "246810", rounds: 1000))
        #expect(try pin.check(Data(count: 32), for: Data()) == .wrong(left: 4))
        let before = try copy()
        // Cut off before the keychain has them: nothing has changed, and the next start does it.
        keychain.refusesToAdd = true
        #expect(throws: IdentityError.self) { try lists() }
        keychain.refusesToAdd = false
        for _ in 1...2 {
            let lists = try lists()
            #expect(try names(lists) == ["Phone"] && lists.refused.isEmpty)
            #expect(try PINStore(ListName.pin, in: lists, sealingKey: secret).record == pin.record)
        }
        #expect(try copy() == before)
        // Lists that didn't exist then don't get believed when they turn up later.
        try bytes([(evil, "Evil")]).write(to: file(ListName.hosts))
        #expect(try names(lists(), ListName.hosts).isEmpty)
        #expect(try PINStore(ListName.pin, in: lists(), sealingKey: secret).check(Data(count: 32), for: Data()) == .wrong(left: 3))
    }
}
#endif
