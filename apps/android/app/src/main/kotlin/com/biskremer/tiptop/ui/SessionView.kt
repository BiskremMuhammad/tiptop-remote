package com.biskremer.tiptop.ui

import android.content.res.Configuration
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.MutableTransitionState
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.isImeVisible
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.tappableElement
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.AbsoluteAlignment
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.layout.layout
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInRoot
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.compose.ui.zIndex
import com.biskremer.tiptop.Settings
import com.biskremer.tiptop.engine.Display
import com.biskremer.tiptop.screen.Box as Area
import com.biskremer.tiptop.screen.ClipboardSync
import com.biskremer.tiptop.screen.RemoteScreenView
import com.biskremer.tiptop.screen.RemoteSession
import com.biskremer.tiptop.screen.SharedFiles
import com.biskremer.tiptop.screen.Usages
import kotlinx.coroutines.delay

/** How high the bar above the picture is, in dp. */
const val BAR = 52

/** Inside a computer: its picture, a way out, and a keyboard. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun SessionView(session: RemoteSession, settings: Settings, send: () -> Unit, save: (SharedFiles.Copied) -> Unit, screen: (RemoteScreenView?) -> Unit) = key(session) {
    var view by remember { mutableStateOf<RemoteScreenView?>(null) }
    var full by remember { mutableStateOf(NOWHERE) }
    var free by remember { mutableStateOf(NOWHERE) }
    var isTyping by remember { mutableStateOf(false) }
    val isReachable = LocalReachable.current
    var controls by remember { mutableStateOf(false) }
    var tips by remember { mutableStateOf(false) }
    /** While Tiptop's own key is held. */
    var shortcuts by remember { mutableStateOf(false) }
    /** What was picked from their list. It lights for a moment, and nothing waits for that. */
    var lit by remember { mutableStateOf<Char?>(null) }
    /** Counts what happens to the list. */
    var turns by remember { mutableIntStateOf(0) }
    // When something else comes in front, the list is gone at once.
    val isInFront = isReachable && LocalWindowInfo.current.isWindowFocused
    val list = remember(isInFront) { MutableTransitionState(false) }.apply { targetState = shortcuts && isInFront }
    LaunchedEffect(lit, shortcuts) { if (lit != null && shortcuts) { delay(150); shortcuts = false } }
    LaunchedEffect(view, list, list.isIdle, list.currentState, turns) { if (!shortcuts && list.isIdle && !list.currentState) view?.listIsGone() }
    /** Every key and press is for that one. */
    val covered = controls || tips
    fun uncover() { controls = false; tips = false; if (isReachable) view?.isInFront = true }
    fun type(on: Boolean) { uncover(); isTyping = on; view?.setTyping(on) }
    fun control() { if (controls) return uncover(); tips = false; isTyping = false; controls = true }
    val isMouse = settings.fingerIsMouse
    fun explain() { if (isMouse) settings.sawMouseTips = true else settings.sawTouchTips = true; isTyping = false; controls = false; tips = true }
    // Once for each way to use the fingers, over the first picture or when it was chosen and the controls are closed. Never in pictures of the demo.
    val hasList = list.currentState || list.targetState
    LaunchedEffect(session.hasPicture, isReachable, isMouse, controls, isTyping, hasList) {
        // The controls close for other reasons too: to leave, to choose files, or to type. Then the tips wait until the keyboard is gone.
        if (isMouse) delay(300)
        if (session.hasPicture && isReachable && !controls && !tips && !isTyping && !hasList && !session.isOver && !(if (isMouse) settings.sawMouseTips else settings.sawTouchTips) && !RemoteScreenView.showsInPictures) explain()
    }
    BackHandler(isReachable && covered, ::uncover)
    BackHandler(isReachable && view?.keepsPresses == true) { view?.closeList() }
    val hasTouch = LocalConfiguration.current.touchscreen != Configuration.TOUCHSCREEN_NOTOUCH
    /** Two or more, or none: then nothing about displays is there. */
    val displays = session.displays.list
    val shown = session.displays.shown
    val next = if (displays.isEmpty()) null else ({ session.displays.next() })
    fun go(display: Display) { uncover(); session.displays.choose(display.id) }
    // The size of the new picture comes in the same moment.
    var before by remember { mutableStateOf(shown) }
    LaunchedEffect(view, shown) { if (before != null && before != shown) view?.displayChanged(session.size); before = shown }
    /** The letters that do something now, each the same as its button. Anything else is the number of a display. */
    fun can(letter: Char) = when (letter) { 'D' -> displays.isNotEmpty(); 'S', 'G' -> session.files.isFree; 'M' -> hasTouch; 'C', 'L' -> true; else -> letter - '1' in displays.indices }
    fun act(letter: Char) {
        when (letter) {
            'D' -> { uncover(); session.displays.next() }
            'S' -> { uncover(); send() }
            'G' -> { uncover(); session.files.copied?.let(save) ?: session.files.ask() }
            'M' -> { tips = false; settings.fingerIsMouse = !settings.fingerIsMouse }
            'C' -> control()
            'L' -> session.leave()
            else -> displays.getOrNull(letter - '1')?.let(::go)
        }
    }
    // The one button instead of the bar: how far it is dragged, how far down the words below it go, and what the bar would say, for a moment.
    val dragged = rememberDragged()
    var below by remember { mutableFloatStateOf(0f) }
    var isUnderPanel by remember { mutableStateOf(false) }
    var saysSlow by remember { mutableStateOf(false) }
    LaunchedEffect(session.isSlow) { saysSlow = session.isSlow; delay(4000); saysSlow = false }

    // It also comes and goes by itself: with the phone's own button, or with a connected keyboard.
    val isUp = WindowInsets.isImeVisible
    LaunchedEffect(isUp) { isTyping = isUp }
    LaunchedEffect(view, full, free) { view?.setRoom(full, Area(full.left, full.top, full.width, (minOf(full.bottom, free.bottom) - full.top).coerceAtLeast(80f))) }
    LaunchedEffect(view, session.size) { session.size?.let { (width, height) -> view?.setPictureSize(width, height) } }
    DisposableEffect(view) { screen(view); onDispose { screen(null) } }

    BoxWithConstraints(Modifier.fillMaxSize().background(Color.Black)) {
        // A phone on its side has no height to spare, but black at both ends of the picture.
        val onSide = maxHeight < 500.dp && maxWidth > maxHeight
        val isSmall = settings.smallControls
        val at = with(LocalDensity.current) {
            val direction = LocalLayoutDirection.current
            val sides = WindowInsets.displayCutout.union(WindowInsets.tappableElement)
            val saved = if (onSide) settings.smallPlaceOnSide else settings.smallPlace
            SmallPlace(
                if (saved >= 0) saved else if (!onSide) 0.5f else if (direction == LayoutDirection.Rtl) 1f else 0f,
                WindowInsets.displayCutout.union(WindowInsets.statusBars).getTop(this).toDp().value + if (onSide) 8 else 4, maxWidth.value, sides.getLeft(this, direction).toDp().value, sides.getRight(this, direction).toDp().value,
                wide = if (next != null && !onSide) PILL else ROUND, high = if (next != null && onSide) PILL else ROUND,
            ) { if (onSide) settings.smallPlaceOnSide = it else settings.smallPlace = it }
        }
        AndroidView({ context -> RemoteScreenView(context, session, ClipboardSync(context, session, settings)) { settings.ownKey }.also { it.isInFront = isReachable && !covered; view = it } }, Modifier.fillMaxSize()) {
            it.isInFront = isReachable && !covered; it.isMouse = isMouse; it.isUnderTips = tips
            it.takesOwnKey = isReachable; it.canDo = ::can; it.does = ::act
            // It takes the place of the controls and the tips.
            it.lists = { shows -> if (shows) { controls = false; tips = false; lit = null }; shortcuts = shows; turns++ }
            // Whatever comes in front comes at once.
            it.lights = { letter -> lit = letter; if (letter == 'S' || letter == 'C' || letter == 'L') shortcuts = false; turns++ }
        }
        // Android's three buttons, for those who have them. The thin line may lie over the picture.
        val buttons = Modifier.windowInsetsPadding(WindowInsets.tappableElement.only(WindowInsetsSides.Horizontal + WindowInsetsSides.Bottom))
        Column(Modifier.fillMaxSize().then(buttons).imePadding()) {
            Box(Modifier.weight(1f).fillMaxWidth().onGloballyPositioned { free = it.area() })
            if (isTyping || isUp) KeyRow(session, if (onSide) ({ type(false) }) else null)
        }
        val rise = with(LocalDensity.current) { 8.dp.roundToPx() }
        val low = with(LocalDensity.current) { WindowInsets.safeDrawing.getBottom(this).toDp().value }
        if (isSmall) Hanging(at, dragged::floatValue, isBeside = false, gap = 8f, bottom = low) { FileLine(session.files, session.displays, isMouse, Modifier, saysSlow, save) }
        else FileLine(session.files, session.displays, isMouse, buttons.windowInsetsPadding(WindowInsets.displayCutout).align(Alignment.TopCenter).padding(start = 12.dp, end = 12.dp, top = if (onSide) 10.dp else (BAR + 10).dp), save = save)
        // Below the bar, whose buttons do their own work.
        if (covered) Box(Modifier.fillMaxSize().closes(::uncover))
        Column(Modifier.fillMaxSize().then(buttons)) {
            if (!onSide && !isSmall) Bar(session, isTyping, controls, next, ::control) { type(!isTyping) }
            Box(Modifier.weight(1f).fillMaxWidth()) {
                // Without the bar the camera still needs its room.
                Box((if (isSmall && !onSide) Modifier.windowInsetsPadding(WindowInsets.displayCutout.only(WindowInsetsSides.Top)) else Modifier).fillMaxSize().onGloballyPositioned { full = it.area() })
                androidx.compose.animation.AnimatedVisibility(tips && isReachable, enter = fadeIn(tween(250)), exit = fadeOut(tween(250))) { Tips(if (isMouse) "Mouse" else "Touch", if (isMouse) MOUSE else TOUCH, onSide, if (isSmall) maxOf(at.top + at.high, below) else 0f, ::uncover) }
                // Beside its round button, else below the icon in the bar.
                androidx.compose.animation.AnimatedVisibility(controls && !isSmall, Modifier.align(if (onSide) Alignment.CenterEnd else Alignment.TopEnd).padding(end = if (onSide) 54.dp else 4.dp), enter = fadeIn(tween(250)), exit = fadeOut(tween(250))) {
                    Controls(session, settings, displays, shown, ::go, view?.zoom ?: 1f, { view?.step(it) }, onSide, false, Modifier.windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal + WindowInsetsSides.Bottom)).padding(start = 12.dp, top = 8.dp, end = 8.dp, bottom = 12.dp), send, save, { type(true) }, ::explain, ::uncover)
                }
            }
        }
        if (isSmall) {
            val density = LocalDensity.current.density
            androidx.compose.animation.AnimatedVisibility(tips && isReachable, enter = fadeIn(tween(250)), exit = fadeOut(tween(250))) { SmallName(at, dragged::floatValue, onSide) { below = it / density } }
            androidx.compose.animation.AnimatedVisibility(controls, Modifier.zIndex(if (isUnderPanel) 1f else 0f), enter = fadeIn(tween(250)), exit = fadeOut(tween(250))) {
                Hanging(at, dragged::floatValue, onSide, 8f, least = 480f, isPanel = true, bottom = low, covers = { isUnderPanel = it }) { Controls(session, settings, displays, shown, ::go, view?.zoom ?: 1f, { view?.step(it) }, onSide, !onSide, Modifier, send, save, { type(true) }, ::explain, ::uncover) }
            }
            // Where the panel covers it, it is gone until the panel closes. A corner of it would look out from behind.
            if (!(controls && isUnderPanel)) SmallButton(at, Modifier.align(AbsoluteAlignment.TopLeft), dragged::floatValue, { dragged.floatValue = it; session.touch() }, controlsName(session.files), session.files.isNew, tips, next, ::control)
        } else if (onSide && !isUp) {
            val edges = buttons.windowInsetsPadding(WindowInsets.displayCutout).padding(6.dp)
            // Over the tips like their card.
            val ground = if (tips) Theme.colors.panel else Theme.colors.raised
            RoundButton("Leave", Icon.Close, edges.align(Alignment.BottomStart), ground) { session.leave() }
            if (next != null) RoundButton("Next display", Icon.NextDisplay, edges.align(Alignment.BottomEnd).padding(bottom = 104.dp), ground, action = next)
            RoundButton(controlsName(session.files), Icon.Controls, edges.align(Alignment.BottomEnd).padding(bottom = 52.dp), ground, session.files.isNew, ::control)
            RoundButton("Keyboard", Icon.Keyboard, edges.align(Alignment.BottomEnd), ground) { type(true) }
        }
        session.displays.slowNumber?.let { Box(Modifier.align(Alignment.Center)) { DisplayWait(it) } }
        // Said once it is there.
        val number = displays.indexOfFirst { it.id == shown } + 1
        if (number > 0) Box(Modifier.size(1.dp).semantics { liveRegion = LiveRegionMode.Polite; contentDescription = "Display $number" })
        // Over everything, at the bottom of the picture. A press outside closes it and goes nowhere, also while it fades and the key is held.
        if (view?.keepsPresses == true) Box(Modifier.fillMaxSize().closes { view?.closeList() })
        val isPhone = LocalConfiguration.current.smallestScreenWidthDp < 600
        val under = if (isTyping || isUp) (maxHeight.value - free.bottom / LocalDensity.current.density).coerceAtLeast(low) + 12 else if (isPhone) low + 12 else maxOf(28f, low + 12)
        // What fades is as large as the screen, or the shadow would be cut off at the panel's edge meanwhile.
        if (isInFront) androidx.compose.animation.AnimatedVisibility(list, Modifier.fillMaxSize(), enter = fadeIn(tween(250)) + slideInVertically(tween(250)) { rise }, exit = fadeOut(tween(250))) {
            Box(
                Modifier.fillMaxSize().padding(top = if (!onSide && !isSmall) BAR.dp else 0.dp).windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal + WindowInsetsSides.Top))
                    .padding(start = 12.dp, top = 12.dp, end = 12.dp, bottom = under.dp),
                Alignment.BottomCenter,
            ) {
                ShortcutList(displays, session.displays.going, session.pictures, hasTouch, isMouse, session.files.isFree, lit, isPhone, { view?.pick(it) }) { view?.closeList() }
            }
        }
    }
}

private val NOWHERE = Area(0f, 0f, 0f, 0f)
private fun LayoutCoordinates.area() = positionInRoot().let { Area(it.x, it.y, size.width.toFloat(), size.height.toFloat()) }

/** In the middle, or if it doesn't fit there in the middle of the room between `start` and `end`. */
private fun Modifier.between(start: Dp, end: Dp) = fillMaxWidth().layout { part, room ->
    val (first, last) = start.roundToPx() to room.maxWidth - end.roundToPx()
    val placed = part.measure(room.copy(minWidth = 0, maxWidth = (last - first).coerceAtLeast(0)))
    val middle = (room.maxWidth - placed.width) / 2
    layout(room.maxWidth, placed.height) { placed.placeRelative(if (middle >= first && middle + placed.width <= last) middle else first + (last - first - placed.width) / 2, 0) }
}

@Composable
private fun Bar(session: RemoteSession, isTyping: Boolean, isOpen: Boolean, next: (() -> Unit)?, control: () -> Unit, type: () -> Unit) = Box(
    Modifier.fillMaxWidth().background(Theme.colors.base).windowInsetsPadding(WindowInsets.displayCutout).height(BAR.dp).padding(horizontal = 6.dp), Alignment.Center,
) {
    // Below the name. With large letters there isn't room for both.
    val hasRoom = LocalDensity.current.fontScale <= 1.3f
    // Beside three icons, the name stands in the middle of what is left when it has no room in the middle.
    Column(if (next == null) Modifier.padding(horizontal = 108.dp) else Modifier.between(94.dp, 152.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        if (hasRoom || !session.isSlow) Text(session.computer.name, size = Theme.small, weight = FontWeight.SemiBold, lines = 1)
        AnimatedVisibility(session.isSlow, Modifier.semantics { liveRegion = LiveRegionMode.Polite }, enter = fadeIn(tween(250)), exit = fadeOut(tween(250))) {
            Text("Slow connection", size = Theme.small, color = Theme.colors.soft, lines = 1)
        }
    }
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        QuietButton("Leave") { session.leave() }
        Box(Modifier.weight(1f))
        if (next != null) Box(Modifier.size(48.dp).tap(label = "Next display", action = next), Alignment.Center) { Icon(Icon.NextDisplay, 22.dp, Theme.colors.soft) }
        val shape = RoundedCornerShape(14.dp)
        Box(Modifier.size(48.dp).tap(shape, label = controlsName(session.files), action = control).background(if (isOpen) Theme.colors.fill else Color.Transparent, shape), Alignment.Center) {
            Icon(Icon.Controls, 22.dp, if (isOpen) Theme.colors.text else Theme.colors.soft)
            if (session.files.isNew) Dot(Modifier.align(Alignment.TopEnd).padding(8.dp))
        }
        Box(Modifier.size(48.dp).tap(label = if (isTyping) "Hide keyboard" else "Keyboard", action = type), Alignment.Center) { Icon(if (isTyping) Icon.KeyboardDown else Icon.Keyboard, 23.dp, Theme.colors.soft) }
    }
}

@Composable
private fun RoundButton(label: String, icon: Icon, modifier: Modifier, ground: Color, hasDot: Boolean = false, action: () -> Unit) = Box(modifier.size(48.dp).tap(CircleShape, label = label, action = action), Alignment.Center) {
    RoundSign(icon, ground)
    if (hasDot) Dot(Modifier.align(Alignment.TopEnd).padding(4.dp), ground)
}

/** Something waits behind the icon it is on. */
@Composable
internal fun Dot(modifier: Modifier, ring: Color = Theme.colors.base) = Box(modifier.background(ring, CircleShape).padding(2.dp).size(8.dp).background(Theme.colors.accent, CircleShape))

private fun controlsName(files: SharedFiles) = if (files.isNew) "Controls, files to save" else "Controls"

// MARK: The keys an on-screen keyboard doesn't have

@Composable
private fun KeyRow(session: RemoteSession, hide: (() -> Unit)?) = Box(
    // Clear of the thin line at the bottom, too. The on-screen keyboard keeps clear of it by itself.
    Modifier.fillMaxWidth().background(Theme.colors.base).windowInsetsPadding(WindowInsets.navigationBars.only(WindowInsetsSides.Bottom)).windowInsetsPadding(WindowInsets.displayCutout.only(WindowInsetsSides.Horizontal)), Alignment.Center,
) {
    Row(Modifier.widthIn(max = 680.dp).padding(horizontal = 5.dp), Arrangement.spacedBy(4.dp)) {
        Tap(session, "Escape", Usages.ESCAPE) { Word("esc", it) }
        Tap(session, "Tab", Usages.TAB) { Word("tab", it) }
        Hold(session, "Control", Usages.CONTROL) { Word("ctrl", it) }
        Hold(session, "Alt", Usages.ALT) { Word("alt", it) }
        Hold(session, "Command", Usages.COMMAND) { Icon(Icon.Command, 17.dp, it) }
        Tap(session, "Left", Usages.LEFT) { Icon(Icon.Left, 17.dp, it) }
        Tap(session, "Down", Usages.DOWN) { Icon(Icon.Down, 17.dp, it) }
        Tap(session, "Up", Usages.UP) { Icon(Icon.Up, 17.dp, it) }
        Tap(session, "Right", Usages.RIGHT) { Icon(Icon.Right, 17.dp, it) }
        if (hide != null) Cap("Hide keyboard", action = hide) { Icon(Icon.KeyboardDown, 19.dp, Theme.colors.soft) }
    }
}

@Composable
private fun Word(text: String, color: Color) = Text(text, size = Theme.small * 0.95f, weight = FontWeight.Medium, color = color, lines = 1, shrinks = true)

@Composable
private fun RowScope.Cap(name: String, on: Boolean = false, action: () -> Unit, label: @Composable (Color) -> Unit) = Box(
    Modifier.weight(1f).height(48.dp).semantics { selected = on }.tap(RoundedCornerShape(10.dp), label = name, action = action).padding(vertical = 5.dp)
        .background(if (on) Theme.colors.button else Theme.colors.fill, RoundedCornerShape(10.dp)),
    Alignment.Center,
) { label(if (on) Theme.colors.buttonText else Theme.colors.text) }

@Composable
private fun RowScope.Tap(session: RemoteSession, name: String, usage: Int, label: @Composable (Color) -> Unit) = Cap(name, action = { session.touch(); session.keys.tap(usage) }, label = label)

/** Stays down for the next key or click. */
@Composable
private fun RowScope.Hold(session: RemoteSession, name: String, usage: Int, label: @Composable (Color) -> Unit) = Cap(name, usage in session.keys.held, { session.touch(); session.keys.toggle(usage) }, label)
