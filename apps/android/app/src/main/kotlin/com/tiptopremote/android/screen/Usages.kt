package com.tiptopremote.android.screen

import android.view.KeyEvent

/** USB HID keyboard usages, which is how the protocol names keys: by their place, not by what is printed on them. */
object Usages {
    const val RETURN = 0x28
    const val ESCAPE = 0x29
    const val BACKSPACE = 0x2A
    const val TAB = 0x2B
    const val CAPS_LOCK = 0x39
    const val RIGHT = 0x4F
    const val LEFT = 0x50
    const val DOWN = 0x51
    const val UP = 0x52
    const val CONTROL = 0xE0
    const val SHIFT = 0xE1
    const val ALT = 0xE2
    const val COMMAND = 0xE3
    const val V = 0x19

    /** What each of the eight keys counts as in `modifiers`. */
    fun modifier(usage: Int) = when (usage) { 0xE0, 0xE4 -> 2; 0xE1, 0xE5 -> 1; 0xE2, 0xE6 -> 4; 0xE3, 0xE7 -> 8; else -> 0 }

    /** "Alt works as Command": on a Windows keyboard, Alt sits where Command does on a Mac. */
    fun altAsCommand(usage: Int) = when (usage) { 0xE2 -> 0xE3; 0xE3 -> 0xE2; 0xE6 -> 0xE7; 0xE7 -> 0xE6; else -> usage }

    /** A connected keyboard says which key it was by its place. The key code is for everything else, such as an on-screen keyboard. */
    fun of(event: KeyEvent): Int? = byScanCode[event.scanCode] ?: byKeyCode[event.keyCode]

    /** Linux numbers keys row by row, starting at Escape. */
    internal val byScanCode: Map<Int, Int> = buildMap {
        fun row(first: Int, vararg usages: Int) = usages.forEachIndexed { i, usage -> put(first + i, usage) }
        fun letters(first: Int, letters: String) = letters.forEachIndexed { i, letter -> put(first + i, 0x04 + (letter - 'a')) }
        row(1, ESCAPE, 0x1E, 0x1F, 0x20, 0x21, 0x22, 0x23, 0x24, 0x25, 0x26, 0x27, 0x2D, 0x2E, BACKSPACE, TAB)
        letters(16, "qwertyuiop"); row(26, 0x2F, 0x30, RETURN, CONTROL)
        letters(30, "asdfghjkl"); row(39, 0x33, 0x34, 0x35, SHIFT, 0x31)
        letters(44, "zxcvbnm"); row(51, 0x36, 0x37, 0x38, 0xE5, 0x55, ALT, 0x2C, CAPS_LOCK)
        for (i in 0..9) put(59 + i, 0x3A + i)                                                       // F1 to F10
        row(69, 0x53, 0x47, 0x5F, 0x60, 0x61, 0x56, 0x5C, 0x5D, 0x5E, 0x57, 0x59, 0x5A, 0x5B, 0x62, 0x63) // the number pad
        row(86, 0x64, 0x44, 0x45)                                                                   // the key next to Shift, F11, F12
        row(96, 0x58, 0xE4, 0x54, 0x46, 0xE6)
        row(102, 0x4A, UP, 0x4B, LEFT, RIGHT, 0x4D, DOWN, 0x4E, 0x49, 0x4C)
        put(117, 0x67); put(119, 0x48)
        row(125, COMMAND, 0xE7, 0x65)
        for (i in 0..11) put(183 + i, 0x68 + i)                                                     // F13 to F24
    }

    private val byKeyCode: Map<Int, Int> = buildMap {
        for (i in 0..25) put(KeyEvent.KEYCODE_A + i, 0x04 + i)
        for (i in 1..9) put(KeyEvent.KEYCODE_0 + i, 0x1D + i)
        for (i in 1..9) put(KeyEvent.KEYCODE_NUMPAD_0 + i, 0x58 + i)
        for (i in 0..11) put(KeyEvent.KEYCODE_F1 + i, 0x3A + i)
        putAll(mapOf(
            KeyEvent.KEYCODE_0 to 0x27, KeyEvent.KEYCODE_ENTER to RETURN, KeyEvent.KEYCODE_ESCAPE to ESCAPE, KeyEvent.KEYCODE_DEL to BACKSPACE, KeyEvent.KEYCODE_TAB to TAB,
            KeyEvent.KEYCODE_SPACE to 0x2C, KeyEvent.KEYCODE_MINUS to 0x2D, KeyEvent.KEYCODE_EQUALS to 0x2E, KeyEvent.KEYCODE_LEFT_BRACKET to 0x2F, KeyEvent.KEYCODE_RIGHT_BRACKET to 0x30,
            KeyEvent.KEYCODE_BACKSLASH to 0x31, KeyEvent.KEYCODE_SEMICOLON to 0x33, KeyEvent.KEYCODE_APOSTROPHE to 0x34, KeyEvent.KEYCODE_GRAVE to 0x35, KeyEvent.KEYCODE_COMMA to 0x36,
            KeyEvent.KEYCODE_PERIOD to 0x37, KeyEvent.KEYCODE_SLASH to 0x38, KeyEvent.KEYCODE_CAPS_LOCK to CAPS_LOCK, KeyEvent.KEYCODE_SYSRQ to 0x46, KeyEvent.KEYCODE_SCROLL_LOCK to 0x47,
            KeyEvent.KEYCODE_BREAK to 0x48, KeyEvent.KEYCODE_INSERT to 0x49, KeyEvent.KEYCODE_MOVE_HOME to 0x4A, KeyEvent.KEYCODE_PAGE_UP to 0x4B, KeyEvent.KEYCODE_FORWARD_DEL to 0x4C,
            KeyEvent.KEYCODE_MOVE_END to 0x4D, KeyEvent.KEYCODE_PAGE_DOWN to 0x4E, KeyEvent.KEYCODE_DPAD_RIGHT to RIGHT, KeyEvent.KEYCODE_DPAD_LEFT to LEFT, KeyEvent.KEYCODE_DPAD_DOWN to DOWN,
            KeyEvent.KEYCODE_DPAD_UP to UP, KeyEvent.KEYCODE_NUM_LOCK to 0x53, KeyEvent.KEYCODE_NUMPAD_DIVIDE to 0x54, KeyEvent.KEYCODE_NUMPAD_MULTIPLY to 0x55, KeyEvent.KEYCODE_NUMPAD_SUBTRACT to 0x56,
            KeyEvent.KEYCODE_NUMPAD_ADD to 0x57, KeyEvent.KEYCODE_NUMPAD_ENTER to 0x58, KeyEvent.KEYCODE_NUMPAD_0 to 0x62, KeyEvent.KEYCODE_NUMPAD_DOT to 0x63, KeyEvent.KEYCODE_NUMPAD_EQUALS to 0x67,
            KeyEvent.KEYCODE_CTRL_LEFT to CONTROL, KeyEvent.KEYCODE_SHIFT_LEFT to SHIFT, KeyEvent.KEYCODE_ALT_LEFT to ALT, KeyEvent.KEYCODE_META_LEFT to COMMAND,
            KeyEvent.KEYCODE_CTRL_RIGHT to 0xE4, KeyEvent.KEYCODE_SHIFT_RIGHT to 0xE5, KeyEvent.KEYCODE_ALT_RIGHT to 0xE6, KeyEvent.KEYCODE_META_RIGHT to 0xE7,
        ))
    }
}

/**
 * Which key types a character, for on-screen keyboards, which give text instead of keys. As on a US keyboard, because the computer
 * reads keys by their place. Characters it doesn't have, such as é, have no key. The same as `TypedKeys` in RemoteKit.
 */
object TypedKeys {
    data class Key(val usage: Int, val shift: Boolean)

    fun key(character: Char): Key? = keys[character]

    private val keys: Map<Char, Key> = buildMap {
        for (i in 0..25) { put('a' + i, Key(0x04 + i, false)); put('A' + i, Key(0x04 + i, true)) }
        for ((plain, shifted, usage) in listOf(Triple("1234567890", "!@#$%^&*()", 0x1E), Triple("-=[]\\", "_+{}|", 0x2D), Triple(";'`,./", ":\"~<>?", 0x33))) {
            plain.forEachIndexed { i, character -> put(character, Key(usage + i, false)) }
            shifted.forEachIndexed { i, character -> put(character, Key(usage + i, true)) }
        }
        put('\n', Key(Usages.RETURN, false)); put('\t', Key(Usages.TAB, false)); put(' ', Key(0x2C, false))
        // What phones put in their place.
        for ((fancy, plain) in mapOf('\u2019' to '\'', '\u2018' to '\'', '\u201C' to '"', '\u201D' to '"', '\u2013' to '-', '\u2014' to '-', '\u00A0' to ' ')) put(fancy, getValue(plain))
    }
}
