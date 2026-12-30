package com.biskremer.tiptop.screen

import kotlin.math.hypot

/** Where the one round button of the small controls stands along the top edge, in dp. The same on every platform. */
object TopEdge {
    /** Before the corners of the screen. */
    const val MARGIN = 12f

    /**
     * `place` is 0 at the left end, 1 at the right one, so that it means the same when the room changes. The answer is the middle of the button.
     * `left` and `right`: what the system keeps for itself at the sides.
     */
    fun middle(place: Float, size: Float, width: Float, left: Float = 0f, right: Float = 0f) =
        ends(size, width, left, right).let { (first, last) -> first + (last - first) * place.coerceIn(0f, 1f) }
    fun place(middle: Float, size: Float, width: Float, left: Float = 0f, right: Float = 0f) =
        ends(size, width, left, right).let { (first, last) -> if (last > first) ((middle - first) / (last - first)).coerceIn(0f, 1f) else 0.5f }
    private fun ends(size: Float, width: Float, left: Float, right: Float): Pair<Float, Float> {
        val first = maxOf(MARGIN, left) + size / 2
        val last = width - maxOf(MARGIN, right) - size / 2
        return if (last > first) first to last else width / 2 to width / 2
    }

    /** For those who can't drag: the start, the middle and the end. Null when there is nothing further that way. */
    fun further(left: Boolean, place: Float) = if (left) listOf(1f, 0.5f, 0f).firstOrNull { it < place - 0.01f } else listOf(0f, 0.5f, 1f).firstOrNull { it > place + 0.01f }
}

/** One press on the round button: it opens the controls, or drags the button. Never both. */
class PressOrDrag {
    var isDrag = false; private set
    /**
     * How far it went since it came down, in dp. The answer is how far the button goes along, null while it is still a press.
     * Once it is a drag it stays one, also back where it began.
     */
    fun moved(x: Float, y: Float): Float? {
        if (hypot(x, y) >= STILL) isDrag = true
        return if (isDrag) x else null
    }
    companion object { /** Before a drag begins it is a press. */ const val STILL = 8f }
}
