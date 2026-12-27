import Foundation
import Security

/// Keeps the blobs of this device's keys. A blob only works in this one chip, but there it works for every program that can read it.
public protocol KeyStorage {
    /// The blob kept under `name`. `make` is only called when this device never had one. `check` fails when this chip can't use a blob.
    func blob(_ name: String, check: (Data) throws -> Void, make: () throws -> Data) throws -> Data
    /// Only for `DeviceKeys.renew`. At every moment either the old or the new one is there.
    func replace(_ name: String, _ blob: Data) throws
}

/// Files in the app's own folder. Right on an iPhone, where no other app can read them.
/// On a Mac every program of the same user can, so the real Mac app never uses this.
public struct KeyFolder: KeyStorage {
    private let folder: URL
    public init(_ folder: URL) { self.folder = folder }

    public func blob(_ name: String, check: (Data) throws -> Void, make: () throws -> Data) throws -> Data {
        let file = folder.appending(path: name)
        if let kept = try Data(ifExists: file) { return kept }
        let new = try make()
        try new.writePrivately(to: file)
        return new
    }
    public func replace(_ name: String, _ blob: Data) throws { try blob.writePrivately(to: folder.appending(path: name)) }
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

public enum KeyName {
    public static let host = "host.key", viewer = "viewer.key", storage = "storage.key"
    public static let all = [host, viewer, storage]
}

/// Keeps the keys in the keychain. When the keychain fails, so does this: a file is never used in its place.
public final class KeychainStorage: KeyStorage {
    let folder: URL
    let keychain: any Keychain
    let listsItem: String
    let old: OldFiles

    /// `folder` is where the marks and the lists are, and where older versions had the keys. `wasHosting` is the setting of an older version.
    public convenience init(folder: URL, keychain: any Keychain = SystemKeychain(), listsItem: String = GuardedLists.item, keys: [String] = KeyName.all, wasHosting: Bool = false) {
        self.init(folder: folder, keychain: keychain, listsItem: listsItem, keys: keys, wasHosting: wasHosting, mac: .real)
    }
    init(folder: URL, keychain: any Keychain, listsItem: String = GuardedLists.item, keys: [String] = KeyName.all, wasHosting: Bool = false, mac: Surroundings) {
        self.folder = folder; self.keychain = keychain; self.listsItem = listsItem
        old = OldFiles(folder: folder, keychain: keychain, listsItem: listsItem, keys: keys, wasHosting: wasHosting, mac: mac)
    }

    public func blob(_ name: String, check: (Data) throws -> Void, make: () throws -> Data) throws -> Data {
        let isOld = try old.settle()[name] != nil
        if let kept = try keychain.read(name) {
            try old.isKept(kept, name)
            try old.markCounts(name)
            leaveMark(name)
            return kept
        }
        // Never make a new key for a Mac that had one. Its owner has to know.
        if !isOld, Self.isMark(folder.appending(path: name)), try !old.isStuckMark(name) { throw IdentityError.keysLost }
        let key = try old.move(name, check: check) ?? keychain.keep(make(), name)
        try old.markCounts(name)
        leaveMark(name)
        return key
    }

    public func replace(_ name: String, _ blob: Data) throws {
        // Right after an update the fingerprints of the old keys still count. That takes half a minute.
        guard try old.settle()[name] == nil, let before = try keychain.read(name) else { throw IdentityError.keychain(errSecNotAvailable) }
        try keychain.replace(name, blob)
        guard try keychain.read(name) != blob else { return }
        // It got damaged on its way, and the chip may never see that.
        try? keychain.replace(name, before)
        if try keychain.read(name) != before { try keychain.remove(name) }
        throw IdentityError.keychain(errSecDecode)
    }

    /// An empty folder where the key's file was. Tells us that this Mac had a key, and stops an older Tiptop: that one can't read a folder, so it
    /// stops before it hands anything to the chip. Without anything there it would quietly make a new key, and the owner's other devices
    /// wouldn't know this Mac any more.
    static func isMark(_ file: URL) -> Bool {
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: file.path, isDirectory: &isFolder) && isFolder.boolValue
    }
    /// Does nothing when a file is in its place.
    private func leaveMark(_ name: String) {
        try? FileManager.default.createDirectory(at: folder.appending(path: name), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
}
#endif

extension Data {
    /// Nil only when there is no such file. One that can't be read is an error, never a reason to make a new key.
    init?(ifExists file: URL) throws {
        do { self = try Data(contentsOf: file) } catch CocoaError.fileReadNoSuchFile { return nil }
    }
}
