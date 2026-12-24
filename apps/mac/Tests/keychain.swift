import CryptoKit
import Foundation
import Security

// Moves keys into the real keychain with the app's real signature, but never the app's own keys: these are made here, in a
// temporary folder, and have names of their own. The chip only ever gets those, unchanged: `FreshKeysOnly` sees to it. `make test-keychain` runs it, first as the app and then as another program.
let names = ["rehearsal.host.key", "rehearsal.viewer.key", "rehearsal.storage.key", "rehearsal.lists"], arguments = CommandLine.arguments
var failed = false
@MainActor func check(_ what: String, _ isTrue: Bool) { print(isTrue ? "ok    " : "FAILED", what); if !isTrue { failed = true } }

@MainActor func asTheApp(_ folder: URL) throws {
    let keychain = SystemKeychain()
    for name in names { try keychain.remove(name) }
    let before = KeyFolder(folder)
    let chip = try FreshKeysOnly()
    let host = try EnclaveKey(names[0], in: before, protection: .deviceOnly, chip: chip), viewer = try EnclaveKey(names[1], in: before, protection: .userPresence, chip: chip), secret = try EnclaveSealer.key(names[2], in: before, chip: chip)
    let keys = names.prefix(3), blobs = try keys.map { try Data(contentsOf: folder.appending(path: $0)) }
    check("real keys of \(blobs.map(\.count)) bytes look like keys", blobs.allSatisfy(OldFiles.looksLikeAKey))
    for start in 1...2 {
        let storage = KeychainStorage(folder: folder, listsItem: names[3], keys: Array(keys))
        let sameHost = try EnclaveKey(names[0], in: storage, protection: .deviceOnly, chip: chip).publicKey == host.publicKey
        let sameViewer = try EnclaveKey(names[1], in: storage, protection: .userPresence, chip: chip).publicKey == viewer.publicKey
        let sameSecret = try EnclaveSealer.key(names[2], in: storage, chip: chip) == secret
        check("start \(start): the same keys", sameHost && sameViewer && sameSecret)
    }
    check("the keychain holds exactly the old keys", try keys.map { try keychain.read($0) } == blobs)
    check("the files hold no key any more", keys.allSatisfy { KeychainStorage.isMark(folder.appending(path: $0)) })
    check("adding again replaces nothing", try !keychain.add(names[0], Data([1])) && keychain.read(names[0]) == blobs[0])
    // The lists below begin as on a Mac that has only just been updated.
    try keychain.remove(names[3])
    try listsAsTheApp(folder)
}

/// Its fingerprints are in an item of their own, not in the app's.
@MainActor func listsAsTheApp(_ folder: URL) throws {
    let list = "devices.json", one = Data("one device".utf8), two = Data("two devices".utf8), slots = [list, list + ".2"].map { folder.appending(path: $0) }
    func start() throws -> GuardedLists { try GuardedLists(folder: folder, keychain: SystemKeychain(), names: [list], old: { try Data(contentsOf: folder.appending(path: $0)) }, item: names[3]) }
    try two.write(to: slots[0])
    for _ in 1...2 { check("lists: the update keeps what was there", try start().read(list) == two) }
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
    for name in names {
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
case "app": do { try asTheApp(URL(filePath: arguments[2])) } catch { check("\(error)", false) }
case "other": asAnotherProgram(arguments[2])
case "clean":
    for name in names { do { try SystemKeychain().remove(name) } catch { check("cleaning up: \(error)", false) } }
    try? FileManager.default.removeItem(at: URL(filePath: arguments[2]))
default: failed = true
}
exit(failed ? 1 : 0)
