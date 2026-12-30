package com.biskremer.tiptop.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.absoluteOffset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.systemGestureExclusion
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import com.biskremer.tiptop.screen.PressOrDrag
import com.biskremer.tiptop.screen.TopEdge
import kotlin.math.roundToInt

/** Of the round button, as one sees it, in dp. */
const val ROUND = 36f
/** The longer side of the pill it becomes when there is a next display. */
const val PILL = 88f

/**
 * Where the one button of the small controls stands, in dp of the window. `width`: of the window. `left` and `right`: what the system keeps for itself there.
 * `place`: from the left, 0 to 1. `top`: of the button. `wide` and `high`: the button itself.
 */
class SmallPlace(val place: Float, val top: Float, val width: Float, val left: Float, val right: Float, val wide: Float = ROUND, val high: Float = ROUND, val save: (Float) -> Unit) {
    private val still = TopEdge.middle(place, ROUND, width, left, right)
    private fun along(dragged: Float) = TopEdge.place(still + dragged, ROUND, width, left, right)
    /** The place is always that of the round button, so that the middle stays where it is when a display comes or goes. */
    fun middle(dragged: Float) = TopEdge.middle(along(dragged), ROUND, width, left, right)
        .coerceIn(TopEdge.middle(0f, wide, width, left, right), TopEdge.middle(1f, wide, width, left, right))
    fun drop(dragged: Float) = save(along(dragged))
}

/** Over the picture, solid, so that nothing shows through it. `isMain`: on the tips, where it is what one should see. */
@Composable
fun RoundSign(icon: Icon, ground: Color = Theme.colors.raised, isMain: Boolean = false) = Box(
    Modifier.size(ROUND.dp).floating(ground, isMain), Alignment.Center,
) { Icon(icon, 16.dp, if (isMain) Theme.colors.buttonText else Theme.colors.text) }

@Composable
private fun Modifier.floating(ground: Color, isMain: Boolean) =
    if (isMain) background(Theme.colors.button, CircleShape) else floats(CircleShape).background(ground, CircleShape).border(1.dp, Theme.colors.line, CircleShape)

/**
 * Opens the controls, and can be dragged along the top edge. `dragged`: how far it is just now. `next`: to the next display, if there is one.
 * Then it is a pill with two signs, still one thing.
 */
@Composable
fun SmallButton(at: SmallPlace, modifier: Modifier, dragged: () -> Float, drag: (Float) -> Unit, name: String, hasDot: Boolean, isOnTips: Boolean, next: (() -> Unit)?, action: () -> Unit) {
    val now by rememberUpdatedState(at)
    var here by remember { mutableStateOf<LayoutCoordinates?>(null) }
    val left = CustomAccessibilityAction("Move left") { TopEdge.further(left = true, now.place)?.let(now.save) != null }
    val right = CustomAccessibilityAction("Move right") { TopEdge.further(left = false, now.place)?.let(now.save) != null }
    Box(
        modifier.absoluteOffset { IntOffset(((at.middle(dragged()) - maxOf(at.wide, 48f) / 2) * density).roundToInt(), ((at.top - (maxOf(at.high, 48f) - at.high) / 2) * density).roundToInt()) }
            // At the side of the screen Android would take a drag for going back.
            .size(maxOf(at.wide, 48f).dp, maxOf(at.high, 48f).dp).systemGestureExclusion().onGloballyPositioned { here = it }
            // Sees every finger before the presses do. What it takes is no press any more.
            .pointerInput(Unit) {
                awaitEachGesture {
                    val down = awaitFirstDown(requireUnconsumed = false, pass = PointerEventPass.Initial)
                    // The button moves along, so its own places say nothing.
                    val start = here?.localToRoot(down.position) ?: return@awaitEachGesture
                    val press = PressOrDrag()
                    try {
                        while (true) {
                            // Taken already: by the system.
                            val change = awaitPointerEvent(PointerEventPass.Initial).changes.firstOrNull { it.id == down.id }?.takeUnless { it.isConsumed } ?: break
                            val far = here?.takeIf { it.isAttached }?.localToRoot(change.position)?.let { press.moved((it.x - start.x) / density, (it.y - start.y) / density) }
                            if (far != null) { change.consume(); drag(far) }
                            if (!change.pressed) { if (far != null) now.drop(far); break }
                        }
                    } finally { drag(0f) }
                }
            },
        Alignment.Center,
    ) {
        val controls = Modifier.semantics { customActions = listOf(left, right) }.tap(CircleShape, label = name, action = action)
        if (next == null) Box(controls.size(48.dp), Alignment.Center) {
            RoundSign(Icon.Controls, isMain = isOnTips)
            if (hasDot) Dot(Modifier.align(Alignment.TopEnd).padding(4.dp), Theme.colors.raised)
        } else {
            Box(Modifier.size(at.wide.dp, at.high.dp).floating(Theme.colors.raised, isOnTips))
            val color = if (isOnTips) Theme.colors.buttonText else Theme.colors.text
            val signs = @Composable {
                Box(Modifier.tap(CircleShape, label = "Next display", action = next).size(if (at.high > at.wide) 48.dp else 44.dp, if (at.high > at.wide) 44.dp else 48.dp), Alignment.Center) { Icon(Icon.NextDisplay, 16.dp, color) }
                Box(controls.size(if (at.high > at.wide) 48.dp else 44.dp, if (at.high > at.wide) 44.dp else 48.dp), Alignment.Center) {
                    Icon(Icon.Controls, 16.dp, color)
                    if (hasDot) Dot(Modifier.align(Alignment.TopEnd).padding(6.dp), if (isOnTips) Theme.colors.button else Theme.colors.raised)
                }
            }
            if (at.high > at.wide) Column { signs() } else Row { signs() }
        }
    }
}

/** What the one button is, while the tips show. `ended`: how far down it goes, in the window. */
@Composable
fun SmallName(at: SmallPlace, dragged: () -> Float, isBeside: Boolean, ended: (Float) -> Unit) = Hanging(at, dragged, isBeside, if (isBeside) 8f else 6f) {
    Text(
        "Controls and Leave", Modifier.onGloballyPositioned { ended(it.localToRoot(Offset(0f, it.size.height.toFloat())).y) }
            .background(Theme.colors.panel, CircleShape).padding(horizontal = 14.dp, vertical = 4.dp),
        weight = FontWeight.SemiBold, lines = 1, shrinks = true,
    )
}

/**
 * Below the one button, in the middle of it, or beside it, and never closer than 12 to the edges. `least`: with less room beside it, it goes below too.
 * `isPanel`: on a narrow screen in the middle of that one, and with too little room beside and below it, over the button. `covers` says whether it is.
 */
@Composable
fun Hanging(at: SmallPlace, dragged: () -> Float, isBeside: Boolean, gap: Float, least: Float = 0f, isPanel: Boolean = false, bottom: Float = 0f, covers: (Boolean) -> Unit = {}, content: @Composable () -> Unit) = Layout(content) { parts, room ->
    fun Float.px() = (this * density).roundToInt()
    val margin = TopEdge.MARGIN
    val middle = at.middle(dragged())
    val isOnRight = middle > at.width / 2
    val beside = (if (isOnRight) middle - at.left else at.width - at.right - middle) - ROUND / 2 - gap - margin
    val goesBeside = isBeside && beside >= least
    val top = if (goesBeside) margin else at.top + at.high + gap
    val wide = (if (goesBeside) beside else at.width - at.left - at.right - 2 * margin).coerceAtLeast(0f).px()
    val high = (room.maxHeight - (top + bottom + margin).px()).coerceAtLeast(0)
    val mayCover = isPanel && isBeside && !goesBeside
    val placed = parts.map { it.measure(Constraints(maxWidth = wide, maxHeight = if (mayCover) (room.maxHeight - (margin + bottom + margin).px()).coerceAtLeast(0) else high)) }
    val isOver = mayCover && placed.any { it.height > high }
    layout(room.maxWidth, room.maxHeight) {
        covers(isOver)
        for (part in placed) {
            val (first, last) = (at.left + margin).px() to (at.width - at.right - margin).px() - part.width
            val x = if (goesBeside) (if (isOnRight) (middle - ROUND / 2 - gap).px() - part.width else (middle + ROUND / 2 + gap).px())
                else (if (isPanel && at.width < 500) (room.maxWidth - part.width) / 2 else middle.px() - part.width / 2).coerceIn(first, maxOf(first, last))
            val y = if (goesBeside || isOver) ((at.top + at.high / 2).px() - part.height / 2).coerceAtLeast(if (isPanel) margin.px() else 0) else top.px()
            // From the left in every language, as the button.
            part.place(x, y)
        }
    }
}

/** How far the one button is dragged just now. */
@Composable
fun rememberDragged() = remember { mutableFloatStateOf(0f) }
