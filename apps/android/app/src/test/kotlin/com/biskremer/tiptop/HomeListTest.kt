package com.biskremer.tiptop

import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import com.biskremer.tiptop.screen.Slowness
import com.biskremer.tiptop.ui.HomeList
import com.biskremer.tiptop.ui.clearOfFades
import com.biskremer.tiptop.ui.rowState
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The numbers are those of the designer's drawing, and of RemoteKit's tests. */
class HomeListTest {
    private fun phone(count: Int, extra: Float = 0f) = HomeList(0f, 393f, 852f, 111f, 34f, count, extra)
    private fun small(count: Int) = HomeList(0f, 375f, 667f, 72f, 0f, count)
    private fun same(expected: Float, now: Float) = assertEquals(expected, now, 0.01f)

    @Test fun `few computers have large rows, a little above the middle`() {
        val list = phone(3)
        assertEquals(listOf(1f, 116f, 124f, 112f, 82f, 369f, 12f), listOf(list.q, list.row, list.slot, list.deviceWide, list.deviceHigh, list.wide, list.left))
        assertFalse(list.scrolls)
        same(268.96f, list.first)
        same(82f, list.middle(0).x)
        same(268.96f + 232 + 57, list.middle(2).y)
        assertEquals(116f, small(3).row)
        assertEquals(listOf(34f, 16f), listOf(phone(3).below, small(3).below))
    }

    @Test fun `many computers have small rows and scroll clear of the fade`() {
        val list = phone(8)
        assertEquals(listOf(0f, 96f, 104f, 92f, 66f), listOf(list.q, list.row, list.slot, list.deviceWide, list.deviceHigh))
        for (one in listOf(list, small(8))) { assertTrue(one.scrolls); assertEquals(one.top, one.first); assertEquals(48f, one.fade); assertEquals(48f, one.below) }
    }

    @Test fun `in between they fill the room exactly`() {
        val list = phone(7)
        assertTrue(list.q > 0 && list.q < 1)
        same(852f - 34 - 111, list.row * 7)
        same(111f, list.first)
        same(104 + 20 * list.q, list.slot)
    }

    @Test fun `a long message moves the others, and nothing gets smaller`() {
        val list = phone(3, extra = 32f)
        assertEquals(116f, list.row)
        same(phone(3).first - 32 * 0.44f, list.first)
        same(116f + 32, list.middle(2, above = 32f).y - list.middle(1).y)
        assertTrue(phone(7, extra = 32f).scrolls)
    }

    @Test fun `a tablet, a cutout at the side and a tiny window`() {
        val tablet = HomeList(0f, 1032f, 1376f, 76f, 20f, 4)
        assertEquals(listOf(640f, 196f), listOf(tablet.wide, tablet.left))
        val onSide = HomeList(40f, 760f, 360f, 56f, 0f, 3)
        assertEquals(listOf(640f, 100f), listOf(onSide.wide, onSide.left))
        val tiny = HomeList(0f, 20f, 30f, 48f, 0f, 3)
        assertEquals(listOf(0f, 96f, 48f), listOf(tiny.wide, tiny.row, tiny.first))
        assertTrue(HomeList(0f, 0f, 0f, 0f, 0f, 0).row.isFinite())
    }

    @Test fun `where one reads from the right the pictures stand on the other side`() {
        val list = phone(3)
        same(393f, list.middle(0).x + list.middle(0, isRtl = true).x)
        assertEquals(list.middle(1).y, list.middle(1, isRtl = true).y)
    }

    /** What counts is the computer, not the air around it in its picture. */
    @Test fun `a computer is as large as its place allows, and in the middle of it`() {
        val list = phone(3)
        val low = Rect(0.1f, 0.4f, 0.9f, 0.7f)
        same(list.deviceWide, low.width * list.picture(low))
        val high = Rect(0.3f, 0.1f, 0.5f, 0.9f)
        same(list.deviceHigh, high.height * 0.8f * list.picture(high))
        for (edges in listOf(low, high)) {
            val device = list.air(edges) + Offset(edges.center.x - 0.5f, (edges.center.y - 0.5f) * 0.8f) * list.picture(edges)
            same(0f, device.x); same(0f, device.y)
        }
    }

    @Test fun `there is no list of one`() {
        assertEquals(listOf(false, false, true), listOf(0, 1, 2).map { HomeList.shows(true, it) })
        assertFalse(HomeList.shows(false, 5))
    }

    // MARK: A slow connection

    private fun says(vararg looks: Pair<Double?, Long>) = Slowness().let { slowness -> looks.map { (trip, silence) -> slowness.look(trip, silence) } }

    @Test fun `a slow connection comes and goes after three looks`() {
        assertEquals(listOf(false, false, true, true, true, false), says(250.0 to 0, 250.0 to 0, 200.0 to 0, 10.0 to 0, 10.0 to 0, 10.0 to 0))
        assertTrue("One quick answer now and then", says(250.0 to 0, 250.0 to 0, 199.0 to 0, 250.0 to 0, 250.0 to 0).none { it })
        assertTrue(says(250.0 to 0, 250.0 to 0, 250.0 to 0, 10.0 to 0, 250.0 to 0, 10.0 to 0, 10.0 to 0).last())
    }

    @Test fun `no answer is slow too`() {
        assertEquals(listOf(false, false, false, false, true), says(null to 1000, null to 2000, null to 3000, null to 4000, null to 5000))
        assertTrue(says(10.0 to 3000, 10.0 to 4000, 10.0 to 5000).last())
        assertTrue(says(null to 500, 10.0 to 1000, 10.0 to 1000, 10.0 to 1000).none { it })
    }

    @Test fun `a screen reader hears that a computer can't be opened`() {
        assertEquals("Ready", rowState("Ready", opens = true))
        for (state in listOf("Offline", "Offline.")) assertEquals("Offline. Can’t be opened now.", rowState(state, opens = false))
    }

    @Test fun `what a keyboard selects stands clear of both fades`() {
        fun moved(offset: Float, size: Float = 50f) = clearOfFades(offset, size, 800f, 24f, 48f)
        assertEquals("Clear already", 0f, moved(24f))
        assertEquals("In the upper fade", -24f, moved(0f))
        assertEquals("Above the edge", -124f, moved(-100f))
        assertEquals("In the lower fade", 48f, moved(750f))
        assertEquals("Below the edge", 198f, moved(900f))
        assertEquals("Higher than the room between them", 0f, moved(0f, 800f))
    }
}
