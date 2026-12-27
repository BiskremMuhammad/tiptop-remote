package com.biskremer.tiptop.account

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue

/** What kind of thing went wrong, where a page has words or buttons of its own for it. */
enum class Trouble {
    MadeAccount, NoNewAccounts, NotDone,
    /** The server didn't take this one sign-in, and another one may work. `Account.problem` says it best, as it does for the next. */
    Refused,
    /** Offline, or something on this device. */
    Known,
    Other;

    /** Then the server has said no, and this device is where it was. */
    val isAnswer get() = this != Known && this != Other
    /** Trying again doesn't help. */
    val isFinal get() = isAnswer && this != Refused
}

/** What the page says about the account that this device was on. `PairsStay`: computers were paired by hand, and that ends with the next press. */
enum class Left { NoPairs, PairsStay, PairsGone }

/** The account that isn't theirs had added this device, so it goes on with new keys. `hadPairs`: computers were paired by hand, and only know the old ones. */
class AsNew(val notMine: String, val provider: String, val hadPairs: Boolean)

/**
 * "Not your account? Start your own", from the press on that link. It lives as long as the account and not only as long as a page of
 * Android's, because the sign-in goes on when the phone is turned. On the main thread.
 */
class StartingOwn(asNew: AsNew? = null) {
    /** Then this device is signed out, and the page stays all the same. */
    var asNew by mutableStateOf(asNew); private set
    /** Its page is shown, and nothing of the other account is: no six digits come up over it. */
    var isOpen by mutableStateOf(asNew != null); private set
    var isWorking by mutableStateOf(false); private set
    /** The old keys go, and the app begins again with new ones. */
    var isRenewing by mutableStateOf(false); private set
    /** Why there is no button any more. Whether the link to this page stays is only for the server to say: `Account.canStartOwn`. */
    var end by mutableStateOf<Trouble?>(null); private set
    /** They pressed the button, and the old keys went for that. So the sign-in opens without another press, once. */
    private var goesOn = asNew != null
    private var hasAnswered = false
    private var wasOwnerAsked = false

    val canLeave get() = !isWorking && !isRenewing

    fun open() { isOpen = true; end = null }
    fun back() { isOpen = false; end = null; asNew = null }
    /** Only when they pressed the button: it ends what was paired by hand, and the page has said so. */
    fun renews() { isRenewing = true }
    fun takeGoesOn() = goesOn.also { goesOn = false }
    /** Google or Apple said who this is. */
    fun answered() { hasAnswered = true }
    /** For the biometric that starts an account. */
    fun ownerAsked() { wasOwnerAsked = true }

    /** Once this device is somewhere else the page has done its work. */
    fun phaseIs(phase: Account.Phase) {
        val isDone = if (asNew == null) phase !is Account.Phase.Waiting else phase is Account.Phase.Waiting || phase == Account.Phase.Active
        if (isDone) back()
    }

    suspend fun run(trouble: () -> Trouble?, work: suspend () -> Unit) {
        if (!canLeave) return
        isWorking = true; hasAnswered = false; wasOwnerAsked = false
        try {
            work()
            val why = trouble()
            // From here nobody knows where the server has this device, or it has left already. The first page says what there is to say.
            val isOut = if (why == null) wasOwnerAsked else hasAnswered && !why.isAnswer
            if (asNew != null && isOut) back() else if (isOpen) end = why?.takeIf { it.isFinal }
        } finally { isWorking = false }
    }
}
