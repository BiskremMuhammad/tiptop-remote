package com.biskremer.tiptop.account

import com.biskremer.tiptop.OpeningProblem
import com.biskremer.tiptop.engine.PlatformException

/** A sentence of ours for the person. What the system says about a failure is never shown. */
open class Told(override val message: String) : Exception(message) {
    /** For the engine, which gives it back as it was. */
    fun thrown() = PlatformException.Failed(MARK + message)

    companion object {
        private const val MARK = "Told: "
        /** What to say about something that failed on this device. */
        fun words(why: String) = if (why.startsWith(MARK)) why.removePrefix(MARK) else OpeningProblem.named(why).words
    }
}
