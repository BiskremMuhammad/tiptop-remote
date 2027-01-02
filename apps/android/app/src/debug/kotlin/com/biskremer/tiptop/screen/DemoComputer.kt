package com.biskremer.tiptop.screen

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Rect
import android.util.Log
import android.view.Surface
import androidx.core.graphics.createBitmap
import com.biskremer.tiptop.engine.Display
import com.biskremer.tiptop.engine.FileProblem
import com.biskremer.tiptop.engine.FileProgress
import com.biskremer.tiptop.engine.FileState
import com.biskremer.tiptop.engine.PickedFile
import com.biskremer.tiptop.engine.SmallPicture
import java.nio.ByteBuffer
import kotlin.concurrent.thread
import kotlin.math.sin

/** Slow warm bands, enough to see that the picture is alive, and a light square wherever the pointer is. What it gets is in the log. */
class DemoComputer(override val key: ByteArray, override val name: String, override val listener: Computer.Listener) : Computer {
    @Volatile private var pointer = Point(0.5f, 0.5f)
    @Volatile private var isDown = false
    private var painter: Thread? = null
    @Volatile private var surface: Surface? = null

    override fun draw(on: Surface?) {
        surface = null
        painter?.join()
        surface = on ?: return
        if (displays > 1) {
            listener.displays(ALL.take(displays))
            listener.sees(display)
        }
        tellSize()
        if (copiesFiles) listener.filesCopied(SharedFiles.Copied(2u, 1, COPIED))
        painter = thread(name = "demo") {
            var time = 0f
            while (surface === on) {
                val canvas = try { on.lockHardwareCanvas() } catch (_: Exception) { return@thread }
                paint(canvas, time, display)
                on.unlockCanvasAndPost(canvas)
                time += 0.02f
                listener.shown()
                listener.roundTrip(if (isSlow) 250.0 else 3.2)
                Thread.sleep(16)
            }
        }
    }

    private fun tellSize() = ALL.first { it.id == display }.let { if (displays > 1) listener.size(it.width.toInt(), it.height.toInt()) else listener.size(still?.width ?: WIDTH, still?.height ?: HEIGHT) }
    /** In the picture, and where the last click went. */
    @Volatile private var display = 1u
    @Volatile private var clicked = 1u
    @Volatile private var asked = 1u
    override val typingWaits get() = clicked != display
    override val secondsSincePiece get() = 60.0
    override fun showDisplay(id: UInt): Boolean {
        log("show display $id")
        asked = id
        if (id == display) return true
        thread(name = "demo display") {
            Thread.sleep(displayDelay)
            if (asked != id) return@thread
            // The last one can't be shown.
            if (id == ALL.last().id) { asked = display; listener.displays(ALL.take(displays)); return@thread }
            // In the same order as with a real computer: its first picture is there before its size is told.
            listener.cover()
            display = id
            Thread.sleep(30)
            tellSize()
            listener.sees(id)
        }
        return true
    }
    /** Small ones of the others, one after the other. The last one has none, as when it is asleep. */
    @Volatile private var previews = 0
    override fun showPreviews(on: Boolean) {
        log("previews $on")
        val round = ++previews
        if (on) thread(name = "demo previews") {
            for (one in ALL.take(displays).filter { it.id != display }) {
                Thread.sleep(300)
                if (round != previews) return@thread
                val scale = SmallPictures.LONGEST / maxOf(one.width, one.height).toFloat()
                val small = createBitmap((one.width.toInt() * scale).toInt(), (one.height.toInt() * scale).toInt())
                paint(Canvas(small), 2f, one.id)
                val bytes = ByteBuffer.allocate(small.byteCount).also(small::copyPixelsToBuffer).array()
                listener.preview(one.id, if (one.id == ALL.last().id) null else SmallPicture(small.width.toUInt(), small.height.toUInt(), bytes))
            }
        }
    }
    private fun vain(): Boolean { if (typingWaits) listener.typedInVain(); return typingWaits }

    private val smooth = Paint(Paint.FILTER_BITMAP_FLAG)
    private fun paint(canvas: Canvas, time: Float, display: UInt) {
        val brush = Paint()
        still?.let { return canvas.drawBitmap(it, null, Rect(0, 0, canvas.width, canvas.height), smooth) }
        val lines = 100
        for (line in 0 until lines) {
            val wave = 0.5f + 0.5f * sin(line * 10 / 160f + time)
            val (red, green, blue) = BANDS[(display.toInt() - 1) % BANDS.size]
            brush.color = Color.rgb((40 + red * wave).toInt(), (24 + green * wave).toInt(), (18 + blue * wave).toInt())
            canvas.drawRect(0f, canvas.height * line / lines.toFloat(), canvas.width.toFloat(), canvas.height * (line + 1) / lines.toFloat() + 1, brush)
        }
        val size = canvas.width / 60f
        val at = pointer
        brush.color = if (isDown) 0xFFFFB070.toInt() else 0xFFF5EEE7.toInt()
        canvas.drawRect(at.x * (canvas.width - size), at.y * (canvas.height - size), at.x * (canvas.width - size) + size, at.y * (canvas.height - size) + size, brush)
    }

    override fun pointer(at: Point) { pointer = at }
    override fun button(at: Point, button: Int, down: Boolean, clicks: Int, modifiers: Int) { pointer = at; isDown = down; if (down && button < 2) clicked = display; log("button $button ${if (down) "down" else "up"} at ${at.x},${at.y} clicks $clicks modifiers $modifiers") }
    override fun scroll(dx: Float, dy: Float, precise: Boolean, modifiers: Int) = log("scroll $dx,$dy precise $precise modifiers $modifiers")
    override fun key(usage: Int, down: Boolean, isRepeat: Boolean, modifiers: Int) = if (down && Usages.modifier(usage) == 0 && vain()) log("key thrown away") else log("key ${usage.toString(16)} ${if (isRepeat) "repeat" else if (down) "down" else "up"} modifiers $modifiers")
    override fun text(typed: String) = if (vain()) log("text thrown away") else log("text $typed")
    override fun releaseAll() = log("release all")
    override fun sendClipboard(text: String): Boolean { log("clipboard of ${text.length}"); return true }
    override fun leave() { surface = null }

    override fun send(files: List<PickedFile>) = pretend(1u, true, files.first().name, files.size)
    override fun fetchFiles(id: UInt) = pretend(2u, false, COPIED, 1)
    override fun stopFiles(id: UInt) { stopped = id }
    @Volatile private var stopped = 0u
    private fun pretend(id: UInt, isSending: Boolean, name: String, count: Int) {
        stopped = 0u
        thread(name = "demo files") {
            for (part in 0..100) {
                val state = if (stopped == id) FileState.Stopped(FileProblem.CANCELLED) else if (part == 100) FileState.Done(emptyList()) else FileState.Moving
                listener.filesMoved(FileProgress(id, isSending, name, count.toUInt(), part.toULong(), 100u, 0u, state))
                if (state is FileState.Stopped) break
                Thread.sleep(40)
            }
        }
    }

    private fun log(what: String) { Log.d("TiptopDemo", what) }

    companion object {
        /** As if a file was copied over there. */
        var copiesFiles = false
        /** How many displays it has. The fourth can't be shown. */
        @Volatile var displays = 1
        /** Until another one is there, in milliseconds. */
        @Volatile var displayDelay = 400L
        private val ALL = listOf(Display(1u, 0, 0, 1600u, 1000u), Display(2u, -1920, -80, 1920u, 1080u), Display(3u, 1600, -300, 1080u, 1920u), Display(4u, 2680, 0, 1920u, 1080u))
        private val BANDS = listOf(Triple(130, 70, 40), Triple(40, 70, 110), Triple(60, 100, 60), Triple(130, 70, 40))
        /** As if the connection was. */
        var isSlow = false
        /** Shown instead of the bands. */
        @Volatile var still: Bitmap? = null
        private const val WIDTH = 1600
        private const val HEIGHT = 1000
        private const val COPIED = "Summer trip.mov"
    }
}
