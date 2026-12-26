package com.biskremer.tiptop.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.composed
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.dp

/** A tap next to a name that is being typed ends the typing. */
fun Modifier.endsTyping() = composed {
    val focus = LocalFocusManager.current
    pointerInput(focus) { detectTapGestures { focus.clearFocus() } }
}

/** A name that turns into a text field when you tap it. `label` says what a tap does. `editing` is for a button elsewhere that starts it too. `isInList`: on the home screen, where names are stronger. */
@Composable
fun EditableName(name: String, label: String, size: TextUnit, placeholder: String = "Name", editing: Boolean? = null, edit: (Boolean) -> Unit = {}, isInList: Boolean = false, save: (String) -> Unit) {
    var own by remember { mutableStateOf(false) }
    val isBig = size > Theme.body
    val change = { on: Boolean -> own = on; edit(on) }
    if (editing ?: own) return Field(name, size, isBig, isInList, placeholder, { change(false) }, save)
    Row(
        Modifier.semantics { onClick(label, null) }.heightIn(min = if (isBig) 48.dp else 28.dp).tap { change(true) }.padding(start = if (isBig) 26.dp else 0.dp),
        Arrangement.spacedBy(if (isBig) 8.dp else 6.dp), Alignment.CenterVertically,
    ) {
        Text(
            name.ifEmpty { placeholder }, Modifier.weight(1f, fill = false), size, if (isBig) FontWeight.SemiBold else FontWeight.Medium,
            if (name.isEmpty()) Theme.colors.soft else Theme.colors.text, lines = 1, shrinks = isBig,
        )
        Icon(Icon.Pencil, if (isBig) 18.dp else 13.dp, Theme.colors.soft)
    }
}

@Composable
private fun Field(name: String, size: TextUnit, isBig: Boolean, isInList: Boolean, placeholder: String, close: () -> Unit, save: (String) -> Unit) {
    var typed by remember { mutableStateOf(TextFieldValue(name, TextRange(name.length))) }
    val focus = remember { FocusRequester() }
    var hadFocus by remember { mutableStateOf(false) }
    /** Not state: the same moment may end it in two ways. */
    val over = remember { booleanArrayOf(false) }
    val weight = if (isBig || isInList) FontWeight.SemiBold else FontWeight.Medium
    val align = if (isBig) TextAlign.Center else beginning
    fun finish() {
        if (over[0]) return
        over[0] = true
        if (typed.text.trim() != name) save(typed.text)
        close()
    }
    val last by rememberUpdatedState(::finish)
    // The first Back only puts the keyboard away. This is the next one, and it keeps the name too.
    BackHandler { finish() }
    val shape = RoundedCornerShape(if (isBig) 12.dp else 8.dp)
    BasicTextField(
        typed, { typed = if (it.text.length <= 100) it else typed },
        Modifier.widthIn(max = if (isBig) 360.dp else if (isInList) 420.dp else 240.dp).fillMaxWidth().focusRequester(focus).semantics { contentDescription = placeholder }
            // Tapping somewhere else keeps what was typed.
            .onFocusChanged { if (it.isFocused) hadFocus = true else if (hadFocus) finish() }
            // With the keyboard on a small phone the big one lies on the computer.
            .background(if (isBig) Theme.colors.base else Color.Transparent, shape).background(Theme.colors.fill, shape).padding(horizontal = 10.dp, vertical = if (isBig) 5.dp else 4.dp),
        textStyle = TextStyle(Theme.colors.text, size, weight, textAlign = align, textDirection = ownDirection), cursorBrush = SolidColor(Theme.colors.accent), singleLine = true,
        keyboardOptions = KeyboardOptions(KeyboardCapitalization.Words, autoCorrectEnabled = false, imeAction = ImeAction.Done), keyboardActions = KeyboardActions { finish() },
        decorationBox = { field ->
            Box(contentAlignment = if (isBig) Alignment.Center else Alignment.CenterStart) {
                if (typed.text.isEmpty()) Text(placeholder, size = size, color = Theme.colors.soft.copy(alpha = 0.55f), align = align, lines = 1)
                field()
            }
        },
    )
    LaunchedEffect(Unit) { focus.requestFocus() }
    // So does going to another page.
    DisposableEffect(Unit) { onDispose { last() } }
}
