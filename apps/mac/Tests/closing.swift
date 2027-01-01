// The app's own window with the demo's computers and software keys. It is never put on the screen.
import AppKit
import RemoteKit
import SwiftUI

@MainActor func until(_ isTrue: () -> Bool, for seconds: Double = 20) async -> Bool {
    let end = Date.now + seconds
    while !isTrue(), .now < end { try? await Task.sleep(for: .milliseconds(20)) }
    return isTrue()
}
var failed = false
@MainActor func check(_ what: String, _ isRight: Bool) { print(isRight ? "ok    " : "FAILED", what); if !isRight { failed = true } }

@MainActor func run() async throws {
    let model = try AppModel(), viewer = model.viewer
    func window() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1080, height: 700), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: MainView(updates: nil).environment(model))
        window.contentView?.layoutSubtreeIfNeeded()
        return window
    }
    var asksPIN: Bool { if case .pin = viewer.stage { viewer.opening != nil } else { false } }
    func open() async -> Bool {
        guard await until({ viewer.pressed == nil && viewer.devices.contains { $0.isPaired && $0.isReachable } }), let device = viewer.devices.first(where: { $0.isPaired && $0.isReachable }) else { return false }
        // It must ask, and nothing may be open before the answer.
        guard viewer.open(device), await until({ asksPIN }), viewer.session == nil else { return false }
        return true
    }
    func answer() async -> Bool { viewer.answerPIN(.pin("246810")); return await until { viewer.session != nil } }

    var now = window()
    check("it asks, and then it is open", await open() ? await answer() : false)
    NotificationCenter.default.post(name: NSWindow.didMiniaturizeNotification, object: now)
    now.orderOut(nil)
    try await Task.sleep(for: .milliseconds(300))
    check("minimized or hidden, it stays open", viewer.session?.isOver == false)
    let other = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
    other.isReleasedWhenClosed = false
    other.close()
    check("closing another window changes nothing", viewer.session?.isOver == false)

    let session = viewer.session
    now.performClose(nil)
    check("closed like with its button or ⌘W, it is over at once", session?.isOver == true && viewer.session == nil)
    now = window()
    try await Task.sleep(for: .milliseconds(500))
    check("a window opened again shows nothing open", viewer.session == nil && viewer.pressed == nil)
    check("and opening it asks again", await open())
    now.close()
    check("closed while it asks: nothing goes on opening", await until { viewer.opening == nil && viewer.pressed == nil } && viewer.session == nil)
    viewer.answerPIN(.pin("246810"))
    try await Task.sleep(for: .seconds(1))
    check("and an answer that comes later opens nothing", viewer.session == nil)

    // The same window once more, as the system may keep it.
    check("the same window again: it asks", await open())
    let opens = await answer()
    // macOS says it only once of a window that wasn't shown in between, so here the test says it.
    NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: now)
    check("and closing it closes the computer again", opens && viewer.session == nil)

    // Closed in the moment in which the answer is checked.
    now = window()
    let asked = await open()
    viewer.answerPIN(.pin("246810"))
    now.close()
    try await Task.sleep(for: .seconds(3))
    check("closed while the answer is checked: it doesn't open behind the closed window", asked && viewer.session == nil && viewer.pressed == nil)

    // With a window that is really shown: only at GitHub, never on somebody's screen.
    guard ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true" else { return }
    NSApp.setActivationPolicy(.regular)
    for way in ["the red button", "⌘W", "full screen"] {
        now = window()
        now.collectionBehavior = .fullScreenPrimary
        now.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        guard await open(), await answer() else { check("\(way): it opens", false); continue }
        now.miniaturize(nil)
        _ = await until { now.isMiniaturized }
        try await Task.sleep(for: .seconds(1))
        check("\(way): really minimized, it stays open", now.isMiniaturized && viewer.session?.isOver == false)
        now.deminiaturize(nil)
        _ = await until { !now.isMiniaturized }
        if way == "full screen" {
            now.toggleFullScreen(nil)
            let isFull = await until { now.styleMask.contains(.fullScreen) }
            try await Task.sleep(for: .seconds(2))
            check("\(way): it stays open", isFull && viewer.session?.isOver == false)
            now.close()
        } else if way == "⌘W" {
            // What the menu's "Close" does.
            NSApp.sendAction(#selector(NSWindow.performClose(_:)), to: now, from: nil)
        } else { now.standardWindowButton(.closeButton)?.performClick(nil) }
        check("closed by \(way): it is over", await until { viewer.session == nil })
    }
}

MainActor.assumeIsolated {
    NSApplication.shared.setActivationPolicy(.prohibited)
    Task { @MainActor in
        do { try await run() } catch { print("FAILED", error); failed = true }
        if ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] != "true", NSApp.windows.contains(where: \.isVisible) { print("FAILED a window was on the screen"); failed = true }
        exit(failed ? 1 : 0)
    }
    NSApp.run()
}
