package com.biskremer.tiptop.screen

import android.os.SystemClock
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.biskremer.tiptop.WeeklyNote
import com.biskremer.tiptop.engine.FileProblem
import com.biskremer.tiptop.engine.FileProgress
import com.biskremer.tiptop.engine.FileState
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** Files to and from the open computer, as the person sees them. */
class SharedFiles(private val session: RemoteSession, private val scope: CoroutineScope) {
    /** What is moving now. */
    var moving by mutableStateOf(emptyList<FileProgress>()); private set
    /** How the last one ended. Goes away by itself, like `note`. */
    var ended by mutableStateOf<FileProgress?>(null); private set
    /** Something else to say about files. */
    var note by mutableStateOf<String?>(null); private set
    /** How many files are being fetched from wherever they are, maybe from the internet. */
    var preparing by mutableStateOf(0); private set
    /** Files copied over there that can be saved here. */
    var copied by mutableStateOf<Copied?>(null); private set
    /** That offer was neither saved nor replaced yet. */
    var isNew by mutableStateOf(false); private set
    /** The offer is new enough to be said over the picture. */
    var isSaid by mutableStateOf(false); private set
    /** The person wants files and was told to copy them over there. */
    var isAwaited by mutableStateOf(false); private set
    /** Asked for last. The other computer offers the same again at once, and that is no news. The same rule as `FileOffers.swift`. */
    private var saved: Copied? = null
    private var lastMoved = 0L

    /** `name`: of the first. */
    data class Copied(val id: UInt, val count: Int, val name: String)

    val computer get() = session.computer.name
    /** Something is really moving. A transfer that hangs doesn't keep the computer open. */
    val isBusy get() = preparing > 0 || (moving.isNotEmpty() && SystemClock.elapsedRealtime() - lastMoved < 60_000)
    /** Picking files closes the computer for a moment, and that would end a transfer. */
    val isFree get() = preparing == 0 && moving.isEmpty()

    fun send(files: List<Picked>) {
        scope.launch {
            preparing += files.size
            val ready = try { withContext(Dispatchers.IO) { files.mapNotNull { it.prepare() } } } finally { preparing -= files.size }
            val missing = files.size - ready.size
            if (missing > 0) say(if (missing == 1) "One file couldn’t be read, so it wasn’t sent." else "$missing files couldn’t be read, so they weren’t sent.")
            if (session.isOver) ready.forEach { it.content.finished() } else if (ready.isNotEmpty()) session.computer.send(ready)
        }
    }

    /** What was said about the last ones would hide how to do it. */
    fun ask() { ended = null; note = null; isAwaited = true }
    fun dontAsk() { isAwaited = false }

    /** `what`: as the button said. Something else may have been copied since. */
    fun save(what: Copied) {
        if (copied == what) { copied = null; isNew = false; isSaid = false }
        saved = what
        session.computer.fetchFiles(what.id)
    }
    fun stop(id: UInt) = session.computer.stopFiles(id)

    private fun say(text: String) {
        note = text
        scope.launch { delay(SHOWN_FOR); if (note == text) note = null }
    }

    fun copied(now: Copied) {
        val isAgain = saved?.let { it.count == now.count && it.name == now.name } == true
        if (!isAgain) saved = null
        copied = now.takeIf { it.count > 0 }
        isNew = copied != null && !isAgain
        isSaid = isNew
        if (!isNew) return
        isAwaited = false
        scope.launch { delay(SHOWN_FOR); if (copied == now) isSaid = false }
    }

    fun moved(now: FileProgress) {
        lastMoved = SystemClock.elapsedRealtime()
        val others = moving.filter { it.id != now.id }
        val state = now.state
        if (state !is FileState.Stopped) session.used?.invoke(WeeklyNote.Use.Files)
        moving = if (state is FileState.Moving) (others + now).sortedBy { it.id } else others
        // Whoever pressed Stop knows.
        if (state is FileState.Moving || (state is FileState.Stopped && state.why in listOf(FileProblem.CANCELLED, FileProblem.DISCONNECTED))) return
        ended = now
        scope.launch { delay(SHOWN_FOR); if (ended === now) ended = null }
    }

    companion object {
        private const val SHOWN_FOR = 8000L

        /** The same words as on the Mac. */
        fun explain(why: FileProblem) = when (why) {
            FileProblem.CANCELLED -> "Stopped."
            FileProblem.NO_SPACE -> "There isn’t enough free space."
            FileProblem.CHANGED -> "A file changed while it was on its way. Nothing was saved. Try again."
            FileProblem.TOO_MANY -> "That’s more than 10,000 files. Send fewer at a time."
            FileProblem.IS_APP -> "Mac apps can’t be sent as they are. Compress it there first, then save the zip file."
            FileProblem.NEEDS_UPDATE -> "Update Tiptop on the other computer to send files."
            FileProblem.STALLED -> "The other computer stopped answering. Nothing was saved."
            FileProblem.DISCONNECTED -> "The connection ended first. Nothing was saved."
            FileProblem.FAILED -> "Something went wrong. Nothing was saved."
        }
    }
}
