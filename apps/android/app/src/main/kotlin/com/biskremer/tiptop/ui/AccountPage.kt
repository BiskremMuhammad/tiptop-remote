package com.biskremer.tiptop.ui

import android.graphics.ImageDecoder
import android.text.format.DateUtils
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts.PickVisualMedia
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Popup
import androidx.compose.ui.window.PopupProperties
import com.biskremer.tiptop.ProfilePhoto
import com.biskremer.tiptop.RealWallpapers
import com.biskremer.tiptop.ViewerService
import com.biskremer.tiptop.account.Account
import com.biskremer.tiptop.engine.HostSystem
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** You, your devices, and leaving. `scope` outlives the page, because the work goes on after it closes. */
@Composable
internal fun AccountPage(account: Account, signIns: WaysToSignIn, viewer: ViewerService, art: DeviceArt, wallpapers: RealWallpapers, scope: CoroutineScope, signingIn: Boolean, signIn: () -> Unit, ask: (AccountQuestion) -> Unit) = Column(Modifier.fillMaxWidth(), Arrangement.spacedBy(22.dp), Alignment.CenterHorizontally) {
    if (account.phase != Account.Phase.Active) return@Column Panel {
        Column(Modifier.fillMaxWidth().padding(vertical = 30.dp), Arrangement.spacedBy(6.dp), Alignment.CenterHorizontally) {
            Avatar(null, null, 72.dp)
            Text("Not signed in", Modifier.padding(top = 8.dp), size = Theme.title * 0.7f, weight = FontWeight.SemiBold)
            // The card in front says what went wrong.
            Text(account.problem.takeUnless { signingIn } ?: "Sign in on each of your devices.\nThey find each other by themselves.", Modifier.padding(bottom = 12.dp), color = Theme.colors.soft, align = TextAlign.Center)
            MainButton("Sign in", action = signIn)
        }
    }
    PersonHeader(account, scope)
    Problem(account.problem ?: signIns.problem ?: if (account.isConnected) null else offline(account.lastChecked))
    Panel("Your devices") {
        account.devices.forEachIndexed { index, device ->
            key(device.id) {
                if (index > 0) Line()
                DeviceRow(device, if (device.canBeOpened) viewer.look(device) else null, wallpapers.on(device.id, HostSystem.entries.find { it.name.lowercase() == device.platform }), art, { name -> scope.launch { account.rename(device.id, name) } }) { ask(AccountQuestion.Remove(device)) }
            }
        }
    }
    WaysPanel(account, signIns, ask)
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        QuietButton("Sign out") { ask(if (account.isOnlyDevice) AccountQuestion.Delete else AccountQuestion.SignOut) }
        QuietButton("Delete account…") { ask(AccountQuestion.Delete) }
    }
}

@Composable
fun RecoveryRow(account: Account) {
    val scope = rememberCoroutineScope()
    var busy by remember { mutableStateOf(false) }
    val isMissing = account.needsNewRecoveryCode
    SettingRow("Recovery code", if (isMissing) "You haven’t saved one yet" else "For when you lose all your devices") {
        LinkButton(if (isMissing) "Get one" else "New code") { if (!busy) { busy = true; scope.launch { account.newRecoveryCode(); busy = false } } }
    }
}

// MARK: You

/** The picture, or the first letters of the name. */
@Composable
private fun Avatar(photo: ByteArray?, name: String?, size: Dp) {
    val picture = produceState<ImageBitmap?>(null, photo.contentHashCode()) { value = photo?.let { withContext(Dispatchers.Default) { ProfilePhoto.read(it) } }?.asImageBitmap() }.value
    Box(Modifier.size(size).clip(CircleShape).background(Theme.colors.fill).border(1.dp, Theme.colors.line, CircleShape), Alignment.Center) {
        val letters = lettersOf(name)
        if (picture != null) Image(picture, null, Modifier.fillMaxSize())
        else if (letters != null) Text(letters, size = Theme.body * (size.value * 0.36f / Theme.body.value), weight = FontWeight.Medium, color = Theme.colors.accent, lines = 1)
        else Icon(Icon.Person, size * 0.46f, Theme.colors.soft)
    }
}

/** Of the first word and the last. */
internal fun lettersOf(name: String?): String? {
    val words = name.orEmpty().split(' ').filter(String::isNotEmpty)
    return listOfNotNull(words.firstOrNull(), words.drop(1).lastOrNull()).joinToString("") { String(Character.toChars(it.codePointAt(0))).uppercase() }.ifEmpty { null }
}

@Composable
private fun PersonHeader(account: Account, scope: CoroutineScope) = Column(horizontalAlignment = Alignment.CenterHorizontally) {
    val context = LocalContext.current
    var choosing by remember { mutableStateOf(false) }
    var isUnreadable by remember { mutableStateOf(false) }
    val picker = rememberLauncherForActivityResult(PickVisualMedia()) { picked ->
        if (picked != null) scope.launch {
            val photo = withContext(Dispatchers.IO) { ProfilePhoto.make(ImageDecoder.createSource(context.contentResolver, picked)) }
            isUnreadable = photo == null
            if (photo != null) account.setPhoto(photo)
        }
    }
    val pick = { isUnreadable = false; picker.launch(PickVisualMediaRequest(PickVisualMedia.ImageOnly)) }
    val remove: () -> Unit = { scope.launch { account.setPhoto(null) } }
    Box {
        Box(Modifier.tap(CircleShape, label = "Your photo") { if (account.photo == null) pick() else choosing = true }) {
            Avatar(account.photo, account.name, 88.dp)
            Box(Modifier.align(Alignment.BottomEnd).size(30.dp).background(Theme.colors.base, CircleShape).padding(2.dp).background(Theme.colors.button, CircleShape), Alignment.Center) { Icon(Icon.Camera, 14.dp, Theme.colors.buttonText) }
        }
        if (choosing) Menu(listOf("Choose a photo…" to pick, "Remove photo" to remove), Alignment.TopCenter) { choosing = false }
    }
    Box(Modifier.padding(top = 10.dp)) { EditableName(account.name.orEmpty(), "Change your name", Theme.title * 0.84f, "Add your name") { name -> scope.launch { account.rename(name) } } }
    account.person?.let { Text(it, size = Theme.small, color = Theme.colors.soft, align = TextAlign.Center) }
    if (isUnreadable) Box(Modifier.padding(top = 8.dp)) { Problem("Tiptop can’t read that picture.") }
}

// MARK: A device

@Composable
private fun DeviceRow(device: Account.Device, look: DeviceLook?, lit: Lit?, art: DeviceArt, rename: (String) -> Unit, remove: () -> Unit) = Row(
    Modifier.fillMaxWidth().heightIn(min = 72.dp).padding(vertical = 8.dp), Arrangement.spacedBy(14.dp), Alignment.CenterVertically,
) {
    var editing by remember { mutableStateOf(false) }
    var choosing by remember { mutableStateOf(false) }
    val picture = produceState<ImageBitmap?>(null, look, lit) { value = look?.let { art.thumbnail(it, lit) } }.value
    Box(Modifier.size(56.dp, 45.dp), Alignment.Center) { if (picture != null) Image(picture, null, Modifier.fillMaxSize()) else if (look == null) Icon(Icon.Phone, 28.dp, Theme.colors.soft) }
    // 12 from the lines, as in SettingRow.
    Column(Modifier.weight(1f).padding(vertical = 4.dp)) {
        EditableName(device.name, "Rename ${device.name}", Theme.body, editing = editing, edit = { editing = it }, save = rename)
        Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
            if (device.isOnline && !device.isThis) Box(Modifier.size(7.dp).background(Theme.colors.online, CircleShape))
            Text(status(device), size = Theme.small, color = Theme.colors.soft)
        }
    }
    Box {
        Box(Modifier.size(48.dp).tap(CircleShape, label = "More for ${device.name}") { choosing = true }, Alignment.Center) { Icon(Icon.More, 20.dp, Theme.colors.soft) }
        val actions = listOf("Rename" to { editing = true })
        if (choosing) Menu(if (device.isThis) actions else actions + ("Remove…" to remove), Alignment.TopEnd) { choosing = false }
    }
}

/** A few things to do, right where you tapped. */
@Composable
internal fun Menu(actions: List<Pair<String, () -> Unit>>, alignment: Alignment, close: () -> Unit) {
    val shape = RoundedCornerShape(16.dp)
    // It is a window of its own, and would stay in front of a page that asks something.
    if (!LocalReachable.current) LaunchedEffect(Unit) { close() }
    // The room around it is for its shadow, which a popup would cut off.
    val below = with(LocalDensity.current) { 12.dp.roundToPx() }
    Popup(alignment, IntOffset(if (alignment == Alignment.TopEnd) with(LocalDensity.current) { 24.dp.roundToPx() } else 0, below), close, PopupProperties(focusable = true)) {
        Column(Modifier.padding(start = 32.dp, end = 32.dp, top = 32.dp, bottom = 48.dp).width(IntrinsicSize.Max).widthIn(min = 168.dp).lifted(shape).background(Theme.colors.raised, shape).border(1.dp, Theme.colors.line, shape).padding(vertical = 6.dp)) {
            for ((name, action) in actions) Box(Modifier.fillMaxWidth().heightIn(min = 48.dp).tap { close(); action() }.padding(horizontal = 18.dp), Alignment.CenterStart) {
                Text(name, color = if (name.startsWith("Remove")) Theme.colors.accent else Theme.colors.text, lines = 1)
            }
        }
    }
}

/** A server that goes quiet could be hiding that a device was removed, so this says since when. */
private fun offline(checked: Long?) = if (checked == null) "Offline. Your devices still work on this network." else "Offline. Your devices were last checked ${ago(checked)}."

private fun ago(time: Long) = if (System.currentTimeMillis() - time < DateUtils.MINUTE_IN_MILLIS) "just now" else DateUtils.getRelativeTimeSpanString(time, System.currentTimeMillis(), DateUtils.MINUTE_IN_MILLIS).toString().replaceFirstChar(Char::lowercase)

@Composable
private fun status(device: Account.Device): String = when {
    device.isThis -> "This $thisDevice"
    device.isOnline -> "Online"
    else -> device.lastSeen?.let { "Seen " + ago(it) } ?: "Signed out"
}
