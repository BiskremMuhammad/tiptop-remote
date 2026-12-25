#if os(macOS)
import Foundation
import Observation

/// Letting other devices open this Mac, as two different things: what the owner chose, and whether it works right now. They differ for example
/// when another app has the port. The switch shows the first one, or nobody could turn it off then, and a restart would open this Mac.
/// Everything that says "can be opened" goes by the second one.
@MainActor @Observable
public final class HostingControl {
    /// Saved, and tried again at the next start.
    public private(set) var isChosen = false
    /// Devices get in now.
    public private(set) var isOpen = false
    public var problem: String?

    /// Begins to listen. Then `opened` or `notOpen` has to be called.
    @ObservationIgnored public var listen: (() throws -> Void)?
    /// Also when it only tried to.
    @ObservationIgnored public var stopListening: (() -> Void)?
    @ObservationIgnored public var isOpenChanged: ((Bool) -> Void)?
    @ObservationIgnored private let saved: HostingSwitch
    /// While the owner is asked, somebody can click again. Only the last click counts.
    @ObservationIgnored private var clicks = 0

    public init(_ saved: HostingSwitch) { self.saved = saved }

    public func startIfChosen() { if saved.isOn { start() } }

    public func start() {
        isChosen = true
        problem = nil
        do { try listen?() } catch { notOpen(error) }
    }

    /// `isSaved` runs before it starts.
    @discardableResult public func turnOn(ownerIsHere: @escaping @MainActor () async -> Bool, isSaved: @escaping @MainActor () -> Void) -> Task<Void, Never> {
        clicks += 1
        return Task { [clicks] in
            guard await ownerIsHere(), clicks == self.clicks else { return }
            do { try saved.turnOn() } catch { problem = "Couldn’t turn this on: \(error.localizedDescription)"; return }
            isSaved()
            start()
        }
    }

    public func turnOff() {
        clicks += 1
        isChosen = false
        stopListening?()
        close()
        // `notYet`: the lists keep trying, and the app says so.
        do { try saved.turnOff(); problem = nil } catch ListError.notYet { problem = nil } catch { problem = error.localizedDescription }
    }

    public func opened() {
        guard isChosen, !isOpen else { return }
        problem = nil
        isOpen = true
        isOpenChanged?(true)
    }

    /// It stays chosen.
    public func notOpen(_ error: any Error) {
        guard isChosen else { return }
        close()
        problem = "Couldn't start: \(error.localizedDescription)"
    }

    private func close() {
        guard isOpen else { return }
        isOpen = false
        isOpenChanged?(false)
    }
}
#endif
