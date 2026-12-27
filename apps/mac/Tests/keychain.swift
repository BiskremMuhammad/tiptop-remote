import CryptoKit
import Foundation
import Security

// Keeps keys and lists with the real keychain and the app's real signature, but never the app's own: these are made here, in a
// temporary folder, and have names of their own. The chip only ever gets those, unchanged: `FreshKeysOnly` sees to it. `make test-keychain` runs it, first as the app and then as another program.
let names = ["rehearsal.host.key", "rehearsal.viewer.key", "rehearsal.storage.key", "rehearsal.lists", "rehearsal.next.keys"], arguments = CommandLine.arguments
var failed = false
@MainActor func check(_ what: String, _ isTrue: Bool) { print(isTrue ? "ok    " : "FAILED", what); if !isTrue { failed = true } }

/// The real keychain, but only for the names above. `KeychainStorage` writes new keys down under a name that the app itself uses, so that gets one of its own here.
/// `stepsLeft`: how many changes still work. After that it is as if the app was closed.
final class Rehearsal: Keychain {
    struct NotOurs: Error {}
    struct Closed: Error {}
    var stepsLeft = Int.max
    private let keychain = SystemKeychain()
    private func own(_ name: String) throws -> String {
        let own = name == NextKeys.name ? names[4] : name
        guard names.contains(own) else { throw NotOurs() }
        return own
    }
    private func step() throws { guard stepsLeft > 0 else { throw Closed() }; stepsLeft -= 1 }
    func read(_ name: String) throws -> Data? { try keychain.read(own(name)) }
    func add(_ name: String, _ data: Data) throws -> Bool { try step(); return try keychain.add(own(name), data) }
    func remove(_ name: String) throws { try step(); try keychain.remove(own(name)) }
    func replace(_ name: String, _ data: Data) throws { try step(); try keychain.replace(own(name), data) }
}

@MainActor func asTheApp(_ folder: URL) async throws {
    let keychain = SystemKeychain()
    for name in names { try keychain.remove(name) }
    let chip = try FreshKeysOnly(), keys = names.prefix(3)
    // Whatever is there already isn't a key of this Mac, and the chip never gets it: `FreshKeysOnly` would stop everything here.
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data("not a key".utf8).write(to: folder.appending(path: names[0]))
    func start() throws -> [Data] {
        let storage = KeychainStorage(folder: folder, keychain: Rehearsal(), listsItem: names[3])
        return [try EnclaveKey(names[0], in: storage, protection: .deviceOnly, chip: chip).publicKey, try EnclaveKey(names[1], in: storage, protection: .userPresence, chip: chip).publicKey,
                try EnclaveSealer.key(names[2], in: storage, chip: chip).withUnsafeBytes { Data($0) }]
    }
    let first = try start(), blobs = try keys.map { try keychain.read($0) }
    for again in 2...3 { check("start \(again): the same keys", try start() == first) }
    check("the keychain holds all keys", blobs.allSatisfy { $0 != nil })
    check("no file holds a key", try keys.dropFirst().allSatisfy { KeychainStorage.isMark(folder.appending(path: $0)) } && Data(contentsOf: folder.appending(path: names[0])) == Data("not a key".utf8))
    check("adding again replaces nothing", try !keychain.add(names[0], Data([1])) && keychain.read(names[0]) == blobs[0])
    try await newKeysAsTheApp(folder, chip)
    try listsAsTheApp(folder)
}

/// Both keys change at once, also when the app is closed at any step in between. The chip makes every one of them, and nothing here is damaged on
/// purpose: those cases are in `DeviceKeysTests`, without the real chip. Nobody has to be there, because only the key that works unattended signs.
@MainActor func newKeysAsTheApp(_ folder: URL, _ chip: FreshKeysOnly) async throws {
    func start(_ keychain: Rehearsal = Rehearsal()) throws -> DeviceKeys {
        try DeviceKeys(viewer: names[1], device: names[0], in: KeychainStorage(folder: folder, keychain: keychain, listsItem: names[3]), chip: chip)
    }
    func both(_ keys: DeviceKeys) -> [Data] { [keys.viewer.publicKey, keys.device.publicKey] }
    let keychain = SystemKeychain(), sealing = try keychain.read(names[2])
    // Written down, one key, the other one, and the note goes.
    for steps in 0...4 {
        let mine = Rehearsal(), keys = try start(mine), before = both(keys)
        mine.stepsLeft = steps
        var isCutOff = false
        do { try keys.renew {} } catch is Rehearsal.Closed { isCutOff = true }
        let isNew = Set(both(keys)).isDisjoint(with: before)
        check("new keys, closed after step \(steps): \(steps == 0 ? "still the old ones" : "both are new")", isCutOff == (steps < 3) && (steps == 0 ? both(keys) == before : isNew))
        check("new keys, closed after step \(steps): the note is \([0, 4].contains(steps) ? "not there" : "there")", try (keychain.read(names[4]) != nil) == (1...3).contains(steps))
        let next = try start(), message = Data("rehearsal \(steps)".utf8)
        check("new keys, closed after step \(steps): the next start has the same", try both(next) == both(keys) && keychain.read(names[4]) == nil)
        let signature = try await next.device.sign(message, reason: "")
        check("new keys, closed after step \(steps): the chip signs with it", isValid(signature, of: message, by: next.device.publicKey))
    }
    check("new keys: the one that seals the PIN stays", try sealing != nil && keychain.read(names[2]) == sealing)
}

/// Its fingerprints are in an item of their own, not in the app's.
@MainActor func listsAsTheApp(_ folder: URL) throws {
    let list = "devices.json", one = Data("one device".utf8), two = Data("two devices".utf8), slots = [list, list + ".2"].map { folder.appending(path: $0) }
    func start() throws -> GuardedLists { try GuardedLists(folder: folder, keychain: SystemKeychain(), names: [list], item: names[3]) }
    try two.write(to: slots[0])
    for _ in 1...2 { check("lists: what was there beforehand isn't believed", try start().read(list) == nil && start().refused.isEmpty) }
    try start().write(list, two, takesAway: false)
    try start().write(list, one, takesAway: true)
    check("lists: a change counts at the next start", try start().read(list) == one)
    for slot in slots { try two.write(to: slot) }
    check("lists: an older one put back is refused", try start().refused == [list])
    for slot in slots { try? FileManager.default.removeItem(at: slot) }
    check("lists: a missing one is refused", try start().refused == [list])
    try start().remove(list)
    check("lists: starting over works", try start().refused.isEmpty && start().read(list) == nil)
}

/// Asks the keychain directly, because SystemKeychain gives up by itself in a program without the app's signature.
@MainActor func asAnotherProgram(_ group: String) {
    // The last one is only there while keys change.
    for name in names.prefix(4) {
        for named in [true, false] {
            var question: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecUseDataProtectionKeychain: true, kSecAttrAccount: name, kSecReturnData: true]
            if named { question[kSecAttrAccessGroup] = group }
            var answer: CFTypeRef?
            let status = SecItemCopyMatching(question as CFDictionary, &answer)
            check("another program gets nothing (\(status))", status != errSecSuccess && answer == nil)
        }
    }
}

switch arguments[1] {
case "app": do { try await asTheApp(URL(filePath: arguments[2])) } catch { check("\(error)", false) }
case "other": asAnotherProgram(arguments[2])
case "clean":
    for name in names { do { try SystemKeychain().remove(name) } catch { check("cleaning up: \(error)", false) } }
    try? FileManager.default.removeItem(at: URL(filePath: arguments[2]))
default: failed = true
}
exit(failed ? 1 : 0)
