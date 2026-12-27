import CryptoKit
import Foundation

/// The wallpapers of the computers on the list, on this device only. Sealed, each for its own computer. One that can't be read is as good as none.
///
/// Slow with a new picture, so not on the main thread.
public final class WallpaperStore: @unchecked Sendable {
    private struct Record: Codable {
        /// The last visit, and the last one that got an answer.
        var asked: Date?, answered: Date?
        /// Visits before the first answer. Written down before each one, or an app that crashes on the way would start anew.
        var tries: Int?
        /// Of the last picture that came. Without a `picture` next to it, it was refused, or the app crashed while it tried it.
        var fingerprint: Data?
        /// That computer has an older version, which knows nothing of wallpapers.
        var isOlder: Bool?
        /// It was open here since the last answer, so it may show another one now.
        var isDue: Bool?
        /// Made by us from the pixels. What arrived is never kept.
        var picture: Data?
        /// Of a Windows PC.
        var sign: Data?
        /// Only next to a picture, and only when it isn't light.
        var lightBar: Bool?

        mutating func answer(_ now: Date, isOlder: Bool = false) { (answered, self.isOlder, isDue) = (now, isOlder, false) }

        /// From one visit to the next while there is no picture.
        var pause: TimeInterval {
            guard let tries, WallpaperStore.first.indices.contains(tries - 1), answered == nil, fingerprint == nil else { return WallpaperStore.soon }
            return WallpaperStore.first[tries - 1]
        }
    }

    /// Plain JPEGs. `sign` is for the drawn bar of a computer that is drawn as a Windows PC, and for nothing else.
    /// `hasLightBar`: also when that PC didn't say.
    public struct Kept: Equatable, Sendable { public let picture: Data; public let sign: Data?; public let hasLightBar: Bool }

    /// How soon to ask again: while there is no picture, and when one came. Also when that one was refused, or a computer that was taken over
    /// could crash the app again and again with pictures that differ a little.
    static let soon: TimeInterval = 15 * 60, daily: TimeInterval = 24 * 60 * 60
    /// Sooner at first with a computer that never answered: it may only just have started.
    static let first: [TimeInterval] = [60, 5 * 60]

    private let folder: URL, sealingKey: SymmetricKey, hosts: PeerStore
    let settings: WallpaperSettings
    private let lock = NSLock()
    /// The last visits since the app started and the pauses after them, also when they couldn't be written down.
    private var asked: [String: (at: Date, pause: TimeInterval)] = [:]
    /// Fingerprints of the pictures that are being looked at right now. Deleting ends that too.
    private var trying: [String: Data] = [:]
    /// Steps 4 and 5. Tests put a crash in its place.
    private let remake: @Sendable (WallpaperFile) -> WallpaperFile?

    /// `folder` is for this alone. Forgets computers that aren't on the list any more, or whose wallpaper the person turned off.
    public convenience init(folder: URL, sealingKey: SymmetricKey, hosts: PeerStore, settings: WallpaperSettings = .init()) {
        self.init(folder: folder, sealingKey: sealingKey, hosts: hosts, settings: settings) { $0.remade() }
    }

    init(folder: URL, sealingKey: SymmetricKey, hosts: PeerStore, settings: WallpaperSettings, remake: @escaping @Sendable (WallpaperFile) -> WallpaperFile?) {
        self.folder = folder; self.sealingKey = sealingKey; self.hosts = hosts; self.settings = settings; self.remake = remake
        removeUnwanted()
    }

    public func wallpaper(of id: String) -> Kept? {
        lock.withLock { read(id).flatMap { record in record.picture.map { Kept(picture: $0, sign: record.sign, hasLightBar: record.lightBar != false) } } }
    }
    func picture(of id: String) -> Data? { wallpaper(of: id)?.picture }
    /// What to send along as `have`.
    public func fingerprint(of id: String) -> Data? { lock.withLock { read(id)?.fingerprint } }

    // MARK: Asking

    /// The computer to visit now, if any, out of those that can be reached. One after the other.
    public func next(of reachable: [String], now: Date = .now) -> String? {
        lock.withLock {
            reachable.first { id in
                guard isWanted(id) else { return false }
                let record = read(id) ?? Record()
                /// A time in the future means that the clock was wrong.
                func isOver(_ time: Date?, _ pause: TimeInterval) -> Bool { time.map { $0 > now || now.timeIntervalSince($0) >= pause } ?? true }
                return isOver(asked[id]?.at, asked[id]?.pause ?? Self.soon) && isOver(record.asked, record.pause)
                    && (record.fingerprint == nil && record.isOlder != true || record.isDue == true || isOver(record.answered, Self.daily))
            }
        }
    }

    /// Before each visit, so that a computer that can't be reached isn't tried all the time.
    public func isAsking(_ id: String, now: Date = .now) {
        lock.withLock {
            var pause = Self.soon
            let isNoted = change(id) { $0.asked = now; $0.tries = ($0.tries ?? 0) + 1; pause = $0.pause }
            // Tries that can't be counted don't come sooner.
            if isWanted(id) { asked[id] = (at: now, pause: isNoted ? pause : Self.soon) }
        }
    }

    /// This device just opened that computer, so it is due again. That waits until nothing is open any more, and is written down already
    /// now, in case the app ends before. `offers`: whether it said that it has a wallpaper to ask for.
    func opened(_ id: String, offersWallpaper offers: Bool) {
        // Under one lock, because a visit that just ended may still be refusing a picture.
        lock.withLock {
            guard let record = read(id) else { return }
            let isOlder = record.isOlder == true && !offers
            // One that was refused has to wait a day.
            let isRefused = record.picture == nil && record.fingerprint != nil
            let isDue = record.isDue == true || !isRefused && !isOlder
            // A person opened it, and it may have got its picture just then. So the visit after that doesn't wait, once: the next one does again.
            let isSoon = isDue && !isRefused
            guard isSoon || isOlder != (record.isOlder == true) || isDue != (record.isDue == true) else { return }
            let isNoted = change(id) {
                ($0.isOlder, $0.isDue) = (isOlder, isDue)
                if isSoon { $0.asked = nil }
            }
            if isNoted, isSoon { asked[id] = nil }
        }
    }

    /// What the visit brought. Returns whether the picture changed.
    @discardableResult public func take(_ news: WallpaperNews, from id: String, now: Date = .now) -> Bool {
        lock.withLock { asked[id]?.pause = Self.soon; return }
        switch news {
        case .notOffered: lock.withLock { _ = change(id) { $0.answer(now, isOlder: true) } }; return false
        case .same(let hasLightBar):
            return lock.withLock {
                var isOther = false
                // The picture stays as it is. Next to one that was refused there is no bar either.
                let isSaved = change(id) {
                    $0.answer(now)
                    isOther = $0.picture != nil && ($0.lightBar != false) != hasLightBar
                    if isOther { $0.lightBar = hasLightBar ? nil : false }
                }
                return isSaved && isOther
            }
        case .nothing, .unknownHere:
            return lock.withLock {
                let had = read(id)?.picture != nil
                let isNoted = change(id) {
                    $0.answer(now)
                    // One that was refused stays refused.
                    if had { $0.fingerprint = nil }
                    ($0.picture, $0.sign, $0.lightBar) = (nil, nil, nil)
                }
                // It couldn't be written down. The picture goes all the same.
                if !isNoted, had { try? FileManager.default.removeItem(at: file(id)) }
                return had
            }
        case .picture(let new):
            let fingerprint = new.parcel.fingerprint
            // Written down before anything looks at it. If the app crashes on the way, this is what stays: known, and without a picture.
            let had: Bool? = lock.withLock {
                let had = read(id)?.picture != nil
                let isNoted = change(id) {
                    $0.answer(now)
                    ($0.fingerprint, $0.picture, $0.sign, $0.lightBar) = (fingerprint, nil, nil, nil)
                }
                guard isNoted else { return nil }
                trying[id] = fingerprint
                return had
            }
            guard let had else { return false }
            guard let ours = remade(new.parcel) else { lock.withLock { trying[id] = nil }; return had }
            return keep(ours, fingerprint, for: id, now) || had
        }
    }

    /// One bad picture takes the other one along.
    private func remade(_ parcel: WallpaperParcel) -> Kept? {
        guard let file = parcel.opened(), let picture = remake(file.wallpaper) else { return nil }
        var sign: Data?
        if let theirs = file.sign {
            guard let ours = remake(theirs) else { return nil }
            sign = ours.data
        }
        return Kept(picture: picture.data, sign: sign, hasLightBar: parcel.hasLightBar)
    }

    private func keep(_ ours: Kept, _ fingerprint: Data, for id: String, _ now: Date) -> Bool {
        lock.withLock {
            // The computer may have been removed or turned off meanwhile.
            guard isWanted(id), trying[id] == fingerprint else { return false }
            trying[id] = nil
            // Normally the note from just before.
            var record = read(id) ?? Record(asked: asked[id]?.at, answered: now)
            (record.fingerprint, record.picture, record.sign, record.lightBar) = (fingerprint, ours.picture, ours.sign, ours.hasLightBar ? nil : false)
            do { try write(record, id); return true } catch {
                // The phone was just locked, or the disk is full. The note would say that the picture was refused, and it is a good one.
                try? FileManager.default.removeItem(at: file(id))
                return false
            }
        }
    }

    // MARK: Deleting

    public func remove(_ id: String) { lock.withLock { delete(id) } }

    /// When this device was removed from the account or signed out.
    public func removeAll() { lock.withLock { asked = [:]; trying = [:]; try? FileManager.default.removeItem(at: folder) } }

    /// Whenever the list of computers or the settings change. Change those first: then nothing can come back in between.
    public func removeUnwanted() {
        lock.withLock {
            let listed = Set(hosts.all.map(\.id).filter(settings.isWanted))
            asked = asked.filter { listed.contains($0.key) }
            trying = trying.filter { listed.contains($0.key) }
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where !listed.contains(name) { delete(name) }
        }
    }

    // MARK: Files

    /// Ids are ours, made from the computer's key.
    private func isWanted(_ id: String) -> Bool { settings.isWanted(id) && hosts.all.contains { $0.id == id } }
    private func file(_ id: String) -> URL { folder.appending(path: id) }
    private func delete(_ id: String) { asked[id] = nil; trying[id] = nil; try? FileManager.default.removeItem(at: file(id)) }
    private static func bound(_ id: String) -> Data { Data("tiptop wallpaper store v1|\(id)".utf8) }

    private func read(_ id: String) -> Record? {
        guard isWanted(id), let sealed = try? Data(contentsOf: file(id)), let box = try? ChaChaPoly.SealedBox(combined: sealed),
              let plain = try? ChaChaPoly.open(box, using: sealingKey, authenticating: Self.bound(id)) else { return nil }
        return try? plain.decoded(as: Record.self)
    }

    /// Only with the lock. Nothing is written for a computer that isn't on the list, or is turned off. False when nothing was saved.
    @discardableResult private func change(_ id: String, _ change: (inout Record) -> Void) -> Bool {
        guard isWanted(id) else { return false }
        var record = read(id) ?? Record()
        change(&record)
        do { try write(record, id); return true } catch { return false }
    }

    private func write(_ record: Record, _ id: String) throws {
        try makeFolder()
        let sealed = try ChaChaPoly.seal(JSONEncoder().encode(record), using: sealingKey, authenticating: Self.bound(id)).combined
        try sealed.writePrivately(to: file(id), whileUnlocked: true)
    }

    private func makeFolder() throws {
        guard !FileManager.default.fileExists(atPath: folder.path) else { return }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var folder = folder, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
    }
}
