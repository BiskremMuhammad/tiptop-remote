package com.biskremer.tiptop

import com.biskremer.tiptop.account.Account
import com.biskremer.tiptop.account.StartingOwn
import com.biskremer.tiptop.account.Trouble
import com.biskremer.tiptop.ui.OwnStep
import com.biskremer.tiptop.ui.known
import com.biskremer.tiptop.ui.ownProblem
import com.biskremer.tiptop.ui.ownStep
import com.biskremer.tiptop.ui.takeOffNote
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.yield
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** "Not your account? Start your own", and the ways to sign in. */
class StartOwnTest {
    private val own = StartingOwn().apply { open() }

    @Test fun `the second sign-in waits for the button`() = runBlocking {
        var asked = 0
        val run = launch(start = CoroutineStart.UNDISPATCHED) { own.run({ null }) { repeat(2) { own.beforeAsking(); asked++ } } }
        assertEquals(1, asked)
        assertTrue(own.waitsForPress && own.canLeave && own.isOnceMore)
        assertEquals(OwnStep.Ask, ownStep(own, mayBeListed = false))
        own.goOn()
        run.join()
        assertEquals(2, asked)
        assertFalse(own.isWorking || own.waitsForPress || own.isOnceMore)
    }

    @Test fun `back instead of a second sign-in ends it`() = runBlocking {
        var isCancelled = false
        val run = launch(start = CoroutineStart.UNDISPATCHED) {
            own.run({ null }) { own.beforeAsking(); try { own.beforeAsking() } catch (_: CancellationException) { isCancelled = true } }
        }
        own.back()
        run.join()
        assertTrue(isCancelled)
        assertFalse(own.isOpen || own.isWorking || own.waitsForPress)
    }

    @Test fun `nobody leaves the page while it works`() = runBlocking {
        val run = launch(start = CoroutineStart.UNDISPATCHED) { own.run({ null }) { yield() } }
        assertFalse(own.canLeave)
        assertEquals("Whatever the list says", OwnStep.Working, ownStep(own, mayBeListed = true))
        run.join()
        assertTrue(own.canLeave)
        assertEquals(OwnStep.Unsure, ownStep(own, mayBeListed = true))
    }

    @Test fun `it can be tried again unless it can't work`() = runBlocking {
        for (trouble in Trouble.entries) {
            val own = StartingOwn().apply { open(); run({ trouble }) {} }
            val isOver = trouble != Trouble.Known && trouble != Trouble.Other
            assertEquals("$trouble", if (isOver) OwnStep.Over else OwnStep.Ask, ownStep(own, mayBeListed = false))
            own.left()
            assertNull("Another account is another try", own.end)
            assertFalse(own.isOpen)
        }
    }

    @Test fun `after another account than before they can try again with the first one`() = runBlocking {
        for (trouble in listOf(Trouble.MadeAccount, Trouble.NoNewAccounts, Trouble.NotDone)) {
            val own = StartingOwn().apply { open(); run({ trouble }) {}; back() }
            assertEquals(if (trouble == Trouble.MadeAccount) null else trouble, own.end)
        }
    }

    @Test fun `the words name the way they came by`() {
        assertEquals("This account was made with your Google sign-in, so Google can’t leave it.", ownProblem(Trouble.MadeAccount, "x", "Google", false))
        assertEquals("New accounts aren’t open yet. Nothing has changed.", ownProblem(Trouble.NoNewAccounts, "x", "Google", false))
        assertEquals("That didn’t work. Try again.", ownProblem(Trouble.Other, "x", "Google", true))
        assertEquals("x", ownProblem(Trouble.Known, "x", "Google", true))
        assertEquals("Continue with Apple once more.", ownProblem(null, null, "Apple", true))
        assertNull(ownProblem(null, null, "Apple", false))
    }

    @Test fun `only ways this app knows are listed, first the one that made the account`() {
        val apple = Account.Way("apple", false)
        val google = Account.Way("google", true)
        assertEquals(listOf(google, apple), known(listOf(apple, Account.Way("other", false), google, apple)))
        assertEquals("Devices added with it stay. Remove any you don’t know. Sign in with Google from now on.", takeOffNote(listOf(google)))
        assertEquals("Devices added with it stay. Remove any you don’t know.", takeOffNote(emptyList()))
    }
}
