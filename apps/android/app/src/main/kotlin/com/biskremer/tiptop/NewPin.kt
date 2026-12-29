package com.biskremer.tiptop

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.biskremer.tiptop.engine.EngineException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull

/**
 * What the row "Your PIN" does: the owner is asked once, then types the new PIN twice. Someone holding an unlocked phone must not be
 * able to give themselves a PIN. `scope` is the page's: leaving it ends this, and what was typed is gone.
 */
class NewPin(private val scope: CoroutineScope, private val change: suspend () -> Opener.PinChange, private val typing: (Boolean) -> Unit) {
    enum class Step { Idle, First, Again, Saving }

    var step by mutableStateOf(Step.Idle); private set
    /** Empty when there is nothing to say. */
    var note by mutableStateOf(""); private set
    private var job: Job? = null
    /** Keeps nothing: what nobody waits for is dropped. */
    private val pins = Channel<String>()

    fun start() {
        if (job?.isActive == true) return
        note = ""
        job = scope.launch {
            val yes = try { change() } catch (error: CancellationException) { throw error } catch (_: Exception) { return@launch }
            try {
                // Only so that the row goes back by itself. The engine decides whether it is too late.
                withTimeoutOrNull(LASTS) { ask(yes) } ?: run { note = "" }
            } finally { yes.end(); go(Step.Idle) }
        }
    }
    fun cancel() { note = ""; job?.cancel() }
    fun typed(pin: String) { pins.trySend(pin) }

    private suspend fun ask(change: Opener.PinChange) {
        while (true) {
            go(Step.First)
            val first = pins.receive()
            go(Step.Again)
            if (pins.receive() == first) { go(Step.Saving); note = save(change, first); return }
            note = "Those didn’t match. Try again."
        }
    }

    private suspend fun save(change: Opener.PinChange, pin: String) = try {
        change.save(pin)
        "Saved. Each computer gets it the next time you open it with your fingerprint or face."
    } catch (error: CancellationException) { throw error } catch (_: EngineException.TimedOut) { "" } catch (_: Exception) { OpeningProblem.NotSaved.words }

    private fun go(next: Step) { step = next; typing(next == Step.First || next == Step.Again) }

    companion object { const val LASTS = 5 * 60_000L }
}
