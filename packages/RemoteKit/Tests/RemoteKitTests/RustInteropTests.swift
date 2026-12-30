import CryptoKit
import Foundation
import Network
import os
import Testing
@testable import RemoteKit

/// Swift against the Rust engine (`packages/engine`) over TCP, each as host and as viewer.
/// Needs `cargo build -p tiptop-engine --example peer`, and is skipped without it.
@Suite(.enabled(if: RustPeer.program != nil, "Build the Rust side first: cargo build -p tiptop-engine --example peer"), .timeLimit(.minutes(1)))
struct RustInteropTests {
    let mine = SoftwareKey(), myDevice = SoftwareKey(), theirs = SoftwareKey(), theirDevice = SoftwareKey()

    // MARK: Swift opens Rust

    @Test func swiftUnlocksRust() async throws {
        let rust = try RustPeer(scenario(knowsMe: true))
        let (channel, peer) = try await open(rust, hosts: knowingRust())
        #expect(peer.key == theirs.publicKey)
        try await exchangeEverything(channel)
        #expect(try await rust.report().opened == "Swift")
    }

    @Test func swiftPairsWithRust() async throws {
        let hosts = try temporaryStore(), codes = Codes(), pin = try temporaryPINs("246810", by: mine)
        let rust = try RustPeer(scenario(agrees: true))
        let (channel, peer) = try await open(rust, hosts: hosts, pin: pin, confirmCode: { codes.add($1); return true })
        try await exchangeEverything(channel)
        let report = try await rust.report()
        #expect(codes.all == [report.code] && peer.name == "Rust")
        #expect(report.peers.first?.key == mine.publicKey && report.peers.first?.deviceKey == myDevice.publicKey)
        #expect(hosts.peer(withKey: theirs.publicKey)?.look == "desktop")
        // The PIN crossed over without losing a bit, its date included.
        #expect(report.pin == pin.record)
    }

    @Test func swiftOpensRustWithThePIN() async throws {
        let pin = try temporaryPINs("246810"), answers = Codes()
        let rust = try RustPeer(scenario(knowsMe: true, pin: pin.record))
        let (channel, _) = try await open(rust, key: Dismissed(publicKey: mine.publicKey), hosts: knowingRust(), pin: pin, askPIN: { _, question in
            answers.add("\(question)")
            return .pin(answers.all.count == 1 ? "111111" : "246810")
        })
        try await exchangeEverything(channel)
        #expect(answers.all == ["first", "wrong(left: 4)"])
        #expect(try await rust.report().opened == "Swift")
    }

    @Test func rustRefusesSwift() async throws {
        let stranger = try RustPeer(scenario())
        await expectRefusal(.unknownDevice) { _ = try await open(stranger, hosts: knowingRust()) }
        #expect(try await stranger.report().error == "Denied { reason: UnknownDevice }")

        let closed = try RustPeer(scenario(agrees: false))
        await expectRefusal(.pairingClosed) { _ = try await open(closed, hosts: temporaryStore(), confirmCode: { _, _ in true }) }

        let impostor = SoftwareKey(), careful = try RustPeer(scenario(knowsMe: true))
        await expectRefusal(.badSignature) { _ = try await open(careful, key: Impostor(publicKey: mine.publicKey, own: impostor), hosts: knowingRust()) }

        let pin = try temporaryPINs("246810"), locked = try RustPeer(scenario(knowsMe: true, pin: pin.record))
        await expectRefusal(.pinLocked) {
            _ = try await open(locked, key: Dismissed(publicKey: mine.publicKey), hosts: knowingRust(), pin: pin, askPIN: { _, _ in .pin("000000") })
        }
        #expect(try await locked.report().error == "Denied { reason: PinLocked }")
    }

    // MARK: Rust opens Swift

    @Test func rustUnlocksSwift() async throws {
        let (rust, channel, peer) = try await opened(by: scenario(knowsMe: true), devices: knowingRust())
        #expect(peer.name == "Known")
        try await exchangeEverything(channel)
        #expect(try await rust.report().opened == "Swift")
    }

    @Test func rustPairsWithSwift() async throws {
        // Rust set it, and gets it back: it takes over nobody else's from a computer paired by hand.
        let devices = try temporaryStore(), codes = Codes(), pin = try temporaryPINs("246810", by: theirs)
        let (rust, channel, peer) = try await opened(by: scenario(agrees: true), devices: devices, pin: pin) { codes.add($0.code); return true }
        #expect(peer.name == "Rust" && devices.peer(withKey: theirs.publicKey)?.deviceKey == theirDevice.publicKey)
        try await exchangeEverything(channel)
        let report = try await rust.report()
        #expect(codes.all == [report.code] && report.peers.first?.key == mine.publicKey)
        #expect(report.pin == pin.record)
    }

    @Test func rustOpensSwiftWithThePIN() async throws {
        let pin = try temporaryPINs("246810")
        let (rust, channel, _) = try await opened(by: scenario(knowsMe: true, pin: pin.record, typed: ["111111", "246810"]), devices: knowingRust(), pin: pin)
        try await exchangeEverything(channel)
        #expect(try await rust.report().asked == 2)
    }

    @Test func swiftRefusesRust() async throws {
        #expect(try await refused(scenario(knowsMe: true), devices: temporaryStore()) == "Denied { reason: UnknownDevice }")
        #expect(try await refused(scenario(agrees: true), devices: temporaryStore()) == "Denied { reason: PairingClosed }")
        let pin = try temporaryPINs("246810"), wrong = Array(repeating: "000000", count: 5)
        #expect(try await refused(scenario(knowsMe: true, pin: pin.record, typed: wrong), devices: knowingRust(), pin: pin) == "Denied { reason: PinLocked }")
    }

    /// Rust's PIN, made there, must open Swift too: the biometric carries it over, then Rust types it.
    @Test func aNewerPINFromRustReplacesSwifts() async throws {
        let old = try temporaryPINs(), new = try PINRecord.pretend("222222", by: theirs.key)
        try old.pretend(.pretend("111111", changed: .now.addingTimeInterval(-60)))
        let (rust, channel, _) = try await opened(by: scenario(knowsMe: true, pin: new), devices: knowingRust(), pin: old)
        try await exchangeEverything(channel)
        #expect(try await rust.report().pin == new && old.record == new)
    }

    /// A third device set the PIN. Whoever has that one on the account's list takes it over from the other side.
    @Test(arguments: [true, false]) func aPINFromAThirdDeviceCrossesOnlyWithTheAccount(isListed: Bool) async throws {
        let third = SoftwareKey(), record = try PINRecord.pretend("246810", by: third.key)
        let account = [mine.publicKey, theirs.publicKey] + (isListed ? [third.publicKey] : [])
        func listed(_ change: (inout RustPeer.Scenario) -> Void = { _ in }) -> RustPeer.Scenario { var one = scenario(knowsMe: true); one.account = account; change(&one); return one }

        // From Swift's viewer to Rust's host, and from Rust's host to Swift's viewer.
        let host = try RustPeer(listed()), full = try temporaryPINs()
        try full.pretend(record)
        let (first, _) = try await open(host, hosts: knowingRust(), pin: full)
        try await exchangeEverything(first)
        #expect(try await host.report().pin == (isListed ? record : nil))
        let from = try RustPeer(listed { $0.pin = record }), empty = try temporaryPINs(), known = AccountKeys()
        known.become(account)
        let (second, _) = try await open(from, hosts: knowingRust(), accountKeys: known, pin: empty)
        try await exchangeEverything(second)
        #expect(try await from.report().opened == "Swift" && empty.record == (isListed ? record : nil))

        // From Rust's viewer to Swift's host, and back the other way.
        let devices = try temporaryStore(), onSwift = try temporaryPINs()
        try devices.matchAccount(account.map { Peer(key: $0, name: "Listed") })
        let (viewer, channel, _) = try await opened(by: listed { $0.pin = record }, devices: devices, pin: onSwift)
        try await exchangeEverything(channel)
        #expect(try await viewer.report().opened == "Swift" && onSwift.record == (isListed ? record : nil))
        let (taker, fourth, _) = try await opened(by: listed(), devices: devices, pin: full)
        try await exchangeEverything(fourth)
        #expect(try await taker.report().pin == (isListed ? record : nil))
    }

    /// Real HEVC from the Mac's encoder into the Rust viewer session. Its confirmations must keep the pictures coming.
    @Test func rustWatchesSwiftsScreen() async throws {
        let (rust, channel, _) = try await opened(by: scenario(knowsMe: true, pictures: 20), devices: knowingRust())
        let sender = VideoSender(encoder: try VideoEncoder(width: 640, height: 360), channel: channel)
        let drawing = Task {
            var shade: UInt8 = 0
            while !Task.isCancelled { shade &+= 3; sender.submit(VideoTests().picture(640, 360, shade: shade)); try await Task.sleep(for: .milliseconds(8)) }
        }
        while let (type, payload) = try? await channel.receive() {
            switch type {
            case .videoAck: sender.confirm(try payload.decoded(as: VideoAck.self).sequence)
            case .ping: try channel.send(.pong, payload)
            default: Issue.record("unexpected \(type)")
            }
        }
        drawing.cancel()
        #expect(try await rust.report().bytes ?? 0 > 0)
    }

    /// The Rust host session: pictures come in order, input gets through, and a ping is answered.
    @Test func swiftWatchesRustsScreen() async throws {
        // Only the newest picture is ever sent. Beside other tests a few would all be over before ten of them could arrive.
        let rust = try RustPeer(scenario(knowsMe: true, pictures: 2000))
        let (channel, _) = try await open(rust, hosts: knowingRust())
        try channel.send(.ping, Data("stamp".utf8))
        try channel.send(.pointer, json: Pointer(x: 0.5, y: 1))
        try channel.send(.key, json: Key(usage: 4, down: true, isRepeat: false, modifiers: .command))
        try channel.send(.text, json: Typed(text: "é مرحبا 🙂\u{1B}"))
        var configured = false, last: UInt32 = 0, heard: Set<String> = []
        while last < 10 || heard.count < 2 {
            let (type, payload) = try await channel.receive()
            switch type {
            case .videoConfig: configured = try payload.decoded(as: VideoConfig.self).parameterSets == [Data([1]), Data([2]), Data([3])]
            case .videoFrame:
                let frame = try #require(VideoFrame(payload: payload))
                #expect(configured && frame.sequence == last + 1 && frame.isKeyframe == (last == 0) && frame.data.count == 5)
                last = frame.sequence
                try channel.send(.videoAck, json: VideoAck(sequence: last))
            case .clipboard: heard.insert(try payload.decoded(as: Clipboard.self).text)
            case .pong: heard.insert(String(decoding: payload, as: UTF8.self))
            default: Issue.record("unexpected \(type)")
            }
        }
        #expect(heard == ["from Rust", "stamp"])
        channel.close()
        #expect(try await rust.report().input == ["Pointer { x: 0.5, y: 1.0, display: None }", "Key { usage: 4, down: true, is_repeat: false, modifiers: 8 }", "typed é مرحبا 🙂", "ReleaseAll"])
    }

    // MARK: Files

    /// A folder with everything that can go wrong in a name, a list long enough for two parts, and a file of several windows.
    @Test(arguments: [true, false]) func filesGoBothWays(rustIsViewer: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "tiptop-interop-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        func folder(_ name: String) throws -> URL {
            let url = root.appending(path: name, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        let trip = try folder("from/Été 🏝️"), one = root.appending(path: "from/one.bin"), swiftInbox = try folder("swift"), rustInbox = try folder("rust")
        _ = try folder("from/Été 🏝️/nothing here")
        let big = Data((0..<9_000_001).map { UInt8(truncatingIfNeeded: $0 &* 31 >> 3) })
        try big.write(to: trip.appending(path: "big.bin"))
        try Data([1, 2, 3]).write(to: one)
        for number in 0..<1500 { try Data("x".utf8).write(to: trip.appending(path: "a file with quite a long name \(number)")) }

        let known = RustPeer.Files(inbox: rustInbox, send: trip, copied: trip)
        let rust: RustPeer, channel: SecureChannel
        if rustIsViewer { (rust, channel, _) = try await opened(by: scenario(knowsMe: true, files: known), devices: knowingRust()) } else {
            rust = try RustPeer(scenario(knowsMe: true, files: known))
            (channel, _) = try await open(rust, hosts: knowingRust())
        }
        let ended = Codes(), copies = Codes(), shown = OSAllocatedUnfairLock<UInt32>(initialState: 0)
        let files = FileTransfers(channel: channel, isHost: rustIsViewer, inbox: swiftInbox, onCopied: { id, count, name in shown.withLock { $0 = id }; copies.add("\(name) \(count)") }, onChange: {
            switch $0.state {
            case .moving: break
            case .done: ended.add("\($0.isSending ? "sent" : "got") \($0.name)")
            case .stopped(let why): ended.add("\(why)")
            }
        })
        let reader = Task {
            while let (type, payload) = try? await channel.receive() {
                switch type {
                case .ping: try channel.send(.pong, payload)
                case .videoFrame: try channel.send(.videoAck, json: VideoAck(sequence: try #require(VideoFrame(payload: payload)).sequence))
                case .videoConfig, .videoAck, .keyframeRequest: break
                default:
                    // Nobody reads what this task throws.
                    do { #expect(try files.receive(type, payload), "unexpected \(type)") } catch { Issue.record(error); throw error }
                }
            }
        }
        // Without a picture, the one that views gives up after 15 seconds.
        let screen = rustIsViewer ? VideoSender(encoder: try VideoEncoder(width: 640, height: 360), channel: channel) : nil
        defer { withExtendedLifetime(screen) {} }
        screen?.submit(VideoTests().picture(640, 360, shade: 90))
        func wait(_ what: () -> Bool) async throws {
            for _ in 0..<2000 where !what() { try await Task.sleep(for: .milliseconds(10)) }
            try #require(what(), "\(ended.all)")
        }
        if rustIsViewer { files.copied([one]) } else {
            files.send([one])
            try await wait { copies.all.first == "Été 🏝️ 1" }
            files.fetch(shown.withLock { $0 })
        }
        try await wait { Set(ended.all).count == 2 }
        #expect(Set(ended.all) == ["got Été 🏝️", "sent one.bin"])
        #expect(try Data(contentsOf: swiftInbox.appending(path: "Été 🏝️/big.bin")) == big)
        #expect(try FileManager.default.contentsOfDirectory(atPath: swiftInbox.appending(path: "Été 🏝️").path).count == 1502)
        #expect(try Data(contentsOf: rustInbox.appending(path: "one.bin")) == Data([1, 2, 3]))
        let left = try FileManager.default.contentsOfDirectory(atPath: rustInbox.path)
        #expect(left == ["one.bin"])
        channel.close(); files.close(); _ = await reader.result
        #expect(Set(try await rust.report().input ?? []) == ["sent Été 🏝️", "got one.bin"])
    }

    // MARK: Helpers

    struct Dismissed: SigningKey {
        let publicKey: Data
        func sign(_ message: Data, reason: String) async throws -> Data { throw IdentityError.cancelled }
    }
    struct Impostor: SigningKey {
        let publicKey: Data, own: SoftwareKey
        func sign(_ message: Data, reason: String) async throws -> Data { try await own.sign(message, reason: reason) }
    }

    func scenario(knowsMe: Bool = false, agrees: Bool = false, pin: PINRecord? = nil, typed: [String]? = nil, pictures: Int? = nil, files: RustPeer.Files? = nil) -> RustPeer.Scenario {
        .init(secret: theirs.key.rawRepresentation, deviceSecret: theirDevice.key.rawRepresentation, id: Peer.id(of: mine.publicKey),
              peers: knowsMe ? [.init(key: mine.publicKey, name: "Swift", added: 0, deviceKey: myDevice.publicKey)] : [],
              pin: pin, typed: typed, agrees: agrees, pictures: pictures, files: files)
    }
    func knowingRust() throws -> PeerStore {
        let store = try temporaryStore()
        _ = try store.trust(key: theirs.publicKey, name: "Known", deviceKey: theirDevice.publicKey)
        return store
    }

    func open(_ rust: RustPeer, key: (any SigningKey)? = nil, hosts: PeerStore, accountKeys: AccountKeys = .init(), pin: PINStore? = nil,
              askPIN: @escaping @Sendable (String, PINQuestion) async -> PINAnswer = { _, _ in .cancel },
              confirmCode: (@Sendable (String, String) async -> Bool)? = nil) async throws -> (SecureChannel, Peer) {
        let stream = NetworkStream(localCall(try await rust.port()))
        try await stream.start()
        let viewer = ViewerAuthenticator(key: key ?? mine, deviceKey: myDevice, name: "Swift", hosts: hosts, accountKeys: accountKeys, pin: try pin ?? temporaryPINs(),
                                         wallpapers: nil, timeout: .seconds(10), askPIN: askPIN, confirmCode: confirmCode ?? { _, _ in false })
        return try await viewer.authenticate(stream, picked: confirmCode == nil ? .known(theirs.publicKey, name: "Known") : .new(id: Peer.id(of: theirs.publicKey)))
    }
    func expectRefusal(_ reason: DenialReason, sourceLocation: SourceLocation = #_sourceLocation, _ work: () async throws -> Void) async {
        await #expect(sourceLocation: sourceLocation) { try await work() } throws: { if case AuthError.denied(reason) = $0 { true } else { false } }
    }

    func host(_ devices: PeerStore, _ pin: PINStore?, approve: @escaping @Sendable (HostAuthenticator.PairingPrompt) async -> Bool?) throws -> HostAuthenticator {
        HostAuthenticator(key: mine, name: "Swift", devices: devices, pin: try pin ?? temporaryPINs(), timeout: .seconds(10), approve: approve)
    }
    func opened(by scenario: RustPeer.Scenario, devices: PeerStore, pin: PINStore? = nil,
                approve: @escaping @Sendable (HostAuthenticator.PairingPrompt) async -> Bool? = { _ in nil }) async throws -> (RustPeer, SecureChannel, Peer) {
        let (rust, stream) = try await RustPeer.connecting(scenario)
        let (channel, peer) = try await host(devices, pin, approve: approve).authenticate(stream)
        return (rust, channel, peer)
    }
    /// What Rust says about being refused.
    func refused(_ scenario: RustPeer.Scenario, devices: PeerStore, pin: PINStore? = nil) async throws -> String? {
        let (rust, stream) = try await RustPeer.connecting(scenario)
        await #expect(throws: AuthError.self) { _ = try await host(devices, pin, approve: { _ in nil }).authenticate(stream) }
        return try await rust.report().error
    }

    /// Sends one of everything. Rust reads each into its own type, writes it again and sends it back.
    func exchangeEverything(_ channel: SecureChannel) async throws {
        func trip<T: Codable>(_ type: MessageType, _ message: T) async throws {
            try channel.send(type, json: message)
            let answer = try await channel.receive()
            #expect(answer.type == type)
            // Compared as text, because most messages aren't Equatable.
            let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
            #expect(try encoder.encode(answer.payload.decoded(as: T.self)) == encoder.encode(message))
        }
        try await trip(.videoConfig, VideoConfig(codec: "hevc", width: 3024, height: 1964, parameterSets: [Data([1]), Data([0xff, 0xfe, 0xfb]), Data(count: 40)]))
        try await trip(.videoAck, VideoAck(sequence: .max))
        try await trip(.pointer, Pointer(x: 0.1 + 0.2, y: 1))
        try await trip(.button, Button(x: 0, y: 0.5, button: 2, down: true, clicks: 2, modifiers: [.shift, .command]))
        try await trip(.scroll, Scroll(dx: -0.25, dy: 1e-9, precise: true, modifiers: []))
        let second = try #require(DisplayID(.max))
        try await trip(.videoConfig, VideoConfig(codec: "hevc", width: 2, height: 2, parameterSets: [Data([1])], display: second))
        try await trip(.pointer, Pointer(x: 0, y: 1, display: second))
        try await trip(.button, Button(x: 0, y: 0.5, button: 0, down: false, clicks: 1, modifiers: [], display: second))
        try await trip(.scroll, Scroll(dx: 0, dy: 1, precise: false, modifiers: [], display: second))
        try await trip(.displays, Displays(displays: [Display(id: second, x: -5, y: 0, width: 2, height: 3)]))
        try await trip(.showDisplay, ShowDisplay(id: second))
        try await trip(.previewRequest, PreviewRequest(id: second))
        try await trip(.key, Key(usage: 0xE3, down: false, isRepeat: true, modifiers: [.function, .capsLock]))
        try await trip(.clipboard, Clipboard(text: "héllo \"/\\\n 👋 \u{0}\u{2028}"))
        // Far over the limit for strangers, so both sides must have raised it.
        let frame = VideoFrame(sequence: 7, isKeyframe: true, data: Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0) }))
        try channel.send(.videoFrame, frame.payload)
        #expect(try await channel.receive().payload == frame.payload)
        try channel.send(.releaseAll)
        #expect(try await channel.receive().type == .releaseAll)
    }
}

/// `packages/engine/examples/peer.rs`, running in its own process.
final class RustPeer: @unchecked Sendable {
    struct Known: Codable { var key: Data, name: String, added: Int, deviceKey: Data? }
    struct Scenario: Encodable {
        var port: UInt16?
        var secret: Data, deviceSecret: Data, id: String, peers: [Known], pin: PINRecord?, typed: [String]?, agrees: Bool, pictures: Int?, files: Files?
        /// The viewer keys on Rust's account list.
        var account: [Data] = []
    }
    /// `send` goes to Swift by itself. `copied` can be fetched there, when Rust is the host.
    struct Files: Encodable { var inbox: URL, send: URL, copied: URL
        func encode(to encoder: any Encoder) throws { try ["inbox": inbox.path, "send": send.path, "copied": copied.path].encode(to: encoder) }
    }
    struct Report: Decodable {
        var opened, error, code: String?
        var asked: Int
        var pin: PINRecord?
        var peers: [Known]
        var bytes: Int?
        var input: [String]?
    }

    static let program = {
        guard let path = ProcessInfo.processInfo.environment["TIPTOP_ENGINE_PEER"] else { return example("peer") }
        return FileManager.default.isExecutableFile(atPath: path) ? URL(filePath: path) : nil
    }()
    /// The newest one built from this copy of the repository, wherever cargo was told to put it. One from another copy would test other code.
    static func example(_ name: String) -> URL? {
        let told = ProcessInfo.processInfo.environment["CARGO_TARGET_DIR"].map { [URL(filePath: $0)] }
        let caches = URL.homeDirectory.appending(path: "Library/Caches/Tiptop"), repository = URL(filePath: #filePath).appending(path: "../../../../..").standardized
        let targets = told ?? [caches.appending(path: "cargo-\(repository.lastPathComponent)"), repository.appending(path: "target")]
        func built(_ file: URL) -> Date? { try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date }
        return targets.flatMap { target in ["debug", "release"].map { target.appending(path: "\($0)/examples/\(name)") } }
            .filter { built($0) != nil }.max { built($0)! < built($1)! }
    }

    private let process = Process(), output = Pipe()

    init(_ scenario: Scenario) throws {
        let input = Pipe()
        process.executableURL = Self.program
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        try input.fileHandleForWriting.write(contentsOf: JSONEncoder().encode(scenario) + Data("\n".utf8))
    }
    deinit { if process.isRunning { process.terminate() } }

    /// Starts it as a viewer, and returns the connection it makes.
    static func connecting(_ scenario: Scenario) async throws -> (RustPeer, NetworkStream) {
        let listener = try localListener(NetworkStream.parameters)
        let (incoming, feed) = AsyncStream.makeStream(of: NWConnection.self)
        listener.newConnectionHandler = { feed.yield($0) }
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { state in
                if case .ready = state { continuation.resume(returning: listener.port!.rawValue) }
                if case .failed(let error) = state { continuation.resume(throwing: error) }
            }
            listener.start(queue: .global())
        }
        defer { listener.stateUpdateHandler = nil; listener.cancel() }
        var scenario = scenario
        scenario.port = port
        let rust = try RustPeer(scenario), stream = NetworkStream(try #require(await incoming.first { _ in true }))
        try await stream.start()
        return (rust, stream)
    }

    /// Where it listens. The first thing it says when it is the host.
    func port() async throws -> NWEndpoint.Port {
        struct Listening: Decodable { var port: UInt16 }
        return try #require(NWEndpoint.Port(rawValue: try await line().decoded(as: Listening.self).port))
    }
    /// What happened, once it is over.
    func report() async throws -> Report { try await line().decoded() }

    /// Reading can't be cancelled, but it ends with the process.
    private func line() async throws -> Data {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global().async { [output] in
                    var line = Data()
                    while let byte = try? output.fileHandleForReading.read(upToCount: 1), byte != Data("\n".utf8), !byte.isEmpty { line += byte }
                    continuation.resume(returning: line)
                }
            }
        } onCancel: { process.terminate() }
    }
}
