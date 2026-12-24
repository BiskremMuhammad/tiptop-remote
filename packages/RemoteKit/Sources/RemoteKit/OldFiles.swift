#if os(macOS)
import Foundation
import os

/// DELETE BEFORE THE FIRST PUBLIC RELEASE. Only the owner's own Macs have files of a version from before the keychain.
///
/// Moves the keys of such a version into the keychain, and lets the lists believe its files, once. A Mac that never ran Tiptop looks the
/// same when other software has put such files there: it would take over their keys and their devices.
///
/// To delete: this file, OldFilesTests.swift, and what then doesn't compile. That is every use of `old` in `KeychainStorage`, its
/// `problem`, the `works` of `KeyStorage`, `hasExposedKeys` with its row in the Mac's settings, and the old files in keychain.swift.
/// The limits in PROTOCOL.md and THREATS.md go with it.
final class OldFiles {
    private let folder: URL, keychain: any Keychain
    /// Why a key is still in a file, where other programs can use it.
    private(set) var problem: Error?
    /// Whether this Mac had a key before this start.
    private var hadKeys = false
    private let log = Logger(subsystem: "com.biskremer.tiptop", category: "keys")

    init(folder: URL, keychain: any Keychain) { self.folder = folder; self.keychain = keychain }

    /// The keychain has this key. If the last start was cut off before the file was cleared, that happens now.
    func isKept(_ kept: Data, _ name: String, file: Data?) {
        hadKeys = true
        guard file != KeychainStorage.mark else { return }
        if let file, file != kept {
            // The keychain's is this Mac's key. What is in the file came later, so it stays unused.
            log.error("\(name, privacy: .public): the file holds another key than the keychain, ignored")
        } else { clear(name, hadKey: file != nil) }
    }

    /// Into the keychain, read back, and only then out of the file. It can stop anywhere and go on at the next start.
    /// When the keychain refuses, this fails and the file stays as it is.
    func move(_ key: Data, _ name: String, works: (Data) throws -> Bool) throws -> Data {
        hadKeys = true
        // Damaged, or copied from another Mac: in the keychain it would only be in the way.
        guard try works(key) else { stays(name, IdentityError.keychain(errSecDecode)); return key }
        guard try keychain.keep(key, name) == key else { throw IdentityError.keychain(errSecDuplicateItem) }
        // The keychain has to reach the disk before the file goes, or a power cut could take both.
        if sync_volume_np(folder.path, SYNC_VOLUME_FULLSYNC | SYNC_VOLUME_WAIT) == 0 { clear(name, hadKey: true) }
        else { stays(name, POSIXError(.init(rawValue: errno) ?? .EIO)) }
        log.notice("\(name, privacy: .public): moved into the keychain")
        return key
    }

    /// What the lists believe while the keychain has no fingerprints yet. On a Mac that had no keys, such files can't be from here.
    func list(_ name: String) throws -> Data? { hadKeys ? try Data(ifExists: folder.appending(path: name)) : nil }

    private func clear(_ name: String, hadKey: Bool) {
        do { try KeychainStorage.mark.writePrivately(to: folder.appending(path: name)) } catch { if hadKey { stays(name, error) } }
    }

    private func stays(_ name: String, _ error: Error) {
        problem = error
        log.error("\(name, privacy: .public) is still in a file: \(error.localizedDescription, privacy: .public)")
    }
}
#endif
