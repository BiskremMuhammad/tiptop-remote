package com.biskremer.tiptop

import com.biskremer.tiptop.ui.WaitingStep
import com.biskremer.tiptop.ui.waitingStep
import org.junit.Assert.assertEquals
import org.junit.Test

class AddingTest {
    @Test fun `it says that it wasn't added only once that is known`() {
        for (hasAgreed in listOf(false, true)) for (hasEnded in listOf(false, true)) assertEquals(WaitingStep.Unsure, waitingStep(hasCode = false, hasAgreed, mayBeListed = true, hasEnded))
        assertEquals(WaitingStep.Ended, waitingStep(hasCode = false, hasAgreed = false, mayBeListed = false, hasEnded = true))
    }

    @Test fun `the code stays from the first question to the last yes`() {
        assertEquals(WaitingStep.Open, waitingStep(hasCode = false, hasAgreed = false, mayBeListed = false, hasEnded = false))
        assertEquals(WaitingStep.Compare, waitingStep(hasCode = true, hasAgreed = false, mayBeListed = false, hasEnded = false))
        assertEquals(WaitingStep.Agreed, waitingStep(hasCode = true, hasAgreed = true, mayBeListed = false, hasEnded = false))
    }
}
