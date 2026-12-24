package com.tiptopremote.android.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.hideFromAccessibility
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.tiptopremote.android.AppModel
import com.tiptopremote.android.BuildConfig
import kotlinx.coroutines.launch

@Composable
fun SettingsView(model: AppModel, signIn: () -> Unit, typesPin: (Boolean) -> Unit, done: () -> Unit) = Backdrop(Modifier.fillMaxSize()) {
    val settings = model.settings
    var asking by remember { mutableStateOf<AccountQuestion?>(null) }
    Column(Modifier.fillMaxSize().then(if (asking != null) Modifier.semantics { hideFromAccessibility() } else Modifier).verticalScroll(rememberScrollState()).safeDrawingPadding(), horizontalAlignment = Alignment.CenterHorizontally) {
        Column(Modifier.widthIn(max = 568.dp).fillMaxWidth().padding(start = 24.dp, end = 24.dp, top = 56.dp, bottom = 32.dp), horizontalAlignment = Alignment.CenterHorizontally) {
            Text("Settings", Modifier.padding(bottom = 18.dp), size = Theme.title, weight = FontWeight.SemiBold)
            model.account?.let { AccountRows(it, signIn) { question -> asking = question }; Line() }
            PinRow(model, typesPin)
            Line()
            SettingRow("Share the clipboard", "Copy on one, paste on the other") { Switch("Share the clipboard", settings.sharesClipboard) { settings.sharesClipboard = it } }
            Line()
            SettingRow("Alt works as Command", "For a Windows keyboard on this $thisDevice") { Switch("Alt works as Command", settings.altIsCommand) { settings.altIsCommand = it } }
            Line()
            Wide("Close when I stop using it", "And when I leave the app") { Choice(listOf(5 to "5 min", 15 to "15 min", 60 to "1 hour", 0 to "Never"), settings.idleMinutes) { settings.idleMinutes = it } }
            Line()
            Wide("Appearance") { Choice(listOf("auto" to "Auto", "light" to "Light", "dark" to "Dark"), settings.appearance) { settings.appearance = it } }
            Text("Tiptop Remote ${BuildConfig.VERSION_NAME}", Modifier.padding(top = 26.dp), size = Theme.small * 0.93f, color = Theme.colors.soft)
        }
    }
    Box(Modifier.align(Alignment.TopEnd).safeDrawingPadding().padding(end = 6.dp)) { QuietButton("Done", action = done) }
    val account = model.account
    val question = asking
    if (account != null && question != null) AccountConfirmation(account, question, model.scope) { asking = null }
}

/** The choice stands beside its name where there is room, else below. */
@Composable
private fun Wide(title: String, note: String = "", control: @Composable () -> Unit) = BoxWithConstraints(Modifier.fillMaxWidth()) {
    if (maxWidth > 500.dp) SettingRow(title, note, control = control)
    else Column { SettingRow(title, note); Box(Modifier.padding(bottom = 16.dp)) { control() } }
}

// MARK: PIN

private sealed interface Step { data object Idle : Step; data object New : Step; class Again(val first: String) : Step; data object Saving : Step }

@Composable
private fun PinRow(model: AppModel, typesPin: (Boolean) -> Unit) = Column {
    val scope = rememberCoroutineScope()
    var step by remember { mutableStateOf<Step>(Step.Idle) }
    var note by remember { mutableStateOf("") }
    val isSet = model.viewer.hasPin
    fun go(next: Step) { step = next; typesPin(next is Step.New || next is Step.Again) }

    val usual = if (isSet) "One PIN for all your devices, if your fingerprint or face can’t be used" else "Not set. Use it when your fingerprint or face can’t be used"
    SettingRow("Your PIN", note.ifEmpty { usual }) {
        when (step) {
            // Someone holding an unlocked phone must not be able to give themselves a PIN.
            Step.Idle -> LinkButton(if (isSet) "Change" else "Set") { note = ""; scope.launch { if (model.ownerIsHere(if (isSet) "Change your PIN" else "Set your PIN")) go(Step.New) } }
            Step.Saving -> Busy(Modifier.padding(end = 12.dp))
            else -> LinkButton("Cancel") { note = ""; go(Step.Idle) }
        }
    }
    when (val now = step) {
        Step.New -> Field("New PIN, 6 numbers") { go(Step.Again(it)) }
        is Step.Again -> Field("Type it again") { second ->
            if (second != now.first) { note = "Those didn’t match. Try again."; go(Step.New) }
            else {
                go(Step.Saving)
                scope.launch {
                    note = try { model.viewer.setPin(second); "Saved. Each computer gets it the next time you open it with your fingerprint or face." } catch (error: Exception) { error.message ?: "The PIN couldn’t be saved." }
                    go(Step.Idle)
                }
            }
        }
        else -> {}
    }
}

@Composable
private fun Field(title: String, next: (String) -> Unit) = key(title) {
    Column(Modifier.fillMaxWidth().padding(bottom = 20.dp), Arrangement.spacedBy(8.dp), Alignment.CenterHorizontally) {
        Text(title, size = Theme.small, color = Theme.colors.soft)
        PinField(title, next)
    }
}
