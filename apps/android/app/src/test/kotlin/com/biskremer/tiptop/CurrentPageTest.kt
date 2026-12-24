package com.biskremer.tiptop

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class CurrentPageTest {
    private var left = 0
    private val current = CurrentPage { left++ }
    private val old = Any()
    private val new = Any()
    private fun open(page: Any) { current.begins(page); current.visible(page) }

    @Test fun `each time it stops, the app was left`() {
        open(old)
        assertEquals(0, left)
        current.stopped(old); current.stopped(old)
        assertEquals(1, left)
        current.visible(old); current.stopped(old)
        assertEquals(2, left)
    }

    @Test fun `an old one that stops late says nothing, and the app was still left once`() {
        open(old)
        open(new)
        assertEquals("At the change, so it locks", 1, left)
        assertTrue(!current.isIt(old) && current.isIt(new))
        current.stopped(old); current.ended(old)
        assertTrue(left == 1 && current.isIt(new))
        current.stopped(new)
        assertEquals(2, left)
    }

    @Test fun `an old one that comes back counts again`() {
        open(old)
        open(new)
        current.stopped(new); current.ended(new)
        assertEquals(2, left)
        current.visible(old)
        assertTrue(current.isIt(old) && left == 2)
        current.stopped(old)
        assertEquals(3, left)
    }

    @Test fun `an old one that comes back over the new one takes over, and that is left once`() {
        open(old)
        open(new)
        current.visible(old)
        assertTrue(current.isIt(old) && left == 2)
        current.stopped(new)
        assertEquals(2, left)
    }

    @Test fun `one after the other counts once`() {
        open(old); current.stopped(old); current.ended(old)
        open(new)
        assertEquals(1, left)
    }
}
