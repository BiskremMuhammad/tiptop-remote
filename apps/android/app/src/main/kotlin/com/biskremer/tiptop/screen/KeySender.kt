package com.biskremer.tiptop.screen

import androidx.compose.runtime.mutableStateListOf

/** Turns keys into messages: those of a connected keyboard, the row on screen, and what the on-screen keyboard types. */
class KeySender(private val computer: Computer, val altIsCommand: () -> Boolean) {
    /** Ctrl, alt or command tapped on screen. They stay down for the next key or click. */
    val held = mutableStateListOf<Int>()

    /** A key goes over as another one. */
    var swapped: () -> Unit = {}

    /** What is down on a connected keyboard. */
    private val down = mutableListOf<Int>()
    private var capsLock = false

    val modifiers get() = (held + down).fold(if (capsLock) 16 else 0) { sum, usage -> sum or Usages.modifier(usage) }

    private fun send(usage: Int, down: Boolean, isRepeat: Boolean = false) = computer.key(usage, down, isRepeat, modifiers)

    // MARK: A connected keyboard

    /** `withoutShift`: it was pressed before Shift was, and arrives after it. */
    fun press(key: Int, isRepeat: Boolean, capsLock: Boolean, withoutShift: Boolean = false) {
        this.capsLock = capsLock
        if (key == Usages.CAPS_LOCK) { if (!isRepeat) { send(key, true); send(key, false) }; return }
        val usage = if (altIsCommand()) Usages.altAsCommand(key) else key
        // Its beginning was for something else, such as closing what was in front.
        if (isRepeat && usage !in down) return
        if (usage in down) { if (isRepeat && Usages.modifier(usage) == 0) send(usage, true, isRepeat = true); return }
        if (usage != key) swapped()
        if (withoutShift) aroundShift { down += usage; send(usage, true) } else { down += usage; send(usage, true) }
    }

    fun release(key: Int) {
        val usage = if (altIsCommand()) Usages.altAsCommand(key) else key
        if (!down.remove(usage)) return
        send(usage, false)
        when (Usages.modifier(usage)) {
            0 -> letGo()
            // Android may keep the end of a shortcut to itself. Nothing may stay down.
            8 -> for (left in down.filter { Usages.modifier(it) == 0 }) { down -= left; send(left, false) }
        }
    }

    // MARK: On screen

    /** `shift`: with it, also if it is up. `withoutShift`: without it, also if it is down. */
    fun tap(usage: Int, shift: Boolean = false, withoutShift: Boolean = false) {
        if (withoutShift) return aroundShift { tap(usage) }
        if (shift && modifiers and 1 == 0) { held += Usages.SHIFT; send(Usages.SHIFT, true) }
        send(usage, true)
        send(usage, false)
        letGo()
    }

    /** Characters go as they are, so the computer's keyboard language doesn't matter. Shortcuts, Return, Tab and the space bar are keys. */
    fun type(text: String) {
        val isShortcut = modifiers and (Usages.modifier(Usages.CONTROL) or Usages.modifier(Usages.ALT) or Usages.modifier(Usages.COMMAND)) != 0
        val plain = StringBuilder()
        fun send() { if (plain.isNotEmpty()) computer.text(plain.toString()); plain.clear() }
        for (character in text) {
            val key = TypedKeys.key(character)
            if (key != null && (isShortcut || character.isWhitespace())) { send(); tap(key.usage, key.shift) } else if (!isShortcut) plain.append(character)
        }
        send()
    }

    /** Takes back what an on-screen keyboard typed. Shift, held for the next letter, isn't meant for that: some programs delete more with it. */
    fun erase(count: Int) {
        if (count > 0) aroundShift { repeat(count) { tap(Usages.BACKSPACE) } }
    }

    /** Shift goes up for it, and down again. */
    private fun aroundShift(action: () -> Unit) {
        val shifts = down.filter { Usages.modifier(it) == Usages.modifier(Usages.SHIFT) }
        for (shift in shifts) { down -= shift; send(shift, false) }
        action()
        for (shift in shifts) { down += shift; send(shift, true) }
    }

    /** A word being typed became another one. */
    fun replace(old: String, new: String) = Typing.difference(old, new).let { (count, add) -> erase(count); type(add) }

    fun toggle(usage: Int) { if (held.remove(usage)) send(usage, false) else { held += usage; send(usage, true) } }

    /** After the key or click they were meant for. */
    fun letGo() { while (held.isNotEmpty()) send(held.removeAt(held.lastIndex), false) }

    fun releaseAll() { down.clear(); held.clear(); computer.releaseAll() }
}
