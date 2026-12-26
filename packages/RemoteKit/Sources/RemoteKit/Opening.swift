import Foundation
import Observation

/// The one computer that was pressed, and the questions about it, from the press until it is closed again or didn't open.
/// Its name is the one it was pressed under. Only a new one changes it, to the one it is saved under, once the person has said yes to that.
@MainActor @Observable
public final class Opening {
    /// `biometric`: only while the system really asks. `theirYes`: the person here has said yes to a new computer, and somebody there has to.
    public enum Stage: Equatable, Sendable { case reaching, biometric, theirYes, checkingPIN, pin(PINQuestion) }
    /// `picked`: the name it was pressed under. `host`: the one it gives itself, which it is saved under.
    public struct CodeCheck: Equatable, Sendable { public let picked: String, host: String, code: String }

    /// The one that is being opened.
    public private(set) var opening: String?
    /// The same one, also while it is open.
    public private(set) var pressed: String?
    public private(set) var name = ""
    public private(set) var stage = Stage.reaching
    public private(set) var codeCheck: CodeCheck?

    @ObservationIgnored private var isCancelled = false
    /// The person here has said yes to a new computer.
    @ObservationIgnored public private(set) var saidYes = false
    @ObservationIgnored private var pin: CheckedContinuation<PINAnswer, Never>?
    @ObservationIgnored private var code: CheckedContinuation<Bool, Never>?

    public init() {}

    /// False while another one is opening or open.
    public func begin(_ id: String, name: String) -> Bool {
        guard pressed == nil else { return false }
        (opening, pressed, self.name, stage, isCancelled, saidYes) = (id, id, name, .reaching, false, false)
        return true
    }
    /// The system begins to ask for the person, or has stopped.
    public func asks(_ isAsking: Bool) {
        guard opening != nil, !isCancelled else { return }
        stage = isAsking ? .biometric : saidYes ? .theirYes : .reaching
    }
    public func end(isOpen: Bool) {
        // Nobody is left who would hear an answer.
        answerPIN(.cancel); answerCode(false)
        opening = nil
        if !isOpen { pressed = nil }
    }
    /// It was open, and isn't any more.
    public func closed() { if opening == nil { pressed = nil } }

    /// No to everything, also to what is asked from now on.
    public func cancel() {
        isCancelled = true
        answerPIN(.cancel); answerCode(false)
    }

    /// A question that comes too late is never shown.
    private var mayAsk: Bool { opening != nil && !isCancelled && !Task.isCancelled }

    public func askPIN(_ question: PINQuestion) async -> PINAnswer {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard mayAsk else { continuation.resume(returning: .cancel); return }
                pin = continuation
                stage = .pin(question)
            }
        } onCancel: {
            // Only one computer can be opening, so this can't hit someone else's question.
            Task { @MainActor in self.answerPIN(.cancel) }
        }
    }
    public func answerPIN(_ answer: PINAnswer) {
        guard let pin else { return }
        self.pin = nil
        stage = if case .pin = answer { .checkingPIN } else { .reaching }
        pin.resume(returning: answer)
    }

    public func confirm(host: String, code shown: String) async -> Bool {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard mayAsk else { continuation.resume(returning: false); return }
                code = continuation
                codeCheck = CodeCheck(picked: name, host: host, code: shown)
            }
        } onCancel: {
            Task { @MainActor in self.answerCode(false) }
        }
    }
    public func answerCode(_ matches: Bool) {
        guard let code else { return }
        if matches, let codeCheck { name = codeCheck.host; saidYes = true }
        self.code = nil
        codeCheck = nil
        code.resume(returning: matches)
    }
}

/// Which computers the home screen shows, and which one is in front.
public enum HomeRow {
    /// The pressed one stays, as it was when it was pressed, whatever happens to it on the list or the network.
    public static func with<One: Identifiable>(_ found: [One], pressed: One?) -> [One] {
        guard let pressed else { return found }
        return found.filter { $0.id != pressed.id } + [pressed]
    }

    /// The pressed one before anything else, then the one the person chose, then the first that is ready.
    public static func front<One: Identifiable>(of row: [One], pressed: One.ID?, chosen: One.ID?, isReady: (One) -> Bool) -> Int {
        row.firstIndex { $0.id == pressed ?? chosen } ?? row.firstIndex(where: isReady) ?? 0
    }
}
