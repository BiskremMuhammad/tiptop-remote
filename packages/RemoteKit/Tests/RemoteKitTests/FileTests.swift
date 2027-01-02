import Foundation
import os
import Testing
@testable import RemoteKit

/// One end of a session: its files, and what it was told about them.
private final class End: @unchecked Sendable {
    let channel: SecureChannel, inbox: URL
    private(set) var files: FileTransfers!
    private let lock = NSLock()
    private var log: [FileProgress] = [], ended: ContinuousClock.Instant?, copies: [(id: UInt32, count: Int, name: String)] = []
    var reader: Task<Void, Never>?

    init(_ channel: SecureChannel, isHost: Bool, free: UInt64 = .max, answerTime: DispatchTimeInterval = .seconds(10), stallTime: Duration = .seconds(60)) throws {
        self.channel = channel
        inbox = try temporaryFolder()
        files = FileTransfers(channel: channel, isHost: isHost, inbox: inbox, answerTime: answerTime, stallTime: stallTime, freeSpace: { _ in free },
                              onCopied: { [weak self] id, count, name in self?.lock.withLock { self?.copies.append((id, count, name)) } },
                              onChange: { [weak self] progress in self?.lock.withLock { self?.log.append(progress); if progress.state != .moving { self?.ended = .now } } })
    }

    /// `false` leaves the reading to the test.
    func listen() -> Self {
        reader = Task { [channel, files] in
            while let (type, payload) = try? await channel.receive() {
                if type == .ping { try? channel.send(.pong, payload); continue }
                do { _ = try files!.receive(type, payload) } catch { channel.close() }
            }
            files!.close()
        }
        return self
    }

    var last: FileProgress? { lock.withLock { log.last } }
    /// When the last one was over.
    var whenOver: ContinuousClock.Instant? { lock.withLock { ended } }
    var copied: Int? { lock.withLock { copies.last?.count } }
    var offers: [String] { lock.withLock { copies.map { "\($0.name) \($0.count)" } } }
    /// Presses the button for what was last copied.
    func fetch() { files.fetch(lock.withLock { copies.last!.id }) }
    private var all: [String] { (try? FileManager.default.contentsOfDirectory(atPath: inbox.path).sorted()) ?? [] }
    var saved: [String] { all.filter { !$0.hasPrefix(".tiptop-") } }
    /// Folders where files wait until everything is there.
    var hidden: [String] { all.filter { $0.hasPrefix(".tiptop-") } }

    func finished(_ comment: Comment? = nil, _ location: SourceLocation = #_sourceLocation) async throws -> FileProgress {
        for _ in 0..<6000 {
            if let last, last.state != .moving { return last }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record(comment ?? "never finished", sourceLocation: location)
        throw CancellationError()
    }
}

/// Everything these tests write. It goes when they end: thousands of files a run add up, and slow the disk down.
private let everything: URL = {
    atexit { try? FileManager.default.removeItem(at: everything) }
    return FileManager.default.temporaryDirectory.appending(path: "tiptop-files-\(UUID().uuidString)", directoryHint: .isDirectory)
}()

private func temporaryFolder() throws -> URL {
    let folder = everything.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

private func noise(_ count: Int) -> Data {
    var data = Data(count: count)
    data.withUnsafeMutableBytes { arc4random_buf($0.baseAddress, count) }
    return data
}

/// Full of nothing, so it takes no time to make and no room on the disk.
private func emptyFile(_ size: UInt64) throws -> URL {
    let file = try temporaryFolder().appending(path: "big.bin")
    FileManager.default.createFile(atPath: file.path, contents: nil)
    let handle = try FileHandle(forWritingTo: file); try handle.truncate(atOffset: size); try handle.close()
    return file
}

/// A narrow line: so many bytes a second, everything in order.
private final class SlowStream: ByteStream, @unchecked Sendable {
    private let inner: ByteStream, rate: Double
    private let queue = DispatchQueue(label: "slow"), waits = OSAllocatedUnfairLock(initialState: 0)
    /// What is sent now comes after so many bytes.
    var ahead: Int { waits.withLock { $0 } }
    init(_ inner: ByteStream, bytesPerSecond: Double) { self.inner = inner; rate = bytesPerSecond }
    func send(_ data: Data) {
        waits.withLock { $0 += data.count }
        queue.async { [self] in Thread.sleep(forTimeInterval: Double(data.count) / rate); inner.send(data); waits.withLock { $0 -= data.count } }
    }
    func receive(exactly count: Int) async throws -> Data { try await inner.receive(exactly: count) }
    func close() { inner.close() }
}

/// A line that stands still after so many bytes, until it may go on.
private final class HeldStream: ByteStream, @unchecked Sendable {
    private let inner: ByteStream, lock = NSLock()
    private var left: Int, kept: [Data] = [], isFree = false
    init(_ inner: ByteStream, after bytes: Int) { self.inner = inner; left = bytes }
    var isHeld: Bool { lock.withLock { !kept.isEmpty } }
    func goOn() { lock.withLock { isFree = true; for data in kept { inner.send(data) }; kept = [] } }
    func send(_ data: Data) {
        lock.withLock {
            left -= data.count
            if isFree || left >= 0 { inner.send(data) } else { kept.append(data) }
        }
    }
    func receive(exactly count: Int) async throws -> Data { try await inner.receive(exactly: count) }
    func close() { inner.close() }
}

@Suite(.serialized, .timeLimit(.minutes(1))) struct FileTests {
    private func pair(slow: Double? = nil) async throws -> (viewer: SecureChannel, host: SecureChannel) {
        try await pair { near in slow.map { SlowStream(near, bytesPerSecond: $0) } ?? near }
    }
    private func pair(over line: (any ByteStream) -> any ByteStream) async throws -> (viewer: SecureChannel, host: SecureChannel) {
        let (near, far) = try await connectedPair(), viewers = line(near)
        async let v = SecureChannel.connect(over: viewers)
        async let h = SecureChannel.accept(over: far)
        let (viewer, host) = try await (v, h)
        viewer.allowLargeFrames(); host.allowLargeFrames()
        return (viewer, host)
    }

    @Test func aFolderArrivesWholeAndNothingIsOverwritten() async throws {
        let (v, h) = try await pair()
        let viewer = try End(v, isHost: false).listen(), host = try End(h, isHost: true).listen()
        let from = try temporaryFolder(), trip = from.appending(path: "Été 🏝️"), big = noise(3_000_001)
        try FileManager.default.createDirectory(at: trip.appending(path: "nothing here"), withIntermediateDirectories: true)
        try big.write(to: trip.appending(path: "video.mov"))
        try Data().write(to: trip.appending(path: "empty.txt"))
        try FileManager.default.createSymbolicLink(at: trip.appending(path: "link"), withDestinationURL: URL(filePath: "/etc/passwd"))
        let note = from.appending(path: "note.txt")
        try Data("hi".utf8).write(to: note)

        viewer.files.send([trip, note])
        let sent = try await viewer.finished(), got = try await host.finished()
        #expect(sent.state == .done([]) && sent.isSending && sent.count == 2 && sent.bytes == 3_000_003)
        #expect(!got.isSending && got.name == "Été 🏝️" && got.count == 2 && got.total == 3_000_003)
        #expect(host.saved == ["note.txt", "Été 🏝️"].sorted())
        let there = host.inbox.appending(path: "Été 🏝️")
        #expect(try Data(contentsOf: there.appending(path: "video.mov")) == big)
        #expect(try FileManager.default.contentsOfDirectory(atPath: there.path).sorted() == ["empty.txt", "nothing here", "video.mov"])
        #expect(got.leftOut == 1 && sent.leftOut == 1 && host.hidden.isEmpty)
        for file in ["Été 🏝️", "Été 🏝️/nothing here", "Été 🏝️/video.mov", "Été 🏝️/empty.txt", "note.txt"] {
            #expect(getxattr(host.inbox.appending(path: file).path, "com.apple.quarantine", nil, 0, 0, 0) > 0, "\(file) is marked as downloaded")
        }

        try Data("newer".utf8).write(to: note)
        viewer.files.send([note])
        try await until { host.saved.count == 3 }
        #expect(host.saved.contains("note 2.txt"))
        #expect(try Data(contentsOf: host.inbox.appending(path: "note.txt")) == Data("hi".utf8))
        viewer.channel.close()
    }

    @Test func whatWasCopiedOnTheHostCanBeFetchedAgainAndAgain() async throws {
        let (v, h) = try await pair()
        let viewer = try End(v, isHost: false).listen(), host = try End(h, isHost: true).listen()
        let file = try temporaryFolder().appending(path: "a.bin")
        try noise(200_000).write(to: file)
        host.files.copied([file])
        try await until { viewer.copied == 1 }
        #expect(viewer.saved.isEmpty)   // only when asked
        viewer.fetch()
        try await until { viewer.saved == ["a.bin"] }
        try await until { if case .done(let urls)? = viewer.last?.state { urls.map(\.lastPathComponent) == ["a.bin"] } else { false } }
        try await Task.sleep(for: .milliseconds(50))
        viewer.fetch()
        try await until { viewer.saved == ["a 2.bin", "a.bin"] }
        host.files.copied([])
        try await until { viewer.copied == 0 }
        viewer.fetch()
        try await Task.sleep(for: .milliseconds(100))
        #expect(viewer.saved.count == 2)
        viewer.channel.close()
    }

    @Test func stoppingDeletesWhatWasHalfThere() async throws {
        for stopsHere in [true, false] {
            let (v, h) = try await pair(slow: 2_000_000)
            let viewer = try End(v, isHost: false).listen(), host = try End(h, isHost: true).listen()
            let file = try temporaryFolder().appending(path: "big.bin")
            try noise(20_000_000).write(to: file)
            viewer.files.send([file])
            try await until { (host.last?.bytes ?? 0) > 200_000 }
            if stopsHere { viewer.files.cancel(1) } else { host.files.cancel(1) }
            #expect(try await viewer.finished().state == .stopped(.cancelled))
            #expect(try await host.finished().state == .stopped(.cancelled))
            #expect(host.saved.isEmpty)

            // And it still works afterwards.
            let small = file.deletingLastPathComponent().appending(path: "small.txt")
            try Data("ok".utf8).write(to: small)
            viewer.files.send([small])
            try await until { host.saved == ["small.txt"] }
            viewer.channel.close()
        }
    }

    @Test func aLostConnectionLeavesNothingBehind() async throws {
        let (v, h) = try await pair(slow: 2_000_000)
        let viewer = try End(v, isHost: false).listen(), host = try End(h, isHost: true).listen()
        let file = try temporaryFolder().appending(path: "big.bin")
        try noise(20_000_000).write(to: file)
        viewer.files.send([file])
        try await until { (host.last?.bytes ?? 0) > 200_000 }
        viewer.channel.close()
        #expect(try await host.finished().state == .stopped(.disconnected))
        #expect(try await viewer.finished().state == .stopped(.disconnected))
        #expect(host.saved.isEmpty)
    }

    /// The system answers 0 for the larger number when its own service doesn't answer. 500 MB always stay free.
    @Test(arguments: [(0, 35_000_000_000, 34_500_000_000), (40_000_000_000, 35_000_000_000, 39_500_000_000), (nil, 35_000_000_000, 34_500_000_000), (35_000_000_000, nil, 34_500_000_000),
                      (0, 400_000_000, 0), (500_000_000, 500_000_000, 0), (0, 0, 0), (nil, nil, 0)] as [(Int64?, Int?, UInt64)])
    func freeSpaceIsTheLargerOfWhatTheSystemSays(withCleared: Int64?, plain: Int?, room: UInt64) {
        #expect(FileTransfers.room(withCleared: withCleared, plain: plain) == room)
    }

    @Test func aFullDiskAndAnOlderAppAreSaidPlainly() async throws {
        let file = try temporaryFolder().appending(path: "a.bin")
        try noise(1000).write(to: file)
        do {
            let (v, h) = try await pair()
            let viewer = try End(v, isHost: false).listen(), host = try End(h, isHost: true, free: 1000).listen()
            viewer.files.send([file])
            #expect(try await viewer.finished().state == .stopped(.noSpace))
            #expect(host.saved.isEmpty)
            viewer.channel.close()
        }
        let (v, h) = try await pair()
        let viewer = try End(v, isHost: false, answerTime: .milliseconds(300)).listen()
        viewer.files.send([file])   // nobody listens for files on the other end
        #expect(try await viewer.finished().state == .stopped(.needsUpdate))
        let tools = file.deletingLastPathComponent().appending(path: "Tools")
        try FileManager.default.createDirectory(at: tools.appending(path: "Some.app"), withIntermediateDirectories: true)
        viewer.files.send([tools])
        try await until { viewer.last?.state == .stopped(.isApp) }
        h.close()
    }

    enum Change: CaseIterable { case shrinks, grows, isSavedAgain, isReplaced, becomesALink, isInAFolderThatBecomesALink, emptyOneGrows }
    /// Better nothing than a broken copy, and never a file that nobody chose.
    @Test(arguments: Change.allCases) func aFileThatChangesIsNotSent(_ change: Change) async throws {
        var line: HeldStream!
        let (v, h) = try await pair { line = HeldStream($0, after: 300_000); return line }
        let viewer = try End(v, isHost: false).listen(), host = try End(h, isHost: true).listen()
        let manager = FileManager.default, place = try temporaryFolder(), secrets = try temporaryFolder()
        let first = place.appending(path: "first.bin"), folder = place.appending(path: "folder"), later = folder.appending(path: "later.bin"), empty = place.appending(path: "empty")
        try noise(2_000_000).write(to: first)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data(repeating: 1, count: 1000).write(to: later)
        try Data(repeating: 2, count: 1000).write(to: secrets.appending(path: "later.bin"))
        try Data().write(to: empty)
        viewer.files.send([first, folder, empty])
        // In the middle of the first one, and it stays there until the change is made.
        try await until { [line] in line!.isHeld }
        func write(_ url: URL, _ work: (FileHandle) throws -> Void) throws { let handle = try FileHandle(forWritingTo: url); try work(handle); try handle.close() }
        switch change {
        case .shrinks: try write(first) { try $0.truncate(atOffset: 100) }
        case .grows: try write(first) { try $0.seekToEnd(); try $0.write(contentsOf: noise(1000)) }
        case .isSavedAgain: try write(first) { try $0.write(contentsOf: noise(2_000_000)) }
        case .isReplaced: try Data(repeating: 3, count: 1000).write(to: later, options: .atomic)
        case .becomesALink:
            try manager.removeItem(at: later)
            try manager.createSymbolicLink(at: later, withDestinationURL: secrets.appending(path: "later.bin"))
        case .isInAFolderThatBecomesALink:
            try manager.moveItem(at: folder, to: place.appending(path: "away"))
            try manager.createSymbolicLink(at: folder, withDestinationURL: secrets)
        case .emptyOneGrows: try write(empty) { try $0.write(contentsOf: noise(10)) }
        }
        line.goOn()
        #expect(try await viewer.finished().state == .stopped(.changed))
        #expect(try await host.finished().state == .stopped(.changed))
        #expect(host.saved.isEmpty && host.hidden.isEmpty)
        viewer.channel.close()
    }

    /// Thousands of files, so the list alone takes many messages.
    @Test func aLongListComesInParts() async throws {
        let (v, h) = try await pair()
        let viewer = try End(v, isHost: false).listen(), host = try End(h, isHost: true)
        let project = try temporaryFolder().appending(path: "project")
        for a in 0..<30 {
            let folder = project.appending(path: "some-package-name-\(a)/dist/components")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for b in 0..<100 { FileManager.default.createFile(atPath: folder.path + "/a-typical-file-name-\(b).d.ts", contents: Data(b % 2 == 0 ? "\(a) \(b)".utf8 : "".utf8)) }
        }
        let longest = OSAllocatedUnfairLock(initialState: (count: 0, bytes: 0))
        host.reader = Task {
            while let (type, payload) = try? await h.receive() {
                if type == .fileOffer { longest.withLock { $0 = ($0.count + 1, max($0.bytes, payload.count)) } }
                do { _ = try host.files.receive(type, payload) } catch { h.close() }
            }
        }
        viewer.files.send([project])
        #expect(try await viewer.finished().state == .done([]))
        let (count, bytes) = longest.withLock { $0 }
        #expect(count > 3 && bytes < 80_000)
        #expect(FileManager.default.contentsEqual(atPath: project.path, andPath: host.inbox.appending(path: "project").path))
        v.close()
    }

    /// Either everything is in Downloads or nothing is.
    @Test func ifOneCannotBePlacedNoneAre() async throws {
        let (v, h) = try await pair()
        let viewer = try End(v, isHost: false).listen(), host = try End(h, isHost: true).listen()
        let from = try temporaryFolder(), urls = ["one", "two", "three"].map { from.appending(path: $0) }
        for url in urls { try Data("new".utf8).write(to: url) }
        for number in 1...1000 { FileManager.default.createFile(atPath: host.inbox.path + "/three" + (number == 1 ? "" : " \(number)"), contents: nil) }
        viewer.files.send(urls)
        #expect(try await viewer.finished().state == .stopped(.failed))
        #expect(host.saved.count == 1000 && host.hidden.isEmpty)
        v.close()
    }

    /// The host announces something else just before the button is pressed.
    @Test func whatWasNotShownIsNotFetched() async throws {
        let (v, h) = try await pair()
        let viewer = try End(v, isHost: false).listen()
        try h.send(.filesCopied, json: FilesCopied(id: 2, count: 1, name: "photo.jpg"))
        try h.send(.filesCopied, json: FilesCopied(id: 4, count: 1, name: "program.command"))
        try await until { viewer.offers.count == 2 }
        viewer.files.fetch(2)
        viewer.files.fetch(4)
        let (type, payload) = try await h.receive()
        #expect(type == .fileRequest)
        #expect(try payload.decoded(as: FileRequest.self).id == 4)
        v.close()
    }

    /// Each path is short enough and there are few of them, but together they would fill the memory of a phone.
    @Test func anOfferWithEndlessNamesIsRefused() async throws {
        let (v, h) = try await pair()
        let host = try End(h, isHost: true)
        let deep = Array(repeating: String(repeating: "n", count: 255), count: 31)
        func offer(_ path: [String]) throws { _ = try host.files.receive(.fileOffer, JSONEncoder().encode(FileOffer(id: 1, items: [.init(path: path, size: nil)], more: true))) }
        for depth in 1...31 { try offer(Array(deep.prefix(depth))) }
        var many = 0
        while many < 9000, (try? offer(deep + ["\(many)"])) != nil { many += 1 }
        #expect((900..<1100).contains(many), "\(many)")
        v.close()
    }

    /// Pressing Save always says something, and saves only what the button said.
    @Test func savingSaysWhyItDidNotWork() async throws {
        let (v, h) = try await pair()
        let viewer = try End(v, isHost: false).listen(), host = try End(h, isHost: true).listen()
        let place = try temporaryFolder(), app = place.appending(path: "Tool.app"), gone = place.appending(path: "gone.txt"), link = place.appending(path: "link")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: false)
        try Data("x".utf8).write(to: gone)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: gone)
        host.files.copied([app])
        try await until { viewer.copied == 1 }
        viewer.fetch()
        let refused = try await viewer.finished()
        #expect(refused.state == .stopped(.isApp) && refused.name == "Tool.app" && !refused.isSending)
        host.files.copied([link, gone])
        try await until { viewer.offers.last == "gone.txt 1" }
        try FileManager.default.removeItem(at: gone)
        viewer.fetch()
        try await until { viewer.last?.state == .stopped(.failed) }
        #expect(viewer.saved.isEmpty)
        v.close()

        let (v2, h2) = try await pair()
        let careful = try End(v2, isHost: false).listen()
        try h2.send(.filesCopied, json: FilesCopied(id: 2, count: 1, name: "holiday.jpg"))
        try await until { careful.copied == 1 }
        careful.fetch()
        #expect(try await h2.receive().type == .fileRequest)
        try h2.send(.fileOffer, json: FileOffer(id: 2, items: [.init(path: ["other\u{202E}gpj.command"], size: 0)]))
        let other = try await careful.finished()
        #expect(other.state == .stopped(.changed) && other.name == "other_gpj.command" && careful.saved.isEmpty)
        v2.close()
    }

    /// The app was quit in the middle.
    @Test func whatWasLeftBehindGoesNextTime() async throws {
        let (v, h) = try await pair()
        let host = try End(h, isHost: true).listen()
        try v.send(.fileOffer, json: FileOffer(id: 1, items: [.init(path: ["a"], size: 10)]))
        try v.send(.fileData, Data([0, 0, 0, 1]) + noise(5))
        // The five bytes have to be there: a file that is only just being made would keep its folder from going.
        try await until {
            guard let folder = host.hidden.first.map({ host.inbox.appending(path: $0) }) else { return false }
            let files = (try? FileManager.default.subpathsOfDirectory(atPath: folder.path)) ?? []
            return files.contains { (try? Data(contentsOf: folder.appending(path: $0)))?.count == 5 }
        }
        try Data("mine".utf8).write(to: host.inbox.appending(path: ".tiptop-mine"))
        // One that can't be deleted now goes another time.
        let left = try #require(host.hidden.first { $0 != ".tiptop-mine" }), folder = host.inbox.appending(path: left)
        #expect(chmod(folder.path, 0o500) == 0)
        FileTransfers.removeLeftovers(in: host.inbox)
        #expect(host.hidden.contains(left))
        #expect(chmod(folder.path, 0o700) == 0)
        FileTransfers.removeLeftovers(in: host.inbox)
        #expect(host.hidden == [".tiptop-mine"])
        v.close()
    }

    /// Behind a phone's lock: what is on its way arrives, the next one waits, and nothing is fetched.
    @Test func whileHeldNothingNewBegins() async throws {
        let (v, h) = try await pair(slow: 2_000_000)
        let viewer = try End(v, isHost: false).listen(), host = try End(h, isHost: true).listen()
        let folder = try temporaryFolder(), first = folder.appending(path: "first.bin"), second = folder.appending(path: "second.bin")
        try noise(2_000_000).write(to: first)
        try noise(1000).write(to: second)
        host.files.copied([second])
        try await until { viewer.copied == 1 }
        viewer.files.send([first])
        try await until { host.last?.state == .moving }
        v.isShut = true
        viewer.files.hold(true)
        viewer.files.send([second])
        viewer.fetch()
        try await until { host.saved == ["first.bin"] }
        try await Task.sleep(for: .milliseconds(300))
        #expect(host.saved == ["first.bin"] && viewer.saved.isEmpty)
        v.isShut = false
        viewer.files.hold(false)
        try await until { host.saved == ["first.bin", "second.bin"] }
        #expect(viewer.saved.isEmpty, "What was asked for behind the lock isn't fetched later")
        v.close()
    }

    /// The phone lends files and deletes copies, so it must hear when they aren't needed any more, once and always.
    @Test func theLenderIsAlwaysTold() async throws {
        let (v, h) = try await pair()
        let viewer = try End(v, isHost: false).listen(), host = try End(h, isHost: true).listen()
        let file = try temporaryFolder().appending(path: "a.bin"), over = OSAllocatedUnfairLock(initialState: [String]())
        try noise(100_000).write(to: file)
        func send(_ name: String, _ url: URL) { viewer.files.send([url]) { over.withLock { $0.append(name) } } }
        send("sent", file); send("missing", file.appending(path: "nothing"))
        try await until { over.withLock { $0 } == ["sent", "missing"] }
        #expect(host.saved == ["a.bin"])
        try FileHandle(forWritingTo: file).truncate(atOffset: 300_000_000)
        send("cut off", file); send("still waiting", file)
        try await until { host.last?.state == .moving }
        viewer.files.close()
        send("too late", file)
        try await until { over.withLock { $0.count } == 5 }
        #expect(over.withLock { Set($0) } == ["sent", "missing", "cut off", "still waiting", "too late"])
        v.close()
    }

    @Test func badOffersCloseTheConnection() async throws {
        typealias Item = FileOffer.Item
        let bad: [(String, [Item])] = [
            ("nothing", []),
            ("up", [Item(path: [".."], size: 1)]),
            ("here", [Item(path: ["."], size: nil)]),
            ("up inside", [Item(path: ["a"], size: nil), Item(path: ["a", "..", "b"], size: 1)]),
            ("slash", [Item(path: ["../../x"], size: 1)]),
            ("absolute", [Item(path: ["/etc/x"], size: 1)]),
            ("no path", [Item(path: [], size: 1)]),
            ("empty name", [Item(path: [""], size: 1)]),
            ("zero byte", [Item(path: ["a\0b"], size: 1)]),
            ("long name", [Item(path: [String(repeating: "a", count: 256)], size: 1)]),
            ("deep", (1...33).map { Item(path: Array(repeating: "a", count: $0), size: nil) }),
            ("folder missing", [Item(path: ["a", "b"], size: 1)]),
            ("inside a file", [Item(path: ["a"], size: 1), Item(path: ["a", "b"], size: 1)]),
            ("twice", [Item(path: ["a"], size: 1), Item(path: ["a"], size: 1)]),
            ("too big to add up", [Item(path: ["a"], size: .max), Item(path: ["b"], size: 1)]),
            ("too many", (0...10_000).map { Item(path: ["\($0)"], size: 1) }),
        ]
        let (v, h) = try await pair()
        let host = try End(h, isHost: true)
        for (name, items) in bad {
            #expect(throws: ChannelError.self, "\(name)") { try host.files.receive(.fileOffer, JSONEncoder().encode(FileOffer(id: 1, items: items))) }
        }
        #expect(throws: (any Error).self) { try host.files.receive(.fileOffer, Data(#"{"id":1,"items":[{"path":["a"],"size":-1}]}"#.utf8)) }
        #expect(throws: ChannelError.self) { try host.files.receive(.fileData, Data(count: 4)) }
        #expect(throws: ChannelError.self) { try host.files.receive(.fileData, Data(count: 5 + FileTransfers.piece)) }
        #expect(host.last == nil && host.saved.isEmpty && host.hidden.isEmpty)
        // The same rules when the offer comes in parts.
        func part(_ id: UInt32, _ items: [Item], more: Bool? = true) throws { _ = try host.files.receive(.fileOffer, JSONEncoder().encode(FileOffer(id: id, items: items, more: more))) }
        try part(3, [Item(path: ["a"], size: 1)])
        #expect(throws: ChannelError.self, "twice") { try part(3, [Item(path: ["a"], size: 1)], more: nil) }
        try part(5, [Item(path: ["a"], size: 1)])
        #expect(throws: ChannelError.self, "another one in between") { try part(7, [Item(path: ["b"], size: 1)]) }
        try part(9, (0..<2_000).map { Item(path: ["\($0)"], size: 1) })
        for start in 1..<5 { try part(9, (0..<2_000).map { Item(path: ["\(start * 2_000 + $0)"], size: 1) }) }
        #expect(throws: ChannelError.self, "too many") { try part(9, [Item(path: ["x"], size: 1)], more: nil) }
        v.close()
    }

    /// Nothing about files is long except their content, so nobody can make us keep long things.
    @Test func longOrTooManyMessagesCloseTheConnection() async throws {
        let (v, h) = try await pair()
        let stuck = DispatchSemaphore(value: 0)
        let files = FileTransfers(channel: h, isHost: true, inbox: try temporaryFolder(), answerTime: .seconds(10), freeSpace: { _ in stuck.wait(); return .max }, onCopied: { _, _, _ in }, onChange: { _ in })
        let long = String(repeating: "x", count: 5000)
        #expect(throws: ChannelError.self) { try files.receive(.fileStop, JSONEncoder().encode(FileStop(id: 1, reason: long))) }
        #expect(throws: ChannelError.self) { try files.receive(.filesCopied, JSONEncoder().encode(FilesCopied(id: 1, count: 1, name: long))) }
        // The disk is busy, and they keep talking.
        _ = try files.receive(.fileOffer, JSONEncoder().encode(FileOffer(id: 1, items: [.init(path: ["a"], size: 1)])))
        let message = try JSONEncoder().encode(FileStop(id: 77, reason: "failed"))
        var taken = 0
        #expect(throws: ChannelError.self) { while taken < 100_000 { _ = try files.receive(.fileStop, message); taken += 1 } }
        #expect(taken > 1000)
        stuck.signal(); files.close(); v.close(); h.close()
    }

    /// Someone who says "got it" without ever reading would make us read the whole film into memory.
    @Test func confirmingWithoutReadingIsCutOff() async throws {
        let (v, h) = try await pair()
        let viewer = try End(v, isHost: false).listen()
        let film = try temporaryFolder().appending(path: "film.mov"), size: UInt64 = 400_000_000
        FileManager.default.createFile(atPath: film.path, contents: nil)
        let handle = try FileHandle(forWritingTo: film); try handle.truncate(atOffset: size); try handle.close()
        viewer.files.send([film])
        #expect(try await h.receive().type == .fileOffer)
        for bytes in stride(from: 0, to: size - 65_536, by: 65_536) { try h.send(.fileAck, json: FileAck(id: 1, bytes: bytes)) }
        let end = try await viewer.finished()
        // How far it got says nothing about memory: after the cut nothing more is kept, but a busy Mac takes a moment to notice.
        #expect(end.state == .stopped(.disconnected))
        h.close()
    }

    @Test func onlySoMuchWaitsToLeave() {
        let backlog = Backlog(), piece = 1 << 20
        var kept = 0
        while kept < 1000, backlog.add(piece) { kept += 1 }
        #expect(kept == Backlog.most / piece + 1)
        #expect(!backlog.add(1))
        backlog.left(piece)
        #expect(backlog.add(1))
    }

    @Test func whoStopsAnsweringIsGivenUpOn() async throws {
        let (v, h) = try await pair()
        let limit = Duration.milliseconds(300), viewer = try End(v, isHost: false, stallTime: limit).listen()
        viewer.files.send([try emptyFile(4_000_000)])
        #expect(try await h.receive().type == .fileOffer)
        var answered = ContinuousClock.now
        try h.send(.fileAck, json: FileAck(id: 1, bytes: 0))
        while try await h.receive().type != .fileData {}
        // Slow is fine: all of these together take twice the limit. On a slow machine one of them alone may take longer, and then giving up is right.
        for bytes in stride(from: 65_536, through: 6 * 65_536, by: 65_536) as StrideThrough<UInt64> {
            try await Task.sleep(for: .milliseconds(100))
            let now = ContinuousClock.now
            try h.send(.fileAck, json: FileAck(id: 1, bytes: bytes))
            try await until { viewer.last.map { $0.bytes == bytes || $0.state != .moving } ?? false }
            guard viewer.last?.state == .moving else { break }
            answered = now
        }
        #expect(try await viewer.finished().state == .stopped(.stalled))
        // At whatever speed: never sooner than this after an answer that arrived.
        #expect(try #require(viewer.whenOver) - answered >= limit)
        v.close(); h.close()
    }

    @Test func moreThanWasOfferedClosesTheConnection() async throws {
        let item = [FileOffer.Item(path: ["a"], size: 10)]
        func closes(_ comment: Comment, isHost: Bool = true, _ act: (SecureChannel) throws -> Void) async throws {
            let (v, h) = try await pair()
            let end = try End(isHost ? h : v, isHost: isHost).listen(), other = isHost ? v : h
            try act(other)
            while let _ = try? await other.receive() {}   // returns only when the connection is closed
            #expect(end.saved.isEmpty, comment)
        }
        func data(_ id: UInt8, _ count: Int) -> Data { Data([0, 0, 0, id]) + Data(count: count) }
        try await closes("more bytes") { try $0.send(.fileOffer, json: FileOffer(id: 1, items: item)); try $0.send(.fileData, data(1, 11)) }
        try await closes("a second offer") { try $0.send(.fileOffer, json: FileOffer(id: 1, items: item)); try $0.send(.fileOffer, json: FileOffer(id: 3, items: item)) }
        try await closes("the other side's id") { try $0.send(.fileOffer, json: FileOffer(id: 2, items: item)) }
        try await closes("a host that wasn't asked", isHost: false) { try $0.send(.fileOffer, json: FileOffer(id: 2, items: item)) }
    }

    @Test func confirmingWhatWasNeverSentClosesTheConnection() async throws {
        let (v, h) = try await pair()
        let viewer = try End(v, isHost: false).listen()
        let file = try temporaryFolder().appending(path: "a.bin")
        try noise(1000).write(to: file)
        viewer.files.send([file])
        #expect(try await h.receive().type == .fileOffer)
        try h.send(.fileAck, json: FileAck(id: 1, bytes: 1000))
        while let _ = try? await h.receive() {}
        #expect(try await viewer.finished().state == .stopped(.disconnected))
    }

    @Test func namesCannotPretend() {
        #expect(FileTransfers.safe("Photo\u{202E}gpj.exe") == "Photo_gpj.exe")
        #expect(FileTransfers.safe("a\nb\u{7F}") == "a_b_")
        #expect(FileTransfers.safe("\u{FEFF}..") == "_.." && FileTransfers.safe("a\u{200B}b") == "a_b")
        #expect(FileTransfers.safe("Été 👨‍👩‍👧 .txt") == "Été 👨‍👩‍👧 .txt")
        #expect(FileTransfers.numbered("a.tar.gz", 2) == "a.tar 2.gz")
        #expect(FileTransfers.numbered("folder", 3) == "folder 3")
        for name in [String(repeating: "n", count: 251) + ".txt", String(repeating: "🏝️", count: 63) + ".é", "a." + String(repeating: "x", count: 253), String(repeating: "x", count: 255)] {
            let next = FileTransfers.numbered(name, 12)
            #expect(next.utf16.count <= 255 && next.contains(" 12") && next != name)
        }
        #expect(FileTransfers.numbered(String(repeating: "n", count: 251) + ".txt", 2).hasSuffix("n 2.txt"))
    }

    @Test func thePaceFollowsTheLine() {
        var pace = FileTransfers.Pace(), sent: UInt64 = 0, now = ContinuousClock.now
        func round(_ delay: Duration) { sent += 65_536; pace.left(sent, at: now); now += delay; pace.confirmed(sent, at: now) }
        for _ in 0..<100 { round(.milliseconds(3)) }
        #expect(pace.window == FileTransfers.largestWindow)
        for _ in 0..<20 { round(.milliseconds(120)) }
        #expect(pace.window == FileTransfers.piece)
        for _ in 0..<5 { round(.milliseconds(3)) }
        #expect(pace.window == 6 * FileTransfers.piece)
    }

    /// On a line of about 40 Mbit a second, a key press must still get through quickly while a big file goes the same way.
    /// It counts what is on the line before the key press, because the time itself also says how busy this machine is.
    @Test func aBigFileDoesNotHoldUpTheKeyboard() async throws {
        var line: SlowStream!
        let (v, h) = try await pair { line = SlowStream($0, bytesPerSecond: 5_000_000); return line }
        let host = try End(h, isHost: true).listen()
        let viewer = try End(v, isHost: false)
        // Far more than leaves while this measures.
        let file = try emptyFile(400_000_000), answers = Counter()
        viewer.reader = Task {
            while let (type, payload) = try? await v.receive() {
                if type == .pong { answers.increment(); continue }
                _ = try? viewer.files.receive(type, payload)
            }
        }
        viewer.files.send([file])
        try await until { (host.last?.bytes ?? 0) > 1_000_000 }
        var waits: [Int] = []
        for number in 1...20 {
            waits.append(line.ahead)
            try v.send(.ping, Data("x".utf8))
            try await until { answers.value == number }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(host.last?.state == .moving, "still sending while we measured")
        waits.sort()
        print("bytes before a key press while sending: median \(waits[10]), worst \(waits[19])")
        #expect(waits[10] < 600_000, "120 ms on this line")
        // Measured. The rest of the file would only keep a busy computer waiting.
        viewer.files.cancel(1)
        #expect(try await host.finished().state == .stopped(.cancelled))
        #expect(host.saved.isEmpty)
        v.close()
    }
}

private func until(_ what: @Sendable () -> Bool, _ location: SourceLocation = #_sourceLocation) async throws {
    for _ in 0..<3000 { if what() { return }; try await Task.sleep(for: .milliseconds(5)) }
    Issue.record("never happened", sourceLocation: location)
    throw CancellationError()
}
