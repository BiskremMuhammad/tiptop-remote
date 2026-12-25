import AuthenticationServices
import CryptoKit
import Foundation

/// Ways to say who you are. Each returns an ID token made for one nonce, which the server checks with Apple or Google.
@MainActor
public enum SignIn {
    /// Google in the system's own sign-in sheet, straight from this device to Google. `client` is an OAuth client of type iOS, which has no secret.
    public static func google(client: String) -> AccountService.Provider {
        .init(id: "google") { nonce in
            let scheme = client.split(separator: ".").reversed().joined(separator: "."), redirect = scheme + ":/signin"
            let verifier = Data.random(32).urlBase64, state = Data.random(16).urlBase64
            var page = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
            page.queryItems = [
                .init(name: "client_id", value: client), .init(name: "redirect_uri", value: redirect), .init(name: "response_type", value: "code"),
                .init(name: "scope", value: "openid email profile"), .init(name: "nonce", value: nonce), .init(name: "state", value: state),
                .init(name: "code_challenge", value: Data(SHA256.hash(data: Data(verifier.utf8))).urlBase64), .init(name: "code_challenge_method", value: "S256"),
                .init(name: "prompt", value: "select_account"),
            ]
            page.percentEncodedQuery = page.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            let sheet = await Sheet()
            let answer = try await sheet.open(page.url!, scheme: scheme)
            let items = URLComponents(url: answer, resolvingAgainstBaseURL: false)?.queryItems ?? []
            guard items.first(where: { $0.name == "state" })?.value == state, let code = items.first(where: { $0.name == "code" })?.value else { throw AccountError.signInFailed }

            var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
            request.httpMethod = "POST"
            var form = URLComponents()
            form.queryItems = [.init(name: "client_id", value: client), .init(name: "code", value: code), .init(name: "code_verifier", value: verifier),
                               .init(name: "grant_type", value: "authorization_code"), .init(name: "redirect_uri", value: redirect)]
            request.httpBody = Data((form.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            struct Reply: Decodable { var id_token: String }
            let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200, let reply: Reply = try? data.decoded() else { throw AccountError.signInFailed }
            return .init(idToken: reply.id_token)
        }
    }

    public static func apple() -> AccountService.Provider {
        #if os(macOS)
        // Apple allows its built-in way only in apps from the App Store.
        appleInBrowser { let sheet = Sheet(); return try await sheet.open($0, scheme: AppleInBrowser.scheme) }
        #else
        .init(id: "apple") { nonce in let sheet = await AppleSheet(); return try await sheet.ask(nonce) }
        #endif
    }

    /// `open` shows Apple's page and returns the address that led back here.
    static func appleInBrowser(open: @escaping @MainActor @Sendable (URL) async throws -> URL) -> AccountService.Provider {
        .init(id: "apple", through: { server, nonce in
            guard try await server.offersAppleInBrowser() else { throw AccountError.noAppleHere }
            try Task.checkCancellation()
            let ours = AppleInBrowser()
            let code = try ours.code(in: await open(ours.page(nonce: nonce, server: server.url)))
            let answer = try await server.collect(code: code, secret: ours.secret)
            return .init(idToken: answer.idToken, name: answer.name)
        })
    }

    /// Only a development server accepts this.
    public static func test(name: String) -> AccountService.Provider {
        .init(id: "test") { nonce in .init(idToken: String(decoding: try JSONEncoder().encode(["sub": name, "nonce": nonce]), as: UTF8.self)) }
    }
}

/// One sign-in on Apple's page. Apple answers only to a server, so ours passes it on: see "Signing in with Apple in a browser" in packages/protocol/ACCOUNT.md.
struct AppleInBrowser {
    /// Only our server sends the browser there, and only the window that this app opened catches it.
    static let scheme = "com.biskremer.tiptop"
    static let servicesID = "com.biskremer.tiptop.web"

    /// Comes back through the browser, and shows that the answer belongs to this sign-in and not to one that somebody else started.
    private let random = Data.random(32)
    /// Never goes through the browser. Without it nobody gets anything for the code.
    let secret = Data.random(32)

    func page(nonce: String, server: URL) -> URL {
        let items = [
            ("client_id", Self.servicesID), ("redirect_uri", server.appending(path: "v1/apple/return").absoluteString),
            ("response_type", "code id_token"), ("response_mode", "form_post"), ("scope", "name email"), ("nonce", nonce),
            ("state", "mac.\(random.hex).\(Data(SHA256.hash(data: secret)).hex)"),
        ]
        // Strictly: a + in the nonce would arrive as a space, and the sign-in would fail now and then.
        let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return URL(string: "https://appleid.apple.com/auth/authorize?" + items.map { "\($0)=\($1.addingPercentEncoding(withAllowedCharacters: plain)!)" }.joined(separator: "&"))!
    }

    /// The pickup code. An answer to this sign-in without one is a no.
    func code(in answer: URL) throws -> String {
        let items = URLComponents(url: answer, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard items.first(where: { $0.name == "state" })?.value == random.hex else { throw AccountError.signInFailed }
        guard let code = items.first(where: { $0.name == "code" })?.value else { throw IdentityError.cancelled }
        return code
    }
}

@MainActor
private final class Sheet: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?

    func open(_ url: URL, scheme: String) async throws -> URL {
        let (answers, feed) = AsyncThrowingStream.makeStream(of: URL.self)
        let session = ASWebAuthenticationSession(url: url, callbackURLScheme: scheme) { @Sendable answer, error in
            if let answer { feed.yield(answer); feed.finish() }
            else { feed.finish(throwing: (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin ? IdentityError.cancelled : AccountError.signInFailed) }
        }
        session.presentationContextProvider = self
        self.session = session
        if !session.start() { feed.finish(throwing: AccountError.signInFailed) }
        return try await withTaskCancellationHandler {
            for try await answer in answers { return answer }
            throw AccountError.signInFailed
        } onCancel: {
            Task { @MainActor in self.session?.cancel() }
        }
    }
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { frontWindow }
}

@MainActor
private var frontWindow: ASPresentationAnchor {
    #if os(macOS)
    NSApp.keyWindow ?? NSApp.windows.first { $0.isVisible } ?? .init()
    #else
    // The app's own window. The lock's may have the keys, and it goes away with everything on it.
    let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap { $0.windows }.filter { $0.windowLevel == .normal && !$0.isHidden }
    return windows.first { $0.isKeyWindow } ?? windows.first ?? .init()
    #endif
}

#if !os(macOS)
@MainActor
private final class AppleSheet: NSObject, ASAuthorizationControllerDelegate, ASAuthorizationControllerPresentationContextProviding {
    private var continuation: CheckedContinuation<AccountService.Identity, Error>?
    private var controller: ASAuthorizationController?

    func ask(_ nonce: String) async throws -> AccountService.Identity {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled { return continuation.resume(throwing: IdentityError.cancelled) }
                self.continuation = continuation
                let request = ASAuthorizationAppleIDProvider().createRequest()
                request.requestedScopes = [.email, .fullName]
                request.nonce = nonce
                let controller = ASAuthorizationController(authorizationRequests: [request])
                controller.delegate = self
                controller.presentationContextProvider = self
                self.controller = controller
                controller.performRequests()
            }
        } onCancel: {
            // A sheet that got lost never answers, so this doesn't wait for it.
            Task { @MainActor in
                self.finish(.failure(IdentityError.cancelled))
                self.controller?.cancel()
            }
        }
    }
    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor { frontWindow }
    private func finish(_ result: Result<AccountService.Identity, Error>) { continuation?.resume(with: result); continuation = nil }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
        guard let person = authorization.credential as? ASAuthorizationAppleIDCredential, let token = person.identityToken else { return finish(.failure(AccountError.signInFailed)) }
        // Apple says the name only the first time.
        finish(.success(.init(idToken: String(decoding: token, as: UTF8.self), name: person.fullName?.formatted())))
    }
    func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        finish(.failure((error as? ASAuthorizationError)?.code == .canceled ? IdentityError.cancelled : AccountError.signInFailed))
    }
}
#endif

private extension Data {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
    var urlBase64: String { base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
}
