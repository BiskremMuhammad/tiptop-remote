package com.biskremer.tiptop.screen

import android.graphics.Bitmap
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import com.biskremer.tiptop.engine.SmallPicture
import java.nio.ByteBuffer

/**
 * Small still pictures of the displays, for the choice between them. Only in memory, and only while that is open and somebody has the app in front, unlocked.
 * `ask`: whether the engine brings those of the others. `own`: the one of the display on the screen, which nobody asks the other computer for.
 * On the main thread.
 */
class SmallPictures<P : Any>(private val displays: SeenDisplays, private val ask: (Boolean) -> Unit, private val own: (done: (P?) -> Unit) -> Unit) {
    /** By the display. One that isn't here shows only its number. */
    var all by mutableStateOf(emptyMap<UInt, P>()); private set
    /** The app is, unlocked. */
    var isInFront = false
        set(value) { field = value; look() }
    /** The controls and the list of shortcuts take each other's place, and for a moment both are there. */
    private var choices = 0
    private var isOpen = false
    /** How often it was opened or closed: what was begun before doesn't count. */
    private var round = 0
    private var making: UInt? = null

    fun opened() { choices++; look() }
    fun closed() { choices--; look() }

    /** Null: there is none, also no older one. */
    fun arrived(display: UInt, picture: P?) { if (isOpen && isThere(display)) all = if (picture == null) all - display else all + (display to picture) }

    /** After everything that may change what is needed. A computer with one display, or one that sent no list, is never asked. */
    fun look() {
        val isWanted = choices > 0 && isInFront && displays.list.isNotEmpty()
        if (isWanted != isOpen) {
            isOpen = isWanted
            making = null
            round++
            ask(isWanted)
        }
        all = if (isOpen) all.filterKeys(::isThere) else emptyMap()
        val shown = displays.shown ?: return
        if (!isOpen || !isThere(shown) || shown in all || making == shown) return
        making = shown
        val now = round
        own { picture ->
            if (now != round || making != shown) return@own
            making = null
            if (displays.shown == shown) arrived(shown, picture)
        }
    }

    private fun isThere(display: UInt) = displays.list.any { it.id == display }

    companion object {
        /** The longer side, in pixels. */
        const val LONGEST = 480
        /** Null when it isn't what the engine promised. */
        fun bitmap(from: SmallPicture): ImageBitmap? {
            val (width, height) = from.width.toInt() to from.height.toInt()
            if (width !in 1..LONGEST || height !in 1..LONGEST || from.rgba.size != width * height * 4) return null
            return Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888).apply { copyPixelsFromBuffer(ByteBuffer.wrap(from.rgba)) }.asImageBitmap()
        }
    }
}
