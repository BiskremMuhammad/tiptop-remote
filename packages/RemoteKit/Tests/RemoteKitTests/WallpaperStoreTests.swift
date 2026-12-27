import CryptoKit
import Foundation
import Testing
@testable import RemoteKit

@Suite struct WallpaperStoreTests {
    let folder = keyFolder().appending(path: "Wallpapers"), key = SymmetricKey(size: .bits256)
    let hosts: PeerStore, studio: Peer, air: Peer, settings: WallpaperSettings

    init() throws {
        hosts = try temporaryStore()
        studio = try hosts.trust(key: SoftwareKey().publicKey, name: "Studio")
        air = try hosts.trust(key: SoftwareKey().publicKey, name: "Air")
        settings = temporarySettings()
    }
    func store(_ remake: @escaping @Sendable (WallpaperFile) -> WallpaperFile? = { $0.remade() }) -> WallpaperStore { WallpaperStore(folder: folder, sealingKey: key, hosts: hosts, settings: settings, remake: remake) }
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
        #expect(WallpaperStore(folder: folder, sealingKey: SymmetricKey(size: .bits256), hosts: hosts, settings: settings).picture(of: studio.id) == nil)
    }

    /// The app dies inside the system's decoder. What is on the disk at that moment is all the next start has.
    @Test func aPictureThatCrashedTheAppIsNeverTriedAgain() throws {
        let file = try file(), folder = folder, id = studio.id, afterwards = folder.deletingLastPathComponent().appending(path: "after the crash")
        let store = store { _ in try? FileManager.default.copyItem(at: folder, to: afterwards); return nil }
        store.take(arrived(try self.file(61)), from: id)
        try FileManager.default.removeItem(at: afterwards)
        store.take(arrived(file), from: id)
        let next = WallpaperStore(folder: afterwards, sealingKey: key, hosts: hosts, settings: settings)
        #expect(next.fingerprint(of: id) == file.fingerprint, "So the other computer says that it is the same, and sends nothing")
        #expect(next.picture(of: id) == nil)
        #expect(!next.take(.same(hasLightBar: false), from: id))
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

    @Test func aStartSignIsKeptWithThePictureOrBothAreRefused() throws {
        let store = store(), examples = try WallpaperVectors.read()
        func come(_ file: Data, _ sign: Int) {
            store.take(.picture(WallpaperNew(parcel: WallpaperParcel(fingerprint: WallpaperFile.fingerprint(file), size: file.count, sign: sign, hasLightBar: false, bytes: WallpaperPieces.fill(file)))), from: studio.id)
        }
        for example in examples.goodSigns {
            come(example.file, example.sign)
            let kept = try #require(store.wallpaper(of: studio.id), "\(example.name)")
            #expect(!kept.hasLightBar && kept.sign.flatMap { WallpaperFile.size(of: $0) }?.width == 96, "\(example.name)")
        }
        for example in examples.refusedSigns { come(example.file, example.sign); #expect(store.wallpaper(of: studio.id) == nil, "\(example.name)") }
        store.take(arrived(try file()), from: studio.id)
        #expect(store.wallpaper(of: studio.id)?.sign == nil && store.wallpaper(of: studio.id)?.hasLightBar == true)
    }

    @Test func theBarChangesWithoutANewPicture() throws {
        let made = Counter(), store = store { made.increment(); return $0 }, id = studio.id
        #expect(!store.take(.same(hasLightBar: false), from: id) && store.wallpaper(of: id) == nil, "Nothing to paint a bar under yet")
        store.take(arrived(try file()), from: id)
        let first = try #require(store.wallpaper(of: id))
        #expect(first.hasLightBar && !store.take(.same(hasLightBar: true), from: id), "Nothing changed")
        #expect(store.take(.same(hasLightBar: false), from: id))
        for store in [store, self.store()] { #expect(store.wallpaper(of: id)?.hasLightBar == false && store.picture(of: id) == first.picture) }
        #expect(!store.take(.same(hasLightBar: false), from: id))
        #expect(store.take(.same(hasLightBar: true), from: id) && store.wallpaper(of: id) == first && made.value == 1)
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
        #expect(!store.take(.notOffered, from: studio.id) && !store.take(.same(hasLightBar: true), from: studio.id) && store.picture(of: studio.id) != nil)
        store.remove(studio.id)
        #expect(files == [air.id])
        try fill()
        try hosts.remove(key: studio.key)
        store.removeUnwanted()
        #expect(files == [air.id])
        store.take(arrived(try file()), from: studio.id)
        #expect(files == [air.id], "Nothing for a computer that isn't on the list")
        store.removeAll()
        #expect(files.isEmpty)
    }

    @Test func turnedOffNothingIsKeptShownOrAskedFor() throws {
        let store = store()
        for everything in [true, false] {
            for peer in [studio, air] { store.take(arrived(try file()), from: peer.id) }
            if everything { settings.set(false) } else { settings.set(false, for: studio.id) }
            #expect(store.wallpaper(of: studio.id) == nil, "Also before it is deleted")
            store.removeUnwanted()
            #expect(files == (everything ? [] : [air.id]))
            let isKept = store.take(arrived(try file()), from: studio.id)
            #expect(!isKept && store.next(of: [studio.id]) == nil)
            #expect(files == (everything ? [] : [air.id]))
            if everything { settings.set(true) } else { settings.set(true, for: studio.id) }
            #expect(store.next(of: [studio.id]) == studio.id, "Turned on again, it asks at once")
        }
    }

    @Test func aStartDeletesWhatIsNotOnTheList() throws {
        store().take(arrived(try file()), from: studio.id)
        try hosts.remove(key: studio.key)
        _ = store()
        #expect(files.isEmpty)
    }

    /// Removed, or turned off, while the picture is being decoded.
    @Test func aPictureThatComesTooLateIsNotKept() throws {
        final class Later: @unchecked Sendable { var store: WallpaperStore? }
        let hosts = hosts, studio = studio, later = Later()
        let removed = store { try? hosts.remove(key: studio.key); return $0.remade() }
        #expect(!removed.take(arrived(try file()), from: studio.id))
        #expect(removed.picture(of: studio.id) == nil)
        let id = air.id, off = store { later.store?.remove(id); return $0.remade() }
        later.store = off
        defer { later.store = nil }
        #expect(!off.take(arrived(try file()), from: id))
        #expect(off.picture(of: id) == nil)
    }

    /// The phone is locked, or the disk is full, exactly while the picture is being decoded.
    @Test func aGoodPictureThatCannotBeSavedIsNotRefused() throws {
        let folder = folder, file = try file()
        let store = store { [folder, id = studio.id] file in
            // Something is in the way: it can be neither read nor written, but deleted, as on a locked phone.
            try? FileManager.default.removeItem(at: folder.appending(path: id))
            try? FileManager.default.createDirectory(at: folder.appending(path: id + "/in the way"), withIntermediateDirectories: true)
            return file.remade()
        }
        store.isAsking(studio.id, now: start)
        #expect(!store.take(arrived(file), from: studio.id, now: start))
        #expect(store.fingerprint(of: studio.id) == nil && files.isEmpty)
        #expect(store.next(of: [studio.id], now: start.addingTimeInterval(899)) == nil, "But not all the time")
        #expect(store.next(of: [studio.id], now: start.addingTimeInterval(900)) == studio.id)
        #expect(self.store().take(arrived(file), from: studio.id))
    }

    /// Pictures that differ a little and all crash the app: one a day.
    @Test func afterARefusedPictureItWaitsADayAndNothingMakesItForget() throws {
        let store = store { _ in nil }, file = try file(), id = studio.id
        store.isAsking(id, now: start)
        store.take(arrived(file), from: id, now: start)
        #expect(store.next(of: [id], now: start.addingTimeInterval(86_399)) == nil)
        #expect(store.next(of: [id], now: start.addingTimeInterval(86_400)) == id)
        for news in [WallpaperNews.nothing, .unknownHere, .same(hasLightBar: false), .notOffered] {
            store.take(news, from: id, now: start)
            #expect(store.fingerprint(of: id) == file.fingerprint && store.picture(of: id) == nil)
            #expect(store.next(of: [id], now: start.addingTimeInterval(86_399)) == nil)
        }
    }

    @Test func whenToAskAgain() throws {
        let store = store(), all = [studio.id, air.id]
        #expect(store.next(of: ["nobody"] + all, now: start) == studio.id && store.next(of: [], now: start) == nil)
        store.isAsking(studio.id, now: start)
        #expect(store.next(of: all, now: start) == air.id, "One after the other")
        store.isAsking(air.id, now: start)
        store.take(arrived(try file()), from: air.id, now: start)
        // One that never answered: after 1 minute, then 5, then every 15. The other one has a picture.
        var last: TimeInterval = 0
        for pause: TimeInterval in [60, 300, 900, 900] {
            for store in [store, self.store()] {
                #expect(store.next(of: all, now: after(last + pause - 1)) == nil, "Also after a restart")
                #expect(store.next(of: all, now: after(last + pause)) == studio.id)
            }
            last += pause
            store.isAsking(studio.id, now: after(last))
        }
        // Moving a switch starts anew.
        settings.set(false, for: studio.id)
        store.removeUnwanted()
        settings.set(true, for: studio.id)
        #expect(store.next(of: all, now: after(last)) == studio.id)
        store.isAsking(studio.id, now: after(last))
        #expect(store.next(of: all, now: after(last + 59)) == nil && store.next(of: all, now: after(last + 60)) == studio.id)
        // There is none to show: that is an answer, so no more quick tries.
        store.take(.nothing, from: studio.id, now: after(last))
        for store in [store, self.store()] {
            #expect(store.next(of: all, now: after(last + 899)) == nil)
            #expect(store.next(of: all, now: after(last + 900)) == studio.id, "No picture yet")
        }
        // An older version: that is an answer too.
        store.isAsking(studio.id, now: after(900))
        store.take(.notOffered, from: studio.id, now: after(900))
        #expect(store.next(of: all, now: after(day - 1)) == nil && store.next(of: all, now: after(day)) == air.id)
        // It couldn't be reached: soon again, not only tomorrow.
        store.isAsking(air.id, now: after(day))
        #expect(store.next(of: [air.id], now: after(day + 899)) == nil && store.next(of: [air.id], now: after(day + 900)) == air.id)
        store.take(.same(hasLightBar: true), from: air.id, now: after(day + 900))
        #expect(store.next(of: [air.id], now: after(day + 1800)) == nil)
        #expect(store.next(of: [air.id], now: after(-2 * day)) == air.id, "The clock was wrong")
    }

    @Test func aNewerVersionIsNoticedWhenTheComputerIsOpened() throws {
        let store = store(), id = studio.id
        store.isAsking(id, now: start)
        store.take(.notOffered, from: id, now: start)
        store.opened(id, offersWallpaper: false)
        #expect(!isDue(store, day - 1), "Still the older one")
        store.opened(id, offersWallpaper: true)
        #expect(isDue(store, 1))
        // A refused picture still waits.
        let refusing = self.store { _ in nil }
        refusing.take(arrived(try file()), from: id, now: start)
        refusing.take(.notOffered, from: id, now: start)
        refusing.opened(id, offersWallpaper: true)
        #expect(!isDue(refusing, day - 1))
        // Nothing is written for a computer that nobody asked yet.
        store.opened(air.id, offersWallpaper: true)
        #expect(files == [id])
    }

    @Test func afterASessionItIsDueOnce() throws {
        let id = studio.id, good = arrived(try file())
        for news in [WallpaperNews.same(hasLightBar: true), good, .notOffered] {
            let store = store()
            store.isAsking(id, now: start)
            store.take(good, from: id, now: start)
            #expect(!isDue(store, day - 1))
            store.opened(id, offersWallpaper: true)
            // At once, also when it was asked a moment ago, and when the app ended meanwhile.
            for store in [store, self.store()] { #expect(isDue(store, 1)) }
            // It couldn't be reached: it stays due, and waits as always.
            store.isAsking(id, now: after(900))
            #expect(!isDue(store, 1799) && isDue(store, 1800))
            store.isAsking(id, now: after(1800))
            store.take(news, from: id, now: after(1800))
            #expect(!isDue(store, 1800 + day - 1), "Once is enough")
        }
        // It had none to show, and may have one now.
        let none = self.store()
        none.isAsking(id, now: start)
        none.take(.nothing, from: id, now: start)
        #expect(!isDue(none, 899))
        none.opened(id, offersWallpaper: true)
        #expect(isDue(none, 1))
        none.isAsking(id, now: after(1))
        none.take(.nothing, from: id, now: after(1))
        #expect(!isDue(none, 900) && isDue(none, 901))

        // It has an older version now, and says so.
        let store = store()
        store.take(.notOffered, from: id, now: start)
        store.opened(id, offersWallpaper: false)
        #expect(!isDue(store, day - 1))

        // One that was refused: no session makes it sooner, or a computer that was taken over could send the next one.
        let refusing = self.store { _ in nil }
        refusing.take(good, from: id, now: start)
        for offers in [true, false] {
            refusing.opened(id, offersWallpaper: offers)
            #expect(!isDue(refusing, day - 1) && isDue(refusing, day))
        }
        // Also when it was due before that one came.
        self.store().take(good, from: id, now: start)
        refusing.opened(id, offersWallpaper: true)
        refusing.take(good, from: id, now: start)
        #expect(!isDue(refusing, day - 1))
    }

    /// A visit that just ended refuses its picture at the same moment.
    @Test func aPictureRefusedWhileTheComputerIsOpenedWaitsADay() throws {
        final class Later: @unchecked Sendable { var store: WallpaperStore? }
        let id = studio.id, later = Later(), good = arrived(try file())
        store().take(good, from: id, now: start)
        let store = store { _ in later.store?.opened(id, offersWallpaper: true); return nil }
        later.store = store
        defer { later.store = nil }
        store.take(good, from: id, now: start)
        #expect(store.picture(of: id) == nil && !isDue(store, day - 1) && isDue(store, day))
    }

    /// Notes of the version before know nothing of tries, older versions and sessions.
    @Test func olderNotesAreStillRead() throws {
        struct Older: Encodable { let asked: Date, answered: Date, fingerprint: Data }
        let id = studio.id, note = try JSONEncoder().encode(Older(asked: start, answered: start, fingerprint: Data(count: 32)))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try ChaChaPoly.seal(note, using: key, authenticating: Data("tiptop wallpaper store v1|\(id)".utf8)).combined.write(to: folder.appending(path: id))
        let store = store()
        #expect(store.fingerprint(of: id) == Data(count: 32) && !isDue(store, day - 1) && isDue(store, day))
    }

    let start = Date(timeIntervalSince1970: 1_800_000_000), day: TimeInterval = 86_400
    func after(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }
    func isDue(_ store: WallpaperStore, _ seconds: TimeInterval) -> Bool { store.next(of: [studio.id], now: after(seconds)) != nil }
}

/// Never the settings of the program that runs the tests.
func temporarySettings() -> WallpaperSettings {
    let name = "tiptop-tests-\(UUID().uuidString)"
    return WallpaperSettings(Volatile(suiteName: name)!)
}

/// Keeps everything in memory, so that no files stay behind.
final class Volatile: UserDefaults, @unchecked Sendable {
    /// Whether saving works, and whether somebody else decides, so that nothing set here counts.
    var saves = true, isManaged = false
    private let lock = NSLock()
    private var values: [String: Any] = [:]
    override func object(forKey name: String) -> Any? { lock.withLock { values[name] } }
    override func set(_ value: Any?, forKey name: String) { lock.withLock { if !isManaged { values[name] = value } } }
    override func set(_ value: Bool, forKey name: String) { lock.withLock { if !isManaged { values[name] = value } } }
    override func synchronize() -> Bool { saves }
    override func removeObject(forKey name: String) { lock.withLock { values[name] = nil } }
}
