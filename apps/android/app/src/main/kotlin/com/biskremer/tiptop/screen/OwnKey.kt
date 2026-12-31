package com.biskremer.tiptop.screen

import android.view.InputDevice
import android.view.KeyEvent
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue

/**
 * The one key of a connected keyboard that is Tiptop's own. Held with a letter it does something here. Held alone for half a second it shows
 * the list of those letters. With every other key it goes to the computer, as if it was never ours, and before that key.
 *
 * `readsAloud`: a screen reader runs. Its own keys come first.
 * Without any screen or clock, so that tests can walk through all of it. Keys are named by their place, as in [Usages].
 */
class OwnKey(private val key: () -> Int?, private val hands: Hands, private val readsAloud: () -> Boolean = { false }) {
    interface Hands {
        /** To the computer, because it wasn't for us. */
        fun send(key: Int, down: Boolean)
        /** Whether this letter has something to do now. */
        fun can(letter: Char): Boolean
        fun act(letter: Char)
        fun list(shows: Boolean)
        /** This letter was picked from the list, which goes by itself now. Just before `act`, which waits for nothing. */
        fun light(letter: Char)
        /** Call `waited` in half a second, or don't any more. */
        fun clock(runs: Boolean)
    }
    private enum class Phase {
        Up,
        /** Down, and the computer doesn't know. */
        Waiting,
        /** The same, after one of our letters. The list doesn't come any more. */
        Used,
        Listed,
        /** The list is on its way out. What isn't ours still goes nowhere. */
        Leaving,
        /** The computer has it. */
        Through,
    }

    private var phase by mutableStateOf(Phase.Up)
    /** The list is there or on its way out, and our key is still held: no press is for the computer. */
    val keepsPresses get() = phase == Phase.Listed || phase == Phase.Leaving
    /** The one that is down. What counts may change meanwhile, with the language of the keyboard. */
    private var held = 0
    private val modifiers = mutableSetOf<Int>()
    /** What went down here goes up here. */
    private val kept = mutableSetOf<Int>()

    /**
     * Whether it stays here. `letter`: which of ours it would be, or null. `isHeld`: the system says that our key is down, and nothing else.
     * It may know better: after something was in front, or when it holds a key for the person.
     */
    fun down(key: Int, letter: Char?, isRepeat: Boolean, isHeld: Boolean = false): Boolean {
        if (isRepeat) return key in kept || (key == held && phase != Phase.Up && phase != Phase.Through)
        kept -= key
        if (key == this.key()) {
            // Its end never came, or it is another one now and the first is still down.
            if (phase != Phase.Up) {
                // The computer still has it, and nobody else would let it go there.
                if (held == key && phase == Phase.Through) hands.send(key, false)
                if (held != key && phase != Phase.Through) kept += held
                close()
            }
            held = key
            if (modifiers.isNotEmpty()) { phase = Phase.Through; return false }
            phase = Phase.Waiting
            hands.clock(true)
            return true
        }
        val isOurs = letter in LETTERS && modifiers.isEmpty()
        if (Usages.modifier(key) != 0 || (key in READER && readsAloud())) modifiers += key
        if (phase == Phase.Up && !(isOurs && isHeld)) return false
        if (isOurs) {
            kept += key
            if (phase == Phase.Waiting) { hands.clock(false); phase = Phase.Used }
            if (!hands.can(letter!!)) return true
            if (phase == Phase.Listed) choose(letter) else hands.act(letter)
            return true
        }
        if (keepsPresses) { kept += key; return true }
        goThrough()
        return false
    }

    /** Whether it stays here. */
    fun up(key: Int): Boolean {
        modifiers -= key
        if (key != held || phase == Phase.Up) return kept.remove(key)
        val was = phase
        close()
        // Alone and short: some keyboards change the language with it.
        if (was == Phase.Waiting) { hands.send(key, true); hands.send(key, false) }
        return was != Phase.Through
    }

    fun waited() { if (phase == Phase.Waiting) { phase = Phase.Listed; hands.list(true) } }

    /** A click or a scroll is on its way to the computer. */
    fun clicked() { if (phase == Phase.Waiting || phase == Phase.Used) goThrough() }

    /** A press on the list. Only as long as it is really there. */
    fun picked(letter: Char) { if (phase == Phase.Listed && hands.can(letter)) choose(letter) }
    private fun choose(letter: Char) { phase = Phase.Leaving; hands.light(letter); hands.act(letter) }

    /** A press beside the list. */
    fun closed() { if (phase == Phase.Listed) { phase = Phase.Leaving; hands.list(false) } }

    /** Nothing of the list can be seen any more. */
    fun gone() { if (phase == Phase.Leaving) phase = Phase.Used }

    /** From here on nobody says any more what is let go. */
    fun forget() { close(); modifiers.clear(); kept.clear() }

    private fun goThrough() {
        if (phase == Phase.Through) return
        hands.clock(false)
        phase = Phase.Through
        hands.send(held, true)
    }
    private fun close() {
        val was = phase
        phase = Phase.Up
        if (was == Phase.Waiting) hands.clock(false)
        if (was == Phase.Listed) hands.list(false)
    }

    companion object {
        /** Until the list shows. */
        const val PATIENCE = 500L
        const val RIGHT_ALT = 0xE6
        const val RIGHT_CONTROL = 0xE4

        /** `chosen`: in the settings. Without a choice it is right Alt, or right Ctrl where the keyboard writes with right Alt. */
        fun which(chosen: String, writes: () -> Boolean): Int? = when (chosen) { "alt" -> RIGHT_ALT; "ctrl" -> RIGHT_CONTROL; "off" -> null; else -> if (writes()) RIGHT_CONTROL else RIGHT_ALT }
        /** For the settings: what counts with the keyboards that are connected now. */
        fun now(chosen: String) = which(chosen) {
            InputDevice.getDeviceIds().any { id -> InputDevice.getDevice(id)?.takeIf { !it.isVirtual && it.keyboardType == InputDevice.KEYBOARD_TYPE_ALPHABETIC }?.let { rightAltWrites(it.keyCharacterMap::get) } == true }
        }
        /** What TalkBack takes for its own shortcuts, besides Alt and Command. */
        private val READER = setOf(Usages.CAPS_LOCK, Usages.INSERT)

        /** Also ours when there is nothing to do, so that nothing surprising happens on the computer. */
        val LETTERS = ('1'..'9').toSet() + setOf('D', 'S', 'G', 'M', 'C', 'L')

        /**
         * Which letter or digit a key is. `written`: what it writes by itself. `isLatin`: whether that keyboard writes Latin letters.
         * If not, as in Arabic, the place counts, because the Latin letters are printed there too. Digits always count by their place.
         */
        fun letter(key: Int, written: Int, isLatin: Boolean): Char? = when {
            key in 0x1E..0x26 -> '1' + (key - 0x1E)
            key in 0x59..0x61 -> '1' + (key - 0x59)
            isLatin -> written.toChar().uppercaseChar().takeIf { it in 'A'..'Z' }
            key in 0x04..0x1D -> 'A' + (key - 0x04)
            else -> null
        }

        private val WRITING = (KeyEvent.KEYCODE_A..KeyEvent.KEYCODE_Z) + (KeyEvent.KEYCODE_0..KeyEvent.KEYCODE_9) +
            listOf(KeyEvent.KEYCODE_COMMA, KeyEvent.KEYCODE_PERIOD, KeyEvent.KEYCODE_GRAVE, KeyEvent.KEYCODE_MINUS, KeyEvent.KEYCODE_EQUALS, KeyEvent.KEYCODE_LEFT_BRACKET, KeyEvent.KEYCODE_RIGHT_BRACKET, KeyEvent.KEYCODE_BACKSLASH, KeyEvent.KEYCODE_SEMICOLON, KeyEvent.KEYCODE_APOSTROPHE, KeyEvent.KEYCODE_SLASH)

        /** An accent, which waits for its letter, has a mark in its highest bit. All of Unicode's block of them: older Androids don't know the newest, such as the riyal's. */
        private fun isCurrency(written: Int) = written in 0x20A0..0x20CF || (written > 0 && Character.getType(written) == Character.CURRENCY_SYMBOL.toInt())

        /** `get`: what a key writes with these others held, as `KeyCharacterMap.get`. */
        fun isLatin(get: (Int, Int) -> Int) = (KeyEvent.KEYCODE_A..KeyEvent.KEYCODE_Z).any { get(it, 0).toChar().lowercaseChar() in 'a'..'z' }
        /**
         * Some keyboards write accents with either Alt. There the left one does it all. Currency signs don't count: Arabic keyboards write only
         * the riyal with it, and the key shall stay the same for someone who switches between English and Arabic.
         */
        fun rightAltWrites(get: (Int, Int) -> Int) = WRITING.any { code ->
            get(code, KeyEvent.META_ALT_ON or KeyEvent.META_ALT_RIGHT_ON).let { it != 0 && it != get(code, KeyEvent.META_ALT_ON or KeyEvent.META_ALT_LEFT_ON) && !isCurrency(it) }
        }
    }
}
