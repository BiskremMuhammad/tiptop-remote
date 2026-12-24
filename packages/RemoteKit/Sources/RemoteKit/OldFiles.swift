#if os(macOS)
import CoreGraphics
import CryptoKit
import Foundation
import os

/// DELETE BEFORE THE FIRST PUBLIC RELEASE. Only the owner's own Macs have files of a version from before the keychain.
///
/// The first start writes the fingerprints of all old files into the keychain, keys and lists, in one step and before anything else. Only
/// those files count from then on, however often the move is cut off or tried again. A Mac that never ran Tiptop looks the same when other
/// software has put such files there before: it would take over their keys and their devices.
///
/// To delete: this file, OldKeyView.swift, OldFilesTests.swift, and what then doesn't compile. That is every use of `old` in
/// `KeychainStorage`, the `check` of `KeyStorage`, the old files in keychain.swift, and `AppModel.Way.newKeys` and `.oldKeyOnceMore`.
/// The limits in PROTOCOL.md and THREATS.md go with it.
public enum OldFileError: LocalizedError, Equatable {
    /// The chip will never use this key: it is damaged, from another Mac, or not a key at all.
    case unusable
    /// The Mac stopped the last time the chip got this key. It isn't handed over again unless a person says so.
    case cutOff
    /// The chip gave an answer we don't know, or was locked too often. It isn't handed over again unless a person says so.
    case unclear
    public var errorDescription: String? {
        switch self {
        case .unusable: "One of Tiptop’s saved keys is damaged or comes from another Mac. Set Tiptop up again to go on."
        case .cutOff: "This Mac or Tiptop stopped while Tiptop was checking one of its saved keys. If you closed Tiptop or the power went out, the key is probably fine. If this Mac restarted by itself, the key may be damaged, and trying it again could restart this Mac."
        case .unclear: "This Mac couldn’t check one of Tiptop’s saved keys. The key may be damaged, and trying it again could restart this Mac."
        }
    }
}

/// What the move has to know about the Mac. Tests say it themselves.
struct Surroundings {
    /// Another one after every restart of the Mac.
    var boot: String
    var isLocked: () -> Bool

    static var real: Surroundings {
        var size = 0
        sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0)
        var name = [UInt8](repeating: 0, count: size)
        sysctlbyname("kern.bootsessionuuid", &name, &size, nil, 0)
        return Surroundings(boot: String(decoding: name.prefix { $0 != 0 }, as: UTF8.self)) {
            (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
        }
    }
}

final class OldFiles {
    /// Which keys the chip got, each written before it got it. If the Mac goes down with one, that is all the next start knows.
    static let note = "old-key-check"
    private struct Tried: Codable {
        enum Answer: String, Codable { case none, works, locked, unusable, unclear }
        var print: Data, boot: String, answer = Answer.none, times = 0
    }
    /// How often the chip may get the same key while it only says that the Mac is locked.
    static let lockedLimit = 3
    /// In the keychain, next to the fingerprints: the owner chose to start over, and that isn't finished.
    private static let startingOver = "starting over"

    private let folder: URL, keychain: any Keychain, listsItem: String, keys: [String], wasHosting: Bool, mac: Surroundings
    private let log = Logger(subsystem: "com.biskremer.tiptop", category: "keys")

    init(folder: URL, keychain: any Keychain, listsItem: String, keys: [String], wasHosting: Bool, mac: Surroundings) {
        self.folder = folder; self.keychain = keychain; self.listsItem = listsItem; self.keys = keys; self.wasHosting = wasHosting; self.mac = mac
    }

    private func file(_ name: String) -> URL { folder.appending(path: name) }
    /// Nil also for the mark, which is a folder.
    private func key(_ name: String) throws -> Data? { KeychainStorage.isMark(file(name)) ? nil : try Data(ifExists: file(name)) }
    private static func print(_ name: String, _ key: Data) -> Data { Data(SHA256.hash(data: Data("tiptop old key v1|\(name)|".utf8) + key)) }

    /// The fingerprints of the old keys, kept in the same item as those of the lists. The first call ever decides them all.
    @discardableResult func settle() throws -> [String: Data] {
        if let kept = try keychain.read(listsItem) {
            let kept: [String: Data] = try kept.decoded()
            return kept[Self.startingOver] == nil ? kept : try finishStartingOver()
        }
        let found = try keys.reduce(into: [:]) { found, name in found[name] = try key(name).map { Self.print(name, $0) } }
        // Without any key, lists can't be from here.
        _ = try GuardedLists(folder: folder, keychain: keychain, names: ListName.all, old: found.isEmpty ? { _ in nil } : list, also: found, item: listsItem)
        guard let kept = try keychain.read(listsItem) else { throw IdentityError.keychain(errSecItemNotFound) }
        return try kept.decoded()
    }

    /// The keychain has this key. If the last start was cut off before the file went, it goes now. Whatever is wrong with the file, the app
    /// doesn't need it, so other software can't stop the app with it.
    func isKept(_ kept: Data, _ name: String) throws {
        // Right after the move, the Mac may have gone down because of this very key.
        if let print = try settle()[name] { try allow(print, name) }
        do {
            guard let found = try key(name) else { return }
            // Another key came later. The keychain's is this Mac's, so what is in the file stays unused and never gets to the chip.
            guard found == kept else { return log.error("\(name, privacy: .public): the file holds another key than the keychain, ignored") }
            try FileManager.default.removeItem(at: file(name))
        } catch { log.error("\(name, privacy: .public): the old file stays: \(error.localizedDescription, privacy: .public)") }
    }

    /// Into the keychain, read back, and only then out of the file. It can stop anywhere and go on at the next start.
    /// Nil when this Mac had no such key at its first start. When a key can't move, this fails and the app doesn't start.
    func move(_ name: String, check: (Data) throws -> Void) throws -> Data? {
        guard let expected = try settle()[name] else {
            // It came after the first start, so it isn't from here.
            if !KeychainStorage.isMark(file(name)) { try? FileManager.default.removeItem(at: file(name)) }
            return nil
        }
        // Changed or gone since the first start. The chip never gets to see it.
        guard let found = try key(name), Self.print(name, found) == expected else { throw OldFileError.unusable }
        try ask(found, expected, name, check)
        guard try keychain.keep(found, name) == found else { throw IdentityError.keychain(errSecDuplicateItem) }
        // The keychain has to reach the disk before the file goes, or a power cut could take both.
        try sync()
        try FileManager.default.removeItem(at: file(name))
        log.notice("\(name, privacy: .public): moved into the keychain")
        return found
    }

    // MARK: Handing a file to the chip

    /// Other software can change the file, and damaged key data has crashed a whole Mac. Nothing here can tell a damaged key from a good one of
    /// the right size. So this only makes sure that the same file can't crash the Mac over and over.
    private func ask(_ key: Data, _ print: Data, _ name: String, _ check: (Data) throws -> Void) throws {
        guard Self.looksLikeAKey(key) else { throw OldFileError.unusable }
        try allow(print, name)
        // The chip would only say so too. This way it doesn't get the key for nothing.
        guard !mac.isLocked() else { throw IdentityError.keychain(errSecInteractionNotAllowed) }
        var tried = try tried(), this = Tried(print: print, boot: mac.boot)
        if let last = tried[name], last.print == print { this.times = last.times }
        this.times += 1
        func write(_ answer: Tried.Answer) throws {
            this.answer = answer; tried[name] = this
            try JSONEncoder().encode(tried).writePrivately(to: file(Self.note))
        }
        try write(.none)
        // Not surely on the disk, so the chip doesn't get it, and the note may not say that it did.
        do { try sync() } catch { try? FileManager.default.removeItem(at: file(Self.note)); throw error }
        // The note stays after every answer, because the Mac can go down a moment later. If the answer can't be written, "none" blocks the key too.
        do { try check(key) } catch {
            log.error("\(name, privacy: .public): the chip says \(error, privacy: .public)")
            let meaning = Self.meaning(of: error)
            try? write(meaning as? OldFileError == .unusable ? .unusable : meaning is IdentityError ? .locked : .unclear)
            throw meaning
        }
        try write(.works)
    }

    /// Fails for a key that the chip shouldn't get without a person.
    private func allow(_ print: Data, _ name: String) throws {
        guard let last = try tried()[name], last.print == print else { return }
        switch last.answer {
        case .none: throw OldFileError.cutOff
        // Not for a Tiptop that was only closed: then the Mac is still running, so the key did it no harm.
        case .works: if last.boot != mac.boot { throw OldFileError.cutOff }
        case .locked:
            if last.boot != mac.boot { throw OldFileError.cutOff }
            if last.times >= Self.lockedLimit { throw OldFileError.unclear }
        case .unusable: throw OldFileError.unusable
        case .unclear: throw OldFileError.unclear
        }
    }

    /// Something else in place of the note says nothing about the keys, so a person decides.
    private func tried() throws -> [String: Tried] {
        guard FileManager.default.fileExists(atPath: file(Self.note).path) else { return [:] }
        do { return try Data(contentsOf: file(Self.note)).decoded() } catch { throw OldFileError.cutOff }
    }

    /// The app has run for a while with these keys, and the Mac still does. That ends the update: from here on this is a Mac in use.
    func hold(_ lists: GuardedLists) throws {
        guard try settle().keys.contains(where: keys.contains) else { return }
        // Without the fingerprints the note counts for nothing, so it may stay if it has to.
        try? tryOnceMore()
        try lists.forget(keys)
    }

    /// The one key whose size we know had 324 bytes. Others may differ, so this only catches what clearly isn't one:
    /// an empty or shortened file, zeros, text. It can't catch changed bytes.
    static func looksLikeAKey(_ data: Data) -> Bool { (200...2000).contains(data.count) && Set(data).count >= 32 }

    /// "Not now", as on a locked Mac, counts as the keychain failing, so it is tried again by itself. A damaged key never is.
    /// Everything we don't know is for a person to decide.
    static func meaning(of error: Error) -> Error {
        if error as? IdentityError == .unguarded { return OldFileError.unusable }
        var next: NSError? = error as NSError
        while let now = next {
            if now.domain == "CryptoTokenKit", now.code == -3 { return OldFileError.unusable }
            if now.domain == NSOSStatusErrorDomain, now.code == Int(errSecInteractionNotAllowed) { return IdentityError.keychain(errSecInteractionNotAllowed) }
            next = now.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return OldFileError.unclear
    }

    private func sync() throws {
        guard sync_volume_np(folder.path, SYNC_VOLUME_FULLSYNC | SYNC_VOLUME_WAIT) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    }

    // MARK: The lists

    /// What the lists believe the first time. Whether this Mac could be opened was a plain setting, so it becomes a list here.
    private func list(_ name: String) throws -> Data? {
        guard name == ListName.hosting else { return try Data(ifExists: file(name)) }
        guard wasHosting else { return nil }
        let on = HostingSwitch.newOn()
        try on.writePrivately(to: file(name))
        return on
    }

    // MARK: The ways on

    func tryOnceMore() throws { if FileManager.default.fileExists(atPath: file(Self.note).path) { try FileManager.default.removeItem(at: file(Self.note)) } }

    /// This Mac becomes a new one. In one step the fingerprints of everything old go, and the keychain says that this has to be finished.
    /// Does nothing on a Mac in use: its keys have no fingerprints here any more.
    func startOver() throws {
        guard try settle().keys.contains(where: keys.contains) else { return }
        try keychain.replace(listsItem, JSONEncoder().encode([Self.startingOver: Data([1])]))
        _ = try settle()
    }

    /// At every start until it is done. The keys go first. A file that can't be deleted is no reason to stop: without fingerprints nothing believes it.
    private func finishStartingOver() throws -> [String: Data] {
        for name in keys { try keychain.remove(name) }
        for name in keys + ListName.all.flatMap({ [$0, $0 + ".2"] }) + [Self.note] { try? FileManager.default.removeItem(at: file(name)) }
        // A mark that can't be deleted says nothing about the new Mac, until that has a key of its own.
        let stuck = Dictionary(uniqueKeysWithValues: keys.filter { KeychainStorage.isMark(file($0)) }.map { (Self.stuck($0), Data([1])) })
        try keychain.replace(listsItem, JSONEncoder().encode(stuck))
        return stuck
    }
    private static func stuck(_ name: String) -> String { name + " stuck mark" }

    func isStuckMark(_ name: String) throws -> Bool { try settle()[Self.stuck(name)] != nil }
    /// The new Mac has this key now, so its mark counts again.
    func markCounts(_ name: String) throws {
        var kept = try settle()
        if kept.removeValue(forKey: Self.stuck(name)) != nil { try keychain.replace(listsItem, JSONEncoder().encode(kept)) }
    }
}

extension KeychainStorage {
    /// Only after a person read what may happen.
    public func tryOldKeyOnceMore() throws { try old.tryOnceMore() }
    /// Only after the owner said so with their biometric.
    public func forgetOldFiles() throws { try old.startOver() }
    /// Call this when the app has run for some seconds. A Mac that a key brings down doesn't get that far.
    public func oldKeysHold(_ lists: GuardedLists) throws { try old.hold(lists) }
}
#endif
