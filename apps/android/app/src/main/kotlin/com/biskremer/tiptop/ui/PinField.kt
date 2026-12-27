package com.biskremer.tiptop.ui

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
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.input.key.utf16CodePoint
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/**
 * `air`: from the dots to the keys, `gap`: between two keys, `key`: how high one is.
 *
 * Six dots and our own number keys. Deliberately not a text field: the system, password managers and other keyboards have nothing to
 * fill in, save, suggest or read. The digits are never kept: not in saved state, and not after the sixth.
 *
 * From left to right everywhere, also on an Arabic phone, as the system's own number keys.
 */
@Composable
fun PinField(label: String, air: Dp = 20.dp, gap: Dp = 8.dp, key: Dp = 54.dp, done: (String) -> Unit) =
    CompositionLocalProvider(LocalLayoutDirection provides LayoutDirection.Ltr) { DotsAndKeys(label, air, gap, key, done) }

@Composable
private fun DotsAndKeys(label: String, air: Dp, gap: Dp, key: Dp, done: (String) -> Unit) {
    var digits by remember { mutableStateOf("") }
    val focus = remember { FocusRequester() }
    val isReachable = LocalReachable.current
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
        }.focusProperties { canFocus = isReachable }.focusable(),
        Arrangement.spacedBy(air), Alignment.CenterHorizontally,
    ) {
        Row(
            Modifier.padding(vertical = 4.dp).clearAndSetSemantics { contentDescription = label; stateDescription = "${digits.length} of 6 numbers typed"; liveRegion = LiveRegionMode.Polite },
            Arrangement.spacedBy(16.dp),
        ) { repeat(6) { Box(Modifier.size(12.dp).background(if (it < digits.length) Theme.colors.text else Theme.colors.text.copy(alpha = 0.14f), CircleShape)) } }
        Column(verticalArrangement = Arrangement.spacedBy(gap)) {
            for (row in listOf("123", "456", "789")) Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) { for (digit in row) Number(digit, key, ::type) }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Box(Modifier.size(88.dp, key))
                Number('0', key, ::type)
                Box(Modifier.size(88.dp, key).alpha(if (digits.isEmpty()) 0f else 1f).tap(CircleShape, digits.isNotEmpty(), "Delete") { digits = digits.dropLast(1) }, Alignment.Center) { Icon(Icon.Delete, 24.dp, Theme.colors.soft) }
            }
        }
    }
    LaunchedEffect(isReachable) { if (isReachable) focus.requestFocus() }
}

/** Looks the same while it is pressed, so nobody nearby sees which one it was. */
@Composable
private fun Number(digit: Char, high: Dp, type: (Char) -> Unit) =
    Box(Modifier.size(88.dp, high).tap(CircleShape) { type(digit) }.background(Theme.colors.fill, CircleShape), Alignment.Center) { Text(digit.toString(), size = 25.sp, color = Theme.colors.text) }
