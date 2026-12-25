package com.biskremer.tiptop

import androidx.compose.ui.unit.DpSize
import androidx.compose.ui.unit.dp
import com.biskremer.tiptop.ui.DeviceArt
import com.biskremer.tiptop.ui.DeviceLook
import com.biskremer.tiptop.ui.LETTERS
import com.biskremer.tiptop.ui.LOOKS
import com.biskremer.tiptop.ui.ONE_SHAPES
import com.biskremer.tiptop.ui.PIN
import com.biskremer.tiptop.ui.Plan
import com.biskremer.tiptop.ui.SIDE_LOOKS
import com.biskremer.tiptop.ui.besideKeyboard
import com.biskremer.tiptop.ui.canTap
import com.biskremer.tiptop.ui.looksRoom
import com.biskremer.tiptop.ui.scrollFor
import java.io.File
import java.security.MessageDigest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** Where the computers stand on an upright phone. */
class StageTest {
    private class Phone(val wide: Int, val high: Int, val top: Float, val toName: Float, val whileTyping: Float, val abovePin: Float) {
        fun plan(below: Float = 0f, free: Float = high.toFloat()) = Plan(DpSize(wide.dp, high.dp), top, 24f, 0f, 0f, below, 1f, free)
    }
    private val phones = listOf(Phone(360, 640, 24f, 48f, 14f, 10f), Phone(411, 914, 52f, 64f, 24f, 20f))

    private val list = File("src/main/assets/edges.txt").readText()
    private val edges = DeviceArt.readEdges(list)
    private val looks = DeviceLook.Kind.entries.flatMap { kind -> kind.shapes.keys.flatMap { shape -> DeviceLook.Finish.entries.map { DeviceLook(kind, shape, it).id } } }

    private fun every(check: (String, Phone, DeviceArt.Edges) -> Unit) { for (phone in phones) for (look in looks) check("$look on ${phone.wide} x ${phone.high}", phone, edges.getValue(look)) }
    /** Where its lowest pixel ends up on the screen. */
    private fun foot(plan: Plan, all: DeviceArt.Edges, turned: Float = 0f, lift: Float = 0f) =
        plan.spot(all, turned, lift).let { it.center.y + ((if (turned == 1f) all.foot.y else all.rest.bottom) - 0.5f) * it.box.height }

    @Test fun `the list was measured in the pictures that are shipped`() {
        val pictures = File("../../mac/Resources/Devices")
        assertEquals(looks.toSet(), edges.keys)
        for (line in list.trim().lines()) {
            val look = line.substringBefore(" ")
            val hash = MessageDigest.getInstance("SHA-256").run { for (step in listOf("00", "15")) update(pictures.resolve("$look-$step.webp").readBytes()); digest() }
            assertEquals("$look was changed: run design/devices/edges.py", hash.take(8).joinToString("") { "%02x".format(it) }, line.substringAfterLast(" "))
        }
    }

    @Test fun `every computer stands on one line, as far above its name`() {
        for (phone in phones) assertEquals(1, looks.map { Math.round(foot(phone.plan(), edges.getValue(it)) * 10) }.toSet().size)
        every { what, phone, all ->
            val plan = phone.plan()
            for (turned in listOf(0f, 1f)) assertEquals(what, phone.toName, plan.begin(plan.spot(all, turned).floor) + LETTERS - foot(plan, all, turned), 0.1f)
        }
    }

    /** 198 with a link under the button, 194 with a message in two lines, 225 with both. */
    @Test fun `more words lift all of it and leave the distance as it is`() = every { what, phone, all ->
        val plan = phone.plan()
        for (high in listOf(150f, 198f, 194f, 225f)) {
            val lift = plan.lift(high)
            val spot = plan.spot(all, 0f, lift)
            val name = plan.begin(spot.floor)
            assertEquals(what, phone.toName, name + LETTERS - foot(plan, all, lift = lift), 0.1f)
            assertTrue("$what: on the dots", name + high <= phone.high - 24 - 27 - 7 - 7.9f)
            val top = spot.center.y + (all.rest.top - 0.5f) * spot.box.height
            assertTrue("$what: under the top row", top >= phone.top + 48)
        }
    }

    @Test fun `it stays above the name that is being typed`() = every { what, phone, all ->
        val plan = phone.plan(free = phone.high - 336f)
        assertEquals(what, phone.whileTyping, plan.begin(plan.spot(all, 0f).floor) - foot(plan, all), 0.1f)
    }

    @Test fun `the button goes and comes with the keyboard`() {
        assertEquals(listOf(1f, 0.5f, 0f, 0f), listOf(0f, 60f, 120f, 336f).map(::besideKeyboard))
    }

    @Test fun `a tap opens nothing while a name is typed`() {
        assertTrue(canTap(isPhone = true, renaming = false, keyboard = 0f) && canTap(isPhone = false, renaming = false, keyboard = 0f))
        assertTrue(!canTap(isPhone = true, renaming = true, keyboard = 336f) && !canTap(isPhone = false, renaming = true, keyboard = 0f))
        assertTrue("The keyboard was put away with Back", canTap(isPhone = true, renaming = true, keyboard = 0f))
    }

    /** Four rows of shapes, without and with the switch for the wallpaper. */
    @Test fun `it stays above twelve shapes`() {
        for (hasSwitch in listOf(false, true)) every { what, phone, all ->
            val above = phone.top + 48
            val below = looksRoom(12, hasSwitch, isPhone = true, free = phone.high - 24 - above)
            assertEquals(what, if (phone.high == 640) 344f else if (hasSwitch) 569f else 516f, below, 0.01f)
            val spot = phone.plan(below = below).spot(all, 0f)
            assertTrue("$what: on the looks", spot.center.y + (all.rest.bottom - 0.5f) * spot.box.height <= phone.high - 24 - below - 9.9f)
            assertTrue("$what: under the top row", spot.center.y + (all.rest.top - 0.5f) * spot.box.height >= above - 0.1f)
            assertTrue("$what: too small", all.rest.height * spot.box.height >= 60 && all.rest.width * spot.box.width >= 80)
        }
    }

    /** From 221 the looks are under the computer: see the next test. */
    @Test fun `half a phone shows a row of shapes under a computer that isn't too small`() {
        for (free in listOf(225, 230, 280, 350, 359, 360, 450)) for (look in looks) {
            val what = "$look with $free"
            val high = 52 + 48 + free
            val below = looksRoom(12, hasSwitch = true, isPhone = true, free.toFloat())
            assertTrue("$what: no shapes", below >= ONE_SHAPES)
            val all = edges.getValue(look)
            val spot = Plan(DpSize(411.dp, high.dp), 52f, 0f, 0f, 0f, below, 1f, high.toFloat(), isLook = true).spot(all, 0f)
            assertTrue("$what: too small", all.rest.height * spot.box.height >= 59.9f)
            assertTrue("$what: on the looks", spot.center.y + (all.rest.bottom - 0.5f) * spot.box.height <= high - below - 9.9f)
            assertTrue("$what: under the top row", spot.center.y + (all.rest.top - 0.5f) * spot.box.height >= 100 - 0.1f)
        }
        assertEquals("Lower than that the shapes come first", ONE_SHAPES, looksRoom(12, hasSwitch = true, isPhone = true, free = 200f), 0f)
    }

    @Test fun `the looks stand where both have room in a small window`() {
        fun plan(wide: Int, high: Int, isLook: Boolean = true, shapes: Int = 5) = Plan(DpSize(wide.dp, high.dp), 24f, 0f, 0f, 0f, looksRoom(shapes, hasSwitch = true, isPhone = true, high - 72f), 1f, high.toFloat(), isLook)
        for ((wide, high) in listOf(411 to 440, 411 to 385, 360 to 310, 360 to 293)) assertTrue("$wide x $high", plan(wide, high).isPhone && plan(wide, high).panel.width == wide.toFloat())
        for ((wide, high) in listOf(411 to 255, 360 to 267)) {
            val low = plan(wide, high)
            assertTrue("$wide x $high", !low.isPhone && low.panel.width >= SIDE_LOOKS && low.coversTop)
            assertTrue("$wide x $high: no computer", low.panel.left >= 48)
        }
        assertEquals("A floating window narrower than the looks", 0f, plan(300, 200).panel.left)
        // Sideways only large phones stay as they are. On a small one the looks need more than their half.
        assertEquals(891 * 0.54f, plan(891, 411).panel.left)
        assertEquals(328f, plan(640, 360).panel.left)
        assertEquals("And without the looks", 640 * 0.54f, plan(640, 360, isLook = false).panel.left)
        // There is one "Done", with twelve shapes too.
        assertTrue(plan(891, 411).coversTop && plan(891, 411, shapes = 12).coversTop && !plan(891, 411, isLook = false).coversTop)
        assertTrue(!plan(411, 385, isLook = false).isPhone)
        assertEquals(411 * 0.54f, plan(411, 255, isLook = false).panel.left)
    }

    @Test fun `what scrolls along doesn't move the shapes away`() {
        assertEquals(0, scrollFor(0, rows = 1, most = 100, room = 130, under = 139))
        assertEquals(245, scrollFor(3, rows = 4, most = 363, room = 130, under = 139))
    }

    @Test fun `the chosen shape can be seen when the looks open`() {
        for (room in listOf(120, 200, 354)) for (row in 0..3) {
            val scrolled = scrollFor(row, rows = 4, most = 354 - room, room = room)
            assertTrue("row $row in $room", row * 89.5f >= scrolled - 1 && row * 89.5f + 85.5f <= scrolled + room + 1)
        }
        assertEquals("All of them have room", 0, scrollFor(3, rows = 4, most = 0, room = 354))
    }

    @Test fun `it stays above the PIN`() = every { what, phone, all ->
        assertEquals(what, phone.abovePin, phone.high - 24 - PIN - foot(phone.plan(below = PIN), all, turned = 1f), 0.1f)
        assertTrue(what, foot(phone.plan(below = LOOKS), all) <= phone.high - 24 - LOOKS - 9.9f)
    }
}
