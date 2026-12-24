#if os(macOS)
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
    public var errorDescription: String? {
        switch self {
        case .unusable: "One of Tiptop’s saved keys is damaged or comes from another Mac. Set Tiptop up again to go on."
        case .cutOff: "This Mac stopped while Tiptop was checking one of its saved keys. If the power went out, the key is probably fine. If not, the key may be damaged, and trying it again could restart this Mac."
        }
    }
}

final class OldFiles {
    /// Which key the chip got last, written before it got it. If the Mac goes down with it, that is all the next start knows.
    static let note = "old-key-check"
    private struct Note: Codable { var print: Data; var isUnusable = false }

    private let folder: URL, keychain: any Keychain, listsItem: String, keys: [String], wasHosting: Bool
    private let log = Logger(subsystem: "com.biskremer.tiptop", category: "keys")

    init(folder: URL, keychain: any Keychain, listsItem: String, keys: [String], wasHosting: Bool) {
        self.folder = folder; self.keychain = keychain; self.listsItem = listsItem; self.keys = keys; self.wasHosting = wasHosting
    }

    private func file(_ name: String) -> URL { folder.appending(path: name) }
    /// Nil also for the mark, which is a folder.
    private func key(_ name: String) throws -> Data? { KeychainStorage.isMark(file(name)) ? nil : try Data(ifExists: file(name)) }
    private static func print(_ name: String, _ key: Data) -> Data { Data(SHA256.hash(data: Data("tiptop old key v1|\(name)|".utf8) + key)) }

    /// The fingerprints of the old keys, kept in the same item as those of the lists. The first call ever decides them all.
    @discardableResult func settle() throws -> [String: Data] {
        if let kept = try keychain.read(listsItem) { return try kept.decoded() }
        let found = try keys.reduce(into: [:]) { found, name in found[name] = try key(name).map { Self.print(name, $0) } }
        // Without any key, lists can't be from here.
        _ = try GuardedLists(folder: folder, keychain: keychain, names: ListName.all, old: found.isEmpty ? { _ in nil } : list, also: found, item: listsItem)
        guard let kept = try keychain.read(listsItem) else { throw IdentityError.keychain(errSecItemNotFound) }
        return try kept.decoded()
    }

    /// The keychain has this key. If the last start was cut off before the file went, it goes now.
    func isKept(_ kept: Data, _ name: String) throws {
        guard let found = try key(name) else { return }
        // Another key came later. The keychain's is this Mac's, so what is in the file stays unused and never gets to the chip.
        guard found == kept else { return log.error("\(name, privacy: .public): the file holds another key than the keychain, ignored") }
        try FileManager.default.removeItem(at: file(name))
    }

    /// Into the keychain, read back, and only then out of the file. It can stop anywhere and go on at the next start.
    /// Nil when this Mac had no such key at its first start. When a key can't move, this fails and the app doesn't start.
    func move(_ name: String, check: (Data) throws -> Void) throws -> Data? {
        let expected = try settle()[name], found = try key(name)
        guard let expected else {
            // It came after the first start, so it isn't from here.
            if found != nil { try FileManager.default.removeItem(at: file(name)) }
            return nil
        }
        // Changed or gone since the first start. The chip never gets to see it.
        guard let found, Self.print(name, found) == expected else { throw OldFileError.unusable }
        try ask(found, expected, check)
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
    private func ask(_ key: Data, _ print: Data, _ check: (Data) throws -> Void) throws {
        guard Self.looksLikeAKey(key) else { throw OldFileError.unusable }
        if let last = try? Data(contentsOf: file(Self.note)), let last: Note = try? last.decoded(), last.print == print {
            throw last.isUnusable ? OldFileError.unusable : .cutOff
        }
        try JSONEncoder().encode(Note(print: print)).writePrivately(to: file(Self.note))
        try sync()
        do { try check(key) } catch {
            let meaning = Self.meaning(of: error)
            // Never again for a key that can't work. If this can't be written, the note from above stays and blocks it too.
            if meaning as? OldFileError == .unusable { try? JSONEncoder().encode(Note(print: print, isUnusable: true)).writePrivately(to: file(Self.note)) }
            else { try? FileManager.default.removeItem(at: file(Self.note)) }
            throw meaning
        }
        try? FileManager.default.removeItem(at: file(Self.note))
    }

    /// The one key whose size we know had 324 bytes. Others may differ, so this only catches what clearly isn't one:
    /// an empty or shortened file, zeros, text. It can't catch changed bytes.
    static func looksLikeAKey(_ data: Data) -> Bool { (200...2000).contains(data.count) && Set(data).count >= 32 }

    /// "Not now", as on a locked Mac, counts as the keychain failing, so it is tried again by itself. A damaged key never is.
    /// Everything we don't know stays what it is: the app doesn't start, and only a person tries again.
    static func meaning(of error: Error) -> Error {
        if error as? IdentityError == .unguarded { return OldFileError.unusable }
        var next: NSError? = error as NSError
        while let now = next {
            if now.domain == "CryptoTokenKit", now.code == -3 { return OldFileError.unusable }
            if now.domain == NSOSStatusErrorDomain, now.code == Int(errSecInteractionNotAllowed) { return IdentityError.keychain(errSecInteractionNotAllowed) }
            next = now.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return error
    }

    private func sync() throws {
        guard sync_volume_np(folder.path, SYNC_VOLUME_FULLSYNC | SYNC_VOLUME_WAIT) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    }

    // MARK: The lists

    /// What the lists believe the first time. Whether this Mac could be opened was a plain setting, so it becomes a list here.
    private func list(_ name: String) throws -> Data? {
        guard name == ListName.hosting else { return try Data(ifExists: file(name)) }
        guard wasHosting else { return nil }
        try HostingSwitch.on.writePrivately(to: file(name))
        return HostingSwitch.on
    }

    // MARK: The ways on

    func tryOnceMore() throws { if FileManager.default.fileExists(atPath: file(Self.note).path) { try FileManager.default.removeItem(at: file(Self.note)) } }

    /// This Mac becomes a new one. First the fingerprints of everything old go, in one step: cut off anywhere after that, nothing old is believed.
    func startOver() throws {
        // Only while a move is unfinished. Later this could take the keys of a Mac in use.
        let settled = try settle()
        guard try keys.contains(where: { try settled[$0] != nil && keychain.read($0) == nil }) else { return }
        try keychain.replace(listsItem, JSONEncoder().encode([String: Data]()))
        for name in keys + ListName.all.flatMap({ [$0, $0 + ".2"] }) + [Self.note] where FileManager.default.fileExists(atPath: file(name).path) {
            try FileManager.default.removeItem(at: file(name))
        }
        for name in keys { try keychain.remove(name) }
    }
}

extension KeychainStorage {
    /// Only after a person read what may happen.
    public func tryOldKeyOnceMore() throws { try old.tryOnceMore() }
    /// Only after the owner said so with their biometric.
    public func forgetOldFiles() throws { try old.startOver() }
}
#endif
