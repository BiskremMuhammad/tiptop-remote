#if os(macOS)
import Foundation
import Observation

/// Letting other devices open this Mac, as two different things: what the owner chose, and whether it works right now.
///
/// The switch shows the first one. Otherwise nobody could turn it off while it doesn't work, for example when another app has the port. It also
/// decides who gets in: whoever knocks may prove who they are, over this network or the relay. The way over the internet doesn't need the
/// listener, so it goes on when another app has the port, the network changes, or the owner said no to Local Network.
///
/// Everything that says "can be opened" goes by the second one.
@MainActor @Observable
public final class HostingControl {
    /// Saved, and started again with the app.
    public private(set) var isChosen = false
    /// Neither way works, and not only for a moment.
    public private(set) var isStuck = false
    /// Why it couldn't be saved, or a change of the devices.
    public var failure: String?

    /// Over this network. While it starts there is nothing to say yet.
    private enum Listener: Equatable { case starting, ready, notAllowed, noNetwork, failed(String) }
    private var listener = Listener.starting
    /// What went wrong since it last worked. Each new try may bring one of these back, and that is no news.
    @ObservationIgnored private var known: [Listener] = []
    /// Whether the account's connection stands, over which the relay calls. The second one forgets that only after a moment.
    private var hasRelay = false
    private var hadRelay = false

    public var isOpen: Bool { isChosen && !isStuck }
    public var problem: String? {
        if let failure { return failure }
        guard isChosen, hadRelay || isStuck else { return nil }
        return switch listener {
        case .starting, .ready: nil
        case .notAllowed: hadRelay ? "Only over the internet. For this network too, turn on Local Network for Tiptop Remote."
            : "Tiptop Remote may not use this network. Turn on Local Network for it."
        case .noNetwork: hadRelay ? "Only over the internet right now, not over this network" : "No network right now. It goes on by itself."
        case .failed(let why): hadRelay ? "Only over the internet right now, not over this network" : "Couldn't start: \(why)"
        }
    }

    /// Begins to listen. Then `listens`, `waits` or `failed` has to be called.
    @ObservationIgnored public var listen: (() throws -> Void)?
    /// Also when it only tried to. Whoever is viewing stays.
    @ObservationIgnored public var stopListening: (() -> Void)?
    /// Turned off, everybody has to leave at once.
    @ObservationIgnored public var isChosenChanged: ((Bool) -> Void)?

    @ObservationIgnored private let saved: HostingSwitch
    /// How long nothing works before anybody hears of it, and how long until the first new try.
    @ObservationIgnored private let calm: Duration
    @ObservationIgnored private let pause: Duration
    static let longestPause = Duration.seconds(60)
    /// While the owner is asked, somebody can click again. Only the last click counts.
    @ObservationIgnored private var clicks = 0
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var alarm: Task<Void, Never>?

    public convenience init(_ saved: HostingSwitch) { self.init(saved, calm: .seconds(3), pause: .seconds(5)) }
    init(_ saved: HostingSwitch, calm: Duration, pause: Duration) { self.saved = saved; self.calm = calm; self.pause = pause }

    // MARK: What the owner chose

    public func startIfChosen() { if saved.isOn { start() } }

    public func start() {
        guard !isChosen else { return }
        (isChosen, failure, listener, failures, known) = (true, nil, .starting, 0, [])
        isChosenChanged?(true)
        beginToListen()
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
        retry?.cancel()
        retry = nil
        isChosen = false
        stopListening?()
        isChosenChanged?(false)
        check()
        // `notYet`: the lists keep trying, and the app says so.
        do { try saved.turnOff(); failure = nil } catch ListError.notYet { failure = nil } catch { failure = error.localizedDescription }
    }

    /// For everyone at the door, before anything else, whichever way they came.
    public func letsIn(_ stream: any ByteStream) -> Bool {
        if !isChosen { stream.close() }
        return isChosen
    }

    // MARK: Whether it works

    private func beginToListen() {
        do { try listen?() } catch { failed(error) }
    }

    public func listens() {
        guard isChosen else { return }
        (listener, failures, known) = (.ready, 0, [])
        check()
    }

    /// It goes on by itself, when there is a network again or the owner allows it.
    public func waits(isNotAllowed: Bool) {
        guard isChosen else { return }
        became(isNotAllowed ? .notAllowed : .noNetwork)
    }

    /// This one doesn't go on by itself, and maybe nobody sits at this Mac. So it tries again, less often each time.
    public func failed(_ error: any Error) {
        guard isChosen else { return }
        stopListening?()
        became(.failed(error.localizedDescription))
        let wait = min(pause * (1 << min(failures, 10)), Self.longestPause)
        failures += 1
        retry?.cancel()
        retry = Task { [weak self] in
            guard (try? await Task.sleep(for: wait)) != nil else { return }
            self?.tryAgain()
        }
    }

    /// Also right after this Mac woke up. Does nothing while no new try is due.
    public func tryAgain() {
        guard isChosen, let retry else { return }
        retry.cancel()
        self.retry = nil
        beginToListen()
    }

    /// It says something new, so that counts more than what went wrong with a device before.
    private func became(_ now: Listener) {
        if !known.contains(now) { failure = nil; known.append(now) }
        listener = now
        check()
    }

    public func relay(isConnected: Bool) {
        guard isConnected != hasRelay else { return }
        hasRelay = isConnected
        check()
    }

    /// Good news counts at once. A lost connection is often back in a second, so bad news waits a little.
    private func check() {
        if hasRelay { hadRelay = true }
        if !isChosen || hasRelay || listener == .starting || listener == .ready {
            alarm?.cancel()
            alarm = nil
            (isStuck, hadRelay) = (false, hasRelay)
        } else if !isStuck, alarm == nil {
            alarm = Task { [weak self, calm] in
                guard (try? await Task.sleep(for: calm)) != nil, let self, !Task.isCancelled else { return }
                alarm = nil
                (isStuck, hadRelay) = (true, false)
            }
        }
    }
}
#endif
