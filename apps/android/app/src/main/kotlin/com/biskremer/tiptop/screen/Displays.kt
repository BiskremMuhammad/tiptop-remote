package com.biskremer.tiptop.screen

import com.biskremer.tiptop.engine.Display

/** Where the shapes of the displays stand in the panel, in dp. */
object DisplayShapes {
    class Spot(val left: Float, val top: Float, val width: Float, val height: Float) { val right get() = left + width; val bottom get() = top + height }

    const val GAP = 4f
    /** Smaller ones can't be pressed well. */
    const val LEAST = 48f

    /** As on the desk, at most so wide and high, in the order of the list. When one would be too small, all in rows. */
    fun spots(displays: List<Display>, width: Float, high: Float): List<Spot> {
        val left = displays.minOf { it.x }
        val top = displays.minOf { it.y }
        // As if each had half a gap around it.
        val scale = minOf((width + GAP) / (displays.maxOf { it.x + it.width.toFloat() } - left), (high + GAP) / (displays.maxOf { it.y + it.height.toFloat() } - top))
        val real = displays.map { Spot((it.x - left) * scale, (it.y - top) * scale, it.width.toFloat() * scale - GAP, it.height.toFloat() * scale - GAP) }
        return if (real.all { it.width >= LEAST && it.height >= LEAST }) real else rows(displays, width)
    }

    /** All equally big: from left to right, then from top to bottom. */
    fun rows(displays: List<Display>, width: Float, height: Float = 52f): List<Spot> {
        val wide = if (displays.size > 3) 52f else 76f
        val many = ((width + GAP) / (wide + GAP)).toInt().coerceAtLeast(1)
        val order = displays.indices.sortedWith(compareBy({ displays[it].x }, { displays[it].y }))
        return displays.indices.map { order.indexOf(it) }.map { Spot((it % many) * (wide + GAP), (it / many) * (height + GAP), wide, height) }
    }

    /** The one after it, and after the last the first. */
    fun next(displays: List<Display>, now: UInt?) = displays.getOrNull((displays.indexOfFirst { it.id == now } + 1) % displays.size.coerceAtLeast(1))
}
