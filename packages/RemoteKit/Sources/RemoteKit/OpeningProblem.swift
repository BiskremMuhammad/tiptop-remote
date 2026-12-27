import Foundation
import LocalAuthentication
import Network

/// Why a computer didn't open, or closed by itself. This is the one list of what is said about it: all apps have the same cases and the same words.
/// They stand where "Ready" stands, with the computer's name above them. At most ten words, and never a text from the system.
/// Two are said by the computer's name instead, see `NameWords`: that it is no longer paired, and that a PIN was wrong.
public enum OpeningProblem: CaseIterable, Sendable {
    // It couldn't be reached.
    case noAnswer, notRunning, noInternet, tooManyTries
    // It isn't the one that was meant.
    case notProved, otherOne, otherAnswered, alreadyKnown
    // It said no.
    case saidNo, notSignedInThere, notAdding, keyRefused, pinChanged, noPINThere, pinLocked
    // Something on the way, or on this device.
    case tookTooLong, otherVersion, broken, endedTooSoon, cannotAsk, ownKey, notSaved, failed
    // It was open.
    case noPicture, pictureNotAllowed, ended, stoppedAnswering, unused

    public var words: String {
        switch self {
        case .noAnswer: "Didn’t answer. Is it awake?"
        case .notRunning: "Tiptop isn’t running there. Open it."
        case .noInternet: "No internet. Your network still works."
        case .tooManyTries: "Too many tries. Wait a minute."
        // Longer than the others, and it stays word for word.
        case .notProved: "That computer couldn't prove who it is, so it was not opened."
        case .otherOne: "This isn’t the computer you paired with. Not opened."
        case .otherAnswered: "A different computer answered. Nothing was paired."
        case .alreadyKnown: "Already on your list. Open it there."
        case .saidNo: "The other computer said no."
        case .notSignedInThere: "Doesn’t know this device yet. Is it signed in?"
        case .notAdding: "First choose “Add a device” there, in Settings."
        case .keyRefused: "The other computer refused this device’s key."
        case .pinChanged: "Your PIN changed. Open it once with \(Biometric.name)."
        case .noPINThere: "Your PIN isn’t there yet. Use \(Biometric.name) once."
        case .pinLocked: "Too many wrong PINs. Open it with \(Biometric.name)."
        case .tookTooLong: "Took too long. Nothing was opened."
        case .otherVersion: "Different versions of Tiptop. Update both."
        case .broken: "The connection was changed or broken. Nothing was opened."
        case .endedTooSoon: "The connection ended too soon."
        case .cannotAsk: "Couldn’t ask for \(Biometric.name)."
        case .ownKey: "Couldn’t use this device’s key. Restart this device."
        case .notSaved: "Couldn’t save this. Try again."
        case .failed: "Something went wrong."
        case .noPicture: "It couldn’t show its screen."
        case .pictureNotAllowed: "It may not show its screen. Allow it there."
        case .ended: "The connection ended."
        case .stoppedAnswering: "It stopped answering."
        case .unused: "Closed. Nobody was using it."
        }
    }

    /// Whether the button says "Try again". Otherwise it says what it always does.
    public var canTryAgain: Bool {
        switch self {
        case .alreadyKnown, .notSaved, .unused: false
        default: true
        }
    }

    /// What ended an attempt to open. Not for an attempt that the person called off: there is nothing to say about that.
    public init(_ error: any Error) {
        self = switch error {
        case let error as AuthError:
            switch error {
            case .hostNotGenuine: .notProved
            case .hostChanged: .otherOne
            case .alreadyKnown: .alreadyKnown
            case .otherHost: .otherAnswered
            case .pinDiffers: .pinChanged
            case .denied(.unknownDevice): .notSignedInThere
            case .denied(.pairingClosed): .notAdding
            case .denied(.declined): .saidNo
            case .denied(.badSignature): .keyRefused
            case .denied(.pinNotSet): .noPINThere
            case .denied(.pinLocked): .pinLocked
            case .timedOut: .tookTooLong
            case .codeRejected, .wasVisit: .failed
            }
        case StreamError.unreachable: .noAnswer
        case StreamError.refused: .notRunning
        case StreamError.closed, is NWError: .endedTooSoon
        case ChannelError.wrongVersion: .otherVersion
        case is ChannelError, is DecodingError: .broken
        case AccountError.offline: .noInternet
        case AccountError.busy: .tooManyTries
        case is LAError: .cannotAsk
        case is IdentityError: .ownKey
        case is ListError, is CocoaError, is POSIXError: .notSaved
        default: .failed
        }
    }
}

public extension Error {
    /// Which case it was, where people read a sentence. Only of these three: others may carry what the other side sent.
    var forLog: String {
        self is AuthError || self is StreamError || self is ChannelError ? String(describing: self) : localizedDescription
    }
}
