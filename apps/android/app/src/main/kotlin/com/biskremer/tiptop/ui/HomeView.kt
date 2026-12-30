package com.biskremer.tiptop.ui

import android.content.ComponentCallbacks2
import android.content.res.Configuration
import android.graphics.Bitmap
import android.provider.Settings.Global
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.calculateEndPadding
import androidx.compose.foundation.layout.calculateStartPadding
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.ime
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.systemBars
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.AbsoluteAlignment
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.MotionDurationScale
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.geometry.lerp
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.changedToUp
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.util.VelocityTracker
import androidx.compose.ui.layout.layout
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.DpSize
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.util.lerp
import androidx.compose.ui.zIndex
import androidx.core.graphics.get
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import com.biskremer.tiptop.RealWallpapers
import com.biskremer.tiptop.Settings
import com.biskremer.tiptop.TiptopLink
import com.biskremer.tiptop.ViewerService
import com.biskremer.tiptop.account.Account
import com.biskremer.tiptop.biometricTitle
import com.biskremer.tiptop.engine.PinAnswer
import com.biskremer.tiptop.engine.PinQuestion
import com.biskremer.tiptop.isolated
import com.biskremer.tiptop.turnOnHint
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** Where a picture stands. The computer itself ends at `floor`. */
internal class Spot(val box: Size, val center: Offset, val floor: Float)

/** Everything in dp: the computer above its name, or beside it on a phone that lies on its side. `fonts`: how large the owner has the letters. `free`: where the keyboard begins. `isLook`: while a new look is picked. `isPin`: while the PIN is asked for. `keys`: from 0 to 1, how far the words beside the computer have made room for the keys. */
internal class Plan(val size: DpSize, top: Float, bottom: Float, left: Float, right: Float, below: Float, fonts: Float, free: Float, isLook: Boolean = false, isPin: Boolean = false, keys: Float = 0f, isRtl: Boolean = false) {
    private val width = size.width.value
    private val height = size.height.value
    private val onSide = isOnSide(width, height, height - top - bottom - 48, isLook)
    /** An upright phone: the computer, its name and the button are one group in the middle between the top row and the dots. */
    val isPhone = !onSide && width < 500
    /** Counted from where one begins to read, as Compose does it. The computer is counted from the left. */
    val panel: Rect
    private val box: Size
    private val center: Offset
    private val above = top + if (onSide) 10 else 48
    /** While a look is picked there is nothing in the top row. In half a phone the computer goes up there, for the looks. The same as far as the page for the PIN needs more than usual. */
    private val roof = if (isPhone && isLook && height < 500) above - TOP_ROOM else if (isPhone && isPin) above - (below - PIN).coerceIn(0f, TOP_ROOM) else above
    /** The lower edge of the dots on a phone, and the upper edge of what opens from below. */
    private val dots = height - bottom - DOTS
    private val shelf = height - bottom - below
    /** A high phone has more air between the computer, its name, its state and the button. */
    private val air = ((height - 640) / 274).coerceIn(0f, 1f)
    /** To the box with the name in it. */
    private val toName = lerp(48f, 64f, air) - LETTERS
    val toState = if (isPhone) lerp(2f, 5f, air) else 2f
    val toButton = if (isPhone) lerp(29f, 36f, air) else 20f
    private val state = max(48f, 39.6f * fonts) + toState + 21.1f * fonts
    /** From the computer to the end of the button. Only larger letters change it. */
    private val words = toName + state + toButton + max(50f, 24 + 21.1f * fonts)
    /** Where the name begins at the lowest: its state stays above the keyboard. */
    private val lowest = free - 5 - state
    /** 0 on the home page, 1 when the PIN or the looks have opened. */
    private val opened = (below / LOOKS).coerceAtMost(1f)
    private val pin = ((below - LOOKS) / (PIN - LOOKS)).coerceIn(0f, 1f)
    private val tallest = width * 0.68f
    /** Every computer stands on this line. With a laptop on it, all of it is a little under the middle, which looks like the middle. */
    private val line = (width * 0.567f).let { usual -> above + (dots - 7 - above - usual - words) / 2 + usual + lerp(5f, 6f, air) }
    /** From one computer to the next. */
    val step: Float
    /** Where the live picture will be, so that going into the screen ends exactly there. */
    val picture: Rect

    init {
        // Nothing stands in the top row while the PIN is asked for, and with very large letters in half a phone the page needs it.
        panel = if (isPhone) Rect(0f, if (isPin) top else above, width, height - bottom) else if (onSide) Rect(if (isLook) min(width * 0.54f, max(0f, width - right - 12 - SIDE_LOOKS)) else lerp(width * 0.54f, besideForPin(width, right), keys), top, width - right - 12, height - bottom) else Rect(0f, height - bottom - below, width, height - bottom)
        val room = if (onSide) Rect(left, above, panel.left, height - bottom) else Rect(0f, above, width, max(above + 60, panel.top))
        // The pictures have air around the computer, so on a phone they may be wider than the screen.
        val share = if (onSide) 1.05f else if (width > height) 0.62f else 0.86f
        val wide = min(room.width * share, room.height * 1.28f)
        box = Size(wide, wide * 0.8f)
        fun fromLeft(x: Float) = if (isRtl) width - x else x
        center = Offset(fromLeft(room.center.x), room.center.y + box.height * 0.04f)
        step = if (onSide) room.width * 0.62f else if (isPhone) width * 0.56f else wide * 0.6f
        val screen = Rect(left, if (onSide) 0f else top + BAR, width - right, height)
        val fit = min(screen.width / 16, screen.height / 10)
        val middle = fromLeft(screen.center.x)
        picture = Rect(middle - 8 * fit, screen.center.y - 5 * fit, middle + 8 * fit, screen.center.y + 5 * fit)
    }

    /** How much higher all of it has to be for words this `high`: a link or a message under the button would run into the dots. With very large letters the computer keeps some room. */
    fun lift(high: Float) = if (isPhone) (line + toName + high + 8 - (dots - 7)).coerceIn(0f, max(0f, line - above - 66)) else 0f

    /**
     * `edges`: where the computer itself is in its picture. On a phone that is what counts: every one is as wide, and none is much higher than a screen.
     * On a tablet every one that faces you stands at [FACING] of its picture. `edge`: its lower edge at this step of the turn.
     * Beside the words, on a phone on its side, it stays where it is.
     */
    fun spot(all: DeviceArt.Edges, turned: Float, lift: Float = 0f, edge: Float? = null): Spot {
        val edges = all.rest
        if (onSide) return Spot(box, center, 0f)
        if (!isPhone) return Spot(box, center + Offset(0f, (FACING - (edge ?: lerp(edges.bottom, all.foot.y, turned))) * box.height * turned), 0f)
        var floor = line - lift
        val most = min(tallest, max(60f, floor - above - 6))
        var wide = min(width * 0.76f / edges.width, most / (edges.height * 0.8f))
        var high = edges.height * 0.8f * wide
        // Those two leave less under the computer.
        floor += lerp(0f, 9f, air) * opened
        // Above what is being typed.
        val name = lerp(14f, 24f, air)
        if (floor > lowest - name) {
            floor = lowest - name
            val fits = min(1f, max(60f, floor - roof - 6) / high)
            wide *= fits; high *= fits
        }
        // It only makes way for what opens from below when there is no other room for that.
        val gap = 10 + lerp(0f, 10f, air) * pin
        if (floor > shelf - gap) {
            floor = shelf - gap
            val fits = min(1f, max(60f, floor - roof) / high)
            wide *= fits; high *= fits
        }
        // Facing you, it is somewhere else in its picture. So that it stays where it is, the picture moves.
        val foot = lerp(edges.bottomCenter, all.foot, turned)
        return Spot(Size(wide, wide * 0.8f), Offset(width / 2 - (foot.x - 0.5f) * wide, floor - (foot.y - 0.5f) * wide * 0.8f), floor)
    }

    /** How far down the screen the words begin on a phone, `floor` being where the computer ends. */
    fun begin(floor: Float, isOpening: Boolean = false) = min(floor + if (isOpening) 26f else toName, lowest)
}

/** The lower edge of a computer that faces you, as a fraction of its picture's height. */
internal const val FACING = 0.88f
/** From the lower edge of the screen, or the system's bar there, to the dots. */
private const val DOTS = 27f
/** From the top of the box around a name to its capital letters. Measured on a phone. */
internal const val LETTERS = 12f
/** Under a computer that asks for the PIN, or for a new look. */
internal const val PIN = 376f
internal const val LOOKS = 352f
/** Above and below the page for the PIN on a tablet, together. */
private const val PIN_AIR = 51f
/** The same with the shapes as low as one row of them, and the switch. With less, colours and switch scroll too: see [LookPicker]. */
internal const val LOW_LOOKS = 290f
/** The kinds and one row of shapes, and nothing else. */
internal const val ONE_SHAPES = 151f
/** The least a computer has above the looks: 60 for itself, and 10 of air. */
internal const val LEAST = 70f
/** What the empty top row gives them in half a phone. The other 8 stay as air. */
internal const val TOP_ROOM = 40f
/** How wide the looks are at least, beside a computer: all five colours. */
internal const val SIDE_LOOKS = 300f
/** The same for the PIN: three keys, and 24 on either side. */
internal const val SIDE_PIN = 3 * 88f + 2 * 8 + 2 * 24
/** Where the words begin beside the computer while the PIN is asked for. On a small phone the keys need more than the usual share. */
internal fun besideForPin(width: Float, right: Float) = min(width * 0.54f, max(0f, width - right - 12 - SIDE_PIN))

/**
 * Whether the words stand beside the computer. In half a phone, which may be wider than high, the looks need the whole width.
 * They stay under the computer as long as both have their least there. `free`: from under the top row to the lower edge.
 */
internal fun isOnSide(width: Float, height: Float, free: Float, isLook: Boolean) = height < 500 && width > height && !(isLook && width < 500 && free >= LEAST + ONE_SHAPES)

/**
 * How much the looks take: one row of shapes, or several and then the switch for the wallpaper as well. `free`: from under the
 * top row to the lower edge. The computer keeps 200 of that, and then the shapes scroll.
 * In a low window, such as half a phone, the computer gets smaller first, but keeps [LEAST]. Then colours and switch scroll with
 * the shapes. One row of shapes always shows. `isHalf`: they have the top row too. In a window too low for both they stand beside each other: see [isOnSide].
 */
internal fun looksRoom(shapes: Int, hasSwitch: Boolean, isPhone: Boolean, free: Float, isHalf: Boolean = false) =
    (if (shapes <= ONE_ROW) LOOKS else (if (isPhone) 516f else 420f) + if (hasSwitch) SWITCH_ROW else 0f).coerceAtMost(max(free - 200, min(LOW_LOOKS, max(ONE_SHAPES, free - LEAST)) + if (isHalf) TOP_ROOM else 0f))

/** How much higher than the picture itself its place is, for the shadow under the lowest computer. */
internal const val TALLER = 1.18f

/** What the main button does now. The computer above it does the same. */
internal class MainAction(val name: String, val isOn: Boolean, val isSignIn: Boolean = false, val run: () -> Unit)

/** One computer centre stage, its name and one button. Swipe for the next one. `welcome`: the first page of all, instead of the computers. */
@Composable
internal fun HomeView(viewer: ViewerService, settings: Settings, account: Account?, art: DeviceArt, wallpapers: RealWallpapers, page: Page, isBlocked: Boolean, hasUpdate: Boolean, welcome: SigningIn?, askForNetwork: () -> Unit, sendLink: () -> Unit, go: (Page) -> Unit, signIn: () -> Unit, remove: (ViewerService.Device) -> Unit, uncovered: (Boolean) -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val still = remember { Global.getFloat(context.contentResolver, Global.ANIMATOR_DURATION_SCALE, 1f) == 0f }
    val turn = remember { TurnPlayer(scope, art.turn, art::step) }
    val owner = LocalLifecycleOwner.current
    // Its pictures are large. Out of sight nobody needs them. But a computer that faces you stays as it is: the system's page for the PIN of this device stops the app too.
    LaunchedEffect(owner) { owner.repeatOnLifecycle(Lifecycle.State.STARTED) { try { awaitCancellation() } finally { turn.letGo() } } }
    DisposableEffect(turn) {
        val memory = object : ComponentCallbacks2 {
            override fun onTrimMemory(level: Int) = turn.letGo()
            @Deprecated("Android still calls it") override fun onLowMemory() = turn.letGo()
            override fun onConfigurationChanged(now: Configuration) {}
        }
        context.registerComponentCallbacks(memory)
        onDispose { context.unregisterComponentCallbacks(memory) }
    }
    var chosen by rememberSaveable { mutableStateOf<String?>(null) }
    /** How far the camera has gone into the screen. */
    val inside = remember { Animatable(0f) }

    val openingWords = remember { OpeningWords() }
    val showsOpening = openingWords.show(isOpening = viewer.opening != null, isInside = viewer.session != null || inside.value > 0)

    val busy = viewer.opening != null || viewer.session != null || inside.value > 0
    // What is open stays there, whatever else there is to ask.
    val stage = if (welcome != null && !busy) ViewerService.OnStage(emptyList(), 0) else viewer.onStage(chosen, busy)
    val (devices, index, device) = Triple(stage.devices, stage.index, stage.device)
    fun open(it: ViewerService.Device) { chosen = it.id; viewer.open(it) }
    fun rename(it: ViewerService.Device, name: String) { chosen = it.id; viewer.rename(it, name) }
    fun mainFor(it: ViewerService.Device) =
        // Signing in on both is the easy way. Pairing stays for whoever wants no account.
        if (!it.isPaired && account != null && account.phase != Account.Phase.Active) MainAction("Sign in", true, isSignIn = true, signIn)
        else MainAction(if (viewer.problemOf(it)?.canTryAgain == true) "Try again" else if (it.isPaired) "Open" else "Pair", it.isReachable) { open(it) }
    val main = device?.let(::mainFor)

    // MARK: Carousel or list
    val wantsList = HomeList.shows(settings.homeIsList, devices.size)
    var isList by remember { mutableStateOf(wantsList) }
    /** With animations off nothing glides: the page fades out and in, in 0.2 s together. */
    val veil = remember { Animatable(1f) }
    LaunchedEffect(wantsList) {
        if (wantsList == isList) return@LaunchedEffect veil.snapTo(1f)
        if (still) withContext(AtItsPace) { veil.animateTo(0f, tween(100)); isList = wantsList; veil.animateTo(1f, tween(100)) } else isList = wantsList
    }
    /** Everybody has a row, and only the one in front leaves it. */
    val showsRows = isList && !busy && page != Page.Look
    val toRows = remember { Animatable(if (isList) 1f else 0f) }
    val toOwnRow = remember { Animatable(if (showsRows) 1f else 0f) }
    LaunchedEffect(isList) { toRows.animateTo(if (isList) 1f else 0f, Theme.glide()) }
    LaunchedEffect(showsRows) { toOwnRow.animateTo(if (showsRows) 1f else 0f, Theme.glide()) }
    /** Then the pictures belong to their rows. */
    val atRest by remember(showsRows) { derivedStateOf { showsRows && toRows.value == 1f && toOwnRow.value == 1f } }
    /** From leaving the carousel until everybody is back in it. */
    val hasRows by remember { derivedStateOf { toRows.value > 0f } }
    val rowWords by animateFloatAsState(if (showsRows) 1f else 0f, if (showsRows) tween(250, 200) else tween(150), label = "words")
    val listScroll = rememberScrollState()
    val higher = remember { mutableStateMapOf<String, Float>() }
    var renamingRow by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(showsRows) { if (!showsRows) renamingRow = null }
    var renaming by remember { mutableStateOf(false) }
    val asksPin = viewer.opening != null && viewer.stage is ViewerService.Stage.Pin
    val lit = device?.let { wallpapers.on(it.id, it.system) }

    LaunchedEffect(page, device == null) { page.with(hasComputer = device != null).let { if (it != page) go(it) } }
    // Not again when it gets its own name meanwhile.
    LaunchedEffect(viewer.opening?.id) {
        val opened = viewer.opening
        if (opened != null) { go(Page.Home); turn.face(opened.id, opened.look, wallpapers.on(opened.id, opened.system), still) } else if (viewer.opening == null && viewer.session == null) turn.goBack()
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

    BoxWithConstraints(Modifier.fillMaxSize().endsTyping().graphicsLayer { alpha = veil.value }) {
        // On an upright phone only typing a new name makes room for the keyboard.
        val isLook = page == Page.Look && !busy && device != null
        val bars = WindowInsets.systemBars.union(WindowInsets.displayCutout).asPaddingValues()
        val isPhone = maxWidth < 500.dp && !isOnSide(maxWidth.value, maxHeight.value, (maxHeight - bars.calculateTopPadding() - bars.calculateBottomPadding()).value - 48, isLook)
        val insets = if (isPhone) bars else WindowInsets.safeDrawing.asPaddingValues()
        val typing by animateFloatAsState(if (renaming && isPhone) 1f else 0f, Theme.settle(), label = "typing")
        val keyboard = if (typing > 0) typing * WindowInsets.ime.getBottom(LocalDensity.current) / LocalDensity.current.density else 0f
        val free = maxHeight.value - keyboard
        val direction = LocalLayoutDirection.current
        val shapes = device?.look?.kind?.shapes?.size ?: 0
        val room = looksRoom(shapes, hasSwitch(device, wallpapers), isPhone, (maxHeight - insets.calculateTopPadding() - insets.calculateBottomPadding()).value - 48, isHalf = isPhone && isLook && maxHeight < 500.dp)
            .let { if (isPhone) LookParts(maxWidth.value, shapes, hasSwitch(device, wallpapers), true, LocalDensity.current.fontScale).edge(it) else it }
        val height = (maxHeight - insets.calculateTopPadding() - insets.calculateBottomPadding()).value
        val onSide = !isPhone && isOnSide(maxWidth.value, maxHeight.value, height - 48, isLook)
        val name = viewer.last?.name.orEmpty()
        val end = insets.calculateEndPadding(direction).value
        val pinWidth = if (onSide) maxWidth.value - end - 12 - besideForPin(maxWidth.value, end) else maxWidth.value
        fun roomFor(words: PinWords) = PinRoom(words.title, words.message, words.buttons, height, if (onSide) 0f else if (isPhone) LEAST else LEAST + PIN_AIR)
        val usual = pinWords(pinTitle(name), min(pinWidth - 48, 420f))
        // A phone on its side is low: with large letters the title gives way first, so that it and all keys are there without scrolling.
        val pinWords = if (onSide && !roomFor(usual).fits) pinWords(pinTitle(name), min(pinWidth - 48, 420f), lines = 1) else usual
        val pinRoom = roomFor(pinWords)
        val below by animateFloatAsState(if (asksPin) pinRoom.all + (if (isPhone) 0f else PIN_AIR) else if (page == Page.Look) room else if (isPhone) 0f else 226f, Theme.settle(), label = "below")
        val keys by animateFloatAsState(if (asksPin) 1f else 0f, Theme.settle(), label = "keys")
        /** Also while it goes away again. */
        val isPin = remember { booleanArrayOf(false) }
        if (asksPin) isPin[0] = true else if (page == Page.Look) isPin[0] = false
        val plan = Plan(
            DpSize(maxWidth, maxHeight), insets.calculateTopPadding().value, insets.calculateBottomPadding().value,
            insets.calculateStartPadding(direction).value, insets.calculateEndPadding(direction).value, below, LocalDensity.current.fontScale, free, isLook, isPin[0], keys, direction == LayoutDirection.Rtl,
        )

        // MARK: Computers on stage
        val row = remember { Animatable(index.toFloat()) }
        LaunchedEffect(index, devices.size) { if (isList || abs(row.targetValue - index) > 1.01f) row.snapTo(index.toFloat()) else row.animateTo(index.toFloat(), Theme.settle()) }
        val alone by animateFloatAsState(if (busy || page != Page.Home) 0f else 1f, Theme.settle(), label = "alone")
        /** Very large letters in a small window leave it no room. And on a phone on its side only its foot would stick out below the card with the code. */
        val seen by animateFloatAsState(if ((asksPin && !pinRoom.keepsComputer) || (onSide && viewer.codeCheck != null)) 0f else 1f, Theme.settle(), label = "seen")
        val currentIndex by rememberUpdatedState(index)
        val canSwipe by rememberUpdatedState(!busy && !isList && page == Page.Home && devices.isNotEmpty())
        val unit = LocalDensity.current.density

        val screen = art.screen(device?.look ?: DeviceLook.fallback)
        /** How high the words are: what stands under the button differs. */
        var high by remember { mutableFloatStateOf(0f) }
        val lift by animateFloatAsState(if (busy || page != Page.Home) 0f else plan.lift(high), Theme.settle(), label = "lift")
        val isSignedIn = account?.phase == Account.Phase.Active
        val nobody = if (welcome != null) DeviceLook.welcome else if (isSignedIn) DeviceLook.fallback else DeviceLook.empty
        val front = (device?.look ?: nobody).let { plan.spot(art.edges(it), turn.turned(device?.id.orEmpty(), it), lift, art.floor(it, turn.step(device?.id.orEmpty(), it))) }
        LaunchedEffect(device?.id, device?.look, lit, busy, isList) {
            val (id, look) = device?.let { it.id to it.look } ?: return@LaunchedEffect turn.forget()
            if (busy || still) return@LaunchedEffect
            // In a list nobody knows which one is next.
            if (isList) { turn.finished(); return@LaunchedEffect turn.forget() }
            turn.keepOnly(id, look, lit)
            // Again when the app comes back. Not while somebody is swiping.
            owner.repeatOnLifecycle(Lifecycle.State.STARTED) { delay(1000); turn.prepare(id, look, lit) }
        }
        val target = Offset(front.center.x + (screen.center.x - 0.5f) * front.box.width, front.center.y + (screen.center.y - 0.5f) * front.box.height)
        val zoom = max(plan.picture.width / (screen.width * front.box.width), plan.picture.height / (screen.height * front.box.height))

        // MARK: Tapping the computer itself
        val outline by rememberUpdatedState(device?.look?.let { art.outline(it) }?.asAndroidBitmap())
        val tapped by rememberUpdatedState(main?.takeIf { it.isOn && !busy && !isList && page == Page.Home && canTap(isPhone, renaming, keyboard) })
        var pressed by remember { mutableStateOf(false) }
        val give by animateFloatAsState(if (pressed && !still) 0.99f else 1f, tween(150), label = "give")
        val far = remember { Animatable(1f) }
        var ring by remember { mutableStateOf<Ring?>(null) }
        // As with the buttons: another computer, or another meaning for the same one, ends the press.
        val taps = Modifier.pointerInput(device?.id, main?.name) {
            awaitEachGesture {
                val down = awaitFirstDown()
                val at = down.position / size.width.toFloat()
                if (tapped == null || outline?.has(at) != true) return@awaitEachGesture
                pressed = true
                try {
                    while (true) {
                        val event = awaitPointerEvent()
                        val finger = event.changes.singleOrNull() ?: break
                        // A swipe, in whatever direction, or somebody else's.
                        if (finger.isConsumed || (finger.position - down.position).getDistance() > viewConfiguration.touchSlop) break
                        if (!finger.changedToUp()) continue
                        finger.consume()
                        val action = tapped ?: break
                        if (!still) { ring = Ring(at) { far.value }; scope.launch { far.snapTo(0f); far.animateTo(1f, tween(650, easing = Theme.settleEasing)) } }
                        action.run()
                        break
                    }
                } finally { pressed = false }
            }
        }

        // MARK: The list
        // The keyboard changes nothing here: only the part one sees gets lower.
        val list = HomeList(
            bars.calculateLeftPadding(direction).value, (maxWidth - bars.calculateLeftPadding(direction) - bars.calculateRightPadding(direction)).value, maxHeight.value,
            top = bars.calculateTopPadding().value + 48 + HomeList.ABOVE, safe = bars.calculateBottomPadding().value, devices.size, higher.values.sum(),
        )
        val isRtl = direction == LayoutDirection.Rtl
        /** Each once, for the stage and for its row. In a list only the one that leaves its row needs a large one. */
        val stills = buildMap {
            devices.forEachIndexed { i, item -> key(item.id) { if (isList || hasRows || abs(i - index) <= 2) put(item.id, stillOf(art, item.look, wallpapers.on(item.id, item.system), item.id, isSmall = if (isList) i != index || atRest else abs(i - index) > 2)) } }
        }
        // Drawn before somebody asks for the list, once the rest is done.
        val rowLooks = devices.map { it.look to wallpapers.on(it.id, it.system) }
        LaunchedEffect(rowLooks, isList) { if (rowLooks.size > 1 && !isList) { delay(3000); for ((look, lit) in rowLooks) art.row(look, lit) } }

        Box(
            Modifier.fillMaxSize().pointerInput(plan.step) {
                val speed = VelocityTracker()
                var at = 0f
                detectHorizontalDragGestures(
                    onDragStart = { speed.resetTracking(); at = row.value },
                    onDragEnd = {
                        val far = at - speed.calculateVelocity().x / unit / plan.step * 0.12f
                        val next = if (!canSwipe) currentIndex else far.roundToInt().coerceIn(currentIndex - 1, currentIndex + 1).coerceIn(viewer.devices.indices)
                        // One is being opened since the finger went down: it stays in front.
                        if (canSwipe) chosen = viewer.devices.getOrNull(next)?.id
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
            // Every place in here is counted from the left, also where one reads from the right.
            AbsoluteAlignment.TopLeft,
        ) {
            // The pictures may be wider than the window, which `size` doesn't allow. And a little taller, because a layer cuts off a shadow that reaches out of it.
            fun place(spot: Spot) = Modifier.layout { picture, _ ->
                val wide = (spot.box.width * unit).roundToInt()
                val high = (spot.box.height * unit).roundToInt()
                val placed = picture.measure(Constraints.fixed(wide, (high * TALLER).roundToInt()))
                layout(0, 0) { placed.place((spot.center.x * unit).roundToInt() - wide / 2, (spot.center.y * unit).roundToInt() - high / 2) }
            }
            devices.forEachIndexed { i, item ->
                val resting = stills[item.id] ?: return@forEachIndexed
                val turning = turn.image(item.id, item.look)
                val edges = art.edges(item.look)
                val spot = plan.spot(edges, turn.turned(item.id, item.look), lift, art.floor(item.look, turn.step(item.id, item.look)))
                DevicePicture(turning ?: resting.now, art.shadow(item.look, if (turning == null) 0 else turn.step(item.id, item.look)), place(spot).zIndex(-abs(i - row.value)).graphicsLayer {
                    val at = i - row.value
                    val near = max(0f, 1 - abs(at))
                    val size = (0.36f + 0.64f * near) * if (i == index) give else 1f
                    scaleX = size; scaleY = size
                    transformOrigin = TransformOrigin(0.5f, 0.5f / TALLER)
                    translationX = at * plan.step * unit
                    translationY = spot.box.height * 0.1f * (1 - near) * unit
                    val shown = 0.62f * (2 - abs(at)).coerceIn(0f, 1f) + 0.38f * near
                    val inRow = if (i == index) toOwnRow.value else toRows.value
                    val away = rowAlpha(item)
                    alpha = if (atRest) 0f else (if (i == index) lerp(lerp(1f, shown, alone), away, inRow) else lerp(shown, away, inRow) * alone) * seen
                    if (inRow == 0f) return@graphicsLayer
                    // Its place in the list, also when that was scrolled.
                    val there = list.middle(i, devices.take(i).fold(0f) { sum, one -> sum + (higher[one.id] ?: 0f) }, isRtl) + list.air(edges.rest) - spot.center
                    lerp(size, list.picture(edges.rest) / spot.box.width, inRow).let { scaleX = it; scaleY = it }
                    translationX = lerp(translationX, there.x * unit, inRow)
                    translationY = lerp(translationY, there.y * unit - listScroll.value, inRow)
                    // What had scrolled away at the top doesn't come back for the moment of the change.
                    val isIn = ((there.y + spot.center.y - list.top + HomeList.ABOVE - listScroll.value / unit) / (list.row / 2)).coerceIn(0f, 1f)
                    if (i != index) alpha *= lerp(1f, isIn, inRow)
                }.then(if (i == index && !isList && resting.now != null) taps else Modifier), ring.takeIf { i == index }, resting.before.takeIf { turning == null }, edges.rest, { if (i == index) toOwnRow.value else toRows.value }) { resting.far }
            }
            if (devices.isEmpty()) DevicePicture(stillOf(art, nobody, null).now, art.shadow(nobody, 0), place(front).alpha(if (welcome != null) 1f else 0.45f))
        }

        // Before the page below it, whose buttons would otherwise be covered while the words fade away.
        if (showsRows || rowWords > 0) HomeListView(
            devices, list, listScroll, art, stills, { stateOf(it, account) }, { rowWords }, atRest, canPress = atRest && renamingRow == null && page == Page.Home, viewer.problem, viewer.looseProblem, renamingRow,
            keyboard = if (renamingRow != null) WindowInsets.ime.getBottom(LocalDensity.current) / unit else 0f, higher,
            ListActions(::mainFor, ::open, { chosen = it.id; go(Page.Look) }, remove, { renamingRow = it }, ::rename, viewer::forgetProblem),
        )

        // MARK: Below it
        // On a phone the words stand under the computer.
        fun words(isOpening: Boolean = false) = if (!plan.isPhone) Modifier else Modifier.layout { content, room ->
            val placed = content.measure(room.copy(minWidth = 0, minHeight = 0))
            if (!isOpening) high = placed.height / unit
            layout(room.maxWidth, room.maxHeight) { placed.place((room.maxWidth - placed.width) / 2, ((plan.begin(front.floor, isOpening) - plan.panel.top) * unit).roundToInt()) }
        }
        val panel = Modifier.offset(plan.panel.left.dp, plan.panel.top.dp).size(plan.panel.width.dp, plan.panel.height.dp).graphicsLayer { alpha = 1 - (inside.value * 4).coerceAtMost(1f) }
        AnimatedContent(
            if (busy) "opening" else if (page == Page.Look && device != null) "look" else if (isList) "list" else "info", panel, contentAlignment = Alignment.Center, label = "panel",
            transitionSpec = {
                val views = setOf("list", "info")
                if (targetState in views && initialState in views) fadeIn(tween(250, 200)) togetherWith fadeOut(tween(150)) else
                if (targetState == "look" || initialState == "look") (fadeIn(tween(250)) + slideInVertically(Theme.settle()) { if (targetState == "look") min(it / 2, (LOOKS / 2 * unit).toInt()) else 0 }) togetherWith (fadeOut(tween(180)) + slideOutVertically(Theme.settle()) { if (initialState == "look") min(it / 2, (LOOKS / 2 * unit).toInt()) else 0 })
                else (fadeIn(tween(350, 80)) + slideInVertically(Theme.settle()) { 24 }) togetherWith fadeOut(tween(200))
            },
        ) { showing ->
            Box(Modifier.fillMaxSize(), if (plan.isPhone) Alignment.BottomCenter else Alignment.Center) {
                when (showing) {
                    "opening" -> Box(if (asksPin) Modifier else words(isOpening = true)) { if (showsOpening) OpeningPanel(viewer, name, pinWords, pinRoom) }
                    "look" -> if (device != null) Box(if (plan.isPhone) Modifier.height(room.dp) else Modifier, Alignment.Center) { LookPicker(device, art, wallpapers, plan.panel.width < 500, { viewer.setLook(it, device) }) { go(Page.Home) } }
                    "list" -> {}
                    else -> if (device != null && main != null) {
                        Box(words()) {
                            Info(viewer, account, device, main, plan, keyboard, step = { by -> devices.getOrNull(index + by)?.let { chosen = it.id } }, { renaming = it }, { rename(device, it) }, remove = { remove(device) }, { open(device) }) {
                                if (!plan.isPhone) Dots(devices.size, index, Modifier.padding(top = 26.dp))
                            }
                        }
                        if (plan.isPhone) Dots(devices.size, index, Modifier.padding(bottom = DOTS.dp))
                    } else Box(words()) { if (welcome != null) WelcomeWords(welcome) else if (isSignedIn && !isBlocked) NoComputer(turnOnHint(account.devices), sendLink) else Empty(account, isBlocked, askForNetwork, signIn) }
                }
            }
        }

        // Its computer isn't on the stage. In a list it stands at the bottom.
        if (!isList && !busy && page == Page.Home) viewer.looseProblem?.let {
            LooseMessage(it, Modifier.align(Alignment.TopCenter).padding(insets).padding(top = 48.dp), dismiss = viewer::forgetProblem)
        }

        // The looks have a "Done" of their own.
        if (!busy && page != Page.Look) Row(Modifier.align(Alignment.TopEnd).padding(insets).padding(end = 6.dp)) {
            // In a list each row has it. With large letters it takes two lines before anything else gives way.
            AnimatedVisibility(device != null && !isList, Modifier.weight(1f, fill = false), enter = fadeIn(tween(250, 200)), exit = fadeOut(tween(150))) { QuietButton("Change look") { go(Page.Look) } }
            if (page == Page.Home) {
                val direction = LocalLayoutDirection.current
                val rowRoom = (this@BoxWithConstraints.maxWidth - insets.calculateStartPadding(direction) - insets.calculateEndPadding(direction)).value - 6
                val hasList = devices.size > 1
                val words = listOfNotNull("Change look".takeIf { device != null && !isList }, "Settings")
                if (hasList) HomeStyleButton(settings)
                if (welcome != null || themeFits(rowRoom, words, if (hasList) 2 else 1)) ThemeSwitch(settings)
                if (welcome == null) HelpButton(hasUpdate) { go(Page.Help) }
            }
            if (welcome != null) QuietButton("Not now") { welcome.stop(); settings.skippedWelcome = true } else QuietButton("Settings") { go(Page.Settings) }
        }
    }
}

/** Runs at its usual pace also where the owner turned animations off. Only for a short fade. */
private object AtItsPace : MotionDurationScale { override val scaleFactor = 1f }

// MARK: Name and button

private fun stateOf(device: ViewerService.Device, account: Account?) = when {
    !device.isReachable -> if (account?.phase == Account.Phase.Active) "Offline" else "Not on this network"
    !device.isPaired -> "New"
    device.nearby == null -> "Ready, over the internet"
    else -> "Ready"
}

@Composable
private fun Info(
    viewer: ViewerService, account: Account?, device: ViewerService.Device, main: MainAction, plan: Plan, keyboard: Float, step: (Int) -> Unit, renaming: (Boolean) -> Unit, rename: (String) -> Unit, remove: () -> Unit, open: () -> Unit, dots: @Composable () -> Unit,
) = Column(Modifier.padding(horizontal = 28.dp), horizontalAlignment = Alignment.CenterHorizontally) {
    val isPhone = plan.isPhone
    Column(
        Modifier.semantics { customActions = listOf(CustomAccessibilityAction("Next computer") { step(1); true }, CustomAccessibilityAction("Previous computer") { step(-1); true }) },
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        if (device.isPaired) key(device.id) { EditableName(device.name, "Rename ${device.name}", Theme.title, edit = renaming, save = rename) }
        else Box(if (isPhone) Modifier.heightIn(min = 48.dp) else Modifier, Alignment.Center) { Text(device.name, size = Theme.title, weight = FontWeight.SemiBold, align = TextAlign.Center, lines = 1, shrinks = true) }
        key(device.id) { StageState(stateOf(device, account), viewer.problemOf(device)?.words, Modifier.padding(top = plan.toState.dp)) }
    }
    OnlyFor(device.id, main.name) {
        MainButton(main.name, Modifier.padding(top = plan.toButton.dp).alpha(besideKeyboard(keyboard)), enabled = main.isOn && keyboard == 0f, action = main.run)
        if (!device.isPaired && account != null && account.phase != Account.Phase.Active) LinkButton("Pair without an account", action = open)
        // For one that is gone.
        if (device.isPaired && device.isOwnPair && !device.isReachable) LinkButton("Remove", action = remove)
    }
    dots()
}

/** Buttons for one computer. When another one comes to the front, or they mean something else, they are new ones: a finger or a key that is still down on the old ones does nothing. */
@Composable
internal fun OnlyFor(id: String, does: String, buttons: @Composable () -> Unit) = key(id, does) { buttons() }

/** Below the name on the stage: "Ready", or in its place what went wrong. That comes a moment after the page, because a screen reader only says at once what changes on a page. */
@Composable
private fun StageState(state: String, problem: String?, modifier: Modifier) {
    var said by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(problem) { said = problem }
    Text(said ?: state, modifier.widthIn(max = 420.dp).semantics { if (said != null) liveRegion = LiveRegionMode.Polite }, color = if (said == null) Theme.colors.soft else Theme.colors.accent, align = TextAlign.Center)
}

/** In the order of the computers above them, from left to right everywhere. */
@Composable
private fun Dots(count: Int, index: Int, modifier: Modifier) = Row(modifier.alpha(if (count > 1) 1f else 0f), Arrangement.Absolute.spacedBy(8.dp)) {
    repeat(count) { Box(Modifier.size(7.dp).background(Theme.colors.text.copy(alpha = if (it == index) 0.55f else 0.16f), CircleShape)) }
}

/** How much of the button shows. It goes and comes with the keyboard, which is `high` now, whoever puts it away. */
internal fun besideKeyboard(high: Float) = 1 - (high / 120).coerceIn(0f, 1f)

/** The words of an opening fade away when somebody cancels. Once the computer was open it stays gone until the next opening, also while its page still fades. */
internal class OpeningWords {
    private var wasInside = false

    fun show(isOpening: Boolean, isInside: Boolean): Boolean {
        if (isOpening) wasInside = false else if (isInside) wasInside = true
        return !wasInside
    }
}

/** Whether a tap on the computer may open it. Where the keyboard makes no room for itself, not while a name is typed. */
internal fun canTap(isPhone: Boolean, renaming: Boolean, keyboard: Float) = keyboard == 0f && (isPhone || !renaming)

/** Whether the computer itself is there, and not the air around it. `at` in fractions of the picture's width. */
private fun Bitmap.has(at: Offset): Boolean {
    val (x, y) = (at.x * width).toInt() to (at.y * width).toInt()
    return x in 0 until width && y in 0 until height && this[x, y] ushr 24 > 127
}

/** Signed in, and there is nothing to open yet. `hint`: a computer is there, and only its switch is off. */
@Composable
private fun NoComputer(hint: String?, sendLink: () -> Unit) = Column(Modifier.padding(horizontal = 28.dp), horizontalAlignment = Alignment.CenterHorizontally) {
    PageTitle("Now your computer")
    PageNote(hint ?: "Get Tiptop there and sign in.\n${TiptopLink.SHOWN}")
    if (hint == null) MainButton("Send link", Modifier.padding(top = 24.dp), action = sendLink)
}

@Composable
private fun Empty(account: Account?, isBlocked: Boolean, askForNetwork: () -> Unit, signIn: () -> Unit) = Column(
    Modifier.padding(horizontal = 28.dp), horizontalAlignment = Alignment.CenterHorizontally,
) {
    Text("No computers yet", size = Theme.title, weight = FontWeight.SemiBold, align = TextAlign.Center)
    Text(
        when {
            isBlocked -> "Tiptop may not look for computers on this network yet."
            account == null -> "On the computer you want to open, turn on “Let my devices open this Mac” in Settings, then add a device there."
            else -> "Sign in on each of your devices. They find each other by themselves."
        },
        Modifier.widthIn(max = 420.dp).padding(top = 6.dp, bottom = 20.dp), color = Theme.colors.soft, align = TextAlign.Center,
    )
    if (isBlocked) MainButton("Allow", action = askForNetwork)
    else if (account != null && account.phase != Account.Phase.Active) MainButton("Sign in", action = signIn)
}

// MARK: Fingerprint, face and PIN

internal fun pinTitle(name: String) = "PIN to open ${isolated(name)}"

/** Its room is always there. It comes a moment after the page, because a screen reader only says at once what changes on a page. */
@Composable
private fun WrongPin(question: PinQuestion, modifier: Modifier) {
    var text by remember { mutableStateOf("") }
    LaunchedEffect(question) { text = question.wrong.orEmpty() }
    Text(text, modifier.semantics { liveRegion = LiveRegionMode.Assertive }, Theme.small, color = Theme.colors.accent, align = TextAlign.Center, lines = 2)
}

@Composable
private fun OpeningPanel(viewer: ViewerService, name: String, words: PinWords, room: PinRoom) = Column(Modifier.padding(horizontal = 24.dp).alpha(if (viewer.session == null) 1f else 0f), horizontalAlignment = Alignment.CenterHorizontally) {
    when (val stage = viewer.stage) {
        is ViewerService.Stage.Pin -> {
            // It only scrolls where nothing else helps: very large letters in half a phone.
            Column(Modifier.verticalScroll(rememberScrollState()), horizontalAlignment = Alignment.CenterHorizontally) {
                Text(pinTitle(name), Modifier.widthIn(max = 420.dp).semantics { heading() }, words.titleSize, FontWeight.SemiBold, align = TextAlign.Center, lines = 2)
                WrongPin(stage.question, Modifier.padding(vertical = PinRoom.NEXT.dp).height(room.message.dp).widthIn(max = 420.dp))
                PinField(pinTitle(name), room.air.dp, room.gap.dp, room.key.dp) { viewer.answerPin(PinAnswer.Pin(it)) }
                val buttons = @Composable {
                    LinkButton(OTHER_WAY) { viewer.answerPin(PinAnswer.Biometric) }
                    LinkButton("Cancel") { viewer.cancel() }
                }
                if (words.isStacked) Column(Modifier.padding(top = room.toButtons.dp), horizontalAlignment = Alignment.CenterHorizontally) { buttons() }
                else Row(Modifier.padding(top = room.toButtons.dp), Arrangement.spacedBy(12.dp)) { buttons() }
            }
        }
        ViewerService.Stage.Biometric -> OpeningStep({ Text(biometricTitle(name), it, weight = FontWeight.SemiBold, align = TextAlign.Center) }, { Icon(Icon.Fingerprint, 52.dp, Theme.colors.soft) }) { LinkButton("Cancel") { viewer.cancel() } }
        // The card with the code has its own way out.
        else -> if (viewer.codeCheck == null) OpeningWait(if (stage == ViewerService.Stage.TheirYes) "Now say yes there" else "Connecting…") { viewer.cancel() }
    }
}

/** What happens right now, and the way out. The words are at the same place in every step. */
@Composable
private fun OpeningStep(words: @Composable (Modifier) -> Unit, sign: @Composable () -> Unit, way: @Composable () -> Unit) = Column(horizontalAlignment = Alignment.CenterHorizontally) {
    Box(Modifier.padding(bottom = 12.dp).height(52.dp), Alignment.Center) { sign() }
    words(Modifier.widthIn(max = 420.dp))
    Box(Modifier.padding(top = 8.dp)) { way() }
}

/** Most computers answer before anybody has to read anything, so for a second it shows nothing. The back gesture works at once. */
@Composable
private fun OpeningWait(words: String, cancel: () -> Unit) {
    var shows by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) { delay(1000); shows = true }
    val seen by animateFloatAsState(if (shows) 1f else 0f, tween(250), label = "wait")
    OpeningStep(
        // It is there from the start, and never quite invisible: a screen reader only says what changes on a page.
        { Text(if (shows) words else "", it.alpha(max(seen, 0.01f)).semantics { liveRegion = LiveRegionMode.Polite }, weight = FontWeight.SemiBold, align = TextAlign.Center) },
        { if (shows) Busy(Modifier.alpha(seen)) },
    ) { if (shows) LinkButton("Cancel", Modifier.alpha(seen), action = cancel) }
}
