import AppKit
import CryptoKit

// For updates.sh. With "keys" it makes a key that is thrown away after the test. Otherwise it is a small app around the real `Updates.swift`,
// and files in the folder it lies in say what goes on: `busy`, `away`, `away-120` (for so many seconds), `manual` (the switch is off), and `late`: somebody comes in while the app
// is already quitting. With `strict` the new version must be signed by us as in the real app, and otherwise only be this test app. `press` presses the button once. `front` brings the app to the front and `wake` wakes the Mac, as far as it can tell.
// `quit` is a person who quits. With `hangs` the helper stops while it prepares. With `unseen` Sparkle's helper doesn't find the running app, and with `joins` somebody comes in while a new version is prepared.
// `link` is opened, `yes` answers its question, and `stop` is the button of a tester.
// It looks again as in the real app, or with `often` every few seconds, and with `short` it rests only six seconds in between. It writes down which build started, and in `state` what the row would say.

let arguments = CommandLine.arguments
if arguments.count == 3, arguments[1] == "keys" {
    let key = Curve25519.Signing.PrivateKey(), file = URL(filePath: arguments[2])
    FileManager.default.createFile(atPath: file.path, contents: Data(key.rawRepresentation.base64EncodedString().utf8), attributes: [.posixPermissions: 0o600])
    print(key.publicKey.rawRepresentation.base64EncodedString())
    exit(0)
}

// "signed" and an app: whether the real check takes it as ours, and how long that takes.
if arguments.count == 3, arguments[1] == "signed" {
    let start = Date(), isOurs = UpdateCheck.ours.isSigned(URL(filePath: arguments[2]))
    print(isOurs ? "ours" : "not ours", String(format: "%.2f s", Date().timeIntervalSince(start)))
    exit(isOurs ? 0 : 1)
}

// "again", an app, its build and a requirement: only leaves behind what opens it again, and ends.
if arguments.count == 5, arguments[1] == "again" {
    OpenAgain.afterwards(URL(filePath: arguments[2]), build: arguments[3], requirement: arguments[4])
    exit(0)
}

let folder = Bundle.main.bundleURL.deletingLastPathComponent()
let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as! String
func has(_ file: String) -> Bool { FileManager.default.fileExists(atPath: folder.appending(path: file).path) }

final class Delegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if has("late") {
            try! Data().write(to: folder.appending(path: "busy"))
            try! FileManager.default.moveItem(at: folder.appending(path: "late"), to: folder.appending(path: "held"))
        }
        return Updates.current?.mayQuit == false ? .terminateCancel : .terminateNow
    }
    func applicationWillTerminate(_ notification: Notification) { Updates.current?.willEnd() }
}

MainActor.assumeIsolated {
    try! Data().write(to: folder.appending(path: "started-\(build)"))
    // The new version has nothing more to do.
    if build != "5" { exit(0) }
    // Into the log at once, which is a file here.
    setvbuf(stdout, nil, _IOLBF, 0)
    // The system knows an app by the name it has while it registers. Sparkle's helper then looks for the right one, and doesn't find it.
    let id = Bundle.main.bundleIdentifier!, about = unsafeBitCast(CFBundleGetInfoDictionary(CFBundleGetMainBundle()), to: CFMutableDictionary.self)
    func call(_ name: String) { CFDictionarySetValue(about, Unmanaged.passRetained("CFBundleIdentifier" as CFString).toOpaque(), Unmanaged.passRetained(name as CFString).toOpaque()) }
    if has("unseen") { call("\(id).unseen") }
    let app = NSApplication.shared, delegate = Delegate()
    app.delegate = delegate
    if has("unseen") {
        call(id)
        guard NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty else { print("IT IS SEEN"); exit(1) }
    }
    let check = UpdateCheck(app: "Try.app", requirement: has("strict") ? UpdateCheck.ours.requirement : "identifier \"\(Bundle.main.bundleIdentifier!)\"")
    guard let updates = Updates(wait: 0.5, patience: has("hangs") ? 6 : 5 * 60, pace: { isFirst in
        var pace = Updates.Pace.usual(isFirst: isFirst)
        if has("often") { pace.every = 3...4 }
        if !has("real") { pace.pause = has("short") ? 6 : 0 }
        return pace
    }, check: check, testers: { await TestVersions.load(URL(string: Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as! String)!.deletingLastPathComponent().appending(path: "testers.json")) }, isBusy: { has("busy") }, isAway: { quiet in has("away") || has("away-\(Int(quiet))") }) else { print("NO UPDATES"); exit(1) }
    if has("manual") { updates.isAutomatic = false }
    let pace = Updates.Pace.usual(isFirst: updates.isFirst)
    print("PACE", Int(pace.every.lowerBound), Int(pace.every.upperBound), Int(pace.pause), Int(pace.quiet))
    // Stops Sparkle's helper in the middle of its work, once. Sparkle says "preparing" a little before it starts it.
    if has("hangs") {
        let stop = Process(), words = """
            until p=$(pgrep -f "/Autoupdate $1 "); do sleep 0.02; done; sleep 0.3; kill -STOP $p && mv "$2/hangs" "$2/hung"
            """
        (stop.executableURL, stop.arguments) = (URL(filePath: "/bin/bash"), ["-c", words, "hang", id, folder.path])
        try! stop.run()
    }
    var last = ""
    Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
        MainActor.assumeIsolated {
            if has("press") {
                try! FileManager.default.removeItem(at: folder.appending(path: "press"))
                updates.press()
            }
            if let link = try? String(contentsOf: folder.appending(path: "link"), encoding: .utf8) {
                let before = updates.asked
                updates.open(link)
                if let asked = updates.asked, asked != before { print("ASKED", asked) }
                try! FileManager.default.removeItem(at: folder.appending(path: "link"))
            }
            if has("yes"), let asked = updates.asked {
                try! FileManager.default.removeItem(at: folder.appending(path: "yes"))
                updates.join(asked)
            }
            if has("quit") {
                try! FileManager.default.removeItem(at: folder.appending(path: "quit"))
                NSApp.terminate(nil)
            }
            if has("joins"), case .preparing = updates.state { try! FileManager.default.moveItem(at: folder.appending(path: "joins"), to: folder.appending(path: "busy")) }
            if has("stop") {
                try! FileManager.default.removeItem(at: folder.appending(path: "stop"))
                updates.stopTesting()
            }
            for (file, center, name) in [("front", NotificationCenter.default, NSApplication.didBecomeActiveNotification), ("wake", NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification)] where has(file) {
                try! FileManager.default.removeItem(at: folder.appending(path: file))
                center.post(name: name, object: nil)
            }
            let now = (updates.isWaiting ? "waiting " : "") + "\(updates.state)" + (updates.isOffered ? " dot" : "")
            guard now != last else { return }
            last = now
            print("STATE", now)
            try! Data(now.utf8).write(to: folder.appending(path: "state"), options: .atomic)
        }
    }
    app.run()
}
