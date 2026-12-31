package com.biskremer.tiptop

import android.view.KeyEvent
import com.biskremer.tiptop.screen.OwnKey
import com.biskremer.tiptop.screen.Usages
import kotlin.random.Random
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class OwnKeyTest {
    private var key: Int? = ALT
    private val did = mutableListOf<String>()
    /** What the computer believes is held. */
    private val there = mutableListOf<Int>()
    private var listShows = false
    private var clockRuns = false
    private var cannot = setOf<Char>()
    private var readsAloud = false
    private val own = OwnKey({ key }, object : OwnKey.Hands {
        override fun send(key: Int, down: Boolean) = there(key, down)
        override fun can(letter: Char) = letter !in cannot
        override fun act(letter: Char) { did += "$letter" }
        override fun list(shows: Boolean) { assertTrue("Twice", listShows != shows); listShows = shows; did += if (shows) "list" else "gone" }
        override fun light(letter: Char) { assertTrue("Not there", listShows); listShows = false; did += "light $letter" }
        override fun clock(runs: Boolean) { clockRuns = runs }
    }) { readsAloud }
    private fun there(key: Int, down: Boolean) {
        if (down) { assertFalse("Down twice", key in there); there += key } else assertTrue("Up without down", there.remove(key))
        did += key.toString(16) + if (down) "+" else "-"
    }
    private fun down(key: Int, letter: Char? = OwnKey.letter(key, 0, false)) { if (!own.down(key, letter, false)) there(key, true) }
    private fun again(key: Int) { if (!own.down(key, OwnKey.letter(key, 0, false), true)) did += "${key.toString(16)}*" }
    private fun up(key: Int) { if (!own.up(key)) there(key, false) }
    private fun halfASecond() { if (clockRuns) { clockRuns = false; own.waited() } }
    private fun did(vararg expected: String) { assertEquals(expected.toList(), did); did.clear() }

    @Test fun `a letter within half a second works at once, and again and again, without the list`() {
        down(ALT); again(ALT); down(D); again(D); up(D); down(D); up(D)
        assertFalse(clockRuns)
        halfASecond(); up(ALT)
        did("D", "D")
    }

    @Test fun `held all the time, D works again after the display changed in between`() {
        down(ALT); down(D); up(D)
        // The change lets go of everything over there, as with every button.
        there.clear()
        down(D); again(D)
        there.clear()
        up(D); down(D); up(D); up(ALT)
        did("D", "D", "D")
        assertTrue(there.isEmpty())
    }

    @Test fun `the list comes when nothing else does, and goes with the key`() {
        down(ALT); halfASecond(); did("list")
        again(ALT); up(ALT); did("gone")
        assertTrue(there.isEmpty())
    }

    @Test fun `a letter from the list lights and does it at once`() {
        down(ALT); halfASecond(); down(S); did("list", "light S", "S")
        up(ALT); up(S); did()
    }

    @Test fun `while the list goes nothing slips through, and our letters still work`() {
        for (close in listOf({ down(S); up(S); did("list", "light S", "S") }, { own.closed(); did("list", "gone") })) {
            down(ALT); halfASecond(); close()
            assertTrue(own.keepsPresses)
            own.clicked(); own.closed(); own.picked('S'); down(X); again(X); did()
            down(D); up(D); did("D")
            own.gone(); assertFalse(own.keepsPresses)
            up(X); did()
            // Nothing can be seen any more: another key is the computer's.
            down(X); up(X); up(ALT); did("e6+", "1b+", "1b-", "e6-")
        }
    }

    @Test fun `once our key is let go the next one gets there, also while the list still fades`() {
        down(ALT); halfASecond(); down(S); up(S); up(ALT); did("list", "light S", "S")
        assertFalse(own.keepsPresses)
        down(X); up(X); own.gone(); down(X); up(X); did("1b+", "1b-", "1b+", "1b-")
    }

    @Test fun `a press on the list does the same as its letter, and nothing when that is off or the list is on its way out`() {
        cannot = setOf('S')
        down(ALT); halfASecond(); own.picked('S'); did("list")
        own.picked('D'); own.picked('D'); did("light D", "D")
        up(ALT); own.picked('D'); did()
    }

    @Test fun `while the list shows nothing else gets to the computer, also when it goes up later`() {
        down(ALT); halfASecond(); down(SHIFT); down(X); down(D); up(ALT)
        did("list", "gone")
        again(X); up(X); up(SHIFT); up(D); did()
    }

    @Test fun `a letter with nothing to do goes nowhere, and the list stays`() {
        cannot = setOf('D')
        down(ALT); down(D); up(D); up(ALT); did()
        down(ALT); halfASecond(); down(D); did("list")
        up(D); up(ALT); did("gone")
    }

    @Test fun `another key takes ours along, and ours is there first`() {
        down(ALT); down(X); up(X); up(ALT); did("e6+", "1b+", "1b-", "e6-")
        // The one up first may be ours.
        down(ALT); down(X); up(ALT); up(X); did("e6+", "1b+", "e6-", "1b-")
    }

    @Test fun `ours after another key is still ours`() {
        down(ALT); down(X); up(X); down(S); up(S); up(ALT)
        did("e6+", "1b+", "1b-", "S", "e6-")
    }

    @Test fun `alone and short it goes to the computer, because it may change the language there`() {
        down(ALT); up(ALT); did("e6+", "e6-")
        assertFalse(clockRuns)
    }

    @Test fun `a click takes it along`() {
        down(ALT); own.clicked(); own.clicked(); up(ALT); did("e6+", "e6-")
        down(ALT); down(D); own.clicked(); up(D); up(ALT); did("D", "e6+", "e6-")
        own.clicked(); did()
    }

    @Test fun `with Shift, Ctrl, Command or the left Alt it is not ours`() {
        for (other in listOf(SHIFT, 0xE0, 0xE2, 0xE3)) {
            val name = other.toString(16)
            down(other); down(ALT); down(S); up(S); up(ALT); up(other)
            did("$name+", "e6+", "16+", "16-", "e6-", "$name-")
            down(ALT); down(other); down(S); up(S); up(other); up(ALT)
            did("e6+", "$name+", "16+", "16-", "$name-", "e6-")
        }
    }

    @Test fun `when Android loses its end, the computer still gets one`() {
        down(ALT); down(X); up(X); did("e6+", "1b+", "1b-")
        // Pressed again, with no end in between.
        down(ALT); did("e6-")
        down(D); up(D); up(ALT); did("D")
        assertTrue(there.isEmpty())
        // Also with another key again, and with Shift.
        down(ALT); down(X); down(ALT); down(X.also { there -= it }); up(X); up(ALT); assertTrue("$there", there.isEmpty())
        down(SHIFT); down(ALT); down(ALT); up(ALT); up(SHIFT); assertTrue("$there", there.isEmpty())
    }

    @Test fun `the screen reader's own keys come first, and only while it runs`() {
        for (reader in listOf(Usages.CAPS_LOCK, Usages.INSERT)) {
            readsAloud = true
            down(reader); down(ALT); halfASecond(); down(S); up(S); up(ALT)
            assertFalse("S" in did || "list" in did); did.clear()
            up(reader); assertTrue(there.isEmpty()); did.clear()
            down(ALT); down(S); up(S); up(ALT); did("S")
            readsAloud = false
            down(reader); did.clear(); down(ALT); down(S); up(S); up(ALT); did("S")
            up(reader); did.clear()
        }
    }

    @Test fun `after leaving nothing is waited for`() {
        down(ALT); halfASecond(); own.forget(); did("list", "gone")
        down(ALT); own.forget(); assertFalse(clockRuns); up(ALT.also { there += it })
        did("e6-")
        down(ALT); halfASecond(); did("list")
    }

    @Test fun `when only the system knows that it is held, the letters still work`() {
        assertTrue(own.down(S, 'S', false, isHeld = true)); up(S); did("S")
        assertFalse(own.down(X, 'X', false, isHeld = true))
        down(S); up(S); did("16+", "16-")
    }

    @Test fun `it goes up as it went down, though another key was chosen meanwhile`() {
        down(ALT); key = OwnKey.RIGHT_CONTROL; up(ALT); did("e6+", "e6-")
        down(ALT); did("e6+"); up(ALT); did("e6-")
        down(OwnKey.RIGHT_CONTROL); down(S); up(S); up(OwnKey.RIGHT_CONTROL); did("S")
        key = null
        down(ALT); down(S); up(S); up(ALT); did("e6+", "16+", "16-", "e6-")
    }

    @Test fun `whatever is pressed, in the end nothing is held on the computer`() {
        val keys = listOf(ALT, ALT, OwnKey.RIGHT_CONTROL, SHIFT, 0xE0, 0xE2, D, S, X)
        for (seed in 0..3000) {
            val random = Random(seed)
            val held = mutableListOf<Int>()
            // In half of them Android loses the end of our key now and then.
            val loses = seed % 2 == 1
            if (loses) key = ALT
            repeat(30) {
                when (random.nextInt(if (loses) 9 else 8)) {
                    8 -> if (ALT in held) down(ALT)
                    0, 1, 2 -> keys.random(random).let { if (it !in held) { held += it; down(it) } }
                    3, 4 -> held.randomOrNull(random)?.let { held -= it; up(it) }
                    5 -> halfASecond()
                    6 -> held.randomOrNull(random)?.let(::again)
                    else -> when (random.nextInt(4)) { 0 -> own.clicked(); 1 -> when (random.nextInt(3)) { 0 -> own.closed(); 1 -> own.picked('D'); else -> own.gone() }; 2 -> if (!loses) key = listOf(ALT, OwnKey.RIGHT_CONTROL, null).random(random); else -> cannot = if (cannot.isEmpty()) setOf('D') else emptySet() }
                }
                assertTrue("$seed: something is held that isn't", held.containsAll(there))
            }
            for (left in held.shuffled(random)) up(left)
            assertTrue("$seed: $there", there.isEmpty() && !listShows && !clockRuns)
            did.clear()
        }
    }

    @Test fun `the letter counts as it is written, without Latin letters the place`() {
        // French: M is right of L, and where M is in English there is a comma.
        assertEquals('M', OwnKey.letter(0x33, 'm'.code, true))
        assertEquals(null, OwnKey.letter(0x10, ','.code, true))
        assertEquals('S', OwnKey.letter(S, 'س'.code, false))
        assertEquals('1', OwnKey.letter(0x1E, '&'.code, true))
        assertEquals('9', OwnKey.letter(0x61, 0, true))
        assertEquals(null, OwnKey.letter(0x27, '0'.code, true))
    }

    @Test fun `right Alt writes only where it writes something else than the left one`() {
        val right = KeyEvent.META_ALT_ON or KeyEvent.META_ALT_RIGHT_ON
        fun english(code: Int, state: Int) = if (state == 0 && code in KeyEvent.KEYCODE_A..KeyEvent.KEYCODE_Z) 'a'.code + code - KeyEvent.KEYCODE_A else 0
        assertFalse(OwnKey.rightAltWrites(::english))
        assertTrue(OwnKey.rightAltWrites { code, state -> if (state == right && code == KeyEvent.KEYCODE_Q) '@'.code else english(code, state) })
        assertFalse("Accents with either", OwnKey.rightAltWrites { code, state -> if (state != 0 && code == KeyEvent.KEYCODE_E) 'é'.code else english(code, state) })
        assertTrue(OwnKey.isLatin(::english))
        assertFalse(OwnKey.isLatin { code, state -> if (state == 0) 'س'.code + code % 5 else 0 })
    }

    @Test fun `currency signs with right Alt don't count, anything else does`() {
        val right = KeyEvent.META_ALT_ON or KeyEvent.META_ALT_RIGHT_ON
        /** `signs`: what that keyboard writes with right Alt. */
        fun key(vararg signs: Pair<Int, Int>) = OwnKey.which("") { OwnKey.rightAltWrites { code, state -> if (state == right) signs.toMap()[code] ?: 0 else 0 } }
        assertEquals("US", ALT, key())
        assertEquals("Arabic with the riyal, the old sign", ALT, key(KeyEvent.KEYCODE_4 to 0xFDFC))
        assertEquals("And the one of 2025", ALT, key(KeyEvent.KEYCODE_4 to 0x20C1))
        assertEquals("Russian with the rouble", ALT, key(KeyEvent.KEYCODE_8 to '₽'.code))
        assertEquals("Only the euro", ALT, key(KeyEvent.KEYCODE_4 to '€'.code))
        assertEquals("British: the euro, but also letters", OwnKey.RIGHT_CONTROL, key(KeyEvent.KEYCODE_4 to '€'.code, KeyEvent.KEYCODE_E to 'é'.code))
        assertEquals("German", OwnKey.RIGHT_CONTROL, key(KeyEvent.KEYCODE_E to '€'.code, KeyEvent.KEYCODE_Q to '@'.code))
        // KeyCharacterMap marks an accent that waits for its letter.
        assertEquals("Accents", OwnKey.RIGHT_CONTROL, key(KeyEvent.KEYCODE_N to ('~'.code or Int.MIN_VALUE)))
        assertEquals("Chosen in the settings", ALT, OwnKey.which("alt") { true })
    }

    private companion object {
        const val ALT = OwnKey.RIGHT_ALT
        const val SHIFT = Usages.SHIFT
        const val D = 0x07
        const val S = 0x16
        const val X = 0x1B
    }
}
