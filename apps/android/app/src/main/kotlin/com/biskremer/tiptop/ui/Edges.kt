package com.biskremer.tiptop.ui

import android.view.accessibility.AccessibilityManager
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.gestures.BringIntoViewSpec
import androidx.compose.foundation.gestures.LocalBringIntoViewSpec
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalContext
import kotlin.math.abs

// Where a page that scrolls fades out. Whatever is selected there must still be readable.

/** Whether somebody moves through the app with TalkBack, also when that begins or ends meanwhile. */
@Composable
internal fun isReadAloud(): Boolean {
    val context = LocalContext.current
    val manager = remember(context) { context.getSystemService(AccessibilityManager::class.java) }
    var isOn by remember(manager) { mutableStateOf(manager.isTouchExplorationEnabled) }
    DisposableEffect(manager) {
        val watch = AccessibilityManager.TouchExplorationStateChangeListener { isOn = it }
        manager.addTouchExplorationStateChangeListener(watch)
        isOn = manager.isTouchExplorationEnabled
        onDispose { manager.removeTouchExplorationStateChangeListener(watch) }
    }
    return isOn
}

/**
 * `gone`: how far it has scrolled. There is no fade at rest. It comes with the first scrolling, and slowly at its beginning, or a dark computer would show a straight edge there.
 * Never with TalkBack: that scrolls a line only just to the edge, and leaves it alone when it is already there, so it would be read out but not seen.
 */
@Composable
internal fun Modifier.fadesAtTop(high: Float, gone: () -> Float): Modifier {
    if (isReadAloud()) return this
    return graphicsLayer { compositingStrategy = if (gone() > 0) CompositingStrategy.Offscreen else CompositingStrategy.Auto }.drawWithContent {
        drawContent()
        val part = (gone() / high).coerceAtMost(1f)
        if (part == 0f) return@drawWithContent
        val curve = listOf(0f to 0f, 0.3f to 0.12f, 0.65f to 0.55f, 1f to 1f).map { (place, strength) -> place to Color.Black.copy(alpha = 1 - part * (1 - strength)) }
        drawRect(Brush.verticalGradient(*curve.toTypedArray(), startY = 0f, endY = high), size = Size(size.width, high), blendMode = BlendMode.DstIn)
    }
}

/** What a connected keyboard selects in here comes to stand clear of the fades: `top` and `bottom` are how high those are. */
@OptIn(ExperimentalFoundationApi::class)
@Composable
internal fun ClearOfFades(top: Float, bottom: Float = 0f, content: @Composable () -> Unit) {
    val spec = remember(top, bottom) {
        object : BringIntoViewSpec {
            override fun calculateScrollDistance(offset: Float, size: Float, containerSize: Float) = clearOfFades(offset, size, containerSize, top, bottom)
        }
    }
    CompositionLocalProvider(LocalBringIntoViewSpec provides spec, content = content)
}

/** How far to scroll, and the shortest way. Not at all for what reaches over both edges already. */
internal fun clearOfFades(offset: Float, size: Float, room: Float, top: Float, bottom: Float): Float {
    val above = offset - top
    val below = offset + size - (room - bottom)
    return if (above >= 0 && below <= 0 || above < 0 && below > 0) 0f else if (abs(above) < abs(below)) above else below
}
