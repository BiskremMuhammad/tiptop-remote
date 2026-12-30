package com.biskremer.tiptop

import com.biskremer.tiptop.screen.Box
import com.biskremer.tiptop.screen.Point
import com.biskremer.tiptop.screen.Viewport
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class ViewportTest {
    private val room = Box(0f, 100f, 1000f, 2000f)
    private fun viewport() = Viewport().apply { setPicture(1600, 1000); setRoom(room, room, Point(0.5f, 0.5f)) }

    @Test fun `the picture fits and stands in the middle`() = assertEquals(Box(0f, 787.5f, 1000f, 625f), viewport().frame)

    @Test fun `places become fractions of the picture, never outside it`() = viewport().run {
        assertEquals(Point(0.5f, 0.5f), fraction(Point(500f, 1100f)))
        assertEquals(Point(0f, 1f), fraction(Point(-50f, 5000f)))
    }

    @Test fun `zooming keeps what is between the fingers there`() = viewport().run {
        val finger = Point(300f, 1000f)
        val before = fraction(finger)
        zoomBy(5f, finger)
        val after = fraction(finger)
        assertEquals(before.x, after.x, 0.001f); assertEquals(before.y, after.y, 0.001f)
    }

    @Test fun `there are limits, and no gap at the edges`() = viewport().run {
        zoomBy(100f, room.middle)
        assertEquals(Viewport.FURTHEST, zoom)
        moveBy(100_000f, 100_000f)
        assertEquals(0f, frame.left); assertEquals(100f, frame.top)
        moveBy(-100_000f, -100_000f)
        assertEquals(1000f, frame.right, 0.01f); assertEquals(2100f, frame.bottom, 0.01f)
        zoomBy(0f, room.middle); zoomBy(Float.NaN, room.middle)
        assertEquals(Viewport.FURTHEST, zoom)
        zoomBy(0.001f, room.middle)
        assertEquals(1f, zoom)
    }

    @Test fun `a place there and back, and never out of sight`() = viewport().run {
        zoomBy(4f, room.middle)
        val there = Point(0.5f, 0.6f)
        fraction(place(there)).let { assertEquals(there.x, it.x, 0.0001f); assertEquals(there.y, it.y, 0.0001f) }
        assertEquals("More picture on both sides", Box(0f, 100f, 984f, 1976f), reach(16f, 24f))
        moveBy(-100_000f, 0f)
        assertEquals("The end on the right", Box(0f, 100f, 1000f, 1976f), reach(16f, 24f))
        moveBy(0f, -100_000f)
        assertEquals("And below", Box(0f, 100f, 1000f, 2000f), reach(16f, 24f))
        zoomBy(0.1f, room.middle)
        assertEquals("Not in the black around the picture", Box(0f, 787.5f, 1000f, 625f), reach(16f, 24f))
    }

    @Test fun `there are steps from all of it to the largest`() = viewport().run {
        val seen = mutableListOf<Float>()
        repeat(7) { step(larger = true).let { seen += it; zoomBy(it / zoom, room.middle) } }
        assertEquals(listOf(1.25f, 1.5f, 2f, 3f, 4f, 5f, 5f), seen)
        zoomBy(1.7f / zoom, room.middle)
        assertEquals(2f, step(larger = true)); assertEquals(1.5f, step(larger = false))
        zoomBy(0.1f, room.middle)
        assertEquals(1f, step(larger = false))
    }

    @Test fun `the keyboard moves the picture and doesn't shrink it, and where the person works stays in sight`() = viewport().run {
        zoomBy(4f, room.middle)
        val width = frame.width
        val free = Box(0f, 100f, 1000f, 900f)
        setRoom(room, free, Point(0.8f, 0.9f))
        assertEquals(width, frame.width)
        assertTrue(free.contains(Point(frame.left + 0.8f * frame.width, frame.top + 0.9f * frame.height)))
    }
}
