package com.biskremer.tiptop.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.biskremer.tiptop.AppModel
import com.biskremer.tiptop.NewPin
import com.biskremer.tiptop.account.Account
import com.biskremer.tiptop.screen.OwnKey

@Composable
fun SettingsView(model: AppModel, signingIn: Boolean, signIn: () -> Unit, typesPin: (Boolean) -> Unit, lastReport: () -> Unit, done: () -> Unit) = Backdrop(Modifier.fillMaxSize()) {
    val settings = model.settings
    var asking by remember { mutableStateOf<AccountQuestion?>(null) }
    val signIns = remember(model.account) { model.account?.let(::WaysToSignIn) }
    val focus = LocalFocusManager.current
    LaunchedEffect(asking) { if (asking != null) focus.clearFocus() }
    CompositionLocalProvider(LocalReachable provides (LocalReachable.current && asking == null)) {
        Box(Modifier.fillMaxSize().behind(asking != null)) {
            ScrollingPage(done, 4.dp, Modifier.endsTyping().imePadding()) {
                Column(Modifier.widthIn(max = 592.dp).fillMaxWidth().padding(horizontal = 16.dp), Arrangement.spacedBy(24.dp), Alignment.CenterHorizontally) {
                    Text("Settings", size = Theme.title, weight = FontWeight.SemiBold)
                    model.account?.let { AccountPage(it, signIns!!, model.viewer, model.art, model.wallpapers, model.scope, signingIn, signIn) { question -> asking = question } }
                    Panel("Security") {
                        PinRow(model, typesPin)
                        model.account?.let { if (it.phase == Account.Phase.Active) { Line(); RecoveryRow(it) } }
                        model.notices?.let { if (it.isOffered) { Line(); NoticesRow(it) } }
                        Line()
                        Wide("Close when I stop using it", "Also when you leave the app") { Choice(listOf(5 to "5 min", 15 to "15 min", 60 to "1 hour", 0 to "Never"), settings.idleMinutes) { settings.idleMinutes = it } }
                    }
                    model.report?.let { Panel("Make Tiptop better") { ReportRows(it, lastReport) } }
                    Panel("Experience") {
                        ThemePicker(settings)
                        Line()
                        val wallpapers = model.wallpapers
                        if (wallpapers.hasSwitches) {
                            SettingRow("Real wallpapers", "Of each computer") { Switch("Real wallpapers", wallpapers.isOn) { wallpapers.set(it) } }
                            Line()
                        }
                        SettingRow("Share the clipboard", "Copy on one, paste on the other") { Switch("Share the clipboard", settings.sharesClipboard) { settings.sharesClipboard = it } }
                        Line()
                        SettingRow("Alt works as Command", "For a Windows keyboard on this $thisDevice") { Switch("Alt works as Command", settings.altIsCommand) { settings.altIsCommand = it } }
                        Line()
                        Wide("Shortcuts", "Hold this key to see them") {
                            val now = when (OwnKey.now(settings.ownKey)) { OwnKey.RIGHT_ALT -> "alt"; OwnKey.RIGHT_CONTROL -> "ctrl"; else -> "off" }
                            Choice(listOf("alt" to "Right Alt", "ctrl" to "Right Ctrl", "off" to "Off"), now) { settings.ownKey = it }
                        }
                        Line()
                        SettingRow("Small controls", "One icon instead of the bar") { Switch("Small controls", settings.smallControls) { settings.smallControls = it } }
                    }
                }
            }
        }
    }
    val account = model.account
    val question = asking
    if (account != null && signIns != null && question != null) AccountConfirmation(account, signIns, question, model.scope) { asking = null }
}

/** A page with "Done" in the top row, or another `way` out. What is on it scrolls below that row, never under it, and fades out there. `scrolled`: how far it has. */
@Composable
internal fun DonePage(done: () -> Unit, scrolled: () -> Float, way: String = "Done", content: @Composable () -> Unit) = Column(Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Top))) {
    Box(Modifier.align(Alignment.End).windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal)).padding(end = 6.dp)) { QuietButton(way, action = done) }
    // As high as a line, so that the last one is always half gone, also with large text.
    val fade = with(LocalDensity.current) { HomeList.FADE.sp.toPx() }
    Box(Modifier.weight(1f).fadesAtTop(fade, scrolled)) { ClearOfFades(fade, content = content) }
}

/** The same for a page that is made at once. `above`: from the top row to what is on it. */
@Composable
internal fun ScrollingPage(done: () -> Unit, above: Dp, modifier: Modifier = Modifier, way: String = "Done", content: @Composable () -> Unit) {
    val scroll = rememberScrollState()
    DonePage(done, { scroll.value.toFloat() }, way) {
        Column(modifier.fillMaxSize().verticalScroll(scroll).safeDrawingPadding().padding(top = above, bottom = 48.dp), horizontalAlignment = Alignment.CenterHorizontally) { content() }
    }
}

/** The choice stands beside its name where there is room, else below. */
@Composable
private fun Wide(title: String, note: String = "", control: @Composable () -> Unit) = BoxWithConstraints(Modifier.fillMaxWidth()) {
    // Large letters need more of it.
    if (maxWidth > 500.dp * LocalDensity.current.fontScale.coerceAtLeast(1f)) SettingRow(title, note, control = control)
    else Column { SettingRow(title, note); Box(Modifier.padding(bottom = 16.dp)) { control() } }
}

// MARK: PIN

@Composable
private fun PinRow(model: AppModel, typesPin: (Boolean) -> Unit) = Column {
    val scope = rememberCoroutineScope()
    val new = remember(model) { NewPin(scope, model.viewer::changePin, typesPin) }
    val isSet = model.viewer.hasPin

    val usual = if (isSet) "One PIN for all your devices, if your fingerprint or face can’t be used" else "Not set. Use it when your fingerprint or face can’t be used"
    SettingRow("Your PIN", new.note.ifEmpty { usual }) {
        when (new.step) {
            NewPin.Step.Idle -> LinkButton(if (isSet) "Change" else "Set", action = new::start)
            NewPin.Step.Saving -> Busy(Modifier.padding(end = 12.dp))
            else -> LinkButton("Cancel", action = new::cancel)
        }
    }
    when (new.step) {
        NewPin.Step.First -> Field("New PIN, 6 numbers", new::typed)
        NewPin.Step.Again -> Field("Type it again", new::typed)
        else -> {}
    }
}

@Composable
private fun Field(title: String, next: (String) -> Unit) = key(title) {
    Column(Modifier.fillMaxWidth().padding(bottom = 20.dp), Arrangement.spacedBy(8.dp), Alignment.CenterHorizontally) {
        Text(title, size = Theme.small, color = Theme.colors.soft)
        PinField(title, done = next)
    }
}
