package com.biskremer.tiptop.screen

import android.view.Surface
import com.biskremer.tiptop.OpeningProblem
import com.biskremer.tiptop.engine.Display
import com.biskremer.tiptop.engine.FileProgress
import com.biskremer.tiptop.engine.FileState
import com.biskremer.tiptop.engine.PickedFile
import com.biskremer.tiptop.engine.PictureFormat
import com.biskremer.tiptop.engine.SessionEvents
import com.biskremer.tiptop.engine.SessionInterface
import com.biskremer.tiptop.engine.SmallPicture
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.thread
import kotlin.concurrent.withLock

/** Hears from the engine before there is a session to hear about, because opening needs it. `saved`: these files and folders are new here. */
class EngineEvents(private val saved: (List<String>) -> Unit) : SessionEvents {
    private var copied: SharedFiles.Copied? = null
    private var list: List<Display>? = null
    var listener: Computer.Listener? = null
        @Synchronized get
        @Synchronized set(value) { field = value; copied?.let { value?.filesCopied(it) }; list?.let { value?.displays(it) } }
    @Synchronized override fun displays(displays: List<Display>) { list = displays; listener?.displays(displays) }
    @Synchronized override fun filesCopied(id: UInt, count: UInt, name: String) { SharedFiles.Copied(id, count.toInt(), name).let { copied = it; listener?.filesCopied(it) } }
    override fun preview(display: UInt, picture: SmallPicture?) { listener?.preview(display, picture) }
    override fun filesMoved(progress: FileProgress) {
        val state = progress.state
        if (state is FileState.Done && state.places.isNotEmpty()) saved(state.places)
        listener?.filesMoved(progress)
    }
    override fun clipboard(text: String) { listener?.clipboard(text) }
    override fun roundTrip(milliseconds: Double) { listener?.roundTrip(milliseconds) }
    @Volatile var session: SessionInterface? = null
    override fun ended() { listener?.ended(OpeningProblem.ofEnd(session?.problem())) }
}

/** An open computer: the engine's session on one side, the decoder on the other. */
class EngineComputer(
    private val session: SessionInterface, events: EngineEvents, override val listener: Computer.Listener,
    private val make: (PictureFormat, Surface, coming: () -> Unit, shown: () -> Unit, failed: () -> Unit) -> PictureDecoder = ::Decoder,
) : Computer {
    override val key = session.host().key
    override val name = session.host().name
    override val way get() = Computer.Way(session.host().system, session.isDirect())

    /** Guards what follows: the screen may go away while a picture is on its way to it. */
    private val lock = ReentrantLock()
    private val surfaceCame = lock.newCondition()
    private var surface: Surface? = null
    private var hadSurface = false
    private var decoder: PictureDecoder? = null
    /** What comes at the moment. A computer may change it in the middle. */
    private var isHevc = false
    private var format: PictureFormat? = null
    /** Which display the decoder gets. Each has a decoder of its own, so that what comes out surely belongs to it. */
    private var display: UInt? = null
    @Volatile private var seen: UInt? = null
    /** Since when HEVC isn't wanted any more, because this device can't cope with it. */
    private var gaveUp: Long? = null
    /** In a row, with nothing on the screen in between. */
    @Volatile private var failures = 0
    @Volatile private var hasShownHevc = false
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
                    if (decoder?.hasFailed == true) failed()
                    val isOther = picture.isKeyframe && picture.display != display
                    if (picture.isKeyframe) display = picture.display
                    // Between two equally big displays the engine says no format: the last one still counts.
                    val fresh = picture.format ?: format.takeIf { isOther }
                    if (fresh != null) { index = null; restart(fresh) }
                    if (isHevc) gaveUp?.let { since ->
                        // Still the old kind: the other computer doesn't know another.
                        check(System.nanoTime() - since < PATIENCE) { "nothing but HEVC" }
                        return@withLock
                    }
                    val decoder = decoder
                    if (decoder == null || (fresh == null && decoder !== waiting)) {
                        // Without the pictures before it, this one means nothing. Ask for a whole one.
                        if (surface != null) session.restartVideo()
                        this.decoder?.close(); this.decoder = null
                        return@withLock
                    }
                    val place = index ?: decoder.awaitRoom(500)
                    val bytes = session.readPicture()
                    val isTaken = try { place != null && bytes != null && decoder.feed(place, bytes) } catch (_: IllegalStateException) { failed(); false }
                    if (!isTaken && !(isHevc && gaveUp != null)) session.restartVideo()
                }
            }
        } catch (_: Exception) {
            if (!isOver) { leave(); listener.ended(OpeningProblem.Failed) }
        }
    }

    private fun restart(format: PictureFormat) {
        decoder?.close()
        decoder = null
        this.format = format
        isHevc = format.codec == "hevc"
        if (isHevc && gaveUp != null) return
        val surface = surface ?: return
        val display = display
        // The old picture keeps its size until the new one is there.
        val isChange = display != null && seen != null && display != seen
        if (!isChange) listener.size(format.width.toInt(), format.height.toInt())
        val isHevc = isHevc
        val coming = { if (isChange && display != seen) listener.cover() }
        val shown = {
            if (display != null && display != seen) {
                seen = display
                session.seen(display)
                if (isChange) listener.size(format.width.toInt(), format.height.toInt())
                listener.sees(display)
            }
            failures = 0
            if (isHevc) hasShownHevc = true
            if (!hasShown) { hasShown = true; session.shown() }
            listener.shown()
        }
        // On a still screen no other picture comes by itself, and only with one does the failure count.
        try { decoder = make(format, surface, coming, shown) { session.restartVideo() } } catch (error: Exception) { if (isHevc) onlyH264() else throw error }
    }

    /** The same rule as in the Windows viewer. Each try takes a whole picture, which can be long on a slow network, and an HEVC that
     *  never showed anything may just not work here. */
    private fun failed() {
        decoder?.close()
        decoder = null
        failures += 1
        val tries = if (isHevc && !hasShownHevc) 1 else 5
        if (failures <= tries) return
        check(isHevc) { "H.264 fails too" }
        onlyH264()
    }

    /** Only once: from here on nothing in HEVC is even tried. */
    private fun onlyH264() {
        gaveUp = System.nanoTime()
        failures = 0
        session.showOnlyH264()
    }

    override fun draw(on: Surface?) = lock.withLock {
        decoder?.close()
        decoder = null
        surface = on
        // Not for the first one: its picture may be waiting already. Nor when it goes: what comes then has nowhere to go, and on a
        // still screen no other one follows.
        if (on != null && hadSurface && !isOver) session.restartVideo()
        if (on != null) hadSurface = true
        surfaceCame.signalAll()
    }

    override fun pointer(at: Point) = session.pointer(at.x.toDouble(), at.y.toDouble())
    override fun button(at: Point, button: Int, down: Boolean, clicks: Int, modifiers: Int) = session.button(at.x.toDouble(), at.y.toDouble(), button.toUByte(), down, clicks.toUInt(), modifiers.toUByte())
    override fun scroll(dx: Float, dy: Float, precise: Boolean, modifiers: Int) = session.scroll(dx.toDouble(), dy.toDouble(), precise, modifiers.toUByte())
    override fun showDisplay(id: UInt) = session.showDisplay(id)
    override fun showPreviews(on: Boolean) = session.showPreviews(on)
    override val typingWaits get() = session.typingWaits()
    override val secondsSincePiece get() = session.secondsSincePiece()
    private fun inVain() { if (typingWaits) listener.typedInVain() }
    override fun key(usage: Int, down: Boolean, isRepeat: Boolean, modifiers: Int) { if (down && Usages.modifier(usage) == 0) inVain(); session.key(usage.toUShort(), down, isRepeat, modifiers.toUByte()) }
    override fun text(typed: String) { inVain(); session.typeText(typed) }
    override fun releaseAll() = session.releaseAll()
    override fun sendClipboard(text: String) = session.sendClipboard(text)
    override fun send(files: List<PickedFile>) = session.sendFiles(files)
    override fun fetchFiles(id: UInt) = session.fetchFiles(id)
    override fun stopFiles(id: UInt) = session.stopFiles(id)

    override fun leave() {
        if (isOver) return
        isOver = true
        session.leave()
        lock.withLock { decoder?.close(); decoder = null; surface = null; surfaceCame.signalAll() }
    }

    private companion object {
        /** In nanoseconds, how long HEVC may still come after asking for H.264. */
        const val PATIENCE = 15_000_000_000
    }
}
