package com.biskremer.tiptop.screen

/** Whether the connection to an open computer is slow. The same as `Slowness` in RemoteKit. Few pictures don't count, because a still screen sends none. */
internal class Slowness {
    private var isSlow = false
    private var others = 0

    /** Call it every second. `roundTrip`: of the newest answer, in milliseconds. `silence`: how long ago that came, or since the beginning. */
    fun look(roundTrip: Double?, silence: Long): Boolean {
        val isBad = silence > SILENT || (roundTrip ?: 0.0) >= SLOW
        others = if (isBad == isSlow) 0 else others + 1
        if (others == LOOKS) { isSlow = isBad; others = 0 }
        return isSlow
    }

    private companion object {
        /** From here on one feels it while typing. No answer for this long is as bad. */
        const val SLOW = 200.0
        const val SILENT = 2000L
        /** It comes and goes only after as many looks in a row, or it would flicker. */
        const val LOOKS = 3
    }
}
