package com.biskremer.tiptop

import com.biskremer.tiptop.account.Account
import com.biskremer.tiptop.account.Account.Phase
import com.biskremer.tiptop.account.AsNew
import com.biskremer.tiptop.account.Left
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
    private val asNew = AsNew("other", "google", hadPairs = false)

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
            val isOver = trouble == Trouble.MadeAccount || trouble == Trouble.NoNewAccounts || trouble == Trouble.NotDone
            assertEquals("$trouble", if (isOver) OwnStep.Over else OwnStep.Ask, ownStep(own, mayBeListed = false))
        }
    }

    @Test fun `the page closes once this device is somewhere else`() {
        own.phaseIs(Phase.Waiting(null))
        assertTrue(own.isOpen)
        own.phaseIs(Phase.Working)
        assertFalse(own.isOpen)
        val new = StartingOwn(asNew)
        for (phase in listOf(Phase.SignedOut, Phase.Working)) { new.phaseIs(phase); assertTrue("With new keys it begins signed out", new.isOpen) }
        new.phaseIs(Phase.Waiting(null))
        assertFalse("They have an account of their own", new.isOpen)
    }

    @Test fun `with new keys the page stays until the sign-in was taken`() = runBlocking {
        suspend fun after(trouble: Trouble?, work: StartingOwn.() -> Unit) = StartingOwn(asNew).apply { run({ trouble }) { work() } }.isOpen
        assertTrue("No to Google", after(null) {})
        assertTrue("No to Apple, in the browser", after(null) { answered() })
        assertFalse("No to the biometric: it has left already", after(null) { answered(); ownerAsked() })
        assertTrue("Offline before Google", after(Trouble.Known) {})
        assertFalse("The answer got lost", after(Trouble.Known) { answered() })
        assertFalse("A fault of the server", after(Trouble.Other) { answered() })
        for (trouble in Trouble.entries.filter { it.isAnswer }) assertTrue("$trouble", after(trouble) { answered() })
    }

    @Test fun `the sign-in opens by itself once, for the press that changed the keys`() {
        val new = StartingOwn(asNew)
        assertTrue(new.takeGoesOn())
        assertFalse(new.takeGoesOn())
        assertFalse("Not on the way there", own.takeGoesOn())
    }

    @Test fun `back with new keys forgets the other account`() {
        val new = StartingOwn(asNew)
        new.back()
        assertNull(new.asNew)
        assertFalse(new.isOpen)
    }

    @Test fun `what is being replaced never wakes up again`() {
        var isAwake = false
        val old = AppModel.Turns { isAwake = false }
        old.wake { isAwake = true }
        old.sleep()
        old.wake { isAwake = true }
        assertTrue("Leaving the app and coming back", isAwake)
        old.end()
        assertFalse(isAwake)
        old.wake { isAwake = true }
        assertFalse("The same while the keys are changed", isAwake)
    }

    @Test fun `nobody leaves the page while the keys are changed`() {
        own.renews()
        assertFalse(own.canLeave)
        assertEquals(OwnStep.Working, ownStep(own, mayBeListed = false))
    }

    @Test fun `after another account than before they can try again with the first one`() = runBlocking {
        own.run({ Trouble.MadeAccount }) {}
        assertEquals(OwnStep.Over, ownStep(own, mayBeListed = false))
        own.back()
        own.open()
        assertEquals(OwnStep.Ask, ownStep(own, mayBeListed = false))
    }

    @Test fun `the words name the way they came by`() {
        assertEquals("This account was made with your Google sign-in, so Google can’t leave it.", ownProblem(Trouble.MadeAccount, "x", "Google", "phone", null))
        assertEquals("New accounts aren’t open yet. Nothing has changed.", ownProblem(Trouble.NoNewAccounts, "x", "Google", "phone", null))
        for (trouble in listOf(Trouble.NotDone, Trouble.Known, Trouble.Other)) assertEquals("x", ownProblem(trouble, "x", "Google", "phone", null))
        assertEquals("This tablet was on that account and has left it. Continue with Apple once more.", ownProblem(null, null, "Apple", "tablet", Left.NoPairs))
        assertEquals("Told before it happens", "This phone was on that account and has left it. If you continue, you have to pair your other devices again.", ownProblem(null, null, "Google", "phone", Left.PairsStay))
        assertEquals("Continue with Google once more, then pair your other devices again.", ownProblem(null, null, "Google", "phone", Left.PairsGone))
        for (trouble in Trouble.entries) assertFalse("With new keys something has changed", ownProblem(trouble, "x", "Google", "phone", Left.PairsGone)!!.contains("othing"))
        assertNull(ownProblem(null, null, "Apple", "phone", null))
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
