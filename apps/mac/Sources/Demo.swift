#if DEBUG
import AppKit
import CryptoKit
import RemoteKit

/// TIPTOP_DEMO=1 (`make demo`) fills the app with pretend computers, so every screen can be seen and tested on one Mac. Debug builds only.
/// TIPTOP_DEMO=pin acts as if the Touch ID prompt was dismissed. The PIN is 246810. With =forgotten the computers don't know this Mac any more,
/// and with =gone the only one can't be found. =leaves is =forgotten, and then the computer is gone from the list. =silent: they never answer.
/// TIPTOP_PAIRED=Name,Another_name: these may open this Mac without an account. Nothing listens.
/// TIPTOP_FIRST shows the pages of the first start, see `FirstStartMemory`, with TIPTOP_ACCOUNT=signin or =devices and TIPTOP_COMPUTERS=0.
@MainActor
struct Demo {
    let host: HostService, viewer: ViewerService, pin: PINStore, account: AccountService?

    private static weak var viewer: ViewerService?
    private static let mode = ProcessInfo.processInfo.environment["TIPTOP_DEMO"]
    /// Where the demo saves files.
    nonisolated static let folder: URL? = ProcessInfo.processInfo.environment["TIPTOP_DEMO"].map { _ in .temporaryDirectory.appending(path: "tiptop-demo-files") }
    /// TIPTOP_UPDATE shows a state of the updates, without any: found, ready, waiting, offline … It says 0.27.105.
    /// With TIPTOP_TESTER=in this Mac gets test versions, and with =asked a link asks for that.
    static func updates(_ isBusy: @escaping () -> Bool) -> Updates? {
        let new = "0.27.105", states: [String: Updates.State] = ["quiet": .quiet, "checking": .checking, "fine": .upToDate, "found": .found(new), "loading": .downloading(new, percent: 40), "preparing": .preparing(new),
                                                                 "ready": .ready(new), "waiting": .ready(new), "old": .tooOld(new), "offline": .offline, "failed": .failed, "unsafe": .unsafe, "misplaced": .misplaced]
        guard let asked = ProcessInfo.processInfo.environment["TIPTOP_UPDATE"], let state = states[asked] else { return nil }
        let tester = ProcessInfo.processInfo.environment["TIPTOP_TESTER"]
        return Updates(showing: state, isWaiting: asked == "waiting", isTester: tester == "in", asked: tester == "asked" ? String(repeating: "0", count: 32) : nil, isBusy: isBusy)
    }
    /// TIPTOP_REPORT=ask, off, on or sent shows the weekly report: its question, or what Settings has.
    static let report = ProcessInfo.processInfo.environment["TIPTOP_REPORT"].flatMap(WeeklyReport.Scene.init).map { WeeklyReport.pretend($0, .mac) }
    static func ifAsked() throws -> Demo? { try mode == nil ? nil : Demo() }

    private init() throws {
        let folder = URL.temporaryDirectory.appending(path: "tiptop-demo-\(UUID().uuidString)")
        let secret = SymmetricKey(size: .bits256)
        let me = SoftKey(), mine = SoftKey(), usesPIN = Self.mode == "pin"
        pin = try PINStore(file: folder.appending(path: "pin"), sealingKey: secret)
        try pin.pretend("246810", by: me.key)
        try FileManager.default.copyItem(at: folder.appending(path: "pin"), to: folder.appending(path: "their-pin"))
        let theirPIN = try PINStore(file: folder.appending(path: "their-pin"), sealingKey: secret)
        let hosts = try PeerStore(file: folder.appending(path: "hosts.json")), trusted = try PeerStore(file: folder.appending(path: "devices.json"))
        if Self.mode != "forgotten", Self.mode != "leaves" { _ = try trusted.trust(key: me.publicKey, name: "This Mac", deviceKey: mine.publicKey) }
        let own = try PeerStore(file: folder.appending(path: "own.json")), hosting = HostingSwitch(in: PlainLists(folder))
        let paired = ProcessInfo.processInfo.environment["TIPTOP_PAIRED"]?.split(separator: ",").map { $0.replacingOccurrences(of: "_", with: " ") } ?? []
        for name in paired { _ = try own.trust(key: SoftKey().publicKey, name: name) }
        if !paired.isEmpty { try hosting.turnOn() }
        host = HostService(key: mine, ownViewerKey: me, name: "This Mac", devices: own, pin: pin, hosting: hosting,
                           wallpaper: OwnWallpaperStore(file: folder.appending(path: "OwnWallpaper"), sealingKey: secret))

        account = try AccountSetup.scene.map { try .pretend($0, viewerKey: me, deviceKey: mine, name: "This Mac", platform: .mac) }

        DemoComputers.account = account
        DemoComputers.asksHere = { [weak host] in host?.pretendRequest() }

        if let scene = FirstStartMemory.scene, ["permissions", "last", "ready"].contains(scene) { host.pretend(canCapture: scene != "permissions", canControl: scene == "ready") }

        if !paired.isEmpty { host.pretend(canCapture: true, canControl: true) }

        let found = Self.mode == "gone" ? try DemoComputers.gone(hosts: hosts) : try DemoComputers.start(viewers: trusted, pin: theirPIN, hosts: hosts)
        viewer = ViewerService(key: SoftKey(me.key, refuses: usesPIN), deviceKey: mine, name: "This Mac", hosts: hosts, pin: pin, wallpapers: DemoComputers.store(folder, secret, hosts))
        let viewer = viewer
        Self.viewer = viewer
        Task { try? await Task.sleep(for: .milliseconds(300)); viewer.pretend(found); if Self.mode == "leaves" { Task { await DemoComputers.leave(viewer) } }; await Self.act() }
    }

    private static func screen(in view: NSView?) -> RemoteScreenView? {
        view as? RemoteScreenView ?? view?.subviews.lazy.compactMap { screen(in: $0) }.first
    }

    private static func list(in view: NSView?) -> NSScrollView? {
        view as? NSScrollView ?? view?.subviews.lazy.compactMap { list(in: $0) }.first
    }

    /// As VoiceOver hears them, with where they are. SwiftUI only has them ready once somebody listens.
    private static func words(in window: NSWindow) async -> [(text: String, frame: NSRect)] {
        func look(_ one: Any) -> [(String, NSRect)] {
            guard let one = one as? NSObject else { return [] }
            func ask(_ name: String) -> Any? { one.responds(to: NSSelectorFromString(name)) ? one.value(forKey: name) : nil }
            let text = ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"].lazy.compactMap { ask($0) as? String }.first { !$0.isEmpty }
            return (text.map { [($0, (ask("accessibilityFrame") as? NSValue)?.rectValue ?? .zero)] } ?? []) + (ask("accessibilityChildren") as? [Any] ?? []).flatMap(look)
        }
        NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true, with: "AXEnhancedUserInterface")
        try? await Task.sleep(for: .milliseconds(200))
        return window.contentView.map(look) ?? []
    }

    private static func click(_ at: NSPoint, in window: NSWindow, pause: Bool = true) async {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            NSApp.sendEvent(NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
            if pause { try? await Task.sleep(for: .milliseconds(30)) }
        }
    }

    private static func key(_ sign: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = [], in window: NSWindow) {
        NSApp.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, characters: sign, charactersIgnoringModifiers: sign, isARepeat: false, keyCode: code)!)
    }

    /// Plays TIPTOP_STEPS on our own window: "click:x,y type:123 wait:500 shot:name". A script outside takes the pictures.
    static func act() async {
        guard let steps = ProcessInfo.processInfo.environment["TIPTOP_STEPS"] else { return }
        try? await Task.sleep(for: .seconds(1))
        for step in steps.split(separator: " ") {
            let part = step.split(separator: ":", maxSplits: 1).map(String.init)
            guard let window = NSApp.windows.first(where: { $0.isVisible && $0.frame.height > 300 }) else { print("no window"); continue }
            switch part[0] {
            case "size":
                let n = part[1].split(separator: ",").compactMap { Double($0) }
                window.setContentSize(NSSize(width: n[0], height: n[1]))
            case "click":
                let n = part[1].split(separator: ",").compactMap { Double($0) }
                await click(NSPoint(x: n[0], y: window.frame.height - n[1]), in: window)
            // By its name, with _ for a space, and several at the same moment: "press:MacBook_Air,MacBook_Pro". "says:Leave" waits
            // until that is in the window, then prints every word there.
            case "press":
                let all = await words(in: window)
                for name in part[1].split(separator: ",").map({ $0.replacingOccurrences(of: "_", with: " ") }) {
                    guard let frame = all.first(where: { $0.text == name })?.frame else { print("no \(name)"); continue }
                    await click(window.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY)), in: window, pause: false)
                }
            // What is open or opens, also behind a page.
            case "open": print("open", viewer.flatMap { viewer in viewer.devices.first { $0.id == viewer.pressed }?.name } ?? "nothing"); fflush(stdout)
            case "return": key("\r", 36, in: window)
            // As a keyboard does it, while a computer is open: "key:a", "key:a,down", "key:a,again" and "key:a,up". What isn't for the computer goes to the window.
            case "key":
                let n = part[1].split(separator: ",").map(String.init), known: [String: (String, UInt16)] = ["a": ("a", 0), "o": ("o", 31), "p": ("p", 35), "return": ("\r", 36), "esc": ("\u{1B}", 53), "shift": ("", 56)]
                guard let (sign, code) = known[n[0]], let screen = screen(in: window.contentView), let clipboard = viewer?.session?.clipboard else { print("no key \(part[1])"); continue }
                for how in n.count > 1 ? [n[1]] : ["down", "up"] {
                    let event = NSEvent.keyEvent(with: n[0] == "shift" ? .flagsChanged : how == "up" ? .keyUp : .keyDown, location: .zero, modifierFlags: n[0] == "shift" && how == "down" ? .shift : [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, characters: sign, charactersIgnoringModifiers: sign, isARepeat: how == "again", keyCode: code)!
                    if !screen.take(event, clipboard) { NSApp.sendEvent(event) }
                    try? await Task.sleep(for: .milliseconds(100))
                }
            case "says":
                let wanted = part.count > 1 ? part[1].replacingOccurrences(of: "_", with: " ") : "", end = Date.now + 20
                var all = await words(in: window).map(\.text)
                while !wanted.isEmpty, !all.contains(where: { $0.contains(wanted) }), .now < end { all = await words(in: window).map(\.text) }
                print(wanted.isEmpty || all.contains { $0.contains(wanted) } ? "says" : "never said \(wanted):", all.joined(separator: " | ")); fflush(stdout)
            case "type":
                for digit in part[1] {
                    key(String(digit), 18, in: window)
                    try? await Task.sleep(for: .milliseconds(50))
                }
            // The list, as far as the wheel would move it: "scroll:40". And the arrow keys, also held: "arrow:down,20".
            case "scroll": if let list = list(in: window.contentView) {
                let clip = list.contentView
                clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: NSPoint(x: 0, y: (Double(part[1]) ?? 0) - clip.contentInsets.top), size: clip.bounds.size)).origin)
                list.reflectScrolledClipView(clip)
            } else { print("no list") }
            case "arrow":
                let n = part[1].split(separator: ","), key: (Int, UInt16) = switch n[0] { case "up": (NSUpArrowFunctionKey, 126); case "down": (NSDownArrowFunctionKey, 125); case "left": (NSLeftArrowFunctionKey, 123); default: (NSRightArrowFunctionKey, 124) }
                let sign = String(UnicodeScalar(UInt16(key.0))!)
                for i in 0..<(n.count > 1 ? Int(n[1]) ?? 1 : 1) {
                    NSApp.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.numericPad, .function], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, characters: sign, charactersIgnoringModifiers: sign, isARepeat: i > 0, keyCode: key.1)!)
                    try? await Task.sleep(for: .milliseconds(33))
                }
            // Files dropped on the picture.
            case "send": screen(in: window.contentView)?.files?.send([URL(filePath: part[1])])
            case "hold": screen(in: window.contentView)?.files?.isDropping = part[1] == "1"
            // As if another device took the first computer off the account.
            case "remove": viewer.map { viewer in viewer.devices.first.map(viewer.remove) }
            // As if the app was in front, so that its window can stay behind others while it is looked at.
            case "front": viewer?.isInUse = part[1] == "1"
            case "wait": try? await Task.sleep(for: .milliseconds(Int(part[1]) ?? 0))
            case "shot":
                print("shot \(part[1]) \(window.windowNumber)"); fflush(stdout)
                try? await Task.sleep(for: .milliseconds(350))
            default: break
            }
        }
        NSApp.terminate(nil)
    }
}

/// TIPTOP_COPY=<name> runs a separate copy with its own folder, port and software keys, so accounts can be tested with two "Macs" on one.
/// TIPTOP_FOLDER holds its files. With TIPTOP_HOSTING=1 it can be opened from the start. TIPTOP_STEPS works as in the demo.
struct SecondCopy {
    let name: String, folder: URL
    private static let environment = ProcessInfo.processInfo.environment
    static let ifAsked: SecondCopy? = environment["TIPTOP_COPY"].map {
        SecondCopy(name: $0.replacingOccurrences(of: "_", with: " "), folder: environment["TIPTOP_FOLDER"].map { URL(filePath: $0) } ?? .temporaryDirectory.appending(path: "tiptop-copy-\(UUID().uuidString)"))
    }
    @MainActor static func keys(viewer: String, device: String) throws -> DeviceKeys? {
        try ifAsked.map { try SoftKey.keys(viewer: $0.folder.appending(path: viewer), device: $0.folder.appending(path: device)) }
    }
    static var hosts: Bool { ifAsked != nil && environment["TIPTOP_HOSTING"] == "1" }
    @MainActor static func play() { if ifAsked != nil { Task { await Demo.act() } } }
}
#endif
