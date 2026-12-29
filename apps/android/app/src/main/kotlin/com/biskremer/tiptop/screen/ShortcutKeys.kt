package com.biskremer.tiptop.screen

import android.view.KeyEvent

/**
 * Which keys of a connected keyboard go to the computer before the on-screen keyboard sees them: those with Ctrl, Alt or Command.
 * Plain typing stays with that one first, because it may put letters together, as for accents or another alphabet.
 * AltGr types letters too, unless Alt works as Command.
 */
class ShortcutKeys(private val altIsCommand: () -> Boolean) {
    private val down = mutableSetOf<Int>()

    /** A key goes up the way it went down. */
    fun has(code: Int, isDown: Boolean, state: Int): Boolean {
        if (!isDown) return down.remove(code)
        val isRight = altIsCommand()
        // Not every keyboard says with each key what else is down.
        val isShortcut = code in KEYS || state and STATE != 0 || down.any { it in KEYS } || (isRight && (code == RIGHT || state and KeyEvent.META_ALT_RIGHT_ON != 0 || RIGHT in down))
        if (isShortcut) down += code else down -= code
        return isShortcut
    }

    /** Whatever is let go now is let go somewhere else. */
    fun forget() = down.clear()

    private companion object {
        const val RIGHT = KeyEvent.KEYCODE_ALT_RIGHT
        val KEYS = setOf(KeyEvent.KEYCODE_ALT_LEFT, KeyEvent.KEYCODE_CTRL_LEFT, KeyEvent.KEYCODE_CTRL_RIGHT, KeyEvent.KEYCODE_META_LEFT, KeyEvent.KEYCODE_META_RIGHT)
        const val STATE = KeyEvent.META_ALT_LEFT_ON or KeyEvent.META_CTRL_MASK or KeyEvent.META_META_MASK
    }
}
