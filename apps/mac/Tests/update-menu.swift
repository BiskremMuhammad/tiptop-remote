// The entry for updates in Tiptop's menu, as a real menu that is never shown. Built and run by updates.sh.
import AppKit
import SwiftUI

var failed = false
MainActor.assumeIsolated {
    NSApplication.shared.setActivationPolicy(.prohibited)
    @MainActor func check(_ what: String, _ state: Updates.State, isWaiting: Bool = false, isBusy: Bool, _ words: String?, canPress: Bool) {
        var pressed = false
        let updates = Updates(showing: state, isWaiting: isWaiting, isBusy: { isBusy })
        let menu = NSHostingMenu(rootView: UpdateMenu(updates: updates, isBusy: isBusy) { pressed = true })
        menu.update()
        let line = menu.items.first
        if let line, words == "Update Tiptop" || !canPress { menu.performActionForItem(at: menu.index(of: line)) }
        // "Restart Tiptop" does nothing here without an updater, so only that it can be pressed.
        let isRight = menu.items.map(\.title) == (words.map { [$0] } ?? []) && (line?.isEnabled ?? false) == canPress && pressed == (words == "Update Tiptop")
        print(isRight ? "ok    " : "FAILED", what, isRight ? "" : "\(menu.items.map { ($0.title, $0.isEnabled) }) pressed: \(pressed)")
        if !isRight { failed = true }
    }
    check("menu, a computer is open: it is here, and can't be pressed", .found("0.27.105"), isBusy: true, "0.27.105 is here", canPress: false)
    check("menu, a computer is open: it is ready, and can't be pressed", .ready("0.27.105"), isBusy: true, "0.27.105 is ready", canPress: false)
    check("menu, a computer is open and somebody pressed on Help: the same words", .found("0.27.105"), isWaiting: true, isBusy: true, "0.27.105 is here", canPress: false)
    check("menu, a computer is open and nothing is new: nothing", .upToDate, isBusy: true, nil, canPress: false)
    check("menu, nobody is connected: the button leads to Help", .found("0.27.105"), isBusy: false, "Update Tiptop", canPress: true)
    check("menu, nobody is connected: the button to restart", .ready("0.27.105"), isBusy: false, "Restart Tiptop", canPress: true)
}
exit(failed ? 1 : 0)
