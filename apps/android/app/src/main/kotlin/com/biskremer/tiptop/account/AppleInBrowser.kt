package com.biskremer.tiptop.account

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.withTimeout

/**
 * Apple, in the person's own browser. Apple answers only to our server, whose page leads back here with an App Link. The engine makes the
 * page's address and does the rest: see "Signing in with Apple in a browser" in packages/protocol/ACCOUNT.md.
 *
 * Any app and any web page can send such a link, so only one with this sign-in's own random value counts. All others change nothing.
 * On the main thread. `isAnswer` is the engine's.
 */
class AppleInBrowser(private val patience: Long = TEN_MINUTES, private val isAnswer: (address: String, state: String) -> Boolean) {
    private class Waiting(val state: String) { val answer = CompletableDeferred<String>() }
    private var waiting by mutableStateOf<Waiting?>(null)
    /** The browser has the question. */
    val isAsking get() = waiting != null

    /** The address that led back here. It has no code when the person said no. Cancelled when they changed their mind here, or took too long. */
    suspend fun ask(page: String, state: String, open: suspend (String) -> Unit): String {
        require(page.startsWith("https://")) { "Only web pages" }
        stop()
        val mine = Waiting(state)
        waiting = mine
        try {
            return withTimeout(patience) {
                open(page)
                mine.answer.await()
            }
        } finally { if (waiting === mine) waiting = null }
    }

    /** Somebody opened a link to this app. */
    fun came(address: String) {
        val now = waiting ?: return
        if (isAnswer(address, now.state)) now.answer.complete(address)
    }

    fun stop() { waiting?.answer?.cancel() }

    private companion object { /** As long as the server takes an answer. */ const val TEN_MINUTES = 600_000L }
}
