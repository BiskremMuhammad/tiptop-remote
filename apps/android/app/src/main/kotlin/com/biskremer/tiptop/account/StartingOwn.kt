package com.biskremer.tiptop.account

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.CompletableDeferred

/** What kind of thing went wrong, where a page has words or buttons of its own for it. */
enum class Trouble { MadeAccount, NoNewAccounts, NotDone, /** `Account.problem` says it best. */ Known, Other }

/**
 * "Not your account? Start your own", from the press on that link. It lives as long as the account and not only as long as a page of
 * Android's, because the sign-in goes on when the phone is turned. On the main thread.
 */
class StartingOwn {
    /** Its page is shown, and nothing of the other account is: no six digits come up over it. */
    var isOpen by mutableStateOf(false); private set
    var isWorking by mutableStateOf(false); private set
    /** The server refused the sign-in, because somebody there had said yes. This device is off that list again, and the person has to sign in a second time. */
    var isOnceMore by mutableStateOf(false); private set
    /** Why there is no button any more. The link to the page goes too, except after `MadeAccount`. */
    var end by mutableStateOf<Trouble?>(null); private set
    private var press by mutableStateOf<CompletableDeferred<Unit>?>(null)
    private var hasAsked = false

    /** The second sign-in waits for the button. No page of Google or Apple opens by itself. */
    val waitsForPress get() = press != null
    val canLeave get() = !isWorking || waitsForPress

    fun open() { isOpen = true; isOnceMore = false; if (!isWorking) hasAsked = false }
    fun back() {
        isOpen = false; isOnceMore = false; press?.cancel()
        // They picked another account at Google than before. With the first one it still works, so the link stays.
        if (end == Trouble.MadeAccount) end = null
    }
    fun goOn() { press?.complete(Unit) }
    /** It wasn't certain that this device is off that list. Before they signed in at all there is nothing to tell. */
    fun wasUnsure() { isOnceMore = hasAsked }
    /** This device doesn't wait at the account any more. The next one it waits at has nothing to do with this. */
    fun left() { isOpen = false; isOnceMore = false; end = null }

    suspend fun run(trouble: () -> Trouble?, work: suspend () -> Unit) {
        if (isWorking) return
        isWorking = true; isOnceMore = false; hasAsked = false
        try {
            work()
            if (isOpen) end = trouble()?.takeIf { it == Trouble.MadeAccount || it == Trouble.NoNewAccounts || it == Trouble.NotDone }
        } finally { isWorking = false }
    }

    /** Before each sign-in. Cancelled when they go back instead. */
    suspend fun beforeAsking() {
        if (!hasAsked) { hasAsked = true; return }
        val mine = CompletableDeferred<Unit>()
        press = mine; isOnceMore = true
        try { mine.await() } finally { press = null }
        isOnceMore = false
    }
}
