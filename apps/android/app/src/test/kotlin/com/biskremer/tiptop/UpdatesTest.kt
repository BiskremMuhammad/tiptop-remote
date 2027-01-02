package com.biskremer.tiptop

import com.biskremer.tiptop.Updates.Answer
import com.biskremer.tiptop.Updates.Note
import com.biskremer.tiptop.Updates.Version
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.delay
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.currentTime
import kotlinx.coroutines.test.runCurrent
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class UpdatesTest {
    private val scope = TestScope()
    private var looks = 0
    private var answer: Answer = Answer.Read(Version("1.27.0105", 1700), null)
    private var takes = 0L
    private var opens = true
    private var opened = 0
    private var sessionIsOpen = false
    private val memory = object : Updates.Memory { override var lookedAt = -DAY }
    private fun made(build: Int) = Updates(build, memory, scope, { scope.currentTime }, { looks++; delay(takes); answer }) { opened++; opens }
    private fun Updates.front() { inUse(true) { !sessionIsOpen }; scope.runCurrent() }
    private fun Updates.away() { inUse(false) { true }; scope.runCurrent() }
    private fun wait(minutes: Int) { scope.advanceTimeBy(minutes * 60_000L); scope.runCurrent() }
    private fun read(public: Int, test: Int? = null) = Answer.Read(Version("1.0.$public", public), test?.let { Version("1.1.$it", it) })

    /** The turns go on for as long as the app is in front. */
    @After fun end() { all.forEach { it.away() } }
    private val all = mutableListOf<Updates>()
    private fun updates(build: Int = 1617) = made(build).also { all += it }

    @Test fun `it looks when the app comes to the front, but not twice in ten minutes, and then each hour`() {
        val updates = updates()
        scope.runCurrent()
        assertEquals("Before anybody is there", 0, looks)
        updates.front(); assertEquals(1, looks)
        updates.away(); wait(9); updates.front(); assertEquals(1, looks)
        updates.away(); wait(2); updates.front(); assertEquals(2, looks)
        wait(58); assertEquals(2, looks)
        wait(3); assertEquals(3, looks)
        updates.away(); wait(300); assertEquals("Behind another app", 3, looks)
    }

    @Test fun `never while a computer is open, but soon after it`() {
        sessionIsOpen = true
        val updates = updates().apply { front() }
        wait(200); assertEquals(0, looks)
        sessionIsOpen = false; wait(1); assertEquals(1, looks)
        assertEquals("1.27.0105", updates.newer)
    }

    @Test fun `leaving the app ends a look`() {
        takes = 5000
        val updates = updates().apply { front() }
        scope.advanceTimeBy(1500); assertEquals(Note.Checking, updates.note)
        updates.away(); scope.advanceTimeBy(10_000)
        assertEquals(Note.None, updates.note); assertNull(updates.newer); assertFalse(updates.isLooking)
    }

    @Test fun `up to date goes after an hour, and with a look that brings nothing`() {
        answer = read(1617)
        val updates = updates()
        updates.check(); scope.runCurrent(); assertEquals(Note.UpToDate, updates.note)
        wait(61); assertEquals(Note.None, updates.note)
        updates.check(); scope.runCurrent(); assertEquals(Note.UpToDate, updates.note)
        wait(11); answer = Answer.Useless; updates.front()
        assertEquals(3, looks); assertEquals(Note.None, updates.note)
    }

    @Test fun `it is the newest only when the last look that got an answer says so`() {
        answer = Answer.NoNetwork
        val updates = updates()
        fun look(now: Answer) = run { answer = now; updates.check(); scope.runCurrent(); updates.isNewest }
        assertFalse(updates.isNewest); assertFalse(look(Answer.NoNetwork))
        assertTrue(look(read(1617))); assertTrue(look(Answer.NoNetwork))
        assertFalse(look(read(1700)))
    }

    @Test fun `what went wrong is only said after a press`() {
        for ((wrong, note) in listOf(Answer.NoNetwork to Note.NoInternet, Answer.Useless to Note.Failed)) {
            answer = wrong; memory.lookedAt = -DAY
            val updates = updates().apply { front() }
            assertEquals(Note.None, updates.note)
            updates.check(); scope.runCurrent(); assertEquals(note, updates.note)
            answer = read(1700); updates.tryAgain(); scope.runCurrent()
            assertEquals(Note.None, updates.note); assertEquals("1.0.1700", updates.newer)
        }
    }

    @Test fun `a press during a look counts, and doesn't ask twice`() {
        answer = Answer.NoNetwork; takes = 3000
        val updates = updates().apply { front() }
        updates.check(); scope.advanceTimeBy(4000)
        assertEquals(1, looks); assertEquals(Note.NoInternet, updates.note)
    }

    @Test fun `a known one stays when a later look fails, and goes when it isn't newer any more`() {
        val updates = updates().apply { front() }
        answer = Answer.Useless; wait(61); assertEquals("1.27.0105", updates.newer)
        answer = read(1617); wait(61); assertNull(updates.newer)
    }

    @Test fun `without the store it says so, and trying again opens the store and not the file`() {
        val updates = updates().apply { front() }
        opens = false; updates.open(); assertEquals(Note.Failed, updates.note)
        opens = true; updates.tryAgain()
        assertEquals(2, opened); assertEquals(1, looks)
        assertEquals(Note.None, updates.note); assertEquals("1.27.0105", updates.newer)
    }

    @Test fun `a look that is stopped before it began doesn't block the next one`() {
        takes = 1000
        val updates = updates()
        updates.check(); updates.inUse(false) { true }
        scope.runCurrent(); assertFalse(updates.isLooking)
        wait(10); looks = 0; updates.front(); wait(1)
        assertEquals(1, looks); assertEquals("1.27.0105", updates.newer)
    }

    /** What a copy says after a press. */
    private fun said(build: Int, file: Answer) = updates(build).run { answer = file; check(); scope.runCurrent(); newer to note }

    @Test fun `the public hears only of the public one`() {
        assertEquals(null to Note.UpToDate, said(1303, read(1303, 1617)))
        assertEquals("1.0.1617" to Note.None, said(1303, read(1617, 1650)))
    }

    @Test fun `a tester hears of the next one for testers`() {
        assertEquals(null to Note.UpToDate, said(1617, read(1303, 1617)))
        assertEquals("1.1.1650" to Note.None, said(1617, read(1303, 1650)))
    }

    @Test fun `whoever had a version before the file named it still hears of the next public one`() {
        said(1617, read(1303, 1617))
        assertEquals("1.0.1700" to Note.None, said(1617, read(1700)))
        said(1700, read(1617, 1800))
        assertEquals(null to Note.UpToDate, said(1700, read(1700, 1800)))
        assertEquals("1.0.1900" to Note.None, said(1700, read(1900)))
    }

    @Test fun `a copy newer than all in the file only answers a press`() {
        for (file in listOf(read(1617), read(1303, 1617))) {
            answer = file; memory.lookedAt = -DAY
            val updates = updates(1700).apply { front() }
            assertEquals("By itself", Note.None, updates.note)
            assertEquals(null to Note.UpToDate, said(1700, file))
        }
        assertEquals(null to Note.Failed, said(1700, Answer.Useless))
    }

    @Test fun `that answer goes when the app is left, or with the next look`() {
        answer = read(1617)
        val updates = updates(1700).apply { front(); check(); scope.runCurrent() }
        assertEquals(Note.UpToDate, updates.note)
        updates.away(); assertEquals(Note.None, updates.note)
        updates.front(); updates.check(); scope.runCurrent(); assertEquals(Note.UpToDate, updates.note)
        wait(61); assertEquals(Note.None, updates.note)
        // The ordinary one stays for its hour.
        answer = read(1700); updates.check(); scope.runCurrent()
        updates.away(); assertEquals(Note.UpToDate, updates.note)
    }

    private companion object { const val DAY = 86_400_000L }
}
