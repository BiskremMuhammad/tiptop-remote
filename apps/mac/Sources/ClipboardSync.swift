import AppKit
import RemoteKit

/// Copy on one side, paste on the other. Text only for now. Used by both ends of a session.
@MainActor
final class ClipboardSync {
    static let setting = "shareClipboard"
    private let channel: SecureChannel
    private let board: NSPasteboard
    private var seen: Int
    private var timer: Timer?

    /// The person opening a device expects what they just copied to be there; the other side only sends what is copied from now on.
    init(channel: SecureChannel, sendsCurrent: Bool, board: NSPasteboard = .general) {
        self.channel = channel; self.board = board
        seen = sendsCurrent ? board.changeCount - 1 : board.changeCount
        // macOS doesn't announce clipboard changes.
        timer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.check() } }
        check()
    }

    func stop() { timer?.invalidate(); timer = nil }

    private static var isOn: Bool { UserDefaults.standard.bool(forKey: setting) }
    /// Password managers mark what must not be shared.
    private static let secret = ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "com.agilebits.onepassword"].map { NSPasteboard.PasteboardType($0) }

    func check() {
        guard board.changeCount != seen else { return }
        seen = board.changeCount
        guard Self.isOn, board.availableType(from: Self.secret) == nil, let text = board.string(forType: .string),
              !text.isEmpty, text.utf8.count <= Clipboard.limit else { return }
        try? channel.send(.clipboard, json: Clipboard(text: text))
    }

    func receive(_ clipboard: Clipboard) {
        guard timer != nil, Self.isOn, clipboard.text.utf8.count <= Clipboard.limit else { return }
        board.clearContents()
        board.setString(clipboard.text, forType: .string)
        seen = board.changeCount
    }
}
