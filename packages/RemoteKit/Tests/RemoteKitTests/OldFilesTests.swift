#if os(macOS)
import CryptoKit
import Foundation
import Testing
@testable import RemoteKit

/// How the versions before the keychain read their keys, line by line.
enum OldTiptop {
    static func signingKey(file: URL, _ protection: EnclaveKey.Protection, _ chip: any Chip) throws -> Data {
        let blob: Data
        if FileManager.default.fileExists(atPath: file.path) {
            blob = try Data(contentsOf: file)
        } else {
            blob = try chip.newSigningKey(protection)
            try blob.writePrivately(to: file)
        }
        return try chip.publicKey(of: blob)
    }
    static func sealingKey(file: URL, _ chip: any Chip) throws -> SymmetricKey {
        if FileManager.default.fileExists(atPath: file.path) { return try chip.secret(of: Data(contentsOf: file)) }
        let blob = try chip.newSealingKey()
        try blob.writePrivately(to: file)
        return try chip.secret(of: blob)
    }
}

final class PretendMac { var boot = "first", isLocked = false }

/// Goes together with OldFiles.swift, before the first public release. Only ever uses the pretend chip.
/// One at a time: all their waiting for the disk at once slows other tests past their time limits.
@Suite(.serialized) struct OldFilesTests {
    let folder = keyFolder(), keychain = PretendKeychain(), chip = PretendChip(), phone = SoftwareKey(), evil = SoftwareKey(), mac = PretendMac()
    func file(_ name: String) -> URL { folder.appending(path: name) }
    func cleanUp() { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path); try? FileManager.default.removeItem(at: folder) }

    struct Started { var host: Data, viewer: Data, pin: PINRecord?, devices: [String], isHosting: Bool }
    /// One start of the app, in its order.
    /// `holds`: it then runs for a while. Otherwise it ends right after the start.
    func start(newKeys: Bool = false, onceMore: Bool = false, wasHosting: Bool = false, holds: Bool = false) throws -> Started {
        let mac = mac, keys = KeychainStorage(folder: folder, keychain: keychain, wasHosting: wasHosting, mac: Surroundings(boot: mac.boot) { mac.isLocked })
        if newKeys { try keys.forgetOldFiles() }
        if onceMore { try keys.tryOldKeyOnceMore() }
        let host = try EnclaveKey(KeyName.host, in: keys, protection: .deviceOnly, chip: chip), viewer = try EnclaveKey(KeyName.viewer, in: keys, protection: .userPresence, chip: chip)
        let secret = try EnclaveSealer.key(KeyName.storage, in: keys, chip: chip), lists = try keys.lists()
        guard lists.refused.isEmpty else { throw ListError.refused }
        if holds { try keys.oldKeysHold(lists) }
        return Started(host: host.publicKey, viewer: viewer.publicKey, pin: try PINStore(ListName.pin, in: lists, sealingKey: secret).record,
                       devices: try PeerStore(ListName.devices, in: lists).all.map(\.name), isHosting: HostingSwitch(in: lists).isOn)
    }
    /// A Mac as an older version left it.
    @discardableResult func oldMac() throws -> Started {
        let host = try OldTiptop.signingKey(file: file(KeyName.host), .deviceOnly, chip), viewer = try OldTiptop.signingKey(file: file(KeyName.viewer), .userPresence, chip)
        let pin = try PINStore(file: file(ListName.pin), sealingKey: OldTiptop.sealingKey(file: file(KeyName.storage), chip))
        try pin.adopt(PINRecord(pin: "246810", rounds: 1000))
        #expect(try pin.check(Data(count: 32), for: Data()) == .wrong(left: 4))
        _ = try PeerStore(file: file(ListName.devices)).trust(key: phone.publicKey, name: "Phone")
        return Started(host: host, viewer: viewer, pin: pin.record, devices: ["Phone"], isHosting: false)
    }
    func replace(_ name: String, _ data: Data) throws { try? FileManager.default.removeItem(at: file(name)); try data.writePrivately(to: file(name)) }
    func isSame(_ a: Started, _ b: Started) -> Bool { a.host == b.host && a.viewer == b.viewer && a.pin == b.pin && a.devices == b.devices }
    func copy() throws -> URL { let to = keyFolder(); try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true); try FileManager.default.copyItem(at: folder, to: to); return to }

    // MARK: The update

    @Test(arguments: [true, false]) func theUpdateKeepsEverything(wasHosting: Bool) throws {
        defer { cleanUp() }
        let before = try oldMac(), blobs = try KeyName.all.map { try Data(contentsOf: file($0)) }
        // The setting counts once. Later it is only a leftover that any program can change.
        for setting in [wasHosting, !wasHosting, !wasHosting] {
            let now = try start(wasHosting: setting, holds: true)
            mac.boot += "+"
            #expect(isSame(now, before) && now.isHosting == wasHosting)
        }
        #expect(KeyName.all.map { keychain.items[$0] } == blobs && KeyName.all.allSatisfy { KeychainStorage.isMark(file($0)) })
        #expect(!FileManager.default.fileExists(atPath: file(OldFiles.note).path))
        let keys = KeychainStorage(folder: folder, keychain: keychain)
        #expect(try PINStore(ListName.pin, in: keys.lists(), sealingKey: EnclaveSealer.key(KeyName.storage, in: keys, chip: chip)).check(Data(count: 32), for: Data()) == .wrong(left: 3))
    }

    /// The keychain says no at every step of the first starts. Each time, the next start goes on.
    @Test(arguments: ["read", "add", "forgets", "damages"]) func whenTheKeychainRefusesTheFilesStay(why: String) throws {
        defer { cleanUp() }
        let before = try oldMac(), blobs = try KeyName.all.map { try Data(contentsOf: file($0)) }
        keychain.refusesToRead = why == "read"; keychain.refusesToAdd = why == "add"; keychain.forgets = why == "forgets"; keychain.damages = why == "damages"
        for _ in 1...3 { #expect(throws: IdentityError.self) { try start() } }
        #expect(try KeyName.all.map { try Data(contentsOf: file($0)) } == blobs && keychain.items.isEmpty)
        (keychain.refusesToRead, keychain.refusesToAdd, keychain.forgets, keychain.damages) = (false, false, false, false)
        #expect(isSame(try start(), before))
    }

    @Test(arguments: 0...3) func aMoveThatWasCutOffGoesOn(after adds: Int) throws {
        defer { cleanUp() }
        let before = try oldMac()
        keychain.addsLeft = adds
        #expect(throws: IdentityError.self) { try start() }
        keychain.addsLeft = .max
        #expect(isSame(try start(), before))
    }

    /// The keychain has the key, and the start was cut off before the file went.
    @Test func aFileThatIsStillThereGoesLater() throws {
        defer { cleanUp() }
        let before = try oldMac(), blob = try Data(contentsOf: file(KeyName.host))
        _ = try start()
        try replace(KeyName.host, blob)
        #expect(isSame(try start(), before) && KeychainStorage.isMark(file(KeyName.host)))
    }

    @Test func aFolderThatCannotBeChangedStopsTheAppUntilItCan() throws {
        defer { cleanUp() }
        let before = try oldMac()
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        #expect(throws: (any Error).self) { try start() }
        #expect(KeyName.all.allSatisfy { keychain.items[$0] == nil })
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        #expect(isSame(try start(), before))
    }

    @Test func anOlderTiptopStopsBeforeTheChipAndMakesNoKey() throws {
        defer { cleanUp() }
        let before = try oldMac()
        _ = try start()
        let given = chip.given.count, kept = keychain.items
        #expect(throws: (any Error).self) { try OldTiptop.signingKey(file: file(KeyName.host), .deviceOnly, chip) }
        #expect(throws: (any Error).self) { try OldTiptop.signingKey(file: file(KeyName.viewer), .userPresence, chip) }
        #expect(throws: (any Error).self) { try OldTiptop.sealingKey(file: file(KeyName.storage), chip) }
        #expect(chip.given.count == given && keychain.items == kept && KeyName.all.allSatisfy { KeychainStorage.isMark(file($0)) })
        #expect(isSame(try start(), before))
    }

    // MARK: A key that can't be used, and then another one in its file

    @Test(arguments: KeyName.all) func aKeyThatNeverWorksStopsTheAppAndNoOtherTakesItsPlace(_ name: String) throws {
        defer { cleanUp() }
        try oldMac()
        // From another Mac.
        try replace(name, name == KeyName.storage ? PretendChip().newSealingKey() : PretendChip().newSigningKey(.deviceOnly))
        #expect(throws: OldFileError.unusable) { try start() }
        #expect(keychain.items[name] == nil)
        // Not even handed to the chip again.
        chip.whenGiven = { #expect(self.chip.given.last != (try? Data(contentsOf: self.file(name)))) }
        #expect(throws: OldFileError.unusable) { try start() }
        chip.whenGiven = {}
        // Now one that works, from another program.
        let theirs = try name == KeyName.storage ? chip.newSealingKey() : chip.newSigningKey(name == KeyName.viewer ? .userPresence : .deviceOnly)
        try replace(name, theirs)
        for more in [false, true, false] { #expect(throws: OldFileError.unusable) { try start(onceMore: more) } }
        #expect(!chip.given.contains(theirs) && keychain.items[name] == nil)
    }

    /// The chip only says no once. The owner's key goes on, another one doesn't.
    @Test(arguments: [true, false], [PretendChip.locked, NSError(domain: "somewhere", code: 7)]) func aKeyThatDoesNotWorkOnce(isSwapped: Bool, _ answer: NSError) throws {
        defer { cleanUp() }
        let before = try oldMac(), theirs = try chip.newSigningKey(.deviceOnly)
        chip.answers = answer
        #expect(throws: (any Error).self) { try start() }
        chip.answers = nil
        let isLocked = answer == PretendChip.locked, given = chip.given.count
        guard isSwapped else {
            // After an answer we don't know, a person has to say so first.
            if !isLocked { #expect(throws: OldFileError.unclear) { try start() }; #expect(chip.given.count == given) }
            return #expect(isSame(try start(onceMore: !isLocked), before))
        }
        try replace(KeyName.host, theirs)
        #expect(throws: OldFileError.unusable) { try start() }
        #expect(!chip.given.contains(theirs) && keychain.items[KeyName.host] == nil)
    }

    @Test func aListSwappedWhileTheMoveIsUnfinishedIsRefused() throws {
        defer { cleanUp() }
        try oldMac()
        chip.answers = PretendChip.locked
        #expect(throws: IdentityError.self) { try start() }
        chip.answers = nil
        try JSONEncoder().encode([Peer(key: evil.publicKey, name: "Evil")]).writePrivately(to: file(ListName.devices))
        #expect(throws: ListError.refused) { try start() }
    }

    /// On a locked Mac the timer tries again, and the update finishes once it is unlocked.
    @Test @MainActor func onALockedMacTheUpdateWaitsForTheUnlock() async throws {
        defer { cleanUp() }
        let before = try oldMac(), clock = PretendClock()
        mac.isLocked = true
        let given = chip.given.count
        let starting = Starting(sleep: clock.sleep) { try start() }
        for _ in 1...8 { await clock.isWaiting(); await clock.ring() }
        // It knows that the Mac is locked, so the chip isn't even asked.
        #expect(chip.given.count == given && !FileManager.default.fileExists(atPath: file(OldFiles.note).path))
        #expect(throws: IdentityError.keychain(errSecInteractionNotAllowed)) { try starting.result.get() }
        mac.isLocked = false
        starting.keychainMayWork()
        #expect(isSame(try starting.result.get(), before))
    }

    /// The system says unlocked but the chip says locked: the timer hands the key over three times at most.
    @Test @MainActor func aChipThatKeepsSayingLockedIsNotAskedForever() async throws {
        defer { cleanUp() }
        let before = try oldMac(), clock = PretendClock(), blob = try Data(contentsOf: file(KeyName.host))
        chip.answers = PretendChip.locked
        func handedOver() -> Int { chip.given.filter { $0 == blob }.count }
        let already = handedOver()
        #expect(throws: IdentityError.keychain(errSecInteractionNotAllowed)) { try start() }
        let starting = Starting(sleep: clock.sleep) { try start() }
        var isOver: Bool { do { _ = try starting.result.get(); return true } catch { return error as? OldFileError == .unclear } }
        for _ in 1...5 { await until { clock.sleepers == 1 || isOver }; await clock.ring() }
        for _ in 1...50 { await Task.yield() }
        #expect(handedOver() - already == OldFiles.lockedLimit && clock.sleepers == 0)
        #expect(throws: OldFileError.unclear) { try starting.result.get() }
        chip.answers = nil
        #expect(isSame(try start(onceMore: true), before))
    }

    /// The Mac may have gone down a moment after that answer, because of the key.
    @Test func afterLockedAndARestartAPersonIsAsked() throws {
        defer { cleanUp() }
        let before = try oldMac()
        chip.answers = PretendChip.locked
        #expect(throws: IdentityError.keychain(errSecInteractionNotAllowed)) { try start() }
        chip.answers = nil
        mac.boot = "second"
        let given = chip.given.count
        for _ in 1...2 { #expect(throws: OldFileError.cutOff) { try start() } }
        #expect(chip.given.count == given)
        #expect(isSame(try start(onceMore: true), before))
    }

    @Test @MainActor func aKeyThatNeverWorksIsNotTriedByTheTimer() async throws {
        defer { cleanUp() }
        try oldMac()
        chip.answers = PretendChip.damaged
        let clock = PretendClock(), starting = Starting(sleep: clock.sleep) { try start() }
        for _ in 1...20 { await Task.yield() }
        #expect(clock.waits.isEmpty)
        #expect(throws: OldFileError.unusable) { try starting.result.get() }
    }

    @Test func aViewerKeyThatAsksNobodyIsRefused() throws {
        defer { cleanUp() }
        try oldMac()
        try replace(KeyName.viewer, chip.newSigningKey(.deviceOnly))
        #expect(throws: OldFileError.unusable) { try start() }
        #expect(keychain.items[KeyName.viewer] == nil)
    }

    // MARK: What gets to the chip

    @Test func whatIsClearlyNoKeyNeverGetsToTheChip() throws {
        defer { cleanUp() }
        for bad in [Data(), Data(count: 324), Data(String(repeating: "Keep this file. ", count: 21).utf8), try chip.newSigningKey(.deviceOnly).prefix(150), Data((0..<5000).map { UInt8($0 % 256) })] {
            cleanUp(); keychain.items = [:]
            try oldMac()
            try replace(KeyName.host, bad)
            let given = chip.given.count
            #expect(throws: OldFileError.unusable) { try start() }
            #expect(chip.given.count == given)
        }
        // Right size, wrong bytes: that can't be told, so the chip does get it.
        var changed = try chip.newSigningKey(.deviceOnly); changed[100] ^= 1
        #expect(OldFiles.looksLikeAKey(changed))
    }

    /// The Mac goes down while the chip has the key. The files are then as they were at that moment.
    @Test(arguments: ["blocked", "once more", "set up again", "another key", "note deleted"]) func theMacGoesDownWithTheKeyInTheChip(_ then: String) throws {
        defer { cleanUp() }
        let before = try oldMac(), blob = try Data(contentsOf: file(KeyName.host))
        var atThatMoment: (files: URL, items: [String: Data])?
        chip.whenGiven = { if atThatMoment == nil { atThatMoment = (try? self.copy()).map { ($0, self.keychain.items) } } }
        _ = try start()
        chip.whenGiven = {}
        let down = try #require(atThatMoment)
        cleanUp()
        try FileManager.default.moveItem(at: down.files, to: folder)
        keychain.items = down.items
        let given = chip.given.count
        for _ in 1...3 { #expect(throws: OldFileError.cutOff) { try start() } }
        #expect(chip.given.count == given && keychain.items[KeyName.host] == nil)
        #expect(try Data(contentsOf: file(KeyName.host)) == blob)
        switch then {
        case "once more": #expect(isSame(try start(onceMore: true), before))
        case "set up again":
            let new = try start(newKeys: true)
            #expect(new.host != before.host && new.viewer != before.viewer && new.pin == nil && new.devices.isEmpty)
        case "another key":
            let theirs = try chip.newSigningKey(.deviceOnly)
            try replace(KeyName.host, theirs)
            #expect(throws: OldFileError.unusable) { try start() }
            #expect(!chip.given.contains(theirs))
        case "note deleted":
            // A known limit: other software can delete the note, and then the chip gets the key again.
            try FileManager.default.removeItem(at: file(OldFiles.note))
            #expect(isSame(try start(), before))
        default: break
        }
    }

    // MARK: Setting up again

    /// Cut off after each step, or with files that can't be deleted, every start goes on until this is a new Mac. Also its first key goes, which had already moved.
    @Test(arguments: [false, true]) func settingUpAgainMakesANewMacWhereverItIsCutOff(isBlocked: Bool) throws {
        defer { release(); cleanUp() }
        for steps in 0...12 {
            release(); cleanUp(); keychain.items = [:]
            let before = try oldMac(), foreign = try PretendChip().newSigningKey(.userPresence)
            try replace(KeyName.viewer, foreign)
            #expect(throws: OldFileError.unusable) { try start(wasHosting: true) }
            #expect(keychain.items[KeyName.host] != nil)
            if isBlocked { for name in blocked { try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: file(name).path) } }
            keychain.stepsLeft = steps
            let direct = try? start(newKeys: true, wasHosting: true)
            keychain.stepsLeft = .max
            if steps == 0 {
                // Nothing had happened yet, so it is offered again.
                #expect(throws: OldFileError.unusable) { try start() }
                continue
            }
            let now = try direct ?? start(wasHosting: true)
            #expect(now.host != before.host && now.viewer != before.viewer && now.pin == nil && now.devices.isEmpty && !now.isHosting, "after \(steps) steps")
            let again = try start(holds: true)
            #expect(isSame(again, now))
            // From here on the mark counts again: a lost key is never quietly replaced.
            keychain.items[KeyName.host] = nil
            #expect(throws: IdentityError.keysLost) { try start() }
        }
    }
    /// A list, and the mark of the key that had moved.
    let blocked = [ListName.devices, KeyName.host]
    func release() { for name in blocked { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: file(name).path) } }

    /// The marks are folders. Setting up the lists again leaves them and the keys alone, and so does asking to forget old files on a Mac in use.
    @Test func aMacInUseKeepsItsKeys() throws {
        defer { cleanUp() }
        let before = try oldMac()
        _ = try start(holds: true)
        #expect(isSame(try start(newKeys: true), before))
        try Data("changed".utf8).write(to: file(ListName.devices))
        #expect(throws: ListError.refused) { try start() }
        try KeychainStorage(folder: folder, keychain: keychain).lists().startOver()
        let now = try start(newKeys: true)
        #expect(now.host == before.host && now.pin == before.pin && now.devices.isEmpty)
        // The owner moves the whole folder to the Trash: the keys are still this Mac's.
        try FileManager.default.removeItem(at: folder)
        #expect(throws: ListError.refused) { try start(newKeys: true) }
        #expect(KeyName.all.allSatisfy { KeychainStorage.isMark(file($0)) && keychain.items[$0] != nil })
    }

    /// Whatever other software puts in the place of the marks or the note, a Mac in use starts, the same as before.
    @Test(arguments: ["unreadable", "deleted", "old key, locked", "full", "link", "note"]) func nothingInTheFolderStopsAMacInUse(_ how: String) throws {
        let host = file(KeyName.host)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: host.path); cleanUp() }
        let before = try oldMac(), blob = try Data(contentsOf: host)
        _ = try start(holds: true)
        mac.boot = "second"
        let kept = keychain.items
        switch how {
        case "unreadable": try replace(KeyName.host, Data("x".utf8)); try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: host.path)
        case "deleted": try FileManager.default.removeItem(at: host)
        case "old key, locked": try replace(KeyName.host, blob); try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: host.path)
        case "full": try Data([1]).write(to: host.appending(path: "x"))
        case "link": try FileManager.default.removeItem(at: host); try FileManager.default.createSymbolicLink(at: host, withDestinationURL: URL(filePath: "/usr"))
        default: try FileManager.default.createDirectory(at: file(OldFiles.note).appending(path: "x"), withIntermediateDirectories: true)
        }
        #expect(isSame(try start(), before) && keychain.items == kept)
    }

    // MARK: The moment after the answer

    /// The Mac goes down a moment after the chip said yes. The key is in the keychain by then, and still isn't handed over again by itself.
    @Test(arguments: ["once more", "set up again", "only closed"]) func theMacGoesDownRightAfterItWorked(_ then: String) throws {
        defer { cleanUp() }
        let before = try oldMac()
        _ = try start()
        // Closing Tiptop, or a crash of the app alone, is no reason to ask anybody.
        if then == "only closed" { return #expect(isSame(try start(), before)) }
        mac.boot = "second"
        let given = chip.given.count
        for _ in 1...2 { #expect(throws: OldFileError.cutOff) { try start() } }
        #expect(chip.given.count == given)
        if then == "once more" {
            #expect(isSame(try start(onceMore: true, holds: true), before))
            mac.boot = "third"
            #expect(isSame(try start(), before))
        } else {
            let new = try start(newKeys: true)
            #expect(new.host != before.host && new.viewer != before.viewer && new.devices.isEmpty)
        }
    }

    @Test(arguments: [false, true]) func somethingElseInPlaceOfTheNoteAsksAPerson(isFull: Bool) throws {
        defer { cleanUp() }
        let before = try oldMac(), given = chip.given.count
        try FileManager.default.createDirectory(at: file(OldFiles.note).appending(path: isFull ? "x" : ""), withIntermediateDirectories: true)
        #expect(throws: OldFileError.cutOff) { try start() }
        #expect(chip.given.count == given)
        #expect(isSame(try start(onceMore: true), before))
    }

    /// Once the first start has seen the key. Before that, a folder there means that this Mac's keys are gone, and says so.
    @Test func aFolderInPlaceOfAnOldKeyLeavesAWayOn() throws {
        defer { cleanUp() }
        try oldMac()
        mac.isLocked = true
        #expect(throws: IdentityError.self) { try start() }
        mac.isLocked = false
        try FileManager.default.removeItem(at: file(KeyName.host))
        try FileManager.default.createDirectory(at: file(KeyName.host), withIntermediateDirectories: false)
        #expect(throws: OldFileError.unusable) { try start() }
        #expect(try start(newKeys: true).devices.isEmpty)
    }

    // MARK: A new Mac

    /// Cut off at any step of its first start, a new Mac believes nothing that turns up in between.
    @Test(arguments: 0...4) func aNewMacBelievesNothingThatComesLater(after adds: Int) throws {
        defer { cleanUp() }
        keychain.addsLeft = adds
        let direct = try? start()
        keychain.addsLeft = .max
        #expect((direct != nil) == (adds == 4))
        // Before the first step nothing is decided yet. That is the known limit, so there only the list is planted.
        try JSONEncoder().encode([Peer(key: evil.publicKey, name: "Evil")]).writePrivately(to: file(ListName.devices))
        let theirs = try chip.newSigningKey(.deviceOnly)
        if adds > 0 { try replace(KeyName.host, theirs) }
        let now = try start(wasHosting: true)
        #expect(now.devices.isEmpty && !now.isHosting && !chip.given.contains(theirs))
    }
}
#endif
