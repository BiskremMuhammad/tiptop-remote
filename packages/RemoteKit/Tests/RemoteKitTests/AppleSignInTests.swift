import Foundation
import Testing
@testable import RemoteKit

/// Apple's sign-in in a browser, with the real server and a key of our own as Apple's. The test does the browser's work, so Apple's real page and its window stay untested.
/// Needs `cargo build -p tiptop-server --example apple`.
private let program = RustPeer.example("apple")

/// One after the other, because each one starts a server, and that makes an RSA key first.
@MainActor @Suite(.serialized, .enabled(if: program != nil), .timeLimit(.minutes(2)))
struct AppleSignInTests {
    /// Our server together with "Apple's page". Both end with the test.
    @MainActor final class Apple {
        let server: URL, page: URL
        private let process = Process(), input = Pipe()

        init(isOn: Bool = true, takesNew: Bool = true) async throws {
            let folder = URL.temporaryDirectory.appending(path: "tiptop-tests/\(UUID().uuidString)"), output = Pipe()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            process.executableURL = program
            process.arguments = [folder.appending(path: "server.db").path] + (isOn ? [] : ["off"]) + (takesNew ? [] : ["closed"])
            process.standardInput = input
            process.standardOutput = output
            try process.run()
            // On a thread of its own. The server makes a key first, and waiting for that here held up every test that needs the main thread.
            let file = output.fileHandleForReading
            let said = await withCheckedContinuation { said in
                Thread.detachNewThread {
                    var line = Data()
                    while !line.contains(10), case let more = file.availableData, !more.isEmpty { line += more }
                    said.resume(returning: line)
                }
            }
            let addresses = String(decoding: said.prefix { $0 != 10 }, as: UTF8.self).split(separator: " ").compactMap { URL(string: String($0)) }
            try #require(addresses.count == 2)
            (server, page) = (addresses[0], addresses[1])
        }
        deinit { process.terminate() }

        /// Google's answer, with our key as Google's.
        var google: AccountService.Provider {
            .init(id: "google") { [page] nonce in
                // Strictly: a + would arrive as a space.
                let nonce = nonce.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
                let (token, _) = try await URLSession.shared.data(from: URL(string: "google?nonce=\(nonce)", relativeTo: page)!)
                return .init(idToken: String(decoding: token, as: UTF8.self))
            }
        }

        /// The person signs in or says no, and the browser is led back.
        func signIn(_ address: URL, saysNo: Bool = false) async throws -> URL {
            #expect(address.scheme == "https" && address.host() == "appleid.apple.com" && address.path() == "/auth/authorize")
            var asked = URLComponents(url: page, resolvingAgainstBaseURL: false)!
            asked.percentEncodedQuery = address.query(percentEncoded: true)
            let (form, answer) = try await URLSession.shared.data(from: asked.url!)
            try #require((answer as? HTTPURLResponse)?.statusCode == 200, "\(String(decoding: form, as: UTF8.self))")
            var request = URLRequest(url: server.appending(path: "v1/apple/return"))
            request.httpMethod = "POST"
            request.httpBody = saysNo ? form.prefix { $0 != UInt8(ascii: "&") } + Data("&error=user_cancelled_authorize".utf8) : form
            let (_, back) = try await URLSession.shared.data(for: request, delegate: Stay())
            let led = try #require(back as? HTTPURLResponse)
            #expect(led.statusCode == 303)
            return try #require(led.value(forHTTPHeaderField: "Location").flatMap(URL.init))
        }
    }
    /// Shows where the browser is sent instead of going there.
    private final class Stay: NSObject, URLSessionTaskDelegate {
        func urlSession(_: URLSession, task: URLSessionTask, willPerformHTTPRedirection: HTTPURLResponse, newRequest: URLRequest) async -> URLRequest? { nil }
    }

    private func machine(_ apple: Apple) throws -> AccountServerTests.Machine { try .init("Studio", through: apple.server) }

    private func until(_ what: String, _ check: () -> Bool) async throws {
        let end = Date.now + 15
        while !check() {
            guard Date.now < end else { Issue.record("never happened: \(what)"); throw CancellationError() }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test func thePersonSignsInAndTheirNameIsSuggested() async throws {
        let apple = try await Apple(), mac = try machine(apple)
        await mac.account.signIn(SignIn.appleInBrowser { address in
            let back = try await apple.signIn(address)
            #expect(back.scheme == AppleInBrowser.scheme)
            return back
        })
        #expect(mac.account.phase == .active && mac.account.problem == nil, "\(mac.account.problem ?? "")")
        mac.account.recoveryCodeSaved()
        try await until("the name is there") { mac.account.name == "Sam Doe" }

        // Later Macs of the same person come to the same account, and wait for the first one.
        let other = try machine(apple)
        await other.account.signIn(SignIn.appleInBrowser { try await apple.signIn($0) })
        #expect(other.account.phase == .waiting(code: nil) && other.account.problem == nil)
        try await until("the first one is asked") { mac.account.request != nil }
    }

    /// Back where they were, and nothing to read: they know what they did.
    @Test func closingTheWindowOrSayingNoIsNoError() async throws {
        let apple = try await Apple(), mac = try machine(apple)
        await mac.account.signIn(SignIn.appleInBrowser { _ in throw IdentityError.cancelled })
        #expect(mac.account.phase == .signedOut && mac.account.problem == nil)
        await mac.account.signIn(SignIn.appleInBrowser { try await apple.signIn($0, saysNo: true) })
        #expect(mac.account.phase == .signedOut && mac.account.problem == nil)
        await mac.account.signIn(SignIn.appleInBrowser { try await apple.signIn($0) })
        #expect(mac.account.phase == .active, "and then it still works")
    }

    /// "Not now" in the app while the page is still open somewhere.
    @Test func thePersonCanComeBackWithoutAnAnswer() async throws {
        let apple = try await Apple(), mac = try machine(apple)
        var isOpen = false
        let signingIn = Task { await mac.account.signIn(SignIn.appleInBrowser { address in
            isOpen = true
            try await Task.sleep(for: .seconds(60))
            return address
        }) }
        try await until("the page is open") { isOpen }
        #expect(mac.account.phase == .working)
        mac.account.stopAsking()
        try await until("it ends") { mac.account.phase == .signedOut }
        await signingIn.value
        #expect(mac.account.problem == nil)
        // Nothing is asked now, so this must not touch what comes next.
        mac.account.stopAsking()
        await mac.account.signIn(SignIn.appleInBrowser { try await apple.signIn($0) })
        #expect(mac.account.phase == .active)
    }

    /// Before the page opens, while the app still fetches the nonce.
    @Test func comingBackEarlyOpensNoPage() async throws {
        let apple = try await Apple(), mac = try machine(apple)
        let signingIn = Task { await mac.account.signIn(SignIn.appleInBrowser { address in Issue.record("opened"); return address }) }
        while mac.account.phase != .working { await Task.yield() }
        mac.account.stopAsking()
        await signingIn.value
        #expect(mac.account.phase == .signedOut && mac.account.problem == nil)
    }

    /// Apple has answered, but our server doesn't know yet.
    @Test func comingBackLateSignsNobodyIn() async throws {
        /// The last step before our server hears of it.
        struct Watched: SigningKey {
            let key = SoftwareKey(), signs: @MainActor @Sendable () -> Void
            var publicKey: Data { key.publicKey }
            func sign(_ message: Data, reason: String) async throws -> Data { await signs(); return try await key.sign(message, reason: reason) }
        }
        let apple = try await Apple(), viewerKey = SoftwareKey()
        var account: AccountService!, isLeaving = true
        let folder = URL.temporaryDirectory.appending(path: "tiptop-tests/\(UUID().uuidString)")
        account = try #require(try AccountService(server: apple.server, lists: PlainLists(folder), viewerKey: viewerKey, deviceKey: Watched { if isLeaving { account.stopAsking() } }, name: "Studio", platform: .mac, look: nil))
        await account.signIn(SignIn.appleInBrowser { try await apple.signIn($0) })
        #expect(account.phase == .signedOut && account.problem == nil && viewerKey.used.value == 0)
        isLeaving = false
        await account.signIn(SignIn.appleInBrowser { try await apple.signIn($0) })
        #expect(account.phase == .active, "and then it still works")
    }

    /// The app may be left and locked before the page opens, and again while it is open, to fetch a code. "Not now" still counts then.
    @Test func aLockedAppSignsInOnlyOnceItIsOpen() async throws {
        let apple = try await Apple(), mac = try machine(apple)
        var isLocked = false, waits = 0, pages = 0
        mac.account.untilUnlocked = {
            waits += 1
            while isLocked { try await Task.sleep(for: .milliseconds(20)) }
        }
        for saysNo in [true, false] {
            (isLocked, waits, pages) = (true, 0, 0)
            let signingIn = Task { await mac.account.signIn(SignIn.appleInBrowser { address in
                pages += 1
                let answer = try await apple.signIn(address)
                isLocked = true
                return answer
            }) }
            try await until("it waits before the page") { waits == 1 }
            try await Task.sleep(for: .milliseconds(200))
            #expect(pages == 0 && mac.account.phase == .working)
            isLocked = false
            try await until("it waits with Apple's answer") { waits == 2 }
            try await Task.sleep(for: .milliseconds(200))
            #expect(pages == 1 && mac.account.phase == .working)
            if saysNo { mac.account.stopAsking() }
            isLocked = false
            await signingIn.value
            #expect(mac.account.phase == (saysNo ? .signedOut : .active) && mac.account.problem == nil)
        }
    }

    /// Leaving to fetch a code and coming back. The server doesn't know this device yet, and must not be asked about it.
    @Test func comingBackDuringASignInDoesNotEndIt() async throws {
        let apple = try await Apple(), mac = try machine(apple)
        var isLocked = true, isWaiting = false
        mac.account.untilUnlocked = {
            isWaiting = true
            while isLocked { try await Task.sleep(for: .milliseconds(20)) }
        }
        let signingIn = Task { await mac.account.signIn(SignIn.appleInBrowser { try await apple.signIn($0) }) }
        try await until("it waits for the lock") { isWaiting }
        mac.account.pause()
        mac.account.resume()
        try await Task.sleep(for: .seconds(1))
        #expect(mac.account.phase == .working && mac.account.problem == nil)
        isLocked = false
        await signingIn.value
        #expect(mac.account.phase == .active && mac.account.problem == nil)
        try await until("it connects by itself") { mac.account.isConnected }
    }

    @Test func anAnswerToAnotherSignInIsRefused() async throws {
        let apple = try await Apple(), mac = try machine(apple), failed = AccountError.signInFailed.localizedDescription
        // Somebody else's finished sign-in, slipped to this person: with its own random value, and with ours.
        for keepsOurs in [false, true] {
            await mac.account.signIn(SignIn.appleInBrowser { address in
                let nonce = try await AccountServer(url: apple.server)!.challenge().base64EncodedString()
                let theirs = try await apple.signIn(AppleInBrowser().page(nonce: nonce, server: apple.server))
                guard keepsOurs else { return theirs }
                var mixed = URLComponents(url: try await apple.signIn(address), resolvingAgainstBaseURL: false)!
                let code = URLComponents(url: theirs, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "code" }!
                mixed.queryItems = mixed.queryItems!.map { $0.name == "code" ? code : $0 }
                return mixed.url!
            })
            #expect(mac.account.phase == .signedOut && mac.account.problem == failed, "with our random value: \(keepsOurs)")
        }
    }

    @Test func aServerThatDoesntKnowItSaysSoBeforeApplesPageOpens() async throws {
        let apple = try await Apple(isOn: false), mac = try machine(apple)
        await mac.account.signIn(SignIn.appleInBrowser { address in Issue.record("opened"); return address })
        #expect(mac.account.phase == .signedOut && mac.account.problem == AccountError.noAppleHere.localizedDescription)
    }

    /// Not "try again": that never helps here.
    @Test(arguments: [false, true]) func whoeverHasNoAccountOnAServerWithoutNewOnesHearsThat(takesNew: Bool) async throws {
        let apple = try await Apple(takesNew: takesNew)
        for provider in [apple.google, SignIn.appleInBrowser { try await apple.signIn($0) }] {
            let mac = try machine(apple)
            await mac.account.signIn(provider)
            #expect(mac.account.phase == (takesNew ? .active : .signedOut), "\(provider.id)")
            #expect(mac.account.problem == (takesNew ? nil : "New accounts aren't open yet. Have one? Sign in as you did before."), "\(provider.id)")
        }
    }
}

/// These need no server.
struct AppleAddressTests {
    @Test func everythingInApplesAddressArrivesAsItWas() throws {
        let nonce = Data(repeating: 0xFB, count: 31).base64EncodedString() + "/+=", server = URL(string: "https://api.example.com")!
        let page = AppleInBrowser().page(nonce: nonce, server: server), query = try #require(page.query(percentEncoded: true))
        #expect(nonce.contains("+") && query.contains("nonce=" + nonce.replacing("+", with: "%2B").replacing("/", with: "%2F").replacing("=", with: "%3D")))
        #expect(query.contains("&response_type=code%20id_token&response_mode=form_post&scope=name%20email&") && query.contains("redirect_uri=https%3A%2F%2Fapi.example.com%2Fv1%2Fapple%2Freturn&"))
        let state = try #require(query.split(separator: "&").last).split(separator: "=")[1].split(separator: ".")
        #expect(state.count == 3 && state[0] == "mac" && state[1...].allSatisfy { $0.wholeMatch(of: /[0-9a-f]{64}/) != nil })
    }

    @Test func theSecretStaysHere() throws {
        let one = AppleInBrowser(), other = AppleInBrowser(), page = one.page(nonce: "n", server: URL(string: "https://api.example.com")!).absoluteString
        #expect(one.secret.count == 32 && one.secret != other.secret)
        #expect(!page.contains(one.secret.map { String(format: "%02x", $0) }.joined()) && !page.contains(one.secret.base64EncodedString().prefix(20)))
    }
}
