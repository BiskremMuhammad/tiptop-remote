package com.biskremer.tiptop

import com.biskremer.tiptop.engine.PinQuestion
import com.biskremer.tiptop.engine.Verdict
import com.biskremer.tiptop.security.AppLock
import com.biskremer.tiptop.security.AppLock.Answer
import com.biskremer.tiptop.security.AppLock.Page
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The same cases as `AppLockTests` in Swift, and those that only Android has. */
class AppLockTest {
    private val AppLock.shown get() = shows(ownQuestion = false, computerIsOpen = false)
    private fun inFront() = AppLock().apply { toFront() }
    private fun unlocked() = inFront().apply { assertTrue(answered(askByItself()!!, Answer.Yes)) }
    private fun cancelled() = inFront().apply { assertFalse(answered(askByItself()!!, Answer.Cancelled)) }
    private fun AppLock.leave() { behind(); left() }
    private fun AppLock.comeBack() { visible(); toFront() }

    @Test fun `it starts locked and asks once it is in front`() {
        val lock = AppLock()
        assertTrue(lock.isLocked && lock.shown == Page.Asking)
        assertNull(lock.askByItself())
        lock.toFront()
        assertNotNull(lock.askByItself())
        assertTrue(lock.isLocked)
    }

    @Test fun `a yes opens it, and then nothing is asked`() = unlocked().run {
        assertEquals(Page.Open, shown)
        usePin()
        assertTrue(askByItself() == null && ask() == null && checkPin() == null && shown == Page.Open)
    }

    @Test fun `the question does not ask in a circle`() = inFront().run {
        val ticket = askByItself()!!
        behind()
        assertEquals(Page.Asking, shows(ownQuestion = true, computerIsOpen = false))
        assertNull(askByItself())
        assertTrue(answered(ticket, Answer.Yes))
        assertEquals(Page.Covered, shown)
        toFront()
        assertTrue(shown == Page.Open && askByItself() == null)
    }

    @Test fun `a look at the recent apps only covers`() = unlocked().run {
        behind()
        assertTrue(shown == Page.Covered && !isLocked)
        toFront()
        assertTrue(shown == Page.Open && askByItself() == null)
    }

    @Test fun `leaving locks at once, and coming back asks`() = unlocked().run {
        leave()
        assertTrue(isLocked && shown == Page.Asking && askByItself() == null)
        visible()
        assertNull(askByItself())
        toFront()
        assertTrue(askByItself() != null && shown == Page.Asking)
    }

    @Test fun `our own question does not cover unless the app is left`() = unlocked().run {
        behind()
        assertEquals(Page.Open, shows(ownQuestion = true, computerIsOpen = false))
        left()
        assertTrue(isLocked && shows(ownQuestion = true, computerIsOpen = false) == Page.Asking)
    }

    @Test fun `an open computer is covered even under our own question`() = unlocked().run {
        assertEquals(Page.Open, shows(ownQuestion = true, computerIsOpen = true))
        behind()
        assertEquals(Page.Covered, shows(ownQuestion = true, computerIsOpen = true))
    }

    @Test fun `a late yes does nothing`() = inFront().run {
        val old = askByItself()!!
        leave()
        assertFalse(answered(old, Answer.Yes))
        comeBack()
        assertFalse(answered(old, Answer.Yes))
        val new = askByItself()!!
        assertTrue(!answered(old, Answer.Yes) && isLocked)
        assertTrue(answered(new, Answer.Yes))
        leave(); comeBack()
        assertTrue(!answered(new, Answer.Yes) && !answered(new, Verdict.Right) && isLocked)
    }

    @Test fun `of two questions in one lock the first comes too late`() = inFront().run {
        val first = askByItself()!!
        answered(first, Answer.Cancelled)
        val second = ask()!!
        assertTrue(!answered(first, Answer.Yes) && isLocked)
        assertTrue(answered(second, Answer.Yes))
    }

    @Test fun `after Cancel it waits for a tap`() = cancelled().run {
        behind(); toFront()
        assertTrue(askByItself() == null && shown == Page.Choices)
        val ticket = ask()!!
        assertTrue(shown == Page.Asking && ask() == null)
        assertTrue(answered(ticket, Answer.Yes))
    }

    @Test fun `leaving after Cancel asks again`() = cancelled().run { leave(); comeBack(); assertNotNull(askByItself()) }

    @Test fun `a question the system took away is asked once more`() = inFront().run {
        assertFalse(answered(askByItself()!!, Answer.TakenAway))
        assertEquals(Page.Asking, shown)
        assertFalse(answered(askByItself()!!, Answer.TakenAway))
        assertTrue(askByItself() == null && shown == Page.Choices && isLocked)
    }

    @Test fun `everything but a yes stays locked`() {
        for (answer in Answer.entries - Answer.Yes) inFront().run {
            assertFalse(answered(askByItself()!!, answer))
            assertTrue(answer.name, isLocked && shown != Page.Open && shown != Page.Covered)
        }
    }

    @Test fun `without a screen lock it says so and can be tried again`() = inFront().run {
        answered(askByItself()!!, Answer.Impossible)
        assertTrue(shown == Page.Impossible && askByItself() == null && ask() != null)
    }

    @Test fun `the PIN opens it too`() = cancelled().run {
        assertNull(checkPin())
        usePin()
        assertEquals(Page.Pin(PinQuestion.First), shown)
        val wrong = checkPin()!!
        assertNull(checkPin())
        assertFalse(answered(wrong, Verdict.Wrong(4u)))
        assertEquals(Page.Pin(PinQuestion.Wrong(4u)), shown)
        assertTrue(answered(checkPin()!!, Verdict.Right))
        assertEquals(Page.Open, shown)
    }

    @Test fun `a PIN that is off goes back to the choices`() = cancelled().run {
        usePin()
        assertTrue(!answered(checkPin()!!, Verdict.Locked) && shown == Page.Choices && isLocked)
    }

    @Test fun `a right PIN that comes late does nothing, and its page is gone`() = cancelled().run {
        usePin()
        val ticket = checkPin()!!
        leave()
        assertEquals(Page.Asking, shown)
        assertFalse(answered(ticket, Verdict.Right))
        comeBack()
        assertTrue(!answered(ticket, Verdict.Right) && isLocked)
    }

    // The device's own PIN may be asked on a page of its own. That looks as if the app was left.

    @Test fun `a page of our own question is no new lock`() = inFront().run {
        val ticket = askByItself()!!
        assertTrue(getsOwnPage(ticket))
        behind()
        assertFalse(left())
        visible()
        assertNull(askByItself())
        assertTrue(answered(ticket, Answer.Yes))
        toFront()
        assertTrue(shown == Page.Open && askByItself() == null)
    }

    @Test fun `a yes that arrives while nobody sees the app does nothing, and is not asked for ever`() = inFront().run {
        var asked = 0
        repeat(5) {
            askByItself()?.let { ticket -> asked++; getsOwnPage(ticket); leave(); assertFalse(answered(ticket, Answer.Yes)); comeBack() }
        }
        assertEquals(2, asked)
        assertTrue(isLocked && shown == Page.Choices)
    }

    @Test fun `only the open question gets a page, and only for itself`() = inFront().run {
        val first = askByItself()!!
        getsOwnPage(first)
        answered(first, Answer.Cancelled)
        assertFalse(getsOwnPage(first))
        val second = ask()!!
        behind()
        assertTrue("The next one is an ordinary one again", left())
        assertFalse(answered(second, Answer.Yes))
    }

    @Test fun `an unlocked app locks also under a question of its own`() = unlocked().run { behind(); assertTrue(left() && isLocked) }
}
