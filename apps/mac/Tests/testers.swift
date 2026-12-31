import CryptoKit
import Foundation

// make test-testers: the link of somebody who gets test versions, what this Mac keeps of it, and the list on our website. With the app's own
// TestVersions.swift, settings of its own that go away again, and a website that is only pretended.

/// Answers for the website. What comes is in `now`.
final class Site: URLProtocol {
    enum Now { case file(Data, says: Int?), status(Int), leads(String), silent, drips }
    nonisolated(unsafe) static var now = Now.silent, asked: [URLRequest] = []
    private var isOver = false
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.asked.append(request)
        func answer(_ status: Int, _ fields: [String: String] = [:]) -> HTTPURLResponse { HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: fields)! }
        // Where a redirect leads, there is always a good list. So it only counts when it was allowed to go there.
        if request.url!.path() != "/testers.json" { return send(answer(200), good) }
        switch Self.now {
        case .file(let data, let says): send(answer(200, says.map { ["Content-Length": "\($0)"] } ?? [:]), data)
        case .status(let status): send(answer(status), good)
        case .leads(let to): client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: URL(string: to)!), redirectResponse: answer(302, ["Location": to]))
        case .silent: break
        case .drips:
            client?.urlProtocol(self, didReceive: answer(200), cacheStoragePolicy: .notAllowed)
            drip()
        }
    }
    private func send(_ answer: HTTPURLResponse, _ data: Data) {
        client?.urlProtocol(self, didReceive: answer, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    /// A little now and then, so that it never stands still.
    private func drip() {
        guard !isOver else { return }
        client?.urlProtocol(self, didLoad: Data(" ".utf8))
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { self.drip() }
    }
    override func stopLoading() { isOver = true }
}

let number = "0123456789abcdef0123456789abcdef", other = "fedcba9876543210fedcba9876543210"
func hash(_ text: String) -> String { SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined() }
func list(_ entries: String...) -> Data { try! JSONSerialization.data(withJSONObject: ["testers": entries]) }
let good = list(hash(other), hash(number))
var failed = false
func check(_ what: String, _ isRight: Bool) { print(isRight ? "ok     \(what)" : "FAILED \(what)"); if !isRight { failed = true } }

@main struct Testers {
    static func main() async {
        let link = "com.biskremer.tiptop://test/"
        check("the link", TestVersions.number(in: link + number) == number)
        let short = String(number.dropLast()), app = "com.biskremer.tiptop:"
        let wrong: [String] = ["", link, "\(link)\(short)", "\(link)\(number)0", "\(link)\(number.uppercased())", "\(link)\(short)g", "\(link)\(number)\n", "\(link)\(number)/", "\(link)\(number)?a=b", "\(link)\(number)#",
                               " \(link)\(number)", "\n\(link)\(number)", "COM.biskremer.tiptop://test/\(number)", "\(app)//TEST/\(number)", "\(app)/test/\(number)", "\(app)//test//\(number)", "\(app)//other/\(number)",
                               "\(app)//test/open/\(number)", "com.biskremer.tiptop.debug://test/\(number)", "https://tiptop.biskremer.com/test#\(number)", "\(link)\(short)\u{0660}", "\(link)\(short)a\u{301}", "\(link)\(short)%30",
                               link + String(repeating: "0", count: 1_000_000)]
        for one in wrong { check("not \(one.prefix(80).debugDescription)", TestVersions.number(in: one) == nil) }
        check("nor what Apple's sign-in comes back with", TestVersions.number(in: "com.biskremer.tiptop:/apple?code=\(number)&state=\(number)") == nil)

        check("the hash is the one that the website writes", hash("abc") == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        check("a member", TestVersions.answer(good, for: number) == .isIn)
        check("removed", TestVersions.answer(list(hash(other)), for: number) == .removed)
        check("removed, and nobody is left", TestVersions.answer(Data(#"{"testers": []}"#.utf8), for: number) == .removed)
        check("no answer", TestVersions.answer(nil, for: number) == .nothing)
        check("the number itself in the list is no member", TestVersions.answer(list(number), for: number) == .nothing)
        for broken in ["", "{}", "[]", "null", "<html></html>", #"{"testers": null}"#, #"{"testers": "\#(hash(number))"}"#, #"{"testers": ["\#(hash(number))", 1]}"#, #"{"testers": ["\#(hash(number))""#] {
            check("broken: \(broken.prefix(24))", TestVersions.answer(Data(broken.utf8), for: number) == .nothing)
        }
        check("one wrong entry", TestVersions.answer(list(hash(number), hash(other).uppercased()), for: number) == .nothing)
        check("too large", TestVersions.answer(good + Data(repeating: 32, count: TestVersions.most), for: number) == .nothing)

        // What this Mac keeps.
        let name = "tiptop-testers-\(UUID().uuidString)", settings = UserDefaults(suiteName: name)!
        defer { settings.removePersistentDomain(forName: name) }
        let tester = TestVersions(in: settings)
        check("nobody by itself", tester.number == nil && !tester.isIn)
        tester.heard(.isIn, about: number)
        check("a list alone makes nobody a tester", tester.number == nil && !tester.isIn)
        tester.join(number)
        check("after a yes the number is kept, and doesn't count yet", tester.number == number && !tester.isIn)
        tester.heard(.nothing, about: number)
        check("nor without an answer", tester.number == number && !tester.isIn)
        tester.heard(.isIn, about: other)
        check("nor when the answer is about another one", tester.number == number && !tester.isIn)
        tester.heard(.isIn, about: number)
        check("in the list it does, also after a restart", tester.isIn && TestVersions(in: settings).isIn)
        tester.heard(.nothing, about: number)
        check("no answer: it stays as it was", tester.isIn)
        tester.heard(.removed, about: other)
        check("removed: only the one it is about", tester.isIn)
        tester.join(other)
        check("another link starts again", tester.number == other && !tester.isIn)
        tester.heard(.isIn, about: other); tester.heard(.removed, about: other)
        check("removed: the number is forgotten", tester.number == nil && !tester.isIn && settings.persistentDomain(forName: name)?.isEmpty != false)
        tester.join(number); tester.heard(.isIn, about: number); tester.stop()
        check("stopped: the number is forgotten", tester.number == nil && !tester.isIn && settings.persistentDomain(forName: name)?.isEmpty != false)
        tester.heard(.isIn, about: number)
        check("and an answer that comes later changes nothing", tester.number == nil && !tester.isIn)
        settings.set("something else", forKey: "TestVersions"); settings.set("something else", forKey: "TestVersionsSeen")
        check("anything else in the settings is no number", tester.number == nil && !tester.isIn)
        settings.set("https://tiptop.biskremer.com/early.xml", forKey: "SUFeedURL"); tester.join(number); tester.stop()
        check("the setting on the owner's Mac isn't touched", settings.string(forKey: "SUFeedURL") == "https://tiptop.biskremer.com/early.xml")

        // The website.
        func load(_ now: Site.Now, wait: TimeInterval = 10) async -> Data? { Site.now = now; return await TestVersions.load(wait: wait, over: [Site.self]) }
        check("the list comes whole", await load(.file(good, says: good.count)) == good)
        let asked = Site.asked.last
        check("from our website, and it says no more than Tiptop", asked?.url?.absoluteString == "https://tiptop.biskremer.com/testers.json" && asked?.value(forHTTPHeaderField: "User-Agent") == "Tiptop"
              && asked?.value(forHTTPHeaderField: "Accept-Language") == "en" && asked?.value(forHTTPHeaderField: "Cookie") == nil)
        let full = good + Data(repeating: 32, count: TestVersions.most - good.count)
        check("as large as it may be", await load(.file(full, says: nil)) == full)
        check("one byte more", await load(.file(full + Data(" ".utf8), says: nil)) == nil)
        check("one that says it is larger", await load(.file(good, says: TestVersions.most + 1)) == nil)
        for status in [204, 404, 500] { check("status \(status)", await load(.status(status)) == nil) }
        check("to another place on our website", await load(.leads("https://tiptop.biskremer.com/lists/testers.json")) == good)
        for away in ["https://example.com/testers", "http://tiptop.biskremer.com/other", "https://tiptop.biskremer.com:8443/other", "https://tiptop.biskremer.com.example.com/other", "https://www.tiptop.biskremer.com/other"] {
            let before = Site.asked.count
            check("not to \(away)", await load(.leads(away)) == nil && Site.asked.count == before + 1)
        }
        for (what, now) in [("a website that says nothing", Site.Now.silent), ("one that never ends", .drips)] {
            let start = Date.now
            check("\(what) is given up", await load(now, wait: 1) == nil && Date.now.timeIntervalSince(start) < 4)
        }
        exit(failed ? 1 : 0)
    }
}
