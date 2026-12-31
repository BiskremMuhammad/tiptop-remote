import AppKit
import SwiftUI

/// Runs when the window that this lies in is closed: by its button, ⌘W, the menu or a script, also from full screen. Not when it is minimized or hidden.
struct WhenWindowCloses: NSViewRepresentable {
    let action: @MainActor () -> Void
    func makeNSView(context: Context) -> NSView { Watcher() }
    func updateNSView(_ view: NSView, context: Context) { (view as? Watcher)?.action = action }

    private final class Watcher: NSView {
        var action: (@MainActor () -> Void)?
        private weak var watched: NSWindow?
        private var token: (any NSObjectProtocol)?
        /// It goes on watching when it is taken out, because that may come just before the window closes.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, window !== watched else { return }
            stop()
            watched = window
            token = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.action?() } }
        }
        private func stop() { if let token { NotificationCenter.default.removeObserver(token) } }
        deinit { if let token { NotificationCenter.default.removeObserver(token) } }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
