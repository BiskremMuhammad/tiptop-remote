package com.biskremer.tiptop

import com.biskremer.tiptop.engine.DenialReason
import com.biskremer.tiptop.engine.EngineException
import com.biskremer.tiptop.engine.PlatformException

/** What the system's question is called in a sentence. */
internal const val BIOMETRIC = "fingerprint or face"

/**
 * Why a computer didn't open, or closed by itself. The same cases and the same words as on the Mac and the iPhone, in `OpeningProblem.swift`.
 * They stand where "Ready" stands, with the computer's name above them. At most ten words, and never a text from the system.
 * Two are said by the computer's name instead: that it is no longer paired, and that a PIN was wrong.
 */
enum class OpeningProblem(val words: String, /** Whether the button says "Try again". Otherwise it says what it always does. */ val canTryAgain: Boolean = true) {
    // It couldn't be reached.
    NoAnswer("Didn’t answer. Is it awake?"),
    NotRunning("Tiptop isn’t running there. Open it."),
    NoInternet("No internet. Your network still works."),
    TooManyTries("Too many tries. Wait a minute."),
    // It isn't the one that was meant. The first is longer than the others, and it stays word for word.
    NotProved("That computer couldn't prove who it is, so it was not opened."),
    OtherOne("This isn’t the computer you paired with. Not opened."),
    OtherAnswered("A different computer answered. Nothing was paired."),
    AlreadyKnown("Already on your list. Open it there.", canTryAgain = false),
    // It said no.
    SaidNo("The other computer said no."),
    NotSignedInThere("Doesn’t know this device yet. Is it signed in?"),
    NotAdding("First choose “Add a device” there, in Settings."),
    KeyRefused("The other computer refused this device’s key."),
    PinChanged("Your PIN changed. Open it once with $BIOMETRIC."),
    NoPinThere("Your PIN isn’t there yet. Use $BIOMETRIC once."),
    PinLocked("Too many wrong PINs. Open it with $BIOMETRIC."),
    // Something on the way, or on this device.
    TookTooLong("Took too long. Nothing was opened."),
    OtherVersion("Different versions of Tiptop. Update both."),
    Broken("The connection was changed or broken. Nothing was opened."),
    EndedTooSoon("The connection ended too soon."),
    CannotAsk("Couldn’t ask for $BIOMETRIC."),
    OwnKey("Couldn’t use this device’s key. Restart this device."),
    NotSaved("Couldn’t save this. Try again.", canTryAgain = false),
    Failed("Something went wrong."),
    // It was open.
    NoPicture("It couldn’t show its screen."),
    PictureNotAllowed("It may not show its screen. Allow it there."),
    Ended("The connection ended."),
    StoppedAnswering("It stopped answering."),
    Unused("Closed. Nobody was using it.", canTryAgain = false);

    /** For what fails on this device while the engine waits for it. The engine gives it back as it was, and [of] finds the case in it. `detail` is never shown. */
    fun thrown(detail: String?) = PlatformException.Failed("$name: $detail")

    companion object {
        /** What ended an attempt to open. Not for an attempt that the person called off: there is nothing to say about that. */
        fun of(error: Exception): OpeningProblem = when (error) {
            is EngineException.Unreachable, is EngineException.Away -> NoAnswer
            is EngineException.NotRunning -> NotRunning
            is EngineException.Closed -> EndedTooSoon
            is EngineException.NeedsUpdate, is EngineException.WrongVersion -> OtherVersion
            is EngineException.TimedOut -> TookTooLong
            is EngineException.NotTiptop, is EngineException.Broken -> Broken
            is EngineException.HostNotGenuine -> NotProved
            is EngineException.HostChanged -> OtherOne
            is EngineException.AlreadyKnown -> AlreadyKnown
            is EngineException.OtherHost -> OtherAnswered
            is EngineException.PinDiffers -> PinChanged
            is EngineException.NoPicture -> if (error.allowed) NoPicture else PictureNotAllowed
            is EngineException.Denied -> when (error.reason) {
                DenialReason.UNKNOWN_DEVICE -> NotSignedInThere
                DenialReason.PAIRING_CLOSED -> NotAdding
                DenialReason.DECLINED -> SaidNo
                DenialReason.BAD_SIGNATURE -> KeyRefused
                DenialReason.PIN_NOT_SET -> NoPinThere
                DenialReason.PIN_LOCKED -> PinLocked
            }
            is EngineException.Platform -> named(error.why)
            else -> Failed
        }

        /** The case in what [thrown] made. Anything else came from the system. */
        fun named(why: String) = entries.find { why.startsWith("${it.name}: ") } ?: Failed

        /** What closed one that was open. */
        fun ofEnd(error: EngineException?): OpeningProblem = when (error) {
            is EngineException.NeedsUpdate, is EngineException.NoPicture -> of(error)
            is EngineException.TimedOut -> StoppedAnswering
            else -> Ended
        }
    }
}
