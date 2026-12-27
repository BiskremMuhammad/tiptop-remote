package com.biskremer.tiptop

import com.biskremer.tiptop.engine.DenialReason
import com.biskremer.tiptop.engine.EngineException
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class OpeningProblemTest {
    @Test fun `they are short`() {
        for (problem in OpeningProblem.entries - OpeningProblem.NotProved) {
            assertTrue(problem.words, problem.words.split(" ").size <= 10 && (problem.words.endsWith(".") || problem.words.endsWith("?")))
            for (word in listOf("error", "session", "host", "please", "'")) assertTrue(problem.words, word !in problem.words.lowercase())
        }
        assertEquals("That computer couldn't prove who it is, so it was not opened.", OpeningProblem.NotProved.words)
        assertEquals("No two say the same", OpeningProblem.entries.size, OpeningProblem.entries.map { it.words }.toSet().size)
        assertEquals(setOf(OpeningProblem.AlreadyKnown, OpeningProblem.NotSaved, OpeningProblem.Unused), OpeningProblem.entries.filter { !it.canTryAgain }.toSet())
    }

    @Test fun `every refusal has its own words`() {
        val all = DenialReason.entries.map { OpeningProblem.of(EngineException.Denied(it)) }
        assertEquals(DenialReason.entries.size, all.toSet().size)
        assertEquals(OpeningProblem.NotProved, OpeningProblem.of(EngineException.HostNotGenuine()))
        assertEquals(OpeningProblem.OtherOne, OpeningProblem.of(EngineException.HostChanged()))
    }

    @Test fun `nothing from the system is shown`() {
        val system = "java.io.IOException: No space left on device"
        assertEquals(OpeningProblem.Failed, OpeningProblem.of(IllegalStateException(system)))
        assertEquals(OpeningProblem.Failed, OpeningProblem.of(EngineException.Platform(system)))
        assertEquals(OpeningProblem.NoAnswer, OpeningProblem.of(EngineException.Unreachable("No route to host")))
        assertEquals(OpeningProblem.NotRunning, OpeningProblem.of(EngineException.NotRunning()))
        // What failed here comes back from the engine as the same case, whatever the system said about it.
        for (problem in OpeningProblem.entries) assertEquals(problem, OpeningProblem.of(EngineException.Platform((problem.thrown(system)).why)))
    }

    @Test fun `one that was open says how it ended`() {
        assertEquals(OpeningProblem.NoPicture, OpeningProblem.ofEnd(EngineException.NoPicture(allowed = true)))
        assertEquals(OpeningProblem.PictureNotAllowed, OpeningProblem.ofEnd(EngineException.NoPicture(allowed = false)))
        assertEquals(OpeningProblem.StoppedAnswering, OpeningProblem.ofEnd(EngineException.TimedOut()))
        assertEquals(OpeningProblem.OtherVersion, OpeningProblem.ofEnd(EngineException.NeedsUpdate()))
        for (other in listOf(EngineException.Closed(), null)) assertEquals(OpeningProblem.Ended, OpeningProblem.ofEnd(other))
    }
}
