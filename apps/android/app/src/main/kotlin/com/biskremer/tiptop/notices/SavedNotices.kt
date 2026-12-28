package com.biskremer.tiptop.notices

import android.content.Context
import android.content.SharedPreferences
import androidx.core.content.edit

/** Written at once, not a moment later: what is owed must still be known when the app is ended right after. */
class SavedNotices(context: Context, name: String = "notices") : NoticeMemory {
    private val saved: SharedPreferences = context.getSharedPreferences(name, Context.MODE_PRIVATE)

    override val isOn get() = saved.getBoolean(ON, false)
    override val owesForgetting get() = saved.getBoolean(OWES, false)
    override var wasAsked: Boolean
        get() = saved.getBoolean(ASKED, false)
        set(value) = saved.edit(commit = true) { putBoolean(ASKED, value) }
    override var wasOffered: Boolean
        get() = saved.getBoolean(OFFERED, false)
        set(value) = saved.edit(commit = true) { putBoolean(OFFERED, value) }
    override fun turnOn() = saved.edit(commit = true) { putBoolean(ON, true) }
    override fun turnOff() = saved.edit(commit = true) { putBoolean(ON, false); putBoolean(OWES, true) }
    override fun forgotten() = saved.edit(commit = true) { putBoolean(OWES, false) }

    /** Whether this one may make a sound. It counts at once. */
    fun mayRing(now: Long): Boolean = synchronized(SavedNotices) {
        val limit = NoticeLimit(saved.getString(RANG, "")!!.split(' ').mapNotNull(String::toLongOrNull), now)
        saved.edit(commit = true) { putString(RANG, limit.after.joinToString(" ")) }
        limit.mayRing
    }

    private companion object {
        const val ON = "on"
        const val OWES = "owesForgetting"
        const val ASKED = "wasAsked"
        const val OFFERED = "wasOffered"
        const val RANG = "rang"
    }
}
