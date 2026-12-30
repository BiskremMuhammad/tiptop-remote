package com.biskremer.tiptop

import com.biskremer.tiptop.engine.Display
import com.biskremer.tiptop.screen.SeenDisplays
import com.biskremer.tiptop.screen.SmallPictures
import kotlinx.coroutines.test.TestScope
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class SmallPicturesTest {
    private val asked = mutableListOf<Boolean>()
    /** The copies of the screen that are being made. */
    private val copies = mutableListOf<(String?) -> Unit>()
    private val displays = SeenDisplays(TestScope(), {}, { 60.0 }) { true }
    private val pictures = SmallPictures<String>(displays, { asked += it }) { copies += it }
    private fun listed(vararg ids: UInt) { displays.listed(ids.map { Display(it, it.toInt() * 2000, 0, 1920u, 1080u) }); pictures.look() }
    private fun sees(id: UInt) { displays.sees(id); pictures.look() }
    private fun begun() { listed(1u, 2u, 3u); sees(1u); pictures.isInFront = true }

    @Test fun `they are asked for while the choice is open, and gone with it`() {
        begun()
        assertTrue(asked.isEmpty() && copies.isEmpty())
        pictures.opened()
        assertEquals(listOf(true), asked)
        copies.single()("own"); pictures.arrived(2u, "two")
        assertEquals(mapOf(1u to "own", 2u to "two"), pictures.all)
        pictures.closed()
        assertEquals(listOf(true, false), asked)
        assertTrue(pictures.all.isEmpty())
        pictures.arrived(3u, "late")
        assertTrue(pictures.all.isEmpty())
    }

    @Test fun `behind another app or the lock they are gone at once, and new ones come after it`() {
        begun(); pictures.opened(); copies[0]("own"); pictures.arrived(2u, "two")
        pictures.isInFront = false
        assertTrue(pictures.all.isEmpty())
        pictures.arrived(3u, "late")
        assertTrue(pictures.all.isEmpty())
        pictures.isInFront = true
        assertEquals(listOf(true, false, true), asked)
        copies[1]("new")
        assertEquals(mapOf(1u to "new"), pictures.all)
    }

    @Test fun `opened behind the lock nothing is asked for`() {
        listed(1u, 2u); sees(1u); pictures.opened()
        assertTrue(asked.isEmpty() && copies.isEmpty())
    }

    @Test fun `a computer with one display, or one that sent no list, is never asked`() {
        pictures.isInFront = true
        pictures.opened(); pictures.closed()
        listed(1u); sees(1u)
        pictures.opened(); pictures.closed()
        assertTrue(asked.isEmpty() && copies.isEmpty())
    }

    @Test fun `the list takes the place of the controls without asking twice`() {
        begun(); pictures.opened(); pictures.opened(); pictures.closed()
        assertEquals(listOf(true), asked)
        pictures.closed()
        assertEquals(listOf(true, false), asked)
    }

    @Test fun `a copy of the screen counts only for the display it was made of, and for this opening`() {
        begun(); pictures.opened()
        sees(2u)
        copies[0]("one")
        assertTrue(pictures.all.isEmpty())
        copies[1]("two")
        assertEquals(mapOf(2u to "two"), pictures.all)
        pictures.closed(); pictures.opened(); pictures.closed(); pictures.opened()
        copies[2]("old")
        assertTrue(pictures.all.isEmpty())
        copies[3]("new")
        assertEquals(mapOf(2u to "new"), pictures.all)
    }

    @Test fun `one that is unplugged goes, and none also drops the older one`() {
        begun(); pictures.opened(); pictures.arrived(2u, "two"); pictures.arrived(3u, "three")
        pictures.arrived(3u, null)
        assertEquals(setOf(2u), pictures.all.keys)
        listed(1u, 3u)
        assertTrue(pictures.all.isEmpty())
        pictures.arrived(2u, "gone")
        assertTrue(pictures.all.isEmpty())
        listed(1u)
        assertEquals("With one left there is no choice", listOf(true, false), asked)
    }
}
