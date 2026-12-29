import CryptoKit
import Foundation
import Testing
@testable import RemoteKit

/// Which PIN records count, and whose are taken over.
@Suite(.timeLimit(.minutes(1))) struct PINRecordTests {
    let mac = SoftwareKey(), macViewer = SoftwareKey(), phone = SoftwareKey(), tablet = SoftwareKey(), deviceKey = SoftwareKey()
    let devices: PeerStore, hosts: PeerStore, known = AccountKeys()
    init() throws {
        devices = try temporaryStore(); hosts = try temporaryStore()
        _ = try hosts.trust(key: mac.publicKey, name: "Air")
    }

    /// What apps from before the signatures write. The same in packages/engine/tests/pin.rs.
    static let older = #"{"salt":"AAECAwQFBgcICQoLDA0ODw==","rounds":1000,"publicKey":"BMQEdPWEpgH4TP10aqdnVD/CQzbhUJU3bfE47EvToC/yXXHra4cvOmV+LLfFys/jRBVHe+Ji1AgnZ5+u85XWvt8=","changed":820000000.25}"#

    /// `viewer` opens the Mac by biometric. Everybody on the account is in `devices` and `known`, the rest is paired by hand.
    func open(_ viewer: SoftwareKey, host: PINStore, own: PINStore) async throws {
        let (near, far) = try await connectedPair()
        let host = HostAuthenticator(key: mac, viewerKey: macViewer, name: "Air", devices: devices, pin: host, timeout: .seconds(10)) { _ in nil }
        let opener = ViewerAuthenticator(key: viewer, deviceKey: deviceKey, name: "Pro", hosts: hosts, accountKeys: known, pin: own, wallpapers: nil, timeout: .seconds(10),
                                         askPIN: { _, _ in .cancel }, confirmCode: { _, _ in false })
        async let h = host.authenticate(far)
        async let v = opener.authenticate(near, picked: .known(mac.publicKey, name: "Air"))
        _ = try await (h, v)
    }
    func onTheAccount(_ keys: SoftwareKey...) throws {
        try devices.matchAccount(keys.map { Peer(key: $0.publicKey, name: "Device") })
        known.become(keys.map(\.publicKey))
    }

    // MARK: What counts

    @Test func eachPartIsSigned() throws {
        let good = try PINRecord.pretend("246810"), other = try PINRecord.pretend("246810")
        #expect(good.isGenuine)
        let changes: [(String, (inout PINRecord) -> Void)] = [
            ("salt", { $0.salt = other.salt }), ("rounds", { $0.rounds += 1 }), ("publicKey", { $0.publicKey = other.publicKey }),
            ("changed", { $0.changed += 1 }), ("signer", { $0.signer = other.signer }), ("started", { $0.started -= 1 }), ("changeKey", { $0.changeKey = other.changeKey }),
            ("changeSignature", { $0.changeSignature = other.changeSignature }), ("signature", { $0.signature = other.signature }),
            ("swapped", { swap(&$0.changeSignature, &$0.signature) }), ("the signer's own key for the change", { $0.changeKey = $0.signer }),
        ]
        for (name, change) in changes {
            var bad = good
            change(&bad)
            #expect(!bad.isGenuine, "\(name)")
        }
    }

    @Test func wrongLengthsAndNumbersDoNotCount() throws {
        let good = try PINRecord.pretend("246810")
        let parts: [WritableKeyPath<PINRecord, Data>] = [\.salt, \.publicKey, \.signer, \.changeKey, \.changeSignature, \.signature]
        for part in parts {
            for length in [0, 1, -1] {
                var bad = good
                bad[keyPath: part] = length == 0 ? Data() : length == 1 ? good[keyPath: part] + [0] : good[keyPath: part].dropLast()
                #expect(!bad.isGenuine)
            }
        }
        // A byte moved from one part to the next, so that what is signed stays the same.
        var moved = good
        moved.signer = good.signer.dropLast(); moved.changeKey = good.signer.suffix(1) + good.changeKey
        #expect(Proof.pinRecord(moved) == Proof.pinRecord(good) && !moved.isGenuine)
        for number in [Double.nan, .infinity, -.infinity, 0, -1] {
            let date = Date(timeIntervalSinceReferenceDate: number)
            #expect(try !PINRecord.pretend("246810", started: date, changed: date).isGenuine, "\(number)")
        }
    }

    @Test(arguments: [(-0.001, false), (0, true), (150, true), (300, true), (300.001, false)]) func itHasToBeTypedWithinFiveMinutes(after: TimeInterval, counts: Bool) throws {
        let started = Date(timeIntervalSinceReferenceDate: 820_000_000)
        #expect(try PINRecord.pretend("246810", started: started, changed: started + after).isGenuine == counts)
    }

    /// Made by packages/engine/tests/pin_vectors.rs, for Android and Windows too.
    @Test func theSharedRecordsCountAsPublished() throws {
        struct Shared: Decodable { var good: [Good], bad: [Bad], doubles: [Number] }
        struct Good: Decodable { var name: String, record: PINRecord?, change, signed: String }
        struct Bad: Decodable { var name: String, record: PINRecord? }
        struct Number: Decodable { var number: Double, bytes: String }
        let shared: Shared = try Data(contentsOf: URL(filePath: #filePath).appending(path: "../../../../protocol/vectors/pin-v1.json").standardized).decoded()
        #expect(shared.good.count >= 3 && shared.bad.count >= 30 && shared.doubles.count >= 100)
        for one in shared.good {
            let record = try #require(one.record, "\(one.name)")
            #expect(record.isGenuine, "\(one.name)")
            #expect(Proof.pinChange(signer: record.signer, changeKey: record.changeKey, started: record.started).hex == one.change && Proof.pinRecord(record).hex == one.signed, "\(one.name)")
        }
        for one in shared.bad { #expect(one.record?.isGenuine != true, "\(one.name)") }
        for one in shared.doubles {
            let date = Date(timeIntervalSinceReferenceDate: one.number), back = try JSONEncoder().encode([date]).decoded(as: [Date].self)[0]
            for number in [one.number, back.timeIntervalSinceReferenceDate] { #expect(String(format: "%016llx", number.bitPattern) == one.bytes) }
        }
    }

    @Test func aRecordGoesThroughJSONUnchanged() throws {
        for _ in 0..<50 {
            let record = try PINRecord.pretend("246810", changed: Date(timeIntervalSinceReferenceDate: .random(in: 800_000_000...900_000_000)))
            let back: PINRecord = try JSONEncoder().encode(record).decoded()
            #expect(back == record && back.isGenuine)
        }
    }

    // MARK: From before

    @Test(arguments: ["null", "7", "\"text\"", "[]", "{}", PINRecordTests.older, PINRecordTests.older.replacingOccurrences(of: "\"changed\"", with: "\"signer\":7,\"started\":\"x\",\"changed\"")])
    func whatIsNoWholeRecordEndsNothing(json: String) throws {
        let key = Data([1]).base64EncodedString()
        let accepted: Accepted = try Data(#"{"pin":\#(json)}"#.utf8).decoded()
        let unlock: Unlock = try Data(#"{"key":"\#(key)","signature":"\#(key)","deviceKey":"\#(key)","pin":\#(json)}"#.utf8).decoded()
        let confirm: PairConfirm = try Data(#"{"signature":"\#(key)","deviceKey":"\#(key)","pin":\#(json)}"#.utf8).decoded()
        #expect(accepted.pin == nil && unlock.pin == nil && confirm.pin == nil && unlock.deviceKey == Data([1]) && confirm.deviceKey == Data([1]))
    }

    /// What an app from before reads of a new record: it ignores the new parts.
    struct Older: Codable { var salt: Data, rounds: Int, publicKey: Data, changed: Date }
    @Test func anAppFromBeforeStillReadsANewOne() throws {
        let record = try PINRecord.pretend("246810"), older: Older = try JSONEncoder().encode(record).decoded()
        #expect(older.salt == record.salt && older.publicKey == record.publicKey && older.changed == record.changed)
    }

    /// An app from before on the other side, with and without a PIN. The biometric opens, and no PIN comes along.
    @Test(arguments: [true, false]) func openingAnAppFromBeforeWorks(hasPIN: Bool) async throws {
        struct OlderAccepted: Encodable { var pin: Older? }
        let (near, far) = try await connectedPair(), own = try temporaryPINs(), older: Older? = hasPIN ? try Data(Self.older.utf8).decoded() : nil
        let viewer = ViewerAuthenticator(key: phone, deviceKey: deviceKey, name: "Pro", hosts: hosts, accountKeys: known, pin: own, wallpapers: nil, timeout: .seconds(10), askPIN: { _, _ in .cancel }, confirmCode: { _, _ in false })
        async let answered: Void = {
            let channel = try await SecureChannel.accept(over: far)
            try channel.send(.hostAuth, json: HostAuth(name: "Air", key: mac.publicKey, signature: await mac.sign(Proof.host(channel), reason: "")))
            #expect(try await channel.receive().type == .unlock)
            try channel.send(.accepted, json: OlderAccepted(pin: older))
        }()
        _ = try await viewer.authenticate(near, picked: .known(mac.publicKey, name: "Air"))
        try await answered
        #expect(!own.isSet)
    }

    @Test(arguments: [true, false]) func anAppFromBeforeOpensThisOne(hasPIN: Bool) async throws {
        struct OlderUnlock: Encodable { var key, signature, deviceKey: Data, pin: Older? }
        let (near, far) = try await connectedPair(), pin = try temporaryPINs(), older: Older? = hasPIN ? try Data(Self.older.utf8).decoded() : nil
        try onTheAccount(phone)
        let host = HostAuthenticator(key: mac, viewerKey: macViewer, name: "Air", devices: devices, pin: pin, timeout: .seconds(10)) { _ in nil }
        async let opened = host.authenticate(far)
        let channel = try await SecureChannel.connect(over: near)
        let auth: HostAuth = try await channel.receive().payload.decoded()
        try channel.send(.unlock, json: OlderUnlock(key: phone.publicKey, signature: await phone.sign(Proof.unlock(channel, host: auth.key), reason: ""), deviceKey: deviceKey.publicKey, pin: older))
        #expect(try await channel.receive().type == .accepted)
        _ = try await opened
        #expect(!pin.isSet)
    }

    /// The file of an app from before, with 0 and with 5 wrong tries.
    @Test(arguments: [0, 5]) @MainActor func aStoredPINFromBeforeIsNoPINAndLocksNobodyOut(failures: Int) async throws {
        let key = SymmetricKey(size: .bits256), file = keyFolder().appending(path: "pin")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try ChaChaPoly.seal(Data(#"{"record":\#(Self.older),"failures":\#(failures)}"#.utf8), using: key).combined.write(to: file)
        let store = try PINStore(file: file, sealingKey: key)
        #expect(!store.isSet && !store.isLocked)
        #expect(await store.isThePIN("246810") == .locked)
        var lock = AppLock()
        lock.becameActive()
        let asked = lock.askByItself(), ticket = try #require(asked)
        #expect(lock.answered(ticket, AppLock.Answer.yes) && !lock.isLocked)
        // A new one can be set, and is there after a restart.
        #expect(try await store.change(with: phone).finish("135790", rounds: 1000))
        let again = try PINStore(file: file, sealingKey: key)
        #expect(await again.isThePIN("135790") == .right)
    }

    // MARK: Setting it

    @Test func settingOneAsksOnceAndSignsIt() async throws {
        let store = try temporaryPINs()
        #expect(try await store.change(with: phone).finish("246810", rounds: 1000))
        let first = try #require(store.record)
        #expect(first.isGenuine && first.signer == phone.publicKey && phone.used.value == 1)
        #expect(await store.isThePIN("246810") == .right)
        #expect(try await store.change(with: phone).finish("135790", rounds: 1000))
        #expect(await store.isThePIN("246810") == .wrong(left: 4))
    }

    @Test func withoutTheOwnerNothingChanges() async throws {
        let store = try temporaryPINs("246810"), before = store.record
        await #expect(throws: IdentityError.cancelled) { _ = try await store.change(with: PINTests.Dismissed(publicKey: phone.publicKey)) }
        // Signed by another key than it says.
        let wrong = RustInteropTests.Impostor(publicKey: phone.publicKey, own: tablet)
        #expect(try await !store.change(with: wrong).finish("111111", rounds: 1000))
        #expect(store.record == before)
    }

    @Test func oneYesIsGoodForOnePIN() async throws {
        let store = try temporaryPINs(), change = try await store.change(with: phone)
        #expect(throws: (any Error).self) { try change.finish("12345", rounds: 1000) }
        #expect(try change.finish("246810", rounds: 1000))
        let before = store.record
        #expect(try !change.finish("111111", rounds: 1000))
        let cancelled = try await store.change(with: phone)
        cancelled.cancel()
        #expect(try !cancelled.finish("111111", rounds: 1000))
        #expect(store.record == before)
    }

    @Test func afterFiveMinutesItIsTooLate() async throws {
        let store = try temporaryPINs(), late = try await store.change(with: phone)
        #expect(late.until > .now + .seconds(290) && late.until <= .now + .seconds(300))
        #expect(try !late.finish("246810", rounds: 1000, now: { .now + 301 }) && !store.isSet)
        // By a clock that can't be set.
        let short = try await store.change(with: phone, within: .milliseconds(50))
        try await Task.sleep(for: .milliseconds(100))
        #expect(try !short.finish("246810", rounds: 1000) && !store.isSet)
        // Nor when the clock was set back meanwhile. It starts again.
        let back = try await store.change(with: phone)
        #expect(try !back.finish("246810", rounds: 1000, now: { .now - 60 }) && !store.isSet)
    }

    @Test func aNewPINBeatsOneFromAClockThatRunsAhead() async throws {
        let store = try temporaryPINs(), ahead = try PINRecord.pretend("111111", by: tablet.key, changed: .now + 200)
        try store.adopt(ahead) { _ in true }
        #expect(try await store.change(with: phone).finish("246810", rounds: 1000))
        let mine = store.record
        #expect(mine != ahead && mine?.isGenuine == true)
        for other in [ahead, try .pretend("111111", changed: .now + 3600), try .pretend("111111", changed: .now - 60)] {
            try store.adopt(other) { _ in true }
            #expect(store.record == mine)
        }
    }

    // MARK: Whose is taken over

    @Test func theNewestSpreadsBothWaysAlsoOverADeviceThatDidNotSignIt() async throws {
        try onTheAccount(phone, tablet)
        let onMac = try temporaryPINs(), onPhone = try temporaryPINs(), onTablet = try temporaryPINs()
        try onMac.pretend(.pretend("111111", by: tablet.key, changed: .now - 60))
        try onPhone.pretend(.pretend("222222", by: phone.key))
        let new = onPhone.record
        try await open(phone, host: onMac, own: onPhone)
        #expect(onMac.record == new && onPhone.record == new)
        try await open(tablet, host: onMac, own: onTablet)
        #expect(onTablet.record == new)
        // The older one loses in the other direction too.
        try onPhone.pretend(.pretend("333333", by: phone.key, changed: .now - 60))
        try await open(phone, host: onMac, own: onPhone)
        #expect(onMac.record == new && onPhone.record == new)
    }

    /// No PIN anywhere, and one computer makes one up. Its viewer key needs the owner, so it can only sign with others.
    @Test func aMadeUpOneGetsNowhere() async throws {
        try onTheAccount(phone, tablet)
        let onMac = try temporaryPINs(), onPhone = try temporaryPINs()
        for signer in [mac, deviceKey, SoftwareKey()] {
            try onMac.pretend(.pretend("666666", by: signer.key))
            try await open(phone, host: onMac, own: onPhone)
            #expect(!onPhone.isSet)
            // Straight to the Mac.
            let mine = try temporaryPINs()
            try onPhone.pretend(.pretend("666666", by: signer.key))
            try await open(phone, host: mine, own: onPhone)
            #expect(!mine.isSet)
            try onPhone.pretend(nil as PINRecord?)
        }
    }

    @Test func itsOwnComesBack() async throws {
        try onTheAccount(phone)
        let onMac = try temporaryPINs(), onPhone = try temporaryPINs("246810", by: macViewer)
        try await open(phone, host: onMac, own: onPhone)
        #expect(onMac.isSet && onMac.record == onPhone.record)
        known.become([])
        let empty = try temporaryPINs()
        try onMac.pretend(.pretend("135790", by: phone.key))
        try await open(phone, host: onMac, own: empty)
        #expect(empty.record == onMac.record)
    }

    @Test func aRemovedDevicesPINStaysButNobodyNewTakesIt() async throws {
        try onTheAccount(phone, tablet)
        let onMac = try temporaryPINs(), onPhone = try temporaryPINs(), record = try PINRecord.pretend("246810", by: tablet.key)
        try onPhone.pretend(record)
        try onTheAccount(phone)
        try await open(phone, host: onMac, own: onPhone)
        #expect(!onMac.isSet && onPhone.record == record)
        #expect(await onPhone.isThePIN("246810") == .right)
    }

    @Test func byHandOnlyTheOneThatOpensCountsAndOnlyWithoutAnAccount() async throws {
        for device in [phone, tablet] { _ = try devices.trust(key: device.publicKey, name: "By hand") }
        let onMac = try temporaryPINs()
        // Another one's, also paired by hand.
        try await open(phone, host: onMac, own: temporaryPINs("246810", by: tablet))
        #expect(!onMac.isSet)
        try await open(phone, host: onMac, own: temporaryPINs("246810", by: phone))
        #expect(onMac.isSet)
        // As soon as somebody is there from the account, its own word doesn't count any more.
        try devices.matchAccount([Peer(key: SoftwareKey().publicKey, name: "Listed")])
        let listed = try temporaryPINs()
        try await open(phone, host: listed, own: temporaryPINs("246810", by: phone))
        #expect(!listed.isSet)
    }

    @Test func aViewerNeverTakesOneThatAComputerPairedByHandSigned() async throws {
        _ = try devices.trust(key: phone.publicKey, name: "By hand")
        let own = try temporaryPINs()
        for signer in [mac, macViewer] { try await open(phone, host: temporaryPINs("666666", by: signer), own: own) }
        #expect(!own.isSet)
    }
}
