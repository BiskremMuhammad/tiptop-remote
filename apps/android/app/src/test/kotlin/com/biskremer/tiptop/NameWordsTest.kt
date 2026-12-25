package com.biskremer.tiptop

import com.biskremer.tiptop.ui.wordsHeight
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** The card with the code, when a computer calls itself something else than the page did. */
class NameWordsTest {
    @Test fun `the same name needs no words`() {
        for ((picked, saved) in listOf(
            "Studio Mac" to "Studio Mac", " Studio Mac " to "Studio Mac", "Studio\u200B Mac\u202E" to "Studio Mac", "Studio Mac\uDB40\uDC61" to "Studio Mac",
            "Bu\u0308ro" to "B\u00FCro", "PC 2 1" to "PC 2.1", "Office Inc " to "Office Inc.",
        )) assertEquals("$picked, $saved", "", pickedNote(picked, saved))
    }

    @Test fun `another name is told, with the one it is saved under`() {
        assertEquals("You picked \u2068Office PC\u2069. It will be saved as \u2068Studio Mac\u2069.", pickedNote("Office PC", "Studio Mac"))
        assertEquals("Dots stay where they are shown", "You picked \u2068PC 2 1\u2069. It will be saved as \u2068PC 2.2\u2069.", pickedNote("PC 2 1", "PC 2.2"))
        for ((picked, saved) in listOf("studio mac" to "Studio Mac", "StudioMac" to "Studio Mac")) assertTrue(pickedNote(picked, saved).isNotEmpty())
        assertEquals("Does \u2068Studio Mac\u2069 show this code?", codeTitle("Studio Mac"))
    }

    @Test fun `a name is cut between two characters, never inside one`() {
        assertEquals("\uD83D\uDDA5".repeat(48), cleanName("\uD83D\uDDA5".repeat(60)))
        assertEquals("", cleanName("\u200B \u0007"))
    }

    @Test fun `the words on the card never get less than two lines`() {
        assertEquals("They fit", 100, wordsHeight(all = 100, free = 120, least = 50))
        assertEquals("They scroll", 120, wordsHeight(all = 300, free = 120, least = 50))
        for (free in listOf(49, 0, -12)) assertEquals("The card scrolls", 300, wordsHeight(all = 300, free = free, least = 50))
    }
}
