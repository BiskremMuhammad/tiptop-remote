package com.biskremer.tiptop.ui

import android.view.accessibility.AccessibilityManager
import androidx.compose.animation.Crossfade
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.ScrollState
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsFocusedAsState
import androidx.compose.foundation.interaction.collectIsHoveredAsState
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.absolutePadding
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.wrapContentWidth
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.AbsoluteAlignment
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.draw.dropShadow
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.shadow.Shadow
import androidx.compose.ui.layout.layout
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.disabled
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.DpOffset
import androidx.compose.ui.unit.dp
import com.biskremer.tiptop.Settings
import com.biskremer.tiptop.ViewerService
import kotlin.math.max
import kotlin.math.roundToInt
import kotlinx.coroutines.delay

// The home screen as a list. The picture that glides to the middle belongs to the stage; at rest, each row has its own.

/** What one can do with the computers in the list. */
internal class ListActions(
    val main: (ViewerService.Device) -> MainAction, val pair: (ViewerService.Device) -> Unit, val changeLook: (ViewerService.Device) -> Unit, val remove: (ViewerService.Device) -> Unit,
    /** Null when the typing is over. */
    val startRename: (String?) -> Unit, val rename: (ViewerService.Device, String) -> Unit, val dismiss: () -> Unit,
)

/**
 * `seen`: how much of it shows. `atRest`: the pictures have arrived in their rows. `problem`: in the row of its computer. `loose`: one that has none.
 * `higher`: how much higher than usual each row is, which it says itself. `keyboard`: what that covers.
 */
@Composable
internal fun HomeListView(
    devices: List<ViewerService.Device>, plan: HomeList, scroll: ScrollState, art: DeviceArt, stills: Map<String, Still<ImageBitmap>>, state: (ViewerService.Device) -> String,
    seen: () -> Float, atRest: Boolean, canPress: Boolean, problem: ViewerService.Problem?, loose: ViewerService.Problem?, renaming: String?, keyboard: Float, higher: MutableMap<String, Float>, actions: ListActions,
) = Box(Modifier.fillMaxSize().padding(top = (plan.top - HomeList.ABOVE).dp, bottom = keyboard.dp).graphicsLayer { alpha = seen() }) {
    var lostHigh by remember { mutableFloatStateOf(0f) }
    val unit = LocalDensity.current.density
    // The row whose name is being typed comes up whole, and clear of the fade. Once the keyboard has stopped, because it moves the edge until then.
    LaunchedEffect(renaming, keyboard) {
        val row = devices.indexOfFirst { it.id == renaming }
        if (row < 0 || keyboard == 0f) return@LaunchedEffect
        delay(100)
        val end = plan.first - plan.top + HomeList.ABOVE + (row + 1) * plan.row + devices.take(row).fold(0f) { sum, one -> sum + (higher[one.id] ?: 0f) } + plan.below
        val needs = (end * unit).roundToInt() - scroll.viewportSize
        if (needs > scroll.value) scroll.animateScrollTo(needs)
    }
    Column(Modifier.fillMaxSize().fadesAtTop({ HomeList.FADE.dp.toPx() }) { scroll.value.toFloat() }.verticalScroll(scroll)) {
        Column(Modifier.fillMaxWidth().wrapContentWidth(AbsoluteAlignment.Left).absolutePadding(left = plan.left.dp).width(plan.wide.dp)) {
            Spacer(Modifier.height((plan.first - plan.top + HomeList.ABOVE).dp))
            for (device in devices) key(device.id) {
                DisposableEffect(Unit) { onDispose { higher.remove(device.id) } }
                ListRow(device, state(device), problem?.takeIf { it.id == device.id }?.words, plan, art, stills[device.id], atRest, canPress, device.id == renaming, { higher[device.id] = it }, actions)
            }
            Spacer(Modifier.height((plan.below + if (loose != null) lostHigh else 0f).dp))
        }
    }
    if (plan.scrolls) Box(Modifier.align(Alignment.BottomCenter).fillMaxWidth().height(plan.fade.dp).background(Theme.colors.base.let { Brush.verticalGradient(listOf(it.copy(alpha = 0f), it.copy(alpha = 0.9f))) }))
    if (loose != null) LooseMessage(loose, Modifier.align(Alignment.BottomCenter).padding(bottom = plan.least.dp).onSizeChanged { lostHigh = it.height / unit }, actions.dismiss)
}

/** `gone`: how far it has scrolled. There is no fade at rest. It comes with the first scrolling, and slowly at its beginning, or a dark computer would show a straight edge there. */
internal fun Modifier.fadesAtTop(high: Density.() -> Float, gone: () -> Float) = graphicsLayer { compositingStrategy = if (gone() > 0) CompositingStrategy.Offscreen else CompositingStrategy.Auto }.drawWithContent {
    drawContent()
    val high = high()
    val part = (gone() / high).coerceAtMost(1f)
    if (part == 0f) return@drawWithContent
    val curve = listOf(0f to 0f, 0.3f to 0.12f, 0.65f to 0.55f, 1f to 1f).map { (place, strength) -> place to Color.Black.copy(alpha = 1 - part * (1 - strength)) }
    drawRect(Brush.verticalGradient(*curve.toTypedArray(), startY = 0f, endY = high), size = Size(size.width, high), blendMode = BlendMode.DstIn)
}

/** A message that has no computer to stand with, below the name of the one that is gone. It goes by itself once it was there to be read. In a list it stands at the bottom, and every row can still be scrolled clear of it. */
@Composable
internal fun LooseMessage(problem: ViewerService.Problem, modifier: Modifier, dismiss: () -> Unit) {
    val context = LocalContext.current
    // Whoever has it read aloud decides when it goes.
    LaunchedEffect(problem) { if (!context.getSystemService(AccessibilityManager::class.java).isTouchExplorationEnabled) { delay(10_000); dismiss() } }
    val shape = RoundedCornerShape(20.dp)
    Box(
        modifier.padding(horizontal = 16.dp).widthIn(max = 420.dp).heightIn(min = 48.dp)
            .dropShadow(shape, Shadow(radius = 36.dp, color = Theme.colors.shadow, offset = DpOffset(0.dp, 8.dp))).semantics { liveRegion = LiveRegionMode.Polite }.tap(shape, label = listOfNotNull(problem.name, problem.words).joinToString(". "), action = dismiss)
            .background(Theme.colors.panel, shape).padding(horizontal = 20.dp, vertical = 12.dp),
        Alignment.Center,
    ) {
        Column(verticalArrangement = Arrangement.spacedBy(3.dp), horizontalAlignment = Alignment.CenterHorizontally) {
            if (problem.name != null) Text(problem.name, size = Theme.small, weight = FontWeight.SemiBold, align = TextAlign.Center, lines = 1)
            Text(problem.words, size = Theme.small, color = Theme.colors.accent, align = TextAlign.Center)
        }
    }
}

@Composable
private fun ListRow(
    device: ViewerService.Device, state: String, problem: String?, plan: HomeList, art: DeviceArt, still: Still<ImageBitmap>?, atRest: Boolean, canPress: Boolean, isRenaming: Boolean,
    higher: (Float) -> Unit, actions: ListActions,
) {
    val unit = LocalDensity.current.density
    val height by rememberUpdatedState(plan.row)
    var measured by remember { mutableFloatStateOf(0f) }
    // A pixel is lost here and there when a height is rounded.
    LaunchedEffect(measured, height) { if (measured > 0) higher((measured - height).let { if (it < 1) 0f else it }) }
    Box(Modifier.fillMaxWidth().onSizeChanged { measured = it.height / unit }) {
        if (isRenaming) Row(Modifier.fillMaxWidth().heightIn(min = plan.row.dp).padding(start = HomeList.INSET.dp, end = 6.dp), verticalAlignment = Alignment.CenterVertically) {
            RowPicture(device, plan, art, still, atRest)
            // The field has 10 of its own before the name, so the name doesn't move.
            Spacer(Modifier.width((HomeList.GAP - 10).dp))
            EditableName(device.name, "Rename ${device.name}", Theme.body, editing = true, edit = { if (!it) actions.startRename(null) }, isInList = true) { actions.rename(device, it) }
        } else {
            val main = actions.main(device)
            // As with the buttons: when a press means something else now, a finger that is still down does nothing.
            OnlyFor(device.id, main.name) { PressableRow(device, state, problem, plan, main, canPress, choices(device, main, actions)) { RowPicture(device, plan, art, still, atRest) } }
        }
    }
}

/** What "…" has for this computer, and a long press as well. */
private fun choices(device: ViewerService.Device, main: MainAction, actions: ListActions) = buildList {
    if (device.isPaired) add("Rename" to { actions.startRename(device.id) })
    if (main.isSignIn && device.isReachable) add("Pair without an account" to { actions.pair(device) })
    add("Change look" to { actions.changeLook(device) })
    // For one that is gone. Those on the account are removed in Settings.
    if (device.isPaired && device.isOwnPair && !device.isReachable) add("Remove" to { actions.remove(device) })
}

/** What a screen reader says after the name. */
internal fun rowState(state: String, opens: Boolean) = if (opens) state else "${state.trimEnd('.')}. Can’t be opened now."

@Composable
private fun PressableRow(device: ViewerService.Device, state: String, problem: String?, plan: HomeList, main: MainAction, canPress: Boolean, choices: List<Pair<String, () -> Unit>>, picture: @Composable RowScope.() -> Unit) {
    val taps = remember { MutableInteractionSource() }
    val pressed by taps.collectIsPressedAsState()
    val hovered by taps.collectIsHoveredAsState()
    val focused by taps.collectIsFocusedAsState()
    var choosing by remember { mutableStateOf(false) }
    val shape = RoundedCornerShape(20.dp)
    val opens = canPress && main.isOn
    val isReachable = LocalReachable.current
    // One element, with everything the menu has.
    Box(Modifier.clearAndSetSemantics {
        contentDescription = device.name
        stateDescription = rowState(problem ?: state, main.isOn)
        if (main.isOn) role = Role.Button
        if (problem != null) liveRegion = LiveRegionMode.Polite
        if (opens) onClick(main.name) { main.run(); true }
        // Not for one that is only away: with it Android leaves out the other actions too.
        if (!canPress) disabled()
        customActions = if (canPress) choices.map { (name, action) -> CustomAccessibilityAction(name) { action(); true } } else emptyList()
    }) {
        Row(
            Modifier.fillMaxWidth().border(if (focused) 2.dp else 0.dp, if (focused) Theme.colors.accent else Color.Transparent, shape).background(if (opens && (pressed || hovered)) Theme.colors.fill else Color.Transparent, shape)
                .focusProperties { canFocus = isReachable }.combinedClickable(taps, null, enabled = canPress, onLongClick = { choosing = true }) { if (main.isOn) main.run() }
                .heightIn(min = plan.row.dp).padding(start = HomeList.INSET.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            picture()
            Spacer(Modifier.width(HomeList.GAP.dp))
            val fonts = LocalDensity.current.fontScale
            // The lines of the name and the state. A message may be longer: it begins a little higher, and the row grows with it.
            val lines = (Theme.body.value + Theme.small.value) * 1.32f * fonts + 3
            Column(if (problem == null) Modifier.weight(1f) else Modifier.weight(1f).align(Alignment.Top).padding(top = max(4f, (plan.row - lines) / 2 - 8).dp, bottom = 2.dp), Arrangement.spacedBy(3.dp)) {
                Text(device.name, weight = FontWeight.SemiBold, color = if (device.isReachable) Theme.colors.text else Theme.colors.soft, lines = 1)
                if (problem != null) Text(problem, size = Theme.small, color = Theme.colors.accent) else Text(state, size = Theme.small, color = Theme.colors.soft, lines = 2)
            }
            if (problem == null && device.isReachable && !device.isPaired) Text(main.name, Modifier.padding(start = 8.dp), size = Theme.small, weight = FontWeight.SemiBold, color = Theme.colors.accent, lines = 1)
            Spacer(Modifier.width(54.dp))
        }
        Box(Modifier.align(Alignment.TopEnd).height(plan.row.dp).padding(end = 6.dp), Alignment.Center) {
            Box(Modifier.size(48.dp).tap(CircleShape, enabled = canPress) { choosing = true }, Alignment.Center) { Icon(Icon.More, 20.dp, Theme.colors.soft) }
            if (choosing) Menu(choices, Alignment.TopEnd) { choosing = false }
        }
    }
}

/** Until the one on the stage has arrived, there is only its place. */
@Composable
private fun RowScope.RowPicture(device: ViewerService.Device, plan: HomeList, art: DeviceArt, still: Still<ImageBitmap>?, atRest: Boolean) = Box(Modifier.align(Alignment.Top).size(plan.slot.dp, plan.row.dp)) {
    if (!atRest || still == null) return@Box
    val edges = art.edges(device.look).rest
    DevicePicture(still.now, art.shadow(device.look, 0), Modifier.layout { picture, room ->
        val wide = plan.picture(edges).dp.toPx()
        val air = plan.air(edges)
        val placed = picture.measure(Constraints.fixed(wide.roundToInt(), (wide * 0.8f * TALLER).roundToInt()))
        // Not mirrored where one reads from the right: a computer has no reading direction.
        layout(room.maxWidth, room.maxHeight) { placed.place((room.maxWidth / 2f + air.x.dp.toPx() - wide / 2).roundToInt(), ((plan.row / 2 - 1 + air.y).dp.toPx() - wide * 0.4f).roundToInt()) }
    }.graphicsLayer { alpha = rowAlpha(device) }, below = still.before, edges = edges) { still.far }
}

/** One that is away is there, but faint. */
internal fun rowAlpha(device: ViewerService.Device) = if (device.isReachable) 1f else 0.45f

// MARK: The button that changes the view

/** Shows what one will get, not what there is. */
@Composable
fun HomeStyleButton(settings: Settings) {
    val isList = settings.homeIsList
    Box(Modifier.size(48.dp).tap(CircleShape, label = if (isList) "Show as carousel" else "Show as list") { settings.homeIsList = !isList }, Alignment.Center) {
        Crossfade(isList, animationSpec = tween(200), label = "view") { HomeStyleIcon(isForList = !it) }
    }
}

/** Chosen by the owner: three rows that get stronger from top to bottom, and one computer between two others. From the designer's 3-pile-list.svg and show-carousel.svg; the rows are 55, 80 and 100% strong. */
@Composable
private fun HomeStyleIcon(isForList: Boolean) {
    val color = Theme.colors.soft
    Canvas(Modifier.size(20.dp)) {
        val one = size.width / if (isForList) 20 else 18
        fun block(x: Float, y: Float, wide: Float, high: Float, corner: Float, strength: Float = 1f) = drawRoundRect(color, Offset(x, y) * one, Size(wide, high) * one, CornerRadius(corner * one), alpha = strength)
        if (isForList) for ((y, strength) in listOf(1.9f to 0.55f, 8f to 0.8f, 14.1f to 1f)) { block(1.6f, y, 4.6f, 4f, 1.3f, strength); block(7.7f, y, 10.7f, 4f, 1.3f, strength) }
        else {
            block(4.2f, 3f, 9.6f, 12f, 2.2f)
            for (x in listOf(1.3f, 16.7f)) drawLine(color, Offset(x, 5.8f) * one, Offset(x, 12.2f) * one, 1.7f * one, StrokeCap.Round)
        }
    }
}
