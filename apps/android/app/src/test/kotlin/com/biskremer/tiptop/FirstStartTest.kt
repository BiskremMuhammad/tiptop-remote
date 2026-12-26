package com.biskremer.tiptop

import com.biskremer.tiptop.account.Account.Phase
import com.biskremer.tiptop.account.Told
import com.biskremer.tiptop.engine.PlatformException
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class FirstStartTest {
    @Test fun `it begins with signing in, once`() {
        assertTrue(showsWelcome(Phase.SignedOut, wasSkipped = false, hasComputers = false))
        assertTrue("While Apple or Google asks", showsWelcome(Phase.Working, wasSkipped = false, hasComputers = false))
        assertFalse("Not now", showsWelcome(Phase.SignedOut, wasSkipped = true, hasComputers = false))
        assertFalse("Who has a computer knows the app", showsWelcome(Phase.SignedOut, wasSkipped = false, hasComputers = true))
        for (phase in listOf(Phase.Active, Phase.Waiting(null), null)) assertFalse("$phase", showsWelcome(phase, wasSkipped = false, hasComputers = false))
    }

    @Test fun `the link is the address and nothing else`() {
        assertEquals("https://tiptop.biskremer.com", TiptopLink.ADDRESS)
        assertEquals(TiptopLink.ADDRESS, "https://" + TiptopLink.SHOWN)
    }

    @Test fun `only our own sentences are shown when signing in fails`() {
        val ours = "This phone has no browser. Try another way."
        assertEquals(ours, Told.words((Told(ours).thrown() as PlatformException.Failed).why))
        assertEquals("Something went wrong.", Told.words("android.credentials.GetCredentialException: 28444"))
        assertEquals("Couldn’t save this. Try again.", Told.words((OpeningProblem.NotSaved.thrown("list can’t be saved: ENOSPC") as PlatformException.Failed).why))
    }
}
