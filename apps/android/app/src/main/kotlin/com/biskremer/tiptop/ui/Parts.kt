package com.biskremer.tiptop.ui

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.ScrollState
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsFocusedAsState
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.sizeIn
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.wrapContentHeight
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.composed
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.draw.dropShadow
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.draw.scale
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.shadow.Shadow
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.paneTitle
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.DpOffset
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import kotlin.math.roundToInt

/** False behind a card or a page that asks something: no key of a connected keyboard gets there. */
internal val LocalReachable = compositionLocalOf { true }

/** The same for a screen reader: nothing in here is there for it. `hideFromAccessibility` would only hide this one box and leave every button inside. */
internal fun Modifier.behind(isBehind: Boolean) = if (isBehind) clearAndSetSemantics {} else this

/** A tap, without Material's ripple. A connected keyboard sees where it is. */
fun Modifier.tap(shape: Shape = RoundedCornerShape(10.dp), enabled: Boolean = true, label: String? = null, source: MutableInteractionSource? = null, action: () -> Unit) = composed {
    val taps = source ?: remember { MutableInteractionSource() }
    val focused by taps.collectIsFocusedAsState()
    val name = if (label == null) Modifier else Modifier.semantics { contentDescription = label }
    val isReachable = LocalReachable.current
    then(name).focusProperties { canFocus = isReachable }.border(if (focused) 2.dp else 0.dp, if (focused) Theme.colors.accent else Color.Transparent, shape).clickable(taps, null, enabled, role = Role.Button, onClick = action)
}

@Composable
fun MainButton(text: String, modifier: Modifier = Modifier, enabled: Boolean = true, action: () -> Unit) {
    val taps = remember { MutableInteractionSource() }
    val pressed by taps.collectIsPressedAsState()
    val size by animateFloatAsState(if (pressed) 0.97f else 1f, tween(150), label = "press")
    Box(
        modifier.scale(size).alpha(if (enabled) 1f else 0.35f).sizeIn(minWidth = 136.dp, minHeight = 50.dp).tap(CircleShape, enabled, source = taps, action = action)
            .background(Theme.colors.button, CircleShape).padding(horizontal = 30.dp, vertical = 12.dp),
        Alignment.Center,
    ) { Text(text, weight = FontWeight.SemiBold, color = Theme.colors.buttonText, align = TextAlign.Center) }
}

/** One of two that look the same, so that neither is the one to take. */
@Composable
fun EvenButton(text: String, modifier: Modifier = Modifier, action: () -> Unit) {
    val taps = remember { MutableInteractionSource() }
    val pressed by taps.collectIsPressedAsState()
    val size by animateFloatAsState(if (pressed) 0.97f else 1f, tween(150), label = "press")
    Box(modifier.scale(size).heightIn(min = 50.dp).tap(CircleShape, source = taps, action = action).background(Theme.colors.fill, CircleShape).padding(horizontal = 12.dp, vertical = 8.dp), Alignment.Center) {
        Text(text, weight = FontWeight.SemiBold, align = TextAlign.Center)
    }
}

@Composable
fun LinkButton(text: String, modifier: Modifier = Modifier, enabled: Boolean = true, action: () -> Unit) = PlainButton(text, Theme.colors.accent, modifier, enabled, action, inside = 8.dp)

@Composable
fun QuietButton(text: String, modifier: Modifier = Modifier, action: () -> Unit) = PlainButton(text, Theme.colors.soft, modifier, true, action)

@Composable
private fun PlainButton(text: String, color: Color, modifier: Modifier, enabled: Boolean, action: () -> Unit, inside: Dp = 0.dp) {
    val taps = remember { MutableInteractionSource() }
    val pressed by taps.collectIsPressedAsState()
    Box(modifier.alpha(if (!enabled) 0.35f else if (pressed) 0.6f else 1f).sizeIn(minWidth = 48.dp, minHeight = 48.dp).tap(enabled = enabled, source = taps, action = action).padding(horizontal = 12.dp, vertical = inside), Alignment.Center) {
        Text(text, size = Theme.small, color = color, align = TextAlign.Center)
    }
}

/** Wide and faded, only to lift a panel a little. */
@Composable
fun Modifier.lifted(shape: Shape): Modifier = dropShadow(shape, Shadow(radius = 56.dp, color = Theme.colors.shadow, offset = DpOffset(0.dp, 20.dp)))

/** The same for a message or a hint. */
@Composable
fun Modifier.floats(shape: Shape): Modifier = dropShadow(shape, Shadow(radius = 36.dp, color = Theme.colors.shadow, offset = DpOffset(0.dp, 8.dp)))

/** Something is on its way. */
@Composable
fun Busy(modifier: Modifier = Modifier) {
    val angle by rememberInfiniteTransition("busy").animateFloat(0f, 360f, infiniteRepeatable(tween(900, easing = LinearEasing)), "angle")
    Box(modifier.size(24.dp).rotate(angle).border(2.dp, Brush.sweepGradient(listOf(Theme.colors.soft.copy(alpha = 0f), Theme.colors.soft)), CircleShape))
}

// MARK: Cards

/** A question in the middle of the screen. The rest waits. */
@Composable
fun Card(title: String, note: String = "", content: @Composable () -> Unit) = BoxWithConstraints(
    Modifier.fillMaxSize().background(Theme.colors.base.copy(alpha = 0.78f)).pointerInput(Unit) {}.safeDrawingPadding().padding(20.dp), Alignment.Center,
) {
    val shape = RoundedCornerShape(26.dp)
    Column(
        Modifier.widthIn(max = 400.dp).fillMaxWidth().lifted(shape).background(Theme.colors.panel, shape).heightIn(max = maxHeight).verticalScroll(rememberScrollState())
            .semantics { paneTitle = title }.padding(horizontal = 26.dp, vertical = 30.dp),
        Arrangement.spacedBy(12.dp), Alignment.CenterHorizontally,
    ) {
        Text(title, size = Theme.title * 0.72f, weight = FontWeight.SemiBold, align = TextAlign.Center)
        if (note.isNotEmpty()) Text(note, color = Theme.colors.soft, align = TextAlign.Center)
        content()
    }
}

/**
 * The same for words of any length: they scroll where they need to, and `content` always stays visible. In a low window it stands beside them.
 * Where that leaves the words less than two lines, as in half a phone, the whole card scrolls.
 */
@Composable
fun HeldCard(title: String, note: String, content: @Composable () -> Unit) = HeldCard(title, { if (note.isNotEmpty()) Text(note, color = Theme.colors.soft, align = TextAlign.Center) }, content = content)

/** Behind what stands at the top of a card, as wide and high as the card is. */
private fun DrawScope.light(color: Color) {
    val middle = Offset(size.width / 2, 0f)
    val far = size.width * 0.6f
    scale(1f, size.height / size.width, middle) { drawCircle(Brush.radialGradient(listOf(color, color.copy(alpha = 0f)), middle, far), far, middle) }
}

/** Stands at the top of a card. `out`: how much of it is above the card, `inside`: where the words begin below the card's edge. It goes where the room is needed for words. */
class Crown(val out: Dp, val inside: Dp, val shade: Float, val picture: @Composable () -> Unit)

@Composable
fun HeldCard(title: String, words: @Composable () -> Unit, crown: Crown? = null, content: @Composable () -> Unit) = BoxWithConstraints(
    Modifier.fillMaxSize().background(Theme.colors.base.copy(alpha = crown?.shade ?: 0.78f)).pointerInput(Unit) {}.safeDrawingPadding().padding(20.dp), Alignment.Center,
) {
    val shape = RoundedCornerShape(26.dp)
    val isLow = maxHeight < 380.dp && maxWidth > 480.dp
    val edge = if (isLow) 18.dp else 30.dp
    val top = crown?.takeIf { !isLow && maxHeight >= 500.dp * LocalDensity.current.fontScale }
    val above = top?.inside ?: edge
    val highest = maxHeight - (top?.out ?: 0.dp)
    val free = highest - above - edge
    val glow = Theme.colors.glow
    Box(Modifier.padding(top = top?.out ?: 0.dp), Alignment.TopCenter) {
    val size = Theme.title * 0.72f
    Layout(
        {
            Column(Modifier.scrolls(rememberScrollState()), Arrangement.spacedBy(12.dp), Alignment.CenterHorizontally) {
                Text(title, size = size, weight = FontWeight.SemiBold, align = TextAlign.Center)
                words()
            }
            Column(Modifier, Arrangement.spacedBy(if (isLow) 6.dp else 12.dp), Alignment.CenterHorizontally) { content() }
        },
        Modifier.widthIn(max = if (isLow) 640.dp else 400.dp).fillMaxWidth().lifted(shape).background(Theme.colors.panel, shape).clip(shape).drawBehind { if (top != null) light(glow) }.heightIn(max = highest).scrolls(rememberScrollState()).semantics { paneTitle = title }.padding(start = 26.dp, top = above, end = 26.dp, bottom = edge),
    ) { (said, held), room ->
        val gap = (if (isLow) 26.dp else 12.dp).roundToPx()
        val wide = if (isLow) (room.maxWidth - gap) / 2 else room.maxWidth
        val below = held.measure(Constraints(maxWidth = wide))
        val high = wordsHeight(
            said.maxIntrinsicHeight(wide), if (isLow) maxOf(free.roundToPx(), below.height) else free.roundToPx() - gap - below.height, (size.toPx() * 1.32f * 2).roundToInt(),
        )
        val upper = said.measure(Constraints(maxWidth = wide, maxHeight = high))
        if (isLow) {
            val all = maxOf(upper.height, below.height)
            layout(room.maxWidth, all) {
                upper.place((wide - upper.width) / 2, (all - upper.height) / 2)
                below.place(wide + gap + (wide - below.width) / 2, (all - below.height) / 2)
            }
        } else layout(room.maxWidth, upper.height + gap + below.height) {
            upper.place((wide - upper.width) / 2, 0)
            below.place((wide - below.width) / 2, upper.height + gap)
        }
    }
    if (top != null) Box(Modifier.offset(y = -top.out)) { top.picture() }
    }
}

/** `all`: what the words need, `free`: what the rest leaves them. With less than `least` they get everything, and the whole card scrolls. */
internal fun wordsHeight(all: Int, free: Int, least: Int) = if (all <= free || free < least) all else free

/** Scrolls, and fades out where there is more below. That covers a third at most. Without a `ground`, on something see-through, what scrolls fades out itself. */
@Composable
internal fun Modifier.scrolls(state: ScrollState, ground: Color? = Theme.colors.panel): Modifier {
    val layer = if (ground == null) graphicsLayer { compositingStrategy = if (state.canScrollForward) CompositingStrategy.Offscreen else CompositingStrategy.Auto } else this
    return layer.drawWithContent {
        drawContent()
        val high = minOf(36.dp.toPx(), size.height / 3)
        if (!state.canScrollForward) return@drawWithContent
        val colors = if (ground == null) listOf(Color.Black, Color.Transparent) else listOf(ground.copy(alpha = 0f), ground)
        drawRect(Brush.verticalGradient(colors, size.height - high, size.height), Offset(0f, size.height - high), Size(size.width, high), blendMode = if (ground == null) BlendMode.DstIn else BlendMode.SrcOver)
    }.verticalScroll(state)
}

/** Six digits both people compare. */
@Composable
fun CodeText(code: String) = Text(
    code.take(3) + " " + code.drop(3), Modifier.padding(vertical = 6.dp).semantics { contentDescription = code.toList().joinToString(" ") },
    size = Theme.code, weight = FontWeight.SemiBold, lines = 1, mono = true, shrinks = true,
)

@Composable
fun Problem(text: String?) { if (text != null) Text(text, size = Theme.small, color = Theme.colors.accent, align = TextAlign.Center) }

/** "Remove MacBook?", yes or no. */
@Composable
fun Question(title: String, note: String, yes: String, cancel: () -> Unit, action: () -> Unit) = Card(title, note) {
    MainButton(yes, Modifier.padding(top = 6.dp)) { cancel(); action() }
    LinkButton("Cancel", action = cancel)
}

// MARK: What the settings page is made of

/** Settings that belong together. */
@Composable
fun Panel(title: String = "", content: @Composable ColumnScope.() -> Unit) = Column(Modifier.fillMaxWidth(), Arrangement.spacedBy(8.dp)) {
    val shape = RoundedCornerShape(20.dp)
    if (title.isNotEmpty()) Text(title, Modifier.padding(start = 16.dp).semantics { heading() }, size = Theme.small, weight = FontWeight.Medium, color = Theme.colors.soft)
    Column(Modifier.fillMaxWidth().background(Theme.colors.panel, shape).border(1.dp, Theme.colors.line, shape).padding(horizontal = 16.dp), content = content)
}

@Composable
fun Line() = Box(Modifier.fillMaxWidth().height(1.dp).background(Theme.colors.line))

@Composable
fun SettingRow(title: String, note: String = "", control: @Composable () -> Unit = {}) = Row(
    Modifier.fillMaxWidth().heightIn(min = 68.dp).padding(vertical = 4.dp), Arrangement.spacedBy(20.dp), Alignment.CenterVertically,
) {
    SettingWords(title, note, Modifier.weight(1f))
    control()
}

/** 12 from the lines, also when the words need more room. The control may come nearer: what one can press there is larger than what one sees. */
@Composable
fun SettingWords(title: String, note: String, modifier: Modifier = Modifier, noteColor: Color = Theme.colors.soft, isSaid: Boolean = false) = Column(modifier.padding(vertical = 8.dp)) {
    Text(title, weight = FontWeight.Medium)
    if (note.isNotEmpty()) Text(note, if (isSaid) Modifier.semantics { liveRegion = LiveRegionMode.Polite } else Modifier, size = Theme.small, color = noteColor)
}

/**
 * What a row says, and what stands at its end, which takes half the room at most. When a word or a number would have to break in the middle, the end goes below, at the start.
 * `isRoomy`: the end may also take what the words don't need. `inside`: the room a button has around its words, so that below they begin where the others do.
 */
@Composable
fun WordsAndEnd(gap: Dp, modifier: Modifier = Modifier, inside: Dp = 0.dp, isRoomy: Boolean = false, words: @Composable () -> Unit, end: @Composable () -> Unit) = Layout({ Box { words() }; Box { end() } }, modifier) { (first, second), room ->
    val all = room.maxWidth
    val most = if (isRoomy) maxOf(all / 2, all - gap.roundToPx() - first.maxIntrinsicWidth(Constraints.Infinity)) else all / 2
    val atEnd = minOf(second.maxIntrinsicWidth(Constraints.Infinity), maxOf(second.minIntrinsicWidth(Constraints.Infinity), most))
    val between = if (atEnd == 0) 0 else gap.roundToPx()
    val isBeside = first.minIntrinsicWidth(Constraints.Infinity) + between + atEnd <= all
    val said = first.measure(Constraints.fixedWidth(if (isBeside) all - between - atEnd else all))
    val last = second.measure(Constraints(maxWidth = if (isBeside) atEnd else all))
    if (isBeside) {
        val height = maxOf(said.height, last.height, room.minHeight)
        layout(all, height) { said.placeRelative(0, (height - said.height) / 2); last.placeRelative(all - last.width, (height - last.height) / 2) }
    } else layout(all, said.height + last.height) { said.placeRelative(0, 0); last.placeRelative(-inside.roundToPx(), said.height) }
}

@Composable
fun Switch(label: String, on: Boolean, change: (Boolean) -> Unit) {
    val taps = remember { MutableInteractionSource() }
    val focused by taps.collectIsFocusedAsState()
    val isReachable = LocalReachable.current
    val track by animateColorAsState(if (on) Theme.colors.accent else Theme.colors.line, label = "track")
    val place by animateDpAsState(if (on) 22.dp else 3.dp, tween(250, easing = Theme.settleEasing), label = "thumb")
    Box(
        Modifier.semantics { contentDescription = label }.sizeIn(minWidth = 48.dp, minHeight = 48.dp).focusProperties { canFocus = isReachable }.toggleable(on, taps, null, role = Role.Switch, onValueChange = change).wrapContentHeight()
            .size(48.dp, 29.dp).border(if (focused) 2.dp else 0.dp, if (focused) Theme.colors.text else Color.Transparent, CircleShape).background(track, CircleShape),
        Alignment.CenterStart,
    ) { Box(Modifier.offset { IntOffset(place.roundToPx(), 0) }.size(23.dp).background(Color.White, CircleShape)) }
}

/** A few words side by side; one is chosen. When they don't fit, they stand one below the other, as wide as the row. `isWide`: they share all the room there is. */
@Composable
fun <T> Choice(options: List<Pair<T, String>>, chosen: T, modifier: Modifier = Modifier, isWide: Boolean = false, choose: (T) -> Unit) = Layout(
    content = {
        for ((value, name) in options) {
            val on = value == chosen
            val shape = RoundedCornerShape(10.dp)
            Box(
                Modifier.heightIn(min = 48.dp).semantics { selected = on; role = Role.RadioButton }.tap(shape) { choose(value) }.padding(vertical = 4.dp)
                    .background(if (on) Theme.colors.raised else Color.Transparent, shape).heightIn(min = 40.dp).padding(horizontal = if (options.size > 3) 12.dp else 18.dp),
                Alignment.Center,
            ) { Text(name, size = if (isWide) Theme.body else Theme.small, weight = if (isWide) FontWeight.Medium else FontWeight.Normal, color = if (on) Theme.colors.text else Theme.colors.soft, align = TextAlign.Center) }
        }
    },
    modifier.background(Theme.colors.fill, RoundedCornerShape(14.dp)).padding(horizontal = 4.dp),
) { words, room ->
    val own = words.map { it.maxIntrinsicWidth(Constraints.Infinity) }
    val widths = if (isWide && own.max() <= room.maxWidth / words.size) words.map { room.maxWidth / words.size } else own
    if (widths.sum() <= room.maxWidth) {
        val placed = words.zip(widths) { word, width -> word.measure(Constraints(minWidth = width, maxWidth = width)) }
        layout(widths.sum(), placed.maxOf { it.height }) { var x = 0; for (one in placed) { one.placeRelative(x, 0); x += one.width } }
    } else {
        val placed = words.map { it.measure(Constraints.fixedWidth(room.maxWidth)) }
        layout(room.maxWidth, placed.sumOf { it.height }) { var y = 0; for (one in placed) { one.placeRelative(0, y); y += one.height } }
    }
}
