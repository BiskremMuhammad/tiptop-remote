package com.biskremer.tiptop

import com.biskremer.tiptop.account.Account

/** Signing in, right on the first page of all. The same rule as `FirstStart` in Swift. The other pages there are for computers, which can be opened. */
internal fun showsWelcome(phase: Account.Phase?, wasSkipped: Boolean, hasComputers: Boolean) = (phase == Account.Phase.SignedOut || phase == Account.Phase.Working) && !wasSkipped && !hasComputers

/** What to do on a computer that is on the account but may not be opened yet, with the words of its own switch. Null: there is none, so Tiptop has to get there first. */
internal fun turnOnHint(devices: List<Account.Device>): String? {
    val computers = devices.filter { !it.isThis && it.canBeOpened }.ifEmpty { return null }
    val one = computers.singleOrNull() ?: return "On the computer you want to open, turn on “Let my devices open this computer” in Settings."
    return "On ${isolated(one.name)}, turn on “Let my devices open this ${when (one.platform) { "mac" -> "Mac"; "windows" -> "PC"; else -> "computer" }}” in Settings."
}

/** Where Tiptop is, for the other computer. Sent as it stands here, with nothing after it. */
object TiptopLink {
    const val ADDRESS = "https://tiptop.biskremer.com"
    const val SHOWN = "tiptop.biskremer.com"
    /** WhatsApp. Opened as it stands here, as are the next ones: nothing about this copy, the device or the account goes along, and no message is written. */
    const val SUPPORT = "https://wa.me/201550799688"
    const val PRIVACY = "$ADDRESS/privacy"
    /** What the weekly report has in it, and why. */
    const val REPORT = "https://tiptop-remote.com/privacy#better"
    /** Who makes Tiptop. */
    const val DEVELOPER = "https://biskremer.com"
}
