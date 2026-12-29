package com.biskremer.tiptop

import com.biskremer.tiptop.NewPin.Step
import com.biskremer.tiptop.engine.EngineException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.Job
import kotlinx.coroutines.cancel
import kotlinx.coroutines.test.TestCoroutineScheduler
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class NewPinTest {
    private class Change : Opener.PinChange {
        val saved = mutableListOf<String>()
        var ends = 0
        var waits: CompletableDeferred<Unit>? = null
        var refusal: Exception? = null
        override suspend fun save(pin: String) { waits?.await(); refusal?.let { throw it }; saved += pin }
        override fun end() { ends++ }
    }
    private val time = TestCoroutineScheduler()
    private val page = CoroutineScope(UnconfinedTestDispatcher(time) + Job())
    private val change = Change()
    private var questions = 0
    private var says: Exception? = null
    private var isTyping = false
    private val new = NewPin(page, { questions++; says?.let { throw it }; change }) { isTyping = it }
    private fun type(vararg pins: String) = pins.forEach(new::typed)
    private fun isOver(note: String) = assertEquals(listOf(Step.Idle, note, 1, false), listOf(new.step, new.note, change.ends, isTyping))

    @Test fun `one question, then the PIN twice`() {
        new.start()
        assertTrue(new.step == Step.First && isTyping)
        type("246810", "246810")
        isOver("Saved. Each computer gets it the next time you open it with your fingerprint or face.")
        assertEquals(listOf("246810") to 1, change.saved to questions)
    }

    @Test fun `without a yes nothing can be typed`() {
        says = EngineException.Cancelled()
        new.start()
        type("246810", "246810")
        assertEquals(listOf(Step.Idle, "", 0), listOf(new.step, new.note, change.saved.size))
    }

    @Test fun `two that differ are typed again without a new question`() {
        new.start()
        type("246810", "246811")
        assertEquals(Step.First to "Those didn’t match. Try again.", new.step to new.note)
        type("135790", "135790")
        assertEquals(listOf("135790") to 1, change.saved to questions)
    }

    @Test fun `after 5 minutes the row is as it was`() {
        new.start()
        type("246810", "246811", "246810")
        time.advanceTimeBy(NewPin.LASTS + 1)
        isOver("")
        type("246810")
        assertTrue(change.saved.isEmpty())
    }

    @Test fun `it never says Saved when it was too late`() {
        change.refusal = EngineException.TimedOut()
        new.start()
        type("246810", "246810")
        isOver("")
    }

    @Test fun `the time also ends while it saves`() {
        change.waits = CompletableDeferred()
        new.start()
        type("246810", "246810")
        assertEquals(Step.Saving, new.step)
        time.advanceTimeBy(NewPin.LASTS + 1)
        isOver("")
        assertTrue(change.saved.isEmpty())
    }

    @Test fun `another failure is said`() {
        change.refusal = EngineException.Platform("full")
        new.start()
        type("246810", "246810")
        isOver(OpeningProblem.NotSaved.words)
    }

    @Test fun `Cancel and leaving the page end it`() {
        new.start()
        type("246810")
        new.cancel()
        isOver("")
        new.start()
        assertEquals(Step.First to 2, new.step to questions)
        page.cancel()
        assertEquals(Step.Idle to 2, new.step to change.ends)
    }
}
