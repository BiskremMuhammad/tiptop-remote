#if os(macOS)
import Foundation
import Observation

/// Letting other devices open this Mac, as three different things:
/// - `isChosen`: what the owner chose. The switch shows it. Otherwise nobody could turn it off while it doesn't work, for example when another
///   app has the port, and a restart would open this Mac.
/// - `isStarted`: whoever knocks may prove who they are, over this network or the relay. Also while the listener waits, because its network
///   changes or the owner said no to Local Network: the way over the internet doesn't need it.
/// - `isOpen`: at least one of the two ways works now. Everything that says "can be opened" goes by it.
@MainActor @Observable
public final class HostingControl {
    /// Saved, and tried again at the next start.
    public private(set) var isChosen = false
    public private(set) var isStarted = false
    /// Devices on the same network get in.
    private var isListening = false
    /// Why they don't.
    private var missing: Missing?
    private enum Missing { case notAllowed, other(String) }
    /// Why it didn't start or couldn't be saved.
    public var failure: String?

    public var isOpen: Bool { isStarted && (isListening || hasRelay()) }
    public var problem: String? {
        if let failure { return failure }
        guard isStarted, let missing else { return nil }
        return switch (missing, hasRelay()) {
        case (.notAllowed, true): "Only over the internet. For this network too, turn on Local Network for Tiptop."
        case (.other, true): "Only over the internet right now, not over this network"
        case (.notAllowed, false): "Tiptop may not use this network. Turn on Local Network for it."
        case (.other(let why), false): "Couldn't start: \(why)"
        }
    }

    /// Whether the account's connection stands, over which the relay calls. Has to be observable.
    @ObservationIgnored public var hasRelay: () -> Bool = { false }
    /// Begins to listen. Then `listens`, `waits` or `failed` has to be called.
    @ObservationIgnored public var listen: (() throws -> Void)?
    /// Also when it only tried to.
    @ObservationIgnored public var stopListening: (() -> Void)?
    @ObservationIgnored public var isStartedChanged: ((Bool) -> Void)?
    @ObservationIgnored private let saved: HostingSwitch
    /// While the owner is asked, somebody can click again. Only the last click counts.
    @ObservationIgnored private var clicks = 0

    public init(_ saved: HostingSwitch) { self.saved = saved }

    public func startIfChosen() { if saved.isOn { start() } }

    public func start() {
        isChosen = true
        guard !isStarted else { return }
        (failure, missing) = (nil, nil)
        do { try listen?() } catch { return failed(error) }
        isStarted = true
        isStartedChanged?(true)
    }

    /// `isSaved` runs before it starts.
    @discardableResult public func turnOn(ownerIsHere: @escaping @MainActor () async -> Bool, isSaved: @escaping @MainActor () -> Void) -> Task<Void, Never> {
        clicks += 1
        return Task { [clicks] in
            guard await ownerIsHere(), clicks == self.clicks else { return }
            do { try saved.turnOn() } catch { failure = "Couldn’t turn this on: \(error.localizedDescription)"; return }
            isSaved()
            start()
        }
    }

    public func turnOff() {
        clicks += 1
        isChosen = false
        stop()
        // `notYet`: the lists keep trying, and the app says so.
        do { try saved.turnOff(); failure = nil } catch ListError.notYet { failure = nil } catch { failure = error.localizedDescription }
    }

    /// For everyone at the door, before anything else, whichever way they came.
    public func letsIn(_ stream: any ByteStream) -> Bool {
        if !isStarted { stream.close() }
        return isStarted
    }

    public func listens() {
        guard isStarted else { return }
        (isListening, missing) = (true, nil)
    }

    /// It goes on by itself, for example when there is a network again. Whoever is viewing stays, and the relay goes on.
    public func waits(_ error: any Error, isNotAllowed: Bool = false) {
        guard isStarted else { return }
        (isListening, missing) = (false, isNotAllowed ? .notAllowed : .other(error.localizedDescription))
    }

    /// It stays chosen.
    public func failed(_ error: any Error) {
        guard isChosen else { return }
        stop()
        failure = "Couldn't start: \(error.localizedDescription)"
    }

    private func stop() {
        stopListening?()
        (isListening, missing) = (false, nil)
        guard isStarted else { return }
        isStarted = false
        isStartedChanged?(false)
    }
}
#endif
