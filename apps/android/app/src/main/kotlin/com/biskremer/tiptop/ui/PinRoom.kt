package com.biskremer.tiptop.ui

import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.dp

/** What the texts on the page for the PIN need, in dp. `title`, `message` and `buttons` are heights. */
internal class PinWords(val titleSize: TextUnit, val title: Float, val message: Float, val buttons: Float, val isStacked: Boolean)

/**
 * The heights on the page for the PIN, in dp. The line for a wrong PIN keeps its room from the start, so nothing moves when it comes.
 * `free`: from the upper to the lower edge. `computer`: what the computer above it should keep of that, 0 where it stands beside it.
 * With large letters or a long name the computer gets smaller first, then the keys, and only when that isn't enough the computer goes.
 */
internal class PinRoom(title: Float, val message: Float, buttons: Float, private val free: Float, computer: Float) {
    private val full = title + 2 * NEXT + message + 20 + 20 + 4 * 54 + 3 * 8 + 4 + buttons
    /** Beside the words it takes nothing from them. */
    val keepsComputer = computer == 0f || full - MOST <= free - computer
    private val less = ((full - (if (keepsComputer) free - computer else free)) / MOST).coerceIn(0f, 1f)
    val all = full - MOST * less
    /** Otherwise it scrolls. */
    val fits get() = all <= free + 0.5f
    /** From the dots to the keys, between two keys, one key, and from there to the buttons. */
    val air = 20 - 12 * less
    val gap = 8 - 4 * less
    val key = 54 - 16 * less
    val toButtons = 4 - 4 * less

    companion object {
        /** Above and below the line for a wrong PIN. */
        const val NEXT = 3f
        /** How much lower the keys can get: 12 + 3 * 4 + 4 * 16 + 4. */
        const val MOST = 92f
    }
}

/** `width`: what the texts have. `lines`: how many the title should have. A smaller one makes that possible, but where even the normal size needs two, it gets two. */
@Composable
internal fun pinWords(title: String, width: Float, lines: Int = 2): PinWords {
    val measurer = rememberTextMeasurer(0)
    val density = LocalDensity.current
    return remember(title, width, lines, density) { with(density) {
        val room = Constraints(maxWidth = width.dp.roundToPx().coerceAtLeast(1))
        fun measure(text: String, size: TextUnit, weight: FontWeight = FontWeight.Normal, lines: Int = Int.MAX_VALUE, room: Constraints = Constraints()) =
            measurer.measure(text, letters(size, weight, align = TextAlign.Center), maxLines = lines, constraints = room)
        val size = titleSize { measure(title, it, FontWeight.SemiBold, room = room).lineCount <= lines }
        val (other, cancel) = listOf(OTHER_WAY, "Cancel").map { measure(it, Theme.small).size.width.toDp().value + 24 }
        val isStacked = other + 12 + cancel > width
        val high = measure(OTHER_WAY, Theme.small, room = Constraints(maxWidth = (width - 24).dp.roundToPx().coerceAtLeast(1))).size.height.toDp().value
        PinWords(
            size, measure(title, size, FontWeight.SemiBold, 2, room).size.height.toDp().value,
            measure("Wrong PIN. 2 tries left.", Theme.small, lines = 2, room = room).size.height.toDp().value,
            maxOf(48f, high) + if (isStacked) 48 else 0, isStacked,
        )
    } }
}

/** As large as the owner has the letters, or as much smaller as two lines need. Never smaller than it is without larger letters. */
internal fun Density.titleSize(fits: (TextUnit) -> Boolean): TextUnit {
    val normal = Theme.body.value
    var size = Theme.body.toDp().value
    while (size > normal && !fits(size.dp.toSp())) size = maxOf(normal, size - 1)
    return size.dp.toSp()
}

internal const val OTHER_WAY = "Use fingerprint or face"
