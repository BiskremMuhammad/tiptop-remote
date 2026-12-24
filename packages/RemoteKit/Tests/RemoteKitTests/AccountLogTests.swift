import CryptoKit
import Foundation
import Testing
@testable import RemoteKit

@Suite struct AccountLogTests {
    struct Machine {
        let viewer = SoftwareKey(), device = SoftwareKey()
        let bytes: Data
        init(_ name: String, _ platform: DeviceRecord.Platform = .mac) throws {
            bytes = try JSONEncoder().encode(DeviceRecord(viewerKey: viewer.publicKey, deviceKey: device.publicKey, name: name, platform: platform))
        }
        var id: String { Peer.id(of: device.publicKey) }
    }
    let account = String(repeating: "ab", count: 16)
    let code = RecoveryCode()

    private func started(_ first: Machine) async throws -> AccountLog {
        var log = AccountLog(account: account)
        try log.append(await log.entry(.start, device: first.bytes, recoveryKey: code.key.publicKey, signedBy: first.viewer))
        return log
    }

    @Test func devicesComeAndGo() async throws {
        let mac = try Machine("Mac"), phone = try Machine("Phone", .ios)
        var log = try await started(mac)
        let before = log.head
        try log.append(await log.entry(.add, device: phone.bytes, signedBy: mac.viewer))
        #expect(log.devices.map(\.name) == ["Mac", "Phone"])
        #expect(log.continues(from: before, adding: phone.bytes) && !log.continues(from: log.head, adding: phone.bytes))
        // A device may leave by itself, without a person, and come back with a new approval.
        try log.append(await log.entry(.remove, deviceID: phone.id, signedBy: phone.device))
        #expect(log.devices.map(\.name) == ["Mac"])
        try log.append(await log.entry(.add, device: phone.bytes, signedBy: mac.viewer))
        #expect(try AccountLog(account: account, entries: log.entries) == log)
        #expect(!log.continues(from: before, adding: phone.bytes), "It was off the list in between")
    }

    /// Whoever knows the recovery code could take a new device along to a list of their own.
    @Test func aNewDeviceIsAddedForGood() async throws {
        let mac = try Machine("Mac"), phone = try Machine("Phone", .ios), thief = try Machine("Thief")
        var log = try await started(mac)
        let before = log.head
        try log.append(await log.entry(.add, device: phone.bytes, signedBy: mac.viewer))
        #expect(log.continues(from: before, adding: phone.bytes))
        try log.append(await log.entry(.recover, device: thief.bytes, recoveryKey: RecoveryCode().key.publicKey, signedBy: code.key))
        try log.append(await log.entry(.add, device: phone.bytes, signedBy: thief.viewer))
        #expect(log.devices.count == 2 && !log.continues(from: before, adding: phone.bytes))
    }

    @Test func strangersAndTrustedDeviceKeysCannotChangeTheList() async throws {
        let mac = try Machine("Mac"), phone = try Machine("Phone", .ios), thief = try Machine("Thief")
        var log = try await started(mac)
        try log.append(await log.entry(.add, device: phone.bytes, signedBy: mac.viewer))
        // The device key signs unattended, so it must never add anyone or remove others.
        for key in [thief.viewer, thief.device, mac.device] {
            let add = try await log.entry(.add, device: thief.bytes, signedBy: key), remove = try await log.entry(.remove, deviceID: phone.id, signedBy: key)
            let recover = try await log.entry(.recover, device: thief.bytes, recoveryKey: RecoveryCode().key.publicKey, signedBy: key)
            for entry in [add, remove, recover] { #expect(throws: AccountError.untrustedList) { var copy = log; try copy.append(entry) } }
        }
        // Nor a device that was removed.
        try log.append(await log.entry(.remove, deviceID: phone.id, signedBy: mac.viewer))
        let late = try await log.entry(.add, device: thief.bytes, signedBy: phone.viewer)
        #expect(throws: AccountError.untrustedList) { try log.append(late) }
    }

    @Test func entriesCannotBeMovedDroppedOrChanged() async throws {
        let mac = try Machine("Mac"), phone = try Machine("Phone", .ios)
        var log = try await started(mac)
        try log.append(await log.entry(.add, device: phone.bytes, signedBy: mac.viewer))
        try log.append(await log.entry(.remove, deviceID: phone.id, signedBy: mac.viewer))
        let all = log.entries
        #expect(throws: AccountError.untrustedList) { try AccountLog(account: account, entries: [all[0], all[2]]) }
        #expect(throws: AccountError.untrustedList) { try AccountLog(account: account, entries: [all[1]]) }
        #expect(throws: AccountError.untrustedList) { try AccountLog(account: account, entries: all + [all[1]]) }
        #expect(throws: AccountError.untrustedList) { try AccountLog(account: String(repeating: "cd", count: 16), entries: all) }
        var bent = all[1]; bent.signature[5] ^= 1
        #expect(throws: AccountError.untrustedList) { try AccountLog(account: account, entries: [all[0], bent]) }
        // The same device twice, or one key in two roles.
        let again = try await log.entry(.add, device: mac.bytes, signedBy: mac.viewer)
        #expect(throws: AccountError.untrustedList) { var copy = log; try copy.append(again) }
    }

    @Test func recoveryLeavesOnlyTheNewDevice() async throws {
        let mac = try Machine("Mac"), phone = try Machine("Phone", .ios), fresh = try Machine("New Mac")
        var log = try await started(mac)
        try log.append(await log.entry(.add, device: phone.bytes, signedBy: mac.viewer))
        let same = try await log.entry(.recover, device: fresh.bytes, recoveryKey: code.key.publicKey, signedBy: code.key)
        #expect(throws: AccountError.untrustedList) { var copy = log; try copy.append(same) }
        let next = RecoveryCode()
        try log.append(await log.entry(.recover, device: fresh.bytes, recoveryKey: next.key.publicKey, signedBy: code.key))
        #expect(log.devices.map(\.name) == ["New Mac"])
        // The used code is worth nothing now.
        let used = try await log.entry(.recover, device: mac.bytes, recoveryKey: RecoveryCode().key.publicKey, signedBy: code.key)
        #expect(throws: AccountError.untrustedList) { try log.append(used) }
    }

    @Test func unknownActionsAskForAnUpdateInsteadOfBeingSkipped() async throws {
        let mac = try Machine("Mac")
        let log = try await started(mac)
        var body = try JSONSerialization.jsonObject(with: await log.entry(.recovery, recoveryKey: RecoveryCode().key.publicKey, signedBy: mac.viewer).body) as! [String: Any]
        body["action"] = "teleport"
        let bytes = try JSONSerialization.data(withJSONObject: body)
        let entry = AccountEntry(body: bytes, signer: mac.viewer.publicKey, signature: try await mac.viewer.sign(AccountEntry.message(bytes), reason: ""))
        #expect(throws: AccountError.needsUpdate) { var copy = log; try copy.append(entry) }
    }

    @Test func recoveryCodesForgiveTyping() {
        let typed = " " + code.text.lowercased().replacingOccurrences(of: "0", with: "o").replacingOccurrences(of: "1", with: "l").replacingOccurrences(of: "-", with: " ")
        #expect(RecoveryCode(typed: typed)?.key.publicKey == code.key.publicKey)
        #expect(RecoveryCode(typed: String(code.text.dropLast())) == nil && RecoveryCode(typed: code.text.replacingOccurrences(of: code.text.prefix(1), with: "U")) == nil)
    }

    @Test func onlySafeServersAreUsed() {
        for good in ["https://api.example.com", "http://127.0.0.1:8080", "http://192.168.1.5:8080", "http://studio.local:8080"] { #expect(AccountServer(url: URL(string: good)!) != nil) }
        for bad in ["http://api.example.com", "ftp://127.0.0.1", "http://10.0.0.1.example.com", "http://1921.168.1.1"] { #expect(AccountServer(url: URL(string: bad)!) == nil) }
    }
}
