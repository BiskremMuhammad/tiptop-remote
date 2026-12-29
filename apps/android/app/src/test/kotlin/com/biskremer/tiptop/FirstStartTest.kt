package com.biskremer.tiptop

import com.biskremer.tiptop.account.Account
import com.biskremer.tiptop.account.Account.Phase
import com.biskremer.tiptop.account.Told
import com.biskremer.tiptop.security.ViewerKey
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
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
        assertEquals("https://wa.me/201550799688", TiptopLink.SUPPORT)
        assertEquals("https://tiptop.biskremer.com/privacy", TiptopLink.PRIVACY)
        assertEquals("https://biskremer.com", TiptopLink.DEVELOPER)
    }

    @Test fun `only our own sentences are shown when signing in fails`() {
        val ours = "This phone has no browser. Try another way."
        assertEquals(ours, Told.words(Told(ours).thrown().why))
        assertEquals("Something went wrong.", Told.words("android.credentials.GetCredentialException: 28444"))
        assertEquals("Couldn’t save this. Try again.", Told.words(OpeningProblem.NotSaved.thrown("list can’t be saved: ENOSPC").why))
    }

    @Test fun `a computer that is there but may not be opened yet names its own switch`() {
        fun device(name: String, platform: String, isThis: Boolean = false) = Account.Device(name, name, name, platform, null, isThis, isOnline = true, isHosting = false, lastSeen = 1)
        val phones = listOf(device("Pixel", "android", isThis = true), device("iPhone", "ios"))
        assertNull("Only phones: Tiptop has to get to a computer first", turnOnHint(phones))
        assertEquals("On \u2068Travel Mac\u2069, turn on “Let my devices open this Mac” in Settings.", turnOnHint(phones + device("Travel Mac", "mac")))
        assertEquals("On \u2068Office\u2069, turn on “Let my devices open this PC” in Settings.", turnOnHint(phones + device("Office", "windows")))
        assertEquals("On the computer you want to open, turn on “Let my devices open this computer” in Settings.", turnOnHint(listOf(device("Travel Mac", "mac"), device("Office", "windows"))))
    }

    @Test fun `after the screen lock was changed it says what brings the computers back`() {
        assertEquals("This device’s screen lock was changed. Sign in again.", ViewerKey.lostWords(hasAccount = true))
        assertEquals("This device’s screen lock was changed. Pair your computers again.", ViewerKey.lostWords(hasAccount = false))
    }
}
