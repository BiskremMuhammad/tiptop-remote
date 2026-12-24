package com.biskremer.tiptop.ui

import android.provider.Settings.Global
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.calculateEndPadding
import androidx.compose.foundation.layout.calculateStartPadding
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.util.VelocityTracker
import androidx.compose.ui.layout.layout
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.DpSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.util.lerp
import androidx.compose.ui.zIndex
import com.biskremer.tiptop.Settings
import com.biskremer.tiptop.ViewerService
import com.biskremer.tiptop.account.Account
import com.biskremer.tiptop.engine.PinAnswer
import com.biskremer.tiptop.engine.PinQuestion
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch

/** Everything in dp: the computer above its name, or beside it on a phone that lies on its side. */
private class Plan(val size: DpSize, top: Float, bottom: Float, left: Float, right: Float, below: Float) {
    private val width = size.width.value
    private val height = size.height.value
    private val onSide = height < 500 && width > height
    val panel: Rect
    val box: Size
    val center: Offset
    /** From one computer to the next. */
    val step: Float
    /** Where the live picture will be, so that going into the screen ends exactly there. */
    val picture: Rect

    init {
        val above = top + if (onSide) 10 else 48
        panel = if (onSide) Rect(width * 0.54f, top, width - right - 12, height - bottom) else Rect(0f, height - bottom - below, width, height - bottom)
        val room = if (onSide) Rect(left, above, panel.left, height - bottom) else Rect(0f, above, width, max(above + 60, panel.top))
        // The pictures have air around the computer, so on a phone they may be wider than the screen.
        val share = if (onSide) 1.05f else if (width < 500) 1.16f else if (width > height) 0.62f else 0.86f
        val wide = min(room.width * share, room.height * 1.28f)
        box = Size(wide, wide * 0.8f)
        center = Offset(room.center.x, room.center.y + box.height * 0.04f)
        step = if (onSide) room.width * 0.62f else if (width < 500) width * 0.56f else wide * 0.6f
        val screen = Rect(left, if (onSide) 0f else top + BAR, width - right, height)
        val fit = min(screen.width / 16, screen.height / 10)
        picture = Rect(screen.center.x - 8 * fit, screen.center.y - 5 * fit, screen.center.x + 8 * fit, screen.center.y + 5 * fit)
    }
}

private const val TALLER = 1.12f

/** One computer centre stage, its name and one button. Swipe for the next one. */
@Composable
fun HomeView(viewer: ViewerService, settings: Settings, account: Account?, art: DeviceArt, page: Page, isBlocked: Boolean, askForNetwork: () -> Unit, go: (Page) -> Unit, signIn: () -> Unit, remove: (ViewerService.Device) -> Unit, uncovered: (Boolean) -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val still = remember { Global.getFloat(context.contentResolver, Global.ANIMATOR_DURATION_SCALE, 1f) == 0f }
    val turn = remember { TurnPlayer(art, scope) }
    var chosen by rememberSaveable { mutableStateOf<String?>(null) }
    /** How far the camera has gone into the screen. */
    val inside = remember { Animatable(0f) }

    val devices = viewer.devices
    val index = devices.indexOfFirst { it.id == chosen }.takeIf { it >= 0 } ?: max(0, devices.indexOfFirst { it.isPaired && it.isReachable })
    val device = devices.getOrNull(index)
    val busy = viewer.opening != null || viewer.session != null || inside.value > 0
    val asksPin = viewer.opening != null && viewer.stage is ViewerService.Stage.Pin

    LaunchedEffect(viewer.opening) {
        val look = viewer.devices.find { it.id == viewer.opening }?.look
        if (look != null) { go(Page.Home); turn.face(look, still) } else if (viewer.opening == null && viewer.session == null) turn.goBack()
    }
    LaunchedEffect(viewer.session) {
        val session = viewer.session
        if (session == null) {
            uncovered(false)
            if (inside.value > 0) { inside.animateTo(0f, Theme.dive()); turn.goBack() }
            return@LaunchedEffect
        }
        turn.finished()
        val dive = launch { inside.animateTo(1f, Theme.dive()) }
        snapshotFlow { session.hasPicture }.first { it }
        if (!still) snapshotFlow { inside.value }.first { it > 0.85f }
        uncovered(true)
        dive.join()
    }

    BoxWithConstraints(Modifier.fillMaxSize().endsTyping()) {
        val insets = WindowInsets.safeDrawing.asPaddingValues()
        val direction = LocalLayoutDirection.current
        val below by animateFloatAsState(if (asksPin) 420f else if (page == Page.Look) 352f else 226f, Theme.settle(), label = "below")
        val plan = Plan(
            DpSize(maxWidth, maxHeight), insets.calculateTopPadding().value, insets.calculateBottomPadding().value,
            insets.calculateStartPadding(direction).value, insets.calculateEndPadding(direction).value, below,
        )

        // MARK: Computers on stage
        val row = remember { Animatable(index.toFloat()) }
        LaunchedEffect(index, devices.size) { if (abs(row.targetValue - index) > 1.01f) row.snapTo(index.toFloat()) else row.animateTo(index.toFloat(), Theme.settle()) }
        val alone by animateFloatAsState(if (busy || page != Page.Home) 0f else 1f, Theme.settle(), label = "alone")
        val currentIndex by rememberUpdatedState(index)
        val canSwipe by rememberUpdatedState(!busy && page == Page.Home && devices.isNotEmpty())
        val unit = LocalDensity.current.density

        val screen = art.screen(device?.look ?: DeviceLook.fallback)
        val target = Offset(plan.center.x + (screen.center.x - 0.5f) * plan.box.width, plan.center.y + (screen.center.y - 0.5f) * plan.box.height)
        val zoom = max(plan.picture.width / (screen.width * plan.box.width), plan.picture.height / (screen.height * plan.box.height))

        Box(
            Modifier.fillMaxSize().pointerInput(plan.step) {
                val speed = VelocityTracker()
                var at = 0f
                detectHorizontalDragGestures(
                    onDragStart = { speed.resetTracking(); at = row.value },
                    onDragEnd = {
                        val far = at - speed.calculateVelocity().x / unit / plan.step * 0.12f
                        val next = if (!canSwipe) currentIndex else far.roundToInt().coerceIn(currentIndex - 1, currentIndex + 1).coerceIn(devices.indices)
                        chosen = viewer.devices.getOrNull(next)?.id
                        scope.launch { row.animateTo(next.toFloat(), Theme.settle()) }
                    },
                    onDragCancel = { scope.launch { row.animateTo(currentIndex.toFloat(), Theme.settle()) } },
                ) { change, moved ->
                    if (!canSwipe) return@detectHorizontalDragGestures
                    speed.addPosition(change.uptimeMillis, change.position)
                    val step = moved / unit / plan.step
                    val next = at - step
                    // Nothing further that way: it gives a little and comes back.
                    at = if (next < 0 || next > viewer.devices.lastIndex) at - step * 0.2f else next
                    at = at.coerceIn(currentIndex - 1f, currentIndex + 1f)
                    scope.launch { row.snapTo(at) }
                }
            }.graphicsLayer {
                val far = inside.value
                val scale = lerp(1f, zoom, far)
                transformOrigin = TransformOrigin(target.x / plan.size.width.value, target.y / plan.size.height.value)
                scaleX = scale; scaleY = scale
                translationX = (plan.picture.center.x - target.x) * far * unit
                translationY = (plan.picture.center.y - target.y) * far * unit
            },
        ) {
            // The pictures may be wider than the window, which `size` doesn't allow. And a little taller, because a layer cuts off a shadow that reaches out of it.
            val place = Modifier.layout { picture, _ ->
                val wide = (plan.box.width * unit).roundToInt()
                val high = (plan.box.height * unit).roundToInt()
                val placed = picture.measure(Constraints.fixed(wide, (high * TALLER).roundToInt()))
                layout(0, 0) { placed.place((plan.center.x * unit).roundToInt() - wide / 2, (plan.center.y * unit).roundToInt() - high / 2) }
            }
            devices.forEachIndexed { i, item ->
                if (abs(i - index) > 2) return@forEachIndexed
                val image = stillOf(art, item.look)
                DevicePicture(turn.image(item.look) ?: image, place.zIndex(-abs(i - row.value)).graphicsLayer {
                    val at = i - row.value
                    val near = max(0f, 1 - abs(at))
                    val size = 0.36f + 0.64f * near
                    scaleX = size; scaleY = size
                    transformOrigin = TransformOrigin(0.5f, 0.5f / TALLER)
                    translationX = at * plan.step * unit
                    translationY = plan.box.height * 0.1f * (1 - near) * unit
                    val shown = 0.62f * (2 - abs(at)).coerceIn(0f, 1f) + 0.38f * near
                    alpha = if (i == index) lerp(1f, shown, alone) else shown * alone
                })
            }
            if (devices.isEmpty()) DevicePicture(stillOf(art, DeviceLook.empty), place.alpha(0.45f))
        }

        // MARK: Below it
        val panel = Modifier.offset(plan.panel.left.dp, plan.panel.top.dp).size(plan.panel.width.dp, plan.panel.height.dp).graphicsLayer { alpha = 1 - (inside.value * 4).coerceAtMost(1f) }
        AnimatedContent(
            if (busy) "opening" else if (page == Page.Look && device != null) "look" else "info", panel, contentAlignment = Alignment.Center, label = "panel",
            transitionSpec = {
                if (targetState == "look" || initialState == "look") (fadeIn(tween(250)) + slideInVertically(Theme.settle()) { if (targetState == "look") it / 2 else 0 }) togetherWith (fadeOut(tween(180)) + slideOutVertically(Theme.settle()) { if (initialState == "look") it / 2 else 0 })
                else (fadeIn(tween(350, 80)) + slideInVertically(Theme.settle()) { 24 }) togetherWith fadeOut(tween(200))
            },
        ) { showing ->
            Box(Modifier.fillMaxSize(), Alignment.Center) {
                when (showing) {
                    "opening" -> OpeningPanel(viewer, devices.find { it.id == viewer.opening }?.name.orEmpty())
                    "look" -> if (device != null) LookPicker(device, art, { viewer.setLook(it, device) }) { go(Page.Home) }
                    else -> if (device != null) Info(viewer, account, device, index, step = { by -> devices.getOrNull(index + by)?.let { chosen = it.id } }, signIn, { chosen = device.id; viewer.rename(device, it) }, remove = { remove(device) }) { chosen = device.id; viewer.open(device) }
                    else Empty(viewer, account, isBlocked, askForNetwork, signIn)
                }
            }
        }

        if (!busy) Row(Modifier.align(Alignment.TopEnd).padding(insets).padding(end = 6.dp)) {
            if (page == Page.Home) ThemeSwitch(settings)
            if (device != null) QuietButton(if (page == Page.Look) "Done" else "Change look") { go(if (page == Page.Look) Page.Home else Page.Look) }
            if (page != Page.Look) QuietButton("Settings") { go(Page.Settings) }
        }
    }
}

// MARK: Name and button

@Composable
private fun Info(viewer: ViewerService, account: Account?, device: ViewerService.Device, index: Int, step: (Int) -> Unit, signIn: () -> Unit, rename: (String) -> Unit, remove: () -> Unit, open: () -> Unit) = Column(
    Modifier.padding(horizontal = 28.dp), horizontalAlignment = Alignment.CenterHorizontally,
) {
    viewer.problem?.let { Text(it, Modifier.widthIn(max = 420.dp).padding(bottom = 12.dp), size = Theme.small, color = Theme.colors.accent, align = TextAlign.Center) }
    Column(
        Modifier.semantics { customActions = listOf(CustomAccessibilityAction("Next computer") { step(1); true }, CustomAccessibilityAction("Previous computer") { step(-1); true }) },
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        if (device.isPaired) key(device.id) { EditableName(device.name, "Rename ${device.name}", Theme.title, save = rename) }
        else Text(device.name, size = Theme.title, weight = FontWeight.SemiBold, align = TextAlign.Center, lines = 1, shrinks = true)
        Text(
            when {
                !device.isReachable -> if (account?.phase == Account.Phase.Active) "Offline" else "Not on this network"
                !device.isPaired -> "New"
                device.nearby == null -> "Ready, over the internet"
                else -> "Ready"
            },
            Modifier.padding(top = 2.dp), color = Theme.colors.soft,
        )
    }
    if (!device.isPaired && account != null && account.phase != Account.Phase.Active) {
        // Signing in on both is the easy way. Pairing stays for whoever wants no account.
        MainButton("Sign in", Modifier.padding(top = 20.dp), action = signIn)
        LinkButton("Pair without an account", action = open)
    } else MainButton(if (device.isPaired) "Open" else "Pair", Modifier.padding(top = 20.dp), enabled = device.isReachable, action = open)
    // For one that is gone.
    if (device.isPaired && device.isOwnPair && !device.isReachable) LinkButton("Remove", action = remove)
    Row(Modifier.padding(top = 26.dp).alpha(if (viewer.devices.size > 1) 1f else 0f), Arrangement.spacedBy(8.dp)) {
        viewer.devices.forEachIndexed { i, _ -> Box(Modifier.size(7.dp).background(Theme.colors.text.copy(alpha = if (i == index) 0.55f else 0.16f), CircleShape)) }
    }
}

@Composable
private fun Empty(viewer: ViewerService, account: Account?, isBlocked: Boolean, askForNetwork: () -> Unit, signIn: () -> Unit) = Column(
    Modifier.padding(horizontal = 28.dp), horizontalAlignment = Alignment.CenterHorizontally,
) {
    viewer.problem?.let { Text(it, Modifier.widthIn(max = 420.dp).padding(bottom = 12.dp), size = Theme.small, color = Theme.colors.accent, align = TextAlign.Center) }
    Text("No computers yet", size = Theme.title, weight = FontWeight.SemiBold, align = TextAlign.Center)
    Text(
        when {
            isBlocked -> "Tiptop may not look for computers on this network yet."
            account == null -> "On the computer you want to open, turn on “Let my devices open this Mac” in Settings, then add a device there."
            account.phase == Account.Phase.Active -> "On the computer you want to open, sign in and turn on “Let my devices open this Mac” in Settings."
            else -> "Sign in on each of your devices. They find each other by themselves."
        },
        Modifier.widthIn(max = 420.dp).padding(top = 6.dp, bottom = 20.dp), color = Theme.colors.soft, align = TextAlign.Center,
    )
    if (isBlocked) MainButton("Allow", action = askForNetwork)
    else if (account != null && account.phase != Account.Phase.Active) MainButton("Sign in", action = signIn)
}

// MARK: Fingerprint, face and PIN

@Composable
private fun OpeningPanel(viewer: ViewerService, name: String) = Column(Modifier.padding(horizontal = 24.dp).alpha(if (viewer.session == null) 1f else 0f), horizontalAlignment = Alignment.CenterHorizontally) {
    when (val stage = viewer.stage) {
        is ViewerService.Stage.Pin -> {
            val question = stage.question
            Text(if (question is PinQuestion.Wrong) (if (question.left == 1u) "Wrong PIN. 1 try left." else "Wrong PIN. ${question.left} tries left.") else "Enter your PIN", weight = FontWeight.SemiBold)
            Spacer(Modifier.height(16.dp))
            PinField("Your PIN") { viewer.answerPin(PinAnswer.Pin(it)) }
            Row(Modifier.padding(top = 4.dp), Arrangement.spacedBy(12.dp)) {
                LinkButton("Use fingerprint or face") { viewer.answerPin(PinAnswer.Biometric) }
                LinkButton("Cancel") { viewer.cancel() }
            }
        }
        ViewerService.Stage.Biometric -> if (viewer.codeCheck == null) {
            Icon(Icon.Fingerprint, 52.dp, Theme.colors.soft)
            Text("Unlock to open $name", Modifier.padding(top = 10.dp), weight = FontWeight.SemiBold, align = TextAlign.Center)
            LinkButton("Cancel") { viewer.cancel() }
        }
        else -> if (viewer.codeCheck == null) {
            Busy()
            LinkButton("Cancel", Modifier.padding(top = 6.dp)) { viewer.cancel() }
        }
    }
}
