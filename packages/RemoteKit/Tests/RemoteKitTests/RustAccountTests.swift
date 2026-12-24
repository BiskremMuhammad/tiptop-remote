import Foundation
import Testing
@testable import RemoteKit

/// Swift's and Rust's account code on the same account, against the real server.
/// Needs `cargo build -p tiptop-engine --example member` and TIPTOP_TEST_SERVER, as in AccountServerTests.
private let testServer = ProcessInfo.processInfo.environment["TIPTOP_TEST_SERVER"].flatMap(URL.init)
private let member = RustPeer.example("member")

@MainActor @Suite(.enabled(if: testServer != nil && member != nil), .timeLimit(.minutes(2)))
struct RustAccountTests {
    /// What the Rust device last said about itself.
    struct Said: Decodable {
        var phase, code, problem, name, requestCode, opened, error: String?
        var asks: Bool?, devices, hosting, hosts: [String]?
    }

    @MainActor final class Rust {
        private(set) var state = Said(), opened: [String] = []
        private let process = Process(), input = Pipe()

        init(person: String, name: String, _ kind: String) throws {
            let output = Pipe()
            process.executableURL = member
            process.arguments = [testServer!.absoluteString, person, name, kind]
            process.standardInput = input
            process.standardOutput = output
            try process.run()
            // A thread of its own: `bytes.lines` reads every pipe on the same one, so a quiet device would hold up the others.
            let (lines, feed) = AsyncStream.makeStream(of: Data.self), file = output.fileHandleForReading
            Thread.detachNewThread {
                var rest = Data()
                while case let part = file.availableData, !part.isEmpty {
                    rest += part
                    while let end = rest.firstIndex(of: 10) { feed.yield(Data(rest[..<end])); rest = Data(rest[(end + 1)...]) }
                }
                feed.finish()
            }
            Task { [weak self] in
                for await line in lines {
                    guard let said = try? JSONDecoder().decode(Said.self, from: line) else { Issue.record("not JSON: \(String(decoding: line, as: UTF8.self))"); continue }
                    if said.phase != nil { self?.state = said }
                    if let opened = said.opened ?? said.error { self?.opened.append(opened) }
                }
            }
        }
        deinit { process.terminate() }
        func tell(_ line: String) throws { try input.fileHandleForWriting.write(contentsOf: Data("\(line)\n".utf8)) }
    }

    let person = "person-\(UUID().uuidString)"

    private func until(_ what: String, _ check: () -> Bool) async throws {
        let end = Date.now + 30
        while !check() {
            guard Date.now < end else { Issue.record("never happened: \(what)"); throw CancellationError() }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test func rustJoinsSwiftAndOpensIt() async throws {
        let mac = try AccountServerTests.Machine("Studio"), phone = try Rust(person: person, name: "Pixel", "phone")
        await mac.account.signIn(SignIn.test(name: person))
        try #require(mac.account.phase == .active, "\(mac.account.problem ?? "")")
        try phone.tell("signIn")
        try await until("the request arrives") { mac.account.request != nil }
        await mac.account.look(at: mac.account.request!.id)
        try await until("both show the code") { mac.account.request?.code != nil && phone.state.code == mac.account.request?.code }
        #expect(mac.account.request?.name == "Pixel")
        await mac.account.approve()
        try phone.tell("codesMatch")
        try await until("the phone is on the account") { phone.state.phase == "active" && phone.state.hosts == ["Studio"] }
        try await until("the Mac trusts it") { mac.trusted.all.map(\.name) == ["Pixel"] }

        mac.account.setHosting(true)
        try await until("the phone sees that the Mac is on") { phone.state.hosting == ["Studio"] }
        try phone.tell("open")
        try await until("the Mac is called") { mac.calls.count == 1 }
        let host = HostAuthenticator(key: mac.deviceKey, name: "Studio", devices: mac.trusted, pin: try temporaryPINs(), timeout: .seconds(30)) { _ in nil }
        #expect(try await host.authenticate(mac.calls[0]).1.name == "Pixel")
        try await until("the phone opened it") { phone.opened == ["Studio"] }

        await mac.account.remove(try #require(mac.account.devices.first { $0.id != mac.id }))
        try await until("the phone notices") { phone.state.phase == "signedOut" && phone.state.hosts == [] }
    }

    @Test func swiftJoinsRustAndOpensIt() async throws {
        let pc = try Rust(person: person, name: "Office", "computer"), mac = try AccountServerTests.Machine("Studio")
        try pc.tell("signIn")
        try await until("the PC is on the account") { pc.state.phase == "active" }
        await mac.account.signIn(SignIn.test(name: person))
        try await until("the request arrives") { pc.state.asks == true }
        try pc.tell("look")
        try await until("both show the code") { pc.state.requestCode != nil && mac.account.phase == .waiting(code: pc.state.requestCode) }
        #expect(pc.state.name == "Studio")
        try pc.tell("approve")
        mac.account.codesMatch()
        try await until("the Mac is on the account") { mac.account.phase == .active }
        #expect(mac.hosts.all.map(\.name) == ["Office"])

        // Only now: a Mac that has just joined doesn't ask who is already on, and would see it up to a minute later.
        try pc.tell("turnOn")
        try await until("the Mac sees that the PC is on") { mac.account.devices.contains { $0.name == "Office" && $0.isOnline && $0.isHosting } }
        let key = try #require(mac.hosts.all.first).key, stream = try await mac.account.relay(to: Peer.id(of: key))
        let viewer = ViewerAuthenticator(key: mac.viewerKey, deviceKey: mac.deviceKey, name: "Studio", hosts: mac.hosts, pin: try temporaryPINs(), timeout: .seconds(30), askPIN: { _, _ in .cancel }, confirmCode: { _, _ in false })
        let (channel, peer) = try await viewer.authenticate(stream, expected: key)
        #expect(peer.name == "Office")
        let message = try await channel.receive()
        #expect(message.type == .videoConfig, "It shows its screen")
        // Taken off the account by the other one, which ends what is open.
        try await until("both have the same list") { Set(pc.state.devices ?? []) == ["Office", "Studio"] }
        await mac.account.signOut()
        #expect(mac.account.phase == .signedOut)
        await #expect(throws: (any Error).self) { while true { _ = try await channel.receive() } }
    }
}
