package com.biskremer.tiptop

import com.biskremer.tiptop.screen.PressOrDrag
import com.biskremer.tiptop.screen.TopEdge
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The same cases as on the iPhone, `TopEdgeTests`. */
class TopEdgeTest {
    @Test fun `it stays inside the corners`() {
        for ((place, middle) in listOf(0f to 30f, 1f to 360f, 0.5f to 195f, -3f to 30f, 9f to 360f)) assertEquals(middle, TopEdge.middle(place, 36f, 390f), 0f)
        assertEquals("Beside the camera of a phone on its side", 80f, TopEdge.middle(0f, 36f, 844f, 62f, 62f), 0f)
        assertEquals("No room at all", 20f, TopEdge.middle(0f, 36f, 40f), 0f)
    }

    @Test fun `it keeps its place`() {
        for (place in listOf(0f, 0.2f, 0.5f, 0.93f, 1f)) assertEquals(place, TopEdge.place(TopEdge.middle(place, 32f, 1100f, 20f), 32f, 1100f, 20f), 1e-5f)
        assertEquals(0f, TopEdge.place(-50f, 32f, 1100f), 0f); assertEquals(1f, TopEdge.place(5000f, 32f, 1100f), 0f); assertEquals(0.5f, TopEdge.place(20f, 36f, 40f), 0f)
    }

    @Test fun `it goes in steps without dragging`() {
        assertEquals(listOf(0.5f, 0f, null), listOf(1f, 0.5f, 0f).map { TopEdge.further(left = true, it) })
        assertEquals(listOf(0.5f, 1f, null), listOf(0.2f, 0.8f, 1f).map { TopEdge.further(left = false, it) })
    }

    @Test fun `a drag is no press`() {
        val press = PressOrDrag()
        assertNull(press.moved(5f, 5f)); assertFalse(press.isDrag)
        assertEquals(8f, press.moved(8f, 0f))
        assertEquals("Back where it began", 0f, press.moved(0f, 0f)); assertTrue(press.isDrag)
        assertEquals("Away from the edge it opens nothing either", 0f, PressOrDrag().moved(0f, 40f))
    }
}
