import CryptoKit
import Foundation
import Testing
@testable import RemoteKit

@Suite struct WallpaperStoreTests {
    let folder = keyFolder().appending(path: "Wallpapers"), key = SymmetricKey(size: .bits256)
    let hosts: PeerStore, studio: Peer, air: Peer

    init() throws {
        hosts = try temporaryStore()
        studio = try hosts.trust(key: SoftwareKey().publicKey, name: "Studio")
        air = try hosts.trust(key: SoftwareKey().publicKey, name: "Air")
    }
    func store(_ remake: @escaping @Sendable (WallpaperFile) -> WallpaperFile? = { $0.remade() }) -> WallpaperStore { WallpaperStore(folder: folder, sealingKey: key, hosts: hosts, remake: remake) }
    func file(_ width: Int = 60) throws -> WallpaperFile { try #require(WallpaperFile(painted(width, 40))) }
    func arrived(_ file: WallpaperFile) -> WallpaperNews { .picture(WallpaperNew(parcel: WallpaperParcel(fingerprint: file.fingerprint, size: file.data.count, bytes: WallpaperPieces.fill(file.data)))) }
    var files: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }

    @Test func aPictureIsKeptSealedAndOnlyAsWeMadeIt() throws {
        let file = try file(), ours = try #require(WallpaperFile(painted(20, 20)))
        let store = store { _ in ours }
        #expect(store.take(arrived(file), from: studio.id))
        #expect(store.picture(of: studio.id) == ours.data && store.fingerprint(of: studio.id) == file.fingerprint)
        #expect(files == [studio.id])
        let kept = try Data(contentsOf: folder.appending(path: studio.id))
        #expect(kept.range(of: ours.data.prefix(40)) == nil && kept.range(of: Data("picture".utf8)) == nil)
        #expect(self.store().picture(of: studio.id) == ours.data, "Also after a restart")
        #expect(try folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    }

    @Test func oneCannotStandInForAnotherAndADamagedOneIsAsGoodAsNone() throws {
        let store = store()
        store.take(arrived(try file()), from: studio.id)
        try FileManager.default.copyItem(at: folder.appending(path: studio.id), to: folder.appending(path: air.id))
        #expect(store.picture(of: air.id) == nil && store.picture(of: studio.id) != nil)
        try Data("nonsense".utf8).write(to: folder.appending(path: studio.id))
        #expect(store.picture(of: studio.id) == nil && store.fingerprint(of: studio.id) == nil)
        #expect(WallpaperStore(folder: folder, sealingKey: SymmetricKey(size: .bits256), hosts: hosts).picture(of: studio.id) == nil)
    }

    /// The app dies inside the system's decoder. What is on the disk at that moment is all the next start has.
    @Test func aPictureThatCrashedTheAppIsNeverTriedAgain() throws {
        let file = try file(), folder = folder, id = studio.id, afterwards = folder.deletingLastPathComponent().appending(path: "after the crash")
        let store = store { _ in try? FileManager.default.copyItem(at: folder, to: afterwards); return nil }
        store.take(arrived(try self.file(61)), from: id)
        try FileManager.default.removeItem(at: afterwards)
        store.take(arrived(file), from: id)
        let next = WallpaperStore(folder: afterwards, sealingKey: key, hosts: hosts)
        #expect(next.fingerprint(of: id) == file.fingerprint, "So the other computer says that it is the same, and sends nothing")
        #expect(next.picture(of: id) == nil)
        next.take(.same, from: id)
        #expect(next.picture(of: id) == nil)
    }

    @Test func aBadPictureIsRememberedAndTakesTheOldOneAway() throws {
        let store = store()
        store.take(arrived(try file()), from: studio.id)
        for example in try WallpaperVectors.read().refused where !example.file.isEmpty {
            let fingerprint = WallpaperFile.fingerprint(example.file), bytes = WallpaperPieces.fill(example.file)
            store.take(.picture(WallpaperNew(parcel: WallpaperParcel(fingerprint: fingerprint, size: example.file.count, bytes: bytes))), from: studio.id)
            #expect(store.picture(of: studio.id) == nil && store.fingerprint(of: studio.id) == fingerprint, "\(example.name)")
        }
        #expect(store.take(arrived(try file()), from: studio.id) && store.picture(of: studio.id) != nil, "A good one comes back")
    }

    @Test func itIsDeletedWhenItHasToBe() throws {
        let store = store()
        func fill() throws { for peer in [studio, air] { store.take(arrived(try file()), from: peer.id) } }
        for news in [WallpaperNews.nothing, .unknownHere] {
            try fill()
            #expect(store.take(news, from: studio.id))
            #expect(store.picture(of: studio.id) == nil && store.fingerprint(of: studio.id) == nil && store.picture(of: air.id) != nil)
        }
        try fill()
        #expect(!store.take(.notOffered, from: studio.id) && !store.take(.same, from: studio.id) && store.picture(of: studio.id) != nil)
        store.remove(studio.id)
        #expect(files == [air.id])
        try fill()
        try hosts.remove(key: studio.key)
        store.removeUnlisted()
        #expect(files == [air.id])
        store.take(arrived(try file()), from: studio.id)
        #expect(files == [air.id], "Nothing for a computer that isn't on the list")
        store.removeAll()
        #expect(files.isEmpty)
    }

    @Test func aStartDeletesWhatIsNotOnTheList() throws {
        store().take(arrived(try file()), from: studio.id)
        try hosts.remove(key: studio.key)
        _ = store()
        #expect(files.isEmpty)
    }

    /// Removed, or turned off, while the picture is being decoded.
    @Test func aPictureThatComesTooLateIsNotKept() throws {
        let hosts = hosts, studio = studio, folder = folder
        let removed = store { try? hosts.remove(key: studio.key); return $0.remade() }
        #expect(!removed.take(arrived(try file()), from: studio.id))
        #expect(removed.picture(of: studio.id) == nil)
        let id = air.id, off = store { try? FileManager.default.removeItem(at: folder.appending(path: id)); return $0.remade() }
        #expect(!off.take(arrived(try file()), from: id))
        #expect(off.picture(of: id) == nil)
    }

    @Test func whenToAskAgain() throws {
        let store = store(), start = Date(timeIntervalSince1970: 1_800_000_000), all = [studio.id, air.id]
        func after(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }
        #expect(store.next(of: ["nobody"] + all, now: start) == studio.id && store.next(of: [], now: start) == nil)
        store.isAsking(studio.id, now: start)
        #expect(store.next(of: all, now: start) == air.id, "One after the other")
        store.isAsking(air.id, now: start)
        store.take(arrived(try file()), from: air.id, now: start)
        #expect(store.next(of: all, now: after(899)) == nil)
        #expect(store.next(of: all, now: after(900)) == studio.id, "No picture yet")
        #expect(store.next(of: [air.id], now: after(86_399)) == nil)
        #expect(store.next(of: [air.id], now: after(86_400)) == air.id)
        // It couldn't be reached: soon again, not only tomorrow.
        store.isAsking(air.id, now: after(86_400))
        #expect(store.next(of: [air.id], now: after(86_401)) == nil && store.next(of: [air.id], now: after(87_300)) == air.id)
        store.take(.same, from: air.id, now: after(87_300))
        #expect(store.next(of: [air.id], now: after(90_000)) == nil)
        #expect(store.next(of: [air.id], now: after(-90_000)) == air.id, "The clock was wrong")
    }
}
