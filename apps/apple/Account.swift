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
    static var google: String? { text("TiptopGoogleClient").isEmpty ? nil : text("TiptopGoogleClient") }
    static var apple: Bool { text("TiptopAppleSignIn") == "YES" }
    static var test: Bool {
        guard let server, AccountService.isLocal(server) else { return false }
        #if DEBUG
        if ProcessInfo.processInfo.environment["TIPTOP_SERVER"] != nil { return true }
        #endif
        return text("TiptopTestSignIn") == "YES"
    }
}
