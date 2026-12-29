import Foundation

/// The account server's API. Nothing it says is believed without a signature: see packages/protocol/ACCOUNT.md.
final class AccountServer: @unchecked Sendable {
    enum Standing: String, Decodable { case new, pending, active }
    struct SignedIn: Decodable {
        var account: String; var deviceId: String; var state: Standing; var token: String
        /// Whether `insteadOf` would work. An older server doesn't say.
        var canStartOwn: Bool?
    }
    struct Token: Decodable { var state: Standing; var token: String }
    struct Presence: Decodable, Equatable { var id: String; var online: Bool; var hosting: Bool; var lastSeen: Int64? }
    struct Join: Decodable {
        struct Answer: Codable { var nonce: Data; var head: Data; var by: String? }
        struct Reveal: Codable { var nonce: Data; var device: Data }
        var id: String, commit: Data, platform: String?, answer: Answer?, reveal: Reveal?, declined: Bool?
    }
    struct Hint: Decodable { var changed: String?; var call: String? }

    let url: URL
    private let session: URLSession
    /// What this app says about itself, see `appName`.
    private let app: String?
    private let lock = NSLock()
    private var token: String?
    private var tokenDate = Date.distantPast
    /// Tokens last an hour.
    var tokenIsFresh: Bool { lock.withLock { token != nil && tokenDate.timeIntervalSinceNow > -45 * 60 } }

    /// Plain HTTP only reaches a server on this Mac or this network, for development.
    init?(url: URL, app: String? = nil) {
        guard let host = url.host(), url.scheme == "https" || url.scheme == "http" && Self.isLocal(host) else { return nil }
        self.url = url
        self.app = app
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.waitsForConnectivity = false
        session = URLSession(configuration: configuration)
    }

    /// The version of this app, as ACCOUNT.md has it: `ios 0.26.1229 1`. Nil if that isn't a version. An app without a build number says 0.
    static func appName(_ platform: DeviceRecord.Platform, version: String?, build: String?) -> String? {
        let digits = UInt8(ascii: "0")...UInt8(ascii: "9")
        guard let version, (1...20).contains(version.utf8.count), version.utf8.allSatisfy({ digits.contains($0) || $0 == UInt8(ascii: ".") }) else { return nil }
        let number = build.flatMap { $0.utf8.allSatisfy(digits.contains) ? UInt64($0) : nil } ?? 0
        return "\(platform.rawValue) \(version) \(number)"
    }

    static func isLocal(_ host: String) -> Bool {
        if host == "localhost" || host == "::1" || host.hasSuffix(".local") { return true }
        let parts = host.split(separator: ".").compactMap { UInt8($0) }
        guard parts.count == 4, host.split(separator: ".").count == 4 else { return false }
        return parts[0] == 127 || parts[0] == 10 || parts[0] == 192 && parts[1] == 168 || parts[0] == 172 && (16...31).contains(parts[1])
    }

    /// Signed messages name the server, so a signature given to one is useless at another.
    func message(_ label: String, _ parts: Data...) -> Data { parts.reduce(Data(label.utf8) + Data(url.host()!.utf8) + [0], +) }

    func use(_ token: String?) { lock.withLock { self.token = token; tokenDate = .now } }

    // MARK: Calls

    func challenge() async throws -> Data {
        struct Reply: Decodable { var nonce: Data }
        return try await call("POST", "challenge", as: Reply.self).nonce
    }
    /// `insteadOf`: an account that isn't theirs, for a new one of their own. Call `use` with the token if it is still wanted.
    func signIn(provider: String, idToken: String, nonce: Data, device: Data, signature: Data, insteadOf: String? = nil) async throws -> SignedIn {
        struct Body: Encodable { var provider, idToken: String; var nonce, device, signature: Data; var insteadOf: String? }
        return try await call("POST", "signin", Body(provider: provider, idToken: idToken, nonce: nonce, device: device, signature: signature, insteadOf: insteadOf), as: SignedIn.self)
    }
    /// Whether it passes on what Apple says in a browser. Asked before Apple's page opens, or the person would sign in there for nothing.
    func offersAppleInBrowser() async throws -> Bool {
        do { try await call("GET", "apple/app") } catch let refusal as Refusal where refusal.status == 404 { return false }
        return true
    }
    /// `name` comes from the browser, so it is only a suggestion.
    struct Collected: Decodable { var idToken: String; var name: String? }
    func collect(code: String, secret: Data) async throws -> Collected {
        struct Body: Encodable { var code: String; var secret: Data }
        return try await call("POST", "apple/collect", Body(code: code, secret: secret), as: Collected.self)
    }
    /// Call `use` with the token if it is still wanted.
    func renew(device: String, nonce: Data, signature: Data) async throws -> Token {
        struct Body: Encodable { var deviceId: String; var nonce, signature: Data }
        return try await call("POST", "token", Body(deviceId: device, nonce: nonce, signature: signature), as: Token.self)
    }
    /// The list comes in pages, until there is an empty one.
    func entries(after sequence: Int) async throws -> [AccountEntry] {
        struct Reply: Decodable { var entries: [AccountEntry] }
        var all: [AccountEntry] = []
        while true {
            let page = try await call("GET", "entries?after=\(sequence + all.count)", as: Reply.self).entries
            if page.isEmpty { return all }
            all += page
            guard all.count <= Self.mostEntries else { throw AccountError.server("tooLong") }
        }
    }
    struct Head: Decodable { var sequence: Int; var previous: Data }
    func head() async throws -> Head { try await call("GET", "head", as: Head.self) }
    func post(_ entry: AccountEntry) async throws { try await call("POST", "entries", entry) }
    func devices() async throws -> [Presence] {
        struct Reply: Decodable { var devices: [Presence] }
        return try await call("GET", "devices", as: Reply.self).devices
    }
    struct Profile: Codable { var version: Int; var body: Data? }
    /// The body is left out when `version` is the one the server has.
    func profile(unless version: Int) async throws -> Profile { try await call("GET", "profile?have=\(version)", as: Profile.self) }
    /// 409 when another device was quicker.
    func setProfile(_ body: Data, version: Int) async throws { try await call("PUT", "profile", Profile(version: version, body: body)) }
    func ask(commit: Data) async throws -> String {
        struct Body: Encodable { var commit: Data }
        struct Reply: Decodable { var id: String }
        return try await call("POST", "joins", Body(commit: commit), as: Reply.self).id
    }
    func joins() async throws -> [Join] {
        struct Reply: Decodable { var joins: [Join] }
        return try await call("GET", "joins", as: Reply.self).joins
    }
    func answer(_ id: String, _ answer: Join.Answer) async throws { try await call("POST", "joins/\(id)/answer", answer) }
    func reveal(_ id: String, _ reveal: Join.Reveal) async throws { try await call("POST", "joins/\(id)/reveal", reveal) }
    func decline(_ id: String) async throws { try await call("POST", "joins/\(id)/decline") }
    /// For a device that forgets its token right after this. Nobody waits for the answer.
    func declineAndGo(_ id: String) {
        let request = request("POST", "joins/\(id)/decline")
        Task { [session] in if let (bytes, _) = try? await session.bytes(for: request) { bytes.task.cancel() } }
    }
    /// Where Apple reaches this device. Both are false when this server can't notify it.
    func setPush(address: Data, sandbox: Bool) async throws -> Bool {
        struct Body: Encodable { var address: Data; var sandbox: Bool }
        do { try await call("PUT", "push", Body(address: address, sandbox: sandbox)) } catch let refusal as Refusal where refusal.status == 404 { return false }
        return true
    }
    func unsetPush() async throws -> Bool {
        do { try await call("DELETE", "push") } catch let refusal as Refusal where refusal.status == 404 { return false }
        return true
    }
    func deleteAccount(nonce: Data, signature: Data) async throws {
        struct Body: Encodable { var nonce, signature: Data }
        try await call("DELETE", "account", Body(nonce: nonce, signature: signature))
    }
    struct Way: Decodable { var provider: String; var made: Bool }
    func signIns() async throws -> [Way] {
        struct Reply: Decodable { var signIns: [Way] }
        return try await call("GET", "signins", as: Reply.self).signIns
    }
    func takeOff(_ provider: String, nonce: Data, signature: Data) async throws {
        struct Body: Encodable { var nonce, signature: Data }
        try await call("DELETE", "signins/\(provider)", Body(nonce: nonce, signature: signature))
    }

    /// `path` such as `live` or `relay?to=…`.
    func socket(_ path: String) -> URLSessionWebSocketTask { session.webSocketTask(with: request("GET", path)) }

    // MARK: Plumbing

    struct Refusal: Error, Equatable { var status: Int; var code: String }
    /// Nothing the server has to say is longer. A dishonest one could fill the memory otherwise.
    private static let largestAnswer = 1 << 20
    private static let mostEntries = 1100

    /// Whether the server may have done what we asked although we never heard so.
    static func isUnknown(_ error: Error) -> Bool {
        if let refusal = error as? Refusal { return !(400..<500).contains(refusal.status) || refusal.status == 408 }
        return error as? AccountError == .offline
    }
    private struct Nothing: Codable {}
    private struct Failure: Decodable { var error: String }

    private func request(_ method: String, _ path: String) -> URLRequest {
        var request = URLRequest(url: URL(string: "v1/" + path, relativeTo: url.appending(path: "/"))!)
        request.httpMethod = method
        if let token = lock.withLock({ token }) { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        return request
    }

    private func call(_ method: String, _ path: String, _ body: (some Encodable)? = Nothing?.none) async throws { _ = try await send(method, path, body) }
    private func call<T: Decodable>(_ method: String, _ path: String, _ body: (some Encodable)? = Nothing?.none, as type: T.Type) async throws -> T {
        do { return try await send(method, path, body).decoded() } catch is DecodingError { throw AccountError.server("reply") }
    }

    private func send(_ method: String, _ path: String, _ body: (some Encodable)?) async throws -> Data {
        var request = request(method, path)
        // Nowhere else: a token lasts an hour, so the server never needs it more often.
        if let app, method == "POST", path == "signin" || path == "token" { request.setValue(app, forHTTPHeaderField: "Tiptop-App") }
        if let body {
            request.httpBody = try JSONEncoder().encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        var data = Data()
        let response: URLResponse
        do {
            let bytes: URLSession.AsyncBytes
            (bytes, response) = try await session.bytes(for: request)
            defer { bytes.task.cancel() }
            for try await byte in bytes {
                data.append(byte)
                guard data.count <= Self.largestAnswer else { throw AccountError.server("tooLong") }
            }
        }
        catch let error as URLError where error.code == .cancelled { throw CancellationError() }
        catch is URLError { throw AccountError.offline }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if (200..<300).contains(status) { return data }
        if status == 429 { throw AccountError.busy }
        throw Refusal(status: status, code: (try? data.decoded(as: Failure.self))?.error ?? "")
    }
}
