import Foundation

/// Files were copied on the host. `count` 0: no longer.
struct FilesCopied: Codable { var id: UInt32; var count: Int; var name: String }
struct FileRequest: Codable { var id: UInt32 }
struct FileOffer: Codable {
    /// No `size`: a folder.
    struct Item: Codable { var path: [String]; var size: UInt64? }
    var id: UInt32
    var items: [Item]
}
struct FileAck: Codable { var id: UInt32; var bytes: UInt64 }
struct FileStop: Codable { var id: UInt32; var reason: String }

public enum FileError: LocalizedError, Equatable, Sendable {
    case cancelled, noSpace, failed, tooMany, isApp, needsUpdate, disconnected

    public var errorDescription: String? {
        switch self {
        case .cancelled: "Stopped."
        case .noSpace: "There isn't enough free space."
        case .failed: "Something went wrong. Nothing was saved."
        case .tooMany: "That's more than 10,000 files. Send fewer at a time."
        case .isApp: "Apps can't be sent as they are. Compress it first, then send the zip file."
        case .needsUpdate: "Update Tiptop on the other computer to send files."
        case .disconnected: "The connection ended first. Nothing was saved."
        }
    }

    /// What the other side is told.
    fileprivate var reason: String { switch self { case .cancelled: "cancelled"; case .noSpace: "noSpace"; default: "failed" } }
    fileprivate init(reason: String) { self = switch reason { case "cancelled": .cancelled; case "noSpace": .noSpace; default: .failed } }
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
    public var state = State.moving
}

/// Files both ways over an open session. See "Files" in PROTOCOL.md.
///
/// All work happens on its own queue, so a slow disk never holds up the picture or the keyboard.
public final class FileTransfers: @unchecked Sendable {
    private let channel: SecureChannel
    private let inbox: URL
    private let onChange: @Sendable (FileProgress) -> Void
    private let onCopied: @Sendable (_ count: Int, _ name: String) -> Void
    private let freeSpace: @Sendable (URL) -> UInt64
    private let answerTime: DispatchTimeInterval
    private let queue = DispatchQueue(label: "tiptop.files", qos: .utility)

    static let piece = 64 * 1024, largestWindow = 4 << 20, mostWaiting = 8 << 20
    static let mostItems = 10_000

    // Only touched on `queue`.
    private var nextID: UInt32
    private var waiting: [[URL]] = []
    private var outgoing: Outgoing?
    private var incoming: Incoming?
    private var copied: (id: UInt32, urls: [URL])?
    private var offered: UInt32?
    private var asked: UInt32?
    private var isOver = false
    private var lastReport = ContinuousClock.now

    private let lock = NSLock()
    /// Received but not yet stored.
    private var waitingBytes = 0

    /// `inbox`: where received files go. `onCopied`: files on the host that can be fetched; 0 when there are none any more.
    public convenience init(channel: SecureChannel, isHost: Bool, inbox: URL,
                            onCopied: @escaping @Sendable (Int, String) -> Void = { _, _ in }, onChange: @escaping @Sendable (FileProgress) -> Void) {
        self.init(channel: channel, isHost: isHost, inbox: inbox, answerTime: .seconds(10), freeSpace: Self.freeSpace, onCopied: onCopied, onChange: onChange)
    }

    init(channel: SecureChannel, isHost: Bool, inbox: URL, answerTime: DispatchTimeInterval, freeSpace: @escaping @Sendable (URL) -> UInt64,
         onCopied: @escaping @Sendable (Int, String) -> Void, onChange: @escaping @Sendable (FileProgress) -> Void) {
        self.channel = channel; self.inbox = inbox; self.answerTime = answerTime; self.freeSpace = freeSpace
        self.onCopied = onCopied; self.onChange = onChange
        nextID = isHost ? 2 : 1
    }

    // MARK: What the person does

    /// Sends files and folders to the other computer. More than one call at a time wait for each other.
    public func send(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        queue.async { [self] in
            waiting.append(urls)
            sendNext()
        }
    }

    /// Host: these files were just copied here. An empty list takes that back. Nothing is sent before the viewer asks.
    public func copied(_ urls: [URL]) {
        queue.async { [self] in
            guard !isOver, !(urls.isEmpty && copied == nil) else { return }
            let id = newID()
            copied = urls.isEmpty ? nil : (id, urls)
            try? channel.send(.filesCopied, json: FilesCopied(id: id, count: urls.count, name: urls.first?.lastPathComponent ?? ""))
        }
    }

    /// Viewer: fetches what was copied on the host.
    public func fetch() {
        queue.async { [self] in
            guard !isOver, let id = offered, asked == nil, incoming == nil else { return }
            asked = id
            try? channel.send(.fileRequest, json: FileRequest(id: id))
        }
    }

    public func cancel(_ id: UInt32) {
        queue.async { [self] in
            if outgoing?.progress.id == id { stopSending(.cancelled, tell: true) }
            if incoming?.progress.id == id { stopReceiving(.cancelled, tell: true) }
        }
    }

    /// The session is over. What was only half received is deleted.
    public func close() {
        queue.async { [self] in
            isOver = true
            waiting = []; copied = nil
            stopSending(.disconnected, tell: false)
            stopReceiving(.disconnected, tell: false)
        }
    }

    // MARK: Messages

    /// Returns false if the message isn't about files. Throws, like every other bad message, when the connection should be closed.
    public func receive(_ type: MessageType, _ payload: Data) throws -> Bool {
        switch type {
        case .filesCopied:
            let message = try payload.decoded(as: FilesCopied.self)
            guard message.count >= 0, message.name.utf8.count <= 1024 else { throw ChannelError.malformed }
            queue.async { [self] in
                offered = message.count > 0 ? message.id : nil
                asked = nil
                onCopied(message.count, message.name)
            }
        case .fileRequest:
            let id = try payload.decoded(as: FileRequest.self).id
            queue.async { [self] in
                guard !isOver, let copied, copied.id == id, outgoing == nil else { try? channel.send(.fileStop, json: FileStop(id: id, reason: "failed")); return }
                // Once: a second request gets a new id, because an id is never used twice.
                self.copied = nil
                start(copied.urls, id: id)
                self.copied(copied.urls)
            }
        case .fileOffer:
            let offer = try payload.decoded(as: FileOffer.self)
            try Self.check(offer)
            queue.async { [self] in accept(offer) }
        case .fileAck:
            let ack = try payload.decoded(as: FileAck.self)
            queue.async { [self] in confirmed(ack) }
        case .fileData:
            guard payload.count > 4, payload.count <= 4 + Self.piece else { throw ChannelError.malformed }
            let waits = lock.withLock { waitingBytes += payload.count; return waitingBytes }
            guard waits <= Self.mostWaiting else { throw ChannelError.malformed }
            queue.async { [self] in
                lock.withLock { waitingBytes -= payload.count }
                store(id: payload.prefix(4).reduce(0) { $0 << 8 | UInt32($1) }, payload.dropFirst(4))
            }
        case .fileStop:
            let stop = try payload.decoded(as: FileStop.self)
            queue.async { [self] in
                if asked == stop.id { asked = nil }
                if outgoing?.progress.id == stop.id { stopSending(FileError(reason: stop.reason), tell: false) }
                if incoming?.progress.id == stop.id { stopReceiving(FileError(reason: stop.reason), tell: false) }
            }
        default: return false
        }
        return true
    }

    /// Dozens of updates a second are plenty.
    private func moved(_ progress: FileProgress) {
        guard ContinuousClock.now - lastReport > .milliseconds(50) else { return }
        lastReport = .now
        onChange(progress)
    }

    private func newID() -> UInt32 { defer { nextID += 2 }; return nextID }

    // MARK: Sending

    private final class Outgoing {
        var progress: FileProgress
        /// Still to be read, last one first.
        var files: [(url: URL, size: UInt64)]
        var handle: FileHandle?
        var left: UInt64 = 0
        var sent: UInt64 = 0
        var isAnswered = false
        var pace = Pace()
        init(progress: FileProgress, files: [(URL, UInt64)]) { self.progress = progress; self.files = files.reversed() }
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
        guard !isOver, outgoing == nil, !waiting.isEmpty else { return }
        start(waiting.removeFirst(), id: newID())
    }

    private func start(_ urls: [URL], id: UInt32) {
        var progress = FileProgress(id: id, isSending: true, name: urls[0].lastPathComponent, count: urls.count, total: 0)
        do {
            let (items, files) = try Self.list(urls)
            guard !items.isEmpty else { throw FileError.failed }
            progress = FileProgress(id: id, isSending: true, name: urls[0].lastPathComponent, count: urls.count, total: files.reduce(0) { $0 + $1.size })
            outgoing = Outgoing(progress: progress, files: files)
            onChange(progress)
            try channel.send(.fileOffer, json: FileOffer(id: id, items: items))
            queue.asyncAfter(deadline: .now() + answerTime) { [weak self] in
                guard let self, let outgoing, outgoing.progress.id == id, !outgoing.isAnswered else { return }
                stopSending(.needsUpdate, tell: true)
            }
        } catch {
            outgoing = nil
            progress.state = .stopped(error as? FileError ?? .failed)
            onChange(progress)
            // The viewer may be waiting for this offer.
            try? channel.send(.fileStop, json: FileStop(id: id, reason: "failed"))
            sendNext()
        }
    }

    /// Everything to send, folders before what is in them. Links and special files are left out.
    static func list(_ urls: [URL]) throws -> (items: [FileOffer.Item], files: [(url: URL, size: UInt64)]) {
        var items: [FileOffer.Item] = [], files: [(URL, UInt64)] = []
        var names: Set<String> = []
        func add(_ url: URL, _ path: [String]) throws {
            guard items.count < mostItems else { throw FileError.tooMany }
            guard isName(path.last!) else { throw FileError.failed }
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey])
            if values.isSymbolicLink == true { return }
            if values.isDirectory == true {
                guard path.count < 32 else { throw FileError.tooMany }
                items.append(.init(path: path, size: nil))
                for child in try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]) where child.lastPathComponent != ".DS_Store" {
                    try add(child, path + [child.lastPathComponent])
                }
            } else if values.isRegularFile == true {
                let size = UInt64(values.fileSize ?? 0)
                items.append(.init(path: path, size: size))
                files.append((url, size))
            }
        }
        for url in urls {
            // It would arrive without its links and its right to run.
            if url.pathExtension.lowercased() == "app" { throw FileError.isApp }
            // Two files with the same name from different folders.
            var name = url.lastPathComponent, number = 2
            while !names.insert(name.lowercased()).inserted { name = numbered(url.lastPathComponent, number); number += 1 }
            try add(url, [name])
        }
        return (items, files)
    }

    private func confirmed(_ ack: FileAck) {
        guard let outgoing, outgoing.progress.id == ack.id else { return }
        guard ack.bytes <= outgoing.sent, ack.bytes >= outgoing.progress.bytes else { channel.close(); return }
        outgoing.isAnswered = true
        outgoing.pace.confirmed(ack.bytes, at: .now)
        outgoing.progress.bytes = ack.bytes
        if ack.bytes == outgoing.progress.total {
            outgoing.progress.state = .done([])
            self.outgoing = nil
            onChange(outgoing.progress)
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
                    try outgoing.handle?.close()
                    outgoing.handle = try FileHandle(forReadingFrom: next.url)
                    outgoing.left = next.size
                }
                // Shorter than it was a moment ago: somebody is still writing it.
                guard let data = try outgoing.handle?.read(upToCount: Int(min(UInt64(Self.piece), outgoing.left))), !data.isEmpty else { throw FileError.failed }
                outgoing.left -= UInt64(data.count)
                outgoing.sent += UInt64(data.count)
                outgoing.pace.left(outgoing.sent, at: .now)
                try channel.send(.fileData, withUnsafeBytes(of: outgoing.progress.id.bigEndian) { Data($0) } + data)
            }
        } catch {
            stopSending(.failed, tell: true)
        }
    }

    private func stopSending(_ error: FileError, tell: Bool) {
        guard let outgoing else { return }
        self.outgoing = nil
        try? outgoing.handle?.close()
        if tell { try? channel.send(.fileStop, json: FileStop(id: outgoing.progress.id, reason: error.reason)) }
        outgoing.progress.state = .stopped(error)
        onChange(outgoing.progress)
        sendNext()
    }

    // MARK: Receiving

    private final class Incoming {
        var progress: FileProgress
        let folder: URL
        /// Still to come, last one first.
        var files: [(url: URL, size: UInt64)]
        var handle: FileHandle?
        var left: UInt64 = 0
        init(progress: FileProgress, folder: URL, files: [(URL, UInt64)]) { self.progress = progress; self.folder = folder; self.files = files.reversed() }
    }

    /// Everything about an offer that can be judged without touching the disk.
    private static func check(_ offer: FileOffer) throws {
        guard !offer.items.isEmpty, offer.items.count <= mostItems else { throw ChannelError.malformed }
        var folders: Set<[String]> = [[]], seen: Set<[String]> = [], total: UInt64 = 0
        for item in offer.items {
            guard (1...32).contains(item.path.count), item.path.allSatisfy(isName), folders.contains(item.path.dropLast()), seen.insert(item.path).inserted else { throw ChannelError.malformed }
            if let size = item.size {
                let (sum, tooBig) = total.addingReportingOverflow(size)
                guard !tooBig else { throw ChannelError.malformed }
                total = sum
            } else { folders.insert(item.path) }
        }
    }

    private static func isName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && name.utf16.count <= 255 && !name.utf8.contains { $0 == 0 || $0 == UInt8(ascii: "/") }
    }

    private func accept(_ offer: FileOffer) {
        guard !isOver else { return }
        // The viewer's own files are odd, the host's even. The host may only offer what was asked for.
        guard offer.id % 2 != nextID % 2, incoming == nil, nextID % 2 == 0 || offer.id == asked else { channel.close(); return }
        asked = nil
        let top = offer.items.filter { $0.path.count == 1 }
        let progress = FileProgress(id: offer.id, isSending: false, name: top[0].path[0], count: top.count, total: offer.items.reduce(0) { $0 + ($1.size ?? 0) })
        do {
            guard progress.total < freeSpace(inbox) else { throw FileError.noSpace }
            let folder = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: inbox, create: true)
            let incoming = Incoming(progress: progress, folder: folder, files: [])
            self.incoming = incoming
            onChange(progress)
            // Folders and empty files right away. The rest is made when its first byte arrives.
            for item in offer.items {
                let url = item.path.reduce(folder) { $0.appending(path: Self.safe($1), directoryHint: .notDirectory) }
                switch item.size {
                case nil: try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
                case 0?: try Self.create(url).close(); try Self.mark(url)
                case let size?: incoming.files.append((url, size))
                }
            }
            incoming.files.reverse()
            if progress.total == 0 { try finish(incoming) }
            try channel.send(.fileAck, json: FileAck(id: offer.id, bytes: 0))
        } catch {
            let why = error as? FileError ?? .failed
            if incoming != nil { stopReceiving(why, tell: true); return }
            var progress = progress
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
                    try Self.mark(next.url)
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
        var places: [URL] = []
        for item in try FileManager.default.contentsOfDirectory(at: incoming.folder, includingPropertiesForKeys: nil) {
            places.append(try Self.move(item, into: inbox))
        }
        try? FileManager.default.removeItem(at: incoming.folder)
        self.incoming = nil
        incoming.progress.state = .done(places)
        onChange(incoming.progress)
    }

    private func stopReceiving(_ error: FileError, tell: Bool) {
        guard let incoming else { return }
        self.incoming = nil
        try? incoming.handle?.close()
        try? FileManager.default.removeItem(at: incoming.folder)
        if tell { try? channel.send(.fileStop, json: FileStop(id: incoming.progress.id, reason: error.reason)) }
        incoming.progress.state = .stopped(error)
        onChange(incoming.progress)
    }

    // MARK: The disk

    private static func freeSpace(_ folder: URL) -> UInt64 {
        let free = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
        // Leave the computer some room to work.
        return UInt64(max(0, (free ?? 0) - 500_000_000))
    }

    /// Characters that turn text around can make "Photo[exe.jpg" look like something it isn't.
    static func safe(_ name: String) -> String {
        String(String.UnicodeScalarView(name.unicodeScalars.map { scalar in
            switch scalar.value {
            case 0..<32, 127, 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069: "_"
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
    private static func mark(_ url: URL) throws {
        #if os(macOS)
        var url = url, values = URLResourceValues()
        values.quarantineProperties = [kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload, kLSQuarantineAgentNameKey as String: "Tiptop Remote"]
        try url.setResourceValues(values)
        #endif
    }

    static func numbered(_ name: String, _ number: Int) -> String {
        let name = name as NSString
        return name.pathExtension.isEmpty ? "\(name) \(number)" : "\(name.deletingPathExtension) \(number).\(name.pathExtension)"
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
