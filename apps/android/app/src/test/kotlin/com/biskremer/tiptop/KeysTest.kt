package com.biskremer.tiptop

import android.view.KeyEvent
import android.view.Surface
import android.view.View
import com.biskremer.tiptop.screen.Computer
import com.biskremer.tiptop.screen.KeySender
import com.biskremer.tiptop.screen.Point
import com.biskremer.tiptop.screen.ShortcutKeys
import com.biskremer.tiptop.screen.TypedKeys
import com.biskremer.tiptop.screen.Typing
import com.biskremer.tiptop.screen.Usages
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class KeysTest {
    private val sent = mutableListOf<String>()
    private var altIsCommand = false
    private val keys = KeySender(object : Computer {
        override val key = byteArrayOf()
        override val name = ""
        override val listener get() = error("unused")
        override fun draw(on: Surface?) {}
        override fun showDisplay(id: UInt) = false
        override fun showPreviews(on: Boolean) {}
        override val typingWaits get() = false
        override val secondsSincePiece get() = 0.0
        override fun pointer(at: Point) {}
        override fun button(at: Point, button: Int, down: Boolean, clicks: Int, modifiers: Int) {}
        override fun scroll(dx: Float, dy: Float, precise: Boolean, modifiers: Int) {}
        override fun key(usage: Int, down: Boolean, isRepeat: Boolean, modifiers: Int) { sent += "${usage.toString(16)}${if (isRepeat) "*" else if (down) "+" else "-"}$modifiers" }
        override fun text(typed: String) { sent += "“$typed”" }
        override fun releaseAll() { sent += "all" }
        override fun sendClipboard(text: String) = true
        override fun send(files: List<com.biskremer.tiptop.engine.PickedFile>) {}
        override fun fetchFiles(id: UInt) {}
        override fun stopFiles(id: UInt) {}
        override fun leave() {}
    }) { altIsCommand }
    private fun sent(vararg expected: String) { assertEquals(expected.toList(), sent); sent.clear() }

    @Test fun `typed text goes as it is, in every language`() {
        keys.type("aB?é مرحبا 👩‍👩‍👧\n")
        sent("“aB?é”", "2c+0", "2c-0", "“مرحبا”", "2c+0", "2c-0", "“👩‍👩‍👧”", "28+0", "28-0")
    }

    @Test fun `a key held since something else was in front stays out, until it is pressed again`() {
        for (key in listOf(Usages.ESCAPE, Usages.SHIFT)) { keys.press(key, isRepeat = true, capsLock = false); keys.release(key) }
        sent()
        keys.press(Usages.ESCAPE, false, false); keys.press(Usages.ESCAPE, true, false); keys.release(Usages.ESCAPE)
        sent("29+0", "29*0", "29-0")
    }

    @Test fun `a shortcut is keys`() {
        keys.toggle(Usages.COMMAND)
        keys.type("C")
        sent("e3+8", "e1+9", "6+9", "6-9", "e1-8", "e3-0")
        // There is no key for this one, and typing it while Command is held would mean something else.
        keys.toggle(Usages.COMMAND); keys.type("é"); keys.toggle(Usages.COMMAND)
        sent("e3+8", "e3-0")
        assertEquals(TypedKeys.key('\''), TypedKeys.key('\u2019'))
        assertNull(TypedKeys.key('é'))
        for (character in ' '..'~') assertTrue("$character", TypedKeys.key(character) != null)
    }

    @Test fun `a key tapped on screen stays down for the next one only`() {
        keys.toggle(Usages.COMMAND)
        keys.tap(0x06)
        sent("e3+8", "6+8", "6-8", "e3-0")
        keys.toggle(Usages.CONTROL); keys.toggle(Usages.CONTROL)
        sent("e0+2", "e0-0")
    }

    @Test fun `a connected keyboard repeats, and nothing stays down after a shortcut`() {
        keys.press(Usages.COMMAND, false, false)
        keys.press(0x04, false, false); keys.press(0x04, true, false)
        keys.release(Usages.COMMAND)   // Android kept the end of A
        sent("e3+8", "4+8", "4*8", "e3-0", "4-0")
        keys.release(0x04)
        sent()
    }

    @Test fun `alt works as command when asked`() {
        altIsCommand = true
        keys.press(Usages.ALT, false, false); keys.release(Usages.ALT)
        sent("e3+8", "e3-0")
    }

    /** A Mac's screenshot from a Windows keyboard. */
    @Test fun `alt, shift and 5 are command, shift and 5, whichever goes down or up first`() {
        altIsCommand = true
        fun down(vararg keys: Int) = keys.forEach { this.keys.press(it, false, false) }
        fun up(vararg keys: Int) = keys.forEach { this.keys.release(it) }
        val five = 0x22
        down(Usages.ALT, Usages.SHIFT, five); up(five, Usages.SHIFT, Usages.ALT)
        sent("e3+8", "e1+9", "22+9", "22-9", "e1-8", "e3-0")
        down(Usages.SHIFT, Usages.ALT, five); up(five, Usages.ALT, Usages.SHIFT)
        sent("e1+1", "e3+9", "22+9", "22-9", "e3-1", "e1-0")
        // The 5 last: letting go of Command lets go of it too.
        down(Usages.ALT, Usages.SHIFT, five); up(Usages.ALT, Usages.SHIFT, five)
        sent("e3+8", "e1+9", "22+9", "e3-1", "22-1", "e1-0")
        assertEquals(0, keys.modifiers)
    }

    @Test fun `only shortcuts and Shift pass the on-screen keyboard, and a key goes up the way it went down`() {
        val (alt, shift, letter) = listOf(KeyEvent.KEYCODE_ALT_LEFT, KeyEvent.KEYCODE_SHIFT_LEFT, KeyEvent.KEYCODE_E)
        val (withAlt, withShift) = listOf(KeyEvent.META_ALT_ON or KeyEvent.META_ALT_LEFT_ON, KeyEvent.META_SHIFT_ON or KeyEvent.META_SHIFT_LEFT_ON)
        val shortcuts = ShortcutKeys({ altIsCommand }) { "off" }
        fun has(code: Int, isDown: Boolean, state: Int) = shortcuts.has(code, isDown, state) { _, _ -> 0 }
        // Plain typing, large letters and AltGr.
        val altGr = KeyEvent.META_ALT_ON or KeyEvent.META_ALT_RIGHT_ON
        for ((code, state) in listOf(letter to 0, letter to withShift, KeyEvent.KEYCODE_ALT_RIGHT to altGr, letter to altGr, KeyEvent.KEYCODE_BACK to 0)) {
            assertFalse(has(code, true, state)); assertFalse(has(code, false, state))
        }
        // Alt first: all of it. Up in any order.
        assertTrue(has(alt, true, withAlt)); assertTrue(has(shift, true, withAlt or withShift)); assertTrue(has(letter, true, withAlt or withShift))
        assertTrue(has(alt, false, withShift)); assertTrue(has(letter, false, withShift)); assertTrue(has(shift, false, 0))
        // Shift first, also around a letter that is typed.
        assertTrue(has(shift, true, withShift)); assertFalse(has(letter, true, withShift)); assertFalse(has(letter, false, withShift))
        assertTrue(has(alt, true, withAlt or withShift)); assertTrue(has(letter, true, withAlt or withShift))
        assertTrue(has(letter, false, withAlt or withShift)); assertTrue(has(alt, false, withShift)); assertTrue(has(shift, false, 0))
        // Without a word about what else is down.
        for (code in listOf(alt, shift, letter)) assertTrue(has(code, true, 0))
        for (code in listOf(alt, shift, letter)) assertTrue(has(code, false, 0))
        assertFalse(has(letter, true, 0))
        // The window lost the keyboard while Alt was down.
        has(alt, true, withAlt); shortcuts.forget()
        assertFalse(has(letter, true, 0))
        altIsCommand = true
        assertTrue(has(KeyEvent.KEYCODE_ALT_RIGHT, true, altGr)); assertTrue(has(letter, true, altGr))
    }

    @Test fun `the very first AltGr of a German keyboard goes to the on-screen keyboard, and types`() {
        val (altGr, q) = KeyEvent.KEYCODE_ALT_RIGHT to KeyEvent.KEYCODE_Q
        val state = KeyEvent.META_ALT_ON or KeyEvent.META_ALT_RIGHT_ON
        fun english(code: Int, with: Int) = if (with == 0 && code in KeyEvent.KEYCODE_A..KeyEvent.KEYCODE_Z) 'a'.code + code - KeyEvent.KEYCODE_A else 0
        fun german(code: Int, with: Int) = if (with == state && code == q) '@'.code else english(code, with)
        for (before in listOf(emptyList(), listOf(KeyEvent.KEYCODE_A, KeyEvent.KEYCODE_N))) {
            val shortcuts = ShortcutKeys({ altIsCommand }) { "" }
            for (code in before) { assertFalse(shortcuts.has(code, true, 0, ::german)); assertFalse(shortcuts.has(code, false, 0, ::german)) }
            assertFalse(shortcuts.has(altGr, true, state, ::german)); assertFalse(shortcuts.has(q, true, state, ::german))
            assertFalse(shortcuts.has(q, false, state, ::german)); assertFalse(shortcuts.has(altGr, false, 0, ::german))
        }
        // Where it writes nothing it is Tiptop's own, or a shortcut.
        assertTrue(ShortcutKeys({ altIsCommand }) { "" }.has(altGr, true, state, ::english))
        // As chosen in the settings.
        assertTrue(ShortcutKeys({ altIsCommand }) { "alt" }.has(altGr, true, state, ::german))
    }

    @Test fun `Shift stays down while the on-screen keyboard types with it`() {
        keys.press(Usages.SHIFT, false, false)
        keys.type("H"); keys.tap(Usages.RETURN, shift = true)
        sent("e1+1", "“H”", "28+1", "28-1")
        keys.release(Usages.SHIFT)
        sent("e1-0")
    }

    @Test fun `a key pressed before Shift doesn't get it, also when it arrives later`() {
        keys.press(Usages.SHIFT, false, false); keys.press(Usages.LEFT, false, false, withoutShift = true)
        sent("e1+1", "e1-0", "50+0", "e1+1")
        keys.release(Usages.LEFT); keys.release(Usages.SHIFT)
        sent("50-1", "e1-0")
        keys.press(Usages.SHIFT, false, false); keys.tap(Usages.RETURN, withoutShift = true); keys.release(Usages.SHIFT); keys.tap(Usages.RETURN, withoutShift = true)
        sent("e1+1", "e1-0", "28+0", "28-0", "e1+1", "e1-0", "28+0", "28-0")
    }

    @Test fun `an accent is put on its own letter, and nothing before it is touched`() {
        val erase = arrayOf("2a+0", "2a-0")
        for ((accent, letter) in listOf("´" to "é", "ˆ" to "ê", "¨" to "ë", "\"" to "ë", "`" to "è", "¨" to "Ë")) {
            keys.replace("", accent); keys.replace(accent, letter)
            sent("“$accent”", *erase, "“$letter”")
        }
        // Nothing of its own: nothing to take back.
        keys.replace("", ""); keys.replace("", "é"); keys.erase(0)
        sent("“é”")
        // Shift is held for the letter: up around the correction, and then down again.
        for (shift in listOf(Usages.SHIFT, 0xE5)) {
            val name = shift.toString(16)
            keys.press(shift, false, false); keys.replace("", "¨"); keys.replace("¨", "Ë"); keys.release(shift)
            sent("$name+1", "“¨”", "$name-0", *erase, "$name+1", "“Ë”", "$name-0")
        }
        assertEquals(0, keys.modifiers)
    }

    /** Whatever a keyboard makes of a word: what is on the other computer is the new word, and what stood before it still stands. */
    @Test fun `a correction never takes back more than its own`() {
        val random = kotlin.random.Random(1)
        val letters = "abë´¨اأ🙂 ".codePoints().toArray()
        fun word() = buildString { repeat(random.nextInt(6)) { appendCodePoint(letters[random.nextInt(letters.size)]) } }
        repeat(5000) {
            if (random.nextBoolean()) keys.press(Usages.SHIFT, false, false)
            val before = "before "
            val there = mutableListOf(*before.map(Char::toString).toTypedArray())
            val (old, new) = word() to word()
            keys.replace("", old); keys.replace(old, new)
            for (one in sent) when {
                one.startsWith("“") -> one.drop(1).dropLast(1).codePoints().forEach { there += String(Character.toChars(it)) }
                one.startsWith("2a+") -> { assertEquals("Without Shift", "2a+0", one); there.removeAt(there.lastIndex); assertTrue("Something before it is gone", there.size >= before.length) }
                one.startsWith("2c+") -> there += " "
            }
            assertEquals(before + new, there.joinToString(""))
            keys.release(Usages.SHIFT); sent.clear()
            assertEquals(0, keys.modifiers)
        }
    }

    @Test fun `caps lock counts`() { keys.press(0x04, false, capsLock = true); sent("4+16") }

    @Test fun `keys are known by their place`() {
        // Linux's numbers for Q, A, Enter, left Shift, the up arrow, F12 and right Alt.
        val expected = mapOf(16 to 0x14, 30 to 0x04, 28 to 0x28, 42 to 0xE1, 103 to 0x52, 88 to 0x45, 100 to 0xE6, 57 to 0x2C, 14 to 0x2A, 15 to 0x2B, 53 to 0x38, 55 to 0x55, 56 to 0xE2, 58 to 0x39, 59 to 0x3A, 68 to 0x43, 71 to 0x5F, 83 to 0x63, 111 to 0x4C, 125 to 0xE3)
        for ((code, usage) in expected) assertEquals("scan code $code", usage, Usages.byScanCode[code])
        assertEquals(Usages.byScanCode.size, Usages.byScanCode.values.toSet().size)
    }

    @Test fun `a word being changed only sends the difference`() {
        assertEquals(0 to "o", Typing.difference("hell", "hello"))
        assertEquals(2 to "p", Typing.difference("hello", "help"))
        assertEquals(3 to "", Typing.difference("abc", ""))
        assertEquals(1 to "🙂", Typing.difference("a🙃", "a🙂"))
        assertEquals(1 to "ى", Typing.difference("علي", "على"))
    }

    // MARK: A word that the on-screen keyboard is still putting together

    /** Whether typing waits for a click on another display. */
    private var waits = false
    private var restarts = 0
    private fun typing() = Typing(View(null), { null }, { restarts++ }) { work -> if (!waits) work(keys); !waits }

    @Test fun `what was typed in vain is never taken back in the window that is tapped next`() {
        waits = true
        val typing = typing()
        for (part in listOf("n", "ni", "nih", "niha", "nihao")) typing.setComposingText(part, 1)
        sent()
        assertEquals("The keyboard begins anew each time", 5, restarts)
        // The tap, and then the characters are picked.
        waits = false
        typing.commitText("你好", 1)
        sent("“你好”")
    }

    @Test fun `the display changes in the middle of a word`() {
        val typing = typing()
        typing.setComposingText("ni", 1); typing.setComposingText("nihao", 1)
        sent("“ni”", "“hao”")
        typing.forget()
        assertEquals(1, restarts)
        typing.commitText("你好", 1)
        sent("“你好”")
        // Nothing to forget, so the keyboard is left alone.
        typing.forget()
        assertEquals(1, restarts)
    }

    @Test fun `in the same window the word is still put right`() {
        val typing = typing()
        typing.setComposingText("teh", 1); typing.commitText("the", 1)
        sent("“teh”", "2a+0", "2a-0", "2a+0", "2a-0", "“he”")
        assertEquals(0, restarts)
    }
}
