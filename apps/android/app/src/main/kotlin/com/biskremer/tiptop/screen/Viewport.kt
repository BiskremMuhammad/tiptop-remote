package com.biskremer.tiptop.screen

import kotlin.math.max
import kotlin.math.min

data class Point(val x: Float, val y: Float)

data class Box(val left: Float, val top: Float, val width: Float, val height: Float) {
    val right get() = left + width
    val bottom get() = top + height
    val middle get() = Point(left + width / 2, top + height / 2)
    val isEmpty get() = width <= 0 || height <= 0
    fun contains(point: Point, slack: Float = 0f) = point.x in left - slack..right + slack && point.y in top - slack..bottom + slack
}

/** Where the other computer's picture is on this screen: fitted to the room there is, then zoomed and moved by the person. */
class Viewport {
    var pictureWidth = 16f; private set
    var pictureHeight = 10f; private set

    /** All the room there is, and the part of it the on-screen keyboard leaves free. The picture doesn't shrink for the keyboard; it moves. */
    var full = Box(0f, 0f, 0f, 0f); private set
    var free = full; private set
    var zoom = 1f; private set
    private var left = 0f
    private var top = 0f

    val frame: Box get() {
        val fit = if (full.isEmpty) 0f else min(full.width / pictureWidth, full.height / pictureHeight)
        val width = pictureWidth * fit * zoom
        val height = pictureHeight * fit * zoom
        // Centred while it fits, else without a gap at either edge.
        fun place(at: Float, length: Float, low: Float, high: Float) = if (length <= high - low) (low + high - length) / 2 else min(low, max(high - length, at))
        return Box(place(left, width, free.left, free.right), place(top, height, free.top, free.bottom), width, height)
    }

    fun setPicture(width: Int, height: Int) { if (width > 0 && height > 0) { pictureWidth = width.toFloat(); pictureHeight = height.toFloat() } }

    /** `focus` is where the person is working, from 0 to 1. It stays in sight. */
    fun setRoom(full: Box, free: Box, focus: Point) {
        this.full = full; this.free = free
        val size = frame
        moveTo(free.middle.x - focus.x * size.width, free.middle.y - focus.y * size.height)
    }

    fun zoomBy(factor: Float, around: Point) {
        if (!factor.isFinite() || factor <= 0) return
        val old = frame
        val next = (zoom * factor).coerceIn(1f, FURTHEST)
        val change = next / zoom
        zoom = next
        moveTo(around.x - (around.x - old.left) * change, around.y - (around.y - old.top) * change)
    }

    /** The next larger or smaller of the usual steps. */
    fun step(larger: Boolean) = if (larger) STEPS.firstOrNull { it > zoom + 0.01f } ?: FURTHEST else STEPS.lastOrNull { it < zoom - 0.01f } ?: 1f

    fun moveBy(dx: Float, dy: Float) = frame.let { moveTo(it.left + dx, it.top + dy) }

    /** A place on this screen as a place on the other one, from 0 to 1. */
    fun fraction(point: Point): Point {
        fun part(value: Float, start: Float, length: Float) = if (length > 0) ((value - start) / length).coerceIn(0f, 1f) else 0f
        return frame.let { Point(part(point.x, it.left, it.width), part(point.y, it.top, it.height)) }
    }

    /** A place on the other screen, from 0 to 1, on this one. */
    fun place(fraction: Point) = frame.let { Point(it.left + fraction.x * it.width, it.top + fraction.y * it.height) }

    /** What of the picture one can see. */
    val seen: Box get() {
        val all = frame
        val (left, top) = max(all.left, free.left) to max(all.top, free.top)
        return Box(left, top, min(all.right, free.right) - left, min(all.bottom, free.bottom) - top)
    }
    /** Where something may be that is drawn this far to the right and down, and shall be seen as a whole. Only at the picture's own end it may go to the very edge. */
    fun reach(right: Float, bottom: Float) = seen.let {
        val across = if (frame.right > it.right + 0.5f) it.width - right else it.width
        val down = if (frame.bottom > it.bottom + 0.5f) it.height - bottom else it.height
        Box(it.left, it.top, max(0f, across), max(0f, down))
    }

    private fun moveTo(x: Float, y: Float) {
        left = x; top = y
        frame.let { left = it.left; top = it.top }
    }

    companion object {
        const val FURTHEST = 5f
        /** All of the picture is there. The same rule as `ZoomSteps.swift`. */
        fun isFit(zoom: Float) = zoom < 1.005f
        val STEPS = listOf(1f, 1.25f, 1.5f, 2f, 3f, 4f, FURTHEST)
    }
}
