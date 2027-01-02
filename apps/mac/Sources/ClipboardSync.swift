import AppKit
import RemoteKit

/// Copy text on one side, paste it on the other. Used by both ends of a session.
@MainActor
final class ClipboardSync {
    static let setting = "shareClipboard"
    private let channel: SecureChannel
    private let board: NSPasteboard
    private let onFiles: ([URL]) -> Void
    private let isLocked: @MainActor () -> Bool
    private var here: CopiedHere
    private var wasOn = ClipboardSync.isOn
    private var timer: Timer?
    /// A text that was copied since then went over, either way. Never which one.
    var shared: (() -> Void)?

    /// The person opening a device expects what they just copied to be there; the other side only sends what is copied from now on.
    /// `onFiles`: files were copied here, or with an empty list, something else was.
    /// `isLocked`: while it is, nothing that is newly copied goes out, also not later. What comes in does. By itself the opened Mac asks its own screen.
    init(channel: SecureChannel, sendsCurrent: Bool, board: NSPasteboard = .general, isLocked: (@MainActor () -> Bool)? = nil, onFiles: @escaping ([URL]) -> Void = { _ in }) {
        self.channel = channel; self.board = board; self.onFiles = onFiles
        // With another user in front, nobody is at this one's screen either.
        self.isLocked = isLocked ?? { !sendsCurrent && ScreenLock.now != .open }
        here = CopiedHere(seen: sendsCurrent ? board.changeCount - 1 : board.changeCount)
        // macOS doesn't announce clipboard changes.
        timer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.check() } }
        check()
    }

    func stop() { timer?.invalidate(); timer = nil }

    private static var isOn: Bool { UserDefaults.standard.bool(forKey: setting) }
    /// Password managers mark what must not be shared.
    private static let secret = ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "com.agilebits.onepassword"].map { NSPasteboard.PasteboardType($0) }

    func check() {
        // Turned off: what was copied before isn't shared any more either.
        if wasOn, !Self.isOn { onFiles([]) }
        wasOn = Self.isOn
        let news = here.look(board.changeCount, isLocked: isLocked())
        guard news != .nothing else { return }
        let isShared = news == .new && Self.isOn && board.availableType(from: Self.secret) == nil
        let files = isShared ? board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? [] : []
        onFiles(files)
        // Finder adds the names of copied files as text. Nobody wants to paste those.
        guard isShared, files.isEmpty, let text = board.string(forType: .string), !text.isEmpty, text.utf8.count <= Clipboard.limit else { return }
        try? channel.send(.clipboard, json: Clipboard(text: text))
        shared?()
    }

    func receive(_ clipboard: Clipboard) {
        guard timer != nil, Self.isOn, clipboard.text.utf8.count <= Clipboard.limit else { return }
        // Only on this Mac: Apple's own shared clipboard would send it back to where it came from, and round again.
        board.prepareForNewContents(with: .currentHostOnly)
        board.setString(clipboard.text, forType: .string)
        here.received(board.changeCount)
        shared?()
        // They took the place of files that were copied here.
        onFiles([])
    }
}
