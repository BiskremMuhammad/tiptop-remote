package com.biskremer.tiptop

import com.biskremer.tiptop.account.Account
import com.biskremer.tiptop.account.PretendAccount
import com.biskremer.tiptop.account.StartingOwn
import com.biskremer.tiptop.account.Trouble
import com.biskremer.tiptop.ui.OwnStep
import com.biskremer.tiptop.ui.Standing
import com.biskremer.tiptop.ui.WaysToSignIn
import com.biskremer.tiptop.ui.ownProblem
import com.biskremer.tiptop.ui.ownStep
import com.biskremer.tiptop.ui.takeOffNote
import com.biskremer.tiptop.ui.wayRows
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
        assertEquals("This account was made with your Google sign-in, so Google can’t leave it.", ownProblem(Trouble.MadeAccount, "x", "Google", "phone", false))
        assertEquals("New accounts aren’t open yet. Nothing has changed.", ownProblem(Trouble.NoNewAccounts, "x", "Google", "phone", false))
        for (trouble in listOf(Trouble.NotDone, Trouble.Known, Trouble.Other)) assertEquals("x", ownProblem(trouble, "x", "Google", "phone", true))
        assertEquals("That account had added this tablet. It’s off again. Continue with Apple once more.", ownProblem(null, null, "Apple", "tablet", true))
        assertNull(ownProblem(null, null, "Apple", "phone", false))
    }

    @Test fun `it says why they sign in again only after they did it once`() = runBlocking {
        own.wasUnsure()
        assertFalse("Off that list before the first sign-in", own.isOnceMore)
        own.run({ null }) { own.beforeAsking() }
        own.wasUnsure()
        assertTrue(own.isOnceMore)
    }

    @Test fun `a way that was taken off stays in the list and says so`() = runBlocking {
        val ways = WaysToSignIn(PretendAccount(PretendAccount.Scene.devices))
        assertNull("No guess before the server has answered", ways.ways)
        ways.read()
        assertEquals(listOf("google" to Standing.Made, "apple" to Standing.On), wayRows(ways.ways!!))
        ways.takeOff("apple")
        assertEquals(listOf("google" to Standing.Made, "apple" to Standing.Off), wayRows(ways.ways!!))
        assertEquals("Apple is off your account", ways.said)
    }

    @Test fun `a way that can't be taken off stays, with the reason`() = runBlocking {
        for ((ends, words) in listOf("made" to "Apple made this account, so it stays.", "failed" to "That didn’t work. Try again.")) {
            val ways = WaysToSignIn(PretendAccount(PretendAccount.Scene.devices, ownEnds = ends))
            ways.read()
            ways.takeOff("apple")
            assertEquals(words, ways.problem)
            assertFalse(wayRows(ways.ways!!).any { it.second == Standing.Off })
        }
    }

    @Test fun `both ways are always listed, first the one that made the account`() {
        val apple = Account.Way("apple", false)
        val google = Account.Way("google", true)
        assertEquals(listOf("google" to Standing.Made, "apple" to Standing.On), wayRows(listOf(apple, Account.Way("other", false), google)))
        assertEquals(listOf("apple" to Standing.Made, "google" to Standing.Off), wayRows(listOf(Account.Way("apple", true))))
        assertEquals("Devices added with it stay. Remove any you don’t know. From now on, sign in with Google on every device.", takeOffNote(listOf(google)))
        assertEquals("Devices added with it stay. Remove any you don’t know.", takeOffNote(emptyList()))
    }
}
