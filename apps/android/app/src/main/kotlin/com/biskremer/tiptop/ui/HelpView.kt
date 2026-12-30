package com.biskremer.tiptop.ui

import androidx.activity.compose.LocalActivity
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.requiredSize
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import com.biskremer.tiptop.BuildConfig
import com.biskremer.tiptop.R
import com.biskremer.tiptop.TiptopLink
import com.biskremer.tiptop.Updates
import com.biskremer.tiptop.account.SignIn

/** Which version this is, and where to turn. `updates`: null for a copy that no store brings a newer one for. */
@Composable
internal fun HelpView(updates: Updates?, licences: () -> Unit, done: () -> Unit) = Backdrop(Modifier.fillMaxSize()) {
    val activity = LocalActivity.current
    var hasNoBrowser by remember { mutableStateOf(false) }
    fun open(page: String, mayBeApp: Boolean = false) { hasNoBrowser = activity != null && !SignIn.showsPage(activity, page, mayBeApp) }
    ScrollingPage(done, 8.dp) {
        Column(Modifier.widthIn(max = 592.dp).fillMaxWidth().padding(horizontal = 16.dp), Arrangement.spacedBy(24.dp), Alignment.CenterHorizontally) {
            Column(horizontalAlignment = Alignment.CenterHorizontally) {
                AppIcon()
                Text("Tiptop Remote", Modifier.padding(top = 16.dp).semantics { heading() }, size = Theme.heading, weight = FontWeight.SemiBold, align = TextAlign.Center)
                Text("Your desktops at your fingertips", Modifier.padding(top = 4.dp), size = Theme.small, color = Theme.colors.soft, align = TextAlign.Center)
            }
            Panel { if (updates == null) HelpRow("Version ${BuildConfig.VERSION_NAME}") else VersionRow(updates) }
            Panel {
                HelpLink("Contact support", "WhatsApp", "Opens WhatsApp") { open(TiptopLink.SUPPORT, mayBeApp = true) }
                Line()
                HelpLink("Privacy", leads = "Opens in your browser") { open(TiptopLink.PRIVACY) }
                Line()
                HelpLink("Licences", action = licences)
                Line()
                HelpLink("Developer", "biskremer", "Opens in your browser", "Developer, biskremer") { open(TiptopLink.DEVELOPER) }
            }
            if (hasNoBrowser) Text("This $thisDevice has no browser.", Modifier.semantics { liveRegion = LiveRegionMode.Polite }, size = Theme.small, color = Theme.colors.accent, align = TextAlign.Center)
        }
    }
}

/** As on the home screen: its picture is 108 wide, and the 72 in the middle show. */
@Composable
private fun AppIcon() = Box(Modifier.size(72.dp).clip(RoundedCornerShape(16.dp)).background(Brush.verticalGradient(listOf(Color.White, Color(0xFFF6EADD)))), Alignment.Center) {
    Image(painterResource(R.drawable.icon_front), null, Modifier.requiredSize(108.dp))
}

@Composable
private fun HelpRow(title: String, modifier: Modifier = Modifier, end: @Composable () -> Unit = {}) = Row(
    modifier.fillMaxWidth().heightIn(min = 56.dp).padding(vertical = 12.dp), Arrangement.spacedBy(16.dp), Alignment.CenterVertically,
) {
    Text(title, Modifier.weight(1f), weight = FontWeight.Medium)
    end()
}

/** The newest one that is known, or how the look for it went. */
@Composable
private fun VersionRow(updates: Updates) = BoxWithConstraints {
    // With large letters the button takes two lines, before the version has to break in the middle of a word.
    val half = Modifier.widthIn(max = maxWidth / 2)
    val newer = updates.newer
    val note = when (updates.note) {
        Updates.Note.NoInternet -> "No internet"
        Updates.Note.Failed -> "The update didn’t work"
        Updates.Note.Checking if newer == null -> "Checking…"
        Updates.Note.UpToDate if newer == null -> "Up to date"
        else -> newer?.let { "$it is here" }
    }
    val isProblem = updates.note == Updates.Note.NoInternet || updates.note == Updates.Note.Failed
    SettingRow("Version ${BuildConfig.VERSION_NAME}", note.orEmpty(), if (isProblem) Theme.colors.accent else Theme.colors.soft, isSaid = true) {
        when {
            isProblem -> LinkButton("Try again", half, action = updates::tryAgain)
            newer != null -> LinkButton("Update", half, action = updates::open)
            updates.note == Updates.Note.Checking -> Busy()
            else -> LinkButton("Check for updates", half, action = updates::check)
        }
    }
}

@Composable
private fun EndWords(words: String) = Text(words, size = Theme.small, color = Theme.colors.soft)

/** All of the row can be pressed. `leads`: out of the app, in the words for a screen reader, and with an arrow. Null: to a page in it, with a chevron. `named`: the row in those words. */
@Composable
private fun HelpLink(title: String, end: String = "", leads: String? = null, named: String = title, action: () -> Unit) {
    val taps = remember { MutableInteractionSource() }
    val pressed by taps.collectIsPressedAsState()
    val turned = if (LocalLayoutDirection.current == LayoutDirection.Rtl) -1f else 1f
    HelpRow(title, Modifier.alpha(if (pressed) 0.6f else 1f).tap(label = leads?.let { "$named. $it" }, source = taps, action = action)) {
        if (end.isNotEmpty()) EndWords(end)
        Box(Modifier.scale(turned, 1f)) { Icon(if (leads != null) Icon.Out else Icon.Chevron, 16.dp, Theme.colors.soft) }
    }
}

// MARK: The way in

@Composable
internal fun HelpButton(hasUpdate: Boolean, action: () -> Unit) = Box(Modifier.size(48.dp).tap(CircleShape, label = if (hasUpdate) "Help, update waiting" else "Help", action = action), Alignment.Center) {
    Icon(Icon.Help, 20.dp, Theme.colors.soft)
    AnimatedVisibility(hasUpdate, Modifier.align(Alignment.TopEnd).padding(8.dp), enter = fadeIn(tween(250)), exit = fadeOut(tween(250))) { Dot(Modifier) }
}

/** Whether light or dark still has room in the top row. It leaves first, because Settings has it too. All in the same measure. */
internal fun fitsTheme(room: Float, words: List<Float>, icons: Int, icon: Float) = words.sum() + (icons + 1) * icon <= room

/** The same for this row: `words` stand on buttons, beside so many `icons` without that one. `room` in dp. */
@Composable
internal fun themeFits(room: Float, words: List<String>, icons: Int): Boolean {
    val measurer = rememberTextMeasurer()
    val density = LocalDensity.current
    return remember(room, words, icons, density) {
        with(density) { fitsTheme(room, words.map { maxOf(48f, measurer.measure(it, letters(Theme.small, FontWeight.Normal), maxLines = 1).size.width.toDp().value + 24) }, icons, 48f) }
    }
}
