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
    /** In the test's own time, when the last piece came. */
    private var piece = -60_000L
    private fun list(vararg ids: UInt) = ids.map { Display(it, it.toInt() * 2000, 0, 1920u, 1080u) }
    private fun TestScope.pass(milliseconds: Long) { advanceTimeBy(milliseconds); runCurrent() }
    private fun TestScope.begun(vararg ids: UInt) = SeenDisplays(backgroundScope, { letGo++ }, { (testScheduler.currentTime - piece) / 1000.0 }) { asked += it; true }.apply { listed(list(*ids)); sees(ids[0]) }

    @Test fun `with one display there is nothing to choose`() = runTest {
        val displays = begun(1u)
        assertTrue(displays.list.isEmpty())
        displays.next()
        assertTrue(asked.isEmpty())
    }

    @Test fun `a computer that sent no list is asked for nothing`() = runTest {
        val displays = SeenDisplays(backgroundScope, { letGo++ }, { 60.0 }) { asked += it; true }
        displays.next(); displays.choose(1u); displays.clicked()
        pass(10_000)
        assertTrue(displays.list.isEmpty())
        assertTrue(asked.isEmpty()); assertEquals(0, letGo)
        assertNull(displays.shown); assertNull(displays.slowNumber); assertNull(displays.note)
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

    @Test fun `three quick presses go to the first again, and one seen on the way ends nothing`() = runTest {
        val displays = begun(1u, 2u, 3u)
        displays.next(); displays.next()
        displays.sees(2u)
        displays.next()
        assertEquals(listOf(2u, 3u, 1u), asked)
        displays.sees(3u)
        pass(1001)
        assertEquals("Still on the way to the first", 1, displays.slowNumber)
        displays.sees(1u)
        assertNull(displays.slowNumber)
        pass(10_000)
        assertNull(displays.note)
        // The last wish never comes.
        displays.next(); displays.next(); displays.sees(2u)
        pass(5001)
        assertEquals(Note.CannotShow(3), displays.note)
        assertEquals("Back to the one that is seen", 2u, asked.last())
    }

    @Test fun `on a slow line the five seconds begin with the last piece`() = runTest {
        val displays = begun(1u, 2u)
        displays.choose(2u)
        repeat(12) { pass(1000); piece = testScheduler.currentTime }
        assertEquals(2 to listOf(2u), displays.slowNumber to asked)
        assertNull(displays.note)
        pass(4900)
        assertNull(displays.note)
        pass(200)
        assertEquals(Note.CannotShow(2), displays.note)
        assertEquals(listOf(2u, 1u), asked)
    }

    @Test fun `the old display goes on moving, and after twenty seconds it gives up all the same`() = runTest {
        val displays = begun(1u, 2u)
        displays.choose(2u)
        repeat(199) { pass(100); piece = testScheduler.currentTime }
        assertNull(displays.note)
        pass(200)
        assertEquals(Note.CannotShow(2), displays.note)
        assertEquals(listOf(2u, 1u), asked)
    }

    @Test fun `unplugged while another one is asked for, nothing is said until the next picture`() = runTest {
        val displays = begun(1u, 2u, 3u)
        displays.choose(2u); displays.sees(2u); asked.clear()
        displays.choose(1u)
        displays.listed(list(1u, 3u))
        assertNull(displays.note)
        displays.sees(1u)
        assertEquals(Note.Gone(2), displays.note)
        assertEquals(listOf(1u), asked)
    }

    @Test fun `with one display left the hint about typing goes`() = runTest {
        val displays = begun(1u, 2u)
        displays.typedInVain()
        displays.listed(list(1u))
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
