#if os(macOS)
import AppKit
import Observation

/// Starts the app, and when the keychain fails or another copy still runs tries again by itself, because maybe nobody is at the Mac to do it.
/// Every other failure waits for a person: a refused list or a lost key doesn't get better with time.
///
/// Each attempt is the whole start from its beginning, and runs to its end before the next one can begin.
@MainActor @Observable
public final class Starting<App> {
    public private(set) var result: Result<App, Error>
    @ObservationIgnored private let start: () throws -> App
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var waits = [2, 5, 15, 30]
    @ObservationIgnored private var isTrying = false

    public init(sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }, _ start: @escaping () throws -> App) {
        self.start = start; self.sleep = sleep
        result = Result(catching: start)
        // Nothing to take back: this lives as long as the app.
        let mac = NSWorkspace.shared.notificationCenter, all = DistributedNotificationCenter.default()
        for (center, name) in [(mac, NSWorkspace.didWakeNotification), (mac, NSWorkspace.sessionDidBecomeActiveNotification), (all, Notification.Name("com.apple.screenIsUnlocked"))] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.keychainMayWork() } }
        }
        waitIfItMayPass()
    }

    /// For the button. `other` is a different way to start, for this one attempt only: the timer always starts the normal way.
    public func tryAgain(_ other: (() throws -> App)? = nil) {
        // The timer and the button can come at the same moment. Once the app runs, a second one must never start.
        guard !isTrying, case .failure = result else { return }
        timer?.cancel()
        isTrying = true
        result = Result(catching: other ?? start)
        isTrying = false
        waitIfItMayPass()
    }

    /// The Mac woke up or was unlocked.
    func keychainMayWork() { if mayPass { tryAgain() } }

    private var mayPass: Bool {
        switch result {
        case .failure(IdentityError.keychain), .failure(ListError.openTwice): true
        default: false
        }
    }

    private func waitIfItMayPass() {
        guard mayPass else { return }
        let wait = Duration.seconds(waits.first ?? 60)
        timer = Task { [weak self, sleep] in
            try? await sleep(wait)
            guard !Task.isCancelled, let self else { return }
            waits = Array(waits.dropFirst())
            tryAgain()
        }
    }
}
#endif
