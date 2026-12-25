package com.biskremer.tiptop.screen

import android.view.Surface
import com.biskremer.tiptop.engine.EngineException
import com.biskremer.tiptop.engine.FileProgress
import com.biskremer.tiptop.engine.FileState
import com.biskremer.tiptop.engine.PickedFile
import com.biskremer.tiptop.engine.PictureFormat
import com.biskremer.tiptop.engine.Session
import com.biskremer.tiptop.engine.SessionEvents
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.thread
import kotlin.concurrent.withLock

/** Hears from the engine before there is a session to hear about, because opening needs it. `saved`: these files and folders are new here. */
class EngineEvents(private val saved: (List<String>) -> Unit) : SessionEvents {
    private var copied: SharedFiles.Copied? = null
    var listener: Computer.Listener? = null
        @Synchronized get
        @Synchronized set(value) { field = value; copied?.let { value?.filesCopied(it) } }
    @Synchronized override fun filesCopied(id: UInt, count: UInt, name: String) { SharedFiles.Copied(id, count.toInt(), name).let { copied = it; listener?.filesCopied(it) } }
    override fun filesMoved(progress: FileProgress) {
        val state = progress.state
        if (state is FileState.Done && state.places.isNotEmpty()) saved(state.places)
        listener?.filesMoved(progress)
    }
    override fun clipboard(text: String) { listener?.clipboard(text) }
    override fun roundTrip(milliseconds: Double) { listener?.roundTrip(milliseconds) }
    @Volatile var session: Session? = null
    override fun ended() { listener?.ended(whyItEnded(session?.problem())) }
}

/** The person can open it again from where they read this. */
internal fun whyItEnded(problem: EngineException?) = when {
    problem is EngineException.NeedsUpdate -> "Tiptop on that computer needs an update."
    problem is EngineException.NoPicture && !problem.allowed -> "Tiptop isn’t allowed to show that computer’s screen. Allow it there, in Tiptop’s settings."
    problem is EngineException.NoPicture -> "That computer couldn’t show its screen. Try again."
    problem is EngineException.TimedOut -> "That computer stopped answering. Try again."
    else -> "The connection to that computer ended."
}

/** An open computer: the engine's session on one side, the decoder on the other. */
class EngineComputer(private val session: Session, events: EngineEvents, override val listener: Computer.Listener) : Computer {
    override val key = session.host().key
    override val name = session.host().name

    /** Guards what follows: the screen may go away while a picture is on its way to it. */
    private val lock = ReentrantLock()
    private val surfaceCame = lock.newCondition()
    private var surface: Surface? = null
    private var decoder: Decoder? = null
    @Volatile private var isOver = false
    /** The engine ends the session when that takes too long. */
    @Volatile private var hasShown = false

    init {
        events.session = session
        events.listener = listener
        thread(name = "tiptop-pictures") { android.os.Process.setThreadPriority(android.os.Process.THREAD_PRIORITY_DISPLAY); play() }
    }

    private fun play() {
        try {
            while (!isOver) {
                // Taking a picture tells the other computer to send the next, so only when there is room for it. That way nothing ever queues up here.
                val waiting = lock.withLock { while (surface == null && !isOver) surfaceCame.await(); decoder }
                var index = waiting?.awaitRoom()
                val picture = session.nextPicture() ?: return
                lock.withLock {
                    picture.format?.let { format -> index = null; restart(format) }
                    val decoder = decoder
                    if (decoder == null || decoder.hasFailed || (picture.format == null && decoder !== waiting)) {
                        // Without the pictures before it, this one means nothing. Ask for a whole one.
                        if (surface != null) session.restartVideo()
                        this.decoder?.close(); this.decoder = null
                        return@withLock
                    }
                    val place = index ?: decoder.awaitRoom(500)
                    val bytes = session.readPicture()
                    if (place == null || bytes == null || !decoder.feed(place, bytes)) session.restartVideo()
                }
            }
        } catch (_: Exception) {
            if (!isOver) { leave(); listener.ended("This device can’t show that computer’s picture.") }
        }
    }

    private fun restart(format: PictureFormat) {
        decoder?.close()
        decoder = null
        val surface = surface ?: return
        listener.size(format.width.toInt(), format.height.toInt())
        decoder = Decoder(format, surface) {
            if (!hasShown) { hasShown = true; session.shown() }
            listener.shown()
        }
    }

    override fun draw(on: Surface?) = lock.withLock {
        decoder?.close()
        decoder = null
        val isNew = surface != null || on == null
        surface = on
        if (isNew && !isOver) session.restartVideo()
        surfaceCame.signalAll()
    }

    override fun pointer(at: Point) = session.pointer(at.x.toDouble(), at.y.toDouble())
    override fun button(at: Point, button: Int, down: Boolean, clicks: Int, modifiers: Int) = session.button(at.x.toDouble(), at.y.toDouble(), button.toUByte(), down, clicks.toUInt(), modifiers.toUByte())
    override fun scroll(dx: Float, dy: Float, precise: Boolean, modifiers: Int) = session.scroll(dx.toDouble(), dy.toDouble(), precise, modifiers.toUByte())
    override fun key(usage: Int, down: Boolean, isRepeat: Boolean, modifiers: Int) = session.key(usage.toUShort(), down, isRepeat, modifiers.toUByte())
    override fun text(typed: String) = session.typeText(typed)
    override fun releaseAll() = session.releaseAll()
    override fun sendClipboard(text: String) { session.sendClipboard(text) }
    override fun send(files: List<PickedFile>) = session.sendFiles(files)
    override fun fetchFiles(id: UInt) = session.fetchFiles(id)
    override fun stopFiles(id: UInt) = session.stopFiles(id)

    override fun leave() {
        if (isOver) return
        isOver = true
        session.leave()
        lock.withLock { decoder?.close(); decoder = null; surface = null; surfaceCame.signalAll() }
    }
}
