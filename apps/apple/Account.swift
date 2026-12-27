import Foundation
import RemoteKit

/// What this copy of the app was built to sign in with.
enum AccountSetup {
    private static func text(_ key: String) -> String { Bundle.main.object(forInfoDictionaryKey: key) as? String ?? "" }

    static var server: URL? {
        #if DEBUG
        if let address = ProcessInfo.processInfo.environment["TIPTOP_SERVER"] { return URL(string: address) }
        #endif
        return text("TiptopServer").isEmpty ? nil : URL(string: text("TiptopServer"))
    }
    #if DEBUG
    /// TIPTOP_ACCOUNT=signin, waiting, code, agreed, ended, unsure, onlycode, own, ownonce, ownpairs, ownpaired, ownsame, ownoff, ownfailed, ownmade, ownclosed, request, approve, recovery, devices, joined or joinedfailed shows that screen in the demo.
    static let scene = ProcessInfo.processInfo.environment["TIPTOP_ACCOUNT"].flatMap(AccountService.Scene.init)
    #else
    private static let scene: Never? = nil
    #endif

    static var google: String? { scene != nil ? "demo" : text("TiptopGoogleClient").isEmpty ? nil : text("TiptopGoogleClient") }
    static var apple: Bool { scene != nil || text("TiptopAppleSignIn") == "YES" }
    static var test: Bool {
        guard let server, AccountService.isLocal(server) else { return false }
        #if DEBUG
        if ProcessInfo.processInfo.environment["TIPTOP_SERVER"] != nil { return true }
        #endif
        return text("TiptopTestSignIn") == "YES"
    }
}
