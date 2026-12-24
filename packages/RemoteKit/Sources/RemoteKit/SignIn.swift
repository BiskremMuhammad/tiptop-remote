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
        .init(id: "apple") { nonce in let sheet = await AppleSheet(); return try await sheet.ask(nonce) }
    }

    /// Only a development server accepts this.
    public static func test(name: String) -> AccountService.Provider {
        .init(id: "test") { nonce in .init(idToken: String(decoding: try JSONEncoder().encode(["sub": name, "nonce": nonce]), as: UTF8.self)) }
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
        for try await answer in answers { return answer }
        throw AccountError.signInFailed
    }
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { frontWindow }
}

@MainActor
private var frontWindow: ASPresentationAnchor {
    #if os(macOS)
    NSApp.keyWindow ?? NSApp.windows.first { $0.isVisible } ?? .init()
    #else
    UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? .init()
    #endif
}

@MainActor
private final class AppleSheet: NSObject, ASAuthorizationControllerDelegate, ASAuthorizationControllerPresentationContextProviding {
    private var continuation: CheckedContinuation<AccountService.Identity, Error>?
    private var controller: ASAuthorizationController?

    func ask(_ nonce: String) async throws -> AccountService.Identity {
        try await withCheckedThrowingContinuation { continuation in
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

private extension Data {
    var urlBase64: String { base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
}
