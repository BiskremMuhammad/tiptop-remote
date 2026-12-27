package com.biskremer.tiptop

import com.biskremer.tiptop.ui.WaitingStep
import com.biskremer.tiptop.ui.recoverNote
import com.biskremer.tiptop.ui.waitingStep
import org.junit.Assert.assertEquals
import org.junit.Test

class AddingTest {
    @Test fun `it says that it wasn't added only once that is known`() {
        for (hasAgreed in listOf(false, true)) for (hasEnded in listOf(false, true)) assertEquals(WaitingStep.Unsure, waitingStep(hasCode = false, hasAgreed, mayBeListed = true, hasEnded, needsCode = false))
        assertEquals(WaitingStep.Ended, waitingStep(hasCode = false, hasAgreed = false, mayBeListed = false, hasEnded = true, needsCode = false))
    }

    @Test fun `the code stays from the first question to the last yes`() {
        assertEquals(WaitingStep.Open, waitingStep(hasCode = false, hasAgreed = false, mayBeListed = false, hasEnded = false, needsCode = false))
        assertEquals(WaitingStep.Compare, waitingStep(hasCode = true, hasAgreed = false, mayBeListed = false, hasEnded = false, needsCode = false))
        assertEquals(WaitingStep.Agreed, waitingStep(hasCode = true, hasAgreed = true, mayBeListed = false, hasEnded = false, needsCode = false))
    }

    @Test fun `when nobody else can say yes it asks for the recovery code and not for another try`() {
        assertEquals(WaitingStep.OnlyCode, waitingStep(hasCode = false, hasAgreed = false, mayBeListed = false, hasEnded = true, needsCode = true))
        assertEquals("Use your recovery code", WaitingStep.OnlyCode.title)
        for (device in listOf("phone", "tablet")) assertEquals("What the code does to the others", "This $device becomes your only device. The others are removed, and you get a new code.", recoverNote(device))
        assertEquals("Not before that is known", WaitingStep.Unsure, waitingStep(hasCode = false, hasAgreed = false, mayBeListed = true, hasEnded = true, needsCode = true))
        assertEquals("A new request may come to a code", WaitingStep.Open, waitingStep(hasCode = false, hasAgreed = false, mayBeListed = false, hasEnded = false, needsCode = true))
    }
}
