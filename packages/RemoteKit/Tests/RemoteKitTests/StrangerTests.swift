import CryptoKit
import Foundation
import Network
import os
import Testing
@testable import RemoteKit

/// What someone who proved nothing, or a dishonest server, can make us hold or do.
@Suite(.timeLimit(.minutes(1))) struct StrangerTests {
    /// Our end of a relay, and the raw connection of whoever is at the other one.
    private func relay() async throws -> (RelayStream, NWConnection) {
        let options = NWProtocolWebSocket.Options(), parameters = NWParameters.tcp
        options.maximumMessageSize = 1 << 20
        parameters.defaultProtocolStack.applicationProtocols.insert(options, at: 0)
        let listener = try localListener(parameters)
        let (incoming, feed) = AsyncStream.makeStream(of: NWConnection.self)
        listener.newConnectionHandler = { $0.start(queue: .global()); feed.yield($0) }
        listener.start(queue: .global())
        while listener.port?.rawValue ?? 0 == 0 { try await Task.sleep(for: .milliseconds(5)) }
        let near = RelayStream(URLSession.shared.webSocketTask(with: URL(string: "ws://127.0.0.1:\(listener.port!.rawValue)")!))
        return (near, try #require(try await within("the connection") { await incoming.first { _ in true } }))
    }
    private var binary: NWConnection.ContentContext { .init(identifier: "b", metadata: [NWProtocolWebSocket.Metadata(opcode: .binary)]) }
    private func send(_ data: Data, on far: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            far.send(content: data, contentContext: binary, completion: .contentProcessed { error in
                if let error { done.resume(throwing: error) } else { done.resume() }
            })
        }
    }

    private final class Caller: ByteStream, @unchecked Sendable {
        var isClosed = false
        func send(_ data: Data) {}
        func receive(exactly count: Int) async throws -> Data { throw StreamError.closed }
        func close() { isClosed = true }
    }

    @Test func theOldestGivesWayAndSomebodyTypingThePINLast() {
        var door = Strangers()
        let some = (0..<5).map { _ in Caller() }
        for caller in some[..<3] { door.add(caller, from: "a") }
        door.isTypingPIN(some[0], device: Data([0]))
        door.add(some[3], from: "a")
        #expect(some.map(\.isClosed) == [false, true, false, false, false])
        for (index, caller) in [some[2], some[3]].enumerated() { door.isTypingPIN(caller, device: Data([UInt8(index + 1)])) }
        door.add(some[4], from: "a")
        #expect(some.map(\.isClosed) == [true, true, false, false, false], "When all of them type, the oldest")
        door.remove(some[2])
        door.add(Caller(), from: "a")
        #expect(!some[3].isClosed)
    }

    /// A stolen device that asks for the PIN again and again has one place, and the others come in.
    @Test func oneDeviceHasOnePlaceForTypingThePIN() {
        var door = Strangers()
        let stolen = (0..<3).map { _ in Caller() }, owner = Caller()
        for caller in stolen { door.add(caller, from: "relay"); door.isTypingPIN(caller, device: Data([1])) }
        #expect(stolen.map(\.isClosed) == [true, true, false])
        door.add(owner, from: "relay")
        door.isTypingPIN(owner, device: Data([2]))
        #expect(!owner.isClosed && !stolen[2].isClosed)
    }

    @Test func aDeviceThatIsRemovedWhileItWaitsIsClosedAtOnce() throws {
        var door = Strangers()
        let devices = try temporaryStore(), gone = SoftwareKey().publicKey, stays = SoftwareKey().publicKey, callers = (0..<3).map { _ in Caller() }
        for key in [gone, stays] { _ = try devices.trust(key: key, name: "Phone") }
        for caller in callers { door.add(caller, from: "relay") }
        door.isTypingPIN(callers[0], device: gone)
        door.isTypingPIN(callers[1], device: stays)
        door.leaveUntrusted(devices)
        #expect(callers.allSatisfy { !$0.isClosed })
        try devices.remove(key: gone)
        door.leaveUntrusted(devices)
        #expect(callers.map(\.isClosed) == [true, false, false], "And whoever hasn't said who they are may go on")
    }

    @Test func aCrowdFromOneNetworkGivesWayFirst() {
        #expect(Strangers.crowd(["10.0.0.1", "2001:db8::1", "2001:db8::2", "10.0.0.2"]) == [1, 2])
        #expect(Strangers.crowd([]) == [])
        var door = Strangers()
        let alone = Caller(), crowd = (0..<15).map { _ in Caller() }
        door.add(alone, from: "10.0.0.1")
        for (index, caller) in crowd.enumerated() { door.add(caller, from: "2001:db8::\(index + 1)") }
        door.add(Caller(), from: "10.0.0.2")
        #expect(!alone.isClosed && crowd.map(\.isClosed) == [true] + Array(repeating: false, count: 14))
    }

    @Test func onlyALittleWaitsUntilTheOtherEndIsKnown() async throws {
        let (near, far) = try await relay(), piece = Data(repeating: 7, count: 64 * 1024)
        for _ in 0..<2 { try await send(piece, on: far) }
        #expect(try await near.receive(exactly: 100_000).count == 100_000)
        // Not waited for: once the connection is ended, the system sometimes never says what became of them.
        for _ in 0..<8 { far.send(content: piece, contentContext: binary, completion: .idempotent) }
        // All of it at once never comes, so this waits until it is over, and takes nothing out before.
        do { _ = try await near.receive(exactly: 10 * piece.count - 100_000); Issue.record("It kept everything"); return } catch {}
        var count = 0
        while (try? await near.receive(exactly: 1024)) != nil { count += 1024 }
        #expect(count < 256 * 1024, "It ended the connection instead of keeping everything")

        let (known, friend) = try await relay()
        known.allowLargeFrames()
        for _ in 0..<32 { try await send(piece, on: friend) }
        #expect(try await known.receive(exactly: 2 << 20).count == 2 << 20)
    }

    @Test func nothingIsReadAfterClosing() async throws {
        let (near, far) = try await relay()
        try await send(Data(repeating: 1, count: 1000), on: far)
        #expect(try await near.receive(exactly: 10).count == 10)
        let waiting = Task { try await near.receive(exactly: 100_000) }
        try await Task.sleep(for: .milliseconds(100))
        near.close()
        await #expect(throws: StreamError.self) { try await waiting.value }
        await #expect(throws: StreamError.self) { try await near.receive(exactly: 1) }
    }

    @Test func whatWasSentBeforeLeavingStillArrives() async throws {
        let (near, far) = try await relay()
        try await send(Data("denied".utf8), on: far)
        far.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .idempotent)
        try await Task.sleep(for: .milliseconds(300))
        #expect(try await near.receive(exactly: 6) == Data("denied".utf8))
        await #expect(throws: (any Error).self) { try await near.receive(exactly: 1) }
    }

    /// Messages from a newer version are skipped, but a stranger can't keep a computer busy with them.
    @Test func unknownMessagesFromAStrangerEndTheConnection() async throws {
        for (count, fits) in [(SecureChannel.mostSkipped, true), (SecureChannel.mostSkipped + 1, false)] {
            let (far, near) = try await connectedPair()
            async let accepting = SecureChannel.accept(over: near)
            let peer = try await RawPeer(far), host = try await accepting
            for _ in 0..<count { try peer.send(200) }
            try peer.send(MessageType.ping.rawValue)
            if fits { #expect(try await host.receive().type == .ping) } else { await #expect(throws: ChannelError.self) { try await host.receive() } }
        }
    }

    /// Speaks the protocol, but sends message types that don't exist.
    private final class RawPeer {
        private let stream: ByteStream, key: SymmetricKey
        private var counter: UInt64 = 0
        init(_ stream: ByteStream) async throws {
            self.stream = stream
            let mine = Curve25519.KeyAgreement.PrivateKey(), reveal = mine.publicKey.rawRepresentation + Data.random(32), header = Data("TTOP".utf8) + [1]
            let hello = header + Data(SHA256.hash(data: Data("tiptop commit v1".utf8) + reveal))
            stream.send(hello)
            let answer = try await stream.receive(exactly: 69)
            stream.send(reveal)
            let transcript = Data(SHA256.hash(data: Data("tiptop handshake v1".utf8) + hello + answer + reveal))
            let secret = try mine.sharedSecretFromKeyAgreement(with: .init(rawRepresentation: answer.dropFirst(5).prefix(32)))
            key = secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: transcript, sharedInfo: Data("tiptop viewer-to-host v1".utf8), outputByteCount: 32)
        }
        func send(_ type: UInt8) throws {
            let length = Data([0, 0, 0, 17]), nonce = try ChaChaPoly.Nonce(data: Data(count: 4) + withUnsafeBytes(of: counter.bigEndian) { Data($0) })
            let box = try ChaChaPoly.seal(Data([type]), using: key, nonce: nonce, authenticating: length)
            stream.send(length + box.ciphertext + box.tag)
            counter += 1
        }
    }

    @Test func anAnswerWithoutEndIsCutOff() async throws {
        let listener = try localListener(), chunk = Data(repeating: 0x20, count: 1 << 20)
        let sent = OSAllocatedUnfairLock(initialState: 0), hungUp = OSAllocatedUnfairLock(initialState: false)
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { _, _, _, _ in
                @Sendable func more() {
                    connection.send(content: chunk, completion: .contentProcessed { error in
                        if error == nil { sent.withLock { $0 += 1 }; more() } else { hungUp.withLock { $0 = true } }
                    })
                }
                connection.send(content: Data("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n\r\n".utf8), completion: .contentProcessed { _ in more() })
            }
        }
        listener.start(queue: .global())
        defer { listener.cancel() }
        while listener.port?.rawValue ?? 0 == 0 { try await Task.sleep(for: .milliseconds(5)) }
        let api = try #require(AccountServer(url: URL(string: "http://127.0.0.1:\(listener.port!.rawValue)")!))
        await #expect(throws: AccountError.server("tooLong")) { try await api.joins() }
        // What was on its way still arrives. Then sending fails, or the system never says what became of it: nothing more is taken for two seconds.
        var megabytes = sent.withLock { $0 }, still = ContinuousClock.now
        let started = still
        while !hungUp.withLock({ $0 }), ContinuousClock.now - still < .seconds(2), megabytes < 64, ContinuousClock.now - started < .seconds(20) {
            try await Task.sleep(for: .milliseconds(20))
            let now = sent.withLock { $0 }
            if now != megabytes { (megabytes, still) = (now, .now) }
        }
        #expect(hungUp.withLock { $0 } || ContinuousClock.now - still >= .seconds(2), "It hung up")
        #expect(megabytes < 64)
        print("megabytes taken before hanging up: \(megabytes)")
    }

    @Test func whatAComputerSaysAboutItsSystemCountsUntilItSaysSomethingElse() throws {
        let store = try temporaryStore(), key = SoftwareKey().publicKey
        _ = try store.trust(key: key, name: "By hand")
        for system in [HostSystem.mac, .windows, nil] {
            store.note(system: system, of: key)
            #expect(store.peer(withKey: key)?.system == system)
        }
        // Nobody gets on the list this way.
        store.note(system: .mac, of: SoftwareKey().publicKey)
        #expect(store.all.count == 1)
        // The account wins, also over what was there before.
        store.note(system: .mac, of: key)
        try store.matchAccount([Peer(key: key, name: "Listed", system: .linux)])
        store.note(system: .mac, of: key)
        store.note(system: nil, of: key)
        #expect(store.peer(withKey: key)?.system == .linux)
    }

    /// The account's list becomes the list of computers that can be opened, each with its system.
    @Test func aComputerOnTheAccountBringsItsSystem() throws {
        let device = SoftwareKey().publicKey, viewer = SoftwareKey().publicKey
        func record(_ platform: DeviceRecord.Platform) -> DeviceRecord { DeviceRecord(viewerKey: viewer, deviceKey: device, name: "Studio", platform: platform, look: "tower-cube") }
        let store = try temporaryStore()
        for (platform, system) in [(DeviceRecord.Platform.mac, HostSystem.mac), (.windows, .windows), (.linux, .linux)] {
            try store.matchAccount([record(platform)].compactMap(\.computer))
            let peer = try #require(store.peer(withKey: device))
            #expect(store.all.count == 1 && peer.system == system && peer.name == "Studio" && peer.look == "tower-cube" && peer.fromAccount == true)
        }
        #expect(record(.ios).computer == nil && record(.android).computer == nil)
    }

    /// Whatever stands there, the rest is still read.
    @Test func aStrangeSystemCountsAsMissing() throws {
        for (said, system) in [("", nil), (#","system":"linux""#, HostSystem.linux), (#","system":"windows""#, .windows), (#","system":"mac""#, .mac), (#","system":"beos""#, nil), (#","system":"Mac""#, nil),
                               (#","system":7"#, nil), (#","system":null"#, nil), (#","system":["mac"]"#, nil), (#","system":{"mac":true}"#, nil)] as [(String, HostSystem?)] {
            let peer: Peer = try Data(#"{"key":"AQ==","name":"Air","added":0,"look":"laptop-slim","fromAccount":true\#(said)}"#.utf8).decoded()
            #expect(peer.system == system && peer.look == "laptop-slim" && peer.fromAccount == true, "\(said)")
            let host: HostAuth = try Data(#"{"name":"Air","key":"AQ==","signature":"Ag==","wallpaper":true\#(said)}"#.utf8).decoded()
            #expect(host.system == system && host.wallpaper == true, "\(said)")
            #expect(try JSONEncoder().encode(host).decoded(as: HostAuth.self).system == system && JSONEncoder().encode(peer).decoded(as: Peer.self) == peer)
        }
        #expect([DeviceRecord.Platform.mac, .windows, .linux, .ios, .android].map(\.system) == [.mac, .windows, .linux, nil, nil])
    }

    @Test func aRemovalIsToldAtOnceAndOnlyOnce() throws {
        let store = try temporaryStore(), gone = SoftwareKey().publicKey, stays = SoftwareKey().publicKey, told = Counter(), never = Counter()
        for key in [gone, stays] { _ = try store.trust(key: key, name: "Phone") }
        _ = store.watch(gone) { told.increment() }
        _ = store.watch(stays) { never.increment() }
        store.stopWatching(store.watch(gone) { never.increment() })
        try store.rename(key: gone, to: "Other")
        #expect(told.value == 0)
        try store.matchAccount([])
        try store.remove(key: gone)
        try store.remove(key: gone)
        #expect(told.value == 1)
        _ = store.watch(gone) { told.increment() }
        #expect(told.value == 2, "It is gone already")
        #expect(never.value == 0)
    }

    @Test func aRemovalCountsEvenWhenItCantBeSaved() throws {
        let folder = URL.temporaryDirectory.appending(path: "tiptop-tests/\(UUID().uuidString)"), store = try PeerStore(file: folder.appending(path: "devices.json"))
        let stolen = SoftwareKey().publicKey, mine = SoftwareKey().publicKey, new = SoftwareKey().publicKey
        try store.matchAccount([Peer(key: stolen, name: "Stolen"), Peer(key: mine, name: "Mine")])
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        defer { try? FileManager.default.removeItem(at: folder) }
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        #expect(throws: (any Error).self) { try store.matchAccount([Peer(key: mine, name: "Mine"), Peer(key: new, name: "New")]) }
        #expect(store.all.map(\.key) == [mine])
    }
}
