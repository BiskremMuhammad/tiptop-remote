import Foundation
import Observation

/// The page that somebody sees before the home screen. One question at a time, and each only once. The same order in all apps.
///
/// It only says what to show. Whether this computer can be opened is up to its switch, and turning that on always asks for its owner.
public enum FirstStart: Equatable, Sendable {
    /// Signing in, right on the first page.
    case welcome
    /// Whether the owner's devices may open this computer. Never on a phone.
    case question
    /// What macOS wants to be asked for before others can see and use this Mac.
    case permissions

    public struct Facts: Equatable, Sendable {
        /// This copy of the app has a server to sign in to.
        public var hasServer = true
        public var isSignedOut = true
        /// Signed in, and on the account.
        public var isOnAccount = false
        /// Some computer can be opened from here already, with or without an account.
        public var hasComputers = false
        /// This device can be opened by others at all.
        public var canBeOpened = false
        /// The switch "Let my devices open this Mac".
        public var isOn = false
        /// Everything that the system wants to be asked for is allowed.
        public var isAllowed = true
        /// "Not now" on the first page.
        public var skippedWelcome = false
        /// The question was answered, or the switch was on before.
        public var wasAsked = false
        /// It was turned on right here, and "Later" wasn't pressed.
        public var isAllowing = false
        public init() {}
    }

    /// Nil for the home screen.
    public static func now(_ facts: Facts) -> FirstStart? {
        if facts.hasServer, facts.isSignedOut, !facts.skippedWelcome, !facts.hasComputers, !facts.isOn { return .welcome }
        guard facts.canBeOpened else { return nil }
        if facts.isOnAccount, !facts.isOn, !facts.wasAsked { return .question }
        if facts.isOn, facts.isAllowing, !facts.isAllowed { return .permissions }
        return nil
    }
}

/// What was answered on these pages. Only about which one to show: it knows nothing of the switch, and turns nothing on.
@MainActor @Observable
public final class FirstStartMemory {
    public var skippedWelcome: Bool { didSet { defaults?.set(skippedWelcome, forKey: "skippedWelcome") } }
    public var wasAsked: Bool { didSet { defaults?.set(wasAsked, forKey: "wasAskedToBeOpened") } }
    /// Kept, because macOS may restart the app once it can see the screen.
    public var isAllowing: Bool { didSet { defaults?.set(isAllowing, forKey: "isAllowing") } }
    @ObservationIgnored private let defaults: UserDefaults?

    /// Without defaults nothing is kept.
    public init(_ defaults: UserDefaults? = .standard) {
        self.defaults = defaults
        skippedWelcome = defaults?.bool(forKey: "skippedWelcome") ?? false
        wasAsked = defaults?.bool(forKey: "wasAskedToBeOpened") ?? false
        isAllowing = defaults?.bool(forKey: "isAllowing") ?? false
    }
}
