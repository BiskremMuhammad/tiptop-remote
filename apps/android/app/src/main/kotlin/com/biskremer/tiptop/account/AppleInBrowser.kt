package com.biskremer.tiptop.account

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.TimeoutCancellationException
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withTimeout

/**
 * Apple, in the person's own browser. Apple answers only to our server, whose page leads back here with an App Link. The engine makes the
 * page's address and does the rest: see "Signing in with Apple in a browser" in packages/protocol/ACCOUNT.md.
 *
 * Any app and any web page can send such a link, so only one with this sign-in's own random value counts. All others change nothing.
 * On the main thread. `isAnswer` is the engine's.
 */
class AppleInBrowser(private val patience: Long = TEN_MINUTES, private val isAnswer: (address: String, state: String) -> Boolean) {
    private class Waiting(val page: String, val state: String) { val answer = CompletableDeferred<String>(); var isOpened = false }
    class NoBrowser(message: String) : Exception(message)
    /** The browser never opens from behind the app's lock. */
    var untilUnlocked: suspend () -> Unit = {}
    private var waiting by mutableStateOf<Waiting?>(null)
    /** The browser has the question. */
    val isAsking get() = waiting != null
    /** What went wrong here. The engine only hears that it did. */
    var problem by mutableStateOf<String?>(null); private set
    fun problemSeen() { problem = null }

    /** A link came that nobody waits for: the app was ended while the browser was in front. Any app can send one, so all it ever does is show a sentence. */
    var isLate by mutableStateOf(false); private set
    fun lateSeen() { isLate = false }

    /** The address that led back here. It has no code when the person said no. Cancelled when they changed their mind here, or took too long. */
    suspend fun ask(page: String, state: String, open: (String) -> Unit): String {
        require(page.startsWith("https://")) { "Only web pages" }
        stop()
        lateSeen()
        val mine = Waiting(page, state)
        waiting = mine
        try {
            return withTimeout(patience) {
                untilUnlocked()
                // Stopped meanwhile: then no page may open any more.
                mine.answer.ensureActive()
                open(page)
                mine.isOpened = true
                mine.answer.await()
            }
        } catch (late: TimeoutCancellationException) { problem = "That took too long. Try again."; throw late }
        catch (none: NoBrowser) { problem = none.message; throw none }
        finally { if (waiting === mine) waiting = null }
    }

    /** For who closed the page or can't find it any more. It is the same try, so an answer from either page counts, once. */
    fun openAgain(open: (String) -> Unit) {
        val now = waiting?.takeIf { it.isOpened } ?: return
        try { open(now.page) } catch (error: Exception) { now.answer.completeExceptionally(error) }
    }

    /** Somebody opened a link to this app. Not `isNew`: Android only made the app's page again, with its old link. */
    fun came(address: String, isNew: Boolean) {
        val now = waiting
        if (now == null) { if (isNew) isLate = true } else if (isAnswer(address, now.state)) now.answer.complete(address)
    }

    fun stop() { waiting?.answer?.cancel() }

    private companion object { /** As long as the server takes an answer. */ const val TEN_MINUTES = 600_000L }
}
