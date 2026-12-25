package com.biskremer.tiptop

import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.DpSize
import androidx.compose.ui.unit.dp
import com.biskremer.tiptop.engine.PinQuestion
import com.biskremer.tiptop.ui.DeviceArt
import com.biskremer.tiptop.ui.LEAST
import com.biskremer.tiptop.ui.PIN
import com.biskremer.tiptop.ui.PinRoom
import com.biskremer.tiptop.ui.Plan
import com.biskremer.tiptop.ui.SIDE_PIN
import com.biskremer.tiptop.ui.pinTitle
import com.biskremer.tiptop.ui.titleSize
import com.biskremer.tiptop.ui.wrong
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The page where the PIN for a computer is typed. */
class PinPageTest {
    /** Lines of 16 and of 14. */
    private fun room(fonts: Float, titles: Int, messages: Int = 1, stacked: Boolean = fonts > 1.5f, free: Float, computer: Float = LEAST) =
        PinRoom(titles * 21.12f * fonts, messages * 18.48f * fonts, if (stacked) 96f else 48f, free, computer)

    @Test fun `it names the computer, and the line for a wrong PIN doesn't`() {
        assertEquals("PIN to open \u2068Studio Mac\u2069", pinTitle("Studio Mac"))
        assertNull(PinQuestion.First.wrong)
        assertEquals("Wrong PIN. 1 try left.", PinQuestion.Wrong(1u).wrong)
        assertEquals("Wrong PIN. 3 tries left.", PinQuestion.Wrong(3u).wrong)
    }

    @Test fun `the line for a wrong PIN fits in where the computer stays as it was`() =
        assertEquals(PIN, room(1f, titles = 1, free = 592f).all, 2f)

    @Test fun `on a small phone everything is there, also with large letters and a long name`() {
        for (bar in listOf(24f, 48f)) for (fonts in listOf(1f, 1.3f, 2f)) for (titles in 1..2) for (messages in 1..2) {
            val what = "$fonts, $titles, $messages over $bar"
            val free = 640 - 24 - bar
            val room = room(fonts, titles, messages, free = free)
            assertTrue(what, room.keepsComputer)
            assertTrue("$what: ${room.all}", room.all <= free - LEAST + 0.1f)
            assertTrue("$what: ${room.key}", room.key >= 38 && room.key + room.gap >= 42)
        }
    }

    @Test fun `the computer goes before a key does`() {
        val half = room(2f, titles = 2, free = 440f)
        assertTrue(!half.keepsComputer)
        assertTrue(half.all <= 440.1f)
        assertTrue("Beside the computer", room(1f, titles = 1, free = 312f, computer = 0f).all <= 312.1f)
    }

    @Test fun `on a small phone that lies on its side all keys fit beside the computer, and it stays`() {
        for (bar in listOf(0f, 48f)) {
            val plan = Plan(DpSize(640.dp, 360.dp), 24f, 48 - bar, 0f, bar, 420f, 1f, 360f, isPin = true, keys = 1f)
            assertTrue("$bar: ${plan.panel.width}", plan.panel.width >= SIDE_PIN - 0.1f)
            assertTrue("$bar: ${plan.panel.left}", plan.panel.left >= 240)
            val room = room(1f, titles = 1, free = 360 - 24 - (48 - bar), computer = 0f)
            assertTrue("$bar: ${room.all}", room.all <= 360 - 24 - (48 - bar) + 0.1f)
        }
        assertTrue(room(2f, titles = 2, free = 288f, computer = 0f).keepsComputer)
    }

    @Test fun `on its side with letters at 200 % the title and all keys fit once the title is smaller`() {
        val (message, buttons, free) = Triple(37f, 96f, 288f)
        fun toTheKeys(title: Float) = PinRoom(title, message, buttons, free, 0f).also { assertTrue(!it.fits) }.all - buttons
        assertTrue("Two large lines", toTheKeys(2 * 37f) > free)
        assertTrue("Two normal lines", toTheKeys(2 * 21.12f) < free - 8)
        assertTrue("Normal letters", room(1f, titles = 1, free = free, computer = 0f).fits)
    }

    @Test fun `in half a phone the page has the top row too`() {
        fun high(isPin: Boolean) = Plan(DpSize(360.dp, 440.dp), 24f, 48f, 0f, 0f, 360f, 2f, 440f, isPin = isPin).panel.height
        assertEquals(440f - 24 - 48, high(true), 0.1f)
        assertTrue(high(false) < high(true))
    }

    /** From the top of the screen to 10 above the title. */
    @Test fun `the computer stands above it, however much it needs`() {
        for (line in File("src/main/assets/edges.txt").readText().let(DeviceArt::readEdges)) for (below in listOf(PIN, 397f, 450f, 522f)) {
            val all = line.value
            val spot = Plan(DpSize(360.dp, 640.dp), 24f, 24f, 0f, 0f, below, 1f, 640f, isPin = true).spot(all, 1f)
            val foot = spot.center.y + (all.foot.y - 0.5f) * spot.box.height
            assertEquals("${line.key} over $below", 640 - 24 - below - 10, foot, 0.1f)
            assertTrue("${line.key} over $below is too high", foot - all.rest.height * spot.box.height >= 23.9f)
        }
    }

    @Test fun `a title gets smaller for two lines, but not smaller than it is normally`() {
        val large = Density(3f, 2f)
        // Android enlarges big letters less than small ones: at 200 % it makes 28 of 16, not 32.
        assertEquals(28f, with(large) { titleSize { true }.toDp().value }, 0.01f)
        assertEquals(25f, with(large) { titleSize { it.toDp().value <= 25.5f }.toDp().value }, 0.01f)
        assertEquals(16f, with(large) { titleSize { false }.toDp().value }, 0.01f)
        assertEquals(16f, with(Density(3f, 1f)) { titleSize { false }.toDp().value }, 0.01f)
    }
}
