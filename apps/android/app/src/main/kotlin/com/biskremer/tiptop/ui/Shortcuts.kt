package com.biskremer.tiptop.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.sizeIn
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.dismiss
import androidx.compose.ui.semantics.paneTitle
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.biskremer.tiptop.engine.Display
import com.biskremer.tiptop.screen.SmallPictures

/** What the letters do on this device, in the order of the list. */
private val WORDS = listOf('D' to "Next display", 'S' to "Send files", 'G' to "Get files", 'M' to "Touch or mouse", 'C' to "Controls", 'L' to "Leave")

/** Shows as long as Tiptop's own key is held. `displays`: two or more, or none; `shown`: the one on the screen. `can`: only what works now is there. `isLow`: a phone on its side. */
@Composable
fun ShortcutList(displays: List<Display>, shown: UInt?, pictures: SmallPictures<ImageBitmap>, can: (Char) -> Boolean, isLow: Boolean, modifier: Modifier, pick: (Char) -> Unit, choose: (Display) -> Unit, close: () -> Unit) {
    val shape = RoundedCornerShape(26.dp)
    val isWide = isLow && LocalDensity.current.fontScale <= 1.3f
    val lines = WORDS.filter { can(it.first) }
    Column(
        modifier.widthIn(max = if (isWide) 500.dp else 320.dp).fillMaxWidth().lifted(shape).background(Theme.colors.panel, shape).border(1.dp, Theme.colors.line, shape)
            // A press between the lines isn't one outside.
            .pointerInput(Unit) {}.semantics { paneTitle = "Shortcuts"; dismiss { close(); true } }.padding(16.dp).scrolls(rememberScrollState()),
    ) {
        if (displays.isNotEmpty()) DisplayPicker(displays, shown, pictures, Modifier.padding(bottom = 16.dp), high = if (isLow) 64f else 96f, choose = choose)
        if (isWide) Row(horizontalArrangement = Arrangement.spacedBy(20.dp)) { for (part in lines.chunked((lines.size + 1) / 2)) Column(Modifier.weight(1f)) { Lines(part, pick) } }
        else Lines(lines, pick)
    }
}

@Composable
private fun Lines(lines: List<Pair<Char, String>>, pick: (Char) -> Unit) = lines.forEachIndexed { index, (letter, words) ->
    if (index > 0) Line()
    Row(Modifier.fillMaxWidth().heightIn(min = 52.dp).tap(label = "$letter, $words") { pick(letter) }, Arrangement.spacedBy(14.dp), Alignment.CenterVertically) {
        Box(Modifier.clearAndSetSemantics {}.sizeIn(minWidth = 30.dp, minHeight = 30.dp).background(Theme.colors.fill, RoundedCornerShape(10.dp)), Alignment.Center) { Text("$letter", size = Theme.small, weight = FontWeight.SemiBold) }
        Text(words, Modifier.weight(1f).padding(vertical = 4.dp).clearAndSetSemantics {})
    }
}
