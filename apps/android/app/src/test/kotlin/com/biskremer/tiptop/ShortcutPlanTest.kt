package com.biskremer.tiptop

import com.biskremer.tiptop.screen.DisplayShapes.Spot
import com.biskremer.tiptop.screen.ShortcutPlan
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class ShortcutPlanTest {
    /** `scale`: of the text. */
    private fun plan(displays: Int, room: Float, isPhone: Boolean = false, scale: Float = 1f, shape: Float = 1.6f, isRightToLeft: Boolean = false): ShortcutPlan {
        fun name(wide: Float) = ShortcutPlan.Name(wide * scale) { if (wide * scale <= it) 18.5f * scale else if (wide * scale * 0.6f <= it) 37 * scale else null }
        val rest = listOf(listOf(name(66f), name(58f)), listOf(name(74f), name(54f)), listOf(name(38f)))
        val plan = ShortcutPlan.of(List(displays) { shape }, if (displays > 0) listOf(listOf(name(94f))) + rest else rest, room, 24 * scale, 18.5f * scale, isPhone, isRightToLeft)
        val all = plan.pictures + plan.tiles + plan.lines
        assertTrue("Too wide", plan.width <= room)
        assertTrue("Out of the panel", all.all { it.left >= 15.9f && it.right <= plan.width - 15.9f && it.top >= 15.9f && it.bottom <= plan.height - 15.9f })
        for ((at, one) in all.withIndex()) for (other in all.drop(at + 1)) assertTrue("On top of each other", one.right <= other.left + 0.1f || other.right <= one.left + 0.1f || one.bottom <= other.top + 0.1f || other.bottom <= one.top + 0.1f)
        assertEquals("Not in the middle", plan.width / 2, (all.minOf { it.left } + all.maxOf { it.right }) / 2, 0.1f)
        return plan
    }
    private fun List<Spot>.rows() = groupBy { it.top }.values.map { it.size }

    @Test fun `a tablet with room has one row`() {
        val plan = plan(2, 1200f)
        assertEquals(136f, plan.height)
        assertEquals("16 from the pictures to their tile", 16f, plan.tiles[0].left - plan.pictures[1].right, 0.1f)
        assertEquals("16, a line and 16 between groups", 33f, plan.tiles[1].left - plan.tiles[0].right, 0.1f)
        assertEquals(4f, plan.tiles[2].left - plan.tiles[1].right, 0.1f)
        assertEquals(546f + 2, plan(0, 1200f).width, 4f)
    }

    @Test fun `with less room, and on every phone, the displays stand above the rest`() {
        for (plan in listOf(plan(2, 700f), plan(2, 820f, isPhone = true), plan(2, 2000f, isPhone = true))) {
            assertEquals(273f, plan.height); assertEquals(listOf(1, 5), plan.tiles.rows()); assertEquals(3, plan.lines.size)
        }
        assertEquals(136f, plan(0, 820f, isPhone = true).height)
    }

    @Test fun `a phone upright has rows of three without lines`() {
        val plan = plan(2, 366f, isPhone = true)
        assertEquals(352f, plan.height); assertEquals(listOf(3, 3), plan.tiles.rows()); assertTrue(plan.lines.isEmpty())
        val one = plan(0, 366f, isPhone = true)
        assertEquals(listOf(3, 2), one.tiles.rows())
        assertEquals("The last ones aren't in the middle", one.width / 2, (one.tiles[3].left + one.tiles[4].right) / 2, 0.1f)
    }

    @Test fun `many displays get smaller, and then go on in a second line`() {
        assertEquals(92f, plan(4, 796f).pictures[0].height); assertEquals(72f, plan(4, 796f, shape = 16 / 9f).pictures[0].height)
        val nine = plan(9, 796f)
        assertEquals(56f, nine.pictures[0].height); assertEquals(2, nine.pictures.rows().size)
        plan(9, 336f, isPhone = true)
    }

    @Test fun `large letters get wider and higher tiles, then fewer in a row`() {
        assertTrue(plan(2, 1600f, scale = 1.5f).tiles[0].height > 104)
        assertEquals(listOf(2, 2, 2), plan(2, 336f, isPhone = true, scale = 1.5f).tiles.rows())
        assertEquals(6, plan(2, 336f, isPhone = true, scale = 3f).tiles.rows().size)
    }

    @Test fun `neither a strip nor a thread`() {
        assertEquals(184f, ShortcutPlan.wide(5f, 92f)); assertEquals(48f, ShortcutPlan.wide(0.3f, 92f))
    }

    @Test fun `from right to left everything turns round but the displays`() {
        for ((room, isPhone) in listOf(1200f to false, 366f to true)) {
            val plan = plan(2, room, isPhone, isRightToLeft = true)
            assertTrue(plan.pictures[0].left < plan.pictures[1].left)
            assertTrue(plan.tiles[1].left > plan.tiles[2].left)
            assertTrue(plan.tiles.last().left <= plan.tiles[1].left)
        }
        assertTrue(plan(2, 1200f, isRightToLeft = true).let { it.tiles[0].right < it.pictures[0].left })
    }
}
