package com.biskremer.tiptop

import com.biskremer.tiptop.engine.Display
import com.biskremer.tiptop.screen.SeenDisplays
import com.biskremer.tiptop.screen.SeenDisplays.Note
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class SeenDisplaysTest {
    private val asked = mutableListOf<UInt>()
    private var letGo = 0
    private fun list(vararg ids: UInt) = ids.map { Display(it, it.toInt() * 2000, 0, 1920u, 1080u) }
    private fun TestScope.pass(milliseconds: Long) { advanceTimeBy(milliseconds); runCurrent() }
    private fun TestScope.begun(vararg ids: UInt) = SeenDisplays(backgroundScope, { letGo++ }) { asked += it; true }.apply { listed(list(*ids)); sees(ids[0]) }

    @Test fun `with one display there is nothing to choose`() = runTest {
        val displays = begun(1u)
        assertTrue(displays.list.isEmpty())
        displays.next()
        assertTrue(asked.isEmpty())
    }

    @Test fun `a quick change says nothing, and lets go of all keys first`() = runTest {
        val displays = begun(1u, 2u)
        displays.next()
        assertEquals(listOf(2u) to 1, asked.toList() to letGo)
        assertEquals("Still the old one", 1u, displays.shown)
        pass(900)
        displays.sees(2u)
        pass(10_000)
        assertEquals(2u, displays.shown)
        assertNull(displays.slowNumber); assertNull(displays.note)
        assertEquals("Not back to the old one later", listOf(2u), asked)
    }

    @Test fun `after a second it says which one, after five that it can't, and asks for the old one again`() = runTest {
        val displays = begun(1u, 2u)
        displays.choose(2u)
        pass(1001)
        assertEquals(2, displays.slowNumber)
        pass(4000)
        assertNull(displays.slowNumber)
        assertEquals(Note.CannotShow(2), displays.note)
        assertEquals(listOf(2u, 1u), asked)
    }

    @Test fun `pressed again while it changes it goes one further, and choosing the old one ends it`() = runTest {
        val displays = begun(1u, 2u, 3u)
        displays.next(); displays.next()
        assertEquals(listOf(2u, 3u), asked)
        displays.choose(1u)
        pass(6000)
        assertEquals(listOf(2u, 3u, 1u), asked)
        assertNull(displays.note)
    }

    @Test fun `the list again means that it can't be shown`() = runTest {
        val displays = begun(1u, 2u)
        displays.choose(2u)
        displays.listed(list(1u, 2u))
        assertEquals(Note.CannotShow(2), displays.note)
    }

    @Test fun `when the shown one is unplugged the next picture says so, with its old number`() = runTest {
        val displays = begun(1u, 2u)
        displays.choose(2u)
        displays.sees(2u)
        displays.listed(list(1u))
        assertNull("Not before one sees another", displays.note)
        displays.sees(1u)
        assertEquals(Note.Gone(2), displays.note)
        pass(4001)
        assertNull(displays.note)
        assertTrue(displays.list.isEmpty())
    }

    @Test fun `the hint about typing stays until a click`() = runTest {
        val displays = begun(1u, 2u)
        displays.typedInVain()
        pass(60_000)
        assertEquals(Note.ClickFirst, displays.note)
        displays.clicked()
        assertNull(displays.note)
    }
}
