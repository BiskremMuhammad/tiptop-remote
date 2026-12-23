import Foundation
import Testing
@testable import RemoteKit

/// One end of a session: its files, and what it was told about them.
private final class End: @unchecked Sendable {
    let channel: SecureChannel, inbox: URL
    private(set) var files: FileTransfers!
    private let lock = NSLock()
    private var log: [FileProgress] = [], copies: [Int] = []
    var reader: Task<Void, Never>?

    init(_ channel: SecureChannel, isHost: Bool, free: UInt64 = .max, answerTime: DispatchTimeInterval = .seconds(10)) throws {
        self.channel = channel
        inbox = try temporaryFolder()
        files = FileTransfers(channel: channel, isHost: isHost, inbox: inbox, answerTime: answerTime, freeSpace: { _ in free },
                              onCopied: { [weak self] count, _ in self?.lock.withLock { self?.copies.append(count) } },
                              onChange: { [weak self] progress in self?.lock.withLock { self?.log.append(progress) } })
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
    var copied: Int? { lock.withLock { copies.last } }
    var saved: [String] { (try? FileManager.default.contentsOfDirectory(atPath: inbox.path).sorted()) ?? [] }

    func finished(_ comment: Comment? = nil, _ location: SourceLocation = #_sourceLocation) async throws -> FileProgress {
        for _ in 0..<1000 {
            if let last, last.state != .moving { return last }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record(comment ?? "never finished", sourceLocation: location)
        throw CancellationError()
    }
}

private func temporaryFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "tiptop-files-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

private func noise(_ count: Int) -> Data {
    var data = Data(count: count)
    data.withUnsafeMutableBytes { arc4random_buf($0.baseAddress, count) }
    return data
}

/// A narrow line: so many bytes a second, everything in order.
private final class SlowStream: ByteStream, @unchecked Sendable {
    private let inner: ByteStream, rate: Double
    private let queue = DispatchQueue(label: "slow")
    init(_ inner: ByteStream, bytesPerSecond: Double) { self.inner = inner; rate = bytesPerSecond }
    func send(_ data: Data) { queue.async { [self] in Thread.sleep(forTimeInterval: Double(data.count) / rate); inner.send(data) } }
    func receive(exactly count: Int) async throws -> Data { try await inner.receive(exactly: count) }
    func close() { inner.close() }
}

@Suite(.serialized) struct FileTests {
    private func pair(slow: Double? = nil) async throws -> (viewer: SecureChannel, host: SecureChannel) {
        let (near, far) = try await connectedPair()
        async let v = SecureChannel.connect(over: slow.map { SlowStream(near, bytesPerSecond: $0) } ?? near)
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
        for file in ["Été 🏝️/video.mov", "Été 🏝️/empty.txt", "note.txt"] {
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
        viewer.files.fetch()
        try await until { viewer.saved == ["a.bin"] }
        try await until { if case .done(let urls)? = viewer.last?.state { urls.map(\.lastPathComponent) == ["a.bin"] } else { false } }
        try await Task.sleep(for: .milliseconds(50))
        viewer.files.fetch()
        try await until { viewer.saved == ["a 2.bin", "a.bin"] }
        host.files.copied([])
        try await until { viewer.copied == 0 }
        viewer.files.fetch()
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
        viewer.files.send([URL(filePath: "/Applications/Some.app")])
        try await until { viewer.last?.state == .stopped(.isApp) }
        h.close()
    }

    /// Somebody is still writing the file: better nothing than a broken copy.
    @Test func aFileThatShrinksIsNotSent() async throws {
        let (v, h) = try await pair(slow: 2_000_000)
        let viewer = try End(v, isHost: false).listen(), host = try End(h, isHost: true).listen()
        let file = try temporaryFolder().appending(path: "big.bin")
        try noise(10_000_000).write(to: file)
        viewer.files.send([file])
        try await until { (host.last?.bytes ?? 0) > 200_000 }
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: 100); try handle.close()
        #expect(try await viewer.finished().state == .stopped(.failed))
        #expect(try await host.finished().state == .stopped(.failed))
        #expect(host.saved.isEmpty)
        viewer.channel.close()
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
        #expect(host.last == nil && host.saved.isEmpty)
        v.close()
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
        #expect(FileTransfers.safe("Été 👨‍👩‍👧 .txt") == "Été 👨‍👩‍👧 .txt")
        #expect(FileTransfers.numbered("a.tar.gz", 2) == "a.tar 2.gz")
        #expect(FileTransfers.numbered("folder", 3) == "folder 3")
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
    @Test func aBigFileDoesNotHoldUpTheKeyboard() async throws {
        let (v, h) = try await pair(slow: 5_000_000)
        let host = try End(h, isHost: true).listen()
        let viewer = try End(v, isHost: false)
        let file = try temporaryFolder().appending(path: "big.bin")
        try noise(9_000_000).write(to: file)
        let times = Times()
        viewer.reader = Task {
            while let (type, payload) = try? await v.receive() {
                if type == .pong { times.add(ContinuousClock.now); continue }
                _ = try? viewer.files.receive(type, payload)
            }
        }
        viewer.files.send([file])
        try await until { (host.last?.bytes ?? 0) > 1_000_000 }
        var waits: [Duration] = []
        for number in 1...20 {
            let start = ContinuousClock.now
            try v.send(.ping, Data("x".utf8))
            try await until { times.all.count == number }
            waits.append(times.all[number - 1] - start)
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(host.last?.state == .moving, "still sending while we measured")
        waits.sort()
        print("key press while sending: median \(waits[10]), worst \(waits[19])")
        #expect(waits[10] < .milliseconds(120))
        #expect(try await host.finished().state != .stopped(.failed))
        #expect(host.saved == ["big.bin"])
        v.close()
    }
}

private final class Times: @unchecked Sendable {
    private let lock = NSLock(); private var times: [ContinuousClock.Instant] = []
    var all: [ContinuousClock.Instant] { lock.withLock { times } }
    func add(_ time: ContinuousClock.Instant) { lock.withLock { times.append(time) } }
}

private func until(_ what: @Sendable () -> Bool, _ location: SourceLocation = #_sourceLocation) async throws {
    for _ in 0..<3000 { if what() { return }; try await Task.sleep(for: .milliseconds(5)) }
    Issue.record("never happened", sourceLocation: location)
    throw CancellationError()
}
