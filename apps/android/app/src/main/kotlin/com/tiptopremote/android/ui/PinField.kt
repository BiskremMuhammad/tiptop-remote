package com.tiptopremote.android.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.focusable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.input.key.utf16CodePoint
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/**
 * Six dots and our own number keys. Deliberately not a text field: the system, password managers and other keyboards have nothing to
 * fill in, save, suggest or read. The digits are never kept: not in saved state, and not after the sixth.
 */
@Composable
fun PinField(label: String, done: (String) -> Unit) {
    var digits by remember { mutableStateOf("") }
    val focus = remember { FocusRequester() }
    fun type(digit: Char) {
        digits += digit
        if (digits.length == 6) { val pin = digits; digits = ""; done(pin) }
    }

    Column(
        // A connected keyboard works too.
        Modifier.focusRequester(focus).onKeyEvent { event ->
            val digit = event.utf16CodePoint.toChar()
            if (event.key == Key.Backspace) { if (event.type == KeyEventType.KeyDown) digits = digits.dropLast(1); true }
            else if (digit in '0'..'9') { if (event.type == KeyEventType.KeyDown) type(digit); true }
            else false
        }.focusable(),
        Arrangement.spacedBy(20.dp), Alignment.CenterHorizontally,
    ) {
        Row(
            Modifier.padding(vertical = 4.dp).clearAndSetSemantics { contentDescription = label; stateDescription = "${digits.length} of 6 numbers typed"; liveRegion = LiveRegionMode.Polite },
            Arrangement.spacedBy(16.dp),
        ) { repeat(6) { Box(Modifier.size(12.dp).background(if (it < digits.length) Theme.colors.text else Theme.colors.text.copy(alpha = 0.14f), CircleShape)) } }
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            for (row in listOf("123", "456", "789")) Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) { for (digit in row) Number(digit, ::type) }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Box(Modifier.size(88.dp, 54.dp))
                Number('0', ::type)
                Box(Modifier.size(88.dp, 54.dp).alpha(if (digits.isEmpty()) 0f else 1f).tap(CircleShape, digits.isNotEmpty(), "Delete") { digits = digits.dropLast(1) }, Alignment.Center) { Icon(Icon.Delete, 24.dp, Theme.colors.soft) }
            }
        }
    }
    LaunchedEffect(Unit) { focus.requestFocus() }
}

/** Looks the same while it is pressed, so nobody nearby sees which one it was. */
@Composable
private fun Number(digit: Char, type: (Char) -> Unit) =
    Box(Modifier.size(88.dp, 54.dp).tap(CircleShape) { type(digit) }.background(Theme.colors.fill, CircleShape), Alignment.Center) { Text(digit.toString(), size = 25.sp, color = Theme.colors.text) }
