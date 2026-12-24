#if os(macOS)
import CryptoKit
import Foundation
import LocalAuthentication
import Testing
@testable import RemoteKit

/// `swift test` may not use the real keychain, so this one stands in for it and can refuse at every step.
final class PretendKeychain: Keychain {
    var items: [String: Data] = [:]
    var refusesToRead = false, refusesToAdd = false, refusesToReplace = false, replacesLeft = Int.max, forgets = false, damages = false
    /// Another copy of the app puts this in just before our own add.
    var faster: Data?

    func read(_ name: String) throws -> Data? {
        if refusesToRead { throw IdentityError.keychain(errSecInteractionNotAllowed) }
        return damages ? items[name].map { $0 + [0] } : items[name]
    }
    func add(_ name: String, _ data: Data) throws -> Bool {
        if refusesToAdd { throw IdentityError.keychain(errSecMissingEntitlement) }
        if let faster { items[name] = faster }
        guard items[name] == nil else { return false }
        if !forgets { items[name] = data }
        return true
    }
    func remove(_ name: String) throws { items[name] = nil }
    func replace(_ name: String, _ data: Data) throws {
        if refusesToReplace || replacesLeft == 0 || items[name] == nil { throw IdentityError.keychain(errSecItemNotFound) }
        replacesLeft -= 1
        items[name] = data
    }
}

@Suite struct KeyStorageTests {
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

    // MARK: A new Mac

    @Test func aNewMacMakesOneKeyAndNeverWritesItToAFile() throws {
        defer { cleanUp() }
        let first = try start()
        #expect(keychain.items == ["host.key": first.key] && first.problem == nil)
        #expect(try onDisk() == KeychainStorage.mark)
        for _ in 1...3 { #expect(try start().key == first.key) }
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
        #expect(try start().key == keychain.faster)
        #expect(try start().key == keychain.faster)
    }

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

    @Test(arguments: ["read", "add", "forgets", "damages"]) func whenItCannotMoveTheAppKeepsItsKeyAndSaysSo(why: String) throws {
        defer { cleanUp() }
        try old.writePrivately(to: file)
        keychain.refusesToRead = why == "read"; keychain.refusesToAdd = why == "add"; keychain.forgets = why == "forgets"; keychain.damages = why == "damages"
        for _ in 1...3 {
            let now = try start()
            #expect(now.key == old && now.problem != nil)
            #expect(try onDisk() == old && made.value == 0 && keychain.items.isEmpty)
        }
        // Once the keychain works, it moves after all.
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

    // MARK: Never a new identity by accident

    @Test func aMacWhoseKeysAreGoneSaysSo() throws {
        defer { cleanUp() }
        _ = try start()
        // Restored on another Mac: the files came along, the keychain didn't.
        keychain.items = [:]
        #expect(throws: IdentityError.keysLost) { try start() }
        keychain.refusesToRead = true
        #expect(throws: IdentityError.keychain(errSecInteractionNotAllowed)) { try start() }
        #expect(made.value == 1 && keychain.items.isEmpty)
    }

    @Test func aFileThatCannotBeReadIsNoReasonForANewKey() throws {
        defer { cleanUp() }
        try old.writePrivately(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        #expect(throws: CocoaError.self) { try start() }
        #expect(throws: CocoaError.self) { try KeyFolder(folder).blob("host.key", works: { _ in true }) { made.increment(); return Data() } }
        #expect(made.value == 0 && keychain.items.isEmpty)
    }

    @Test func aKeyPutInTheFileLaterIsIgnored() throws {
        defer { cleanUp() }
        let mine = try start().key, planted = Data("planted".utf8)
        try planted.writePrivately(to: file)
        #expect(try start().key == mine)
        #expect(try onDisk() == planted && keychain.items["host.key"] == mine)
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

    /// A program without the app's signature hears "not allowed", never "nothing there".
    @Test func theRealKeychainIsClosedToOtherPrograms() {
        #expect(throws: IdentityError.keychain(errSecMissingEntitlement)) { try SystemKeychain().read("test.key") }
        #expect(throws: IdentityError.keychain(errSecMissingEntitlement)) { try SystemKeychain().add("test.key", Data([1])) }
    }
}
#endif
