package com.biskremer.tiptop.screen

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.biskremer.tiptop.engine.Display
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/** The displays of the open computer, as the person sees them. What may be clicked and typed meanwhile is the engine's to decide. */
class SeenDisplays(private val scope: CoroutineScope, private val letGo: () -> Unit, private val sincePiece: () -> Double, private val show: (UInt) -> Boolean) {
    sealed interface Note {
        data class CannotShow(val number: Int) : Note
        data class Gone(val number: Int) : Note
        /** Something was typed before the first click on this display. */
        data object ClickFirst : Note
    }

    /** The person chose another one. */
    var chose: () -> Unit = {}
    private var all by mutableStateOf(emptyList<Display>())
    /** What one can choose from: two or more, or none. */
    val list get() = all.takeIf { it.size > 1 }.orEmpty()
    /** In the picture on the screen. */
    var shown by mutableStateOf<UInt?>(null); private set
    /** Chosen, and not there yet. */
    private var wanted by mutableStateOf<UInt?>(null)
    /** The one on the screen soon, or already. */
    val going get() = wanted ?: shown
    /** The number of the one that is waited for, once that takes longer. */
    var slowNumber by mutableStateOf<Int?>(null); private set
    var note by mutableStateOf<Note?>(null); private set
    private var goneNumber: Int? = null
    private var waiting: Job? = null
    private var leaving: Job? = null

    private fun number(id: UInt?) = (all.indexOfFirst { it.id == id } + 1).takeIf { it > 0 }

    fun choose(id: UInt) {
        val number = number(id) ?: return
        if (id == going) return
        letGo()
        if (!show(id)) return
        chose()
        waiting?.cancel()
        slowNumber = null
        if (note !is Note.Gone) say(null)
        // Back to the one that is there: that ends it.
        if (id == shown) { wanted = null; return }
        wanted = id
        waiting = scope.launch {
            delay(SLOW)
            slowNumber = number
            // Counted from the last piece: a big picture may be on its way over a slow line. But pieces of the old display count too, so not for ever.
            var passed = SLOW
            while (true) {
                val left = minOf(PATIENCE - minOf(passed, (sincePiece() * 1000).toLong()), LONGEST - passed)
                if (left <= 0) break
                delay(left)
                passed += left
            }
            // So that it can't come late, by surprise.
            shown?.let(show)
            fails(number)
        }
    }
    /** Pressed again while it still changes, it goes one further. */
    fun next() { DisplayShapes.next(list, going)?.let { choose(it.id) } }

    fun listed(now: List<Display>) {
        // The list comes again when that one can't be shown.
        val failed = wanted?.let(::number)
        val before = number(shown)
        if (before != null && now.none { it.id == shown }) goneNumber = before
        if (now.any { it.id == shown }) goneNumber = null
        all = now
        // One that is gone can't be asked for, and the next picture says so.
        if (failed != null) { if (now.any { it.id == shown }) { shown?.let(show); fails(failed) } else rest() }
        if (now.size < 2 && note is Note.ClickFirst) say(null)
    }

    fun sees(id: UInt) {
        val isChange = shown != null && shown != id
        shown = id
        // It may be one from before the last wish, or the computer changed by itself. Then the waiting goes on.
        if (id == wanted) rest()
        if (!isChange) return
        say(goneNumber?.let(Note::Gone), 4000)
        goneNumber = null
    }

    fun typedInVain() { if (note !is Note.ClickFirst) say(Note.ClickFirst) }
    /** On the picture. From then on typing goes there. */
    fun clicked() { if (note is Note.ClickFirst) say(null) }
    fun close() = say(null)
    fun stop() { waiting?.cancel(); leaving?.cancel() }

    private fun rest() { waiting?.cancel(); wanted = null; slowNumber = null }
    private fun fails(number: Int) { rest(); say(Note.CannotShow(number), 10_000) }
    /** `time`: how long it stays. Without one until it is closed. */
    private fun say(what: Note?, time: Long? = null) {
        leaving?.cancel()
        note = what
        if (time != null && what != null) leaving = scope.launch { delay(time); note = null }
    }

    private companion object {
        const val SLOW = 1000L
        const val PATIENCE = 5000L
        const val LONGEST = 20_000L
    }
}
