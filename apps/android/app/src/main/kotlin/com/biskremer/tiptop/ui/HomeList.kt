package com.biskremer.tiptop.ui

import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.util.lerp
import kotlin.math.max
import kotlin.math.min

/**
 * Where everything is on the home screen when it shows the computers as a list, in dp. The designer's numbers, the same as `HomeList` in RemoteKit.
 * With few computers the rows are larger, as long as all of them fit.
 *
 * `from` and `across`: the part of the screen without a cutout. `top`: where the first row may begin. `safe`: what the system keeps at the bottom.
 * `extra`: how much higher the rows are together, because of a long message in one of them or of large letters.
 */
internal class HomeList(from: Float, across: Float, high: Float, val top: Float, safe: Float, val count: Int, extra: Float = 0f) {
    /** What always stays free at the bottom of the screen. */
    val least = max(16f, safe)
    private val room = max(0f, high - least - top)
    /** 0 for the smallest rows, 1 for the largest. Every measure with a range follows it. */
    val q = ((room / max(1, count) - SMALLEST) / (LARGEST - SMALLEST)).coerceIn(0f, 1f)
    val row = lerp(SMALLEST, LARGEST, q)
    /** How wide the place for the picture is, and how large the computer itself may be there, without the air around it in its picture. */
    val slot = lerp(104f, 124f, q)
    val deviceWide = lerp(92f, 112f, q)
    val deviceHigh = lerp(66f, 82f, q)
    val wide = (across - 24).coerceIn(0f, 640f)
    /** From the left edge of the screen, also where one reads from the right. */
    val left = from + (across - wide) / 2
    private val free = room - count * row - extra
    val scrolls = free < 0
    /** High enough that a row which ends exactly at the edge still shows that there is more. */
    val fade = max(48f, safe + 14)
    /** Free below the last row. Scrolled to the end, that one stands clear of the fade. */
    val below = if (scrolls) fade else least
    /** Where the first row is before anybody scrolls. */
    val first = top + max(0f, free) * 0.44f

    /** How wide the whole picture of a computer is, so that the computer in it is as large as it may be. The picture is 5 wide and 4 high. */
    fun picture(edges: Rect) = min(deviceWide / edges.width, deviceHigh / (edges.height * 0.8f))
    /** From the middle of the computer to the middle of its picture. */
    fun air(edges: Rect) = Offset(0.5f - edges.center.x, (0.5f - edges.center.y) * 0.8f) * picture(edges)
    /** The middle of the computer in a row, before anybody scrolls. `above`: how much higher the rows above it are. */
    fun middle(index: Int, above: Float = 0f, isRtl: Boolean = false) =
        Offset(if (isRtl) left + wide - INSET - slot / 2 else left + INSET + slot / 2, first + index * row + above + row / 2 - 1)

    companion object {
        private const val SMALLEST = 96f
        private const val LARGEST = 116f
        /** From the edge of a row to the place for the picture, and from there to the words. */
        const val INSET = 8f
        const val GAP = 12f
        /** The list begins a little above its first row, and what scrolls up there fades away over this height. */
        const val ABOVE = 8f
        const val FADE = 24f
        /** With fewer there is nothing to list. */
        fun shows(isWanted: Boolean, count: Int) = isWanted && count > 1
    }
}
