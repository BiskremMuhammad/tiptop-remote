import Foundation

/// Files were copied on the host. `count` 0: no longer.
struct FilesCopied: Codable { var id: UInt32; var count: Int; var name: String }
struct FileRequest: Codable { var id: UInt32 }
struct FileOffer: Codable {
    /// No `size`: a folder.
    struct Item: Codable { var path: [String]; var size: UInt64? }
    var id: UInt32
    var items: [Item]
    /// Another part follows, after a fileAck with 0. A long list in one message would hold up the keyboard.
    var more: Bool?
    /// Links and special files that stay behind. In the last part.
    var leftOut: Int?
}
struct FileAck: Codable { var id: UInt32; var bytes: UInt64 }
struct FileStop: Codable { var id: UInt32; var reason: String }

public enum FileError: LocalizedError, Equatable, Sendable {
    case cancelled, noSpace, failed, changed, tooMany, isApp, needsUpdate, stalled, disconnected

    public var errorDescription: String? {
        switch self {
        case .cancelled: "Stopped."
        case .noSpace: "There isn't enough free space."
        case .failed: "Something went wrong. Nothing was saved."
        case .changed: "A file changed while it was on its way. Nothing was saved. Try again."
        case .stalled: "The other computer stopped answering. Nothing was saved."
        case .tooMany: "That's more than 10,000 files. Send fewer at a time."
        case .isApp: "Apps can't be sent as they are. Compress it first, then send the zip file."
        case .needsUpdate: "Update Tiptop on the other computer to send files."
        case .disconnected: "The connection ended first. Nothing was saved."
        }
    }

    /// What the other side is told.
    fileprivate var reason: String {
        switch self { case .cancelled: "cancelled"; case .noSpace: "noSpace"; case .changed: "changed"; case .tooMany: "tooMany"; case .isApp: "isApp"; default: "failed" }
    }
    fileprivate init(reason: String) {
        self = switch reason { case "cancelled": .cancelled; case "noSpace": .noSpace; case "changed": .changed; case "tooMany": .tooMany; case "isApp": .isApp; default: .failed }
    }
}

/// What the person sees about one transfer.
public struct FileProgress: Equatable, Sendable, Identifiable {
    public enum State: Equatable, Sendable {
        case moving
        /// Where the files are now. Empty when they were sent.
        case done([URL])
        case stopped(FileError)
    }
    public let id: UInt32
    public let isSending: Bool
    /// The first file or folder, and how many were picked.
    public let name: String, count: Int
    public var bytes: UInt64 = 0
    public let total: UInt64
    /// Links inside that weren't sent.
    public var leftOut = 0
    public var state = State.moving
}

/// Files both ways over an open session. See "Files" in PROTOCOL.md.
///
/// All work happens on its own queue, so a slow disk never holds up the picture or the keyboard.
public final class FileTransfers: @unchecked Sendable {
    private let channel: SecureChannel
    private let inbox: URL
    private let onChange: @Sendable (FileProgress) -> Void
    private let onCopied: @Sendable (_ id: UInt32, _ count: Int, _ name: String) -> Void
    private let freeSpace: @Sendable (URL) -> UInt64
    private let answerTime: DispatchTimeInterval, stallTime: Duration
    private let queue = DispatchQueue(label: "tiptop.files", qos: .utility)

    static let piece = 64 * 1024, largestWindow = 4 << 20, mostWaiting = 8 << 20
    static let mostItems = 10_000
    /// All names of an offer together, in bytes.
    static let mostNames = 8 << 20
    /// An offer is cut into parts of about this size.
    static let part = 64 * 1024
    private static let largestPart = 128 * 1024, largestNote = 4096

    // Only touched on `queue`.
    private var nextID: UInt32
    private var waiting: [(urls: [URL], whenOver: @Sendable () -> Void)] = []
    private var outgoing: Outgoing?
    private var incoming: Incoming?
    private var copied: (id: UInt32, urls: [URL])?
    private var offered: FilesCopied?
    private var asked: FilesCopied?
    private var isOver = false
    private var lastReport = ContinuousClock.now

    private let lock = NSLock()
    /// Received but not yet dealt with.
    private var waitingBytes = 0
    /// Nothing new begins.
    private var isHeld = false
    /// An offer whose other parts are still to come.
    private var listing: Listing?

    /// `inbox`: where received files go. `onCopied`: files on the host that can be fetched; 0 when there are none any more.
    public convenience init(channel: SecureChannel, isHost: Bool, inbox: URL,
                            onCopied: @escaping @Sendable (UInt32, Int, String) -> Void = { _, _, _ in }, onChange: @escaping @Sendable (FileProgress) -> Void) {
        self.init(channel: channel, isHost: isHost, inbox: inbox, answerTime: .seconds(10), freeSpace: Self.freeSpace, onCopied: onCopied, onChange: onChange)
    }

    init(channel: SecureChannel, isHost: Bool, inbox: URL, answerTime: DispatchTimeInterval, stallTime: Duration = .seconds(60), freeSpace: @escaping @Sendable (URL) -> UInt64,
         onCopied: @escaping @Sendable (UInt32, Int, String) -> Void, onChange: @escaping @Sendable (FileProgress) -> Void) {
        self.channel = channel; self.inbox = inbox; self.answerTime = answerTime; self.stallTime = stallTime; self.freeSpace = freeSpace
        self.onCopied = onCopied; self.onChange = onChange
        nextID = isHost ? 2 : 1
    }

    // MARK: What the person does

    /// Sends files and folders to the other computer. More than one call at a time wait for each other.
    /// `whenOver`: these files aren't needed any more, however it went.
    public func send(_ urls: [URL], whenOver: @escaping @Sendable () -> Void = {}) {
        guard !urls.isEmpty else { return }
        queue.async { [self] in
            guard !isOver else { whenOver(); return }
            waiting.append((urls, whenOver))
            sendNext()
        }
    }

    /// Host: these files were just copied here. An empty list takes that back. Nothing is sent before the viewer asks.
    public func copied(_ urls: [URL]) {
        queue.async { [self] in
            // What the other side is told must match what it gets.
            let urls = urls.filter { [S_IFREG, S_IFDIR].contains((try? Stamp($0))?.kind) }
            guard !isOver, !(urls.isEmpty && copied == nil) else { return }
            let id = newID()
            copied = urls.isEmpty ? nil : (id, urls)
            try? channel.send(.filesCopied, json: FilesCopied(id: id, count: urls.count, name: urls.first?.lastPathComponent ?? ""))
        }
    }

    /// Viewer: fetches what `onCopied` told about. Nothing if something else was copied meanwhile: the person agreed to what they saw.
    public func fetch(_ id: UInt32) {
        queue.async { [self] in
            guard !isOver, mayBegin, let offered, offered.id == id, asked == nil, incoming == nil else { return }
            asked = offered
            try? channel.send(.fileRequest, json: FileRequest(id: offered.id))
        }
    }

    public func cancel(_ id: UInt32) {
        queue.async { [self] in
            if outgoing?.progress.id == id { stopSending(.cancelled, tell: true) }
            if incoming?.progress.id == id { stopReceiving(.cancelled, tell: true) }
        }
    }

    /// While the app of a phone is locked: what is on its way goes on, and everything else waits.
    public func hold(_ isHeld: Bool) {
        lock.withLock { self.isHeld = isHeld }
        if !isHeld { queue.async { [self] in sendNext() } }
    }
    private var mayBegin: Bool { lock.withLock { !isHeld } }

    /// The session is over. What was only half received is deleted.
    public func close() {
        queue.async { [self] in
            isOver = true
            waiting.forEach { $0.whenOver() }
            waiting = []; copied = nil; asked = nil
            stopSending(.disconnected, tell: false)
            stopReceiving(.disconnected, tell: false)
        }
    }

    // MARK: Messages

    /// Returns false if the message isn't about files. Throws, like every other bad message, when the connection should be closed.
    /// One message at a time.
    public func receive(_ type: MessageType, _ payload: Data) throws -> Bool {
        switch type {
        case .filesCopied, .fileRequest, .fileAck, .fileStop: guard payload.count <= Self.largestNote else { throw ChannelError.malformed }
        case .fileOffer: guard payload.count <= Self.largestPart else { throw ChannelError.malformed }
        case .fileData: guard payload.count > 4, payload.count <= 4 + Self.piece else { throw ChannelError.malformed }
        default: return false
        }
        switch type {
        case .filesCopied:
            var message = try payload.decoded(as: FilesCopied.self)
            guard message.count >= 0, message.name.utf8.count <= 1024 else { throw ChannelError.malformed }
            message.name = Self.safe(message.name)
            try later(payload) { [self, message] in
                offered = message.count > 0 ? message : nil
                onCopied(message.id, message.count, message.name)
            }
        case .fileRequest:
            let id = try payload.decoded(as: FileRequest.self).id
            try later(payload) { [self] in
                guard !isOver, let copied, copied.id == id, outgoing == nil else { try? channel.send(.fileStop, json: FileStop(id: id, reason: "failed")); return }
                // Once: a second request gets a new id, because an id is never used twice.
                self.copied = nil
                start(copied.urls, id: id)
                self.copied(copied.urls)
            }
        case .fileOffer:
            let offer = try payload.decoded(as: FileOffer.self)
            let whole = try lock.withLock { () -> Listing? in
                var list = listing ?? Listing(id: offer.id)
                listing = nil
                try list.add(offer)
                if offer.more == true { listing = list; return nil }
                return list
            }
            try later(payload) { [self] in
                // The viewer's own files are odd, the host's even. The host may only offer what was asked for.
                guard !isOver else { return }
                guard offer.id % 2 != nextID % 2, incoming == nil, nextID % 2 == 0 || offer.id == asked?.id else { channel.close(); return }
                if let whole { accept(whole) } else { try? channel.send(.fileAck, json: FileAck(id: offer.id, bytes: 0)) }
            }
        case .fileAck:
            let ack = try payload.decoded(as: FileAck.self)
            try later(payload) { [self] in confirmed(ack) }
        case .fileData:
            try later(payload) { [self] in store(id: payload.prefix(4).reduce(0) { $0 << 8 | UInt32($1) }, payload.dropFirst(4)) }
        default:
            let stop = try payload.decoded(as: FileStop.self), why = FileError(reason: stop.reason)
            lock.withLock { if listing?.id == stop.id { listing = nil } }
            try later(payload) { [self] in
                if outgoing?.progress.id == stop.id { stopSending(why, tell: false) }
                if incoming?.progress.id == stop.id { stopReceiving(why, tell: false) }
                if let asked, asked.id == stop.id {
                    self.asked = nil
                    onChange(FileProgress(id: asked.id, isSending: false, name: asked.name, count: asked.count, total: 0, state: .stopped(why)))
                }
            }
        }
        return true
    }

    /// Does it on the queue. While the disk is slow, only so much may wait.
    private func later(_ payload: Data, _ work: @escaping @Sendable () -> Void) throws {
        let size = payload.count + 256
        let waits = lock.withLock { waitingBytes += size; return waitingBytes }
        guard waits <= Self.mostWaiting else { throw ChannelError.malformed }
        queue.async { [self] in
            lock.withLock { waitingBytes -= size }
            work()
        }
    }

    /// Dozens of updates a second are plenty.
    private func moved(_ progress: FileProgress) {
        guard ContinuousClock.now - lastReport > .milliseconds(50) else { return }
        lastReport = .now
        onChange(progress)
    }

    private func newID() -> UInt32 { defer { nextID += 2 }; return nextID }

    // MARK: Sending

    /// Which file this is and when it was last written. A copy is only good if that stays the same from the first byte to the last.
    struct Stamp: Equatable {
        let device: dev_t, number: ino_t, kind: mode_t, size: Int64, seconds: Int, nanoseconds: Int
        init(_ url: URL) throws {
            var info = stat()
            guard lstat(url.path, &info) == 0 else { throw FileError.failed }
            self.init(info)
        }
        init(_ handle: FileHandle) throws {
            var info = stat()
            guard fstat(handle.fileDescriptor, &info) == 0 else { throw FileError.failed }
            self.init(info)
        }
        private init(_ info: stat) {
            device = info.st_dev; number = info.st_ino; kind = info.st_mode & S_IFMT; size = info.st_size
            seconds = info.st_mtimespec.tv_sec; nanoseconds = info.st_mtimespec.tv_nsec
        }
    }
    struct Source {
        let url: URL, stamp: Stamp
        var size: UInt64 { UInt64(max(0, stamp.size)) }

        /// Not through a link, and only if it is still the file that was offered.
        func open() throws -> FileHandle {
            let file = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard file >= 0 else { throw errno == ELOOP || errno == ENOENT ? FileError.changed : .failed }
            let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
            guard try Stamp(handle) == stamp else { throw FileError.changed }
            return handle
        }
    }

    /// Only touched on `queue`.
    private final class Outgoing: @unchecked Sendable {
        var progress: FileProgress
        let whenOver: @Sendable () -> Void
        /// The rest of the offer, last part first.
        var parts: [FileOffer]
        /// Still to be read, last one first.
        var files: [Source]
        var now: (source: Source, handle: FileHandle)?
        var left: UInt64 = 0
        /// When something last came back, or was read from a slow disk.
        var moved = ContinuousClock.now
        var sent: UInt64 = 0
        var isAnswered = false
        var pace = Pace()
        init(progress: FileProgress, parts: [FileOffer], files: [Source], whenOver: @escaping @Sendable () -> Void) {
            self.progress = progress; self.parts = parts.reversed(); self.files = files.reversed(); self.whenOver = whenOver
        }
    }

    /// How much may be on its way. Grows while confirmations come back quickly, and shrinks as soon as they start to queue up behind
    /// each other, long before anybody notices it in the picture.
    struct Pace {
        private(set) var window = 256 * 1024
        private var flights: [(end: UInt64, at: ContinuousClock.Instant)] = []
        private var best = Duration.seconds(10)
        private var slowUntil: UInt64 = 0

        mutating func left(_ end: UInt64, at now: ContinuousClock.Instant) { flights.append((end, now)) }

        mutating func confirmed(_ bytes: UInt64, at now: ContinuousClock.Instant) {
            guard let last = flights.lastIndex(where: { $0.end <= bytes }) else { return }
            let took = now - flights[last].at
            let newest = flights.last!.end
            flights.removeSubrange(...last)
            best = min(best, took)
            if took > best + .milliseconds(40) {
                // Once for everything that was already on its way.
                if bytes >= slowUntil { window = max(FileTransfers.piece, window / 2); slowUntil = newest }
            } else {
                window = min(FileTransfers.largestWindow, window + FileTransfers.piece)
            }
        }
    }

    private func sendNext() {
        guard !isOver, mayBegin, outgoing == nil, !waiting.isEmpty else { return }
        let next = waiting.removeFirst()
        start(next.urls, id: newID(), whenOver: next.whenOver)
    }

    private func start(_ urls: [URL], id: UInt32, whenOver: @escaping @Sendable () -> Void = {}) {
        let name = Self.safe(urls[0].lastPathComponent)
        do {
            let (items, files, leftOut) = try Self.list(urls)
            guard !items.isEmpty else { throw FileError.failed }
            var progress = FileProgress(id: id, isSending: true, name: name, count: urls.count, total: files.reduce(0) { $0 + $1.size })
            progress.leftOut = leftOut
            let outgoing = Outgoing(progress: progress, parts: try Self.parts(id: id, items, leftOut: leftOut), files: files, whenOver: whenOver)
            self.outgoing = outgoing
            onChange(progress)
            try channel.send(.fileOffer, json: outgoing.parts.removeLast())
            queue.asyncAfter(deadline: .now() + answerTime) { [weak self, weak outgoing] in
                guard let self, let outgoing, self.outgoing === outgoing, !outgoing.isAnswered else { return }
                stopSending(.needsUpdate, tell: true)
            }
            watch(outgoing)
        } catch {
            outgoing = nil
            let why = error as? FileError ?? .failed
            onChange(FileProgress(id: id, isSending: true, name: name, count: urls.count, total: 0, state: .stopped(why)))
            // The viewer may be waiting for this offer.
            try? channel.send(.fileStop, json: FileStop(id: id, reason: why.reason))
            whenOver()
            sendNext()
        }
    }

    /// Someone who stops answering must not keep it going forever.
    private func watch(_ outgoing: Outgoing) {
        queue.asyncAfter(deadline: .now() + .milliseconds(Int(stallTime / .milliseconds(1)) / 4)) { [weak self, weak outgoing] in
            guard let self, let outgoing, self.outgoing === outgoing else { return }
            if ContinuousClock.now - outgoing.moved > stallTime { stopSending(.stalled, tell: true) } else { watch(outgoing) }
        }
    }

    /// Everything to send, folders before what is in them. Links and special files are left out.
    static func list(_ urls: [URL]) throws -> (items: [FileOffer.Item], files: [Source], leftOut: Int) {
        var items: [FileOffer.Item] = [], files: [Source] = [], leftOut = 0
        var names: Set<String> = [], length = 0
        func add(_ url: URL, _ path: [String]) throws {
            length += path.reduce(0) { $0 + $1.utf8.count }
            guard items.count < mostItems, length <= mostNames else { throw FileError.tooMany }
            guard isName(path.last!) else { throw FileError.failed }
            let stamp = try Stamp(url)
            switch stamp.kind {
            case S_IFDIR:
                // It would arrive without its links and its right to run.
                if url.pathExtension.lowercased() == "app" { throw FileError.isApp }
                guard path.count < 32 else { throw FileError.tooMany }
                items.append(.init(path: path, size: nil))
                for child in try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) where child.lastPathComponent != ".DS_Store" {
                    try add(child, path + [child.lastPathComponent])
                }
                // Another folder may have taken its place meanwhile.
                let now = try Stamp(url)
                guard now.kind == S_IFDIR, now.number == stamp.number, now.device == stamp.device else { throw FileError.changed }
            case S_IFREG:
                let file = Source(url: url, stamp: stamp)
                items.append(.init(path: path, size: file.size))
                files.append(file)
            default: leftOut += 1
            }
        }
        for url in urls {
            // Two files with the same name from different folders.
            var name = url.lastPathComponent, number = 2
            while !names.insert(name.lowercased()).inserted { name = numbered(url.lastPathComponent, number); number += 1 }
            try add(url, [name])
        }
        return (items, files, min(leftOut, 1_000_000))
    }

    private static func parts(id: UInt32, _ items: [FileOffer.Item], leftOut: Int) throws -> [FileOffer] {
        var parts = [FileOffer(id: id, items: [])], size = 0
        for item in items {
            size += try JSONEncoder().encode(item).count + 1
            if size > part, !parts.last!.items.isEmpty {
                parts[parts.count - 1].more = true
                parts.append(FileOffer(id: id, items: []))
                size = 0
            }
            parts[parts.count - 1].items.append(item)
        }
        if leftOut > 0 { parts[parts.count - 1].leftOut = leftOut }
        return parts
    }

    private func confirmed(_ ack: FileAck) {
        guard let outgoing, outgoing.progress.id == ack.id else { return }
        guard ack.bytes <= outgoing.sent, ack.bytes >= outgoing.progress.bytes else { channel.close(); return }
        outgoing.isAnswered = true
        if let part = outgoing.parts.popLast() {
            outgoing.moved = .now
            try? channel.send(.fileOffer, json: part)
            return
        }
        if ack.bytes > outgoing.progress.bytes || outgoing.sent == 0 { outgoing.moved = .now }
        outgoing.pace.confirmed(ack.bytes, at: .now)
        outgoing.progress.bytes = ack.bytes
        if ack.bytes == outgoing.progress.total {
            outgoing.progress.state = .done([])
            self.outgoing = nil
            onChange(outgoing.progress)
            outgoing.whenOver()
            sendNext()
        } else {
            moved(outgoing.progress)
            pump(outgoing)
        }
    }

    private func pump(_ outgoing: Outgoing) {
        do {
            while outgoing.sent < outgoing.progress.total, outgoing.sent - outgoing.progress.bytes < outgoing.pace.window {
                while outgoing.left == 0 {
                    guard let next = outgoing.files.popLast() else { throw FileError.failed }
                    outgoing.now = (next, try next.open())
                    outgoing.left = next.size
                }
                guard let now = outgoing.now, let data = try now.handle.read(upToCount: Int(min(UInt64(Self.piece), outgoing.left))), !data.isEmpty else { throw FileError.changed }
                outgoing.left -= UInt64(data.count)
                outgoing.sent += UInt64(data.count)
                outgoing.moved = .now
                // Somebody wrote to it meanwhile: better nothing than half old and half new. Known before the last byte leaves.
                if outgoing.left == 0, try Stamp(now.handle) != now.source.stamp { throw FileError.changed }
                if outgoing.sent == outgoing.progress.total { for empty in outgoing.files { _ = try empty.open() } }
                outgoing.pace.left(outgoing.sent, at: .now)
                try channel.send(.fileData, withUnsafeBytes(of: outgoing.progress.id.bigEndian) { Data($0) } + data)
            }
        } catch {
            stopSending(error as? FileError ?? .failed, tell: true)
        }
    }

    private func stopSending(_ error: FileError, tell: Bool) {
        guard let outgoing else { return }
        self.outgoing = nil
        outgoing.now = nil
        if tell { try? channel.send(.fileStop, json: FileStop(id: outgoing.progress.id, reason: error.reason)) }
        outgoing.progress.state = .stopped(error)
        onChange(outgoing.progress)
        outgoing.whenOver()
        sendNext()
    }

    // MARK: Receiving

    private final class Incoming {
        var progress: FileProgress
        let folder: URL
        /// What goes to the inbox in the end. Remembered, not read back from the disk, which may show names differently.
        var top: [URL] = []
        /// Still to come, last one first.
        var files: [(url: URL, size: UInt64)]
        var handle: FileHandle?
        var left: UInt64 = 0
        let mark: DownloadMark
        init(progress: FileProgress, folder: URL) throws { self.progress = progress; self.folder = folder; files = []; mark = try DownloadMark(on: folder) }
    }

    /// An offer as it comes in, part by part, with everything about it that can be judged without touching the disk.
    private struct Listing {
        let id: UInt32
        private(set) var items: [FileOffer.Item] = [], total: UInt64 = 0, leftOut = 0
        private var folders: Set<[String]> = [[]], seen: Set<[String]> = [], names = 0
        init(id: UInt32) { self.id = id }

        mutating func add(_ offer: FileOffer) throws {
            guard offer.id == id, !offer.items.isEmpty, items.count + offer.items.count <= mostItems, (0...1_000_000).contains(offer.leftOut ?? 0) else { throw ChannelError.malformed }
            for item in offer.items {
                names += item.path.reduce(0) { $0 + $1.utf8.count }
                guard names <= mostNames, (1...32).contains(item.path.count), item.path.allSatisfy(isName), folders.contains(item.path.dropLast()), seen.insert(item.path).inserted else { throw ChannelError.malformed }
                if let size = item.size {
                    let (sum, tooBig) = total.addingReportingOverflow(size)
                    guard !tooBig else { throw ChannelError.malformed }
                    total = sum
                } else { folders.insert(item.path) }
            }
            items += offer.items
            leftOut = offer.leftOut ?? 0
        }
    }

    private static func isName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && name.utf16.count <= 255 && !name.utf8.contains { $0 == 0 || $0 == UInt8(ascii: "/") }
    }

    private func accept(_ offer: Listing) {
        let asked = asked
        self.asked = nil
        let top = offer.items.filter { $0.path.count == 1 }.map { Self.safe($0.path[0]) }
        var progress = FileProgress(id: offer.id, isSending: false, name: top[0], count: top.count, total: offer.total)
        progress.leftOut = offer.leftOut
        do {
            // Only what the button said.
            if let asked, asked.count != top.count || asked.name != top[0] { throw FileError.changed }
            guard progress.total < freeSpace(inbox) else { throw FileError.noSpace }
            let incoming = try Incoming(progress: progress, folder: Self.makeFolder(in: inbox))
            self.incoming = incoming
            onChange(progress)
            // Making thousands of files takes a while, and the other side waits for an answer.
            if progress.total > 0 { try channel.send(.fileAck, json: FileAck(id: offer.id, bytes: 0)) }
            // Folders and empty files right away. The rest is made when its first byte arrives.
            for item in offer.items {
                let url = item.path.reduce(incoming.folder) { $0.appending(path: Self.safe($1), directoryHint: .notDirectory) }
                if item.path.count == 1 { incoming.top.append(url) }
                switch item.size {
                case nil: try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false); try incoming.mark.put(on: url)
                case 0?: try Self.create(url).close(); try incoming.mark.put(on: url)
                case let size?: incoming.files.append((url, size))
                }
            }
            incoming.files.reverse()
            if progress.total == 0 {
                try finish(incoming)
                try channel.send(.fileAck, json: FileAck(id: offer.id, bytes: 0))
            }
        } catch {
            let why = error as? FileError ?? .failed
            if incoming != nil { stopReceiving(why, tell: true); return }
            progress.state = .stopped(why)
            onChange(progress)
            try? channel.send(.fileStop, json: FileStop(id: offer.id, reason: why.reason))
        }
    }

    private func store(id: UInt32, _ data: Data) {
        guard let incoming, incoming.progress.id == id else { return }
        guard UInt64(data.count) <= incoming.progress.total - incoming.progress.bytes else { channel.close(); return }
        do {
            var data = data
            while !data.isEmpty {
                if incoming.left == 0 {
                    guard let next = incoming.files.popLast() else { throw FileError.failed }
                    try incoming.handle?.close()
                    incoming.handle = try Self.create(next.url)
                    try incoming.mark.put(on: next.url)
                    incoming.left = next.size
                }
                let part = data.prefix(Int(min(UInt64(data.count), incoming.left)))
                try incoming.handle?.write(contentsOf: part)
                incoming.left -= UInt64(part.count)
                incoming.progress.bytes += UInt64(part.count)
                data = data.dropFirst(part.count)
            }
            if incoming.progress.bytes == incoming.progress.total { try finish(incoming) } else { moved(incoming.progress) }
            try channel.send(.fileAck, json: FileAck(id: id, bytes: incoming.progress.bytes))
        } catch {
            let full = (error as? CocoaError)?.code == .fileWriteOutOfSpace || (error as NSError).code == Int(ENOSPC)
            stopReceiving(full ? .noSpace : .failed, tell: true)
        }
    }

    /// Everything is here: out of the hidden folder, into Downloads.
    private func finish(_ incoming: Incoming) throws {
        try incoming.handle?.close()
        incoming.handle = nil
        var moved: [(from: URL, to: URL)] = []
        do {
            for item in incoming.top { moved.append((item, try Self.move(item, into: inbox))) }
        } catch {
            // All or nothing.
            for item in moved { _ = renamex_np(item.to.path, item.from.path, UInt32(RENAME_EXCL)) }
            throw error
        }
        Self.remove(incoming.folder)
        self.incoming = nil
        incoming.progress.state = .done(moved.map(\.to))
        onChange(incoming.progress)
    }

    private func stopReceiving(_ error: FileError, tell: Bool) {
        guard let incoming else { return }
        self.incoming = nil
        try? incoming.handle?.close()
        Self.remove(incoming.folder)
        if tell { try? channel.send(.fileStop, json: FileStop(id: incoming.progress.id, reason: error.reason)) }
        incoming.progress.state = .stopped(error)
        onChange(incoming.progress)
    }

    // MARK: The disk

    private static func freeSpace(_ folder: URL) -> UInt64 {
        let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        return room(withCleared: values?.volumeAvailableCapacityForImportantUsage, plain: values?.volumeAvailableCapacity)
    }

    /// `withCleared` also counts what the system would clear away for it. It is 0 when the service that knows this doesn't answer, so the plain free space counts when that is more.
    static func room(withCleared: Int64?, plain: Int?) -> UInt64 {
        // Leave the computer some room to work.
        UInt64(max(0, max(withCleared ?? 0, Int64(plain ?? 0)) - 500_000_000))
    }

    /// Characters that turn text around, or can't be seen, can make a name look like something it isn't.
    static func safe(_ name: String) -> String {
        String(String.UnicodeScalarView(name.unicodeScalars.map { scalar in
            switch scalar.value {
            case 0..<32, 127...159, 0x200B, 0x200E, 0x200F, 0x2028...0x202E, 0x2060...0x206F, 0xFEFF: "_"
            default: scalar
            }
        }))
    }

    private static func create(_ url: URL) throws -> FileHandle {
        let file = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard file >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return FileHandle(fileDescriptor: file, closeOnDealloc: true)
    }

    /// Gatekeeper then checks it like any other download.
    private struct DownloadMark {
        #if os(macOS)
        private static let name = "com.apple.quarantine"
        private var value = Data()
        /// Lets the system write it once and copies it from there, which is thirty times faster.
        init(on folder: URL) throws {
            var folder = folder, values = URLResourceValues()
            values.quarantineProperties = [kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload, kLSQuarantineAgentNameKey as String: "Tiptop Remote"]
            try folder.setResourceValues(values)
            var buffer = [UInt8](repeating: 0, count: 1024)
            let count = getxattr(folder.path, Self.name, &buffer, buffer.count, 0, XATTR_NOFOLLOW)
            guard count > 0 else { throw FileError.failed }
            value = Data(buffer.prefix(count))
        }
        func put(on url: URL) throws {
            guard value.withUnsafeBytes({ setxattr(url.path, Self.name, $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW) }) == 0 else { throw FileError.failed }
        }
        #else
        init(on folder: URL) throws {}
        func put(on url: URL) throws {}
        #endif
    }

    /// Where files wait until all of them are here. Inside the inbox, so that moving them out can't fail for lack of space or permission.
    private static let hidden = ".tiptop-", unfinished = "unfinishedFiles", ledger = NSLock()

    private static func makeFolder(in inbox: URL) throws -> URL {
        let folder = inbox.appending(path: hidden + UUID().uuidString, directoryHint: .isDirectory)
        remember { $0.append(folder.lastPathComponent) }
        guard mkdir(folder.path, 0o700) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return folder
    }

    private static func remove(_ folder: URL) {
        try? FileManager.default.removeItem(at: folder)
        // Forgotten only once it is really gone, or it would stay for ever. The next start tries again.
        var info = stat()
        guard lstat(folder.path, &info) != 0, errno == ENOENT else { return }
        remember { $0.removeAll { $0 == folder.lastPathComponent } }
    }

    private static func remember(_ change: (inout [String]) -> Void) {
        ledger.withLock {
            var names = UserDefaults.standard.stringArray(forKey: unfinished) ?? []
            change(&names)
            UserDefaults.standard.set(names.isEmpty ? nil : names, forKey: unfinished)
        }
    }

    /// Call once when the app starts: it may have been quit in the middle. Touches the folder only if that is so.
    public static func removeLeftovers(in inbox: URL) {
        let names = UserDefaults.standard.stringArray(forKey: unfinished) ?? []
        for name in names where name.hasPrefix(hidden) && UUID(uuidString: String(name.dropFirst(hidden.count))) != nil { remove(inbox.appending(path: name)) }
    }

    /// "Photo 2.jpg", shortened when it wouldn't fit any more.
    static func numbered(_ name: String, _ number: Int) -> String {
        var base = name, end = " \(number)"
        let type = (name as NSString).pathExtension
        if !type.isEmpty, type.utf16.count < 100 { base = (name as NSString).deletingPathExtension; end += "." + type }
        while base.utf16.count + end.utf16.count > 255 { base.removeLast() }
        return base + end
    }

    /// Never overwrites, not even when something else saves a file with that name at the same moment.
    static func move(_ item: URL, into folder: URL) throws -> URL {
        for number in 1...1000 {
            let place = folder.appending(path: number == 1 ? item.lastPathComponent : numbered(item.lastPathComponent, number), directoryHint: .notDirectory)
            if renamex_np(item.path, place.path, UInt32(RENAME_EXCL)) == 0 { return place }
            guard errno == EEXIST else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
        throw FileError.failed
    }
}
