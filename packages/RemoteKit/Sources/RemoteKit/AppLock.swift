/// The rules of the lock on a phone, without any screen. It says what may be seen, and when to ask.
///
/// - It is locked from the start, and again each time the app goes to the background. What then becomes of an open computer says `BehindLock`.
/// - Only not being active, as in the app switcher, covers the app and doesn't lock it. With a computer open there is no exception.
/// - Every lock has its own number, and an answer counts only for the question it was given to. A yes that comes late does nothing.
/// - Whatever goes wrong, it stays locked.
///
/// It opens the app. Opening a computer asks for itself, every time. Only one that was open when the app was left a moment ago comes back with it.
public struct AppLock: Sendable, Equatable {
    public enum Page: Sendable, Equatable {
        /// The app itself.
        case open
        /// Not locked, but nothing may be seen.
        case covered
        /// Locked, and the system asks or is about to.
        case asking
        /// Locked, and it waits for a tap.
        case choices
        case pin(PINQuestion)
        /// The device has no passcode, so nobody can show that they are the owner.
        case impossible
    }
    public enum Answer: Sendable { case yes, cancelled, usePIN, takenAway, failed, impossible }
    /// What an answer belongs to.
    public struct Ticket: Sendable, Equatable { let lock: Int, question: Int }
    private enum Phase { case active, inactive, background }

    public private(set) var isLocked = true
    private var phase = Phase.inactive
    /// What shows while it is locked.
    private var page = Page.asking
    private var lock = 1, questions = 0
    private var open: Ticket?
    /// It asks by itself once for each lock, and once more if the system took the question away.
    private var asksItself = true, askedAgain = false
    /// The question takes so long that the buttons are there as well. It still counts, until something else is chosen.
    private var isOverdue = false

    public init() {}

    /// `ownQuestion`: the system asks because the app wanted it. The app stays visible under that, unless it is locked or shows another computer.
    public func shows(ownQuestion: Bool, computerIsOpen: Bool) -> Page {
        // In the app switcher there is only the plain page, not even how many digits were typed.
        if isLocked { return phase == .active ? page : .asking }
        return phase == .active || phase == .inactive && ownQuestion && !computerIsOpen ? .open : .covered
    }

    // MARK: Where the app is

    public var isActive: Bool { phase == .active }
    /// The owner is here: it was really opened, and the app is in front.
    public var isInUse: Bool { !isLocked && phase == .active }

    public mutating func becameActive() { phase = .active }
    public mutating func becameInactive() { phase = .inactive }
    public mutating func wentToBackground() {
        guard phase != .background else { return }
        phase = .background
        lock += 1
        isLocked = true
        page = .asking
        open = nil
        isOverdue = false
        asksItself = true
        askedAgain = false
    }

    // MARK: Asking

    /// Call after everything that happens. Nil when it isn't time to ask.
    public mutating func askByItself() -> Ticket? {
        guard asksItself else { return nil }
        return ask()
    }

    /// Someone tapped for it.
    public mutating func ask() -> Ticket? {
        guard let ticket = question() else { return nil }
        asksItself = false
        page = .asking
        return ticket
    }

    public func isWaiting(for ticket: Ticket) -> Bool { ticket == open }

    /// Call when the app was active for some seconds and there is no answer: the system isn't showing its question then, or the app wouldn't be active.
    /// Nobody may be left without a button. Whether there is something new to show.
    public mutating func tookTooLong(_ ticket: Ticket) -> Bool {
        guard isLocked, ticket == open, page == .asking else { return false }
        isOverdue = true
        page = .choices
        return true
    }

    /// The person wants to type the PIN. That ends a question that takes too long. False while another one is open, which then goes on.
    @discardableResult public mutating func usePIN() -> Bool {
        guard isLocked, open == nil || isOverdue else { return false }
        open = nil
        isOverdue = false
        asksItself = false
        page = .pin(.first)
        return true
    }

    /// A PIN was typed.
    public mutating func checkPIN() -> Ticket? {
        guard case .pin = page else { return nil }
        return question()
    }

    private mutating func question() -> Ticket? {
        guard isLocked, phase == .active, open == nil || isOverdue else { return nil }
        isOverdue = false
        questions += 1
        open = Ticket(lock: lock, question: questions)
        return open
    }

    // MARK: Answers

    /// Whether this unlocked it.
    public mutating func answered(_ ticket: Ticket, _ answer: Answer) -> Bool {
        guard take(ticket) else { return false }
        switch answer {
        case .yes: return unlock()
        case .usePIN: page = .pin(.first)
        case .impossible: page = .impossible
        case .cancelled, .failed: page = .choices
        case .takenAway where askedAgain: page = .choices
        case .takenAway: askedAgain = true; asksItself = true
        }
        return false
    }

    /// Whether this unlocked it.
    public mutating func answered(_ ticket: Ticket, _ verdict: PINStore.Verdict) -> Bool {
        guard take(ticket) else { return false }
        switch verdict {
        case .right: return unlock()
        case .wrong(let left): page = .pin(.wrong(left: left))
        case .locked: page = .choices
        }
        return false
    }

    private mutating func take(_ ticket: Ticket) -> Bool {
        guard isLocked, phase != .background, ticket == open, ticket.lock == lock else { return false }
        open = nil
        isOverdue = false
        return true
    }
    private mutating func unlock() -> Bool {
        isLocked = false
        page = .asking
        return true
    }
}
