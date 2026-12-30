package com.biskremer.tiptop

import android.content.Context
import android.content.SharedPreferences
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.content.edit
import com.biskremer.tiptop.ui.DeviceLook
import kotlin.properties.ReadWriteProperty
import kotlin.reflect.KProperty

/** What the person chose. Nothing secret is in here. */
class Settings(context: Context, name: String = "settings") : Updates.Memory {
    private val saved: SharedPreferences = context.getSharedPreferences(name, Context.MODE_PRIVATE)

    var appearance by text("appearance", "auto")
    var sharesClipboard by flag("shareClipboard", true)
    var altIsCommand by flag("altIsCommand", false)
    /** The key that is Tiptop's own over an open computer: "alt", "ctrl" or "off". Empty: nobody chose one. */
    var ownKey by text("ownKey", "")
    /** The home screen shows the computers as a list. */
    var homeIsList by flag("homeIsList", false)
    /** "Not now" on the first page. */
    var skippedWelcome by flag("skippedWelcome", false)
    /** One button over an open computer instead of the bar. */
    var smallControls by flag("smallControls", false)
    /** Where it stands, from the left, 0 to 1. Below zero: nobody moved it yet. On its side a phone has another best place. */
    var smallPlace by part("smallPlace", -1f)
    var smallPlaceOnSide by part("smallPlaceOnSide", -1f)
    /** On another computer a finger moves the pointer, as on a trackpad. */
    var fingerIsMouse by flag("fingerIsMouse", false)
    /** How to use fingers on another computer was shown once, for each of the two ways. */
    var sawTouchTips by flag("sawTouchTips", false)
    var sawMouseTips by flag("sawMouseTips", false)
    /** Zero is never. That is only about a computer that is open in front: when the app is left, it closes at once. */
    var idleMinutes by number("idleMinutes", 0)

    override var lookedAt by long("lookedAt", 0)
    override var isTester by flag("isTester", false)

    /** The style the person chose for a computer. */
    fun look(id: String) = DeviceLook.from(saved.getString("look.$id", null))
    fun setLook(id: String, look: DeviceLook?) = saved.edit { if (look == null) remove("look.$id") else putString("look.$id", look.id) }

    private fun text(key: String, usual: String) = Saved(saved.getString(key, usual)!!) { putString(key, it) }
    private fun flag(key: String, usual: Boolean) = Saved(saved.getBoolean(key, usual)) { putBoolean(key, it) }
    private fun number(key: String, usual: Int) = Saved(saved.getInt(key, usual)) { putInt(key, it) }
    private fun long(key: String, usual: Long) = Saved(saved.getLong(key, usual)) { putLong(key, it) }
    private fun part(key: String, usual: Float) = Saved(saved.getFloat(key, usual)) { putFloat(key, it) }

    private inner class Saved<T>(first: T, private val write: SharedPreferences.Editor.(T) -> Unit) : ReadWriteProperty<Settings, T> {
        private var value by mutableStateOf(first)
        override fun getValue(thisRef: Settings, property: KProperty<*>) = value
        override fun setValue(thisRef: Settings, property: KProperty<*>, value: T) { this.value = value; saved.edit { write(value) } }
    }
}
