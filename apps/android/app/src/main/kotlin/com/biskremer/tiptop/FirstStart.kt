package com.biskremer.tiptop

import com.biskremer.tiptop.account.Account

/** Signing in, right on the first page of all. The same rule as `FirstStart` in Swift. The other pages there are for computers, which can be opened. */
internal fun showsWelcome(phase: Account.Phase?, wasSkipped: Boolean, hasComputers: Boolean) = (phase == Account.Phase.SignedOut || phase == Account.Phase.Working) && !wasSkipped && !hasComputers

/** Where Tiptop is, for the other computer. Sent as it stands here, with nothing after it. */
object TiptopLink {
    const val ADDRESS = "https://tiptop.biskremer.com"
    const val SHOWN = "tiptop.biskremer.com"
}
