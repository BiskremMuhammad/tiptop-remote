import Foundation
import LocalAuthentication
import Network
import Testing
@testable import RemoteKit

/// What was pressed is what opens, under the name that is shown.
@Suite(.timeLimit(.minutes(1))) struct PickedTests {
    let hostKey = SoftwareKey(), viewerKey = SoftwareKey(), deviceKey = SoftwareKey()
    let hosts: PeerStore, devices: PeerStore
    init() throws { hosts = try temporaryStore(); devices = try temporaryStore() }
    var id: String { Peer.id(of: hostKey.publicKey) }

    /// Knows what it is told to sign, and does something while the person is asked.
    struct Asked: SigningKey {
        let inner: SoftwareKey, reasons: Codes, dismissed: Bool, meanwhile: @Sendable () throws -> Void
        var publicKey: Data { inner.publicKey }
        func sign(_ message: Data, reason: String) async throws -> Data {
            reasons.add(reason)
            try meanwhile()
            if dismissed { throw IdentityError.cancelled }
            return try await inner.sign(message, reason: reason)
        }
    }

    struct Outcome { let error: Error?, name: String?, heard: [MessageType], reasons: [String], questions: [String] }

    /// Opens a computer that calls itself "Studio Mac", says yes to everything and keeps the messages it got. `answers`: what it says to an unlock.
    func open(_ picked: Picked, dismissed: Bool = false, pin: PINStore? = nil, meanwhile: @escaping @Sendable () throws -> Void = {}, answer: PINRecord? = nil, beforeAnswer: @escaping @Sendable () throws -> Void = {}, asks: @escaping @Sendable (Bool) -> Void = { _ in }) async throws -> Outcome {
        let (near, far) = try await connectedPair(), reasons = Codes(), questions = Codes(), pin = try pin ?? temporaryPINs(), record = pin.record
        let host = Task { [hostKey] in
            var heard: [MessageType] = []
            do {
                let channel = try await SecureChannel.accept(over: far)
                try channel.send(.hostAuth, json: HostAuth(name: "Studio Mac", key: hostKey.publicKey, signature: await hostKey.sign(Proof.host(channel), reason: "")))
                while true {
                    let (type, _) = try await channel.receive()
                    heard.append(type)
                    switch type {
                    case .unlock, .pairConfirm: try beforeAnswer(); try channel.send(.accepted, json: Accepted(pin: answer))
                    case .pinRequest: if let record { try channel.send(.pinChallenge, json: PINChallenge(salt: record.salt, rounds: record.rounds)) }
                    default: break
                    }
                }
            } catch { return heard }
        }
        let viewer = ViewerAuthenticator(key: Asked(inner: viewerKey, reasons: reasons, dismissed: dismissed, meanwhile: meanwhile), deviceKey: deviceKey, name: "Pro", hosts: hosts, pin: pin, wallpapers: nil, timeout: .seconds(10), asks: { asks($0) },
                                         askPIN: { name, _ in questions.add("PIN \(name)"); return .cancel }, confirmCode: { name, _ in questions.add("code \(name)"); return true })
        var failure: Error?, name: String?
        do { let (channel, peer) = try await viewer.authenticate(near, picked: picked); name = peer.name; channel.close() } catch { failure = error }
        near.close()
        return Outcome(error: failure, name: name, heard: await host.value, reasons: reasons.all, questions: questions.all)
    }
    func expectNothingAsked(_ outcome: Outcome, _ wanted: AuthError, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect((outcome.error as? AuthError)?.errorDescription == wanted.errorDescription, sourceLocation: sourceLocation)
        #expect(outcome.heard.isEmpty && outcome.reasons.isEmpty && outcome.questions.isEmpty, sourceLocation: sourceLocation)
    }

    @Test func oneOnTheListIsNotOpenedAsANewOne() async throws {
        _ = try hosts.trust(key: hostKey.publicKey, name: "Studio")
        expectNothingAsked(try await open(.new(id: String(repeating: "0", count: 32))), .alreadyKnown)
        expectNothingAsked(try await open(.new(id: id)), .alreadyKnown)
    }

    @Test func oneThatWasRemovedIsNotPaired() async throws {
        expectNothingAsked(try await open(.known(hostKey.publicKey, name: "Studio")), .hostChanged)
        #expect(hosts.all.isEmpty)
    }

    @Test func aNewOneHasToFitItsID() async throws {
        for other in [String(repeating: "0", count: 32), "", "studio", String(id.dropLast())] { expectNothingAsked(try await open(.new(id: other)), .otherHost) }
        #expect(hosts.all.isEmpty)
        #expect(try await open(.new(id: id.uppercased())).error == nil)
    }

    @Test func pairingUsesTheNameFromTheConnection() async throws {
        let outcome = try await open(.new(id: id))
        #expect(outcome.error == nil && outcome.name == "Studio Mac" && hosts.all.map(\.name) == ["Studio Mac"])
        #expect(outcome.questions == ["code Studio Mac"] && outcome.reasons == ["pair with Studio Mac"])
    }

    @Test func theQuestionsHaveTheNameFromThePress() async throws {
        _ = try hosts.trust(key: hostKey.publicKey, name: "Studio")
        // Renamed while the question is there.
        let outcome = try await open(.known(hostKey.publicKey, name: "Studio"), dismissed: true, pin: try temporaryPINs("246810")) { [hosts, hostKey] in try hosts.rename(key: hostKey.publicKey, to: "Other") }
        #expect(outcome.reasons == ["open Studio"] && outcome.questions == ["PIN Studio"])
    }

    /// Around every question of the system, and never while the other side answers.
    @Test func itSaysWhenTheSystemAsks() async throws {
        let log = Codes(), pins = try temporaryPINs("246810")
        func asked(_ picked: Picked, dismissed: Bool) async throws {
            _ = try await open(picked, dismissed: dismissed, pin: pins, meanwhile: { log.add("asked") }, beforeAnswer: { log.add("answers") }, asks: { log.add($0 ? "begins" : "ends") })
        }
        try await asked(.new(id: id), dismissed: false)
        #expect(log.all == ["begins", "asked", "ends", "answers"])
        try await asked(.known(hostKey.publicKey, name: "Studio"), dismissed: false)
        #expect(log.all.suffix(4) == ["begins", "asked", "ends", "answers"] && log.all.count == 8)
        try await asked(.known(hostKey.publicKey, name: "Studio"), dismissed: true)
        #expect(log.all.suffix(3) == ["begins", "asked", "ends"] && log.all.count == 11)
    }

    @Test func removedWhileTheQuestionIsThereNothingIsSent() async throws {
        _ = try hosts.trust(key: hostKey.publicKey, name: "Studio")
        let outcome = try await open(.known(hostKey.publicKey, name: "Studio"), meanwhile: { [hosts, hostKey] in try hosts.remove(key: hostKey.publicKey) })
        #expect(outcome.reasons.count == 1 && outcome.heard.isEmpty)
        #expect((outcome.error as? AuthError)?.errorDescription == AuthError.hostChanged.errorDescription)
    }

    @Test func removedAfterTheAnswerWasSentItsPINIsNotTaken() async throws {
        _ = try hosts.trust(key: hostKey.publicKey, name: "Studio")
        let own = try temporaryPINs()
        let outcome = try await open(.known(hostKey.publicKey, name: "Studio"), pin: own, answer: try PINRecord.pretend("666666", by: viewerKey.key)) { [hosts, hostKey] in try hosts.remove(key: hostKey.publicKey) }
        #expect(outcome.heard == [.unlock] && outcome.error != nil && !own.isSet)
    }
}

@Suite struct OpeningProblemTests {
    @Test func theyAreShort() {
        for problem in OpeningProblem.allCases where problem != .notProved {
            #expect(problem.words.split(separator: " ").count <= 10 && (problem.words.hasSuffix(".") || problem.words.hasSuffix("?")), "\(problem.words)")
            for word in ["error", "session", "host", "please", "'"] { #expect(!problem.words.lowercased().contains(word), "\(problem.words)") }
        }
        #expect(OpeningProblem.notProved.words == "That computer couldn't prove who it is, so it was not opened.")
        #expect(Set(OpeningProblem.allCases.map(\.words)).count == OpeningProblem.allCases.count)
    }

    @Test func nothingFromTheSystemIsShown() {
        let system = NSError(domain: "Some", code: 5, userInfo: [NSLocalizedDescriptionKey: "The operation couldn’t be completed."])
        for (error, problem) in [(system, .failed), (StreamError.unreachable("No route to host"), .noAnswer), (StreamError.refused, .notRunning), (StreamError.closed, .endedTooSoon), (NWError.posix(.ECONNRESET), .endedTooSoon),
                                 (AuthError.hostNotGenuine, .notProved), (AuthError.denied(.declined), .saidNo), (AuthError.timedOut, .tookTooLong), (ChannelError.wrongVersion, .otherVersion), (ChannelError.commitmentMismatch, .broken),
                                 (AccountError.offline, .noInternet), (LAError(.biometryNotAvailable), .cannotAsk), (IdentityError.keychain(-34018), .ownKey), (CocoaError(.fileWriteOutOfSpace), .notSaved)] as [(any Error, OpeningProblem)] {
            #expect(OpeningProblem(error) == problem, "\(error)")
        }
    }

    /// These three can end up in any place that shows an error, such as a file that stopped. Nobody reads the name of a case there.
    @Test func theirNamesAreNeverShown() {
        let refusals: [AuthError] = [.denied(.unknownDevice), .denied(.pairingClosed), .denied(.declined), .denied(.badSignature), .denied(.pinNotSet), .denied(.pinLocked)]
        let auth: [AuthError] = refusals + [.hostNotGenuine, .hostChanged, .alreadyKnown, .otherHost, .pinDiffers, .timedOut, .codeRejected, .wasVisit]
        let all: [any Error] = auth + [StreamError.closed, StreamError.unreachable("No route to host"), StreamError.refused, ChannelError.wrongVersion, ChannelError.commitmentMismatch] as [any Error]
        for error in all { #expect(error.localizedDescription == OpeningProblem(error).words && !error.localizedDescription.contains("No route"), "\(error)") }
        #expect(AuthError.hostNotGenuine.forLog == "hostNotGenuine")
    }

    @Test func aRefusedConnectionSaysThatTiptopIsNotRunning() async throws {
        // The calling end of a connection that stays open: no other test can get this port meanwhile, and nobody listens on it.
        let listening = socket(AF_INET, SOCK_STREAM, 0), calling = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(calling); close(listening) }
        var address = sockaddr_in(), size = socklen_t(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let isConnected = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listening, $0, size) == 0 && listen(listening, 1) == 0 && getsockname(listening, $0, &size) == 0 && connect(calling, $0, size) == 0 && getsockname(calling, $0, &size) == 0
            }
        }
        try #require(isConnected)
        let port = try #require(NWEndpoint.Port(rawValue: UInt16(bigEndian: address.sin_port)))
        do { try await NetworkStream(localCall(port)).start(timeout: 5); Issue.record("Somebody is there") } catch { #expect(OpeningProblem(error) == .notRunning, "\(error)") }
    }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct OpeningTests {
    struct Computer: Identifiable, Equatable { let id: String; var name: String, look = "laptop", isReady = true }

    /// Until the question is there.
    func wait(_ what: () -> Bool) async throws { while !what() { try await Task.sleep(for: .milliseconds(5)) } }

    @Test func onlyTheFirstPressCounts() {
        let opening = Opening()
        #expect(opening.begin("a", name: "Air") && !opening.begin("b", name: "Pro"))
        #expect(opening.opening == "a" && opening.name == "Air")
        opening.end(isOpen: true)
        #expect(!opening.begin("b", name: "Pro") && opening.pressed == "a" && opening.name == "Air")
        opening.closed()
        #expect(opening.begin("b", name: "Pro") && opening.name == "Pro")
    }

    @Test func thePressedOneStaysAsItWas() {
        let air = Computer(id: "a", name: "Air"), pro = Computer(id: "b", name: "Pro")
        #expect(HomeRow.with([pro], pressed: nil) == [pro])
        // Gone from the list, and renamed with another look.
        for found in [[pro], [Computer(id: "a", name: "Other", look: "tower"), pro]] {
            let row = HomeRow.with(found, pressed: air)
            #expect(row.count == 2 && row[HomeRow.front(of: row, pressed: "a", chosen: "b", isReady: \.isReady)] == air)
        }
        let row = [Computer(id: "c", name: "Away", isReady: false), air, pro]
        #expect(HomeRow.front(of: row, pressed: nil, chosen: "b", isReady: \.isReady) == 2)
        #expect(HomeRow.front(of: row, pressed: nil, chosen: "gone", isReady: \.isReady) == 1)
        #expect(HomeRow.front(of: [], pressed: nil, chosen: nil, isReady: \Computer.isReady) == 0)
    }

    @Test func afterTheYesItHasTheNameItIsSavedUnder() async throws {
        for matches in [true, false] {
            let opening = Opening()
            _ = opening.begin("a", name: "Office PC")
            async let answer = opening.confirm(host: "Studio Mac", code: "123456")
            try await wait { opening.codeCheck != nil }
            #expect(opening.codeCheck == .init(picked: "Office PC", host: "Studio Mac", code: "123456") && opening.name == "Office PC")
            opening.answerCode(matches)
            #expect(await answer == matches)
            #expect(opening.name == (matches ? "Studio Mac" : "Office PC") && opening.codeCheck == nil)
        }
    }

    /// "Touch ID to open…" shows only while the system really asks.
    @Test func theStageSaysWhatHappens() async throws {
        let opening = Opening()
        opening.asks(true)
        #expect(opening.stage == .reaching)
        _ = opening.begin("a", name: "Air")
        #expect(opening.stage == .reaching)
        opening.asks(true)
        #expect(opening.stage == .biometric)
        opening.asks(false)
        #expect(opening.stage == .reaching)
        async let pin = opening.askPIN(.first)
        try await wait { opening.stage == .pin(.first) }
        opening.answerPIN(.biometric)
        #expect(opening.stage == .reaching)
        _ = await pin
        opening.cancel()
        opening.asks(true)
        #expect(opening.stage == .reaching)

        // A new one: after the yes and the question here, somebody there has to say yes too.
        opening.end(isOpen: false)
        _ = opening.begin("b", name: "Pro")
        async let answer = opening.confirm(host: "Pro", code: "123456")
        try await wait { opening.codeCheck != nil }
        opening.answerCode(true)
        #expect(await answer)
        opening.asks(true)
        #expect(opening.stage == .biometric)
        opening.asks(false)
        #expect(opening.stage == .theirYes)
        opening.end(isOpen: false)
        _ = opening.begin("a", name: "Air")
        opening.asks(false)
        #expect(opening.stage == .reaching)
    }

    @Test func cancelAnswersBothQuestionsAtOnce() async throws {
        let opening = Opening()
        _ = opening.begin("a", name: "Office PC")
        async let code = opening.confirm(host: "Studio Mac", code: "123456")
        try await wait { opening.codeCheck != nil }
        opening.cancel()
        // Too late.
        opening.answerCode(true)
        #expect(await code == false)
        #expect(opening.name == "Office PC")
        opening.end(isOpen: false)
        _ = opening.begin("a", name: "Air")
        async let pin = opening.askPIN(.first)
        try await wait { opening.stage == .pin(.first) }
        opening.cancel()
        opening.answerPIN(.pin("246810"))
        guard case .cancel = await pin else { Issue.record("The PIN went on"); return }
    }

    @Test func aLateQuestionIsNeverShown() async throws {
        let opening = Opening()
        func asksNothing() async {
            #expect(await opening.confirm(host: "Studio Mac", code: "123456") == false)
            guard case .cancel = await opening.askPIN(.first) else { Issue.record("The PIN went on"); return }
            #expect(opening.codeCheck == nil && opening.stage == .reaching)
        }
        await asksNothing()
        _ = opening.begin("a", name: "Air")
        opening.cancel()
        await asksNothing()
        opening.end(isOpen: false)
        await asksNothing()
        // The next try asks again.
        _ = opening.begin("a", name: "Air")
        async let pin = opening.askPIN(.first)
        try await wait { opening.stage == .pin(.first) }
        opening.answerPIN(.pin("246810"))
        guard case .pin("246810") = await pin else { Issue.record("It didn't ask"); return }
    }
}

@Suite struct NameWordsTests {
    @Test func aNameStaysOnOneLine() {
        #expect("Studio\u{2028}Mac\u{2029}Air".asDeviceName == "Studio Mac Air" && "\u{2029}\u{2028}".asDeviceName == "Unnamed device" && "Stu\ndio\u{202E}".asDeviceName == "Studio")
        #expect(String(repeating: "\u{2028}a", count: 60).asDeviceName.unicodeScalars.count <= 48)
    }

    @Test func bothNamesOnlyWhenTheyDiffer() {
        #expect(NameWords.picked("Office PC", "Studio Mac") == "You picked \u{2068}Office PC\u{2069}. It will be saved as \u{2068}Studio Mac\u{2069}.")
        for (one, other) in [("Studio", "Studio"), (" Studio ", "Studio"), ("Stu\u{200B}dio", "Studio"), ("Caf\u{E9}", "Cafe\u{301}"), ("my pc local", "my.pc.local"), ("Studio.", "Studio")] { #expect(NameWords.picked(one, other) == "") }
        for (one, other) in [("Studio", "studio"), ("Studio Mac", "StudioMac"), ("Studio  Mac", "Studio Mac")] { #expect(NameWords.picked(one, other) != "") }
    }

    @Test func theWords() {
        #expect(NameWords.pin("Air") == "PIN to open \u{2068}Air\u{2069}" && NameWords.code("Air") == "Does \u{2068}Air\u{2069} show this code?")
        #expect(NameWords.gone("Air") == "\u{2068}Air\u{2069} is no longer paired. Pair it again.")
        #expect(NameWords.wrong(1) == "Wrong PIN. 1 try left." && NameWords.wrong(2) == "Wrong PIN. 2 tries left.")
    }
}
