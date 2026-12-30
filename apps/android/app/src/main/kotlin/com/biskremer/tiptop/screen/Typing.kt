package com.biskremer.tiptop.screen

import android.view.KeyEvent
import android.view.View
import android.view.inputmethod.BaseInputConnection
import java.text.BreakIterator

/**
 * What the on-screen keyboard talks to. There is no text here: letters go straight to the other computer. Keyboards that keep changing
 * the word being typed are followed by taking back what is different. `hadShift`: whether a key of a connected keyboard was pressed with Shift, if it is one.
 * `send`: false when nothing of it arrived. `anew`: the keyboard shall forget the word it is putting together.
 */
class Typing(view: View, private val hadShift: (KeyEvent) -> Boolean?, private val anew: () -> Unit, private val send: ((KeySender) -> Unit) -> Boolean) : BaseInputConnection(view, false) {
    private var composing = ""

    private fun become(text: String) {
        val old = composing
        composing = text
        // Nothing of the word is over there. To take it back later would delete something else.
        if (!send { it.replace(old, text) }) forget()
    }

    /** What is typed next goes somewhere else: nothing from before may be taken back there. */
    fun forget() {
        if (composing.isEmpty()) return
        composing = ""
        anew()
    }

    override fun commitText(text: CharSequence, cursor: Int): Boolean { become(text.toString()); composing = ""; return true }
    override fun setComposingText(text: CharSequence, cursor: Int): Boolean { become(text.toString()); return true }
    override fun finishComposingText(): Boolean { composing = ""; return true }

    override fun deleteSurroundingText(before: Int, after: Int): Boolean {
        composing = ""
        send { keys -> keys.erase(before.coerceIn(0, 200)); repeat(after.coerceIn(0, 200)) { keys.tap(0x4C) } }
        return true
    }
    override fun deleteSurroundingTextInCodePoints(before: Int, after: Int) = deleteSurroundingText(before, after)

    override fun sendKeyEvent(event: KeyEvent): Boolean {
        val usage = Usages.of(event)
        if (event.action == KeyEvent.ACTION_DOWN) send { keys ->
            val hadShift = hadShift(event)
            if (usage != null) { if (Usages.modifier(usage) == 0) keys.tap(usage, hadShift ?: event.isShiftPressed, withoutShift = hadShift == false) } else if (event.unicodeChar != 0) keys.type(event.unicodeChar.toChar().toString())
        }
        return true
    }
    override fun performEditorAction(action: Int): Boolean { send { it.tap(Usages.RETURN) }; return true }

    // Keyboards ask what is before the cursor. There is nothing to tell them, but always something to delete.
    override fun getTextBeforeCursor(length: Int, flags: Int): CharSequence = ""
    override fun getTextAfterCursor(length: Int, flags: Int): CharSequence = ""

    companion object {
        /** How many letters to take back, and what to type then. */
        fun difference(old: String, new: String): Pair<Int, String> {
            val same = old.commonPrefixWith(new).length
            return count(old.substring(same)) to new.substring(same)
        }

        /** How often the delete key has to be pressed: an emoji made of many parts is one. */
        private fun count(text: String): Int {
            val borders = BreakIterator.getCharacterInstance().apply { setText(text) }
            return generateSequence { borders.next().takeIf { it != BreakIterator.DONE } }.count()
        }
    }
}
