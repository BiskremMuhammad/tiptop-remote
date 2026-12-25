package com.biskremer.tiptop.security

import java.util.UUID
import kotlinx.coroutines.CompletableDeferred

/**
 * Android's own page for the device's PIN, up to Android 10. Its answer doesn't say which question it belongs to, so each question has a name.
 * A late yes to an old one is a yes to nothing. The name is random, because Android keeps answers longer than this process lives.
 */
class PasscodePage {
    private class Waiting(val name: String) { val answer = CompletableDeferred<Boolean>() }
    private var waiting: Waiting? = null
    /** The question without an answer yet. */
    val name get() = waiting?.name

    suspend fun ask(open: (name: String) -> Unit): Boolean {
        val mine = Waiting(UUID.randomUUID().toString())
        waiting = mine
        try {
            open(mine.name)
            return mine.answer.await()
        } finally { if (waiting === mine) waiting = null }
    }

    fun answered(name: String, isRight: Boolean) { waiting?.takeIf { it.name == name }?.answer?.complete(isRight) }
}
