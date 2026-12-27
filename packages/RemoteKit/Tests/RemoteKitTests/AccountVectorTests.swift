import CryptoKit
import Foundation
import Testing
@testable import RemoteKit

/// packages/protocol/vectors/account-v1.json is written by the Rust code. Both must accept and refuse exactly the same lists.
@Suite struct AccountVectorTests {
    struct Vectors: Decodable {
        struct Machine: Decodable { var id: String; var record, viewerKey, deviceKey: Data }
        struct Log: Decodable { var name: String; var entries: [AccountEntry]; var hashes: [Data]; var head, recoveryKey: Data; var devices: [String] }
        struct Refused: Decodable { var name: String; var entries: [AccountEntry]; var at: Int; var needsUpdate: Bool }
        struct Join: Decodable { var answer, commit, head, nonce, record: Data; var code: String }
        struct Recovery: Decodable { var code, shown: String; var typed, notCodes: [String]; var privateKey, publicKey: Data }
        struct Messages: Decodable {
            struct Signed: Decodable { var key, message, signature: Data }
            var host: String; var nonce, record: Data; var signin, token, delete, takeOffGoogle: Signed
        }
        var account: String, devices: [Machine], logs: [Log], refused: [Refused], join: Join, recovery: Recovery, messages: Messages
    }
    let vectors: Vectors

    init() throws {
        let file = URL(filePath: #filePath).appending(path: "../../../../protocol/vectors/account-v1.json").standardized
        vectors = try JSONDecoder().decode(Vectors.self, from: Data(contentsOf: file))
    }

    @Test func recordsGiveTheSameDevices() throws {
        for machine in vectors.devices {
            let record = try DeviceRecord.read(machine.record)
            #expect(record.id == machine.id && record.viewerKey == machine.viewerKey && record.deviceKey == machine.deviceKey)
        }
    }

    @Test func goodListsAreAccepted() throws {
        #expect(vectors.logs.count >= 3)
        for expected in vectors.logs {
            let log = try AccountLog(account: vectors.account, entries: expected.entries)
            #expect(log.entries.map(\.hash) == expected.hashes && log.head == expected.head, "\(expected.name)")
            #expect(log.devices.map(\.id) == expected.devices && log.recoveryKey == expected.recoveryKey, "\(expected.name)")
        }
    }

    @Test func badEntriesAreRefusedAtTheSamePlace() throws {
        #expect(vectors.refused.count >= 50)
        for bad in vectors.refused {
            var log = AccountLog(account: vectors.account)
            for entry in bad.entries.prefix(bad.at) { #expect(throws: Never.self, "\(bad.name): the start is fine") { try log.append(entry) } }
            #expect(throws: bad.needsUpdate ? AccountError.needsUpdate : .untrustedList, "\(bad.name)") { try log.append(bad.entries[bad.at]) }
        }
    }

    @Test func bothSidesShowTheSameCode() throws {
        let join = vectors.join
        #expect(JoinCode.commitment(nonce: join.nonce, record: join.record) == join.commit)
        #expect(try JoinCode.digits(account: vectors.account, commitment: join.commit, answer: join.answer, head: join.head, nonce: join.nonce, record: join.record) == join.code)
    }

    @Test func recoveryCodesGiveTheSameKey() throws {
        let recovery = vectors.recovery
        for typed in recovery.typed + [recovery.shown] {
            let code = try #require(RecoveryCode(typed: typed))
            #expect(code.text == recovery.shown && code.key.key.rawRepresentation == recovery.privateKey && code.key.publicKey == recovery.publicKey)
        }
        for typed in recovery.notCodes { #expect(RecoveryCode(typed: typed) == nil, "\(typed)") }
    }

    @Test func requestsAreSignedTheSameWay() throws {
        let messages = vectors.messages, server = try #require(AccountServer(url: URL(string: "https://\(messages.host):8443")!)), id = try #require(Data(hex: vectors.account))
        for (label, signed, parts) in [("tiptop signin v1", messages.signin, messages.nonce + messages.record), ("tiptop token v1", messages.token, messages.nonce), ("tiptop delete v1", messages.delete, messages.nonce + id),
                                       ("tiptop take off v1", messages.takeOffGoogle, messages.nonce + id + Data("google".utf8))] {
            #expect(server.message(label, parts) == signed.message, "\(label)")
            #expect(isValid(signed.signature, of: signed.message, by: signed.key), "\(label)")
        }
    }
}
