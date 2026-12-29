package com.biskremer.tiptop.screen

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Rect
import android.util.Log
import android.view.Surface
import com.biskremer.tiptop.engine.FileProblem
import com.biskremer.tiptop.engine.FileProgress
import com.biskremer.tiptop.engine.FileState
import com.biskremer.tiptop.engine.PickedFile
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
        listener.size(still?.width ?: WIDTH, still?.height ?: HEIGHT)
        if (copiesFiles) listener.filesCopied(SharedFiles.Copied(2u, 1, COPIED))
        painter = thread(name = "demo") {
            var time = 0f
            while (surface === on) {
                val canvas = try { on.lockHardwareCanvas() } catch (_: Exception) { return@thread }
                paint(canvas, time)
                on.unlockCanvasAndPost(canvas)
                time += 0.02f
                listener.shown()
                listener.roundTrip(if (isSlow) 250.0 else 3.2)
                Thread.sleep(16)
            }
        }
    }

    private val brush = Paint()
    private val smooth = Paint(Paint.FILTER_BITMAP_FLAG)
    private fun paint(canvas: Canvas, time: Float) {
        still?.let { return canvas.drawBitmap(it, null, Rect(0, 0, canvas.width, canvas.height), smooth) }
        val lines = 100
        for (line in 0 until lines) {
            val wave = 0.5f + 0.5f * sin(line * 10 / 160f + time)
            brush.color = Color.rgb((40 + 130 * wave).toInt(), (24 + 70 * wave).toInt(), (18 + 40 * wave).toInt())
            canvas.drawRect(0f, canvas.height * line / lines.toFloat(), canvas.width.toFloat(), canvas.height * (line + 1) / lines.toFloat(), brush)
        }
        val size = canvas.width / 60f
        val at = pointer
        brush.color = if (isDown) 0xFFFFB070.toInt() else 0xFFF5EEE7.toInt()
        canvas.drawRect(at.x * (canvas.width - size), at.y * (canvas.height - size), at.x * (canvas.width - size) + size, at.y * (canvas.height - size) + size, brush)
    }

    override fun pointer(at: Point) { pointer = at }
    override fun button(at: Point, button: Int, down: Boolean, clicks: Int, modifiers: Int) { pointer = at; isDown = down; log("button $button ${if (down) "down" else "up"} at ${at.x},${at.y} clicks $clicks modifiers $modifiers") }
    override fun scroll(dx: Float, dy: Float, precise: Boolean, modifiers: Int) = log("scroll $dx,$dy precise $precise modifiers $modifiers")
    override fun key(usage: Int, down: Boolean, isRepeat: Boolean, modifiers: Int) = log("key ${usage.toString(16)} ${if (isRepeat) "repeat" else if (down) "down" else "up"} modifiers $modifiers")
    override fun text(typed: String) = log("text $typed")
    override fun releaseAll() = log("release all")
    override fun sendClipboard(text: String) = log("clipboard of ${text.length}")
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
        /** As if the connection was. */
        var isSlow = false
        /** Shown instead of the bands. */
        @Volatile var still: Bitmap? = null
        private const val WIDTH = 1600
        private const val HEIGHT = 1000
        private const val COPIED = "Summer trip.mov"
    }
}
