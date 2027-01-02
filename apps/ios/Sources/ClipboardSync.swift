import RemoteKit
import UIKit

/// Copy on one side, paste on the other. Text only.
/// iOS asks "Allow paste?" when an app reads the clipboard by itself, so this one only reads when the person pastes.
@MainActor
final class ClipboardSync {
    static let setting = "shareClipboard"
    private let channel: SecureChannel
    private let board = UIPasteboard.general
    private var seen: Int
    /// What was copied before this can go over too, but isn't what `shared` is for.
    private let before: Int
    /// A text that was copied since then went over, either way. Never which one.
    var shared: (() -> Void)?
    private var isOpen = true
    /// Nothing goes either way. What comes meanwhile is gone.
    var isBehindLock = false

    init(channel: SecureChannel, sendsCurrent: Bool) {
        self.channel = channel
        before = board.changeCount
        seen = sendsCurrent ? -1 : before
    }

    func stop() { isOpen = false }

    static var isOn: Bool { UserDefaults.standard.bool(forKey: setting) }
    /// Password managers mark what must not be shared.
    private static let secret = ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "com.agilebits.onepassword"]
    private var isSecret: Bool { (board.types(forItemSet: nil) ?? []).joined().contains { Self.secret.contains($0) } }

    /// Whether there is something the computer doesn't have yet. Finding out doesn't read it.
    var hasNew: Bool { isOpen && !isBehindLock && Self.isOn && board.changeCount != seen && board.hasStrings && !isSecret }

    /// Only call when the person just pressed ⌘V.
    func sendCurrent() {
        guard hasNew else { return }
        send(board.string)
    }

    /// `text` came from the system's paste button, or was read right after ⌘V.
    func send(_ text: String?) {
        guard isOpen, !isBehindLock, Self.isOn, !isSecret else { return }
        seen = board.changeCount
        guard let text, !text.isEmpty, text.utf8.count <= Clipboard.limit else { return }
        try? channel.send(.clipboard, json: Clipboard(text: text))
        if board.changeCount != before { shared?() }
    }

    func receive(_ clipboard: Clipboard) {
        guard isOpen, !isBehindLock, Self.isOn, clipboard.text.utf8.count <= Clipboard.limit else { return }
        // Only on this device: Apple's own shared clipboard would send it back to where it came from, and round again.
        board.setItems([["public.utf8-plain-text": clipboard.text]], options: [.localOnly: true])
        seen = board.changeCount
        shared?()
    }
}
