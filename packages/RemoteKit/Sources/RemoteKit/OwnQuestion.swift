import Foundation

/// Whether the system is asking for the owner's biometric because this app wanted it. The app isn't active meanwhile, but nobody left it.
public enum OwnQuestion {
    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var open = 0
        var ended: (@MainActor @Sendable () -> Void)?
    }
    private static let state = State()

    /// The Mac puts the reason into a sentence, "Tiptop Remote is trying to open MacBook Air". iOS shows it alone, as a title.
    public static func text(_ reason: String) -> String {
        #if os(macOS)
        reason
        #else
        reason.prefix(1).uppercased() + reason.dropFirst()
        #endif
    }

    public static var isOpen: Bool { state.lock.withLock { state.open > 0 } }
    public static func begin() { state.lock.withLock { state.open += 1 } }
    public static func end() {
        let ended = state.lock.withLock { state.open -= 1; return state.open == 0 ? state.ended : nil }
        if let ended { Task { @MainActor in ended() } }
    }
    /// Called each time the last one is over.
    public static func onEnd(_ action: @escaping @MainActor @Sendable () -> Void) { state.lock.withLock { state.ended = action } }
}
