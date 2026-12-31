package com.biskremer.tiptop.ui

import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsHoveredAsState
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.absoluteOffset
import androidx.compose.foundation.layout.absolutePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.requiredSize
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.sizeIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.remember
import androidx.compose.ui.AbsoluteAlignment
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.dismiss
import androidx.compose.ui.semantics.isTraversalGroup
import androidx.compose.ui.semantics.paneTitle
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.traversalIndex
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import com.biskremer.tiptop.engine.Display
import com.biskremer.tiptop.screen.DisplayShapes.Spot
import com.biskremer.tiptop.screen.ShortcutPlan
import com.biskremer.tiptop.screen.SmallPictures
import kotlin.math.ceil

private class Action(val letter: Char, val name: String, val icon: Icon, val isOn: Boolean = true)

/** What the tiles say. They keep it from the press on, until the list is gone. */
private class Said(var isMouse: Boolean, var isFree: Boolean)

/**
 * Shows as long as Tiptop's own key is held. `displays`: two or more, or none; `going`: the one on the screen, or on its way there. `isFree`: no files are moving.
 * `lit`: what was picked. That is only a picture: it is done already. `pick`: a letter, or the number of a display.
 */
@Composable
fun ShortcutList(
    displays: List<Display>, going: UInt?, pictures: SmallPictures<ImageBitmap>, hasTouch: Boolean, isMouse: Boolean, isFree: Boolean, lit: Char?, isPhone: Boolean,
    pick: (Char) -> Unit, close: () -> Unit,
) = BoxWithConstraints {
    val said = remember { Said(isMouse, isFree) }
    if (lit == null) { said.isMouse = isMouse; said.isFree = isFree }
    val groups = listOfNotNull(
        if (displays.isEmpty()) null else listOf(Action('D', "Switch display", Icon.NextDisplay)),
        listOf(Action('S', "Send files", Icon.Send, said.isFree), Action('G', "Get files", Icon.Get, said.isFree)),
        listOfNotNull(if (!hasTouch) null else if (said.isMouse) Action('M', "Use touch", Icon.UseTouch) else Action('M', "Use mouse", Icon.UseMouse), Action('C', "Controls", Icon.Controls)),
        listOf(Action('L', "Leave", Icon.Close)),
    )
    val plan = plan(displays, groups.map { group -> group.map { it.name } }, maxWidth.value, isPhone)
    val shape = RoundedCornerShape(26.dp)
    Box(
        Modifier.lifted(shape).background(Theme.colors.panel, shape).border(1.dp, Theme.colors.line, shape).clip(shape)
            // A press between the tiles isn't one outside, and as long as it can be seen none gets to what is behind.
            .pointerInput(Unit) {}.semantics { paneTitle = "Shortcuts"; isTraversalGroup = true; dismiss { close(); true } }.scrolls(rememberScrollState()),
    ) {
        if (displays.isNotEmpty()) DisposableEffect(pictures) { pictures.opened(); onDispose { pictures.closed() } }
        val all = Spot(0f, 0f, plan.width, plan.height).quick()
        Box(Modifier.size(all.width.dp, all.height.dp)) {
            for (line in plan.lines) Box(Modifier.align(AbsoluteAlignment.TopLeft).at(line).background(Theme.colors.line))
            for ((index, display) in displays.withIndex()) key(display.id) {
                val number = '1' + index
                Picture(index, display.id == going, lit == number, pictures.all[display.id], Modifier.align(AbsoluteAlignment.TopLeft).at(plan.pictures[index].quick())) { pick(number) }
            }
            for ((index, action) in groups.flatten().withIndex()) key(action.letter) {
                Tile(action, lit == action.letter, Modifier.align(AbsoluteAlignment.TopLeft).at(plan.tiles[index].quick()).semantics { traversalIndex = displays.size + index.toFloat() }) { pick(action.letter) }
            }
        }
    }
}

private fun Modifier.at(spot: Spot) = absoluteOffset(spot.left.dp, spot.top.dp).size(spot.width.dp, spot.height.dp)

/** When something changes while it is there, such as a display that comes or goes. */
@Composable
private fun Spot.quick(): Spot {
    val left by animateFloatAsState(left, tween(250), label = "left")
    val top by animateFloatAsState(top, tween(250), label = "top")
    val width by animateFloatAsState(width, tween(250), label = "width")
    val height by animateFloatAsState(height, tween(250), label = "height")
    return Spot(left, top, width, height)
}

private val capHeight @Composable get() = ShortcutPlan.CAP * LocalDensity.current.fontScale.coerceAtLeast(1f)

@Composable
private fun plan(displays: List<Display>, names: List<List<String>>, room: Float, isPhone: Boolean): ShortcutPlan {
    val measurer = rememberTextMeasurer()
    val density = LocalDensity.current
    val cap = capHeight
    val isRightToLeft = LocalLayoutDirection.current == LayoutDirection.Rtl
    return remember(displays, names, room, isPhone, density, isRightToLeft) { with(density) {
        fun measure(name: String, room: Constraints = Constraints()) = measurer.measure(name, letters(Theme.small, FontWeight.Medium, align = TextAlign.Center), constraints = room)
        fun name(name: String) = ShortcutPlan.Name(ceil(measure(name).size.width.toDp().value)) { width ->
            val room = width.dp.roundToPx().coerceAtLeast(1)
            val isWhole = name.split(' ').all { measure(it).size.width <= room }
            measure(name, Constraints(maxWidth = room)).takeIf { isWhole && it.lineCount <= 2 }?.size?.height?.toDp()?.value
        }
        ShortcutPlan.of(
            displays.map { it.width.toFloat() / it.height.toFloat().coerceAtLeast(1f) }, names.map { it.map(::name) }, room, cap,
            measure("Leave").size.height.toDp().value, isPhone, isRightToLeft,
        )
    } }
}

@Composable
private fun Tile(action: Action, isLit: Boolean, modifier: Modifier, pick: () -> Unit) {
    val shape = RoundedCornerShape(14.dp)
    val taps = remember { MutableInteractionSource() }
    val isPressed by taps.collectIsPressedAsState()
    val isUnderMouse by taps.collectIsHoveredAsState()
    val size by animateFloatAsState(if (isPressed) 0.97f else 1f, tween(150), label = "press")
    val color = if (isLit) Theme.colors.panel else Theme.colors.text
    Column(
        modifier.scale(size).alpha(if (action.isOn) 1f else 0.35f).tap(shape, action.isOn, "${action.letter}, ${action.name}", taps, pick)
            .background(if (isLit) Theme.colors.accent else if (isUnderMouse && action.isOn) Theme.colors.fill else Color.Transparent, shape).padding(top = 14.dp, bottom = 10.dp),
        Arrangement.SpaceBetween, Alignment.CenterHorizontally,
    ) {
        Icon(action.icon, ShortcutPlan.SIGN.dp, color)
        Text(action.name, Modifier.clearAndSetSemantics {}, size = Theme.small, weight = FontWeight.Medium, color = color, align = TextAlign.Center, lines = 2)
        Cap("${action.letter}", if (isLit) Theme.colors.panel else Theme.colors.fill, if (isLit) Theme.colors.accent else Theme.colors.text)
    }
}

@Composable
private fun Cap(sign: String, ground: Color, color: Color, modifier: Modifier = Modifier) {
    val high = capHeight.dp
    Box(modifier.sizeIn(minWidth = high, minHeight = high).background(ground, RoundedCornerShape(8.dp)).clearAndSetSemantics {}, Alignment.Center) {
        Text(sign, size = Theme.small, weight = FontWeight.SemiBold, color = color, lines = 1)
    }
}

@Composable
private fun Picture(index: Int, isShown: Boolean, isLit: Boolean, picture: ImageBitmap?, modifier: Modifier, pick: () -> Unit) = BoxWithConstraints(modifier) {
    val shape = RoundedCornerShape(10.dp)
    val taps = remember { MutableInteractionSource() }
    val isPressed by taps.collectIsPressedAsState()
    val isUnderMouse by taps.collectIsHoveredAsState()
    val size by animateFloatAsState(if (isPressed) 0.97f else 1f, tween(150), label = "press")
    // Outside of it: 2 free, then the line.
    if (isShown) Box(Modifier.align(Alignment.Center).requiredSize(maxWidth + 8.dp, maxHeight + 8.dp).scale(size).border(2.dp, Theme.colors.accent, RoundedCornerShape(14.dp)))
    Box(
        Modifier.matchParentSize().scale(size).semantics { selected = isShown; traversalIndex = index.toFloat() }
            .tap(shape, label = if (index == 0) "Display 1, main" else "Display ${index + 1}", source = taps, action = pick).background(Theme.colors.fill, shape),
        AbsoluteAlignment.BottomLeft,
    ) {
        val light by animateFloatAsState(if (picture == null) 0f else 1f, tween(250), label = "picture")
        // Much smaller than it is, it needs the better way to shrink.
        if (picture != null) Image(picture, null, Modifier.matchParentSize().alpha(light).clip(shape), contentScale = ContentScale.Crop, filterQuality = FilterQuality.Medium)
        Box(Modifier.matchParentSize().border(1.dp, if (isUnderMouse) Theme.colors.soft else Theme.colors.line, shape))
        Cap(
            "${index + 1}", if (isLit) Theme.colors.accent else Theme.colors.panel, if (isLit) Theme.colors.panel else Theme.colors.text,
            Modifier.absolutePadding(left = 8.dp, bottom = 8.dp).border(1.dp, Theme.colors.line, RoundedCornerShape(8.dp)),
        )
    }
}
