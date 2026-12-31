import CryptoKit
import Foundation

/// Somebody the owner invited by mail gets new versions first. The link in the mail holds a number, and our website has a list with the SHA-256 of
/// every number that counts. The link, the list and the settings of this Mac can all come from anybody, so each is only taken in its exact form.
/// All that it decides is which of our two lists of versions is read. What goes in must be signed by us as always.
struct TestVersions {
    enum Answer: Equatable {
        case isIn, removed
        /// No list, or one that can't be read. Then nothing changes.
        case nothing
    }

    static let list = URL(string: "https://tiptop.biskremer.com/testers.json")!
    static let most = 100_000
    private static let start = "com.biskremer.tiptop://test/"
    private static let key = "TestVersions", seenKey = "TestVersionsSeen"
    private let settings: UserDefaults

    init(in settings: UserDefaults = .standard) { self.settings = settings }

    // MARK: The link

    /// The number in it. The address that Apple's sign-in comes back to begins with the same word, and is none of these.
    static func number(in link: String) -> String? {
        guard link.utf8.starts(with: start.utf8) else { return nil }
        let number = String(decoding: link.utf8.dropFirst(start.utf8.count), as: UTF8.self)
        return isHex(number, 32) ? number : nil
    }

    /// Exactly so many digits and small letters from a to f.
    private static func isHex(_ text: String, _ count: Int) -> Bool {
        text.utf8.count == count && text.utf8.allSatisfy { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains($0) }
    }

    // MARK: What this Mac keeps

    /// Only after a yes. Nil on every Mac that nobody invited.
    var number: String? { settings.string(forKey: Self.key).flatMap { Self.isHex($0, 32) ? $0 : nil } }
    /// That number was in the list at the last look.
    var isIn: Bool { number.map { $0 == settings.string(forKey: Self.seenKey) } ?? false }

    func join(_ number: String) {
        stop()
        settings.set(number, forKey: Self.key)
    }

    func stop() {
        settings.removeObject(forKey: Self.key)
        settings.removeObject(forKey: Self.seenKey)
    }

    /// What the list says about that number. Somebody may have stopped, or taken another link, while it was loading.
    func heard(_ answer: Answer, about asked: String) {
        guard asked == number else { return }
        switch answer {
        case .isIn: settings.set(asked, forKey: Self.seenKey)
        case .removed: stop()
        case .nothing: break
        }
    }

    // MARK: The list

    private struct List: Decodable { let testers: [String] }

    /// One wrong entry, and the whole list doesn't count: a broken one must not remove anybody.
    static func answer(_ file: Data?, for number: String) -> Answer {
        guard let file, file.count <= most, let list = try? JSONDecoder().decode(List.self, from: file), list.testers.allSatisfy({ isHex($0, 64) }) else { return .nothing }
        let hash = SHA256.hash(data: Data(number.utf8)).map { String(format: "%02x", $0) }.joined()
        return list.testers.contains(hash) ? .isIn : .removed
    }

    /// The whole list or nothing. It tells the website no more about this Mac than a look for a new version does. `kinds` is for tests.
    static func load(_ list: URL = list, wait: TimeInterval = 10, over kinds: [AnyClass]? = nil) async -> Data? {
        let way = URLSessionConfiguration.ephemeral
        (way.timeoutIntervalForRequest, way.timeoutIntervalForResource) = (wait, wait)
        (way.urlCache, way.httpCookieStorage, way.urlCredentialStorage) = (nil, nil, nil)
        way.httpAdditionalHeaders = ["User-Agent": "Tiptop", "Accept-Language": "en"]
        if let kinds { way.protocolClasses = kinds }
        let session = URLSession(configuration: way, delegate: StaysThere(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        guard let (bytes, answer) = try? await session.bytes(from: list), (answer as? HTTPURLResponse)?.statusCode == 200, answer.expectedContentLength <= most else { return nil }
        var file = Data()
        do {
            for try await byte in bytes {
                guard file.count < most else { return nil }
                file.append(byte)
            }
        } catch { return nil }
        return file
    }

    /// Follows no address to another website.
    private final class StaysThere: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            let from = task.originalRequest?.url, to = request.url
            completionHandler(to?.scheme == from?.scheme && to?.host() == from?.host() && to?.port == from?.port ? request : nil)
        }
    }
}
