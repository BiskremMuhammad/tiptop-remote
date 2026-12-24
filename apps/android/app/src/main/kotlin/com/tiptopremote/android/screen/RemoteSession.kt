package com.tiptopremote.android.screen

import android.os.SystemClock
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.tiptopremote.android.Settings
import com.tiptopremote.engine.FileProgress
import java.util.concurrent.atomic.AtomicInteger
import kotlin.math.roundToInt
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/** One open computer. Leaving ends it; opening again asks again. */
class RemoteSession(private val settings: Settings, private val scope: CoroutineScope, private val onEnd: (RemoteSession, String?) -> Unit) : Computer.Listener {
    lateinit var computer: Computer; private set
    lateinit var keys: KeySender; private set

    var hasPicture by mutableStateOf(false); private set
    var size by mutableStateOf<Pair<Int, Int>?>(null); private set
    /** "60 fps · 4 ms" */
    var status by mutableStateOf(""); private set
    val files = SharedFiles(this, scope)
    /** Set while the clipboard is shared. */
    var received: ((String) -> Unit)? = null

    private val frames = AtomicInteger()
    @Volatile private var roundTrip: Double? = null
    private var touched = SystemClock.elapsedRealtime()
    private var clock: Job? = null
    var isOver = false; private set
    /** Why it ended, when it wasn't the person. */
    var reason: String? = null; private set

    /** Not in the constructor: the engine wants to know whom to tell before there is a computer. */
    fun start(computer: Computer) {
        this.computer = computer
        if (isOver) return computer.leave()   // it ended before it began
        keys = KeySender(computer) { settings.altIsCommand }
        touch()
        clock = scope.launch {
            while (true) {
                delay(1000)
                status = roundTrip?.let { "${frames.getAndSet(0)} fps · ${it.roundToInt()} ms" }.orEmpty()
                val minutes = settings.idleMinutes
                // A big file may take longer than the person stays.
                if (minutes > 0 && !files.isBusy && SystemClock.elapsedRealtime() - touched > minutes * 60_000L) end("Closed, because nobody was using it.")
            }
        }
    }

    /** Someone is there. */
    fun touch() { touched = SystemClock.elapsedRealtime() }

    fun leave() = end(null)

    private fun end(why: String?) {
        if (isOver) return
        isOver = true
        clock?.cancel()
        if (::keys.isInitialized) { keys.releaseAll(); computer.leave() }
        reason = why
        onEnd(this, why)
    }

    private fun main(work: () -> Unit) { scope.launch(Dispatchers.Main.immediate) { if (!isOver) work() } }

    override fun size(width: Int, height: Int) = main { size = width to height }
    override fun shown() { frames.incrementAndGet(); if (!hasPicture) main { hasPicture = true } }
    override fun roundTrip(milliseconds: Double) { roundTrip = milliseconds }
    override fun clipboard(text: String) = main { received?.invoke(text) }
    override fun filesCopied(count: Int, name: String) = main { files.copied(count, name) }
    override fun filesMoved(progress: FileProgress) = main { files.moved(progress) }
    override fun ended(why: String?) = main { end(why) }
}
