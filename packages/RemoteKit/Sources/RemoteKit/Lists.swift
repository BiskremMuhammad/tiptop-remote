import CryptoKit
import Foundation
import os

/// The small files that decide who is trusted: the devices, the computers, the account and the PIN.
public protocol Lists: Sendable {
    /// Nil when there is none. Fails when there should be one and it can't be believed.
    func read(_ name: String) throws -> Data?
    /// `takesAway`: somebody is trusted no longer. That has to hold after a restart even when the new list can't be saved.
    func write(_ name: String, _ data: Data, takesAway: Bool) throws
    func remove(_ name: String) throws
}

public enum ListError: LocalizedError, Equatable {
    case refused, openTwice
    public var errorDescription: String? {
        switch self {
        case .refused: "Something else changed Tiptop’s saved data. To be safe, nobody can open this Mac with Tiptop until you set it up again."
        case .openTwice: "Tiptop is open twice. Quit both, then open it again."
        }
    }
}

/// Files as they are. Right on an iPhone, where no other app can change them.
public struct PlainLists: Lists {
    private let folder: URL
    public init(_ folder: URL) { self.folder = folder }
    public func read(_ name: String) throws -> Data? { try Data(ifExists: folder.appending(path: name)) }
    public func write(_ name: String, _ data: Data, takesAway: Bool) throws { try data.writePrivately(to: folder.appending(path: name)) }
    public func remove(_ name: String) throws { try? FileManager.default.removeItem(at: folder.appending(path: name)) }
}

#if os(macOS)
/// On a Mac every program of the same user can change the files. So the keychain, where only this app gets in, holds the fingerprint
/// of each one, all in one item. A file that doesn't fit its fingerprint isn't believed: changed, made up, older, or of another name.
///
/// A new version goes into a second file, and counts from the moment its fingerprint replaces the old one. Cut off before that, the old
/// file still fits; after that, the new one does. Never both, or an old list could be put back in between.
public final class GuardedLists: Lists, @unchecked Sendable {
    public static let item = "lists"
    private let item: String, names: [String]
    /// What is written down for a list that doesn't exist.
    private static let none = Data()

    private let folder: URL, keychain: any Keychain
    private let lock = NSLock()
    /// The fingerprints as this copy of the app last saw them.
    private var prints: [String: Data]
    private let log = Logger(subsystem: "com.biskremer.tiptop", category: "lists")

    /// `old` gives the files of an older version. It is asked the first time ever, for all lists at once, and never again after that.
    /// `also` is written down in the same step.
    init(folder: URL, keychain: any Keychain, names: [String], old: (String) throws -> Data? = { _ in nil }, also: [String: Data] = [:], item: String = GuardedLists.item) throws {
        self.folder = folder; self.keychain = keychain; self.item = item; self.names = names
        if let kept = try keychain.read(item) { prints = try kept.decoded(); return }
        let found = try Dictionary(uniqueKeysWithValues: names.map { name in
            (name, try old(name).map { Self.print(name, $0) } ?? Self.none)
        })
        prints = try keychain.keep(JSONEncoder().encode(found.merging(also) { list, _ in list }), item).decoded()
    }

    /// The lists that exist but can't be believed. Whether this Mac can be opened isn't one of them: when that can't be believed, it can't.
    public var refused: [String] { lock.withLock { names.filter { $0 != ListName.hosting && (try? find($0)) == nil }.sorted() } }

    /// Only after the owner said so with their biometric. The refused lists start empty.
    public func startOver() throws {
        let names = refused
        for name in names where name != ListName.account { try remove(name) }
        guard names.contains(ListName.account) else { return }
        // Without the account nobody would tell this Mac that one of its devices was removed, so they go too. The account itself is
        // last: cut off before that, it is still refused at the next start, and all of this happens again.
        for name in [ListName.devices, ListName.hosts] { try PeerStore(name, in: self).matchAccount([]) }
        try remove(ListName.account)
    }

    public func read(_ name: String) throws -> Data? { try lock.withLock { try find(name).data } }

    public func write(_ name: String, _ data: Data, takesAway: Bool) throws {
        try lock.withLock {
            try checkOnlyCopy()
            let slot = (try? find(name).slot) == files(name)[0] ? files(name)[1] : files(name)[0]
            do {
                try data.writePrivately(to: slot)
                try slot.flush()
            } catch {
                // The disk is full, or somebody locked the file. Better no list at the next start than one with a removed device.
                if takesAway { try commit(name, Self.print(name, data)) }
                throw error
            }
            try commit(name, Self.print(name, data))
        }
    }

    public func remove(_ name: String) throws {
        try lock.withLock {
            // Without its file, hosting is off after a restart even when the keychain fails right here. The others would be refused then.
            if name == ListName.hosting { for file in files(name) { try? FileManager.default.removeItem(at: file) } }
            try checkOnlyCopy()
            try commit(name, Self.none)
            for file in files(name) { try? FileManager.default.removeItem(at: file) }
        }
    }

    /// These names aren't needed in the keychain any more.
    func forget(_ names: [String]) throws {
        try lock.withLock {
            try checkOnlyCopy()
            let next = prints.filter { !names.contains($0.key) }
            try keychain.replace(item, JSONEncoder().encode(next))
            prints = next
        }
    }

    /// Hosting whose file is gone or changed is off. Its fingerprint goes too, or putting the file back would turn it on.
    func finishTurningHostingOff() {
        lock.withLock { if (try? find(ListName.hosting)) == nil { try? commit(ListName.hosting, Self.none) } }
    }

    private func files(_ name: String) -> [URL] { [folder.appending(path: name), folder.appending(path: name + ".2")] }

    private func find(_ name: String) throws -> (data: Data?, slot: URL?) {
        let expected = prints[name] ?? Self.none
        if expected == Self.none { return (nil, nil) }
        for file in files(name) {
            if let data = try? Data(contentsOf: file), Self.print(name, data) == expected { return (data, file) }
        }
        log.error("\(name, privacy: .public) isn't the one Tiptop saved, refused")
        throw ListError.refused
    }

    /// A second copy of the app that still knows an older list must not write it over a newer one.
    private func checkOnlyCopy() throws {
        guard let now: [String: Data] = try keychain.read(item)?.decoded(), now == prints else { throw ListError.openTwice }
    }

    private func commit(_ name: String, _ print: Data) throws {
        var next = prints
        next[name] = print
        try keychain.replace(item, JSONEncoder().encode(next))
        prints = next
    }

    private static func print(_ name: String, _ data: Data) -> Data { Data(SHA256.hash(data: Data("tiptop list v1|\(name)|".utf8) + data)) }
}

extension KeychainStorage {
    public func lists() throws -> GuardedLists {
        try old.settle()
        let lists = try GuardedLists(folder: folder, keychain: keychain, names: ListName.all, item: listsItem)
        lists.finishTurningHostingOff()
        return lists
    }
}
#endif

public enum ListName {
    /// Who may open this device.
    public static let devices = "devices.json"
    /// What this device opens.
    public static let hosts = "hosts.json"
    public static let account = "account.json"
    public static let pin = "pin"
    /// Whether this Mac can be opened at all.
    public static let hosting = "hosting"
    static let all = [devices, hosts, account, pin, hosting]
}

/// Whether this device lets others open it. Kept with the lists, so that on a Mac no other program can turn it on.
public struct HostingSwitch: Sendable {
    private static let on = Data("on ".utf8)
    /// Different every time, so that an earlier one never fits again.
    static func newOn() -> Data { on + Data(SymmetricKey(size: .bits128).withUnsafeBytes { Array($0) }) }
    private let lists: any Lists
    public init(in lists: any Lists) { self.lists = lists }
    /// Off when in doubt.
    public var isOn: Bool { (try? lists.read(ListName.hosting))?.starts(with: Self.on) == true }
    /// Only after the owner said so with their biometric.
    public func turnOn() throws { try lists.write(ListName.hosting, Self.newOn(), takesAway: false) }
    /// When this fails, hosting is off, but try again: until it works, a copy of the file put back would turn it on at the next start.
    public func turnOff() throws { try lists.remove(ListName.hosting) }
}

private extension URL {
    /// Returns once the file is really on the disk.
    func flush() throws {
        let file = try FileHandle(forUpdating: self)
        defer { try? file.close() }
        guard fcntl(file.fileDescriptor, F_FULLFSYNC) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    }
}
