import Foundation
import Security
import os

/// Keeps the blobs of this device's keys. A blob only works in this one chip, but there it works for every program that can read it.
public protocol KeyStorage {
    /// The blob kept under `name`. `make` is only called when this device never had one. `works` says whether this chip can use a blob.
    func blob(_ name: String, works: (Data) throws -> Bool, make: () throws -> Data) throws -> Data
}

/// Files in the app's own folder. Right on an iPhone, where no other app can read them.
/// On a Mac every program of the same user can, so the real Mac app never uses this.
public struct KeyFolder: KeyStorage {
    private let folder: URL
    public init(_ folder: URL) { self.folder = folder }

    public func blob(_ name: String, works: (Data) throws -> Bool, make: () throws -> Data) throws -> Data {
        let file = folder.appending(path: name)
        if let kept = try Data(ifExists: file) { return kept }
        let new = try make()
        try new.writePrivately(to: file)
        return new
    }
}

#if os(macOS)
/// What is needed from the system's keychain. Tests put their own in its place, because `swift test` may not use the real one.
public protocol Keychain {
    /// Nil when nothing is kept under this name.
    func read(_ name: String) throws -> Data?
    /// Never replaces anything: false when something is already kept under this name.
    func add(_ name: String, _ data: Data) throws -> Bool
    func remove(_ name: String) throws
    /// In one step: at every moment either the old or the new one is there. Fails when there is none.
    func replace(_ name: String, _ data: Data) throws
}

extension Keychain {
    /// Returns what the keychain really holds now. That is something else when a second copy of the app was faster.
    func keep(_ data: Data, _ name: String) throws -> Data {
        let isOurs = try add(name, data), kept = try read(name)
        guard let kept, kept == data || !isOurs else {
            // It got damaged on its way. Out with it, or the next start would trust it.
            if isOurs { try? remove(name) }
            throw IdentityError.keychain(errSecDecode)
        }
        return kept
    }
}

/// The data-protection keychain, in the app's own access group. macOS only lets a program in whose signature has that group,
/// and only starts such a program when a provisioning profile of the same team allows the group.
public struct SystemKeychain: Keychain {
    public init() {}

    /// Named in every question. Without it, a copy that was signed wrongly would hear "nothing there" instead of "not allowed".
    private func item(_ name: String) throws -> [CFString: Any] {
        guard let me = SecTaskCreateFromSelf(nil), let groups = SecTaskCopyValueForEntitlement(me, "keychain-access-groups" as CFString, nil) as? [String],
              let group = groups.first else { throw IdentityError.keychain(errSecMissingEntitlement) }
        return [kSecClass: kSecClassGenericPassword, kSecUseDataProtectionKeychain: true, kSecAttrAccessGroup: group,
                kSecAttrService: "com.biskremer.tiptop.keys", kSecAttrAccount: name]
    }

    public func read(_ name: String) throws -> Data? {
        var question = try item(name), answer: CFTypeRef?
        question[kSecReturnData] = true
        let status = SecItemCopyMatching(question as CFDictionary, &answer)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = answer as? Data else { throw IdentityError.keychain(status) }
        return data
    }

    public func add(_ name: String, _ data: Data) throws -> Bool {
        var new = try item(name)
        new[kSecValueData] = data
        new[kSecAttrLabel] = "Tiptop Remote"
        // A Mac that restarts must be reachable again. Whether a person is needed to use the key is written in the key itself, and the chip enforces it.
        new[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(new as CFDictionary, nil)
        guard status == errSecSuccess || status == errSecDuplicateItem else { throw IdentityError.keychain(status) }
        return status == errSecSuccess
    }

    public func remove(_ name: String) throws {
        let status = SecItemDelete(try item(name) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw IdentityError.keychain(status) }
    }

    public func replace(_ name: String, _ data: Data) throws {
        let status = SecItemUpdate(try item(name) as CFDictionary, [kSecValueData: data] as CFDictionary)
        guard status == errSecSuccess else { throw IdentityError.keychain(status) }
    }
}

/// Keeps the keys in the keychain, and moves them there from the files where older versions kept them.
/// Each key moves by itself: into the keychain, read back, and only then out of the file. It can stop anywhere and go on at the next start.
public final class KeychainStorage: KeyStorage {
    /// Takes the key's place in its file. Tells us that this Mac had a key, and stops an older Tiptop: that one can't read this as a key,
    /// while without any file it would quietly make a new one, and the owner's other devices wouldn't know this Mac any more.
    static let mark = Data("Tiptop Remote keeps this key in the keychain now. Please leave this file here.\n".utf8)

    /// Why a key is still in a file, where other programs can use it. Nil when all is well.
    public private(set) var problem: Error?
    /// Whether this Mac had a key before this start.
    private(set) var hadKeys = false
    /// Whether the keychain holds a key.
    private(set) var isInUse = false
    let folder: URL
    let keychain: any Keychain
    private let log = Logger(subsystem: "com.biskremer.tiptop", category: "keys")

    /// `folder` is where the files were.
    public init(folder: URL, keychain: any Keychain = SystemKeychain()) { self.folder = folder; self.keychain = keychain }

    public func blob(_ name: String, works: (Data) throws -> Bool, make: () throws -> Data) throws -> Data {
        let file = folder.appending(path: name), found = try Data(ifExists: file), wasMoved = found == Self.mark
        let old = wasMoved ? nil : found
        if found != nil { hadKeys = true }
        let kept: Data?
        do { kept = try keychain.read(name) } catch {
            guard let old else { throw error }
            stays(name, error)
            return old
        }
        if let kept {
            (hadKeys, isInUse) = (true, true)
            if let old, old != kept {
                // The keychain's is this Mac's key. What is in the file came later, so it stays unused.
                log.error("\(name, privacy: .public): the file holds another key than the keychain, ignored")
            } else if !wasMoved {
                // The last start was cut off before this.
                clear(file, name)
            }
            return kept
        }
        // Never make a new key for a Mac that had one. Its owner has to know.
        if wasMoved { throw IdentityError.keysLost }
        guard let old else {
            let new = try keychain.keep(make(), name)
            isInUse = true
            clear(file, name)
            return new
        }
        // Damaged, or copied from another Mac: in the keychain it would only be in the way.
        guard try works(old) else { stays(name, IdentityError.keychain(errSecDecode)); return old }
        do {
            guard try keychain.keep(old, name) == old else { throw IdentityError.keychain(errSecDuplicateItem) }
            isInUse = true
            // The keychain has to reach the disk before the file goes, or a power cut could take both.
            guard sync_volume_np(folder.path, SYNC_VOLUME_FULLSYNC | SYNC_VOLUME_WAIT) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
            clear(file, name)
            log.notice("\(name, privacy: .public): moved into the keychain")
        } catch { stays(name, error) }
        return old
    }

    private func clear(_ file: URL, _ name: String) {
        let hadKey = FileManager.default.fileExists(atPath: file.path)
        do { try Self.mark.writePrivately(to: file) } catch { if hadKey { stays(name, error) } }
    }

    private func stays(_ name: String, _ error: Error) {
        problem = error
        log.error("\(name, privacy: .public) is still in a file: \(error.localizedDescription, privacy: .public)")
    }
}
#endif

extension Data {
    /// Nil only when there is no such file. One that can't be read is an error, never a reason to make a new key.
    init?(ifExists file: URL) throws {
        do { self = try Data(contentsOf: file) } catch CocoaError.fileReadNoSuchFile { return nil }
    }
}
