import CryptoKit
import Foundation
import Security

/// Looks at a new version before it is handed to Sparkle's helper: it must be exactly our app, signed by us at Apple.
struct UpdateCheck {
    /// The name the app has in our releases. Somebody may have renamed the copy that runs.
    let app: String
    let requirement: String

    static let ours = UpdateCheck(app: "Tiptop Remote.app", requirement: """
        anchor apple generic and identifier "com.biskremer.tiptop" and certificate 1[field.1.2.840.113635.100.6.2.6] \
        and certificate leaf[field.1.2.840.113635.100.6.1.13] and certificate leaf[subject.OU] = "28ZZZUC7C5"
        """)

    /// Where Sparkle keeps what it loaded. This is its own business and may change with its version: `make test-updates` notices.
    static var downloads: URL {
        URL.cachesDirectory.appending(path: "\(Bundle.main.bundleIdentifier ?? "")/org.sparkle-project.Sparkle/PersistentDownloads")
    }

    /// What is wrong with the file in that folder, or nil. The app waits for the answer, because Sparkle goes on right afterwards.
    func refusal(length: UInt64, signature: String?, key: String?) -> String? {
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var answer: String? = "it took too long"
        // Not on this thread: waiting for another program would let the app's own timers run in between.
        DispatchQueue.global(qos: .userInitiated).async {
            let found = look(length: length, signature: signature, key: key)
            answer = found
            done.signal()
        }
        return done.wait(timeout: .now() + 20) == .success ? answer : "it took too long"
    }

    private func look(length: UInt64, signature: String?, key: String?) -> String? {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .fileSizeKey]
        let files = FileManager.default.enumerator(at: Self.downloads, includingPropertiesForKeys: Array(keys))?.compactMap { $0 as? URL }
            .filter { (try? $0.resourceValues(forKeys: keys).isDirectory) != true } ?? []
        guard files.count == 1, let file = files.first, file.pathExtension == "zip", let about = try? file.resourceValues(forKeys: keys), about.isRegularFile == true
        else { return "it isn't one zip" }
        // Both before anything is unpacked.
        guard length > 0, about.fileSize.map(UInt64.init) == length else { return "it doesn't have the size in the list" }
        guard let key = key.flatMap({ Data(base64Encoded: $0) }), let key = try? Curve25519.Signing.PublicKey(rawRepresentation: key),
              let signature = signature.flatMap({ Data(base64Encoded: $0) }), let data = try? Data(contentsOf: file, options: .mappedIfSafe),
              key.isValidSignature(signature, for: data) else { return "the update key didn't sign it" }

        // The same way as Sparkle, so that both see the same: through a pipe, and before macOS 15 directly when that fails.
        var ways = [#"set -o pipefail; /bin/cat "$1" | /usr/bin/ditto -x -k - "$2""#]
        if #unavailable(macOS 15) { ways.append(#"/usr/bin/ditto -x -k "$1" "$2""#) }
        var wasUnpacked = false
        for way in ways {
            let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: folder) }
            guard unpack(file, to: folder, by: way) else { continue }
            wasUnpacked = true
            guard (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) == [app] else { return "there is something else in it" }
            // The app itself and not a link to one: Apple's check follows a link.
            let kind = try? folder.appending(path: app).resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
            guard kind?.isSymbolicLink == false, kind?.isDirectory == true else { return "there is something else in it" }
            guard isSigned(folder.appending(path: app)) else { return "it isn't signed by us" }
        }
        return wasUnpacked ? nil : "it can't be unpacked"
    }

    private func unpack(_ file: URL, to folder: URL, by way: String) -> Bool {
        let shell = Process()
        shell.executableURL = URL(filePath: "/bin/bash")
        shell.arguments = ["-c", way, "unpack", file.path, folder.path]
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)) != nil, (try? shell.run()) != nil else { return false }
        shell.waitUntilExit()
        return shell.terminationStatus == 0
    }

    /// The app with everything in it, for every kind of Mac.
    func isSigned(_ app: URL) -> Bool {
        var code: SecStaticCode?, must: SecRequirement?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(requirement as CFString, [], &must) == errSecSuccess, let must else { return false }
        let everything = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate | kSecCSRestrictSymlinks)
        return SecStaticCodeCheckValidity(code, everything, must) == errSecSuccess
    }
}
