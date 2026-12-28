package com.biskremer.tiptop

import com.biskremer.tiptop.notices.NoticeAccount
import com.biskremer.tiptop.notices.NoticeAccount.Answer
import com.biskremer.tiptop.notices.NoticeLimit
import com.biskremer.tiptop.notices.NoticeMemory
import com.biskremer.tiptop.notices.NoticeSystem
import com.biskremer.tiptop.notices.NoticeSystem.Permission
import com.biskremer.tiptop.notices.Notices
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.currentTime
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.test.advanceTimeBy
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** With a pretend account, a pretend Google and a pretend Android. */
@OptIn(ExperimentalCoroutinesApi::class)
class NoticesTest {
    private class Account : NoticeAccount {
        override var isActive = true
        override var isConnected = true
        override var stay = 1L
        override var requestId: String? = null
        override var lastLooked: Long? = null
        var answer = Answer.Yes
        val told = mutableListOf<String>()
        var looks = 0
        override fun lookAgain() { looks++ }
        var holds: CompletableDeferred<Unit>? = null
        private var isCalled = false
        override suspend fun setAddress(address: String): Answer { call(address); return answer }
        override suspend fun dropAddress(): Answer { call("none"); return Answer.Yes }
        private suspend fun call(what: String) { check(!isCalled) { "Two calls at once" }; isCalled = true; told += what; holds?.await(); isCalled = false }
    }
    private class Memory : NoticeMemory {
        override var isOn = false
        override var owesForgetting = false
        override var wasAsked = false
        override var wasOffered = false
        override fun turnOn() { isOn = true }
        override fun turnOff() { isOn = false; owesForgetting = true }
        override fun forgotten() { owesForgetting = false }
    }
    /** Everything that reaches Google is in `did`. */
    private class Phone : NoticeSystem {
        override var canCome = true
        override var permission = Permission.Allowed
        override var isInFront = true
        val did = mutableListOf<String>()
        var listens = false
        var address = "abcDEF123-_4567890abcd"
        var registers = true
        var forgets = true
        var holds: CompletableDeferred<Unit>? = null
        lateinit var notices: Notices
        var asked = 0
        var settings = 0
        override fun ask(): Boolean { asked++; return true }
        override fun openSettings() { settings++ }
        override fun listen(on: Boolean) { listens = on }
        override suspend fun register(): Boolean { did += "register"; check(listens); holds?.await(); if (registers) notices.gotAddress(address); return registers }
        override suspend fun forget(): Boolean { did += "forget"; holds?.await(); return forgets }
        override fun clear() {}
    }
    private class Setup(val scope: TestScope) {
        val account = Account(); val memory = Memory(); val phone = Phone()
        lateinit var notices: Notices
        /** Also a restart: what is kept is only in `memory`. */
        fun start() { notices = Notices(account, phone, memory, scope.backgroundScope) { scope.currentTime }; phone.notices = notices; change() }
        fun change() { notices.update(); scope.runCurrent() }
        fun turnOn() { notices.accept(); scope.runCurrent() }
    }
    private fun test(work: Setup.() -> Unit) = runTest { Setup(this).work() }

    @Test fun `nothing goes to Google before the yes`() = test {
        start()
        assertTrue(notices.offersNow)
        repeat(3) { notices.refresh(); start() }
        notices.putOff(); scope.runCurrent()
        assertFalse(notices.offersNow)
        start()
        assertFalse("It came back", notices.offersNow)
        assertEquals(emptyList<String>(), phone.did)
        assertFalse(phone.listens)
    }

    @Test fun `turned on, the server gets the address, again at each start`() = test {
        start(); account.told.clear()
        turnOn()
        assertEquals(listOf(phone.address), account.told)
        assertTrue(notices.worksHere)
        assertFalse(notices.offersNow)
        start()
        assertEquals(listOf("register", "register"), phone.did)
        assertEquals(listOf(phone.address, phone.address), account.told)
    }

    @Test fun `when Google didn't answer, it is asked again as soon as the app comes to the front`() = test {
        start(); turnOn()
        phone.registers = false; start()
        assertEquals("none", account.told.last()); assertFalse(notices.worksHere)
        notices.refresh(); scope.runCurrent()
        assertFalse(notices.worksHere)
        phone.registers = true; notices.refresh(); scope.runCurrent()
        assertEquals(phone.address, account.told.last()); assertTrue(notices.worksHere)
        val asked = phone.did.size
        notices.refresh(); scope.runCurrent()
        assertEquals("Asked again though it works", asked, phone.did.size)
    }

    @Test fun `without Google's services or our project there is nothing about it`() = test {
        phone.canCome = false
        start()
        assertFalse(notices.offersNow); assertFalse(notices.isOffered)
        assertEquals(emptyList<String>(), account.told)
    }

    @Test fun `Android's no counts, and its settings are the way back`() = test {
        phone.permission = Permission.NeverAsked
        start(); turnOn()
        assertEquals(1, phone.asked)
        assertEquals(emptyList<String>(), phone.did)
        phone.permission = Permission.Refused
        notices.answered(); scope.runCurrent()
        assertTrue(memory.wasAsked); assertFalse(memory.isOn); assertFalse(notices.offersNow)
        notices.change()
        assertEquals(1, phone.settings)
        phone.permission = Permission.Allowed
        notices.refresh(); scope.runCurrent()
        assertTrue(notices.worksHere)
    }

    @Test fun `who refused in Android sees no card`() = test { phone.permission = Permission.Refused; start(); assertFalse(notices.offersNow); assertTrue(notices.isOffered) }

    @Test fun `allowed again in the settings without having asked for it stays off`() = test {
        start(); turnOn()
        phone.permission = Permission.Refused; notices.refresh(); scope.runCurrent()
        assertFalse(memory.isOn); assertFalse(phone.listens)
        assertEquals("none", account.told.last())
        assertEquals("forget", phone.did.last())
        phone.permission = Permission.Allowed; notices.refresh(); scope.runCurrent()
        assertFalse(memory.isOn)
        assertEquals("forget", phone.did.last())
    }

    @Test fun `signing out takes the ID back, and the card comes once more`() = test {
        start(); turnOn(); phone.did.clear()
        account.isActive = false; change()
        assertFalse(phone.listens); assertFalse(memory.isOn); assertFalse(memory.owesForgetting)
        assertEquals(listOf("forget"), phone.did)
        account.isActive = true; account.stay = 2; change()
        assertTrue(notices.offersNow)
        assertEquals(listOf("forget"), phone.did)
    }

    @Test fun `what Google didn't confirm is owed until it does, and nothing rings meanwhile`() = test {
        start(); turnOn()
        phone.forgets = false; account.isActive = false; change()
        assertTrue(memory.owesForgetting); assertFalse(phone.listens)
        phone.did.clear()
        start()
        assertEquals("Once at each start", listOf("forget"), phone.did)
        change(); assertEquals(1, phone.did.size)
        assertTrue(memory.owesForgetting)
        phone.forgets = true; start()
        assertFalse(memory.owesForgetting)
        phone.did.clear(); start()
        assertEquals(emptyList<String>(), phone.did)
    }

    @Test fun `ended in the middle of it, the next start finishes it`() = test {
        start(); turnOn()
        phone.holds = CompletableDeferred(); account.isActive = false; change()
        assertTrue(memory.owesForgetting); assertFalse(memory.isOn)
        notices.stop(); scope.runCurrent()
        phone.holds = null; phone.did.clear(); start()
        assertEquals(listOf("forget"), phone.did); assertFalse(memory.owesForgetting)
    }

    @Test fun `the old ID goes before a new one is made`() = test {
        memory.owesForgetting = true; phone.forgets = false
        start(); phone.did.clear()
        turnOn()
        assertEquals(listOf("forget"), phone.did); assertFalse(notices.worksHere)
        phone.forgets = true; notices.change(); scope.runCurrent()
        assertEquals(listOf("forget", "forget", "register"), phone.did); assertTrue(notices.worksHere)
    }

    @Test fun `taken back while Google still makes the ID`() = test {
        start()
        val holds = CompletableDeferred<Unit>(); phone.holds = holds
        turnOn(); account.told.clear()
        phone.permission = Permission.Refused; notices.refresh(); scope.runCurrent()
        assertEquals(listOf("register"), phone.did)
        phone.holds = null; holds.complete(Unit); scope.runCurrent()
        assertEquals(listOf("register", "forget"), phone.did)
        assertFalse(phone.listens); assertFalse(memory.owesForgetting)
        assertFalse("The address was still sent", phone.address in account.told)
    }

    @Test fun `only an installation ID is an address`() = test {
        for (wrong in listOf("", "abc:def", "a".repeat(23), "ab cd", "é")) assertFalse(wrong, Notices.isAddress(wrong))
        phone.address = "fcm:APA91bOldToken"
        start(); account.told.clear(); turnOn()
        assertFalse(notices.worksHere)
        assertFalse(phone.address in account.told)
    }

    @Test fun `a server without Google, and one that can't be reached`() = test {
        account.answer = Answer.NotHere
        start(); turnOn()
        assertFalse(notices.worksHere); assertTrue(notices.isOffered)
        account.answer = Answer.Failed; start()
        assertFalse(notices.worksHere)
        account.answer = Answer.Yes; scope.advanceTimeBy(Notices.TELLS_AGAIN_AFTER + 1); scope.runCurrent()
        assertTrue(notices.worksHere)
    }

    @Test fun `a failed call may have worked, so turning it off still takes the address back, at once`() = test {
        start(); account.told.clear()
        account.answer = Answer.Failed; turnOn()
        phone.permission = Permission.Refused; notices.refresh(); scope.runCurrent()
        assertEquals(listOf(phone.address, "none"), account.told)
    }

    @Test fun `on and straight off again never leaves the address there`() = test {
        for (answer in listOf(Answer.Yes, Answer.Failed)) {
            phone.permission = Permission.Allowed; start(); account.told.clear()
            val holds = CompletableDeferred<Unit>(); account.holds = holds; account.answer = answer
            turnOn()
            phone.permission = Permission.Refused; notices.refresh(); scope.runCurrent()
            assertEquals("The first one hasn't ended", listOf(phone.address), account.told)
            account.holds = null; holds.complete(Unit); scope.runCurrent()
            assertEquals(listOf(phone.address, "none"), account.told)
            notices.stop()
        }
    }

    @Test fun `signing out takes the address back first, also after a failed call`() = test {
        for (answer in listOf(Answer.Yes, Answer.Failed)) {
            account.isActive = true; account.stay++; account.answer = answer
            start(); turnOn(); account.told.clear()
            scope.backgroundScope.launch { notices.leave { account.told += "signed out"; account.isActive = false } }
            scope.runCurrent()
            assertEquals(listOf("none", "signed out"), account.told)
            assertFalse(memory.isOn)
            notices.stop()
        }
    }

    @Test fun `signing out while the address is on its way, and that call fails`() = test {
        start(); account.told.clear()
        val holds = CompletableDeferred<Unit>(); account.holds = holds; account.answer = Answer.Failed
        turnOn()
        scope.backgroundScope.launch { notices.leave { account.told += "signed out"; account.isActive = false } }
        scope.runCurrent()
        assertEquals(listOf(phone.address), account.told)
        account.holds = null; holds.complete(Unit); scope.runCurrent()
        assertEquals(listOf(phone.address, "none", "signed out"), account.told)
    }

    @Test fun `signing out that didn't happen gives the address back, and a slow server doesn't stop it`() = test {
        start(); turnOn(); account.told.clear()
        scope.backgroundScope.launch { notices.leave { account.told += "no" } }
        scope.runCurrent()
        assertEquals(listOf("none", "no", phone.address), account.told); assertTrue(notices.worksHere)
        account.told.clear(); account.holds = CompletableDeferred()
        scope.backgroundScope.launch { notices.leave { account.told += "signed out"; account.isActive = false } }
        scope.advanceTimeBy(Notices.LEAVES_AFTER + 1); scope.runCurrent()
        assertEquals(listOf("none", "signed out"), account.told)
    }

    @Test fun `after a tap it says what there is, but not behind the lock`() = test {
        start()
        phone.isInFront = false
        notices.tapped(); scope.advanceTimeBy(20_000); assertNull(notices.card)
        phone.isInFront = true; scope.advanceTimeBy(700); assertEquals(Notices.Card.Moment, notices.card)
        account.lastLooked = scope.currentTime; scope.advanceTimeBy(200); assertEquals(Notices.Card.Nothing, notices.card)
        notices.endTap(); assertNull(notices.card)
        account.lastLooked = null
        scope.advanceTimeBy(1); notices.tapped(); scope.advanceTimeBy(10_500); assertEquals(Notices.Card.Offline, notices.card)
        account.requestId = "a"; change(); assertNull("The request takes its place", notices.card)
        notices.tapped(); scope.advanceTimeBy(20_000); assertNull(notices.card)
    }

    @Test fun `a tap is forgotten after a minute behind the lock`() = test {
        start()
        phone.isInFront = false
        notices.tapped(); scope.advanceTimeBy(59_000); phone.isInFront = true; scope.advanceTimeBy(700); assertEquals(Notices.Card.Moment, notices.card)
        phone.isInFront = false
        notices.tapped(); scope.advanceTimeBy(61_000); phone.isInFront = true; scope.advanceTimeBy(20_000); assertNull(notices.card)
    }

    @Test fun `ten sounds in any ten minutes, and a wrong clock doesn't silence it for long`() {
        val minute = 60_000L
        var rang = emptyList<Long>()
        fun ring(now: Long) = NoticeLimit(rang, now).also { rang = it.after }.mayRing
        val start = 1_000 * minute
        for (n in 0..4) assertTrue("At once", ring(start + n))
        for (n in 0..4) assertTrue("Later", ring(start + 5 * minute + n))
        assertFalse("The eleventh", ring(start + 9 * minute))
        for (n in 0..4) assertTrue("Ten minutes after the first ones", ring(start + 10 * minute + n))
        assertFalse(ring(start + 10 * minute + 5))
        for (n in 1..100) assertTrue("No limit for a day", ring(start + (20 + n) * minute))
        rang = List(10) { start + 1_000_000 * minute }
        assertFalse(ring(start)); assertTrue(ring(start + 10 * minute))
    }
}
