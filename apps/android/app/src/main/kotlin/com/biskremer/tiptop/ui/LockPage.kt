package com.biskremer.tiptop.ui

import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.biskremer.tiptop.R
import com.biskremer.tiptop.engine.PinQuestion
import com.biskremer.tiptop.security.AppLock
import com.biskremer.tiptop.security.LockKeeper

/** Null for the first try. */
val PinQuestion.wrong get() = if (this !is PinQuestion.Wrong) null else if (left == 1u) "Wrong PIN. 1 try left." else "Wrong PIN. $left tries left."

/** What the lock looks like. When it shows, and what opens it, is decided in [AppLock] and [LockKeeper]. */
@Composable
fun LockPage(look: LockKeeper.Look, unlock: () -> Unit, usePin: () -> Unit, typed: (String) -> Unit, openSettings: () -> Unit) {
    when (val page = look.page) {
        is AppLock.Page.Pin -> Backdrop(Modifier.fillMaxSize()) { PinPage(page.question, unlock, typed) }
        AppLock.Page.Impossible -> CannotStart("Set a screen lock first", "Tiptop opens with this device’s fingerprint, face or PIN. Set one up in the device’s settings.", "Open settings", openSettings)
        else -> Backdrop(Modifier.fillMaxSize()) {
            BoxWithConstraints(Modifier.fillMaxSize()) {
                Mark(144.dp, Modifier.align(Alignment.TopCenter).offset(y = maxHeight * 0.46f - 61.dp))
                if (page == AppLock.Page.Choices) Column(Modifier.fillMaxWidth().offset(y = maxHeight * 0.635f), Arrangement.spacedBy(4.dp), Alignment.CenterHorizontally) {
                    MainButton("Unlock", action = unlock)
                    if (look.canUsePin) LinkButton("Use PIN", action = usePin)
                    else if (look.pinIsUsedUp) Text("Too many tries. Use your fingerprint, face or screen lock.", Modifier.padding(horizontal = 28.dp).padding(top = 10.dp), Theme.small, color = Theme.colors.accent, align = TextAlign.Center)
                }
            }
        }
    }
}

@Composable
private fun PinPage(question: PinQuestion, unlock: () -> Unit, typed: (String) -> Unit) = BoxWithConstraints(Modifier.fillMaxSize().safeDrawingPadding(), Alignment.Center) {
    val isLow = maxHeight < 540.dp
    val hasRoom = maxWidth > 480.dp
    val air = ((maxHeight - 480.dp) / 3).coerceIn(12.dp, 60.dp)
    val keys = @Composable {
        Column(horizontalAlignment = Alignment.CenterHorizontally) {
            Text(question.wrong ?: "Enter your PIN", Modifier.padding(bottom = 16.dp), weight = FontWeight.SemiBold)
            PinField("Your PIN", done = typed)
            LinkButton("Use fingerprint or face", Modifier.padding(top = 4.dp), action = unlock)
        }
    }
    // On a phone that lies on its side the keys need all the height.
    if (isLow) Row(horizontalArrangement = Arrangement.spacedBy(72.dp), verticalAlignment = Alignment.CenterVertically) { if (hasRoom) Mark(108.dp); keys() }
    else Column(verticalArrangement = Arrangement.spacedBy(air), horizontalAlignment = Alignment.CenterHorizontally) { Mark(108.dp); keys() }
}

/** `width` includes the room around the icon for its shadow. The picture is drawn for 144. */
@Composable
private fun Mark(width: Dp, modifier: Modifier = Modifier) =
    Image(painterResource(if (Theme.colors.isDark) R.drawable.lock_dark else R.drawable.lock_light), "Tiptop Remote", modifier.size(width, width * 122 / 144))
