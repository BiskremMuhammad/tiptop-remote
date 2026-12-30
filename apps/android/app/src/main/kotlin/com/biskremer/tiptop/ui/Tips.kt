package com.biskremer.tiptop.ui

import android.app.UiModeManager
import android.os.Build
import android.view.KeyEvent
import android.view.accessibility.AccessibilityManager
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.vector.PathParser
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.paneTitle
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import com.biskremer.tiptop.screen.RemoteScreenView

/** What the fingers do, what happens, and how it is drawn on 72 by 52. Drawings don't turn round from right to left. */
class Tip(val does: String, val happens: String, val fingers: List<Offset>, val rings: List<Pair<Offset, Float>> = emptyList(), val lines: String = "", val movesPointer: Boolean = false)

private val MIDDLE = Offset(36f, 26f)
private val TWO = listOf(Offset(27f, 26f), Offset(45f, 26f))
private val TAP = Tip("Tap", "Click", listOf(MIDDLE), listOf(MIDDLE to 14f))
private val SCROLL = Tip("Slide two fingers", "Scroll", TWO, lines = "M36 15V5M32.5 8.5L36 5l3.5 3.5M36 37v10M32.5 43.5L36 47l3.5-3.5")
private val PINCH = Tip("Pinch", "Zoom", listOf(Offset(24f, 36f), Offset(48f, 16f)), lines = "M15 43l-6 5M9 42v6h6M57 9l6-5M57 4h6v6")
val TOUCH = listOf(
    TAP,
    Tip("Hold", "Right click", listOf(MIDDLE), listOf(MIDDLE to 14f, MIDDLE to 20f)),
    Tip("Slide", "Drag", listOf(Offset(20f, 26f)), lines = "M33 26h20M47 20l6 6-6 6"),
    SCROLL, PINCH,
)
val MOUSE = listOf(
    Tip("Slide", "Move the pointer", listOf(Offset(18f, 34f)), movesPointer = true),
    TAP,
    Tip("Tap with two", "Right click", TWO, TWO.map { it to 12.5f }),
    Tip("Hold, then slide", "Drag", listOf(Offset(20f, 26f)), listOf(Offset(20f, 26f) to 14f), "M40 26h16M50 20l6 6-6 6"),
    SCROLL, PINCH,
)

/** How to use the computer that is open, over its picture, which one still recognises. Any press or key closes it and goes nowhere else. `top`: what stands there, in dp, the card keeps 12 away from it. */
@Composable
fun Tips(title: String, tips: List<Tip>, isLow: Boolean, top: Float = 0f, close: () -> Unit) {
    val isClear = wantsContrast()
    val above = if (top > 0) with(LocalDensity.current) { (top + 12 - if (isLow) 8 else 24).coerceAtLeast(0f).dp.roundToPx() } else 0
    BoxWithConstraints(
        Modifier.fillMaxSize().background(Theme.colors.base.copy(alpha = if (isClear) 0.94f else 0.8f)).closes(close)
            // The phone's own keys go on doing what they do. Ctrl alone closes nothing, or the rest of the shortcut would reach the computer without it.
            .takesKeys { if (it.nativeKeyEvent.isSystem) false else { if (it.isDown && !KeyEvent.isModifierKey(it.nativeKeyEvent.keyCode)) close(); true } }
            .semantics { paneTitle = title }.windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal + WindowInsetsSides.Bottom)).padding(if (isLow) 8.dp else 24.dp),
        Below(above),
    ) {
        val columns = if (LocalDensity.current.fontScale > 1.3f) 1 else if (isLow && maxWidth > 690.dp) 3 else if (maxWidth > 520.dp) 2 else 1
        val gap = if (isLow) 12.dp else 24.dp
        val shape = RoundedCornerShape(26.dp)
        Column(
            Modifier.heightIn(max = maxHeight - with(LocalDensity.current) { above.toDp() }).floats(shape).background(Theme.colors.panel.copy(alpha = if (isClear) 1f else 0.9f), shape).padding(if (isLow) 16.dp else 24.dp),
            Arrangement.spacedBy(gap), Alignment.CenterHorizontally,
        ) {
            Column(Modifier.weight(1f, fill = false).scrolls(rememberScrollState(), ground = null), Arrangement.spacedBy(gap), Alignment.CenterHorizontally) {
                Text(title, Modifier.semantics { heading() }, size = Theme.title, weight = FontWeight.SemiBold, align = TextAlign.Center)
                Row(horizontalArrangement = Arrangement.spacedBy(32.dp)) {
                    for (column in 0 until columns) Column(Modifier.weight(1f, fill = false), Arrangement.spacedBy(12.dp)) { for (tip in tips.filterIndexed { at, _ -> at % columns == column }) Shown(tip) }
                }
            }
            MainButton("Tap anywhere to start", action = close)
        }
    }
}

/** In the middle, or further down when something stands at the top. */
private data class Below(val top: Int) : Alignment {
    override fun align(size: IntSize, space: IntSize, layoutDirection: LayoutDirection) = IntOffset((space.width - size.width) / 2, maxOf(top, (space.height - size.height) / 2))
}

@Composable
private fun Shown(tip: Tip) = Row(Modifier.semantics(mergeDescendants = true) {}, Arrangement.spacedBy(16.dp), Alignment.CenterVertically) {
    val (accent, text, nail) = Triple(Theme.colors.accent, Theme.colors.text, Theme.colors.panel)
    Canvas(Modifier.size(72.dp, 52.dp)) { scale(density, Offset.Zero) { draw(tip, accent, text, nail) } }
    Column(Modifier.weight(1f, fill = false)) {
        Text(tip.does, weight = FontWeight.SemiBold)
        Text(tip.happens)
    }
}

private fun DrawScope.draw(tip: Tip, accent: Color, text: Color, nail: Color) {
    for (finger in tip.fingers) { drawCircle(accent, 8f, finger); drawCircle(nail, 3.4f, finger) }
    for ((middle, radius) in tip.rings) drawCircle(accent.copy(alpha = 0.55f), radius, middle, style = Stroke(1.6f))
    if (tip.lines.isNotEmpty()) drawPath(PathParser().parsePathString(tip.lines).toPath(), text, style = Stroke(1.7f, cap = StrokeCap.Round, join = StrokeJoin.Round))
    if (tip.movesPointer) {
        drawLine(text, Offset(28f, 30f), Offset(38f, 24f), 1.7f, StrokeCap.Round, PathEffect.dashPathEffect(floatArrayOf(1f, 4f)))
        translate(45f, 12f) { scale(1.25f, Offset.Zero) { drawIntoCanvas { RemoteScreenView.drawArrow(it.nativeCanvas) } } }
    }
}

/** The person asked Android for more contrast. */
@Composable
private fun wantsContrast(): Boolean {
    val context = LocalContext.current
    return remember(context) {
        (Build.VERSION.SDK_INT >= 34 && context.getSystemService(UiModeManager::class.java).contrast > 0) ||
            (Build.VERSION.SDK_INT >= 36 && context.getSystemService(AccessibilityManager::class.java).isHighContrastTextEnabled)
    }
}
