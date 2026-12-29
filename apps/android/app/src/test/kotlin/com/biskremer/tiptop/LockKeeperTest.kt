package com.biskremer.tiptop

import android.hardware.biometrics.BiometricPrompt
import com.biskremer.tiptop.engine.PinQuestion
import com.biskremer.tiptop.engine.Verdict
import com.biskremer.tiptop.security.AppLock.Answer
import com.biskremer.tiptop.security.AppLock.Page
import com.biskremer.tiptop.security.Asker
import com.biskremer.tiptop.security.LockKeeper
import com.biskremer.tiptop.security.OwnQuestions
import com.biskremer.tiptop.security.PasscodePage
import com.biskremer.tiptop.security.PhonePin
import java.io.File
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** A pretend phone, whose owner answers when the test says so. */
class LockKeeperTest {
    private class Pin(override var hasPin: Boolean = true) : PhonePin {
        var failures = 0
        var breaks = false
        override val isPinLocked get() = failures >= 5
        override suspend fun isThePin(typed: String): Verdict {
            if (breaks) error("full")
            if (isPinLocked) return Verdict.Locked
            if (typed == "246810") { failures = 0; return Verdict.Right }
            return if (++failures == 5) Verdict.Locked else Verdict.Wrong((5 - failures).toUInt())
        }
        override suspend fun forgivePin() { failures = 0 }
    }
    private inner class Phone : LockKeeper.Phone {
        override var isReady = true
        override var pin: Pin? = Pin()
        override var computerIsOpen = false
        override var isOff = false
        var questions = mutableListOf<CompletableDeferred<Answer>>()
        var offered: Boolean? = null
        var takesPage = false
        override suspend fun ask(offersPin: Boolean, ownPage: () -> Boolean): Answer {
            offered = offersPin
            if (takesPage) assertTrue(ownPage())
            return CompletableDeferred<Answer>().also(questions::add).await()
        }
        fun answer(answer: Answer) { questions.last().complete(answer) }
    }
    private val scope = CoroutineScope(Dispatchers.Unconfined + Job())
    private val phone = Phone()
    private var time = 0L
    private val own = OwnQuestions()
    private val keeper = LockKeeper(scope, own, phone) { time }
    private lateinit var look: LockKeeper.Look
    private fun start() { keeper.show = { look = it }; keeper.visible(); keeper.toFront() }
    private fun leave() { keeper.behind(); keeper.left() }
    private fun comeBack() { keeper.visible(); keeper.toFront() }
    @After fun stop() = scope.cancel()

    @Test fun `nothing shows before the owner was there`() {
        keeper.show = { look = it }
        assertEquals(Page.Asking, look.page)
        assertEquals(0, phone.questions.size)
        keeper.toFront()
        assertTrue(phone.questions.size == 1 && phone.offered == true && look.page == Page.Asking)
        phone.answer(Answer.Yes)
        assertEquals(Page.Open, look.page)
    }

    @Test fun `it does not ask before it knows whether there is a PIN`() {
        phone.isReady = false
        start()
        assertEquals(0, phone.questions.size)
        phone.isReady = true
        phone.pin = Pin(hasPin = false)
        keeper.update()
        assertTrue(phone.questions.size == 1 && phone.offered == false)
        phone.answer(Answer.Yes)
        assertFalse(keeper.isLocked)
    }

    @Test fun `leaving takes the question away and asks a new one`() {
        start()
        leave()
        phone.questions[0].complete(Answer.Yes)
        assertTrue(keeper.isLocked)
        comeBack()
        assertEquals(2, phone.questions.size)
        assertTrue(keeper.isLocked)
        phone.answer(Answer.Yes)
        assertFalse(keeper.isLocked)
    }

    @Test fun `the page for the device's PIN is waited for`() {
        phone.takesPage = true
        start()
        leave()
        keeper.visible()
        phone.answer(Answer.Yes)
        keeper.toFront()
        assertTrue(phone.questions.size == 1 && look.page == Page.Open)
    }

    @Test fun `a yes before the app is visible again unlocks it in front, and only then lets anything go on`() {
        phone.takesPage = true
        phone.pin!!.failures = 5
        start()
        var done = 0
        scope.launch { keeper.untilUnlocked(); done++ }
        leave()
        phone.answer(Answer.Yes)
        keeper.visible()
        assertTrue(keeper.isLocked && look.page == Page.Asking && done == 0 && phone.pin!!.failures == 5)
        time += 1_000
        keeper.toFront()
        assertTrue(phone.questions.size == 1 && look.page == Page.Open && done == 1 && phone.pin!!.failures == 0)
    }

    @Test fun `when it took too long the app asks again`() {
        phone.takesPage = true
        start()
        var done = 0
        scope.launch { keeper.untilUnlocked(); done++ }
        leave()
        phone.answer(Answer.Yes)
        time += 3_001
        comeBack()
        assertTrue(phone.questions.size == 2 && keeper.isLocked && done == 0)
    }

    @Test fun `an answer that never comes is dropped by a tap`() {
        phone.takesPage = true
        start()
        leave(); comeBack()
        keeper.unlock()
        assertTrue(phone.questions.size == 1 && look.page == Page.Asking)
        time += 3_000
        keeper.update()
        assertEquals(Page.Choices, look.page)
        keeper.unlock()
        assertTrue(phone.questions.size == 2 && look.page == Page.Asking)
        phone.questions[0].complete(Answer.Yes)
        assertTrue(keeper.isLocked && look.page == Page.Asking)
        phone.answer(Answer.Yes)
        assertFalse(keeper.isLocked)
    }

    @Test fun `the system's page answers only the question it was opened for`() {
        val page = PasscodePage()
        val names = mutableListOf<String>()
        val answers = mutableListOf<Boolean>()
        val old = scope.launch { answers += page.ask(names::add) }
        old.cancel()
        assertNull(page.name)
        scope.launch { answers += page.ask(names::add) }
        page.answered(names[0], true)
        assertTrue(answers.isEmpty() && page.name == names[1])
        page.answered(names[1], false)
        assertTrue(answers == listOf(false) && page.name == null)
    }

    @Test fun `an old question that ends late leaves the new one alone`() {
        val page = PasscodePage()
        val names = mutableListOf<String>()
        var isRight = false
        val old = scope.launch { page.ask(names::add) }
        scope.launch { isRight = page.ask(names::add) }
        old.cancel()
        page.answered(names[0], true)
        assertTrue(!isRight && page.name == names[1])
        page.answered(names[1], true)
        assertTrue(isRight)
    }

    @Test fun `five wrong PINs, then the owner, then the PIN again`() {
        start()
        phone.answer(Answer.UsePin)
        assertEquals(Page.Pin(PinQuestion.First), look.page)
        for (left in 4 downTo 1) { keeper.typed("111111"); assertEquals(Page.Pin(PinQuestion.Wrong(left.toUInt())), look.page) }
        keeper.typed("111111")
        assertTrue(look.page == Page.Choices && look.pinIsUsedUp && !look.canUsePin)
        keeper.usePin()
        assertEquals("The PIN is off", Page.Choices, look.page)
        keeper.unlock()
        assertEquals("So the device's own PIN is offered", false, phone.offered)
        phone.answer(Answer.Yes)
        assertEquals(0, phone.pin!!.failures)
        leave(); comeBack()
        phone.answer(Answer.UsePin)
        keeper.typed("246810")
        assertEquals(Page.Open, look.page)
    }

    @Test fun `when checking breaks it stays locked`() {
        start()
        phone.answer(Answer.UsePin)
        phone.pin!!.breaks = true
        keeper.typed("246810")
        assertTrue(keeper.isLocked && look.page == Page.Choices)
        keeper.unlock()
        phone.questions.last().completeExceptionally(IllegalStateException())
        assertTrue(keeper.isLocked && look.page == Page.Choices)
    }

    @Test fun `what waits for the unlock waits again after leaving`() {
        start()
        var done = 0
        scope.launch { keeper.untilUnlocked(); done++ }
        assertEquals(0, done)
        phone.answer(Answer.Yes)
        assertEquals(1, done)
        leave()
        scope.launch { keeper.untilUnlocked(); done++ }
        comeBack()
        assertEquals(1, done)
        phone.answer(Answer.Yes)
        assertEquals(2, done)
    }

    @Test fun `a question of ours keeps the app visible, but not an open computer, and not once the app was left`() {
        start()
        phone.answer(Answer.Yes)
        own.begin()
        keeper.behind()
        assertEquals(Page.Open, look.page)
        phone.computerIsOpen = true
        keeper.update()
        assertEquals(Page.Covered, look.page)
        phone.computerIsOpen = false
        keeper.left()
        assertTrue(!own.isOpen && look.page == Page.Asking)
        comeBack()
        phone.answer(Answer.Yes)
        keeper.behind()
        assertEquals("One without an answer does not count for ever", Page.Covered, look.page)
    }

    @Test fun `Google's sheet and the prompt wait for the unlock`() {
        val asker = Asker(own).also { it.untilUnlocked = keeper::untilUnlocked }
        start()
        var shown = 0
        val answer = CompletableDeferred<Unit>()
        scope.launch { asker.inFront { shown++; answer.await() } }
        assertTrue(shown == 0 && !own.isOpen)
        phone.answer(Answer.Yes)
        assertTrue(shown == 1 && own.isOpen)
        answer.complete(Unit)
        assertFalse(own.isOpen)
    }

    @Test fun `files that were picked go nowhere when the unlock is cancelled`() {
        val sent = mutableListOf<Boolean>()
        start()
        scope.launch { sent += keeper.isUnlockedNow() }
        assertTrue(sent.isEmpty())
        phone.answer(Answer.Cancelled)
        assertEquals(listOf(false), sent)
        keeper.unlock()
        scope.launch { sent += keeper.isUnlockedNow() }
        phone.answer(Answer.Yes)
        assertEquals(listOf(false, true), sent)
    }

    @Test fun `questions count until the last one is over`() {
        val questions = OwnQuestions()
        var ended = 0
        questions.ended = { ended++ }
        val (first, second) = questions.begin() to questions.begin()
        questions.end(first); questions.end(first)
        assertTrue(questions.isOpen && ended == 0)
        questions.end(second)
        assertTrue(!questions.isOpen && ended == 1)
    }

    @Test fun `only a sensor that can't be used leads to the device's PIN`() {
        assertNull(Asker.unlockError(BiometricPrompt.BIOMETRIC_ERROR_LOCKOUT))
        assertNull(Asker.unlockError(BiometricPrompt.BIOMETRIC_ERROR_NO_BIOMETRICS))
        assertEquals(Answer.Cancelled, Asker.unlockError(BiometricPrompt.BIOMETRIC_ERROR_USER_CANCELED))
        assertEquals(Answer.TakenAway, Asker.unlockError(BiometricPrompt.BIOMETRIC_ERROR_CANCELED))
        assertEquals(Answer.Impossible, Asker.unlockError(BiometricPrompt.BIOMETRIC_ERROR_NO_DEVICE_CREDENTIAL))
        assertEquals(Answer.Failed, Asker.unlockError(99))
    }

    /** The switch for the demo is only in the debug build. */
    @Test fun `nothing in a release switches it off`() {
        val release = File("src/release/kotlin/com/biskremer/tiptop/Demo.kt").readText()
        assertTrue("const val isUnlocked = false" in release && "suspend fun ownerAnswers(): AppLock.Answer? = null" in release)
    }
}
