package com.biskremer.tiptop

import com.biskremer.tiptop.engine.Display
import com.biskremer.tiptop.screen.DisplayShapes
import com.biskremer.tiptop.screen.DisplayShapes.spots
import com.biskremer.tiptop.ui.SmallPlace
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class DisplaysTest {
    private val laptop = Display(7u, 0, 0, 1440u, 900u)
    private val onItsLeft = Display(3u, -1920, -100, 1920u, 1080u)
    private val upright = Display(9u, 1440, -400, 1080u, 1920u)

    @Test fun `they stand as on the desk, four apart, and fit`() {
        for (list in listOf(listOf(laptop, onItsLeft), listOf(laptop, onItsLeft, upright), listOf(laptop, Display(4u, 0, 900, 1440u, 900u)))) {
            val spots = spots(list, 288f, 96f)
            assertEquals(0f, spots.minOf { it.left }, 0.01f); assertEquals(0f, spots.minOf { it.top }, 0.01f)
            assertTrue(spots.maxOf { it.right } <= 288.01f && spots.maxOf { it.bottom } <= 96.01f)
        }
        val (main, left) = spots(listOf(laptop, onItsLeft), 288f, 96f)
        assertEquals(DisplayShapes.GAP, main.left - left.right, 0.01f)
        assertTrue(left.top < main.top)
    }

    @Test fun `when one would be too small all stand in rows, equally big`() {
        val wall = List(7) { Display(it.toUInt() + 1u, it * 1920, 0, 1920u, 1080u) }
        val spots = spots(wall, 288f, 96f)
        assertEquals(1, spots.map { it.width to it.height }.toSet().size)
        assertTrue(spots.all { it.width >= DisplayShapes.LEAST && it.height >= DisplayShapes.LEAST && it.right <= 288f })
        assertEquals("Five in the first row", listOf(5, 2), spots.groupBy { it.top }.values.map { it.size })
        // The main one isn't always the first from the left.
        val (main, left) = spots(listOf(laptop, Display(3u, -9000, 0, 9000u, 400u)), 288f, 96f)
        assertTrue(left.left < main.left && left.width == main.width)
    }

    @Test fun `the next one, and after the last the first`() {
        val list = listOf(laptop, onItsLeft, upright)
        assertEquals(listOf(onItsLeft, upright, laptop), list.map { DisplayShapes.next(list, it.id) })
        assertEquals("The one it was is gone", laptop, DisplayShapes.next(list, 99u))
        assertNull(DisplayShapes.next(emptyList(), 1u))
    }

    @Test fun `the round button and the pill have the same middle, and both stay inside`() {
        fun at(place: Float, wide: Float) = SmallPlace(place, 4f, 390f, 0f, 0f, wide) {}
        assertEquals(at(0.5f, 36f).middle(0f), at(0.5f, 88f).middle(0f), 0.01f)
        assertEquals(at(0.3f, 36f).middle(0f), at(0.3f, 88f).middle(0f), 0.01f)
        assertEquals(12f + 44, at(0f, 88f).middle(0f), 0.01f)
        assertEquals(390f - 12 - 44, at(1f, 88f).middle(500f), 0.01f)
    }
}
