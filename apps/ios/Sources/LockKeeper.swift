import LocalAuthentication
import RemoteKit
import SwiftUI

/// Carries out what `AppLock` decides: a window over everything else, also over sheets and pickers, and the system's question.
@MainActor @Observable
final class LockKeeper {
    /// The app may be built: the lock already lies over it.
    private(set) var isUp = false
    /// Unlocked, or without a lock.
    private(set) var isOpen = false
    @ObservationIgnored private var lock = AppLock()
    @ObservationIgnored private var window: UIWindow?
    @ObservationIgnored private var page: UIHostingController<LockPage>?
    @ObservationIgnored private weak var app: UIWindow?
    /// What had the keys when it was covered.
    @ObservationIgnored private weak var typing: UIResponder?
    @ObservationIgnored private var isCovering = false
    @ObservationIgnored private var shown = AppLock.Page.asking
    @ObservationIgnored private var motion = LockPage.Motion()
    /// Something on the page changed since it was last plain, and may still be moving.
    @ObservationIgnored private var mayMove = false
    @ObservationIgnored private var question: LAContext?
    @ObservationIgnored private var listening: [any NSObjectProtocol] = []
    @ObservationIgnored private var isWatching = false
    private let model: AppModel
    private var pin: PINStore { model.pin }

    init(_ model: AppModel) { self.model = model }

    /// Call with the app's window before anything of the app is in it. If the system replaces the window, everything starts again, locked.
    func start(over app: UIWindow) {
        if window != nil {
            guard app !== self.app else { return }
            tearDown()
        }
        guard let scene = app.windowScene else {
            // Not yet. Until then nothing of the app is there.
            Task { [weak app] in
                try? await Task.sleep(for: .milliseconds(20))
                if let app, self.window == nil { start(over: app) }
            }
            return
        }
        self.app = app
        let page = UIHostingController(rootView: look(.asking)), window = UIWindow(windowScene: scene)
        // Plain even if the page isn't drawn yet.
        page.view.backgroundColor = UIColor(Theme.base)
        window.backgroundColor = UIColor(Theme.base)
        window.windowLevel = .alert + 1
        window.rootViewController = page
        window.accessibilityViewIsModal = true
        (self.page, self.window) = (page, window)

        // Straight from the system and not through SwiftUI, which may draw too late for the picture in the app switcher.
        on(UIScene.willDeactivateNotification, scene) { $0.lock.becameInactive() }
        on(UIScene.didEnterBackgroundNotification, scene) { $0.leave() }
        on(UIScene.didActivateNotification, scene) { $0.lock.becameActive(); $0.model.cameBack() }
        // Another window took the keyboard. While it is locked, `show` takes it back.
        on(UIWindow.didBecomeKeyNotification, nil) { _ in }
        // The app is a moment from being active again. If it isn't by then, someone is in the app switcher.
        OwnQuestion.onEnd { [weak self] in
            Task { try? await Task.sleep(for: .milliseconds(500)); self?.update() }
        }
        model.account?.untilUnlocked = { [weak self] in try await self?.untilUnlocked() }
        SystemNotices.current?.isUnlocked = { [weak self] in guard let self else { return false }; return isOff ? lock.isActive : lock.isInUse }
        if !isWatching { isWatching = true; watchForComputer() }
        if scene.activationState == .foregroundActive { lock.becameActive(); model.cameBack() }
        update()
        // After this layout and not in the middle of it: a page that came then was sometimes never drawn again when something changed.
        Task { if self.window === window { isUp = true } }
        if isOff { Task { await Biometric.isUsable(within: 5) }; model.unlocked() }
    }

    /// An open computer stays connected for a moment, unless nothing would lie over it. `closes`: not even that.
    private func leave(closes: Bool = false) {
        lock.wentToBackground()
        question?.invalidate()
        model.wentAway(mayStay: !closes && !isOff)
    }

    private func tearDown() {
        isUp = false
        leave(closes: true)
        lock.becameInactive()
        listening.forEach(NotificationCenter.default.removeObserver)
        listening = []
        window?.isHidden = true
        window = nil; page = nil; app = nil; typing = nil
        isCovering = false
    }

    private func on(_ name: Notification.Name, _ scene: UIScene?, _ change: @escaping @MainActor (LockKeeper) -> Void) {
        // No queue: it has to be done before the system goes on.
        listening.append(NotificationCenter.default.addObserver(forName: name, object: scene, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                change(self)
                self.update()
            }
        })
    }

    /// A computer may open just before the app is active again after Face ID. Its screen has to be covered until then.
    private func watchForComputer() {
        withObservationTracking { _ = model.viewer.session == nil } onChange: { [weak self] in
            Task { @MainActor in
                self?.update()
                self?.watchForComputer()
            }
        }
    }

    private func untilUnlocked() async throws {
        while !isOff, lock.isLocked { try await Task.sleep(for: .milliseconds(100)) }
    }

    // MARK: Asking

    private var canUsePIN: Bool { pin.isSet && !pin.isLocked }

    /// Only for the demo and copies in a debug build.
    private var isOff: Bool {
        #if DEBUG
        PretendOwner.isOff
        #else
        false
        #endif
    }

    private func update() {
        let isOpen = isOff || !lock.isLocked
        if isOpen != self.isOpen { self.isOpen = isOpen }
        model.viewer.isInUse = isOff ? lock.isActive : lock.isInUse
        if isOff { return }
        if let ticket = lock.askByItself() { ask(ticket) }
        show(lock.shows(ownQuestion: OwnQuestion.isOpen, computerIsOpen: model.viewer.session != nil))
    }

    /// Counts only while the app is active. When the system shows its question it isn't, and the person has all the time they want.
    private func offerButtons(insteadOf ticket: AppLock.Ticket) {
        Task { [weak self] in
            var left = 20
            while left > 0 {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, lock.isWaiting(for: ticket) else { return }
                if lock.isActive { left -= 1 }
            }
            if let self, lock.tookTooLong(ticket) { update() }
        }
    }

    private func ask(_ ticket: AppLock.Ticket) {
        // An older one that took too long.
        question?.invalidate()
        let context = LAContext(), offersPIN = canUsePIN
        question = context
        offerButtons(insteadOf: ticket)
        Task {
            let answer = await Self.answer(context, offersPIN: offersPIN)
            context.invalidate()
            // In this order, and nothing in between: too late closes the computer, the lock opens, the computer comes back.
            if answer == .yes, lock.isWaiting(for: ticket) { model.willUnlock(with: .owner) }
            guard lock.answered(ticket, answer) else { return update() }
            model.didUnlock()
            // The owner was here, so the PIN may be tried again.
            let pin = pin
            Task.detached { try? pin.forgive() }
            update()
            model.unlocked()
        }
    }

    private func check(_ typed: String) {
        guard let ticket = lock.checkPIN() else { return }
        Task {
            let verdict = await pin.isThePIN(typed)
            // The open computer didn't check this PIN, so it is closed first.
            if verdict == .right, lock.isWaiting(for: ticket) { model.willUnlock(with: .pin) }
            let isUnlocked = lock.answered(ticket, verdict)
            update()
            if isUnlocked { model.unlocked() }
        }
    }

    /// Face ID, and after it our PIN. The device's own passcode when there is no PIN to use, or no Face ID.
    private static func answer(_ context: LAContext, offersPIN: Bool) async -> AppLock.Answer {
        var hasBiometric = false
        if offersPIN {
            guard let usable = await Biometric.isUsable(within: 5) else { return .failed }
            hasBiometric = usable
        } else {
            // Only for its name on the buttons. Nobody waits for it: without a PIN, the system's question is the only way in.
            Task { await Biometric.isUsable(within: 5) }
        }
        #if DEBUG
        if let answer = await PretendOwner.answer() { return answer }
        #endif
        context.touchIDAuthenticationAllowableReuseDuration = 0
        var policy = LAPolicy.deviceOwnerAuthentication
        if offersPIN, hasBiometric {
            policy = .deviceOwnerAuthenticationWithBiometrics
            context.localizedFallbackTitle = "Use PIN"
        }
        do { return try await context.evaluatePolicy(policy, localizedReason: "Unlock Tiptop") ? .yes : .failed }
        catch let error as LAError {
            return switch error.code {
            case .userCancel: .cancelled
            case .userFallback: offersPIN ? .usePIN : .failed
            case .systemCancel, .appCancel, .notInteractive: .takenAway
            case .passcodeNotSet: .impossible
            default: .failed
            }
        } catch { return .failed }
    }

    // MARK: The window

    private func look(_ page: AppLock.Page) -> LockPage {
        LockPage(page: page, motion: motion, canUsePIN: canUsePIN, pinIsUsedUp: pin.isSet && pin.isLocked,
                 unlock: { [weak self] in guard let self else { return }; if let ticket = lock.ask() { ask(ticket) }; update() },
                 usePIN: { [weak self] in guard let self else { return }; if lock.usePIN() { question?.invalidate() }; update() },
                 typed: { [weak self] in self?.check($0) })
    }

    private func show(_ now: AppLock.Page) {
        guard let window, let page, let app else { return }
        guard now != .open else { return uncover(window, app) }
        let isNew = !isCovering
        if isNew {
            isCovering = true
            putKeyboardAway(app)
            app.accessibilityElementsHidden = true
        }
        if isNew || !lock.isActive {
            // Covered at once, also in the middle of a movement: a new page instead of the old one, which would fade out.
            if mayMove { motion.round += 1; mayMove = false }
        } else if now != shown { mayMove = true }
        change(to: now)
        page.rootView = look(now)
        window.layer.removeAllAnimations()
        window.alpha = 1
        window.isHidden = false
        window.isUserInteractionEnabled = true
        // So that a connected keyboard can't reach the app below.
        if lock.isLocked, !window.isKeyWindow { window.makeKey() }
        // Drawn now, not in the next round: the system may take its picture before that.
        page.view.setNeedsLayout()
        page.view.layoutIfNeeded()
        if isNew { UIAccessibility.post(notification: .screenChanged, argument: nil) }
    }

    private func uncover(_ window: UIWindow, _ app: UIWindow) {
        guard isCovering else { return }
        isCovering = false
        window.isUserInteractionEnabled = false
        app.accessibilityElementsHidden = false
        app.makeKey()
        UIAccessibility.post(notification: .screenChanged, argument: nil)
        UIView.animate(withDuration: 0.25, delay: 0, options: .curveEaseOut) { window.alpha = 0 } completion: { [weak self] _ in
            guard let self, !isCovering, window === self.window else { return }
            window.isHidden = true
            // Plain already when it is needed next.
            change(to: .covered)
            page?.rootView = look(.covered)
            typing?.bringKeyboardBack()
            typing = nil
            TypingPause.now.isOn = false
        }
    }

    private func change(to now: AppLock.Page) {
        guard now != shown else { return }
        if case .pin = shown { motion.cameFromPIN = true } else { motion.cameFromPIN = false }
        motion.isStart = false
        shown = now
    }

    /// It lies in a window of its own, above this one.
    private func putKeyboardAway(_ app: UIWindow) {
        TypingPause.now.isOn = true
        typing = app.firstResponder ?? typing
        typing?.putKeyboardAway()
    }
}

private extension UIView {
    var firstResponder: UIResponder? { isFirstResponder ? self : subviews.lazy.compactMap(\.firstResponder).first }
}

/// Shows a keyboard without being a text field. iOS doesn't bring that one back, so it closes, and a tap on its button opens it again.
protocol ClosesKeyboard: UIResponder { func closeKeyboard() }

private extension UIResponder {
    /// A text field gets an empty keyboard instead. Taking the keys away and giving them back would leave a cursor and no keyboard: iOS doesn't bring one
    /// up again that went while the app was being left.
    func putKeyboardAway() {
        if let field = self as? UITextField { field.inputView = UIView(); field.reloadInputViews() }
        else if let other = self as? ClosesKeyboard { other.closeKeyboard() }
        else if self is UIKeyInput { resignFirstResponder() }
    }
    func bringKeyboardBack() {
        guard let field = self as? UITextField else { return }
        field.inputView = nil
        // If iOS took the focus away meanwhile, `typingGoesOn` gives it back.
        field.reloadInputViews()
    }
}

/// Tells which window a view is in, before anything is drawn.
struct WindowFinder: UIViewRepresentable {
    let found: (UIWindow) -> Void
    func makeUIView(context: Context) -> Finder { let view = Finder(); view.found = found; view.isUserInteractionEnabled = false; return view }
    func updateUIView(_ view: Finder, context: Context) {}
    final class Finder: UIView {
        var found: ((UIWindow) -> Void)?
        override func didMoveToWindow() { super.didMoveToWindow(); if let window { found?(window) } }
    }
}

#if DEBUG
/// The demo and copies with software keys aren't locked, unless TIPTOP_LOCK says how the pretend owner answers: `yes`, `cancel`, `error`,
/// `nopasscode`, or `never`. `real` asks the system.
enum PretendOwner {
    private static let environment = ProcessInfo.processInfo.environment
    private static let wish = environment["TIPTOP_LOCK"]
    @MainActor static var isOff: Bool { wish == nil && (Demo.isOn || SoftCopy.ifAsked != nil) }
    static func answer() async -> AppLock.Answer? {
        let answer: AppLock.Answer
        switch wish {
        case "yes": answer = .yes
        case "cancel": answer = .cancelled
        case "error": answer = .failed
        case "nopasscode": answer = .impossible
        case "never":
            try? await Task.sleep(for: .seconds(3600))
            answer = .yes
        default: return nil
        }
        try? await Task.sleep(for: .milliseconds(400))
        return answer
    }
}
#endif
