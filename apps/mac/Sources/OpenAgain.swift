import Foundation

/// Tiptop opens again after every update. Usually Sparkle's helper does that. When it doesn't see the running app, it puts the new version in at once
/// and opens nothing, and then nobody could reach this Mac any more. So the app leaves a small program behind that waits for its end, and ends by itself.
enum OpenAgain {
    /// $1: this process. $2: the app, at its own place. $3: its build, until the new one is in. $4: whose signature it must have.
    /// If no other build comes, the one that is there is opened. Whatever isn't signed by us stays closed.
    private static let script = #"""
        n=0; while kill -0 "$1" 2>/dev/null; do n=$((n + 1)); [ $n -lt 300 ] || exit 1; sleep 0.2; done
        n=0; while [ $n -lt 150 ]; do
            build=$(plutil -extract CFBundleVersion raw "$2/Contents/Info.plist" 2>/dev/null) && [ -n "$build" ] && [ "$build" != "$3" ] && break
            n=$((n + 1)); sleep 0.2
        done
        codesign --verify --deep --strict --all-architectures -R "=$4" "$2" && exec open -g "$2"
        """#

    /// Just before the end. In a session of its own, so that it doesn't end together with the app.
    static func afterwards(_ app: URL = Bundle.main.bundleURL, build: String, requirement: String) {
        let words = ["/bin/bash", "-c", script, "open-again", "\(getpid())", app.path, build, requirement]
        var arguments: [UnsafeMutablePointer<CChar>?] = words.map { strdup($0) }, surroundings: [UnsafeMutablePointer<CChar>?] = [strdup("PATH=/usr/bin:/bin")]
        arguments.append(nil); surroundings.append(nil)
        defer { (arguments + surroundings).forEach { free($0) } }
        var how: posix_spawnattr_t?, files: posix_spawn_file_actions_t?, helper: pid_t = 0
        posix_spawnattr_init(&how); posix_spawn_file_actions_init(&files)
        defer { posix_spawnattr_destroy(&how); posix_spawn_file_actions_destroy(&files) }
        // Nothing that is open here stays open there.
        posix_spawnattr_setflags(&how, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))
        for one in 0...2 { posix_spawn_file_actions_addopen(&files, Int32(one), "/dev/null", O_RDWR, 0) }
        let problem = posix_spawn(&helper, "/bin/bash", &files, &how, &arguments, &surroundings)
        if problem != 0 { NSLog("Nothing opens the app again: %s", strerror(problem)) }
    }
}
